"""让 drf-spectacular 在 OpenAPI 文档中把 DeviceJWTAuthentication 描述为 Bearer 认证。"""

from drf_spectacular.contrib.rest_framework_simplejwt import SimpleJWTScheme


class DeviceJWTScheme(SimpleJWTScheme):
    target_class = "apps.accounts.authentication.DeviceJWTAuthentication"
