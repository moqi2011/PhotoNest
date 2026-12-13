import Foundation
import PhotoNestAPI
import PhotoNestCore
import Testing

@testable import PhotoNestBackup

// MARK: - 模拟实现

final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: Value
    init(_ value: Value) { _value = value }
    var value: Value {
        get { lock.withLock { _value } }
        set { lock.withLock { _value = newValue } }
    }
    func update<R>(_ body: (inout Value) -> R) -> R { lock.withLock { body(&_value) } }
}

/// 模拟相册：每项的原始文件内容是固定字节，Live Photo 另有配对视频
final class FakeLibrary: PhotoLibrary {
    struct Entry {
        var item: LibraryItem
        var cloud: String?
        var content: Data
        var liveVideo: Data?
        var failure: String?
        /// 所在的本机相簿（备份范围按相簿时用）
        var albums: [String] = []
    }

    let entries = Locked<[Entry]>([])
    let exports = Locked<[String]>([])

    func add(
        _ id: String, cloud: String? = nil, bytes: Int = 10, live: Bool = false, created: TimeInterval = 0,
        albums: [String] = []
    ) {
        let item = LibraryItem(
            localIdentifier: id, mediaType: live ? "live_photo" : "photo",
            createdAt: Date(timeIntervalSince1970: 1_700_000_000 + created), modificationDate: nil,
            subtypes: live ? ["live"] : [])
        entries.update {
            $0.append(
                Entry(
                    item: item, cloud: cloud, content: Data(repeating: UInt8(ascii: "a"), count: bytes),
                    liveVideo: live ? Data(repeating: 1, count: 6) : nil, albums: albums))
        }
    }

    let scans = Locked(0)

    func items(scope: BackupScope) async throws -> [LibraryItem] {
        scans.update { $0 += 1 }
        return entries.value.map { entry in
            var item = entry.item
            item.inScope = scope.allPhotos || !Set(entry.albums).isDisjoint(with: scope.albumIDs)
            return item
        }
    }

    func cloudIdentifiers(for localIdentifiers: [String]) async -> [String: String] {
        var result: [String: String] = [:]
        for entry in entries.value where localIdentifiers.contains(entry.item.localIdentifier) {
            result[entry.item.localIdentifier] = entry.cloud
        }
        return result
    }

    func export(_ localIdentifier: String, to directory: URL) async throws -> ExportedAsset {
        exports.update { $0.append(localIdentifier) }
        let entry = try #require(entries.value.first { $0.item.localIdentifier == localIdentifier })
        if let failure = entry.failure { throw CocoaError(.fileReadUnknown, userInfo: [NSLocalizedDescriptionKey: failure]) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var resources: [ExportedResource] = []
        let original = directory.appendingPathComponent("\(localIdentifier).HEIC")
        try entry.content.write(to: original)
        resources.append(
            ExportedResource(
                role: "original", url: original, size: Int64(entry.content.count), sha256: "sha-\(localIdentifier)",
                filename: "\(localIdentifier).HEIC", mimeType: "image/heic"))
        if let video = entry.liveVideo {
            let url = directory.appendingPathComponent("\(localIdentifier).MOV")
            try video.write(to: url)
            resources.append(
                ExportedResource(
                    role: "live_video", url: url, size: Int64(video.count), sha256: "sha-\(localIdentifier)-mov",
                    filename: "\(localIdentifier).MOV", mimeType: "video/quicktime"))
        }
        return ExportedAsset(mediaType: entry.item.mediaType, resources: resources)
    }
}

/// 模拟服务端：按云标识或哈希判断是否已有，分片大小 4 字节
final class FakeServer: BackupServer {
    let cloudOnServer = Locked<Set<String>>([])
    let shaOnServer = Locked<Set<String>>([])
    let deletedSha = Locked<Set<String>>([])
    let created = Locked<[Components.Schemas.UploadCreateRequest]>([])
    let completed = Locked<[String]>([])
    let refreshes = Locked(0)
    let checks = Locked<[[CheckQuery]]>([])

