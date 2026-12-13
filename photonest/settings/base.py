"""PhotoNest 公共配置。

环境差异放在 dev.py / prod.py / test.py 中，敏感配置一律从环境变量读取（见 .env.example）。
"""

from datetime import timedelta
from pathlib import Path
from typing import Any

import environ
from celery.schedules import crontab
from django.utils.csp import CSP

BASE_DIR = Path(__file__).resolve().parent.parent.parent

env = environ.Env()
if (BASE_DIR / ".env").exists():
    environ.Env.read_env(BASE_DIR / ".env")

# ---------------------------------------------------------------------------
# 基础
# ---------------------------------------------------------------------------

SECRET_KEY = env("DJANGO_SECRET_KEY", default="")
DEBUG = env.bool("DJANGO_DEBUG", default=False)
ALLOWED_HOSTS: list[str] = env.list("DJANGO_ALLOWED_HOSTS", default=[])
CSRF_TRUSTED_ORIGINS: list[str] = env.list("DJANGO_CSRF_TRUSTED_ORIGINS", default=[])

# 服务器 ID：iOS 用它确认内网地址与外网地址指向的是同一台服务器
SERVER_ID = env("PHOTONEST_SERVER_ID", default="dev")

INSTALLED_APPS = [
    "django.contrib.admin",
    "django.contrib.auth",
    "django.contrib.contenttypes",
    "django.contrib.sessions",
    "django.contrib.messages",
    "django.contrib.staticfiles",
    "django.contrib.postgres",
    # 第三方
    "rest_framework",
    "drf_spectacular",
    "axes",
    # PhotoNest
    "apps.core",
    "apps.accounts",
    "apps.library",
    "apps.uploads",
    "apps.albums",
    "apps.sharing",
    "apps.processing",
    "apps.places",
    "apps.ai",
]

MIDDLEWARE = [
    "django.middleware.security.SecurityMiddleware",
    "django.middleware.csp.ContentSecurityPolicyMiddleware",
    "django.contrib.sessions.middleware.SessionMiddleware",
    "django.middleware.common.CommonMiddleware",
    "django.middleware.csrf.CsrfViewMiddleware",
    "django.contrib.auth.middleware.AuthenticationMiddleware",
    "django.contrib.messages.middleware.MessageMiddleware",
    "django.middleware.clickjacking.XFrameOptionsMiddleware",
    # django-axes 要求放在最后
    "axes.middleware.AxesMiddleware",
]

ROOT_URLCONF = "photonest.urls"

TEMPLATES = [
    {
        "BACKEND": "django.template.backends.django.DjangoTemplates",
        "DIRS": [BASE_DIR / "templates"],
        "APP_DIRS": True,
        "OPTIONS": {
            "context_processors": [
                "django.template.context_processors.request",
                "django.contrib.auth.context_processors.auth",
                "django.contrib.messages.context_processors.messages",
            ],
        },
    },
]

WSGI_APPLICATION = "photonest.wsgi.application"
ASGI_APPLICATION = "photonest.asgi.application"

# ---------------------------------------------------------------------------
# 数据库与缓存
# ---------------------------------------------------------------------------

DATABASES = {
    "default": env.db(
        "DATABASE_URL",
        default="postgres://photonest:photonest@localhost:5432/photonest",
    ),
}
if env.bool("DJANGO_DB_POOL", default=False):
    # ASGI（api 容器）：持久连接按线程保存、请求结束时关不掉，几天后会占满 PostgreSQL 的连接数，
    # 改用 psycopg 的连接池（Django 要求此时 CONN_MAX_AGE 为 0）。每个进程最多 8 个连接
    DATABASES["default"]["CONN_MAX_AGE"] = 0
    DATABASES["default"].setdefault("OPTIONS", {})["pool"] = {
        "min_size": 1,
        "max_size": 8,
        "timeout": 10,
    }
else:
    # Celery worker 等同步进程：保持连接 60 秒
    DATABASES["default"]["CONN_MAX_AGE"] = 60
    DATABASES["default"]["CONN_HEALTH_CHECKS"] = True

DEFAULT_AUTO_FIELD = "django.db.models.BigAutoField"

REDIS_URL = env("REDIS_URL", default="redis://localhost:6379/0")

CACHES = {
    "default": {
        "BACKEND": "django.core.cache.backends.redis.RedisCache",
        "LOCATION": REDIS_URL,
    },
}

# ---------------------------------------------------------------------------
# 认证
# ---------------------------------------------------------------------------

AUTH_USER_MODEL = "accounts.User"

AUTHENTICATION_BACKENDS = [
    # django-axes 必须排在第一位
    "axes.backends.AxesStandaloneBackend",
    "django.contrib.auth.backends.ModelBackend",
]

PASSWORD_HASHERS = [
    "django.contrib.auth.hashers.Argon2PasswordHasher",
    "django.contrib.auth.hashers.PBKDF2PasswordHasher",
]

