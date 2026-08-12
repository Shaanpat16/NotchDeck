#!/usr/bin/env python3
"""
Generate the NotchDeck app icon.

Run this rather than editing a PNG by hand:

    python3 Resources/make-icon.py

It writes Resources/icon.png (1024x1024), which build.sh and release.sh feed
to iconutil to produce AppIcon.icns. It also writes docs/icon.png for the
README at a size that doesn't make the page scroll.

THE DESIGN

One idea: the notch, and the panel it opens. The black notch hangs from the
top edge exactly as the real one does, with the concave flares either side that
make it recognisable; below it sits the deck it expands into. That's literally
what the app does, and it's the only silhouette a notch utility can own.

Proportion carries the whole thing. A first pass made the notch tall and narrow
and it read as a bookmark ribbon — short and wide is what makes it a notch.

Everything else is subordinate to that silhouette, because at 16x16 in the
Finder sidebar the silhouette is the only thing that survives. The album disc
and content rows inside the panel exist for 128px and above; they are drawn so
that when they disappear, nothing is lost.

Deliberately NOT following one Apple convention: macOS icons usually sit in a
824x824 content area inside the 1024 canvas. NotchDeck's notch has to touch the
top edge of its own shape to read correctly, so the squircle is drawn full and
the notch is anchored to it, rather than floating in the middle of the canvas.

Requires Pillow:  pip3 install --break-system-packages pillow
"""

from pathlib import Path

from PIL import Image, ImageDraw, ImageFilter

SIZE = 1024
ROOT = Path(__file__).resolve().parent.parent

# The content square, inset from the canvas the way macOS icons are.
INSET = 100
BOX = SIZE - INSET * 2

INK = (6, 6, 8, 255)               # the notch
SHELL_TOP = (84, 84, 96, 255)      # squircle gradient — light enough at the
SHELL_BOTTOM = (26, 26, 32, 255)   # top that the black notch actually reads
ACCENT_TOP = (86, 170, 255, 255)   # the deck
ACCENT_BOTTOM = (166, 112, 255, 255)


def superellipse_mask(size: int, box: int, inset: int, n: float = 5.0) -> Image.Image:
    """
    Apple's rounded-rect is a squircle, not a rounded rectangle. A plain
    rounded rect next to real macOS icons looks subtly wrong in a way that's
    hard to name, so this draws the actual superellipse.
    """
    ss = 4  # supersample, then downscale — cheaper than computing coverage
    mask = Image.new("L", (size * ss, size * ss), 0)
    draw = ImageDraw.Draw(mask)

    cx = cy = (inset + box / 2) * ss
    a = b = (box / 2) * ss

    points = []
    steps = 720
    for i in range(steps):
        t = i / steps * 2 * 3.141592653589793
        ct = __import__("math").cos(t)
        st = __import__("math").sin(t)
        x = cx + a * (abs(ct) ** (2 / n)) * (1 if ct >= 0 else -1)
        y = cy + b * (abs(st) ** (2 / n)) * (1 if st >= 0 else -1)
        points.append((x, y))

    draw.polygon(points, fill=255)
    return mask.resize((size, size), Image.LANCZOS)


def vertical_gradient(size: int, top: tuple, bottom: tuple,
                      y0: float = 0, y1: float = None) -> Image.Image:
    """
    Ramps between y0 and y1 and holds flat outside them.

    The y-range matters: a gradient computed across the whole canvas but only
    revealed through a band in the middle shows just the middle of the ramp, so
    a blue-to-purple deck came out uniformly purple. The ramp has to span the
    shape that will actually be visible.
    """
    y1 = size if y1 is None else y1
    span = max(y1 - y0, 1)
    grad = Image.new("RGBA", (1, size))
    for y in range(size):
        t = min(max((y - y0) / span, 0.0), 1.0)
        grad.putpixel((0, y), tuple(
            int(top[i] + (bottom[i] - top[i]) * t) for i in range(4)
        ))
    return grad.resize((size, size), Image.BICUBIC)


def rounded(draw, box, radius, fill):
    draw.rounded_rectangle(box, radius=radius, fill=fill)


