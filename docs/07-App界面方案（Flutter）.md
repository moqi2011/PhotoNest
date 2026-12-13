# 07 App 界面方案（Flutter）

> 状态：已确认（2026-12-09），按第 9 节实施，进度见文档 06。

## 1. 决策与范围

- iOS App 的**界面改用 Flutter**：登录、备份页、设置、备份范围、失败列表、诊断日志、云端网格、大图查看。
- **原生（Swift）只做 Flutter 做不了或不该做的事**：相册读取与导出、备份引擎、后台 URLSession 上传、Keychain、网络与电量状态、后台任务（BGTask，后续）。这部分就是现有的 `PhotoNestKit` 加 App 里的 `PhotoKitLibrary`、`BackgroundUploader`、`AppServices`，**保留不重写**。
- **暂不做 Android**。Dart 侧不写 iOS 专有逻辑，原生接口与平台无关，将来做 Android 时只需用 Kotlin 实现同一套原生接口（备份引擎要重写一份）。
- 现有 SwiftUI 界面（`ios/App/Sources/*View.swift`、`AppModel.swift`、`PhotoNestApp.swift`）在 Flutter 版本可用后删除。

**为什么这样分**：备份必须在界面不在时也能工作。系统在后台唤醒 App 完成上传、处理 BGTask 时，不应依赖 Dart 代码是否运行。所以**一切与备份有关的状态都以原生为准**，Flutter 只是显示和发指令。

## 2. 总体结构

```mermaid
flowchart LR
    subgraph Flutter["Flutter（Dart）"]
        UI[页面与状态] --> API[接口客户端<br/>OpenAPI 生成]
        UI --> Bridge[原生接口<br/>Pigeon 生成]
    end
    subgraph Native["原生（Swift）"]
        Host[接口实现<br/>Runner] --> Services[AppServices]
        Services --> Kit[PhotoNestKit<br/>备份引擎 / 本地数据库 / ServerConnection]
        Services --> PK[PhotoKitLibrary]
        Services --> BU[BackgroundUploader]
    end
    Bridge <--> Host
    API -->|浏览：资产列表、按月统计、签名 URL| Server[(服务端)]
    Kit -->|备份：check / 上传 / complete| Server
```

两条通往服务端的路：

| 用途 | 谁发请求 | 说明 |
| --- | --- | --- |
| 备份（check、创建会话、分片、complete） | 原生 | 不变；后台也要能发 |
| 浏览（`/assets`、`/assets/buckets`、`/me`、将来的相册、下载） | Dart | 用 OpenAPI 生成的 Dart 客户端 |

## 3. 登录与凭据

凭据**只保存在原生**（Keychain，`AfterFirstUnlockThisDeviceOnly`，与现在相同），Token 刷新只在原生的 `ServerConnection` 中进行，保证"并发只刷新一次"和后台上传共用同一份 Token。

- 登录：Dart 收集服务器地址（内网、外网）、用户名、密码，调用原生 `login`；原生探测地址、获取 Token、存入 Keychain，返回会话信息。
- Dart 发浏览请求时，向原生要 Access Token（`accessToken()`：剩余有效期不足 60 秒时原生先刷新），放进 `Authorization` 头。
- 收到 401：Dart 调一次 `accessToken(forceRefresh: true)` 后重试；仍为 401 或刷新失败，原生清除凭据并推送"会话失效"，界面回到登录页。
- 服务器地址（内网 / 外网）也由原生决定：回到前台时原生重新探测，地址变了推送给 Dart，Dart 改用新的 base URL。
- 派生文件是签名 URL（`/m/d/...?e=&s=`），**不带 Token**，图片组件直接加载。

## 4. 原生接口（Pigeon）

用 Pigeon 从一份 Dart 定义（`mobile/pigeons/native.dart`）生成 Dart 与 Swift 两边的类型安全代码，生成结果提交到仓库，CI 检查与定义一致（同 OpenAPI 生成代码的做法）。

### 4.1 Flutter 调原生（`@HostApi`）

