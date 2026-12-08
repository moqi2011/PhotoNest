"""相册（文档 03 第 6 节）。M1a 只有个人相册：只有所有者能看到、修改。"""

from __future__ import annotations

from collections.abc import Sequence
from typing import TYPE_CHECKING, Any
from uuid import UUID

from django.db import transaction
from django.db.models import Count, OuterRef, Q, QuerySet, Subquery
from django.shortcuts import get_object_or_404
from django.utils import timezone

from apps.library.models import Asset
from apps.library.services import owned_assets

from .models import Album, AlbumAsset, AlbumSortOrder

if TYPE_CHECKING:
    from apps.accounts.models import User


def visible_albums(user: User) -> QuerySet[Album]:
    """用户能看到的相册。M2 加入共享相册后包括自己是成员的。"""
    return Album.objects.filter(owner=user)


def editable_albums(user: User) -> QuerySet[Album]:
    """能改名、删除、加减照片的相册。M2 中贡献者可以加照片，但不能改名、删除。"""
    return Album.objects.filter(owner=user)


def get_editable_album(user: User, album_id: UUID) -> Album:
    return get_object_or_404(editable_albums(user), pk=album_id)


def visible_entries(album: Album) -> QuerySet[AlbumAsset]:
    """相册中未删除的照片。照片移入回收站后从相册中消失，恢复后重新出现。"""
    return album.entries.filter(asset__deleted_at__isnull=True)


def with_summary(albums: QuerySet[Album]) -> QuerySet[Album]:
    """附加照片数量与默认封面（未设置封面时用最新拍摄的照片）。"""
    latest = (
        AlbumAsset.objects.filter(album=OuterRef("pk"), asset__deleted_at__isnull=True)
        .order_by("-asset__taken_at", "-asset_id")
        .values("asset_id")[:1]
    )
    return albums.annotate(
        asset_count=Count("entries", filter=Q(entries__asset__deleted_at__isnull=True)),
        latest_asset_id=Subquery(latest),
    )


def cover_ids(albums: Sequence[Album]) -> dict[UUID, UUID | None]:
    """每个相册的封面照片。设置的封面已删除或已移出相册时，退回默认封面。"""
    chosen = {a.id: a.cover_asset_id for a in albums if a.cover_asset_id}
    valid = set(
        AlbumAsset.objects.filter(
            album_id__in=chosen,
            asset_id__in=chosen.values(),
            asset__deleted_at__isnull=True,
        ).values_list("album_id", "asset_id")
    )
    result: dict[UUID, UUID | None] = {}
    for album in albums:
        cover = album.cover_asset_id
        latest: UUID | None = getattr(album, "latest_asset_id", None)
        result[album.id] = cover if cover and (album.id, cover) in valid else latest
    return result


def entries_for_listing(album: Album) -> tuple[QuerySet[AlbumAsset], str, str, bool]:
    """相册内容的排序：返回 (查询集, keyset 排序字段, 字段类型, 是否倒序)。"""
    entries = visible_entries(album).select_related("asset")
    if album.sort_order == AlbumSortOrder.ADDED_DESC:
        return entries, "added_at", "datetime", True
    descending = album.sort_order == AlbumSortOrder.TAKEN_DESC
    return entries, "asset__taken_at", "datetime", descending


def create_album(user: User, data: dict[str, Any]) -> Album:
    return Album.objects.create(owner=user, **data)


def update_album(album: Album, data: dict[str, Any]) -> Album:
    for field, value in data.items():
        setattr(album, field, value)
    album.save()
    return album


def add_assets(album: Album, user: User, asset_ids: list[UUID]) -> int:
    """只能加自己的、不在回收站中的照片（文档 03 第 6.2 节）。

    已在相册中的忽略。返回新加入的数量。
    """
    with transaction.atomic():
        ids = list(owned_assets(user, asset_ids).values_list("id", flat=True))
        existing = set(
            AlbumAsset.objects.filter(album=album, asset_id__in=ids).values_list(
                "asset_id", flat=True
            )
        )
        created = AlbumAsset.objects.bulk_create(
            [AlbumAsset(album=album, asset_id=i, added_by=user) for i in ids if i not in existing],
            ignore_conflicts=True,  # 并发加入同一张照片时由唯一约束兜底
        )
        Album.objects.filter(pk=album.pk).update(updated_at=timezone.now())
    return len(created)


def remove_assets(album: Album, asset_ids: list[UUID]) -> int:
    """从相册移除，不删除照片本身。不在相册中的 ID 忽略。"""
    with transaction.atomic():
        removed, _ = AlbumAsset.objects.filter(album=album, asset_id__in=asset_ids).delete()
        if removed:
            Album.objects.filter(pk=album.pk).update(updated_at=timezone.now())
    return removed


def validate_cover(album: Album, asset_id: UUID) -> Asset | None:
    """封面必须是相册中未删除的照片。"""
    entry = visible_entries(album).filter(asset_id=asset_id).select_related("asset").first()
    return entry.asset if entry else None
