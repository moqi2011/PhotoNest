# PhotoNest

家庭私有相册备份系统。设计文档见 [docs/](./docs/README.md)，开发计划见 [docs/06-开发计划.md](./docs/06-开发计划.md)。

## 目录

```
apps/        Django 应用（accounts、core、library、uploads …）
photonest/   项目配置；settings 分为 base / dev / prod / test
deploy/      Dockerfile、Compose、Nginx；部署步骤见 deploy/README.md
tests/       pytest 测试
web/         Vue 3 前端；开发方式见 web/README.md
mobile/      iOS App：Flutter 界面与原生代码（PhotoNestKit 在 mobile/native）；见 mobile/README.md
docs/        设计文档
```

## 本地开发

需要 [uv](https://docs.astral.sh/uv/) 和 Docker。uv 会自动下载 Python 3.12。
媒体处理依赖系统库：libvips（含 `libheif-plugin-libde265` 才能读 HEIC）、ExifTool、FFmpeg，
Debian/Ubuntu 上的包名见 `deploy/Dockerfile`。没有这些库时 Django 无法启动，可以只用下面的 Docker 测试。

```bash
uv sync                                               # 安装依赖（首次会生成 uv.lock）
docker compose -f deploy/docker-compose.dev.yml up -d # PostgreSQL + Redis
uv run python manage.py migrate
uv run python manage.py createsuperuser
uv run python manage.py runserver
```

- API 文档（仅开发环境）：http://127.0.0.1:8000/api/v1/docs/
- 健康检查：http://127.0.0.1:8000/api/v1/server/ping

检查与测试：

```bash
uv run ruff check . && uv run ruff format --check .
uv run mypy .
```

测试使用 PostgreSQL（与生产一致），平时用下面的脚本在 Docker 中运行。

### 在 Docker 中测试

在本机 Docker 中跑完整测试：PostgreSQL 数据库，系统依赖（ExifTool、libvips、FFmpeg）与生产镜像相同。

```bash
scripts/test.sh                   # 后端 ruff + mypy + 全部测试、数据库备份脚本测试，再跑 Web 前端的检查
scripts/test.sh backup            # 数据库备份与恢复脚本
scripts/test.sh ios               # iOS 业务代码：接口代码一致、编译、单元测试
scripts/gen-thumbhash-vectors.sh  # 升级前端 thumbhash 后重新生成 ThumbHash 测试向量
scripts/test.sh pytest -k upload  # 后端：只跑指定命令
scripts/test.sh web               # Web 前端：接口类型、类型检查、lint、单元测试、构建
scripts/test.sh e2e               # 端到端（Playwright + Nginx + Django），结果与截图在 web/e2e-results/
scripts/test.sh pytest -p no:cacheprovider -m perf -s tests/test_performance.py  # 性能测试
```

脚本从当前工作区（含未提交的修改）构建镜像，在 `deploy/docker-compose.test.yml`（端到端为 `deploy/docker-compose.e2e.yml`）中运行，需要本机装有 Docker 且当前用户能直接使用。

## 约定

- 对外 ID 一律 UUIDv7（`apps.core.ids.uuid7`），不用自增 ID。
- 返回用户资源的视图继承 `apps.core.permissions.OwnedQuerySetMixin`；每个这样的接口都要有跨用户返回 404 的测试（`tests/isolation.py`）。
- 错误响应统一为 `{"error": {"code", "message", "details"}}`，业务错误继承 `apps.core.exceptions.APIError`。
- 写入原文件前调用 `apps.core.storage.require_originals_volume()`。
