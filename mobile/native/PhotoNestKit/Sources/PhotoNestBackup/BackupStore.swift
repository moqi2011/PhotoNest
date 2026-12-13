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
    /// 在自动备份的范围内
    public var inScope: Bool

    public init(
        localIdentifier: String, mediaType: String, createdAt: Date?, modificationDate: Date?,
        isFavorite: Bool = false, subtypes: [String] = [], inScope: Bool = true
    ) {
        self.localIdentifier = localIdentifier
        self.mediaType = mediaType
        self.createdAt = createdAt
        self.modificationDate = modificationDate
        self.isFavorite = isFavorite
        self.subtypes = subtypes
        self.inScope = inScope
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
    /// 手动选了要备份（加入相册）。没选、也不在自动备份范围内的只核对服务端是否已有（L2，不导出、不上传）
    public var queued: Bool
    /// 在自动备份的范围内（每次扫描时更新）；开着自动备份时与 queued 一样会上传
    public var inScope: Bool
    /// 备份完成后要加入的云端相册（逗号分隔的 ID），加入后移到 joinedAlbumIDs
    public var albumIDs: String
    /// 本机加入过的云端相册（逗号分隔）；在 Web 端加入的由 App 向服务端查询
    public var joinedAlbumIDs: String
    /// 后选的排在前面（数字大的先处理）
    public var priority: Int
    /// 没选的照片已按云标识核对过（服务端没有）；照片修改后重新核对
    public var checked: Bool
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
        queued = false
        inScope = item.inScope
        albumIDs = ""
        joinedAlbumIDs = ""
        priority = 0
        checked = false
        updatedAt = now
    }

    public var subtypeList: [String] { subtypes.split(separator: ",").map(String.init) }
    public var albumIDList: [String] { albumIDs.split(separator: ",").map(String.init) }
    public var joinedAlbumIDList: [String] { joinedAlbumIDs.split(separator: ",").map(String.init) }

    /// 要上传：手动选的，或开着自动备份时在范围内的
    public func isSelected(autoBackup: Bool) -> Bool { queued || (autoBackup && inScope) }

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

/// 各状态的数量。total 是相册中的全部；pending 只算要上传的（手动选的，或自动备份范围内的）
public struct BackupSummary: Sendable, Equatable {
    public var total = 0
    /// 服务端已有（本机上传的，或核对发现已有的）
    public var done = 0
    public var skipped = 0
    /// 要上传、等待上传
    public var pending = 0
    public var inFlight = 0
    public var failed = 0
    /// 没选、服务端也没有的
    public var notSelected = 0
    /// 要上传的（含已完成的），算进度用
    public var selected = 0
    /// 已备份的原始文件大小（只统计本机上传或导出过的）
    public var doneBytes: Int64 = 0

    public init() {}

