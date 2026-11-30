"""Vocal separation front-ends.  usage: separate.py {htdemucs_ft|mdx} <lang>
htdemucs_ft runs in the main env (demucs 4.1.0, PyTorch MPS); mdx runs in the sep env
(audio-separator 0.48.0, UVR-MDX-NET-Voc_FT.onnx via ONNX Runtime CoreML EP).
Writes <cond>16.wav next to each item and appends per-song timings to results/sep_times.csv."""
import os
import sys
import tempfile
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import numpy as np
import soundfile as sf

from common import AE, DATA, SR, ffmpeg_decode, items, write_wav16

sep, lang = sys.argv[1], sys.argv[2]
only = sys.argv[3].split(",") if len(sys.argv) > 3 else None
log = open(f"{AE}/results/sep_times.csv", "a")
tmp = tempfile.mkdtemp(dir=f"{AE}/work")

if sep == "htdemucs_ft":
    import torch
    from demucs.api import Separator
    t = time.time()
    S = Separator(model="htdemucs_ft", device="mps")
    load_s = time.time() - t

    def run(path44):
        x, sr = sf.read(path44, dtype="float32")
        wav = torch.from_numpy(x.T.copy())
        _, stems = S.separate_tensor(wav, sr)
        torch.mps.synchronize()
        v = stems["vocals"].cpu().numpy().T  # (N, 2) at 44.1k
        out = f"{tmp}/v.wav"
        sf.write(out, v, S.samplerate, subtype="FLOAT")
        return out
elif sep == "mdx":
    from audio_separator.separator import Separator
    t = time.time()
    S = Separator(model_file_dir=f"{AE}/models/uvr", output_dir=tmp, output_single_stem="Vocals",
                  output_format="WAV", log_level=30)
    S.load_model("UVR-MDX-NET-Voc_FT.onnx")
    load_s = time.time() - t
    print("ORT providers:", getattr(S, "onnx_execution_provider", None), flush=True)

    def run(path44):
        files = S.separate(path44)
        f = files[0] if os.path.isabs(files[0]) else os.path.join(tmp, files[0])
        return f
else:
    raise SystemExit("unknown separator")

print(f"{sep} model load {load_s:.1f}s", flush=True)
for sid in items(lang):
    if only and sid not in only:
        continue
    d = f"{DATA}/{lang}/{sid}"
    dur = sf.info(f"{d}/mix44.wav").duration
    t = time.time()
    vf = run(f"{d}/mix44.wav")
    sec = time.time() - t
    v16 = ffmpeg_decode(vf, SR, 1)
    os.remove(vf)
    write_wav16(f"{d}/{sep}16.wav", v16)
    log.write(f"{lang},{sid},{sep},{dur:.2f},{sec:.3f},{load_s:.2f}\n"); log.flush()
    print(f"{sid[:30]:30s} dur={dur:6.1f}s sep={sec:6.2f}s rtf={sec/dur:.4f}", flush=True)