def build() -> Image.Image:
    icon = Image.new("RGBA", (SIZE, SIZE), (0, 0, 0, 0))
    shell_mask = superellipse_mask(SIZE, BOX, INSET)

    def u(v):
        """Box-relative coordinate to absolute pixels."""
        return INSET + BOX * v

    # ---------------------------------------------------------------- shell
    shell = vertical_gradient(SIZE, SHELL_TOP, SHELL_BOTTOM, INSET, INSET + BOX)
    shell.putalpha(shell_mask)
    icon.alpha_composite(shell)

    # ---------------------------------------------------------------- deck
    deck_l, deck_r = u(0.075), u(0.925)
    deck_t, deck_b = u(0.375), u(0.83)
    deck_radius = BOX * 0.10

    glow = Image.new("RGBA", (SIZE, SIZE), (0, 0, 0, 0))
    rounded(ImageDraw.Draw(glow), [deck_l, deck_t, deck_r, deck_b],
            deck_radius, (110, 150, 255, 130))
    icon.alpha_composite(glow.filter(ImageFilter.GaussianBlur(40)))

    deck_mask = Image.new("L", (SIZE, SIZE), 0)
    rounded(ImageDraw.Draw(deck_mask), [deck_l, deck_t, deck_r, deck_b],
            deck_radius, 255)
    deck = vertical_gradient(SIZE, ACCENT_TOP, ACCENT_BOTTOM, deck_t, deck_b)
    deck.putalpha(deck_mask)
    icon.alpha_composite(deck)

    # ---------------------------------------------------------------- notch
    #
    # Short and wide, like the real one. The first attempt was tall and narrow
    # and read as a bookmark ribbon — proportion is doing all the work here.
    notch_l, notch_r = u(0.285), u(0.715)
    notch_t, notch_b = u(-0.03), u(0.20)
    notch_radius = BOX * 0.055
    flare = BOX * 0.05

    notch_layer = Image.new("RGBA", (SIZE, SIZE), (0, 0, 0, 0))
    nd = ImageDraw.Draw(notch_layer)
    rounded(nd, [notch_l, notch_t, notch_r, notch_b], notch_radius, INK)
    nd.rectangle([notch_l, notch_t, notch_r, notch_t + notch_radius * 2], fill=INK)

    # The concave flares either side. Drawn as a filled square with a circle
    # punched out of it — a convex corner would bulge the wrong way and lose
    # the one detail that makes this shape recognisable.
    for side in (-1, 1):
        edge = notch_l if side < 0 else notch_r
        x0 = edge - flare if side < 0 else edge
        fillet = Image.new("L", (SIZE, SIZE), 0)
        fd = ImageDraw.Draw(fillet)
        fd.rectangle([x0, INSET, x0 + flare, INSET + flare], fill=255)
        cx = x0 if side < 0 else x0 + flare
        fd.ellipse([cx - flare, INSET + flare - flare,
                    cx + flare, INSET + flare + flare], fill=0)
        notch_layer.paste(INK, (0, 0), fillet)

    notch_layer.putalpha(Image.composite(
        notch_layer.getchannel("A"), Image.new("L", (SIZE, SIZE), 0), shell_mask))
    icon.alpha_composite(notch_layer)

    # ---------------------------------------------------------------- detail
    #
    # Legible from ~128px up. Kept simple so that when it vanishes at 16px the
    # silhouette still carries the icon on its own.
    detail = ImageDraw.Draw(icon)

    disc = BOX * 0.135
    disc_x, disc_y = u(0.145), u(0.475)
    detail.ellipse([disc_x, disc_y, disc_x + disc, disc_y + disc],
                   fill=(255, 255, 255, 240))
    hole = disc * 0.24
    cx, cy = disc_x + disc / 2, disc_y + disc / 2
    detail.ellipse([cx - hole / 2, cy - hole / 2, cx + hole / 2, cy + hole / 2],
                   fill=(150, 105, 235, 255))

    row_x = disc_x + disc + BOX * 0.06
    row_h = BOX * 0.042
    for index, (width_factor, alpha) in enumerate(((0.33, 240), (0.22, 150))):
        y = disc_y + BOX * 0.012 + index * (row_h + BOX * 0.035)
        rounded(detail, [row_x, y, row_x + BOX * width_factor, y + row_h],
                row_h / 2, (255, 255, 255, alpha))

    # A soft top highlight last, so the whole thing sits in light rather than
    # looking like a hole punched in the Dock.
    rim = Image.new("RGBA", (SIZE, SIZE), (0, 0, 0, 0))
    ImageDraw.Draw(rim).ellipse([u(0.05), INSET - BOX * 0.10,
                                 u(0.95), INSET + BOX * 0.10],
                                fill=(255, 255, 255, 30))
    rim = rim.filter(ImageFilter.GaussianBlur(30))
    rim.putalpha(Image.composite(rim.getchannel("A"),
                                 Image.new("L", (SIZE, SIZE), 0), shell_mask))
    icon.alpha_composite(rim)

    return icon


def main() -> None:
    icon = build()

    out = ROOT / "Resources" / "icon.png"
    icon.save(out)
    print(f"wrote {out.relative_to(ROOT)}  ({icon.width}x{icon.height})")

    docs = ROOT / "docs"
    docs.mkdir(exist_ok=True)
    small = icon.resize((256, 256), Image.LANCZOS)
    small.save(docs / "icon.png")
    print(f"wrote {(docs / 'icon.png').relative_to(ROOT)}  (256x256)")

    # A quick look at how it holds up small, since that's where icons fail.
    preview = Image.new("RGBA", (16 + 128 + 16 + 64 + 16 + 32 + 16 + 16, 160),
                        (245, 245, 247, 255))
    x = 16
    for size in (128, 64, 32, 16):
        preview.alpha_composite(icon.resize((size, size), Image.LANCZOS),
                                (x, (160 - size) // 2))
        x += size + 16
    preview.save(docs / "icon-sizes.png")
    print(f"wrote {(docs / 'icon-sizes.png').relative_to(ROOT)}  (size check)")


if __name__ == "__main__":
    main()
