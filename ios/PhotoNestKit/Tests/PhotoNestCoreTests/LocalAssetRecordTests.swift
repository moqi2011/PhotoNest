import Foundation
import Testing

@testable import PhotoNestCore

@Suite("本地备份记录")
struct LocalAssetRecordTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    let policy = RetryPolicy(
        baseDelay: .seconds(30), maxDelay: .seconds(600), jitter: 0, maxAutomaticAttempts: 2)

    func record(_ state: BackupState) -> LocalAssetRecord {
        LocalAssetRecord(localIdentifier: "A/L0/001", modificationDate: t0, state: state)
    }

    @Test("L1：已备份且未修改时跳过，修改过就不跳过")
    func l1Skip() {
        #expect(record(.done).canSkip(currentModificationDate: t0))
        #expect(record(.skipped).canSkip(currentModificationDate: t0))
        #expect(!record(.done).canSkip(currentModificationDate: t0 + 1))
        #expect(!record(.pending).canSkip(currentModificationDate: t0))
        #expect(!record(.failed).canSkip(currentModificationDate: t0))
    }

    @Test("失败计数与重试时间")
    func failuresAndRetry() throws {
        var r = record(.uploading)
        try r.apply(.failed, now: t0, policy: policy)
        #expect(r.failures == 1)
        #expect(r.retryAt == t0 + 30)
        #expect(!r.isDueForRetry(now: t0 + 29))
        #expect(r.isDueForRetry(now: t0 + 30))

        try r.apply(.retry, now: t0 + 30, policy: policy)
        #expect(r.state == .pending && r.retryAt == nil && r.failures == 1)
        try r.apply(.startCheck, now: t0, policy: policy)
        try r.apply(.failed, now: t0 + 40, policy: policy)
        #expect(r.failures == 2 && r.retryAt == t0 + 100)

        try r.apply(.retry, now: t0 + 100, policy: policy)
        try r.apply(.startCheck, now: t0, policy: policy)
        try r.apply(.failed, now: t0 + 200, policy: policy)
        // 超过 maxAutomaticAttempts：不再自动重试，只能手动
        #expect(r.failures == 3 && r.retryAt == nil)
        #expect(!r.isDueForRetry(now: t0 + 1_000_000))
    }

    @Test("成功后失败次数清零")
    func successResets() throws {
        var r = LocalAssetRecord(localIdentifier: "x", modificationDate: t0, state: .uploading, failures: 3)
        try r.apply(.uploaded, now: t0, policy: policy)
        #expect(r.state == .done && r.failures == 0)
    }

    @Test("发现修改：已备份的重新处理，已在服务端删除的仍然跳过")
    func noteModification() {
        var done = record(.done)
        let unchanged = done.noteModification(currentModificationDate: t0, now: t0)
        #expect(!unchanged && done.state == .done)
        let changed = done.noteModification(currentModificationDate: t0 + 5, now: t0)
        #expect(changed && done.state == .pending && done.modificationDate == t0 + 5)

        var skipped = record(.skipped)
        let skippedChanged = skipped.noteModification(currentModificationDate: t0 + 5, now: t0)
        #expect(skippedChanged && skipped.state == .skipped)
        // 记下了新的修改时间，下次扫描不会再当作修改
        #expect(skipped.canSkip(currentModificationDate: t0 + 5))
    }
}
