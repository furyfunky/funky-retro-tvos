#!/usr/bin/env python3
"""Generate Apple TV 4K layered App Icon (3-layer parallax) & Top Shelf banners for Funky Retro."""
import json
import math
from pathlib import Path
from PIL import Image, ImageDraw, ImageFilter, ImageFont

ROOT = Path(__file__).resolve().parent.parent / "FunkyRetroTV" / "Assets.xcassets"


def write_json(path: Path, obj: dict):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(obj, indent=2) + "\n", encoding="utf-8")


def load_font(size: int, bold: bool = True):
    candidates = [
        "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf" if bold else "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf",
        "/usr/share/fonts/truetype/liberation/LiberationSans-Bold.ttf",
        "/usr/share/fonts/truetype/ubuntu/Ubuntu-B.ttf",
    ]
    for p in candidates:
        if Path(p).exists():
            return ImageFont.truetype(p, size)
    return ImageFont.load_default()


def draw_back(w: int, h: int) -> Image.Image:
    """Opaque RGB midnight obsidian gradient + warm sunset arcade glow + subtle retro perspective grid."""
    img = Image.new("RGB", (w, h), (10, 12, 22))
    px = img.load()
    cx, cy = w * 0.5, h * 0.44
    rx, ry = w * 0.55, h * 0.65
    for y in range(h):
        ty = y / max(1, h - 1)
        for x in range(w):
            dx = (x - cx) / rx
            dy = (y - cy) / ry
            d = math.sqrt(dx * dx + dy * dy)
            glow = max(0.0, 1.0 - d) ** 2.2
            r = int(min(255, 11 + ty * 12 + glow * 82))
            g = int(min(255, 13 + ty * 8 + glow * 34))
            b = int(min(255, 26 + (1.0 - ty) * 18 + glow * 32))
            px[x, y] = (r, g, b)

    overlay = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    draw = ImageDraw.Draw(overlay)
    # Subtle horizontal retro grid lines in lower third
    horizon = int(h * 0.62)
    line_w = max(1, w // 320)
    for i in range(1, 7):
        frac = (i / 6.0) ** 1.6
        yy = horizon + int((h - horizon) * frac)
        alpha = int(28 + frac * 42)
        draw.line([(0, yy), (w, yy)], fill=(238, 139, 84, alpha), width=line_w)
    for i in range(-6, 7):
        x_top = int(w * 0.5 + i * w * 0.055)
        x_bot = int(w * 0.5 + i * w * 0.16)
        draw.line([(x_top, horizon), (x_bot, h)], fill=(92, 200, 255, 34), width=line_w)

    out = Image.alpha_composite(img.convert("RGBA"), overlay).convert("RGB")
    return out


def draw_middle(w: int, h: int) -> Image.Image:
    """Transparent RGBA layer: sleek glowing sunset-coral gamepad emblem."""
    img = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    glow = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    gd = ImageDraw.Draw(glow)

    s = min(w, h)
    cx, cy = w * 0.5, h * 0.44
    body_w, body_h = s * 0.72, s * 0.40
    left = cx - body_w / 2
    top = cy - body_h / 2
    right = cx + body_w / 2
    bot = cy + body_h / 2
    rad = body_h * 0.48

    # Soft amber-coral halo behind controller
    gd.rounded_rectangle(
        [left - s * 0.03, top - s * 0.03, right + s * 0.03, bot + s * 0.03],
        radius=rad + s * 0.03,
        fill=(240, 143, 87, 115),
    )
    glow = glow.filter(ImageFilter.GaussianBlur(radius=max(4, s * 0.055)))
    img = Image.alpha_composite(img, glow)

    d = ImageDraw.Draw(img)
    # Main sleek pill controller chassis
    d.rounded_rectangle([left, top, right, bot], radius=rad, fill=(24, 30, 46, 250), outline=(245, 181, 103, 235), width=max(2, int(s * 0.016)))

    # D-pad (left side)
    dx = left + body_w * 0.23
    dy = cy
    arm = body_h * 0.25
    thick = body_h * 0.14
    d.rounded_rectangle([dx - arm, dy - thick / 2, dx + arm, dy + thick / 2], radius=thick * 0.3, fill=(238, 241, 246, 245))
    d.rounded_rectangle([dx - thick / 2, dy - arm, dx + thick / 2, dy + arm], radius=thick * 0.3, fill=(238, 241, 246, 245))

    # 4 iconic SNES/arcade colored buttons (right side)
    bx = right - body_w * 0.23
    by = cy
    off = body_h * 0.165
    br = body_h * 0.088
    buttons = [
        (bx, by - off, (92, 200, 255, 255)),   # X (cyan)
        (bx, by + off, (245, 190, 107, 255)),  # B (amber)
        (bx - off, by, (103, 202, 156, 255)),  # Y (mint)
        (bx + off, by, (232, 99, 88, 255)),    # A (coral)
    ]
    for px_b, py_b, col in buttons:
        d.ellipse([px_b - br, py_b - br, px_b + br, py_b + br], fill=col)

    # Center Start / Select pills
    pw, ph = body_w * 0.065, body_h * 0.06
    for sx_off in (-body_w * 0.055, body_w * 0.055):
        d.rounded_rectangle(
            [cx + sx_off - pw / 2, cy + body_h * 0.06 - ph / 2, cx + sx_off + pw / 2, cy + body_h * 0.06 + ph / 2],
            radius=ph * 0.5,
            fill=(140, 152, 175, 210),
        )

    return img


def draw_front(w: int, h: int) -> Image.Image:
    """Transparent RGBA front layer: crisp FUNKY RETRO wordmark at bottom."""
    img = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    d = ImageDraw.Draw(img)
    s = min(w, h)
    font = load_font(int(s * 0.155), bold=True)
    text = "FUNKY RETRO"
    bbox = d.textbbox((0, 0), text, font=font)
    tw, th = bbox[2] - bbox[0], bbox[3] - bbox[1]
    tx = (w - tw) / 2
    ty = h * 0.75 - th / 2
    d.text((tx, ty + max(1, s * 0.01)), text, font=font, fill=(0, 0, 0, 170))
    d.text((tx, ty), text, font=font, fill=(246, 248, 252, 255))
    return img


def draw_banner(w: int, h: int) -> Image.Image:
    """Widescreen opaque RGB Top Shelf fallback banner."""
    base = draw_back(w, h).convert("RGBA")
    pad = draw_middle(int(h * 1.15), int(h * 0.92))
    base.alpha_composite(pad, dest=(int(w * 0.10), int(h * 0.05)))
    d = ImageDraw.Draw(base)
    title_font = load_font(int(h * 0.135), bold=True)
    sub_font = load_font(int(h * 0.055), bold=False)
    x_text = int(w * 0.44)
    d.text((x_text, int(h * 0.30)), "FUNKY RETRO", font=title_font, fill=(244, 246, 252, 255))
    d.text((x_text, int(h * 0.50)), "Kho Retro Arcade 4K · Lưu tự động lên NAS", font=sub_font, fill=(238, 165, 108, 255))
    d.text((x_text, int(h * 0.60)), "NES · SNES · GBA · Pokémon Anime · PS1 · N64 · PSP · Arcade", font=sub_font, fill=(165, 176, 198, 235))
    return base.convert("RGB")


def build_imagestack(stack_dir: Path, sizes: list[tuple[str, int, int]]):
    write_json(
        stack_dir / "Contents.json",
        {
            "info": {"author": "xcode", "version": 1},
            "layers": [
                {"filename": "Front.imagestacklayer"},
                {"filename": "Middle.imagestacklayer"},
                {"filename": "Back.imagestacklayer"},
            ],
        },
    )
    generators = {
        "Back": ("back", draw_back),
        "Middle": ("middle", draw_middle),
        "Front": ("front", draw_front),
    }
    for layer_name, (prefix, fn) in generators.items():
        layer_dir = stack_dir / f"{layer_name}.imagestacklayer"
        write_json(layer_dir / "Contents.json", {"info": {"author": "xcode", "version": 1}})
        imgset_dir = layer_dir / "Content.imageset"
        imgset_dir.mkdir(parents=True, exist_ok=True)
        images_meta = []
        for scale, w, h in sizes:
            fname = f"{prefix}_{scale}.png"
            fn(w, h).save(imgset_dir / fname, format="PNG")
            images_meta.append({"filename": fname, "idiom": "tv", "scale": scale})
        write_json(imgset_dir / "Contents.json", {"images": images_meta, "info": {"author": "xcode", "version": 1}})


def main():
    write_json(ROOT / "Contents.json", {"info": {"author": "xcode", "version": 1}})
    write_json(
        ROOT / "AccentColor.colorset" / "Contents.json",
        {
            "colors": [
                {
                    "color": {
                        "color-space": "srgb",
                        "components": {"alpha": "1.000", "blue": "0.329", "green": "0.545", "red": "0.933"},
                    },
                    "idiom": "universal",
                }
            ],
            "info": {"author": "xcode", "version": 1},
        },
    )

    brand = ROOT / "App Icon & Top Shelf Image.brandassets"
    write_json(
        brand / "Contents.json",
        {
            "assets": [
                {"filename": "App Icon - App Store.imagestack", "idiom": "tv", "role": "primary-app-icon", "size": "1280x768"},
                {"filename": "App Icon.imagestack", "idiom": "tv", "role": "primary-app-icon", "size": "400x240"},
                {"filename": "Top Shelf Image Wide.imageset", "idiom": "tv", "role": "top-shelf-image-wide", "size": "2320x720"},
                {"filename": "Top Shelf Image.imageset", "idiom": "tv", "role": "top-shelf-image", "size": "1920x720"},
            ],
            "info": {"author": "xcode", "version": 1},
        },
    )

    build_imagestack(brand / "App Icon.imagestack", [("1x", 400, 240), ("2x", 800, 480)])
    build_imagestack(brand / "App Icon - App Store.imagestack", [("1x", 1280, 768)])

    for folder, (w, h) in [
        ("Top Shelf Image.imageset", (1920, 720)),
        ("Top Shelf Image Wide.imageset", (2320, 720)),
    ]:
        d = brand / folder
        d.mkdir(parents=True, exist_ok=True)
        draw_banner(w, h).save(d / "banner.png", format="PNG")
        write_json(
            d / "Contents.json",
            {
                "images": [{"filename": "banner.png", "idiom": "tv", "scale": "1x"}],
                "info": {"author": "xcode", "version": 1},
            },
        )
    print("Generated tvOS Assets.xcassets successfully.")


if __name__ == "__main__":
    main()
