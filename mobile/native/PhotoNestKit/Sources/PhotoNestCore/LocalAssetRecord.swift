import Foundation

/// 本地数据库中一个相册资源的备份记录（文档 03 第 2.1 节 L1、第 2.7 节）。
public struct LocalAssetRecord: Sendable, Equatable {
    /// `PHAsset.localIdentifier`
    public var localIdentifier: String
    /// 上次处理时照片的 `modificationDate`
    public var modificationDate: Date?
    public var state: BackupState
    /// 连续失败次数，成功或照片被修改后清零
    public var failures: Int
    /// 下一次自动重试的时间（`failed` 时）
    public var retryAt: Date?

    public init(
        localIdentifier: String,
        modificationDate: Date?,
        state: BackupState = .pending,
        failures: Int = 0,
        retryAt: Date? = nil
    ) {
        self.localIdentifier = localIdentifier
        self.modificationDate = modificationDate
        self.state = state
        self.failures = failures
        self.retryAt = retryAt
    }

    /// 相册里的照片与记录相比是否被修改过。
    public func isModified(currentModificationDate: Date?) -> Bool {
        currentModificationDate != modificationDate
    }

    /// L1：已备份且没修改过，连哈希都不用算。
    public func canSkip(currentModificationDate: Date?) -> Bool {
        (state == .done || state == .skipped) && !isModified(currentModificationDate: currentModificationDate)
    }

    /// 应用事件，同时维护失败次数与重试时间。
    public mutating func apply(
        _ event: BackupEvent,
        now: Date,
        policy: RetryPolicy = .default,
        random: () -> Double = { Double.random(in: 0..<1) }
    ) throws(InvalidTransition) {
        state = try state.applying(event)
        switch event {
        case .failed:
            failures += 1
            retryAt = policy.delay(afterFailures: failures, random: random).map { now + $0.timeInterval }
        case .serverHas, .uploaded, .serverDeleted, .modifiedLocally, .reconcileMissing, .allowReupload:
            failures = 0
            retryAt = nil
        case .retry:
            retryAt = nil
        case .startCheck, .serverMissing, .exported, .interrupted:
            break
        }
    }

    /// 扫描相册时发现照片被修改：记下新的修改时间并应用 `modifiedLocally`。
    /// 没有修改时什么也不做，返回 false。
    @discardableResult
    public mutating func noteModification(currentModificationDate: Date?, now: Date) -> Bool {
        guard isModified(currentModificationDate: currentModificationDate) else { return false }
        modificationDate = currentModificationDate
        // modifiedLocally 对所有状态都有定义，不会抛出
        try! apply(.modifiedLocally, now: now)
        return true
    }

    /// 是否到了自动重试的时间（超过次数上限的不再自动重试）。
    public func isDueForRetry(now: Date) -> Bool {
        guard state == .failed, let retryAt else { return false }
        return retryAt <= now
    }
}

extension Duration {
    var timeInterval: TimeInterval {
        let (seconds, attoseconds) = components
        return TimeInterval(seconds) + TimeInterval(attoseconds) / 1e18
    }
}
