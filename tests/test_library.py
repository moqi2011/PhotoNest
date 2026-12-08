"""照片库浏览接口（文档 04 第 3.2 节）。"""

import base64
import hashlib
import io
import os
import re
import zipfile
from datetime import UTC, datetime, timedelta
from typing import Any
from urllib.parse import parse_qs, urlsplit

import pytest
from asgiref.sync import async_to_sync
from django.core.cache import cache
from django.http import Http404
from django.utils import timezone
from rest_framework.test import APIClient

from apps.albums.models import Album, AlbumAsset
from apps.core import files as core_files
from apps.core import storage
from apps.core.storage import VOLUME_MARKER
from apps.library.models import Asset

from .factories import library_asset

pytestmark = pytest.mark.django_db

T0 = datetime(2026, 10, 3, 0, 21, 13, tzinfo=UTC)


def ids(response) -> list[str]:
    return [item["id"] for item in response.json()["results"]]


# ---------------------------------------------------------------------------
# 签名 URL
# ---------------------------------------------------------------------------


class TestSignedUrl:
    def nginx_signature(self, uri: str, expires: int, secret: str) -> str:
        """按 Nginx secure_link_md5 "$secure_link_expires$uri <secret>" 独立计算一遍。"""
        digest = hashlib.md5(f"{expires}{uri} {secret}".encode()).digest()  # noqa: S324
        return base64.urlsafe_b64encode(digest).decode().rstrip("=")

    def test_matches_nginx_format(self, settings):
        url = core_files.signed_derived_url("7c/1e/7c1eab/thumb.webp", now=1_765_000_000)
        parts = urlsplit(url)
        query = parse_qs(parts.query)
        assert parts.path == "/m/d/7c/1e/7c1eab/thumb.webp"
        expires = int(query["e"][0])
        assert query["s"][0] == self.nginx_signature(
            parts.path, expires, settings.SIGNED_URL_SECRET
        )

    def test_expiry_is_hour_aligned_and_at_least_ttl(self, settings):
        ttl = settings.SIGNED_URL_TTL.total_seconds()
        start = 1_765_000_000 - 1_765_000_000 % 3600  # 整点
        for offset in (0, 1, 1800, 3599):
            expires = core_files.signed_expiry(start + offset)
            assert expires % 3600 == 0
            assert ttl <= expires - (start + offset) <= ttl + 3600
        # 同一小时内生成的 URL 相同，浏览器可以缓存
        assert core_files.signed_expiry(start + 1) == core_files.signed_expiry(start + 3599)

    def test_secret_change_invalidates(self, settings):
        before = core_files.signed_derived_url("a/b/c/thumb.webp", now=1_765_000_000)
        settings.SIGNED_URL_SECRET = "rotated"
        assert core_files.signed_derived_url("a/b/c/thumb.webp", now=1_765_000_000) != before


class TestDevDerivedFile:
    """开发环境代替 Nginx 提供派生文件，签名规则与 Nginx 一致。"""

    @pytest.fixture
    def thumb(self, settings):
        relpath = "7c/1e/7c1eab/thumb.webp"
        path = settings.DERIVED_ROOT / relpath
        path.parent.mkdir(parents=True)
        path.write_bytes(b"RIFF-webp")
        return relpath

    def get(self, relpath, query):
        from django.test import RequestFactory

        request = RequestFactory().get(f"/m/d/{relpath}", query)
        return core_files.dev_derived_file(request, relpath)

    def test_valid_signature(self, thumb):
        url = urlsplit(core_files.signed_derived_url(thumb))
        response = self.get(thumb, {k: v[0] for k, v in parse_qs(url.query).items()})
        assert response.status_code == 200
        assert b"".join(response.streaming_content) == b"RIFF-webp"

    def test_bad_signature_and_expired(self, thumb):
        expires = core_files.signed_expiry()
        signature = core_files.url_signature(f"/m/d/{thumb}", expires)
        assert self.get(thumb, {"e": expires, "s": "x" + signature[1:]}).status_code == 403
        assert self.get(thumb, {"e": "abc", "s": signature}).status_code == 403
        # 签名用于别的文件
        other = self.get("7c/1e/7c1eab/preview.webp", {"e": expires, "s": signature})
        assert other.status_code == 403
        past = 1_000_000_000
        old = core_files.url_signature(f"/m/d/{thumb}", past)
        assert self.get(thumb, {"e": past, "s": old}).status_code == 410

    def test_path_traversal(self, thumb, settings):
        (settings.DATA_ROOT / "secret.txt").write_text("secret")
        relpath = "../secret.txt"
        expires = core_files.signed_expiry()
        signature = core_files.url_signature(f"/m/d/{relpath}", expires)
        with pytest.raises(Http404):
            self.get(relpath, {"e": expires, "s": signature})


