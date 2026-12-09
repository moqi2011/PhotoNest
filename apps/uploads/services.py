"""上传协议（文档 03 第 2.2、2.5 节）。

幂等性：
- 同一用户、同一 primary_sha256 只有一个进行中的会话，重复创建返回已有会话。
- 重复上传同一分片直接覆盖。
- 重复 complete 返回同一个 asset_id。

隔离：秒传只在用户自己的库内判断（含回收站）。他人有相同文件时，客户端仍须完整上传，
服务端校验无误后让新的 AssetFile 指向已有 Blob（L4），既省磁盘又不泄露信息。
"""

from __future__ import annotations

import shutil
from dataclasses import dataclass
from datetime import datetime
from typing import Any, BinaryIO
from uuid import UUID

from django.conf import settings
from django.db import IntegrityError, transaction
from django.db.models import F
from django.http import Http404
from django.utils import timezone
from django.utils.dateparse import parse_datetime

from apps.accounts.models import Device, User
from apps.core import storage
from apps.library.models import (
    Asset,
    AssetFile,
    AssetType,
    Blob,
    DeletedHash,
    FileRole,
    Subtype,
    normalize_subtypes,
)
from apps.processing.tasks import process_asset

from . import errors
from .models import UploadFile, UploadSession, UploadStatus

# ---------------------------------------------------------------------------
# 批量去重查询
# ---------------------------------------------------------------------------


def check_items(user: User, items: list[dict[str, Any]]) -> list[dict[str, Any]]:
    """L2 云标识 → L3 内容哈希 → 已删除记录。只查当前用户自己的库（含回收站）。"""
    cloud_ids = {i["cloud_identifier"] for i in items if i.get("cloud_identifier")}
    shas = {i["sha256"] for i in items if i.get("sha256")}
    assets = Asset.objects.including_trash(user)

    by_cloud: dict[str, UUID] = {}
    if cloud_ids:
        by_cloud = dict(
            assets.filter(cloud_identifier__in=cloud_ids).values_list("cloud_identifier", "id")
        )
    by_sha: dict[str, UUID] = {}
    deleted: set[str] = set()
    if shas:
        by_sha = dict(assets.filter(primary_sha256__in=shas).values_list("primary_sha256", "id"))
        deleted = set(
            DeletedHash.objects.filter(owner=user, sha256__in=shas).values_list("sha256", flat=True)
        )

    results = []
    for item in items:
        cloud_id, sha = item.get("cloud_identifier"), item.get("sha256")
        asset_id = (by_cloud.get(cloud_id) if cloud_id else None) or (
            by_sha.get(sha) if sha else None
        )
        if asset_id is not None:
            results.append({"key": item["key"], "status": "exists", "asset_id": asset_id})
        elif sha and sha in deleted:
            results.append({"key": item["key"], "status": "deleted"})
        else:
            results.append({"key": item["key"], "status": "missing"})
    return results


# ---------------------------------------------------------------------------
# 创建会话
# ---------------------------------------------------------------------------


def _file_spec(files: list[dict[str, Any]]) -> set[tuple[str, str, int]]:
    return {(f["role"], f["sha256"], f["size"]) for f in files}


def _session_spec(session: UploadSession) -> set[tuple[str, str, int]]:
    return {(f.role, f.sha256, f.size) for f in session.files.all()}


def _end_session(session: UploadSession, status: str) -> None:
    session.status = status
    session.save(update_fields=["status", "updated_at"])
    session_id = session.id
    transaction.on_commit(lambda: storage.remove_upload_dir(session_id))


@dataclass
class CreateResult:
    session: UploadSession
    created: bool


def create_session(user: User, device: Device | None, data: dict[str, Any]) -> CreateResult:
    files: list[dict[str, Any]] = data["files"]
    primary_sha256 = next(f["sha256"] for f in files if f["role"] == FileRole.ORIGINAL)

    existing_asset = (
        Asset.objects.including_trash(user)
        .filter(primary_sha256=primary_sha256)
        .values_list("id", flat=True)
        .first()
    )
    if existing_asset is not None:
        raise errors.AssetExists(details={"asset_id": str(existing_asset)})

    total_size = sum(f["size"] for f in files)
    if user.storage_quota is not None:
        # 从数据库读当前用量：上传完成时用 F() 原子累加，内存中的 user 可能是旧值
        used = User.objects.filter(pk=user.pk).values_list("storage_used", flat=True).get()
        if used + total_size > user.storage_quota:
            raise errors.QuotaExceeded()

    # 尽早发现 NAS 未挂载，避免客户端白白上传
    storage.require_originals_volume()

    try:
        return _create_or_resume(user, device, data, primary_sha256)
    except IntegrityError:
        # 并发创建同一张照片的会话：另一个请求先建好了，返回它
        return _create_or_resume(user, device, data, primary_sha256)