AUTH_PASSWORD_VALIDATORS = [
    {"NAME": "django.contrib.auth.password_validation.UserAttributeSimilarityValidator"},
    {
        "NAME": "django.contrib.auth.password_validation.MinimumLengthValidator",
        "OPTIONS": {"min_length": 10},
    },
    {"NAME": "django.contrib.auth.password_validation.CommonPasswordValidator"},
    {"NAME": "django.contrib.auth.password_validation.NumericPasswordValidator"},
]

# 登录防爆破：同一账号或同一 IP 连续失败 5 次，锁定 15 分钟（文档 05 第 2.2 节）
AXES_FAILURE_LIMIT = 5
AXES_COOLOFF_TIME = timedelta(minutes=15)
AXES_LOCKOUT_PARAMETERS = ["ip_address", "username"]
AXES_RESET_ON_SUCCESS = True

SESSION_COOKIE_HTTPONLY = True
SESSION_COOKIE_SAMESITE = "Lax"
SESSION_COOKIE_AGE = 60 * 60 * 24 * 30
CSRF_COOKIE_SAMESITE = "Lax"

# ---------------------------------------------------------------------------
# REST API
# ---------------------------------------------------------------------------

REST_FRAMEWORK: dict[str, Any] = {
    # JWT 必须排第一：DRF 按第一个认证类决定未认证时返回 401 还是 403。
    # Session 认证没有 WWW-Authenticate 头，排第一会让 Token 失效时返回 403，
    # iOS 就无法据此判断需要刷新 Token。没带 Authorization 头时 JWT 认证直接跳过。
    "DEFAULT_AUTHENTICATION_CLASSES": [
        "apps.accounts.authentication.DeviceJWTAuthentication",
        "rest_framework.authentication.SessionAuthentication",
    ],
    "DEFAULT_PERMISSION_CLASSES": ["rest_framework.permissions.IsAuthenticated"],
    "DEFAULT_RENDERER_CLASSES": ["rest_framework.renderers.JSONRenderer"],
    "DEFAULT_PARSER_CLASSES": ["rest_framework.parsers.JSONParser"],
    "DEFAULT_SCHEMA_CLASS": "drf_spectacular.openapi.AutoSchema",
    "EXCEPTION_HANDLER": "apps.core.exceptions.api_exception_handler",
    "DEFAULT_THROTTLE_RATES": {"login": "10/min"},
}

SIMPLE_JWT: dict[str, Any] = {
    "ACCESS_TOKEN_LIFETIME": timedelta(minutes=15),
    "REFRESH_TOKEN_LIFETIME": timedelta(days=30),
    "SIGNING_KEY": env("JWT_SIGNING_KEY", default="") or SECRET_KEY,
    "AUTH_HEADER_TYPES": ("Bearer",),
    "USER_ID_FIELD": "id",
    "USER_ID_CLAIM": "user_id",
    "UPDATE_LAST_LOGIN": False,
}

SPECTACULAR_SETTINGS: dict[str, Any] = {
    "TITLE": "PhotoNest API",
    # 接口版本。v0.1 冻结后，修改接口要同时更新 docs/api/openapi.yaml（tests/test_openapi.py）
    "VERSION": "0.1.0",
    "SERVE_INCLUDE_SCHEMA": False,
    "COMPONENT_SPLIT_REQUEST": True,
    "SCHEMA_PATH_PREFIX": r"/api/v1",
    # 客户端代码生成器按枚举名生成类型，默认名（TypeEnum 等）太笼统
    "ENUM_NAME_OVERRIDES": {
        "AssetTypeEnum": "apps.library.models.AssetType",
        "SubtypeEnum": "apps.library.models.Subtype",
        "FileRoleEnum": "apps.library.models.FileRole",
        "AlbumSortOrderEnum": "apps.albums.models.AlbumSortOrder",
        "BatchActionEnum": "apps.library.serializers.BATCH_ACTIONS",
    },
}

# ---------------------------------------------------------------------------
# Celery（文档 02：default / media 两个队列）
# ---------------------------------------------------------------------------

CELERY_BROKER_URL = REDIS_URL
CELERY_TASK_DEFAULT_QUEUE = "default"
CELERY_TASK_ROUTES = {"apps.processing.tasks.*": {"queue": "media"}}
CELERY_TASK_TIME_LIMIT = 30 * 60
CELERY_TASK_ACKS_LATE = True
CELERY_TASK_REJECT_ON_WORKER_LOST = True
CELERY_WORKER_PREFETCH_MULTIPLIER = 1
CELERY_TASK_IGNORE_RESULT = True
CELERY_TIMEZONE = "Asia/Shanghai"
CELERY_BEAT_SCHEDULE: dict[str, dict[str, object]] = {
    "cleanup-upload-sessions": {
        "task": "apps.uploads.tasks.cleanup_upload_sessions",
        "schedule": 60 * 60,
    },
    "recalculate-storage": {
        "task": "apps.library.tasks.recalculate_storage",
        "schedule": crontab(hour=4, minute=0),
    },
}

# ---------------------------------------------------------------------------
# 存储（文档 04 第 1 节）
# ---------------------------------------------------------------------------

