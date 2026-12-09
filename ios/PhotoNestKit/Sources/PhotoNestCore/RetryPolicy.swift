/// 失败后自动重试的退避策略（文档 03 第 2.7 节：failed → pending 自动重试，指数退避）。
///
/// 第 n 次失败后等待 `min(base × 2^(n-1), cap)`，再乘以 [1 - jitter, 1] 之间的随机系数，
/// 避免大量照片在同一时刻一起重试。超过 `maxAutomaticAttempts` 次后不再自动重试，只能手动重试。
public struct RetryPolicy: Sendable, Equatable {
    public var baseDelay: Duration
    public var maxDelay: Duration
    public var jitter: Double
    public var maxAutomaticAttempts: Int

    public static let `default` = RetryPolicy(
        baseDelay: .seconds(30),
        maxDelay: .seconds(6 * 60 * 60),
        jitter: 0.2,
        maxAutomaticAttempts: 10
    )

    public init(baseDelay: Duration, maxDelay: Duration, jitter: Double, maxAutomaticAttempts: Int) {
        precondition(baseDelay > .zero && maxDelay >= baseDelay, "需要 0 < baseDelay ≤ maxDelay")
        precondition((0...1).contains(jitter), "jitter 取值 0~1")
        precondition(maxAutomaticAttempts >= 0)
        self.baseDelay = baseDelay
        self.maxDelay = maxDelay
        self.jitter = jitter
        self.maxAutomaticAttempts = maxAutomaticAttempts
    }

    /// 第 `failures` 次失败（从 1 开始）之后，等多久再自动重试；`nil` 表示不再自动重试。
    /// `random` 返回 [0, 1) 的随机数，测试时注入固定值。
    public func delay(
        afterFailures failures: Int,
        random: () -> Double = { Double.random(in: 0..<1) }
    ) -> Duration? {
        precondition(failures >= 1, "failures 从 1 开始")
        guard failures <= maxAutomaticAttempts else { return nil }
        // 2^(failures-1) 在 failures 较大时会溢出，超过上限后直接取上限
        let doublings = failures - 1
        var delay = maxDelay
        if doublings < 62 {
            let grown = baseDelay * (1 << doublings)
            if grown < maxDelay { delay = grown }
        }
        return delay * (1 - jitter * random())
    }
}
