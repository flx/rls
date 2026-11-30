"""Draws the RLS app icon layers (transparent PNGs, 1024x1024) for an Icon Composer .icon."""
import math, random, sys, os
from PIL import Image, ImageDraw, ImageFilter

out_dir = sys.argv[1]
S = 2048          # supersampled canvas
F = S / 1024      # scale factor from 1024-space


def p(x, y):
    return (x * F, y * F)


def save(img, name):
    img.resize((1024, 1024), Image.LANCZOS).save(os.path.join(out_dir, name))


# ---------- stars layer ----------
stars = Image.new("RGBA", (S, S), (0, 0, 0, 0))
d = ImageDraw.Draw(stars)
rng = random.Random(7)


def sparkle(cx, cy, r, alpha):
    # four-point star
    pts = []
    for i in range(8):
        ang = i * math.pi / 4 - math.pi / 2
        rr = r if i % 2 == 0 else r * 0.28
        pts.append(p(cx + rr * math.cos(ang), cy + rr * math.sin(ang)))
    d.polygon(pts, fill=(255, 244, 214, alpha))


for cx, cy, r in [(205, 230, 46), (830, 200, 34), (860, 640, 40), (170, 700, 30), (760, 860, 22), (290, 470, 18), (735, 410, 16)]:
    sparkle(cx, cy, r, 235)
for _ in range(26):  # tiny dots, kept away from the bulb
    x, y = rng.uniform(80, 944), rng.uniform(80, 944)
    if (x - 512) ** 2 / 330 ** 2 + (y - 470) ** 2 / 400 ** 2 < 1:
        continue
    r = rng.uniform(4, 8)
    d.ellipse([p(x - r, y - r), p(x + r, y + r)], fill=(255, 255, 255, 200))
save(stars, "stars.png")

# ---------- bulb layer ----------
bulb = Image.new("RGBA", (S, S), (0, 0, 0, 0))

# soft glow
glow = Image.new("RGBA", (S, S), (0, 0, 0, 0))
gd = ImageDraw.Draw(glow)
gd.ellipse([p(232, 150), p(792, 710)], fill=(255, 196, 64, 150))
glow = glow.filter(ImageFilter.GaussianBlur(70 * F))
bulb.alpha_composite(glow)

# glass: radial-ish gradient built from concentric ellipses, masked to the bulb shape
mask = Image.new("L", (S, S), 0)
md = ImageDraw.Draw(mask)
md.ellipse([p(312, 190), p(712, 590)], fill=255)                       # globe
md.polygon([p(345, 480), p(679, 480), p(610, 680), p(414, 680)], fill=255)  # neck
md.rounded_rectangle([p(404, 640), p(620, 700)], radius=24 * F, fill=255)
mask = mask.filter(ImageFilter.GaussianBlur(1.2 * F))

glass = Image.new("RGBA", (S, S), (0, 0, 0, 0))
gl = ImageDraw.Draw(glass)
c0, c1 = (255, 252, 214), (255, 178, 40)   # center -> edge
for i in range(60, 0, -1):
    t = i / 60
    col = tuple(int(c0[k] + (c1[k] - c0[k]) * t) for k in range(3)) + (255,)
    r = 300 * t + 40
    gl.ellipse([p(490 - r, 380 - r), p(490 + r, 380 + r)], fill=col)
bulb.paste(glass, (0, 0), mask)

d = ImageDraw.Draw(bulb)
# winking face
ink = (120, 56, 12, 255)
d.ellipse([p(412, 372), p(456, 430)], fill=ink)                                    # open eye
d.arc([p(548, 380), p(608, 430)], start=200, end=340, fill=ink, width=int(15 * F))  # wink
d.arc([p(430, 420), p(594, 560)], start=25, end=155, fill=ink, width=int(16 * F))   # smile
blush = Image.new("RGBA", (S, S), (0, 0, 0, 0)); bd2 = ImageDraw.Draw(blush)
bd2.ellipse([p(370, 455), p(420, 485)], fill=(255, 120, 90, 120))
bd2.ellipse([p(604, 455), p(654, 485)], fill=(255, 120, 90, 120))
bulb.alpha_composite(blush.filter(ImageFilter.GaussianBlur(6 * F)))
d = ImageDraw.Draw(bulb)

# specular highlight
hl = Image.new("RGBA", (S, S), (0, 0, 0, 0))
hd = ImageDraw.Draw(hl)
hd.arc([p(352, 230), p(632, 510)], start=195, end=255, fill=(255, 255, 255, 230), width=int(28 * F))
a = hl.getchannel("A").filter(ImageFilter.GaussianBlur(2 * F))
hl = Image.new("RGBA", (S, S), (255, 255, 255, 0)); hl.putalpha(a)
bulb.alpha_composite(hl)

# screw base
base_top = 700
for i, (y0, col) in enumerate([(0, (205, 210, 222)), (40, (150, 156, 172)), (80, (205, 210, 222)), (120, (150, 156, 172))]):
    inset = i * 6
    d.rounded_rectangle([p(408 + inset, base_top + y0), p(616 - inset, base_top + y0 + 44)], radius=18 * F, fill=col + (255,))
d.ellipse([p(474, base_top + 150), p(550, base_top + 196)], fill=(96, 100, 116, 255))
# highlight stripe on base
bh = Image.new("RGBA", (S, S), (0, 0, 0, 0))
ImageDraw.Draw(bh).rounded_rectangle([p(426, base_top + 8), p(456, base_top + 150)], radius=10 * F, fill=(255, 255, 255, 90))
bulb.alpha_composite(bh)

k = 0.84
small = bulb.resize((int(S * k), int(S * k)), Image.LANCZOS)
bulb = Image.new("RGBA", (S, S), (0, 0, 0, 0))
bulb.alpha_composite(small, (int(S * (1 - k) / 2), int(S * (1 - k) / 2 + 10 * F)))
save(bulb, "bulb.png")

# flattened preview (gradient bg + layers) for quick viewing
bg = Image.new("RGBA", (S, S))
bd = ImageDraw.Draw(bg)
top, bot = (40, 32, 110), (120, 52, 140)
for y in range(S):
    t = y / S
    bd.line([(0, y), (S, y)], fill=tuple(int(top[k] + (bot[k] - top[k]) * t) for k in range(3)) + (255,))
bg.alpha_composite(stars)
bg.alpha_composite(bulb)
save(bg, "preview_flat.png")
print("ok")
