"""照片库的浏览与修改（文档 04 第 3.2 节"照片库"）。"""

from __future__ import annotations

import base64
import io
import mimetypes
import secrets
import tempfile
import zipfile
from collections import defaultdict
from collections.abc import AsyncIterator, Buffer, Iterable, Iterator, Sequence
from dataclasses import dataclass
from datetime import datetime, timedelta
from pathlib import Path, PurePosixPath
from typing import IO, TYPE_CHECKING, Any, cast
from uuid import UUID

from asgiref.sync import sync_to_async
from django.core.cache import cache
from django.db import transaction
from django.db.models import QuerySet, Sum
from django.db.models.functions import Coalesce
from django.utils import timezone
from rest_framework import status

from apps.core import storage
from apps.core.exceptions import APIError
from apps.core.files import signed_derived_url

from .models import (
    Asset,
    AssetFile,
    AssetType,
    Derivative,
    DerivativeKind,
    EditableField,
    FileRole,
)

if TYPE_CHECKING:
    from apps.accounts.models import User


class AssetsNotFound(APIError):
    """批量操作中有不存在或无权访问的照片。与单个资源一样返回 404，不区分是哪种情况。"""

    status_code = status.HTTP_404_NOT_FOUND
    default_code = "not_found"
    default_detail = "部分照片不存在"


# ---------------------------------------------------------------------------
# 签名 URL
# ---------------------------------------------------------------------------

# 展示用文件：有编辑版本时用编辑版本（文档 04 第 2.2 节）
DISPLAY_ROLES = (FileRole.EDITED, FileRole.ORIGINAL)
LIVE_ROLES = (FileRole.EDITED_LIVE_VIDEO, FileRole.LIVE_VIDEO)
URL_KINDS = {
    "thumb": (DISPLAY_ROLES, DerivativeKind.THUMB),
    "preview": (DISPLAY_ROLES, DerivativeKind.PREVIEW),
    "live": (LIVE_ROLES, DerivativeKind.LIVE_MP4),
}


def media_urls(assets: Sequence[Asset]) -> dict[UUID, dict[str, str | None]]:
    """一批照片的派生文件签名 URL，固定两次查询。还没生成的派生文件为 None。"""
    if not assets:
        return {}
    files: dict[UUID, dict[str, str]] = defaultdict(dict)
    for asset_id, role, blob_id in AssetFile.objects.filter(
        asset__in=[a.id for a in assets]
    ).values_list("asset_id", "role", "blob_id"):
        files[asset_id][role] = blob_id

    blob_ids = {blob for roles in files.values() for blob in roles.values()}
    paths: dict[tuple[str, str], str] = {
        (blob_id, kind): path
        for blob_id, kind, path in Derivative.objects.filter(
            blob_id__in=blob_ids, kind__in=[kind for _, kind in URL_KINDS.values()]
        ).values_list("blob_id", "kind", "path")
    }

    result: dict[UUID, dict[str, str | None]] = {}
    for asset in assets:
        roles = files.get(asset.id, {})
        urls: dict[str, str | None] = {}
        for name, (preferred, kind) in URL_KINDS.items():
            if name == "live" and asset.type != AssetType.LIVE_PHOTO:
                continue
            blob = next((roles[r] for r in preferred if r in roles), None)
            path = paths.get((blob, kind)) if blob else None
            urls[name] = signed_derived_url(path) if path else None
        result[asset.id] = urls
    return result


def thumbhash_b64(asset: Asset) -> str | None:
    return base64.b64encode(bytes(asset.thumbhash)).decode() if asset.thumbhash else None


# ---------------------------------------------------------------------------
# 筛选
# ---------------------------------------------------------------------------


def apply_filters(queryset: QuerySet[Asset], filters: dict[str, Any]) -> QuerySet[Asset]:
    if asset_type := filters.get("type"):
        queryset = queryset.filter(type=asset_type)
    if (favorite := filters.get("favorite")) is not None:
        queryset = queryset.filter(is_favorite=favorite)
    # 按拍摄地当地日期筛选，与时间线分组、buckets 一致
    if date_from := filters.get("from"):
        queryset = queryset.filter(local_date__gte=date_from)
    if date_to := filters.get("to"):
        queryset = queryset.filter(local_date__lte=date_to)
    if camera := filters.get("camera"):
        queryset = queryset.filter(camera_model=camera)
    if subtype := filters.get("subtype"):
        queryset = queryset.filter(subtypes__contains=[subtype])
    return queryset


# ---------------------------------------------------------------------------
# 修改
# ---------------------------------------------------------------------------


