import Foundation
import Observation
import Photos
import PhotoNestAPI
import PhotoNestBackup
import UIKit

/// 验证页面的状态与操作（PhotoKit 导出、后台上传）。结果同时写进诊断日志。
@MainActor
@Observable
final class SpikeModel {
    var address = ConnectionStore.savedAddress ?? "http://192.168.1.10:8080"
    var username = "ios"
    var password = ""
    var serverStatus = "未检查"
    var loggedIn = false

    var authorization = PhotoLibraryProbe.authorizationStatus()
    var counts: LibraryCounts?
    var exportLimit = 10
    var exported: [ExportedAsset] = []

    var uploads: [PendingUpload] = []
    var pendingTasks = 0

    /// 正在进行的操作（显示进度，防止重复点击）
    var busy: String?
    var lastError: String?
    var logText = ""

    let services = AppServices.shared

    private var probe: PhotoLibraryProbe {
        PhotoLibraryProbe(exportDirectory: services.exportDirectory, log: services.log)
    }

    func onAppear() async {
        if let connection = await services.connections.current() {
            loggedIn = await connection.isLoggedIn
        }
        if authorization == .authorized || authorization == .limited {
            counts = probe.counts()
        }
        await refreshUploads()
    }

    // MARK: - 服务器

    func checkServer() async {
        await perform("检查服务器") {
            let connection = try await services.connections.configure(address: address.trimmed)
            serverStatus = try await connection.ping()
            loggedIn = await connection.isLoggedIn
            await services.log.write("服务器 \(address.trimmed)：\(serverStatus)")
        }
    }

    func login() async {
        await perform("登录") {
            let connection = try await services.connections.configure(address: address.trimmed)
            try await connection.login(
                username: username.trimmed, password: password, device: Self.deviceInfo())
            password = ""
            loggedIn = true
            let device = await connection.deviceID ?? "?"
            await services.log.write("已登录 \(username.trimmed)，设备 \(device)")
        }
    }

    func logout() async {
        await services.connections.current()?.logout()
        loggedIn = false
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
            name: UIDevice.current.name, model: model, osVersion: UIDevice.current.systemVersion,
            appVersion: version)
    }

    // MARK: - 相册

    func requestPhotos() async {
        authorization = await PhotoLibraryProbe.requestAuthorization()
        await services.log.write("相册权限：\(authorization.text)")
        if authorization == .authorized || authorization == .limited {
            counts = probe.counts()
            if let counts {
                await services.log.write("相册：照片 \(counts.photos)（其中实况 \(counts.livePhotos)），视频 \(counts.videos)")
            }
        }
    }

    func export(videosOnly: Bool) async {
        let probe = probe
        let limit = exportLimit
        await perform(videosOnly ? "导出视频" : "导出照片") {
            exported = await probe.exportRecent(limit: limit, videosOnly: videosOnly)
        }
    }

    // MARK: - 上传

    func uploadAll() async {
        await perform("上传") {
            for asset in exported where asset.error == nil {
                try await upload(asset)
            }
        }
        await refreshUploads()
    }

    private func upload(_ asset: ExportedAsset) async throws {
        guard let connection = await services.connections.current(), await connection.isLoggedIn else {
            throw ConnectionError.notLoggedIn
        }
        guard let original = asset.files.first(where: { $0.role == "original" }) else { return }
        let existing = try await connection.check(sha256ByKey: ["original": original.sha256])["original"]
        if existing == .exists || existing == .deleted {
            await services.log.write("\(asset.title)：服务器上已有（\(existing?.rawValue ?? "")），跳过")
            return
        }
        let files = asset.files.compactMap { file -> Components.Schemas.UploadFileSpecRequest? in
            guard let role = Components.Schemas.FileRoleEnum(rawValue: file.role) else { return nil }
            return .init(
                role: role, sha256: file.sha256, size: file.size, filename: file.filename, mimeType: file.mimeType)
        }
        let request = Components.Schemas.UploadCreateRequest(
            _type: Components.Schemas.AssetTypeEnum(rawValue: asset.type) ?? .photo,
            files: files,
            meta: .init(localIdentifier: asset.localIdentifier, createdAt: asset.createdAt?.ISO8601Format()))
        let session = try await connection.createUpload(request)
        try await services.uploader.enqueue(
            session: session,
            files: asset.files.map { BackgroundUploader.SourceFile(role: $0.role, url: $0.url, size: $0.size) },
            label: asset.title, connection: connection)
    }

    func refreshUploads() async {
        uploads = await services.book.all()
        pendingTasks = await services.uploader.pendingTaskCount()
    }

    /// 取消排队的分片、清空上传记录与导出的文件
    func reset() async {
        await services.uploader.cancelAll()
        await services.book.removeAll()
        try? FileManager.default.removeItem(at: services.exportDirectory)
        try? FileManager.default.removeItem(at: services.uploader.chunkDirectory)
        exported = []
        await services.log.write("已清空上传记录与导出文件")
        await refreshUploads()
    }

    // MARK: - 日志

    func loadLog() async {
        logText = await services.log.contents()
    }

    func clearLog() async {
        await services.log.clear()
        logText = ""
    }

    func note(_ message: String) {
        let log = services.log
        Task { await log.write(message) }
    }

    private func perform(_ title: String, _ body: () async throws -> Void) async {
        guard busy == nil else { return }
        busy = title
        lastError = nil
        defer { busy = nil }
        do {
            try await body()
        } catch {
            lastError = "\(title)失败：\(error.localizedDescription)"
            await services.log.write(lastError ?? "")
        }
    }
}

extension PHAuthorizationStatus {
    var text: String {
        switch self {
        case .notDetermined: "未请求"
        case .restricted: "受限制"
        case .denied: "已拒绝"
        case .authorized: "全部照片"
        case .limited: "部分照片"
        @unknown default: "未知"
        }
    }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
