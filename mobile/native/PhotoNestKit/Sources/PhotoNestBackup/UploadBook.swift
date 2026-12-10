import Foundation

/// 后台上传任务携带的标记（写在 `URLSessionTask.taskDescription` 里）。
///
/// App 被系统杀掉后由后台会话重新唤醒时，靠它知道完成的是哪个会话的哪个分片。
public struct ChunkTag: Codable, Sendable, Hashable {
    public var uploadID: String
    public var role: String
    public var index: Int
    /// 分片文件名（相对于分片目录：App 容器的绝对路径在升级后会变）
    public var fileName: String
    /// 第几次上传（401 刷新 Token 后重传时加一）
    public var attempt: Int

    public init(uploadID: String, role: String, index: Int, fileName: String, attempt: Int = 1) {
        self.uploadID = uploadID
        self.role = role
        self.index = index
        self.fileName = fileName
        self.attempt = attempt
    }

    public var encoded: String {
        String(decoding: (try? JSONEncoder().encode(self)) ?? Data(), as: UTF8.self)
    }

    public init?(encoded: String?) {
        guard let encoded, let value = try? JSONDecoder().decode(Self.self, from: Data(encoded.utf8))
        else { return nil }
        self = value
    }
}

/// 一个进行中的上传会话：各文件还差哪些分片
public struct PendingUpload: Codable, Sendable, Equatable {
    public var id: String
    /// 显示用（文件名等）
    public var label: String
    public var totalChunks: [String: Int]
    public var doneChunks: [String: Set<Int>]
    public var startedAt: Date
    public var assetID: String?
    /// 对应的相册资源（BackupStore 的记录）
    public var localIdentifier: String?
    /// 分片文件的总大小（控制临时文件占用）
    public var bytes: Int64?

    public init(
        id: String, label: String, totalChunks: [String: Int], startedAt: Date,
        localIdentifier: String? = nil, bytes: Int64? = nil
    ) {
        self.id = id
        self.label = label
        self.totalChunks = totalChunks
        self.doneChunks = totalChunks.mapValues { _ in [] }
        self.startedAt = startedAt
        self.localIdentifier = localIdentifier
        self.bytes = bytes
    }

    public var isReadyToComplete: Bool {
        totalChunks.allSatisfy { role, total in (doneChunks[role]?.count ?? 0) >= total }
    }

    public var progress: (done: Int, total: Int) {
        (doneChunks.values.reduce(0) { $0 + $1.count }, totalChunks.values.reduce(0, +))
    }
}

/// 进行中的上传会话，保存在文件里：App 被杀掉后重新唤醒也能接着记录、提交。
public actor UploadBook {
    public nonisolated let fileURL: URL
    private var uploads: [String: PendingUpload]

    public init(fileURL: URL) {
        self.fileURL = fileURL
        let data = try? Data(contentsOf: fileURL)
        uploads = data.flatMap { try? JSONDecoder().decode([String: PendingUpload].self, from: $0) } ?? [:]
    }

    public func all() -> [PendingUpload] {
        uploads.values.sorted { $0.startedAt > $1.startedAt }
    }

    public func upload(_ id: String) -> PendingUpload? { uploads[id] }

    public func add(_ upload: PendingUpload) {
        uploads[upload.id] = upload
        save()
    }

    /// 记录一个分片已上传，返回更新后的会话；会话不存在（已完成并清理）时返回 nil
    public func markDone(_ tag: ChunkTag) -> PendingUpload? {
        guard var upload = uploads[tag.uploadID] else { return nil }
        upload.doneChunks[tag.role, default: []].insert(tag.index)
        uploads[tag.uploadID] = upload
        save()
        return upload
    }

    public func markCompleted(_ id: String, assetID: String) {
        uploads[id]?.assetID = assetID
        save()
    }

    public func remove(_ id: String) {
        uploads[id] = nil
        save()
    }

    public func removeAll() {
        uploads = [:]
        save()
    }

    private func save() {
        try? FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(uploads) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }
}
