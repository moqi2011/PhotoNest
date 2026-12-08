# PhotoNest

家庭私有相册备份系统。设计文档见 [docs/](./docs/README.md)，开发计划见 [docs/06-开发计划.md](./docs/06-开发计划.md)。

## 目录

```
apps/        Django 应用（accounts、core、library、uploads …）
photonest/   项目配置；settings 分为 base / dev / prod / test
deploy/      Dockerfile、Compose、Nginx；部署步骤见 deploy/README.md
tests/       pytest 测试
web/         Vue 3 前端；开发方式见 web/README.md
docs/        设计文档
```

## 本地开发

需要 [uv](https://docs.astral.sh/uv/) 和 Docker。uv 会自动下载 Python 3.12。
媒体处理依赖系统库：libvips（含 `libheif-plugin-libde265` 才能读 HEIC）、ExifTool、FFmpeg，
Debian/Ubuntu 上的包名见 `deploy/Dockerfile`。没有这些库时 Django 无法启动，可以只用下面的远程测试。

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

测试使用 PostgreSQL（与生产一致），本机没有数据库时用下面的远程测试。

### 远程测试

在测试主机上跑完整测试：PostgreSQL 数据库，系统依赖（ExifTool、libvips、FFmpeg）与生产镜像相同。

```bash
scripts/remote-test.sh                   # 后端 ruff + mypy + 全部测试，再跑 Web 前端的检查
scripts/remote-test.sh pytest -k upload  # 后端：只跑指定命令
scripts/remote-test.sh web               # Web 前端：接口类型、类型检查、lint、单元测试、构建
scripts/remote-test.sh e2e               # 端到端（Playwright + Nginx + Django），结果与截图在 web/e2e-results/
scripts/remote-test.sh pytest -p no:cacheprovider -m perf -s tests/test_performance.py  # 性能测试
```

脚本会把工作区（含未提交的修改）同步到测试主机，在 `deploy/docker-compose.test.yml` 中运行。测试主机需要能 SSH 登录、装有 Docker；默认主机别名为 `photonest-test`（在 `~/.ssh/config` 中配置），可用 `PHOTONEST_TEST_HOST` 覆盖。

## 约定

- 对外 ID 一律 UUIDv7（`apps.core.ids.uuid7`），不用自增 ID。
- 返回用户资源的视图继承 `apps.core.permissions.OwnedQuerySetMixin`；每个这样的接口都要有跨用户返回 404 的测试（`tests/isolation.py`）。
- 错误响应统一为 `{"error": {"code", "message", "details"}}`，业务错误继承 `apps.core.exceptions.APIError`。
- 写入原文件前调用 `apps.core.storage.require_originals_volume()`。
