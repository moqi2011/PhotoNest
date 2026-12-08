from django.contrib.auth.models import AbstractUser
from django.db import models

from apps.core.ids import uuid7


class User(AbstractUser):
    """文档 04 第 2.1 节。主键为 UUIDv7，不使用自增 ID。"""

    id = models.UUIDField(primary_key=True, default=uuid7, editable=False)
    display_name = models.CharField("显示名", max_length=150, blank=True)
    storage_quota = models.BigIntegerField("存储配额（字节）", null=True, blank=True)
    # 定时任务统计的缓存值，按 AssetFile 大小累加（跨用户共享的 Blob 每人都计入）
    storage_used = models.BigIntegerField("已用存储（字节）", default=0, editable=False)

    class Meta(AbstractUser.Meta):
        verbose_name = "用户"
        verbose_name_plural = "用户"

    def __str__(self) -> str:
        return self.display_name or self.username


class Device(models.Model):
    """iOS 设备。每台设备持有一个 Refresh Token，可单独远程注销。"""

    id = models.UUIDField(primary_key=True, default=uuid7, editable=False)
    user = models.ForeignKey(User, on_delete=models.CASCADE, related_name="devices")
    name = models.CharField("设备名", max_length=100)
    model = models.CharField("型号", max_length=100, blank=True)
    os_version = models.CharField("系统版本", max_length=50, blank=True)
    app_version = models.CharField("App 版本", max_length=50, blank=True)
    # 当前有效的 Refresh Token 的 jti；刷新时轮换，旧 Token 随即失效
    refresh_token_jti = models.CharField(max_length=64, blank=True)
    created_at = models.DateTimeField(auto_now_add=True)
    last_seen_at = models.DateTimeField(null=True, blank=True)
    revoked_at = models.DateTimeField("注销时间", null=True, blank=True)

    class Meta:
        verbose_name = "设备"
        verbose_name_plural = "设备"
        ordering = ["-last_seen_at"]

    def __str__(self) -> str:
        return f"{self.user} / {self.name}"

    @property
    def is_active(self) -> bool:
        return self.revoked_at is None
