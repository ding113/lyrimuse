"""Quick per-file sanity metrics (word/char onset errors) for one raw jsonl."""
import json, os, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import numpy as np
from common import load_ref
lang = sys.argv[1]
for p in sys.argv[2:]:
    E, fails, n = [], 0, 0
    for l in open(p):
        r = json.loads(l); n += 1
        if r["err"]: fails += 1; continue
        U = load_ref(lang, r["sid"])["units"]
        E += [q[0] - U[i]["s"] for i, q in zip(r["units"], r["pred"]) if q]
    E = np.abs(np.array(E))
    print(f"{p.split('/raw/')[-1]:45s} tasks={n} fail={fails} units={len(E)} mean={E.mean():.3f} med={np.median(E):.3f} "
          f"<0.3={np.mean(E<0.3):.3f} <0.1={np.mean(E<0.1):.3f}")
