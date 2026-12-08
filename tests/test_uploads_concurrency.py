"""并发场景：依赖 PostgreSQL 的行锁与唯一约束。"""

import hashlib
import io
import threading
import time
from concurrent.futures import ThreadPoolExecutor
from typing import Any

import pytest
from django.db import connection

from apps.core import storage
from apps.library.models import Asset
from apps.uploads import services
from apps.uploads.models import UploadSession, UploadStatus

pytestmark = pytest.mark.django_db(transaction=True)

WORKERS = 4
PHOTO = b"concurrent-photo-bytes"


def photo_data() -> dict[str, Any]:
    return {
        "type": "photo",
        "files": [
            {
                "role": "original",
                "sha256": hashlib.sha256(PHOTO).hexdigest(),
                "size": len(PHOTO),
                "filename": "IMG_0001.HEIC",
                "mime_type": "image/heic",
            }
        ],
        "meta": {},
    }


def run_concurrently(fn):
    """WORKERS 个线程同时执行 fn，返回各自的结果。每个线程用自己的数据库连接。"""
    barrier = threading.Barrier(WORKERS)

    def worker(_: int):
        barrier.wait()
        try:
            return fn()
        finally:
            connection.close()

    with ThreadPoolExecutor(WORKERS) as pool:
        return list(pool.map(worker, range(WORKERS)))


def test_concurrent_create_returns_single_session(user):
    ids = run_concurrently(lambda: services.create_session(user, None, photo_data()).session.id)

    assert len(set(ids)) == 1
    assert UploadSession.objects.filter(owner=user, status=UploadStatus.PENDING).count() == 1


def _upload_and_complete(user) -> UploadSession:
    session = services.create_session(user, None, photo_data()).session
    storage.write_chunk(
        storage.chunk_path(session.id, "original", 0), io.BytesIO(PHOTO), len(PHOTO)
    )
    return session


def test_concurrent_complete_creates_single_asset(user, other_user, monkeypatch):
    # 别的用户已备份过同一张照片，Blob 已存在。否则各线程插入同一条 Blob 时会被主键
    # 唯一约束排成队，掩盖掉没有行锁的问题
    services.complete_session(_upload_and_complete(other_user).id, other_user)

    # 合并文件这一步故意放慢，拉开竞争窗口：没有行锁时，所有线程都会越过"会话仍在上传中"
    # 的检查，再同时创建 Asset，输家撞上唯一约束而报错
    original_store_blob = storage.store_blob

    def slow_store_blob(*args: Any, **kwargs: Any) -> bool:
        time.sleep(0.2)
        return original_store_blob(*args, **kwargs)

    monkeypatch.setattr(storage, "store_blob", slow_store_blob)

    session = _upload_and_complete(user)

    asset_ids = run_concurrently(lambda: services.complete_session(session.id, user).id)

    assert len(set(asset_ids)) == 1
    assert Asset.objects.filter(owner=user).count() == 1
    session.refresh_from_db()
    assert session.status == UploadStatus.COMPLETED
