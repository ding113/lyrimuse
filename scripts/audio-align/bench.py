"""Core ML speed, load time and peak memory per compute unit (Python coremltools predictions).

usage: bench.py <model-id> [--variant fp16|int8] [--units cpu,gpu,ane] [--reps 10]
The .mlpackage is compiled once (timed); then, per compute unit, two fresh child processes are run under
/usr/bin/time -l: the first measures the cold load (first load of this compiled model on this machine,
including any Neural Engine compilation), the second the warm load. Times exclude the numpy front-ends
except where noted. Writes $AA_WORK/reports/bench/<id>-<variant>.json.
"""
import argparse
import json
import os
import re
import subprocess
import sys
import time

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import aa_frontends as fe  # noqa: E402
from aa_common import REPORTS, out_dir, write_json  # noqa: E402

UNITS = {"cpu": "CPU_ONLY", "gpu": "CPU_AND_GPU", "ane": "CPU_AND_NE", "all": "ALL"}
SONG_S = 240


def ctc_inputs(mid, seconds):
    rng = np.random.default_rng(0)
    x = (0.1 * rng.standard_normal(int(seconds * 16000))).astype(np.float32)
    x = fe.pad_to_bucket(x)
    if mid == "dolphin-base-ctc":
        return {"fbank": fe.dolphin_fbank(x)[None]}
    return {"audio": (fe.w2v_normalize(x) if mid.startswith("wav2vec2-large") else x)[None]}


def fs_windows(dur, win=30.0, ctx=2.0):
    out, a = [], 0.0
    while a < dur:
        b = min(dur, a + win)
        out.append(min(dur, b + ctx) - max(0.0, a - ctx))
        a = b
    return out


def timeit(fn, reps):
    ts = []
    for _ in range(reps):
        t = time.perf_counter()
        fn()
        ts.append(time.perf_counter() - t)
    return dict(median_s=float(np.median(ts)), p90_s=float(np.quantile(ts, 0.9)), min_s=float(np.min(ts)), n=reps)


