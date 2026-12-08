from datetime import timedelta
from typing import Any

from django.utils import timezone
from rest_framework_simplejwt.authentication import JWTAuthentication
from rest_framework_simplejwt.exceptions import AuthenticationFailed

from .models import Device
from .tokens import DEVICE_CLAIM

LAST_SEEN_UPDATE_INTERVAL = timedelta(hours=1)


class DeviceJWTAuthentication(JWTAuthentication):
    """在 simplejwt 的基础上检查 Token 所属设备未被注销。"""

    def get_user(self, validated_token: Any) -> Any:
        user = super().get_user(validated_token)

        device_id = validated_token.get(DEVICE_CLAIM)
        device = (
            Device.objects.filter(id=device_id, user_id=user.pk, revoked_at__isnull=True)
            .only("id", "last_seen_at")
            .first()
            if device_id
            else None
        )
        if device is None:
            raise AuthenticationFailed("设备已注销", code="device_revoked")

        now = timezone.now()
        if device.last_seen_at is None or now - device.last_seen_at > LAST_SEEN_UPDATE_INTERVAL:
            Device.objects.filter(id=device.id).update(last_seen_at=now)
        return user
