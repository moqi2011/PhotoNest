"""个人相册（文档 03 第 6 节）。共享相册与成员在 M2。"""

from datetime import UTC, datetime, timedelta

import pytest
from django.utils import timezone

from apps.albums.models import Album, AlbumAsset
from apps.library.models import Asset

from .factories import library_asset

pytestmark = pytest.mark.django_db

T0 = datetime(2026, 10, 3, 0, 21, 13, tzinfo=UTC)


def create_album(client, **body):
    return client.post("/api/v1/albums", {"title": "三亚", **body}, format="json")


def add(client, album_id, *assets):
    return client.post(
        f"/api/v1/albums/{album_id}/assets",
        {"asset_ids": [str(a.id) for a in assets]},
        format="json",
    )


def listed(client, album_id, **params) -> list[str]:
    response = client.get(f"/api/v1/albums/{album_id}/assets", params)
    return [i["id"] for i in response.json()["results"]]


class TestCrud:
    def test_create_and_get(self, auth_client, user):
        response = create_album(auth_client, description="2026 国庆")
        assert response.status_code == 201
        album = response.json()
        assert album["title"] == "三亚"
        assert album["description"] == "2026 国庆"
        assert album["sort_order"] == "taken_desc"
        assert album["asset_count"] == 0
        assert album["cover"] is None
        assert auth_client.get(f"/api/v1/albums/{album['id']}").json() == album

    def test_list_newest_updated_first(self, auth_client, user, other_user):
        first = create_album(auth_client, title="A").json()
        second = create_album(auth_client, title="B").json()
        Album.objects.create(owner=other_user, title="别人的")
        add(auth_client, first["id"], library_asset(user, T0))  # 加照片会更新 updated_at

        data = auth_client.get("/api/v1/albums").json()
        assert data["count"] == 2
        assert [a["id"] for a in data["results"]] == [first["id"], second["id"]]
        assert data["results"][0]["asset_count"] == 1

    def test_list_pagination(self, auth_client):
        for title in "ABC":
            create_album(auth_client, title=title)
        data = auth_client.get("/api/v1/albums", {"page_size": 2}).json()
        assert data["count"] == 3
        assert len(data["results"]) == 2
        assert data["next"] is not None
        data = auth_client.get("/api/v1/albums", {"page_size": 2, "page": 2}).json()
        assert [a["title"] for a in data["results"]] == ["A"]
        assert auth_client.get("/api/v1/albums", {"page_size": 0}).status_code == 400
        assert auth_client.get("/api/v1/albums", {"page_size": 201}).status_code == 400

    def test_shared_with_me_is_empty_for_now(self, auth_client):
        create_album(auth_client)
        data = auth_client.get("/api/v1/albums", {"scope": "shared_with_me"}).json()
        assert data["results"] == []
        assert auth_client.get("/api/v1/albums", {"scope": "all"}).status_code == 400

    def test_update(self, auth_client):
        album = create_album(auth_client).json()
        response = auth_client.patch(
            f"/api/v1/albums/{album['id']}",
            {"title": "海南", "sort_order": "added_desc"},
            format="json",
        )
        assert response.status_code == 200
        assert response.json()["title"] == "海南"
        assert response.json()["sort_order"] == "added_desc"
        assert response.json()["description"] == ""

    @pytest.mark.parametrize("body", [{"title": ""}, {"sort_order": "random"}])
    def test_update_validation(self, auth_client, body):
        album = create_album(auth_client).json()
        assert (
            auth_client.patch(f"/api/v1/albums/{album['id']}", body, format="json").status_code
            == 400
        )

    def test_delete_keeps_photos(self, auth_client, user):
        album = create_album(auth_client).json()
        asset = library_asset(user, T0)
        add(auth_client, album["id"], asset)
        assert auth_client.delete(f"/api/v1/albums/{album['id']}").status_code == 204
        assert not Album.objects.exists()
        assert not AlbumAsset.objects.exists()
        assert Asset.objects.owned_by(user).count() == 1


