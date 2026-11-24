"""Draw the AutoMulti app icon.

The mark is the OBD-II diagnostic connector itself: a shallow trapezoid with two rows of pins. It is
not a car. The app never tells you about your car — it reads what the port gives it — and the icon
says that before the app opens. Amber on near-black is the same pairing the instrument uses inside:
at night, at arm's length, amber does not destroy dark adaptation the way blue-white does.

Run:  uv run --with pillow python tools/make_icon.py
"""
from PIL import Image, ImageDraw

S = 1024
K = 4                      # supersampling factor; everything below is in 1024-space
N = S * K

CHASSIS_TOP = (0x16, 0x16, 0x1A)
CHASSIS_BOTTOM = (0x0A, 0x0A, 0x0B)
AMBER = (0xF2, 0xA3, 0x3C)

def u(v: float) -> float:
    return v * K

img = Image.new("RGB", (N, N), CHASSIS_BOTTOM)
d = ImageDraw.Draw(img)

# A vertical lift so the case reads as a machined surface rather than a flat swatch.
for y in range(N):
    t = y / (N - 1)
    d.line(
        [(0, y), (N, y)],
        fill=tuple(round(a + (b - a) * t) for a, b in zip(CHASSIS_TOP, CHASSIS_BOTTOM)),
    )

# The connector housing. Wider at the top, like the real Type A socket.
TOP_Y, BOTTOM_Y = 296, 728
TOP_HALF, BOTTOM_HALF = 342, 292
CX = S / 2
hull = [
    (u(CX - TOP_HALF), u(TOP_Y)),
    (u(CX + TOP_HALF), u(TOP_Y)),
    (u(CX + BOTTOM_HALF), u(BOTTOM_Y)),
    (u(CX - BOTTOM_HALF), u(BOTTOM_Y)),
]
d.polygon(hull, outline=AMBER, width=round(u(30)))

# Sixteen pins, in the two rows the standard puts them in.
PIN_W, PIN_H, GAP = 34, 48, 24
ROWS = (432, 588)
span = 8 * PIN_W + 7 * GAP
for row_y in ROWS:
    x = CX - span / 2
    for _ in range(8):
        d.rectangle(
            [u(x), u(row_y - PIN_H / 2), u(x + PIN_W), u(row_y + PIN_H / 2)],
            fill=AMBER,
        )
        x += PIN_W + GAP

img.resize((S, S), Image.LANCZOS).save(
    "OpenCar/Assets.xcassets/AppIcon.appiconset/icon-1024.png"
)
print("wrote OpenCar/Assets.xcassets/AppIcon.appiconset/icon-1024.png")
