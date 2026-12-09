import Testing

@testable import PhotoNestCore

@Suite("重试退避")
struct RetryPolicyTests {
    let policy = RetryPolicy(
        baseDelay: .seconds(30), maxDelay: .seconds(600), jitter: 0.2, maxAutomaticAttempts: 8)

    @Test("没有随机抖动时按 2 倍增长，到上限为止")
    func exponentialWithCap() {
        let delays = (1...6).map { policy.delay(afterFailures: $0, random: { 0 }) }
        #expect(delays == [30, 60, 120, 240, 480, 600].map { .seconds($0) })
    }

    @Test("抖动只会缩短等待，最多缩短 jitter 的比例")
    func jitterShortens() {
        #expect(policy.delay(afterFailures: 1, random: { 0.999_999 })! > .seconds(24))
        #expect(policy.delay(afterFailures: 1, random: { 0.5 }) == .seconds(27))
        #expect(policy.delay(afterFailures: 1, random: { 0 }) == .seconds(30))
    }

    @Test("超过次数上限后不再自动重试")
    func stopsAfterMaxAttempts() {
        #expect(policy.delay(afterFailures: 8, random: { 0 }) == .seconds(600))
        #expect(policy.delay(afterFailures: 9, random: { 0 }) == nil)
    }

    @Test("失败次数很大时不溢出")
    func noOverflow() {
        let generous = RetryPolicy(
            baseDelay: .seconds(1), maxDelay: .seconds(3600), jitter: 0, maxAutomaticAttempts: 1000)
        #expect(generous.delay(afterFailures: 70, random: { 0 }) == .seconds(3600))
        #expect(generous.delay(afterFailures: 1000, random: { 0 }) == .seconds(3600))
    }
}
