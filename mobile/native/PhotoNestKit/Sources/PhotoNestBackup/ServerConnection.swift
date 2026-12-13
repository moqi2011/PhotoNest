import Foundation
import HTTPTypes
import OpenAPIRuntime
import OpenAPIURLSession
import PhotoNestAPI

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

/// 登录后得到的凭据（文档 03 第 2.2 节）。Access Token 15 分钟有效，Refresh Token 每次刷新都会轮换。
public struct Credentials: Codable, Sendable, Equatable {
    public var access: String
    public var refresh: String
    public var deviceID: String

    public init(access: String, refresh: String, deviceID: String) {
        self.access = access
        self.refresh = refresh
        self.deviceID = deviceID
    }

    /// Access Token 的过期时间（JWT 的 `exp`），解析不了时返回 nil
    public var accessExpiresAt: Date? { JWT.expiry(of: access) }
}

enum JWT {
    static func expiry(of token: String) -> Date? {
        let parts = token.split(separator: ".")
        guard parts.count == 3 else { return nil }
        var base64 = parts[1].replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        guard let data = Data(base64Encoded: base64),
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let exp = object["exp"] as? NSNumber
        else { return nil }
        return Date(timeIntervalSince1970: exp.doubleValue)
    }
}

public enum ConnectionError: Error, LocalizedError, Equatable {
    case notLoggedIn
    /// 登录时用户名或密码错误（401）
    case invalidCredentials
    /// 登录失败次数过多，暂时锁定（429）
    case loginLocked
    /// 服务端返回了意料之外的状态码；`detail` 是生成的客户端对响应的描述
    case unexpected(operation: String, detail: String)

    public var errorDescription: String? {
        switch self {
        case .notLoggedIn: "还没有登录"
        case .invalidCredentials: "用户名或密码错误"
        case .loginLocked: "登录失败次数过多，请稍后再试"
        case .unexpected(let operation, let detail): "\(operation) 失败：\(detail)"
        }
    }
}