    /// 选了要备份的当中已处理完的比例
    public var fraction: Double {
        selected == 0 ? 0 : Double(selected - remaining) / Double(selected)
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
        // v2：手动选择要备份的照片与目标相册。v1 时全部自动备份，升级后只保留进行中与失败的为“已选”
        migrator.registerMigration("v2") { db in
            try db.alter(table: BackupItem.databaseTableName) { t in
                t.add(column: "queued", .boolean).notNull().defaults(to: false)
                t.add(column: "albumIDs", .text).notNull().defaults(to: "")
                t.add(column: "joinedAlbumIDs", .text).notNull().defaults(to: "")
                t.add(column: "priority", .integer).notNull().defaults(to: 0)
                t.add(column: "checked", .boolean).notNull().defaults(to: false)
            }
            try db.execute(
                sql: "UPDATE backup_item SET queued = 1 WHERE state IN ('checking', 'exporting', 'uploading', 'failed')")
            try db.create(index: "backup_item_createdAt", on: BackupItem.databaseTableName, columns: ["createdAt"])
        }
        // v3：恢复按范围自动备份，与手动加入相册并存。扫描改为列出全部照片，记下哪些在范围内（下次扫描时写入）
        migrator.registerMigration("v3") { db in
            try db.alter(table: BackupItem.databaseTableName) { t in
                t.add(column: "inScope", .boolean).notNull().defaults(to: false)
            }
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
                    stored.checked = false
                    result.modified += 1
                    changed = true
                }
                let subtypes = item.subtypes.joined(separator: ",")
                if stored.isFavorite != item.isFavorite || stored.mediaType != item.mediaType
                    || stored.subtypes != subtypes || stored.createdAt != item.createdAt
                    || stored.inScope != item.inScope
                {
                    stored.inScope = item.inScope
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

    /// 要上传（手动选的；`autoBackup` 时还有范围内的）这一条件的 SQL
    private static func selected(autoBackup: Bool) -> SQLExpression {
        autoBackup ? (Column("queued") == true || Column("inScope") == true) : (Column("queued") == true)
    }

    /// 等待上传的记录：要上传的 pending，以及到了重试时间的 failed。手动选的在前（后选的更前），其次新拍的优先。
    public func due(limit: Int, now: Date, autoBackup: Bool = false) throws -> [BackupItem] {
        try database.read { db in
            try BackupItem
                .filter(Self.selected(autoBackup: autoBackup))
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
                    .filter(Column("state") == BackupState.failed))
        }
        for id in failed { try apply(.retry, to: id, now: now) }
        return failed.count
    }

    public func failedItems(limit: Int = 500) throws -> [BackupItem] {
        try database.read { db in
            try BackupItem.filter(Column("state") == BackupState.failed)
                .order(Column("updatedAt").desc).limit(limit).fetchAll(db)
        }
    }

    public func summary(autoBackup: Bool = false) throws -> BackupSummary {
        try database.read { db in
            var summary = BackupSummary()
            let rows = try Row.fetchAll(
                db,
                sql: """
                    SELECT state, (queued OR (? AND inScope)) AS selected, COUNT(*) AS n
                    FROM backup_item GROUP BY state, selected
                    """, arguments: [autoBackup])
            for row in rows {
                let count: Int = row["n"]
                let selected: Bool = row["selected"]
                summary.total += count
                if selected { summary.selected += count }
                switch BackupState(rawValue: row["state"]) {
                case .done: summary.done += count
                case .skipped: summary.skipped += count
                case .pending: if selected { summary.pending += count } else { summary.notSelected += count }
                case .failed: summary.failed += count
                case .checking, .exporting, .uploading: summary.inFlight += count
                case nil: break
                }
            }
            summary.doneBytes = try Int64.fetchOne(
                db, sql: "SELECT COALESCE(SUM(size), 0) FROM backup_item WHERE state = 'done'") ?? 0
            return summary
        }
    }

    // MARK: - 核对没选的照片（L2）

    /// 不上传、还没核对过的照片，新拍的优先
    public func unchecked(limit: Int, autoBackup: Bool = false) throws -> [BackupItem] {
        try database.read { db in
            try BackupItem
                .filter(!Self.selected(autoBackup: autoBackup))
                .filter(Column("checked") == false && Column("state") == BackupState.pending)
                .order(Column("createdAt").desc).limit(limit).fetchAll(db)
        }
    }

    /// 核对过、服务端没有：留在 pending，不再重复核对
    public func markChecked(_ localIdentifier: String, cloudIdentifier: String?, now: Date) throws {
        try database.write { db in
            try BackupItem.filter(key: localIdentifier)
                .updateAll(
                    db, Column("checked").set(to: true), Column("cloudIdentifier").set(to: cloudIdentifier),
                    Column("updatedAt").set(to: now))
        }
    }

    // MARK: - 相册网格

    /// 相册网格中的照片：[notBackedUp] 时只要还没备份的（不含已备份与服务端已彻底删除的）
    private func gridItems(notBackedUp: Bool) -> QueryInterfaceRequest<BackupItem> {
        notBackedUp
            ? BackupItem.filter(![BackupState.done.rawValue, BackupState.skipped.rawValue].contains(Column("state")))
            : BackupItem.all()
    }

    /// 记录总数（相册网格的项目数）
    public func count(notBackedUp: Bool = false) throws -> Int {
        try database.read { db in try gridItems(notBackedUp: notBackedUp).fetchCount(db) }
    }

    /// 相册网格的一页：按拍摄时间从新到旧
    public func page(offset: Int, limit: Int, notBackedUp: Bool = false) throws -> [BackupItem] {
        try database.read { db in
            try gridItems(notBackedUp: notBackedUp).order(Column("createdAt").desc, Column("localIdentifier"))
                .limit(limit, offset: offset).fetchAll(db)
        }
    }

    /// 按拍摄日期（手机的时区）分组的数量，顺序与 [page] 一致（从新到旧，没有拍摄时间的在最后，day 为 nil）
    public func days(notBackedUp: Bool = false) throws -> [(day: String?, count: Int)] {
        try database.read { db in
            let filter = notBackedUp ? "WHERE state NOT IN ('done', 'skipped')" : ""
            let rows = try Row.fetchAll(
                db,
                sql: """
                    SELECT date(createdAt, 'localtime') AS day, COUNT(*) AS n FROM backup_item \(filter)
                    GROUP BY day ORDER BY day IS NULL, day DESC
                    """)
            return rows.map { (day: $0["day"], count: $0["n"]) }
        }
    }

    /// 选中的照片要备份（到 `albumID`，nil 表示只进照片库）：排到最前面，失败的立即重试；已备份的只加入相册。
    /// 返回要上传的数量（已备份的不算）。
    @discardableResult
    public func queue(_ localIdentifiers: [String], albumID: String?, now: Date) throws -> Int {
        let failed = try database.write { db in
            let top = try Int.fetchOne(db, sql: "SELECT COALESCE(MAX(priority), 0) FROM backup_item") ?? 0
            for var item in try BackupItem.filter(keys: localIdentifiers).fetchAll(db) {
                if item.state != .done, item.state != .skipped {
                    item.queued = true
                    item.priority = top + 1
                }
                if let albumID, item.state != .skipped, !item.albumIDList.contains(albumID) {
                    item.albumIDs = (item.albumIDList + [albumID]).joined(separator: ",")
                }
                item.updatedAt = now
                try item.update(db)
            }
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

    /// 取消备份：还没开始上传的不再上传，也不再加入相册；正在上传的让它传完。返回取消的数量。
    /// 开着自动备份时范围内的照片仍会自动上传，只是不再加入相册。
    /// 备份引擎这一批中正在核对、等待导出的（checking、exporting）只去掉“已选”，由引擎在导出前放回 pending。
    @discardableResult
    public func unqueue(_ localIdentifiers: [String], now: Date) throws -> Int {
        let ids = try database.read { db in
            try String.fetchAll(
                db,
                BackupItem.select(Column("localIdentifier")).filter(keys: localIdentifiers)
                    .filter(Column("queued") == true)
                    .filter(
                        [BackupState.pending, BackupState.failed, BackupState.checking, BackupState.exporting]
                            .contains(Column("state"))))
        }
        for id in ids where try item(id)?.state == .failed { try apply(.retry, to: id, now: now) }
        try database.write { db in
            try BackupItem.filter(keys: ids)
                .updateAll(
                    db, Column("queued").set(to: false), Column("albumIDs").set(to: ""), Column("priority").set(to: 0),
                    Column("failures").set(to: 0), Column("checked").set(to: false), Column("updatedAt").set(to: now))
        }
        return ids.count
    }

    /// 已备份、还要加入相册的：按相册分组的 (相册, [(localIdentifier, 服务端 Asset ID)])
    public func pendingAlbumAdditions() throws -> [String: [(localIdentifier: String, assetID: String)]] {
        let items = try database.read { db in
            try BackupItem.filter(Column("albumIDs") != "" && Column("state") == BackupState.done)
                .filter(Column("serverAssetID") != nil).fetchAll(db)
        }
        var result: [String: [(localIdentifier: String, assetID: String)]] = [:]
        for item in items {
            for album in item.albumIDList { result[album, default: []].append((item.localIdentifier, item.serverAssetID!)) }
        }
        return result
    }

    /// 加入相册后（`joined`）或相册已不存在时清除这些记录中待加入的这个相册；服务端已删除的照片不会再加入相册，一并清除
    public func clearAlbum(_ albumID: String, from localIdentifiers: [String], joined: Bool = true, now: Date) throws {
        try database.write { db in
            for var item in try BackupItem.filter(keys: localIdentifiers).fetchAll(db) {
                item.albumIDs = item.albumIDList.filter { $0 != albumID }.joined(separator: ",")
                if joined, !item.joinedAlbumIDList.contains(albumID) {
                    item.joinedAlbumIDs = (item.joinedAlbumIDList + [albumID]).joined(separator: ",")
                }
                item.updatedAt = now
                try item.update(db)
            }
            try BackupItem.filter(Column("state") == BackupState.skipped && Column("albumIDs") != "")
                .updateAll(db, Column("albumIDs").set(to: ""))
        }
    }

    /// 在相册 `albumID` 下取消勾选还没加入相册的：不再加入这个相册；没有别的待加入相册时取消上传（同 `unqueue`）。
    /// 返回改动的数量
    @discardableResult
    public func cancelAlbum(_ albumID: String, from localIdentifiers: [String], now: Date) throws -> Int {
        let (changed, emptied) = try database.write { db -> (Int, [String]) in
            var changed = 0
            var emptied: [String] = []
            for var item in try BackupItem.filter(keys: localIdentifiers).fetchAll(db)
            where item.albumIDList.contains(albumID) {
                item.albumIDs = item.albumIDList.filter { $0 != albumID }.joined(separator: ",")
                item.updatedAt = now
                try item.update(db)
                changed += 1
                if item.albumIDs.isEmpty { emptied.append(item.localIdentifier) }
            }
            return (changed, emptied)
        }
        try unqueue(emptied, now: now)
        return changed
    }

    /// 相册删除后：所有记录都不再待加入、也不再算作这个相册的成员；已选的照片仍然备份
    public func forgetAlbum(_ albumID: String, now: Date = Date()) throws {
        try database.write { db in
            let items = try BackupItem.filter(
                Column("albumIDs").like("%\(albumID)%") || Column("joinedAlbumIDs").like("%\(albumID)%")
            ).fetchAll(db)
            for var item in items {
                item.albumIDs = item.albumIDList.filter { $0 != albumID }.joined(separator: ",")
                item.joinedAlbumIDs = item.joinedAlbumIDList.filter { $0 != albumID }.joined(separator: ",")
                item.updatedAt = now
                try item.update(db)
            }
        }
    }

    /// 从相册移除后：不再算作这个相册的成员（也不再待加入）
    public func leaveAlbum(_ albumID: String, from localIdentifiers: [String], now: Date) throws {
        try database.write { db in
            for var item in try BackupItem.filter(keys: localIdentifiers).fetchAll(db) {
                item.albumIDs = item.albumIDList.filter { $0 != albumID }.joined(separator: ",")
                item.joinedAlbumIDs = item.joinedAlbumIDList.filter { $0 != albumID }.joined(separator: ",")
                item.updatedAt = now
                try item.update(db)
            }
        }
    }

    /// 要加入相册 `albumID`、还没加入的（等待上传、上传中、失败），新拍的在前
    public func pendingItems(albumID: String) throws -> [BackupItem] {
        try database.read { db in
            try BackupItem.filter(sql: "',' || albumIDs || ',' LIKE ?", arguments: ["%,\(albumID),%"])
                .order(Column("createdAt").desc).fetchAll(db)
        }
    }

    /// 服务端 Asset ID 对应的本机照片（相册页优先用本机缩略图）
    public func localIdentifiers(forAssetIDs assetIDs: [String]) throws -> [String: String] {
        try database.read { db in
            var result: [String: String] = [:]
            for item in try BackupItem.filter(assetIDs.contains(Column("serverAssetID"))).fetchAll(db) {
                if let id = item.serverAssetID { result[id] = item.localIdentifier }
            }
            return result
        }
    }

    /// 从相册移除（按服务端 ID）后：本机记录不再算作这个相册的成员
    public func leaveAlbum(_ albumID: String, assetIDs: [String], now: Date) throws {
        let ids = Array(try localIdentifiers(forAssetIDs: assetIDs).values)
        try leaveAlbum(albumID, from: ids, now: now)
    }

    /// 清空所有记录（退出登录、换服务器时）
    public func removeAll() throws {
        _ = try database.write { db in try BackupItem.deleteAll(db) }
    }
}
