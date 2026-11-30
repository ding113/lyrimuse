"""Prepare JamendoLyrics MultiLang English subset: audio (official Jamendo download) + word/line references."""
import json
import os
import sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import numpy as np
import soundfile as sf

from common import AE, DATA, SR, clean_word, ffmpeg_decode, write_wav16

META = f"{AE}/dl/jamendolyrics-hf/subsets/en/metadata.jsonl"
AUD = f"{AE}/dl/jamendo-audio"

rows = [json.loads(l) for l in open(META, encoding="utf-8")]
summary = []
for d in rows:
    sid = d["name"]
    out = f"{DATA}/en/{sid}"
    os.makedirs(out, exist_ok=True)
    mp3 = f"{AUD}/{sid}.mp3"
    x44 = ffmpeg_decode(mp3, 44100, 2)
    sf.write(f"{out}/mix44.wav", x44, 44100, subtype="PCM_16")
    x16 = ffmpeg_decode(mp3, SR, 1)
    write_wav16(f"{out}/mix16.wav", x16)
    W = d["words"]
    units, lines, li, u0 = [], [], 0, 0
    for i, w in enumerate(W):
        cw = clean_word(w["text"])
        units.append(dict(t=cw, ok=bool(cw), s=float(w["start"]), e=float(w["end"]), line=li))
        if w["line_end"]:
            lines.append(dict(s=float(W[u0]["start"]), e=float(w["end"]), u0=u0, u1=i + 1))
            li, u0 = li + 1, i + 1
    if u0 < len(W):  # trailing words without a line_end flag
        lines.append(dict(s=float(W[u0]["start"]), e=float(W[-1]["end"]), u0=u0, u1=len(W)))
    ref = dict(id=sid, lang="en", dur=len(x16) / SR, units=units, lines=lines,
               license=d["license_type"], source=d["url"])
    with open(f"{out}/ref.json", "w", encoding="utf-8") as f:
        json.dump(ref, f, ensure_ascii=False)
    summary.append((sid, round(ref["dur"], 1), len(units), sum(u["ok"] for u in units), len(lines), len(d["lines"])))
for s in summary:
    print(*s)
print("songs", len(summary), "units", sum(s[2] for s in summary), "ok", sum(s[3] for s in summary),
      "lines", sum(s[4] for s in summary), "meta-lines", sum(s[5] for s in summary),
      "audio_min", round(sum(s[1] for s in summary) / 60, 1))
