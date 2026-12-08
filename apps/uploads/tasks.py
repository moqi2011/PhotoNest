import shutil
import time
import uuid

from celery import shared_task
from django.conf import settings
from django.utils import timezone

from .models import UploadSession, UploadStatus

# 刚创建的目录可能属于还没提交的会话，留一段余量再清理
ORPHAN_DIR_MIN_AGE_SECONDS = 3600


@shared_task
def cleanup_upload_sessions() -> dict[str, int]:
    """每小时执行：过期的上传会话标记为 expired，删除不属于进行中会话的分片目录。"""
    now = timezone.now()
    expired = UploadSession.objects.filter(status=UploadStatus.PENDING, expires_at__lte=now).update(
        status=UploadStatus.EXPIRED
    )

    root = settings.UPLOADS_ROOT
    removed = 0
    if root.is_dir():
        active = {
            str(i)
            for i in UploadSession.objects.filter(status=UploadStatus.PENDING).values_list(
                "id", flat=True
            )
        }
        for entry in root.iterdir():
            if not entry.is_dir() or entry.name in active:
                continue
            try:
                uuid.UUID(entry.name)
            except ValueError:
                continue
            if time.time() - entry.stat().st_mtime < ORPHAN_DIR_MIN_AGE_SECONDS:
                continue
            shutil.rmtree(entry, ignore_errors=True)
            removed += 1
    return {"expired": expired, "removed_dirs": removed}
