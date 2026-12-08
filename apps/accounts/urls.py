from django.urls import path

from . import views

urlpatterns = [
    path("auth/csrf", views.CsrfView.as_view(), name="auth-csrf"),
    path("auth/login", views.SessionLoginView.as_view(), name="auth-login"),
    path("auth/logout", views.SessionLogoutView.as_view(), name="auth-logout"),
    path("auth/token", views.TokenLoginView.as_view(), name="auth-token"),
    path("auth/token/refresh", views.TokenRefreshView.as_view(), name="auth-token-refresh"),
    path("me", views.MeView.as_view(), name="me"),
]
