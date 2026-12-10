import Foundation
import GRDB
import PhotoNestCore

extension BackupState: DatabaseValueConvertible {}

/// 相册里的一项（扫描结果），来自 PhotoKit
public struct LibraryItem: Sendable, Equatable {
    public var localIdentifier: String
    /// photo / video / live_photo
    public var mediaType: String
    public var createdAt: Date?
    public var modificationDate: Date?
    public var isFavorite: Bool
    /// 服务端的 subtype 取值（live、screenshot、hdr…）
    public var subtypes: [String]

    public init(
        localIdentifier: String, mediaType: String, createdAt: Date?, modificationDate: Date?,
        isFavorite: Bool = false, subtypes: [String] = []
    ) {
        self.localIdentifier = localIdentifier
        self.mediaType = mediaType
        self.createdAt = createdAt
        self.modificationDate = modificationDate
        self.isFavorite = isFavorite
        self.subtypes = subtypes
    }
}

/// 本地数据库中的一条备份记录（文档 03 第 2.7 节）。状态变化只通过 `LocalAssetRecord.apply`。
public struct BackupItem: Codable, Sendable, Equatable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "backup_item"

    public var localIdentifier: String
    public var mediaType: String
    public var createdAt: Date?
    public var modificationDate: Date?
    public var isFavorite: Bool
    /// 逗号分隔的 subtype
    public var subtypes: String
    /// PhotoKit 的云标识（L2），第一次查询时取得
    public var cloudIdentifier: String?
    public var state: BackupState
    public var failures: Int
    public var retryAt: Date?
    public var lastError: String?
    /// 服务端的 Asset ID（done 时）
    public var serverAssetID: String?
    /// 进行中的上传会话（uploading 时）
    public var uploadID: String?
    /// 原始文件名，导出后才知道
    public var title: String?
    /// 原始文件总大小，导出后才知道
    public var size: Int64?
    /// 用户选了“不备份”：不再处理（已在上传的让它传完），也不计入待备份
    public var excluded: Bool
    /// 用户选了“立即备份”的排在前面（数字大的先处理）
    public var priority: Int
    public var updatedAt: Date

    public init(_ item: LibraryItem, now: Date) {
        localIdentifier = item.localIdentifier
        mediaType = item.mediaType
        createdAt = item.createdAt
        modificationDate = item.modificationDate
        isFavorite = item.isFavorite
        subtypes = item.subtypes.joined(separator: ",")
        state = .pending
        failures = 0
        excluded = false
        priority = 0
        updatedAt = now
    }

    public var subtypeList: [String] { subtypes.split(separator: ",").map(String.init) }

    var record: LocalAssetRecord {
        get {
            LocalAssetRecord(
                localIdentifier: localIdentifier, modificationDate: modificationDate, state: state,
                failures: failures, retryAt: retryAt)
        }
        set {
            modificationDate = newValue.modificationDate
            state = newValue.state
            failures = newValue.failures
            retryAt = newValue.retryAt
        }
    }
}

/// 各状态的数量
public struct BackupSummary: Sendable, Equatable {
    public var total = 0
    public var done = 0
    public var skipped = 0
    public var pending = 0
    public var inFlight = 0
    public var failed = 0
    /// 用户选了“不备份”的（不计入上面各项与 total）
    public var excluded = 0
    /// 已备份的原始文件大小（只统计本机上传或导出过的）
    public var doneBytes: Int64 = 0

    public init() {}

    /// 已处理完（服务端已有或不再上传）的比例
    public var fraction: Double {
        total == 0 ? 0 : Double(done + skipped) / Double(total)
    }

    public var remaining: Int { pending + inFlight + failed }
}

/// 扫描相册后数据库的变化
public struct ScanResult: Sendable, Equatable {
    public var added = 0
    public var modified = 0
    public var removed = 0
}

/// 本地备份数据库（文档 03 第 2.1 节 L1）：每个 PHAsset 一条记录。
public final class BackupStore: Sendable {
    private let database: any DatabaseWriter

