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

def draw_picture():
    im = Image.new('RGB', (W, H))
    d = ImageDraw.Draw(im)
    # night sky: deep blue to violet, in bands
    for y in range(H):
        k = y / H
        d.line([(0, y), (W, y)], fill=(int(10 + 50 * k), int(14 + 10 * k), int(48 + 50 * k)))
    # stars
    for _ in range(140):
        x, y, s = random.randrange(W), random.randrange(760), random.choice((2, 2, 3, 4))
        d.rectangle([x, y, x + s, y + s], fill=random.choice(((255, 255, 255), (255, 240, 180), (190, 220, 255))))
    # northern lights: three wavy ribbons
    for (c, base, amp, ph, thick) in (((60, 230, 140), 250, 60, 0.0, 70), ((60, 200, 230), 320, 50, 1.7, 50), ((230, 90, 200), 200, 40, 3.1, 36)):
        pts_top, pts_bot = [], []
        for x in range(0, W + 1, 8):
            y = base + amp * math.sin(x / 110 + ph) + 18 * math.sin(x / 37 + ph * 2)
            pts_top.append((x, y)); pts_bot.append((x, y + thick + 20 * math.sin(x / 70 + ph)))
        d.polygon(pts_top + pts_bot[::-1], fill=c)
        # a lighter core
        core = [(x, y + thick * 0.35) for x, y in pts_top] + [(x, y - thick * 0.35) for x, y in pts_bot[::-1]]
        d.polygon(core, fill=tuple(min(255, v + 70) for v in c))
    # mountains
    d.polygon([(0, 1000), (90, 880), (170, 940), (290, 820), (380, 900), (470, 850), (600, 930), (720, 860), (720, 1280), (0, 1280)], fill=(24, 20, 50))
    d.polygon([(250, 860), (290, 820), (330, 858), (305, 852), (290, 866), (272, 852)], fill=(235, 240, 255))   # snow cap
    d.polygon([(0, 1060), (140, 980), (260, 1040), (420, 960), (560, 1030), (720, 980), (720, 1280), (0, 1280)], fill=(14, 12, 32))
    # Wi-Fi rainbow rising from the suitcase
    cx, cy = 360, 760
    for i, col in enumerate(((255, 70, 70), (255, 150, 40), (255, 220, 50), (80, 210, 90), (60, 160, 255), (150, 90, 240))):
        r = 250 - i * 34
        d.pieslice([cx - r, cy - r, cx + r, cy + r], 200, 340, fill=col)
    d.pieslice([cx - 46, cy - 46, cx + 46, cy + 46], 200, 340, fill=(30, 24, 70))
    # the suitcase
    d.rounded_rectangle([210, 700, 510, 930], 26, fill=(250, 120, 50), outline=(70, 30, 20), width=8)
    d.rounded_rectangle([300, 650, 420, 712], 18, outline=(70, 30, 20), width=14)          # handle
    d.rectangle([210, 790, 510, 812], fill=(200, 80, 30))                                   # strap
    d.rectangle([346, 780, 374, 822], fill=(255, 210, 80), outline=(70, 30, 20), width=4)   # buckle
    # stickers
    d.ellipse([236, 830, 316, 910], fill=(60, 160, 255), outline=(255, 255, 255), width=5)
    f_s = ImageFont.truetype(FONT, 26)
    d.text((276, 870), 'IS', font=f_s, fill=(255, 255, 255), anchor='mm')
    d.rounded_rectangle([336, 840, 486, 896], 12, fill=(255, 230, 90), outline=(255, 255, 255), width=4)
    d.text((411, 868), '5 GHz!', font=f_s, fill=(110, 50, 20), anchor='mm')
    d.polygon([(250, 728), (270, 748), (250, 768), (230, 748)], fill=(255, 90, 160))        # a little heart-ish gem
    d.rounded_rectangle([420, 722, 492, 770], 10, fill=(130, 220, 120), outline=(255, 255, 255), width=4)
    d.text((456, 746), 'ok', font=f_s, fill=(20, 70, 30), anchor='mm')
    # wheels
    for x in (250, 470):
        d.ellipse([x - 22, 922, x + 22, 966], fill=(40, 40, 60), outline=(200, 200, 220), width=5)
    # the name, with a playful shadow
    f_big = ImageFont.truetype(FONT, 150)
    for dx, dy, col in ((10, 10, (230, 60, 160)), (5, 5, (60, 200, 230))):
        d.text((360 + dx, 1110 + dy), 'Beinir', font=f_big, fill=col, anchor='mm')
    d.text((360, 1110), 'Beinir', font=f_big, fill=(255, 255, 255), anchor='mm')
    f_mid = ImageFont.truetype(FONT, 34)
    d.text((360, 1215), 'Pakka netinu niður…', font=f_mid, fill=(255, 220, 120), anchor='mm')
    # posterize: no soft edges, fewer runs
    return im.quantize(colors=48, dither=Image.Dither.NONE).convert('RGB')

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
