import Foundation
import PhotoNestAPI
import PhotoNestCore

/// 把分片交给系统上传的一方：App 中是后台 URLSession（BackgroundUploader），测试中是模拟实现。
///
/// 完成（或失败）的分片通过 `UploadCoordinator.chunkFinished` 报告回来。
public protocol ChunkScheduler: Sendable {
    func schedule(_ tag: ChunkTag, file: URL, url: URL, token: String) async
    /// 系统中还在排队或进行中的分片
    func activeTags() async -> [ChunkTag]
    func cancelAll() async
}

/// 一个待上传的文件
public struct UploadSource: Sendable, Equatable {
    public var role: String
    public var url: URL
    public var size: Int64

    public init(role: String, url: URL, size: Int64) {
        self.role = role
        self.url = url
        self.size = size
    }
}

/// 上传会话的后半程（文档 03 第 2.5 节）：切分片 → 交给系统上传 → 记录完成的分片 → 全部到齐后提交，
/// 并更新本地数据库。App 被杀后系统在后台唤醒 App 时，也是走这里接着处理。
///
/// 失败的分片：401（Access Token 在排队期间过期）刷新后重传，其他错误最多重传 `maxAttempts` 次，
/// 仍失败时整个资源记为 failed，等备份引擎按退避策略重试。
public actor UploadCoordinator {
    public let chunkDirectory: URL
    private let book: UploadBook
    private let store: BackupStore
    private let log: EventLog
    private let scheduler: any ChunkScheduler
    private let server: @Sendable () async -> (any BackupServer)?
    private let maxAttempts: Int
    private let clock: @Sendable () -> Date

    public init(
        chunkDirectory: URL, book: UploadBook, store: BackupStore, log: EventLog,
        scheduler: any ChunkScheduler, maxAttempts: Int = 5,
        clock: @escaping @Sendable () -> Date = Date.init,
        server: @escaping @Sendable () async -> (any BackupServer)?
    ) {
        self.chunkDirectory = chunkDirectory
        self.book = book
        self.store = store
        self.log = log
        self.scheduler = scheduler
        self.maxAttempts = maxAttempts
        self.clock = clock
        self.server = server
    }

    /// 进行中的上传会话
    public func activeUploads() async -> [PendingUpload] {
        await book.all().filter { $0.assetID == nil }
    }

    /// 进行中上传占用的临时空间与数量
    public func inFlight() async -> (bytes: Int64, uploads: Int) {
        let uploads = await activeUploads()
        return (uploads.reduce(0) { $0 + ($1.bytes ?? 0) }, uploads.count)
    }

    /// 等到进行中的上传少于 `maxUploads` 个、临时文件少于 `maxBytes`（至少允许一个在传）
    public func waitForCapacity(maxBytes: Int64, maxUploads: Int, poll: Duration = .seconds(1)) async {
        while !Task.isCancelled {
            let (bytes, uploads) = await inFlight()
            if uploads == 0 || (uploads < maxUploads && bytes < maxBytes) { return }
            try? await Task.sleep(for: poll)
        }
    }

    /// 为上传会话切分片并交给系统。切完后删除源文件（导出的原始文件），只留分片文件。
    /// 所有分片都已在服务端（续传到最后）时直接提交。
    public func start(
        session: Components.Schemas.UploadSession, files: [UploadSource], localIdentifier: String, label: String
    ) async throws {
        var total: [String: Int] = [:]
        var tasks: [(ChunkTag, URL)] = []
        var bytes: Int64 = 0
        for file in files {
            let plan = ChunkPlan(fileSize: file.size, chunkSize: Int64(session.chunkSize))
            let received = session.files.first { $0.role == file.role }?.receivedChunks ?? []
            total[file.role] = plan.totalChunks
            let missing = plan.missingChunks(received: received)
            let urls = try ChunkFiles.write(
                source: file.url, plan: plan, chunks: missing, to: chunkDirectory, prefix: "\(session.id).\(file.role)")
            for (chunk, url) in zip(missing, urls) {
                tasks.append((ChunkTag(uploadID: session.id, role: file.role, index: chunk.index, fileName: url.lastPathComponent), url))
                bytes += chunk.length
            }
        }
        for file in files { try? FileManager.default.removeItem(at: file.url) }

        var pending = PendingUpload(
            id: session.id, label: label, totalChunks: total, startedAt: clock(),
            localIdentifier: localIdentifier, bytes: bytes)
        for file in session.files { pending.doneChunks[file.role] = Set(file.receivedChunks) }
        await book.add(pending)

        guard let server = await server() else { throw ConnectionError.notLoggedIn }
        if tasks.isEmpty {
            await complete(session.id, server: server)
            return
        }
        // Token 至少还要有效 10 分钟：分片可能要排一会儿队
        let token = try await server.accessToken(minValidity: 600)
        for (tag, url) in tasks {
            await scheduler.schedule(tag, file: url, url: server.chunkURL(uploadID: tag.uploadID, role: tag.role, index: tag.index), token: token)
        }
        await log.write("\(label)：\(tasks.count) 个分片交给系统上传（\(bytes >> 10) KiB）")
    }

    /// 系统报告一个分片结束。`status` 是 HTTP 状态码，`error` 是网络错误（含被取消）。
    public func chunkFinished(_ tag: ChunkTag, status: Int?, error: String?, body: String = "") async {
        let name = "\(tag.uploadID.suffix(6))/\(tag.role)/\(tag.index)"
        let file = chunkDirectory.appendingPathComponent(tag.fileName)
        guard await book.upload(tag.uploadID) != nil else { return }  // 已放弃或已完成的会话

        if let status, (200..<300).contains(status), error == nil {
            try? FileManager.default.removeItem(at: file)
            guard let upload = await book.markDone(tag) else { return }
            if upload.isReadyToComplete, upload.assetID == nil {
                guard let server = await server() else {
                    await log.write("\(upload.label)：分片已全部上传，但没有登录，无法提交")
                    return
                }
                await complete(upload.id, server: server)
            }
            return
        }

        let reason = error ?? "HTTP \(status.map(String.init) ?? "?") \(body.prefix(200))"
        guard tag.attempt < maxAttempts, FileManager.default.fileExists(atPath: file.path),
            let server = await server()
        else {
            await log.write("分片 \(name) 失败，放弃：\(reason)")
            await giveUp(tag.uploadID, reason: "上传失败：\(reason)")
            return
        }
        do {
            if status == 401 { try await server.refresh() }
            let token = try await server.accessToken(minValidity: 600)
            var retry = tag
            retry.attempt += 1
            await scheduler.schedule(
                retry, file: file, url: server.chunkURL(uploadID: tag.uploadID, role: tag.role, index: tag.index),
                token: token)
            await log.write("分片 \(name) 失败（\(reason)），第 \(retry.attempt) 次重传")
        } catch {
            await log.write("分片 \(name) 重传前刷新 Token 失败：\(error.localizedDescription)")
            await giveUp(tag.uploadID, reason: "登录已失效：\(error.localizedDescription)")
        }
    }

    /// 放弃一个上传会话：删除分片文件，本地记录记为 failed（备份引擎稍后重试，服务端会话可续传）
    public func giveUp(_ uploadID: String, reason: String) async {
        guard let upload = await book.upload(uploadID) else { return }
        removeChunkFiles(uploadID)
        await book.remove(uploadID)
        if let id = upload.localIdentifier {
            _ = try? store.apply(.failed, to: id, now: clock()) { $0.lastError = reason }
        }
    }

    /// 取消所有上传（退出登录、清空记录时）
    public func cancelAll() async {
        await scheduler.cancelAll()
        for upload in await book.all() { removeChunkFiles(upload.id) }
        await book.removeAll()
    }

    private func complete(_ uploadID: String, server: any BackupServer) async {
        guard let upload = await book.upload(uploadID) else { return }
        do {
            let assetID = try await server.complete(uploadID: uploadID)
            removeChunkFiles(uploadID)
            await book.remove(uploadID)
            if let id = upload.localIdentifier {
                try store.apply(.uploaded, to: id, now: clock()) { $0.serverAssetID = assetID }
            }
            await log.write("\(upload.label)：已备份")
        } catch {
            await log.write("\(upload.label)：提交失败：\(error.localizedDescription)")
            await giveUp(uploadID, reason: "提交失败：\(error.localizedDescription)")
        }
    }

    private func removeChunkFiles(_ uploadID: String) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: chunkDirectory.path)) ?? []
        for name in names where name.hasPrefix(uploadID + ".") {
            try? FileManager.default.removeItem(at: chunkDirectory.appendingPathComponent(name))
        }
    }
}
