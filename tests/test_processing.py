"""媒体处理（文档 03 第 4 节）。使用 tests/media_samples.py 生成的真实文件。"""

import hashlib
import hmac
from datetime import UTC, datetime, timedelta, timezone

import pytest
from django.conf import settings
from rest_framework.test import APIClient

from apps.library.models import Asset, Derivative
from apps.library.signals import asset_ready
from apps.processing import media, pipeline
from apps.processing.tasks import process_asset

from .media_samples import ffprobe, make_asset, make_heic, make_jpeg, make_video

pytestmark = pytest.mark.django_db

IPHONE_TAGS = {
    "DateTimeOriginal": "2026:10:03 08:21:13",
    "OffsetTimeOriginal": "+08:00",
    "GPSLatitude": "18.2528",
    "GPSLatitudeRef": "N",
    "GPSLongitude": "109.5119",
    "GPSLongitudeRef": "E",
    "Make": "Apple",
    "Model": "iPhone 17 Pro",
    "LensModel": "iPhone 17 Pro back triple camera 6.765mm f/1.78",
}


def derived(path: str):
    return settings.DERIVED_ROOT / path


def webp_size(path) -> tuple[int, int]:
    data = derived(path).read_bytes()
    assert data[:4] == b"RIFF" and data[8:12] == b"WEBP"
    return media.image_size(derived(path))


# ---------------------------------------------------------------------------
# 照片
# ---------------------------------------------------------------------------


class TestPhoto:
    @pytest.fixture
    def asset(self, user, tmp_path):
        # 横拍 1200x800，Orientation=6：实际应竖着显示为 800x1200
        jpeg = make_jpeg(tmp_path / "IMG_0001.JPG", tags={**IPHONE_TAGS, "Orientation#": 6})
        asset = make_asset(user, "photo", {"original": jpeg})
        assert process_asset(str(asset.id)) == {
            "metadata": "done",
            "thumbs": "done",
            "live_video": "skipped",
        }
        asset.refresh_from_db()
        return asset

    def test_metadata(self, asset):
        assert asset.taken_at == datetime(2026, 10, 3, 0, 21, 13, tzinfo=UTC)
        assert asset.taken_tz_offset == 480
        assert str(asset.local_date) == "2026-10-03"
        assert asset.latitude == pytest.approx(18.2528)
        assert asset.longitude == pytest.approx(109.5119)
        assert (asset.camera_make, asset.camera_model) == ("Apple", "iPhone 17 Pro")
        assert asset.lens_model.startswith("iPhone 17 Pro back")
        assert (asset.width, asset.height) == (800, 1200)
        assert asset.exif["DateTimeOriginal"] == "2026:10:03 08:21:13"
        # 不保存文件系统信息（路径、权限等）
        assert "FileName" not in asset.exif
        assert "Directory" not in asset.exif

    def test_thumbnails(self, asset):
        derivatives = {d.kind: d for d in Derivative.objects.filter(blob_id=asset.primary_sha256)}
        assert set(derivatives) == {"thumb", "preview"}
        # 按方向转正，长边 360
        assert webp_size(derivatives["thumb"].path) == (240, 360)
        # 预览图长边 2048，但不放大
        assert webp_size(derivatives["preview"].path) == (800, 1200)
        assert (derivatives["thumb"].width, derivatives["thumb"].height) == (240, 360)

    def test_derived_files_have_no_metadata(self, asset):
        """缩略图会通过签名 URL 下发，不能带 GPS 等原始元数据。"""
        thumb = Derivative.objects.get(blob_id=asset.primary_sha256, kind="thumb")
        exif = media.read_exif(derived(thumb.path))
        assert not any(key.startswith("GPS") for key in exif)
        assert "Make" not in exif

    def test_thumbhash(self, asset):
        assert asset.thumbhash is not None
        assert 20 <= len(asset.thumbhash) <= 30

    def test_derived_path_layout(self, asset):
        thumb = Derivative.objects.get(blob_id=asset.primary_sha256, kind="thumb")
        sha = asset.primary_sha256
        name = hmac.new(b"test-derived-key", sha.encode(), hashlib.sha256).hexdigest()
        assert thumb.path == f"{name[:2]}/{name[2:4]}/{name}/thumb.webp"
        assert sha not in thumb.path  # URL 中不出现原文件哈希


