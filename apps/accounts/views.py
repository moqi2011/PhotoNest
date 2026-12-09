from collections.abc import Sequence
from typing import Any, cast
from uuid import UUID

from django.contrib.auth import authenticate, login, logout
from django.db.models import F, Q, QuerySet
from django.shortcuts import get_object_or_404
from django.utils import timezone
from django.utils.decorators import method_decorator
from django.views.decorators.csrf import csrf_protect, ensure_csrf_cookie
from drf_spectacular.utils import extend_schema
from rest_framework import status
from rest_framework.generics import RetrieveUpdateAPIView
from rest_framework.permissions import AllowAny
from rest_framework.request import Request
from rest_framework.response import Response
from rest_framework.throttling import BaseThrottle, ScopedRateThrottle
from rest_framework.views import APIView

from apps.core.exceptions import APIError
from apps.core.pagination import StandardPagination
from apps.core.permissions import OwnedQuerySetMixin, request_user

from .models import Device, User
from .serializers import (
    DevicePageSerializer,
    DeviceSerializer,
    LoginSerializer,
    MeSerializer,
    TokenLoginSerializer,
    TokenPairSerializer,
    TokenRefreshSerializer,
    UserDirectoryPageSerializer,
    UserDirectoryQuerySerializer,
    UserDirectorySerializer,
)
from .tokens import (
    DEVICE_CLAIM,
    InvalidRefreshToken,
    TokenPair,
    issue_tokens,
    rotate_refresh_token,
)


class InvalidCredentials(APIError):
    status_code = status.HTTP_401_UNAUTHORIZED
    default_code = "invalid_credentials"
    default_detail = "用户名或密码错误"


class LoginLocked(APIError):
    status_code = status.HTTP_429_TOO_MANY_REQUESTS
    default_code = "login_locked"
    default_detail = "登录失败次数过多，请 15 分钟后再试"


class InvalidToken(APIError):
    status_code = status.HTTP_401_UNAUTHORIZED
    default_code = "token_invalid"
    default_detail = "登录已失效，请重新登录"


def _authenticate(request: Request, username: str, password: str) -> User:
    # 传入 request，django-axes 才能按 IP 与用户名记录失败次数
    user = authenticate(request, username=username, password=password)
    if getattr(request, "axes_locked_out", False):
        raise LoginLocked()
    if not isinstance(user, User) or not user.is_active:
        raise InvalidCredentials()
    return user


class LoginThrottleMixin:
    throttle_classes: Sequence[type[BaseThrottle]] = (ScopedRateThrottle,)
    throttle_scope = "login"


@method_decorator(ensure_csrf_cookie, name="dispatch")
class CsrfView(APIView):
    """Web 前端启动时调用，取得 csrftoken Cookie。"""

    authentication_classes = ()
    permission_classes = (AllowAny,)

    @extend_schema(request=None, responses={204: None})
    def get(self, request: Request) -> Response:
        return Response(status=status.HTTP_204_NO_CONTENT)


@method_decorator(csrf_protect, name="dispatch")
class SessionLoginView(LoginThrottleMixin, APIView):
    """Web 登录。DRF 对未登录请求不检查 CSRF，这里显式开启，防止登录 CSRF。"""

    authentication_classes = ()
    permission_classes = (AllowAny,)

    @extend_schema(request=LoginSerializer, responses=MeSerializer)
    def post(self, request: Request) -> Response:
        serializer = LoginSerializer(data=request.data)
        serializer.is_valid(raise_exception=True)
        user = _authenticate(request, **serializer.validated_data)
        login(request, user)
        return Response(MeSerializer(user).data)


class SessionLogoutView(APIView):
    @extend_schema(request=None, responses={204: None})
    def post(self, request: Request) -> Response:
        logout(request)
        return Response(status=status.HTTP_204_NO_CONTENT)


