"""照片库（文档 03 第 1 节、文档 04 第 2.2 节）。

用户看到的是 Asset，去重判断看 Asset 的文件哈希，磁盘上存的是 Blob：

    User 1─n Asset 1─n AssetFile n─1 Blob 1─n Derivative
"""

from __future__ import annotations

from collections.abc import Iterable
from typing import TYPE_CHECKING

from django.conf import settings
from django.contrib.postgres.fields import ArrayField
from django.db import models
from django.db.models import Q

from apps.core.ids import uuid7

if TYPE_CHECKING:
    from apps.accounts.models import User


class AssetType(models.TextChoices):
    PHOTO = "photo", "照片"
    VIDEO = "video", "视频"
    LIVE_PHOTO = "live_photo", "实况照片"


class Subtype(models.TextChoices):
    """媒体子类型（文档 04 第 2.2 节）。前几项与 iOS 的 PHAssetMediaSubtype 对应。

    顺序即保存顺序，与 normalize_subtypes 一致。
    """

    LIVE = "live", "实况"
    SCREENSHOT = "screenshot", "截屏"
    PANORAMA = "panorama", "全景"
    HDR = "hdr", "HDR"
    PORTRAIT = "portrait", "人像"
    SPATIAL = "spatial", "空间照片/视频"
    SLOMO = "slomo", "慢动作"
    TIMELAPSE = "timelapse", "延时摄影"
    CINEMATIC = "cinematic", "电影效果"
    SCREEN_RECORDING = "screen_recording", "录屏"
    BURST = "burst", "连拍"


def normalize_subtypes(*groups: Iterable[str]) -> list[str]:
    """合并多组子类型：去重、去掉未知值，按 Subtype 的定义顺序排列。"""
    present = {s for group in groups for s in group}
    return [s for s in Subtype.values if s in present]


class EditableField(models.TextChoices):
    """可以手动修正的元数据。"""

    TAKEN_AT = "taken_at", "拍摄时间"
    LOCATION = "location", "位置"


class FileRole(models.TextChoices):
    ORIGINAL = "original", "原始文件"
    LIVE_VIDEO = "live_video", "实况视频"
    EDITED = "edited", "编辑后版本"
    EDITED_LIVE_VIDEO = "edited_live_video", "编辑后的实况视频"
    ADJUSTMENT = "adjustment", "iOS 编辑数据"
    ALTERNATE = "alternate", "RAW+JPEG 的另一份"


class Blob(models.Model):
    """磁盘上的一个实际文件，以 SHA-256 唯一标识，可被多个用户的 AssetFile 引用（L4 去重）。"""

    sha256 = models.CharField(max_length=64, primary_key=True)
    size = models.BigIntegerField()
    mime_type = models.CharField(max_length=100, blank=True)
    ext = models.CharField(max_length=10, blank=True)
    created_at = models.DateTimeField(auto_now_add=True)
    verified_at = models.DateTimeField("最近校验时间", null=True, blank=True)

    class Meta:
        verbose_name = "内容块"
        verbose_name_plural = "内容块"

    def __str__(self) -> str:
        return self.sha256


class AssetQuerySet(models.QuerySet["Asset"]):
    def owned_by(self, user: User) -> AssetQuerySet:
        """时间线、搜索等：只含自己的、不在回收站中的。"""
        return self.filter(owner=user, deleted_at__isnull=True)

    def accessible_by(self, user: User) -> AssetQuerySet:
        """详情、文件访问。M2 加入共享相册后扩展为 owned ∪ 共享相册中的。"""
        return self.filter(owner=user, deleted_at__isnull=True)

    def including_trash(self, user: User) -> AssetQuerySet:
        """去重查询：回收站中的也算"已备份"（文档 03 第 2.8 节）。"""
        return self.filter(owner=user)


