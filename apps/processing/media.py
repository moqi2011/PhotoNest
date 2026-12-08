"""媒体工具：读取元数据、生成缩略图、视频抽帧与转码（文档 03 第 4 节）。

只处理文件，不访问数据库；与 Asset 相关的逻辑在 pipeline.py。
外部依赖：ExifTool（PyExifTool 常驻进程）、libvips（系统库）、FFmpeg。
HEIC 解码依赖 libheif 的 libde265 插件，见 deploy/Dockerfile。
"""

from __future__ import annotations

import json
import logging
import os
import re
import subprocess
import threading
import uuid
from dataclasses import dataclass, field
from datetime import UTC, datetime, timedelta, timezone
from pathlib import Path
from typing import Any

import pyvips
from django.conf import settings
from exiftool import ExifToolHelper

from .thumbhash import rgba_to_thumbhash

logger = logging.getLogger(__name__)

# ---------------------------------------------------------------------------
# ExifTool
# ---------------------------------------------------------------------------

_exiftool: ExifToolHelper | None = None
_exiftool_lock = threading.Lock()

# 不保存到数据库的分组：文件系统信息与 ExifTool 自身信息
_EXCLUDED_GROUPS = ("--File:all", "--System:all", "--ExifTool:all")


def _exiftool_helper() -> ExifToolHelper:
    """每个 worker 进程一个常驻 ExifTool 进程，避免每张照片都启动一次 Perl。"""
    global _exiftool
    if _exiftool is None or not _exiftool.running:
        _exiftool = ExifToolHelper(common_args=["-n"])
    return _exiftool


def read_exif(path: Path) -> dict[str, Any]:
    """完整元数据（数值形式，不带分组前缀），用于存入 Asset.exif。"""
    with _exiftool_lock:
        result = _exiftool_helper().execute_json(*_EXCLUDED_GROUPS, str(path))
    data = dict(result[0]) if result else {}
    data.pop("SourceFile", None)
    return data


def extract_embedded_preview(path: Path) -> bytes | None:
    """RAW 等 libvips 读不了的格式：取文件内嵌的 JPEG 预览。"""
    for tag in ("JpgFromRaw", "PreviewImage", "ThumbnailImage"):
        with _exiftool_lock:
            data = _exiftool_helper().execute("-b", f"-{tag}", str(path), raw_bytes=True)
        if data:
            return data
    return None


# ---------------------------------------------------------------------------
# 元数据解析
# ---------------------------------------------------------------------------

_EXIF_DT = re.compile(
    r"^(\d{4}):(\d{2}):(\d{2})[ T](\d{2}):(\d{2}):(\d{2})(?:\.(\d+))?\s*(Z|[+-]\d{2}:?\d{2})?$"
)


def parse_exif_datetime(value: Any, subsec: Any = None, offset: Any = None) -> datetime | None:
    """解析 "2026:10:03 08:21:13[.123][+08:00]"；无时区信息时返回不带时区的 datetime。"""
    if not isinstance(value, str):
        return None
    m = _EXIF_DT.match(value.strip())
    if not m:
        return None
    year, month, day, hour, minute, second = (int(g) for g in m.groups()[:6])
    if year == 0:  # QuickTime 未设置时为 0000:00:00 00:00:00
        return None
    frac = m.group(7) or (str(subsec) if subsec not in (None, "") else "")
    microsecond = int((frac + "000000")[:6]) if frac.isdigit() else 0
    try:
        dt = datetime(year, month, day, hour, minute, second, microsecond)
    except ValueError:
        return None
    tz_text = m.group(8) or (offset if isinstance(offset, str) else None)
    tz = _parse_offset(tz_text) if tz_text else None
    return dt.replace(tzinfo=tz) if tz else dt


def _parse_offset(text: str) -> timezone | None:
    text = text.strip()
    if text == "Z":
        return UTC
    m = re.match(r"^([+-])(\d{2}):?(\d{2})$", text)
    if not m:
        return None
    minutes = int(m.group(2)) * 60 + int(m.group(3))
    return timezone(timedelta(minutes=minutes if m.group(1) == "+" else -minutes))