# ---------------------------------------------------------------------------
# 时间线
# ---------------------------------------------------------------------------


class TestTimeline:
    def test_newest_first_with_cursor(self, auth_client, user):
        # 两张同一时刻拍摄，按 id 倒序决定先后
        assets = [library_asset(user, T0 + timedelta(hours=i)) for i in range(5)]
        assets += [library_asset(user, T0 + timedelta(hours=2)) for _ in range(2)]
        expected = [
            str(a.id) for a in sorted(assets, key=lambda a: (a.taken_at, a.id), reverse=True)
        ]

        seen, cursor = [], None
        while True:
            params = {"page_size": 3, **({"cursor": cursor} if cursor else {})}
            response = auth_client.get("/api/v1/assets", params)
            assert response.status_code == 200
            seen += ids(response)
            cursor = response.json()["next_cursor"]
            if cursor is None:
                break
        assert seen == expected

    def test_new_upload_does_not_shift_pages(self, auth_client, user):
        for i in range(4):
            library_asset(user, T0 + timedelta(hours=i))
        first = auth_client.get("/api/v1/assets", {"page_size": 2}).json()
        library_asset(user, T0 + timedelta(days=1))  # 翻页过程中新上传了一张更新的
        second = auth_client.get(
            "/api/v1/assets", {"page_size": 2, "cursor": first["next_cursor"]}
        ).json()
        all_ids = [i["id"] for i in first["results"] + second["results"]]
        assert len(set(all_ids)) == 4

    def test_excludes_trash_and_other_users(self, auth_client, user, other_user):
        mine = library_asset(user, T0)
        library_asset(user, T0, deleted_at=timezone.now())
        library_asset(other_user, T0)
        assert ids(auth_client.get("/api/v1/assets")) == [str(mine.id)]

    def test_item_fields(self, auth_client, user):
        asset = library_asset(
            user,
            T0,
            type="live_photo",
            roles=("original", "live_video"),
            width=4032,
            height=3024,
            is_favorite=True,
            subtypes=["live"],
            thumbhash=b"\x01\x02\x03",
        )
        item = auth_client.get("/api/v1/assets").json()["results"][0]
        assert item["id"] == str(asset.id)
        assert item["type"] == "live_photo"
        assert item["taken_at"] == "2026-10-03T00:21:13Z"
        assert item["taken_tz_offset"] == 480
        assert item["local_date"] == "2026-10-03"
        assert (item["width"], item["height"]) == (4032, 3024)
        assert item["is_favorite"] is True
        assert item["subtypes"] == ["live"]
        assert item["thumbhash"] == "AQID"
        assert set(item["urls"]) == {"thumb", "preview", "live"}
        for url in item["urls"].values():
            assert url.startswith("/m/d/")
            assert "e=" in url
            assert "s=" in url
        # URL 中不出现原文件哈希
        for f in asset.files.all():
            assert all(f.blob_id not in url for url in item["urls"].values())

    def test_urls_prefer_edited_and_null_when_missing(self, auth_client, user):
        edited = library_asset(user, T0, roles=("original", "edited"))
        pending = library_asset(user, T0 - timedelta(days=1), derivatives=False)
        results = {i["id"]: i for i in auth_client.get("/api/v1/assets").json()["results"]}

        edited_blob = edited.files.get(role="edited").blob
        thumb = edited_blob.derivatives.get(kind="thumb").path
        assert results[str(edited.id)]["urls"]["thumb"].startswith(f"/m/d/{thumb}?")
        assert "live" not in results[str(edited.id)]["urls"]
        assert results[str(pending.id)]["urls"] == {"thumb": None, "preview": None}

    def test_query_count_does_not_grow(self, auth_client, user, django_assert_max_num_queries):
        for i in range(20):
            library_asset(user, T0 + timedelta(minutes=i), roles=("original", "edited"))
        # 认证 + 列表 + 文件 + 派生文件，与条数无关
        with django_assert_max_num_queries(5):
            auth_client.get("/api/v1/assets")

    def test_invalid_cursor(self, auth_client):
        response = auth_client.get("/api/v1/assets", {"cursor": "garbage!"})
        assert response.status_code == 400
        assert response.json()["error"]["code"] == "invalid_cursor"


