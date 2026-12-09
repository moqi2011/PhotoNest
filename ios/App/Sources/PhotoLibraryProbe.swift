import CryptoKit
import Foundation
import Photos
import PhotoNestCore
import UniformTypeIdentifiers

/// 相册统计
struct LibraryCounts: Sendable {
    var photos: Int
    var videos: Int
    var livePhotos: Int
}

/// 导出的一个文件（PHAssetResource）
struct ExportedFile: Sendable, Identifiable {
    var id: String { url.lastPathComponent }
    /// 上传协议中的 role：original / live_video
    var role: String
    var resourceType: String
    var filename: String
    var uti: String
    var mimeType: String?
    var size: Int64
    var sha256: String
    var url: URL
    /// 导出加计算哈希的耗时
    var seconds: Double
    /// 本机没有原文件，从 iCloud 下载的
    var fromICloud: Bool
}

/// 导出的一张照片/视频
struct ExportedAsset: Sendable, Identifiable {
    var id: String { localIdentifier }
    var localIdentifier: String
    /// 上传协议中的 type：photo / video / live_photo
    var type: String
    var createdAt: Date?
    var files: [ExportedFile]
    /// 资源清单（含不导出的类型），看编辑过、RAW+JPEG 等情况
    var resourceTypes: [String]
    var error: String?

    var title: String { files.first?.filename ?? localIdentifier }
    var totalSize: Int64 { files.reduce(0) { $0 + $1.size } }
}

/// PhotoKit 验证：读取相册、导出原始文件并计算 SHA-256（文档 03 第 2.3 节）。
///
/// 所有 PhotoKit 对象只在方法内部使用，对外只交出值类型。
struct PhotoLibraryProbe: Sendable {
    let exportDirectory: URL
    let log: EventLog

    static func authorizationStatus() -> PHAuthorizationStatus {
        PHPhotoLibrary.authorizationStatus(for: .readWrite)
    }

    static func requestAuthorization() async -> PHAuthorizationStatus {
        await PHPhotoLibrary.requestAuthorization(for: .readWrite)
    }

    func counts() -> LibraryCounts {
        let live = PHFetchOptions()
        live.predicate = NSPredicate(
            format: "(mediaSubtypes & %d) != 0", PHAssetMediaSubtype.photoLive.rawValue)
        return LibraryCounts(
            photos: PHAsset.fetchAssets(with: .image, options: nil).count,
            videos: PHAsset.fetchAssets(with: .video, options: nil).count,
            livePhotos: PHAsset.fetchAssets(with: .image, options: live).count)
    }

    /// 导出最近拍摄的 `limit` 张（含视频）
    func exportRecent(limit: Int, videosOnly: Bool = false) async -> [ExportedAsset] {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.fetchLimit = limit
        let result =
            videosOnly ? PHAsset.fetchAssets(with: .video, options: options) : PHAsset.fetchAssets(with: options)
        var assets: [PHAsset] = []
        result.enumerateObjects { asset, _, _ in assets.append(asset) }
        await log.write("开始导出最近 \(assets.count) 项\(videosOnly ? "视频" : "")")

        var exported: [ExportedAsset] = []
        for asset in assets {
            exported.append(await export(asset))
        }
        let total = exported.reduce(Int64(0)) { $0 + $1.totalSize }
        let failed = exported.filter { $0.error != nil }.count
        await log.write("导出结束：\(exported.count) 项，共 \(total >> 20) MiB，失败 \(failed) 项")
        return exported
    }

    private func export(_ asset: PHAsset) async -> ExportedAsset {
        let resources = PHAssetResource.assetResources(for: asset)
        let isLive = asset.mediaSubtypes.contains(.photoLive)
        let type = asset.mediaType == .video ? "video" : isLive ? "live_photo" : "photo"
        var item = ExportedAsset(
            localIdentifier: asset.localIdentifier, type: type, createdAt: asset.creationDate, files: [],
            resourceTypes: resources.map { Self.name(of: $0.type) })

        // 只导出原始资源：照片/视频本身与 Live Photo 的配对视频（编辑后的版本等在后续里程碑处理）
        for resource in resources {
            guard let role = Self.role(of: resource.type) else { continue }
            do {
                item.files.append(try await export(resource, role: role, asset: asset))
            } catch {
                item.error = "\(Self.name(of: resource.type))：\(error.localizedDescription)"
                await log.write("导出失败 \(resource.originalFilename)：\(Self.describe(error))")
            }
        }
        if item.files.isEmpty, item.error == nil {
            item.error = "没有可导出的原始资源（\(item.resourceTypes.joined(separator: ", "))）"
        }
        return item
    }

    private func export(_ resource: PHAssetResource, role: String, asset: PHAsset) async throws -> ExportedFile {
        let start = ContinuousClock.now
        try FileManager.default.createDirectory(at: exportDirectory, withIntermediateDirectories: true)
        let safeID = asset.localIdentifier.replacingOccurrences(of: "/", with: "_")
        let url = exportDirectory.appendingPathComponent("\(safeID)-\(role)-\(resource.originalFilename)")

        // 先只读本机；本机没有（iCloud 优化存储）时再允许下载，以便区分两种情况
        var fromICloud = false
        do {
            try await write(resource, to: url, network: false)
        } catch {
            fromICloud = true
            await log.write("\(resource.originalFilename) 本机没有原文件（\(Self.describe(error))），从 iCloud 下载")
            try await write(resource, to: url, network: true)
        }
        let (size, sha) = try Self.hash(url)
        let seconds = Self.seconds(since: start)
        let mime = UTType(resource.uniformTypeIdentifier)?.preferredMIMEType
        await log.write(
            "导出 \(resource.originalFilename)（\(Self.name(of: resource.type))，\(size >> 10) KiB，"
                + "\(String(format: "%.2f", seconds)) 秒\(fromICloud ? "，iCloud" : "")）sha256 \(sha.prefix(12))…")
        return ExportedFile(
            role: role, resourceType: Self.name(of: resource.type), filename: resource.originalFilename,
            uti: resource.uniformTypeIdentifier, mimeType: mime, size: size, sha256: sha, url: url,
            seconds: seconds, fromICloud: fromICloud)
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
        let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        return (size, digest)
    }

    static func role(of type: PHAssetResourceType) -> String? {
        switch type {
        case .photo, .video: "original"
        case .pairedVideo: "live_video"
        default: nil
        }
    }

    static func name(of type: PHAssetResourceType) -> String {
        switch type {
        case .photo: "photo"
        case .video: "video"
        case .audio: "audio"
        case .alternatePhoto: "alternatePhoto"
        case .fullSizePhoto: "fullSizePhoto"
        case .fullSizeVideo: "fullSizeVideo"
        case .adjustmentData: "adjustmentData"
        case .adjustmentBasePhoto: "adjustmentBasePhoto"
        case .pairedVideo: "pairedVideo"
        case .fullSizePairedVideo: "fullSizePairedVideo"
        case .adjustmentBasePairedVideo: "adjustmentBasePairedVideo"
        case .adjustmentBaseVideo: "adjustmentBaseVideo"
        case .photoProxy: "photoProxy"
        @unknown default: "type\(type.rawValue)"
        }
    }

    static func describe(_ error: any Error) -> String {
        let error = error as NSError
        return "\(error.domain) \(error.code) \(error.localizedDescription)"
    }

    static func seconds(since start: ContinuousClock.Instant) -> Double {
        let duration = ContinuousClock.now - start
        return Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
    }
}
