"""ThumbHash 编码与官方 JS 实现一致（开发计划 M1a 第 2 周）。

前端用官方 thumbhash 包解码服务端生成的 ThumbHash，两边必须一致。测试向量由
scripts/gen-thumbhash-vectors.sh 用 web/ 锁定版本的官方包生成，存放在 tests/data/。

唯一允许的差别：某个通道是常数时（例如纯色图、单一颜色的透明图），它的 AC 系数理论上全为 0，
实际是 1e-17 量级的浮点误差再被 0.5/scale 放大，取决于求和顺序（Python 版按行列分两步计算）。
这时头部里该通道的 scale 量化为 0，解码时 AC 乘以 0，不影响显示，比较前把这些位清零。
"""

import base64
import json
import zlib
from pathlib import Path

import pytest

from apps.processing.thumbhash import rgba_to_thumbhash

ROOT = Path(__file__).resolve().parent.parent
VECTORS = json.loads((ROOT / "tests" / "data" / "thumbhash_vectors.json").read_text())


def _ac_count(nx: int, ny: int) -> int:
    """与编码时的系数遍历顺序相同，不含 DC。"""
    return sum(1 for cy in range(ny) for cx in range(nx) if cx * ny < nx * (ny - cy)) - 1


def without_zero_scale_ac(thumbhash: bytes) -> bytes:
    """把量化后 scale 为 0 的通道的 AC 位清零（这些位不影响解码，见模块说明）。"""
    header24 = thumbhash[0] | thumbhash[1] << 8 | thumbhash[2] << 16
    header16 = thumbhash[3] | thumbhash[4] << 8
    has_alpha = bool(header24 >> 23)
    is_landscape = bool(header16 >> 15)
    # 与官方解码器 thumbHashToRGBA 相同的 lx、ly
    lx = max(3, (5 if has_alpha else 7) if is_landscape else header16 & 7)
    ly = max(3, header16 & 7 if is_landscape else (5 if has_alpha else 7))
    channels = [
        ((header24 >> 18) & 31, _ac_count(lx, ly)),  # L
        ((header16 >> 3) & 63, _ac_count(3, 3)),  # P
        ((header16 >> 9) & 63, _ac_count(3, 3)),  # Q
    ]
    if has_alpha:
        channels.append((thumbhash[5] >> 4, _ac_count(5, 5)))  # A

    out = bytearray(thumbhash)
    ac_start = 6 if has_alpha else 5
    index = 0
    for scale, count in channels:
        for _ in range(count):
            if scale == 0:
                out[ac_start + (index >> 1)] &= 0xF0 if index & 1 == 0 else 0x0F
            index += 1
    return bytes(out)


@pytest.mark.parametrize("case", VECTORS["cases"], ids=lambda case: case["name"])
def test_matches_official_js(case):
    rgba = zlib.decompress(base64.b64decode(case["rgba_deflate_b64"]))
    assert len(rgba) == case["w"] * case["h"] * 4
    expected = base64.b64decode(case["thumbhash_b64"])
    actual = rgba_to_thumbhash(case["w"], case["h"], rgba)
    assert len(actual) == len(expected)
    assert actual[:5] == expected[:5], "头部不一致"
    assert without_zero_scale_ac(actual).hex(" ") == without_zero_scale_ac(expected).hex(" ")


def test_mask_only_applies_to_zero_scale_channels():
    """有颜色变化的图不应清掉任何位，否则上面的比较会放过真正的差异。"""
    photo = next(c for c in VECTORS["cases"] if c["name"].startswith("模拟照片"))
    thumbhash = base64.b64decode(photo["thumbhash_b64"])
    assert without_zero_scale_ac(thumbhash) == thumbhash


def test_vectors_match_frontend_version():
    """升级前端的 thumbhash 后要重新生成测试向量。"""
    lock = json.loads((ROOT / "web" / "package-lock.json").read_text())
    version = lock["packages"]["node_modules/thumbhash"]["version"]
    assert VECTORS["thumbhash_version"] == version, "请运行 scripts/gen-thumbhash-vectors.sh"


@pytest.mark.parametrize(("w", "h"), [(101, 10), (10, 101)])
def test_rejects_oversized(w, h):
    with pytest.raises(ValueError, match="过大"):
        rgba_to_thumbhash(w, h, bytes(w * h * 4))


def test_rejects_wrong_length():
    with pytest.raises(ValueError, match="长度"):
        rgba_to_thumbhash(2, 2, bytes(15))