| 接口 | 方法 | 说明 |
| --- | --- | --- |
| `SessionApi` | `current() -> Session?` | 启动时读取：用户名、当前服务器地址、内外网 |
| | `login(LoginRequest) -> Session` | 错误码见 4.3 |
| | `logout()` | 停止备份、取消上传、清除凭据与本地备份记录 |
| | `accessToken(forceRefresh) -> String` | |
| `BackupApi` | `snapshot() -> BackupSnapshot` | 当前状态，进入页面时调用 |
| | `start()` / `stop()` | |
| | `settings() -> Settings` / `updateSettings(Settings)` | 对应 `BackupSettings`，含自动备份开关与备份范围；两者改变时原生按新设置重新扫描 |
| | `failedItems(limit) -> [FailedItem]` | |
| | `retryFailed() -> Int` | |
| | `resetLocalRecords()` | |
| | `items(offset, limit, notBackedUp) -> GridPage`、`days(notBackedUp) -> [DayCount]` | “添加照片”的本机照片网格（`days` 是按拍摄日期分组的数量，顺序与 `items` 一致；`notBackedUp` 只要还没备份的）：本地数据库中的记录，按拍摄时间从新到旧；每项有 id、类型、拍摄时间、状态（未备份 / 等待上传 / 备份中 / 已备份 / 失败 / 服务端已删除）、失败原因、服务端 Asset ID、待加入与本机加入过的相册 |
| | `backUp(ids, albumId?) -> Int` | 备份选中的照片到云端相册（null 表示只进照片库）：排到最前面（`priority`），失败的立即重试，开始备份；已备份的直接加入相册。返回要上传的数量 |
| | `cancel(ids, albumId?) -> Int` | 还没加入相册的“不加入相册”：不再加入这个相册，没有别的待加入相册时取消上传（albumId 为 null 时直接取消上传）；正在上传的让它传完 |
| | `albumPending(albumId) -> [GridItem]` | 要加入这个相册、还没加入的本机照片（相册页最前面显示） |
| `CloudApi` | `albums() -> [CloudAlbum]`、`createAlbum(title)`、`renameAlbum(albumId, title)`、`deleteAlbum(albumId)`、`albumAssetIds(albumId) -> [String]`、`albumAssets(albumId, cursor) -> CloudAssetPage`、`addAssets(albumId, assetIds)`、`removeAssets(albumId, assetIds)` | 自己的相册（id、标题、数量、封面）；相册中全部照片的服务端 ID 用于显示勾选（含在 Web 端加入的）。删除相册时本地备份记录中不再待加入它 |
| | `libraryBuckets() -> [CloudBucket]`、`libraryAssets(cursor) -> CloudAssetPage` | 图库：按月统计与游标分页；每张有缩略图 / 预览 / 实况视频的签名 URL、尺寸、ThumbHash、收藏、子类型 |
| | `assetDetail(assetId) -> AssetDetailData`、`setFavorite(ids, favorite)`、`deleteAssets(ids)`、`restoreAssets(ids)` | 大图的详情（EXIF 数值在原生解析）、收藏、删除进回收站与撤销。有照片不存在时整批不执行，抛出 `not_found` |
| | `cacheDirectory() -> String` | 云端缩略图、预览图的磁盘缓存目录（Caches，系统空间不足时可能清理） |
| | （都走原生的 `ServerConnection`，与备份共用登录状态） | 原图、视频由 Dart 带 `accessToken()` 直接请求 `/assets/{id}/files/original` |
| `LibraryApi` | `authorization() -> Authorization` | `notDetermined / denied / restricted / limited / authorized` |
| | `requestAuthorization() -> Authorization` | |
| | `presentLimitedPicker()` | "部分照片"时调整可见照片 |
| | `openSettings()` | 跳到系统设置 |
| | `albums() -> [Album]` | 备份范围的相簿列表（id、标题、数量、是否系统分类、封面 id） |
| | `thumbnail(localIdentifier, side) -> Bytes?`、`image(localIdentifier, maxSide) -> Bytes?` | 网格与相簿封面的缩略图；大图用本机的清晰图（不从 iCloud 下载，没有时用服务端预览图） |
| `DiagnosticsApi` | `logText() -> String`、`logFilePath() -> String`、`clearLog()`、`shareLog()`、`appVersion()` | 诊断日志页；`shareLog` 弹出系统分享面板（不用 share_plus） |
| `PreferencesApi` | `intValue(key) -> Int?`、`setIntValue(key, value)` | 界面偏好（网格每行张数），存在 UserDefaults（键前缀 `ui.`） |

耗时的方法在 Pigeon 中标为 `@async`，Swift 侧用 `async` 实现。

### 4.2 原生推送给 Flutter（`@FlutterApi`）

