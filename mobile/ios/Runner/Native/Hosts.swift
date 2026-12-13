import Flutter
import Foundation
import Photos
import PhotosUI  // presentLimitedLibraryPicker 在 PhotosUI 中
import PhotoNestAPI
import PhotoNestBackup
import PhotoNestCore
import UIKit

// 原生接口的实现（文档 07 第 4 节）。Pigeon 生成的代码在主线程调用同步方法、在 @MainActor 的 Task 中调用
// 异步方法，这里转给 AppController。

/// 把原生错误转成带 code 的 NativeError，Dart 侧按 code 处理
private func nativeError(_ error: any Error) -> NativeError {
    if let error = error as? NativeError { return error }
    let code: String
    switch error {
    case LoginError.badAddress: code = "bad_address"
    case LoginError.unreachable: code = "unreachable"
    case ConnectionError.invalidCredentials: code = "invalid_credentials"
    case ConnectionError.loginLocked: code = "login_locked"
    case ConnectionError.notLoggedIn: code = "not_logged_in"
    default: code = "internal"
    }
    return NativeError(code: code, message: error.localizedDescription, details: nil)
}

final class SessionHost: SessionApi {
    private let controller: AppController

    init(controller: AppController) { self.controller = controller }

    func current() throws -> SessionInfo? {
        MainActor.assumeIsolated { controller.session() }
    }

    func login(request: LoginRequest) async throws -> SessionInfo {
        do {
            return try await controller.login(request)
        } catch {
            throw nativeError(error)
        }
    }

    func logout() async throws {
        await controller.logout()
    }

    func accessToken(forceRefresh: Bool) async throws -> String {
        guard let connection = await AppServices.shared.connections.current() else {
            throw NativeError(code: "not_logged_in", message: "还没有登录", details: nil)
        }
        do {
            return forceRefresh ? try await connection.refresh().access : try await connection.accessToken()
        } catch {
            // Refresh Token 失效时 ServerConnection 已清除凭据
            await controller.pushSessionIfChanged()
            throw nativeError(error)
        }
    }
}

final class BackupHost: BackupApi {
    private let controller: AppController

    init(controller: AppController) { self.controller = controller }

    func snapshot() async throws -> BackupSnapshot {
        await controller.snapshot()
    }

    func start() throws {
        MainActor.assumeIsolated { controller.startBackup() }
    }

    func stop() throws {
        MainActor.assumeIsolated { controller.stopBackup() }
    }

    func settings() throws -> BackupSettingsData {
        MainActor.assumeIsolated { controller.settings.native }
    }

    func updateSettings(settings: BackupSettingsData) throws {
        MainActor.assumeIsolated { controller.update(settings: BackupSettings(settings)) }
    }

    func failedItems(limit: Int64) async throws -> [FailedItem] {
        let items = (try? AppServices.shared.store.failedItems(limit: Int(limit))) ?? []
        return items.map {
            FailedItem(
                localIdentifier: $0.localIdentifier, title: $0.title, error: $0.lastError, failures: Int64($0.failures),
                retryAtMs: $0.retryAt.map { Int64($0.timeIntervalSince1970 * 1000) })
        }
    }

    func retryFailed() async throws -> Int64 {
        Int64(await controller.retryFailed())
    }

    func resetLocalRecords() async throws {
        await controller.resetLocalRecords()
    }

    func items(offset: Int64, limit: Int64, notBackedUp: Bool) async throws -> GridPage {
        let store = AppServices.shared.store
        let total = (try? store.count(notBackedUp: notBackedUp)) ?? 0
        let rows = (try? store.page(offset: Int(offset), limit: Int(limit), notBackedUp: notBackedUp)) ?? []
        let auto = AppServices.shared.settings.value.autoBackup
        return GridPage(total: Int64(total), items: rows.map { GridItem($0, autoBackup: auto) })
    }

    func days(notBackedUp: Bool) async throws -> [DayCount] {
        let days = (try? AppServices.shared.store.days(notBackedUp: notBackedUp)) ?? []
        return days.map { DayCount(day: $0.day, count: Int64($0.count)) }
    }

    func backUp(ids: [String], albumId: String?) async throws -> Int64 {
        Int64(await controller.backUp(ids, albumID: albumId))
    }

    func cancel(ids: [String], albumId: String?) async throws -> Int64 {
        Int64(await controller.cancel(ids, albumID: albumId))
    }

