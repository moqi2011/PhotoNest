import Foundation
import HTTPTypes
import OpenAPIRuntime
import Testing

@testable import PhotoNestAPI

/// 记录请求并返回固定响应的传输层，不连真实服务器
final class StubTransport: ClientTransport, @unchecked Sendable {
    var requests: [(HTTPRequest, String?)] = []
    let status: HTTPResponse.Status
    let body: String

    init(status: HTTPResponse.Status = .ok, body: String) {
        self.status = status
        self.body = body
    }

    func send(
        _ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String
    ) async throws -> (HTTPResponse, HTTPBody?) {
        var sent: String?
        if let body { sent = try await String(collecting: body, upTo: 1 << 20) }
        requests.append((request, sent))
        return (
            HTTPResponse(status: status, headerFields: [.contentType: "application/json"]),
            HTTPBody(self.body)
        )
    }
}

@Suite("生成的接口客户端")
struct ClientTests {
    let server = URL(string: "https://photos.example.com:8443")!

    @Test("批量查询去重：请求路径与响应解析")
    func uploadsCheck() async throws {
        let transport = StubTransport(
            body: #"{"results": [{"key": "abc", "status": "exists", "asset_id": "0193a5b0-0000-7000-8000-000000000001"}]}"#)
        let client = Client(serverURL: server, transport: transport)

        let response = try await client.uploadsCheckCreate(
            body: .json(.init(items: [.init(key: "abc", sha256: String(repeating: "a", count: 64))])))

        #expect(transport.requests.first?.0.path == "/api/v1/uploads/check")
        #expect(transport.requests.first?.0.method == .post)
        let result = try response.ok.body.json.results[0]
        #expect(result.status == .exists)
    }
}

@Suite("时间格式")
struct DateTranscoderTests {
    let transcoder = PhotoNestDateTranscoder()

    @Test("带微秒与不带小数的 ISO 8601 都能解析")
    func decodesBoth() throws {
        let whole = try transcoder.decode("2026-12-11T17:05:29Z")
        let fractional = try transcoder.decode("2026-12-11T17:05:29.496876Z")
        #expect(whole.timeIntervalSince1970 == 1_797_008_729)
        #expect(abs(fractional.timeIntervalSince(whole) - 0.496876) < 0.001)
        #expect(throws: (any Error).self) { try transcoder.decode("2026-12-11") }
    }

    @Test("客户端用这套格式解析服务端返回的上传会话")
    func clientUsesIt() async throws {
        let transport = StubTransport(
            body: #"{"id": "u1", "status": "pending", "chunk_size": 8388608, "expires_at": "2026-12-11T17:05:29.496876Z", "asset_id": null, "files": []}"#)
        let client = Client(
            serverURL: URL(string: "https://photos.example.com")!, configuration: .photoNest, transport: transport)
        let response = try await client.uploadsRetrieve(path: .init(id: "u1"))
        #expect(try response.ok.body.json.chunkSize == 8_388_608)
    }
}
