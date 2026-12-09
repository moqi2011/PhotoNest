"""上传协议（文档 03 第 2.5 节、文档 05 第 5 节的测试要点）。"""

import hashlib
import os
import time
from datetime import timedelta

import pytest
from django.utils import timezone
from rest_framework.test import APIClient

from apps.core.storage import VOLUME_MARKER, blob_path
from apps.library.models import Asset, AssetFile, Blob, DeletedHash
from apps.uploads.models import UploadSession, UploadStatus
from apps.uploads.tasks import cleanup_upload_sessions

from .factories import UserFactory
from .isolation import assert_hidden_from

pytestmark = pytest.mark.django_db

CHUNK_SIZE = 16
PHOTO = b"HEIC-photo-bytes-" * 3  # 51 字节 → 4 个分片
LIVE_VIDEO = b"MOV-live-video-" * 2  # 30 字节 → 2 个分片
META = {
    "local_identifier": "A1B2/L0/001",
    "cloud_identifier": "cloud-A1B2",
    "created_at": "2026-10-03T08:21:13+08:00",
    "location": {"lat": 18.2528, "lon": 109.5119},
    "is_favorite": True,
    "subtypes": ["live"],
}


@pytest.fixture(autouse=True)
def _small_chunks(settings):
    settings.UPLOAD_CHUNK_SIZE = CHUNK_SIZE


