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
ci/                  CI 用的脚本（选择模拟器）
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