@transaction.atomic
def _create_or_resume(
    user: User, device: Device | None, data: dict[str, Any], primary_sha256: str
) -> CreateResult:
    now = timezone.now()
    files: list[dict[str, Any]] = data["files"]

    session = (
        UploadSession.objects.select_for_update()
        .filter(owner=user, primary_sha256=primary_sha256, status=UploadStatus.PENDING)
        .first()
    )
    if session is not None:
        if session.expires_at <= now:
            _end_session(session, UploadStatus.EXPIRED)
        elif session.asset_type != data["type"] or _session_spec(session) != _file_spec(files):
            # 同一张照片但文件不同（如手机上又编辑过）：以最新的为准
            _end_session(session, UploadStatus.CANCELLED)
        else:
            session.asset_meta = data["meta"]
            session.device = device or session.device
            session.expires_at = now + settings.UPLOAD_SESSION_TTL
            session.save(update_fields=["asset_meta", "device", "expires_at", "updated_at"])
            return CreateResult(session, created=False)

    with transaction.atomic():
        session = UploadSession.objects.create(
            owner=user,
            device=device,
            asset_type=data["type"],
            primary_sha256=primary_sha256,
            asset_meta=data["meta"],
            chunk_size=settings.UPLOAD_CHUNK_SIZE,
            expires_at=now + settings.UPLOAD_SESSION_TTL,
        )
        UploadFile.objects.bulk_create(
            UploadFile(
                session=session,
                role=f["role"],
                sha256=f["sha256"],
                size=f["size"],
                filename=f.get("filename", ""),
                mime_type=f.get("mime_type", ""),
            )
            for f in files
        )
    return CreateResult(session, created=True)


# ---------------------------------------------------------------------------
# 分片
# ---------------------------------------------------------------------------


def received_chunks(file: UploadFile) -> list[int]:
    """分片文件存在且大小正确即视为已收到。"""
    received = []
    for index in range(file.total_chunks):
        try:
            size = storage.chunk_path(file.session_id, file.role, index).stat().st_size
        except FileNotFoundError:
            continue
        if size == file.chunk_length(index):
            received.append(index)
    return received


def _ensure_pending(session: UploadSession) -> None:
    if session.status != UploadStatus.PENDING or session.expires_at <= timezone.now():
        raise errors.UploadNotPending()


def put_chunk(
    session: UploadSession,
    role: str,
    index: int,
    stream: BinaryIO | None,
    content_length: int | None,
) -> None:
    _ensure_pending(session)
    file = session.files.filter(role=role).first()
    if file is None:
        raise errors.UnknownFileRole()
    file.session = session
    if not 0 <= index < file.total_chunks:
        raise errors.InvalidChunk("分片序号超出范围")

    expected = file.chunk_length(index)
    if content_length is not None and content_length != expected:
        raise errors.InvalidChunk(
            f"分片大小应为 {expected} 字节", details={"expected_size": expected}
        )
    if stream is None:
        raise errors.InvalidChunk("请求体为空")
    try:
        storage.write_chunk(storage.chunk_path(session.id, role, index), stream, expected)
    except storage.SizeMismatch:
        raise errors.InvalidChunk(
            f"分片大小应为 {expected} 字节", details={"expected_size": expected}
        ) from None


# ---------------------------------------------------------------------------
# 完成
# ---------------------------------------------------------------------------


