import Flutter
import Foundation
import Photos
import PhotoNestAPI
import PhotoNestBackup
import UIKit

/// App 级的状态与流程（原来 SwiftUI 版 AppModel 中与界面无关的部分）：回到前台时重新选地址、自动备份、
/// 屏幕常亮，以及把备份进度推送给 Flutter。由 App 生命周期驱动，不依赖 Flutter 界面是否已显示。
@MainActor
final class AppController {
    static let shared = AppController()

    let services = AppServices.shared
    private var events: NativeEvents?
    private var publisher: Task<Void, Never>?
    private var lastSnapshot: BackupSnapshot?
    private var lastSession: SessionInfo?
    private var authorization = PhotoKitLibrary.authorizationStatus()
    private var observing = false

    var isLoggedIn: Bool { ConnectionStore.hasCredentials }
    var isAuthorized: Bool { authorization == .authorized || authorization == .limited }
    var settings: BackupSettings { services.settings.value }

    // MARK: - 接入 Flutter

    func attach(messenger: FlutterBinaryMessenger) {
        SessionApiSetup.setUp(binaryMessenger: messenger, api: SessionHost(controller: self))
        BackupApiSetup.setUp(binaryMessenger: messenger, api: BackupHost(controller: self))
        LibraryApiSetup.setUp(binaryMessenger: messenger, api: LibraryHost(controller: self))
        CloudApiSetup.setUp(binaryMessenger: messenger, api: CloudHost())
        DiagnosticsApiSetup.setUp(binaryMessenger: messenger, api: DiagnosticsHost(log: services.log))
        PreferencesApiSetup.setUp(binaryMessenger: messenger, api: PreferencesHost())
        events = NativeEvents(binaryMessenger: messenger)
        lastSession = session()
        startPublishing()
    }

