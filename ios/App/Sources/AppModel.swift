import Foundation
import Observation
import Photos
import PhotoNestAPI
import PhotoNestBackup
import UIKit

/// 界面的状态与操作。备份本身由 AppServices 中的引擎完成，这里定时读取进度。
@MainActor
@Observable
final class AppModel {
    enum Session { case loading, loggedOut, loggedIn }

    var session: Session = .loading
    var activeAddress: String?
    var serverReachable = true
    var username = UserDefaults.standard.string(forKey: "account.username") ?? ""

    var authorization = PhotoKitLibrary.authorizationStatus()
    var summary = BackupSummary()
    var engine = BackupEngine.Status()
    var uploads: [PendingUpload] = []
    var failed: [BackupItem] = []

    var settings: BackupSettings {
        didSet {
            services.settings.value = settings
            services.uploader.setAllowsCellular(!settings.wifiOnly)
            updateIdleTimer()
        }
    }

    let services = AppServices.shared

    init() {
        settings = AppServices.shared.settings.value
    }

    var isAuthorized: Bool { authorization == .authorized || authorization == .limited }

    // MARK: - 启动与登录

    func launch() async {
        guard ConnectionStore.hasCredentials else {
            session = .loggedOut
            return
        }
        session = .loggedIn
        activeAddress = ConnectionStore.activeAddress
        await becameActive()
    }

    /// 回到前台：重新选地址（在家用内网，出门用外网），按设置自动开始备份
    func becameActive() async {
        guard session == .loggedIn else { return }
        authorization = PhotoKitLibrary.authorizationStatus()
        let address = await services.connections.selectReachable()
        serverReachable = address != nil
        if let address { activeAddress = address }
        await refresh()
        if settings.autoBackup, isAuthorized, serverReachable { startBackup() }
    }

    func login(lan: String, wan: String, username: String, password: String) async throws {
        let address = try await services.connections.login(
            addresses: .init(lan: lan, wan: wan), username: username, password: password, device: Self.deviceInfo())
        UserDefaults.standard.set(username, forKey: "account.username")
        self.username = username
        activeAddress = address
        serverReachable = true
        session = .loggedIn
        await services.log.write("已登录 \(username)（\(address)）")
    }

    func logout() async {
        await services.engine.stop()
        await services.coordinator.cancelAll()
        await services.connections.logout()
        // 换账号或服务器后，本地记录不再准确，下次登录重新与服务端核对（L2 云标识很快）
        try? services.store.removeAll()
        summary = BackupSummary()
        session = .loggedOut
        await services.log.write("已退出登录")
    }

    private static func deviceInfo() -> Components.Schemas.DeviceInfoRequest {
        var system = utsname()
        uname(&system)
        let model = withUnsafeBytes(of: &system.machine) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        return .init(
            name: UIDevice.current.name, model: model, osVersion: UIDevice.current.systemVersion, appVersion: version)
    }

    // MARK: - 备份

    func requestAuthorization() async {
        authorization = await PhotoKitLibrary.requestAuthorization()
        await services.log.write("相册权限：\(authorization.text)")
        if isAuthorized { startBackup() }
    }

    func startBackup() {
        guard isAuthorized else { return }
        let engine = services.engine
        updateIdleTimer(running: true)
        Task {
            await engine.start()
            await self.refresh()
            self.updateIdleTimer()
        }
    }

    func stopBackup() {
        let engine = services.engine
        Task { await engine.stop() }
    }

    func retryFailed() {
        _ = try? services.store.retryAllFailed(now: Date())
        startBackup()
    }

    /// 定时调用：读取进度
    func refresh() async {
        if let summary = try? services.store.summary() { self.summary = summary }
        engine = await services.engine.status
        uploads = await services.coordinator.activeUploads()
        failed = (try? services.store.failedItems(limit: 200)) ?? []
    }

    /// 清空本地备份记录，下次备份时重新与服务端核对
    func resetLocalRecords() async {
        await services.engine.stop()
        await services.coordinator.cancelAll()
        try? services.store.removeAll()
        await services.log.write("已清空本地备份记录")
        await refresh()
    }

    private func updateIdleTimer(running: Bool? = nil) {
        let isRunning = running ?? engine.isRunning
        UIApplication.shared.isIdleTimerDisabled = settings.keepScreenOn && isRunning
    }

    // MARK: - 显示

    var phaseText: String {
        switch engine.phase {
        case .idle:
            if summary.total > 0, summary.remaining == 0 { return "全部照片已备份" }
            if !uploads.isEmpty { return "正在后台上传" }
            return engine.finishedAt == nil ? "尚未开始备份" : "备份已停止"
        case .scanning: return "正在扫描相册…"
        case .checking: return "正在与服务器核对…"
        case .exporting(let name): return "正在准备 \(name)"
        case .waitingForUploads: return "正在上传…"
        case .paused(let reason): return reason
        }
    }
}

extension PHAuthorizationStatus {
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
