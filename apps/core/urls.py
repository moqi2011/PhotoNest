from django.urls import path

from . import views

urlpatterns = [
    path("server/ping", views.PingView.as_view(), name="server-ping"),
    path("server/features", views.FeaturesView.as_view(), name="server-features"),
]
