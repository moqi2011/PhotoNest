import SwiftUI

@main
struct PhotoNestApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView(model: model)
                .task { await model.launch() }
        }
        .onChange(of: scenePhase) { old, phase in
            let log = model.services.log
            switch phase {
            case .active:
                Task { await log.write("回到前台") }
                // 第一次启动由 launch() 处理
                if old != .active, model.session == .loggedIn { Task { await model.becameActive() } }
            case .background:
                Task { await log.write("进入后台") }
            default:
                break
            }
        }
    }
}

struct RootView: View {
    let model: AppModel

    var body: some View {
        switch model.session {
        case .loading:
            ProgressView()
        case .loggedOut:
            LoginView(model: model)
        case .loggedIn:
            // Tab(...) 需要 iOS 18，最低支持 iOS 17，用 tabItem
            TabView {
                BackupView(model: model)
                    .tabItem { Label("备份", systemImage: "arrow.up.circle") }
                CloudView(model: model)
                    .tabItem { Label("云端", systemImage: "photo.on.rectangle") }
                SettingsView(model: model)
                    .tabItem { Label("设置", systemImage: "gearshape") }
            }
        }
    }
}
