"""ThumbHash 编码：约 25 字节的模糊占位图（文档 03 第 4.2 节）。

移植自官方参考实现 rgbaToThumbHash（https://github.com/evanw/thumbhash，MIT）。
与参考实现逐字节一致（tests/test_thumbhash.py，测试向量由官方 JS 包生成）。例外是常数通道
（如纯色图）：AC 系数只是被放大的浮点误差，随求和顺序变化，但该通道的 scale 量化为 0，不影响解码。

与逐行照搬的区别：
- JS 的 Math.round 对 .5 向上取整，Python 的 round 是银行家舍入，这里用 _js_round。
- 二维余弦变换拆成先按行、再按列两步计算（可分离），结果不变，纯 Python 下快约一个数量级。
"""

import math


def _js_round(value: float) -> int:
    return math.floor(value + 0.5)


def rgba_to_thumbhash(w: int, h: int, rgba: bytes) -> bytes:
    """w、h 不超过 100；rgba 为 w*h*4 字节、未预乘 alpha 的 RGBA。"""
    if w > 100 or h > 100:
        raise ValueError(f"{w}x{h} 过大，ThumbHash 要求宽高不超过 100")
    if len(rgba) != w * h * 4:
        raise ValueError("rgba 长度与宽高不符")

    n = w * h
    avg_r = avg_g = avg_b = avg_a = 0.0
    for i in range(n):
        j = i * 4
        alpha = rgba[j + 3] / 255
        avg_r += alpha / 255 * rgba[j]
        avg_g += alpha / 255 * rgba[j + 1]
        avg_b += alpha / 255 * rgba[j + 2]
        avg_a += alpha
    if avg_a:
        avg_r /= avg_a
        avg_g /= avg_a
        avg_b /= avg_a

    has_alpha = avg_a < n
    l_limit = 5 if has_alpha else 7
    lx = max(1, _js_round(l_limit * w / max(w, h)))
    ly = max(1, _js_round(l_limit * h / max(w, h)))

    l_ch = [0.0] * n  # 亮度
    p_ch = [0.0] * n  # 黄蓝
    q_ch = [0.0] * n  # 红绿
    a_ch = [0.0] * n
    for i in range(n):
        j = i * 4
        alpha = rgba[j + 3] / 255
        r = avg_r * (1 - alpha) + alpha / 255 * rgba[j]
        g = avg_g * (1 - alpha) + alpha / 255 * rgba[j + 1]
        b = avg_b * (1 - alpha) + alpha / 255 * rgba[j + 2]
        l_ch[i] = (r + g + b) / 3
        p_ch[i] = (r + g) / 2 - b
        q_ch[i] = r - g
        a_ch[i] = alpha

    def encode_channel(channel: list[float], nx: int, ny: int) -> tuple[float, list[float], float]:
        fx = [[math.cos(math.pi / w * cx * (x + 0.5)) for x in range(w)] for cx in range(nx)]
        fy = [[math.cos(math.pi / h * cy * (y + 0.5)) for y in range(h)] for cy in range(ny)]
        # row_sums[cx][y] = Σx channel[x, y]·fx[cx][x]
        row_sums = [
            [sum(channel[y * w + x] * fxc[x] for x in range(w)) for y in range(h)] for fxc in fx
        ]
        dc = 0.0
        ac: list[float] = []
        scale = 0.0
        for cy in range(ny):
            cx = 0
            while cx * ny < nx * (ny - cy):
                f = sum(row_sums[cx][y] * fy[cy][y] for y in range(h)) / n
                if cx or cy:
                    ac.append(f)
                    scale = max(scale, abs(f))
                else:
                    dc = f
                cx += 1
        if scale:
            ac = [0.5 + 0.5 / scale * v for v in ac]
        return dc, ac, scale

    l_dc, l_ac, l_scale = encode_channel(l_ch, max(3, lx), max(3, ly))
    p_dc, p_ac, p_scale = encode_channel(p_ch, 3, 3)
    q_dc, q_ac, q_scale = encode_channel(q_ch, 3, 3)
    a_dc, a_ac, a_scale = encode_channel(a_ch, 5, 5) if has_alpha else (0.0, [], 0.0)

    is_landscape = w > h
    header24 = (
        _js_round(63 * l_dc)
        | (_js_round(31.5 + 31.5 * p_dc) << 6)
        | (_js_round(31.5 + 31.5 * q_dc) << 12)
        | (_js_round(31 * l_scale) << 18)
        | (int(has_alpha) << 23)
    )
    header16 = (
        (ly if is_landscape else lx)
        | (_js_round(63 * p_scale) << 3)
        | (_js_round(63 * q_scale) << 9)
        | (int(is_landscape) << 15)
    )
    out = [header24 & 255, (header24 >> 8) & 255, header24 >> 16, header16 & 255, header16 >> 8]
    if has_alpha:
        out.append(_js_round(15 * a_dc) | (_js_round(15 * a_scale) << 4))

    ac_start = len(out)
    ac_index = 0
    for channel_ac in [l_ac, p_ac, q_ac, a_ac] if has_alpha else [l_ac, p_ac, q_ac]:
        for f in channel_ac:
            pos = ac_start + (ac_index >> 1)
            if pos >= len(out):
                out.append(0)
            out[pos] |= _js_round(15 * f) << ((ac_index & 1) << 2)
            ac_index += 1
    return bytes(out)
