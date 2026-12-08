"""N100 上的生产配置。所有值来自 deploy/.env。"""

from django.core.exceptions import ImproperlyConfigured

from .base import *  # noqa: F403
from .base import (
    DERIVED_KEY,
    REST_FRAMEWORK,
    SECRET_KEY,
    SIGNED_URL_SECRET,
    SIMPLE_JWT,
    SPECTACULAR_SETTINGS,
    env,
)

DEBUG = False

if not SECRET_KEY:
    raise ImproperlyConfigured("生产环境必须设置 DJANGO_SECRET_KEY")
if not SIMPLE_JWT["SIGNING_KEY"]:
    raise ImproperlyConfigured("JWT 签名密钥为空")
if not SIGNED_URL_SECRET:
    raise ImproperlyConfigured("生产环境必须设置 SIGNED_URL_SECRET")
if not DERIVED_KEY:
    raise ImproperlyConfigured("生产环境必须设置 PHOTONEST_DERIVED_KEY")

# Nginx 终结 HTTPS 后转发给 Django
SECURE_PROXY_SSL_HEADER = ("HTTP_X_FORWARDED_PROTO", "https")
USE_X_FORWARDED_HOST = False

# HSTS 实际由 Nginx 统一下发（会去掉 Django 的这份）；这里保留设置，不经 Nginx 访问时也生效
SECURE_HSTS_SECONDS = 60 * 60 * 24 * 365
SECURE_HSTS_INCLUDE_SUBDOMAINS = False
SECURE_HSTS_PRELOAD = False

# 注意：开启后，Web 端只能通过 HTTPS 域名登录；内网 HTTP 地址只给 iOS（JWT）使用
SESSION_COOKIE_SECURE = True
CSRF_COOKIE_SECURE = True

# django-axes：Nginx 是唯一的一层反向代理，取 X-Forwarded-For 中的最后一个地址
AXES_IPWARE_PROXY_COUNT = 1
AXES_IPWARE_META_PRECEDENCE_ORDER = ["HTTP_X_FORWARDED_FOR", "REMOTE_ADDR"]

# DRF 限流按客户端 IP 计数，需要知道前面有一层 Nginx
REST_FRAMEWORK["NUM_PROXIES"] = 1

# OpenAPI 文档只给已登录用户（客户端类型在开发环境生成，生产环境不需要公开）
SPECTACULAR_SETTINGS["SERVE_PERMISSIONS"] = ["rest_framework.permissions.IsAuthenticated"]

# 邮件：目前没有发邮件的功能（M4 的告警可选邮件推送）。配置了 SMTP 才启用，
# 否则不定义默认发件器，避免误用开发用的控制台后端。
if env("PHOTONEST_SMTP_HOST", default=""):
    MAILERS = {
        "default": {
            "BACKEND": "django.core.mail.backends.smtp.EmailBackend",
            "OPTIONS": {
                "host": env("PHOTONEST_SMTP_HOST"),
                "port": env.int("PHOTONEST_SMTP_PORT", default=465),
                "username": env("PHOTONEST_SMTP_USER", default=""),
                "password": env("PHOTONEST_SMTP_PASSWORD", default=""),
                "use_ssl": True,
            },
        },
    }
    _MAIL_CHECKS: list[str] = []
else:
    MAILERS = {}
    _MAIL_CHECKS = ["mail.W001"]

SILENCED_SYSTEM_CHECKS = [
    *_MAIL_CHECKS,
    # HTTPS 跳转由 Nginx 负责；内网 HTTP 地址必须保留给 iOS 使用，Django 不能强制跳转
    "security.W008",
    # 只在 PhotoNest 这一个子域名上启用 HSTS，不影响同一域名下的其他服务，也不申请预加载
    "security.W005",
    "security.W021",
]
