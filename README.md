# PhotoNest

家庭私有相册备份系统。设计文档见 [docs/](./docs/README.md)，开发计划见 [docs/06-开发计划.md](./docs/06-开发计划.md)。

## 目录

```
apps/        Django 应用（accounts、core、library、uploads …）
photonest/   项目配置；settings 分为 base / dev / prod / test
deploy/      Dockerfile、Compose、Nginx；部署步骤见 deploy/README.md
tests/       pytest 测试
docs/        设计文档
```

## 本地开发

需要 [uv](https://docs.astral.sh/uv/) 和 Docker。uv 会自动下载 Python 3.12。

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
uv run pytest        # 默认使用 SQLite 内存数据库，不需要启动 PostgreSQL/Redis
```

测试库默认是 SQLite，因此模型和查询要同时兼容 SQLite 与 PostgreSQL。需要在 PostgreSQL 上验证时设置 `TEST_DATABASE_URL`。

## 约定

- 对外 ID 一律 UUIDv7（`apps.core.ids.uuid7`），不用自增 ID。
- 返回用户资源的视图继承 `apps.core.permissions.OwnedQuerySetMixin`；每个这样的接口都要有跨用户返回 404 的测试（`tests/isolation.py`）。
- 错误响应统一为 `{"error": {"code", "message", "details"}}`，业务错误继承 `apps.core.exceptions.APIError`。
- 写入原文件前调用 `apps.core.storage.require_originals_volume()`。
