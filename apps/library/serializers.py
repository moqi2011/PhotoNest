from __future__ import annotations

from typing import Any

from django.conf import settings
from django.utils.dateparse import parse_datetime
from drf_spectacular.utils import extend_schema_field
from rest_framework import serializers

from apps.core.serializers import APIModelSerializer
from apps.uploads.serializers import LocationSerializer

from .models import Asset, AssetType, Subtype


class MediaUrlsSerializer(serializers.Serializer):
    """派生文件的签名 URL（6~7 小时有效）。还没生成时为 null；live 只有 Live Photo 才有。"""

    thumb = serializers.CharField(allow_null=True)
    preview = serializers.CharField(allow_null=True)
    live = serializers.CharField(allow_null=True, required=False)


class AssetListItemSerializer(APIModelSerializer):
    """时间线条目。"""

    # urls 由视图批量生成后通过 context["urls"] 传入

    thumbhash = serializers.SerializerMethodField()
    urls = serializers.SerializerMethodField()

    class Meta:
        model = Asset
        fields = [
            "id",
            "type",
            "taken_at",
            "taken_tz_offset",
            "local_date",
            "width",
            "height",
            "duration_ms",
            "is_favorite",
            "subtypes",
            "thumbhash",
            "urls",
        ]
        read_only_fields = fields

    @extend_schema_field(serializers.CharField(allow_null=True))
    def get_thumbhash(self, asset: Asset) -> str | None:
        """Base64 编码的 ThumbHash，客户端先用它画模糊占位图。"""
        from .services import thumbhash_b64

        return thumbhash_b64(asset)

    @extend_schema_field(MediaUrlsSerializer)
    def get_urls(self, asset: Asset) -> dict[str, str | None]:
        urls: dict[str, str | None] = self.context["urls"].get(asset.id, {})
        return urls


class AssetPageSerializer(serializers.Serializer):
    results = AssetListItemSerializer(many=True)
    next_cursor = serializers.CharField(allow_null=True)


class AssetFilterSerializer(serializers.Serializer):
    """GET /assets 与 /assets/buckets 的筛选参数。from/to 是拍摄地当地日期（含两端）。"""

    type = serializers.ChoiceField(AssetType.choices, required=False)
    favorite = serializers.BooleanField(required=False, allow_null=True, default=None)
    camera = serializers.CharField(required=False, max_length=100)
    subtype = serializers.ChoiceField(Subtype.choices, required=False)

    def get_fields(self) -> dict[str, serializers.Field]:
        fields = super().get_fields()
        # from 是 Python 关键字，不能写成类属性
        fields["from"] = serializers.DateField(required=False)
        fields["to"] = serializers.DateField(required=False)
        return fields

    def validate(self, attrs: dict[str, Any]) -> dict[str, Any]:
        if attrs.get("from") and attrs.get("to") and attrs["from"] > attrs["to"]:
            raise serializers.ValidationError({"to": "不能早于 from"})
        return attrs


class TimelineQuerySerializer(AssetFilterSerializer):
    cursor = serializers.CharField(required=False, max_length=200)
    page_size = serializers.IntegerField(
        required=False,
        min_value=1,
        max_value=settings.ASSET_MAX_PAGE_SIZE,
        default=settings.ASSET_PAGE_SIZE,
    )


class BucketQuerySerializer(AssetFilterSerializer):
    granularity = serializers.ChoiceField(["month", "day"], required=False, default="month")


class BucketSerializer(serializers.Serializer):
    date = serializers.DateField(help_text="按月统计时为当月 1 日")
    count = serializers.IntegerField()


class BucketListSerializer(serializers.Serializer):
    buckets = BucketSerializer(many=True)


class AssetFileInfoSerializer(serializers.Serializer):
    role = serializers.CharField()
    filename = serializers.CharField()
    size = serializers.IntegerField()
    mime_type = serializers.CharField()


class AlbumRefSerializer(serializers.Serializer):
    id = serializers.UUIDField()
    title = serializers.CharField()


class AssetDetailSerializer(AssetListItemSerializer):
    location = serializers.SerializerMethodField()
    files = serializers.SerializerMethodField()
    albums = serializers.SerializerMethodField()

    class Meta(AssetListItemSerializer.Meta):
        fields = [
            *AssetListItemSerializer.Meta.fields,
            "original_filename",
            "description",
            "camera_make",
            "camera_model",
            "lens_model",
            "location",
            "exif",
            "edited_fields",
            "processing",
            "files",
            "albums",
            "created_at",
            "updated_at",
        ]
        read_only_fields = fields

    @extend_schema_field(LocationSerializer(allow_null=True))
    def get_location(self, asset: Asset) -> dict[str, float] | None:
        if asset.latitude is None or asset.longitude is None:
            return None
        return {"lat": asset.latitude, "lon": asset.longitude}

    @extend_schema_field(AssetFileInfoSerializer(many=True))
    def get_files(self, asset: Asset) -> list[dict[str, Any]]:
        from .services import content_type

        return [
            {
                "role": f.role,
                "filename": f.filename,
                "size": f.blob.size,
                "mime_type": content_type(f),
            }
            for f in asset.files.select_related("blob").order_by("role")
        ]

    @extend_schema_field(AlbumRefSerializer(many=True))
    def get_albums(self, asset: Asset) -> list[dict[str, Any]]:
        """当前用户自己的、包含这张照片的相册。"""
        entries = asset.album_entries.filter(album__owner=self.context["user"]).order_by(
            "album__title"
        )
        return [
            {"id": album_id, "title": title}
            for album_id, title in entries.values_list("album__id", "album__title")
        ]


class AssetUpdateSerializer(serializers.Serializer):
    is_favorite = serializers.BooleanField(required=False)
    description = serializers.CharField(required=False, allow_blank=True, max_length=10000)
    # 保留原始字符串中的时区偏移，用于计算拍摄地当地日期（DRF 的 DateTimeField 会换成服务器时区）
    taken_at = serializers.CharField(required=False, max_length=40)
    location = LocationSerializer(required=False, allow_null=True)

    def validate_taken_at(self, value: str) -> Any:
        parsed = parse_datetime(value)
        if parsed is None or parsed.utcoffset() is None:
            raise serializers.ValidationError("应为带时区的 ISO 8601 时间")
        return parsed


# delete 移入回收站；restore 从回收站恢复（Web 删除后的“撤销”，回收站页面在 M2）
BATCH_ACTIONS = ("favorite", "unfavorite", "delete", "restore", "add_to_album")


class BatchSerializer(serializers.Serializer):
    action = serializers.ChoiceField(BATCH_ACTIONS)
    asset_ids = serializers.ListField(
        child=serializers.UUIDField(), min_length=1, max_length=settings.BATCH_MAX_ITEMS
    )
    album_id = serializers.UUIDField(required=False)

    def validate(self, attrs: dict[str, Any]) -> dict[str, Any]:
        if attrs["action"] == "add_to_album" and not attrs.get("album_id"):
            raise serializers.ValidationError({"album_id": "add_to_album 需要 album_id"})
        return attrs


class BatchResultSerializer(serializers.Serializer):
    updated = serializers.IntegerField()


class DownloadRequestSerializer(serializers.Serializer):
    asset_ids = serializers.ListField(
        child=serializers.UUIDField(), min_length=1, max_length=settings.BATCH_MAX_ITEMS
    )


class DownloadTicketSerializer(serializers.Serializer):
    url = serializers.CharField(help_text="用浏览器打开（GET）即开始下载 zip；只能由同一用户使用")
    expires_in = serializers.IntegerField(help_text="有效期（秒）")