    func albumPending(albumId: String) async throws -> [GridItem] {
        let auto = AppServices.shared.settings.value.autoBackup
        return ((try? AppServices.shared.store.pendingItems(albumID: albumId)) ?? []).map { GridItem($0, autoBackup: auto) }
    }
}

final class CloudHost: CloudApi {
    func albums() async throws -> [CloudAlbum] {
        do {
            let albums = try await connection().albums()
            let local = localIDs(albums.compactMap { $0.cover?.value1.id })
            return albums.map { CloudAlbum($0, coverLocalIdentifier: $0.cover.flatMap { local[$0.value1.id] }) }
        } catch {
            throw nativeError(error)
        }
    }

    func albumAssets(albumId: String, cursor: String?) async throws -> CloudAssetPage {
        let page: Components.Schemas.AssetPage?
        do {
            page = try await connection().albumAssets(albumId, cursor: cursor)
        } catch {
            throw nativeError(error)
        }
        guard let page else { throw NativeError(code: "not_found", message: "相册已不存在", details: nil) }
        return cloudPage(page)
    }

    func libraryBuckets() async throws -> [CloudBucket] {
        do {
            return try await connection().monthBuckets().compactMap { bucket in
                // date 是当月 1 日：YYYY-MM-01
                let parts = bucket.date.split(separator: "-").compactMap { Int64($0) }
                guard parts.count >= 2 else { return nil }
                return CloudBucket(year: parts[0], month: parts[1], count: Int64(bucket.count))
            }
        } catch {
            throw nativeError(error)
        }
    }

    func libraryAssets(cursor: String?) async throws -> CloudAssetPage {
        do {
            return cloudPage(try await connection().assets(cursor: cursor))
        } catch {
            throw nativeError(error)
        }
    }

    private func cloudPage(_ page: Components.Schemas.AssetPage) -> CloudAssetPage {
        let local = localIDs(page.results.map(\.id))
        return CloudAssetPage(
            items: page.results.map { asset in
                CloudAsset(asset, localIdentifier: local[asset.id])
            },
            nextCursor: page.nextCursor)
    }

    func addAssets(albumId: String, assetIds: [String]) async throws -> Int64 {
        let added: Bool
        do {
            added = try await connection().addToAlbum(albumId, assetIDs: assetIds)
        } catch {
            throw nativeError(error)
        }
        guard added else { throw NativeError(code: "not_found", message: "相册或照片已不存在", details: nil) }
        await AppServices.shared.log.write("加入相册 \(assetIds.count) 项")
        return Int64(assetIds.count)
    }

    func removeAssets(albumId: String, assetIds: [String]) async throws -> Int64 {
        let removed: Bool
        do {
            removed = try await connection().removeFromAlbum(albumId, assetIDs: assetIds)
        } catch {
            throw nativeError(error)
        }
        guard removed else { throw NativeError(code: "not_found", message: "相册已不存在", details: nil) }
        do {
            try AppServices.shared.store.leaveAlbum(albumId, assetIDs: assetIds, now: Date())
            await AppServices.shared.log.write("从相册移除 \(assetIds.count) 项")
            return Int64(assetIds.count)
        } catch {
            throw nativeError(error)
        }
    }

    func assetDetail(assetId: String) async throws -> AssetDetailData {
        let detail: Components.Schemas.AssetDetail?
        do {
            detail = try await connection().assetDetail(assetId)
        } catch {
            throw nativeError(error)
        }
        guard let detail else { throw NativeError(code: "not_found", message: "照片已不存在", details: nil) }
        return AssetDetailData(detail)
    }

    func setFavorite(assetIds: [String], favorite: Bool) async throws -> Int64 {
        try await batch(favorite ? .favorite : .unfavorite, assetIds, log: favorite ? "收藏" : "取消收藏")
    }

    func deleteAssets(assetIds: [String]) async throws -> Int64 {
        try await batch(.delete, assetIds, log: "删除")
    }

    func restoreAssets(assetIds: [String]) async throws -> Int64 {
        try await batch(.restore, assetIds, log: "恢复")
    }

