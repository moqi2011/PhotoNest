import Foundation
import GRDB
import PhotoNestCore
import Testing

@testable import PhotoNestBackup

/// 相册网格用到的：分页、选择要备份的照片与目标相册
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

    @Test("删除相册后不再待加入、也不算成员，照片仍然备份")
    func forgetAlbum() throws {
        let store = try store(["a", "b", "c"])
        try store.queue(["a", "b"], albumID: "album-1", now: now)
        try store.queue(["b"], albumID: "album-2", now: now)
        try store.apply(.startCheck, to: "c", now: now)
        try store.apply(.serverHas, to: "c", now: now)
        try store.queue(["c"], albumID: "album-1", now: now)
        try store.clearAlbum("album-1", from: ["c"], now: now)
        #expect(try store.item("c")?.joinedAlbumIDList == ["album-1"])

        try store.forgetAlbum("album-1", now: now)
        #expect(try store.item("a")?.albumIDList == [])
        #expect(try store.item("b")?.albumIDList == ["album-2"])
        #expect(try store.item("c")?.joinedAlbumIDList == [])
        #expect(try store.item("a")?.queued == true)  // 仍然备份
    }

    @Test("只看未备份的；按天分组的数量与分页顺序一致，没有拍摄时间的在最后")
    func notBackedUpAndDays() throws {
        let store = try BackupStore(path: nil)
        let day = 86400.0
        let base = 1_800_000_000.0 - 1_800_000_000.0.truncatingRemainder(dividingBy: day) + 3600 * 12
        let items = [("a", base), ("b", base + 60), ("c", base + day), ("d", base + day * 3)].map { id, t in
            LibraryItem(localIdentifier: id, mediaType: "photo", createdAt: Date(timeIntervalSince1970: t), modificationDate: nil)
        } + [LibraryItem(localIdentifier: "x", mediaType: "photo", createdAt: nil, modificationDate: nil)]
        try store.applyScan(items, now: now)
        try store.apply(.startCheck, to: "c", now: now)
        try store.apply(.serverHas, to: "c", now: now)

        // 测试镜像的时区是 UTC：本地日期就是 UTC 日期
        let days = try store.days()
        #expect(days.map(\.count) == [1, 1, 2, 1])
        #expect(days.last?.day == nil && days.first?.day != nil)
        #expect(try store.page(offset: 0, limit: 10).map(\.localIdentifier) == ["d", "c", "b", "a", "x"])

        #expect(try store.count(notBackedUp: true) == 4)
        #expect(try store.page(offset: 0, limit: 10, notBackedUp: true).map(\.localIdentifier) == ["d", "b", "a", "x"])
        #expect(try store.days(notBackedUp: true).map(\.count) == [1, 2, 1])
    }

    @Test("选中后才上传；后选的排在前面，失败的立即重试，已备份的不重复上传")
    func queue() throws {
        let store = try store(["a", "b", "c", "d", "e"])
        #expect(try store.due(limit: 10, now: now).isEmpty)  // 没选的不上传

        try store.queue(["b"], albumID: nil, now: now)
        try store.apply(.startCheck, to: "b", now: now)
        try store.apply(.failed, to: "b", now: now)  // 还没到重试时间
        try store.apply(.startCheck, to: "d", now: now)
        try store.apply(.serverHas, to: "d", now: now)  // 已备份

        #expect(try store.queue(["a", "b", "d"], albumID: "album-1", now: now) == 2)
        #expect(try store.item("b")?.state == .pending)
        #expect(try store.item("d")?.queued == false)  // 已备份的只加入相册
        #expect(try store.item("d")?.albumIDs == "album-1")
        #expect(try store.due(limit: 10, now: now).map(\.localIdentifier) == ["b", "a"])

        try store.queue(["e"], albumID: "album-2", now: now)
        try store.queue(["a"], albumID: "album-2", now: now)
        #expect(try store.due(limit: 10, now: now).map(\.localIdentifier) == ["a", "e", "b"])
        #expect(try store.item("a")?.albumIDList == ["album-1", "album-2"])

        let summary = try store.summary()
        #expect((summary.total, summary.done, summary.pending, summary.notSelected, summary.selected) == (5, 1, 3, 1, 3))
    }

    @Test("取消备份：pending、failed 回到未选；照片被编辑后没选的重新核对")
    func unqueue() throws {
        let store = try store(["a", "b"])
        try store.queue(["a", "b"], albumID: "album-1", now: now)
        try store.apply(.startCheck, to: "b", now: now)
        try store.apply(.failed, to: "b", now: now)

        #expect(try store.unqueue(["a", "b"], now: now) == 2)
        for id in ["a", "b"] {
            let item = try #require(try store.item(id))
            #expect((item.state, item.queued, item.albumIDs, item.failures) == (.pending, false, "", 0))
        }
        #expect(try store.failedItems().isEmpty)

        try store.markChecked("a", cloudIdentifier: "C", now: now)
        #expect(try store.unchecked(limit: 10).map(\.localIdentifier) == ["b"])
        try store.applyScan(
            [
                LibraryItem(localIdentifier: "a", mediaType: "photo", createdAt: Date(timeIntervalSince1970: 0), modificationDate: now),
                LibraryItem(localIdentifier: "b", mediaType: "photo", createdAt: Date(timeIntervalSince1970: 100), modificationDate: nil),
            ], now: now)
        #expect(try store.unchecked(limit: 10).map(\.localIdentifier) == ["b", "a"])
    }

    @Test("相册下取消勾选：不再加入这个相册；没有别的待加入相册时取消上传。从相册移除后不再算成员")
    func albumMembership() throws {
        let store = try store(["a", "b", "c"])
        try store.queue(["a", "b"], albumID: "A", now: now)
        try store.queue(["b"], albumID: "B", now: now)

        #expect(try store.cancelAlbum("A", from: ["a", "b", "c"], now: now) == 2)
        #expect(try store.item("a")?.queued == false)  // 只为 A 选的：取消上传
        let b = try #require(try store.item("b"))
        #expect((b.queued, b.albumIDs) == (true, "B"))  // 还要加入 B：继续上传

        // 加入后记为成员；移除后不再是
        try store.apply(.startCheck, to: "c", now: now)
        try store.apply(.serverHas, to: "c", now: now) { $0.serverAssetID = "s-c" }
        try store.queue(["c"], albumID: "A", now: now)
        try store.clearAlbum("A", from: ["c"], now: now)
        #expect(try store.item("c")?.joinedAlbumIDList == ["A"])
        try store.leaveAlbum("A", assetIDs: ["s-c"], now: now)
        #expect(try store.item("c")?.joinedAlbumIDs == "")

        // 相册页：还没加入的，按相册
        try store.queue(["a"], albumID: "AB", now: now)
        #expect(try store.pendingItems(albumID: "B").map(\.localIdentifier) == ["b"])
        #expect(try store.pendingItems(albumID: "AB").map(\.localIdentifier) == ["a"])
        #expect(try store.localIdentifiers(forAssetIDs: ["s-c", "x"]) == ["s-c": "c"])
    }

    @Test("旧版本（v1）的数据库升级后记录保留，失败的仍算选中；是否在备份范围内由下次扫描写入")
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
                      VALUES ('old', 'photo', 0, '', 'done', 0, '2026-01-01 00:00:00.000'),
                             ('failed', 'photo', 0, '', 'failed', 1, '2026-01-01 00:00:00.000');
                    """)
        }
        try old.close()

        let store = try BackupStore(path: path)
        let item = try #require(try store.item("old"))
        #expect(item.state == .done)
        #expect(item.queued == false)
        #expect(try store.item("failed")?.queued == true)  // 失败的仍在要备份的列表中
        #expect(item.inScope == false)

        try store.applyScan(
            [LibraryItem(localIdentifier: "old", mediaType: "photo", createdAt: nil, modificationDate: nil, inScope: true)],
            now: now)
        #expect(try store.item("old")?.inScope == true)
    }
}