def test_heic(user, tmp_path):
    heic = make_heic(tmp_path / "IMG_0002.HEIC", tags=IPHONE_TAGS)
    asset = make_asset(user, "photo", {"original": heic})
    assert process_asset(str(asset.id))["thumbs"] == "done"
    asset.refresh_from_db()
    assert (asset.width, asset.height) == (640, 480)
    assert asset.taken_tz_offset == 480
    thumb = Derivative.objects.get(blob_id=asset.primary_sha256, kind="thumb")
    assert webp_size(thumb.path) == (360, 270)


def test_edited_version_is_displayed(user, tmp_path):
    original = make_jpeg(tmp_path / "IMG_0003.JPG", 1200, 800)
    edited = make_jpeg(tmp_path / "IMG_E0003.JPG", 600, 600)  # 编辑时裁成了正方形
    asset = make_asset(user, "photo", {"original": original, "edited": edited})
    process_asset(str(asset.id))
    asset.refresh_from_db()
    assert (asset.width, asset.height) == (600, 600)
    edited_sha = asset.files.get(role="edited").blob_id
    assert Derivative.objects.filter(blob_id=edited_sha, kind="thumb").exists()


# ---------------------------------------------------------------------------
# 拍摄时间
# ---------------------------------------------------------------------------


class TestCaptureTime:
    def test_wall_clock_only_uses_client_instant(self, user, tmp_path):
        """照片只有当地时间、没有时区：用客户端上报的准确时刻推算时区。"""
        jpeg = make_jpeg(tmp_path / "a.jpg", tags={"DateTimeOriginal": "2026:10:03 08:21:13"})
        client_instant = datetime(2026, 10, 3, 0, 21, 14, tzinfo=UTC)  # 相差 1 秒
        asset = make_asset(user, "photo", {"original": jpeg}, client_instant, tz_offset=0)
        process_asset(str(asset.id), ["metadata"])
        asset.refresh_from_db()
        assert asset.taken_at == client_instant
        assert asset.taken_tz_offset == 480
        assert str(asset.local_date) == "2026-10-03"

    def test_wall_clock_only_without_client_time(self, user, tmp_path):
        """没有客户端时间（如网页上传）：按服务器时区（Asia/Shanghai）理解当地时间。"""
        jpeg = make_jpeg(tmp_path / "a.jpg", tags={"DateTimeOriginal": "2026:10:03 08:21:13"})
        asset = make_asset(user, "photo", {"original": jpeg})
        process_asset(str(asset.id), ["metadata"])
        asset.refresh_from_db()
        assert asset.taken_at == datetime(2026, 10, 3, 0, 21, 13, tzinfo=UTC)
        assert asset.taken_tz_offset == 480

    def test_no_exif_time_keeps_client_time(self, user, tmp_path):
        jpeg = make_jpeg(tmp_path / "a.jpg")
        client_instant = datetime(2025, 1, 1, 12, 0, tzinfo=UTC)
        asset = make_asset(user, "photo", {"original": jpeg}, client_instant, tz_offset=-300)
        process_asset(str(asset.id), ["metadata"])
        asset.refresh_from_db()
        assert asset.taken_at == client_instant
        assert asset.taken_tz_offset == -300


@pytest.mark.parametrize(
    ("value", "offset", "expected"),
    [
        ("2026:10:03 08:21:13", None, datetime(2026, 10, 3, 8, 21, 13)),
        (
            "2026:10:03 08:21:13",
            "+08:00",
            datetime(2026, 10, 3, 8, 21, 13, tzinfo=timezone(timedelta(hours=8))),
        ),
        (
            "2026:10:03 08:21:13.456-05:30",
            None,
            datetime(
                2026, 10, 3, 8, 21, 13, 456000, tzinfo=timezone(timedelta(hours=-5, minutes=-30))
            ),
        ),
        ("0000:00:00 00:00:00", None, None),
        ("not a date", None, None),
    ],
)
def test_parse_exif_datetime(value, offset, expected):
    assert media.parse_exif_datetime(value, offset=offset) == expected