@dataclass
class CaptureTime:
    """拍摄时间。wall_clock 为拍摄地当地时间（可能没有时区）；utc 为确定的时刻（可能未知）。"""

    wall_clock: datetime | None = None
    utc: datetime | None = None

    @property
    def is_known(self) -> bool:
        return self.wall_clock is not None or self.utc is not None


def capture_time(exif: dict[str, Any]) -> CaptureTime:
    """照片：DateTimeOriginal + OffsetTimeOriginal；视频：Apple 的 CreationDate（带时区），
    其次 QuickTime CreateDate（按规范为 UTC）。"""
    dto = parse_exif_datetime(
        exif.get("DateTimeOriginal"), exif.get("SubSecTimeOriginal"), exif.get("OffsetTimeOriginal")
    )
    if dto is not None:
        return CaptureTime(wall_clock=dto, utc=dto if dto.tzinfo else None)

    creation = parse_exif_datetime(exif.get("CreationDate"))
    if creation is not None and creation.tzinfo:
        return CaptureTime(wall_clock=creation, utc=creation)

    create = parse_exif_datetime(exif.get("CreateDate"))
    if create is not None and create.tzinfo is None and _is_quicktime(exif):
        return CaptureTime(utc=create.replace(tzinfo=UTC))
    if create is not None:
        return CaptureTime(wall_clock=create, utc=create if create.tzinfo else None)
    return CaptureTime()


def _is_quicktime(exif: dict[str, Any]) -> bool:
    return str(exif.get("MIMEType", "")).startswith("video/") or "MajorBrand" in exif


def gps_position(exif: dict[str, Any]) -> tuple[float, float] | None:
    """WGS-84 十进制度。照片用 GPSPosition，Apple 视频用 GPSCoordinates（"纬度 经度 高度"）。"""
    for tag in ("GPSPosition", "GPSCoordinates"):
        value = exif.get(tag)
        if isinstance(value, str):
            parts = value.replace(",", " ").split()
            try:
                lat, lon = float(parts[0]), float(parts[1])
            except (IndexError, ValueError):
                continue
            if -90 <= lat <= 90 and -180 <= lon <= 180 and (lat, lon) != (0.0, 0.0):
                return lat, lon
    raw_lat, raw_lon = exif.get("GPSLatitude"), exif.get("GPSLongitude")
    if isinstance(raw_lat, (int, float)) and isinstance(raw_lon, (int, float)):
        lat, lon = float(raw_lat), float(raw_lon)
        if exif.get("GPSLatitudeRef") in ("S", "South"):
            lat = -abs(lat)
        if exif.get("GPSLongitudeRef") in ("W", "West"):
            lon = -abs(lon)
        if (lat, lon) != (0.0, 0.0):
            return lat, lon
    return None


def content_identifier(exif: dict[str, Any]) -> str | None:
    """Live Photo 两个文件共有的 Content Identifier。

    图片中在 Apple MakerNote，视频中在 QuickTime Keys。
    """
    value = exif.get("ContentIdentifier")
    return str(value) if value else None


# EXIF CustomRendered 中 Apple 使用的取值（ExifTool 的 Exif.pm）。
# 4 是 HDR 照片保留的普通原图，不算 HDR
_CUSTOM_RENDERED_SUBTYPES = {
    2: ("hdr",),
    3: ("hdr",),
    6: ("panorama",),
    7: ("portrait", "hdr"),
    8: ("portrait",),
}
_APPLE_HDR_IMAGE = 3  # Apple MakerNote HDRImageType：3 = HDR 合成图，4 = 原图
_PANORAMA_PROJECTIONS = {"equirectangular", "cylindrical"}  # XMP-GPano（安卓、全景相机）
SLOMO_MIN_FPS = 100.0


