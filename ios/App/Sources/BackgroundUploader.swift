import Foundation
import PhotoNestAPI
import PhotoNestBackup
import PhotoNestCore

/// 用后台 URLSession 上传分片（文档 03 第 2.5 节）：每个分片先写成文件，交给系统上传；
/// App 切到后台、锁屏，甚至被系统杀掉后系统仍会继续，完成后在后台唤醒 App 处理结果。
///
/// 任务的标记（ChunkTag）写在 `taskDescription` 里，进度记在 UploadBook，所以 App 重启后
/// 也能接着记录；某个会话的分片全部完成后提交（complete）。
///
/// 验证用：401（Access Token 在排队期间过期）时刷新后重传，其他失败最多重试 3 次。
final class BackgroundUploader: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    // @unchecked：session 只在 activate() 中创建一次（主线程），之后只读；可变状态都在锁里
    static let identifier = (Bundle.main.bundleIdentifier ?? "PhotoNest") + ".upload"
    private static let maxAttempts = 3

    let chunkDirectory: URL
    private let log: EventLog
    private let book: UploadBook
    private let connections: ConnectionStore
    private var session: URLSession?
    private let lock = NSLock()
    private var responseBodies: [Int: Data] = [:]
    private let work = WorkTracker()

    init(chunkDirectory: URL, log: EventLog, book: UploadBook, connections: ConnectionStore) {
        self.chunkDirectory = chunkDirectory
        self.log = log
        self.book = book
        self.connections = connections
        super.init()
    }

    /// 创建（或重新连接到）后台会话。App 启动和被后台会话唤醒时调用。
    func activate() {
        lock.withLock {
            guard session == nil else { return }
            let configuration = URLSessionConfiguration.background(withIdentifier: Self.identifier)
            // 不交给系统择机：验证时要看到立即开始传
            configuration.isDiscretionary = false
            configuration.sessionSendsLaunchEvents = true
            configuration.allowsCellularAccess = true
            configuration.httpMaximumConnectionsPerHost = 2
            session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        }
    }

    private var activeSession: URLSession {
        activate()
        return lock.withLock { session! }
    }

    /// 系统中排队或进行中的分片任务数
    func pendingTaskCount() async -> Int {
        await activeSession.allTasks.filter { $0.state == .running || $0.state == .suspended }.count
    }

    /// 取消全部分片任务（验证时清理用）
    func cancelAll() async {
        for task in await activeSession.allTasks { task.cancel() }
    }

    struct SourceFile: Sendable {
        var role: String
        var url: URL
        var size: Int64
    }

    /// 为一个上传会话中还没传的分片创建后台任务。所有分片都已在服务端时直接提交。
    func enqueue(
        session upload: Components.Schemas.UploadSession, files: [SourceFile], label: String,
        connection: ServerConnection
    ) async throws {
        var total: [String: Int] = [:]
        var tasks: [(ChunkTag, URL)] = []
        for file in files {
            let plan = ChunkPlan(fileSize: file.size, chunkSize: Int64(upload.chunkSize))
            let received = upload.files.first { $0.role == file.role }?.receivedChunks ?? []
            total[file.role] = plan.totalChunks
            let missing = plan.missingChunks(received: received)
            let prefix = "\(upload.id).\(file.role)"
            let urls = try ChunkFiles.write(
                source: file.url, plan: plan, chunks: missing, to: chunkDirectory, prefix: prefix)
            for (chunk, url) in zip(missing, urls) {
                tasks.append((ChunkTag(uploadID: upload.id, role: file.role, index: chunk.index, fileName: url.lastPathComponent), url))
            }
        }
        var pending = PendingUpload(id: upload.id, label: label, totalChunks: total, startedAt: Date())
        for file in upload.files { pending.doneChunks[file.role] = Set(file.receivedChunks) }
        await book.add(pending)

        if tasks.isEmpty {
            await log.write("\(label)：分片都已在服务端，直接提交")
            await complete(upload.id, connection: connection)
            return
        }
        // Token 至少还要有效 10 分钟：任务可能要排一会儿队
        let token = try await connection.accessToken(minValidity: 600)
        for (tag, url) in tasks {
            schedule(tag, file: url, token: token, connection: connection)
        }
        await log.write("\(label)：已交给系统 \(tasks.count) 个分片（共 \(total.values.reduce(0, +)) 个，每片 \(upload.chunkSize >> 20) MiB）")
    }

    private func schedule(_ tag: ChunkTag, file: URL, token: String, connection: ServerConnection) {
        var request = URLRequest(url: connection.chunkURL(uploadID: tag.uploadID, role: tag.role, index: tag.index))
        request.httpMethod = "PUT"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        let task = activeSession.uploadTask(with: request, fromFile: file)
        task.taskDescription = tag.encoded
        task.resume()
    }

    // MARK: - URLSessionDataDelegate

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.withLock { responseBodies[dataTask.taskIdentifier, default: Data()].append(data) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        let body = lock.withLock { responseBodies.removeValue(forKey: task.taskIdentifier) }
        guard let tag = ChunkTag(encoded: task.taskDescription) else { return }
        let status = (task.response as? HTTPURLResponse)?.statusCode
        let sent = task.countOfBytesSent
        let errorText = error.map { ($0 as NSError).localizedDescription }
        let bodyText = body.map { String(decoding: $0.prefix(300), as: UTF8.self) } ?? ""
        work.begin()
        Task {
            defer { self.work.end() }
            await self.handleCompletion(tag, status: status, error: errorText, bytes: sent, body: bodyText)
        }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        Task {
            // 等提交等后续工作做完，再告诉系统可以挂起 App
            await self.work.waitUntilIdle()
            await self.log.write("后台会话的事件已处理完")
            await MainActor.run {
                AppDelegate.backgroundCompletion?()
                AppDelegate.backgroundCompletion = nil
            }
        }
    }

    // MARK: - 处理结果

    private func handleCompletion(_ tag: ChunkTag, status: Int?, error: String?, bytes: Int64, body: String) async {
        let name = "\(tag.uploadID.suffix(6))/\(tag.role)/\(tag.index)"
        let file = chunkDirectory.appendingPathComponent(tag.fileName)
        if let status, (200..<300).contains(status), error == nil {
            try? FileManager.default.removeItem(at: file)
            guard let upload = await book.markDone(tag) else { return }
            let progress = upload.progress
            await log.write("分片 \(name) 完成（\(bytes >> 10) KiB，\(progress.done)/\(progress.total)）")
            if upload.isReadyToComplete, upload.assetID == nil, let connection = await connections.current() {
                await complete(upload.id, connection: connection)
            }
            return
        }

        let reason = error ?? "HTTP \(status.map(String.init) ?? "?") \(body)"
        guard tag.attempt < Self.maxAttempts, let connection = await connections.current() else {
            await log.write("分片 \(name) 失败，不再重试：\(reason)")
            return
        }
        do {
            // 401：Access Token 在排队期间过期，刷新后重传
            if status == 401 { try await connection.refresh() }
            let token = try await connection.accessToken(minValidity: 600)
            var retry = tag
            retry.attempt += 1
            schedule(retry, file: file, token: token, connection: connection)
            await log.write("分片 \(name) 失败（\(reason)），第 \(retry.attempt) 次重传")
        } catch {
            await log.write("分片 \(name) 失败（\(reason)），重传前刷新 Token 失败：\(error.localizedDescription)")
        }
    }

    private func complete(_ uploadID: String, connection: ServerConnection) async {
        let label = await book.upload(uploadID)?.label ?? uploadID
        do {
            let assetID = try await connection.complete(uploadID: uploadID)
            await book.markCompleted(uploadID, assetID: assetID)
            await log.write("\(label)：提交成功，Asset \(assetID)")
        } catch {
            await log.write("\(label)：提交失败：\(error.localizedDescription)")
        }
    }
}

/// 记录进行中的后续工作，后台会话的事件处理完时等它们结束
final class WorkTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func begin() { lock.withLock { count += 1 } }

    func end() {
        let ready: [CheckedContinuation<Void, Never>] = lock.withLock {
            count -= 1
            guard count == 0 else { return [] }
            defer { waiters = [] }
            return waiters
        }
        for waiter in ready { waiter.resume() }
    }

    func waitUntilIdle() async {
        await withCheckedContinuation { continuation in
            let idle = lock.withLock {
                if count == 0 { return true }
                waiters.append(continuation)
                return false
            }
            if idle { continuation.resume() }
        }
    }
}
