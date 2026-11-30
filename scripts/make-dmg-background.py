#!/usr/bin/env python3
"""
Generates 1x (660x440) and 2x (1320x880) macOS Finder installer background artwork
for Prompt Optimizer & Model Recommender Bar, plus an optional framed Finder preview PNG.
"""

import argparse
import math
import subprocess
import tempfile
from pathlib import Path

from PIL import Image, ImageDraw, ImageFilter, ImageFont

FONT_TTC = "/System/Library/Fonts/HelveticaNeue.ttc"
APP_ICONS_DEFAULT = Path(__file__).resolve().parent.parent / "docs" / "assets" / "app-icon.png"
SYSTEM_APPS_ICNS = Path("/System/Library/CoreServices/CoreTypes.bundle/Contents/Resources/ApplicationsFolderIcon.icns")


def load_font(size: int, weight: str = "regular") -> ImageFont.FreeTypeFont:
    idx = {"regular": 0, "bold": 1, "medium": 10}.get(weight, 0)
    return ImageFont.truetype(FONT_TTC, size, index=idx)


def draw_gradient(width: int, height: int, top_rgb: tuple[int, int, int], bot_rgb: tuple[int, int, int]) -> Image.Image:
    base = Image.new("RGBA", (width, height))
    draw = ImageDraw.Draw(base)
    for y in range(height):
        t = y / max(1, height - 1)
        r = int(top_rgb[0] * (1 - t) + bot_rgb[0] * t)
        g = int(top_rgb[1] * (1 - t) + bot_rgb[1] * t)
        b = int(top_rgb[2] * (1 - t) + bot_rgb[2] * t)
        draw.line([(0, y), (width, y)], fill=(r, g, b, 255))
    return base


