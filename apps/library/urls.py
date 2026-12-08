from django.urls import path

from . import views

urlpatterns = [
    path("assets", views.AssetListView.as_view(), name="asset-list"),
    path("assets/buckets", views.AssetBucketsView.as_view(), name="asset-buckets"),
    path("assets/batch", views.AssetBatchView.as_view(), name="asset-batch"),
    path(
        "assets/download",
        views.AssetDownloadRequestView.as_view(),
        name="asset-download-request",
    ),
    path(
        "assets/download/<str:token>",
        views.AssetDownloadArchiveView.as_view(),
        name="asset-download-archive",
    ),
    path("assets/<uuid:pk>", views.AssetDetailView.as_view(), name="asset-detail"),
    path("assets/<uuid:pk>/files/<str:role>", views.AssetFileView.as_view(), name="asset-file"),
    path("assets/<uuid:pk>/download", views.AssetDownloadView.as_view(), name="asset-download"),
]