    func observeLifecycle() {
        guard !observing else { return }
        observing = true
        let center = NotificationCenter.default
        center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { AppController.shared.becameActive() }
        }
        center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { AppController.shared.enteredBackground() }
        }
    }

    // MARK: - 生命周期

    /// 回到前台（包括启动）：权限可能在系统设置中改了；重新选地址（在家用内网，出门用外网）；开始一轮备份
    /// （开着自动备份时上传范围内的新照片；都会继续上传手动加入相册的、核对哪些已在服务端）
    private func becameActive() {
        let log = services.log
        Task { await log.write("回到前台") }
        refreshAuthorization()
        startPublishing()
        guard isLoggedIn else { return }
        Task {
            let address = await services.connections.selectReachable()
            pushSessionIfChanged()
            if address != nil { startBackup() }
        }
    }

    private func enteredBackground() {
        let log = services.log
        Task { await log.write("进入后台") }
        publisher?.cancel()
        publisher = nil
    }

    func refreshAuthorization() {
        let current = PhotoKitLibrary.authorizationStatus()
        guard current != authorization else { return }
        authorization = current
        guard let events else { return }
        Task { try? await events.onAuthorizationChanged(authorization: current.native) }
    }

    func requestAuthorization() async -> PHAuthorizationStatus {
        authorization = await PhotoKitLibrary.requestAuthorization()
        await services.log.write("相册权限：\(authorization.text)")
        if isAuthorized, isLoggedIn { startBackup() }
        return authorization
    }

    // MARK: - 会话

    func session() -> SessionInfo? {
        guard isLoggedIn else { return nil }
        let addresses = ConnectionStore.addresses
        return SessionInfo(
            username: UserDefaults.standard.string(forKey: "account.username") ?? "",
            serverUrl: ConnectionStore.activeAddress ?? addresses.lan, lanUrl: addresses.lan,
            wanUrl: addresses.wan.isEmpty ? nil : addresses.wan)
    }

    func login(_ request: LoginRequest) async throws -> SessionInfo {
        let addresses = ConnectionStore.Addresses(lan: request.lanUrl, wan: request.wanUrl ?? "")
        let address = try await services.connections.login(
            addresses: addresses, username: request.username, password: request.password, device: Self.deviceInfo())
        UserDefaults.standard.set(request.username, forKey: "account.username")
        await services.log.write("已登录 \(request.username)（\(address)）")
        lastSession = session()
        if isAuthorized { startBackup() }
        return lastSession!
    }

    func logout() async {
        await services.engine.stop()
        await services.coordinator.cancelAll()
        await services.connections.logout()
        // 换账号或服务器后，本地记录不再准确，下次登录重新与服务端核对（L2 云标识很快）
        try? services.store.removeAll()
        lastSession = nil
        await services.log.write("已退出登录")
    }

    /// 地址切换或会话失效（Refresh Token 过期、设备被注销）时通知 Flutter
    func pushSessionIfChanged() {
        let current = session()
        guard current != lastSession else { return }
        lastSession = current
        guard let events else { return }
        Task { try? await events.onSessionChanged(session: current) }
    }

    private static func deviceInfo() -> Components.Schemas.DeviceInfoRequest {
        var system = utsname()
        uname(&system)
        let model = withUnsafeBytes(of: &system.machine) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
        return .init(
            name: UIDevice.current.name, model: model, osVersion: UIDevice.current.systemVersion,
            appVersion: DiagnosticsHost.version)
    }

    // MARK: - 备份

    func startBackup() {
        guard isAuthorized, isLoggedIn else { return }
        let engine = services.engine
        updateIdleTimer(running: true)
        Task {
            await engine.start()
            await self.publish()
            self.updateIdleTimer(running: false)
        }
    }

    func stopBackup() {
        let engine = services.engine
        Task { await engine.stop() }
    }

    func update(settings new: BackupSettings) {
        let old = services.settings.value
        services.settings.value = new
        services.uploader.setAllowsCellular(!new.wifiOnly)
        updateIdleTimer(running: nil)
        guard new.scope != old.scope || new.autoBackup != old.autoBackup else { return }
        // 自动备份开关或范围改变：立即按新设置重新扫描（关闭时停止上传范围内的，手动加入相册的继续）
        let scope = new.scope
        let log = services.log
        let engine = services.engine
        Task {
            if new.autoBackup != old.autoBackup {
                await log.write(new.autoBackup ? "打开自动备份" : "关闭自动备份")
            }
            if new.scope != old.scope {
                await log.write(scope.allPhotos ? "备份范围改为全部照片" : "备份范围改为 \(scope.albumIDs.count) 个相簿")
            }
            guard self.isAuthorized, self.isLoggedIn else { return }
            self.updateIdleTimer(running: true)
            await engine.restart()
            await self.publish()
            self.updateIdleTimer(running: false)
        }
    }

    func retryFailed() -> Int {
        let count = (try? services.store.retryAllFailed(now: Date())) ?? 0
        startBackup()
        return count
    }

    /// 备份选中的照片（到云端相册 albumID）：排到最前面并开始备份；已备份的直接加入相册
    func backUp(_ ids: [String], albumID: String?) async -> Int {
        let count = (try? services.store.queue(ids, albumID: albumID, now: Date())) ?? 0
        await services.log.write("选择备份 \(ids.count) 项（需要上传 \(count) 项）\(albumID == nil ? "" : "，加入相册")")
        await publish()
        if count > 0 {
            startBackup()
        } else {
            await services.engine.addCompletedToAlbums()
        }
        return count
    }

    /// 取消勾选：albumID 为 nil 时取消备份；否则不再加入这个相册（没有别的待加入相册时取消备份）。正在上传的让它传完
    func cancel(_ ids: [String], albumID: String?) async -> Int {
        let store = services.store
        let count: Int
        if let albumID {
            count = (try? store.cancelAlbum(albumID, from: ids, now: Date())) ?? 0
        } else {
            count = (try? store.unqueue(ids, now: Date())) ?? 0
        }
        await services.log.write("取消勾选 \(count) 项")
        await publish()
        return count
    }

    /// 清空本地备份记录，下次备份时重新与服务端核对
    func resetLocalRecords() async {
        await services.engine.stop()
        await services.coordinator.cancelAll()
        try? services.store.removeAll()
        await services.log.write("已清空本地备份记录")
        await publish()
    }

    private func updateIdleTimer(running: Bool?) {
        Task {
            let isRunning: Bool
            if let running { isRunning = running } else { isRunning = await services.engine.status.isRunning }
            UIApplication.shared.isIdleTimerDisabled = settings.keepScreenOn && isRunning
        }
    }

    // MARK: - 进度推送

    func snapshot() async -> BackupSnapshot {
        let summary = (try? services.store.summary(autoBackup: settings.autoBackup)) ?? BackupSummary()
        let status = await services.engine.status
        let uploads = await services.coordinator.activeUploads()
        return BackupSnapshot(status: status, summary: summary, uploads: uploads)
    }

    /// 前台且 Flutter 已接入时，每 0.5 秒读取一次，有变化才推送（文档 07 第 4.2 节）
    private func startPublishing() {
        guard publisher == nil, events != nil, UIApplication.shared.applicationState != .background else { return }
        publisher = Task {
            while !Task.isCancelled {
                await self.publish()
                self.pushSessionIfChanged()
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }

    private func publish() async {
        guard let events else { return }
        let snapshot = await snapshot()
        guard snapshot != lastSnapshot else { return }
        lastSnapshot = snapshot
        // Flutter 还没注册接收方时会返回错误，忽略：Flutter 启动时会主动调用 snapshot()
        try? await events.onSnapshot(snapshot: snapshot)
    }
}

// MARK: - 与生成类型的转换

extension BackupSnapshot {
    init(status: BackupEngine.Status, summary: BackupSummary, uploads: [PendingUpload]) {
        let phase: BackupPhase
        var pauseReason: String?
        var currentItem: String?
        switch status.phase {
        case .idle: phase = .idle
        case .scanning: phase = .scanning
        case .checking: phase = .checking
        case .exporting(let name):
            phase = .exporting
            currentItem = name
        case .waitingForUploads: phase = .uploading
        case .paused(let reason):
            phase = .paused
            pauseReason = reason
        }
        self.init(
            phase: phase, isRunning: status.isRunning, pauseReason: pauseReason, lastError: status.lastError,
            currentItem: currentItem,
            counts: BackupCounts(
                total: Int64(summary.total), done: Int64(summary.done), skipped: Int64(summary.skipped),
                pending: Int64(summary.pending), inFlight: Int64(summary.inFlight), failed: Int64(summary.failed),
                notSelected: Int64(summary.notSelected), selected: Int64(summary.selected), doneBytes: summary.doneBytes),
            uploads: uploads.map { upload in
                let progress = upload.progress
                return UploadProgress(
                    id: upload.id, title: upload.label, chunksDone: Int64(progress.done),
                    chunksTotal: Int64(progress.total), bytes: upload.bytes, localIdentifier: upload.localIdentifier)
            },
            lastScan: status.lastScan.map {
                ScanCounts(added: Int64($0.added), modified: Int64($0.modified), removed: Int64($0.removed))
            },
            finishedAtMs: status.finishedAt.map { Int64($0.timeIntervalSince1970 * 1000) })
    }
}

extension BackupSettings {
    var native: BackupSettingsData {
        BackupSettingsData(
            autoBackup: autoBackup, wifiOnly: wifiOnly, chargingOnly: chargingOnly, pauseOnLowPower: pauseOnLowPower,
            keepScreenOn: keepScreenOn, scope: BackupScopeData(allPhotos: scope.allPhotos, albumIds: scope.albumIDs))
    }

    init(_ data: BackupSettingsData) {
        self.init()
        autoBackup = data.autoBackup
        wifiOnly = data.wifiOnly
        chargingOnly = data.chargingOnly
        pauseOnLowPower = data.pauseOnLowPower
        keepScreenOn = data.keepScreenOn
        scope = BackupScope(allPhotos: data.scope.allPhotos, albumIDs: data.scope.albumIds)
    }
}

extension PHAuthorizationStatus {
    var native: PhotoAuthorization {
        switch self {
        case .notDetermined: .notDetermined
        case .restricted: .restricted
        case .denied: .denied
        case .authorized: .authorized
        case .limited: .limited
        @unknown default: .denied
        }
    }

    var text: String {
        switch self {
        case .notDetermined: "未授权"
        case .restricted: "受限制"
        case .denied: "已拒绝"
        case .authorized: "所有照片"
        case .limited: "部分照片"
        @unknown default: "未知"
        }
    }
}
