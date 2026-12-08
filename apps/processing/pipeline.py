"""照片的处理步骤（文档 03 第 4 节）：元数据 → 缩略图/预览图/ThumbHash → Live 视频转码。

每一步独立记录状态到 Asset.processing（done / failed / skipped），某一步失败不影响其他步骤，
可以单独重跑。派生文件按 Blob 生成：不同用户的相同文件只生成一次（文档 04 第 2.2 节）。
"""

from __future__ import annotations

import logging
from collections.abc import Callable
from datetime import UTC, datetime, timedelta
from pathlib import Path
from typing import Any

from django.conf import settings
from django.utils import timezone

from apps.core import storage
from apps.library.models import (
    Asset,
    AssetFile,
    AssetType,
    Blob,
    Derivative,
    DerivativeKind,
    EditableField,
    FileRole,
    Subtype,
    normalize_subtypes,
)
from apps.library.signals import asset_ready

from . import media

logger = logging.getLogger(__name__)

DONE = "done"
FAILED = "failed"
SKIPPED = "skipped"

STEP_METADATA = "metadata"
STEP_THUMBS = "thumbs"
STEP_LIVE_VIDEO = "live_video"


# ---------------------------------------------------------------------------
# 工具
# ---------------------------------------------------------------------------


def _file(asset: Asset, *roles: str) -> AssetFile | None:
    """按优先顺序取第一个存在的文件，例如 (edited, original) 取展示用的文件。"""
    files = {f.role: f for f in asset.files.select_related("blob")}
    return next((files[r] for r in roles if r in files), None)


def _blob_file(blob: Blob) -> Path:
    return storage.blob_path(blob.sha256, blob.ext)


def _json_safe(value: Any) -> Any:
    """PostgreSQL 的 jsonb 不接受含 \\u0000 的字符串，部分相机的 EXIF 文本里有 NUL。"""
    if isinstance(value, str):
        return value.replace("\x00", "")
    if isinstance(value, dict):
        return {_json_safe(k): _json_safe(v) for k, v in value.items()}
    if isinstance(value, list):
        return [_json_safe(v) for v in value]
    return value


def _existing_derivative(blob: Blob, kind: str) -> Derivative | None:
    derivative = Derivative.objects.filter(blob=blob, kind=kind).first()
    if derivative and (settings.DERIVED_ROOT / derivative.path).exists():
        return derivative
    return None


def _save_derivative(blob: Blob, kind: str, rendered: media.Rendered) -> Derivative:
    derivative, _ = Derivative.objects.update_or_create(
        blob=blob,
        kind=kind,
        defaults={
            "path": str(rendered.path.relative_to(settings.DERIVED_ROOT)),
            "width": rendered.width,
            "height": rendered.height,
            "size": rendered.size,
        },
    )
    return derivative


# ---------------------------------------------------------------------------
# 元数据
# ---------------------------------------------------------------------------

MAX_TZ_OFFSET = timedelta(hours=14)
TZ_MATCH_TOLERANCE = timedelta(minutes=2)