# ---------------------------------------------------------------------------
# Live Photo 与视频
# ---------------------------------------------------------------------------


class TestLivePhoto:
    def make(self, user, tmp_path, hdr=False):
        heic = make_heic(tmp_path / "IMG_1234.HEIC", tags=IPHONE_TAGS)
        mov = make_video(
            tmp_path / "IMG_1234.MOV",
            codec="libx265",
            hdr=hdr,
            width=480,
            height=360,
            tags={"Keys:ContentIdentifier": "5B1A1D52-0F43-4E0A-9C2B-AB12CD34EF56"},
        )
        asset = make_asset(user, "live_photo", {"original": heic, "live_video": mov})
        results = process_asset(str(asset.id))
        asset.refresh_from_db()
        return asset, results

    def live_mp4(self, asset):
        live_sha = asset.files.get(role="live_video").blob_id
        return derived(Derivative.objects.get(blob_id=live_sha, kind="live_mp4").path)

    def test_transcoded_for_browsers(self, user, tmp_path):
        asset, results = self.make(user, tmp_path)
        assert results == {"metadata": "done", "thumbs": "done", "live_video": "done"}
        assert asset.duration_ms == pytest.approx(2000, abs=100)
        assert asset.subtypes == ["live"]

        mp4 = self.live_mp4(asset)
        streams = ffprobe(mp4)["streams"]
        assert [s["codec_type"] for s in streams] == ["video"]  # 去掉了音轨
        assert streams[0]["codec_name"] == "h264"
        data = mp4.read_bytes()
        # faststart：moov 在 mdat 之前，浏览器不用下载完就能开始播放
        assert data.index(b"moov") < data.index(b"mdat")

    def test_hdr_is_tone_mapped(self, user, tmp_path):
        asset, results = self.make(user, tmp_path, hdr=True)
        assert results["live_video"] == "done"
        video = ffprobe(self.live_mp4(asset))["streams"][0]
        assert video["codec_name"] == "h264"
        assert video.get("color_transfer") == "bt709"
        assert video["pix_fmt"] == "yuv420p"


class TestVideo:
    def test_poster_duration_and_rotation(self, user, tmp_path):
        mov = make_video(
            tmp_path / "IMG_2000.MOV",
            seconds=3,
            width=640,
            height=360,
            rotate=90,
            tags={
                "Keys:CreationDate": "2026:10:03 08:21:13+08:00",
                "Keys:GPSCoordinates#": "18.2528 109.5119 5",
            },
        )
        asset = make_asset(user, "video", {"original": mov})
        assert process_asset(str(asset.id))["thumbs"] == "done"
        asset.refresh_from_db()

        assert (asset.width, asset.height) == (360, 640)
        assert asset.duration_ms == pytest.approx(3000, abs=100)
        assert asset.taken_at == datetime(2026, 10, 3, 0, 21, 13, tzinfo=UTC)
        assert asset.taken_tz_offset == 480
        assert asset.latitude == pytest.approx(18.2528)
        thumb = Derivative.objects.get(blob_id=asset.primary_sha256, kind="thumb")
        assert webp_size(thumb.path) == (203, 360)  # 360 × 360/640 = 202.5，libvips 四舍五入


# ---------------------------------------------------------------------------
# 子类型
# ---------------------------------------------------------------------------


