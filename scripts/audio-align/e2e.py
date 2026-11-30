"""End-to-end parity: separation + CTC alignment through the converted models, scored with the benchmark protocol.

usage:
  e2e.py run   --data <bench>/work/data --lang en|zh --variant NAME [--sep coreml|coreml-int8|ort|bench]
               [--ctc coreml|coreml-int8|torch] [--gain bench|natural] [--resample ffmpeg|poly] [--units gpu|ane|cpu]
               [--sep-units gpu|ane|cpu] [--sep-from VARIANT]
               [--protos SEG,FS,RT] [--songs all|every3|<sid,...>] [--models w2v_en_large,w2v_en_base]
  e2e.py score --bench-raw <bench>/results/raw --lang en|zh [--variants a,b,...] [--songs ...]

`run` writes $AA_WORK/reports/e2e/<lang>/<variant>/<model>/mdx_<proto>.jsonl in the benchmark's raw format
(predicted unit spans in absolute seconds; never any lyric text) plus separator parity (SNR vs the benchmark's
own separated file). `score` pools per-unit onset errors exactly like eval/scripts/evaluate.py.
The task protocol (make_tasks, line_priors, noisy priors, RT offsets) is imported unchanged from
docs/research/lyrics-rewrite/audio-align/eval/scripts/common.py.
"""
import argparse
import importlib.util
import json
import os
import subprocess
import sys
import tempfile
import time

import numpy as np
import soundfile as sf

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import aa_frontends as fe  # noqa: E402
from aa_common import REPORTS, out_dir, write_json  # noqa: E402

