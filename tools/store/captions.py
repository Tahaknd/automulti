# Puts a caption over each App Store screenshot.
#
# The raw device screenshots in docs/store/screenshots/**/dark are what the app looks like; they say
# nothing on their own to someone scrolling search results, who gives the first two about three
# seconds. This composes each one onto a captioned frame and writes it to the sibling `captioned`
# directory, renumbered into the order the store should show them.
#
#   uv run --with pillow python tools/store/captions.py
#
# The look follows the app's own tokens (OpenCar/UI/Theme.swift): the same near-black base, the same
# orange signal, the corner brackets the live screen draws around a value. The app's rule "if it is
# monospaced, the vehicle said it" holds here too — these are our words, so they are set in the text
# face, never the mono one. Only the kicker is tracked out, the way the app sets a section header.
import os
import sys

from PIL import Image, ImageDraw, ImageFont

ROOT = os.path.join(os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__)))),
                    "docs", "store", "screenshots")
FONT = "/System/Library/Fonts/SFNS.ttf"

BASE = (0x09, 0x0A, 0x0B)       # Theme.base, dark
INK = (0xF4, 0xF4, 0xF6)        # Theme.ink
SIGNAL = (0xF2, 0xA3, 0x3C)     # Theme.signal
HAIRLINE = (0x2E, 0x30, 0x34)   # Theme.hairline

# Store order, then the source file. The strongest three come first: what the app shows, what it is
# for, and what you leave with.
PLATES = [
    ("01-live", "LIVE DATA", "CANLI VERİ",
     "Every number names the OBD request behind it",
     "Her sayının yanında onu üreten OBD isteği"),
    ("02-readiness", "READINESS", "HAZIRLIK",
     "Inspection readiness, read from the car",
     "Muayene hazırlığı, doğrudan arabadan"),
    ("07-report", "REPORTS", "RAPORLAR",
     "Every session becomes a report you can share",
     "Her oturum paylaşılabilir bir rapor olur"),
    ("06-vehicle", "RECOGNITION", "TANIMA",
     "It knows the car from what the car says",
     "Aracı, aracın kendi söylediğinden tanır"),
    ("03-adapter", "ADAPTER", "ADAPTÖR",
     "It measures your adapter, not just the car",
     "Yalnızca arabayı değil, adaptörü de ölçer"),
    ("04-traffic", "TRAFFIC", "TRAFİK",
     "Every byte that went over the wire",
     "Hat üzerinden geçen her bayt görünür"),
    ("08-report-ranges", "RANGES", "ARALIKLAR",
     "Each reading with the range it should sit in",
     "Her değer, olması gereken aralığıyla"),
    ("05-garage", "GARAGE", "GARAJ",
     "No make and model to pick from a list",
     "Listeden marka model seçmek yok"),
    ("09-profile", "LIMITS", "SINIRLAR",
     "It says what it cannot do, inside the app",
     "Yapamadıklarını uygulamanın içinde yazar"),
]

# Per device: the caption band's height, the side margin around the inset shot, and the type sizes.
LAYOUTS = {
    "iphone": dict(size=(1320, 2868), band=560, margin=145, kicker=34, title=78, lead=96, radius=44),
    "ipad": dict(size=(2048, 2732), band=470, margin=230, kicker=32, title=74, lead=92, radius=36),
}

SETS = [
    ("iphone", "en", os.path.join(ROOT, "en", "dark"), os.path.join(ROOT, "en", "captioned"), 3),
    ("iphone", "tr", os.path.join(ROOT, "tr", "dark"), os.path.join(ROOT, "tr", "captioned"), 4),
    ("ipad", "en", os.path.join(ROOT, "ipad", "en", "dark"), os.path.join(ROOT, "ipad", "en", "captioned"), 3),
    ("ipad", "tr", os.path.join(ROOT, "ipad", "tr", "dark"), os.path.join(ROOT, "ipad", "tr", "captioned"), 4),
]


def font(size, weight):
    f = ImageFont.truetype(FONT, size)
    f.set_variation_by_name(weight)
    return f


