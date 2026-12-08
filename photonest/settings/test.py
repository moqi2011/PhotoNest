"""pytest 使用的配置。数据库与生产一致使用 PostgreSQL，不依赖 Redis。

通常用 scripts/remote-test.sh 在测试主机上运行。在有 PostgreSQL 的机器上直接运行时，
用 TEST_DATABASE_URL 指定数据库（默认与开发环境相同）。
"""

import tempfile
from pathlib import Path

from .base import *  # noqa: F403
from .base import SIMPLE_JWT, env

SECRET_KEY = "test-secret-key-not-for-production"  # noqa: S105
SIMPLE_JWT["SIGNING_KEY"] = SECRET_KEY
SIGNED_URL_SECRET = "test-signed-url-secret"  # noqa: S105
DERIVED_KEY = "test-derived-key"

ALLOWED_HOSTS = ["testserver", "localhost"]

if env("TEST_DATABASE_URL", default=""):
    DATABASES = {"default": env.db("TEST_DATABASE_URL")}

# 测试中不依赖 Redis
CACHES = {"default": {"BACKEND": "django.core.cache.backends.locmem.LocMemCache"}}
CELERY_TASK_ALWAYS_EAGER = True
CELERY_TASK_EAGER_PROPAGATES = True

# 测试主机没有 Intel 核显
TRANSCODE_ENCODER = "software"

# 加快测试中的密码哈希
PASSWORD_HASHERS = ["django.contrib.auth.hashers.MD5PasswordHasher"]

DATA_ROOT = Path(tempfile.mkdtemp(prefix="photonest-test-"))
ORIGINALS_ROOT = DATA_ROOT / "originals"
DERIVED_ROOT = DATA_ROOT / "derived"
UPLOADS_ROOT = DATA_ROOT / "uploads"
