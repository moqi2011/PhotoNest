"""存储抽象。M0 只包含 NFS 挂载检查，M1a 在此实现内容寻址路径与原子写入。

originals 目录在 NAS 上，通过 NFS 挂载。若挂载失败，容器里的 /data/originals 会是
N100 本地的一个空目录，写进去的照片在 NFS 恢复后就"消失"了。因此每次写入原文件之前，
以及健康检查时，都要确认卷标记文件存在（文档 03 第 2.5 节）。
"""

from django.conf import settings

from .exceptions import ServiceUnavailable

VOLUME_MARKER = ".photonest-volume"


class OriginalsVolumeUnavailable(ServiceUnavailable):
    default_code = "storage_unavailable"
    default_detail = "照片存储暂时不可用，请稍后重试"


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