class TestFilters:
    @pytest.fixture
    def assets(self, user):
        return {
            "photo": library_asset(user, T0, camera_model="iPhone 17 Pro"),
            "fav": library_asset(user, T0 - timedelta(days=40), is_favorite=True),
            "video": library_asset(user, T0 - timedelta(days=1), type="video"),
            "pano": library_asset(user, T0 - timedelta(days=2), subtypes=["panorama"]),
        }

    @pytest.mark.parametrize(
        ("params", "expected"),
        [
            ({"type": "video"}, ["video"]),
            ({"favorite": "true"}, ["fav"]),
            ({"favorite": "false"}, ["photo", "video", "pano"]),
            ({"camera": "iPhone 17 Pro"}, ["photo"]),
            ({"subtype": "panorama"}, ["pano"]),
            ({"from": "2026-10-01", "to": "2026-10-02"}, ["video", "pano"]),
            ({"from": "2026-10-03"}, ["photo"]),
            ({"to": "2026-09-30"}, ["fav"]),
        ],
    )
    def test_filter(self, auth_client, assets, params, expected):
        response = auth_client.get("/api/v1/assets", params)
        assert ids(response) == [str(assets[k].id) for k in expected]

    def test_date_uses_local_date(self, auth_client, user):
        """东八区 10 月 3 日 07:00 拍的，UTC 还是 10 月 2 日，按当地日期归到 3 日。"""
        asset = library_asset(user, datetime(2026, 10, 2, 23, 0, tzinfo=UTC), tz_offset=480)
        assert ids(auth_client.get("/api/v1/assets", {"from": "2026-10-03"})) == [str(asset.id)]

    @pytest.mark.parametrize(
        "params",
        [{"type": "gif"}, {"subtype": "selfie"}, {"from": "2026-10-05", "to": "2026-10-01"}],
    )
    def test_invalid(self, auth_client, params):
        response = auth_client.get("/api/v1/assets", params)
        assert response.status_code == 400
        assert response.json()["error"]["code"] == "validation_error"


class TestBuckets:
    def test_month_and_day(self, auth_client, user, other_user):
        library_asset(user, datetime(2026, 10, 3, 2, tzinfo=UTC))
        library_asset(user, datetime(2026, 10, 3, 5, tzinfo=UTC))
        library_asset(user, datetime(2026, 10, 20, 5, tzinfo=UTC), type="video")
        library_asset(user, datetime(2026, 8, 1, 5, tzinfo=UTC))
        # 东八区 10 月 1 日 01:00，UTC 是 9 月 30 日：算 10 月
        library_asset(user, datetime(2026, 9, 30, 17, tzinfo=UTC))
        library_asset(user, datetime(2026, 10, 5, tzinfo=UTC), deleted_at=timezone.now())
        library_asset(other_user, datetime(2026, 10, 5, tzinfo=UTC))

        months = auth_client.get("/api/v1/assets/buckets").json()["buckets"]
        assert months == [
            {"date": "2026-10-01", "count": 4},
            {"date": "2026-08-01", "count": 1},
        ]
        days = auth_client.get("/api/v1/assets/buckets", {"granularity": "day"}).json()
        assert days["buckets"] == [
            {"date": "2026-10-20", "count": 1},
            {"date": "2026-10-03", "count": 2},
            {"date": "2026-10-01", "count": 1},
            {"date": "2026-08-01", "count": 1},
        ]
        videos = auth_client.get("/api/v1/assets/buckets", {"type": "video"}).json()
        assert videos["buckets"] == [{"date": "2026-10-01", "count": 1}]


# ---------------------------------------------------------------------------
# 详情与修改
# ---------------------------------------------------------------------------


