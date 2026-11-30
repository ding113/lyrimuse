"""Prepare GTSinger Mandarin Control_Group (clean studio vocals, professional singers, manual word/char
TextGrid alignment; CC BY-NC-SA 4.0) as data set 'zhgt'. Each song = its phrase segments concatenated
with 0.5 s silence; each segment = one line. Only condition: clean16.wav."""
import os
import re
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import json

import numpy as np

from common import AE, DATA, SR, ffmpeg_decode, is_cjk, write_wav16

SRC = f"{AE}/dl/gtsinger-zh"
GAPS = 0.5


def word_tier(path):
    t = open(path, encoding="utf-8").read()
    for tr in re.split(r"item \[\d+\]:", t)[1:]:
        if re.search(r'name = "(.*?)"', tr).group(1) != "word":
            continue
        iv = re.findall(r'xmin = ([\d.]+)\s*xmax = ([\d.]+)\s*text = "(.*?)"', tr)
        return [(float(a), float(b), x) for a, b, x in iv]
    return []


rows = []
for song in sorted(os.listdir(SRC)):
    d = f"{SRC}/{song}"
    segs = sorted(f[:-4] for f in os.listdir(d) if f.endswith(".wav") and os.path.exists(f"{d}/{f[:-4]}.TextGrid"))
    if not segs:
        continue
    audio, units, lines, off = [], [], [], 0.0
    for sg in segs:
        x = ffmpeg_decode(f"{d}/{sg}.wav", SR, 1)
        ws = [(a, b, t) for a, b, t in word_tier(f"{d}/{sg}.TextGrid") if len(t) == 1 and is_cjk(t)]
        if ws:
            u0 = len(units)
            for a, b, t in ws:
                units.append(dict(t=t, ok=True, s=round(off + a, 4), e=round(off + b, 4), line=len(lines)))
            lines.append(dict(s=units[u0]["s"], e=units[-1]["e"], u0=u0, u1=len(units)))
        audio.append(x); audio.append(np.zeros(int(GAPS * SR), dtype=np.float32))
        off += len(x) / SR + GAPS
    y = np.concatenate(audio)
    out = f"{DATA}/zhgt/{song}"
    os.makedirs(out, exist_ok=True)
    write_wav16(f"{out}/clean16.wav", y)
    ref = dict(id=song, lang="zh", dur=len(y) / SR, units=units, lines=lines,
               source="GTSinger (AaronZ345/GTSinger) Chinese Control_Group, CC BY-NC-SA 4.0")
    json.dump(ref, open(f"{out}/ref.json", "w", encoding="utf-8"), ensure_ascii=False)
    rows.append((song, round(ref["dur"], 1), len(units), len(lines)))
print("songs", len(rows), "chars", sum(r[2] for r in rows), "lines", sum(r[3] for r in rows),
      "audio_min", round(sum(r[1] for r in rows) / 60, 1))
