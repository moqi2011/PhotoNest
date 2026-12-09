import Foundation
import Testing

@testable import PhotoNestBackup

@Suite("备份设置")
struct BackupSettingsTests {
    @Test("升级前保存的设置（没有备份范围）解析后保留原值，范围为全部照片")
    func decodesOlderSettings() throws {
        let old = #"{"autoBackup": false, "wifiOnly": false, "chargingOnly": true, "pauseOnLowPower": true, "keepScreenOn": true}"#
        let settings = try JSONDecoder().decode(BackupSettings.self, from: Data(old.utf8))

        #expect(settings.autoBackup == false)
        #expect(settings.wifiOnly == false)
        #expect(settings.chargingOnly == true)
        #expect(settings.keepScreenOn == true)
        #expect(settings.scope == .all)
    }

    @Test("编码后再解析不变")
    func roundTrip() throws {
        var settings = BackupSettings()
        settings.scope = BackupScope(allPhotos: false, albumIDs: ["A", "B"])
        let decoded = try JSONDecoder().decode(BackupSettings.self, from: JSONEncoder().encode(settings))
        #expect(decoded == settings)
    }

    @Test("勾选与取消相簿；相簿模式下一个都没选时为空")
    func toggle() {
        var scope = BackupScope(allPhotos: false)
        #expect(scope.isEmpty)
        scope.toggle("A")
        scope.toggle("B")
        scope.toggle("A")
        #expect(scope.albumIDs == ["B"])
        #expect(!scope.isEmpty)
        #expect(!BackupScope.all.isEmpty)
    }
}