def sha(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def spec(data: bytes, role: str = "original", filename: str = "IMG_1234.HEIC") -> dict:
    return {
        "role": role,
        "sha256": sha(data),
        "size": len(data),
        "filename": filename,
        "mime_type": "image/heic",
    }


def live_photo_body(photo: bytes = PHOTO, video: bytes = LIVE_VIDEO) -> dict:
    return {
        "type": "live_photo",
        "files": [spec(photo), spec(video, "live_video", "IMG_1234.MOV")],
        "meta": META,
    }


def photo_body(photo: bytes = PHOTO, **meta) -> dict:
    return {"type": "photo", "files": [spec(photo)], "meta": {**META, **meta}}


def create(client: APIClient, body: dict):
    return client.post("/api/v1/uploads", body, format="json")


def put_chunk(client: APIClient, session_id: str, role: str, index: int, data: bytes):
    return client.put(
        f"/api/v1/uploads/{session_id}/files/{role}/chunks/{index}",
        data=data,
        content_type="application/octet-stream",
    )


def upload_file(client: APIClient, session_id: str, role: str, data: bytes, skip=()):
    for index in range(0, max(1, -(-len(data) // CHUNK_SIZE))):
        if index in skip:
            continue
        response = put_chunk(
            client, session_id, role, index, data[index * CHUNK_SIZE : (index + 1) * CHUNK_SIZE]
        )
        assert response.status_code == 204, response.content


def complete(client: APIClient, session_id: str):
    return client.post(f"/api/v1/uploads/{session_id}/complete")


def backup(client: APIClient, files: dict[str, bytes], body: dict) -> str:
    """完整走一遍：创建会话 → 上传全部分片 → 完成。返回 asset_id。"""
    session = create(client, body).json()
    for role, data in files.items():
        upload_file(client, session["id"], role, data)
    response = complete(client, session["id"])
    assert response.status_code == 200, response.content
    return response.json()["asset_id"]


# ---------------------------------------------------------------------------
# check
# ---------------------------------------------------------------------------


class TestCheck:
    def check(self, client, *items):
        response = client.post("/api/v1/uploads/check", {"items": list(items)}, format="json")
        assert response.status_code == 200, response.content
        return {r["key"]: r for r in response.json()["results"]}

    def test_missing(self, auth_client):
        results = self.check(auth_client, {"key": "a", "sha256": sha(PHOTO)})
        assert results["a"]["status"] == "missing"

    def test_exists_by_hash_and_cloud_identifier(self, auth_client):
        asset_id = backup(auth_client, {"original": PHOTO}, photo_body())
        results = self.check(
            auth_client,
            {"key": "by-hash", "sha256": sha(PHOTO).upper()},
            {"key": "by-cloud", "cloud_identifier": META["cloud_identifier"]},
        )
        assert results["by-hash"] == {"key": "by-hash", "status": "exists", "asset_id": asset_id}
        assert results["by-cloud"]["asset_id"] == asset_id

    def test_trashed_asset_still_exists(self, auth_client):
        asset_id = backup(auth_client, {"original": PHOTO}, photo_body())
        Asset.objects.filter(id=asset_id).update(deleted_at=timezone.now())
        results = self.check(auth_client, {"key": "a", "sha256": sha(PHOTO)})
        assert results["a"]["status"] == "exists"

    def test_purged_asset_is_deleted(self, auth_client, user):
        DeletedHash.objects.create(owner=user, sha256=sha(PHOTO), deleted_at=timezone.now())
        results = self.check(auth_client, {"key": "a", "sha256": sha(PHOTO)})
        assert results["a"]["status"] == "deleted"

    def test_does_not_reveal_other_users_photos(self, auth_client, other_user):
        other = APIClient()
        other.force_authenticate(other_user)
        backup(other, {"original": PHOTO}, photo_body())

        results = self.check(
            auth_client,
            {"key": "by-hash", "sha256": sha(PHOTO)},
            {"key": "by-cloud", "cloud_identifier": META["cloud_identifier"]},
        )
        assert results["by-hash"]["status"] == "missing"
        assert results["by-cloud"]["status"] == "missing"

    def test_item_needs_hash_or_cloud_id(self, auth_client):
        response = auth_client.post(
            "/api/v1/uploads/check", {"items": [{"key": "a"}]}, format="json"
        )
        assert response.status_code == 400
        assert response.json()["error"]["code"] == "validation_error"


# ---------------------------------------------------------------------------
# 完整流程
# ---------------------------------------------------------------------------


class TestBackup:
    def test_live_photo(self, auth_client, user):
        asset_id = backup(
            auth_client, {"original": PHOTO, "live_video": LIVE_VIDEO}, live_photo_body()
        )

        asset = Asset.objects.get(id=asset_id)
        assert asset.owner == user
        assert asset.type == "live_photo"
        assert asset.primary_sha256 == sha(PHOTO)
        assert asset.cloud_identifier == META["cloud_identifier"]
        assert asset.original_filename == "IMG_1234.HEIC"
        assert asset.is_favorite is True
        assert asset.subtypes == ["live"]
        assert asset.latitude == pytest.approx(18.2528)
        # 按拍摄地时间分组：东八区 10 月 3 日早上，UTC 仍是 10 月 3 日 00:21
        assert asset.taken_tz_offset == 480
        assert str(asset.local_date) == "2026-10-03"

        files = {f.role: f for f in AssetFile.objects.filter(asset=asset)}
        assert set(files) == {"original", "live_video"}
        for role, data in (("original", PHOTO), ("live_video", LIVE_VIDEO)):
            path = blob_path(sha(data), files[role].blob.ext)
            assert path.read_bytes() == data
        assert files["original"].blob.ext == "heic"
        assert files["live_video"].blob.ext == "mov"

    def test_local_date_uses_shooting_timezone(self, auth_client):
        # 东京 1 月 1 日 08:00 = UTC 12 月 31 日 23:00，应归到 1 月 1 日
        asset_id = backup(
            auth_client,
            {"original": PHOTO},
            photo_body(created_at="2027-01-01T08:00:00+09:00"),
        )
        assert str(Asset.objects.get(id=asset_id).local_date) == "2027-01-01"

    def test_chunks_and_temp_files_removed_after_complete(
        self, auth_client, settings, django_capture_on_commit_callbacks
    ):
        # 分片目录在事务提交后才删除
        with django_capture_on_commit_callbacks(execute=True):
            backup(auth_client, {"original": PHOTO}, photo_body())
        assert list(settings.UPLOADS_ROOT.iterdir()) == []
        assert list((settings.ORIGINALS_ROOT / ".tmp").iterdir()) == []

    def test_complete_is_idempotent(self, auth_client):
        session = create(auth_client, photo_body()).json()
        upload_file(auth_client, session["id"], "original", PHOTO)
        first = complete(auth_client, session["id"]).json()
        second = complete(auth_client, session["id"])
        assert second.status_code == 200
        assert second.json() == first
        assert Asset.objects.count() == 1

    def test_reupload_after_complete_is_rejected(self, auth_client):
        backup(auth_client, {"original": PHOTO}, photo_body())
        response = create(auth_client, photo_body())
        assert response.status_code == 409
        assert response.json()["error"]["code"] == "asset_exists"

    def test_rebackup_purged_photo_clears_deleted_hash(self, auth_client, user):
        DeletedHash.objects.create(owner=user, sha256=sha(PHOTO), deleted_at=timezone.now())
        backup(auth_client, {"original": PHOTO}, photo_body())
        assert not DeletedHash.objects.filter(owner=user).exists()


# ---------------------------------------------------------------------------
# 会话与断点续传
# ---------------------------------------------------------------------------


class TestSession:
    def test_create_returns_chunk_plan(self, auth_client):
        response = create(auth_client, live_photo_body())
        assert response.status_code == 201
        body = response.json()
        assert body["status"] == "pending"
        assert body["chunk_size"] == CHUNK_SIZE
        assert {f["role"]: f["total_chunks"] for f in body["files"]} == {
            "original": 4,
            "live_video": 2,
        }
        assert all(f["received_chunks"] == [] for f in body["files"])

    def test_resume_returns_same_session_with_received_chunks(self, auth_client):
        first = create(auth_client, live_photo_body()).json()
        upload_file(auth_client, first["id"], "original", PHOTO, skip={2})

        response = create(auth_client, live_photo_body())
        assert response.status_code == 200
        resumed = response.json()
        assert resumed["id"] == first["id"]
        received = {f["role"]: f["received_chunks"] for f in resumed["files"]}
        assert received == {"original": [0, 1, 3], "live_video": []}

        detail = auth_client.get(f"/api/v1/uploads/{first['id']}").json()
        assert detail["files"] == resumed["files"]

    def test_different_files_replace_pending_session(self, auth_client):
        first = create(auth_client, live_photo_body()).json()
        # 同一张照片，配对视频变了（例如在手机上编辑过）
        second = create(auth_client, live_photo_body(video=b"another-video")).json()
        assert second["id"] != first["id"]
        assert UploadSession.objects.get(id=first["id"]).status == UploadStatus.CANCELLED

    def test_expired_session_is_replaced(self, auth_client):
        first = create(auth_client, photo_body()).json()
        UploadSession.objects.filter(id=first["id"]).update(
            expires_at=timezone.now() - timedelta(seconds=1)
        )
        second = create(auth_client, photo_body())
        assert second.status_code == 201
        assert second.json()["id"] != first["id"]
        assert UploadSession.objects.get(id=first["id"]).status == UploadStatus.EXPIRED

    def test_complete_with_missing_chunks(self, auth_client):
        session = create(auth_client, live_photo_body()).json()
        upload_file(auth_client, session["id"], "original", PHOTO, skip={1})
        response = complete(auth_client, session["id"])
        assert response.status_code == 409
        error = response.json()["error"]
        assert error["code"] == "upload_incomplete"
        assert error["details"]["missing_chunks"] == {"original": [1], "live_video": [0, 1]}
        assert not Asset.objects.exists()

    def test_live_photo_is_atomic(self, auth_client):
        """配对视频没传完时，不能只建出半个 Live Photo。"""
        session = create(auth_client, live_photo_body()).json()
        upload_file(auth_client, session["id"], "original", PHOTO)
        assert complete(auth_client, session["id"]).status_code == 409
        assert not Asset.objects.exists()
        assert not AssetFile.objects.exists()

    def test_cancel(self, auth_client, settings, django_capture_on_commit_callbacks):
        session = create(auth_client, photo_body()).json()
        upload_file(auth_client, session["id"], "original", PHOTO)
        with django_capture_on_commit_callbacks(execute=True):
            response = auth_client.delete(f"/api/v1/uploads/{session['id']}")
        assert response.status_code == 204
        assert UploadSession.objects.get(id=session["id"]).status == UploadStatus.CANCELLED
        assert not (settings.UPLOADS_ROOT / session["id"]).exists()
        assert put_chunk(auth_client, session["id"], "original", 0, PHOTO[:16]).status_code == 409

    def test_quota_exceeded(self, api_client):
        user = UserFactory(storage_quota=100, storage_used=60)
        api_client.force_authenticate(user)
        response = create(api_client, photo_body())  # 51 字节，60 + 51 > 100
        assert response.status_code == 507
        assert response.json()["error"]["code"] == "quota_exceeded"


# ---------------------------------------------------------------------------
# 分片
# ---------------------------------------------------------------------------


class TestChunks:
    def test_wrong_size(self, auth_client):
        session = create(auth_client, photo_body()).json()
        response = put_chunk(auth_client, session["id"], "original", 0, b"short")
        assert response.status_code == 400
        assert response.json()["error"]["details"] == {"expected_size": CHUNK_SIZE}

    def test_last_chunk_size(self, auth_client):
        session = create(auth_client, photo_body()).json()
        # 51 字节，最后一片 3 字节
        assert put_chunk(auth_client, session["id"], "original", 3, PHOTO[48:]).status_code == 204
        assert put_chunk(auth_client, session["id"], "original", 3, PHOTO[32:48]).status_code == 400

    def test_index_out_of_range(self, auth_client):
        session = create(auth_client, photo_body()).json()
        response = put_chunk(auth_client, session["id"], "original", 4, b"x")
        assert response.status_code == 400

    def test_unknown_role(self, auth_client):
        session = create(auth_client, photo_body()).json()
        response = put_chunk(auth_client, session["id"], "live_video", 0, b"x" * 16)
        assert response.status_code == 404
        assert response.json()["error"]["code"] == "upload_file_not_found"

    def test_reupload_chunk_overwrites(self, auth_client):
        session = create(auth_client, photo_body()).json()
        put_chunk(auth_client, session["id"], "original", 0, b"x" * CHUNK_SIZE)
        upload_file(auth_client, session["id"], "original", PHOTO)
        assert complete(auth_client, session["id"]).status_code == 200

    def test_truncated_chunk_file_counts_as_missing(self, auth_client, settings):
        """App 被杀时可能留下半截分片文件，必须视为未收到。"""
        session = create(auth_client, photo_body()).json()
        upload_file(auth_client, session["id"], "original", PHOTO)
        (settings.UPLOADS_ROOT / session["id"] / "original" / "1").write_bytes(b"half")
        detail = auth_client.get(f"/api/v1/uploads/{session['id']}").json()
        assert detail["files"][0]["received_chunks"] == [0, 2, 3]


# ---------------------------------------------------------------------------
# 校验与存储
# ---------------------------------------------------------------------------


class TestIntegrity:
    def test_hash_mismatch(self, auth_client, settings):
        session = create(auth_client, photo_body()).json()
        corrupted = PHOTO[:20] + b"X" + PHOTO[21:]
        upload_file(auth_client, session["id"], "original", corrupted)

        response = complete(auth_client, session["id"])
        assert response.status_code == 422
        error = response.json()["error"]
        assert error["code"] == "upload_hash_mismatch"
        assert error["details"] == {"role": "original"}
        assert not Asset.objects.exists()
        assert not blob_path(sha(PHOTO), "heic").exists()

        # 分片已被丢弃，客户端重传正确内容后可以完成
        detail = auth_client.get(f"/api/v1/uploads/{session['id']}").json()
        assert detail["files"][0]["received_chunks"] == []
        upload_file(auth_client, session["id"], "original", PHOTO)
        assert complete(auth_client, session["id"]).status_code == 200

    def test_nas_not_mounted(self, auth_client, settings):
        session = create(auth_client, photo_body()).json()
        upload_file(auth_client, session["id"], "original", PHOTO)
        (settings.ORIGINALS_ROOT / VOLUME_MARKER).unlink()

        response = complete(auth_client, session["id"])
        assert response.status_code == 503
        assert response.json()["error"]["code"] == "storage_unavailable"
        assert not blob_path(sha(PHOTO), "heic").exists()
        assert not Asset.objects.exists()

        response = create(auth_client, photo_body(b"another photo"))
        assert response.status_code == 503

    def test_same_file_from_two_users_stored_once(self, auth_client, user, other_user):
        """L4：跨用户相同内容只存一份，但每个用户都必须完整上传。"""
        other = APIClient()
        other.force_authenticate(other_user)

        mine = backup(auth_client, {"original": PHOTO}, photo_body())
        theirs = backup(other, {"original": PHOTO}, photo_body())

        assert mine != theirs
        assert Asset.objects.get(id=mine).owner == user
        assert Asset.objects.get(id=theirs).owner == other_user
        assert Blob.objects.count() == 1
        assert AssetFile.objects.filter(blob_id=sha(PHOTO)).count() == 2

    def test_lost_blob_file_is_rewritten(self, auth_client, other_user):
        """数据库里有 Blob 但 NAS 上的文件丢了：再次上传相同内容时补写文件。"""
        other = APIClient()
        other.force_authenticate(other_user)
        backup(other, {"original": PHOTO}, photo_body())
        blob_path(sha(PHOTO), "heic").unlink()

        backup(auth_client, {"original": PHOTO}, photo_body())
        assert blob_path(sha(PHOTO), "heic").read_bytes() == PHOTO


# ---------------------------------------------------------------------------
# 参数校验
# ---------------------------------------------------------------------------


@pytest.mark.parametrize(
    ("body", "message"),
    [
        ({"type": "photo", "files": [spec(PHOTO, "edited")]}, "original"),
        ({"type": "live_photo", "files": [spec(PHOTO)]}, "live_video"),
        ({"type": "photo", "files": [spec(PHOTO), spec(LIVE_VIDEO, "live_video")]}, "live_video"),
        ({"type": "photo", "files": [spec(PHOTO), spec(PHOTO)]}, "重复"),
        ({"type": "photo", "files": [{**spec(PHOTO), "sha256": "abc"}]}, "SHA-256"),
        ({"type": "photo", "files": [spec(PHOTO)], "meta": {"created_at": "2026-10-03"}}, "时区"),
        ({"type": "photo", "files": [spec(PHOTO)], "meta": {"subtypes": ["selfie"]}}, "selfie"),
    ],
)
def test_create_validation(auth_client, body, message):
    response = create(auth_client, body)
    assert response.status_code == 400
    assert message in str(response.json()["error"]["details"])


# ---------------------------------------------------------------------------
# 隔离
# ---------------------------------------------------------------------------


class TestIsolation:
    @pytest.fixture
    def session_id(self, auth_client):
        session = create(auth_client, photo_body()).json()
        upload_file(auth_client, session["id"], "original", PHOTO)
        return session["id"]

    def test_detail(self, other_user, session_id):
        assert_hidden_from(other_user, "get", f"/api/v1/uploads/{session_id}")

    def test_put_chunk(self, other_user, session_id):
        client = APIClient()
        client.force_authenticate(other_user)
        response = put_chunk(client, session_id, "original", 0, PHOTO[:16])
        assert response.status_code == 404

    def test_complete(self, other_user, session_id):
        assert_hidden_from(other_user, "post", f"/api/v1/uploads/{session_id}/complete")
        assert not Asset.objects.exists()

    def test_cancel(self, other_user, session_id):
        assert_hidden_from(other_user, "delete", f"/api/v1/uploads/{session_id}")
        assert UploadSession.objects.get(id=session_id).status == UploadStatus.PENDING


# ---------------------------------------------------------------------------
# 定时清理
# ---------------------------------------------------------------------------


def test_cleanup_upload_sessions(auth_client, settings):
    expired = create(auth_client, photo_body()).json()
    active = create(auth_client, photo_body(b"another photo")).json()
    upload_file(auth_client, expired["id"], "original", PHOTO)
    upload_file(auth_client, active["id"], "original", b"another photo")
    UploadSession.objects.filter(id=expired["id"]).update(
        expires_at=timezone.now() - timedelta(seconds=1)
    )
    # 让目录看起来足够旧
    old = time.time() - 2 * 3600
    for session_id in (expired["id"], active["id"]):
        os.utime(settings.UPLOADS_ROOT / session_id, (old, old))

    assert cleanup_upload_sessions() == {"expired": 1, "removed_dirs": 1}
    assert UploadSession.objects.get(id=expired["id"]).status == UploadStatus.EXPIRED
    assert not (settings.UPLOADS_ROOT / expired["id"]).exists()
    assert (settings.UPLOADS_ROOT / active["id"]).exists()


def test_subtypes_are_normalized(auth_client):
    """去重、按固定顺序排列；带 burst_id 时补上 burst。"""
    body = photo_body(subtypes=["hdr", "screenshot", "hdr"], burst_id="B-1")
    asset = Asset.objects.get(id=backup(auth_client, {"original": PHOTO}, body))
    assert asset.subtypes == ["screenshot", "hdr", "burst"]
    assert asset.burst_id == "B-1"


# ---------------------------------------------------------------------------
# 存储用量（文档 04：按 AssetFile 累加，跨用户共享的 Blob 每人都计入）
# ---------------------------------------------------------------------------


class TestStorageUsed:
    def test_complete_adds_usage_once(self, auth_client, user):
        session = create(auth_client, live_photo_body()).json()
        upload_file(auth_client, session["id"], "original", PHOTO)
        upload_file(auth_client, session["id"], "live_video", LIVE_VIDEO)
        assert complete(auth_client, session["id"]).status_code == 200
        # 重复提交是幂等的，不重复计入
        assert complete(auth_client, session["id"]).status_code == 200

        user.refresh_from_db()
        assert user.storage_used == len(PHOTO) + len(LIVE_VIDEO)

    def test_shared_blob_counts_for_each_user(self, auth_client, user, other_user):
        other = APIClient()
        other.force_authenticate(other_user)
        backup(auth_client, {"original": PHOTO}, photo_body())
        backup(other, {"original": PHOTO}, photo_body())

        user.refresh_from_db()
        other_user.refresh_from_db()
        assert user.storage_used == other_user.storage_used == len(PHOTO)

    def test_quota_applies_after_real_uploads(self, api_client):
        """以前上传完成时不累加用量，配额检查实际不起作用。"""
        user = UserFactory(storage_quota=len(PHOTO) + 10)
        api_client.force_authenticate(user)
        backup(api_client, {"original": PHOTO}, photo_body())

        other_photo = b"another-photo-" * 4
        response = create(api_client, photo_body(other_photo, local_identifier="X/2"))
        assert response.status_code == 507
        assert response.json()["error"]["code"] == "quota_exceeded"

    def test_recalculate_fixes_drift(self, auth_client, user, other_user):
        from django.core.management import call_command

        from apps.library.services import recalculate_storage_used

        asset_id = backup(auth_client, {"original": PHOTO}, photo_body())
        # 回收站中的照片仍占用配额（文档 03）
        Asset.objects.filter(id=asset_id).update(deleted_at=timezone.now())
        type(user).objects.filter(pk=user.pk).update(storage_used=-5)
        type(other_user).objects.filter(pk=other_user.pk).update(storage_used=999)

        changed = recalculate_storage_used()

        assert changed == {user.username: (-5, len(PHOTO)), other_user.username: (999, 0)}
        user.refresh_from_db()
        assert user.storage_used == len(PHOTO)
        assert recalculate_storage_used() == {}
        call_command("recalculate_storage")
