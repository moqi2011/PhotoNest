import Foundation
import Testing

@testable import PhotoNestBackup
@testable import PhotoNestCore

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

/// 连接真实服务器走一遍上传协议（默认跳过）。用局域网开发服务器验证：
///
///     scripts/lan-server.sh up
///     PHOTONEST_LIVE_SERVER=http://<局域网地址>:8080 scripts/test.sh ios swift test --filter LiveServerTests
///
/// 账号用 PHOTONEST_LIVE_USERNAME / PHOTONEST_LIVE_PASSWORD，默认是 lan-server.sh 建的 livetest（测试数据不进 App 用的账号）。
@Suite("真实服务器", .enabled(if: ProcessInfo.processInfo.environment["PHOTONEST_LIVE_SERVER"] != nil))
struct LiveServerTests {
    let environment = ProcessInfo.processInfo.environment

    @Test("登录 → 去重 → 创建会话 → 分片 PUT → 提交（重复提交返回同一 Asset）")
    func uploadFlow() async throws {
        let server = try #require(URL(string: environment["PHOTONEST_LIVE_SERVER"] ?? ""))
        let connection = ServerConnection(serverURL: server, credentials: nil, onCredentialsChange: { _ in })
        #expect(try await connection.ping().hasPrefix("ok"))
        try await connection.login(
            username: environment["PHOTONEST_LIVE_USERNAME"] ?? "livetest",
            password: environment["PHOTONEST_LIVE_PASSWORD"] ?? "photonest-dev",
            device: .init(name: "Linux 集成测试"))

        // 每次内容不同，保证走完整的上传而不是秒传。不是有效图片，服务端处理会失败，不影响协议本身
        let content = Data("PhotoNest live test \(UUID().uuidString)\n".utf8) + Data(repeating: 7, count: 300_000)
        let sha = sha256Hex(content)
        #expect(try await connection.check(sha256ByKey: ["k": sha]) == ["k": .missing])

        let session = try await connection.createUpload(
            .init(
                _type: .photo,
                files: [.init(role: .original, sha256: sha, size: Int64(content.count), filename: "live-test.jpg", mimeType: "image/jpeg")],
                meta: .init(createdAt: "2026-12-09T12:00:00+08:00")))
        // 按服务端给的分片大小切，分片数必须与服务端一致
        let plan = ChunkPlan(fileSize: Int64(content.count), chunkSize: Int64(session.chunkSize))
        #expect(session.files.first?.totalChunks == plan.totalChunks)
        for chunk in plan.missingChunks() {
            var request = URLRequest(url: connection.chunkURL(uploadID: session.id, role: "original", index: chunk.index))
            request.httpMethod = "PUT"
            request.setValue("Bearer \(try await connection.accessToken())", forHTTPHeaderField: "Authorization")
            request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
            let body = content[Int(chunk.offset)..<Int(chunk.offset + chunk.length)]
            let (_, response) = try await URLSession.shared.upload(for: request, from: Data(body))
            #expect((response as? HTTPURLResponse)?.statusCode == 204)
        }

        let assetID = try await connection.complete(uploadID: session.id)
        #expect(try await connection.complete(uploadID: session.id) == assetID)
        #expect(try await connection.check(sha256ByKey: ["k": sha]) == ["k": .exists])

        // 刷新会轮换 Refresh Token，之后的请求仍然可用
        try await connection.refresh()
        #expect(try await connection.check(sha256ByKey: ["k": sha]) == ["k": .exists])
    }
}

/// 立即用 URLSession 上传分片（代替后台会话），结果报告给 UploadCoordinator
final class ImmediateScheduler: ChunkScheduler {
    let coordinator = Locked<UploadCoordinator?>(nil)

    func schedule(_ tag: ChunkTag, file: URL, url: URL, token: String) async {
        var request = URLRequest(url: url)
        request.httpMethod = "PUT"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        let coordinator = self.coordinator.value
        // 不能在 schedule 里等待 chunkFinished（它在 coordinator 内部被调用），另起任务
        Task {
            do {
                let (data, response) = try await URLSession.shared.upload(for: request, from: try Data(contentsOf: file))
                await coordinator?.chunkFinished(
                    tag, status: (response as? HTTPURLResponse)?.statusCode, error: nil,
                    body: String(decoding: data, as: UTF8.self))
            } catch {
                await coordinator?.chunkFinished(tag, status: nil, error: error.localizedDescription)
            }
        }
    }

