import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
    /// 系统为后台 URLSession 唤醒 App 时给的回调；事件处理完后必须调用（BackgroundUploader）
    @MainActor static var backgroundCompletion: (() -> Void)?

    override func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
    ) -> Bool {
        let services = AppServices.shared
        let state = application.applicationState == .background ? "后台" : "前台"
        Task { await services.log.write("App 启动（\(state)）") }
        // 用同一标识重建后台会话，才能收到 App 不在时完成的任务
        services.uploader.activate()
        AppController.shared.observeLifecycle()
        return super.application(application, didFinishLaunchingWithOptions: launchOptions)
    }

    /// Flutter 引擎创建后注册插件与原生接口。后台唤醒时也会创建引擎，但后台逻辑不依赖 Dart。
    func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
        GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
        AppController.shared.attach(messenger: engineBridge.applicationRegistrar.messenger())
    }

    override func application(
        _ application: UIApplication,
        handleEventsForBackgroundURLSession identifier: String,
        completionHandler: @escaping () -> Void
    ) {
        Self.backgroundCompletion = completionHandler
        let services = AppServices.shared
        Task { await services.log.write("系统唤醒：后台上传有结果") }
        services.uploader.activate()
    }
}