class TestDetail:
    def test_fields(self, auth_client, user, other_user):
        asset = library_asset(
            user,
            T0,
            type="live_photo",
            roles=("original", "live_video"),
            latitude=18.2528,
            longitude=109.5119,
            camera_make="Apple",
            exif={"Make": "Apple"},
        )
        mine = Album.objects.create(owner=user, title="三亚")
        AlbumAsset.objects.create(album=mine, asset=asset, added_by=user)
        theirs = Album.objects.create(owner=other_user, title="别人的")
        AlbumAsset.objects.create(album=theirs, asset=asset, added_by=other_user)

        data = auth_client.get(f"/api/v1/assets/{asset.id}").json()
        assert data["location"] == {"lat": 18.2528, "lon": 109.5119}
        assert data["camera_make"] == "Apple"
        assert data["exif"] == {"Make": "Apple"}
        assert data["albums"] == [{"id": str(mine.id), "title": "三亚"}]
        assert [(f["role"], f["mime_type"], f["size"]) for f in data["files"]] == [
            ("live_video", "video/quicktime", 32),
            ("original", "image/heic", 32),
        ]
        assert set(data["urls"]) == {"thumb", "preview", "live"}

    def test_trashed_is_404(self, auth_client, user):
        asset = library_asset(user, T0, deleted_at=timezone.now())
        response = auth_client.get(f"/api/v1/assets/{asset.id}")
        assert response.status_code == 404
        assert response.json()["error"]["code"] == "not_found"


class TestUpdate:
    def test_favorite_and_description(self, auth_client, user):
        asset = library_asset(user, T0)
        response = auth_client.patch(
            f"/api/v1/assets/{asset.id}",
            {"is_favorite": True, "description": "日落"},
            format="json",
        )
        assert response.status_code == 200
        assert response.json()["is_favorite"] is True
        asset.refresh_from_db()
        assert (asset.is_favorite, asset.description) == (True, "日落")
        assert asset.edited_fields == []

    def test_correct_taken_at_keeps_timezone(self, auth_client, user):
        asset = library_asset(user, T0)
        response = auth_client.patch(
            f"/api/v1/assets/{asset.id}",
            {"taken_at": "2025-12-31T23:30:00-05:00"},
            format="json",
        )
        assert response.status_code == 200
        asset.refresh_from_db()
        assert asset.taken_at == datetime(2026, 1, 1, 4, 30, tzinfo=UTC)
        assert asset.taken_tz_offset == -300
        assert str(asset.local_date) == "2025-12-31"  # 拍摄地日期，而不是服务器时区的日期
        assert asset.edited_fields == ["taken_at"]

    def test_taken_at_requires_timezone(self, auth_client, user):
        asset = library_asset(user, T0)
        response = auth_client.patch(
            f"/api/v1/assets/{asset.id}", {"taken_at": "2025-12-31T23:30:00"}, format="json"
        )
        assert response.status_code == 400

    def test_set_and_clear_location(self, auth_client, user):
        asset = library_asset(user, T0, latitude=1.0, longitude=2.0)
        url = f"/api/v1/assets/{asset.id}"
        auth_client.patch(url, {"location": {"lat": 18.25, "lon": 109.51}}, format="json")
        asset.refresh_from_db()
        assert (asset.latitude, asset.longitude) == (18.25, 109.51)
        auth_client.patch(url, {"location": None}, format="json")
        asset.refresh_from_db()
        assert (asset.latitude, asset.longitude) == (None, None)
        assert asset.edited_fields == ["location"]


# ---------------------------------------------------------------------------
# 批量操作
# ---------------------------------------------------------------------------


