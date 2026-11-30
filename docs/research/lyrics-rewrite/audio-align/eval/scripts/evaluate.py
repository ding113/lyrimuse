"""Score raw aligner outputs.  usage: evaluate.py <lang>
Writes (no lyric text anywhere):
  results/per_item_<lang>.csv   one row per model x cond x proto x song (FS/SEG/LW)
  results/per_unit_<lang>.csv.gz one row per model x cond x proto x unit: GT onset, predicted onset, error
  results/rt_<lang>.csv         real-time window experiment, one row per window
  results/summary_<lang>.csv    pooled metrics per model x cond x proto (+ text-prior baseline rows)
Pooled metrics use every evaluable unit; units of failed tasks count as misses for PCO and coverage."""
import glob
import gzip
import json
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import numpy as np
import pandas as pd

from common import AE, RAW, items, line_priors, load_ref

lang = sys.argv[1]
refs = {sid: load_ref(lang, sid) for sid in items(lang)}
RES = f"{AE}/results"


def stats(err, n_total):
    a = np.abs(np.asarray(err, dtype=float))
    if n_total == 0:
        return {}
    d = dict(n=n_total, coverage=len(a) / n_total,
             pco03=float(np.sum(a < 0.3) / n_total), pco01=float(np.sum(a < 0.1) / n_total),
             pco05=float(np.sum(a < 0.5) / n_total), gross1=float(np.sum(a > 1.0) / n_total))
    if len(a):
        d.update(mae=float(a.mean()), medae=float(np.median(a)), p90=float(np.quantile(a, 0.9)),
                 bias=float(np.median(np.asarray(err, dtype=float))))
    return d


def baseline_prior_rows():
    """Text-prior baseline for SEG/LW: words spread evenly (by character count) across the noisy prior line span."""
    rows = []
    for sid, ref in refs.items():
        U, P = ref["units"], line_priors(ref)
        for li, ln in enumerate(ref["lines"]):
            us = [i for i in range(ln["u0"], ln["u1"]) if U[i]["ok"]]
            w = np.array([max(1, len(U[i]["t"])) for i in us], dtype=float)
            if not len(us):
                continue
            starts = P[li][0] + (P[li][1] - P[li][0]) * np.concatenate([[0], np.cumsum(w)[:-1]]) / w.sum()
            for k, i in enumerate(us):
                rows.append((sid, i, U[i]["s"], float(starts[k]), li, k == 0))
    return rows


