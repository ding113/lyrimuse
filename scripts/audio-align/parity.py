"""Model-level parity: Core ML vs the original Python model (PyTorch fp32 CPU / ONNX Runtime fp32 CPU) on real audio.

usage: parity.py <model-id> --data <bench>/work/data [--units cpu,gpu,ane] [--variants fp16,int8] [--songs N]
CTC models: windows of 2, 10, 15.3, 27 and 34 s (several enumerated shapes) cut from the benchmark's separated vocals
(mdx16.wav); separator: two 5.92 s chunks per song of the benchmark's 44.1 kHz mixtures. Only audio is read.
Writes $AA_WORK/reports/parity/<id>.json.
"""
import argparse
import os
import sys

import numpy as np
import soundfile as sf
import torch

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import aa_frontends as fe  # noqa: E402
from aa_common import REPORTS, out_dir, write_json  # noqa: E402

UNITS = {"cpu": "CPU_ONLY", "gpu": "CPU_AND_GPU", "ane": "CPU_AND_NE"}
WIN_S = [2.0, 10.0, 15.3, 27.0, 34.0]


def songs(data, lang, k):
    d = os.path.join(data, lang)
    s = sorted(x for x in os.listdir(d) if os.path.exists(os.path.join(d, x, "ref.json")))
    return [os.path.join(d, x) for x in s[::max(1, len(s) // k)][:k]]


def agg(rows):
    out = {}
    for key in rows[0]:
        v = np.array([r[key] for r in rows], dtype=float)
        out[key] = dict(mean=float(v.mean()), max=float(v.max()), min=float(v.min())) if key != "frames" else int(v.sum())
    return out


def ctc_parity(mid, a):
    import coremltools as ct
    import aa_models as am
    dol = mid == "dolphin-base-ctc"
    lang = "zh" if dol else "en"
    if dol:
        _, asr, _ = am.load_dolphin()
        mel = fe.dolphin_melmat()
    else:
        w = am.load_w2v_large() if mid.startswith("wav2vec2-large") else am.load_w2v_base()[0]
    stride = 640 if dol else 320
    models = {}
    for v in a.variants.split(","):
        p = os.path.join(out_dir(mid), f"{mid}.mlpackage" if v == "fp16" else f"{mid}-int8.mlpackage")
        for u in a.units.split(","):
            models[(v, u)] = ct.models.MLModel(p, compute_units=getattr(ct.ComputeUnit, UNITS[u]))
    res = {k: {} for k in models}
    for sd in songs(a.data, lang, a.songs):
        x16, sr = sf.read(os.path.join(sd, "mdx16.wav"), dtype="float32")
        dur = len(x16) / sr
        for i, ws in enumerate(WIN_S):
            if dur < ws + 1:
                continue
            t0 = (dur - ws) * (0.15 + 0.7 * ((i * 0.37) % 1.0))
            x = x16[int(t0 * sr): int(t0 * sr) + int(ws * sr)]
            n = len(x)
            xin = fe.w2v_normalize(x) if mid.startswith("wav2vec2-large") else x
            xp = fe.pad_to_bucket(xin)
            if dol:
                feed = {"fbank": fe.dolphin_fbank(xp, mel)[None]}
                ref = am.dolphin_reference_logprobs(asr, feed["fbank"])
            else:
                feed = {"audio": xp[None]}
                with torch.inference_mode():
                    ref = w(torch.from_numpy(feed["audio"])).numpy()[0]
            nv = fe.valid_frames(n, ref.shape[0], stride)
            ref = ref[:nv]
            for k, m in models.items():
                o = np.asarray(m.predict(feed)["log_probs"], dtype=np.float32)[0][:nv]
                d = np.abs(o.astype(np.float64) - ref)
                rel = ref > -10.0
                r = dict(max_abs=float(d.max()), mean_abs=float(d.mean()), mean_abs_relevant=float(d[rel].mean()),
                         max_abs_relevant=float(d[rel].max()), argmax_agree=float(np.mean(o.argmax(1) == ref.argmax(1))),
                         blank_mean_abs=float(d[:, 0].mean()), frames=nv)
                res[k].setdefault(f"{int(fe.bucket_len(n) / 16000)}s", []).append(r)
        print(f"[{mid}] {os.path.basename(sd)[:24]} done", flush=True)
    out = {}
    for (v, u), per in res.items():
        allrows = [r for rows in per.values() for r in rows]
        out[f"{v}/{UNITS[u]}"] = dict(all=agg(allrows), by_bucket={b: agg(rows) for b, rows in sorted(per.items())})
    return out


def mdx_parity(a):
    import coremltools as ct
    import aa_models as am
    sess = am.ort_mdx_session()
    models = {}
    for v in a.variants.split(","):
        p = os.path.join(out_dir("mdx-voc-ft"), "mdx-voc-ft.mlpackage" if v == "fp16" else "mdx-voc-ft-int8.mlpackage")
        for u in a.units.split(","):
            models[(v, u)] = ct.models.MLModel(p, compute_units=getattr(ct.ComputeUnit, UNITS[u]))
    res = {k: [] for k in models}
    for lang in ("en", "zh"):
        for sd in songs(a.data, lang, max(1, a.songs // 2)):
            mix, sr = sf.read(os.path.join(sd, "mix44.wav"), dtype="float32", always_2d=True)
            mix = mix.T
            for frac in (0.3, 0.6):
                s0 = int((mix.shape[1] - fe.MDX_CHUNK) * frac)
                spec = fe.mdx_stft(mix[:, s0:s0 + fe.MDX_CHUNK])
                ref = sess.run(None, {"input": spec})[0]
                yr = fe.mdx_istft(ref)
                for k, m in models.items():
                    o = np.asarray(m.predict({"mix_spec": spec})["vocals_spec"], dtype=np.float32)
                    d = np.abs(o.astype(np.float64) - ref)
                    y = fe.mdx_istft(o)
                    snr = 10 * np.log10(np.sum(yr ** 2) / max(1e-20, np.sum((y - yr) ** 2)))
                    res[k].append(dict(max_abs=float(d.max()), mean_abs=float(d.mean()), ref_absmax=float(np.abs(ref).max()),
                                       chunk_snr_db=float(snr), nonfinite=int((~np.isfinite(o)).sum())))
            print(f"[mdx] {lang}/{os.path.basename(sd)[:24]} done", flush=True)
    return {f"{v}/{UNITS[u]}": agg(rows) for (v, u), rows in res.items()}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("model")
    ap.add_argument("--data", required=True)
    ap.add_argument("--units", default="cpu,gpu,ane")
    ap.add_argument("--variants", default="fp16,int8")
    ap.add_argument("--songs", type=int, default=6)
    a = ap.parse_args()
    out = mdx_parity(a) if a.model == "mdx-voc-ft" else ctc_parity(a.model, a)
    path = os.path.join(REPORTS, "parity", f"{a.model}.json")
    merged = {}
    if os.path.exists(path):           # merge: a later run for other compute units adds to earlier results
        import json
        merged = json.load(open(path)).get("results", {})
    merged.update(out)
    write_json(path, dict(model=a.model, windows_s=WIN_S, results=merged))
    for k, r in out.items():
        al = r.get("all", r)
        print(k, {kk: (round(vv["mean"], 4), round(vv["max"], 4)) if isinstance(vv, dict) else vv for kk, vv in al.items()})


if __name__ == "__main__":
    main()
