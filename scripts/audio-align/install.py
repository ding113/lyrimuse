"""Install converted models into the app's data directory with metadata.json, LICENSE and ATTRIBUTION.md.

usage: install.py [model-id ...] [--int8 id,id] [--root DIR]
  --int8  model ids whose 8-bit-weight variant passed the accuracy check and should be installed as well
  --root  install root (default: ~/Library/Application Support/io.github.ding113.cantilena/models/audio-align)
Reads $AA_WORK/out/<id>/ (convert.py, export_testvectors.py) and $AA_WORK/reports/ (bench.py, e2e.py, parity).
"""
import argparse
import datetime
import json
import os
import shutil
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import aa_frontends as fe  # noqa: E402
from aa_common import (CTC_BUCKETS, DL, INSTALL_ROOT, LICENSE_SOURCES, MAX_PASS, BUCKET, MODEL_IDS, REGISTRY,  # noqa: E402
                       REPORTS, out_dir, read_json, sha256_file, sha256_tree, tree_size, write_json)

DT = {65568: "float32", 65552: "float16", 131104: "int32"}
# Compute units that produce wrong results (parity.py / export_testvectors.py), with the reason.
AVOID_UNITS = {
    "wav2vec2-large-960h-lv60-self": {
        "cpuAndNeuralEngine": "wrong results: float16 overflow on the Neural Engine (log-probs near -45000, argmax "
                              "agreement 98.8%); the first ANE compile of the 17 shapes did not finish in 15 min",
        "all": "may place layers on the Neural Engine (see cpuAndNeuralEngine)"},
    "dolphin-base-ctc": {
        "cpuAndNeuralEngine": "accurate but slow: 137 ms per 10 s window vs 17 ms on GPU, 4.4 GB peak, and every model "
                              "load takes ~4.5 s (17 enumerated shapes, not cached)",
        "all": "may place layers on the Neural Engine (see cpuAndNeuralEngine)"},
    "wav2vec2-base-960h": {
        "cpuAndNeuralEngine": "slow and less accurate: 491 ms per 10 s window vs 22 ms on GPU, 6.2 GB peak, ~4.5 s per "
                              "load; relevant log-prob mean |diff| 0.055 vs 0.015 on GPU",
        "all": "may place layers on the Neural Engine (see cpuAndNeuralEngine)"},
}
CPU_NOTE = "cpuOnly runs the float16 program with float16 accumulation: usable as a fallback but measurably less accurate"
CALIBRATION_MS = {
    "wav2vec2-large-960h-lv60-self": {"JamendoLyrics-en (MDX vocals, SEG)": 41},
    "wav2vec2-base-960h": {"JamendoLyrics-en (MDX vocals, SEG)": 31},
    "dolphin-base-ctc": {"MIR-1k-partial-align (MDX vocals, SEG)": 20, "GTSinger zh (clean, SEG)": 50},
}


def io_from_spec(pkg):
    import coremltools as ct
    spec = ct.models.MLModel(pkg, skip_model_load=True).get_spec()

    def desc(f):
        t = f.type.multiArrayType
        d = dict(name=f.name, dtype=DT.get(t.dataType, str(t.dataType)), shape=[int(s) for s in t.shape])
        if t.HasField("enumeratedShapes"):
            d["shape_policy"] = "enumerated"
            d["enumerated_shapes"] = [[int(s) for s in e.shape] for e in t.enumeratedShapes.shapes]
            d["default_shape"] = d.pop("shape")
        elif t.HasField("shapeRange"):
            d["shape_policy"] = "range"
            d["shape_range"] = [[int(r.lowerBound), int(r.upperBound)] for r in t.shapeRange.sizeRanges]
        else:
            d["shape_policy"] = "fixed"
        return d

    return spec.specificationVersion, [desc(f) for f in spec.description.input], [desc(f) for f in spec.description.output]


