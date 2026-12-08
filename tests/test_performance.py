"""性能测试（开发计划 M1a 第 3 周）：5 万张照片时，时间线、buckets、1000 个哈希的去重查询 < 500ms。

数据量大，默认不运行：

    scripts/remote-test.sh pytest -p no:cacheprovider -m perf -s tests/test_performance.py
"""

import hashlib
import random
import statistics
import time
from datetime import UTC, datetime, timedelta

import pytest
from django.db import connection

from apps.accounts.models import User
from apps.core import storage
from apps.library.models import Asset, AssetFile, Blob, Derivative

pytestmark = [pytest.mark.perf, pytest.mark.django_db]

TOTAL = 50_000
OTHER_USER_TOTAL = 10_000  # 另一个用户的照片，确认查询按用户过滤后仍然走索引
LIMIT_MS = 500
START = datetime(2016, 1, 1, tzinfo=UTC)
SPAN = timedelta(days=365 * 10)


def sha(n: int, salt: str) -> str:
    return hashlib.sha256(f"{salt}-{n}".encode()).hexdigest()


def populate(user, count: int, salt: str) -> list[str]:
    """十年间随机分布的照片，每张带原文件、缩略图、预览图。返回原文件哈希。"""
    rng = random.Random(salt)  # noqa: S311  固定种子，生成可复现的测试数据
    shas = [sha(n, salt) for n in range(count)]
    Blob.objects.bulk_create(
        [Blob(sha256=s, size=3_000_000, ext="heic", mime_type="image/heic") for s in shas],
        batch_size=5000,
    )
    assets = []
    for n, s in enumerate(shas):
        taken = START + SPAN * rng.random()
        assets.append(
            Asset(
                owner=user,
                type=rng.choice(["photo"] * 8 + ["live_photo", "video"]),
                primary_sha256=s,
                cloud_identifier=f"{salt}-cloud-{n}",
                original_filename=f"IMG_{n:05d}.HEIC",
                taken_at=taken,
                taken_tz_offset=480,
                local_date=(taken + timedelta(hours=8)).date(),
                is_favorite=rng.random() < 0.05,
                width=4032,
                height=3024,
                thumbhash=b"\x00" * 24,
            )
        )
    Asset.objects.bulk_create(assets, batch_size=5000)
    AssetFile.objects.bulk_create(
        [AssetFile(asset=a, role="original", blob_id=a.primary_sha256) for a in assets],
        batch_size=5000,
    )
    derivatives = []
    for s in shas:
        rel = storage.derived_relpath(s)
        derivatives.append(Derivative(blob_id=s, kind="thumb", path=f"{rel}/thumb.webp"))
        derivatives.append(Derivative(blob_id=s, kind="preview", path=f"{rel}/preview.webp"))
    Derivative.objects.bulk_create(derivatives, batch_size=10000)
    return shas


@pytest.fixture(scope="module")
def library(django_db_setup, django_db_blocker):
    """整个模块共用一份数据（建 6 万条需要十几秒），结束后清理。"""
    with django_db_blocker.unblock():
        user = User.objects.create(username="perf-mine")
        other = User.objects.create(username="perf-other")
        shas = populate(user, TOTAL, "mine")
        populate(other, OTHER_USER_TOTAL, "other")
        with connection.cursor() as cursor:
            cursor.execute("ANALYZE")
        yield user, shas
        Derivative.objects.all().delete()
        AssetFile.objects.all().delete()
        Asset.objects.all().delete()
        Blob.objects.all().delete()
        user.delete()
        other.delete()


def timed(call, runs: int = 7) -> float:
    """预热一次，取多次的中位数（毫秒）。"""
    call()
    samples = []
    for _ in range(runs):
        start = time.perf_counter()
        call()
        samples.append((time.perf_counter() - start) * 1000)
    return statistics.median(samples)


@pytest.fixture
def client(library):
    from rest_framework.test import APIClient

    client = APIClient()
    client.force_authenticate(library[0])
    return client


def report(name: str, ms: float) -> None:
    print(f"\n[perf] {name}: {ms:.1f} ms")
    assert ms < LIMIT_MS, f"{name} 用时 {ms:.0f}ms，超过 {LIMIT_MS}ms"


def test_timeline_first_page(client):
    def call():
        response = client.get("/api/v1/assets", {"page_size": 100})
        assert len(response.json()["results"]) == 100

    report("时间线第一页（100 条）", timed(call))


def test_timeline_deep_page(client):
    """翻到中间：keyset 分页不随页数变慢。"""
    cursor = None
    for _ in range(250):  # 跳到第 2.5 万张左右
        cursor = client.get(
            "/api/v1/assets", {"page_size": 100, **({"cursor": cursor} if cursor else {})}
        ).json()["next_cursor"]

    def call():
        response = client.get("/api/v1/assets", {"page_size": 100, "cursor": cursor})
        assert len(response.json()["results"]) == 100

    report("时间线第 251 页", timed(call))


def test_timeline_month(client):
    def call():
        client.get("/api/v1/assets", {"from": "2021-06-01", "to": "2021-06-30", "page_size": 500})

    report("时间线某月（Web 跳转）", timed(call))


@pytest.mark.parametrize("granularity", ["month", "day"])
def test_buckets(client, granularity):
    def call():
        response = client.get("/api/v1/assets/buckets", {"granularity": granularity})
        assert sum(b["count"] for b in response.json()["buckets"]) == TOTAL

    report(f"buckets（按{'月' if granularity == 'month' else '天'}）", timed(call))


def test_check_1000_hashes(client, library):
    _, shas = library
    # 一半已备份、一半是新照片；同时带云标识（iOS 实际的请求）
    items = [
        {"key": f"k{n}", "sha256": s, "cloud_identifier": f"mine-cloud-{n}"}
        for n, s in enumerate(shas[:500])
    ] + [{"key": f"n{n}", "sha256": sha(n, "new")} for n in range(500)]

    def call():
        response = client.post("/api/v1/uploads/check", {"items": items}, format="json")
        statuses = [r["status"] for r in response.json()["results"]]
        assert statuses.count("exists") == 500

    report("去重查询（1000 个哈希）", timed(call))