    func check(_ queries: [CheckQuery]) async throws -> [String: CheckOutcome] {
        checks.update { $0.append(queries) }
        var result: [String: CheckOutcome] = [:]
        for query in queries {
            if let cloud = query.cloudIdentifier, cloudOnServer.value.contains(cloud) {
                result[query.key] = .exists(assetID: "asset-\(cloud)")
            } else if let sha = query.sha256, deletedSha.value.contains(sha) {
                result[query.key] = .deleted
            } else if let sha = query.sha256, shaOnServer.value.contains(sha) {
                result[query.key] = .exists(assetID: "asset-\(sha)")
            } else {
                result[query.key] = .missing
            }
        }
        return result
    }

    func createUpload(_ request: Components.Schemas.UploadCreateRequest) async throws -> Components.Schemas.UploadSession {
        let index = created.update { requests in
            requests.append(request)
            return requests.count
        }
        return .init(
            id: "upload-\(index)", status: "pending", chunkSize: 4, expiresAt: Date(), assetId: nil,
            files: request.files.map {
                .init(role: $0.role.rawValue, totalChunks: Int(($0.size + 3) / 4), receivedChunks: [])
            })
    }

    func complete(uploadID: String) async throws -> String {
        completed.update { $0.append(uploadID) }
        return "asset-\(uploadID)"
    }

    func accessToken(minValidity: TimeInterval) async throws -> String { "token-\(refreshes.value)" }

    func refresh() async throws -> Credentials {
        refreshes.update { $0 += 1 }
        return Credentials(access: "a", refresh: "r", deviceID: "d")
    }

    func chunkURL(uploadID: String, role: String, index: Int) -> URL {
        URL(string: "http://server/api/v1/uploads/\(uploadID)/files/\(role)/chunks/\(index)")!
    }

    /// 加入相册的记录；missingAlbums 中的相册返回 404
    let albums = Locked<[String: [String]]>([:])
    let missingAlbums = Locked<Set<String>>([])

    func addToAlbum(_ albumID: String, assetIDs: [String]) async throws -> Bool {
        if missingAlbums.value.contains(albumID) { return false }
        albums.update { $0[albumID, default: []] += assetIDs }
        return true
    }
}

/// 模拟后台会话：只记录排队的分片，由测试决定它们何时、以什么结果结束
final class FakeScheduler: ChunkScheduler {
    struct Scheduled { var tag: ChunkTag; var file: URL; var token: String }
    let scheduled = Locked<[Scheduled]>([])

    func schedule(_ tag: ChunkTag, file: URL, url: URL, token: String) async {
        scheduled.update { $0.append(Scheduled(tag: tag, file: file, token: token)) }
    }

    func activeTags() async -> [ChunkTag] { scheduled.value.map(\.tag) }
    func cancelAll() async { scheduled.value = [] }

    /// 取出所有排队的分片
    func drain() -> [Scheduled] {
        scheduled.update { chunks in
            let all = chunks
            chunks = []
            return all
        }
    }
}

struct Harness {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("BackupEngineTests-\(UUID().uuidString)")
    let library = FakeLibrary()
    let server = FakeServer()
    let scheduler = FakeScheduler()
    let store: BackupStore
    let coordinator: UploadCoordinator
    let engine: BackupEngine
    let now = Locked(Date(timeIntervalSince1970: 1_800_000_000))
    let pause = Locked<String?>(nil)
    /// 默认关闭自动备份：多数测试只上传手动选的
    let settings = Locked(BackupSettings.manualOnly)

    init(maxAttempts: Int = 3) throws {
        store = try BackupStore(path: nil)
        let log = EventLog(fileURL: directory.appendingPathComponent("log.txt"))
        let server = self.server
        let now = self.now
        let pause = self.pause
        let settings = self.settings
        coordinator = UploadCoordinator(
            chunkDirectory: directory.appendingPathComponent("chunks"),
            book: UploadBook(fileURL: directory.appendingPathComponent("uploads.json")), store: store, log: log,
            scheduler: scheduler, maxAttempts: maxAttempts, clock: { now.value }, server: { server })
        engine = BackupEngine(
            library: library, store: store, coordinator: coordinator,
            exportDirectory: directory.appendingPathComponent("exports"), log: log, clock: { now.value },
            settings: { settings.value }, pauseReason: { pause.value }, server: { server })
    }

