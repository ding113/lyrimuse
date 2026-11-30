"""Failure analysis helpers.  usage: analyze.py <lang>  -> results/failure_<lang>.csv and a printed digest.
- pinned: share of windows whose first predicted onset sits within 0.1 s of the window start
  (the 'first word glued to 0 s' failure mode), for SEG/LW/RT
- first-vs-rest: onset MAE of the first unit in a window vs. the other units
- worst songs per model/cond (FS and SEG)"""
import glob
import json
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import numpy as np
import pandas as pd

from common import AE, RAW, items, load_ref

lang = sys.argv[1]
refs = {s: load_ref(lang, s) for s in items(lang)}
rows = []
for path in sorted(glob.glob(f"{RAW}/{lang}/*/*.jsonl")):
    model = path.split("/")[-2]
    cond, proto = os.path.basename(path)[:-6].rsplit("_", 1)
    if proto == "FS":
        continue
    pinned = n = 0
    first_err, rest_err, gt_lead = [], [], []
    for l in open(path):
        r = json.loads(l)
        if r["err"] or not r["pred"] or r["pred"][0] is None:
            continue
        U = refs[r["sid"]]["units"]
        n += 1
        p0 = r["pred"][0][0]
        pinned += (p0 - r["t0"]) < 0.1
        gt_lead.append(U[r["units"][0]]["s"] - r["t0"])
        first_err.append(abs(p0 - U[r["units"][0]]["s"]))
        rest_err += [abs(q[0] - U[i]["s"]) for i, q in zip(r["units"][1:], r["pred"][1:]) if q]
    if n:
        rows.append(dict(model=model, cond=cond, proto=proto, windows=n, pinned=pinned / n,
                         gt_lead_med=float(np.median(gt_lead)), first_mae=float(np.mean(first_err)),
                         rest_mae=float(np.mean(rest_err)) if rest_err else None))
D = pd.DataFrame(rows)
D.to_csv(f"{AE}/results/failure_{lang}.csv", index=False, float_format="%.4f")
print(D.round(3).to_string())
P = f"{AE}/results/per_item_{lang}.csv"
if os.path.exists(P):
    I = pd.read_csv(P)
    for proto in ["FS", "SEG"]:
        g = I[(I.proto == proto)]
        w = g.groupby(["model", "cond"]).apply(lambda x: ", ".join(
            f"{s[:14]}:{m:.2f}" for s, m in x.sort_values("mae", ascending=False)[["sid", "mae"]].head(3).values),
            include_groups=False)
        print(f"\nworst songs by MAE ({proto}):")
        print(w.to_string())
