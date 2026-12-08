"""上传会话（文档 03 第 2.5 节、文档 04 第 2.3 节）。

与文档 04 的差异：UploadFile 不存 received_chunks 数组。分片写入临时文件后原子重命名，
"分片文件存在且大小正确"即视为已收到（见 services.received_chunks）。这样并行上传分片时
不需要对数据库行加锁，App 被杀后留下的半截分片也会因大小不对被视为未收到。
"""

from django.conf import settings
from django.db import models
from django.db.models import Q

from apps.core.ids import uuid7
from apps.library.models import AssetType, FileRole


class UploadStatus(models.TextChoices):
    PENDING = "pending", "上传中"
    COMPLETED = "completed", "已完成"
    CANCELLED = "cancelled", "已取消"
    EXPIRED = "expired", "已过期"


class UploadSession(models.Model):
    id = models.UUIDField(primary_key=True, default=uuid7, editable=False)
    owner = models.ForeignKey(
        settings.AUTH_USER_MODEL, on_delete=models.CASCADE, related_name="upload_sessions"
    )
    device = models.ForeignKey(
        "accounts.Device", on_delete=models.SET_NULL, null=True, blank=True, related_name="+"
    )
    asset_type = models.CharField(max_length=20, choices=AssetType.choices)
    primary_sha256 = models.CharField(max_length=64)
    # 客户端上报的元数据：创建时间、位置、收藏、子类型、云标识等
    asset_meta = models.JSONField(default=dict, blank=True)
    chunk_size = models.IntegerField()
    status = models.CharField(
        max_length=20, choices=UploadStatus.choices, default=UploadStatus.PENDING
    )
    asset = models.ForeignKey(
        "library.Asset", on_delete=models.SET_NULL, null=True, blank=True, related_name="+"
    )
    expires_at = models.DateTimeField()
    created_at = models.DateTimeField(auto_now_add=True)
    updated_at = models.DateTimeField(auto_now=True)

    class Meta:
        verbose_name = "上传会话"
        verbose_name_plural = "上传会话"
        constraints = [
            # 同一用户、同一张照片只能有一个进行中的上传会话
            models.UniqueConstraint(
                fields=["owner", "primary_sha256"],
                condition=Q(status="pending"),
                name="upload_unique_pending",
            ),
        ]
        indexes = [
            models.Index(fields=["status", "expires_at"], name="upload_status_expires"),
        ]

    def __str__(self) -> str:
        return str(self.id)


class UploadFile(models.Model):
    session = models.ForeignKey(UploadSession, on_delete=models.CASCADE, related_name="files")
    role = models.CharField(max_length=20, choices=FileRole.choices)
    sha256 = models.CharField(max_length=64)
    size = models.BigIntegerField()
    filename = models.CharField(max_length=255, blank=True)
    mime_type = models.CharField(max_length=100, blank=True)

    class Meta:
        constraints = [
            models.UniqueConstraint(fields=["session", "role"], name="uploadfile_unique_role"),
        ]

    def __str__(self) -> str:
        return f"{self.session_id}/{self.role}"

    @property
    def total_chunks(self) -> int:
        return max(1, -(-self.size // self.session.chunk_size))

    def chunk_length(self, index: int) -> int:
        """第 index 个分片应有的字节数：除最后一片外都等于 chunk_size。"""
        chunk_size = self.session.chunk_size
        if index < self.total_chunks - 1:
            return chunk_size
        return self.size - chunk_size * (self.total_chunks - 1)