def wrap(draw, text, fnt, width):
    """Greedy wrap. A caption that needs more than two lines is a caption that is too long."""
    words, lines, line = text.split(), [], ""
    for w in words:
        trial = f"{line} {w}".strip()
        if draw.textlength(trial, font=fnt) <= width or not line:
            line = trial
        else:
            lines.append(line)
            line = w
    if line:
        lines.append(line)
    return lines


def tracked(draw, xy, text, fnt, fill, tracking):
    """Draw with letter spacing; PIL has no tracking of its own."""
    x, y = xy
    for ch in text:
        draw.text((x, y), ch, font=fnt, fill=fill)
        x += draw.textlength(ch, font=fnt) + tracking


def brackets(draw, box, colour, arm, weight):
    """The corner marks the live screen draws around a reading (Theme, `Bracketed`)."""
    x0, y0, x1, y1 = box
    for (cx, cy, dx, dy) in ((x0, y0, 1, 1), (x1, y0, -1, 1), (x0, y1, 1, -1), (x1, y1, -1, -1)):
        draw.line([(cx, cy), (cx + dx * arm, cy)], fill=colour, width=weight)
        draw.line([(cx, cy), (cx, cy + dy * arm)], fill=colour, width=weight)


def plate(src_path, kicker, title, layout):
    W, H = layout["size"]
    canvas = Image.new("RGB", (W, H), BASE)
    draw = ImageDraw.Draw(canvas)
    m = layout["margin"]

    f_kick = font(layout["kicker"], "Semibold")
    f_title = font(layout["title"], "Semibold")

    y = round(layout["band"] * 0.30)
    tracked(draw, (m, y), kicker, f_kick, SIGNAL, layout["kicker"] * 0.18)
    y += layout["kicker"] + round(layout["kicker"] * 0.95)

    lines = wrap(draw, title, f_title, W - 2 * m)
    if len(lines) > 2:
        raise SystemExit(f"caption needs {len(lines)} lines, two is the limit: {title!r}")
    for line in lines:
        draw.text((m, y), line, font=f_title, fill=INK)
        y += layout["lead"]

    # The screenshot itself, as wide as the margins allow, under the band.
    shot = Image.open(src_path).convert("RGB")
    if shot.size != (W, H):
        raise SystemExit(f"{src_path} is {shot.size}, expected {(W, H)}")
    iw = W - 2 * m
    ih = round(iw * H / W)
    shot = shot.resize((iw, ih), Image.LANCZOS)

    top = layout["band"]
    rounded = Image.new("L", (iw, ih), 0)
    ImageDraw.Draw(rounded).rounded_rectangle([0, 0, iw - 1, ih - 1], layout["radius"], fill=255)
    canvas.paste(shot, (m, top), rounded)
    draw.rounded_rectangle([m, top, m + iw - 1, top + ih - 1], layout["radius"],
                           outline=HAIRLINE, width=2)
    brackets(draw, (m - 22, top - 22, m + iw + 21, top + ih + 21), SIGNAL,
             arm=round(layout["title"] * 0.52), weight=4)
    return canvas


def main():
    total = 0
    for device, lang, src, out, idx in SETS:
        if not os.path.isdir(src):
            print(f"skip {device}/{lang}: {src} is not there")
            continue
        os.makedirs(out, exist_ok=True)
        for old in os.listdir(out):
            if old.endswith(".png"):
                os.remove(os.path.join(out, old))
        layout = LAYOUTS[device]
        for order, (stem, kick_en, kick_tr, title_en, title_tr) in enumerate(PLATES, start=1):
            src_path = os.path.join(src, f"{stem}.png")
            if not os.path.exists(src_path):
                raise SystemExit(f"missing source {src_path}")
            kicker = kick_en if lang == "en" else kick_tr
            title = title_en if lang == "en" else title_tr
            img = plate(src_path, kicker, title, layout)
            name = f"{order:02d}-{stem.split('-', 1)[1]}.png"
            img.save(os.path.join(out, name))
            total += 1
        print(f"{device}/{lang}: {len(PLATES)} written to {out}")
    print(f"{total} images")


if __name__ == "__main__":
    sys.exit(main())