    func activeTags() async -> [ChunkTag] { [] }
    func cancelAll() async {}
}

/// 内容是真实 SHA-256 的模拟相册
final class RandomLibrary: PhotoLibrary {
    let run = UUID().uuidString
    let exports = Locked(0)

    func items(scope: BackupScope) async throws -> [LibraryItem] {
        [
            LibraryItem(
                localIdentifier: "photo-\(run)", mediaType: "photo", createdAt: Date(), modificationDate: nil,
                isFavorite: true, subtypes: ["screenshot"]),
            LibraryItem(
                localIdentifier: "live-\(run)", mediaType: "live_photo", createdAt: Date(), modificationDate: nil,
                subtypes: ["live"]),
        ]
    }

    func cloudIdentifiers(for localIdentifiers: [String]) async -> [String: String] {
        Dictionary(uniqueKeysWithValues: localIdentifiers.map { ($0, "cloud-\($0)") })
    }

    func export(_ localIdentifier: String, to directory: URL) async throws -> ExportedAsset {
        exports.update { $0 += 1 }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        func file(_ name: String, _ role: String, _ bytes: Int) throws -> ExportedResource {
            let data = Data("\(localIdentifier) \(role)\n".utf8) + Data(repeating: 9, count: bytes)
            let url = directory.appendingPathComponent(name)
            try data.write(to: url)
            return ExportedResource(
                role: role, url: url, size: Int64(data.count), sha256: sha256Hex(data), filename: name,
                mimeType: role == "original" ? "image/heic" : "video/quicktime")
        }
        if localIdentifier.hasPrefix("live") {
            return ExportedAsset(
                mediaType: "live_photo",
                resources: [try file("IMG_0001.HEIC", "original", 1000), try file("IMG_0001.MOV", "live_video", 9_000_000)])
        }
        return ExportedAsset(mediaType: "photo", resources: [try file("IMG_0002.PNG", "original", 2000)])
    }
}

