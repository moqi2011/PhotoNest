from django.conf import settings
from django.contrib import admin
from django.urls import URLPattern, URLResolver, include, path
from drf_spectacular.views import SpectacularAPIView, SpectacularSwaggerView

from apps.core.files import dev_derived_file

api_v1: list[URLPattern | URLResolver] = [
    path("", include("apps.core.urls")),
    path("", include("apps.accounts.urls")),
    path("", include("apps.uploads.urls")),
    path("", include("apps.library.urls")),
    path("", include("apps.albums.urls")),
    path("schema/", SpectacularAPIView.as_view(), name="schema"),
]

if settings.DEBUG:
    api_v1.append(path("docs/", SpectacularSwaggerView.as_view(url_name="schema"), name="docs"))

urlpatterns: list[URLPattern | URLResolver] = [
    path("admin/", admin.site.urls),
    path("api/v1/", include(api_v1)),
]

if settings.DEBUG:
    # 生产环境由 Nginx 校验签名并发送派生文件；开发环境没有 Nginx，由 Django 代替
    urlpatterns.append(path("m/d/<path:relpath>", dev_derived_file, name="dev-derived-file"))
