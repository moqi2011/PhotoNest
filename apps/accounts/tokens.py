"""iOS 的 JWT：Refresh Token 绑定设备并在每次刷新时轮换（文档 02 第 2.1 节）。

Refresh Token 中带有 device_id 声明，Device.refresh_token_jti 记录当前唯一有效的 jti。
刷新时 jti 必须与之相同，否则视为已被轮换掉的旧 Token。设备被注销后，该设备的
Refresh Token 和 Access Token 都立即失效。
"""

from dataclasses import dataclass
from uuid import UUID

from django.db import transaction
from django.utils import timezone
from rest_framework_simplejwt.exceptions import TokenError
from rest_framework_simplejwt.tokens import RefreshToken

from .models import Device

DEVICE_CLAIM = "device_id"


@dataclass
class TokenPair:
    access: str
    refresh: str
    device_id: UUID


class InvalidRefreshToken(Exception):
    pass


def issue_tokens(device: Device) -> TokenPair:
    refresh = RefreshToken.for_user(device.user)
    refresh[DEVICE_CLAIM] = str(device.id)
    device.refresh_token_jti = str(refresh["jti"])
    device.last_seen_at = timezone.now()
    device.save(update_fields=["refresh_token_jti", "last_seen_at"])
    # access_token 会复制 device_id 声明
    return TokenPair(access=str(refresh.access_token), refresh=str(refresh), device_id=device.id)


def rotate_refresh_token(raw_token: str) -> TokenPair:
    try:
        token = RefreshToken(raw_token)  # type: ignore[arg-type]
    except TokenError as exc:
        raise InvalidRefreshToken from exc

    device_id = token.get(DEVICE_CLAIM)
    if not device_id:
        raise InvalidRefreshToken

    with transaction.atomic():
        device = (
            Device.objects.select_for_update()
            .select_related("user")
            .filter(id=device_id, revoked_at__isnull=True)
            .first()
        )
        if (
            device is None
            or not device.user.is_active
            or device.refresh_token_jti != str(token["jti"])
        ):
            raise InvalidRefreshToken
        return issue_tokens(device)
