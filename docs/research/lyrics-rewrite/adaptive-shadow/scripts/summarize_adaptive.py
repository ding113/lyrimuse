#!/usr/bin/env python3
"""summarize_adaptive.py <sweep 输出目录>:`--adaptive` 跑出来的结果。每种背景 × 每一档(s = 「阴影」那一档的倍数):
必读字 p10 最低值(跨 9 个时刻)、画上去的贴字 / 大范围倍数范围(bench 打的是相对标准那一档的倍数,这里乘上 s)、读数。
最后列出不到 3.0 的。13 章 §5 的表就是这么来的。"""
import collections
import glob
import re
import sys

root = sys.argv[1]
rows = collections.defaultdict(list)
for f in glob.glob(root + '/s*/*/out.txt'):
    s = re.search(r'/s([\d.]+)/', f).group(1)
    for line in open(f):
        p = line.rstrip('\n').split('\t')
        if len(p) < 9 or p[4] == 'SKIP':
            continue
        shadow = [float(v) for v in p[7].split('=')[1].split(',')]
        reading = dict(kv.split(':') for kv in p[8].split('=', 1)[1].split(','))
        rows[(s, p[0])].append((float(p[1].split('=')[1]), shadow, reading))
fails = []
for (s, bg) in sorted(rows):
    r = rows[(s, bg)]
    k = float(s)
    p10 = min(x[0] for x in r)
    tight = [x[1][0] * k for x in r]
    wide = [x[1][1] * k for x in r]
    rd = r[0][2]
    if p10 < 3.0:
        fails.append((s, bg, p10))
    print('s=%-4s %-12s p10=%5.2f  tight=%.2f-%.2f  wide=%.2f-%.2f  mean=%s bright=%s texture=%s'
          % (s, bg, p10, min(tight), max(tight), min(wide), max(wide), rd['mean'], rd['bright'], rd['texture']))
print('below 3.0:', fails)
