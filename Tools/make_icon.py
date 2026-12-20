"""Draws the QuadPane app icon and packs it as an .icns file.

Run from the repository root:
    pip install cairocffi pillow
    python3 Tools/make_icon.py
The results are written to Assets/.
"""
import cairocffi as cairo, math, struct, io
from PIL import Image

S = 1024

def squircle(ctx, x, y, w, h, r):
    # Rounded rectangle with smooth (superellipse-like) corners.
    k = 0.5523 * 1.28
    ctx.new_sub_path()
    ctx.move_to(x + r, y)
    ctx.line_to(x + w - r, y)
    ctx.curve_to(x + w - r + r * k, y, x + w, y + r - r * k, x + w, y + r)
    ctx.line_to(x + w, y + h - r)
    ctx.curve_to(x + w, y + h - r + r * k, x + w - r + r * k, y + h, x + w - r, y + h)
    ctx.line_to(x + r, y + h)
    ctx.curve_to(x + r - r * k, y + h, x, y + h - r + r * k, x, y + h - r)
    ctx.line_to(x, y + r)
    ctx.curve_to(x, y + r - r * k, x + r - r * k, y, x + r, y)
    ctx.close_path()

def rrect(ctx, x, y, w, h, r):
    ctx.new_sub_path()
    ctx.arc(x + w - r, y + r, r, -math.pi / 2, 0)
    ctx.arc(x + w - r, y + h - r, r, 0, math.pi / 2)
    ctx.arc(x + r, y + h - r, r, math.pi / 2, math.pi)
    ctx.arc(x + r, y + r, r, math.pi, 1.5 * math.pi)
    ctx.close_path()

surface = cairo.ImageSurface(cairo.FORMAT_ARGB32, S, S)
ctx = cairo.Context(surface)

# macOS icon grid: 824pt body centred on a 1024 canvas.
M, B = 100, 824
R = 186

# Soft shadow under the body.
for i in range(18):
    a = 0.016 * (1 - i / 18)
    squircle(ctx, M - i * 0.6, M + 10 - i * 0.2 + i * 0.9, B + i * 1.2, B + i * 1.2, R + i)
    ctx.set_source_rgba(0, 0, 0, a)
    ctx.fill()

# Body: deep blue gradient.
squircle(ctx, M, M, B, B, R)
g = cairo.LinearGradient(0, M, 0, M + B)
g.add_color_stop_rgb(0, 0.27, 0.56, 0.98)
g.add_color_stop_rgb(1, 0.10, 0.25, 0.66)
ctx.set_source(g)
ctx.fill_preserve()
ctx.save()
ctx.clip()
# Gentle top highlight.
h = cairo.LinearGradient(0, M, 0, M + B * 0.5)
h.add_color_stop_rgba(0, 1, 1, 1, 0.20)
h.add_color_stop_rgba(1, 1, 1, 1, 0.0)
ctx.rectangle(M, M, B, B * 0.5)
ctx.set_source(h)
ctx.fill()
ctx.restore()

# Four panes in a 2x2 grid.
pad, gap = 132, 40
inner = B - 2 * pad
pw = (inner - gap) / 2
ox, oy = M + pad, M + pad
pr = 34

def pane(col, row, active):
    x = ox + col * (pw + gap)
    y = oy + row * (pw + gap)
    # drop shadow
    rrect(ctx, x, y + 8, pw, pw, pr)
    ctx.set_source_rgba(0.03, 0.10, 0.32, 0.28)
    ctx.fill()
    rrect(ctx, x, y, pw, pw, pr)
    if active:
        ctx.set_source_rgb(1, 1, 1)
    else:
        ctx.set_source_rgba(1, 1, 1, 0.80)
    ctx.fill()
    # header strip
    ctx.save()
    rrect(ctx, x, y, pw, pw, pr)
    ctx.clip()
    ctx.rectangle(x, y, pw, 54)
    if active:
        ctx.set_source_rgb(1.0, 0.62, 0.16)      # orange: the pane in use
    else:
        ctx.set_source_rgba(0.16, 0.36, 0.80, 0.30)
    ctx.fill()
    ctx.restore()
    # rows suggesting a file list
    widths = [0.70, 0.52, 0.62, 0.40]
    for i, w in enumerate(widths):
        ry = y + 54 + 30 + i * 40
        rrect(ctx, x + 30, ry, 22, 16, 5)
        ctx.set_source_rgba(0.16, 0.36, 0.80, 0.75 if active else 0.45)
        ctx.fill()
        rrect(ctx, x + 64, ry, (pw - 94) * w, 16, 8)
        ctx.set_source_rgba(0.12, 0.20, 0.42, 0.38 if active else 0.24)
        ctx.fill()

pane(0, 0, True)
pane(1, 0, False)
pane(0, 1, False)
pane(1, 1, False)

surface.write_to_png("Assets/icon_1024.png")

# Pack an .icns file. Each entry: 4-byte type, 4-byte length (incl. header), PNG data.
base = Image.open("Assets/icon_1024.png").convert("RGBA")
entries = [("icp4", 16), ("icp5", 32), ("icp6", 64), ("ic07", 128), ("ic08", 256),
           ("ic09", 512), ("ic10", 1024), ("ic11", 32), ("ic12", 64), ("ic13", 256), ("ic14", 512)]
body = b""
for kind, size in entries:
    buf = io.BytesIO()
    base.resize((size, size), Image.LANCZOS).save(buf, format="PNG")
    data = buf.getvalue()
    body += kind.encode("ascii") + struct.pack(">I", len(data) + 8) + data
with open("Assets/AppIcon.icns", "wb") as f:
    f.write(b"icns" + struct.pack(">I", len(body) + 8) + body)

print("wrote Assets/icon_1024.png and Assets/AppIcon.icns")
