"""ConcordeAI app icon (6b257: the star joins the family).

The artwork fills the FULL Apple icon grid — an 824x824 squircle on
the 1024 canvas (margins 100, corner radius ~185); anything bigger
gets shrunk by the OS and reads SMALLER in the Dock (learned in 5.2).
Inside: the family mark, four fanned strokes lit at their tips,
running off the tile on quiet charcoal — identical construction to ConcordeVPN's icon
(shared brand family; its make_icon.py is this file plus a lock) —
with an eight-point compass star in the upper-left pocket where the
VPN wears its padlock, same grey, same pocket (per Patrick). Drawn 2x
and downsampled because PIL draws without antialiasing.
"""
import math
import os
import subprocess

from PIL import Image, ImageDraw, ImageFilter

HERE = os.path.dirname(os.path.abspath(__file__))

S = 1024
M0 = 100            # Apple grid margin
SQ = S - 2 * M0     # 824 squircle
RAD = 185           # Apple's corner radius at this scale

def lerp(a, b, t):
    return tuple(int(a[i] + (b[i] - a[i]) * t) for i in range(3))


def squircle_mask():
    m = Image.new("L", (S, S), 0)
    d = ImageDraw.Draw(m)
    d.rounded_rectangle((M0, M0, S - M0, S - M0), radius=RAD, fill=255)
    return m


# The family mark (Patrick, 2026-12-23): four strokes that fan open a little
# as they rise, under one light. x, y, x, y in
# the mark's own units, y down. One shape, copied into every generator that
# draws it: ConcordeVPN's, ConcordeAI's and ConcordeGo's make_icon(s).py and
# the website's tools-make-*.py. Change them together.
MARK = [(2, 15, 5, 12), (6.096, 15, 12.134, 9.5),
        (10.408, 15, 20.055, 7), (14.968, 15, 28.902, 4.5)]
# One light across all the strokes (Patrick, 2026-12-24), dark at the back and
# white at the front: lit each at its own tip, they read as balls in flight
# instead of one shape leaning forward.
LIGHT = [(0.0, (127, 134, 147)), (0.45, (185, 190, 200)), (1.0, (255, 255, 255))]
# On the tile the mark runs off the edge: these are hundredths of the
# squircle's side. The shortest stroke falls outside it.
MARK_K, MARK_X, MARK_Y = 5.2, -46.88, 23.0
# where the light starts and ends, in the mark's units: the part on the tile
LIGHT_FROM, LIGHT_TO = (9, 17), (28, 5)


def light(t):
    t = max(0.0, min(1.0, t))
    for (a, ca), (b, cb) in zip(LIGHT, LIGHT[1:]):
        if t <= b:
            return lerp(ca, cb, (t - a) / (b - a))
    return LIGHT[-1][1]


def bars_layer(small=False):
    """The mark over the lower half of the tile, cropped by the squircle at
    composite time. `small` (32 px and under) thins the strokes, so the
    gaps between them survive. Drawn 2x and downsampled."""
    X = 2
    u = (S - 2 * M0) / 100.0
    k = MARK_K * u * X
    ox, oy = (M0 + MARK_X * u) * X, (M0 + MARK_Y * u) * X
    r = (1.95 if small else 2.3) * k / 2
    m = Image.new("L", (S * X, S * X), 0)
    d = ImageDraw.Draw(m)
    for x0, y0, x1, y1 in MARK:
        ax, ay, bx, by = ox + x0 * k, oy + y0 * k, ox + x1 * k, oy + y1 * k
        n = math.hypot(bx - ax, by - ay)
        dx, dy = (bx - ax) / n, (by - ay) / n
        d.polygon([(ax - dy * r, ay + dx * r), (bx - dy * r, by + dx * r),
                   (bx + dy * r, by - dx * r), (ax + dy * r, ay - dx * r)], fill=255)
        for cx, cy in ((ax, ay), (bx, by)):
            d.ellipse((cx - r, cy - r, cx + r, cy + r), fill=255)
    # the light: worked out small, then enlarged
    (fx, fy), (tx, ty) = LIGHT_FROM, LIGHT_TO
    gx, gy = tx - fx, ty - fy
    g = Image.new("RGB", (256, 256))
    px, q = g.load(), S * X / 256.0
    for j in range(256):
        for i in range(256):
            u, v = ((i + .5) * q - ox) / k - fx, ((j + .5) * q - oy) / k - fy
            px[i, j] = light((u * gx + v * gy) / (gx * gx + gy * gy))
    lay = Image.new("RGBA", (S * X, S * X), (0, 0, 0, 0))
    lay.paste(g.resize(lay.size, Image.BICUBIC), (0, 0), m)
    return lay.resize((S, S), Image.LANCZOS)


def pocket(badge, small=False):
    """The badge at the size that clears the mark, in the upper-left pocket;
    a touch larger where the whole icon is small."""
    f = 0.86 if small else 0.74
    n = round(S * f)
    out = Image.new("RGBA", (S, S), (158, 163, 172, 0))
    cx, cy = (330, 312) if small else (318, 296)
    out.paste(badge.resize((n, n), Image.LANCZOS), (round(cx - 320 * f), round(cy - 330 * f)))
    return out