| 方法 | 时机 |
| --- | --- |
| `onSnapshot(BackupSnapshot)` | 备份进行中每秒最多 2 次，状态变化（开始、暂停、结束）时立即推送；没有变化不推送 |
| `onSessionChanged(Session?)` | 会话失效（为 null）、服务器地址切换 |

`BackupSnapshot`：阶段（`idle / scanning / checking / exporting / uploading / paused`）、是否在运行、暂停原因、最近错误、汇总（总数、已备份、跳过、待处理、进行中、失败、已备份字节数）、正在上传的项目（标题、已完成分片 / 总分片、字节数）、本轮扫描结果。字段基本照搬现在 `AppModel` 读取的 `BackupSummary`、`BackupEngine.Status`、`PendingUpload`，以后加速度、剩余时间也加在这里。

现在 `AppModel` 是界面每秒轮询 `refresh()`；改为原生侧有一个 `SnapshotPublisher`，只在 Flutter 订阅（界面在前台）时运行，比较前后两次快照，有变化才推送。

### 4.3 错误

原生抛出 `PigeonError(code, message, details)`，Dart 侧统一转成带错误码的异常：

| code | 含义 |
| --- | --- |
| `invalid_credentials` | 用户名或密码错误 |
| `unreachable` | 内外网地址都连不上 |
| `not_logged_in` | 没有凭据或已失效 |
| `photo_access` | 没有相册权限 |
| `internal` | 其他，message 写入诊断日志 |

## 5. Flutter 侧

### 5.1 选型

尽量只用纯 Dart 包，少引入带原生代码的插件（每个插件都会给 iOS 工程加依赖，出了问题只能在 Mac 上排查）。

| 领域 | 选型 | 说明 |
| --- | --- | --- |
| 版本 | Flutter 稳定版，版本号锁定在 Dockerfile、CI 与 `mobile/README.md` 三处，一起升级 | |
| 状态管理 | Riverpod | 原生接口、接口客户端都以 Provider 注入，测试时替换为假实现 |
| 路由 | Navigator（`CupertinoTabScaffold`，各标签自己的导航栈；大图、添加照片等推到根导航栈） | 底部三个标签，与 iOS“照片”一致：图库（全部照片的时间线）、相册、设置（2026-12 起围绕云端相册，不再有“备份”标签） |
| 接口客户端 | 不生成 Dart 客户端：浏览也走原生的 `ServerConnection`（`CloudApi`），与备份共用登录状态与 Token 刷新 | 原计划用 dart-dio 生成，实际只有原图 / 视频由 Dart 直接请求（`video_player` 带 `Authorization`） |
| 网络 | dio | 只在假实现（Linux 调试、测试）中用来登录开发服务器 |
| 图片缓存 | 自己实现一层：内存 LRU + 磁盘缓存，**以 资产 id + 派生类型 为键**，不用 URL 当键 | 签名 URL 的 `e=`、`s=` 会变，以 URL 为键会反复下载 |
| 占位图 | ThumbHash 解码（Dart），用 `tests/data/thumbhash_vectors.json` 校验与服务端一致 | |
| 视频、Live Photo | video_player（iOS 上即 AVPlayer） | |
| 分享日志 | 原生 `UIActivityViewController`（`DiagnosticsApi.shareLog`） | 原计划用 share_plus，只为这一处不值得多一个插件 |
| 界面风格 | iOS 原生风格，全部用 Cupertino 组件（`cupertino_ui` 包）：大标题导航栏、inset grouped 分组列表、标签栏各自的导航栈、操作表 | 最初用 Material 3 按 iOS 习惯调整，看起来仍不像 iOS App，2026-12 改为 Cupertino；不再依赖 `material_ui` |

### 5.2 页面

与现在的 SwiftUI 版本一一对应，先做到功能相同：

