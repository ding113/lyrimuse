"""Convert one model to Core ML (mlprogram, macOS 14, FP16) and optionally an 8-bit-weight variant.

usage: convert.py <model-id> [--int8] [--only-int8] [--check]
Writes $AA_WORK/out/<id>/<id>.mlpackage (and <id>-int8.mlpackage) plus convert.json (I/O, shapes, timing).
--int8       also write an 8-bit-weight variant (scope per model: INT8_OP_TYPES)
--only-int8  re-quantize an existing <id>.mlpackage without converting again
--check      run Core ML (CPU only) against the PyTorch fp32 wrapper on a synthetic input and print the diff.
"""
import argparse
import json
import os
import sys
import time

import numpy as np
import torch

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import aa_frontends as fe  # noqa: E402
from aa_common import CTC_BUCKETS, REGISTRY, out_dir, tree_size, write_json  # noqa: E402

import coremltools as ct  # noqa: E402

DEFAULT_SECONDS = 10    # default (and real-time) shape: 10 s

# Ops to keep in float32 (everything else float16). Empty: keeping wav2vec2-base's GroupNorm statistics
# (reduce_mean/sub/square/sqrt/real_div) in float32 was tried and changed nothing measurable on CPU/GPU/ANE.
FP32_OPS = {}

# Which ops get int8 weights (linear_symmetric, per output channel; tensors < 2048 elements stay fp16).
# None = every op with a large enough weight. For wav2vec2 quantizing the convolutions (feature encoder and
# positional conv) costs ~7 % argmax agreement; quantizing only the transformer `linear` layers keeps the
# end-to-end alignment metrics unchanged (coreml-models.md section 7.3).
INT8_OP_TYPES = {"wav2vec2-large-960h-lv60-self": ["linear"], "wav2vec2-base-960h": ["linear"]}


def spec_for(mid):
    """Returns (wrapper, example input, ct inputs, ct outputs, description)."""
    import aa_models as am
    if mid == "mdx-voc-ft":
        w = am.load_mdx()
        ex = torch.zeros(1, 4, fe.MDX_DIM_F, fe.MDX_DIM_T)
        ins = [ct.TensorType(name="mix_spec", shape=(1, 4, fe.MDX_DIM_F, fe.MDX_DIM_T), dtype=np.float32)]
        outs = [ct.TensorType(name="vocals_spec", dtype=np.float32)]
        return w, ex, ins, outs
    if mid in ("wav2vec2-large-960h-lv60-self", "wav2vec2-base-960h"):
        w = am.load_w2v_large() if mid.startswith("wav2vec2-large") else am.load_w2v_base()[0]
        n = DEFAULT_SECONDS * 16000
        ex = torch.zeros(1, n)
        shapes = ct.EnumeratedShapes(shapes=[(1, N) for N in CTC_BUCKETS], default=(1, n))
        ins = [ct.TensorType(name="audio", shape=shapes, dtype=np.float32)]
        outs = [ct.TensorType(name="log_probs", dtype=np.float32)]
        return w, ex, ins, outs
    if mid == "dolphin-base-ctc":
        w, _, _ = am.load_dolphin()
        t_in = fe.dolphin_frames_in(DEFAULT_SECONDS * 16000)
        ex = torch.zeros(1, t_in, 80)
        shapes = ct.EnumeratedShapes(shapes=[(1, fe.dolphin_frames_in(N), 80) for N in CTC_BUCKETS],
                                     default=(1, t_in, 80))
        ins = [ct.TensorType(name="fbank", shape=shapes, dtype=np.float32)]
        outs = [ct.TensorType(name="log_probs", dtype=np.float16)]
        return w, ex, ins, outs
    raise SystemExit(f"unknown model {mid}")


def example_input(mid, seconds=DEFAULT_SECONDS):
    """Realistic synthetic input for the sanity check (frontend applied)."""
    if mid == "mdx-voc-ft":
        x = fe.synth_voice(fe.MDX_CHUNK, 44100, stereo=True)
        return fe.mdx_stft(x)
    x = fe.synth_voice(seconds * 16000, 16000)
    if mid.startswith("wav2vec2-large"):
        return fe.w2v_normalize(x)[None]
    if mid.startswith("wav2vec2-base"):
        return x[None]
    return fe.dolphin_fbank(x)[None]


