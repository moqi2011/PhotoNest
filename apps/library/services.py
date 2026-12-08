"""照片库的浏览与修改（文档 04 第 3.2 节"照片库"）。"""

from __future__ import annotations

import base64
import mimetypes
import tempfile
import zipfile
from collections import defaultdict
from collections.abc import Iterable, Sequence
from datetime import datetime
from pathlib import PurePosixPath
from typing import IO, TYPE_CHECKING, Any
from uuid import UUID

from django.db import transaction
from django.db.models import QuerySet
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


def batch_update(user: User, action: str, asset_ids: list[UUID]) -> int:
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
