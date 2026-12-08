"""生成测试用的真实媒体文件（只在测试容器中运行，依赖 libvips、FFmpeg、ExifTool）。"""

import hashlib
import subprocess
from collections.abc import Mapping
from datetime import datetime
from pathlib import Path

import pyvips
from django.utils import timezone

from apps.accounts.models import User
from apps.core import storage
from apps.library.models import Asset, AssetFile, Blob


def exiftool_write(path: Path, tags: Mapping[str, object]) -> None:
    """写元数据，例如 {"DateTimeOriginal": "2026:10:03 08:21:13", "Keys:CreationDate": ...}。

    标签名后加 # 表示写数值、不经 ExifTool 的显示格式转换（如 "Orientation#": 6）。
    """
    args = [f"-{name}={value}" for name, value in tags.items()]
    result = subprocess.run(  # noqa: S603
        ["exiftool", "-overwrite_original", *args, str(path)],  # noqa: S607
        check=True,
        capture_output=True,
        text=True,
    )
    # ExifTool 遇到写不进去的标签只给警告、退出码仍为 0，样本会悄悄缺数据
    if "Warning" in result.stderr:
        raise RuntimeError(f"exiftool: {result.stderr.strip()}")


def gradient(width: int, height: int) -> pyvips.Image:
    """有明显颜色变化的图，ThumbHash 不会退化成纯色。"""
    xyz = pyvips.Image.xyz(width, height)
    red = xyz[0] * (255 / width)
    green = xyz[1] * (255 / height)
    blue = (xyz[0] + xyz[1]) * (255 / (width + height))
    return red.bandjoin([green, blue]).cast("uchar").copy(interpretation="srgb")


def make_jpeg(
    path: Path, width: int = 1200, height: int = 800, tags: Mapping[str, object] | None = None
) -> Path:
    gradient(width, height).jpegsave(str(path), Q=85)
    if tags:
        exiftool_write(path, tags)
    return path


def make_heic(
    path: Path, width: int = 640, height: int = 480, tags: Mapping[str, object] | None = None
) -> Path:
    # 测试镜像装有 libheif 的 x265 编码插件
    gradient(width, height).heifsave(str(path), Q=80, compression="hevc")
    if tags:
        exiftool_write(path, tags)
    return path


def make_video(
    path: Path,
    seconds: float = 2.0,
    width: int = 320,
    height: int = 240,
    codec: str = "libx264",
    hdr: bool = False,
    rotate: int = 0,
    tags: Mapping[str, object] | None = None,
    fps: int = 30,
) -> Path:
    """带音轨的测试视频。hdr=True 时生成 10 位 HEVC + HLG（模拟 iPhone 的 HDR 视频）。"""
    cmd = [
        "ffmpeg", "-nostdin", "-v", "error", "-y",
        "-f", "lavfi", "-i", f"testsrc2=size={width}x{height}:rate={fps}:duration={seconds}",
        "-f", "lavfi", "-i", f"sine=frequency=440:duration={seconds}",
        "-c:a", "aac", "-shortest",
    ]  # fmt: skip
    if hdr:
        cmd += [
            "-c:v", "libx265", "-pix_fmt", "yuv420p10le", "-tag:v", "hvc1",
            "-x265-params",
            "log-level=error:colorprim=bt2020:transfer=arib-std-b67:colormatrix=bt2020nc",
            "-color_primaries", "bt2020", "-color_trc", "arib-std-b67", "-colorspace", "bt2020nc",
        ]  # fmt: skip
    else:
        cmd += ["-c:v", codec, "-pix_fmt", "yuv420p"]
        if codec == "libx265":
            cmd += ["-tag:v", "hvc1", "-x265-params", "log-level=error"]
    subprocess.run([*cmd, str(path)], check=True, capture_output=True)  # noqa: S603
    # 旋转写在视频轨的显示矩阵里（与 iPhone 一致）。FFmpeg 7 起 -metadata rotate= 已不再生效，
    # 改用 ExifTool 写 Rotation。
    tags = {**(tags or {}), **({"Rotation": rotate} if rotate else {})}
    if tags:
        exiftool_write(path, tags)
    return path


def ffprobe(path: Path) -> dict:
    import json

    result = subprocess.run(  # noqa: S603
        ["ffprobe", "-v", "error", "-print_format", "json", "-show_streams", str(path)],  # noqa: S607
        check=True,
        capture_output=True,
    )
    return json.loads(result.stdout)


def make_asset(
    user: User,
    asset_type: str,
    files: dict[str, Path],
    taken_at: datetime | None = None,
    tz_offset: int | None = None,
) -> Asset:
    """绕过上传接口，直接把文件存入 originals 并建 Asset（模拟上传完成后的状态）。"""
    blobs = {}
    for role, path in files.items():
        data = path.read_bytes()
        sha = hashlib.sha256(data).hexdigest()
        ext = storage.normalize_ext(path.name)
        storage.store_blob([path], sha, len(data), ext)
        blobs[role], _ = Blob.objects.get_or_create(
            sha256=sha, defaults={"size": len(data), "ext": ext}
        )
    taken = taken_at or timezone.now()
    asset = Asset.objects.create(
        owner=user,
        type=asset_type,
        primary_sha256=blobs["original"].sha256,
        original_filename=files["original"].name,
        taken_at=taken,
        taken_tz_offset=tz_offset,
        local_date=timezone.localdate(taken),
    )
    for role, blob in blobs.items():
        AssetFile.objects.create(asset=asset, role=role, blob=blob, filename=files[role].name)
    return asset