REPO = os.path.abspath(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", ".."))
EVAL_SCRIPTS = os.path.join(REPO, "docs", "research", "lyrics-rewrite", "audio-align", "eval", "scripts")
CTC_IDS = {"w2v_en_large": "wav2vec2-large-960h-lv60-self", "w2v_en_base": "wav2vec2-base-960h", "dolphin_base": "dolphin-base-ctc"}
UNITS = {"cpu": "CPU_ONLY", "gpu": "CPU_AND_GPU", "ane": "CPU_AND_NE", "all": "ALL"}


def bench_common(data_dir):
    os.environ.setdefault("AE", os.path.dirname(os.path.dirname(os.path.abspath(data_dir))))
    spec = importlib.util.spec_from_file_location("bench_common", os.path.join(EVAL_SCRIPTS, "common.py"))
    m = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(m)
    m.DATA = os.path.abspath(data_dir)
    return m


def pick_songs(all_ids, how):
    if how == "all":
        return all_ids
    if how == "every3":
        return all_ids[::3]
    return [s for s in how.split(",") if s]


# ----------------------------------------------------------------------------------------------- separation
def make_sep_fn(kind, units):
    if kind == "ort":
        import aa_models as am
        sess = am.ort_mdx_session()
        return lambda s: sess.run(None, {"input": s})[0]
    import coremltools as ct
    mid = "mdx-voc-ft"
    p = os.path.join(out_dir(mid), f"{mid}-int8.mlpackage" if kind == "coreml-int8" else f"{mid}.mlpackage")
    m = ct.models.MLModel(p, compute_units=getattr(ct.ComputeUnit, UNITS[units]))
    return lambda s: np.asarray(m.predict({"mix_spec": s})["vocals_spec"], dtype=np.float32)


def ffmpeg_to16(x44, sr=44100):
    """Write stereo 44.1 kHz audio (int16 samples verbatim, or float) and decode with ffmpeg to 16 kHz mono
    float32 (the benchmark's post-chain: ffmpeg -ac 1 -ar 16000)."""
    with tempfile.TemporaryDirectory() as td:
        p = os.path.join(td, "v.wav")
        sf.write(p, np.ascontiguousarray(x44.T), sr, subtype="PCM_16" if x44.dtype == np.int16 else "FLOAT")
        out = subprocess.run(["ffmpeg", "-v", "quiet", "-i", p, "-ac", "1", "-ar", "16000", "-f", "f32le", "-"],
                             capture_output=True, check=True).stdout
    return np.frombuffer(out, dtype=np.float32).copy()


def poly_to16(x44):
    from scipy.signal import resample_poly
    mono = 0.5 * (np.asarray(x44[0], np.float64) + np.asarray(x44[1], np.float64))
    return resample_poly(mono, 160, 441).astype(np.float32)


def separate_song(d, a, sep_fn):
    mix, sr = sf.read(os.path.join(d, "mix44.wav"), dtype="float32", always_2d=True)
    assert sr == 44100
    mix = mix.T.copy()
    t = time.time()
    if a.gain == "bench":
        v = fe.separate_like_audio_separator(mix, sep_fn)       # int16-quantised, as written by audio-separator
    else:
        v = fe.mdx_demix(mix, sep_fn)                           # natural gain, no normalisation, no compensate
    sec = time.time() - t
    if a.resample == "ffmpeg":
        v16 = ffmpeg_to16(v)
    else:
        v16 = poly_to16(v.astype(np.float32) / 32768.0 if v.dtype == np.int16 else v)
    return v16, sec, mix.shape[1] / sr


def snr_db(ref, x):
    n = min(len(ref), len(x))
    ref, x = np.asarray(ref[:n], np.float64), np.asarray(x[:n], np.float64)
    g = float(np.dot(ref, x) / max(1e-12, np.dot(x, x)))   # gain-matched: the benchmark output carries a per-song gain
    e = ref - g * x
    return float(10 * np.log10(np.sum(ref ** 2) / max(1e-20, np.sum(e ** 2)))), g


# ----------------------------------------------------------------------------------------------- CTC
class CTCRunner:
    def __init__(self, bench_name, kind, units):
        import aa_vocab
        self.mid = CTC_IDS[bench_name]
        self.kind = kind
        self.dolphin = self.mid == "dolphin-base-ctc"
        self.stride_samples = 640 if self.dolphin else 320
        self.stride = self.stride_samples / 16000
        self.blank = 0
        if self.dolphin:
            vocab, tok, _ = aa_vocab.dolphin_tokenizer()
            self.st = {t: i for i, t in enumerate(vocab)}
            self.fallback = tok["char_fallback"]
            self.sep = None
            self.mel = fe.dolphin_melmat()
        else:
            vv = aa_vocab.w2v_vocab(self.mid)
            self.vl = {t.lower(): i for i, t in enumerate(vv["vocab"]) if len(t) == 1}
            self.sep = vv["word_delimiter_id"]
        if kind == "torch":
            import torch
            import aa_models as am
            self.torch = torch
            if self.dolphin:
                _, self.asr, _ = am.load_dolphin()
            else:
                self.w = am.load_w2v_large() if self.mid.startswith("wav2vec2-large") else am.load_w2v_base()[0]
        else:
            import coremltools as ct
            p = os.path.join(out_dir(self.mid), f"{self.mid}-int8.mlpackage" if kind == "coreml-int8" else f"{self.mid}.mlpackage")
            self.m = ct.models.MLModel(p, compute_units=getattr(ct.ComputeUnit, UNITS[units]))

    def forward(self, x):
        n = len(x)
        if self.mid.startswith("wav2vec2-large"):
            x = fe.w2v_normalize(x)
        xp = fe.pad_to_bucket(x)
        if self.dolphin:
            feats = fe.dolphin_fbank(xp, self.mel)[None]
            if self.kind == "torch":
                import aa_models as am
                e = am.dolphin_reference_logprobs(self.asr, feats)
            else:
                e = np.asarray(self.m.predict({"fbank": feats})["log_probs"], dtype=np.float32)[0]
        else:
            if self.kind == "torch":
                with self.torch.inference_mode():
                    e = self.w(self.torch.from_numpy(xp[None])).numpy()[0]
            else:
                e = np.asarray(self.m.predict({"audio": xp[None]})["log_probs"], dtype=np.float32)[0]
        return e[: fe.valid_frames(n, e.shape[0], self.stride_samples)]

    def unit_tokens(self, u):
        if self.dolphin:
            return fe.dolphin_unit_tokens(u, self.st, self.fallback)
        return fe.w2v_unit_tokens(u, self.vl)

    def align(self, audio, units):
        em = fe.ctc_emissions(audio, self.forward, self.stride)
        tg, ow = fe.build_targets(units, self.unit_tokens, self.sep)
        return fe.ctc_align(em, tg, ow, len(units), self.blank, self.stride)


# ----------------------------------------------------------------------------------------------- run
def cmd_run(a):
    bc = bench_common(a.data)
    lang = a.lang
    songs = pick_songs(bc.items(lang), a.songs)
    base = os.path.join(REPORTS, "e2e", lang, a.variant)
    os.makedirs(os.path.join(base, "sep"), exist_ok=True)
    models = a.models.split(",") if a.models else (["w2v_en_large", "w2v_en_base"] if lang == "en" else ["dolphin_base"])
    sep_fn = None if (a.sep == "bench" or a.sep_from) else make_sep_fn(a.sep, a.sep_units or a.units)
    sep_log = []
    audio = {}
    for sid in songs:
        d = os.path.join(bc.DATA, lang, sid)
        cache = os.path.join(base, "sep", f"{sid}.npy")
        bench16 = bc.load16(lang, sid, "mdx")
        reuse = os.path.join(REPORTS, "e2e", lang, a.sep_from, "sep", f"{sid}.npy") if a.sep_from else None
        if reuse:
            v16, sec, dur = np.load(reuse), None, None
        elif a.sep == "bench":
            v16, sec, dur = bench16, 0.0, None
        elif os.path.exists(cache):
            v16, sec, dur = np.load(cache), None, None
        else:
            v16, sec, dur = separate_song(d, a, sep_fn)
            np.save(cache, v16)
        snr, g = snr_db(bench16, v16)
        sep_log.append(dict(sid=sid, sep_s=sec, dur_s=dur, snr_vs_bench_db=round(snr, 2), gain_vs_bench=round(g, 4),
                            len16=len(v16), len16_bench=len(bench16)))
        audio[sid] = v16
        print(f"[{a.variant}] sep {sid[:28]:28s} snr_vs_bench={snr:6.2f} dB sec={sec}", flush=True)
    write_json(os.path.join(base, "sep.json"), dict(args=vars(a), songs=sep_log))
    for bm in models:
        runner = CTCRunner(bm, a.ctc, a.units)
        od = os.path.join(base, bm)
        os.makedirs(od, exist_ok=True)
        for proto in a.protos.split(","):
            rows, tot, aud = [], 0.0, 0.0
            for sid in songs:
                ref = bc.load_ref(lang, sid)
                U = ref["units"]
                x16 = audio[sid]
                for tk in bc.make_tasks(ref, proto):
                    x = x16[int(tk["t0"] * bc.SR):int(tk["t1"] * bc.SR)]
                    texts = [U[i]["t"] for i in tk["units"]]
                    t = time.time()
                    err, pred = None, None
                    try:
                        pr = runner.align(x, texts)
                        pred = [None if p is None else [round(p[0] + tk["t0"], 3), round(p[1] + tk["t0"], 3)] for p in pr]
                    except Exception as e:  # noqa: BLE001
                        err = f"{type(e).__name__}: {str(e)[:160]}"
                    sec = time.time() - t
                    tot += sec
                    aud += len(x) / bc.SR
                    row = dict(sid=sid, task=tk["task"], t0=tk["t0"], t1=tk["t1"], line=tk["line"], units=tk["units"],
                               pred=pred, secs=round(sec, 4), err=err)
                    for k in ("delta", "prior"):
                        if k in tk:
                            row[k] = tk[k]
                    rows.append(row)
            with open(os.path.join(od, f"mdx_{proto}.jsonl"), "w") as f:
                for r in rows:
                    f.write(json.dumps(r) + "\n")
            print(f"[{a.variant}] {bm} {proto}: tasks={len(rows)} fail={sum(1 for r in rows if r['err'])} "
                  f"rtf={tot / max(aud, 1e-9):.4f}", flush=True)


# ----------------------------------------------------------------------------------------------- score
def stats(err, n_total):
    a = np.abs(np.asarray(err, dtype=float))
    if n_total == 0:
        return {}
    d = dict(n=n_total, pco03=float(np.sum(a < 0.3) / n_total), pco01=float(np.sum(a < 0.1) / n_total),
             gross1=float(np.sum(a > 1.0) / n_total))
    if len(a):
        d.update(mae=float(a.mean()), medae=float(np.median(a)), bias=float(np.median(np.asarray(err, float))))
    return d


def score_file(path, refs, songs):
    R = [json.loads(l) for l in open(path)]
    R = [r for r in R if r["sid"] in songs]
    proto = os.path.basename(path)[:-6].rsplit("_", 1)[1]
    if proto == "RT":
        by = {}
        for r in R:
            ln = refs[r["sid"]]["lines"][r["line"]]
            U = refs[r["sid"]]["units"]
            first = [k for k, i in enumerate(r["units"]) if ln["u0"] <= i < ln["u1"]]
            est = r["pred"][first[0]][0] if (not r["err"] and first and r["pred"][first[0]] is not None) else None
            gt = U[r["units"][first[0]]]["s"] if first else ln["s"]
            by.setdefault(r["sid"], []).append((r["line"], None if est is None else est - gt, r["prior"], gt, est))
        line_err, off3 = [], []
        for sid, xs in by.items():
            xs.sort()
            line_err += [e for _, e, _, _, _ in xs]
            # offset estimate after 3 lines: median(pred - prior) estimates -delta; truth is gt - prior
            d = [(est - pr) - (gt - pr) for _, e, pr, gt, est in xs[:3] if est is not None]
            if d:
                off3.append(abs(float(np.median(d))))
        le = np.array([abs(e) if e is not None else np.inf for e in line_err])
        return dict(windows=len(R), line_onset_pco03=float(np.mean(le < 0.3)), line_onset_medae=float(np.median(le)),
                    offset3_medae=float(np.median(off3)) if off3 else None,
                    songs_offset3_le03=float(np.mean(np.array(off3) <= 0.3)) if off3 else None)
    err, n, per_song = [], 0, {}
    for r in R:
        U = refs[r["sid"]]["units"]
        for k, i in enumerate(r["units"]):
            n += 1
            p = None if r["err"] or r["pred"] is None else r["pred"][k]
            per_song.setdefault(r["sid"], [0, []])
            per_song[r["sid"]][0] += 1
            if p is not None:
                err.append(p[0] - U[i]["s"])
                per_song[r["sid"]][1].append(p[0] - U[i]["s"])
    s = stats(err, n)
    s["tasks"] = len(R)
    s["task_fail"] = sum(1 for r in R if r["err"])
    s["song_catastrophic"] = float(np.mean([1.0 if (not e or np.mean(np.abs(e)) > 1.0) else 0.0 for _, e in per_song.values()]))
    return s


def cmd_score(a):
    bc = bench_common(a.data)
    lang = a.lang
    songs = set(pick_songs(bc.items(lang), a.songs))
    refs = {sid: bc.load_ref(lang, sid) for sid in songs}
    out = {}
    models = ["w2v_en_large", "w2v_en_base"] if lang == "en" else ["dolphin_base"]
    for bm in models:
        for proto in a.protos.split(","):
            row = {}
            p = os.path.join(a.bench_raw, lang, bm, f"mdx_{proto}.jsonl")
            if os.path.exists(p):
                row["benchmark"] = score_file(p, refs, songs)
            for v in a.variants.split(","):
                p = os.path.join(REPORTS, "e2e", lang, v, bm, f"mdx_{proto}.jsonl")
                if os.path.exists(p):
                    row[v] = score_file(p, refs, songs)
            out[f"{bm}/{proto}"] = row
    for v in a.variants.split(","):
        p = os.path.join(REPORTS, "e2e", lang, v, "sep.json")
        if os.path.exists(p):
            sl = [s for s in json.load(open(p))["songs"] if s["sid"] in songs]
            secs = [s["sep_s"] for s in sl if s.get("sep_s")]
            durs = [s["dur_s"] for s in sl if s.get("sep_s") and s.get("dur_s")]
            out[f"sep/{v}"] = dict(songs=len(sl), snr_vs_bench_db_median=float(np.median([s["snr_vs_bench_db"] for s in sl])),
                                   snr_vs_bench_db_min=float(np.min([s["snr_vs_bench_db"] for s in sl])),
                                   rtf=(float(np.sum(secs) / np.sum(durs)) if durs else None))
    write_json(os.path.join(REPORTS, "e2e", lang, f"score_{a.songs.replace(',', '_')[:40]}.json"), dict(songs=sorted(songs), results=out))
    # per-model summary consumed by install.py: {model id: {variant: {proto: metrics, "songs": n}}}
    sp = os.path.join(REPORTS, "e2e", "summary.json")
    summ = json.load(open(sp)) if os.path.exists(sp) else {}
    for k, row in out.items():
        if k.startswith("sep/"):
            continue
        bm, proto = k.split("/")
        mid = CTC_IDS[bm]
        for v, s in row.items():
            ent = summ.setdefault(mid, {}).setdefault(f"{v}@{a.songs}", {"songs": len(songs), "lang": lang})
            ent[proto] = {kk: (round(vv, 4) if isinstance(vv, float) else vv) for kk, vv in s.items()}
    write_json(sp, summ)
    for k, row in out.items():
        print(k)
        for v, s in (row.items() if isinstance(row, dict) and "songs" not in row else [("", row)]):
            print(f"   {v:22s} " + " ".join(f"{kk}={vv:.4f}" if isinstance(vv, float) else f"{kk}={vv}" for kk, vv in s.items()))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("cmd", choices=["run", "score"])
    ap.add_argument("--data", required=True)
    ap.add_argument("--lang", required=True)
    ap.add_argument("--variant", default="coreml-fp16")
    ap.add_argument("--variants", default="coreml-fp16")
    ap.add_argument("--sep", default="coreml")
    ap.add_argument("--sep-from", default="", help="reuse the separated vocals cached by another variant")
    ap.add_argument("--ctc", default="coreml")
    ap.add_argument("--gain", default="bench")
    ap.add_argument("--resample", default="ffmpeg")
    ap.add_argument("--units", default="gpu", help="compute units for the CTC model (and the separator unless --sep-units)")
    ap.add_argument("--sep-units", default="", help="compute units for the separator")
    ap.add_argument("--protos", default="SEG,FS,RT")
    ap.add_argument("--songs", default="all")
    ap.add_argument("--models", default="")
    ap.add_argument("--bench-raw", default="")
    a = ap.parse_args()
    cmd_run(a) if a.cmd == "run" else cmd_score(a)


if __name__ == "__main__":
    main()