def _int_tag(exif: dict[str, Any], name: str) -> int | None:
    value = exif.get(name)
    if isinstance(value, bool):
        return None
    if isinstance(value, (int, float)):
        return int(value)
    if isinstance(value, str) and value.strip().lstrip("-").isdigit():
        return int(value)
    return None


def detect_subtypes(exif: dict[str, Any], video: VideoInfo | None = None) -> set[str]:
    """从文件本身能判断出的子类型（read_exif 的数值输出）。

    只能补充客户端上报的值：延时摄影、电影效果、录屏、空间视频等文件中没有可靠标记，靠客户端上报。
    """
    found: set[str] = set()
    found.update(_CUSTOM_RENDERED_SUBTYPES.get(_int_tag(exif, "CustomRendered") or 0, ()))
    if _int_tag(exif, "HDRImageType") == _APPLE_HDR_IMAGE:
        found.add("hdr")
    # iOS 截屏的 EXIF UserComment 是 "Screenshot"
    if str(exif.get("UserComment", "")).strip().lower() == "screenshot":
        found.add("screenshot")
    if str(exif.get("ProjectionType", "")).strip().lower() in _PANORAMA_PROJECTIONS:
        found.add("panorama")
    if video is not None and video.frame_rate is not None and video.frame_rate >= SLOMO_MIN_FPS:
        found.add("slomo")
    return found


def burst_uuid(exif: dict[str, Any]) -> str | None:
    """iPhone 连拍照片共有的 BurstUUID（Apple MakerNote）。"""
    value = exif.get("BurstUUID")
    return str(value)[:255] if value else None


def text_tag(exif: dict[str, Any], tag: str, max_length: int) -> str:
    value = exif.get(tag)
    return str(value).strip()[:max_length] if value not in (None, "") else ""


# ---------------------------------------------------------------------------
# 图片
# ---------------------------------------------------------------------------


def load_image(path: Path) -> pyvips.Image:
    """按 EXIF 方向转正后的图片。libvips 读不了时（部分 RAW）退回内嵌预览。"""
    try:
        image = pyvips.Image.new_from_file(str(path), access="sequential")
    except pyvips.Error:
        preview = extract_embedded_preview(path)
        if preview is None:
            raise
        image = pyvips.Image.new_from_buffer(preview, "", access="sequential")
    return image.autorot()


def image_size(path: Path) -> tuple[int, int]:
    """转正后的宽高（只读文件头，不解码像素）。"""
    image = load_image(path)
    return image.width, image.height


@dataclass
class Rendered:
    path: Path
    width: int
    height: int
    size: int


def _atomic_save(dest: Path, save: Any) -> None:
    dest.parent.mkdir(parents=True, exist_ok=True)
    tmp = dest.with_name(f".{dest.name}.{uuid.uuid4().hex}.tmp{dest.suffix}")
    try:
        save(str(tmp))
        os.replace(tmp, dest)
    except BaseException:
        tmp.unlink(missing_ok=True)
        raise


def render_webp(source: Path | bytes, dest: Path, long_edge: int, quality: int) -> Rendered:
    """按长边缩放（不放大）并转正，输出 WebP，去掉全部元数据（包括 GPS）。"""
    if isinstance(source, bytes):
        image = pyvips.Image.thumbnail_buffer(source, long_edge, height=long_edge, size="down")
    else:
        try:
            image = pyvips.Image.thumbnail(str(source), long_edge, height=long_edge, size="down")
        except pyvips.Error:
            preview = extract_embedded_preview(source)
            if preview is None:
                raise
            image = pyvips.Image.thumbnail_buffer(preview, long_edge, height=long_edge, size="down")
    image = _to_srgb_8bit(image)
    _atomic_save(dest, lambda p: image.webpsave(p, Q=quality, keep="none"))
    return Rendered(dest, image.width, image.height, dest.stat().st_size)