| 页面 | 内容 |
| --- | --- |
| 登录 | 内网地址、外网地址（可选）、用户名、密码 |
| 图库（首页） | 服务端全部照片的时间线（公共组件 `TimelineGrid`，相册内容页共用），与 iOS“照片”一致：方形网格，新拍的在最下面，打开时停在最下面；上方浮着最上面一行的月份与总数（渐变背景，点一下回到最早）。总数与月份来自 `/assets/buckets`（按月），内容用 `/assets` 游标按页顺序加载，未加载的灰色占位，已加载的先显示 ThumbHash；本机有的照片用本机缩略图。角标：视频时长、实况、收藏。两指捏合在每行 3 / 5 / 9 张之间切换并记住（按年 / 月分级不做）。月份右边“选择”进入多选：点选、横向拖动连选（拖到边缘自动滚动），下方工具栏添加到相册、收藏、删除。有照片上传完成、回到前台时刷新 |
| 相册 | 云端相册的封面网格（封面照片在本机时用本机缩略图），右上角 ＋ 新建相册，下拉刷新。上方一行简短上传状态（有选中的照片或正在上传时显示，可停止 / 开始，点开是备份详情）与上一轮的错误提醒 |
| 相册内容 | 与图库相同的时间线（公共组件 `TimelineGrid`：新拍的在最下面，上方浮着月份；这里上方另有返回、“…”（重命名、删除相册）与 ＋ 添加照片，月份下面是“相册名 · N 项 · 正在加入 M 项”）。最下面是要加入这个相册、还没加入的本机照片，右下角是状态（等待上传、上传中进度环、失败 !），点开可重试或“不加入相册”；相册中的照片服务端分页加载，本机有的用本机缩略图。多选时工具栏另有“从相册移除”（照片仍在服务端）。传完一批、回到前台时刷新 |
| 添加照片 | 从底部上拉的窗口（iOS sheet，可下拉关闭）：本机全部照片的网格（不受备份范围限制），按拍摄日期分组，每天右边“全选 / 取消”，横向拖动连选，上方切换“全部 / 未备份”；勾选后点“添加”，在后台上传并加入相册（已在服务端的直接加入，不重复上传）。已在相册中的显示灰色的勾、不能再选；右下角是备份状态（实心云：已在服务端）。相册权限的请求与“部分照片”的提醒在这里 |
| 备份详情 | 进度卡片（阶段、选中照片的进度、当前文件）、各状态数量（已备份、等待上传、失败、未备份）、正在上传的项目与上传速度（按分片进度估算的最近 10 秒平均）、开始 / 停止 |
| 失败列表 | 原因、下次重试时间、全部重试 |
| 设置 | 账号与服务器、自动备份（打开时下面显示备份范围）、仅 Wi-Fi、仅充电、低电量暂停、屏幕常亮、清空本地记录、诊断日志、注销、版本。打开 App 时总会开始一轮：开着自动备份时上传范围内的新照片，并继续上传手动添加的 |
| 备份范围 | 自动备份的范围：全部照片 / 选择的相簿（我的相簿、系统分类，封面与数量，可多选）。范围外的照片仍可在相册中手动添加 |
| 大图 | 在整个图库（或相册）上左右翻页（左滑看更新的，未加载的先占位）、双击与双指缩放、下拉关闭、点一下隐藏上下栏；视频播放原文件（带 Token）、可拖动进度；实况照片按住播放。下方工具栏：收藏、详情（拍摄时间与时区、相机与参数、文件、坐标、所在相册）、删除（确认，4 秒内可撤销），相册中另有“从相册移除” |

### 5.3 Live Photo

Web 端的做法是在预览图上叠一层 `live.mp4`（服务端转码好的派生文件，签名 URL），按住播放。App 照搬：预览图 + video_player，按住播放、松开停止，播放前后淡入淡出。**不需要原生**。

只有在效果明显不如系统（例如需要系统那种带震动反馈、过渡自然的播放）时，才考虑原生的 `PHLivePhotoView`（Flutter 的 `UiKitView` 嵌入）。那时要注意：`PHLivePhoto` 要求图片与视频带同一个内容标识，服务端转码后的 mp4 不带，得下载原图和原视频，代价大，所以默认不这样做。

## 6. 原生侧

- `AppServices`、`PhotoKitLibrary`、`BackgroundUploader`、`AppDelegate` 的后台会话处理**基本不动**，从 `ios/App/Sources` 移到 Flutter 工程的 `mobile/ios/Runner/`。
- `AppModel` 拆成第 4 节的几个接口实现（`SessionHost`、`BackupHost`、`LibraryHost`、`DiagnosticsHost`）加 `SnapshotPublisher`；`AppModel` 里"打开 App 时自动备份""回到前台重新探测地址""屏幕常亮"这些逻辑也移到原生，由 App 生命周期驱动，不依赖 Flutter 是否已经显示。
- `AppDelegate` 继承 `FlutterAppDelegate`，`handleEventsForBackgroundURLSession` 照旧交给 `BackgroundUploader`。系统在后台唤醒 App 时 Flutter 引擎也会启动，但后台逻辑不调用 Dart。
- `PhotoNestKit` 作为本地 Swift Package 加入 Runner 工程，放在 `mobile/native/PhotoNestKit`（原 `ios/PhotoNestKit`，与 Flutter 工程合并到 `mobile/` 下），Linux 上的测试（`scripts/test.sh ios`）不变。

