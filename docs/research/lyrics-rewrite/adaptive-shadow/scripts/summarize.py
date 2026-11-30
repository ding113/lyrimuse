#!/usr/bin/env python3
"""summarize.py <sweep 输出目录>:两层一起乘 s 扫出来的结果,每种背景、每个 s 的必读字 p10 最低值(跨 9 个时刻),
以及插值出的「过 3.0 / 过 3.3 要多少 s」。13 章 §3.3 那张表就是这么来的。"""
import collections
import glob
import re
import sys

root = sys.argv[1]
mins = collections.defaultdict(dict)
counts = collections.defaultdict(int)
for f in glob.glob(root + '/s*/*/out.txt'):
    s = float(re.search(r'/s([\d.]+)/', f).group(1))
    for line in open(f):
        p = line.rstrip('\n').split('\t')
        if len(p) < 5 or p[4] == 'SKIP':
            continue
        bg = p[0]
        v = float(p[1].split('=')[1])
        counts[(bg, s)] += 1
        mins[bg][s] = min(mins[bg].get(s, 99), v)
ss = sorted({s for d in mins.values() for s in d})
print('%-12s' % 'bg' + ''.join('%6.2f' % s for s in ss) + '   need3.0 need3.3 n')
for bg in mins:
    row = mins[bg]

    def need(th):
        prev = None
        for s in ss:
            if row.get(s, 0) >= th:
                if prev is None:
                    return '<%.2f' % s
                s0, v0 = prev
                v1 = row[s]
                return '%.2f' % (s0 + (th - v0) / (v1 - v0) * (s - s0))
            prev = (s, row.get(s, 0))
        return '>max'

    print('%-12s' % bg + ''.join('%6.2f' % row.get(s, 0) for s in ss)
          + '   %6s %6s %d' % (need(3.0), need(3.3), counts[(bg, ss[0])]))
