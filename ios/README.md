# PhotoNest iOS

设计见 `docs/02-系统架构与技术选型.md` 第 3 节、`docs/03-核心流程设计.md` 第 2 节，任务见 `docs/06-开发计划.md` 第 5 节（M1b）。

## 目录

```
PhotoNestKit/        Swift Package：App 的业务代码
  PhotoNestCore      纯逻辑：本地备份状态机、重试退避、分片计划
  PhotoNestAPI       由 docs/api/openapi.yaml 生成的接口客户端（Generated/ 不要手改）
App/project.yml      App 工程定义（XcodeGen），PhotoNest.xcodeproj 由它生成、不提交
App/Sources/         App 本身（SwiftUI）
Tools/               开发工具（swift-openapi-generator），不是 App 的依赖
check-linux.sh       Linux 上的检查，在 Docker 中运行
ci/                  CI 用的脚本：选择模拟器、归档并上传 TestFlight
App/Icon/            App 图标的生成脚本（make_icon.py）
```

## 开发方式

没有 Mac 也能开发：不依赖 PhotoKit/UIKit 的代码在 Linux 的 Docker 中编译和测试（Swift 6.2，与 Xcode 26 一致）；
依赖 Apple 框架的部分由 GitHub Actions 的 macOS 环境编译、在模拟器上测试，真机验证通过 TestFlight。

```bash
scripts/test.sh ios                          # 接口代码与 OpenAPI 一致、编译、全部单元测试
scripts/test.sh ios swift test --filter 分片  # 只跑指定命令
scripts/gen-ios-api.sh                       # 后端接口改动、运行 scripts/export-openapi.sh 之后重新生成接口代码
```

- 依赖版本锁定在 `PhotoNestKit/Package.resolved`，改依赖后一并提交；CI 生成工程后复制给 Xcode 用。
- macOS 上的编译与模拟器测试在 `.github/workflows/ios.yml`，只在 `ios/`、`docs/api/` 有改动时运行。
  有 Mac 时也可以本地生成工程：`cd ios/App && xcodegen generate && open PhotoNest.xcodeproj`。
- 权限说明、后台模式、BGTask 标识在 `App/project.yml` 中（文档 02 第 3.1 节）。
- 测试用 Swift Testing（`import Testing`）。PhotoKit、网络等用协议抽象，测试中注入模拟实现（开发计划 M1b）。
- 分片上传要走后台 URLSession 的"从文件上传"，不经过生成的客户端；分片的切分规则在 `ChunkPlan` 中，与服务端一致。

## TestFlight

推送到 main（且 `ios/` 或 `docs/api/` 有改动）时，`.github/workflows/ios.yml` 在模拟器测试通过后归档 App 并上传到
TestFlight；也可以在 GitHub 的 Actions 页面选 iOS → Run workflow 手动上传。构建号是该 workflow 的运行序号。

签名用 Xcode 的云端托管证书：归档时不签名，导出时 xcodebuild 用 App Store Connect API Key 向苹果申请分发证书并签名，
证书和私钥不出现在仓库或 CI 里。脚本见 `ci/testflight.sh`。

### 一次性准备（在苹果后台和 GitHub 上操作）

1. **注册 App ID**：[Certificates, Identifiers & Profiles](https://developer.apple.com/account/resources/identifiers/list)
   → Identifiers → ＋ → App IDs → App，Bundle ID 选 Explicit，填 `io.github.moqi2011.PhotoNest`
   （与 `App/project.yml` 的 `PRODUCT_BUNDLE_IDENTIFIER` 一致；要换就两边一起改）。不用勾选额外的 Capabilities。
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
