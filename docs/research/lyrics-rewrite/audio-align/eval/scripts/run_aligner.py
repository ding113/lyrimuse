"""Run one aligner over a language, several input conditions and protocols.
usage: run_aligner.py <model> <lang> <conds,comma> <protos,comma> [sid filter,comma]
Writes results/raw/<lang>/<model>/<cond>_<proto>.jsonl (predicted unit spans, absolute seconds) and
results/raw/<lang>/<model>/meta.json (load time, per-process peak memory). Never logs unit texts."""
import json
import os
import resource
import sys
import time
import traceback

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from common import RAW, SR, items, load16, load_ref, make_tasks
import aligners

model, lang = sys.argv[1], sys.argv[2]
alang = "zh" if lang.startswith("zh") else "en"   # data set id -> aligner language
conds, protos = sys.argv[3].split(","), sys.argv[4].split(",")
only = set(sys.argv[5].split(",")) if len(sys.argv) > 5 and sys.argv[5] else None
outd = f"{RAW}/{lang}/{model}"
os.makedirs(outd, exist_ok=True)

t = time.time()
A = aligners.build(model)
load_s = time.time() - t
print(f"[{model}] loaded in {load_s:.1f}s", flush=True)

mps_peak = 0


def mps_mem():
    global mps_peak
    try:
        import torch
        if torch.backends.mps.is_available():
            mps_peak = max(mps_peak, torch.mps.driver_allocated_memory())
    except Exception:
        pass
    try:
        import mlx.core as mx
        mps_peak = max(mps_peak, mx.get_peak_memory())
    except Exception:
        pass


def free_cache():
    """Release cached accelerator buffers after each task: variable window lengths otherwise make the MPS/MLX
    caching allocators grow without bound (seen: 42 GB footprint), which is not the model's working set."""
    try:
        import torch
        if torch.backends.mps.is_available():
            torch.mps.empty_cache()
    except Exception:
        pass
    try:
        import mlx.core as mx
        mx.clear_cache()
    except Exception:
        pass


warm = False
for cond in conds:
    for proto in protos:
        path = f"{outd}/{cond}_{proto}.jsonl"
        done = set()
        if os.path.exists(path):
            for l in open(path):
                r = json.loads(l); done.add((r["sid"], r["task"]))
        f = open(path, "a")
        tot_audio = tot_sec = 0.0
        nfail = ntask = 0
        for sid in items(lang):
            if only and sid not in only:
                continue
            ref = load_ref(lang, sid)
            try:
                audio = load16(lang, sid, cond)
            except FileNotFoundError:
                print(f"  missing {cond} for {sid}", flush=True); continue
            U = ref["units"]
            for tk in make_tasks(ref, proto):
                if (sid, tk["task"]) in done:
                    continue
                x = audio[int(tk["t0"] * SR):int(tk["t1"] * SR)]
                texts = [U[i]["t"] for i in tk["units"]]
                if not warm:  # one untimed warm-up call so first-call compilation is not counted
                    try:
                        A.align(x[: SR * 8], texts[:3], alang)
                    except Exception:
                        pass
                    warm = True
                err, pred = None, None
                t = time.time()
                try:
                    pr = A.align(x, texts, alang)
                    pred = [None if p is None else [round(p[0] + tk["t0"], 3), round(p[1] + tk["t0"], 3)] for p in pr]
                except Exception as e:
                    err = f"{type(e).__name__}: {str(e)[:160]}"
                    traceback.print_exc(limit=1, file=sys.stdout)
                sec = time.time() - t
                mps_mem()
                free_cache()
                ntask += 1; nfail += err is not None
                tot_audio += len(x) / SR; tot_sec += sec
                row = dict(sid=sid, task=tk["task"], t0=tk["t0"], t1=tk["t1"], line=tk["line"],
                           units=tk["units"], pred=pred, secs=round(sec, 4), err=err)
                for k in ("delta", "prior"):
                    if k in tk:
                        row[k] = tk[k]
                f.write(json.dumps(row) + "\n"); f.flush()
        f.close()
        if ntask:
            print(f"[{model}] {lang} {cond} {proto}: tasks={ntask} fail={nfail} audio={tot_audio:.0f}s "
                  f"compute={tot_sec:.1f}s rtf={tot_sec / max(tot_audio, 1e-9):.4f}", flush=True)

ru = resource.getrusage(resource.RUSAGE_SELF).ru_maxrss
meta_p = f"{outd}/meta.json"
meta = json.load(open(meta_p)) if os.path.exists(meta_p) else {}
meta.update(dict(model=model, lang=lang, load_s=round(load_s, 2), maxrss_mb=round(ru / 2**20, 1),
                 accel_peak_mb=round(mps_peak / 2**20, 1)))
json.dump(meta, open(meta_p, "w"), indent=1)
print(f"[{model}] maxrss={ru / 2**20:.0f}MB accel_peak={mps_peak / 2**20:.0f}MB", flush=True)