def star_layer():
    """An eight-point compass star FITTED into the charcoal upper-left
    pocket — the same grey and the same pocket as ConcordeVPN's lock
    (per Patrick: "same grey as the lock, same grey behind the icon").
    Needle spikes: N/S/E/W long, diagonals short, each a slender kite
    widest ~28% out from the hub; a small four-point twinkle is
    KNOCKED OUT of the hub so the centre reads as a star, not a blob,
    at Dock sizes. Drawn 2x and downsampled like everything else."""

    from PIL import ImageChops
    X = 2
    lay = Image.new("RGBA", (S * X, S * X), (0, 0, 0, 0))
    d = ImageDraw.Draw(lay)
    c = (158, 163, 172, 255)        # the lock's grey, verbatim
    cx, cy = 320, 330               # the VPN lock's pocket centre
    R1, R2 = 190.0, 120.0           # long needles / diagonals
    HW, BW = 18.0, 0.28             # needle half-width, widest at 28%
    for k in range(8):
        ang = k * math.pi / 4
        R = R1 if k % 2 == 0 else R2
        ux, uy = math.cos(ang), math.sin(ang)
        px_, py_ = -uy, ux
        tip = ((cx + ux * R) * X, (cy + uy * R) * X)
        b1 = ((cx + ux * R * BW + px_ * HW) * X,
              (cy + uy * R * BW + py_ * HW) * X)
        b2 = ((cx + ux * R * BW - px_ * HW) * X,
              (cy + uy * R * BW - py_ * HW) * X)
        d.polygon([tip, b1, (cx * X, cy * X), b2], fill=c)
    # the twinkle cutout: a four-point star (tips N/S/E/W, concave
    # waist on the diagonals) subtracted from the alpha
    hole = Image.new("L", lay.size, 0)
    hd = ImageDraw.Draw(hole)
    r_o, r_i = 42.0, 13.0
    pts = []
    for k in range(8):
        ang = k * math.pi / 4
        r = r_o if k % 2 == 0 else r_i
        pts.append(((cx + math.cos(ang) * r) * X,
                    (cy + math.sin(ang) * r) * X))
    hd.polygon(pts, fill=255)
    lay.putalpha(ImageChops.subtract(lay.split()[3], hole))
    return lay.resize((S, S), Image.LANCZOS)


def build(small=False):
    mask = squircle_mask()

    # quiet charcoal, faintly darker at the bottom — flat like the app's
    # About panel, no starfield, no theatrics
    art = Image.new("RGB", (S, S))
    px = art.load()
    top, bot = (46, 48, 54), (33, 34, 39)
    for y in range(S):
        c = lerp(top, bot, y / S)
        for x in range(S):
            px[x, y] = c

    mark = bars_layer(small)
    mw, mh = mark.size
    mx = (S - mw) // 2
    my = (S - mh) // 2

    # a soft bloom behind the mark so it sits in light
    glow = Image.new("RGB", (S, S), (0, 0, 0))
    glow.paste(mark.convert("RGB"), (mx, my), mark.split()[3])
    glow = glow.filter(ImageFilter.GaussianBlur(60))
    from PIL import ImageChops
    art = ImageChops.add(art, glow.point(lambda v: int(v * 0.30)))

    art.paste(mark.convert("RGB"), (mx, my), mark.split()[3])

    star = pocket(star_layer(), small)
    art.paste(star.convert("RGB"), (0, 0), star.split()[3])

    out = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    out.paste(art, (0, 0), mask)
    bd = ImageDraw.Draw(out)
    bd.rounded_rectangle((M0, M0, S - M0, S - M0), radius=RAD,
                         outline=(255, 255, 255, 40), width=2)
    return out


def export(icon, small):
    prev = os.path.join(HERE, "icon_preview.png")
    icon.resize((512, 512), Image.LANCZOS).save(prev)
    iconset = os.path.join(HERE, "MillenAI.iconset")
    os.makedirs(iconset, exist_ok=True)
    for pt in (16, 32, 128, 256, 512):
        for mult in (1, 2):
            px = pt * mult
            name = ("icon_%dx%d.png" % (pt, pt) if mult == 1
                    else "icon_%dx%d@2x.png" % (pt, pt))
            (small if px <= 32 else icon).resize((px, px), Image.LANCZOS).save(
                os.path.join(iconset, name))
    icns = os.path.join(HERE, "MillenAI.icns")
    subprocess.run(["iconutil", "-c", "icns", iconset, "-o", icns],
                   check=True)
    ico = os.path.join(HERE, "MillenAI.ico")
    icon.save(ico, sizes=[(16, 16), (32, 32), (48, 48), (64, 64),
                          (128, 128), (256, 256)])
    print("preview:", prev)
    print("icns:", icns, os.path.getsize(icns))
    print("ico:", ico, os.path.getsize(ico))


def export_shell(icon, small):
    """shell/src-tauri/icons: the desktop shell's PNGs, the Windows tiles,
    and copies of the .icns and .ico."""
    import shutil
    d = os.path.join(HERE, "shell", "src-tauri", "icons")
    sizes = {"32x32": 32, "64x64": 64, "128x128": 128, "128x128@2x": 256,
             "icon": 512, "StoreLogo": 50}
    for px in (30, 44, 71, 89, 107, 142, 150, 284, 310):
        sizes["Square%dx%dLogo" % (px, px)] = px
    for name, px in sizes.items():
        (small if px <= 32 else icon).resize((px, px), Image.LANCZOS).save(
            os.path.join(d, name + ".png"))
    shutil.copyfile(os.path.join(HERE, "MillenAI.icns"), os.path.join(d, "icon.icns"))
    shutil.copyfile(os.path.join(HERE, "MillenAI.ico"), os.path.join(d, "icon.ico"))
    print("shell:", d)


if __name__ == "__main__":
    big, small = build(), build(small=True)
    export(big, small)
    export_shell(big, small)