/// 与一台服务器的连接：登录、自动刷新 Token，以及备份要用的几个接口。
///
/// 分片本身不经过这里：分片走后台 URLSession 的"从文件上传"（见 App 的 BackgroundUploader），
/// 需要 Token 时调用 `accessToken()`。
public actor ServerConnection {
    public nonisolated let serverURL: URL
    private let anonymous: Client
    private let authorized: Client
    private var credentials: Credentials?
    private var refreshing: Task<Credentials, any Error>?
    private let onCredentialsChange: @Sendable (Credentials?) -> Void
    private let clock: @Sendable () -> Date

    /// - Parameters:
    ///   - onCredentialsChange: 凭据变化（登录、刷新轮换、失效）时调用，由调用方保存
    public init(
        serverURL: URL,
        transport: any ClientTransport,
        credentials: Credentials?,
        clock: @escaping @Sendable () -> Date = Date.init,
        onCredentialsChange: @escaping @Sendable (Credentials?) -> Void
    ) {
        self.serverURL = serverURL
        self.credentials = credentials
        self.clock = clock
        self.onCredentialsChange = onCredentialsChange
        anonymous = Client(serverURL: serverURL, configuration: .photoNest, transport: transport)
        // 中间件要回调本 actor 取 Token；初始化完成前不能传出 self，先给它一个空引用再填上
        let reference = ConnectionReference()
        authorized = Client(
            serverURL: serverURL, configuration: .photoNest, transport: transport,
            middlewares: [BearerMiddleware(reference: reference)])
        reference.connection = self
    }

    /// 用系统 URLSession 连接真实服务器
    public init(
        serverURL: URL, credentials: Credentials?,
        onCredentialsChange: @escaping @Sendable (Credentials?) -> Void
    ) {
        self.init(
            serverURL: serverURL, transport: URLSessionTransport(), credentials: credentials,
            onCredentialsChange: onCredentialsChange)
    }

    /// 探测地址是否可达（内网/外网自动选择，A-3），可达时返回服务器状态
    public static func probe(_ url: URL, timeout: TimeInterval = 3) async -> String? {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        let connection = ServerConnection(
            serverURL: url, transport: URLSessionTransport(configuration: .init(session: session)),
            credentials: nil, onCredentialsChange: { _ in })
        return try? await connection.ping()
    }

    public var isLoggedIn: Bool { credentials != nil }
    public var deviceID: String? { credentials?.deviceID }

    /// 服务器状态（`ok` / `degraded` / `down`），不需要登录
    public func ping() async throws -> String {
        let output = try await anonymous.serverPingRetrieve()
        guard case .ok(let ok) = output else { throw unexpected("ping", output) }
        let body = try ok.body.json
        return "\(body.status.rawValue)（版本 \(body.version)）"
    }

    public func login(
        username: String, password: String, device: Components.Schemas.DeviceInfoRequest
    ) async throws {
        let output = try await anonymous.authTokenCreate(
            body: .json(.init(username: username, password: password, device: device)))
        let created: Operations.AuthTokenCreate.Output.Created
        switch output {
        case .created(let value): created = value
        case .undocumented(statusCode: 401, _): throw ConnectionError.invalidCredentials
        case .undocumented(statusCode: 429, _): throw ConnectionError.loginLocked
        default: throw unexpected("登录", output)
        }
        let pair = try created.body.json
        update(Credentials(access: pair.access, refresh: pair.refresh, deviceID: pair.deviceId))
    }

    public func logout() {
        update(nil)
    }

    /// 有效期至少还剩 `minValidity` 秒的 Access Token，不够时先刷新
    public func accessToken(minValidity: TimeInterval = 60) async throws -> String {
        guard let credentials else { throw ConnectionError.notLoggedIn }
        if let expires = credentials.accessExpiresAt, expires.timeIntervalSince(clock()) > minValidity {
            return credentials.access
        }
        return try await refresh().access
    }

    /// 用 Refresh Token 换新的一对 Token。并发调用只发一次请求（Refresh Token 只能用一次）。
    @discardableResult
    public func refresh() async throws -> Credentials {
        if let refreshing { return try await refreshing.value }
        guard let current = credentials else { throw ConnectionError.notLoggedIn }
        let client = anonymous
        let task = Task { () throws -> Credentials in
            let output = try await client.authTokenRefreshCreate(
                body: .json(.init(refresh: current.refresh)))
            switch output {
            case .ok(let ok):
                let pair = try ok.body.json
                return Credentials(access: pair.access, refresh: pair.refresh, deviceID: pair.deviceId)
            case .undocumented(statusCode: 401, _):
                // Refresh Token 过期或设备已被注销：需要重新登录
                throw ConnectionError.notLoggedIn
            default:
                throw ConnectionError.unexpected(operation: "刷新 Token", detail: "\(output)")
            }
        }
        refreshing = task
        defer { refreshing = nil }
        do {
            let fresh = try await task.value
            update(fresh)
            return fresh
        } catch ConnectionError.notLoggedIn {
            update(nil)
            throw ConnectionError.notLoggedIn
        }
    }

    /// 按 SHA-256 查询服务器上是否已有（L3 去重），返回 key → 状态
    public func check(sha256ByKey: [String: String]) async throws -> [String: Components.Schemas.CheckResultStatusEnum] {
        let items = sha256ByKey.map { Components.Schemas.CheckItemRequest(key: $0.key, sha256: $0.value) }
        return Dictionary(uniqueKeysWithValues: try await checkItems(items).map { ($0.key, $0.status) })
    }

    func checkItems(_ items: [Components.Schemas.CheckItemRequest]) async throws -> [Components.Schemas.CheckResult] {
        let output = try await authorized.uploadsCheckCreate(body: .json(.init(items: items)))
        guard case .ok(let ok) = output else { throw unexpected("查询去重", output) }
        return try ok.body.json.results
    }

    /// 云端时间线的一页（从新到旧）
    public func assets(cursor: String?, pageSize: Int = 200) async throws -> Components.Schemas.AssetPage {
        let output = try await authorized.assetsList(query: .init(cursor: cursor, pageSize: pageSize))
        guard case .ok(let ok) = output else { throw unexpected("读取云端照片", output) }
        return try ok.body.json
    }

    /// 创建上传会话（已有相同内容的未完成会话时服务端返回原会话，用于续传）
    public func createUpload(
        _ request: Components.Schemas.UploadCreateRequest
    ) async throws -> Components.Schemas.UploadSession {
        let output = try await authorized.uploadsCreate(body: .json(request))
        switch output {
        case .created(let created): return try created.body.json
        case .ok(let ok): return try ok.body.json
        default: throw unexpected("创建上传会话", output)
        }
    }

    /// 自己的云端相册（备份时选择目标相册）
    public func albums() async throws -> [Components.Schemas.Album] {
        var result: [Components.Schemas.Album] = []
        var page = 1
        while true {
            let output = try await authorized.albumsList(query: .init(page: page, pageSize: 200, scope: .mine))
            guard case .ok(let ok) = output else { throw unexpected("读取云端相册", output) }
            let body = try ok.body.json
            result += body.results
            guard body.next != nil, !body.results.isEmpty else { return result }
            page += 1
        }
    }

    public func createAlbum(title: String) async throws -> Components.Schemas.Album {
        let output = try await authorized.albumsCreate(body: .json(.init(title: title)))
        guard case .created(let created) = output else { throw unexpected("新建相册", output) }
        return try created.body.json
    }

    /// 重命名相册；相册不存在时返回 nil
    public func renameAlbum(_ albumID: String, title: String) async throws -> Components.Schemas.Album? {
        let output = try await authorized.albumsPartialUpdate(
            path: .init(id: albumID), body: .json(.init(title: title)))
        switch output {
        case .ok(let ok): return try ok.body.json
        case .undocumented(statusCode: 404, _): return nil
        default: throw unexpected("重命名相册", output)
        }
    }

    /// 删除相册（照片仍在服务端）；相册已不存在时返回 false
    public func deleteAlbum(_ albumID: String) async throws -> Bool {
        let output = try await authorized.albumsDestroy(path: .init(id: albumID))
        switch output {
        case .noContent: return true
        case .undocumented(statusCode: 404, _): return false
        default: throw unexpected("删除相册", output)
        }
    }

    /// 把已备份的照片加入相册；相册不存在（已在别处删除）或有照片不存在时返回 false
    public func addToAlbum(_ albumID: String, assetIDs: [String]) async throws -> Bool {
        // 服务端每次最多 1000 项
        for start in stride(from: 0, to: assetIDs.count, by: 1000) {
            let batch = Array(assetIDs[start..<min(start + 1000, assetIDs.count)])
            let output = try await authorized.albumsAssetsCreate(
                path: .init(id: albumID), body: .json(.init(assetIds: batch)))
            switch output {
            case .ok: continue
            case .undocumented(statusCode: 404, _): return false
            default: throw unexpected("加入相册", output)
            }
        }
        return true
    }

    /// 相册中全部照片的服务端 ID；相册不存在时返回 nil
    public func albumAssetIDs(_ albumID: String) async throws -> [String]? {
        var ids: [String] = []
        var cursor: String?
        repeat {
            let output = try await authorized.albumsAssetsRetrieve(
                path: .init(id: albumID), query: .init(cursor: cursor, pageSize: 500))
            switch output {
            case .ok(let ok):
                let page = try ok.body.json
                ids += page.results.map(\.id)
                cursor = page.nextCursor
            case .undocumented(statusCode: 404, _): return nil
            default: throw unexpected("读取相册内容", output)
            }
        } while cursor != nil
        return ids
    }

    /// 相册内容的一页（按相册的排序）；相册不存在时返回 nil
    public func albumAssets(_ albumID: String, cursor: String?, pageSize: Int = 120) async throws
        -> Components.Schemas.AssetPage?
    {
        let output = try await authorized.albumsAssetsRetrieve(
            path: .init(id: albumID), query: .init(cursor: cursor, pageSize: pageSize))
        switch output {
        case .ok(let ok): return try ok.body.json
        case .undocumented(statusCode: 404, _): return nil
        default: throw unexpected("读取相册内容", output)
        }
    }

    /// 图库每月的数量（新的月份在前），用于时间线的总数与日期
    public func monthBuckets() async throws -> [Components.Schemas.Bucket] {
        let output = try await authorized.assetsBucketsRetrieve(query: .init(granularity: .month))
        switch output {
        case .ok(let ok): return try ok.body.json.buckets
        default: throw unexpected("读取图库统计", output)
        }
    }

    /// 从相册移除（照片本身保留）；相册不存在时返回 false
    public func removeFromAlbum(_ albumID: String, assetIDs: [String]) async throws -> Bool {
        for start in stride(from: 0, to: assetIDs.count, by: 1000) {
            let batch = Array(assetIDs[start..<min(start + 1000, assetIDs.count)])
            let output = try await authorized.albumsAssetsRemoveCreate(
                path: .init(id: albumID), body: .json(.init(assetIds: batch)))
            switch output {
            case .ok: continue
            case .undocumented(statusCode: 404, _): return false
            default: throw unexpected("从相册移除", output)
            }
        }
        return true
    }

    /// 一张照片的详情（拍摄参数、文件、所在相册）；不存在或不是自己的时返回 nil
    public func assetDetail(_ assetID: String) async throws -> Components.Schemas.AssetDetail? {
        let output = try await authorized.assetsRetrieve(path: .init(id: assetID))
        switch output {
        case .ok(let ok): return try ok.body.json
        case .undocumented(statusCode: 404, _): return nil
        default: throw unexpected("读取照片详情", output)
        }
    }

    /// 批量收藏 / 取消收藏 / 删除（进回收站）。有照片不存在时整批不执行，返回 nil；否则返回改动的数量
    public func batch(_ action: Components.Schemas.BatchActionEnum, assetIDs: [String]) async throws -> Int? {
        var updated = 0
        for start in stride(from: 0, to: assetIDs.count, by: 1000) {
            let ids = Array(assetIDs[start..<min(start + 1000, assetIDs.count)])
            let output = try await authorized.assetsBatchCreate(body: .json(.init(action: action, assetIds: ids)))
            switch output {
            case .ok(let ok): updated += try ok.body.json.updated
            case .undocumented(statusCode: 404, _): return nil
            default: throw unexpected("修改照片", output)
            }
        }
        return updated
    }

    public func upload(id: String) async throws -> Components.Schemas.UploadSession {
        let output = try await authorized.uploadsRetrieve(path: .init(id: id))
        guard case .ok(let ok) = output else { throw unexpected("查询上传会话", output) }
        return try ok.body.json
    }

    /// 所有分片到齐后提交，返回 Asset ID。幂等：重复调用返回同一个 ID。
    public func complete(uploadID: String) async throws -> String {
        let output = try await authorized.uploadsCompleteCreate(path: .init(id: uploadID))
        guard case .ok(let ok) = output else { throw unexpected("提交上传", output) }
        return try ok.body.json.assetId
    }

    /// 分片的上传地址（后台 URLSession 直接 PUT 文件，不经过生成的客户端）
    public nonisolated func chunkURL(uploadID: String, role: String, index: Int) -> URL {
        serverURL.appendingPathComponent("api/v1/uploads/\(uploadID)/files/\(role)/chunks/\(index)")
    }

    private func update(_ new: Credentials?) {
        credentials = new
        onCredentialsChange(new)
    }

    private func unexpected(_ operation: String, _ output: some Sendable) -> ConnectionError {
        .unexpected(operation: operation, detail: "\(output)")
    }
}

/// 给需要登录的请求加上 `Authorization: Bearer`
struct BearerMiddleware: ClientMiddleware {
    let reference: ConnectionReference

    func intercept(
        _ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String,
        next: @Sendable (HTTPRequest, HTTPBody?, URL) async throws -> (HTTPResponse, HTTPBody?)
    ) async throws -> (HTTPResponse, HTTPBody?) {
        var request = request
        guard let connection = reference.connection else { throw ConnectionError.notLoggedIn }
        request.headerFields[.authorization] = "Bearer \(try await connection.accessToken())"
        return try await next(request, body, baseURL)
    }
}

/// 中间件对连接的弱引用：只在初始化时写一次，之后只读
final class ConnectionReference: @unchecked Sendable {
    weak var connection: ServerConnection?
}

extension OpenAPIValueContainer {
    /// EXIF 等 JSON 对象中的一个数值（整数、小数或数字字符串），没有或不是数值时 nil
    public func number(_ key: String) -> Double? {
        guard let object = value as? [String: (any Sendable)?] else { return nil }
        switch object[key] ?? nil {
        case let v as Double: return v
        case let v as Int: return Double(v)
        case let v as String: return Double(v)
        default: return nil
        }
    }
}