def _to_srgb_8bit(image: pyvips.Image) -> pyvips.Image:
    if image.interpretation not in ("srgb", "b-w"):
        image = image.colourspace("srgb")
    if image.format != "uchar":
        image = image.cast("uchar")
    return image


def thumbhash_of(path: Path) -> bytes:
    """由缩略图计算 ThumbHash：缩到 100px 以内，透明处保留 alpha。"""
    image = _to_srgb_8bit(pyvips.Image.thumbnail(str(path), 100, height=100, size="down"))
    if image.bands == 1:
        image = image.bandjoin([image, image])
    elif image.bands == 2:  # 灰度 + alpha
        image = image[0].bandjoin([image[0], image[0], image[1]])
    if image.bands == 3:
        image = image.bandjoin(255)
    # pyvips 3 的 write_to_memory 不是 bytes，下标取到的是单字节串，需先转换
    return rgba_to_thumbhash(image.width, image.height, bytes(image.write_to_memory()))


# ---------------------------------------------------------------------------
# 视频
# ---------------------------------------------------------------------------

HDR_TRANSFERS = {"arib-std-b67", "smpte2084"}  # HLG、PQ（杜比视界兼容层为 HLG）


@dataclass
class VideoInfo:
    width: int
    height: int
    duration_ms: int | None
    codec: str
    color_transfer: str
    has_audio: bool
    frame_rate: float | None = None
    raw: dict[str, Any] = field(repr=False, default_factory=dict)

    @property
    def is_hdr(self) -> bool:
        return self.color_transfer in HDR_TRANSFERS


class MediaToolError(Exception):
    pass


def _run(cmd: list[str], timeout: int) -> subprocess.CompletedProcess[bytes]:
    try:
        result = subprocess.run(cmd, capture_output=True, timeout=timeout, check=False)  # noqa: S603
    except subprocess.TimeoutExpired as exc:
        raise MediaToolError(f"{cmd[0]} 超时（{timeout} 秒）") from exc
    if result.returncode != 0:
        stderr = result.stderr.decode(errors="replace").strip()[-2000:]
        raise MediaToolError(f"{cmd[0]} 失败（退出码 {result.returncode}）：{stderr}")
    return result


def probe_video(path: Path) -> VideoInfo:
    result = _run(
        [
            settings.FFPROBE_BIN,
            "-v", "error",
            "-print_format", "json",
            "-show_format", "-show_streams",
            str(path),
        ],
        timeout=60,
    )  # fmt: skip
    data = json.loads(result.stdout)
    streams = data.get("streams", [])
    video = next((s for s in streams if s.get("codec_type") == "video"), None)
    if video is None:
        raise MediaToolError("文件中没有视频流")

    width, height = int(video.get("width", 0)), int(video.get("height", 0))
    if abs(_rotation(video)) in (90, 270):
        width, height = height, width
    duration = video.get("duration") or data.get("format", {}).get("duration")
    return VideoInfo(
        width=width,
        height=height,
        duration_ms=round(float(duration) * 1000) if duration else None,
        codec=str(video.get("codec_name", "")),
        color_transfer=str(video.get("color_transfer", "")),
        has_audio=any(s.get("codec_type") == "audio" for s in streams),
        frame_rate=_frame_rate(video),
        raw=data,
    )


def _frame_rate(stream: dict[str, Any]) -> float | None:
    """平均帧率。iPhone 慢动作视频以 120/240 fps 存储，播放时由相册按标记放慢。"""
    for key in ("avg_frame_rate", "r_frame_rate"):
        num, _, den = str(stream.get(key, "")).partition("/")
        try:
            rate = float(num) / float(den or 1)
        except (ValueError, ZeroDivisionError):
            continue
        if rate > 0:
            return rate
    return None


def _rotation(stream: dict[str, Any]) -> int:
    for side in stream.get("side_data_list", []):
        if "rotation" in side:
            return int(side["rotation"])
    rotate = stream.get("tags", {}).get("rotate")
    return int(rotate) if rotate else 0


