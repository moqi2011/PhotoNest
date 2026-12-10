import Testing

@testable import PhotoNestCore

@Suite("备份状态机")
struct BackupStateTests {
    /// 文档 03 第 2.7 节的状态图，加上第 2.8、2.9 节的删除与核对
    static let allowed: [(BackupState, BackupEvent, BackupState)] = [
        (.pending, .startCheck, .checking),
        (.checking, .serverHas, .done),
        (.checking, .serverDeleted, .skipped),
        (.checking, .serverMissing, .exporting),
        (.exporting, .serverHas, .done),
        (.exporting, .serverDeleted, .skipped),
        (.exporting, .exported, .uploading),
        (.uploading, .uploaded, .done),
        (.checking, .failed, .failed),
        (.exporting, .failed, .failed),
        (.uploading, .failed, .failed),
        (.failed, .retry, .pending),
        (.pending, .modifiedLocally, .pending),
        (.checking, .modifiedLocally, .pending),
        (.exporting, .modifiedLocally, .pending),
        (.uploading, .modifiedLocally, .pending),
        (.failed, .modifiedLocally, .pending),
        (.done, .modifiedLocally, .pending),
        (.skipped, .modifiedLocally, .skipped),
        (.checking, .interrupted, .pending),
        (.exporting, .interrupted, .pending),
        (.uploading, .interrupted, .uploading),
        (.done, .reconcileMissing, .pending),
        (.skipped, .allowReupload, .pending),
    ]

    static let events: [BackupEvent] = [
        .startCheck, .serverHas, .serverDeleted, .serverMissing, .exported, .uploaded, .failed,
        .retry, .modifiedLocally, .reconcileMissing, .allowReupload, .interrupted,
    ]

    @Test("允许的转换", arguments: allowed.indices)
    func allowedTransition(index: Int) throws {
        let (from, event, to) = Self.allowed[index]
        #expect(try from.applying(event) == to)
    }

    @Test("其余组合全部拒绝", arguments: BackupState.allCases)
    func rejectsEverythingElse(state: BackupState) {
        for event in Self.events where !Self.allowed.contains(where: { $0.0 == state && $0.1 == event }) {
            #expect(throws: InvalidTransition(state: state, event: event)) {
                try state.applying(event)
            }
        }
    }

    @Test("只有服务端确认才进入 done")
    func onlyServerConfirmationReachesDone() {
        let confirming: Set<String> = ["\(BackupEvent.serverHas)", "\(BackupEvent.uploaded)"]
        for (_, event, to) in Self.allowed where to == .done {
            #expect(confirming.contains("\(event)"))
        }
    }

    @Test("重启时处理中的状态收到 interrupted 后都有定义")
    func inFlightStatesHandleInterrupted() throws {
        for state in BackupState.allCases where state.isInFlight {
            _ = try state.applying(.interrupted)
        }
    }
}
