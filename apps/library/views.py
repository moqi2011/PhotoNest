"""照片库接口（文档 04 第 3.2 节）。所有查询都经过 Asset.objects.owned_by / accessible_by。"""

from __future__ import annotations

from typing import Any
from uuid import UUID

from django.db.models import Count, DateField, F, QuerySet
from django.db.models.functions import Trunc
from django.http import FileResponse, HttpResponse, HttpResponseBase, StreamingHttpResponse
from django.shortcuts import get_object_or_404
from django.urls import reverse
from django.utils import timezone
from drf_spectacular.types import OpenApiTypes
from drf_spectacular.utils import OpenApiParameter, extend_schema
from rest_framework.exceptions import NotFound
from rest_framework.request import Request
from rest_framework.response import Response
from rest_framework.views import APIView

from apps.core.files import FileContentNegotiation, accel_original
from apps.core.pagination import keyset_paginate
from apps.core.permissions import OwnedQuerySetMixin, request_user

from . import serializers, services
from .models import Asset, AssetFile, AssetType, FileRole


def timeline_payload(
    page_items: list[Asset], next_cursor: str | None, context: dict[str, Any] | None = None
) -> dict[str, Any]:
    ctx = {"urls": services.media_urls(page_items), **(context or {})}
    return {
        "results": serializers.AssetListItemSerializer(page_items, many=True, context=ctx).data,
        "next_cursor": next_cursor,
    }


class AssetListView(APIView):
    @extend_schema(
        operation_id="assets_list",
        parameters=[serializers.TimelineQuerySerializer],
        responses=serializers.AssetPageSerializer,
    )
    def get(self, request: Request) -> Response:
        """时间线：按拍摄时间从新到旧，游标分页。"""
        query = serializers.TimelineQuerySerializer(data=request.query_params)
        query.is_valid(raise_exception=True)
        params = query.validated_data
        queryset = services.apply_filters(Asset.objects.owned_by(request_user(request)), params)
        page = keyset_paginate(
            queryset,
            key="taken_at",
            key_type="datetime",
            descending=True,
            cursor=params.get("cursor"),
            page_size=params["page_size"],
        )
        return Response(timeline_payload(page.items, page.next_cursor))


class AssetBucketsView(APIView):
    @extend_schema(
        parameters=[serializers.BucketQuerySerializer],
        responses=serializers.BucketListSerializer,
    )
    def get(self, request: Request) -> Response:
        """按拍摄地当地日期统计每月/每天的数量，从新到旧。Web 用它画时间轴和滚动占位。"""
        query = serializers.BucketQuerySerializer(data=request.query_params)
        query.is_valid(raise_exception=True)
        params = query.validated_data
        queryset = services.apply_filters(Asset.objects.owned_by(request_user(request)), params)
        if params["granularity"] == "month":
            bucket: Any = Trunc("local_date", "month", output_field=DateField())
        else:
            bucket = F("local_date")
        rows = (
            queryset.order_by()
            .annotate(bucket=bucket)
            .values("bucket")
            .annotate(count=Count("id"))
            .order_by("-bucket")
        )
        return Response({"buckets": [{"date": r["bucket"], "count": r["count"]} for r in rows]})


class AssetMixin(OwnedQuerySetMixin):
    def scope_queryset(self, user: Any) -> QuerySet[Asset]:
        return Asset.objects.accessible_by(user)

    def get_asset(self, pk: UUID) -> Asset:
        return get_object_or_404(self.get_queryset(), pk=pk)


class AssetDetailView(AssetMixin, APIView):
    def _payload(self, request: Request, asset: Asset) -> dict[str, Any]:
        context = {"urls": services.media_urls([asset]), "user": request_user(request)}
        return serializers.AssetDetailSerializer(asset, context=context).data

    @extend_schema(responses=serializers.AssetDetailSerializer)
    def get(self, request: Request, pk: UUID) -> Response:
        return Response(self._payload(request, self.get_asset(pk)))

    @extend_schema(
        request=serializers.AssetUpdateSerializer, responses=serializers.AssetDetailSerializer
    )
    def patch(self, request: Request, pk: UUID) -> Response:
        """收藏、备注、手动修正拍摄时间/位置。只有照片的所有者可以修改。"""
        asset = get_object_or_404(Asset.objects.owned_by(request_user(request)), pk=pk)
        data = serializers.AssetUpdateSerializer(data=request.data)
        data.is_valid(raise_exception=True)
        services.update_asset(asset, data.validated_data)
        return Response(self._payload(request, asset))