    /// 让所有排队的分片以同一个结果结束
    func finishChunks(status: Int? = 204, error: String? = nil) async {
        for chunk in scheduler.drain() {
            await coordinator.chunkFinished(chunk.tag, status: status, error: error)
        }
    }

    func state(_ id: String) throws -> BackupState? { try store.item(id)?.state }

    /// 选中相册中的全部照片要备份（以前是自动全部备份，多数测试按这个前提写）
    func selectAll(albumID: String? = nil) async throws {
        let items = library.entries.value.map(\.item)  // 不计入扫描次数
        try store.applyScan(items, now: now.value)
        try store.queue(items.map(\.localIdentifier), albumID: albumID, now: now.value)
    }

    func files(in name: String) -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: directory.appendingPathComponent(name).path)) ?? []
    }
}

// MARK: - 测试

@Suite("备份引擎")
struct BackupEngineTests {
    @Test("L2 云标识、L3 哈希命中的不上传；其余上传，分片全部完成后提交并记为 done")
    func dedupeAndUpload() async throws {
        let h = try Harness()
        h.library.add("cloud-hit", cloud: "C1", created: 3)
        h.library.add("hash-hit", created: 2)
        h.library.add("new", bytes: 10, created: 1)
        h.server.cloudOnServer.value = ["C1"]
        h.server.shaOnServer.value = ["sha-hash-hit"]

        try await h.selectAll()
        await h.engine.start()

        #expect(try h.state("cloud-hit") == .done)
        #expect(try h.store.item("cloud-hit")?.serverAssetID == "asset-C1")
        // 云标识命中的不导出
        #expect(h.library.exports.value == ["hash-hit", "new"])
        #expect(try h.state("hash-hit") == .done)
        #expect(try h.state("new") == .uploading)
        // 10 字节、每片 4 字节 → 3 片；导出的原始文件切完就删除
        #expect(h.scheduler.scheduled.value.map(\.tag.index) == [0, 1, 2])
        #expect(h.files(in: "chunks").count == 3)
        #expect(h.files(in: "exports").isEmpty)
        let request = try #require(h.server.created.value.first)
        #expect(request.meta?.localIdentifier == "new")
        #expect(request.files.map(\.sha256) == ["sha-new"])

        await h.finishChunks()

        #expect(h.server.completed.value == ["upload-1"])
        let item = try #require(try h.store.item("new"))
        #expect(item.state == .done)
        #expect(item.serverAssetID == "asset-upload-1")
        #expect(item.title == "new.HEIC")
        #expect(item.size == 10)
        #expect(h.files(in: "chunks").isEmpty)
        #expect(await h.coordinator.activeUploads().isEmpty)
        let summary = try h.store.summary()
        #expect(summary.done == 3 && summary.total == 3 && summary.fraction == 1)
    }

    @Test("Live Photo 两个文件一起上传，都到齐才提交")
    func livePhoto() async throws {
        let h = try Harness()
        h.library.add("live", bytes: 4, live: true)

        try await h.selectAll()
        await h.engine.start()

        let request = try #require(h.server.created.value.first)
        #expect(request._type == .livePhoto)
        #expect(request.files.map(\.role) == [.original, .liveVideo])
        #expect(request.meta?.subtypes == [.live])
        let chunks = h.scheduler.drain()
        #expect(chunks.map(\.tag.role) == ["original", "live_video", "live_video"])

        await h.coordinator.chunkFinished(chunks[0].tag, status: 204, error: nil)
        await h.coordinator.chunkFinished(chunks[1].tag, status: 204, error: nil)
        #expect(h.server.completed.value.isEmpty)
        await h.coordinator.chunkFinished(chunks[2].tag, status: 204, error: nil)
        #expect(try h.state("live") == .done)
    }