DATA_ROOT = Path(env("PHOTONEST_DATA_ROOT", default=str(BASE_DIR / "var" / "data")))
ORIGINALS_ROOT = DATA_ROOT / "originals"  # NAS，NFS 挂载
DERIVED_ROOT = DATA_ROOT / "derived"  # N100 本地 SSD
UPLOADS_ROOT = DATA_ROOT / "uploads"  # N100 本地 SSD
# originals/.photonest-volume 中应写有的卷 ID；为空时只检查标记文件是否存在
ORIGINALS_VOLUME_ID = env("PHOTONEST_ORIGINALS_VOLUME_ID", default="")
# 派生文件目录名 = HMAC-SHA256(此密钥, 原文件 SHA-256)，URL 中不出现原文件的哈希。
# 更换后全部派生文件需要重建，因此与可随时轮换的 SIGNED_URL_SECRET 分开
DERIVED_KEY = env("PHOTONEST_DERIVED_KEY", default="")

# ---------------------------------------------------------------------------
# 文件访问（文档 03 第 5.3 节）
# ---------------------------------------------------------------------------

# 派生文件签名 URL，由 Nginx secure_link 校验（deploy/nginx/templates）
SIGNED_URL_SECRET = env("SIGNED_URL_SECRET", default="")
SIGNED_URL_TTL = timedelta(hours=6)
SIGNED_URL_PREFIX = "/m/d/"
# 原文件经 X-Accel-Redirect 由 Nginx 发送，这个位置只接受内部跳转
ORIGINALS_ACCEL_PREFIX = "/_protected/originals/"

# ---------------------------------------------------------------------------
# 浏览（文档 04 第 3 节）
# ---------------------------------------------------------------------------

ASSET_PAGE_SIZE = 100
ASSET_MAX_PAGE_SIZE = 500
BATCH_MAX_ITEMS = 1000

# ---------------------------------------------------------------------------
# 上传（文档 03 第 2.5 节）
# ---------------------------------------------------------------------------

UPLOAD_CHUNK_SIZE = 8 * 1024 * 1024
UPLOAD_SESSION_TTL = timedelta(hours=48)
UPLOAD_MAX_FILE_SIZE = 50 * 1024**3
UPLOAD_CHECK_MAX_ITEMS = 1000

# ---------------------------------------------------------------------------
# 媒体处理（文档 03 第 4 节）
# ---------------------------------------------------------------------------

FFMPEG_BIN = env("PHOTONEST_FFMPEG", default="ffmpeg")
FFPROBE_BIN = env("PHOTONEST_FFPROBE", default="ffprobe")
# qsv：N100 核显（生产）；software：libx264（测试环境、没有核显的机器）。
# 不做自动回退：核显不可用时转码任务失败并在管理后台提示（文档 03 第 4.2 节）
TRANSCODE_ENCODER = env("PHOTONEST_TRANSCODE_ENCODER", default="qsv")
THUMB_LONG_EDGE = 360
THUMB_QUALITY = 75
PREVIEW_LONG_EDGE = 2048
PREVIEW_QUALITY = 85
LIVE_VIDEO_LONG_EDGE = 1920

# ---------------------------------------------------------------------------
# 功能开关
# ---------------------------------------------------------------------------

AI_ENABLED = env.bool("PHOTONEST_AI_ENABLED", default=False)

# ---------------------------------------------------------------------------
# 安全响应头（前端页面的 CSP 由 Nginx 设置，这里只覆盖 Django 自己输出的页面，如 Admin）
# ---------------------------------------------------------------------------

SECURE_CONTENT_TYPE_NOSNIFF = True
SECURE_REFERRER_POLICY = "same-origin"
X_FRAME_OPTIONS = "DENY"
SECURE_CSP: dict[str, list[str]] = {
    "default-src": [CSP.SELF],
    "img-src": [CSP.SELF, "data:"],
    "style-src": [CSP.SELF],
    "script-src": [CSP.SELF],
    "frame-ancestors": [CSP.NONE],
}

# ---------------------------------------------------------------------------
# 国际化与静态文件
# ---------------------------------------------------------------------------

LANGUAGE_CODE = "zh-hans"
TIME_ZONE = "Asia/Shanghai"
USE_I18N = True
USE_TZ = True

STATIC_URL = "static/"
STATIC_ROOT = Path(env("DJANGO_STATIC_ROOT", default=str(BASE_DIR / "var" / "static")))

MAILERS: dict[str, dict[str, Any]] = {
    "default": {
        "BACKEND": "django.core.mail.backends.console.EmailBackend",
    },
}

LOGGING = {
    "version": 1,
    "disable_existing_loggers": False,
    "handlers": {"console": {"class": "logging.StreamHandler"}},
    "root": {"handlers": ["console"], "level": env("DJANGO_LOG_LEVEL", default="INFO")},
    # libvips 在 INFO 级别会记录每一步操作
    "loggers": {"pyvips": {"level": "WARNING"}},
}