extension LiveServerTests {
    @Test("备份引擎：没选的不上传；选中两项（普通照片、Live Photo 视频两个分片）备份到新建的相册，传完加入相册；重装后按 L2 认出")
    func engineAgainstServer() async throws {
        let server = try #require(URL(string: environment["PHOTONEST_LIVE_SERVER"] ?? ""))
        let connection = ServerConnection(serverURL: server, credentials: nil, onCredentialsChange: { _ in })
        try await connection.login(
            username: environment["PHOTONEST_LIVE_USERNAME"] ?? "livetest",
            password: environment["PHOTONEST_LIVE_PASSWORD"] ?? "photonest-dev",
            device: .init(name: "Linux 集成测试"))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("live-\(UUID().uuidString)")
        let store = try BackupStore(path: nil)
        let log = EventLog(fileURL: directory.appendingPathComponent("log.txt"))
        let scheduler = ImmediateScheduler()
        let coordinator = UploadCoordinator(
            chunkDirectory: directory.appendingPathComponent("chunks"),
            book: UploadBook(fileURL: directory.appendingPathComponent("uploads.json")), store: store, log: log,
            scheduler: scheduler, server: { connection })
        scheduler.coordinator.value = coordinator
        let library = RandomLibrary()
        let engine = BackupEngine(
            library: library, store: store, coordinator: coordinator,
            exportDirectory: directory.appendingPathComponent("exports"), log: log, server: { connection })

        // 第一轮只扫描、核对：服务端没有，也没选，不上传
        await engine.start()
        #expect(await engine.status.lastError == nil)
        #expect(try store.summary().notSelected == 2)
        #expect(library.exports.value == 0)

        let album = try await connection.createAlbum(title: "集成测试 \(library.run)")
        let ids = try store.page(offset: 0, limit: 10).map(\.localIdentifier)
        #expect(try store.queue(ids, albumID: album.id, now: Date()) == 2)
        await engine.start()
        #expect(await engine.status.lastError == nil)
        for _ in 0..<100 where try store.summary().done < 2 {
            try await Task.sleep(for: .milliseconds(100))
        }
        let summary = try store.summary()
        let logText = await log.contents()
        #expect(summary.done == 2, "日志：\(logText)")
        await engine.addCompletedToAlbums()
        #expect(try store.pendingAlbumAdditions().isEmpty)
        let albums = try await connection.albums()
        #expect(albums.first { $0.id == album.id }?.assetCount == 2)
        let members = try #require(try await connection.albumAssetIDs(album.id))
        let photoAsset = try #require(try store.item("photo-\(library.run)")?.serverAssetID)
        #expect(Set(members).contains(photoAsset) && members.count == 2)
        #expect(try await connection.removeFromAlbum(album.id, assetIDs: [photoAsset]))
        #expect(try await connection.albumAssetIDs(album.id)?.count == 1)
        // 图库：刚上传的在时间线中，每月数量合计与时间线一致
        let buckets = try await connection.monthBuckets()
        var timeline: [String] = []
        var cursor: String?
        repeat {
            let page = try await connection.assets(cursor: cursor, pageSize: 500)
            timeline += page.results.map(\.id)
            cursor = page.nextCursor
        } while cursor != nil
        #expect(Set(members).isSubset(of: Set(timeline)))
        #expect(buckets.map(\.count).reduce(0, +) == timeline.count)
        #expect(buckets.map(\.date) == buckets.map(\.date).sorted(by: >))
        let page = try #require(try await connection.albumAssets(album.id, cursor: nil))
        #expect(page.results.map(\.id) == members.filter { $0 != photoAsset })
        #expect(try await connection.albumAssetIDs("00000000-0000-7000-8000-000000000000") == nil)
        // 相册不存在时返回 false（404），不抛错
        #expect(try await connection.addToAlbum("00000000-0000-7000-8000-000000000000", assetIDs: [
            try #require(try store.item(ids[0])?.serverAssetID)
        ]) == false)

        // 删掉本地记录（相当于重装 App），再跑一次：服务端按云标识（L2）认出来，不再导出
        try store.removeAll()
        await engine.start()
        #expect(try store.summary().done == 2)
        #expect(try store.item("live-\(library.run)")?.serverAssetID != nil)

        // 详情、收藏、删除（进回收站，从时间线消失）
        let detail = try #require(try await connection.assetDetail(photoAsset))
        #expect(detail.originalFilename == "IMG_0002.PNG")
        #expect(detail.files.first { $0.role == "original" }?.size == Data("photo-\(library.run) original\n".utf8).count + 2000)
        #expect(detail.isFavorite)  // RandomLibrary 的照片是收藏的
        #expect(try await connection.batch(.unfavorite, assetIDs: [photoAsset]) == 1)
        #expect(try await connection.assetDetail(photoAsset)?.isFavorite == false)
        let liveAsset = try #require(try store.item("live-\(library.run)")?.serverAssetID)
        #expect(try await connection.assetDetail(liveAsset)?.albums.map(\.id) == [album.id])
        #expect(try await connection.batch(.delete, assetIDs: [photoAsset, "00000000-0000-7000-8000-000000000000"]) == nil)
        #expect(try await connection.batch(.delete, assetIDs: [photoAsset]) == 1)
        let after = try await connection.assets(cursor: nil, pageSize: 500).results.map(\.id)
        #expect(!after.contains(photoAsset))
        #expect(try await connection.assetDetail("00000000-0000-7000-8000-000000000000") == nil)

        // 相册重命名、删除（照片仍在）
        #expect(try await connection.renameAlbum(album.id, title: "改名 \(library.run)")?.title == "改名 \(library.run)")
        #expect(try await connection.deleteAlbum(album.id))
        #expect(try await connection.deleteAlbum(album.id) == false)
        #expect(try await connection.renameAlbum(album.id, title: "x") == nil)
        #expect(try await connection.assetDetail(liveAsset) != nil)
    }
}