def apply_capture_time(asset: Asset, captured: media.CaptureTime) -> None:
    """按文档 03 第 4.1 节确定拍摄时间：EXIF 优先，其次客户端上报的时间。

    上传时若客户端提供了带时区的时间，Asset.taken_tz_offset 不为空，taken_at 是准确的时刻。
    """
    client_known = asset.taken_tz_offset is not None
    wall, utc = captured.wall_clock, captured.utc

    wall_offset = wall.utcoffset() if wall is not None else None
    if wall is not None and wall_offset is not None:
        asset.taken_at = wall
        asset.taken_tz_offset = int(wall_offset.total_seconds() // 60)
        asset.local_date = wall.date()
        return

    if wall is not None:
        # 只有当地时间（照片没写 OffsetTimeOriginal）：当地日期就是拍摄地日期。
        # 若客户端提供了准确时刻，用两者之差推算时区（按 15 分钟取整）
        asset.local_date = wall.date()
        if client_known:
            client_utc = asset.taken_at.astimezone(UTC).replace(tzinfo=None)
            diff = wall - client_utc
            quarters = round(diff / timedelta(minutes=15))
            offset_td = timedelta(minutes=15 * quarters)
            if abs(offset_td) <= MAX_TZ_OFFSET and abs(diff - offset_td) <= TZ_MATCH_TOLERANCE:
                asset.taken_tz_offset = 15 * quarters
                return
        aware = timezone.make_aware(wall)
        offset = aware.utcoffset()
        asset.taken_at = aware
        asset.taken_tz_offset = int(offset.total_seconds() // 60) if offset else 0
        return

    if utc is not None:
        # 只有 UTC 时刻（视频的 QuickTime CreateDate）：时区沿用客户端上报的
        asset.taken_at = utc
        if asset.taken_tz_offset is not None:
            asset.local_date = (utc + timedelta(minutes=asset.taken_tz_offset)).date()
        else:
            asset.local_date = timezone.localdate(utc)


def step_metadata(asset: Asset) -> str:
    original = _file(asset, FileRole.ORIGINAL)
    if original is None:
        raise media.MediaToolError("缺少 original 文件")
    exif = media.read_exif(_blob_file(original.blob))

    asset.exif = _json_safe(exif)
    asset.camera_make = media.text_tag(exif, "Make", 100)
    asset.camera_model = media.text_tag(exif, "Model", 100)
    asset.lens_model = media.text_tag(exif, "LensModel", 255)
    # 用户手动修正过的拍摄时间、位置以用户的为准
    if EditableField.TAKEN_AT not in asset.edited_fields:
        apply_capture_time(asset, media.capture_time(exif))
    position = media.gps_position(exif)
    if position is not None and EditableField.LOCATION not in asset.edited_fields:
        asset.latitude, asset.longitude = position

    display = _file(asset, FileRole.EDITED, FileRole.ORIGINAL) or original
    video_info = None
    if asset.type == AssetType.VIDEO:
        info = media.probe_video(_blob_file(display.blob))
        asset.width, asset.height, asset.duration_ms = info.width, info.height, info.duration_ms
        # 慢动作看原片的帧率：编辑导出的版本可能已转成 30 fps
        video_info = info if display is original else media.probe_video(_blob_file(original.blob))
    else:
        asset.width, asset.height = media.image_size(_blob_file(display.blob))

    if not asset.burst_id:
        asset.burst_id = media.burst_uuid(exif) or ""
    # 只增不减：客户端上报的子类型（上传时已写入）保留，加上从文件判断出的
    implied = [Subtype.LIVE] if asset.type == AssetType.LIVE_PHOTO else []
    if asset.burst_id:
        implied.append(Subtype.BURST)
    asset.subtypes = normalize_subtypes(
        asset.subtypes, media.detect_subtypes(exif, video_info), implied
    )

    if asset.type == AssetType.LIVE_PHOTO:
        live = _file(asset, FileRole.EDITED_LIVE_VIDEO, FileRole.LIVE_VIDEO)
        if live is not None:
            live_path = _blob_file(live.blob)
            asset.duration_ms = media.probe_video(live_path).duration_ms
            # 两个文件的 Content Identifier 不一致时只记录警告，照片照常保存（文档 03 第 3.2 节）
            image_id = media.content_identifier(exif)
            video_id = media.content_identifier(media.read_exif(live_path))
            if image_id and video_id and image_id != video_id:
                logger.warning(
                    "Live Photo %s 的 Content Identifier 不一致：图片 %s，视频 %s",
                    asset.id,
                    image_id,
                    video_id,
                )

    asset.save(
        update_fields=[
            "exif",
            "camera_make",
            "camera_model",
            "lens_model",
            "taken_at",
            "taken_tz_offset",
            "local_date",
            "latitude",
            "longitude",
            "width",
            "height",
            "duration_ms",
            "subtypes",
            "burst_id",
            "updated_at",
        ]
    )
    return DONE


# ---------------------------------------------------------------------------
# 缩略图、预览图、ThumbHash
# ---------------------------------------------------------------------------


def step_thumbs(asset: Asset) -> str:
    display = _file(asset, FileRole.EDITED, FileRole.ORIGINAL)
    if display is None:
        raise media.MediaToolError("缺少 original 文件")
    blob = display.blob
    thumb = _existing_derivative(blob, DerivativeKind.THUMB)
    preview = _existing_derivative(blob, DerivativeKind.PREVIEW)

    if thumb is None or preview is None:
        source: Path | bytes = _blob_file(blob)
        if asset.type == AssetType.VIDEO:
            info = media.probe_video(_blob_file(blob))
            source = media.extract_frame(_blob_file(blob), info)
        out = storage.derived_dir(blob.sha256)
        thumb = _save_derivative(
            blob,
            DerivativeKind.THUMB,
            media.render_webp(
                source, out / "thumb.webp", settings.THUMB_LONG_EDGE, settings.THUMB_QUALITY
            ),
        )
        preview = _save_derivative(
            blob,
            DerivativeKind.PREVIEW,
            media.render_webp(
                source, out / "preview.webp", settings.PREVIEW_LONG_EDGE, settings.PREVIEW_QUALITY
            ),
        )

    asset.thumbhash = media.thumbhash_of(settings.DERIVED_ROOT / thumb.path)
    asset.save(update_fields=["thumbhash", "updated_at"])
    return DONE


# ---------------------------------------------------------------------------
# Live Photo 视频
# ---------------------------------------------------------------------------


def step_live_video(asset: Asset) -> str:
    if asset.type != AssetType.LIVE_PHOTO:
        return SKIPPED
    live = _file(asset, FileRole.EDITED_LIVE_VIDEO, FileRole.LIVE_VIDEO)
    if live is None:
        raise media.MediaToolError("缺少 live_video 文件")
    if _existing_derivative(live.blob, DerivativeKind.LIVE_MP4) is None:
        source = _blob_file(live.blob)
        rendered = media.transcode_live_video(
            source,
            storage.derived_dir(live.blob.sha256) / "live.mp4",
            media.probe_video(source),
        )
        _save_derivative(live.blob, DerivativeKind.LIVE_MP4, rendered)
    return DONE


# ---------------------------------------------------------------------------
# 编排
# ---------------------------------------------------------------------------

STEPS: dict[str, Callable[[Asset], str]] = {
    STEP_METADATA: step_metadata,
    STEP_THUMBS: step_thumbs,
    STEP_LIVE_VIDEO: step_live_video,
}


def _record(asset: Asset, step: str, status: str, error: str | None) -> None:
    processing = dict(asset.processing or {})
    errors = dict(processing.get("errors") or {})
    processing[step] = status
    if error:
        errors[step] = error
    else:
        errors.pop(step, None)
    if errors:
        processing["errors"] = errors
    else:
        processing.pop("errors", None)
    processing["updated_at"] = datetime.now(UTC).isoformat()
    asset.processing = processing
    asset.save(update_fields=["processing"])


def process_asset(asset_id: str, steps: list[str] | None = None) -> dict[str, str]:
    asset = Asset.objects.filter(id=asset_id).first()
    if asset is None:
        return {}

    results: dict[str, str] = {}
    for name in steps or list(STEPS):
        try:
            status, error = STEPS[name](asset), None
        except Exception as exc:
            logger.exception("处理照片 %s 的 %s 步骤失败", asset_id, name)
            status, error = FAILED, f"{type(exc).__name__}: {exc}"[:1000]
            # 步骤中途失败时内存中的字段可能已被改动，重新读取，避免写回半成品
            asset.refresh_from_db()
        _record(asset, name, status, error)
        results[name] = status

    if results.get(STEP_THUMBS) == DONE:
        asset_ready.send(sender=Asset, asset=asset)
    return results
