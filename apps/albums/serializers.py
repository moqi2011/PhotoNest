from __future__ import annotations

from typing import Any

from django.conf import settings
from drf_spectacular.utils import extend_schema_field
from rest_framework import serializers

from apps.core.pagination import StandardPagination
from apps.core.serializers import APIModelSerializer
from apps.library.serializers import MediaUrlsSerializer

from .models import Album, AlbumSortOrder


class AlbumCoverSerializer(serializers.Serializer):
    id = serializers.UUIDField()
    thumbhash = serializers.CharField(allow_null=True)
    urls = MediaUrlsSerializer()


class AlbumSerializer(APIModelSerializer):
    """相册。未设置封面时用相册中最新拍摄的照片；相册为空时 cover 为 null。"""

    # cover 由视图批量计算后通过 context["covers"] 传入

    asset_count = serializers.IntegerField(read_only=True)
    cover = serializers.SerializerMethodField()

    class Meta:
        model = Album
        fields = [
            "id",
            "title",
            "description",
            "sort_order",
            "asset_count",
            "cover",
            "created_at",
            "updated_at",
        ]
        read_only_fields = fields

    @extend_schema_field(AlbumCoverSerializer(allow_null=True))
    def get_cover(self, album: Album) -> dict[str, Any] | None:
        cover: dict[str, Any] | None = self.context["covers"].get(album.id)
        return cover


class AlbumPageSerializer(serializers.Serializer):
    count = serializers.IntegerField()
    next = serializers.URLField(allow_null=True)
    previous = serializers.URLField(allow_null=True)
    results = AlbumSerializer(many=True)


class AlbumCreateSerializer(serializers.Serializer):
    title = serializers.CharField(max_length=200)
    description = serializers.CharField(required=False, allow_blank=True, max_length=10000)
    sort_order = serializers.ChoiceField(AlbumSortOrder.choices, required=False)


class AlbumUpdateSerializer(AlbumCreateSerializer):
    title = serializers.CharField(max_length=200, required=False)
    cover_asset_id = serializers.UUIDField(
        required=False, allow_null=True, help_text="相册中的照片；null 表示使用默认封面"
    )


class AlbumListQuerySerializer(serializers.Serializer):
    scope = serializers.ChoiceField(["mine", "shared_with_me"], required=False, default="mine")
    # 由 StandardPagination 读取；列在这里是为了校验并写进 OpenAPI
    page = serializers.IntegerField(required=False, min_value=1)
    page_size = serializers.IntegerField(
        required=False, min_value=1, max_value=StandardPagination.max_page_size
    )


class AlbumAssetsQuerySerializer(serializers.Serializer):
    cursor = serializers.CharField(required=False, max_length=200)
    page_size = serializers.IntegerField(
        required=False,
        min_value=1,
        max_value=settings.ASSET_MAX_PAGE_SIZE,
        default=settings.ASSET_PAGE_SIZE,
    )


class AlbumAssetIdsSerializer(serializers.Serializer):
    asset_ids = serializers.ListField(
        child=serializers.UUIDField(), min_length=1, max_length=settings.BATCH_MAX_ITEMS
    )


class AlbumAddResultSerializer(serializers.Serializer):
    added = serializers.IntegerField()


class AlbumRemoveResultSerializer(serializers.Serializer):
    removed = serializers.IntegerField()
