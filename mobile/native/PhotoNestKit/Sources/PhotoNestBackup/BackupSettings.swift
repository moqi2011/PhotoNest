import Foundation

/// 自动备份的范围（B-2）：全部照片，或选中的相簿（PHAssetCollection 的 localIdentifier）。
/// 范围外的照片仍可手动加入云端相册（加入时上传）。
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
    /// 自动备份：备份范围内的照片（包括以后新拍的）都上传。关闭后只上传手动加入相册的
    public var autoBackup = true
    public var wifiOnly = true
    public var chargingOnly = false
    public var pauseOnLowPower = true
    /// 前台备份时屏幕不自动锁定
    public var keepScreenOn = false
    public var scope = BackupScope.all

    public init() {}

    /// 关闭自动备份：只上传手动选的（测试与没传设置时的默认）
    public static var manualOnly: BackupSettings {
        var settings = BackupSettings()
        settings.autoBackup = false
        return settings
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = BackupSettings()
        autoBackup = try container.decodeIfPresent(Bool.self, forKey: .autoBackup) ?? defaults.autoBackup
        wifiOnly = try container.decodeIfPresent(Bool.self, forKey: .wifiOnly) ?? defaults.wifiOnly
        chargingOnly = try container.decodeIfPresent(Bool.self, forKey: .chargingOnly) ?? defaults.chargingOnly
        pauseOnLowPower = try container.decodeIfPresent(Bool.self, forKey: .pauseOnLowPower) ?? defaults.pauseOnLowPower
        keepScreenOn = try container.decodeIfPresent(Bool.self, forKey: .keepScreenOn) ?? defaults.keepScreenOn
        scope = try container.decodeIfPresent(BackupScope.self, forKey: .scope) ?? defaults.scope
    }
}
