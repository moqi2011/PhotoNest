import Foundation
import PhotoNestBackup

/// 后台 URLSession（文档 03 第 2.5 节）：分片文件交给系统上传，App 切到后台、锁屏、被系统杀掉后仍会继续，
/// 完成后系统在后台唤醒 App。结果交给 UploadCoordinator 处理（记录、提交、重传）。
///
/// 任务的标记（ChunkTag）写在 `taskDescription` 里，App 重启后也知道完成的是哪个分片。
final class BackgroundUploader: NSObject, URLSessionDataDelegate, ChunkScheduler, @unchecked Sendable {
    // @unchecked：session 只创建一次（锁内），之后只读；其他可变状态都在锁里
    static let identifier = (Bundle.main.bundleIdentifier ?? "PhotoNest") + ".upload"

    private let lock = NSLock()
    private var session: URLSession?
    private var responseBodies: [Int: Data] = [:]
    private let work = WorkTracker()
    /// 分片结果的接收方（AppServices 创建 UploadCoordinator 后设置）
    private var onFinished: (@Sendable (ChunkTag, Int?, String?, String) async -> Void)?
    /// 是否允许用蜂窝网络（按备份设置，每个请求单独设置）
    private var allowsCellular = false

    func configure(
        allowsCellular: Bool, onFinished: @escaping @Sendable (ChunkTag, Int?, String?, String) async -> Void
    ) {
        lock.withLock {
            self.allowsCellular = allowsCellular
            self.onFinished = onFinished
        }
        activate()
    }

    func setAllowsCellular(_ value: Bool) {
        lock.withLock { allowsCellular = value }
    }

    /// 创建（或重新连接到）后台会话。App 启动和被后台会话唤醒时调用。
    func activate() {
        lock.withLock {
            guard session == nil else { return }
            let configuration = URLSessionConfiguration.background(withIdentifier: Self.identifier)
            configuration.isDiscretionary = false
            configuration.sessionSendsLaunchEvents = true
            configuration.httpMaximumConnectionsPerHost = 3
            session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        }
    }

    private var activeSession: URLSession {
        activate()
        return lock.withLock { session! }
    }

    // MARK: - ChunkScheduler

    func schedule(_ tag: ChunkTag, file: URL, url: URL, token: String) async {
        var request = URLRequest(url: url)
        request.httpMethod = "PUT"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        request.allowsCellularAccess = lock.withLock { allowsCellular }
        let task = activeSession.uploadTask(with: request, fromFile: file)
        task.taskDescription = tag.encoded
        task.resume()
    }

    func activeTags() async -> [ChunkTag] {
        await activeSession.allTasks.compactMap { ChunkTag(encoded: $0.taskDescription) }
    }

    func cancelAll() async {
        for task in await activeSession.allTasks { task.cancel() }
    }

    // MARK: - URLSessionDataDelegate

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.withLock { responseBodies[dataTask.taskIdentifier, default: Data()].append(data) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        let body = lock.withLock { responseBodies.removeValue(forKey: task.taskIdentifier) }
        guard let tag = ChunkTag(encoded: task.taskDescription) else { return }
        let status = (task.response as? HTTPURLResponse)?.statusCode
        let errorText = error.map { ($0 as NSError).localizedDescription }
        let bodyText = body.map { String(decoding: $0.prefix(300), as: UTF8.self) } ?? ""
        let handler = lock.withLock { onFinished }
        work.begin()
        Task {
            defer { self.work.end() }
            await handler?(tag, status, errorText, bodyText)
        }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        Task {
            // 等提交等后续工作做完，再告诉系统可以挂起 App
            await self.work.waitUntilIdle()
            await MainActor.run {
                AppDelegate.backgroundCompletion?()
                AppDelegate.backgroundCompletion = nil
            }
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
            let all = waiters
            waiters = []
            return all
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
