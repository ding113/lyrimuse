#!/usr/bin/env python3
"""stack.py <out.png> <宽> <图...>:把几张可读性台的输出竖着拼成一张对照图(每张缩到同一宽度,左上角标文件名)。要 Pillow。
13 章 §5.3 的对照图:固定·标准、自适应·标准、固定·柔和、自适应·柔和,同一个时刻、同一种背景,上下排。"""
import sys

from PIL import Image, ImageDraw

out, width, files = sys.argv[1], int(sys.argv[2]), sys.argv[3:]
imgs = []
for f in files:
    im = Image.open(f).convert('RGB')
    h = int(im.height * width / im.width)
    imgs.append((f.split('/')[-1], im.resize((width, h), Image.LANCZOS)))
H = sum(i.height + 18 for _, i in imgs)
sheet = Image.new('RGB', (width, H), (128, 128, 128))
d = ImageDraw.Draw(sheet)
y = 0
for name, im in imgs:
    d.rectangle([0, y, width, y + 18], fill=(40, 40, 40))
    d.text((4, y + 3), name, fill=(255, 255, 0))
    sheet.paste(im, (0, y + 18))
    y += im.height + 18
sheet.save(out)
print(out)