    @Test("服务端已彻底删除的不再上传")
    func deletedOnServer() async throws {
        let h = try Harness()
        h.library.add("gone")
        h.server.deletedSha.value = ["sha-gone"]

        try await h.selectAll()
        await h.engine.start()

        #expect(try h.state("gone") == .skipped)
        #expect(h.server.created.value.isEmpty)
    }

    @Test("导出失败的记为 failed，到重试时间后再处理")
    func exportFailureRetries() async throws {
        let h = try Harness()
        h.library.add("icloud")
        h.library.entries.update { $0[0].failure = "iCloud 下载失败" }

        try await h.selectAll()
        await h.engine.start()

        let failed = try #require(try h.store.item("icloud"))
        #expect(failed.state == .failed)
        #expect(failed.lastError?.contains("iCloud 下载失败") == true)
        #expect(try h.store.due(limit: 10, now: h.now.value).isEmpty)

        // 退避时间（30 秒内）过后自动重试
        h.library.entries.update { $0[0].failure = nil }
        h.now.update { $0 += 60 }
        await h.engine.start()
        #expect(try h.state("icloud") == .uploading)
    }

    @Test("分片 401 时刷新 Token 后重传")
    func unauthorizedChunkRefreshes() async throws {
        let h = try Harness()
        h.library.add("a", bytes: 4)
        try await h.selectAll()
        await h.engine.start()

        await h.finishChunks(status: 401)

        #expect(h.server.refreshes.value == 1)
        let retry = try #require(h.scheduler.scheduled.value.first)
        #expect(retry.tag.attempt == 2)
        #expect(retry.token == "token-1")
        await h.finishChunks()
        #expect(try h.state("a") == .done)
    }

    @Test("分片多次失败后放弃：记为 failed，分片文件删除")
    func chunkGivesUp() async throws {
        let h = try Harness(maxAttempts: 2)
        h.library.add("a", bytes: 4)
        try await h.selectAll()
        await h.engine.start()

        await h.finishChunks(error: "网络连接已中断")
        await h.finishChunks(error: "网络连接已中断")

        let item = try #require(try h.store.item("a"))
        #expect(item.state == .failed)
        #expect(item.lastError?.contains("网络连接已中断") == true)
        #expect(item.uploadID == nil)
        #expect(h.files(in: "chunks").isEmpty)
        #expect(await h.coordinator.activeUploads().isEmpty)
    }

    @Test("同时上传的数量有上限：前面的传完才导出下一个")
    func limitsConcurrentUploads() async throws {
        var limits = BackupLimits()
        limits.maxUploads = 1
        let h = try Harness()
        let engine = BackupEngine(
            library: h.library, store: h.store, coordinator: h.coordinator,
            exportDirectory: h.directory.appendingPathComponent("exports"),
            log: EventLog(fileURL: h.directory.appendingPathComponent("log2.txt")), limits: limits,
            clock: { Date(timeIntervalSince1970: 1_800_000_000) }, server: { h.server })
        h.library.add("first", bytes: 4, created: 2)
        h.library.add("second", bytes: 4, created: 1)

        try await h.selectAll()
        let run = Task { await engine.start() }
        try await Task.sleep(for: .milliseconds(300))
        #expect(h.library.exports.value == ["first"])

        await h.finishChunks()
        await run.value
        #expect(h.library.exports.value == ["first", "second"])
    }

    @Test("restart：正在运行时停止这一轮，按新的相册内容重新扫描")
    func restartRescans() async throws {
        var limits = BackupLimits()
        limits.maxUploads = 1
        let h = try Harness()
        let engine = BackupEngine(
            library: h.library, store: h.store, coordinator: h.coordinator,
            exportDirectory: h.directory.appendingPathComponent("exports"),
            log: EventLog(fileURL: h.directory.appendingPathComponent("log3.txt")), limits: limits,
            clock: { Date(timeIntervalSince1970: 1_800_000_000) }, server: { h.server })
        h.library.add("first", bytes: 4, created: 2)
        h.library.add("second", bytes: 4, created: 1)

        // 第一轮：first 在上传，second 等待空位
        try await h.selectAll()
        let run = Task { await engine.start() }
        try await Task.sleep(for: .milliseconds(300))
        #expect(h.library.scans.value == 1)

        // 备份范围变了：second 不在范围内了
        h.library.entries.update { $0.removeAll { $0.item.localIdentifier == "second" } }
        let restart = Task { await engine.restart() }
        try await Task.sleep(for: .milliseconds(300))
        await run.value
        #expect(h.library.scans.value == 2)
        #expect(try h.store.item("second") == nil)

        await h.finishChunks()
        await restart.value
        #expect(h.library.exports.value == ["first"])
        #expect(try h.state("first") == .done)
        #expect(await engine.status.isRunning == false)
    }

