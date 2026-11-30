"""Shared helpers for the aligner benchmark (numpy/soundfile only, so every env can import it).

Layout (all under $AE/work/data/<lang>/<sid>/):
  ref.json          reference units (words for en, characters for zh) with GT onsets/offsets and lines
  mix44.wav         44.1 kHz stereo mixture (separator input)
  <cond>16.wav      16 kHz mono input for aligners; cond in {mix, htdemucs_ft, mdx, clean}
Never print unit texts: they are song lyrics.
"""
import json
import os
import subprocess
import unicodedata

import numpy as np
import soundfile as sf

AE = os.environ["AE"]
DATA = f"{AE}/work/data"
RAW = os.environ.get("AE_RAW", f"{AE}/results/raw")   # override for the isolated timing pass
SR = 16000
RT_K = 5            # real-time experiment: first K lines per song
RT_PRE, RT_LEN = 2.5, 10.0   # window = [prior_start - RT_PRE, +RT_LEN]
LW_SIGMA, LW_CLIP, LW_PAD = 0.25, 0.6, 1.0
SEG_MAX, SEG_GAP = 25.0, 3.0


def ffmpeg_decode(path, sr, ch):
    out = subprocess.run(["ffmpeg", "-v", "quiet", "-i", path, "-ac", str(ch), "-ar", str(sr), "-f", "f32le", "-"],
                         capture_output=True, check=True).stdout
    x = np.frombuffer(out, dtype=np.float32)
    return x.reshape(-1, ch) if ch > 1 else x


def items(lang):
    d = f"{DATA}/{lang}"
    return sorted(s for s in os.listdir(d) if os.path.exists(f"{d}/{s}/ref.json"))


def load_ref(lang, sid):
    with open(f"{DATA}/{lang}/{sid}/ref.json", encoding="utf-8") as f:
        return json.load(f)


def load16(lang, sid, cond):
    x, sr = sf.read(f"{DATA}/{lang}/{sid}/{cond}16.wav", dtype="float32")
    assert sr == SR
    return x if x.ndim == 1 else x.mean(axis=1)


def is_cjk(ch):
    return "一" <= ch <= "鿿" or "㐀" <= ch <= "䶿"


def kept(ch):
    # same rule as the official Qwen3-ForcedAligner text cleaner
    if ch == "'":
        return True
    c = unicodedata.category(ch)
    return c.startswith("L") or c.startswith("N")


def clean_word(w):
    return "".join(ch for ch in w if kept(ch))


def _rng(*keys):
    h = 1469598103934665603
    for k in keys:
        for b in str(k).encode():
            h = ((h ^ b) * 1099511628211) % (1 << 63)
    return np.random.default_rng(h)


def line_priors(ref):
    """Noisy line prior shared by LW and SEG (simulates LRC line times after global-offset correction):
    GT line start/end + N(0, 0.25 s), each clipped to +-0.6 s."""
    prior = []
    for li, ln in enumerate(ref["lines"]):
        e1, e2 = np.clip(_rng(ref["id"], "LW", li).normal(0, LW_SIGMA, 2), -LW_CLIP, LW_CLIP)
        prior.append((ln["s"] + e1, max(ln["s"] + e1 + 0.2, ln["e"] + e2)))
    return prior


def make_tasks(ref, proto):
    """Return list of tasks: dict(task, t0, t1, units=[global unit idx]). Times in seconds (absolute)."""
    U, L, dur = ref["units"], ref["lines"], ref["dur"]
    ok = [i for i, u in enumerate(U) if u["ok"]]
    if proto == "FS":
        return [dict(task="FS", t0=0.0, t1=dur, units=ok, line=None)]
    tasks = []
    prior = line_priors(ref)
    if proto == "LW":
        for li, ln in enumerate(L):
            us = [i for i in range(ln["u0"], ln["u1"]) if U[i]["ok"]]
            if not us:
                continue
            t0 = max(0.0, prior[li][0] - LW_PAD)
            t1 = min(dur, prior[li][1] + LW_PAD)
            tasks.append(dict(task=f"LW{li}", t0=round(t0, 3), t1=round(t1, 3), units=us, line=li))
        return tasks
    if proto == "SEG":
        # consecutive lines grouped into <= SEG_MAX s segments, broken at prior gaps > SEG_GAP s
        groups, cur = [], []
        for li in range(len(L)):
            if cur and (prior[li][1] - prior[cur[0]][0] > SEG_MAX or prior[li][0] - prior[cur[-1]][1] > SEG_GAP):
                groups.append(cur); cur = []
            cur.append(li)
        if cur:
            groups.append(cur)
        for g in groups:
            us = [i for li in g for i in range(L[li]["u0"], L[li]["u1"]) if U[i]["ok"]]
            if not us:
                continue
            t0 = max(0.0, prior[g[0]][0] - LW_PAD)
            t1 = min(dur, prior[g[-1]][1] + LW_PAD)
            tasks.append(dict(task=f"SEG{g[0]}-{g[-1]}", t0=round(t0, 3), t1=round(t1, 3), units=us, line=g[0]))
        return tasks
    if proto == "RT":
        r = _rng(ref["id"], "RT")
        delta = float(r.uniform(-2.0, 2.0))   # simulated global text-vs-audio offset (text late if > 0)
        for li in range(min(RT_K, len(L))):
            p = L[li]["s"] + delta
            t0 = max(0.0, p - RT_PRE)
            t1 = min(dur, t0 + RT_LEN)
            inc = [li] + [j for j in range(li + 1, len(L)) if L[j]["e"] + delta <= t1]
            us = [i for j in inc for i in range(L[j]["u0"], L[j]["u1"]) if U[i]["ok"]]
            tasks.append(dict(task=f"RT{li}", t0=round(t0, 3), t1=round(t1, 3), units=us, line=li,
                              delta=round(delta, 3), prior=round(p, 3)))
        return tasks
    raise ValueError(proto)


def write_wav16(path, x):
    sf.write(path, np.asarray(x, dtype=np.float32), SR, subtype="FLOAT")
