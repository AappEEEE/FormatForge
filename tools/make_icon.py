"""生成 FormatForge 的 1024x1024 App 图标。

深色底 + 蓝紫渐变圆环 + 双向箭头，输出到
Resources/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png
"""

from __future__ import annotations

import math
from pathlib import Path

import numpy as np
from PIL import Image, ImageDraw

SIZE = 1024
ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / "Resources" / "Assets.xcassets" / "AppIcon.appiconset" / "AppIcon-1024.png"

ACCENT = np.array([0.36, 0.56, 1.00])   # #5C8FFF
VIOLET = np.array([0.62, 0.36, 0.96])   # #9E5CF5
BACK_TOP = np.array([0.055, 0.070, 0.110])
BACK_BOTTOM = np.array([0.020, 0.026, 0.045])


def gradient_background() -> Image.Image:
    ys = np.linspace(0.0, 1.0, SIZE)[:, None, None]
    top = BACK_TOP.reshape(1, 1, 3)
    bottom = BACK_BOTTOM.reshape(1, 1, 3)
    rgb = top * (1 - ys) + bottom * ys
    rgb = np.repeat(rgb, SIZE, axis=1)
    # 顶部偏右的一点氛围光
    xs = np.linspace(0.0, 1.0, SIZE)[None, :, None]
    glow = np.exp(-(((xs - 0.72) ** 2) / 0.16 + ((ys - 0.18) ** 2) / 0.20))
    rgb = rgb + glow * np.array([0.14, 0.12, 0.26]).reshape(1, 1, 3)
    return Image.fromarray((np.clip(rgb, 0, 1) * 255).astype(np.uint8), "RGB")


def ring_mask(width_ratio: float, radius_ratio: float) -> Image.Image:
    """圆环遮罩：外径 radius_ratio，描边宽度 width_ratio。"""
    mask = Image.new("L", (SIZE, SIZE), 0)
    draw = ImageDraw.Draw(mask)
    radius = SIZE * radius_ratio
    half = SIZE * width_ratio / 2
    center = SIZE / 2
    steps = 720
    for i in range(steps):
        angle = 2 * math.pi * i / steps
        x = center + math.cos(angle) * radius
        y = center + math.sin(angle) * radius
        draw.ellipse([x - half, y - half, x + half, y + half], fill=255)
    return mask


def diagonal_gradient() -> Image.Image:
    yy, xx = np.mgrid[0:SIZE, 0:SIZE]
    t = (xx + yy) / (2 * SIZE - 2)
    t = t[:, :, None]
    rgb = ACCENT.reshape(1, 1, 3) * (1 - t) + VIOLET.reshape(1, 1, 3) * t
    return Image.fromarray((np.clip(rgb, 0, 1) * 255).astype(np.uint8), "RGB")


def main() -> None:
    base = gradient_background()
    grad = diagonal_gradient()

    mask = ring_mask(width_ratio=0.075, radius_ratio=0.315)
    base.paste(grad, (0, 0), mask)

    # 内部两条圆弧强调（更细的亮边）
    inner = ring_mask(width_ratio=0.012, radius_ratio=0.255)
    base.paste(Image.new("RGB", (SIZE, SIZE), (255, 255, 255)), (0, 0), inner.point(lambda v: int(v * 0.22)))

    draw = ImageDraw.Draw(base)
    white = (255, 255, 255)
    center = SIZE / 2
    arrow_y_top = center - 92
    arrow_y_bottom = center + 92
    left = center - 150
    right = center + 150
    thickness = 40

    # 上方右向箭头
    draw.line([(left, arrow_y_top), (right - 46, arrow_y_top)], fill=white, width=thickness)
    draw.polygon([(right, arrow_y_top),
                  (right - 62, arrow_y_top - 48),
                  (right - 62, arrow_y_top + 48)], fill=white)

    # 下方左向箭头
    draw.line([(left + 46, arrow_y_bottom), (right, arrow_y_bottom)], fill=white, width=thickness)
    draw.polygon([(left, arrow_y_bottom),
                  (left + 62, arrow_y_bottom - 48),
                  (left + 62, arrow_y_bottom + 48)], fill=white)

    OUT.parent.mkdir(parents=True, exist_ok=True)
    base.save(OUT, "PNG")
    print(f"wrote {OUT} ({OUT.stat().st_size} bytes)")


if __name__ == "__main__":
    main()