class AssetBatchView(APIView):
    @extend_schema(request=serializers.BatchSerializer, responses=serializers.BatchResultSerializer)
    def post(self, request: Request) -> Response:
        """批量操作。asset_ids 中有任何一个不存在或不是自己的照片时整批不执行，返回 404。"""
        from apps.albums import services as album_services

        data = serializers.BatchSerializer(data=request.data)
        data.is_valid(raise_exception=True)
        params = data.validated_data
        user = request_user(request)
        if params["action"] == "add_to_album":
            album = album_services.get_editable_album(user, params["album_id"])
            updated = album_services.add_assets(album, user, params["asset_ids"])
        else:
            updated = services.batch_update(user, params["action"], params["asset_ids"])
        return Response({"updated": updated})


INLINE_PARAM = OpenApiParameter(
    "inline",
    OpenApiTypes.BOOL,
    description="为 true 时 Content-Disposition 为 inline，浏览器直接显示/播放",
)


class AssetFileView(AssetMixin, APIView):
    content_negotiation_class = FileContentNegotiation

    @extend_schema(
        parameters=[INLINE_PARAM],
        responses={(200, "*/*"): OpenApiTypes.BINARY},
    )
    def get(self, request: Request, pk: UUID, role: str) -> HttpResponse:
        """原文件，由 Nginx 通过 X-Accel-Redirect 发送（支持 Range）。"""
        asset = self.get_asset(pk)
        if role not in FileRole.values:
            raise services.AssetsNotFound("照片中没有这个文件")
        file = get_object_or_404(AssetFile.objects.select_related("blob"), asset=asset, role=role)
        return accel_original(
            file.blob_id,
            file.blob.ext,
            services.download_name(file),
            services.content_type(file),
            inline=request.query_params.get("inline") in ("1", "true"),
        )


class AssetDownloadView(AssetMixin, APIView):
    content_negotiation_class = FileContentNegotiation

    @extend_schema(responses={(200, "*/*"): OpenApiTypes.BINARY})
    def get(self, request: Request, pk: UUID) -> HttpResponseBase:
        """下载原文件。Live Photo 把图片和视频打包成 zip。"""
        asset = self.get_asset(pk)
        files = {f.role: f for f in asset.files.select_related("blob")}
        original = files.get(FileRole.ORIGINAL)
        if original is None:
            raise services.AssetsNotFound("照片缺少原文件")
        if asset.type == AssetType.LIVE_PHOTO and FileRole.LIVE_VIDEO in files:
            archive = services.live_photo_zip([original, files[FileRole.LIVE_VIDEO]])
            stem = services.download_name(original).rsplit(".", 1)[0]
            return FileResponse(
                archive, as_attachment=True, filename=f"{stem}.zip", content_type="application/zip"
            )
        return accel_original(
            original.blob_id,
            original.blob.ext,
            services.download_name(original),
            services.content_type(original),
        )


class AssetDownloadRequestView(APIView):
    @extend_schema(
        operation_id="assets_download_request",
        request=serializers.DownloadRequestSerializer,
        responses=serializers.DownloadTicketSerializer,
    )
    def post(self, request: Request) -> Response:
        """批量下载第一步：登记要下载的照片，返回下载地址。

        有任何一张不存在或不是自己的照片时返回 404（与批量操作一样）。
        浏览器打开返回的地址即开始下载，zip 边生成边发送，不受照片总大小限制。
        """
        data = serializers.DownloadRequestSerializer(data=request.data)
        data.is_valid(raise_exception=True)
        token = services.create_download(request_user(request), data.validated_data["asset_ids"])
        url = reverse("asset-download-archive", kwargs={"token": token})
        return Response({"url": url, "expires_in": services.DOWNLOAD_TTL})


class AssetDownloadArchiveView(APIView):
    content_negotiation_class = FileContentNegotiation

    @extend_schema(
        operation_id="assets_download_archive",
        responses={(200, "application/zip"): OpenApiTypes.BINARY},
    )
    def get(self, request: Request, token: str) -> HttpResponseBase:
        """批量下载第二步：按第一步登记的照片生成 zip。链接 10 分钟内有效，只能由同一用户使用。"""
        entries = services.download_entries(request_user(request), token)
        if entries is None:
            raise NotFound("下载链接无效或已过期，请重新下载")
        stamp = timezone.localtime().strftime("%Y%m%d-%H%M%S")
        response = StreamingHttpResponse(
            services.aiter_in_thread(services.stream_zip(entries)),
            content_type="application/zip",
        )
        response["Content-Disposition"] = f'attachment; filename="PhotoNest-{stamp}.zip"'
        response["Cache-Control"] = "private, no-store"
        # 不让 Nginx 先把整个 zip 缓存到磁盘再转发（默认最多 1GB 临时文件，超过后会限速）
        response["X-Accel-Buffering"] = "no"
        return response