@pytest.mark.parametrize(
    ("exif", "expected"),
    [
        ({}, set()),
        ({"CustomRendered": 0}, set()),
        ({"CustomRendered": 2}, {"hdr"}),
        ({"CustomRendered": 3}, {"hdr"}),
        ({"CustomRendered": 4}, set()),  # HDR 照片保留的普通原图
        ({"CustomRendered": 6}, {"panorama"}),
        ({"CustomRendered": 7}, {"portrait", "hdr"}),
        ({"CustomRendered": 8}, {"portrait"}),
        ({"CustomRendered": "6"}, {"panorama"}),
        ({"HDRImageType": 3}, {"hdr"}),
        ({"HDRImageType": 4}, set()),
        ({"UserComment": "Screenshot"}, {"screenshot"}),
        ({"UserComment": "Shot on a sunny day"}, set()),
        ({"ProjectionType": "equirectangular"}, {"panorama"}),
        ({"ProjectionType": "cylindrical"}, {"panorama"}),
    ],
)
def test_detect_subtypes(exif, expected):
    assert media.detect_subtypes(exif) == expected


@pytest.mark.parametrize(("fps", "slomo"), [(30, False), (60, False), (120, True), (240, True)])
def test_detect_slomo_by_frame_rate(fps, slomo):
    info = media.VideoInfo(
        width=1920, height=1080, duration_ms=1000, codec="hevc", color_transfer="",
        has_audio=True, frame_rate=float(fps),
    )  # fmt: skip
    assert ("slomo" in media.detect_subtypes({}, info)) is slomo


def test_burst_uuid():
    assert media.burst_uuid({"BurstUUID": "8F2B0C3A-1D4E"}) == "8F2B0C3A-1D4E"
    assert media.burst_uuid({}) is None


class TestSubtypes:
    @pytest.mark.parametrize(
        ("tags", "expected"),
        [
            ({"CustomRendered#": 6}, ["panorama"]),
            ({"CustomRendered#": 7}, ["hdr", "portrait"]),
            ({"UserComment": "Screenshot"}, ["screenshot"]),
            ({"XMP-GPano:ProjectionType": "equirectangular"}, ["panorama"]),
            (IPHONE_TAGS, []),
        ],
    )
    def test_detected_from_photo(self, user, tmp_path, tags, expected):
        jpeg = make_jpeg(tmp_path / "IMG_3000.JPG", 400, 300, tags=tags)
        asset = make_asset(user, "photo", {"original": jpeg})
        process_asset(str(asset.id))
        asset.refresh_from_db()
        assert asset.subtypes == expected

    def test_merged_with_client_values(self, user, tmp_path):
        """客户端上报的保留，加上检测出的，按固定顺序排列；重跑不重复。"""
        jpeg = make_jpeg(tmp_path / "IMG_3001.JPG", 400, 300, tags={"CustomRendered#": 6})
        asset = make_asset(user, "photo", {"original": jpeg})
        Asset.objects.filter(id=asset.id).update(subtypes=["burst", "hdr"], burst_id="B-1")
        process_asset(str(asset.id))
        process_asset(str(asset.id), ["metadata"])
        asset.refresh_from_db()
        assert asset.subtypes == ["panorama", "hdr", "burst"]
        assert asset.burst_id == "B-1"

    def test_slomo_video(self, user, tmp_path):
        mov = make_video(tmp_path / "IMG_3002.MOV", seconds=1, fps=120)
        asset = make_asset(user, "video", {"original": mov})
        process_asset(str(asset.id))
        asset.refresh_from_db()
        assert asset.subtypes == ["slomo"]

    def test_normal_video(self, user, tmp_path):
        mov = make_video(tmp_path / "IMG_3003.MOV", seconds=1)
        asset = make_asset(user, "video", {"original": mov})
        process_asset(str(asset.id))
        asset.refresh_from_db()
        assert asset.subtypes == []


# ---------------------------------------------------------------------------
# 编排
# ---------------------------------------------------------------------------


def test_derivatives_shared_between_users(user, other_user, tmp_path):
    """两个用户的相同文件只生成一次派生文件。"""
    jpeg = make_jpeg(tmp_path / "same.jpg")
    first = make_asset(user, "photo", {"original": jpeg})
    process_asset(str(first.id))
    thumb = Derivative.objects.get(blob_id=first.primary_sha256, kind="thumb")
    mtime = derived(thumb.path).stat().st_mtime_ns

    second = make_asset(other_user, "photo", {"original": jpeg})
    assert process_asset(str(second.id))["thumbs"] == "done"
    second.refresh_from_db()
    assert derived(thumb.path).stat().st_mtime_ns == mtime
    assert Derivative.objects.count() == 2
    assert second.thumbhash is not None