class Asset(models.Model):
    id = models.UUIDField(primary_key=True, default=uuid7, editable=False)
    owner = models.ForeignKey(
        settings.AUTH_USER_MODEL, on_delete=models.CASCADE, related_name="assets"
    )
    type = models.CharField(max_length=20, choices=AssetType.choices)
    # original 文件的 SHA-256；(owner, primary_sha256) 唯一，是防止重复的最后一道保障
    primary_sha256 = models.CharField(max_length=64)
    cloud_identifier = models.CharField(max_length=255, blank=True)
    original_filename = models.CharField(max_length=255, blank=True)

    taken_at = models.DateTimeField("拍摄时间")
    taken_tz_offset = models.SmallIntegerField("拍摄地时区偏移（分钟）", null=True, blank=True)
    local_date = models.DateField("拍摄地当地日期")

    width = models.IntegerField(null=True, blank=True)
    height = models.IntegerField(null=True, blank=True)
    duration_ms = models.IntegerField(null=True, blank=True)
    # 取值见 Subtype；不在数据库层约束，以便将来增加新值不需要迁移
    subtypes = ArrayField(models.CharField(max_length=30), default=list, blank=True)
    burst_id = models.CharField(max_length=255, blank=True)
    camera_make = models.CharField(max_length=100, blank=True)
    camera_model = models.CharField(max_length=100, blank=True)
    lens_model = models.CharField(max_length=255, blank=True)
    latitude = models.FloatField(null=True, blank=True)  # WGS-84
    longitude = models.FloatField(null=True, blank=True)
    # place 外键在 M3 实现逆地理编码时加入
    exif = models.JSONField(default=dict, blank=True)
    description = models.TextField(blank=True)
    is_favorite = models.BooleanField(default=False)
    thumbhash = models.BinaryField(null=True, blank=True)
    processing = models.JSONField(default=dict, blank=True)
    # 用户手动修正过的字段（EditableField），重跑元数据时不覆盖
    edited_fields = ArrayField(models.CharField(max_length=30), default=list, blank=True)

    source_asset = models.ForeignKey(
        "self", on_delete=models.SET_NULL, null=True, blank=True, related_name="+"
    )
    uploaded_from = models.ForeignKey(
        "accounts.Device", on_delete=models.SET_NULL, null=True, blank=True, related_name="+"
    )
    created_at = models.DateTimeField(auto_now_add=True)
    updated_at = models.DateTimeField(auto_now=True)
    deleted_at = models.DateTimeField(null=True, blank=True)

    objects: AssetQuerySet = AssetQuerySet.as_manager()  # type: ignore[assignment]

    class Meta:
        verbose_name = "照片"
        verbose_name_plural = "照片"
        constraints = [
            models.UniqueConstraint(
                fields=["owner", "primary_sha256"], name="asset_unique_owner_primary_sha256"
            ),
        ]
        indexes = [
            models.Index(
                "owner",
                models.F("taken_at").desc(),
                models.F("id").desc(),
                name="asset_timeline",
                condition=Q(deleted_at__isnull=True),
            ),
            models.Index(fields=["owner", "cloud_identifier"], name="asset_owner_cloud_id"),
            models.Index(
                fields=["owner", "deleted_at"],
                name="asset_trash",
                condition=Q(deleted_at__isnull=False),
            ),
            models.Index(fields=["owner", "is_favorite"], name="asset_owner_favorite"),
            models.Index(fields=["owner", "local_date"], name="asset_owner_local_date"),
        ]

    def __str__(self) -> str:
        return f"{self.original_filename or self.id}"


class AssetFile(models.Model):
    id = models.UUIDField(primary_key=True, default=uuid7, editable=False)
    asset = models.ForeignKey(Asset, on_delete=models.CASCADE, related_name="files")
    role = models.CharField(max_length=20, choices=FileRole.choices)
    blob = models.ForeignKey(Blob, on_delete=models.PROTECT, related_name="asset_files")
    filename = models.CharField(max_length=255, blank=True)
    created_at = models.DateTimeField(auto_now_add=True)

    class Meta:
        verbose_name = "照片文件"
        verbose_name_plural = "照片文件"
        constraints = [
            models.UniqueConstraint(fields=["asset", "role"], name="assetfile_unique_role"),
        ]

    def __str__(self) -> str:
        return f"{self.asset_id}/{self.role}"


class DerivativeKind(models.TextChoices):
    THUMB = "thumb", "缩略图"
    PREVIEW = "preview", "预览图"
    LIVE_MP4 = "live_mp4", "实况视频播放版本"
    VIDEO_1080 = "video_1080", "视频播放版本"
    POSTER = "poster", "视频封面"


class Derivative(models.Model):
    """由 Blob 生成的派生文件，可随时删除重建。按 Blob 生成，相同内容不重复生成。"""

    blob = models.ForeignKey(Blob, on_delete=models.CASCADE, related_name="derivatives")
    kind = models.CharField(max_length=20, choices=DerivativeKind.choices)
    path = models.CharField(max_length=255)
    width = models.IntegerField(null=True, blank=True)
    height = models.IntegerField(null=True, blank=True)
    size = models.BigIntegerField(default=0)

    class Meta:
        verbose_name = "派生文件"
        verbose_name_plural = "派生文件"
        constraints = [
            models.UniqueConstraint(fields=["blob", "kind"], name="derivative_unique_kind"),
        ]

    def __str__(self) -> str:
        return f"{self.blob_id}/{self.kind}"


class DeletedHash(models.Model):
    """用户彻底删除过的照片，避免手机端重新上传（文档 03 第 2.8 节）。"""

    owner = models.ForeignKey(settings.AUTH_USER_MODEL, on_delete=models.CASCADE, related_name="+")
    sha256 = models.CharField(max_length=64)
    deleted_at = models.DateTimeField()

    class Meta:
        constraints = [
            models.UniqueConstraint(fields=["owner", "sha256"], name="deletedhash_unique"),
        ]

    def __str__(self) -> str:
        return self.sha256
