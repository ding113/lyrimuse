"""Prepare MIR-1k-partial-align (17 Mandarin songs with manual character onsets, Wang et al. 2023)
from MIR-1K UndividedWavfile (16 kHz stereo; left = karaoke accompaniment, right = amateur vocal).
mix = (L+R)/2 ; clean = R (oracle 'perfect separation').  Lines = GT phrases split at pauses >= GAP s."""
import json
import os
import sys
import zipfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import numpy as np
import soundfile as sf

from common import AE, DATA, SR, is_cjk, write_wav16

ZIP = f"{AE}/dl/mir1k-wayback/MIR-1K.zip"
ANN = f"{AE}/dl/wang2023-annot/MIR1k_partial_align.json"
GAP, MINLEN, MAXLEN = 0.3, 3, 20

ann = [x for x in json.load(open(ANN, encoding="utf-8")) if "on_offset" in x]
z = zipfile.ZipFile(ZIP)
members = {os.path.basename(n): n for n in z.namelist() if "/undividedwavfile/" in n.lower() and n.lower().endswith(".wav")}
print("undivided wavs in zip:", len(members))


def split_lines(oo):
    # break at pauses >= GAP; merge too-short phrases forward; split long phrases at their largest pause
    cuts = [i for i in range(1, len(oo)) if oo[i][0] - oo[i - 1][1] >= GAP]
    bounds = [0] + cuts + [len(oo)]
    segs = [(bounds[k], bounds[k + 1]) for k in range(len(bounds) - 1)]
    merged = []
    for a, b in segs:
        if merged and (merged[-1][1] - merged[-1][0] < MINLEN) and oo[a][0] - oo[merged[-1][1] - 1][1] < 1.0:
            merged[-1] = (merged[-1][0], b)
        else:
            merged.append((a, b))
    out = []
    stack = merged[::-1]
    while stack:
        a, b = stack.pop()
        if b - a > MAXLEN:
            gaps = [(oo[i][0] - oo[i - 1][1], i) for i in range(a + MINLEN, b - MINLEN + 1)]
            _, m = max(gaps)
            stack += [(m, b), (a, m)]
        else:
            out.append((a, b))
    return out


rows = []
for x in ann:
    sid = x["song_id"][:-4]
    raw = z.read(members[x["song_id"]])
    tmp = f"{AE}/work/_tmp_{sid}.wav"
    open(tmp, "wb").write(raw)
    y, sr = sf.read(tmp, dtype="float32")
    os.remove(tmp)
    assert sr == SR and y.ndim == 2 and y.shape[1] == 2, (sid, sr, y.shape)
    out = f"{DATA}/zh/{sid}"
    os.makedirs(out, exist_ok=True)
    acc, voc = y[:, 0], y[:, 1]
    mix = 0.5 * (acc + voc)
    write_wav16(f"{out}/mix16.wav", mix)
    write_wav16(f"{out}/clean16.wav", voc)
    # separator input: 44.1 kHz dual-mono of the same mixture
    import subprocess
    p16 = f"{out}/mix16.wav"
    subprocess.run(["ffmpeg", "-v", "quiet", "-y", "-i", p16, "-ac", "2", "-ar", "44100", "-c:a", "pcm_s16le",
                    f"{out}/mix44.wav"], check=True)
    oo = x["on_offset"]
    units = [dict(t=ch, ok=is_cjk(ch), s=float(a), e=float(b), line=None) for ch, (a, b) in zip(x["lyric"], oo)]
    lines = []
    for li, (a, b) in enumerate(split_lines(oo)):
        for i in range(a, b):
            units[i]["line"] = li
        lines.append(dict(s=float(oo[a][0]), e=float(oo[b - 1][1]), u0=a, u1=b))
    snr = 10 * np.log10(np.sum(voc ** 2) / max(1e-9, np.sum(acc ** 2)))
    ref = dict(id=sid, lang="zh", dur=len(mix) / SR, units=units, lines=lines, vocal_to_acc_db=round(float(snr), 2),
               source="MIR-1K UndividedWavfile + MIR-1k-partial-align (Wang et al. 2023)")
    json.dump(ref, open(f"{out}/ref.json", "w", encoding="utf-8"), ensure_ascii=False)
    rows.append((sid, round(ref["dur"], 1), len(units), len(lines), round(snr, 1)))
for r in rows:
    print(*r)
print("songs", len(rows), "chars", sum(r[2] for r in rows), "lines", sum(r[3] for r in rows),
      "audio_min", round(sum(r[1] for r in rows) / 60, 1), "median vocal/acc dB", np.median([r[4] for r in rows]))