def load_report(*parts):
    p = os.path.join(REPORTS, *parts)
    return read_json(p) if os.path.exists(p) else None


def bench_summary(mid, variant):
    b = load_report("bench", f"{mid}-{variant}.json")
    if not b:
        return None
    s = dict(compile_s=round(b["compile_s"], 2), units={})
    for u, r in b["units"].items():
        w, c = r["warm"], r["cold"]
        if "error" in w:
            s["units"][u] = dict(error=w["error"][-200:])
            continue
        e = dict(cold_load_s=round(c.get("load_s", float("nan")), 2), warm_load_s=round(w["load_s"], 2),
                 peak_footprint_mb=w.get("peak_footprint_mb"))
        if "window_10s" in w:
            e.update(window_10s_ms=round(w["window_10s"]["median_s"] * 1000, 1),
                     window_34s_ms=round(w["window_34s"]["median_s"] * 1000, 1),
                     first_predict_10s_ms=round(w["first_predict_10s_s"] * 1000, 1),
                     song_4min_34s_passes_s=round(w["song_4min_34s_passes_s"], 2),
                     song_4min_10s_windows_s=round(w["song_4min_10s_windows_s"], 2))
        else:
            e.update(chunk_5_92s_ms=round(w["chunk_5.92s"]["median_s"] * 1000, 1),
                     song_4min_model_s=round(w["song_4min_model_s"], 2), song_chunks=w["song_chunks"],
                     window_10s_demix_total_s=round(w.get("window_10s_demix_total_s", float("nan")), 3),
                     numpy_stft_istft_per_chunk_s=round(w.get("numpy_stft_istft_per_chunk_s", float("nan")), 3))
        s["units"][u] = e
    key = "window_10s_ms" if mid != "mdx-voc-ft" else "chunk_5_92s_ms"
    bad = {u for u, n in UNIT_NAMES.items() if n in AVOID_UNITS.get(mid, {})} | {"CPU_ONLY"}
    ok = {u: e[key] for u, e in s["units"].items() if key in e and u not in bad}
    s["fastest"] = min(ok, key=ok.get) if ok else None
    return s


UNIT_NAMES = {"CPU_ONLY": "cpuOnly", "CPU_AND_GPU": "cpuAndGPU", "CPU_AND_NE": "cpuAndNeuralEngine", "ALL": "all"}


# e2e.py variant names -> which installed model variant they exercise
E2E_RUNS = {
    "fp16": ["benchmark", "coreml-fp16", "mdx-ane", "app-natural"],
    "int8": ["benchmark", "coreml-fp16", "ctc-int8", "ctc-int8lin"],
}
E2E_RUN_NOTES = {
    "benchmark": "original Python pipeline (benchmark raw predictions)",
    "coreml-fp16": "Core ML MDX fp16 + CTC fp16 on GPU, benchmark gain chain + ffmpeg resampling",
    "mdx-ane": "as coreml-fp16 but MDX on the Neural Engine",
    "app-natural": "app chain: natural gain (no normalisation), (L+R)/2, polyphase resampling",
    "ctc-int8": "MDX fp16 + CTC int8 (all ops)", "ctc-int8lin": "MDX fp16 + CTC int8 (linear layers only)",
}


def e2e_for(e2e, mid, variant):
    def pick(model_id, runs):
        return {k: dict(x, run=E2E_RUN_NOTES.get(k.split("@")[0], "")) for k, x in e2e.get(model_id, {}).items()
                if k.split("@")[0] in runs}
    if mid == "mdx-voc-ft":     # the separator is exercised through every CTC model's runs
        return {f"{ctc}:{k}": x for ctc in ("dolphin-base-ctc", "wav2vec2-large-960h-lv60-self", "wav2vec2-base-960h")
                for k, x in pick(ctc, ["benchmark", "coreml-fp16", "mdx-ane", "app-natural"]).items()}
    return pick(mid, E2E_RUNS[variant])


