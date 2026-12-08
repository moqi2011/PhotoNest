"""文件对外提供的方式（文档 03 第 5.3 节）。

- 派生文件（缩略图、预览图、Live 视频）：签名 URL，由 Nginx secure_link 校验后直接发送。
- 原文件：Django 每次鉴权后返回 X-Accel-Redirect，由 Nginx 发送。

签名格式与 deploy/nginx/templates/photonest-locations.inc.template 一致：

    /m/d/<派生文件相对路径>?e=<过期时间戳>&s=<签名>
    签名 = base64url（无填充）( MD5( "<过期时间戳><URI路径> <SIGNED_URL_SECRET>" ) )

过期时间按整点向上取整再加 SIGNED_URL_TTL，同一小时内生成的 URL 相同，浏览器可以缓存。
因此 URL 的实际有效期在 TTL 到 TTL + 1 小时之间。
"""

from __future__ import annotations

import base64
import hashlib
import hmac
import time
from collections.abc import Iterable
from urllib.parse import quote

from django.conf import settings
from django.core.exceptions import ImproperlyConfigured
from django.http import FileResponse, Http404, HttpRequest, HttpResponse, HttpResponseBase
from rest_framework.negotiation import BaseContentNegotiation
from rest_framework.parsers import BaseParser
from rest_framework.renderers import BaseRenderer
from rest_framework.request import Request

from . import storage

EXPIRY_GRANULARITY = 3600


def signed_expiry(now: float | None = None) -> int:
    now = time.time() if now is None else now
    hour_end = (int(now) // EXPIRY_GRANULARITY + 1) * EXPIRY_GRANULARITY
    return hour_end + int(settings.SIGNED_URL_TTL.total_seconds())


def url_signature(uri: str, expires: int) -> str:
    secret = settings.SIGNED_URL_SECRET
    if not secret:
        raise ImproperlyConfigured("未设置 SIGNED_URL_SECRET")
    digest = hashlib.md5(f"{expires}{uri} {secret}".encode(), usedforsecurity=False).digest()
    return base64.urlsafe_b64encode(digest).rstrip(b"=").decode()


def signed_derived_url(relpath: str, now: float | None = None) -> str:
    """派生文件的签名 URL。relpath 是 Derivative.path（相对 DERIVED_ROOT）。"""
    uri = settings.SIGNED_URL_PREFIX + relpath
    expires = signed_expiry(now)
    return f"{uri}?e={expires}&s={url_signature(uri, expires)}"


def _content_disposition(disposition: str, filename: str) -> str:
    """RFC 6266：ASCII 回退名 + UTF-8 的 filename*，中文文件名也能正确保存。"""
    fallback = filename.encode("ascii", "replace").decode().replace('"', "_").replace("?", "_")
    return f"{disposition}; filename=\"{fallback}\"; filename*=UTF-8''{quote(filename)}"


def accel_original(
    sha256: str, ext: str, filename: str, content_type: str, inline: bool = False
) -> HttpResponse:
    """让 Nginx 发送原文件。NAS 未挂载时返回 503，而不是让 Nginx 回 404。"""
    storage.require_originals_volume()
    response = HttpResponse(content_type=content_type or "application/octet-stream")
    response["X-Accel-Redirect"] = settings.ORIGINALS_ACCEL_PREFIX + storage.blob_relpath(
        sha256, ext
    )
    response["Content-Disposition"] = _content_disposition(
        "inline" if inline else "attachment", filename
    )
    # 原文件每次鉴权，不允许中间缓存
    response["Cache-Control"] = "private, no-store"
    return response


class FileContentNegotiation(BaseContentNegotiation):
    """文件下载接口不按 Accept 头挑选渲染器。

    <img>、<video> 发出的 Accept 不一定含 application/json，DRF 默认会直接返回 406；
    出错时仍用 JSON 返回统一错误格式。
    """

    def select_parser(self, request: Request, parsers: Iterable[BaseParser]) -> BaseParser | None:
        return next(iter(parsers), None)

    def select_renderer(
        self, request: Request, renderers: Iterable[BaseRenderer], format_suffix: str | None = None
    ) -> tuple[BaseRenderer, str]:
        renderer = next(iter(renderers))
        return renderer, renderer.media_type


class SignatureStatus:
    VALID = "valid"
    INVALID = "invalid"  # Nginx 返回 403
    EXPIRED = "expired"  # Nginx 返回 410


def check_signature(uri: str, expires: str, signature: str, now: float | None = None) -> str:
    """按 Nginx secure_link 的规则校验签名 URL。只用于开发环境的 dev_derived_file。"""
    if not expires.isdigit():
        return SignatureStatus.INVALID
    expected = url_signature(uri, int(expires))
    if not hmac.compare_digest(expected, signature):
        return SignatureStatus.INVALID
    if int(expires) < (time.time() if now is None else now):
        return SignatureStatus.EXPIRED
    return SignatureStatus.VALID


def dev_derived_file(request: HttpRequest, relpath: str) -> HttpResponseBase:
    """开发环境代替 Nginx 提供派生文件（photonest/urls.py 只在 DEBUG 时注册）。"""
    uri = settings.SIGNED_URL_PREFIX + relpath
    status = check_signature(uri, request.GET.get("e", ""), request.GET.get("s", ""))
    if status == SignatureStatus.INVALID:
        return HttpResponse(status=403)
    if status == SignatureStatus.EXPIRED:
        return HttpResponse(status=410)
    root = settings.DERIVED_ROOT.resolve()
    path = (root / relpath).resolve()
    if not path.is_relative_to(root) or not path.is_file():
        raise Http404
    return FileResponse(path.open("rb"))