## 7. 目录与工程

```text
mobile/                      Flutter 工程（App 的全部代码）
├── lib/
│   ├── main.dart
│   ├── native/              Pigeon 生成的 Dart 代码 + 假实现（Linux 调试、测试用）
│   ├── library/  albums/  backup/  settings/  login/
│   ├── viewer/              大图、视频与实况、详情、对照片的操作
│   └── common/              图片缓存、ThumbHash、主题、时间线网格、拖动连选
├── pigeons/native.dart      原生接口定义
├── test/                    单元测试、Widget 测试
├── ios/
│   ├── Runner.xcodeproj     提交到仓库（不再用 XcodeGen）
│   ├── Runner/              原生代码：接口实现、AppServices、PhotoKitLibrary、BackgroundUploader、Info.plist、图标
│   └── Flutter/*.xcconfig   签名、Bundle ID 等设置写在 xcconfig 里，尽量不改 pbxproj
├── native/                  PhotoNestKit（Swift Package，Linux 可测）、接口代码生成工具
└── ci/                      安装 Flutter、准备工程、testflight.sh 等
```

**为什么不再用 XcodeGen**：Flutter 用 Swift Package Manager 管理插件时，会自己往 `Runner.xcodeproj` 里加依赖，XcodeGen 重新生成会把它冲掉（CocoaPods 已停止接收新版本，不考虑）。所以工程文件提交到仓库，常改的设置放在 xcconfig 中，在 Linux 上也能改。

## 8. 开发、测试与发布

| 环节 | 在哪里 | 内容 |
| --- | --- | --- |
| 改界面 | **这台 Linux**：`flutter run -d linux`，原生接口用假实现 | 假实现直接用 Dart 调服务端登录（连 `scripts/lan-server.sh` 的服务器），所以云端浏览是真实数据；备份页显示模拟的进度。热重载，不需要 Mac |
| 自动测试 | Docker（新的 `app-test` 镜像，Flutter 版本锁定），`scripts/test.sh app` | `dart format` 检查、`flutter analyze`、`flutter test`、Pigeon 与接口客户端生成代码一致；CI 新增 `app` 任务 |
| 真机调试 | **你的 Mac**：iPhone 连上后 `flutter run` | 真实原生接口，同样可以热重载 |
| macOS CI | `.github/workflows/ios.yml` | 安装同版本 Flutter，`flutter build ios --no-codesign`；PhotoNestKit 模拟器测试不变；触发路径加上 `mobile/` |
| TestFlight | 推送到 main | `flutter build ios --release --config-only` 生成配置后，沿用现在 `testflight.sh` 的 xcodebuild 归档、云端托管证书签名、上传 |

Linux 桌面运行需要在这台电脑上装 Flutter SDK 和 GTK 开发库（只用于调界面，自动测试仍在 Docker 里）。

## 9. 实施步骤

1. **骨架**：创建 `mobile/`，Pigeon 接口、原生实现（包装现有 `AppServices`）、假实现；登录页和备份页；`scripts/test.sh app`、CI、TestFlight 跑通。完成后删除 SwiftUI 界面与 XcodeGen 配置。
2. **备份相关页面**：设置、备份范围、失败列表、诊断日志。至此功能与现在的 SwiftUI 版本相同。
3. **云端浏览**：网格（按月统计、ThumbHash、缓存、捏合缩放）、大图（缩放、视频、Live Photo）。
4. 继续 M1b 剩下的原生部分：BGTask、增量扫描、相册变化监听（上传速度已在 Flutter 侧按进度估算）。

每一步完成后都能出一个可用的 TestFlight 构建。

## 10. 已确认

- 备份范围：`PhotoNestKit` 部分与 `PhotoKitLibrary` 的相簿读取已提交，选择页面在第 2 步用 Flutter 做。
- 这台 Linux 与 Mac 都安装同版本 Flutter SDK（3.50.2）。