    @Test("重新扫描：编辑过的重新备份，相册中删除的移除记录（服务端保留）")
    func rescan() async throws {
        let h = try Harness()
        h.library.add("kept", cloud: "C1")
        h.library.add("edited", cloud: "C2")
        h.library.add("removed", cloud: "C3")
        h.server.cloudOnServer.value = ["C1", "C2", "C3"]
        try await h.selectAll()
        await h.engine.start()
        #expect(try h.store.summary().done == 3)

        h.library.entries.update {
            $0.removeAll { $0.item.localIdentifier == "removed" }
            $0[1].item.modificationDate = Date(timeIntervalSince1970: 1_800_000_100)
        }
        // 编辑后云标识不变，服务端按 L2 仍认为已有：编辑后的版本留到 B-11
        let result = try h.store.applyScan(try await h.library.items(scope: .all), now: h.now.value)

        #expect(result == ScanResult(added: 0, modified: 1, removed: 1))
        #expect(try h.state("edited") == .pending)
        #expect(try h.state("kept") == .done)
        #expect(try h.store.item("removed") == nil)
    }

    @Test("重启后：上传会话还在的继续，不在的记为失败，查询中的回到 pending")
    func recoversAfterRestart() async throws {
        let h = try Harness()
        h.library.add("a", bytes: 4)
        h.library.add("b", bytes: 4)
        try h.store.applyScan(try await h.library.items(scope: .all), now: h.now.value)
        let now = h.now.value
        try h.store.apply(.startCheck, to: "a", now: now)
        try h.store.apply(.startCheck, to: "b", now: now)
        try h.store.apply(.serverMissing, to: "b", now: now)
        try h.store.apply(.exported, to: "b", now: now) { $0.uploadID = "lost" }

        try h.store.recoverInterrupted(activeUploadIDs: [], now: now)

        #expect(try h.state("a") == .pending)
        #expect(try h.state("b") == .failed)
        #expect(try h.store.item("b")?.lastError == "上传中断")
    }

    @Test("暂停条件成立时不处理")
    func pauses() async throws {
        let h = try Harness()
        h.library.add("a")
        h.pause.value = "仅在 Wi-Fi 下备份"

        try await h.selectAll()
        await h.engine.start()

        #expect(await h.engine.status.phase == .paused("仅在 Wi-Fi 下备份"))
        #expect(try h.state("a") == .pending)
        #expect(h.library.exports.value.isEmpty)
    }

    @Test("手动重试所有失败项")
    func retryAll() async throws {
        let h = try Harness()
        h.library.add("a")
        h.library.entries.update { $0[0].failure = "x" }
        try await h.selectAll()
        await h.engine.start()

        #expect(try h.store.retryAllFailed(now: h.now.value) == 1)
        #expect(try h.state("a") == .pending)
        #expect(try h.store.item("a")?.lastError == nil)
    }

