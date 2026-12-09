import Foundation
import Network
import PhotoNestAPI
import PhotoNestBackup
import PhotoNestCore
import UIKit

/// 后台被系统唤醒时也要用到的服务（日志、本地数据库、服务器连接、上传、备份引擎）。
///
/// 与界面无关，App 启动（包括为后台会话在后台启动）时创建一次。
final class AppServices: Sendable {
    static let shared = AppServices()

    let directory: URL
    let log: EventLog
    let store: BackupStore
    let connections: ConnectionStore
    let settings: SettingsStore
    let network: NetworkMonitor
    let uploader: BackgroundUploader
    let coordinator: UploadCoordinator
    let engine: BackupEngine

    private init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let directory = support.appendingPathComponent("PhotoNest", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let log = EventLog(fileURL: directory.appendingPathComponent("log.txt"))
        let store: BackupStore
        do {
            store = try BackupStore(path: directory.appendingPathComponent("backup.sqlite"))
        } catch {
            Task { await log.write("打开本地数据库失败，本次使用内存数据库：\(error.localizedDescription)") }
            store = try! BackupStore(path: nil)
        }
        let connections = ConnectionStore()
        let settings = SettingsStore()
        let network = NetworkMonitor()
        let uploader = BackgroundUploader()
        let coordinator = UploadCoordinator(
            chunkDirectory: directory.appendingPathComponent("chunks", isDirectory: true),
            book: UploadBook(fileURL: directory.appendingPathComponent("uploads.json")), store: store, log: log,
            scheduler: uploader, server: { await connections.current() as (any BackupServer)? })
        uploader.configure(allowsCellular: !settings.value.wifiOnly) { tag, status, error, body in
            await coordinator.chunkFinished(tag, status: status, error: error, body: body)
        }
        engine = BackupEngine(
            library: PhotoKitLibrary(log: log), store: store, coordinator: coordinator,
            exportDirectory: directory.appendingPathComponent("exports", isDirectory: true), log: log,
            pauseReason: { await Self.pauseReason(settings: settings.value, network: network) },
            server: { await connections.current() as (any BackupServer)? })

        self.directory = directory
        self.log = log
        self.store = store
        self.connections = connections
        self.settings = settings
        self.network = network
        self.uploader = uploader
        self.coordinator = coordinator
    }

    /// 备份设置不允许现在备份时返回原因（B-10）
    static func pauseReason(settings: BackupSettings, network: NetworkMonitor) async -> String? {
        let path = network.status
        if !path.isConnected { return "没有网络连接" }
        if settings.wifiOnly, !path.isWiFi { return "仅在 Wi-Fi 下备份，当前使用蜂窝网络" }
        if settings.pauseOnLowPower, ProcessInfo.processInfo.isLowPowerModeEnabled { return "低电量模式下暂停备份" }
        if settings.chargingOnly {
            let state = await MainActor.run { () -> UIDevice.BatteryState in
                UIDevice.current.isBatteryMonitoringEnabled = true
                return UIDevice.current.batteryState
            }
            if state != .charging, state != .full { return "仅在充电时备份" }
        }
        return nil
    }
}

// MARK: - 服务器连接

