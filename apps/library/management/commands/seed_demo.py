"""生成演示照片：本地开发看效果、端到端测试（deploy/docker-compose.e2e.yml）用。

    python manage.py seed_demo --username demo --password demo-password --photos 300

照片走真实的媒体处理流程（缩略图、ThumbHash、Live 视频转码），需要 libvips、ExifTool、FFmpeg。
拍摄时间分布在最近若干个月，有的月份多、有的月份少、有的月份没有，宽高比各不相同，
用来检验时间线的布局与按月加载。同样的参数生成同样的照片。
"""

from __future__ import annotations

import hashlib
import random
import subprocess
import tempfile
from datetime import UTC, datetime, timedelta
from pathlib import Path
from typing import Any

import pyvips
from django.conf import settings
from django.core.management.base import BaseCommand, CommandParser
from exiftool import ExifToolHelper

from apps.accounts.models import User
from apps.core import storage
from apps.library.models import Asset, AssetFile, AssetType, Blob
from apps.processing import pipeline

# 宽高比及其出现的权重：横拍、竖拍最多，偶尔有方图、16:9、全景
ASPECTS = [(4 / 3, 40), (3 / 4, 35), (1.0, 8), (16 / 9, 8), (9 / 16, 6), (3.0, 3)]
LONG_EDGE = 1200
TZ_OFFSET_MINUTES = 480  # 东八区

# 写进照片的 EXIF：三颗镜头（焦距、光圈与 iPhone 一致），详情侧栏据此显示拍摄参数
LENSES = [
    ("iPhone 16 Pro back triple camera 6.765mm f/1.78", 6.765, 24, 1.78),
    ("iPhone 16 Pro back triple camera 2.22mm f/2.2", 2.22, 13, 2.2),
    ("iPhone 16 Pro back triple camera 15.66mm f/2.8", 15.66, 120, 2.8),
]
# 约六成照片带位置
PLACES = [(31.2304, 121.4737), (30.2590, 120.1300), (39.9087, 116.3975), (35.0116, 135.7681)]


