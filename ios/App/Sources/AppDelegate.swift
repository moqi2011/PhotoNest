import UIKit

@MainActor
final class AppDelegate: NSObject, UIApplicationDelegate {
    /// 系统为后台 URLSession 唤醒 App 时给的回调；事件处理完后必须调用（BackgroundUploader）
    static var backgroundCompletion: (() -> Void)?

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        let services = AppServices.shared
        let state = application.applicationState == .background ? "后台" : "前台"
        Task { await services.log.write("App 启动（\(state)）") }
        // 用同一标识重建后台会话，才能收到 App 不在时完成的任务
        services.uploader.activate()
        return true
    }

    func application(
        _ application: UIApplication,
        handleEventsForBackgroundURLSession identifier: String,
        completionHandler: @escaping () -> Void
    ) {
        Self.backgroundCompletion = completionHandler
        let services = AppServices.shared
        Task { await services.log.write("系统唤醒：后台会话 \(identifier) 有事件") }
        services.uploader.activate()
    }
}
