from typing import Any

from django.conf import settings
from django.utils.dateparse import parse_datetime
from rest_framework import serializers

from apps.core.storage import is_sha256
from apps.library.models import AssetType, FileRole, Subtype


class Sha256Field(serializers.CharField):
    def __init__(self, **kwargs: Any) -> None:
        kwargs.setdefault("max_length", 64)
        super().__init__(**kwargs)

    def to_internal_value(self, data: Any) -> str:
        value = super().to_internal_value(data).lower()
        if not is_sha256(value):
            raise serializers.ValidationError("应为 64 位十六进制 SHA-256")
        return value


# ---- check -------------------------------------------------------------------


class CheckItemSerializer(serializers.Serializer):
    key = serializers.CharField(max_length=255)
    cloud_identifier = serializers.CharField(
        max_length=255, required=False, allow_null=True, allow_blank=True
    )
    sha256 = Sha256Field(required=False, allow_null=True)

    def validate(self, attrs: dict[str, Any]) -> dict[str, Any]:
        if not attrs.get("cloud_identifier") and not attrs.get("sha256"):
            raise serializers.ValidationError("cloud_identifier 与 sha256 至少提供一个")
        return attrs


class CheckRequestSerializer(serializers.Serializer):
    items = serializers.ListField(
        child=CheckItemSerializer(), max_length=settings.UPLOAD_CHECK_MAX_ITEMS
    )


class CheckResultSerializer(serializers.Serializer):
    key = serializers.CharField()
    status = serializers.ChoiceField(["exists", "deleted", "missing"])
    asset_id = serializers.UUIDField(required=False)


class CheckResponseSerializer(serializers.Serializer):
    results = CheckResultSerializer(many=True)


# ---- create ------------------------------------------------------------------


class UploadFileSpecSerializer(serializers.Serializer):
    role = serializers.ChoiceField(FileRole.choices)
    sha256 = Sha256Field()
    size = serializers.IntegerField(min_value=1, max_value=settings.UPLOAD_MAX_FILE_SIZE)
    filename = serializers.CharField(max_length=255, required=False, allow_blank=True, default="")
    mime_type = serializers.CharField(max_length=100, required=False, allow_blank=True, default="")


class LocationSerializer(serializers.Serializer):
    lat = serializers.FloatField(min_value=-90, max_value=90)
    lon = serializers.FloatField(min_value=-180, max_value=180)


class AssetMetaSerializer(serializers.Serializer):
    local_identifier = serializers.CharField(max_length=255, required=False, allow_blank=True)
    cloud_identifier = serializers.CharField(
        max_length=255, required=False, allow_null=True, allow_blank=True
    )
    # 保留原始字符串（含时区偏移），用于计算拍摄地当地日期
    created_at = serializers.CharField(max_length=40, required=False, allow_null=True)
    location = LocationSerializer(required=False, allow_null=True)
    is_favorite = serializers.BooleanField(required=False, default=False)
    subtypes = serializers.ListField(
        child=serializers.ChoiceField(Subtype.choices),
        required=False,
        default=list,
        max_length=len(Subtype),
    )
    burst_id = serializers.CharField(max_length=255, required=False, allow_null=True)

    def validate_created_at(self, value: str | None) -> str | None:
        if value is None:
            return None
        parsed = parse_datetime(value)
        if parsed is None or parsed.utcoffset() is None:
            raise serializers.ValidationError("应为带时区的 ISO 8601 时间")
        return value


# Asset 类型允许包含的文件角色
_ALLOWED_ROLES = {
    AssetType.PHOTO: {FileRole.ORIGINAL, FileRole.EDITED, FileRole.ADJUSTMENT, FileRole.ALTERNATE},
    AssetType.VIDEO: {FileRole.ORIGINAL, FileRole.EDITED, FileRole.ADJUSTMENT},
    AssetType.LIVE_PHOTO: set(FileRole),
}


class UploadCreateSerializer(serializers.Serializer):
    type = serializers.ChoiceField(AssetType.choices)
    files = serializers.ListField(
        child=UploadFileSpecSerializer(), min_length=1, max_length=len(FileRole)
    )
    meta = AssetMetaSerializer(required=False)

    def validate(self, attrs: dict[str, Any]) -> dict[str, Any]:
        roles = [f["role"] for f in attrs["files"]]
        if len(roles) != len(set(roles)):
            raise serializers.ValidationError({"files": "文件角色不能重复"})
        if FileRole.ORIGINAL not in roles:
            raise serializers.ValidationError({"files": "必须包含 original 文件"})
        if attrs["type"] == AssetType.LIVE_PHOTO and FileRole.LIVE_VIDEO not in roles:
            raise serializers.ValidationError({"files": "实况照片必须包含 live_video 文件"})
        not_allowed = set(roles) - _ALLOWED_ROLES[AssetType(attrs["type"])]
        if not_allowed:
            raise serializers.ValidationError(
                {"files": f"{attrs['type']} 不能包含 {', '.join(sorted(not_allowed))}"}
            )
        attrs.setdefault("meta", {})
        return attrs


class UploadFileStateSerializer(serializers.Serializer):
    role = serializers.CharField()
    total_chunks = serializers.IntegerField()
    received_chunks = serializers.ListField(child=serializers.IntegerField())


class UploadSessionSerializer(serializers.Serializer):
    id = serializers.UUIDField()
    status = serializers.CharField()
    chunk_size = serializers.IntegerField()
    expires_at = serializers.DateTimeField()
    asset_id = serializers.UUIDField(allow_null=True)
    files = UploadFileStateSerializer(many=True)


class UploadCompleteSerializer(serializers.Serializer):
    asset_id = serializers.UUIDField()
