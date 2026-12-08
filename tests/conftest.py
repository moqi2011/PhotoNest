import pytest
from django.core.cache import cache
from rest_framework.test import APIClient

from apps.core.storage import VOLUME_MARKER

from .factories import UserFactory


@pytest.fixture(autouse=True)
def _clear_cache():
    # 限流计数存在缓存中，用例之间互不影响
    cache.clear()
    yield
    cache.clear()


@pytest.fixture(autouse=True)
def data_root(settings, tmp_path):
    """每个用例使用独立的存储目录，originals 带卷标记（视为 NAS 已挂载）。"""
    settings.DATA_ROOT = tmp_path
    settings.ORIGINALS_ROOT = tmp_path / "originals"
    settings.DERIVED_ROOT = tmp_path / "derived"
    settings.UPLOADS_ROOT = tmp_path / "uploads"
    for path in (settings.ORIGINALS_ROOT, settings.DERIVED_ROOT, settings.UPLOADS_ROOT):
        path.mkdir()
    (settings.ORIGINALS_ROOT / VOLUME_MARKER).write_text("test-volume")
    return tmp_path


@pytest.fixture
def api_client() -> APIClient:
    return APIClient()


@pytest.fixture
def user(db):
    return UserFactory()


@pytest.fixture
def other_user(db):
    return UserFactory()


@pytest.fixture
def auth_client(user) -> APIClient:
    client = APIClient()
    client.force_authenticate(user)
    return client
