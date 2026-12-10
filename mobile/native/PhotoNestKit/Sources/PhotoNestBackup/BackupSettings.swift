import Foundation

/// 备份范围（B-2）：全部照片，或选中的相簿（PHAssetCollection 的 localIdentifier）
public struct BackupScope: Codable, Equatable, Sendable {
    public var allPhotos: Bool
    public var albumIDs: [String]

    public init(allPhotos: Bool = true, albumIDs: [String] = []) {
        self.allPhotos = allPhotos
        self.albumIDs = albumIDs
    }

    public static let all = BackupScope()

    /// 选了"相簿"模式却一个都没选：什么都不备份
    public var isEmpty: Bool { !allPhotos && albumIDs.isEmpty }

    /// 勾选或取消一个相簿
    public mutating func toggle(_ albumID: String) {
        if let index = albumIDs.firstIndex(of: albumID) {
            albumIDs.remove(at: index)
        } else {
            albumIDs.append(albumID)
        }
    }
}

/// 备份设置（B-10、B-2）。保存在 UserDefaults；新增字段时旧数据里没有的键取默认值，不会把其他设置重置掉。
public struct BackupSettings: Codable, Equatable, Sendable {
    /// App 打开时自动开始备份
    public var autoBackup = true
    public var wifiOnly = true
    public var chargingOnly = false
    public var pauseOnLowPower = true
    /// 前台备份时屏幕不自动锁定
    public var keepScreenOn = false
    public var scope = BackupScope.all
    /// 备份页当前的目标云端相册；"" 表示只备份到照片库，nil 表示还没选
    public var currentAlbumID: String?

    public init() {}

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = BackupSettings()
        autoBackup = try container.decodeIfPresent(Bool.self, forKey: .autoBackup) ?? defaults.autoBackup
        wifiOnly = try container.decodeIfPresent(Bool.self, forKey: .wifiOnly) ?? defaults.wifiOnly
        chargingOnly = try container.decodeIfPresent(Bool.self, forKey: .chargingOnly) ?? defaults.chargingOnly
        pauseOnLowPower = try container.decodeIfPresent(Bool.self, forKey: .pauseOnLowPower) ?? defaults.pauseOnLowPower
        keepScreenOn = try container.decodeIfPresent(Bool.self, forKey: .keepScreenOn) ?? defaults.keepScreenOn
        scope = try container.decodeIfPresent(BackupScope.self, forKey: .scope) ?? defaults.scope
        currentAlbumID = try container.decodeIfPresent(String.self, forKey: .currentAlbumID)
    }
}
