from django.urls import path

from . import views

urlpatterns = [
    path("assets", views.AssetListView.as_view(), name="asset-list"),
    path("assets/buckets", views.AssetBucketsView.as_view(), name="asset-buckets"),
    path("assets/batch", views.AssetBatchView.as_view(), name="asset-batch"),
    path("assets/<uuid:pk>", views.AssetDetailView.as_view(), name="asset-detail"),
    path("assets/<uuid:pk>/files/<str:role>", views.AssetFileView.as_view(), name="asset-file"),
    path("assets/<uuid:pk>/download", views.AssetDownloadView.as_view(), name="asset-download"),
]