def realaudio_parity(mid, variant):
    """Compact summary of parity.py (real audio windows / chunks) for one variant: mean over windows, worst window."""
    p = load_report("parity", f"{mid}.json")
    if not p:
        return None
    out = {}
    for k, r in p["results"].items():
        v, unit = k.split("/")
        if v != variant:
            continue
        al = r.get("all", r)
        out[unit] = {m: dict(mean=round(x["mean"], 4), worst=round(x["max"] if m != "argmax_agree" and m != "chunk_snr_db" else x["min"], 4))
                     for m, x in al.items() if isinstance(x, dict)}
    return out


def frontend_for(mid, od):
    if mid == "mdx-voc-ft":
        return dict(
            location="swift", in_graph=[],
            input_audio="44.1 kHz stereo float32 in [-1, 1]; mono is duplicated to both channels; resample other rates "
                        "(e.g. 48 kHz capture) to 44.1 kHz first",
            stft=dict(n_fft=fe.MDX_N_FFT, hop=fe.MDX_HOP, window="hann_periodic", window_file="frontend/stft_window.npy",
                      window_formula="w[n] = 0.5 - 0.5 cos(2 pi n / 7680), n = 0..7679", center=True, pad_mode="reflect",
                      pad_each_side=fe.MDX_N_FFT // 2, normalized=False, onesided=True,
                      dft="X[k] = sum_n x[n] w[n] exp(-2 pi i k n / 7680)", chunk_samples=fe.MDX_CHUNK,
                      dim_f=fe.MDX_DIM_F, dim_t=fe.MDX_DIM_T, zero_low_bins=fe.MDX_ZERO_BINS,
                      layout="mix_spec[0, c, f, t], c = L.re, L.im, R.re, R.im; f = bin 0..3071; t = frame 0..255",
                      vdsp_note="7680 = 15 * 2^9 is supported by vDSP_DFT_zrop; vDSP real forward transforms return 2x the DFT"),
            istft=dict(input="vocals_spec, same layout; bins 3072..3840 filled with zeros (3841 bins)",
                       window="hann_periodic (same as STFT)", normalization="divide the overlap-added frames by sum_t w^2[n - t*hop] (torch.istft)",
                       envelope_file="frontend/istft_envelope.npy", trim_each_side=fe.MDX_N_FFT // 2, output_samples=fe.MDX_CHUNK,
                       dc_and_nyquist="imaginary parts of bin 0 and bin 3840 are ignored (irfft)"),
            chunking=dict(algorithm="audio-separator 0.48.0 MDXSeparator.demix", overlap=fe.MDX_OVERLAP, step=fe.MDX_STEP,
                          trim=fe.MDX_TRIM, gen_size=fe.MDX_GEN,
                          padding="mixture = [trim zeros] + mix + [gen + trim - (len % gen) zeros]",
                          loop="for start in range(0, len(mixture), step): m = min(chunk, len(mixture) - start); chunk zero-padded to 261120",
                          crossfade="np.hanning(m) (SYMMETRIC Hann, zero at both ends) multiplies the first m output samples; "
                                    "result / sum of windows; out = result[trim : trim + len(mix)]",
                          denoise=False, reference_impl="scripts/audio-align/aa_frontends.py mdx_demix"),
            gain=dict(benchmark="audio-separator 0.48.0: peak = max|mix|; if peak > 0.9 scale mix to 0.9; vocals = demix(mix) * peak; "
                                "on write scale to peak <= 0.9; int16. Net effect: vocals ~ natural level * min(peak, 0.9) (one constant per song).",
                      recommended="natural gain: no peak normalisation and no compensate (validated end-to-end, see coreml-models.md)",
                      compensate=fe.MDX_COMPENSATE, compensate_applied_in_benchmark=False),
            output=dict(stem="vocals", to_ctc="mono = (L + R) / 2, then resample 44.1 kHz -> 16 kHz (benchmark: ffmpeg swresample "
                                                "defaults; AVAudioConverter is fine)"))
    if mid == "dolphin-base-ctc":
        mean, std = fe.dolphin_global_mvn(os.path.join(DL, mid, "feats_stats.npz"))
        return dict(
            location="swift", in_graph=["global_mvn"], type="espnet_default_frontend_logmel",
            waveform="16 kHz mono float32 in [-1, 1] (NOT scaled by 32768)",
            padding="zero-pad the waveform at the end to N (framing.bucket_rule) BEFORE computing features",
            stft=dict(n_fft=512, win_length=400, hop=160, window="hann_periodic(400) centred in 512: 56 zeros + window + 56 zeros",
                      window_file="frontend/stft_window.npy", center=True, pad_mode="reflect", pad_each_side=256,
                      frames="T_in = 1 + N // 160; frame t = padded[160 t : 160 t + 512]", onesided=True, normalized=False),
            power="re^2 + im^2 over 257 bins",
            mel=dict(file="frontend/mel_filterbank.npy", shape=[257, 80], op="mel[t, m] = sum_k power[t, k] * M[k, m]",
                     librosa=dict(sr=16000, n_fft=512, n_mels=80, fmin=0.0, fmax=8000.0, htk=False, norm="slaney")),
            log="fbank = ln(max(mel, 1e-10))",
            global_mvn=dict(applied="INSIDE the Core ML graph: do not apply in Swift", formula="(fbank - mean) / std",
                            mean=[float(v) for v in mean], std=[float(v) for v in std],
                            source="feats_stats.npz: mean = sum / count, std = sqrt(max(sum_square / count - mean^2, 1e-20))"),
            why_not_in_graph="the 1e-10 floor underflows in float16 (ln -> -inf), which would change the padded frames",
            vdsp_note="vDSP_fft_zrip forward output is 2x the DFT: divide the power by 4",
            reference_impl="scripts/audio-align/aa_frontends.py dolphin_fbank")
    if mid.startswith("wav2vec2-large"):
        return dict(location="swift", in_graph=[], type="zero_mean_unit_variance",
                    formula="y = (x - mean) / sqrt(var + 1e-7); mean and population variance over the n UNPADDED samples "
                            "(double accumulation recommended); then zero-pad at the end to N",
                    source="transformers Wav2Vec2FeatureExtractor (do_normalize=true) / aligners.py W2V2HF.prep",
                    attention_mask="none: the zero padding is attended, as in the benchmark",
                    reference_impl="scripts/audio-align/aa_frontends.py w2v_normalize + pad_to_bucket")
    return dict(location="swift", in_graph=[], type="none",
                formula="raw 16 kHz waveform in [-1, 1], zero-padded at the end to N; NO normalisation",
                source="torchaudio WAV2VEC2_ASR_BASE_960H (_normalize_waveform = False)",
                caution="GroupNorm after the first conv layer sees the padding: keep the 2 s bucket rule exactly",
                reference_impl="scripts/audio-align/aa_frontends.py pad_to_bucket")