per_item, per_unit, rt_rows, summary = [], [], [], []
for path in sorted(glob.glob(f"{RAW}/{lang}/*/*.jsonl")):
    model = path.split("/")[-2]
    cond, proto = os.path.basename(path)[:-6].rsplit("_", 1)
    R = [json.loads(l) for l in open(path)]
    meta_p = os.path.join(os.path.dirname(path), "meta.json")
    meta = json.load(open(meta_p)) if os.path.exists(meta_p) else {}
    secs = sum(r["secs"] for r in R)
    audio = sum(r["t1"] - r["t0"] for r in R)
    nfail = sum(1 for r in R if r["err"])
    if proto == "RT":
        for r in R:
            U = refs[r["sid"]]["units"]
            ln = refs[r["sid"]]["lines"][r["line"]]
            first = [k for k, i in enumerate(r["units"]) if ln["u0"] <= i < ln["u1"]]
            est = None
            if not r["err"] and first and r["pred"][first[0]] is not None:
                est = r["pred"][first[0]][0]
            gt = U[r["units"][first[0]]]["s"] if first else ln["s"]
            rt_rows.append(dict(model=model, cond=cond, sid=r["sid"], line=r["line"], delta=r["delta"],
                                prior=r["prior"], gt=gt, est=est,
                                err=None if est is None else est - gt, secs=r["secs"], fail=bool(r["err"]),
                                win=r["t1"] - r["t0"]))
        continue
    by_song = {}
    for r in R:
        by_song.setdefault(r["sid"], []).append(r)
    all_err, all_n, line_err, line_n = [], 0, [], 0
    for sid, rs in by_song.items():
        ref = refs[sid]
        U = ref["units"]
        first_of_line = {ln["u0"] for ln in ref["lines"]}
        err, n, lerr, ln_n = [], 0, [], 0
        for r in rs:
            for k, i in enumerate(r["units"]):
                n += 1
                is_first = i in first_of_line
                ln_n += is_first
                p = None if r["err"] or r["pred"] is None else r["pred"][k]
                if p is None:
                    per_unit.append((model, cond, proto, sid, i, U[i]["s"], None, None, int(is_first)))
                    continue
                e = p[0] - U[i]["s"]
                err.append(e)
                if is_first:
                    lerr.append(e)
                per_unit.append((model, cond, proto, sid, i, U[i]["s"], p[0], round(e, 4), int(is_first)))
        s = stats(err, n)
        ls = stats(lerr, ln_n)
        per_item.append(dict(model=model, cond=cond, proto=proto, sid=sid, tasks=len(rs),
                             fail_tasks=sum(1 for r in rs if r["err"]),
                             audio_s=round(sum(r["t1"] - r["t0"] for r in rs), 2),
                             compute_s=round(sum(r["secs"] for r in rs), 3),
                             **{k: round(v, 4) for k, v in s.items()},
                             **{"line_" + k: round(v, 4) for k, v in ls.items() if k in ("mae", "medae", "pco03", "pco05")}))
        all_err += err; all_n += n; line_err += lerr; line_n += ln_n
    s = stats(all_err, all_n)
    ls = stats(line_err, line_n)
    songs = [x for x in per_item if x["model"] == model and x["cond"] == cond and x["proto"] == proto]
    cat = np.mean([1.0 if (x.get("mae") is None or x["mae"] > 1.0) else 0.0 for x in songs]) if songs else None
    summary.append(dict(model=model, cond=cond, proto=proto, songs=len(by_song), tasks=len(R), task_fail=nfail,
                        task_fail_rate=nfail / max(1, len(R)), song_catastrophic=cat,
                        rtf=secs / max(audio, 1e-9), secs_per_task=secs / max(1, len(R)),
                        load_s=meta.get("load_s"), maxrss_mb=meta.get("maxrss_mb"),
                        accel_peak_mb=meta.get("accel_peak_mb"), **s,
                        **{"line_" + k: v for k, v in ls.items() if k in ("mae", "medae", "pco03", "pco05", "n")}))

# text-prior baseline (no audio model): what Lyrimuse shows if it only trusts the (noisy) LRC line times
B = baseline_prior_rows()
for proto in ("SEG", "LW"):
    err = [p - g for (_, _, g, p, _, _) in B]
    lerr = [p - g for (_, _, g, p, _, f) in B if f]
    s, ls = stats(err, len(err)), stats(lerr, len(lerr))
    summary.append(dict(model="text_prior", cond="-", proto=proto, songs=len(refs), tasks=0, task_fail=0,
                        task_fail_rate=0.0, **s, **{"line_" + k: v for k, v in ls.items()
                                                     if k in ("mae", "medae", "pco03", "pco05", "n")}))

pd.DataFrame(per_item).to_csv(f"{RES}/per_item_{lang}.csv", index=False, float_format="%.4f")
pd.DataFrame(summary).to_csv(f"{RES}/summary_{lang}.csv", index=False, float_format="%.4f")
with gzip.open(f"{RES}/per_unit_{lang}.csv.gz", "wt") as f:
    f.write("model,cond,proto,sid,unit,gt_onset,pred_onset,err,line_first\n")
    for row in per_unit:
        f.write(",".join("" if v is None else str(v) for v in row) + "\n")
if rt_rows:
    df = pd.DataFrame(rt_rows)
    df.to_csv(f"{RES}/rt_{lang}.csv", index=False, float_format="%.4f")
print(f"{lang}: {len(summary)} summary rows, {len(per_item)} item rows, {len(per_unit)} unit rows, {len(rt_rows)} rt rows")
