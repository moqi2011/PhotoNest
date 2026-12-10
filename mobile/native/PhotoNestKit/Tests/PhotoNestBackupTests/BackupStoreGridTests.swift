import Foundation
import GRDB
import PhotoNestCore
import Testing

@testable import PhotoNestBackup

/// 相册网格用到的：分页、“不备份”、“立即备份”
@Suite("本地数据库：相册网格")
struct BackupStoreGridTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func store(_ ids: [String]) throws -> BackupStore {
        let store = try BackupStore(path: nil)
        // 越靠后的拍摄时间越新
        let items = ids.enumerated().map { index, id in
            LibraryItem(
                localIdentifier: id, mediaType: "photo", createdAt: Date(timeIntervalSince1970: Double(index) * 100),
                modificationDate: nil)
        }
        try store.applyScan(items, now: now)
        return store
    }

    @Test("分页按拍摄时间从新到旧")
    func pages() throws {
        let store = try store(["a", "b", "c", "d", "e"])
        #expect(try store.count() == 5)
        #expect(try store.page(offset: 0, limit: 2).map(\.localIdentifier) == ["e", "d"])
        #expect(try store.page(offset: 4, limit: 2).map(\.localIdentifier) == ["a"])
    }

    @Test("不备份的不再处理、不计入待备份与失败，已备份的不受影响；恢复后照常处理")
    func excluded() throws {
        let store = try store(["d", "a", "b", "c"])
        try store.apply(.startCheck, to: "c", now: now)
        try store.apply(.failed, to: "c", now: now)

        try store.apply(.startCheck, to: "d", now: now)
        try store.apply(.serverHas, to: "d", now: now)

        #expect(try store.setExcluded(["a", "c", "d"], true, now: now) == 2)  // 已备份的 d 不受影响
        #expect(try store.item("d")?.excluded == false)
        #expect(try store.setExcluded(["a"], true, now: now) == 0)  // 已经是了
        #expect(try store.due(limit: 10, now: now.addingTimeInterval(86_400)).map(\.localIdentifier) == ["b"])
        #expect(try store.failedItems().isEmpty)
        #expect(try store.retryAllFailed(now: now) == 0)
        var summary = try store.summary()
        #expect((summary.total, summary.done, summary.pending, summary.failed, summary.excluded) == (2, 1, 1, 0, 2))

        try store.setExcluded(["a"], false, now: now)
        #expect(try store.due(limit: 10, now: now).map(\.localIdentifier) == ["b", "a"])
        summary = try store.summary()
        #expect((summary.total, summary.excluded) == (3, 1))
    }

    @Test("立即备份：排到最前面，失败的立即重试，不备份的恢复")
    func prioritize() throws {
        let store = try store(["a", "b", "c", "d"])
        try store.apply(.startCheck, to: "b", now: now)
        try store.apply(.failed, to: "b", now: now)  // 还没到重试时间
        try store.setExcluded(["c"], true, now: now)
        try store.apply(.startCheck, to: "d", now: now)
        try store.apply(.serverHas, to: "d", now: now)  // 已备份

        #expect(try store.prioritize(["a", "b", "c", "d"], now: now) == 3)

        #expect(try store.item("b")?.state == .pending)
        #expect(try store.item("c")?.excluded == false)
        // 选中的排在前面（同一批内仍是新拍的优先）
        #expect(try store.due(limit: 10, now: now).map(\.localIdentifier) == ["c", "b", "a"])

        // 之后再选的排在更前面
        try store.applyScan(
            (0..<5).map {
                LibraryItem(
                    localIdentifier: ["a", "b", "c", "d", "e"][$0], mediaType: "photo",
                    createdAt: Date(timeIntervalSince1970: Double($0) * 100), modificationDate: nil)
            }, now: now)
        try store.prioritize(["a"], now: now)
        #expect(try store.due(limit: 10, now: now).map(\.localIdentifier) == ["a", "c", "b", "e"])
    }

    @Test("扫描保留“不备份”；照片被编辑后仍不备份")
    func rescanKeepsExclusion() throws {
        let store = try store(["a"])
        try store.setExcluded(["a"], true, now: now)
        try store.applyScan(
            [
                LibraryItem(
                    localIdentifier: "a", mediaType: "photo", createdAt: Date(timeIntervalSince1970: 0),
                    modificationDate: now)
            ], now: now)
        #expect(try store.item("a")?.excluded == true)
        #expect(try store.due(limit: 10, now: now).isEmpty)
    }

    @Test("旧版本（v1）的数据库升级后记录保留，默认都备份")
    func migratesFromV1() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("v1-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: path) }
        let old = try DatabaseQueue(path: path.path)
        try old.write { db in
            try db.execute(
                sql: """
                    CREATE TABLE grdb_migrations (identifier TEXT NOT NULL PRIMARY KEY);
                    INSERT INTO grdb_migrations VALUES ('v1');
                    CREATE TABLE backup_item (
                      localIdentifier TEXT PRIMARY KEY, mediaType TEXT NOT NULL, createdAt DATETIME,
                      modificationDate DATETIME, isFavorite BOOLEAN NOT NULL, subtypes TEXT NOT NULL,
                      cloudIdentifier TEXT, state TEXT NOT NULL, failures INTEGER NOT NULL, retryAt DATETIME,
                      lastError TEXT, serverAssetID TEXT, uploadID TEXT, title TEXT, size INTEGER,
                      updatedAt DATETIME NOT NULL);
                    INSERT INTO backup_item (localIdentifier, mediaType, isFavorite, subtypes, state, failures, updatedAt)
                      VALUES ('old', 'photo', 0, '', 'done', 0, '2026-01-01 00:00:00.000');
                    """)
        }
        try old.close()

        let store = try BackupStore(path: path)
        let item = try #require(try store.item("old"))
        #expect(item.state == .done)
        #expect(item.excluded == false)
        #expect(item.priority == 0)
    }
}