class TokenLoginView(LoginThrottleMixin, APIView):
    """iOS 登录：每次登录登记一台新设备，返回绑定该设备的 Token。"""

    authentication_classes = ()
    permission_classes = (AllowAny,)

    # 登录即登记一台新设备，返回 201
    @extend_schema(request=TokenLoginSerializer, responses={201: TokenPairSerializer})
    def post(self, request: Request) -> Response:
        serializer = TokenLoginSerializer(data=request.data)
        serializer.is_valid(raise_exception=True)
        data: dict[str, Any] = serializer.validated_data
        user = _authenticate(request, data["username"], data["password"])
        device = Device.objects.create(user=user, **data["device"])
        tokens = issue_tokens(device)
        return Response(_token_body(tokens), status=status.HTTP_201_CREATED)


class TokenRefreshView(APIView):
    authentication_classes = ()
    permission_classes = (AllowAny,)

    @extend_schema(request=TokenRefreshSerializer, responses=TokenPairSerializer)
    def post(self, request: Request) -> Response:
        serializer = TokenRefreshSerializer(data=request.data)
        serializer.is_valid(raise_exception=True)
        try:
            tokens = rotate_refresh_token(serializer.validated_data["refresh"])
        except InvalidRefreshToken:
            raise InvalidToken() from None
        return Response(_token_body(tokens))


def _token_body(tokens: TokenPair) -> dict[str, Any]:
    # 登录与刷新返回同样的字段（TokenPairSerializer），iOS 用同一个类型解析
    return {"access": tokens.access, "refresh": tokens.refresh, "device_id": tokens.device_id}


class MeView(RetrieveUpdateAPIView):
    serializer_class = MeSerializer
    http_method_names = ["get", "patch", "head", "options"]

    def get_object(self) -> User:
        # IsAuthenticated 已保证这里是已登录的 User
        return cast(User, self.request.user)


def _current_device_id(request: Request) -> UUID | None:
    """iOS 请求的 JWT 中带有 device_id；Web（Session）请求没有。"""
    auth = request.auth
    device_id = auth.get(DEVICE_CLAIM) if hasattr(auth, "get") else None
    return UUID(str(device_id)) if device_id else None


class DeviceMixin(OwnedQuerySetMixin):
    def scope_queryset(self, user: Any) -> QuerySet[Device]:
        """自己的、未注销的设备。已注销的设备不再显示。"""
        return Device.objects.filter(user=user, revoked_at__isnull=True)


class DeviceListView(DeviceMixin, APIView):
    @extend_schema(operation_id="devices_list", responses=DevicePageSerializer)
    def get(self, request: Request) -> Response:
        """我的已登录设备，最近使用的在前。"""
        queryset = self.get_queryset().order_by(
            F("last_seen_at").desc(nulls_last=True), "-created_at"
        )
        paginator = StandardPagination()
        page = paginator.paginate_queryset(queryset, request, view=self) or []
        context = {"current_device_id": _current_device_id(request)}
        return paginator.get_paginated_response(
            DeviceSerializer(page, many=True, context=context).data
        )


class DeviceDetailView(DeviceMixin, APIView):
    @extend_schema(responses={204: None})
    def delete(self, request: Request, pk: UUID) -> Response:
        """注销设备：Refresh Token 立即失效，Access Token 下一次请求即被拒绝（401）。

        可以注销当前设备，相当于 iOS 端退出登录。
        """
        device = get_object_or_404(self.get_queryset(), pk=pk)
        device.revoked_at = timezone.now()
        device.refresh_token_jti = ""
        device.save(update_fields=["revoked_at", "refresh_token_jti"])
        return Response(status=status.HTTP_204_NO_CONTENT)


class UserDirectoryView(APIView):
    @extend_schema(
        operation_id="users_list",
        parameters=[UserDirectoryQuerySerializer],
        responses=UserDirectoryPageSerializer,
    )
    def get(self, request: Request) -> Response:
        """用户目录，用于邀请共享相册成员。只列出启用的其他用户，不含自己。"""
        query = UserDirectoryQuerySerializer(data=request.query_params)
        query.is_valid(raise_exception=True)
        queryset = User.objects.filter(is_active=True).exclude(pk=request_user(request).pk)
        if q := query.validated_data.get("q"):
            queryset = queryset.filter(Q(username__icontains=q) | Q(display_name__icontains=q))
        queryset = queryset.order_by("username")
        paginator = StandardPagination()
        page = paginator.paginate_queryset(queryset, request, view=self) or []
        return paginator.get_paginated_response(UserDirectorySerializer(page, many=True).data)
