import Foundation
import PhotoNestAPI
import PhotoNestCore

/// 导出的一个原始文件
public struct ExportedResource: Sendable, Equatable {
    /// 上传协议中的 role：original / live_video …
    public var role: String
    public var url: URL
    public var size: Int64
    public var sha256: String
    public var filename: String
    public var mimeType: String?
    /// 本机没有，从 iCloud 下载的
    public var fromICloud: Bool

    public init(
        role: String, url: URL, size: Int64, sha256: String, filename: String, mimeType: String?,
        fromICloud: Bool = false
    ) {
        self.role = role
        self.url = url
        self.size = size
        self.sha256 = sha256
        self.filename = filename
        self.mimeType = mimeType
        self.fromICloud = fromICloud
    }
}

/// 导出的一张照片/视频
public struct ExportedAsset: Sendable, Equatable {
    /// 实际导出的类型：Live Photo 缺配对视频时按 photo 上传
    public var mediaType: String
    public var resources: [ExportedResource]

    public init(mediaType: String, resources: [ExportedResource]) {
        self.mediaType = mediaType
        self.resources = resources
    }

    public var original: ExportedResource? { resources.first { $0.role == "original" } }
}

/// 相册（PhotoKit 的抽象）。App 中是 PhotoKitLibrary，测试中是模拟实现。
public protocol PhotoLibrary: Sendable {
    /// 完整扫描：相册中的全部照片，`inScope` 标出在自动备份范围内的
    func items(scope: BackupScope) async throws -> [LibraryItem]
    /// L2 云标识（取不到的不出现在结果中）
    func cloudIdentifiers(for localIdentifiers: [String]) async -> [String: String]
    /// 导出原始资源到 `directory`（必要时从 iCloud 下载），并计算 SHA-256
    func export(_ localIdentifier: String, to directory: URL) async throws -> ExportedAsset
}

public struct BackupLimits: Sendable {
    /// 每批处理多少项（批量查询 L2）
    public var batchSize = 100
    /// 同时进行的上传会话数
    public var maxUploads = 3
    /// 临时文件（分片）总量上限（文档 03：控制在 1 GB 以内）
    public var maxTemporaryBytes: Int64 = 1 << 30

    public init() {}
}

