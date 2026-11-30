"""Compare official-Jamendo mp3 vs dataset-hosted mp3: duration and time offset (cross-correlation)."""
import subprocess, numpy as np, sys, os
A, B = sys.argv[1], sys.argv[2]
def dec(p, sr=8000):
    out = subprocess.run(["ffmpeg", "-v", "quiet", "-i", p, "-ac", "1", "-ar", str(sr), "-f", "f32le", "-"], capture_output=True, check=True).stdout
    return np.frombuffer(out, dtype=np.float32)
names = sorted(f[:-4] for f in os.listdir(A) if f.endswith(".mp3"))
for n in names:
    a, b = dec(os.path.join(A, n + ".mp3")), dec(os.path.join(B, n + ".mp3"))
    L = min(len(a), len(b), 8000 * 90)
    x, y = a[:L] - a[:L].mean(), b[:L] - b[:L].mean()
    nfft = 1 << (2 * L - 1).bit_length()
    c = np.fft.irfft(np.fft.rfft(x, nfft) * np.conj(np.fft.rfft(y, nfft)), nfft)
    lag = int(np.argmax(np.abs(np.concatenate([c[-4000:], c[:4001]])))) - 4000
    corr = float(np.max(np.abs(c)) / (np.linalg.norm(x) * np.linalg.norm(y) + 1e-9))
    print(f"{n[:38]:38s} durA={len(a)/8000:7.2f} durB={len(b)/8000:7.2f} lag_ms={lag/8:7.1f} ncc={corr:.3f}")