    private func batch(_ action: Components.Schemas.BatchActionEnum, _ ids: [String], log: String) async throws -> Int64 {
        let updated: Int?
        do {
            updated = try await connection().batch(action, assetIDs: ids)
        } catch {
            throw nativeError(error)
        }
        guard let updated else { throw NativeError(code: "not_found", message: "照片已不存在", details: nil) }
        await AppServices.shared.log.write("\(log) \(ids.count) 项")
        return Int64(updated)
    }

    func cacheDirectory() throws -> String {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let directory = caches.appendingPathComponent("PhotoNest/images", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.path
    }

    private func localIDs(_ assetIDs: [String]) -> [String: String] {
        (try? AppServices.shared.store.localIdentifiers(forAssetIDs: assetIDs)) ?? [:]
    }

    func createAlbum(title: String) async throws -> CloudAlbum {
        do {
            return CloudAlbum(try await connection().createAlbum(title: title), coverLocalIdentifier: nil)
        } catch {
            throw nativeError(error)
        }
    }

    func renameAlbum(albumId: String, title: String) async throws -> CloudAlbum {
        let album: Components.Schemas.Album?
        do {
            album = try await connection().renameAlbum(albumId, title: title)
        } catch {
            throw nativeError(error)
        }
        guard let album else { throw NativeError(code: "not_found", message: "相册已不存在", details: nil) }
        return CloudAlbum(album, coverLocalIdentifier: nil)
    }

    func deleteAlbum(albumId: String) async throws {
        do {
            _ = try await connection().deleteAlbum(albumId)
        } catch {
            throw nativeError(error)
        }
        try? AppServices.shared.store.forgetAlbum(albumId)
        await AppServices.shared.log.write("删除相册")
    }

    func albumAssetIds(albumId: String) async throws -> [String] {
        let ids: [String]?
        do {
            ids = try await connection().albumAssetIDs(albumId)
        } catch {
            throw nativeError(error)
        }
        guard let ids else { throw NativeError(code: "not_found", message: "相册已不存在", details: nil) }
        return ids
    }

    private func connection() async throws -> ServerConnection {
        guard let connection = await AppServices.shared.connections.current() else {
            throw ConnectionError.notLoggedIn
        }
        return connection
    }
}

extension CloudAsset {
    init(_ asset: Components.Schemas.AssetListItem, localIdentifier: String?) {
        let urls = asset.urls.value1
        self.init(
            id: asset.id, mediaType: asset._type.value1.rawValue,
            takenAtMs: Int64(asset.takenAt.timeIntervalSince1970 * 1000), durationMs: asset.durationMs.map(Int64.init),
            thumbUrl: urls.thumb, previewUrl: urls.preview, liveUrl: urls.live, thumbhash: asset.thumbhash,
            width: asset.width.map(Int64.init), height: asset.height.map(Int64.init), isFavorite: asset.isFavorite,
            subtypes: asset.subtypes, localIdentifier: localIdentifier)
    }
}

extension AssetDetailData {
    init(_ d: Components.Schemas.AssetDetail) {
        func number(_ key: String) -> Double? { d.exif.number(key) }
        let original = d.files.first { $0.role == "original" }
        self.init(
            id: d.id, filename: d.originalFilename, fileSize: original.map { Int64($0.size) },
            takenAtMs: Int64(d.takenAt.timeIntervalSince1970 * 1000), tzOffsetMinutes: d.takenTzOffset.map(Int64.init),
            cameraMake: d.cameraMake, cameraModel: d.cameraModel, lensModel: d.lensModel,
            fNumber: number("FNumber"), exposureTime: number("ExposureTime"), iso: number("ISO").map { Int64($0) },
            focalLength: number("FocalLength"), focalLength35: number("FocalLengthIn35mmFormat"),
            width: d.width.map(Int64.init), height: d.height.map(Int64.init),
            latitude: d.location?.value1.lat, longitude: d.location?.value1.lon,
            albums: d.albums.map { AlbumRefData(id: $0.id, title: $0.title) }, note: d.description,
            isFavorite: d.isFavorite)
    }
}

extension CloudAlbum {
    init(_ album: Components.Schemas.Album, coverLocalIdentifier: String?) {
        self.init(
            id: album.id, title: album.title, assetCount: Int64(album.assetCount),
            coverUrl: album.cover?.value1.urls.thumb, coverAssetId: album.cover?.value1.id,
            coverLocalIdentifier: coverLocalIdentifier)
    }
}

extension GridItem {
    /// `autoBackup`：开着自动备份时范围内没传的显示为“等待上传”
    init(_ item: BackupItem, autoBackup: Bool) {
        let state: ItemBackupState
        switch item.state {
        case .pending: state = item.isSelected(autoBackup: autoBackup) ? .queued : .notSelected
        case .checking, .exporting, .uploading: state = .inFlight
        case .done: state = .done
        case .failed: state = .failed
        case .skipped: state = .skipped
        }
        self.init(
            id: item.localIdentifier, mediaType: item.mediaType,
            createdAtMs: item.createdAt.map { Int64($0.timeIntervalSince1970 * 1000) },
            isLive: item.mediaType == "live_photo" || item.subtypeList.contains("live"), state: state,
            error: item.state == .failed ? item.lastError : nil, serverAssetId: item.serverAssetID,
            pendingAlbumIds: item.albumIDList, joinedAlbumIds: item.joinedAlbumIDList)
    }
}

final class LibraryHost: LibraryApi {
    private let controller: AppController