def quantize(mid, ml, od):
    from coremltools.optimize.coreml import OpLinearQuantizerConfig, OptimizationConfig, linear_quantize_weights
    q = OpLinearQuantizerConfig(mode="linear_symmetric", dtype="int8", granularity="per_channel", weight_threshold=2048)
    scope = INT8_OP_TYPES.get(mid)
    cfg = (OptimizationConfig(global_config=q) if scope is None
           else OptimizationConfig(global_config=None, op_type_configs={t: q for t in scope}))
    t1 = time.time()
    qm = linear_quantize_weights(ml, config=cfg)
    qpath = os.path.join(od, f"{mid}-int8.mlpackage")
    qm.save(qpath)
    info = dict(file=os.path.basename(qpath), size_bytes=tree_size(qpath), quantize_s=round(time.time() - t1, 1),
                scope=scope or "all ops", config="linear_symmetric int8 per_channel, weight_threshold 2048 (smaller tensors stay fp16)")
    print(f"[{mid}] int8 ({info['scope']}) saved {qpath} ({info['size_bytes'] / 1e6:.1f} MB)", flush=True)
    return info


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("model")
    ap.add_argument("--int8", action="store_true")
    ap.add_argument("--check", action="store_true")
    ap.add_argument("--only-int8", action="store_true")
    a = ap.parse_args()
    mid = a.model
    od = out_dir(mid)
    reg = REGISTRY[mid]
    if a.only_int8:
        info = json.load(open(os.path.join(od, "convert.json")))
        ml = ct.models.MLModel(os.path.join(od, f"{mid}.mlpackage"), skip_model_load=True)
        info["int8"] = quantize(mid, ml, od)
        write_json(os.path.join(od, "convert.json"), info)
        return
    t0 = time.time()
    w, ex, ins, outs = spec_for(mid)
    n_params = sum(int(np.prod(b.shape)) for b in list(w.parameters()) + list(w.buffers()))
    with torch.inference_mode():
        traced = torch.jit.trace(w, ex, check_trace=False, strict=False)
    t_trace = time.time() - t0
    keep32 = FP32_OPS.get(mid, set())
    precision = (ct.transform.FP16ComputePrecision(op_selector=lambda op: op.op_type not in keep32)
                 if keep32 else ct.precision.FLOAT16)
    ml = ct.convert(traced, inputs=ins, outputs=outs, convert_to="mlprogram", skip_model_load=True,
                    minimum_deployment_target=ct.target.macOS14, compute_precision=precision)
    ml.author = "converted for Cantilena (io.github.ding113.cantilena) by scripts/audio-align/convert.py"
    ml.license = reg["spdx"]
    ml.short_description = reg["name"]
    ml.version = "1"
    path = os.path.join(od, f"{mid}.mlpackage")
    ml.save(path)
    t_conv = time.time() - t0 - t_trace
    info = dict(model=mid, params_including_buffers=n_params, trace_s=round(t_trace, 1), convert_s=round(t_conv, 1),
                fp32_ops=sorted(keep32),
                coremltools=ct.__version__, torch=torch.__version__, fp16=dict(file=os.path.basename(path), size_bytes=tree_size(path)))
    print(f"[{mid}] fp16 saved {path} ({info['fp16']['size_bytes'] / 1e6:.1f} MB) trace {t_trace:.0f}s convert {t_conv:.0f}s", flush=True)
    if a.int8:
        info["int8"] = quantize(mid, ml, od)
        qpath = os.path.join(od, info["int8"]["file"])
    if a.check:
        x = example_input(mid)
        with torch.inference_mode():
            ref = w(torch.from_numpy(x)).float().numpy()
        for tag, p in [("fp16", path)] + ([("int8", qpath)] if a.int8 else []):
            m = ct.models.MLModel(p, compute_units=ct.ComputeUnit.CPU_ONLY)
            got = list(m.predict({ins[0].name: x}).values())[0].astype(np.float32)
            d = np.abs(got - ref)
            info.setdefault("check", {})[tag] = dict(max_abs=float(d.max()), mean_abs=float(d.mean()),
                                                     ref_absmax=float(np.abs(ref).max()))
            print(f"[{mid}] check {tag} CPU_ONLY vs torch fp32: max {d.max():.4g} mean {d.mean():.4g} "
                  f"(ref |max| {np.abs(ref).max():.4g})", flush=True)
    write_json(os.path.join(od, "convert.json"), info)


if __name__ == "__main__":
    main()
