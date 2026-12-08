from typing import Any
from uuid import UUID

from django.db.models import QuerySet
from django.shortcuts import get_object_or_404
from drf_spectacular.utils import OpenApiTypes, extend_schema
from rest_framework import status
from rest_framework.request import Request
from rest_framework.response import Response
from rest_framework.views import APIView

from apps.accounts.models import Device, User
from apps.accounts.tokens import DEVICE_CLAIM
from apps.core.permissions import OwnedQuerySetMixin

from . import services
from .models import UploadSession
from .serializers import (
    CheckRequestSerializer,
    CheckResponseSerializer,
    UploadCompleteSerializer,
    UploadCreateSerializer,
    UploadSessionSerializer,
)


def _user(request: Request) -> User:
    user = request.user
    if not isinstance(user, User):  # IsAuthenticated 已保证，这里只为类型收窄
        raise TypeError("需要已登录用户")
    return user


def _device(request: Request) -> Device | None:
    """iOS 请求的 JWT 中带有 device_id；Web（Session）请求没有设备。"""
    auth = request.auth
    device_id = auth.get(DEVICE_CLAIM) if hasattr(auth, "get") else None
    if not device_id:
        return None
    return Device.objects.filter(id=device_id, user=_user(request)).first()


def session_payload(session: UploadSession) -> dict[str, Any]:
    return {
        "id": session.id,
        "status": session.status,
        "chunk_size": session.chunk_size,
        "expires_at": session.expires_at,
        "asset_id": session.asset_id,
        "files": [
            {
                "role": f.role,
                "total_chunks": f.total_chunks,
                "received_chunks": services.received_chunks(f),
            }
            for f in session.files.all()
        ],
    }


class SessionMixin(OwnedQuerySetMixin):
    def scope_queryset(self, user: Any) -> QuerySet[UploadSession]:
        return UploadSession.objects.filter(owner=user)

    def get_session(self, pk: UUID) -> UploadSession:
        return get_object_or_404(self.get_queryset(), pk=pk)


class UploadCheckView(APIView):
    @extend_schema(request=CheckRequestSerializer, responses=CheckResponseSerializer)
    def post(self, request: Request) -> Response:
        serializer = CheckRequestSerializer(data=request.data)
        serializer.is_valid(raise_exception=True)
        results = services.check_items(_user(request), serializer.validated_data["items"])
        return Response({"results": results})


class UploadCreateView(APIView):
    @extend_schema(
        request=UploadCreateSerializer,
        responses={201: UploadSessionSerializer, 200: UploadSessionSerializer},
    )
    def post(self, request: Request) -> Response:
        serializer = UploadCreateSerializer(data=request.data)
        serializer.is_valid(raise_exception=True)
        result = services.create_session(
            _user(request), _device(request), serializer.validated_data
        )
        return Response(
            session_payload(result.session),
            status=status.HTTP_201_CREATED if result.created else status.HTTP_200_OK,
        )


class UploadDetailView(SessionMixin, APIView):
    @extend_schema(responses=UploadSessionSerializer)
    def get(self, request: Request, pk: UUID) -> Response:
        return Response(session_payload(self.get_session(pk)))

    @extend_schema(responses={204: None})
    def delete(self, request: Request, pk: UUID) -> Response:
        services.cancel_session(self.get_session(pk))
        return Response(status=status.HTTP_204_NO_CONTENT)


class UploadChunkView(SessionMixin, APIView):
    """请求体为分片的原始字节，不经过 DRF 解析器，边读边写到磁盘。"""

    @extend_schema(request={"application/octet-stream": OpenApiTypes.BINARY}, responses={204: None})
    def put(self, request: Request, pk: UUID, role: str, index: int) -> Response:
        session = self.get_session(pk)
        raw_length = request.META.get("CONTENT_LENGTH")
        content_length = int(raw_length) if raw_length and raw_length.isdigit() else None
        services.put_chunk(session, role, index, request.stream, content_length)
        return Response(status=status.HTTP_204_NO_CONTENT)


class UploadCompleteView(APIView):
    @extend_schema(request=None, responses=UploadCompleteSerializer)
    def post(self, request: Request, pk: UUID) -> Response:
        asset = services.complete_session(pk, _user(request))
        return Response({"asset_id": asset.id})
