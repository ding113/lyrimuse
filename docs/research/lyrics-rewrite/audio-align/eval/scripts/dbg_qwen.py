import os, sys, time
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import numpy as np
from common import SR, load16, load_ref, make_tasks
import aligners
sid, dev = sys.argv[1], sys.argv[2]
A = aligners.Qwen3PT(device=dev, dtype="fp32" if dev == "cpu" else "bf16")
ref = load_ref("en", sid); U = ref["units"]; audio = load16("en", sid, sys.argv[3] if len(sys.argv) > 3 else "mix")
for tk in make_tasks(ref, "LW")[3:9]:
    x = audio[int(tk["t0"] * SR):int(tk["t1"] * SR)]
    pr = A.align(x, [U[i]["t"] for i in tk["units"]], "en")
    gt = [round(U[i]["s"] - tk["t0"], 2) for i in tk["units"]]
    print("win", round(tk["t1"] - tk["t0"], 2), "gt", gt[:8], "\n      pred", [round(p[0], 2) for p in pr][:8])
