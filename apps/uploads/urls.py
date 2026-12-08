from django.urls import path

from . import views

urlpatterns = [
    path("uploads/check", views.UploadCheckView.as_view(), name="upload-check"),
    path("uploads", views.UploadCreateView.as_view(), name="upload-create"),
    path("uploads/<uuid:pk>", views.UploadDetailView.as_view(), name="upload-detail"),
    path(
        "uploads/<uuid:pk>/files/<str:role>/chunks/<int:index>",
        views.UploadChunkView.as_view(),
        name="upload-chunk",
    ),
    path("uploads/<uuid:pk>/complete", views.UploadCompleteView.as_view(), name="upload-complete"),
]