class TestBatch:
    def post(self, client, **body):
        return client.post("/api/v1/assets/batch", body, format="json")

    def test_favorite_unfavorite_delete(self, auth_client, user):
        a, b = library_asset(user, T0), library_asset(user, T0)
        ids_ = [str(a.id), str(b.id)]
        assert self.post(auth_client, action="favorite", asset_ids=ids_).json() == {"updated": 2}
        assert Asset.objects.filter(is_favorite=True).count() == 2
        self.post(auth_client, action="unfavorite", asset_ids=[str(a.id)])
        a.refresh_from_db()
        assert a.is_favorite is False

        self.post(auth_client, action="delete", asset_ids=ids_)
        assert Asset.objects.filter(deleted_at__isnull=False).count() == 2
        assert ids(auth_client.get("/api/v1/assets")) == []

    def test_restore(self, auth_client, user, other_user):
        a, b = library_asset(user, T0), library_asset(user, T0)
        self.post(auth_client, action="delete", asset_ids=[str(a.id), str(b.id)])
        response = self.post(auth_client, action="restore", asset_ids=[str(a.id)])
        assert response.json() == {"updated": 1}
        assert ids(auth_client.get("/api/v1/assets")) == [str(a.id)]

        # 不在回收站中的、别人的：整批不执行
        theirs = library_asset(other_user, T0, deleted_at=timezone.now())
        response = self.post(
            auth_client, action="restore", asset_ids=[str(a.id), str(b.id), str(theirs.id)]
        )
        assert response.status_code == 404
        assert set(response.json()["error"]["details"]["asset_ids"]) == {
            str(a.id),
            str(theirs.id),
        }
        b.refresh_from_db()
        theirs.refresh_from_db()
        assert b.deleted_at is not None
        assert theirs.deleted_at is not None

    def test_any_foreign_id_rejects_whole_batch(self, auth_client, user, other_user):
        mine = library_asset(user, T0)
        theirs = library_asset(other_user, T0)
        trashed = library_asset(user, T0, deleted_at=timezone.now())
        response = self.post(
            auth_client,
            action="delete",
            asset_ids=[str(mine.id), str(theirs.id), str(trashed.id)],
        )
        assert response.status_code == 404
        assert set(response.json()["error"]["details"]["asset_ids"]) == {
            str(theirs.id),
            str(trashed.id),
        }
        mine.refresh_from_db()
        theirs.refresh_from_db()
        assert mine.deleted_at is None
        assert theirs.deleted_at is None

    def test_add_to_album(self, auth_client, user):
        album = Album.objects.create(owner=user, title="A")
        a = library_asset(user, T0)
        response = self.post(
            auth_client, action="add_to_album", asset_ids=[str(a.id)], album_id=str(album.id)
        )
        assert response.json() == {"updated": 1}
        assert album.entries.count() == 1

    @pytest.mark.parametrize(
        "body",
        [
            {"action": "add_to_album", "asset_ids": ["0193a3b0-0000-7000-8000-000000000000"]},
            {"action": "explode", "asset_ids": ["0193a3b0-0000-7000-8000-000000000000"]},
            {"action": "favorite", "asset_ids": []},
        ],
    )
    def test_validation(self, auth_client, body):
        assert auth_client.post("/api/v1/assets/batch", body, format="json").status_code == 400

    def test_too_many_ids(self, auth_client):
        body = {
            "action": "favorite",
            "asset_ids": [f"0193a3b0-0000-7000-8000-{i:012d}" for i in range(1001)],
        }
        assert auth_client.post("/api/v1/assets/batch", body, format="json").status_code == 400


# ---------------------------------------------------------------------------
# 原文件
# ---------------------------------------------------------------------------


class TestFiles:
    def test_x_accel_redirect(self, auth_client, user):
        asset = library_asset(user, T0, write_files=True)
        original = asset.files.get(role="original")
        original.filename = "三亚 日落.HEIC"
        original.save()

        response = auth_client.get(f"/api/v1/assets/{asset.id}/files/original")
        assert response.status_code == 200
        sha = original.blob_id
        accel = f"/_protected/originals/{sha[:2]}/{sha[2:4]}/{sha}.heic"
        assert response["X-Accel-Redirect"] == accel
        assert response["Content-Type"] == "image/heic"
        assert response["Content-Disposition"] == (
            "attachment; filename=\"__ __.HEIC\"; filename*=UTF-8''%E4%B8%89%E4%BA%9A%20"
            "%E6%97%A5%E8%90%BD.HEIC"
        )
        assert response["Cache-Control"] == "private, no-store"
        assert response.content == b""  # 文件本身由 Nginx 发送

    def test_inline_and_any_accept_header(self, auth_client, user):
        asset = library_asset(user, T0, write_files=True)
        response = auth_client.get(
            f"/api/v1/assets/{asset.id}/files/original",
            {"inline": "1"},
            HTTP_ACCEPT="image/avif,image/webp,*/*;q=0.8",
        )
        assert response.status_code == 200
        assert response["Content-Disposition"].startswith("inline;")
        response = auth_client.get(
            f"/api/v1/assets/{asset.id}/files/original", HTTP_ACCEPT="video/mp4"
        )
        assert response.status_code == 200

    @pytest.mark.parametrize("role", ["live_video", "bogus"])
    def test_missing_role(self, auth_client, user, role):
        asset = library_asset(user, T0, write_files=True)
        response = auth_client.get(f"/api/v1/assets/{asset.id}/files/{role}")
        assert response.status_code == 404
        assert response["Content-Type"] == "application/json"

    def test_volume_not_mounted(self, auth_client, user, settings):
        asset = library_asset(user, T0, write_files=True)
        (settings.ORIGINALS_ROOT / VOLUME_MARKER).unlink()
        response = auth_client.get(f"/api/v1/assets/{asset.id}/files/original")
        assert response.status_code == 503

    def test_download_photo(self, auth_client, user):
        asset = library_asset(user, T0, write_files=True)
        response = auth_client.get(f"/api/v1/assets/{asset.id}/download")
        assert response.status_code == 200
        assert response["X-Accel-Redirect"].startswith("/_protected/originals/")

    def test_download_live_photo_zip(self, auth_client, user):
        asset = library_asset(
            user, T0, type="live_photo", roles=("original", "live_video"), write_files=True
        )
        files = {f.role: f for f in asset.files.select_related("blob")}
        files["original"].filename = "IMG_1234.HEIC"
        files["original"].save()
        files["live_video"].filename = "IMG_1234.MOV"
        files["live_video"].save()

        response = auth_client.get(f"/api/v1/assets/{asset.id}/download")
        assert response.status_code == 200
        assert response["Content-Type"] == "application/zip"
        assert 'filename="IMG_1234.zip"' in response["Content-Disposition"]
        archive = zipfile.ZipFile(io.BytesIO(b"".join(response.streaming_content)))
        assert sorted(archive.namelist()) == ["IMG_1234.HEIC", "IMG_1234.MOV"]
        for role, name in (("original", "IMG_1234.HEIC"), ("live_video", "IMG_1234.MOV")):
            blob = files[role].blob
            assert hashlib.sha256(archive.read(name)).hexdigest() == blob.sha256


