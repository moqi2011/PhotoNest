from collections.abc import Sequence
from typing import Any, cast

from django.contrib.auth import authenticate, login, logout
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

from .models import Device, User
from .serializers import (
    LoginSerializer,
    MeSerializer,
    TokenLoginSerializer,
    TokenPairSerializer,
    TokenRefreshSerializer,
)
from .tokens import InvalidRefreshToken, issue_tokens, rotate_refresh_token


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

    @extend_schema(request=TokenLoginSerializer, responses=TokenPairSerializer)
    def post(self, request: Request) -> Response:
        serializer = TokenLoginSerializer(data=request.data)
        serializer.is_valid(raise_exception=True)
        data: dict[str, Any] = serializer.validated_data
        user = _authenticate(request, data["username"], data["password"])
        device = Device.objects.create(user=user, **data["device"])
        tokens = issue_tokens(device)
        return Response(
            {"access": tokens.access, "refresh": tokens.refresh, "device_id": device.id},
            status=status.HTTP_201_CREATED,
        )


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
        return Response({"access": tokens.access, "refresh": tokens.refresh})


class MeView(RetrieveUpdateAPIView):
    serializer_class = MeSerializer
    http_method_names = ["get", "patch", "head", "options"]

    def get_object(self) -> User:
        # IsAuthenticated 已保证这里是已登录的 User
        return cast(User, self.request.user)
