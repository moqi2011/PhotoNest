import CryptoKit
import Foundation
import Photos
import PhotoNestBackup
import PhotoNestCore
import UIKit
import UniformTypeIdentifiers

/// 备份引擎用的相册（PhotoKit 实现）。PhotoKit 对象只在方法内部使用，对外只交出值类型。
struct PhotoKitLibrary: PhotoLibrary {
    let log: EventLog

    static func authorizationStatus() -> PHAuthorizationStatus {
        PHPhotoLibrary.authorizationStatus(for: .readWrite)
    }

    static func requestAuthorization() async -> PHAuthorizationStatus {
        await PHPhotoLibrary.requestAuthorization(for: .readWrite)
    }

    // MARK: - 扫描

    /// 列出全部照片（手动加入相册时可以选范围外的），标出在自动备份范围内的。
    // 写全模块名：Runner 里还能看到另一个同名的 LibraryItem（Xcode 报 ambiguous for type lookup）
    func items(scope: BackupScope) async throws -> [PhotoNestBackup.LibraryItem] {
        // 范围是相簿时，先收集选中相簿里的照片；一张照片在多个相簿里只算一次，已删除的相簿取不到，直接跳过
        var inScope = Set<String>()
        if !scope.allPhotos, !scope.albumIDs.isEmpty {
            let collections = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: scope.albumIDs, options: nil)
            collections.enumerateObjects { collection, _, _ in
                PHAsset.fetchAssets(in: collection, options: Self.assetOptions()).enumerateObjects { asset, _, _ in
                    inScope.insert(asset.localIdentifier)
                }
            }
        }
        var items: [PhotoNestBackup.LibraryItem] = []
        PHAsset.fetchAssets(with: Self.assetOptions()).enumerateObjects { asset, _, _ in
            guard asset.mediaType == .image || asset.mediaType == .video else { return }
            items.append(
                PhotoNestBackup.LibraryItem(
                    localIdentifier: asset.localIdentifier, mediaType: Self.mediaType(of: asset),
                    createdAt: asset.creationDate, modificationDate: asset.modificationDate,
                    isFavorite: asset.isFavorite, subtypes: Self.subtypes(of: asset),
                    inScope: scope.allPhotos || inScope.contains(asset.localIdentifier)))
        }
        return items
    }

    private static func assetOptions() -> PHFetchOptions {
        let options = PHFetchOptions()
        options.includeHiddenAssets = false
        return options
    }

    // MARK: - 相簿（备份范围的选择界面）

    struct Album: Identifiable, Sendable {
        var id: String
        var title: String
        var count: Int
        /// 封面（最新的一张）
        var coverID: String?
        var isSmart: Bool
    }

    /// 可选的相簿：常用的系统分类在前，然后是用户建的相簿（含文件夹里的），只列出有照片的。
    /// iCloud 共享相簿里只有压缩过的版本，不列出。
    static func albums() -> [Album] {
        let smartSubtypes: [PHAssetCollectionSubtype] = [
            .smartAlbumFavorites, .smartAlbumVideos, .smartAlbumLivePhotos, .smartAlbumDepthEffect,
            .smartAlbumSelfPortraits, .smartAlbumPanoramas, .smartAlbumSlomoVideos, .smartAlbumTimelapses,
            .smartAlbumBursts, .smartAlbumScreenshots,
        ]
        var smart: [Album] = []
        for subtype in smartSubtypes {
            let result = PHAssetCollection.fetchAssetCollections(with: .smartAlbum, subtype: subtype, options: nil)
            result.enumerateObjects { collection, _, _ in
                if let album = album(collection, smart: true) { smart.append(album) }
            }
        }
        var mine: [Album] = []
        let user = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: nil)
        user.enumerateObjects { collection, _, _ in
            if let album = album(collection, smart: false) { mine.append(album) }
        }
        mine.sort { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        return smart + mine
    }

    private static func album(_ collection: PHAssetCollection, smart: Bool) -> Album? {
        let options = assetOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        let assets = PHAsset.fetchAssets(in: collection, options: options)
        guard assets.count > 0 else { return nil }
        return Album(
            id: collection.localIdentifier, title: collection.localizedTitle ?? "未命名相簿", count: assets.count,
            coverID: assets.firstObject?.localIdentifier, isSmart: smart)
    }

    /// 相簿封面的小图（本机没有时不下载，返回 nil）
    static func thumbnail(for localIdentifier: String, side: CGFloat) async -> UIImage? {
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [localIdentifier], options: nil).firstObject else {
            return nil
        }
        let options = PHImageRequestOptions()
        // 只回调一次（opportunistic 会先给低清再给高清，回调两次）
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = false
        let size = CGSize(width: side, height: side)
        return await withCheckedContinuation { continuation in
            PHImageManager.default().requestImage(
                for: asset, targetSize: size, contentMode: .aspectFill, options: options
            ) { image, _ in
                continuation.resume(returning: image)
            }
        }
    }

    /// 大图：长边不超过 maxSide，不裁剪；本机没有原图时不从 iCloud 下载（大图改用服务端的）
    static func image(for localIdentifier: String, maxSide: CGFloat) async -> UIImage? {
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [localIdentifier], options: nil).firstObject else {
            return nil
        }
        let options = PHImageRequestOptions()
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .exact
        options.isNetworkAccessAllowed = false
        let size = CGSize(width: maxSide, height: maxSide)
        return await withCheckedContinuation { continuation in
            PHImageManager.default().requestImage(
                for: asset, targetSize: size, contentMode: .aspectFit, options: options
            ) { image, info in
                // 本机只有低清版本（原图在 iCloud）时 degraded，当作没有
                let degraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
                continuation.resume(returning: degraded ? nil : image)
            }
        }
    }

    func cloudIdentifiers(for localIdentifiers: [String]) async -> [String: String] {
        guard !localIdentifiers.isEmpty else { return [:] }
        var result: [String: String] = [:]
        for (localID, mapping) in PHPhotoLibrary.shared().cloudIdentifierMappings(forLocalIdentifiers: localIdentifiers) {
            if case .success(let cloud) = mapping { result[localID] = cloud.stringValue }
        }
        return result
    }

    /// 相册里的数量（备份页显示）
    static func counts() -> (photos: Int, videos: Int) {
        (PHAsset.fetchAssets(with: .image, options: nil).count, PHAsset.fetchAssets(with: .video, options: nil).count)
    }

    static func mediaType(of asset: PHAsset) -> String {
        if asset.mediaType == .video { return "video" }
        return asset.mediaSubtypes.contains(.photoLive) ? "live_photo" : "photo"
    }

    static func subtypes(of asset: PHAsset) -> [String] {
        let s = asset.mediaSubtypes
        var result: [String] = []
        if s.contains(.photoLive) { result.append("live") }
        if s.contains(.photoScreenshot) { result.append("screenshot") }
        if s.contains(.photoPanorama) { result.append("panorama") }
        if s.contains(.photoHDR) { result.append("hdr") }
        if s.contains(.photoDepthEffect) { result.append("portrait") }
        if s.contains(.videoHighFrameRate) { result.append("slomo") }
        if s.contains(.videoTimelapse) { result.append("timelapse") }
        if s.contains(.videoCinematic) { result.append("cinematic") }
        if asset.burstIdentifier != nil { result.append("burst") }
        return result
    }

    // MARK: - 导出

    func export(_ localIdentifier: String, to directory: URL) async throws -> ExportedAsset {
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [localIdentifier], options: nil).firstObject else {
            throw CocoaError(.fileNoSuchFile, userInfo: [NSLocalizedDescriptionKey: "照片已从相册删除"])
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let resources = PHAssetResource.assetResources(for: asset)
        var exported: [ExportedResource] = []
        // 只导出原始资源：照片/视频本身与 Live Photo 的配对视频（编辑后的版本是 B-11，后续处理）
        for resource in resources {
            guard let role = Self.role(of: resource.type), !exported.contains(where: { $0.role == role }) else { continue }
            exported.append(try await export(resource, role: role, into: directory))
        }
        var mediaType = Self.mediaType(of: asset)
        if mediaType == "live_photo", !exported.contains(where: { $0.role == "live_video" }) {
            // 实况照片取不到配对视频时按普通照片上传
            mediaType = "photo"
            await log.write("\(exported.first?.filename ?? localIdentifier)：没有配对视频，按普通照片备份")
        }
        return ExportedAsset(mediaType: mediaType, resources: exported)
    }

    private func export(_ resource: PHAssetResource, role: String, into directory: URL) async throws -> ExportedResource {
        let start = ContinuousClock.now
        let url = directory.appendingPathComponent("\(role)-\(resource.originalFilename)")
        // 先只读本机；本机没有（iCloud 优化存储）时允许下载
        var fromICloud = false
        do {
            try await write(resource, to: url, network: false)
        } catch {
            fromICloud = true
            try await write(resource, to: url, network: true)
        }
        let (size, sha) = try Self.hash(url)
        let elapsed = ContinuousClock.now - start
        await log.write(
            "导出 \(resource.originalFilename)（\(size >> 10) KiB，\(elapsed.formatted(.units(allowed: [.seconds, .milliseconds], width: .narrow)))\(fromICloud ? "，从 iCloud 下载" : "")）")
        return ExportedResource(
            role: role, url: url, size: size, sha256: sha, filename: resource.originalFilename,
            mimeType: UTType(resource.uniformTypeIdentifier)?.preferredMIMEType, fromICloud: fromICloud)
    }

    private func write(_ resource: PHAssetResource, to url: URL, network: Bool) async throws {
        try? FileManager.default.removeItem(at: url)
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = network
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            PHAssetResourceManager.default().writeData(for: resource, toFile: url, options: options) { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            }
        }
    }

    /// 边读边算，不把整个文件读进内存（视频可能有几 GB）
    static func hash(_ url: URL) throws -> (Int64, String) {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        var size: Int64 = 0
        while let data = try handle.read(upToCount: 1 << 20), !data.isEmpty {
            hasher.update(data: data)
            size += Int64(data.count)
        }
        return (size, hasher.finalize().map { String(format: "%02x", $0) }.joined())
    }

    static func role(of type: PHAssetResourceType) -> String? {
        switch type {
        case .photo, .video: "original"
        case .pairedVideo: "live_video"
        default: nil
        }
    }
}