def consume(response) -> bytes:
    async def read() -> bytes:
        return b"".join([chunk async for chunk in response.streaming_content])

    return async_to_sync(read)()


class TestBatchDownload:
    """批量下载：先登记得到地址，再按地址边生成边下载 zip。"""

    def request(self, client, asset_ids):
        return client.post("/api/v1/assets/download", {"asset_ids": asset_ids}, format="json")

    def archive(self, client, url) -> tuple[Any, zipfile.ZipFile]:
        response = client.get(url)
        assert response.status_code == 200, response.content
        # 生产环境（ASGI）必须是异步迭代器，否则 Django 会先把整个 zip 读进内存
        assert response.is_async
        return response, zipfile.ZipFile(io.BytesIO(consume(response)))

    def named(self, asset, **names):
        for file in asset.files.all():
            file.filename = names[file.role]
            file.save()
        return asset

    def test_zip_contains_originals_in_requested_order(self, auth_client, user):
        photo = self.named(library_asset(user, T0, write_files=True), original="IMG_0002.HEIC")
        live = self.named(
            library_asset(
                user, T0, type="live_photo", roles=("original", "live_video"), write_files=True
            ),
            original="IMG_0001.HEIC",
            live_video="IMG_0001.MOV",
        )
        # 同名文件
        twin = self.named(library_asset(user, T0, write_files=True), original="IMG_0002.HEIC")

        ticket = self.request(auth_client, [str(live.id), str(photo.id), str(twin.id)])
        assert ticket.status_code == 200
        assert ticket.json()["expires_in"] == 600
        response, archive = self.archive(auth_client, ticket.json()["url"])

        assert response["Content-Type"] == "application/zip"
        assert re.match(
            r'attachment; filename="PhotoNest-\d{8}-\d{6}\.zip"', response["Content-Disposition"]
        )
        assert response["X-Accel-Buffering"] == "no"
        assert archive.namelist() == [
            "IMG_0001.HEIC",
            "IMG_0001.MOV",
            "IMG_0002.HEIC",
            "IMG_0002 (2).HEIC",
        ]
        assert archive.testzip() is None
        for asset, name in ((photo, "IMG_0002.HEIC"), (twin, "IMG_0002 (2).HEIC")):
            blob = asset.files.get().blob
            assert hashlib.sha256(archive.read(name)).hexdigest() == blob.sha256
        # 文件时间为拍摄地当地时间（T0 + 8 小时）
        local = T0 + timedelta(hours=8)
        assert archive.getinfo("IMG_0002.HEIC").date_time[:5] == local.timetuple()[:5]

    def test_large_file_is_streamed_in_chunks(self, auth_client, user, settings):
        asset = library_asset(user, T0, write_files=True)
        blob = asset.files.get().blob
        path = storage.blob_path(blob.sha256, blob.ext)
        path.write_bytes(os.urandom(3 * 1024 * 1024 + 17))
        url = self.request(auth_client, [str(asset.id)]).json()["url"]
        response = auth_client.get(url)

        async def chunks() -> list[int]:
            return [len(chunk) async for chunk in response.streaming_content]

        sizes = async_to_sync(chunks)()
        assert sum(sizes) == len(consume(auth_client.get(url)))
        # 按 1MB 分块发送，没有一次读完
        assert len(sizes) >= 4
        assert max(sizes) <= 1024 * 1024 + 1024

    def test_foreign_or_trashed_rejects_whole_request(self, auth_client, user, other_user):
        mine = library_asset(user, T0, write_files=True)
        theirs = library_asset(other_user, T0, write_files=True)
        trashed = library_asset(user, T0, write_files=True, deleted_at=timezone.now())
        response = self.request(auth_client, [str(mine.id), str(theirs.id), str(trashed.id)])
        assert response.status_code == 404
        assert set(response.json()["error"]["details"]["asset_ids"]) == {
            str(theirs.id),
            str(trashed.id),
        }

    def test_link_is_bound_to_user_and_expires(self, auth_client, user, other_user):
        asset = library_asset(user, T0, write_files=True)
        url = self.request(auth_client, [str(asset.id)]).json()["url"]

        other = APIClient()
        other.force_authenticate(other_user)
        response = other.get(url)
        assert response.status_code == 404
        assert response["Content-Type"] == "application/json"
        assert APIClient().get(url).status_code in (401, 403)

        assert auth_client.get("/api/v1/assets/download/not-a-token").status_code == 404
        cache.clear()  # 过期
        assert auth_client.get(url).status_code == 404

    def test_assets_deleted_after_request_are_skipped(self, auth_client, user):
        a = self.named(library_asset(user, T0, write_files=True), original="A.HEIC")
        b = self.named(library_asset(user, T0, write_files=True), original="B.HEIC")
        url = self.request(auth_client, [str(a.id), str(b.id)]).json()["url"]
        auth_client.post(
            "/api/v1/assets/batch", {"action": "delete", "asset_ids": [str(b.id)]}, format="json"
        )
        _, archive = self.archive(auth_client, url)
        assert archive.namelist() == ["A.HEIC"]

    def test_empty_request(self, auth_client):
        assert self.request(auth_client, []).status_code == 400


