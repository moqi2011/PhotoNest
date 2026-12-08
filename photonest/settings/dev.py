"""本地开发配置。PostgreSQL 与 Redis 用 deploy/docker-compose.dev.yml 启动。"""

from .base import *  # noqa: F403
from .base import REST_FRAMEWORK, SECURE_CSP, SIMPLE_JWT, env

DEBUG = env.bool("DJANGO_DEBUG", default=True)
SECRET_KEY = env("DJANGO_SECRET_KEY", default="django-insecure-dev-only-not-for-production")
ALLOWED_HOSTS = env.list("DJANGO_ALLOWED_HOSTS", default=["localhost", "127.0.0.1", "[::1]"])

# base 中 SECRET_KEY 为空时 JWT 签名密钥也为空，这里跟随开发用的 SECRET_KEY
SIMPLE_JWT["SIGNING_KEY"] = env("JWT_SIGNING_KEY", default="") or SECRET_KEY
SIGNED_URL_SECRET = env("SIGNED_URL_SECRET", default="dev-signed-url-secret")
DERIVED_KEY = env("PHOTONEST_DERIVED_KEY", default="dev-derived-key")

REST_FRAMEWORK["DEFAULT_RENDERER_CLASSES"] = [
    "rest_framework.renderers.JSONRenderer",
    "rest_framework.renderers.BrowsableAPIRenderer",
]

# Swagger UI 从 CDN 加载脚本，开发环境不启用 CSP
SECURE_CSP.clear()