/// 测试里用的 SHA-256（App 中用 CryptoKit；Linux 上没有，这里用最简单的实现）
func sha256Hex(_ data: Data) -> String {
    var h: [UInt32] = [
        0x6a09_e667, 0xbb67_ae85, 0x3c6e_f372, 0xa54f_f53a, 0x510e_527f, 0x9b05_688c, 0x1f83_d9ab, 0x5be0_cd19,
    ]
    let k: [UInt32] = [
        0x428a_2f98, 0x7137_4491, 0xb5c0_fbcf, 0xe9b5_dba5, 0x3956_c25b, 0x59f1_11f1, 0x923f_82a4, 0xab1c_5ed5,
        0xd807_aa98, 0x1283_5b01, 0x2431_85be, 0x550c_7dc3, 0x72be_5d74, 0x80de_b1fe, 0x9bdc_06a7, 0xc19b_f174,
        0xe49b_69c1, 0xefbe_4786, 0x0fc1_9dc6, 0x240c_a1cc, 0x2de9_2c6f, 0x4a74_84aa, 0x5cb0_a9dc, 0x76f9_88da,
        0x983e_5152, 0xa831_c66d, 0xb003_27c8, 0xbf59_7fc7, 0xc6e0_0bf3, 0xd5a7_9147, 0x06ca_6351, 0x1429_2967,
        0x27b7_0a85, 0x2e1b_2138, 0x4d2c_6dfc, 0x5338_0d13, 0x650a_7354, 0x766a_0abb, 0x81c2_c92e, 0x9272_2c85,
        0xa2bf_e8a1, 0xa81a_664b, 0xc24b_8b70, 0xc76c_51a3, 0xd192_e819, 0xd699_0624, 0xf40e_3585, 0x106a_a070,
        0x19a4_c116, 0x1e37_6c08, 0x2748_774c, 0x34b0_bcb5, 0x391c_0cb3, 0x4ed8_aa4a, 0x5b9c_ca4f, 0x682e_6ff3,
        0x748f_82ee, 0x78a5_636f, 0x84c8_7814, 0x8cc7_0208, 0x90be_fffa, 0xa450_6ceb, 0xbef9_a3f7, 0xc671_78f2,
    ]
    var message = [UInt8](data)
    let bitLength = UInt64(message.count) * 8
    message.append(0x80)
    while message.count % 64 != 56 { message.append(0) }
    message += (0..<8).map { UInt8(truncatingIfNeeded: bitLength >> (56 - 8 * UInt64($0))) }
    func rotr(_ x: UInt32, _ n: UInt32) -> UInt32 { (x >> n) | (x << (32 - n)) }
    for start in stride(from: 0, to: message.count, by: 64) {
        var w = [UInt32](repeating: 0, count: 64)
        for i in 0..<16 {
            w[i] = message[start + 4 * i..<start + 4 * i + 4].reduce(0) { $0 << 8 | UInt32($1) }
        }
        for i in 16..<64 {
            let s0 = rotr(w[i - 15], 7) ^ rotr(w[i - 15], 18) ^ (w[i - 15] >> 3)
            let s1 = rotr(w[i - 2], 17) ^ rotr(w[i - 2], 19) ^ (w[i - 2] >> 10)
            w[i] = w[i - 16] &+ s0 &+ w[i - 7] &+ s1
        }
        var (a, b, c, d, e, f, g, hh) = (h[0], h[1], h[2], h[3], h[4], h[5], h[6], h[7])
        for i in 0..<64 {
            let t1 = hh &+ (rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25)) &+ ((e & f) ^ (~e & g)) &+ k[i] &+ w[i]
            let t2 = (rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22)) &+ ((a & b) ^ (a & c) ^ (b & c))
            (hh, g, f, e, d, c, b, a) = (g, f, e, d &+ t1, c, b, a, t1 &+ t2)
        }
        for (i, v) in [a, b, c, d, e, f, g, hh].enumerated() { h[i] = h[i] &+ v }
    }
    return h.map { String($0, radix: 16).leftPadded(to: 8) }.joined()
}

extension String {
    fileprivate func leftPadded(to width: Int) -> String {
        String(repeating: "0", count: max(0, width - count)) + self
    }
}