def _parse_taken_at(meta: dict[str, Any]) -> tuple[datetime, int | None]:
    raw = meta.get("created_at")
    parsed = parse_datetime(raw) if raw else None
    offset = parsed.utcoffset() if parsed else None
    if parsed is None or offset is None:
        return timezone.now(), None
    return parsed, int(offset.total_seconds() // 60)


def _new_asset(session: UploadSession, original: UploadFile) -> Asset:
    """先用客户端上报的元数据建 Asset；EXIF 中的准确值由媒体处理任务回填（M1a 第 2 周）。"""
    meta = session.asset_meta
    taken_at, tz_offset = _parse_taken_at(meta)
    # 拍摄地当地日期：保留客户端时间的时区；没有时区时按服务器时区
    local_date = taken_at.date() if tz_offset is not None else timezone.localdate(taken_at)
    location = meta.get("location") or {}
    burst_id = meta.get("burst_id") or ""
    implied = [Subtype.LIVE] if session.asset_type == AssetType.LIVE_PHOTO else []
    if burst_id:
        implied.append(Subtype.BURST)
    return Asset.objects.create(
        owner=session.owner,
        type=session.asset_type,
        primary_sha256=session.primary_sha256,
        cloud_identifier=meta.get("cloud_identifier") or "",
        original_filename=original.filename,
        taken_at=taken_at,
        taken_tz_offset=tz_offset,
        local_date=local_date,
        subtypes=normalize_subtypes(meta.get("subtypes") or [], implied),
        burst_id=burst_id,
        latitude=location.get("lat"),
        longitude=location.get("lon"),
        is_favorite=bool(meta.get("is_favorite")),
        uploaded_from=session.device,
    )


def _store_file(file: UploadFile) -> Blob:
    chunks = [storage.chunk_path(file.session_id, file.role, i) for i in range(file.total_chunks)]
    existing = Blob.objects.filter(sha256=file.sha256).first()
    # 已有 Blob 时沿用它的扩展名，保证路径一致
    ext = existing.ext if existing else storage.normalize_ext(file.filename)
    try:
        storage.store_blob(chunks, file.sha256, file.size, ext)
    except storage.HashMismatch:
        # 丢弃这个文件的全部分片，客户端需要重传
        shutil.rmtree(storage.upload_dir(file.session_id) / file.role, ignore_errors=True)
        raise errors.UploadHashMismatch(details={"role": file.role}) from None
    if existing:
        return existing
    blob, _ = Blob.objects.get_or_create(
        sha256=file.sha256,
        defaults={"size": file.size, "mime_type": file.mime_type, "ext": ext},
    )
    return blob


@transaction.atomic
def complete_session(session_id: UUID, user: User) -> Asset:
    session = (
        # 只锁会话这一行。device 可为空，select_related 会生成外连接，
        # PostgreSQL 不允许对外连接中可为空的一侧加 FOR UPDATE
        UploadSession.objects.select_for_update(of=("self",))
        .select_related("owner", "device")
        .filter(id=session_id, owner=user)
        .first()
    )
    if session is None:
        raise Http404
    if session.status == UploadStatus.COMPLETED and session.asset_id:
        return Asset.objects.get(id=session.asset_id)
    _ensure_pending(session)

    files = list(session.files.all())
    missing = {f.role: _missing_chunks(f) for f in files}
    missing = {role: chunks for role, chunks in missing.items() if chunks}
    if missing:
        raise errors.UploadIncomplete(details={"missing_chunks": missing})

    # Live Photo 原子性：全部文件校验通过才创建 Asset
    blobs = {f.role: _store_file(f) for f in files}

    asset = (
        Asset.objects.including_trash(user).filter(primary_sha256=session.primary_sha256).first()
    )
    if asset is None:
        original = next(f for f in files if f.role == FileRole.ORIGINAL)
        asset = _new_asset(session, original)
        AssetFile.objects.bulk_create(
            AssetFile(asset=asset, role=f.role, blob=blobs[f.role], filename=f.filename)
            for f in files
        )
        # 用量按 AssetFile 累加（文档 04）。在同一事务中更新，创建会话时的配额检查立即生效；
        # 定时任务 recalculate_storage_used 按实际数据重算，纠正偏差
        added = sum(blobs[f.role].size for f in files)
        User.objects.filter(pk=user.pk).update(storage_used=F("storage_used") + added)
        _queue_processing(asset.id)

    session.status = UploadStatus.COMPLETED
    session.asset = asset
    session.save(update_fields=["status", "asset", "updated_at"])
    # 用户选择重新备份已彻底删除的照片
    DeletedHash.objects.filter(owner=user, sha256=session.primary_sha256).delete()
    transaction.on_commit(lambda: storage.remove_upload_dir(session_id))
    return asset


def _queue_processing(asset_id: UUID) -> None:
    """事务提交后再投递，避免 worker 读到尚未提交的 Asset。"""
    transaction.on_commit(lambda: process_asset.delay(str(asset_id)))


def _missing_chunks(file: UploadFile) -> list[int]:
    received = set(received_chunks(file))
    return [i for i in range(file.total_chunks) if i not in received]


def cancel_session(session: UploadSession) -> None:
    with transaction.atomic():
        if session.status == UploadStatus.PENDING:
            _end_session(session, UploadStatus.CANCELLED)
