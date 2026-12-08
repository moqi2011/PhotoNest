"""pytest 使用的配置。默认使用 SQLite 内存数据库，不需要启动 PostgreSQL 和 Redis。

需要在 PostgreSQL 上跑时设置 TEST_DATABASE_URL，例如：

    TEST_DATABASE_URL=postgres://photonest:photonest@localhost:5432/photonest uv run pytest
"""

import tempfile
from pathlib import Path

from .base import *  # noqa: F403
from .base import SIMPLE_JWT, env

SECRET_KEY = "test-secret-key-not-for-production"  # noqa: S105
SIMPLE_JWT["SIGNING_KEY"] = SECRET_KEY

ALLOWED_HOSTS = ["testserver", "localhost"]

DATABASES = {"default": env.db("TEST_DATABASE_URL", default="sqlite://:memory:")}

# 测试中不依赖 Redis
CACHES = {"default": {"BACKEND": "django.core.cache.backends.locmem.LocMemCache"}}
CELERY_TASK_ALWAYS_EAGER = True
CELERY_TASK_EAGER_PROPAGATES = True

# 加快测试中的密码哈希
PASSWORD_HASHERS = ["django.contrib.auth.hashers.MD5PasswordHasher"]

DATA_ROOT = Path(tempfile.mkdtemp(prefix="photonest-test-"))
ORIGINALS_ROOT = DATA_ROOT / "originals"
DERIVED_ROOT = DATA_ROOT / "derived"
UPLOADS_ROOT = DATA_ROOT / "uploads"
