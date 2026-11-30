"""Export test vectors (float32 C-order .npy + index.json) for the Swift port, and measure Core ML tolerances.

usage: export_testvectors.py <model-id> [--units cpu,gpu,ane]
Writes $AA_WORK/out/<id>/testvectors/ and $AA_WORK/out/<id>/frontend/. All inputs are synthetic (no dataset audio).
"""
import argparse
import json
import os
import sys
import unicodedata

import numpy as np
import torch

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import aa_frontends as fe  # noqa: E402
from aa_common import model_file, out_dir, write_json  # noqa: E402

UNITS = {"cpu": "CPU_ONLY", "gpu": "CPU_AND_GPU", "ane": "CPU_AND_NE"}
MDX_FRAMES = [0, 1, 2, 100, 128, 253, 254, 255]
CTC_N = 52800             # 3.3 s: deliberately not a multiple of the 2 s bucket


class TV:
    def __init__(self, mid):
        self.mid = mid
        self.dir = os.path.join(out_dir(mid), "testvectors")
        os.makedirs(self.dir, exist_ok=True)
        self.entries = []

    def save(self, name, arr, stage, description, **kw):
        arr = np.ascontiguousarray(np.asarray(arr, dtype=np.float32))
        np.save(os.path.join(self.dir, name + ".npy"), arr)
        e = dict(file=name + ".npy", shape=list(arr.shape), dtype="float32", stage=stage, description=description)
        e.update(kw)
        self.entries.append(e)
        return e

    def write(self, extra):
        write_json(os.path.join(self.dir, "index.json"), dict(model=self.mid, entries=self.entries, **extra))


def coreml_outputs(mid, feed, units, variants=("fp16", "int8")):
    import coremltools as ct
    res = {}
    for v in variants:
        p = os.path.join(out_dir(mid), f"{mid}.mlpackage" if v == "fp16" else f"{mid}-int8.mlpackage")
        if not os.path.exists(p):
            continue
        for u in units:
            m = ct.models.MLModel(p, compute_units=getattr(ct.ComputeUnit, UNITS[u]))
            res[(v, u)] = np.asarray(list(m.predict(feed).values())[0], dtype=np.float32)
    return res


def diff(a, b, mask=None):
    d = np.abs(np.asarray(a, np.float64) - np.asarray(b, np.float64))
    if mask is not None:
        d = d[mask]
    return dict(max_abs=float(d.max()), mean_abs=float(d.mean()))


def export_mdx(units):
    import aa_models as am
    tv = TV("mdx-voc-ft")
    fdir = os.path.join(out_dir(tv.mid), "frontend")
    os.makedirs(fdir, exist_ok=True)
    np.save(os.path.join(fdir, "stft_window.npy"), fe.hann_periodic(fe.MDX_N_FFT).astype(np.float32))
    np.save(os.path.join(fdir, "istft_envelope.npy"), fe.mdx_istft_envelope().astype(np.float32))
    sess = am.ort_mdx_session()

    def ort(spec):
        return sess.run(None, {"input": np.asarray(spec, np.float32)})[0]

    x = fe.synth_voice(fe.MDX_CHUNK, 44100, seed=11, stereo=True)
    spec = fe.mdx_stft(x)
    tv.save("chunk_in", x, "input", "stereo 44.1 kHz chunk, 261120 samples per channel (synthetic)")
    tv.save("stft_frames", spec[0][:, :, MDX_FRAMES], "frontend",
            "mix_spec[0, :, :, frames] of STFT(chunk_in) with bins 0-2 zeroed; frames listed in `frames`",
            frames=MDX_FRAMES, compare_to="your STFT of chunk_in",
            tolerance=dict(max_abs=2e-3, note="float32 FFT; numpy(float64) vs torch.stft(float32) differ by 3e-5"))
    rt = fe.mdx_istft(spec)
    tv.save("roundtrip_out", rt, "frontend", "iSTFT(STFT(chunk_in)) without the model (bins >= 3072 and 0-2 removed)",
            compare_to="your iSTFT of your STFT", tolerance=dict(max_abs=1e-4))
    ref = ort(spec)
    tv.save("model_out_frames", ref[0][:, :, MDX_FRAMES], "model",
            "vocals_spec[0, :, :, frames] from ONNX Runtime fp32 (CPU EP) for mix_spec = STFT(chunk_in)", frames=MDX_FRAMES)
    tv.save("chunk_out", fe.mdx_istft(ref), "postprocess", "iSTFT(ONNX fp32 model output): separated vocal chunk")
    # demix: 7 s exercises the overlap-add and the shortened last window
    L = 7 * 44100
    xd = fe.synth_voice(L, 44100, seed=12, stereo=True)
    tv.save("demix_in", xd, "input", "7 s stereo 44.1 kHz input to demix (synthetic)",
            chunk_starts=fe.mdx_chunk_starts(L))
    tv.save("demix_identity_out", fe.mdx_demix(xd, lambda s: s), "postprocess",
            "demix(demix_in) with the model replaced by identity: pure STFT/iSTFT/overlap-add check",
            tolerance=dict(max_abs=1e-4))
    tv.save("demix_ref_out", fe.mdx_demix(xd, ort), "postprocess", "demix(demix_in) with ONNX Runtime fp32 model, no gain change")
    # tolerances of the converted model on the same input
    cm = coreml_outputs(tv.mid, {"mix_spec": spec}, units)
    tol = {}
    for (v, u), out in cm.items():
        t = diff(out, ref)
        y, yr = fe.mdx_istft(out), fe.mdx_istft(ref)
        t["chunk_snr_db"] = float(10 * np.log10(np.sum(yr ** 2) / max(1e-20, np.sum((y - yr) ** 2))))
        tol[f"{v}/{u}"] = t
    tv.entries[3]["coreml_vs_ref"] = tol
    tv.write(dict(sample_rate=44100, notes="all arrays float32 C-order; spec layout [channel(L.re,L.im,R.re,R.im), bin, frame]"))
    return tol


