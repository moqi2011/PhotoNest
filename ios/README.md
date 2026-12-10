# PhotoNest iOS

设计见 `docs/02-系统架构与技术选型.md` 第 3 节、`docs/03-核心流程设计.md` 第 2 节，任务见 `docs/06-开发计划.md` 第 5 节（M1b）。

App 的界面是 Flutter，工程在 `app/`（见 `app/README.md` 与文档 07）；这里是原生的业务代码、CI 脚本与真机验证说明。

## 目录

```
PhotoNestKit/        Swift Package：App 的业务代码
  PhotoNestCore      纯逻辑：本地备份状态机、重试退避、分片计划
  PhotoNestAPI       由 docs/api/openapi.yaml 生成的接口客户端（Generated/ 不要手改），以及时间格式等配置
  PhotoNestBackup    登录与 Token 自动刷新（ServerConnection）、本地数据库（BackupStore，GRDB）、
                     备份引擎（BackupEngine）、上传协调（UploadCoordinator）；PhotoKit/服务端/后台会话用协议注入
Tools/               开发工具（swift-openapi-generator），不是 App 的依赖
check-linux.sh       Linux 上的检查，在 Docker 中运行
ci/                  CI 用的脚本：安装 Flutter、准备 app/ios 工程、选择模拟器、归档并上传 TestFlight
```

App 本身（`app/ios/Runner/`）：`PhotoKitLibrary`、`BackgroundUploader` 是引擎协议的 Apple 实现，`AppServices`
把它们组装起来（后台唤醒时也用），`Native/` 把它们通过 Pigeon 接口提供给 Flutter 界面。

```
```

## 开发方式

开发机不需要 Mac：不依赖 PhotoKit/UIKit 的代码在 Linux 的 Docker 中编译和测试（Swift 6.2，与 Xcode 26 一致）；
依赖 Apple 框架的部分由 GitHub Actions 的 macOS 环境编译、在模拟器上测试；真机验证在 Mac 上用 Xcode 装到 iPhone，或通过 TestFlight。

```bash
scripts/test.sh ios                          # 接口代码与 OpenAPI 一致、编译、全部单元测试
scripts/test.sh ios swift test --filter 分片  # 只跑指定命令
scripts/gen-ios-api.sh                       # 后端接口改动、运行 scripts/export-openapi.sh 之后重新生成接口代码
```

- 依赖版本锁定在 `PhotoNestKit/Package.resolved`，改依赖后一并提交；CI 准备工程时复制给 Xcode 用（`ci/prepare-app.sh`）。
- macOS 上的编译与模拟器测试在 `.github/workflows/ios.yml`，只在 `ios/`、`app/`、`docs/api/` 有改动时运行：
  PhotoNestKit 的测试在模拟器上跑一遍，再编译整个 App。
- 权限说明、后台模式、BGTask 标识在 `app/ios/Runner/Info.plist` 中（文档 02 第 3.1 节）。
- 测试用 Swift Testing（`import Testing`）。PhotoKit、网络等用协议抽象，测试中注入模拟实现（开发计划 M1b）。
- 分片上传要走后台 URLSession 的"从文件上传"，不经过生成的客户端；分片的切分规则在 `ChunkPlan` 中，与服务端一致。
- 生成的客户端要用 `Configuration.photoNest`：服务端的时间带微秒，默认配置解析不了。
- 改了上传协议或认证时，用真实服务器跑一遍 `LiveServerTests`（见下一节），单元测试的模拟响应发现不了接口文档与实现不一致。

## 局域网开发服务器与真机验证

iPhone 连这台开发机上的服务器（与生产相同的镜像与 Nginx 配置，数据存在 Docker 卷里）：

```bash
scripts/lan-server.sh up        # 打印服务器地址（http://<局域网 IP>:8080）与账号（默认 ios / photonest-dev）
scripts/lan-server.sh logs      # 看 api、worker、nginx 的日志
scripts/lan-server.sh down      # 停止；reset 删除全部数据

# 不用手机，先在 Linux 上把上传协议跑一遍
PHOTONEST_LIVE_SERVER=http://<局域网 IP>:8080 scripts/test.sh ios swift test --filter LiveServerTests
```

App 用 HTTP 地址（与生产的内网地址一样，iOS 用 JWT）。上传的照片在浏览器里看：`https://<局域网 IP>:8443`，
用同一账号登录（Web 的 Cookie 只走 HTTPS；自签证书，浏览器提示不安全时选继续访问。用 IP 访问时浏览器不发 SNI，
所以这个端口由 `deploy/lan/lan-https.conf` 单独提供，不经过生产模板中拒绝未知域名的 server）。