def add_glow(canvas: Image.Image, center: tuple[int, int], radius: int, rgba: tuple[int, int, int, int]) -> None:
    glow = Image.new("RGBA", canvas.size, (0, 0, 0, 0))
    d = ImageDraw.Draw(glow)
    cx, cy = center
    d.ellipse([cx - radius, cy - radius, cx + radius, cy + radius], fill=rgba)
    glow = glow.filter(ImageFilter.GaussianBlur(max(1, radius // 2)))
    canvas.alpha_composite(glow)


def render_background(scale: int) -> Image.Image:
    w, h = 660 * scale, 440 * scale
    canvas = draw_gradient(w, h, (17, 21, 31), (25, 32, 48))

    # Subtle Claude copper (left) + Antigravity sapphire (right) studio glows
    add_glow(canvas, (175 * scale, 224 * scale), 150 * scale, (201, 100, 66, 36))
    add_glow(canvas, (485 * scale, 224 * scale), 160 * scale, (59, 130, 246, 44))

    d = ImageDraw.Draw(canvas)

    # Header
    title = "Prompt Optimizer & Model Bar"
    tf = load_font(22 * scale, "bold")
    tb = d.textbbox((0, 0), title, font=tf)
    d.text(((w - (tb[2] - tb[0])) // 2, 34 * scale), title, font=tf, fill=(244, 246, 252, 255))

    sub = "Drag Codex Model Bar into Applications to install"
    sf = load_font(13 * scale, "regular")
    sb = d.textbbox((0, 0), sub, font=sf)
    d.text(((w - (sb[2] - sb[0])) // 2, 68 * scale), sub, font=sf, fill=(170, 179, 198, 255))

    # Drop-well cards centered horizontally at x=175 and x=485, shifted down slightly for icon+label balance
    well_w, well_h = 166 * scale, 168 * scale
    well_cy = 232 * scale
    for cx, accent in [(175 * scale, (201, 100, 66, 95)), (485 * scale, (91, 155, 255, 105))]:
        x0 = cx - well_w // 2
        y0 = well_cy - well_h // 2
        x1 = cx + well_w // 2
        y1 = well_cy + well_h // 2
        d.rounded_rectangle(
            [x0, y0, x1, y1],
            radius=20 * scale,
            fill=(255, 255, 255, 14),
            outline=accent,
            width=max(1, int(round(1.5 * scale))),
        )

    # Smooth right-pointing gradient chevron/arrow between wells (x=275..385 at y=224)
    ay = 224 * scale
    ax0, ax1 = 278 * scale, 382 * scale
    arrow_layer = Image.new("RGBA", canvas.size, (0, 0, 0, 0))
    ad = ImageDraw.Draw(arrow_layer)
    ad.line([(ax0, ay), (ax1 - 12 * scale, ay)], fill=(142, 188, 255, 235), width=4 * scale)
    head = [
        (ax1, ay),
        (ax1 - 18 * scale, ay - 13 * scale),
        (ax1 - 14 * scale, ay),
        (ax1 - 18 * scale, ay + 13 * scale),
    ]
    ad.polygon(head, fill=(142, 188, 255, 245))
    glow_arrow = arrow_layer.filter(ImageFilter.GaussianBlur(4 * scale))
    canvas.alpha_composite(glow_arrow)
    canvas.alpha_composite(arrow_layer)

    # Footer
    footer = "Universal macOS App (Apple Silicon & Intel) · Claude · Antigravity · Codex"
    ff = load_font(11 * scale, "medium")
    fb = d.textbbox((0, 0), footer, font=ff)
    d.text(((w - (fb[2] - fb[0])) // 2, 396 * scale), footer, font=ff, fill=(142, 152, 174, 255))

    return canvas


def extract_applications_icon(size_px: int) -> Image.Image:
    if SYSTEM_APPS_ICNS.is_file():
        with tempfile.TemporaryDirectory() as tmp:
            out_png = Path(tmp) / "apps.png"
            subprocess.run(
                ["sips", "-s", "format", "png", "-Z", str(size_px), str(SYSTEM_APPS_ICNS), "--out", str(out_png)],
                check=True,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
            )
            return Image.open(out_png).convert("RGBA")

    # Crisp fallback vector macOS folder
    img = Image.new("RGBA", (size_px, size_px), (0, 0, 0, 0))
    d = ImageDraw.Draw(img)
    pad = size_px // 8
    d.rounded_rectangle([pad, pad * 1.4, size_px - pad, size_px - pad], radius=size_px // 10, fill=(67, 157, 245, 255))
    return img


def paste_centered_with_shadow(canvas: Image.Image, img: Image.Image, center: tuple[int, int]) -> None:
    if img.mode != "RGBA":
        img = img.convert("RGBA")
    blur = 14
    pad = blur * 2
    sh = Image.new("RGBA", (img.width + pad * 2, img.height + pad * 2), (0, 0, 0, 0))
    alpha = img.split()[3].point(lambda p: int(p * 0.45))
    fill = Image.new("RGBA", img.size, (0, 0, 0, 255))
    fill.putalpha(alpha)
    sh.paste(fill, (pad, pad))
    sh = sh.filter(ImageFilter.GaussianBlur(blur))
    x = center[0] - img.width // 2
    y = center[1] - img.height // 2
    canvas.alpha_composite(sh, (x - pad, y + 8 - pad))
    canvas.alpha_composite(img, (x, y))


def render_preview(out_path: Path) -> None:
    bg_2x = render_background(scale=2)  # 1320 x 880

    # Place app icon + real Applications folder icon cleanly inside the wells matching Finder spacing
    app_icon_path = APP_ICONS_DEFAULT
    app_icon = Image.open(app_icon_path).convert("RGBA").resize((224, 224), Image.Resampling.LANCZOS)
    apps_icon = extract_applications_icon(224)

    paste_centered_with_shadow(bg_2x, app_icon, (175 * 2, 214 * 2))
    paste_centered_with_shadow(bg_2x, apps_icon, (485 * 2, 214 * 2))

    bd = ImageDraw.Draw(bg_2x)
    lf = load_font(25, "medium")
    for cx, label in [(175 * 2, "Codex Model Bar.app"), (485 * 2, "Applications")]:
        lb = bd.textbbox((0, 0), label, font=lf)
        bd.text((cx - (lb[2] - lb[0]) // 2, 276 * 2), label, font=lf, fill=(238, 242, 250, 255))

    # Wrap in realistic dark macOS Finder titlebar window frame
    title_h = 68
    win_w, win_h = bg_2x.width, bg_2x.height + title_h
    win = Image.new("RGBA", (win_w, win_h), (28, 30, 36, 255))
    wd = ImageDraw.Draw(win)
    wd.rectangle([0, 0, win_w, title_h], fill=(38, 41, 49, 255))
    wd.line([(0, title_h), (win_w, title_h)], fill=(64, 68, 80, 255), width=2)
    for i, col in enumerate([(255, 95, 86, 255), (255, 189, 46, 255), (39, 201, 63, 255)]):
        cx, cy, r = 40 + i * 38, title_h // 2, 11
        wd.ellipse([cx - r, cy - r, cx + r, cy + r], fill=col)

    ttl = "Prompt Optimizer Model Bar"
    tf = load_font(26, "bold")
    tb = wd.textbbox((0, 0), ttl, font=tf)
    wd.text(((win_w - (tb[2] - tb[0])) // 2, (title_h - (tb[3] - tb[1])) // 2 - 4), ttl, font=tf, fill=(232, 236, 244, 255))

    win.paste(bg_2x, (0, title_h))
    wd.rounded_rectangle([0, 0, win_w - 1, win_h - 1], radius=24, outline=(78, 84, 98, 255), width=3)

    # Mask rounded corners & place on crisp presentation studio backdrop
    mask = Image.new("L", win.size, 0)
    ImageDraw.Draw(mask).rounded_rectangle([0, 0, win_w - 1, win_h - 1], radius=24, fill=255)
    win_rounded = Image.new("RGBA", win.size, (0, 0, 0, 0))
    win_rounded.paste(win, (0, 0), mask)

    cw, ch = win_w + 140, win_h + 120
    studio = draw_gradient(cw, ch, (10, 13, 20), (18, 23, 35))
    add_glow(studio, (cw // 4, ch // 2), 340, (201, 100, 66, 34))
    add_glow(studio, (3 * cw // 4, ch // 2), 360, (59, 130, 246, 44))

    pad = 56
    sh = Image.new("RGBA", (win_w + pad * 2, win_h + pad * 2), (0, 0, 0, 0))
    sa = win_rounded.split()[3].point(lambda p: int(p * 0.65))
    sfill = Image.new("RGBA", win_rounded.size, (0, 0, 0, 255))
    sfill.putalpha(sa)
    sh.paste(sfill, (pad, pad))
    sh = sh.filter(ImageFilter.GaussianBlur(28))
    studio.alpha_composite(sh, (70 - pad, 60 + 18 - pad))
    studio.alpha_composite(win_rounded, (70, 60))

    out_path.parent.mkdir(parents=True, exist_ok=True)
    studio.convert("RGB").save(out_path, "PNG", optimize=True)


def main() -> None:
    parser = argparse.ArgumentParser(description="Generate macOS DMG background PNGs and optional Finder preview.")
    parser.add_argument("--out-dir", type=Path, help="Directory to write dmg-bg@1x.png and dmg-bg@2x.png")
    parser.add_argument("--preview", type=Path, help="Optional Finder window preview PNG output path")
    args = parser.parse_args()

    if not args.out_dir and not args.preview:
        parser.error("Specify --out-dir and/or --preview")

    if args.out_dir:
        args.out_dir.mkdir(parents=True, exist_ok=True)
        render_background(scale=1).convert("RGB").save(args.out_dir / "dmg-bg@1x.png", "PNG", optimize=True)
        render_background(scale=2).convert("RGB").save(args.out_dir / "dmg-bg@2x.png", "PNG", optimize=True)

    if args.preview:
        render_preview(args.preview)


if __name__ == "__main__":
    main()