/// 备份引擎（文档 03 第 2 节）：扫描相册 → 不上传的照片只按 L2 云标识核对 → 要上传的（手动加入相册的，开着自动备份时
/// 还有备份范围内的）：L1 跳过 → 批量查询 L2 → 导出并计算哈希 → 查询 L3 哈希 → 创建上传会话，交给 UploadCoordinator
/// 上传 → 完成的加入目标相册。
///
/// 一次 `run()` 处理完所有到期的记录就返回；上传由系统在后台继续。
public actor BackupEngine {
    public enum Phase: Sendable, Equatable {
        case idle
        case scanning
        case checking
        case exporting(String)
        /// 等待进行中的上传腾出空间
        case waitingForUploads
        case paused(String)
    }

    public struct Status: Sendable, Equatable {
        public var phase: Phase = .idle
        public var isRunning = false
        public var lastError: String?
        public var lastScan: ScanResult?
        public var finishedAt: Date?

        /// 成员初始化默认是 internal，App 目标在另一个模块，需要显式公开
        public init() {}
    }

    public private(set) var status = Status()
    private let library: any PhotoLibrary
    private let store: BackupStore
    private let coordinator: UploadCoordinator
    private let exportDirectory: URL
    private let log: EventLog
    private let limits: BackupLimits
    private let server: @Sendable () async -> (any BackupServer)?
    /// 当前设置（自动备份开关与范围），每一轮开始时读取
    private let settings: @Sendable () -> BackupSettings
    /// 返回暂停原因（仅 Wi-Fi、低电量等），nil 表示可以继续
    private let pauseReason: @Sendable () async -> String?
    private let clock: @Sendable () -> Date
    private var current: Task<Void, Never>?

    public init(
        library: any PhotoLibrary, store: BackupStore, coordinator: UploadCoordinator, exportDirectory: URL,
        log: EventLog, limits: BackupLimits = BackupLimits(), clock: @escaping @Sendable () -> Date = Date.init,
        settings: @escaping @Sendable () -> BackupSettings = { BackupSettings.manualOnly },
        pauseReason: @escaping @Sendable () async -> String? = { nil },
        server: @escaping @Sendable () async -> (any BackupServer)?
    ) {
        self.settings = settings
        self.library = library
        self.store = store
        self.coordinator = coordinator
        self.exportDirectory = exportDirectory
        self.log = log
        self.limits = limits
        self.clock = clock
        self.pauseReason = pauseReason
        self.server = server
    }

    /// 开始一次备份（已在运行时不重复开始），返回时这一轮已结束
    public func start() async {
        if let current { return await current.value }
        let task = Task { await self.run() }
        current = task
        await task.value
        // restart() 可能已换上新的一轮
        if current == task { current = nil }
    }

    /// 停止当前这一轮（如果有）并重新开始，用于备份范围等设置改变后立即按新设置扫描
    public func restart() async {
        if let running = current {
            running.cancel()
            await running.value
            if current == running { current = nil }
        }
        await start()
    }

    /// 停止：当前这一项处理完就结束；已交给系统的分片继续上传
    public func stop() {
        current?.cancel()
    }

    private func run() async {
        status.isRunning = true
        status.lastError = nil
        defer {
            status.isRunning = false
            status.finishedAt = clock()
            if case .paused = status.phase {} else { status.phase = .idle }
        }
        do {
            let active = Set(await coordinator.activeUploads().map(\.id))
            try store.recoverInterrupted(activeUploadIDs: active, now: clock())

            let settings = self.settings()
            let auto = settings.autoBackup
            status.phase = .scanning
            let scan = try store.applyScan(try await library.items(scope: settings.scope), now: clock())
            status.lastScan = scan
            await log.write("扫描相册：新增 \(scan.added)，修改 \(scan.modified)，移除 \(scan.removed)")

            if let reason = await pauseReason() {
                status.phase = .paused(reason)
                await log.write("暂停备份：\(reason)")
                return
            }
            guard let server = await server() else { throw ConnectionError.notLoggedIn }
            // 上一轮之后（可能在后台）传完的，先加入相册
            try await syncAlbums(server)
            status.phase = .checking
            try await checkUnselected(server, autoBackup: auto)

            while !Task.isCancelled {
                if let reason = await pauseReason() {
                    status.phase = .paused(reason)
                    await log.write("暂停备份：\(reason)")
                    return
                }
                let batch = try store.due(limit: limits.batchSize, now: clock(), autoBackup: auto)
                if batch.isEmpty { break }
                try await process(batch, server: server, autoBackup: auto)
            }
            try await syncAlbums(server)
            let summary = try store.summary(autoBackup: auto)
            await log.write("本轮结束：已备份 \(summary.done)，剩余 \(summary.remaining)，失败 \(summary.failed)")
        } catch {
            status.lastError = error.localizedDescription
            await log.write("备份出错：\(error.localizedDescription)")
        }
    }

    /// 不上传的照片只按云标识（L2）核对服务端是否已有，让相册网格显示哪些已经备份过；不导出、不算哈希
    private func checkUnselected(_ server: any BackupServer, autoBackup: Bool) async throws {
        while !Task.isCancelled {
            let batch = try store.unchecked(limit: 500, autoBackup: autoBackup)
            if batch.isEmpty { return }
            let clouds = await library.cloudIdentifiers(
                for: batch.filter { $0.cloudIdentifier == nil }.map(\.localIdentifier))
            var queries: [CheckQuery] = []
            for item in batch {
                guard let cloud = item.cloudIdentifier ?? clouds[item.localIdentifier] else { continue }
                queries.append(CheckQuery(key: item.localIdentifier, cloudIdentifier: cloud))
            }
            let outcomes = queries.isEmpty ? [:] : try await server.check(queries)
            let now = clock()
            for item in batch {
                let id = item.localIdentifier
                let cloud = item.cloudIdentifier ?? clouds[id]
                switch outcomes[id] {
                case .exists(let assetID):
                    try store.apply(.startCheck, to: id, now: now)
                    try store.apply(.serverHas, to: id, now: now) {
                        $0.serverAssetID = assetID
                        $0.cloudIdentifier = cloud
                    }
                case .deleted:
                    try store.apply(.startCheck, to: id, now: now)
                    try store.apply(.serverDeleted, to: id, now: now) { $0.cloudIdentifier = cloud }
                case .missing, nil:
                    try store.markChecked(id, cloudIdentifier: cloud, now: now)
                }
            }
        }
    }

    /// 已备份、选了目标相册的加入相册。上传在后台完成，App 看到有新完成的时也调用。
    public func addCompletedToAlbums() async {
        guard (try? store.pendingAlbumAdditions().isEmpty) == false, let server = await server() else { return }
        do {
            try await syncAlbums(server)
        } catch {
            await log.write("加入相册出错：\(error.localizedDescription)")
        }
    }

    private func syncAlbums(_ server: any BackupServer) async throws {
        for (album, items) in try store.pendingAlbumAdditions() {
            let added = try await server.addToAlbum(album, assetIDs: items.map(\.assetID))
            if added {
                await log.write("\(items.count) 项加入相册")
            } else {
                await log.write("加入相册失败：相册或照片已不存在（\(items.count) 项）")
            }
            try store.clearAlbum(album, from: items.map(\.localIdentifier), joined: added, now: clock())
        }
    }

    private func process(_ batch: [BackupItem], server: any BackupServer, autoBackup: Bool) async throws {
        status.phase = .checking
        let now = clock()
        for item in batch {
            if item.state == .failed { try store.apply(.retry, to: item.localIdentifier, now: now) }
            try store.apply(.startCheck, to: item.localIdentifier, now: now)
        }

        // L2：按云标识批量查询
        let ids = batch.map(\.localIdentifier)
        let clouds = await library.cloudIdentifiers(for: ids.filter { id in
            batch.first { $0.localIdentifier == id }?.cloudIdentifier == nil
        })
        var queries: [CheckQuery] = []
        for item in batch {
            guard let cloud = item.cloudIdentifier ?? clouds[item.localIdentifier] else { continue }
            queries.append(CheckQuery(key: item.localIdentifier, cloudIdentifier: cloud))
        }
        let outcomes: [String: CheckOutcome]
        do {
            outcomes = queries.isEmpty ? [:] : try await server.check(queries)
        } catch {
            for id in ids { try store.apply(.failed, to: id, now: clock()) { $0.lastError = "查询失败：\(error.localizedDescription)" } }
            throw error
        }

        var toExport: [BackupItem] = []
        for item in batch {
            let id = item.localIdentifier
            let cloud = item.cloudIdentifier ?? clouds[id]
            switch outcomes[id] {
            case .exists(let assetID):
                try store.apply(.serverHas, to: id, now: clock()) {
                    $0.serverAssetID = assetID
                    $0.cloudIdentifier = cloud
                }
            case .deleted:
                try store.apply(.serverDeleted, to: id, now: clock()) { $0.cloudIdentifier = cloud }
            case .missing, nil:
                if let updated = try store.apply(.serverMissing, to: id, now: clock(), change: { $0.cloudIdentifier = cloud }) {
                    toExport.append(updated)
                }
            }
        }

        for item in toExport {
            if Task.isCancelled { return }
            if let reason = await pauseReason() {
                status.phase = .paused(reason)
                return
            }
            status.phase = .waitingForUploads
            await coordinator.waitForCapacity(maxBytes: limits.maxTemporaryBytes, maxUploads: limits.maxUploads)
            if Task.isCancelled { return }
            // 等待期间用户取消了备份
            guard try store.item(item.localIdentifier)?.isSelected(autoBackup: autoBackup) == true else {
                try store.apply(.interrupted, to: item.localIdentifier, now: clock())
                continue
            }
            await backUp(item, server: server)
        }
    }

    /// 导出 → L3 查询 → 创建会话 → 交给 UploadCoordinator。失败只影响这一项。
    private func backUp(_ item: BackupItem, server: any BackupServer) async {
        let id = item.localIdentifier
        status.phase = .exporting(item.title ?? id)
        let directory = exportDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        do {
            let exported = try await library.export(id, to: directory)
            guard let original = exported.original else { throw BackupError.noOriginal }
            status.phase = .exporting(original.filename)
            let size = exported.resources.reduce(Int64(0)) { $0 + $1.size }
            let describe: (inout BackupItem) -> Void = {
                $0.title = original.filename
                $0.size = size
            }

            // L3：按原图哈希查询（换手机、重装后服务端已有同样内容）
            switch try await server.check([CheckQuery(key: id, sha256: original.sha256)])[id] {
            case .exists(let assetID):
                try store.apply(.serverHas, to: id, now: clock()) {
                    describe(&$0)
                    $0.serverAssetID = assetID
                }
                return
            case .deleted:
                try store.apply(.serverDeleted, to: id, now: clock(), change: describe)
                return
            case .missing, nil:
                break
            }

            let session = try await server.createUpload(uploadRequest(item, exported))
            try store.apply(.exported, to: id, now: clock()) {
                describe(&$0)
                $0.uploadID = session.id
            }
            try await coordinator.start(
                session: session,
                files: exported.resources.map { UploadSource(role: $0.role, url: $0.url, size: $0.size) },
                localIdentifier: id, label: original.filename)
        } catch {
            await log.write("\(item.title ?? id) 失败：\(error.localizedDescription)")
            _ = try? store.apply(.failed, to: id, now: clock()) { $0.lastError = error.localizedDescription }
        }
    }

    private func uploadRequest(_ item: BackupItem, _ exported: ExportedAsset) -> Components.Schemas.UploadCreateRequest {
        let files = exported.resources.compactMap { resource -> Components.Schemas.UploadFileSpecRequest? in
            guard let role = Components.Schemas.FileRoleEnum(rawValue: resource.role) else { return nil }
            return .init(
                role: role, sha256: resource.sha256, size: resource.size, filename: resource.filename,
                mimeType: resource.mimeType)
        }
        let subtypes = item.subtypeList.compactMap(Components.Schemas.SubtypeEnum.init(rawValue:))
        return .init(
            _type: Components.Schemas.AssetTypeEnum(rawValue: exported.mediaType) ?? .photo,
            files: files,
            meta: .init(
                localIdentifier: item.localIdentifier, cloudIdentifier: item.cloudIdentifier,
                createdAt: item.createdAt?.ISO8601Format(), isFavorite: item.isFavorite,
                subtypes: subtypes.isEmpty ? nil : subtypes))
    }
}

public enum BackupError: Error, LocalizedError {
    case noOriginal

    public var errorDescription: String? {
        switch self {
        case .noOriginal: "没有可导出的原始文件"
        }
    }
}
