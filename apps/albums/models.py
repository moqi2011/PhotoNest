"""相册（文档 03 第 6 节、文档 04 第 2.4 节）。

相册只保存 Asset 的引用，不复制文件。M1a 只有个人相册；成员（AlbumMember）在 M2 共享相册时加入。
"""

from __future__ import annotations

from django.conf import settings
from django.db import models

from apps.core.ids import uuid7


class AlbumSortOrder(models.TextChoices):
    TAKEN_DESC = "taken_desc", "拍摄时间从新到旧"
    TAKEN_ASC = "taken_asc", "拍摄时间从旧到新"
    ADDED_DESC = "added_desc", "最近添加在前"


class Album(models.Model):
    id = models.UUIDField(primary_key=True, default=uuid7, editable=False)
    owner = models.ForeignKey(
        settings.AUTH_USER_MODEL, on_delete=models.CASCADE, related_name="albums"
    )
    title = models.CharField(max_length=200)
    description = models.TextField(blank=True)
    # 没有设置封面时用相册中排在第一的照片
    cover_asset = models.ForeignKey(
        "library.Asset", on_delete=models.SET_NULL, null=True, blank=True, related_name="+"
    )
    sort_order = models.CharField(
        max_length=20, choices=AlbumSortOrder.choices, default=AlbumSortOrder.TAKEN_DESC
    )
    is_shared = models.BooleanField(default=False)
    hide_location = models.BooleanField(default=False)
    created_at = models.DateTimeField(auto_now_add=True)
    updated_at = models.DateTimeField(auto_now=True)

    class Meta:
        verbose_name = "相册"
        verbose_name_plural = "相册"
        indexes = [models.Index(fields=["owner", "-updated_at"], name="album_owner_updated")]

    def __str__(self) -> str:
        return self.title


class AlbumAsset(models.Model):
    id = models.UUIDField(primary_key=True, default=uuid7, editable=False)
    album = models.ForeignKey(Album, on_delete=models.CASCADE, related_name="entries")
    asset = models.ForeignKey(
        "library.Asset", on_delete=models.CASCADE, related_name="album_entries"
    )
    added_by = models.ForeignKey(
        settings.AUTH_USER_MODEL, on_delete=models.SET_NULL, null=True, related_name="+"
    )
    added_at = models.DateTimeField(auto_now_add=True)

    class Meta:
        verbose_name = "相册照片"
        verbose_name_plural = "相册照片"
        constraints = [
            models.UniqueConstraint(fields=["album", "asset"], name="albumasset_unique"),
        ]
        indexes = [
            models.Index(
                "album", models.F("added_at").desc(), models.F("id").desc(), name="albumasset_added"
            ),
        ]

    def __str__(self) -> str:
        return f"{self.album_id}/{self.asset_id}"