def extract_frame(path: Path, info: VideoInfo) -> bytes:
    """视频封面：第 1 秒的帧（不足 1 秒取第一帧），已按旋转信息转正；HDR 转为 SDR。"""
    at = "1" if (info.duration_ms or 0) > 1000 else "0"
    filters = _sdr_filters(info) if info.is_hdr else []
    cmd = [
        settings.FFMPEG_BIN, "-nostdin", "-v", "error",
        "-ss", at, "-i", str(path),
        "-frames:v", "1",
    ]  # fmt: skip
    if filters:
        cmd += ["-vf", ",".join(filters)]
    cmd += ["-f", "image2pipe", "-c:v", "png", "-"]
    return _run(cmd, timeout=120).stdout


def _sdr_filters(info: VideoInfo) -> list[str]:
    """软件 HDR→SDR 色调映射（zscale + tonemap）。"""
    return [
        "zscale=t=linear:npl=100",
        "format=gbrpf32le",
        "zscale=p=bt709",
        "tonemap=tonemap=hable:desat=0",
        "zscale=t=bt709:m=bt709:r=tv",
        "format=yuv420p",
    ]


def _fit_long_edge(info: VideoInfo, long_edge: int) -> tuple[int, int]:
    """按长边缩放到不超过 long_edge，宽高取偶数（H.264 要求）。"""
    scale = min(1.0, long_edge / max(info.width, info.height))
    width = max(2, int(info.width * scale) // 2 * 2)
    height = max(2, int(info.height * scale) // 2 * 2)
    return width, height


def transcode_live_video(source: Path, dest: Path, info: VideoInfo) -> Rendered:
    """Live Photo 视频转 H.264 MP4（无音频，faststart），供不支持 HEVC 的浏览器播放。

    编码方式由 settings.TRANSCODE_ENCODER 决定，不会自动回退：
    - qsv：N100 核显（生产环境）。核显不可用时直接失败并在管理后台提示，
      不悄悄改用 CPU，避免长时间占满 N100（文档 03 第 4.2 节）。
    - software：libx264，用于测试环境和没有核显的机器。
    """
    width, height = _fit_long_edge(info, settings.LIVE_VIDEO_LONG_EDGE)
    encoder = settings.TRANSCODE_ENCODER
    if encoder == "software":
        filters = [*(_sdr_filters(info) if info.is_hdr else []), f"scale={width}:{height}"]
        filters.append("format=yuv420p")
        args = [
            "-i", str(source),
            "-map", "0:v:0", "-an",
            "-vf", ",".join(filters),
            "-c:v", "libx264", "-preset", "veryfast", "-crf", "23",
            "-color_primaries", "bt709", "-color_trc", "bt709", "-colorspace", "bt709",
        ]  # fmt: skip
    elif encoder == "qsv":
        # 尚未在 N100 上验证（M0 核显验证项）。硬件解码 → vpp_qsv 缩放与色调映射 → h264_qsv
        vpp = f"vpp_qsv=w={width}:h={height}:format=nv12"
        if info.is_hdr:
            vpp += ":tonemap=1"
        args = [
            "-init_hw_device", "qsv=hw", "-filter_hw_device", "hw",
            "-hwaccel", "qsv", "-hwaccel_output_format", "qsv",
            "-i", str(source),
            "-map", "0:v:0", "-an",
            "-vf", vpp,
            "-c:v", "h264_qsv", "-global_quality", "25",
        ]  # fmt: skip
    else:
        raise MediaToolError(f"未知的转码方式：{encoder}")

    def save(tmp: str) -> None:
        _run(
            [
                settings.FFMPEG_BIN, "-nostdin", "-v", "error", "-y",
                *args,
                "-movflags", "+faststart", "-f", "mp4", tmp,
            ],
            timeout=600,
        )  # fmt: skip

    _atomic_save(dest, save)
    return Rendered(dest, width, height, dest.stat().st_size)
