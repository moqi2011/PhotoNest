"""跨用户隔离测试辅助（文档 03 第 5.2 节）。

每个返回用户资源的接口都要有一条"用户 B 访问用户 A 的资源返回 404"的用例：

    def test_asset_detail_hidden_from_other_user(other_user, asset):
        assert_hidden_from(other_user, "get", f"/api/v1/assets/{asset.id}")
"""

from rest_framework.test import APIClient

from apps.accounts.models import User


def assert_hidden_from(user: User, method: str, url: str, data: object = None) -> None:
    client = APIClient()
    client.force_authenticate(user)
    response = getattr(client, method)(url, data=data, format="json")
    assert response.status_code == 404, (
        f"{method.upper()} {url} 对无权用户返回了 {response.status_code}，应为 404"
    )
    assert response.json()["error"]["code"] == "not_found"