/// 当前服务器连接：内网、外网两个地址，自动选可达的（A-3）。凭据保存在钥匙串。
actor ConnectionStore {
    struct Addresses: Codable, Equatable {
        var lan = ""
        var wan = ""

        var candidates: [String] { [lan, wan].map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }
    }

    private static let addressesKey = "server.addresses"
    private static let activeKey = "server.active"
    private var connection: ServerConnection?

    static var addresses: Addresses {
        UserDefaults.standard.data(forKey: addressesKey).flatMap { try? JSONDecoder().decode(Addresses.self, from: $0) }
            ?? Addresses()
    }

    /// 当前使用的地址
    static var activeAddress: String? { UserDefaults.standard.string(forKey: activeKey) }

    static var hasCredentials: Bool { Keychain.credentials != nil }

    /// 当前连接；还没选过地址时用上次的地址（后台唤醒时不探测，直接用）
    func current() -> ServerConnection? {
        if let connection { return connection }
        guard Keychain.credentials != nil,
            let address = Self.activeAddress ?? Self.addresses.candidates.first, let url = URL(string: address)
        else { return nil }
        let connection = Self.makeConnection(url)
        self.connection = connection
        return connection
    }

    /// 依次探测内网、外网地址，切换到第一个可达的。都不可达时返回 nil，保留原连接。
    @discardableResult
    func selectReachable() async -> String? {
        for address in Self.addresses.candidates {
            guard let url = URL(string: address), await ServerConnection.probe(url) != nil else { continue }
            if connection?.serverURL != url {
                connection = Self.makeConnection(url)
            }
            UserDefaults.standard.set(address, forKey: Self.activeKey)
            return address
        }
        return nil
    }

    /// 保存地址并登录，返回使用的地址
    func login(addresses: Addresses, username: String, password: String, device: Components.Schemas.DeviceInfoRequest)
        async throws -> String
    {
        for address in addresses.candidates {
            guard let url = URL(string: address), url.scheme == "http" || url.scheme == "https", url.host() != nil else {
                throw LoginError.badAddress(address)
            }
        }
        let previous = Self.addresses
        if let data = try? JSONEncoder().encode(addresses) {
            UserDefaults.standard.set(data, forKey: Self.addressesKey)
        }
        guard let address = await selectReachable() else {
            if let data = try? JSONEncoder().encode(previous) { UserDefaults.standard.set(data, forKey: Self.addressesKey) }
            throw LoginError.unreachable
        }
        let connection = Self.makeConnection(URL(string: address)!)
        try await connection.login(username: username, password: password, device: device)
        self.connection = connection
        return address
    }

    func logout() async {
        await connection?.logout()
        connection = nil
        Keychain.credentials = nil
    }

    private static func makeConnection(_ url: URL) -> ServerConnection {
        ServerConnection(serverURL: url, credentials: Keychain.credentials) { Keychain.credentials = $0 }
    }
}

enum LoginError: Error, LocalizedError {
    case badAddress(String)
    case unreachable

    var errorDescription: String? {
        switch self {
        case .badAddress(let address): "地址格式不对：\(address)（例如 http://192.168.1.10:8080）"
        case .unreachable: "连接不上服务器。请检查地址，以及手机与服务器是否在同一网络"
        }
    }
}

// MARK: - 钥匙串

/// 凭据保存在钥匙串。设成"首次解锁后可读"：锁屏时后台上传也要取 Token。
enum Keychain {
    private static let service = "PhotoNest"
    private static let account = "credentials"

    static var credentials: Credentials? {
        get {
            var result: AnyObject?
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecAttrAccount as String: account,
                kSecReturnData as String: true,
            ]
            guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else {
                return nil
            }
            return try? JSONDecoder().decode(Credentials.self, from: data)
        }
        set {
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecAttrAccount as String: account,
            ]
            SecItemDelete(query as CFDictionary)
            guard let newValue, let data = try? JSONEncoder().encode(newValue) else { return }
            var item = query
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            SecItemAdd(item as CFDictionary, nil)
        }
    }
}

// MARK: - 设置与网络

/// 备份设置（B-10）
struct BackupSettings: Codable, Equatable, Sendable {
    /// App 打开时自动开始备份
    var autoBackup = true
    var wifiOnly = true
    var chargingOnly = false
    var pauseOnLowPower = true
    /// 前台备份时屏幕不自动锁定
    var keepScreenOn = false
}

final class SettingsStore: @unchecked Sendable {
    private static let key = "backup.settings"
    private let lock = NSLock()
    private var _value: BackupSettings

    init() {
        _value = UserDefaults.standard.data(forKey: Self.key).flatMap {
            try? JSONDecoder().decode(BackupSettings.self, from: $0)
        } ?? BackupSettings()
    }

    var value: BackupSettings {
        get { lock.withLock { _value } }
        set {
            lock.withLock { _value = newValue }
            if let data = try? JSONEncoder().encode(newValue) { UserDefaults.standard.set(data, forKey: Self.key) }
        }
    }
}

/// 当前网络（NWPathMonitor）
final class NetworkMonitor: @unchecked Sendable {
    struct Status: Equatable {
        var isConnected = true
        var isWiFi = true
    }

    private let monitor = NWPathMonitor()
    private let lock = NSLock()
    private var _status = Status()

    init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let status = Status(
                isConnected: path.status == .satisfied,
                isWiFi: path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet))
            self?.lock.withLock { self?._status = status }
        }
        monitor.start(queue: DispatchQueue(label: "PhotoNest.network"))
    }

    var status: Status { lock.withLock { _status } }
}