def test_failure_is_recorded_and_isolated(user, tmp_path):
    broken = tmp_path / "broken.jpg"
    broken.write_bytes(b"\xff\xd8 this is not really a jpeg")
    asset = make_asset(user, "photo", {"original": broken})

    received = []
    asset_ready.connect(lambda **kw: received.append(kw), weak=False, dispatch_uid="t-fail")
    try:
        results = process_asset(str(asset.id))
    finally:
        asset_ready.disconnect(dispatch_uid="t-fail")

    assert results["thumbs"] == "failed"
    asset.refresh_from_db()
    assert asset.processing["thumbs"] == "failed"
    assert asset.processing["errors"]["thumbs"]
    assert received == []


def test_asset_ready_signal(user, tmp_path):
    asset = make_asset(user, "photo", {"original": make_jpeg(tmp_path / "a.jpg")})
    received = []
    asset_ready.connect(lambda **kw: received.append(kw["asset"].id), weak=False, dispatch_uid="t")
    try:
        process_asset(str(asset.id))
    finally:
        asset_ready.disconnect(dispatch_uid="t")
    assert received == [asset.id]


def test_rerun_single_step_keeps_other_status(user, tmp_path):
    asset = make_asset(user, "photo", {"original": make_jpeg(tmp_path / "a.jpg")})
    process_asset(str(asset.id))
    assert process_asset(str(asset.id), [pipeline.STEP_THUMBS]) == {"thumbs": "done"}
    asset.refresh_from_db()
    assert asset.processing["metadata"] == "done"
    assert "errors" not in asset.processing


def test_rerun_metadata_keeps_manual_corrections(user, tmp_path):
    """用户手动修正过的拍摄时间、位置，重跑元数据时不被 EXIF 覆盖。"""
    from apps.library.services import update_asset

    jpeg = make_jpeg(tmp_path / "IMG_0009.JPG", 400, 300, tags=IPHONE_TAGS)
    asset = make_asset(user, "photo", {"original": jpeg})
    process_asset(str(asset.id))
    asset.refresh_from_db()
    corrected = datetime(2020, 5, 1, 12, 0, tzinfo=timezone(timedelta(hours=-4)))
    update_asset(asset, {"taken_at": corrected, "location": None})

    process_asset(str(asset.id), [pipeline.STEP_METADATA])
    asset.refresh_from_db()
    assert asset.taken_at == corrected
    assert asset.taken_tz_offset == -240
    assert str(asset.local_date) == "2020-05-01"
    assert (asset.latitude, asset.longitude) == (None, None)
    assert asset.camera_model == "iPhone 17 Pro"  # 其他字段照常更新


def test_upload_complete_triggers_processing(user, tmp_path, django_capture_on_commit_callbacks):
    client = APIClient()
    client.force_authenticate(user)
    data = make_jpeg(tmp_path / "IMG_9000.JPG", tags=IPHONE_TAGS).read_bytes()
    body = {
        "type": "photo",
        "files": [
            {
                "role": "original",
                "sha256": hashlib.sha256(data).hexdigest(),
                "size": len(data),
                "filename": "IMG_9000.JPG",
            }
        ],
    }
    session = client.post("/api/v1/uploads", body, format="json").json()
    chunk = session["chunk_size"]
    for i in range(session["files"][0]["total_chunks"]):
        client.put(
            f"/api/v1/uploads/{session['id']}/files/original/chunks/{i}",
            data=data[i * chunk : (i + 1) * chunk],
            content_type="application/octet-stream",
        )
    with django_capture_on_commit_callbacks(execute=True):
        asset_id = client.post(f"/api/v1/uploads/{session['id']}/complete").json()["asset_id"]

    asset = Asset.objects.get(id=asset_id)
    assert asset.processing["metadata"] == "done"
    assert asset.processing["thumbs"] == "done"
    assert asset.taken_tz_offset == 480
