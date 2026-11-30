"""Latency of separating one 10 s window (the real-time mode input).  usage: sep_window_timing.py {htdemucs_ft|mdx}
Takes 12 windows (10 s, 44.1 kHz stereo) from the English mixes, separates each one in isolation, prints median/p95."""
import os
import sys
import tempfile
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import numpy as np
import soundfile as sf

from common import AE, DATA, items

sep = sys.argv[1]
tmp = tempfile.mkdtemp(dir=f"{AE}/work")
wins = []
for sid in items("en")[:12]:
    x, sr = sf.read(f"{DATA}/en/{sid}/mix44.wav", dtype="float32")
    a = int(60 * sr)
    wins.append(x[a:a + int(10 * sr)])
if sep == "htdemucs_ft":
    import torch
    from demucs.api import Separator
    S = Separator(model="htdemucs_ft", device="mps")

    def run(w):
        _, st = S.separate_tensor(torch.from_numpy(w.T.copy()), sr)
        torch.mps.synchronize()
        return st["vocals"]
else:
    from audio_separator.separator import Separator
    S = Separator(model_file_dir=f"{AE}/models/uvr", output_dir=tmp, output_single_stem="Vocals", output_format="WAV",
                  log_level=40)
    S.load_model("UVR-MDX-NET-Voc_FT.onnx")

    def run(w):
        p = f"{tmp}/w.wav"
        sf.write(p, w, sr, subtype="PCM_16")
        out = S.separate(p)
        for f in out:
            os.remove(f if os.path.isabs(f) else os.path.join(tmp, f))

run(wins[0])  # warm-up
ts = []
for w in wins:
    t = time.time(); run(w); ts.append(time.time() - t)
print(f"{sep}: 10 s window latency median={np.median(ts):.3f}s p95={np.quantile(ts, 0.95):.3f}s n={len(ts)}")
open(f"{AE}/results/sep_window_latency.csv", "a").write(f"{sep},{np.median(ts):.4f},{np.quantile(ts, 0.95):.4f},{len(ts)}\n")
