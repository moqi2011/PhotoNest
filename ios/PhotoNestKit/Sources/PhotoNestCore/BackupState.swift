/// 本地每个相册资源的备份状态（文档 03 第 2.7 节）。
///
/// 只有服务端确认（`check` 返回已存在，或 `complete` 成功）才进入 `done`。
public enum BackupState: String, Codable, Sendable, CaseIterable {
    /// 发现新增或修改，等待处理
    case pending
    /// 正在批量查询服务端（L2 云标识 / L3 哈希）
    case checking
    /// 正在导出原始文件（必要时从 iCloud 下载）并计算 SHA-256
    case exporting
    /// 正在分片上传
    case uploading
    /// 服务端已有
    case done
    /// 失败，等待自动重试（指数退避）或手动重试
    case failed
    /// 用户已在服务端彻底删除这张照片，不再上传（文档 03 第 2.8 节）
    case skipped
}

/// 驱动状态变化的事件。
public enum BackupEvent: Sendable, Equatable {
    /// 开始批量查询服务端
    case startCheck
    /// `check` 返回 `exists`
    case serverHas
    /// `check` 返回 `deleted`
    case serverDeleted
    /// `check` 返回 `missing`，需要导出文件（导出后会再按哈希查询一次）
    case serverMissing
    /// 导出完成、哈希算好，开始上传
    case exported
    /// `complete` 成功
    case uploaded
    /// iCloud 下载失败、空间不足、校验失败、多次重试失败等
    case failed
    /// 自动重试时间到，或用户手动重试
    case retry
    /// 照片在手机上被编辑（`modificationDate` 变化）
    case modifiedLocally
    /// 备份核对发现服务端没有这张照片（文档 03 第 2.9 节）
    case reconcileMissing
    /// 用户开启"重新备份已在服务端删除的照片"
    case allowReupload
    /// App 被杀后重新启动，处理到一半的资源（见 `applying(_:)` 中的说明）
    case interrupted
}

public struct InvalidTransition: Error, Equatable, CustomStringConvertible {
    public let state: BackupState
    public let event: BackupEvent

    public var description: String { "状态 \(state.rawValue) 不接受事件 \(event)" }
}

extension BackupState {
    /// 状态机的唯一实现：返回事件之后的状态，不允许的组合抛出 `InvalidTransition`。
    public func applying(_ event: BackupEvent) throws(InvalidTransition) -> BackupState {
        switch (self, event) {
        case (.pending, .startCheck):
            return .checking

        case (.checking, .serverHas):
            return .done
        case (.checking, .serverDeleted):
            return .skipped
        case (.checking, .serverMissing):
            return .exporting

        // 导出后按 L3 哈希再查一次：服务端可能已有同样内容的文件（换手机、重装后）
        case (.exporting, .serverHas):
            return .done
        case (.exporting, .serverDeleted):
            return .skipped
        case (.exporting, .exported):
            return .uploading

        case (.uploading, .uploaded):
            return .done

        case (.checking, .failed), (.exporting, .failed), (.uploading, .failed):
            return .failed
        case (.failed, .retry):
            return .pending

        // 处理过程中照片被编辑：从头开始，按新的内容导出
        case (.checking, .modifiedLocally), (.exporting, .modifiedLocally),
            (.uploading, .modifiedLocally), (.failed, .modifiedLocally),
            (.done, .modifiedLocally):
            return .pending
        // 已在服务端删除的照片被编辑：原图没变，仍然不上传
        case (.skipped, .modifiedLocally), (.pending, .modifiedLocally):
            return self

        // 查询和导出没有可保留的进度，从头开始；上传可以续传（GET /uploads/{id} 返回已收到的分片），
        // 保持 uploading，由备份引擎续传，临时文件已不在时再走 failed
        case (.checking, .interrupted), (.exporting, .interrupted):
            return .pending
        case (.uploading, .interrupted):
            return .uploading

        case (.done, .reconcileMissing):
            return .pending
        case (.skipped, .allowReupload):
            return .pending

        default:
            throw InvalidTransition(state: self, event: event)
        }
    }

    /// 是否正在处理中：App 重新启动时，处于这些状态的资源要收到 `interrupted`。
    public var isInFlight: Bool {
        switch self {
        case .checking, .exporting, .uploading: true
        case .pending, .done, .failed, .skipped: false
        }
    }
}
