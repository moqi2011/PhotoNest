from rest_framework import serializers

from apps.core.serializers import APIModelSerializer

from .models import Device, User


class LoginSerializer(serializers.Serializer):
    username = serializers.CharField(max_length=150)
    password = serializers.CharField(max_length=128, trim_whitespace=False, write_only=True)


class DeviceInfoSerializer(serializers.Serializer):
    name = serializers.CharField(max_length=100)
    model = serializers.CharField(max_length=100, required=False, allow_blank=True)
    os_version = serializers.CharField(max_length=50, required=False, allow_blank=True)
    app_version = serializers.CharField(max_length=50, required=False, allow_blank=True)


class TokenLoginSerializer(LoginSerializer):
    device = DeviceInfoSerializer()


class TokenRefreshSerializer(serializers.Serializer):
    refresh = serializers.CharField()


class TokenPairSerializer(serializers.Serializer):
    access = serializers.CharField()
    refresh = serializers.CharField()
    device_id = serializers.UUIDField()


class MeSerializer(serializers.ModelSerializer):
    class Meta:
        model = User
        fields = ["id", "username", "display_name", "is_staff", "storage_quota", "storage_used"]
        read_only_fields = ["id", "username", "is_staff", "storage_quota", "storage_used"]


class DeviceSerializer(APIModelSerializer):
    is_current = serializers.SerializerMethodField(help_text="是否为发出这个请求的设备")

    class Meta:
        model = Device
        fields = [
            "id",
            "name",
            "model",
            "os_version",
            "app_version",
            "created_at",
            "last_seen_at",
            "is_current",
        ]
        read_only_fields = fields

    def get_is_current(self, device: Device) -> bool:
        return device.id == self.context.get("current_device_id")


class DevicePageSerializer(serializers.Serializer):
    count = serializers.IntegerField()
    next = serializers.URLField(allow_null=True)
    previous = serializers.URLField(allow_null=True)
    results = DeviceSerializer(many=True)


class UserDirectorySerializer(APIModelSerializer):
    """用户目录只给出邀请成员需要的信息。"""

    class Meta:
        model = User
        fields = ["id", "username", "display_name"]
        read_only_fields = fields


class UserDirectoryPageSerializer(serializers.Serializer):
    count = serializers.IntegerField()
    next = serializers.URLField(allow_null=True)
    previous = serializers.URLField(allow_null=True)
    results = UserDirectorySerializer(many=True)


class UserDirectoryQuerySerializer(serializers.Serializer):
    q = serializers.CharField(
        required=False, max_length=150, help_text="按用户名或显示名搜索（包含即可，不区分大小写）"
    )
