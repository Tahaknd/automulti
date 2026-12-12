"""Build the AutoMulti app icon from the supplied mark.

The mark is an A with an amber crossbar: the letter the app is named for, with the one bar lit in
the same amber the instrument uses inside. At night, at arm's length, amber does not destroy dark
adaptation the way blue-white does.

`tools/icon-source.png` is the artwork as it was handed over: a rounded tile floating on white.
iOS wants the opposite — a square that bleeds to every edge, with no alpha and no corner rounding
of its own, because the system applies its own mask and any rounding baked into the file shows up
as a pale fringe inside it. So this script crops the tile out of its white page and pushes the
chassis outward into the four corners, taking each corner's colour from the nearest body pixel in
its own row so the rim highlight carries on round the turn instead of stopping short.

Run:  uv run --with pillow python tools/make_icon.py
"""
from collections import deque

from PIL import Image

SOURCE = "tools/icon-source.png"
OUT = "OpenCar/Assets.xcassets/AppIcon.appiconset/icon-1024.png"
S = 1024
PAGE = 200          # at or above this on every channel, a pixel is page or its halo, not the mark


def main() -> None:
    img = Image.open(SOURCE).convert("RGB")
    px = img.load()
    w, h = img.size

    def is_page(x: int, y: int) -> bool:
        r, g, b = px[x, y]
        return r >= PAGE and g >= PAGE and b >= PAGE

    # The tile's bounds on the page.
    xs = [x for x in range(w) if any(not is_page(x, y) for y in range(h))]
    ys = [y for y in range(h) if any(not is_page(x, y) for x in range(w))]
    if not xs or not ys:
        raise SystemExit(f"{SOURCE}: found no mark, only page")
    x0, x1, y0, y1 = xs[0], xs[-1], ys[0], ys[-1]
    tile = img.crop((x0, y0, x1 + 1, y1 + 1))
    tp = tile.load()
    tw, th = tile.size

    # What is left of the page inside the crop: the four rounded corners. Reached by flooding from
    # the corners, so the A — also near-white, but walled in by the chassis — is never touched.
    outside = [[False] * tw for _ in range(th)]
    q: deque[tuple[int, int]] = deque()
    for sx, sy in ((0, 0), (tw - 1, 0), (0, th - 1), (tw - 1, th - 1)):
        r, g, b = tp[sx, sy]
        if r >= PAGE and g >= PAGE and b >= PAGE and not outside[sy][sx]:
            outside[sy][sx] = True
            q.append((sx, sy))
    while q:
        x, y = q.popleft()
        for nx, ny in ((x + 1, y), (x - 1, y), (x, y + 1), (x, y - 1)):
            if 0 <= nx < tw and 0 <= ny < th and not outside[ny][nx]:
                r, g, b = tp[nx, ny]
                if r >= PAGE and g >= PAGE and b >= PAGE:
                    outside[ny][nx] = True
                    q.append((nx, ny))

    # Carry the chassis out to the edge, row by row.
    for y in range(th):
        row = outside[y]
        kept = [x for x in range(tw) if not row[x]]
        if not kept:
            continue
        left, right = tp[kept[0], y], tp[kept[-1], y]
        for x in range(tw):
            if row[x]:
                tp[x, y] = left if x < kept[0] else right

    tile.resize((S, S), Image.LANCZOS).save(OUT)
    print(f"wrote {OUT} from {SOURCE} ({tw}x{th} tile)")


if __name__ == "__main__":
    main()