    init(controller: AppController) { self.controller = controller }

    func authorization() throws -> PhotoAuthorization {
        MainActor.assumeIsolated {
            controller.refreshAuthorization()
            return PhotoKitLibrary.authorizationStatus().native
        }
    }

    func requestAuthorization() async throws -> PhotoAuthorization {
        await controller.requestAuthorization().native
    }

    func presentLimitedPicker() throws {
        MainActor.assumeIsolated {
            let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
            guard let root = scene?.keyWindow?.rootViewController else { return }
            PHPhotoLibrary.shared().presentLimitedLibraryPicker(from: root)
        }
    }

    func openSettings() throws {
        MainActor.assumeIsolated {
            guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
            UIApplication.shared.open(url)
        }
    }

    func albums() async throws -> [AlbumInfo] {
        // PhotoKit 的查询是同步的，相簿多时不要卡住主线程
        let albums = await Task.detached { PhotoKitLibrary.albums() }.value
        return albums.map {
            AlbumInfo(id: $0.id, title: $0.title, count: Int64($0.count), coverId: $0.coverID, isSmart: $0.isSmart)
        }
    }

    func thumbnail(localIdentifier: String, side: Int64) async throws -> FlutterStandardTypedData? {
        let image = await PhotoKitLibrary.thumbnail(for: localIdentifier, side: CGFloat(side))
        return image?.jpegData(compressionQuality: 0.8).map { FlutterStandardTypedData(bytes: $0) }
    }

    func image(localIdentifier: String, maxSide: Int64) async throws -> FlutterStandardTypedData? {
        let image = await PhotoKitLibrary.image(for: localIdentifier, maxSide: CGFloat(maxSide))
        return image?.jpegData(compressionQuality: 0.9).map { FlutterStandardTypedData(bytes: $0) }
    }
}

/// 界面偏好：存在 UserDefaults，键加前缀与原生自己的分开
final class PreferencesHost: PreferencesApi {
    func intValue(key: String) throws -> Int64? {
        (UserDefaults.standard.object(forKey: "ui.\(key)") as? NSNumber).map { $0.int64Value }
    }

    func setIntValue(key: String, value: Int64) throws {
        UserDefaults.standard.set(NSNumber(value: value), forKey: "ui.\(key)")
    }
}

final class DiagnosticsHost: DiagnosticsApi {
    static let version: String = {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(short) (\(build))"
    }()

    private let log: EventLog

    init(log: EventLog) { self.log = log }

    func logText() async throws -> String { await log.contents() }

    func logFilePath() throws -> String { log.fileURL.path }

    func clearLog() async throws { await log.clear() }

    func appVersion() throws -> String { Self.version }

    func shareLog() async throws {
        let url = log.fileURL
        await MainActor.run {
            let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
            guard var top = scene?.keyWindow?.rootViewController else { return }
            while let presented = top.presentedViewController { top = presented }
            let sheet = UIActivityViewController(activityItems: [url], applicationActivities: nil)
            // iPad 上是弹出框，需要指定位置
            sheet.popoverPresentationController?.sourceView = top.view
            sheet.popoverPresentationController?.sourceRect = CGRect(
                x: top.view.bounds.midX, y: top.view.bounds.midY, width: 0, height: 0)
            sheet.popoverPresentationController?.permittedArrowDirections = []
            top.present(sheet, animated: true)
        }
    }
}
