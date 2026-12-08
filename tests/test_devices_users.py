"""设备管理（需求 A-4）与用户目录（文档 04 第 3.2 节）。"""

from datetime import timedelta

import pytest
from django.utils import timezone
from rest_framework.test import APIClient

from apps.accounts.models import Device

from .factories import DeviceFactory, UserFactory
from .test_auth import obtain_tokens

pytestmark = pytest.mark.django_db


def bearer(access: str) -> APIClient:
    client = APIClient()
    client.credentials(HTTP_AUTHORIZATION=f"Bearer {access}")
    return client


class TestDevices:
    def test_list_marks_current_and_hides_revoked(self, user, other_user):
        tokens = obtain_tokens(APIClient(), user.username).json()
        now = timezone.now()
        three_days_ago = now - timedelta(days=3)
        older = DeviceFactory.create(user=user, name="旧 iPad", last_seen_at=three_days_ago)
        never = DeviceFactory.create(user=user, name="没用过", last_seen_at=None)
        DeviceFactory.create(user=user, name="已注销", revoked_at=now)
        DeviceFactory.create(user=other_user, name="别人的")

        data = bearer(tokens["access"]).get("/api/v1/devices").json()
        assert data["count"] == 3
        # 最近使用的在前，从未使用过的排最后
        assert [d["id"] for d in data["results"]] == [
            tokens["device_id"],
            str(older.id),
            str(never.id),
        ]
        assert [d["is_current"] for d in data["results"]] == [True, False, False]
        current = data["results"][0]
        assert current["name"] == "妈妈的 iPhone"
        assert current["model"] == "iPhone17,1"
        assert current["last_seen_at"].endswith("Z")
        assert "refresh_token_jti" not in current

    def test_web_session_has_no_current_device(self, auth_client, user):
        DeviceFactory.create(user=user)
        results = auth_client.get("/api/v1/devices").json()["results"]
        assert [d["is_current"] for d in results] == [False]

    def test_revoke_other_device(self, user):
        phone = obtain_tokens(APIClient(), user.username).json()
        ipad = obtain_tokens(APIClient(), user.username).json()

        response = bearer(phone["access"]).delete(f"/api/v1/devices/{ipad['device_id']}")
        assert response.status_code == 204
        device = Device.objects.get(id=ipad["device_id"])
        assert device.revoked_at is not None
        assert device.refresh_token_jti == ""

        # 被注销的设备：Access Token 立即失效，Refresh Token 不能再换新
        assert bearer(ipad["access"]).get("/api/v1/me").status_code == 401
        refresh = APIClient().post(
            "/api/v1/auth/token/refresh", {"refresh": ipad["refresh"]}, format="json"
        )
        assert refresh.status_code == 401
        # 其他设备不受影响
        assert bearer(phone["access"]).get("/api/v1/me").status_code == 200
        ids = [d["id"] for d in bearer(phone["access"]).get("/api/v1/devices").json()["results"]]
        assert ids == [phone["device_id"]]

    def test_revoke_current_device_logs_out(self, user):
        tokens = obtain_tokens(APIClient(), user.username).json()
        client = bearer(tokens["access"])
        assert client.delete(f"/api/v1/devices/{tokens['device_id']}").status_code == 204
        assert client.get("/api/v1/me").status_code == 401

    def test_revoke_twice_is_404(self, auth_client, user):
        device = DeviceFactory.create(user=user)
        assert auth_client.delete(f"/api/v1/devices/{device.id}").status_code == 204
        assert auth_client.delete(f"/api/v1/devices/{device.id}").status_code == 404

    def test_other_users_device_is_404(self, auth_client, other_user):
        device = DeviceFactory.create(user=other_user)
        response = auth_client.delete(f"/api/v1/devices/{device.id}")
        assert response.status_code == 404
        device.refresh_from_db()
        assert device.revoked_at is None


class TestUserDirectory:
    def test_lists_active_others_only(self, auth_client, user):
        alice = UserFactory.create(username="alice", display_name="妈妈")
        bob = UserFactory.create(username="bob", display_name="爸爸")
        UserFactory.create(username="carol", is_active=False)

        data = auth_client.get("/api/v1/users").json()
        assert data["count"] == 2
        assert data["results"] == [
            {"id": str(alice.id), "username": "alice", "display_name": "妈妈"},
            {"id": str(bob.id), "username": "bob", "display_name": "爸爸"},
        ]

    @pytest.mark.parametrize(("q", "expected"), [("ALI", ["alice"]), ("爸", ["bob"]), ("zz", [])])
    def test_search(self, auth_client, q, expected):
        UserFactory.create(username="alice", display_name="妈妈")
        UserFactory.create(username="bob", display_name="爸爸")
        results = auth_client.get("/api/v1/users", {"q": q}).json()["results"]
        assert [u["username"] for u in results] == expected

    def test_exposes_no_private_fields(self, auth_client):
        UserFactory.create(storage_quota=10**12)
        (entry,) = auth_client.get("/api/v1/users").json()["results"]
        assert set(entry) == {"id", "username", "display_name"}


@pytest.mark.parametrize(
    ("method", "path"),
    [
        ("get", "/api/v1/devices"),
        ("delete", "/api/v1/devices/0193a3b0-0000-7000-8000-000000000000"),
        ("get", "/api/v1/users"),
    ],
)
def test_requires_login(api_client, method, path):
    assert getattr(api_client, method)(path).status_code == 401
