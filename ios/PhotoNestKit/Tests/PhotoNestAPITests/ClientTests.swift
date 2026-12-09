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
