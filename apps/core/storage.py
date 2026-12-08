"""存储抽象（文档 03 第 2.5 节、文档 04 第 1 节）。

- originals/：NAS 上的原文件，按内容寻址，只写一次、永不修改。
- uploads/：N100 本地 SSD 上的上传分片，过期清理。

originals 通过 NFS 挂载。若挂载失败，容器里的 /data/originals 会是 N100 本地的一个空目录，
写进去的照片在 NFS 恢复后就"消失"了。因此每次写入原文件之前，以及健康检查时，都要确认
卷标记文件存在。
"""

import hashlib
import hmac
import os
import re
import shutil
import uuid
from collections.abc import Iterable
from pathlib import Path
from typing import BinaryIO

from django.conf import settings
from django.core.exceptions import ImproperlyConfigured

from .exceptions import ServiceUnavailable

VOLUME_MARKER = ".photonest-volume"
ORIGINALS_TMP_DIR = ".tmp"
READ_BLOCK = 1024 * 1024

_SHA256_RE = re.compile(r"^[0-9a-f]{64}$")
_EXT_RE = re.compile(r"^[a-z0-9]{1,10}$")


class OriginalsVolumeUnavailable(ServiceUnavailable):
    default_code = "storage_unavailable"
    default_detail = "照片存储暂时不可用，请稍后重试"


class SizeMismatch(Exception):
    pass


class HashMismatch(Exception):
    pass


# ---------------------------------------------------------------------------
# 卷检查
# ---------------------------------------------------------------------------


def originals_volume_ok() -> bool:
    marker = settings.ORIGINALS_ROOT / VOLUME_MARKER
    try:
        content = marker.read_text().strip()
    except OSError:
        return False
    expected = settings.ORIGINALS_VOLUME_ID
    return not expected or content == expected


def require_originals_volume() -> None:
    """写入原文件之前调用；卷不可用时返回 503，客户端稍后重试。"""
    if not originals_volume_ok():
        raise OriginalsVolumeUnavailable()


# ---------------------------------------------------------------------------
# 路径
# ---------------------------------------------------------------------------


def is_sha256(value: str) -> bool:
    return bool(_SHA256_RE.match(value))


def normalize_ext(filename: str) -> str:
    """从原始文件名取扩展名，只保留小写字母数字；取不到时返回空串。"""
    ext = Path(filename).suffix.lstrip(".").lower()
    return ext if _EXT_RE.match(ext) else ""


def blob_relpath(sha256: str, ext: str) -> str:
    """3f/a9/3fa9c1...e2.heic：按哈希前 2+2 位分两级目录。"""
    if not is_sha256(sha256):
        raise ValueError(f"无效的 SHA-256：{sha256!r}")
    name = f"{sha256}.{ext}" if ext else sha256
    return f"{sha256[:2]}/{sha256[2:4]}/{name}"


def blob_path(sha256: str, ext: str) -> Path:
    return settings.ORIGINALS_ROOT / blob_relpath(sha256, ext)


def derived_name(sha256: str) -> str:
    """派生文件目录名：HMAC-SHA256(DERIVED_KEY, 原文件哈希)。

    派生文件通过签名 URL 对外提供，目录名会出现在 URL 中。用密钥哈希代替原文件哈希，
    拿到 URL 的人（包括分享链接的访客）无法得知原文件的 SHA-256。
    """
    if not is_sha256(sha256):
        raise ValueError(f"无效的 SHA-256：{sha256!r}")
    key = settings.DERIVED_KEY
    if not key:
        raise ImproperlyConfigured("未设置 PHOTONEST_DERIVED_KEY")
    return hmac.new(key.encode(), sha256.encode(), hashlib.sha256).hexdigest()


def derived_relpath(sha256: str) -> str:
    """派生文件目录：7c/1e/7c1e...（derived_name），其下为 thumb.webp、preview.webp 等。"""
    name = derived_name(sha256)
    return f"{name[:2]}/{name[2:4]}/{name}"


