from typing import Any

import redis
from django.conf import settings
from django.db import connection
from drf_spectacular.utils import extend_schema, inline_serializer
from rest_framework import serializers
from rest_framework.permissions import AllowAny
from rest_framework.request import Request
from rest_framework.response import Response
from rest_framework.views import APIView

import photonest

from .storage import originals_volume_ok


def database_ok() -> bool:
    try:
        with connection.cursor() as cursor:
            cursor.execute("SELECT 1")
        return True
    except Exception:
        return False


def redis_ok() -> bool:
    try:
        client = redis.Redis.from_url(
            settings.REDIS_URL, socket_connect_timeout=0.5, socket_timeout=0.5
        )
        return bool(client.ping())
    except Exception:
        return False


class PingView(APIView):
    """无需登录。iOS 用来判断内网/外网地址是否可达，Compose 用作健康检查。

    只有数据库不可用时返回 503；NAS 或 Redis 不可用时服务仍可浏览，只在 checks 中标出。
    """

    authentication_classes = ()
    permission_classes = (AllowAny,)

    @extend_schema(
        responses=inline_serializer(
            "Ping",
            {
                "status": serializers.ChoiceField(["ok", "degraded", "down"]),
                "version": serializers.CharField(),
                "server_id": serializers.CharField(),
                "checks": serializers.DictField(child=serializers.BooleanField()),
            },
        )
    )
    def get(self, request: Request) -> Response:
        checks = {
            "database": database_ok(),
            "redis": redis_ok(),
            "originals": originals_volume_ok(),
        }
        if not checks["database"]:
            status_text, http_status = "down", 503
        elif all(checks.values()):
            status_text, http_status = "ok", 200
        else:
            status_text, http_status = "degraded", 200
        body: dict[str, Any] = {
            "status": status_text,
            "version": photonest.__version__,
            "server_id": settings.SERVER_ID,
            "checks": checks,
        }
        return Response(body, status=http_status)


class FeaturesView(APIView):
    """客户端据此显示或隐藏功能入口（文档 03 第 10.1 节）。"""

    @extend_schema(
        responses=inline_serializer(
            "Features",
            {
                "ai": serializers.BooleanField(),
                "transcode": serializers.BooleanField(),
                "map": serializers.BooleanField(),
            },
        )
    )
    def get(self, request: Request) -> Response:
        return Response(
            {
                "ai": settings.AI_ENABLED,
                # 视频转码与地图在 M3 实现
                "transcode": False,
                "map": False,
            }
        )
