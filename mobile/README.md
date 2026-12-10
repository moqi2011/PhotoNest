# PhotoNest App（界面，Flutter）

App 的界面用 Flutter，相册、备份引擎、后台上传、Keychain 用 Swift（`ios/Runner/` 与 `native/PhotoNestKit`）。
分工、原生接口与开发方式见 `docs/07-App界面方案（Flutter）.md`，进度见 `docs/06-开发计划.md`。

**Flutter 3.50.2**：版本写在 `deploy/Dockerfile`（`FLUTTER_VERSION`）、`ci/install-flutter.sh` 与本文件三处，一起升级。

## 目录

```
lib/
  main.dart            按平台选择原生接口：iOS 用真实实现，其他平台（Linux 调试、测试）用假实现
  app.dart             未登录显示登录页，登录后是备份 / 云端 / 设置三个标签页
  state.dart           Riverpod 状态：会话、备份进度、相册权限、备份设置
  native/              原生接口：native.g.dart（Pigeon 生成，不要手改）、bridge.dart、fake.dart（假实现）
  login/ backup/ cloud/ settings/  各页面
  common/              主题等
pigeons/native.dart    原生接口定义；改完运行 scripts/gen-app-native.sh
ios/
  Runner.xcodeproj     Flutter 的 iOS 工程，提交到仓库（不用 XcodeGen：Flutter 会往里加插件依赖）
  Flutter/PhotoNest.xcconfig  构建设置（最低 iOS 17、只支持 iPhone、签名方式），尽量改这里而不是 pbxproj
  Runner/              原生代码：AppDelegate、Native/（AppController 与接口实现、生成的 Native.g.swift）、
                       AppServices、PhotoKitLibrary、BackgroundUploader；Info.plist（权限说明、后台模式、BGTask 标识）
linux/                 Linux 桌面版，只用于在开发机上调界面
native/                原生业务代码（PhotoNestKit 等 Swift Package，Linux 可测），见 native/README.md
ci/                    CI 用的脚本：安装 Flutter、准备 ios 工程、选择模拟器、归档并上传 TestFlight
tool/check.sh          Docker 中运行的检查；tool/make_icon.py 生成 App 图标与登录页 Logo
```

## 在 Linux 上调界面

原生接口换成假实现：登录真的发到服务器（`scripts/lan-server.sh up` 起的开发服务器），备份进度是模拟的。

```bash
cd mobile
flutter run -d linux            # 热重载：r，重启：R
```

需要在本机安装 Flutter SDK（同版本）与 Linux 桌面的构建依赖（`clang cmake ninja-build pkg-config libgtk-3-dev`）。
自动检查不需要本机安装，全在 Docker 里：

```bash
scripts/test.sh app                                  # 生成代码一致、格式、静态检查、测试
scripts/test.sh app flutter test test/format_test.dart
scripts/gen-app-native.sh                            # 改了 pigeons/native.dart 之后
```

Linux 调试用的登录也可以对开发服务器验证一次（与 iOS 的 `LiveServerTests` 共用 `livetest` 账号）：

```bash
docker run --rm -e PHOTONEST_LIVE_SERVER=http://<局域网 IP>:8080 photonest-test-app-test \
  flutter test test/live_server_test.dart
```

## 在 Mac 上装到 iPhone

```bash
git pull
cd mobile
flutter pub get
# 第一次：写入自己的团队 ID（不提交），Xcode 自动签名要用
echo 'DEVELOPMENT_TEAM = <团队 ID>' > ios/Flutter/Local.xcconfig
flutter run                    # iPhone 连上 Mac；同样可以热重载
```

也可以 `open ios/Runner.xcworkspace` 用 Xcode 运行（先跑过一次 `flutter pub get` 或 `flutter run`）。
新增 Swift 文件要加进 `Runner.xcodeproj`（在 Xcode 里拖进去，或在 Linux 上编辑 pbxproj 时注意同时加文件引用与编译阶段）。

## 原生接口约定

- 凭据只在原生（Keychain），Token 只在原生刷新；Dart 浏览云端时用 `SessionApi.accessToken()` 取 Token。
- 和备份有关的状态都以原生为准：系统在后台唤醒 App 时不运行 Dart 逻辑。
- 原生的错误带 `code`（见 `pigeons/native.dart` 中各方法的说明），`message` 是给用户看的中文。
- 原生推送：备份进度（有变化才推，每秒最多 2 次）、会话变化（失效或切换地址）、相册权限变化。
