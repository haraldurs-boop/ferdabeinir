#!/usr/bin/env python3
# Boot picture v3: Tyr rune, circuit traces, padlock and Wi-Fi arcs. Design by a friend of the maintainer,
# published with their permission. Packing code as in make-splash.py.
"""Draw the Ferðabeinir boot picture and pack it into the phone's splash partition format.

Splash format (bq Aquaris U2 LK, "CM-SPLASH!!" v1), worked out from the stock partition:
  header 512 bytes; image table from 0x20, 32 bytes per image:
    u32 width, height, 0, 0, size_in_bytes, 0, 0, offset_from_start
  image data: runs of 4 bytes = B, G, R, count (1..255 pixels)
  image 0 = boot logo, image 1 = fastboot screen (kept as it is: the bootloader prints text on it).
The new logo is written after image 1 and image 0's size and offset are updated.

Usage: make-splash.py STOCK_SPLASH.img OUT.img PREVIEW.png
"""
import math, random, struct, sys
from PIL import Image, ImageDraw, ImageFont

W, H = 720, 1280
FONT = '/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf'
random.seed(7)

MONO = '/usr/share/fonts/truetype/dejavu/DejaVuSansMono-Bold.ttf'

def draw_picture():
    """Matrix hacker splash screen with see-through Tyr rune (ᛏ), circuit traces, padlock & Wi-Fi arcs."""
    random.seed(42)
    im = Image.new('RGB', (W, H), (0, 0, 0))
    d = ImageDraw.Draw(im)

    G_BRIGHT = (180, 255, 200)
    G_NEON = (0, 255, 95)
    G_MID = (0, 175, 65)
    G_DIM = (0, 85, 32)
    G_DARK = (0, 42, 16)
    SHIELD_BG = (3, 14, 7)

    rain_lg = ImageFont.truetype(MONO, 22)
    rain_sm = ImageFont.truetype(MONO, 16)
    glyphs = '01ÐÞÆÖÁÉÍÓÚÝ#$%&*+<>{}[]=/\\'

    for col_idx, x in enumerate(range(8, W - 8, 22)):
        is_bg = (col_idx % 2 == 1)
        font_use = rain_sm if is_bg else rain_lg
        step_y = 20 if is_bg else 25
        for _ in range(2 if not is_bg else 1):
            head = random.randrange(-150, H + 250)
            length = random.randrange(8, 26)
            for k in range(length):
                y = head - k * step_y
                if y < -24 or y > H:
                    continue
                if 130 < x < 590 and 300 < y < 1140:
                    continue
                if 40 < x < 680 and 925 < y < 1130:   # keep the name and the status line clear (28 Nov)
                    continue
                fade = 1.0 - (k / length)
                if k == 0:
                    col = G_BRIGHT
                elif fade > 0.65:
                    col = G_NEON
                elif fade > 0.35:
                    col = G_MID
                elif fade > 0.15:
                    col = G_DIM
                else:
                    col = G_DARK
                d.text((x, y), random.choice(glyphs), font=font_use, fill=col)

    cx = 360
    for dx in (-26, -12, 0, 12, 26):
        d.line([(cx + dx, 445), (cx + dx, 865)], fill=G_DARK if dx in (-26, 26) else G_DIM, width=2)
    for dy in range(490, 840, 45):
        d.line([(160, dy), (560, dy)], fill=G_DARK, width=2)

    traces = [
        [(235, 455), (275, 495), (275, 535)],
        [(485, 455), (445, 495), (445, 535)],
        [(170, 565), (230, 565), (265, 600), (315, 600)],
        [(550, 565), (490, 565), (455, 600), (405, 600)],
        [(150, 650), (225, 650), (265, 690), (320, 690)],
        [(570, 650), (495, 650), (455, 690), (400, 690)],
        [(185, 745), (245, 745), (285, 785), (335, 785)],
        [(535, 745), (475, 745), (435, 785), (385, 785)],
        [(225, 845), (275, 845), (315, 805), (335, 805)],
        [(495, 845), (445, 845), (405, 805), (385, 805)],
        [(295, 880), (295, 835), (330, 800)],
        [(425, 880), (425, 835), (390, 800)],
    ]
    for pts in traces:
        d.line(pts, fill=G_MID, width=3)
        x0, y0 = pts[0]
        d.ellipse([x0 - 6, y0 - 6, x0 + 6, y0 + 6], fill=(0, 0, 0), outline=G_NEON, width=2)

    arrow_outer = [
        (360, 395), (515, 550), (465, 600), (398, 533), (398, 575), (525, 575), (525, 635),
        (398, 635), (398, 865), (322, 865), (322, 635), (195, 635), (195, 575), (322, 575),
        (322, 533), (255, 600), (205, 550),
    ]
    d.polygon(arrow_outer, outline=G_DIM)
    d.line(arrow_outer + [arrow_outer[0]], fill=G_NEON, width=5)
    d.line([(360, 405), (505, 550), (465, 590), (390, 515), (390, 583), (517, 583),
            (517, 627), (390, 627), (390, 857)], fill=G_BRIGHT, width=2)
    d.line([(360, 405), (215, 550), (255, 590), (330, 515), (330, 583), (203, 583),
            (203, 627), (330, 627), (330, 857)], fill=G_BRIGHT, width=2)

    shield_pts = [(360, 645), (415, 668), (408, 742), (360, 776), (312, 742), (305, 668)]
    d.polygon(shield_pts, fill=SHIELD_BG, outline=G_NEON)
    d.line(shield_pts + [shield_pts[0]], fill=G_NEON, width=4)
    d.arc([343, 678, 377, 712], 180, 360, fill=G_BRIGHT, width=4)
    d.rounded_rectangle([338, 700, 382, 738], 5, fill=G_NEON)
    d.ellipse([355, 711, 365, 721], fill=SHIELD_BG)
    d.rectangle([357, 717, 363, 729], fill=SHIELD_BG)

    wx, wy = 360, 362
    for r, w_arc, col in ((28, 6, G_BRIGHT), (54, 6, G_NEON), (80, 5, G_MID)):
        d.arc([wx - r, wy - r, wx + r, wy + r], 222, 318, fill=col, width=w_arc)
    d.ellipse([wx - 7, wy - 7, wx + 7, wy + 7], fill=G_BRIGHT)

    big = ImageFont.truetype(MONO, 136)
    for r, col in ((8, G_DARK), (4, G_DIM)):
        for dx, dy in ((-r, 0), (r, 0), (0, -r), (0, r)):
            d.text((360 + dx, 1005 + dy), 'Beinir', font=big, fill=col, anchor='mm')
    d.text((360, 1005), 'Beinir', font=big, fill=G_BRIGHT, anchor='mm')

    sub = ImageFont.truetype(MONO, 24)
    d.text((360, 1102), '$ ACTIVATING.ICELANDIC.CORE // RUNE_TÝR', font=sub, fill=G_NEON, anchor='mm')

    d.rectangle([160, 1148, 560, 1172], fill=SHIELD_BG, outline=G_MID, width=3)
    d.rectangle([165, 1153, 415, 1167], fill=G_NEON)

    return im.quantize(colors=24, dither=Image.Dither.NONE).convert('RGB')


