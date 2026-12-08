import uuid
from io import StringIO

import pytest
from django.core.management import call_command
from django.test import override_settings

from apps.core import views
from apps.core.ids import uuid7
from apps.core.storage import (
    VOLUME_MARKER,
    OriginalsVolumeUnavailable,
    originals_volume_ok,
    require_originals_volume,
)

pytestmark = pytest.mark.django_db


def test_no_missing_migrations():
    out = StringIO()
    call_command("makemigrations", "--check", "--dry-run", stdout=out)


def test_uuid7_is_time_ordered():
    ids = [uuid7() for _ in range(100)]
    assert all(isinstance(i, uuid.UUID) and i.version == 7 for i in ids)
    assert ids == sorted(ids)


class TestPing:
    def test_ok_without_login(self, api_client, monkeypatch):
        monkeypatch.setattr(views, "redis_ok", lambda: True)
        monkeypatch.setattr(views, "originals_volume_ok", lambda: True)
        response = api_client.get("/api/v1/server/ping")
        assert response.status_code == 200
        body = response.json()
        assert body["status"] == "ok"
        assert body["checks"] == {"database": True, "redis": True, "originals": True}
        assert body["server_id"]

    def test_degraded_when_nas_missing(self, api_client, monkeypatch):
        # NAS 不在线时仍可浏览，不能返回 503，否则 iOS 会认为服务器不可达
        monkeypatch.setattr(views, "redis_ok", lambda: True)
        monkeypatch.setattr(views, "originals_volume_ok", lambda: False)
        response = api_client.get("/api/v1/server/ping")
        assert response.status_code == 200
        assert response.json()["status"] == "degraded"

    def test_down_when_database_unavailable(self, api_client, monkeypatch):
        monkeypatch.setattr(views, "database_ok", lambda: False)
        monkeypatch.setattr(views, "redis_ok", lambda: True)
        response = api_client.get("/api/v1/server/ping")
        assert response.status_code == 503


def test_features_requires_login(api_client):
    response = api_client.get("/api/v1/server/features")
    assert response.status_code == 401
    assert response.json()["error"]["code"] == "not_authenticated"


def test_features_ai_disabled_by_default(auth_client):
    response = auth_client.get("/api/v1/server/features")
    assert response.status_code == 200
    assert response.json()["ai"] is False


class TestOriginalsVolume:
    def test_missing_marker(self, settings, tmp_path):
        settings.ORIGINALS_ROOT = tmp_path
        assert originals_volume_ok() is False
        with pytest.raises(OriginalsVolumeUnavailable):
            require_originals_volume()

    def test_marker_present(self, settings, tmp_path):
        settings.ORIGINALS_ROOT = tmp_path
        (tmp_path / VOLUME_MARKER).write_text("vol-1\n")
        assert originals_volume_ok() is True

    @override_settings(ORIGINALS_VOLUME_ID="vol-1")
    def test_marker_must_match_volume_id(self, settings, tmp_path):
        settings.ORIGINALS_ROOT = tmp_path
        (tmp_path / VOLUME_MARKER).write_text("vol-2")
        assert originals_volume_ok() is False
        (tmp_path / VOLUME_MARKER).write_text("vol-1")
        assert originals_volume_ok() is True


def test_error_format_for_wrong_method(auth_client):
    response = auth_client.post("/api/v1/server/features")
    assert response.status_code == 405
    assert response.json()["error"]["code"] == "method_not_allowed"
