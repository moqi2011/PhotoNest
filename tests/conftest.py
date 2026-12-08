import pytest
from django.core.cache import cache
from rest_framework.test import APIClient

from .factories import UserFactory


@pytest.fixture(autouse=True)
def _clear_cache():
    # 限流计数存在缓存中，用例之间互不影响
    cache.clear()
    yield
    cache.clear()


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
