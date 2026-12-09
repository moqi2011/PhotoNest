import Foundation
import PhotoNestBackup
import PhotoNestCore

/// 后台被系统唤醒时也要用到的服务（日志、上传记录、服务器连接、后台上传）。
///
/// 与界面无关，App 启动（包括为后台会话在后台启动）时创建一次。
final class AppServices: Sendable {
    static let shared = AppServices()

    let directory: URL
    let log: EventLog
    let book: UploadBook
    let connections: ConnectionStore
    let uploader: BackgroundUploader

    private init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        directory = support.appendingPathComponent("PhotoNest", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        log = EventLog(fileURL: directory.appendingPathComponent("log.txt"))
        book = UploadBook(fileURL: directory.appendingPathComponent("uploads.json"))
        connections = ConnectionStore()
        uploader = BackgroundUploader(
            chunkDirectory: directory.appendingPathComponent("chunks", isDirectory: true),
            log: log, book: book, connections: connections)
    }

    /// 从相册导出的原始文件（验证阶段保留，便于反复上传）
    var exportDirectory: URL { directory.appendingPathComponent("exports", isDirectory: true) }
}

/// 当前服务器连接。地址与凭据保存在 UserDefaults（验证阶段；正式版凭据放钥匙串）。
actor ConnectionStore {
    private static let addressKey = "server.address"
    private static let credentialsKey = "server.credentials"
    private var connection: ServerConnection?

    static var savedAddress: String? { UserDefaults.standard.string(forKey: addressKey) }

    /// 已保存地址时返回连接（凭据也一并恢复）
    func current() -> ServerConnection? {
        if let connection { return connection }
        guard let address = Self.savedAddress, let url = URL(string: address) else { return nil }
        let connection = makeConnection(url, credentials: Self.loadCredentials())
        self.connection = connection
        return connection
    }

    /// 换服务器地址：旧凭据作废
    func configure(address: String) throws -> ServerConnection {
        guard let url = URL(string: address), url.scheme == "http" || url.scheme == "https", url.host != nil else {
            throw URLError(.badURL)
        }
        if let connection, connection.serverURL == url { return connection }
        UserDefaults.standard.set(address, forKey: Self.addressKey)
        Self.saveCredentials(nil)
        let connection = makeConnection(url, credentials: nil)
        self.connection = connection
        return connection
    }

    private func makeConnection(_ url: URL, credentials: Credentials?) -> ServerConnection {
        ServerConnection(serverURL: url, credentials: credentials) { Self.saveCredentials($0) }
    }

    private static func loadCredentials() -> Credentials? {
        UserDefaults.standard.data(forKey: credentialsKey).flatMap {
            try? JSONDecoder().decode(Credentials.self, from: $0)
        }
    }

    private static func saveCredentials(_ credentials: Credentials?) {
        if let credentials, let data = try? JSONEncoder().encode(credentials) {
            UserDefaults.standard.set(data, forKey: credentialsKey)
        } else {
            UserDefaults.standard.removeObject(forKey: credentialsKey)
        }
    }
}
