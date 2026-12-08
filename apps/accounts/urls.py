from django.urls import path

from . import views

urlpatterns = [
    path("auth/csrf", views.CsrfView.as_view(), name="auth-csrf"),
    path("auth/login", views.SessionLoginView.as_view(), name="auth-login"),
    path("auth/logout", views.SessionLogoutView.as_view(), name="auth-logout"),
    path("auth/token", views.TokenLoginView.as_view(), name="auth-token"),
    path("auth/token/refresh", views.TokenRefreshView.as_view(), name="auth-token-refresh"),
    path("me", views.MeView.as_view(), name="me"),
    path("devices", views.DeviceListView.as_view(), name="device-list"),
    path("devices/<uuid:pk>", views.DeviceDetailView.as_view(), name="device-detail"),
    path("users", views.UserDirectoryView.as_view(), name="user-directory"),
]
