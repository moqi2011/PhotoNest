"""相册接口（文档 04 第 3.2 节"相册"）。M1a 只有个人相册，成员与共享在 M2。"""

from __future__ import annotations

from collections.abc import Sequence
from typing import Any
from uuid import UUID

from django.shortcuts import get_object_or_404
from drf_spectacular.utils import extend_schema
from rest_framework import status
from rest_framework.request import Request
from rest_framework.response import Response
from rest_framework.views import APIView

from apps.core.exceptions import APIError
from apps.core.pagination import StandardPagination, keyset_paginate
from apps.core.permissions import OwnedQuerySetMixin, request_user
from apps.library.models import Asset
from apps.library.serializers import AssetPageSerializer
from apps.library.services import media_urls, thumbhash_b64
from apps.library.views import timeline_payload

from . import serializers, services
from .models import Album


class InvalidCover(APIError):
    default_code = "invalid_cover"
    default_detail = "封面必须是相册中的照片"


def album_payload(albums: Sequence[Album]) -> Any:
    """序列化一批相册（已经过 services.with_summary），封面 URL 批量生成。"""
    covers = services.cover_ids(albums)
    assets = {a.id: a for a in Asset.objects.filter(id__in={c for c in covers.values() if c})}
    urls = media_urls(list(assets.values()))
    cover_data = {
        album_id: {
            "id": asset_id,
            "thumbhash": thumbhash_b64(assets[asset_id]),
            "urls": urls[asset_id],
        }
        for album_id, asset_id in covers.items()
        if asset_id in assets
    }
    return serializers.AlbumSerializer(albums, many=True, context={"covers": cover_data}).data


class AlbumMixin(OwnedQuerySetMixin):
    def scope_queryset(self, user: Any) -> Any:
        return services.visible_albums(user)

    def get_album(self, pk: UUID) -> Album:
        return get_object_or_404(services.with_summary(self.get_queryset()), pk=pk)


class AlbumListView(AlbumMixin, APIView):
    @extend_schema(
        operation_id="albums_list",
        parameters=[serializers.AlbumListQuerySerializer],
        responses=serializers.AlbumPageSerializer,
    )
    def get(self, request: Request) -> Response:
        """我的相册，最近更新的在前，page/page_size 分页。共享相册（shared_with_me）在 M2 实现。"""
        query = serializers.AlbumListQuerySerializer(data=request.query_params)
        query.is_valid(raise_exception=True)
        queryset = services.with_summary(self.get_queryset()).order_by("-updated_at", "-id")
        if query.validated_data["scope"] == "shared_with_me":
            queryset = queryset.none()
        paginator = StandardPagination()
        page = paginator.paginate_queryset(queryset, request, view=self) or []
        return paginator.get_paginated_response(album_payload(page))

    @extend_schema(
        request=serializers.AlbumCreateSerializer,
        responses={201: serializers.AlbumSerializer},
    )
    def post(self, request: Request) -> Response:
        data = serializers.AlbumCreateSerializer(data=request.data)
        data.is_valid(raise_exception=True)
        album = services.create_album(request_user(request), data.validated_data)
        return Response(
            album_payload([self.get_album(album.id)])[0], status=status.HTTP_201_CREATED
        )


class AlbumDetailView(AlbumMixin, APIView):
    @extend_schema(responses=serializers.AlbumSerializer)
    def get(self, request: Request, pk: UUID) -> Response:
        return Response(album_payload([self.get_album(pk)])[0])

    @extend_schema(request=serializers.AlbumUpdateSerializer, responses=serializers.AlbumSerializer)
    def patch(self, request: Request, pk: UUID) -> Response:
        album = services.get_editable_album(request_user(request), pk)
        data = serializers.AlbumUpdateSerializer(data=request.data, partial=True)
        data.is_valid(raise_exception=True)
        changes = dict(data.validated_data)
        if "cover_asset_id" in changes:
            cover_id = changes.pop("cover_asset_id")
            if cover_id is not None and services.validate_cover(album, cover_id) is None:
                raise InvalidCover()
            changes["cover_asset_id"] = cover_id
        services.update_album(album, changes)
        return Response(album_payload([self.get_album(pk)])[0])

    @extend_schema(responses={204: None})
    def delete(self, request: Request, pk: UUID) -> Response:
        """只删除相册和引用关系，不删除任何照片。"""
        services.get_editable_album(request_user(request), pk).delete()
        return Response(status=status.HTTP_204_NO_CONTENT)


class AlbumAssetsView(AlbumMixin, APIView):
    @extend_schema(
        parameters=[serializers.AlbumAssetsQuerySerializer], responses=AssetPageSerializer
    )
    def get(self, request: Request, pk: UUID) -> Response:
        """相册内容，按相册的 sort_order 排序，游标分页。"""
        album = get_object_or_404(self.get_queryset(), pk=pk)
        query = serializers.AlbumAssetsQuerySerializer(data=request.query_params)
        query.is_valid(raise_exception=True)
        entries, key, key_type, descending = services.entries_for_listing(album)
        page = keyset_paginate(
            entries,
            key=key,
            key_type=key_type,
            descending=descending,
            cursor=query.validated_data.get("cursor"),
            page_size=query.validated_data["page_size"],
        )
        return Response(timeline_payload([e.asset for e in page.items], page.next_cursor))

    @extend_schema(
        request=serializers.AlbumAssetIdsSerializer,
        responses=serializers.AlbumAddResultSerializer,
    )
    def post(self, request: Request, pk: UUID) -> Response:
        """添加照片。只能加自己的照片；有任何一个不存在或不是自己的，整批不执行并返回 404。"""
        user = request_user(request)
        album = services.get_editable_album(user, pk)
        data = serializers.AlbumAssetIdsSerializer(data=request.data)
        data.is_valid(raise_exception=True)
        added = services.add_assets(album, user, data.validated_data["asset_ids"])
        return Response({"added": added})


class AlbumAssetsRemoveView(APIView):
    # 用 POST 而不是带 body 的 DELETE：OpenAPI 3.0 不定义 DELETE 的 body，
    # 生成的客户端（Web、iOS）无法传 asset_ids，有的代理也会丢掉它
    @extend_schema(
        request=serializers.AlbumAssetIdsSerializer,
        responses=serializers.AlbumRemoveResultSerializer,
    )
    def post(self, request: Request, pk: UUID) -> Response:
        """移除照片（不删除照片本身）。不在相册中的 ID 忽略。"""
        album = services.get_editable_album(request_user(request), pk)
        data = serializers.AlbumAssetIdsSerializer(data=request.data)
        data.is_valid(raise_exception=True)
        removed = services.remove_assets(album, data.validated_data["asset_ids"])
        return Response({"removed": removed})