    /// - Parameter path: 数据库文件；nil 时用内存数据库（测试）
    public init(path: URL?) throws {
        if let path {
            try FileManager.default.createDirectory(
                at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
            database = try DatabasePool(path: path.path)
        } else {
            database = try DatabaseQueue()
        }
        try Self.migrator.migrate(database)
    }

    private static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1") { db in
            try db.create(table: BackupItem.databaseTableName) { t in
                t.primaryKey("localIdentifier", .text)
                t.column("mediaType", .text).notNull()
                t.column("createdAt", .datetime)
                t.column("modificationDate", .datetime)
                t.column("isFavorite", .boolean).notNull()
                t.column("subtypes", .text).notNull()
                t.column("cloudIdentifier", .text)
                t.column("state", .text).notNull().indexed()
                t.column("failures", .integer).notNull()
                t.column("retryAt", .datetime)
                t.column("lastError", .text)
                t.column("serverAssetID", .text)
                t.column("uploadID", .text).indexed()
                t.column("title", .text)
                t.column("size", .integer)
                t.column("updatedAt", .datetime).notNull()
            }
        }
        // v2：相册网格里的“不备份”“立即备份”
        migrator.registerMigration("v2") { db in
            try db.alter(table: BackupItem.databaseTableName) { t in
                t.add(column: "excluded", .boolean).notNull().defaults(to: false)
                t.add(column: "priority", .integer).notNull().defaults(to: 0)
            }
            try db.create(index: "backup_item_createdAt", on: BackupItem.databaseTableName, columns: ["createdAt"])
        }
        return migrator
    }

    /// 合并一次完整扫描的结果：新照片加为 pending，修改过的重新处理，相册中已删除的移除记录
    /// （服务端保留，B-15）。正在上传的不移除，让它传完。
    @discardableResult
    public func applyScan(_ items: [LibraryItem], now: Date) throws -> ScanResult {
        try database.write { db in
            var result = ScanResult()
            var existing = Dictionary(
                uniqueKeysWithValues: try BackupItem.fetchAll(db).map { ($0.localIdentifier, $0) })
            for item in items {
                guard var stored = existing.removeValue(forKey: item.localIdentifier) else {
                    try BackupItem(item, now: now).insert(db)
                    result.added += 1
                    continue
                }
                var changed = false
                var record = stored.record
                if record.noteModification(currentModificationDate: item.modificationDate, now: now) {
                    stored.record = record
                    stored.uploadID = nil
                    stored.lastError = nil
                    result.modified += 1
                    changed = true
                }
                let subtypes = item.subtypes.joined(separator: ",")
                if stored.isFavorite != item.isFavorite || stored.mediaType != item.mediaType
                    || stored.subtypes != subtypes || stored.createdAt != item.createdAt
                {
                    stored.isFavorite = item.isFavorite
                    stored.mediaType = item.mediaType
                    stored.subtypes = subtypes
                    stored.createdAt = item.createdAt
                    changed = true
                }
                if changed {
                    stored.updatedAt = now
                    try stored.update(db)
                }
            }
            for gone in existing.values where gone.state != .uploading {
                try gone.delete(db)
                result.removed += 1
            }
            return result
        }
    }

    /// 等待处理的记录：pending，以及到了重试时间的 failed；不含“不备份”的。“立即备份”的在前，其次新拍的优先。
    public func due(limit: Int, now: Date) throws -> [BackupItem] {
        try database.read { db in
            try BackupItem
                .filter(Column("excluded") == false)
                .filter(
                    Column("state") == BackupState.pending
                        || (Column("state") == BackupState.failed && Column("retryAt") != nil
                            && Column("retryAt") <= now)
                )
                .order(Column("priority").desc, Column("createdAt").desc)
                .limit(limit)
                .fetchAll(db)
        }
    }

    public func item(_ localIdentifier: String) throws -> BackupItem? {
        try database.read { db in try BackupItem.fetchOne(db, key: localIdentifier) }
    }

    public func item(uploadID: String) throws -> BackupItem? {
        try database.read { db in try BackupItem.filter(Column("uploadID") == uploadID).fetchOne(db) }
    }

    /// 应用状态事件，并按需修改其他字段；记录不存在（已从相册删除）时返回 nil
    @discardableResult
    public func apply(
        _ event: BackupEvent, to localIdentifier: String, now: Date,
        change: (inout BackupItem) -> Void = { _ in }
    ) throws -> BackupItem? {
        try database.write { db in
            guard var item = try BackupItem.fetchOne(db, key: localIdentifier) else { return nil }
            var record = item.record
            try record.apply(event, now: now)
            item.record = record
            switch event {
            case .serverHas, .uploaded, .serverDeleted, .retry, .modifiedLocally:
                item.lastError = nil
            default:
                break
            }
            if !item.state.isInFlight { item.uploadID = nil }
            change(&item)
            item.updatedAt = now
            try item.update(db)
            return item
        }
    }

    /// App 重新启动时：查询、导出到一半的回到 pending；上传中的，上传会话还在的继续，不在的记为失败
    public func recoverInterrupted(activeUploadIDs: Set<String>, now: Date) throws {
        let inFlight = try database.read { db in
            try BackupItem.filter([BackupState.checking, BackupState.exporting, BackupState.uploading].contains(Column("state")))
                .fetchAll(db)
        }
        for item in inFlight {
            try apply(.interrupted, to: item.localIdentifier, now: now)
            if item.state == .uploading, !activeUploadIDs.contains(item.uploadID ?? "") {
                try apply(.failed, to: item.localIdentifier, now: now) { $0.lastError = "上传中断" }
            }
        }
    }

    /// 所有 failed 立即重试（用户手动点"重试"）
    @discardableResult
    public func retryAllFailed(now: Date) throws -> Int {
        let failed = try database.read { db in
            try String.fetchAll(
                db,
                BackupItem.select(Column("localIdentifier"))
                    .filter(Column("state") == BackupState.failed && Column("excluded") == false))
        }
        for id in failed { try apply(.retry, to: id, now: now) }
        return failed.count
    }

    public func failedItems(limit: Int = 500) throws -> [BackupItem] {
        try database.read { db in
            try BackupItem.filter(Column("state") == BackupState.failed && Column("excluded") == false)
                .order(Column("updatedAt").desc).limit(limit).fetchAll(db)
        }
    }

    public func summary() throws -> BackupSummary {
        try database.read { db in
            var summary = BackupSummary()
            let rows = try Row.fetchAll(
                db, sql: "SELECT state, COUNT(*) AS n FROM backup_item WHERE excluded = 0 GROUP BY state")
            for row in rows {
                let count: Int = row["n"]
                summary.total += count
                switch BackupState(rawValue: row["state"]) {
                case .done: summary.done += count
                case .skipped: summary.skipped += count
                case .pending: summary.pending += count
                case .failed: summary.failed += count
                case .checking, .exporting, .uploading: summary.inFlight += count
                case nil: break
                }
            }
            summary.excluded = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM backup_item WHERE excluded = 1") ?? 0
            summary.doneBytes = try Int64.fetchOne(
                db, sql: "SELECT COALESCE(SUM(size), 0) FROM backup_item WHERE state = 'done'") ?? 0
            return summary
        }
    }

    // MARK: - 相册网格

    /// 记录总数（相册网格的项目数，含“不备份”的）
    public func count() throws -> Int {
        try database.read { db in try BackupItem.fetchCount(db) }
    }

    /// 相册网格的一页：按拍摄时间从新到旧
    public func page(offset: Int, limit: Int) throws -> [BackupItem] {
        try database.read { db in
            try BackupItem.order(Column("createdAt").desc, Column("localIdentifier"))
                .limit(limit, offset: offset).fetchAll(db)
        }
    }

    /// “不备份” / 恢复备份；返回改动的数量。已备份的（done、skipped）不会设为不备份。
    @discardableResult
    public func setExcluded(_ localIdentifiers: [String], _ excluded: Bool, now: Date) throws -> Int {
        try database.write { db in
            var request = BackupItem.filter(keys: localIdentifiers).filter(Column("excluded") != excluded)
            if excluded {
                request = request.filter(![BackupState.done, BackupState.skipped].contains(Column("state")))
            }
            return try request.updateAll(db, Column("excluded").set(to: excluded), Column("updatedAt").set(to: now))
        }
    }

    /// “立即备份”：恢复备份、失败的立即重试，并排到最前面。返回需要处理的数量（已备份的不算）。
    @discardableResult
    public func prioritize(_ localIdentifiers: [String], now: Date) throws -> Int {
        let failed = try database.write { db in
            let top = try Int.fetchOne(db, sql: "SELECT COALESCE(MAX(priority), 0) FROM backup_item") ?? 0
            try BackupItem.filter(keys: localIdentifiers)
                .updateAll(
                    db, Column("excluded").set(to: false), Column("priority").set(to: top + 1),
                    Column("updatedAt").set(to: now))
            return try String.fetchAll(
                db,
                BackupItem.select(Column("localIdentifier"))
                    .filter(keys: localIdentifiers).filter(Column("state") == BackupState.failed))
        }
        for id in failed { try apply(.retry, to: id, now: now) }
        return try database.read { db in
            try BackupItem.filter(keys: localIdentifiers)
                .filter([BackupState.pending, BackupState.checking, BackupState.exporting, BackupState.uploading]
                    .contains(Column("state")))
                .fetchCount(db)
        }
    }

    /// 清空所有记录（退出登录、换服务器时）
    public func removeAll() throws {
        _ = try database.write { db in try BackupItem.deleteAll(db) }
    }
}