class Command(BaseCommand):
    help = "生成演示照片（开发、端到端测试用）"

    def add_arguments(self, parser: CommandParser) -> None:
        parser.add_argument("--username", default="demo")
        parser.add_argument("--password", required=True)
        parser.add_argument("--photos", type=int, default=300)
        parser.add_argument("--months", type=int, default=36, help="分布在最近多少个月")
        parser.add_argument("--videos", type=int, default=3)
        parser.add_argument("--live", type=int, default=3, help="Live Photo 数量")
        parser.add_argument("--seed", type=int, default=1)
        parser.add_argument(
            "--now",
            default="2026-11-30T12:00:00+08:00",
            help="以这个时间为“现在”往前分布，固定下来测试才可复现",
        )

    def handle(self, *args: Any, **options: Any) -> None:
        rng = random.Random(options["seed"])  # noqa: S311  演示数据，不涉及安全
        user, _ = User.objects.get_or_create(
            username=options["username"], defaults={"display_name": "演示用户"}
        )
        user.set_password(options["password"])
        user.save()
        if Asset.objects.filter(owner=user).exists():
            self.stdout.write(f"{user.username} 已有照片，跳过生成")
            return

        now = datetime.fromisoformat(options["now"]).astimezone(UTC)
        times = self._capture_times(rng, now, options["months"], options["photos"])
        # -n：按数值写入（曝光时间 0.008、纬度 31.23），不经 ExifTool 的显示格式转换
        self.exiftool = ExifToolHelper(common_args=["-n"])
        with self.exiftool, tempfile.TemporaryDirectory() as tmp:
            work = Path(tmp)
            for index, taken in enumerate(times):
                path = self._photo(rng, work / f"IMG_{index:04d}.JPG")
                self._write_exif(path, taken, rng)
                self._create(user, AssetType.PHOTO, {"original": path}, taken, rng)
            for index in range(options["videos"]):
                path = work / f"MOV_{index:04d}.MOV"
                _video(path, seconds=3 + index * 7, width=640, height=360)
                self._create(user, AssetType.VIDEO, {"original": path}, rng.choice(times), rng)
            for index in range(options["live"]):
                photo = self._photo(rng, work / f"LIVE_{index:04d}.JPG", aspect=3 / 4)
                video = work / f"LIVE_{index:04d}.MOV"
                _video(video, seconds=2, width=360, height=480)
                files = {"original": photo, "live_video": video}
                self._create(user, AssetType.LIVE_PHOTO, files, rng.choice(times), rng)
        total = Asset.objects.filter(owner=user).count()
        self.stdout.write(self.style.SUCCESS(f"为 {user.username} 生成了 {total} 张照片"))

    def _capture_times(
        self, rng: random.Random, now: datetime, months: int, count: int
    ) -> list[datetime]:
        """每个月一个权重：约 1/6 的月份没有照片，个别月份（旅行）很多。"""
        weights = []
        for _ in range(months):
            r = rng.random()
            weights.append(0.0 if r < 0.15 else 8.0 if r > 0.92 else rng.uniform(0.5, 2))
        span = timedelta(days=30)
        times = []
        for _ in range(count):
            month = rng.choices(range(months), weights=weights)[0]
            times.append(now - span * month - span * rng.random())
        return sorted(times, reverse=True)

    def _photo(self, rng: random.Random, path: Path, aspect: float | None = None) -> Path:
        if aspect is None:
            aspect = rng.choices([a for a, _ in ASPECTS], weights=[w for _, w in ASPECTS])[0]
        width, height = (
            (LONG_EDGE, round(LONG_EDGE / aspect))
            if aspect >= 1
            else (round(LONG_EDGE * aspect), LONG_EDGE)
        )
        # 两种随机颜色的斜向渐变，每张照片看起来都不一样，ThumbHash 也不会是纯色
        start = [rng.randint(0, 255) for _ in range(3)]
        end = [rng.randint(0, 255) for _ in range(3)]
        xyz = pyvips.Image.xyz(width, height)
        t = (xyz[0] / width + xyz[1] / height) / 2
        bands = [t * (e - s) + s for s, e in zip(start, end, strict=True)]
        image = bands[0].bandjoin(bands[1:]).cast("uchar").copy(interpretation="srgb")
        image.jpegsave(str(path), Q=80)
        return path

    def _write_exif(self, path: Path, taken: datetime, rng: random.Random) -> None:
        lens, focal, focal35, aperture = rng.choice(LENSES)
        local = taken + timedelta(minutes=TZ_OFFSET_MINUTES)
        tags = {
            "Make": "Apple",
            "Model": "iPhone 16 Pro",
            "LensModel": lens,
            "FocalLength": focal,
            "FocalLengthIn35mmFormat": focal35,
            "FNumber": aperture,
            "ExposureTime": 1 / rng.choice([30, 60, 120, 250, 500, 1000, 2000]),
            "ISO": rng.choice([50, 64, 80, 100, 200, 400, 800, 1600]),
            "DateTimeOriginal": local.strftime("%Y:%m:%d %H:%M:%S"),
            "OffsetTimeOriginal": "+08:00",
        }
        if rng.random() < 0.6:
            lat, lon = rng.choice(PLACES)
            tags |= {
                "GPSLatitude": round(lat + rng.uniform(-0.02, 0.02), 6),
                "GPSLatitudeRef": "N",
                "GPSLongitude": round(lon + rng.uniform(-0.02, 0.02), 6),
                "GPSLongitudeRef": "E",
            }
        args = [f"-{name}={value}" for name, value in tags.items()]
        self.exiftool.execute("-overwrite_original", *args, str(path))
        if self.exiftool.last_stderr and "Warning" in self.exiftool.last_stderr:
            raise RuntimeError(f"exiftool: {self.exiftool.last_stderr.strip()}")

    def _create(
        self,
        user: User,
        asset_type: str,
        files: dict[str, Path],
        taken: datetime,
        rng: random.Random,
    ) -> None:
        blobs = {role: _store(path) for role, path in files.items()}
        local = taken + timedelta(minutes=TZ_OFFSET_MINUTES)
        asset = Asset.objects.create(
            owner=user,
            type=asset_type,
            primary_sha256=blobs["original"].sha256,
            original_filename=files["original"].name,
            taken_at=taken,
            taken_tz_offset=TZ_OFFSET_MINUTES,
            local_date=local.date(),
            is_favorite=rng.random() < 0.05,
            subtypes=["live"] if asset_type == AssetType.LIVE_PHOTO else [],
        )
        for role, blob in blobs.items():
            AssetFile.objects.create(asset=asset, role=role, blob=blob, filename=files[role].name)
        results = pipeline.process_asset(str(asset.id))
        failed = {step: status for step, status in results.items() if status == pipeline.FAILED}
        if failed:
            asset.refresh_from_db()
            raise RuntimeError(f"{files['original'].name} 处理失败：{asset.processing}")


def _store(path: Path) -> Blob:
    data = path.read_bytes()
    sha = hashlib.sha256(data).hexdigest()
    ext = storage.normalize_ext(path.name)
    storage.store_blob([path], sha, len(data), ext)
    blob, _ = Blob.objects.get_or_create(sha256=sha, defaults={"size": len(data), "ext": ext})
    return blob


def _video(path: Path, seconds: float, width: int, height: int) -> None:
    subprocess.run(  # noqa: S603
        [
            settings.FFMPEG_BIN, "-nostdin", "-v", "error", "-y",
            "-f", "lavfi", "-i", f"testsrc2=size={width}x{height}:rate=30:duration={seconds}",
            "-c:v", "libx264", "-pix_fmt", "yuv420p", str(path),
        ],
        check=True,
        capture_output=True,
    )  # fmt: skip
