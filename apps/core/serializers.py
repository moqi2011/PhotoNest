"""序列化器基类。

接口中的时间一律以 UTC 输出（如 2026-10-03T00:21:13Z），与服务器时区无关；
拍摄地的时区由 taken_tz_offset 单独给出。DRF 默认按服务器时区（Asia/Shanghai）输出。
"""

from datetime import UTC

from django.db import models
from rest_framework import serializers


class UTCDateTimeField(serializers.DateTimeField):
    def __init__(self, *args: object, **kwargs: object) -> None:
        kwargs.setdefault("default_timezone", UTC)
        super().__init__(*args, **kwargs)  # type: ignore[arg-type]


class APIModelSerializer(serializers.ModelSerializer):
    serializer_field_mapping = {
        **serializers.ModelSerializer.serializer_field_mapping,
        models.DateTimeField: UTCDateTimeField,
    }
