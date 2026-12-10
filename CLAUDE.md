# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

PhotoNest：家庭私有相册备份系统。Django + DRF 服务端、Vue 3 Web 端、iOS App（开发中：界面是 Flutter，`mobile/`；原生业务代码 `mobile/native/PhotoNestKit`）。设计文档在 `docs/`（01 需求 … 05 部署），任务与进度以 `docs/06-开发计划.md` 为准，完成一项就在那里打勾并补充说明。文档、注释、提交说明都用中文。

## 命令

测试统一在本机 Docker 中运行（与生产相同的 libvips/ExifTool/FFmpeg，数据库用 PostgreSQL），镜像从当前工作区构建：

```bash
scripts/test.sh                        # 后端 ruff + ruff format --check + mypy + pytest、备份脚本测试，再跑 Web 检查
scripts/test.sh pytest tests/test_uploads.py -k resume   # 后端：只跑指定命令（替换默认 CMD）
scripts/test.sh web                    # Web：check:api、vue-tsc、eslint、prettier、vitest、build
scripts/test.sh web npx vitest run src/timeline/layout.spec.ts
scripts/test.sh backup                 # 数据库备份与恢复脚本（deploy/db-backup/selftest.sh）
scripts/test.sh ios                    # iOS PhotoNestKit：接口代码与 OpenAPI 一致、编译、swift test（Linux）
scripts/test.sh ios swift test --filter 分片
scripts/test.sh app                    # App 界面（Flutter）：Pigeon 生成代码一致、dart format、flutter analyze、flutter test
scripts/gen-app-native.sh              # 改 mobile/pigeons/native.dart（原生接口）后重新生成 Dart 与 Swift 代码
scripts/lan-server.sh up               # 局域网开发服务器，iPhone 真机调试连这台电脑（logs / down / reset）
scripts/test.sh e2e                    # Playwright 端到端（生产 Nginx 配置 + 生产配置 Django），结果在 web/e2e-results/
scripts/test.sh e2e npx playwright test -g 时间线
scripts/test.sh pytest -p no:cacheprovider -m perf -s tests/test_performance.py   # 5 万条数据的性能测试，默认跳过
scripts/gen-thumbhash-vectors.sh       # 重新生成 tests/data/thumbhash_vectors.json（升级前端 thumbhash 后）
```

- `scripts/test.sh` 结束时会 `down` 测试用的 compose 项目，不要同时跑两个实例（例如后端测试与 e2e 并行）。
- 本机可能没有 Node：需要在 `web/` 里跑的命令用 `scripts/test.sh web <命令>`（镜像内 `npm ci` 过的依赖）。
- 本机不装系统库时 Django 无法启动；本地开发见 README（`uv sync`、`deploy/docker-compose.dev.yml` 起 PostgreSQL + Redis、`runserver`；Web 用 `cd web && npm run dev`，`/api` 代理到 8000）。
- 测试 settings 为 `photonest.settings.test`：Celery eager、locmem 缓存、软件转码（`TRANSCODE_ENCODER = "software"`）。

### 接口变更流程

`docs/api/openapi.yaml` 是冻结的接口契约，`tests/test_openapi.py` 与 Web 的 `npm run check:api` 都会在它与代码不一致时失败：

1. 改后端接口后运行 `scripts/export-openapi.sh` 重新导出，检查 diff；
2. 在 `web/` 运行 `npm run gen:api` 重新生成 `src/api/schema.d.ts`（不要手改）；
3. 运行 `scripts/gen-ios-api.sh` 重新生成 `mobile/native/PhotoNestKit/Sources/PhotoNestAPI/Generated/`（不要手改，`scripts/test.sh ios` 检查一致）；
4. 同步更新文档 04 的接口描述。

## 架构

### 服务端（`apps/`）

