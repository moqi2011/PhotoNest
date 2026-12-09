import pytest
from django.utils import timezone
from rest_framework.test import APIClient

from apps.accounts.models import Device

from .factories import DEFAULT_PASSWORD, UserFactory

pytestmark = pytest.mark.django_db

DEVICE = {"name": "妈妈的 iPhone", "model": "iPhone17,1", "os_version": "26.1"}


def obtain_tokens(client: APIClient, username: str, password: str = DEFAULT_PASSWORD):
    return client.post(
        "/api/v1/auth/token",
        {"username": username, "password": password, "device": DEVICE},
        format="json",
    )


class TestSessionLogin:
    def csrf_client(self) -> tuple[APIClient, str]:
        client = APIClient(enforce_csrf_checks=True)
        response = client.get("/api/v1/auth/csrf")
        assert response.status_code == 204
        return client, client.cookies["csrftoken"].value

    def test_login_and_me(self, user):
        client, token = self.csrf_client()
        response = client.post(
            "/api/v1/auth/login",
            {"username": user.username, "password": DEFAULT_PASSWORD},
            format="json",
            HTTP_X_CSRFTOKEN=token,
        )
        assert response.status_code == 200
        assert response.json()["id"] == str(user.id)

        response = client.get("/api/v1/me")
        assert response.status_code == 200
        assert response.json()["username"] == user.username

    def test_login_requires_csrf(self, user):
        client = APIClient(enforce_csrf_checks=True)
        response = client.post(
            "/api/v1/auth/login",
            {"username": user.username, "password": DEFAULT_PASSWORD},
            format="json",
        )
        assert response.status_code == 403

    def test_wrong_password(self, user):
        client, token = self.csrf_client()
        response = client.post(
            "/api/v1/auth/login",
            {"username": user.username, "password": "wrong"},
            format="json",
            HTTP_X_CSRFTOKEN=token,
        )
        assert response.status_code == 401
        assert response.json()["error"]["code"] == "invalid_credentials"

    def test_inactive_user_cannot_login(self):
        user = UserFactory(is_active=False)
        client, token = self.csrf_client()
        response = client.post(
            "/api/v1/auth/login",
            {"username": user.username, "password": DEFAULT_PASSWORD},
            format="json",
            HTTP_X_CSRFTOKEN=token,
        )
        assert response.status_code == 401

    def test_lockout_after_five_failures(self, user):
        # 共 6 次请求，未触发 10 次/分钟的接口限流，返回的 429 来自 django-axes
        client, token = self.csrf_client()
        for _ in range(5):
            client.post(
                "/api/v1/auth/login",
                {"username": user.username, "password": "wrong"},
                format="json",
                HTTP_X_CSRFTOKEN=token,
            )
        response = client.post(
            "/api/v1/auth/login",
            {"username": user.username, "password": DEFAULT_PASSWORD},
            format="json",
            HTTP_X_CSRFTOKEN=token,
        )
        assert response.status_code == 429
        assert response.json()["error"]["code"] == "login_locked"


class TestTokenLogin:
    def test_obtain_creates_device(self, api_client, user):
        response = obtain_tokens(api_client, user.username)
        assert response.status_code == 201
        body = response.json()
        device = Device.objects.get(id=body["device_id"])
        assert device.user == user
        assert device.name == DEVICE["name"]

        api_client.credentials(HTTP_AUTHORIZATION=f"Bearer {body['access']}")
        assert api_client.get("/api/v1/me").status_code == 200

    def test_refresh_rotates_token(self, api_client, user):
        first = obtain_tokens(api_client, user.username).json()

        response = api_client.post(
            "/api/v1/auth/token/refresh", {"refresh": first["refresh"]}, format="json"
        )
        assert response.status_code == 200
        second = response.json()
        assert second["refresh"] != first["refresh"]
        # 与登录返回的字段相同（文档中都是 TokenPair）
        assert second.keys() == first.keys()
        assert second["device_id"] == first["device_id"]

        # 旧的 Refresh Token 已被轮换，不能再用
        response = api_client.post(
            "/api/v1/auth/token/refresh", {"refresh": first["refresh"]}, format="json"
        )
        assert response.status_code == 401
        assert response.json()["error"]["code"] == "token_invalid"

    def test_revoked_device_rejected(self, api_client, user):
        tokens = obtain_tokens(api_client, user.username).json()
        Device.objects.filter(id=tokens["device_id"]).update(revoked_at=timezone.now())

        api_client.credentials(HTTP_AUTHORIZATION=f"Bearer {tokens['access']}")
        assert api_client.get("/api/v1/me").status_code == 401

        api_client.credentials()
        response = api_client.post(
            "/api/v1/auth/token/refresh", {"refresh": tokens["refresh"]}, format="json"
        )
        assert response.status_code == 401

    def test_garbage_refresh_token(self, api_client):
        response = api_client.post(
            "/api/v1/auth/token/refresh", {"refresh": "not-a-token"}, format="json"
        )
        assert response.status_code == 401


class TestMe:
    def test_update_display_name_only(self, auth_client, user):
        response = auth_client.patch(
            "/api/v1/me",
            {"display_name": "爸爸", "is_staff": True, "storage_quota": 1},
            format="json",
        )
        assert response.status_code == 200
        user.refresh_from_db()
        assert user.display_name == "爸爸"
        assert user.is_staff is False
        assert user.storage_quota is None

    def test_user_pk_is_uuid7(self, user):
        assert user.id.version == 7
