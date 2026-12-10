import Foundation

/// 追加写入的诊断日志：真机验证时记录每一步的耗时与结果，App 内查看、导出。
///
/// 后台被系统唤醒时也要能写，所以直接写文件，不依赖界面。每行一条：`时间 内容`。
public actor EventLog {
    public nonisolated let fileURL: URL
    private let maxBytes: Int
    private let clock: @Sendable () -> Date

    public init(fileURL: URL, maxBytes: Int = 2 << 20, clock: @escaping @Sendable () -> Date = Date.init) {
        self.fileURL = fileURL
        self.maxBytes = maxBytes
        self.clock = clock
    }

    public func write(_ message: String) {
        let line = "\(Self.timestamp(clock())) \(message)\n"
        let data = Data(line.utf8)
        let manager = FileManager.default
        try? manager.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let handle = try? FileHandle(forWritingTo: fileURL) {
            defer { try? handle.close() }
            let size = (try? handle.seekToEnd()) ?? 0
            if size + UInt64(data.count) > UInt64(maxBytes) {
                // 超过上限时只保留后一半，避免日志无限增长
                try? handle.close()
                rotate()
                append(data)
                return
            }
            try? handle.write(contentsOf: data)
        } else {
            try? data.write(to: fileURL)
        }
    }

    /// 全部内容（最新的在最后）
    public func contents() -> String {
        (try? String(contentsOf: fileURL, encoding: .utf8)) ?? ""
    }

    public func clear() {
        try? FileManager.default.removeItem(at: fileURL)
    }

    private func rotate() {
        guard let data = try? Data(contentsOf: fileURL) else { return }
        var tail = data.suffix(maxBytes / 2)
        // 从下一个完整行开始
        if let newline = tail.firstIndex(of: UInt8(ascii: "\n")) {
            tail = tail[(newline + 1)...]
        }
        try? Data(tail).write(to: fileURL)
    }

    private func append(_ data: Data) {
        guard let handle = try? FileHandle(forWritingTo: fileURL) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: data)
    }

    static func timestamp(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let c = calendar.dateComponents(
            [.month, .day, .hour, .minute, .second, .nanosecond], from: date)
        func pad(_ value: Int?, _ width: Int = 2) -> String {
            let text = String(value ?? 0)
            return String(repeating: "0", count: max(0, width - text.count)) + text
        }
        let millis = (c.nanosecond ?? 0) / 1_000_000
        return "\(pad(c.month))-\(pad(c.day)) \(pad(c.hour)):\(pad(c.minute)):\(pad(c.second)).\(pad(millis, 3))"
    }
}