- **core**：基础设施。`ids.uuid7`（所有对外 ID 都是 UUIDv7）、`permissions.OwnedQuerySetMixin`、`exceptions`（统一错误格式 `{"error": {"code","message","details"}}`，业务错误继承 `APIError`）、`storage`（存储抽象）、`files`（签名 URL 与 X-Accel-Redirect）、`/server/ping`。
- **accounts**：自定义 `User`（UUID 主键、配额），Web 用 Session + CSRF，iOS 用 simplejwt（Refresh Token 绑定 `Device`，刷新时轮换，注销设备即失效），django-axes 防爆破。
- **uploads**：分片上传协议。`check`（L2 云标识 / L3 哈希去重，只查当前用户）→ 创建会话（配额检查）→ `PUT chunks/{n}` → `complete`（合并时算 SHA-256，复用已有 Blob 即 L4 秒传，事务内建 Asset；幂等，重复调用返回同一 `asset_id`）。并发场景靠行锁 + 重试，测试在 `tests/test_uploads_concurrency.py`。
- **library**：数据模型核心。`Blob`（内容寻址的物理文件，跨用户共享）← `AssetFile`（role：原图 / Live 视频 / edited …）← `Asset`（用户的一张照片/视频）；`Derivative` 按 Blob 生成，相同文件只处理一次。浏览接口：游标分页的 `/assets`、按月统计的 `/assets/buckets`、批量操作、下载（Live Photo 打包 zip，多选流式生成 zip）。
- **processing**：Celery 任务链（`media` 队列），`pipeline.py` 里每一步（元数据 → thumb/preview/ThumbHash → Live 视频转码）独立把 done/failed/skipped 写入 `Asset.processing`，可单独重跑；完成发 `asset_ready` 信号。`thumbhash.py` 是官方 JS 编码器的移植，前端用官方 `thumbhash` 包解码，两边必须一致：`tests/test_thumbhash.py` 用官方包生成的向量逐字节比对（常数通道 scale 为 0 时的 AC 位除外，见测试说明）。
- **albums**：个人相册。`sharing`、`places`、`ai` 目前是占位应用（M2/M3）。
- 业务逻辑放在各应用的 `services.py`，视图保持薄。

### 存储与文件分发（跨 core / deploy 的关键约定）

- `originals/` 在 NAS 上经 NFS 挂载，内容寻址、只写一次。NFS 没挂上时目录是本地空目录，所以**写原文件前必须调用 `storage.require_originals_volume()`**（检查 `.photonest-volume` 标记，失败返回 503）。写入走 `originals/.tmp/` → fsync → 同文件系统内 rename，不能从本地 SSD 直接 rename 到 NFS。
- 派生文件目录名是 `HMAC(DERIVED_KEY, sha256)`，不在 URL 中暴露文件哈希。
- 派生文件用签名 URL `/m/d/...?e=&s=`，由 Nginx `secure_link` 校验后直接发送；签名算法在 `apps/core/files.py` 和 `deploy/nginx/templates/photonest-locations.inc.template` 两处，必须一致。开发环境由 Django 的 `dev_derived_file` 代替 Nginx。
- 原文件由 Django 鉴权后返回 `X-Accel-Redirect` 到 `/_protected/`（Nginx internal）。

### 权限隔离

返回用户资源的视图继承 `OwnedQuerySetMixin`，别人的资源一律返回 **404**（不是 403）。每个这类接口都要有一条跨用户测试：`tests/isolation.py` 的 `assert_hidden_from(other_user, "get", url)`。

### Web（`web/src/`）

Vite + Vue 3 + TS + Pinia + TanStack Query + Naive UI + UnoCSS，TypeScript 锁定 5.9。`api/client.ts` 基于 openapi-fetch：写操作自动带 `X-CSRFToken`，错误统一为 `ApiError`，任何 401 跳转登录页。核心逻辑是可单测的纯 TS 模块，`.vue` 组件只做展示：

- `timeline/`：用 `buckets` 估算各月高度 → 按月加载 → justified layout + 虚拟滚动；多选（`selection.ts`，Shift 连选跨未加载月份）；相册页复用同一套布局。
- `viewer/`：PhotoSwipe 大图。序号由按月统计算出，可在整个图库上翻页，未加载的月份先占位；地址栏 `?asset=<id>` 可直达、后退关闭。

### iOS（`mobile/`：Flutter 界面，原生在 `mobile/ios/Runner` 与 `mobile/native`）

界面用 Flutter（`mobile/`，Riverpod，iOS 原生风格：只用 Cupertino 组件，来自 `cupertino_ui` 包，Flutter 3.47 起 `package:flutter/cupertino.dart`、`material.dart` 已弃用；不要引入 Material 组件，公共组件在 `lib/common/group.dart`），原生只做相册、备份引擎、后台上传、Keychain 与后台任务（文档 07）。两边通过 Pigeon 接口（`mobile/pigeons/native.dart`）通信，Swift 实现在 `mobile/ios/Runner/Native/`（`AppController` 由 App 生命周期驱动，负责回到前台重选地址、自动备份、推送进度）；凭据与备份状态以原生为准，后台唤醒时不依赖 Dart。Pigeon 的 Swift 类型与 PhotoNestKit 同在 Runner 模块，命名要错开（`SessionInfo`、`BackupSettingsData`……）；Runner 用 Swift 5 语言模式（Pigeon 生成的代码），PhotoNestKit 仍是 Swift 6。不在 iOS 上运行时（`flutter run -d linux` 调界面、测试）用 `mobile/lib/native/fake.dart`：登录真的连服务器，备份进度是模拟的。`mobile/ios/Runner.xcodeproj` 提交到仓库（Flutter 的 SPM 插件集成会改它，不能用 XcodeGen），构建设置写在 `mobile/ios/Flutter/PhotoNest.xcconfig`；在 Linux 上加 Swift 文件要同时编辑 pbxproj 的文件引用、分组与编译阶段（可用 `openstep_parser` 校验能否解析）。