    @Test("没选的只按云标识核对：服务端已有的记为已备份，其余不导出、不上传，也不重复核对")
    func unselectedOnlyChecked() async throws {
        let h = try Harness()
        h.library.add("on-server", cloud: "C1")
        h.library.add("not-on-server", cloud: "C2")
        h.library.add("no-cloud-id")
        h.server.cloudOnServer.value = ["C1"]

        await h.engine.start()

        #expect(try h.state("on-server") == .done)
        #expect(try h.state("not-on-server") == .pending)
        #expect(try h.state("no-cloud-id") == .pending)
        #expect(h.library.exports.value.isEmpty)
        #expect(h.server.created.value.isEmpty)
        var summary = try h.store.summary()
        #expect((summary.total, summary.done, summary.notSelected, summary.pending, summary.selected) == (3, 1, 2, 0, 0))

        // 第二轮不再查询核对过的
        let checks = h.server.checks.value.count
        await h.engine.start()
        #expect(h.server.checks.value.count == checks)

        // 选中后才上传
        try h.store.queue(["not-on-server"], albumID: nil, now: h.now.value)
        await h.engine.start()
        #expect(h.library.exports.value == ["not-on-server"])
        summary = try h.store.summary()
        #expect((summary.inFlight, summary.notSelected, summary.selected) == (1, 1, 1))
    }

    @Test("选了目标相册：上传完成后加入相册；已备份的直接加入")
    func addsToAlbum() async throws {
        let h = try Harness()
        h.library.add("new", bytes: 4)
        h.library.add("old", cloud: "C1")
        h.server.cloudOnServer.value = ["C1"]
        await h.engine.start()  // 核对出 old 已在服务端
        #expect(try h.state("old") == .done)

        #expect(try h.store.queue(["new", "old"], albumID: "album-1", now: h.now.value) == 1)
        await h.engine.start()
        // old 已备份：这一轮就加入；new 还在上传
        #expect(h.server.albums.value["album-1"] == ["asset-C1"])
        #expect(try h.store.item("old")?.albumIDs == "")
        #expect(try h.state("new") == .uploading)

        await h.finishChunks()
        await h.engine.addCompletedToAlbums()
        #expect(h.server.albums.value["album-1"] == ["asset-C1", "asset-upload-1"])
        #expect(try h.store.item("new")?.joinedAlbumIDList == ["album-1"])
        #expect(try h.store.pendingAlbumAdditions().isEmpty)
    }

    @Test("相册已在别处删除：不再重试加入")
    func missingAlbum() async throws {
        let h = try Harness()
        h.library.add("old", cloud: "C1")
        h.server.cloudOnServer.value = ["C1"]
        h.server.missingAlbums.value = ["gone"]
        await h.engine.start()
        try h.store.queue(["old"], albumID: "gone", now: h.now.value)

        await h.engine.addCompletedToAlbums()

        #expect(try h.store.pendingAlbumAdditions().isEmpty)
        #expect(h.server.albums.value.isEmpty)
        #expect(try h.store.item("old")?.joinedAlbumIDs == "")
    }

    @Test("自动备份：范围内的照片不用选也上传，新拍的下一轮自动上传；关闭后只上传手动选的")
    func autoBackupAllPhotos() async throws {
        let h = try Harness()
        h.settings.value.autoBackup = true
        h.library.add("old", cloud: "C1", created: 1)
        h.library.add("new", bytes: 4, created: 2)
        h.server.cloudOnServer.value = ["C1"]

        await h.engine.start()

        #expect(try h.state("old") == .done)
        #expect(try h.state("new") == .uploading)
        #expect(h.library.exports.value == ["new"])
        var summary = try h.store.summary(autoBackup: true)
        #expect((summary.selected, summary.inFlight, summary.notSelected) == (2, 1, 0))
        await h.finishChunks()

        // 新拍的一张：下一轮扫描到就上传
        h.library.add("taken-later", bytes: 4, created: 3)
        await h.engine.start()
        #expect(try h.state("taken-later") == .uploading)
        await h.finishChunks()

        // 关闭自动备份：新拍的只核对，不上传
        h.settings.value.autoBackup = false
        h.library.add("manual-only", bytes: 4, created: 4)
        await h.engine.start()
        #expect(try h.state("manual-only") == .pending)
        #expect(h.library.exports.value == ["new", "taken-later"])
        summary = try h.store.summary()
        #expect(summary.notSelected == 1)
    }