def ctc_block(mid):
    import aa_vocab
    dol = mid == "dolphin-base-ctc"
    stride = 640 if dol else 320
    if dol:
        vocab, tok, stats = aa_vocab.dolphin_tokenizer()
        blank, delim, delim_id = 0, None, None
    else:
        vv = aa_vocab.w2v_vocab(mid)
        vocab, blank, delim, delim_id = vv["vocab"], vv["blank_id"], vv["word_delimiter"], vv["word_delimiter_id"]
        tok, stats = None, None
    if dol:
        per_bucket = {str(N): fe.dolphin_frames_out(fe.dolphin_frames_in(N)) for N in CTC_BUCKETS}
        inp = {str(N): fe.dolphin_frames_in(N) for N in CTC_BUCKETS}
    else:
        per_bucket = {str(N): fe.w2v_frames(N) for N in CTC_BUCKETS}
        inp = {str(N): N for N in CTC_BUCKETS}
    framing = dict(
        stride_ms=stride // 16, stride_samples=stride, bucket_samples=BUCKET, max_samples=MAX_PASS,
        bucket_rule="N = max(32000, ceil(n / 32000) * 32000), n = unpadded sample count",
        model_input_for_N=inp, input_length=("T_in = 1 + N // 160 feature frames" if dol else "N samples"),
        output_frames=("T = ((T_in - 1) // 2 - 1) // 2" if dol else "T = (N - 400) // 320 + 1"),
        output_frames_for_N=per_bucket, valid_frames="min(T, ceil(n / stride_samples))",
        frame_time="t_j = j * stride_ms / 1000 s from the window start (frame-start convention)",
        long_audio="n > max_samples: 30 s windows with 2 s context on each side (clipped at the ends); from each window keep "
                   "frames round((a - s0) / stride) .. round((b - s0) / stride) and concatenate (aligners.py CTCBase.emissions)",
        realtime_window="10 s window = N 160000")
    if dol:
        tn = dict(unit="one CJK character; the benchmark aligned only U+4E00-U+9FFF and U+3400-U+4DBF and skipped other characters",
                  lookup_order=["vocab[ch]", "vocab['▁' + ch]", "tokenizer.json char_fallback[ch]", "wildcard (-1)"],
                  delimiter="none between characters",
                  coverage=stats,
                  mixed_latin="untested: segment '▁' + NFKC(word) with tokenizer.json pieces (unigram Viterbi) or greedy longest match",
                  note="units.txt ids differ from sentencepiece ids; vocab here is units.txt order. Some vocab pieces are "
                       "multi-character words; the benchmark still aligned one character at a time",
                  examples_file="testvectors/text_cases.json")
    else:
        tn = dict(unit="word = whitespace-separated lyric token",
                  clean="keep U+0027 and characters whose Unicode general category starts with L or N; drop everything else "
                        "(U+2019 is dropped too, as in the benchmark); words that become empty are not aligned",
                  case_and_marks="lowercase (full Unicode case mapping), then NFKD, then drop scalars whose canonical combining class != 0",
                  mapping="lookup = {lowercase(k): id for each single-character vocab entry k}; each remaining scalar -> lookup or wildcard (-1)",
                  digits="not in the vocab: one wildcard per digit",
                  delimiter="insert word_delimiter_id between consecutive words of the window (never at the start or end)",
                  empty_unit="a word with no tokens gets one wildcard",
                  benchmark_source="eval/scripts/aligners.py unit_tokens + common.py clean_word",
                  examples_file="testvectors/text_cases.json")
    c = dict(vocab=vocab, vocab_size=len(vocab), blank_id=blank, word_delimiter=delim, word_delimiter_id=delim_id,
             unit="character" if dol else "word", output="log_probs: log_softmax applied inside the graph",
             text_normalization=tn,
             wildcard=dict(definition="append one column: wild[t] = max over v != blank_id of log_probs[t, v]",
                           used_for="tokens = -1 (characters outside the vocab)", source="WhisperX; aligners.py CTCBase.align"),
             viterbi=dict(algorithm="torchaudio.functional.forced_align: CTC Viterbi over 2L+1 blank-interleaved states; "
                                    "a skip (+2) is allowed only into a non-blank token that differs from the token two states back",
                          end="the path ends in the last token or the final blank",
                          feasibility="T_valid >= L + number of adjacent repeated tokens, else the task fails",
                          spans="token span = [first frame, last frame + 1) * stride (torchaudio merge_tokens)",
                          unit_time="unit start = start of its first token, unit end = end of its last token; delimiters belong to no unit",
                          reference_impl="scripts/audio-align/aa_frontends.py ctc_align"),
             calibration=dict(median_signed_onset_bias_ms=CALIBRATION_MS[mid],
                              note="model predictions are late by this much (benchmark, eval-results.md section 4.4); optional to subtract"),
             tokenizer_file="tokenizer.json" if dol else None)
    return framing, c, tok


