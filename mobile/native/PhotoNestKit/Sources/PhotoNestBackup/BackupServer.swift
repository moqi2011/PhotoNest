import Foundation
import PhotoNestAPI

/// 去重查询的一项（文档 03 第 2.1 节 L2 云标识 / L3 哈希）
public struct CheckQuery: Sendable, Equatable {
    public var key: String
    public var cloudIdentifier: String?
    public var sha256: String?

    public init(key: String, cloudIdentifier: String? = nil, sha256: String? = nil) {
        self.key = key
        self.cloudIdentifier = cloudIdentifier
        self.sha256 = sha256
    }
}

public enum CheckOutcome: Sendable, Equatable {
    case exists(assetID: String?)
    /// 用户已在服务端彻底删除，不再上传
    case deleted
    case missing
}

/// 备份要用的服务端接口。ServerConnection 是真实实现，测试中注入模拟实现。
public protocol BackupServer: Sendable {
    func check(_ queries: [CheckQuery]) async throws -> [String: CheckOutcome]
    func createUpload(_ request: Components.Schemas.UploadCreateRequest) async throws -> Components.Schemas.UploadSession
    func complete(uploadID: String) async throws -> String
    func accessToken(minValidity: TimeInterval) async throws -> String
    @discardableResult func refresh() async throws -> Credentials
    func chunkURL(uploadID: String, role: String, index: Int) -> URL
    /// 把已备份的照片加入云端相册；相册或照片已不存在时返回 false
    func addToAlbum(_ albumID: String, assetIDs: [String]) async throws -> Bool
}

extension ServerConnection: BackupServer {
    public func check(_ queries: [CheckQuery]) async throws -> [String: CheckOutcome] {
        var outcomes: [String: CheckOutcome] = [:]
        // 服务端每次最多 1000 项
        for start in stride(from: 0, to: queries.count, by: 1000) {
            let items = queries[start..<min(start + 1000, queries.count)].map {
                Components.Schemas.CheckItemRequest(key: $0.key, cloudIdentifier: $0.cloudIdentifier, sha256: $0.sha256)
            }
            for result in try await checkItems(items) {
                switch result.status {
                case .exists: outcomes[result.key] = .exists(assetID: result.assetId)
                case .deleted: outcomes[result.key] = .deleted
                case .missing: outcomes[result.key] = .missing
                }
            }
        }
        return outcomes
    }
}