def export_ctc(mid, units):
    import aa_models as am
    import aa_vocab
    tv = TV(mid)
    x = fe.synth_voice(CTC_N, 16000, seed=21)
    tv.save("audio_in", x, "input", "16 kHz mono waveform, 52800 samples = 3.3 s (synthetic, not a 2 s multiple)")
    N = fe.bucket_len(CTC_N)
    if mid == "dolphin-base-ctc":
        fdir = os.path.join(out_dir(mid), "frontend")
        os.makedirs(fdir, exist_ok=True)
        mel = fe.dolphin_melmat()
        np.save(os.path.join(fdir, "mel_filterbank.npy"), mel)
        np.save(os.path.join(fdir, "stft_window.npy"), fe.dolphin_window().astype(np.float32))
        feats = fe.dolphin_fbank(fe.pad_to_bucket(x), mel)[None]
        tv.save("frontend_out", feats, "frontend", f"fbank input: log-mel of audio_in zero-padded to N={N} -> [1, {feats.shape[1]}, 80]",
                compare_to="your log-mel", tolerance=dict(max_abs=1e-3, note="numpy(float64) vs torch(float32): 4e-5"))
        w, asr, _ = am.load_dolphin()
        ref_full = am.dolphin_reference_logprobs(asr, feats)
        stride, V, blank = 640, 40002, 0
        feed = {"fbank": feats}
    else:
        inp = (fe.w2v_normalize(x) if mid.startswith("wav2vec2-large") else x)
        inp = fe.pad_to_bucket(inp)[None]
        tv.save("frontend_out", inp, "frontend",
                f"audio input: {'normalised (x-mean)/sqrt(var+1e-7) over the 52800 samples, then ' if mid.startswith('wav2vec2-large') else 'raw (no normalisation), '}"
                f"zero-padded to N={N}", compare_to="your frontend", tolerance=dict(max_abs=1e-5))
        w = am.load_w2v_large() if mid.startswith("wav2vec2-large") else am.load_w2v_base()[0]
        with torch.inference_mode():
            ref_full = w(torch.from_numpy(inp)).numpy()[0]
        stride, V = 320, ref_full.shape[1]
        blank = 0
        feed = {"audio": inp}
    T = ref_full.shape[0]
    nv = fe.valid_frames(CTC_N, T, stride)
    ref = ref_full[:nv]
    if V > 512:     # Dolphin: store a column subset (blank, top-5 of every frame, fixed spread, Viterbi-case targets)
        import aa_vocab
        vocab, tok, _ = aa_vocab.dolphin_tokenizer()
        st = {t: i for i, t in enumerate(vocab)}
        case_ids = [i for ch in "你好世界" for i in fe.dolphin_unit_tokens(ch, st, tok["char_fallback"])]
        top = np.argsort(-ref, axis=1)[:, :5]
        cols = sorted(set([blank]) | set(int(c) for c in top.ravel()) | set(range(1, V, 997)) | set(case_ids))
        tv.save("log_probs_ref_cols", ref[:, cols], "model",
                f"PyTorch fp32 log-probs, frames [0, valid_frames={nv}), columns listed in `columns`", columns=cols,
                frames_total=T, valid_frames=nv)
        tv.save("log_probs_ref_nonblank_max", ref[:, 1:].max(1), "model", "per-frame max over non-blank columns (wildcard column)")
        tv.save("log_probs_ref_argmax", ref.argmax(1).astype(np.float32), "model", "per-frame argmax token id (as float32)")
        sel = (slice(None), cols)
    else:
        tv.save("log_probs_ref", ref, "model", f"PyTorch fp32 log-probs [valid_frames={nv}, {V}]", frames_total=T, valid_frames=nv)
        sel = (slice(None), slice(None))
    cm = coreml_outputs(mid, feed, units)
    tol = {}
    for (v, u), out in cm.items():
        o = out[0][:nv]
        r = ref
        t = diff(o[sel], r[sel])
        t["relevant_logprob_gt_minus10"] = diff(o, r, r > -10.0)
        t["argmax_agreement"] = float(np.mean(o.argmax(1) == r.argmax(1)))
        tol[f"{v}/{u}"] = t
    tv.entries[-1 if V <= 512 else -3]["coreml_vs_ref"] = tol
    # text -> token cases (made-up strings, not lyrics) and a Viterbi case on the reference log-probs
    if mid == "dolphin-base-ctc":
        vocab, tok, _ = aa_vocab.dolphin_tokenizer()
        st = {t: i for i, t in enumerate(vocab)}
        cases = ["你好世界", "龘", "豈", "ＡＢ", "こんにちは", "カタカナ", "안녕하세요", "音乐"]
        text = [dict(unit=c, chars=[dict(ch=ch, tokens=fe.dolphin_unit_tokens(ch, st, tok["char_fallback"])) for ch in c]) for c in cases]
        units_ = list("你好世界")
        tgt, owner = fe.build_targets(units_, lambda u: fe.dolphin_unit_tokens(u, st, tok["char_fallback"]))
        stride_s = 0.04
    else:
        vv = aa_vocab.w2v_vocab(mid)
        vl = {t.lower(): i for i, t in enumerate(vv["vocab"]) if len(t) == 1}
        cases = ["Hello", "world's", "naïve", "CAFÉ", "don’t", "straße", "R2D2", "İstanbul"]
        text = [dict(raw=c, cleaned=fe.clean_word(c), tokens=fe.w2v_unit_tokens(fe.clean_word(c), vl)) for c in cases]
        units_ = ["hello", "world"]
        tgt, owner = fe.build_targets(units_, lambda u: fe.w2v_unit_tokens(u, vl), sep_token=vv["word_delimiter_id"])
        stride_s = 0.02
    spans = viterbi_spans(ref, tgt, blank)
    write_json(os.path.join(tv.dir, "text_cases.json"), dict(
        rule="see metadata.json ctc.text_normalization; -1 = wildcard column", cases=text,
        viterbi_case=dict(log_probs=("log_probs_ref.npy" if V <= 512 else
                                     "log_probs_ref_cols.npy: the blank column and every target column are included "
                                     "(map token ids through `columns`); no wildcard is needed for this case"),
                          units=units_, targets=tgt, owner=owner, token_spans_frames=spans,
                          unit_spans_s=fe.ctc_align(ref, tgt, owner, len(units_), blank, stride_s))))
    tv.write(dict(sample_rate=16000, N=N, frames_total=T, valid_frames=nv, stride_samples=stride))
    return tol


def viterbi_spans(em, targets, blank):
    import torchaudio.functional as F
    e = torch.from_numpy(np.ascontiguousarray(em, np.float32))
    if any(t == -1 for t in targets):
        e = torch.cat([e, torch.cat([e[:, :blank], e[:, blank + 1:]], 1).max(1, keepdim=True).values], 1)
        targets = [e.shape[1] - 1 if t == -1 else t for t in targets]
    ali, sc = F.forced_align(e.unsqueeze(0), torch.tensor([targets], dtype=torch.int32), blank=blank)
    return [[int(s.start), int(s.end)] for s in F.merge_tokens(ali[0], sc[0].exp())]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("model")
    ap.add_argument("--units", default="cpu,gpu,ane")
    a = ap.parse_args()
    units = [u for u in a.units.split(",") if u]
    tol = export_mdx(units) if a.model == "mdx-voc-ft" else export_ctc(a.model, units)
    print(json.dumps(tol, indent=1))


if __name__ == "__main__":
    main()
