"""生成 App 图标（1024×1024，不透明）：蓝绿渐变背景上叠放的三张照片，最上面一张画着山和太阳。

    docker run --rm -v "$PWD/ios/App:/app" python:3.12-slim \
      sh -c "pip -q install pillow && python /app/Icon/make_icon.py"
"""

from pathlib import Path

from PIL import Image, ImageDraw, ImageFilter

SIZE = 1024
OUT = (
    Path(__file__).resolve().parent.parent
    / "Sources/Assets.xcassets/AppIcon.appiconset/AppIcon.png"
)


def gradient(top, bottom):
    image = Image.new("RGB", (SIZE, SIZE))
    draw = ImageDraw.Draw(image)
    for y in range(SIZE):
        t = y / (SIZE - 1)
        draw.line(
            [(0, y), (SIZE, y)],
            fill=tuple(round(a + (b - a) * t) for a, b in zip(top, bottom, strict=True)),
        )
    return image


def card(angle, fill, picture=False):
    """一张带白边的照片，旋转 angle 度，返回 RGBA 图层。"""
    layer = Image.new("RGBA", (SIZE, SIZE), (0, 0, 0, 0))
    w, h = 560, 440
    x0, y0 = (SIZE - w) // 2, (SIZE - h) // 2 + 40
    draw = ImageDraw.Draw(layer)
    draw.rounded_rectangle([x0, y0, x0 + w, y0 + h], radius=36, fill=(255, 255, 255, 255))
    inner = [x0 + 28, y0 + 28, x0 + w - 28, y0 + h - 28]
    draw.rounded_rectangle(inner, radius=18, fill=fill)
    if picture:
        ix0, iy0, ix1, iy1 = inner
        draw.ellipse([ix1 - 150, iy0 + 40, ix1 - 70, iy0 + 120], fill=(255, 214, 102, 255))
        draw.polygon(
            [(ix0, iy1), (ix0 + 170, iy0 + 150), (ix0 + 330, iy1)], fill=(46, 125, 110, 255)
        )
        draw.polygon(
            [(ix0 + 200, iy1), (ix0 + 360, iy0 + 200), (ix1, iy1 - 40), (ix1, iy1)],
            fill=(31, 97, 86, 255),
        )
    layer = layer.rotate(angle, resample=Image.BICUBIC, center=(SIZE / 2, SIZE / 2 + 40))
    shadow = layer.split()[3].point(lambda a: a * 0.35).filter(ImageFilter.GaussianBlur(18))
    result = Image.new("RGBA", (SIZE, SIZE), (0, 0, 0, 0))
    result.paste((0, 40, 60, 255), (0, 14), shadow)
    result.alpha_composite(layer)
    return result


def main():
    icon = gradient((38, 166, 154), (30, 90, 160)).convert("RGBA")
    icon.alpha_composite(card(-14, (178, 223, 219, 255)))
    icon.alpha_composite(card(-4, (144, 202, 249, 255)))
    icon.alpha_composite(card(6, (135, 206, 235, 255), picture=True))
    icon.convert("RGB").save(OUT, optimize=True)  # App Store 要求图标不透明
    print(f"已生成 {OUT}")
    # 登录页显示的 Logo（App 图标不能按名字在界面中引用）
    logo = OUT.parent.parent / "Logo.imageset" / "Logo.png"
    icon.convert("RGB").resize((512, 512), Image.LANCZOS).save(logo, optimize=True)
    print(f"已生成 {logo}")


if __name__ == "__main__":
    main()
