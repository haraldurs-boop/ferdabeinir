#!/usr/bin/env python3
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
    """Matrix style: falling green glyph columns, a hacker's suitcase, the name in a terminal font."""
    im = Image.new('RGB', (W, H), (0, 0, 0))
    d = ImageDraw.Draw(im)
    rain = ImageFont.truetype(MONO, 22)
    glyphs = '01ðþæöáéíóúý#$%&*+<>{}[]=/\\ABCDEFXYZ'
    # falling columns: bright head, fading tail; leave the middle a little calmer for the picture
    for x in range(4, W, 24):
        for _ in range(random.choice((1, 1, 2))):
            head = random.randrange(-200, H + 200); length = random.randrange(6, 26)
            for k in range(length):
                y = head - k * 26
                if y < -26 or y > H: continue
                fade = 1 - k / length
                if 380 < y < 1000 and 150 < x < 570: fade *= 0.35
                col = (210, 255, 210) if k == 0 else (0, int(60 + 175 * fade), int(20 + 40 * fade))
                d.text((x, y), random.choice(glyphs), font=rain, fill=col)
    G, G2, DARK = (0, 255, 90), (0, 160, 60), (12, 18, 14)
    # the suitcase: dark shell, neon edges, a terminal screen and a padlock
    d.rounded_rectangle([170, 560, 550, 900], 22, fill=DARK, outline=G, width=6)
    d.rounded_rectangle([290, 505, 430, 572], 16, outline=G, width=10)                       # handle
    d.line([(170, 640), (550, 640)], fill=G2, width=4)
    d.line([(170, 820), (550, 820)], fill=G2, width=4)
    d.rectangle([200, 665, 520, 800], fill=(0, 8, 0), outline=G2, width=3)                     # screen
    term = ImageFont.truetype(MONO, 22)
    for i, line in enumerate(('$ ssh root@beinir', '$ sudo pakka --netið', '[ OK ] Ferdanet uppi', '$ _')):
        d.text((214, 674 + i * 30), line, font=term, fill=G if i < 3 else (180, 255, 180))
    # padlock
    d.rounded_rectangle([470, 580, 520, 626], 6, fill=G2)
    d.arc([478, 556, 512, 600], 180, 360, fill=G2, width=6)
    d.ellipse([489, 596, 501, 608], fill=DARK)
    # Wi-Fi signal above the handle, in terminal style
    for i, r in enumerate((40, 70, 100)):
        d.arc([360 - r, 470 - r, 360 + r, 470 + r], 225, 315, fill=G if i < 2 else G2, width=7)
    d.ellipse([352, 462, 368, 478], fill=G)
    # wheels
    for x in (220, 500):
        d.ellipse([x - 20, 892, x + 20, 932], fill=(0, 0, 0), outline=G, width=4)
    # the name: terminal font with a green glow
    big = ImageFont.truetype(MONO, 140)
    for r, col in ((10, (0, 40, 12)), (6, (0, 80, 25)), (3, (0, 140, 45))):
        for dx in (-r, 0, r):
            for dy in (-r, 0, r):
                d.text((360 + dx, 1070 + dy), 'Beinir', font=big, fill=col, anchor='mm')
    d.text((360, 1070), 'Beinir', font=big, fill=(170, 255, 190), anchor='mm')
    small = ImageFont.truetype(MONO, 32)
    d.text((360, 1180), '> Pakka netinu niður…', font=small, fill=G, anchor='mm')
    return im.quantize(colors=64, dither=Image.Dither.NONE).convert('RGB')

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