def update_asset(asset: Asset, data: dict[str, Any]) -> Asset:
    """PATCH /assets/{id}。手动修正的拍摄时间、位置记入 edited_fields，重跑元数据时不覆盖。"""
    fields = {"updated_at"}
    edited = set(asset.edited_fields)
    if "is_favorite" in data:
        asset.is_favorite = data["is_favorite"]
        fields.add("is_favorite")
    if "description" in data:
        asset.description = data["description"]
        fields.add("description")
    if "taken_at" in data:
        taken: datetime = data["taken_at"]
        offset = taken.utcoffset()
        if offset is None:
            raise ValueError("taken_at 必须带时区")
        asset.taken_at = taken
        asset.taken_tz_offset = int(offset.total_seconds() // 60)
        asset.local_date = taken.date()
        fields |= {"taken_at", "taken_tz_offset", "local_date"}
        edited.add(EditableField.TAKEN_AT)
    if "location" in data:
        location = data["location"]
        asset.latitude = location["lat"] if location else None
        asset.longitude = location["lon"] if location else None
        fields |= {"latitude", "longitude"}
        edited.add(EditableField.LOCATION)
    if edited != set(asset.edited_fields):
        asset.edited_fields = [f for f in EditableField.values if f in edited]
        fields.add("edited_fields")
    asset.save(update_fields=sorted(fields))
    return asset


def owned_assets(user: User, asset_ids: Iterable[UUID]) -> QuerySet[Asset]:
    """批量操作的目标：必须全部是自己的、不在回收站中的照片，否则 404 并列出找不到的 ID。"""
    wanted = set(asset_ids)
    queryset = Asset.objects.owned_by(user).filter(id__in=wanted)
    found = set(queryset.values_list("id", flat=True))
    if missing := wanted - found:
        raise AssetsNotFound(details={"asset_ids": sorted(str(i) for i in missing)})
    return queryset


def restore_assets(user: User, asset_ids: Iterable[UUID]) -> int:
    """从回收站恢复。必须全部是自己回收站里的照片，否则整批不执行、404。"""
    wanted = set(asset_ids)
    with transaction.atomic():
        queryset = Asset.objects.filter(owner=user, id__in=wanted, deleted_at__isnull=False)
        found = set(queryset.values_list("id", flat=True))
        if missing := wanted - found:
            raise AssetsNotFound(details={"asset_ids": sorted(str(i) for i in missing)})
        return queryset.update(deleted_at=None, updated_at=timezone.now())


def batch_update(user: User, action: str, asset_ids: list[UUID]) -> int:
    if action == "restore":
        return restore_assets(user, asset_ids)
    with transaction.atomic():
        queryset = owned_assets(user, asset_ids)
        now = timezone.now()
        if action == "favorite":
            return queryset.update(is_favorite=True, updated_at=now)
        if action == "unfavorite":
            return queryset.update(is_favorite=False, updated_at=now)
        if action == "delete":
            # 移入回收站。照片随之从所有相册中消失，恢复后重新出现（文档 03 第 6.2 节）
            return queryset.update(deleted_at=now, updated_at=now)
    raise ValueError(f"未知操作：{action}")


# ---------------------------------------------------------------------------
# 下载
# ---------------------------------------------------------------------------


def content_type(file: AssetFile) -> str:
    if file.blob.mime_type:
        return file.blob.mime_type
    guessed, _ = mimetypes.guess_type(file.filename or f"x.{file.blob.ext}")
    return guessed or "application/octet-stream"


def download_name(file: AssetFile) -> str:
    """下载文件名：上传时的原文件名；没有时用 照片 ID + 扩展名。"""
    name = PurePosixPath(file.filename).name if file.filename else ""
    if name:
        return name
    return f"{file.asset_id}.{file.blob.ext}" if file.blob.ext else str(file.asset_id)


def live_photo_zip(files: Sequence[AssetFile]) -> IO[bytes]:
    """把 Live Photo 的图片和视频打包。照片和视频本身已压缩，用 STORED 不再压缩。

    文件不大（通常几 MB），先写到临时文件再发送；超过 32MB 时落盘。
    """
    storage.require_originals_volume()
    out = tempfile.SpooledTemporaryFile(max_size=32 * 1024 * 1024)  # noqa: SIM115
    used: set[str] = set()
    with zipfile.ZipFile(out, "w", compression=zipfile.ZIP_STORED) as archive:
        for file in files:
            name = download_name(file)
            if name in used:
                name = f"{file.role}-{name}"
            used.add(name)
            archive.write(storage.blob_path(file.blob_id, file.blob.ext), arcname=name)
    out.seek(0)
    return out


# ---------------------------------------------------------------------------
# 批量下载：先登记要下载的照片、得到一次性的下载地址，再由浏览器边生成边下载 zip
# ---------------------------------------------------------------------------

DOWNLOAD_TTL = 10 * 60
_DOWNLOAD_CACHE_KEY = "download:{}"
#: 每次从原文件读取的大小，也是 zip 流的大致分块大小
_ZIP_CHUNK = 1024 * 1024
#: zip 格式能表示的最早时间
_ZIP_EPOCH = datetime(1980, 1, 1)


@dataclass(frozen=True)
class ZipEntry:
    name: str
    path: Path
    #: 拍摄地当地时间，作为 zip 中文件的修改时间
    modified: datetime


def create_download(user: User, asset_ids: list[UUID]) -> str:
    """检查照片都是自己的（否则 404），登记后返回下载令牌，10 分钟内有效。"""
    owned_assets(user, asset_ids)
    token = secrets.token_urlsafe(24)
    cache.set(
        _DOWNLOAD_CACHE_KEY.format(token),
        {"user": str(user.id), "asset_ids": [str(i) for i in dict.fromkeys(asset_ids)]},
        DOWNLOAD_TTL,
    )
    return token


def download_entries(user: User, token: str) -> list[ZipEntry] | None:
    """令牌对应的文件。令牌无效、过期或不是这个用户的返回 None。

    登记之后被删除的照片跳过。Live Photo 包含图片与视频；只打包原文件（不含编辑后版本）。
    同名文件加序号区分：IMG_0001.HEIC、IMG_0001 (2).HEIC。
    """
    data = cache.get(_DOWNLOAD_CACHE_KEY.format(token))
    if not data or data.get("user") != str(user.id):
        return None
    order = {asset_id: i for i, asset_id in enumerate(data["asset_ids"])}
    files = (
        AssetFile.objects.filter(
            asset__in=Asset.objects.owned_by(user).filter(id__in=order),
            role__in=[FileRole.ORIGINAL, FileRole.LIVE_VIDEO],
        )
        .select_related("blob", "asset")
        .order_by("role")
    )
    entries: list[ZipEntry] = []
    used: set[str] = set()
    for file in sorted(files, key=lambda f: (order[str(f.asset_id)], f.role != FileRole.ORIGINAL)):
        name = _unique_name(download_name(file), used)
        asset = file.asset
        local = asset.taken_at + timedelta(minutes=asset.taken_tz_offset or 0)
        modified = max(local.replace(tzinfo=None), _ZIP_EPOCH)
        entries.append(ZipEntry(name, storage.blob_path(file.blob_id, file.blob.ext), modified))
    return entries


def _unique_name(name: str, used: set[str]) -> str:
    stem, dot, ext = name.rpartition(".")
    if not dot:
        stem, ext = name, ""
    candidate, n = name, 1
    while candidate.lower() in used:
        n += 1
        candidate = f"{stem} ({n}).{ext}" if dot else f"{stem} ({n})"
    used.add(candidate.lower())
    return candidate


class _ZipSink(io.RawIOBase):
    """zipfile 写入的目标：收集写出的字节，由生成器取走。

    不支持 seek，zipfile 会改用数据描述符记录大小和校验和，不需要回头改写文件头。
    """

    def __init__(self) -> None:
        super().__init__()
        self._chunks: list[bytes] = []

    def writable(self) -> bool:
        return True

    def write(self, data: Buffer) -> int:
        chunk = bytes(data)
        self._chunks.append(chunk)
        return len(chunk)

    def take(self) -> bytes:
        data = b"".join(self._chunks)
        self._chunks.clear()
        return data


def stream_zip(entries: Sequence[ZipEntry]) -> Iterator[bytes]:
    """边读原文件边生成 zip（不压缩：照片、视频本身已压缩），内存占用约为一个分块。"""
    storage.require_originals_volume()
    sink = _ZipSink()
    with zipfile.ZipFile(sink, "w", compression=zipfile.ZIP_STORED, allowZip64=True) as archive:
        for entry in entries:
            info = zipfile.ZipInfo(entry.name, entry.modified.timetuple()[:6])
            info.compress_type = zipfile.ZIP_STORED
            info.file_size = entry.path.stat().st_size
            with entry.path.open("rb") as source, archive.open(info, "w") as target:
                while chunk := source.read(_ZIP_CHUNK):
                    target.write(chunk)
                    yield sink.take()
            yield sink.take()
    yield sink.take()


async def aiter_in_thread(iterator: Iterator[bytes]) -> AsyncIterator[bytes]:
    """在线程中逐块读取同步迭代器。

    ASGI 下 StreamingHttpResponse 遇到同步迭代器会先把它整个读进内存（list），
    几个 GB 的 zip 会耗尽内存，所以交给它异步迭代器。
    """
    done = object()
    step = sync_to_async(lambda: next(iterator, done), thread_sensitive=False)
    while (chunk := await step()) is not done:
        if chunk:
            yield cast(bytes, chunk)


# ---------------------------------------------------------------------------
# 存储用量（文档 04：按 AssetFile 大小累加，跨用户共享的 Blob 每人都计入；回收站中的仍计入）
# ---------------------------------------------------------------------------


def recalculate_storage_used() -> dict[str, tuple[int, int]]:
    """按实际数据重算每个用户的 storage_used，返回有变化的用户：用户名 → (原值, 新值)。

    上传完成时已即时累加；这里纠正删除、彻底删除（M2）等没有扣减或中途失败造成的偏差。
    """
    from apps.accounts.models import User

    changed: dict[str, tuple[int, int]] = {}
    users = User.objects.annotate(actual=Coalesce(Sum("assets__files__blob__size"), 0))
    for user in users.only("id", "username", "storage_used"):
        actual = int(user.actual)
        if user.storage_used != actual:
            changed[user.username] = (user.storage_used, actual)
            User.objects.filter(pk=user.pk).update(storage_used=actual)
    return changed