    @Test("自动备份按相簿：只上传范围内的；范围外的手动加入相册时也上传，且排在前面")
    func autoBackupAlbums() async throws {
        var limits = BackupLimits()
        limits.maxUploads = 1
        let h = try Harness()
        h.settings.value.autoBackup = true
        h.settings.value.scope = BackupScope(allPhotos: false, albumIDs: ["family"])
        h.library.add("in-family", bytes: 4, created: 3, albums: ["family"])
        h.library.add("in-both", bytes: 4, created: 2, albums: ["family", "trip"])
        h.library.add("outside", bytes: 4, created: 1, albums: ["trip"])
        let settings = h.settings
        let pause = h.pause
        let engine = BackupEngine(
            library: h.library, store: h.store, coordinator: h.coordinator,
            exportDirectory: h.directory.appendingPathComponent("exports"),
            log: EventLog(fileURL: h.directory.appendingPathComponent("log5.txt")), limits: limits,
            clock: { Date(timeIntervalSince1970: 1_800_000_000) }, settings: { settings.value },
            pauseReason: { pause.value }, server: { h.server })

        // 先扫描一次（范围外的只核对），再手动把范围外的一张加入云端相册
        h.pause.value = "测试暂停"
        await engine.start()
        #expect(try h.store.item("outside")?.inScope == false)
        #expect(try h.store.item("in-both")?.inScope == true)
        h.pause.value = nil
        try h.store.queue(["outside"], albumID: "album-1", now: h.now.value)

        let run = Task { await engine.start() }
        for _ in 0..<50 where h.library.exports.value.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        #expect(h.library.exports.value == ["outside"])  // 手动选的先上传
        for _ in 0..<100 where h.library.exports.value.count < 3 {
            await h.finishChunks()
            try await Task.sleep(for: .milliseconds(20))
        }
        await h.finishChunks()
        await run.value
        #expect(h.library.exports.value == ["outside", "in-family", "in-both"])
        // 每张照片一条记录：多个相簿里的同一张只上传一次
        #expect(h.server.created.value.count == 3)
    }

    @Test("缩小备份范围：范围外的不再自动上传，本地记录与服务端已备份的保留")
    func narrowScope() async throws {
        let h = try Harness()
        h.settings.value.autoBackup = true
        h.library.add("a", bytes: 4, created: 2, albums: ["family"])
        h.library.add("b", bytes: 4, created: 1)
        h.pause.value = "测试暂停"
        await h.engine.start()
        #expect(try h.store.summary(autoBackup: true).pending == 2)

        h.settings.value.scope = BackupScope(allPhotos: false, albumIDs: ["family"])
        await h.engine.start()
        let summary = try h.store.summary(autoBackup: true)
        #expect((summary.total, summary.pending, summary.notSelected) == (2, 1, 1))
        #expect(try h.store.due(limit: 10, now: h.now.value, autoBackup: true).map(\.localIdentifier) == ["a"])
    }

    @Test("取消备份：还没上传的不再上传、不再加入相册；正在上传的让它传完")
    func unqueue() async throws {
        var limits = BackupLimits()
        limits.maxUploads = 1
        let h = try Harness()
        h.library.add("a", bytes: 4, created: 2)
        h.library.add("b", bytes: 4, created: 1)
        try await h.selectAll(albumID: "album-1")
        let engine = BackupEngine(
            library: h.library, store: h.store, coordinator: h.coordinator,
            exportDirectory: h.directory.appendingPathComponent("exports"),
            log: EventLog(fileURL: h.directory.appendingPathComponent("log4.txt")), limits: limits,
            clock: { Date(timeIntervalSince1970: 1_800_000_000) }, server: { h.server })
        let run = Task { await engine.start() }
        try await Task.sleep(for: .milliseconds(300))
        #expect(try h.state("a") == .uploading)

        #expect(try h.store.unqueue(["a", "b"], now: h.now.value) == 1)  // a 在上传，不受影响
        await h.finishChunks()
        await run.value

        #expect(h.library.exports.value == ["a"])
        let b = try #require(try h.store.item("b"))
        #expect((b.state, b.queued, b.albumIDs) == (.pending, false, ""))
    }
}