开发机（Linux）没有 Xcode，用户另有一台 Mac 编译、装到 iPhone：`mobile/native/PhotoNestKit` 中不依赖 PhotoKit/UIKit 的代码在 Linux Docker（Swift 6.2，与 Xcode 26 一致）里编译测试；依赖 Apple 框架的部分由 GitHub Actions macOS 编译、模拟器测试，真机验证在用户的 Mac 上运行或走 TestFlight（用户 iPhone 为 iOS 26，最低支持 iOS 17）。因此纯逻辑要放在可在 Linux 编译的 target 里，PhotoKit、后台 URLSession 等通过协议注入。分片上传走后台 URLSession 的"从文件上传"，不经过生成的客户端；切分规则 `ChunkPlan` 与服务端 `UploadFile.total_chunks` 一致。登录、Token 刷新、本地数据库（GRDB，Linux 镜像装了 libsqlite3-dev）、备份引擎与上传协调都在 `PhotoNestBackup`（Linux 可测），App（`mobile/ios/Runner/`）只提供 PhotoKit（`PhotoKitLibrary`）与后台会话（`BackgroundUploader`）的实现；生成的客户端必须用 `Configuration.photoNest`（服务端时间带微秒）。单元测试的模拟响应发现不了接口文档与实现不一致（例如状态码），改认证或上传协议后用 `LiveServerTests` 对 `scripts/lan-server.sh` 起的服务器跑一遍（见 `mobile/native/README.md`）。`LiveServerTests` 默认用 lan-server 建的 `livetest` 账号，测试数据不进 App 用的账号。状态机唯一实现在 `BackupState.applying(_:)`。macOS 上的 PhotoNestKit 模拟器测试与 App 编译在 `.github/workflows/ios.yml`（仅 `mobile/`、`docs/api/` 改动时触发，Flutter 由 `mobile/ci/install-flutter.sh` 安装，版本与 `deploy/Dockerfile` 一致）；本机看不到 CI 日志时，公开仓库可不登录读 GitHub API 的任务状态与 annotations（xcbeautify 以 github-actions 格式输出错误）；任务日志下载需要管理员权限，拿不到，失败原因要靠 annotations 或在干净的 clone 中复现。TestFlight：推送到 main 时 `mobile/ci/testflight.sh` 归档并用云端托管证书签名上传，Secrets 与苹果后台的准备见 `mobile/native/README.md`。

### 部署与测试环境（`deploy/`）

- 一个多阶段 `Dockerfile`：`base`（系统依赖）→ `test` / `runtime`，以及 `web-test`、`web-build`、`web`（nginx:stable + 前端构建产物，生产与 e2e 共用）、`e2e`（Playwright，版本须与 `web/package.json` 一致）、`ios-test`（Swift 6.2）、`flutter` / `app-test`（Flutter SDK 与 App 检查）。
- `docker-compose.test.yml`（后端/Web/iOS/App 检查）、`docker-compose.e2e.yml`（整套环境，`seed_demo` 走真实媒体处理生成演示照片）、`docker-compose.yml`（生产，N100）、`docker-compose.dev.yml`（本地开发的 PostgreSQL + Redis）。
- 数据库备份是独立的 `db-backup` 服务（与数据库同版本的 PostgreSQL 镜像，不放进应用镜像：Debian 自带的 pg_dump 17 导出的文件恢复不到 PG16），脚本在 `deploy/db-backup/`，恢复用 `deploy/restore-db.sh`。
- Nginx 配置只有一份模板（`deploy/nginx/templates/`），生产与 e2e 共用。前端缓存：`index.html` 为 `no-cache`，Vite 输出的 `/assets/`（带哈希）长期缓存、不存在时返回 404 而不回退到 `index.html`；改 Vite 的输出目录或在 location 里加 `add_header` 时要一并处理（`add_header` 不继承，每处都要 include `security-headers.inc`），`web/e2e/hosting.e2e.ts` 覆盖这些响应头。
- 部署步骤、数据库备份与恢复、M0 验收清单在 `deploy/README.md`。CI（`.github/workflows/ci.yml`）跑同样的内容：backend（含备份脚本测试）、web、ios-linux、app、e2e。

## 约定

- HEIC 依赖 Debian trixie 系统 libvips + `libheif-plugin-libde265`，不要换成 pyvips-binary（不带 HEVC 解码器）。
- Live 视频转码在生产必须用核显 QSV，不可用时报错，不回退到 CPU。
- 提交说明：一句中文、以句号结尾，属于某里程碑时注明，如“实现相册界面（M1c）。”；需要时空一行写要点。