def rle(im):
    out = bytearray(); px = im.tobytes()
    i, n = 0, W * H
    while i < n:
        r, g, b = px[3 * i], px[3 * i + 1], px[3 * i + 2]
        j = i + 1
        while j < n and j - i < 255 and px[3 * j] == r and px[3 * j + 1] == g and px[3 * j + 2] == b:
            j += 1
        out += bytes((b, g, r, j - i)); i = j
    return bytes(out)

def main():
    stock, out, preview = sys.argv[1:4]
    d = bytearray(open(stock, 'rb').read())
    assert d[:11] == b'CM-SPLASH!!', 'not a CM-SPLASH partition'
    w1, h1, _, _, size1, _, _, off1 = struct.unpack_from('<8I', d, 0x40)
    pic = draw_picture(); pic.save(preview)
    data = rle(pic)
    assert sum(data[3::4]) == W * H
    off0 = (off1 + size1 + 4095) // 4096 * 4096
    assert off0 + len(data) <= len(d), 'does not fit the partition'
    d[off0:off0 + len(data)] = data
    struct.pack_into('<8I', d, 0x20, W, H, 0, 0, len(data), 0, 0, off0)
    open(out, 'wb').write(d)
    print(f'logo {len(data)} bytes at {off0:#x}; fastboot image untouched at {off1:#x} ({size1} bytes)')

if __name__ == '__main__':
    main()