def derived_dir(sha256: str) -> Path:
    return settings.DERIVED_ROOT / derived_relpath(sha256)


def upload_dir(session_id: uuid.UUID) -> Path:
    return settings.UPLOADS_ROOT / str(session_id)


def chunk_path(session_id: uuid.UUID, role: str, index: int) -> Path:
    return upload_dir(session_id) / role / str(index)


# ---------------------------------------------------------------------------
# 写入
# ---------------------------------------------------------------------------


def _fsync_dir(path: Path) -> None:
    fd = os.open(path, os.O_RDONLY)
    try:
        os.fsync(fd)
    finally:
        os.close(fd)


def write_chunk(dest: Path, stream: BinaryIO, expected_size: int) -> None:
    """把请求体写成分片文件。先写临时文件，大小正确才原子重命名到 dest。

    分片只存在本地 SSD 上，完成上传时还会整体校验哈希，所以这里不 fsync。
    重复上传同一分片直接覆盖。
    """
    dest.parent.mkdir(parents=True, exist_ok=True)
    tmp = dest.with_name(f".{dest.name}.{uuid.uuid4().hex}.part")
    written = 0
    try:
        with open(tmp, "wb") as out:
            while True:
                # 多读 1 字节，用来发现请求体超长
                block = stream.read(min(READ_BLOCK, expected_size - written + 1))
                if not block:
                    break
                written += len(block)
                if written > expected_size:
                    raise SizeMismatch
                out.write(block)
        if written != expected_size:
            raise SizeMismatch
        os.replace(tmp, dest)
    except BaseException:
        tmp.unlink(missing_ok=True)
        raise


def hash_files(paths: Iterable[Path]) -> tuple[str, int]:
    """按顺序计算多个文件拼接后的 SHA-256 与总大小。"""
    digest = hashlib.sha256()
    total = 0
    for path in paths:
        with open(path, "rb") as f:
            while block := f.read(READ_BLOCK):
                digest.update(block)
                total += len(block)
    return digest.hexdigest(), total


def store_blob(chunks: list[Path], sha256: str, size: int, ext: str) -> bool:
    """校验分片拼接后的内容，并写入 originals。返回是否新写入了文件。

    1. 先在本地 SSD 上计算哈希。哈希不符直接抛 HashMismatch，不碰 NAS。
    2. 目标文件已存在（其他用户或数据库恢复前上传过的相同内容）时不再写入（L4 去重）。
    3. 否则写到 originals/.tmp/，fsync 后在同一文件系统内原子 rename 到正式路径。
       不能直接从本地 SSD rename 到 NFS：跨文件系统的移动不是原子操作。
    """
    actual_sha, actual_size = hash_files(chunks)
    if actual_size != size or actual_sha != sha256:
        raise HashMismatch

    require_originals_volume()
    final = blob_path(sha256, ext)
    if final.exists():
        return False

    tmp_dir = settings.ORIGINALS_ROOT / ORIGINALS_TMP_DIR
    tmp_dir.mkdir(parents=True, exist_ok=True)
    tmp = tmp_dir / f"{sha256}.{uuid.uuid4().hex}"
    try:
        # 复制时再算一遍哈希：两次读取之间分片可能被重复上传的请求替换，
        # 写进 NAS 的必须是校验过的内容
        digest = hashlib.sha256()
        with open(tmp, "wb") as out:
            for chunk in chunks:
                with open(chunk, "rb") as f:
                    while block := f.read(READ_BLOCK):
                        digest.update(block)
                        out.write(block)
            out.flush()
            os.fsync(out.fileno())
        if digest.hexdigest() != sha256:
            raise HashMismatch
        final.parent.mkdir(parents=True, exist_ok=True)
        os.replace(tmp, final)
        _fsync_dir(final.parent)
    except BaseException:
        tmp.unlink(missing_ok=True)
        raise
    return True


def remove_upload_dir(session_id: uuid.UUID) -> None:
    shutil.rmtree(upload_dir(session_id), ignore_errors=True)