def child(a):
    import coremltools as ct
    cu = getattr(ct.ComputeUnit, UNITS[a.child])
    t = time.perf_counter()
    m = ct.models.CompiledMLModel(a.compiled, compute_units=cu)
    load1 = time.perf_counter() - t
    res = dict(unit=a.child, load_s=load1)
    mid = a.model
    if mid == "mdx-voc-ft":
        x = fe.synth_voice(fe.MDX_CHUNK, 44100, seed=3, stereo=True)
        feed = {"mix_spec": fe.mdx_stft(x)}
        t = time.perf_counter()
        m.predict(feed)
        res["first_predict_s"] = time.perf_counter() - t
        res["chunk_5.92s"] = timeit(lambda: m.predict(feed), a.reps)
        n_chunks = len(fe.mdx_chunk_starts(SONG_S * 44100))
        # whole song: all chunks through the model (model only) + numpy STFT/iSTFT timed separately
        t = time.perf_counter()
        for _ in range(n_chunks):
            m.predict(feed)
        res["song_4min_model_s"] = time.perf_counter() - t
        t = time.perf_counter()
        fe.mdx_istft(fe.mdx_stft(x))
        res["numpy_stft_istft_per_chunk_s"] = time.perf_counter() - t
        res["song_chunks"] = n_chunks
        # a standalone 10 s window through demix (3 chunks), including the numpy STFT/iSTFT
        x10 = fe.synth_voice(10 * 44100, 44100, seed=4, stereo=True)
        n10 = len(fe.mdx_chunk_starts(x10.shape[1]))
        t = time.perf_counter()
        fe.mdx_demix(x10, lambda s: m.predict({"mix_spec": s})["vocals_spec"])
        res["window_10s_demix_total_s"] = time.perf_counter() - t
        res["window_10s_chunks"] = n10
    else:
        feeds = {s: ctc_inputs(mid, s) for s in (2, 10, 20, 34)}
        for s in (10, 2, 20, 34):
            t = time.perf_counter()
            m.predict(feeds[s])
            res[f"first_predict_{s}s_s"] = time.perf_counter() - t
            res[f"window_{s}s"] = timeit(lambda: m.predict(feeds[s]), a.reps if s <= 20 else max(3, a.reps // 2))
        wins = fs_windows(SONG_S)
        fws = {}
        for w in wins:
            k = int(fe.bucket_len(int(w * 16000)) / 16000)
            fws.setdefault(k, ctc_inputs(mid, k))
        t = time.perf_counter()
        for w in wins:
            m.predict(fws[int(fe.bucket_len(int(w * 16000)) / 16000)])
        res["song_4min_34s_passes_s"] = time.perf_counter() - t
        res["song_4min_34s_passes_n"] = len(wins)
        t = time.perf_counter()
        for _ in range(SONG_S // 10):
            m.predict(feeds[10])
        res["song_4min_10s_windows_s"] = time.perf_counter() - t
    del m
    t = time.perf_counter()
    m2 = ct.models.CompiledMLModel(a.compiled, compute_units=cu)
    res["reload_same_process_s"] = time.perf_counter() - t
    del m2
    print("RESULT " + json.dumps(res), flush=True)


def run_child(a, unit, compiled):
    cmd = ["/usr/bin/time", "-l", sys.executable, "-I", os.path.abspath(__file__), a.model, "--variant", a.variant,
           "--child", unit, "--compiled", compiled, "--reps", str(a.reps)]
    p = subprocess.run(cmd, capture_output=True, text=True, env=dict(os.environ))
    res = None
    for line in p.stdout.splitlines():
        if line.startswith("RESULT "):
            res = json.loads(line[7:])
    if res is None:
        return dict(unit=unit, error=(p.stderr or p.stdout)[-800:])
    m = re.search(r"(\d+)\s+peak memory footprint", p.stderr)
    r = re.search(r"(\d+)\s+maximum resident set size", p.stderr)
    res["peak_footprint_mb"] = round(int(m.group(1)) / 2**20, 1) if m else None
    res["max_rss_mb"] = round(int(r.group(1)) / 2**20, 1) if r else None
    return res


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("model")
    ap.add_argument("--variant", default="fp16")
    ap.add_argument("--units", default="cpu,gpu,ane")
    ap.add_argument("--reps", type=int, default=10)
    ap.add_argument("--child", default=None)
    ap.add_argument("--compiled", default=None)
    a = ap.parse_args()
    if a.child:
        return child(a)
    import coremltools as ct
    od = out_dir(a.model)
    pkg = os.path.join(od, f"{a.model}.mlpackage" if a.variant == "fp16" else f"{a.model}-int8.mlpackage")
    cdir = os.path.join(od, "compiled", a.variant)
    os.makedirs(cdir, exist_ok=True)
    t = time.perf_counter()
    compiled = ct.models.utils.compile_model(pkg, destination_path=os.path.join(cdir, os.path.basename(pkg).replace(".mlpackage", ".mlmodelc")))
    compile_s = time.perf_counter() - t
    out = dict(model=a.model, variant=a.variant, compile_s=compile_s, compiled=str(compiled), units={})
    for u in a.units.split(","):
        cold = run_child(a, u, str(compiled))
        warm = run_child(a, u, str(compiled))
        out["units"][UNITS[u]] = dict(cold=cold, warm=warm)
        print(f"[{a.model}/{a.variant}] {UNITS[u]}: cold load {cold.get('load_s', float('nan')):.2f}s "
              f"warm load {warm.get('load_s', float('nan')):.2f}s peak {warm.get('peak_footprint_mb')} MB "
              + (f"10s {warm['window_10s']['median_s'] * 1000:.1f} ms song {warm['song_4min_34s_passes_s']:.2f}s"
                 if "window_10s" in warm else
                 f"chunk {warm.get('chunk_5.92s', {}).get('median_s', float('nan')) * 1000:.1f} ms song {warm.get('song_4min_model_s', float('nan')):.2f}s"),
              flush=True)
    write_json(os.path.join(REPORTS, "bench", f"{a.model}-{a.variant}.json"), out)


if __name__ == "__main__":
    main()
