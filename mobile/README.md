# PhotoNest App（界面，Flutter）

App 的界面用 Flutter，相册、备份引擎、后台上传、Keychain 用 Swift（`ios/Runner/` 与 `native/PhotoNestKit`）。
分工、原生接口与开发方式见 `docs/07-App界面方案（Flutter）.md`，进度见 `docs/06-开发计划.md`。

**Flutter 3.50.2**：版本写在 `deploy/Dockerfile`（`FLUTTER_VERSION`）、`ci/install-flutter.sh` 与本文件三处，一起升级。

## 目录

```
lib/
  main.dart            按平台选择原生接口：iOS 用真实实现，其他平台（Linux 调试、测试）用假实现
  app.dart             未登录显示登录页，登录后是图库 / 相册 / 设置三个标签页
  state.dart           Riverpod 状态：会话、备份进度、相册权限、设置、图库与相册内容、网格每行张数
  native/              原生接口：native.g.dart（Pigeon 生成，不要手改）、bridge.dart、fake.dart（假实现）
  login/ library/ albums/ backup/ settings/  各页面
  viewer/              大图：翻页与缩放、视频与实况、详情、对照片的操作（大图与网格多选共用）
  common/              主题、分组列表组件、时间线网格、拖动连选、ThumbHash、图片磁盘缓存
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

## 真机测试清单

App 交互（开发计划 M1b 第 3 步）做完后在 iPhone 上走一遍。服务器用 `scripts/lan-server.sh up`（改过服务端后先重新
`up` 一次），浏览器里 `https://<局域网 IP>:8443` 可以对照 Web 端。

1. **登录与权限**：登录后进入图库；第一次添加照片时请求相册权限，“部分照片”时有提醒、可调整。
2. **自动备份**：设置里自动备份默认打开（备份范围默认全部照片、仅 Wi-Fi）。升级到这一版后会开始备份整个图库，
   不想要时先关掉或选相簿。关掉后只上传在相册中添加的照片。
3. **图库**：打开时停在最新的照片；上方月份随滚动变化，点月份回到最早；ThumbHash 占位后淡入缩略图；
   视频时长、实况、收藏的角标。两指捏合在每行 3 / 5 / 9 张之间切换，手指下的照片留在原处；杀掉 App 重开后保持。
4. **大图**：左右翻页（左滑看更新的）、双击和双指缩放、下拉关闭；点一下隐藏 / 显示上下栏。
   视频点播放、拖动进度、翻页后停止；实况照片按住播放。本机有原图时清晰，本机没有的显示服务端预览图。
5. **详情与操作**：大图下方：收藏（网格角标同步）、详情（拍摄时间与时区、相机参数、文件、坐标长按复制、所在相册）、
   删除（确认后从图库与相册消失，4 秒内可撤销；Web 端同步）。
6. **网格多选**：月份右边“选择”；点选、横向拖动连选（拖到上下边缘自动滚动）；工具栏添加到相册（可新建）、
   收藏 / 取消收藏、删除；相册里另有“从相册移除”。
7. **相册**：新建、进入后 ＋ 添加照片：按日期分组，每天“全选 / 取消”、横向拖动连选、上方切换“全部 / 未备份”；
   已在相册中的灰色勾不能再选；添加后最下面是“正在加入”的照片（上传进度环），传完自动进入相册；
   点“正在加入”的可以重试或不加入。右上角“…”重命名、删除相册（照片仍在图库）。
8. **刷新**：在 Web 端加照片、改相册后，切到别的 App 再回来，图库、相册与相册列表更新；相册列表也可下拉刷新。
9. **备份详情与后台**：相册页上方的状态行点开是备份详情，“正在上传”标题上有速度；锁屏、切后台几分钟后回来，
   分片在后台继续（见下方 `native/README.md` 的后台上传验证）。
10. **诊断日志**：设置 › 诊断日志 › 右上角“分享日志文件…”弹出系统分享面板；有问题时把日志发过来。

## 原生接口约定

- 凭据只在原生（Keychain），Token 只在原生刷新；Dart 浏览云端时用 `SessionApi.accessToken()` 取 Token。
- 和备份有关的状态都以原生为准：系统在后台唤醒 App 时不运行 Dart 逻辑。
- 原生的错误带 `code`（见 `pigeons/native.dart` 中各方法的说明），`message` 是给用户看的中文。
- 原生推送：备份进度（有变化才推，每秒最多 2 次）、会话变化（失效或切换地址）、相册权限变化。