真机验证（开发计划 3.3 节），在 Mac 上装到 iPhone 后（`app/README.md` 的"在 Mac 上装到 iPhone"）：

1. **登录**：内网地址填 `lan-server.sh` 打印的地址（第一次会询问本地网络权限，选允许）。
2. **相册与导出**：允许访问所有照片后自动开始备份。在"设置 › 诊断日志"中看每个文件的导出耗时、是否从 iCloud 下载
   （Flutter 版的诊断日志页在第 2 步加上，之前可在 Xcode 的"Devices and Simulators"中下载 App 容器里的 `log.txt`）。
3. **后台上传**：备份大视频时（分片 8 MiB）分别试：
   - 切到后台 / 锁屏几分钟后回来：已交给系统的分片是否在后台完成（日志中的时间）；
   - 在多任务中划掉 App：**iOS 会取消该 App 的后台任务**，重开 App 后应看到分片失败后重传、续传完成；
   - 15 分钟以上（Access Token 过期）后才完成的分片：日志里应看到 401 后刷新 Token 重传。
4. "设置 › 诊断日志"右上角可分享日志，作为结论的依据。

## TestFlight

推送到 main（且 `ios/`、`app/` 或 `docs/api/` 有改动）时，`.github/workflows/ios.yml` 在模拟器测试通过后归档 App 并上传到
TestFlight；也可以在 GitHub 的 Actions 页面选 iOS → Run workflow 手动上传。构建号是该 workflow 的运行序号。

签名用 Xcode 的云端托管证书：归档时不签名，导出时 xcodebuild 用 App Store Connect API Key 向苹果申请分发证书并签名，
证书和私钥不出现在仓库或 CI 里。脚本见 `ci/testflight.sh`。

### 一次性准备（在苹果后台和 GitHub 上操作）

1. **注册 App ID**：[Certificates, Identifiers & Profiles](https://developer.apple.com/account/resources/identifiers/list)
   → Identifiers → ＋ → App IDs → App，Bundle ID 选 Explicit，填 `io.github.moqi2011.PhotoNest`
   （与 `app/ios/Runner.xcodeproj` 中的 `PRODUCT_BUNDLE_IDENTIFIER` 一致；要换就两边一起改）。不用勾选额外的 Capabilities。
2. **创建 App 记录**：[App Store Connect](https://appstoreconnect.apple.com/apps) → App → ＋ 新建 App：
   平台 iOS，名称随意（在 App Store 上全局唯一，例如“PhotoNest 家庭相册”，只用于 TestFlight 也要唯一），
   主要语言简体中文，套装 ID 选上一步的 Bundle ID，SKU 随意（如 `photonest`）。
3. **创建 API Key**：App Store Connect → 用户和访问 → 集成 → App Store Connect API → 团队密钥 → ＋，
   名称如 `github-actions`，**访问权限选“管理”（Admin）**：云端托管证书需要这个权限。
   生成后**下载 .p8 文件**（只能下载一次），记下页面上的 **Issuer ID** 和该密钥的 **Key ID**。
4. **查团队 ID**：[Membership details](https://developer.apple.com/account) 中的 Team ID（10 位字母数字）。
5. **填入 GitHub Secrets**：仓库 Settings → Secrets and variables → Actions → New repository secret，添加 4 项：

   | 名称 | 值 |
   | --- | --- |
   | `APPLE_TEAM_ID` | 第 4 步的 Team ID |
   | `ASC_KEY_ID` | 第 3 步的 Key ID |
   | `ASC_ISSUER_ID` | 第 3 步的 Issuer ID |
   | `ASC_PRIVATE_KEY` | .p8 文件的全部内容（含 `-----BEGIN PRIVATE KEY-----` 首尾两行） |

6. **添加测试员**：App Store Connect → 该 App → TestFlight → 内部测试 → ＋ 新建群组，把自己（和家人的 Apple ID，
   需先在“用户和访问”中加入团队）加进去。iPhone 上安装 TestFlight App，用同一 Apple ID 登录即可看到构建。

Secrets 只在推送到 main 或手动运行时使用，来自其他人 fork 的 PR 拿不到。.p8 文件与 Admin 权限的 API Key
可以管理整个开发者账号，不要提交到仓库或发给别人；泄露时在第 3 步的页面吊销并重新生成。