class TestAssets:
    def test_add_only_own_photos(self, auth_client, user, other_user):
        album = create_album(auth_client).json()
        mine = library_asset(user, T0)
        theirs = library_asset(other_user, T0)
        trashed = library_asset(user, T0, deleted_at=timezone.now())

        response = add(auth_client, album["id"], mine, theirs, trashed)
        assert response.status_code == 404
        assert set(response.json()["error"]["details"]["asset_ids"]) == {
            str(theirs.id),
            str(trashed.id),
        }
        assert not AlbumAsset.objects.exists()  # 整批不执行

    def test_add_is_idempotent_and_remove(self, auth_client, user):
        album = create_album(auth_client).json()
        a, b = library_asset(user, T0), library_asset(user, T0 - timedelta(days=1))
        assert add(auth_client, album["id"], a).json() == {"added": 1}
        assert add(auth_client, album["id"], a, b).json() == {"added": 1}
        assert listed(auth_client, album["id"]) == [str(a.id), str(b.id)]

        response = auth_client.post(
            f"/api/v1/albums/{album['id']}/assets/remove",
            {"asset_ids": [str(a.id), str(library_asset(user, T0).id)]},
            format="json",
        )
        assert response.json() == {"removed": 1}
        # 旧的 DELETE 写法不再支持
        assert auth_client.delete(f"/api/v1/albums/{album['id']}/assets").status_code == 405
        assert listed(auth_client, album["id"]) == [str(b.id)]
        assert Asset.objects.filter(id=a.id).exists()  # 照片本身不删除

    @pytest.mark.parametrize(
        ("sort_order", "expected"),
        [
            ("taken_desc", ["new", "mid", "old"]),
            ("taken_asc", ["old", "mid", "new"]),
            ("added_desc", ["mid", "old", "new"]),  # 按加入相册的先后：new、old、mid
        ],
    )
    def test_sort_orders_with_cursor(self, auth_client, user, sort_order, expected):
        album = create_album(auth_client, sort_order=sort_order).json()
        assets = {
            "old": library_asset(user, T0 - timedelta(days=2)),
            "mid": library_asset(user, T0 - timedelta(days=1)),
            "new": library_asset(user, T0),
        }
        for key in ("new", "old", "mid"):
            add(auth_client, album["id"], assets[key])

        seen, cursor = [], None
        while True:
            params = {"page_size": 2, **({"cursor": cursor} if cursor else {})}
            data = auth_client.get(f"/api/v1/albums/{album['id']}/assets", params).json()
            seen += [i["id"] for i in data["results"]]
            cursor = data["next_cursor"]
            if not cursor:
                break
        assert seen == [str(assets[k].id) for k in expected]

    def test_trashed_photo_hidden_then_restored(self, auth_client, user):
        album = create_album(auth_client).json()
        asset = library_asset(user, T0)
        add(auth_client, album["id"], asset)

        Asset.objects.filter(id=asset.id).update(deleted_at=timezone.now())
        assert listed(auth_client, album["id"]) == []
        assert auth_client.get(f"/api/v1/albums/{album['id']}").json()["asset_count"] == 0

        Asset.objects.filter(id=asset.id).update(deleted_at=None)
        assert listed(auth_client, album["id"]) == [str(asset.id)]


class TestCover:
    def test_default_is_latest_taken(self, auth_client, user):
        album = create_album(auth_client).json()
        old = library_asset(user, T0 - timedelta(days=1), thumbhash=b"\x01")
        new = library_asset(user, T0, thumbhash=b"\x02")
        add(auth_client, album["id"], new, old)
        cover = auth_client.get(f"/api/v1/albums/{album['id']}").json()["cover"]
        assert cover["id"] == str(new.id)
        assert cover["thumbhash"] == "Ag=="
        assert cover["urls"]["thumb"].startswith("/m/d/")

    def test_set_cover(self, auth_client, user):
        album = create_album(auth_client).json()
        url = f"/api/v1/albums/{album['id']}"
        old, new = library_asset(user, T0 - timedelta(days=1)), library_asset(user, T0)
        outside = library_asset(user, T0)
        add(auth_client, album["id"], old, new)

        response = auth_client.patch(url, {"cover_asset_id": str(old.id)}, format="json")
        assert response.json()["cover"]["id"] == str(old.id)

        response = auth_client.patch(url, {"cover_asset_id": str(outside.id)}, format="json")
        assert response.status_code == 400
        assert response.json()["error"]["code"] == "invalid_cover"

        # 封面照片删除后退回默认封面
        Asset.objects.filter(id=old.id).update(deleted_at=timezone.now())
        assert auth_client.get(url).json()["cover"]["id"] == str(new.id)

        response = auth_client.patch(url, {"cover_asset_id": None}, format="json")
        assert response.json()["cover"]["id"] == str(new.id)
        assert Album.objects.get().cover_asset_id is None


# ---------------------------------------------------------------------------
# 隔离：用户 B 访问用户 A 的相册返回 404
# ---------------------------------------------------------------------------


@pytest.mark.parametrize(
    ("method", "path", "body"),
    [
        ("get", "/api/v1/albums/{id}", None),
        ("patch", "/api/v1/albums/{id}", {"title": "改名"}),
        ("delete", "/api/v1/albums/{id}", None),
        ("get", "/api/v1/albums/{id}/assets", None),
        ("post", "/api/v1/albums/{id}/assets", "mine"),
        ("post", "/api/v1/albums/{id}/assets/remove", "theirs"),
        ("post", "/api/v1/assets/batch", "batch"),
    ],
)
def test_other_users_album_is_404(auth_client, user, other_user, method, path, body):
    album = Album.objects.create(owner=other_user, title="别人的")
    theirs = library_asset(other_user, T0)
    AlbumAsset.objects.create(album=album, asset=theirs, added_by=other_user)
    mine = library_asset(user, T0)
    payloads = {
        "mine": {"asset_ids": [str(mine.id)]},
        "theirs": {"asset_ids": [str(theirs.id)]},
        "batch": {"action": "add_to_album", "asset_ids": [str(mine.id)], "album_id": str(album.id)},
    }
    payload = payloads[body] if isinstance(body, str) else body

    response = getattr(auth_client, method)(path.format(id=album.id), payload, format="json")
    assert response.status_code == 404
    album.refresh_from_db()
    assert album.title == "别人的"
    assert list(album.entries.values_list("asset_id", flat=True)) == [theirs.id]


def test_other_users_albums_not_listed(auth_client, other_user):
    Album.objects.create(owner=other_user, title="别人的")
    assert auth_client.get("/api/v1/albums").json()["results"] == []