def attribution(mid, reg, variants):
    lines = [f"# {reg['name']}", ""]
    if mid == "mdx-voc-ft":
        lines += [
            "Vocal separation model **UVR-MDX-NET-Voc_FT** from **Ultimate Vocal Remover (UVR)** by Anjok07, aufr33 and the UVR",
            "developers (https://github.com/Anjok07/ultimatevocalremovergui). Network architecture: **KUIELab MDX-Net**",
            "(https://github.com/kuielab/mdx-net, MIT).",
            "",
            "Licence statement in the UVR README (commit a5f88453, the only live licence text):",
            "",
            "> The **Ultimate Vocal Remover GUI** code is [MIT-licensed](LICENSE).",
            "> - **Please Note:** For all third-party application developers who wish to use our models, please honor the MIT",
            ">   license by providing credit to UVR and its developers.",
            "",
            "The LICENSE file that README links to was deleted from the UVR repository on 2022-12-19 (commit 63a4cb69); its last",
            "version (MIT, \"Copyright (c) 2022 Anjok07, Aufr33\") is reproduced in LICENSE. The model release itself",
            "(TRvlvr/model_repo, release `all_public_uvr_models`) ships no licence file. **Credit UVR and its developers in the app.**",
        ]
    elif mid == "dolphin-base-ctc":
        lines += ["Dolphin base (DataoceanAI and Tsinghua University), https://github.com/DataoceanAI/Dolphin,",
                  "weights from ModelScope DataoceanAI/dolphin-base. Model card: \"Dolphin's code and model weights are released",
                  "under the Apache 2.0 License.\" Paper: https://arxiv.org/abs/2503.20212"]
    elif mid.startswith("wav2vec2-large"):
        lines += ["facebook/wav2vec2-large-960h-lv60-self (Meta AI), https://huggingface.co/facebook/wav2vec2-large-960h-lv60-self,",
                  "model card licence: apache-2.0. Paper: Baevski et al., wav2vec 2.0 (2020)."]
    else:
        lines += ["wav2vec 2.0 base fine-tuned on LibriSpeech 960 h, from fairseq (Meta AI, MIT licence), as redistributed by",
                  "torchaudio (`WAV2VEC2_ASR_BASE_960H`, BSD-2-Clause code). Paper: Baevski et al., wav2vec 2.0 (2020)."]
    mods = ["converted by Cantilena's `scripts/audio-align/convert.py` to a Core ML ML Program with float16 weights and compute"]
    if "int8" in variants:
        mods.append("an 8-bit linear-quantised weight variant is included")
    if mid == "dolphin-base-ctc":
        mods.append("only the encoder and the CTC head are included (no attention decoder)")
    if reg["kind"] == "ctc":
        mods.append("`log_softmax` is appended to the graph")
    if mid == "mdx-voc-ft":
        mods.append("the ONNX graph was re-expressed as PyTorch ops with the original weights before conversion")
    lines += ["", "## Modifications (Apache-2.0 section 4(b) / MIT notice)", ""] + [f"- {m}." for m in mods] + \
             ["- no retraining or fine-tuning.", "", "## Source files (sha256)", ""]
    for f in reg["files"]:
        lines.append(f"- `{f['name']}` {f['url']}  sha256 `{f['sha256']}`")
    lines.append(f"- revision: {reg['source']['revision']}")
    return "\n".join(lines) + "\n"


