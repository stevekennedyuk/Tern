#!/usr/bin/env python3
"""App Store promotional artwork for Tern SSH.

Uses the real simulator captures in ./screenshots (tools/screenshots/take-screenshots.sh)
and writes opaque RGB PNGs to ./screenshots/promo/:

    header_3840x1646.png      product page header (21:9)
    search_3840x2560.png      search results (3:2)
    search_1920x1280.png
    universal_5244x2950.png   one image for both (16:9); content kept inside the
                              area that survives both the 21:9 and 3:2 crops
    social_1200x630.png       link preview / social card (Open Graph)
    appstore_icon_1024x1024.png

    python3 tools/appstore/make_promo.py
"""
import os

from PIL import Image, ImageDraw, ImageFilter, ImageFont

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.normpath(os.path.join(HERE, "..", ".."))
SHOTS = os.path.join(ROOT, "screenshots")
OUT = os.path.join(SHOTS, "promo")
FONTS = os.path.join(HERE, "fonts")
ICON = os.path.join(ROOT, "iOS", "Tern", "Assets.xcassets", "AppIcon.appiconset", "AppIcon.png")

NAVY_T = (27, 43, 74)
NAVY_B = (7, 12, 24)
BLUE = (110, 168, 255)
GREEN = (140, 217, 110)
WHITE = (255, 255, 255)
SOFT = (196, 212, 236)
DIM = (140, 158, 190)

_fonts = {}


def font(kind, px):
    files = {"m": "Inter-Medium.otf", "sb": "Inter-SemiBold.otf", "xb": "Inter-ExtraBold.otf",
             "blk": "Inter-Black.otf"}
    key = (kind, int(px))
    if key not in _fonts:
        _fonts[key] = ImageFont.truetype(os.path.join(FONTS, files[kind]), max(1, int(px)))
    return _fonts[key]


def round_mask(w, h, r, k=4):
    """Antialiased rounded-rectangle mask (drawn large, scaled down)."""
    m = Image.new("L", (int(w) * k, int(h) * k), 0)
    ImageDraw.Draw(m).rounded_rectangle([0, 0, m.width - 1, m.height - 1], int(r * k), fill=255)
    return m.resize((int(w), int(h)), Image.LANCZOS)


