import Foundation
import HTTPTypes
import OpenAPIRuntime
import Testing

@testable import PhotoNestBackup

/// 按请求路径返回预设响应的传输层
final class RoutingTransport: ClientTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var _requests: [HTTPRequest] = []
    private let routes: @Sendable (HTTPRequest) -> (HTTPResponse.Status, String)

    init(routes: @escaping @Sendable (HTTPRequest) -> (HTTPResponse.Status, String)) {
        self.routes = routes
    }

    var requests: [HTTPRequest] { lock.withLock { _requests } }

    func send(
        _ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String
    ) async throws -> (HTTPResponse, HTTPBody?) {
        lock.withLock { _requests.append(request) }
        // 让并发的请求有机会交错
        try await Task.sleep(nanoseconds: 10_000_000)
        let (status, body) = routes(request)
        return (
            HTTPResponse(status: status, headerFields: [.contentType: "application/json"]),
            HTTPBody(body)
        )
    }
}

/// 只带 `exp` 的 JWT（不校验签名）
func jwt(expiresAt date: Date, id: String = "x") -> String {
    let payload = #"{"exp": \#(Int(date.timeIntervalSince1970)), "jti": "\#(id)"}"#
    let encoded = Data(payload.utf8).base64EncodedString()
        .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
        .replacingOccurrences(of: "=", with: "")
    return "eyJhbGciOiJIUzI1NiJ9.\(encoded).sig"
}

final class Saved: @unchecked Sendable {
    private let lock = NSLock()
    private var _values: [Credentials?] = []
    func append(_ value: Credentials?) { lock.withLock { _values.append(value) } }
    var values: [Credentials?] { lock.withLock { _values } }
}

@Suite("服务器连接：登录与 Token 刷新")
struct ServerConnectionTests {
    let server = URL(string: "http://192.168.1.10:8080")!
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let deviceID = "0193a5b0-0000-7000-8000-000000000009"

    func pair(_ access: String, _ refresh: String) -> String {
        #"{"access": "\#(access)", "refresh": "\#(refresh)", "device_id": "\#(deviceID)"}"#
    }

    @Test("登录后保存凭据，带 Token 调用接口")
    func loginThenCall() async throws {
        let access = jwt(expiresAt: now.addingTimeInterval(900))
        let transport = RoutingTransport { request in
            switch request.path {
            case "/api/v1/auth/token": (.created, pair(access, "r1"))
            case "/api/v1/uploads/check": (.ok, #"{"results": [{"key": "a", "status": "missing"}]}"#)
            default: (.notFound, "{}")
            }
        }
        let saved = Saved()
        let connection = ServerConnection(
            serverURL: server, transport: transport, credentials: nil, clock: { now },
            onCredentialsChange: { saved.append($0) })

        try await connection.login(username: "ios", password: "pw", device: .init(name: "iPhone"))
        let result = try await connection.check(sha256ByKey: ["a": String(repeating: "0", count: 64)])

        #expect(result == ["a": .missing])
        #expect(saved.values == [Credentials(access: access, refresh: "r1", deviceID: deviceID)])
        let check = try #require(transport.requests.last)
        #expect(check.headerFields[.authorization] == "Bearer \(access)")
        #expect(transport.requests.first?.headerFields[.authorization] == nil)
    }

    @Test("Access Token 快过期时先刷新；并发请求只刷新一次")
    func refreshOnce() async throws {
        let old = jwt(expiresAt: now.addingTimeInterval(30), id: "old")
        let fresh = jwt(expiresAt: now.addingTimeInterval(900), id: "new")
        let transport = RoutingTransport { request in
            request.path == "/api/v1/auth/token/refresh" ? (.ok, pair(fresh, "r2")) : (.notFound, "{}")
        }
        let saved = Saved()
        let connection = ServerConnection(
            serverURL: server, transport: transport,
            credentials: Credentials(access: old, refresh: "r1", deviceID: deviceID), clock: { now },
            onCredentialsChange: { saved.append($0) })

        async let a = connection.accessToken()
        async let b = connection.accessToken()
        let tokens = try await [a, b]

        #expect(tokens == [fresh, fresh])
        #expect(transport.requests.count == 1)
        #expect(saved.values == [Credentials(access: fresh, refresh: "r2", deviceID: deviceID)])
        // 刷新后的 Token 还很新，不再请求
        _ = try await connection.accessToken()
        #expect(transport.requests.count == 1)
    }

    @Test("登录失败：密码错误与锁定分别报告，不保存凭据", arguments: [
        (HTTPResponse.Status.unauthorized, ConnectionError.invalidCredentials),
        (HTTPResponse.Status.tooManyRequests, ConnectionError.loginLocked),
    ])
    func loginRejected(status: HTTPResponse.Status, expected: ConnectionError) async throws {
        let transport = RoutingTransport { _ in (status, #"{"error": {"code": "x", "message": "", "details": {}}}"#) }
        let saved = Saved()
        let connection = ServerConnection(
            serverURL: server, transport: transport, credentials: nil, clock: { now },
            onCredentialsChange: { saved.append($0) })

        await #expect(throws: expected) {
            try await connection.login(username: "ios", password: "wrong", device: .init(name: "iPhone"))
        }
        #expect(saved.values.isEmpty)
    }

    @Test("Refresh Token 失效时清除凭据，要求重新登录")
    func refreshRejected() async throws {
        let transport = RoutingTransport { _ in
            (.unauthorized, #"{"error": {"code": "token_not_valid", "message": "", "details": {}}}"#)
        }
        let saved = Saved()
        let connection = ServerConnection(
            serverURL: server, transport: transport,
            credentials: Credentials(access: "not-a-jwt", refresh: "r1", deviceID: deviceID),
            clock: { now }, onCredentialsChange: { saved.append($0) })

        await #expect(throws: ConnectionError.notLoggedIn) { try await connection.accessToken() }
        #expect(await connection.isLoggedIn == false)
        #expect(saved.values == [nil])
    }

    @Test("分片地址")
    func chunkURL() {
        let connection = ServerConnection(
            serverURL: server, transport: RoutingTransport { _ in (.ok, "{}") }, credentials: nil,
            onCredentialsChange: { _ in })
        #expect(
            connection.chunkURL(uploadID: "u1", role: "live_video", index: 3).absoluteString
                == "http://192.168.1.10:8080/api/v1/uploads/u1/files/live_video/chunks/3")
    }

    @Test("解析 JWT 的过期时间")
    func jwtExpiry() {
        #expect(JWT.expiry(of: jwt(expiresAt: now)) == now)
        #expect(JWT.expiry(of: "abc") == nil)
    }

    @Test("EXIF 中的数值：整数、小数、数字字符串；其他类型与缺少的键为 nil")
    func exifNumbers() throws {
        let json = Data(#"{"FNumber": 1.8, "ISO": 50, "FocalLength": "26", "Make": "Apple", "Flash": null}"#.utf8)
        let exif = try JSONDecoder().decode(OpenAPIValueContainer.self, from: json)
        #expect(exif.number("FNumber") == 1.8)
        #expect(exif.number("ISO") == 50)
        #expect(exif.number("FocalLength") == 26)
        #expect(exif.number("Make") == nil)
        #expect(exif.number("Flash") == nil)
        #expect(exif.number("Missing") == nil)
        #expect(try JSONDecoder().decode(OpenAPIValueContainer.self, from: Data("[1]".utf8)).number("ISO") == nil)
    }
}