# ---------------------------------------------------------------------------
# 隔离：每个接口，用户 B 访问用户 A 的照片返回 404（文档 03 第 5.2 节）
# ---------------------------------------------------------------------------


@pytest.mark.parametrize(
    ("method", "path", "body"),
    [
        ("get", "/api/v1/assets/{id}", None),
        ("patch", "/api/v1/assets/{id}", {"is_favorite": True}),
        ("get", "/api/v1/assets/{id}/files/original", None),
        ("get", "/api/v1/assets/{id}/download", None),
        ("post", "/api/v1/assets/batch", {"action": "favorite", "asset_ids": ["{id}"]}),
        ("post", "/api/v1/assets/batch", {"action": "delete", "asset_ids": ["{id}"]}),
    ],
)
def test_other_users_asset_is_404(auth_client, other_user, method, path, body):
    asset = library_asset(other_user, T0, write_files=True)
    url = path.format(id=asset.id)
    if body is not None:
        body = {k: ([str(asset.id)] if k == "asset_ids" else v) for k, v in body.items()}
    response = getattr(auth_client, method)(url, body, format="json")
    assert response.status_code == 404
    asset.refresh_from_db()
    assert asset.is_favorite is False
    assert asset.deleted_at is None


@pytest.mark.parametrize("path", ["/api/v1/assets", "/api/v1/assets/buckets"])
def test_other_users_assets_not_listed(auth_client, other_user, path):
    library_asset(other_user, T0)
    data = auth_client.get(path).json()
    assert data.get("results", data.get("buckets")) == []


@pytest.mark.parametrize(
    "path",
    [
        "/api/v1/assets",
        "/api/v1/assets/buckets",
        "/api/v1/assets/0193a3b0-0000-7000-8000-000000000000",
        "/api/v1/albums",
    ],
)
def test_requires_login(api_client, path):
    assert api_client.get(path).status_code == 401
