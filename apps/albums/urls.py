from django.urls import path

from . import views

urlpatterns = [
    path("albums", views.AlbumListView.as_view(), name="album-list"),
    path("albums/<uuid:pk>", views.AlbumDetailView.as_view(), name="album-detail"),
    path("albums/<uuid:pk>/assets", views.AlbumAssetsView.as_view(), name="album-assets"),
    path(
        "albums/<uuid:pk>/assets/remove",
        views.AlbumAssetsRemoveView.as_view(),
        name="album-assets-remove",
    ),
]
