import PhotoNestCore
import SwiftUI

/// 占位界面：工程搭建阶段只确认 App 能编译、链接 PhotoNestKit。
struct ContentView: View {
    private let version =
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "photo.stack")
                .font(.system(size: 48))
            Text("PhotoNest")
                .font(.title)
            Text("版本 \(version)")
                .foregroundStyle(.secondary)
            Text("备份状态 \(BackupState.allCases.count) 种")
                .font(.footnote)
                .foregroundStyle(.tertiary)
        }
        .padding()
    }
}

#Preview {
    ContentView()
}