def license_text(reg):
    parts = []
    for name in reg["licenses"]:
        spec = LICENSE_SOURCES[name]
        with open(os.path.join(DL, "licenses", name, spec["name"]), encoding="utf-8") as f:
            body = f.read()
        if name == "uvr-readme":
            i = body.find("## License")
            body = body[i: body.find("## Contributing", i)].strip() + "\n"
        parts.append(f"===== {name}: {spec['url']} (sha256 {spec['sha256']}) =====\n\n{body.rstrip()}\n")
    return "\n\n".join(parts)


def install(mid, root, with_int8):
    import coremltools as ct
    reg = REGISTRY[mid]
    od = out_dir(mid)
    dst = os.path.join(root, mid)
    os.makedirs(dst, exist_ok=True)
    conv = read_json(os.path.join(od, "convert.json"))
    names = ["fp16"] + (["int8"] if with_int8 else [])
    tv_index = read_json(os.path.join(od, "testvectors", "index.json"))
    tol = next((e["coreml_vs_ref"] for e in tv_index["entries"] if "coreml_vs_ref" in e), {})
    e2e = load_report("e2e", "summary.json") or {}
    variants = []
    for v in names:
        src = os.path.join(od, conv[v]["file"])
        tgt = os.path.join(dst, conv[v]["file"])
        if os.path.exists(tgt):
            shutil.rmtree(tgt)
        shutil.copytree(src, tgt)
        variants.append(dict(name=v, file=conv[v]["file"], weights="float16" if v == "fp16" else "int8-linear-symmetric-per-channel",
                             compute_precision="float16", size_bytes=tree_size(tgt), sha256_tree=sha256_tree(tgt),
                             default=(v == "fp16"),
                             parity=dict(testvector_vs_reference={k.split("/", 1)[1]: x for k, x in tol.items() if k.startswith(v + "/")},
                                         realaudio_vs_reference=realaudio_parity(mid, v),
                                         e2e=e2e_for(e2e, mid, v)),
                             bench=bench_summary(mid, v)))
    if len(variants) > 1:   # make the int8 trade-off explicit
        b16, b8 = variants[0]["bench"] or {}, variants[1]["bench"] or {}
        key = "window_10s_ms" if reg["kind"] == "ctc" else "chunk_5_92s_ms"
        g16 = (b16.get("units") or {}).get("CPU_AND_GPU", {}).get(key)
        g8 = (b8.get("units") or {}).get("CPU_AND_GPU", {}).get(key)
        variants[1]["note"] = ("optional smaller download: end-to-end alignment metrics equal to fp16 (coreml-models.md "
                               "section 7.3), but slower at inference because the int8 weights are expanded at run time"
                               + (f": {g8:.0f} ms vs {g16:.0f} ms per 10 s window on GPU ({g8 / g16:.1f}x)" if g16 and g8 else ""))
    for stale in ("fp16", "int8"):
        if stale not in names and stale in conv and os.path.exists(os.path.join(dst, conv[stale]["file"])):
            shutil.rmtree(os.path.join(dst, conv[stale]["file"]))
    for sub in ("frontend", "testvectors"):
        if os.path.exists(os.path.join(od, sub)):
            if os.path.exists(os.path.join(dst, sub)):
                shutil.rmtree(os.path.join(dst, sub))
            shutil.copytree(os.path.join(od, sub), os.path.join(dst, sub))
    specv, ins, outs = io_from_spec(os.path.join(dst, conv["fp16"]["file"]))
    for d in ins:
        if "enumerated_shapes" in d:
            d["enumerated_shapes"].sort(key=lambda s: s[1])
    if reg["kind"] == "ctc":       # flexible outputs carry no shape in the spec
        V = {"dolphin-base-ctc": 40002, "wav2vec2-large-960h-lv60-self": 32, "wav2vec2-base-960h": 29}[mid]
        for d in outs:
            d.update(shape=[1, "T", V], shape_policy="follows input",
                     shape_note="T = framing.output_frames_for_N[N]; keep the first framing.valid_frames frames",
                     layout="log_probs[0, t, v]; MLMultiArray may pad the last axis, use its strides")
    b = variants[0]["bench"] or {}
    pref = b.get("fastest")
    md = dict(schema_version=1, id=mid, kind=reg["kind"], name=reg["name"], languages=reg["languages"],
              languages_evaluated=reg["languages_evaluated"], sample_rate=reg["sample_rate"], channels=reg["channels"],
              variants=variants,
              coreml=dict(format="mlprogram", minimum_os="macOS 14", spec_version=specv, coremltools=conv["coremltools"],
                          torch=conv["torch"], compile="MLModel.compileModel(at:) on first use; cache the .mlmodelc keyed by variants[].sha256_tree"),
              compute_units=dict(preferred=UNIT_NAMES.get(pref, "cpuAndGPU"), avoid=AVOID_UNITS.get(mid, {}),
                                 cpu_only=CPU_NOTE, measured=b.get("units"),
                                 note="preferred = lowest steady-state latency on Apple M3 Max among the accurate units (bench.py)"),
              inputs=ins, outputs=outs, frontend=frontend_for(mid, od))
    if reg["kind"] == "ctc":
        framing, ctc, tok = ctc_block(mid)
        md["framing"] = framing
        md["ctc"] = ctc
        if tok is not None:
            write_json(os.path.join(dst, "tokenizer.json"), tok)
    md["license"] = dict(spdx=reg["spdx"], file="LICENSE", attribution_file="ATTRIBUTION.md",
                         attribution_required=True,
                         notes=("UVR asks third-party apps to credit UVR and its developers; see ATTRIBUTION.md"
                                if mid == "mdx-voc-ft" else "include LICENSE and ATTRIBUTION.md with the app's acknowledgements"))
    md["source"] = dict(url=reg["source"]["url"], revision=reg["source"]["revision"], files=reg["files"],
                        **{k: v for k, v in reg["source"].items() if k not in ("url", "revision")})
    md["testvectors"] = dict(dir="testvectors", index="testvectors/index.json")
    md["conversion"] = dict(script="scripts/audio-align/convert.py", readme="scripts/audio-align/README.md",
                            date=datetime.date.today().isoformat(), params_including_buffers=conv["params_including_buffers"],
                            docs="docs/research/lyrics-rewrite/audio-align/coreml-models.md")
    with open(os.path.join(dst, "LICENSE"), "w", encoding="utf-8") as f:
        f.write(license_text(reg))
    with open(os.path.join(dst, "ATTRIBUTION.md"), "w", encoding="utf-8") as f:
        f.write(attribution(mid, reg, names))
    write_json(os.path.join(dst, "metadata.json"), md)
    print(f"installed {mid} -> {dst} ({', '.join(names)})", flush=True)
    return dict(id=mid, kind=reg["kind"], languages=reg["languages"], dir=mid, default_variant="fp16",
                variants=[v["name"] for v in variants], size_bytes=tree_size(dst), metadata=f"{mid}/metadata.json",
                metadata_sha256=sha256_file(os.path.join(dst, "metadata.json")))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("models", nargs="*", default=MODEL_IDS)
    ap.add_argument("--int8", default="")
    ap.add_argument("--root", default=INSTALL_ROOT)
    a = ap.parse_args()
    int8 = set(x for x in a.int8.split(",") if x)
    os.makedirs(a.root, exist_ok=True)
    mpath = os.path.join(a.root, "manifest.json")
    man = read_json(mpath) if os.path.exists(mpath) else dict(models=[])
    have = {m["id"]: m for m in man.get("models", [])}
    for mid in a.models:
        have[mid] = install(mid, a.root, mid in int8)
    man = dict(schema_version=1, generated=datetime.datetime.now().astimezone().isoformat(timespec="seconds"),
               root="models/audio-align", models=[have[k] for k in MODEL_IDS if k in have])
    write_json(mpath, man)
    print(f"manifest: {mpath} ({len(man['models'])} models)")


if __name__ == "__main__":
    main()