def background(W, H, glow_x=0.70):
    img = Image.new("RGB", (W, H))
    top = Image.new("RGB", (1, 2))
    top.putpixel((0, 0), NAVY_T)
    top.putpixel((0, 1), NAVY_B)
    img.paste(top.resize((W, H), Image.BILINEAR))
    small = Image.new("RGBA", (W // 8, H // 8), (0, 0, 0, 0))  # wide glow at low res
    d = ImageDraw.Draw(small)
    r = small.height * 0.55
    cx, cy = small.width * glow_x, small.height * 0.48
    d.ellipse([cx - r, cy - r, cx + r, cy + r], fill=(*BLUE, 60))
    small = small.filter(ImageFilter.GaussianBlur(small.height * 0.2))
    glow = small.resize((W, H), Image.BILINEAR)
    img.paste(glow, (0, 0), glow)
    return img


def device(img, shot, x0, y0, w, radius_frac):
    """Pastes a capture in a thin dark bezel with a soft shadow."""
    cap = Image.open(os.path.join(SHOTS, shot)).convert("RGB")
    h = w * cap.height / cap.width
    bez = w * 0.022
    fw, fh = w + 2 * bez, h + 2 * bez
    r = fw * radius_frac
    sh = Image.new("RGBA", (int(fw) // 4 + 40, int(fh) // 4 + 40), (0, 0, 0, 0))
    ImageDraw.Draw(sh).rounded_rectangle([20, 20, 20 + fw / 4, 20 + fh / 4], r / 4, fill=(0, 0, 0, 140))
    sh = sh.filter(ImageFilter.GaussianBlur(fw / 60)).resize((int(fw) + 160, int(fh) + 160), Image.BILINEAR)
    img.paste(sh, (int(x0 - bez - 80 + fw * 0.01), int(y0 - bez - 80 + fw * 0.035)), sh)
    body = Image.new("RGB", (int(fw), int(fh)), (30, 33, 40))
    img.paste(body, (int(x0 - bez), int(y0 - bez)), round_mask(fw, fh, r))
    scr = cap.resize((int(w), int(h)), Image.LANCZOS)
    img.paste(scr, (int(x0), int(y0)), round_mask(w, h, r - bez))
    return h


def icon(size):
    ic = Image.open(ICON).convert("RGB").resize((size, size), Image.LANCZOS)
    return ic, round_mask(size, size, size * 0.225)


def compose(W, H, safe, name):
    """safe = (x0, y0, x1, y1): the part of the canvas every crop keeps."""
    img = background(W, H)
    sx0, sy0, sx1, sy1 = safe
    sw, sh = sx1 - sx0, sy1 - sy0

    # devices on the right: iPad split view, iPhone in front of its lower-left corner
    pad_h = sh * 1.02
    pad_w = pad_h * 2064 / 2752
    pad_x = sx1 - pad_w
    pad_y = sy0 + sh * 0.06
    device(img, "ipad-1-split.png", pad_x, pad_y, pad_w, 0.045)
    ph_h = sh * 0.84
    ph_w = ph_h * 1320 / 2868
    ph_x = pad_x - ph_w * 0.55
    ph_y = sy0 + sh * 0.22
    device(img, "iphone-1-terminal.png", ph_x, ph_y, ph_w, 0.13)

    # text on the left
    d = ImageDraw.Draw(img)
    tx = sx0 + sw * 0.01
    tw = ph_x - tx - sw * 0.03

    def fit(text, kind, px):
        while d.textlength(text, font=font(kind, px)) > tw and px > 10:
            px -= 2
        return font(kind, px)

    isz = int(sh * 0.17)
    ic, m = icon(isz)
    iy = int(sy0 + sh * 0.06)
    img.paste(ic, (int(tx), iy), m)
    d.text((tx + isz * 1.22, iy + isz * 0.5), "Tern SSH", font=fit("Tern SSH", "xb", int(isz * 0.42)),
           fill=WHITE, anchor="lm")
    l1, l2 = "Your servers.", "Every screen."
    px = min(fit(l1, "blk", int(sh * 0.14)).size, fit(l2, "blk", int(sh * 0.14)).size)
    y = iy + isz + sh * 0.10
    d.text((tx, y), l1, font=font("blk", px), fill=WHITE)
    y += px * 1.12
    d.text((tx, y), l2, font=font("blk", px), fill=BLUE)
    y += px * 1.45
    sub = "Fast SSH terminal · split panes · keys in iCloud Keychain"
    f = fit(sub, "m", int(sh * 0.046))
    d.text((tx, y), sub, font=f, fill=SOFT)
    y += f.size * 1.7
    small = "iPhone  ·  iPad  ·  iPhone Duo"
    d.text((tx, y), small, font=fit(small, "sb", min(int(sh * 0.036), int(f.size * 0.8))), fill=DIM)
    img.save(os.path.join(OUT, name))
    return name


def social(W=1200, H=630):
    img = background(W, H, glow_x=0.78)
    d = ImageDraw.Draw(img)
    device(img, "iphone-1-terminal.png", W * 0.66, H * 0.12, W * 0.27, 0.13)
    isz = 120
    ic, m = icon(isz)
    img.paste(ic, (70, 80), m)
    d.text((70 + isz + 26, 80 + isz / 2), "Tern SSH", font=font("xb", 58), fill=WHITE, anchor="lm")
    d.text((70, 270), "Your servers.", font=font("blk", 66), fill=WHITE)
    d.text((70, 345), "Every screen.", font=font("blk", 66), fill=BLUE)
    d.text((70, 450), "SSH terminal for iPhone, iPad and iPhone Duo", font=font("m", 27), fill=SOFT)
    d.text((70, 495), "nettek.uk/tern", font=font("sb", 25), fill=GREEN)
    img.save(os.path.join(OUT, f"social_{W}x{H}.png"))
    return f"social_{W}x{H}.png"


def main():
    os.makedirs(OUT, exist_ok=True)
    made = []
    W, H = 3840, 1646
    made.append(compose(W, H, (W * 0.08, H * 0.10, W * 0.92, H * 0.90), "header_3840x1646.png"))
    for W, H in ((3840, 2560), (1920, 1280)):
        made.append(compose(W, H, (W * 0.07, H * 0.14, W * 0.93, H * 0.86), f"search_{W}x{H}.png"))
    W, H = 5244, 2950
    hh, ww = W * 9 / 21, H * 1.5            # 21:9 crop height, 3:2 crop width
    x0, y0 = (W - ww) / 2, (H - hh) / 2
    made.append(compose(W, H, (x0 + ww * 0.05, y0 + hh * 0.08, x0 + ww * 0.95, y0 + hh * 0.92),
                        "universal_5244x2950.png"))
    made.append(social())
    Image.open(ICON).convert("RGB").resize((1024, 1024), Image.LANCZOS).save(
        os.path.join(OUT, "appstore_icon_1024x1024.png"))
    made.append("appstore_icon_1024x1024.png")
    for n in made:
        im = Image.open(os.path.join(OUT, n))
        assert im.mode == "RGB"
        print(f"{n:32s} {im.size[0]}x{im.size[1]}")


if __name__ == "__main__":
    main()
