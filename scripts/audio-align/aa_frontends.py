"""Reference front-ends in numpy: the specification the Swift (vDSP) port is checked against.

Everything outside the Core ML graphs lives here:
  * MDX Voc_FT: STFT -> model -> iSTFT per 261120-sample chunk, and the audio-separator `demix` overlap-add.
  * Dolphin: ESPnet DefaultFrontend log-mel (the global MVN is inside the Core ML graph).
  * wav2vec2: zero-mean/unit-variance waveform normalisation (large) / none (base), 2 s bucket padding.
  * CTC text -> token rules and window stitching, exactly as the benchmark's aligners.py.
Numerics: float64 internally, float32 at the boundaries (what the Core ML models consume).
"""
import math
import unicodedata

import numpy as np

# ----------------------------------------------------------------------------------------------- MDX Voc_FT
MDX_N_FFT = 7680
MDX_HOP = 1024
MDX_DIM_F = 3072
MDX_DIM_T = 256
MDX_CHUNK = MDX_HOP * (MDX_DIM_T - 1)       # 261120 samples = 5.92 s at 44.1 kHz
MDX_TRIM = MDX_N_FFT // 2                    # 3840
MDX_GEN = MDX_CHUNK - 2 * MDX_TRIM           # 253440
MDX_OVERLAP = 0.25
MDX_STEP = int((1 - MDX_OVERLAP) * MDX_CHUNK)  # 195840
MDX_ZERO_BINS = 3
MDX_COMPENSATE = 1.021                       # model-data value; NOT applied to the vocal stem by audio-separator 0.48.0


def hann_periodic(n):
    """torch.hann_window(n, periodic=True): 0.5 - 0.5 cos(2 pi k / n), k = 0..n-1."""
    return 0.5 - 0.5 * np.cos(2.0 * np.pi * np.arange(n) / n)


def _frames(x, n_fft, hop, n_frames):
    idx = np.arange(n_frames)[:, None] * hop + np.arange(n_fft)[None, :]
    return x[..., idx]


def mdx_stft(chunk):
    """chunk: [2, 261120] float -> model input [1, 4, 3072, 256] float32 (L.re, L.im, R.re, R.im; bins 0-2 zeroed)."""
    x = np.asarray(chunk, dtype=np.float64)
    assert x.shape == (2, MDX_CHUNK), x.shape
    w = hann_periodic(MDX_N_FFT)
    xp = np.pad(x, ((0, 0), (MDX_N_FFT // 2, MDX_N_FFT // 2)), mode="reflect")
    fr = _frames(xp, MDX_N_FFT, MDX_HOP, MDX_DIM_T) * w            # [2, T, n_fft]
    X = np.fft.rfft(fr, axis=-1)[:, :, :MDX_DIM_F]                 # [2, T, F]
    spec = np.stack([X[0].real, X[0].imag, X[1].real, X[1].imag])  # [4, T, F]
    spec = spec.transpose(0, 2, 1).copy()                          # [4, F, T]
    spec[:, :MDX_ZERO_BINS, :] = 0.0
    return spec[None].astype(np.float32)


def mdx_istft_envelope():
    """Sum over frames of w^2, after removing the center padding: [261120]."""
    w2 = hann_periodic(MDX_N_FFT) ** 2
    env = np.zeros(MDX_N_FFT + MDX_HOP * (MDX_DIM_T - 1))
    for t in range(MDX_DIM_T):
        env[t * MDX_HOP: t * MDX_HOP + MDX_N_FFT] += w2
    return env[MDX_N_FFT // 2: MDX_N_FFT // 2 + MDX_CHUNK]


_ENV = None


def mdx_istft(spec):
    """model output [1, 4, 3072, 256] -> waveform [2, 261120] float64 (torch.istft, center=True)."""
    global _ENV
    s = np.asarray(spec, dtype=np.float64)[0]                      # [4, F, T]
    full = np.zeros((4, MDX_N_FFT // 2 + 1, MDX_DIM_T))
    full[:, :MDX_DIM_F] = s
    Xc = full[0::2] + 1j * full[1::2]                               # [2, 3841, T]
    fr = np.fft.irfft(Xc, n=MDX_N_FFT, axis=1) * hann_periodic(MDX_N_FFT)[None, :, None]  # [2, n_fft, T]
    y = np.zeros((2, MDX_N_FFT + MDX_HOP * (MDX_DIM_T - 1)))
    for t in range(MDX_DIM_T):
        y[:, t * MDX_HOP: t * MDX_HOP + MDX_N_FFT] += fr[:, :, t]
    if _ENV is None:
        _ENV = mdx_istft_envelope()
    return y[:, MDX_N_FFT // 2: MDX_N_FFT // 2 + MDX_CHUNK] / _ENV


def mdx_demix(mix, model_fn):
    """audio-separator 0.48.0 MDXSeparator.demix (overlap 0.25, no denoise).
    mix: [2, L] float; model_fn: [1,4,3072,256] float32 -> same. Returns [2, L] float32 (no gain change)."""
    mix = np.asarray(mix, dtype=np.float32)
    L = mix.shape[1]
    pad = MDX_GEN + MDX_TRIM - (L % MDX_GEN)
    mixture = np.concatenate([np.zeros((2, MDX_TRIM), np.float32), mix, np.zeros((2, pad), np.float32)], 1)
    M = mixture.shape[1]
    result = np.zeros((2, M), np.float32)
    divider = np.zeros((2, M), np.float32)
    for start in range(0, M, MDX_STEP):
        end = min(start + MDX_CHUNK, M)
        m = end - start
        part = mixture[:, start:end]
        if m < MDX_CHUNK:
            part = np.concatenate([part, np.zeros((2, MDX_CHUNK - m), np.float32)], 1)
        y = mdx_istft(model_fn(mdx_stft(part))).astype(np.float32)
        win = np.hanning(m)                                         # symmetric Hann crossfade
        result[:, start:end] += (y[:, :m] * win).astype(np.float32)
        divider[:, start:end] += win.astype(np.float32)
    with np.errstate(divide="ignore", invalid="ignore"):
        out = result / divider
    return out[:, MDX_TRIM:-MDX_TRIM][:, :L]


def mdx_chunk_starts(L):
    """Chunk start offsets (in the padded `mixture` coordinates) used by mdx_demix for an input of L samples."""
    M = MDX_TRIM + L + MDX_GEN + MDX_TRIM - (L % MDX_GEN)
    return list(range(0, M, MDX_STEP))


def separate_like_audio_separator(mix, model_fn):
    """The benchmark's gain path (audio-separator 0.48.0 MDXSeparator.separate + write_audio_pydub):
    peak-normalise the mix to <= 0.9, demix, multiply by the original peak, peak-normalise to <= 0.9 on write,
    then int16 quantisation (x * 32767 truncated toward zero). Returns the int16 samples [2, L] that
    audio-separator writes to its WAV file (ffmpeg later reads them back as int16 / 32768)."""
    mix = np.array(mix, dtype=np.float32)
    peak = float(np.abs(mix).max())
    if peak > 0.9:
        mix *= 0.9 / peak
    src = mdx_demix(mix, model_fn) * peak
    m = float(np.abs(src).max())
    if m > 0.9:
        src *= 0.9 / m
    return (src * 32767).astype(np.int16)


# ----------------------------------------------------------------------------------------------- CTC padding
CTC_SR = 16000
CTC_BUCKET = 32000


def bucket_len(n, bucket=CTC_BUCKET):
    return max(bucket, -(-n // bucket) * bucket)


def pad_to_bucket(x, bucket=CTC_BUCKET):
    x = np.asarray(x, dtype=np.float32)
    return np.concatenate([x, np.zeros(bucket_len(len(x), bucket) - len(x), np.float32)])


def w2v_normalize(x):
    """HF Wav2Vec2FeatureExtractor zero_mean_unit_var_norm on the unpadded chunk (population variance)."""
    x = np.asarray(x, dtype=np.float64)
    m = x.mean()
    v = ((x - m) ** 2).mean()
    return ((x - m) / np.sqrt(v + 1e-7)).astype(np.float32)


def w2v_frames(N):
    """wav2vec2 conv stack (kernels 10,3,3,3,3,2,2 / strides 5,2,2,2,2,2,2): output frames for N samples."""
    return (N - 400) // 320 + 1


def valid_frames(n, T, stride_samples):
    return min(T, int(math.ceil(n / stride_samples)))


# ----------------------------------------------------------------------------------------------- Dolphin log-mel
DOL_N_FFT = 512
DOL_WIN = 400
DOL_HOP = 160
DOL_N_MELS = 80


def dolphin_window():
    """torch.stft pads a win_length window to n_fft centrally: 56 zeros + hann400(periodic) + 56 zeros."""
    w = np.zeros(DOL_N_FFT)
    lpad = (DOL_N_FFT - DOL_WIN) // 2
    w[lpad: lpad + DOL_WIN] = hann_periodic(DOL_WIN)
    return w


def dolphin_melmat():
    """librosa.filters.mel(sr=16000, n_fft=512, n_mels=80, fmin=0, fmax=8000, htk=False, norm='slaney').T -> [257, 80]."""
    import librosa
    return librosa.filters.mel(sr=16000, n_fft=DOL_N_FFT, n_mels=DOL_N_MELS, fmin=0.0, fmax=8000.0, htk=False).T.astype(np.float32)


def dolphin_fbank(x, melmat=None):
    """ESPnet DefaultFrontend on an already padded 16 kHz waveform: [N] -> [1 + N // 160, 80] float32 log-mel."""
    if melmat is None:
        melmat = dolphin_melmat()
    x = np.asarray(x, dtype=np.float64)
    xp = np.pad(x, (DOL_N_FFT // 2, DOL_N_FFT // 2), mode="reflect")
    T = 1 + len(x) // DOL_HOP
    X = np.fft.rfft(_frames(xp, DOL_N_FFT, DOL_HOP, T) * dolphin_window(), axis=-1)   # [T, 257]
    P = X.real ** 2 + X.imag ** 2
    mel = P @ melmat.astype(np.float64)
    return np.log(np.maximum(mel, 1e-10)).astype(np.float32)


def dolphin_frames_in(N):
    return 1 + N // DOL_HOP


def dolphin_frames_out(T_in):
    return ((T_in - 1) // 2 - 1) // 2


def dolphin_global_mvn(stats_path):
    """GlobalMVN as dolphin/model.py computes it (float64), cast to float32 like the benchmark's .float() model."""
    s = np.load(stats_path)
    count = s["count"]
    mean = s["sum"] / count
    var = s["sum_square"] / count - mean * mean
    std = np.sqrt(np.maximum(var, 1.0e-20))
    return mean.astype(np.float32), std.astype(np.float32)


# ----------------------------------------------------------------------------------------------- text -> tokens
def is_cjk(ch):
    return "一" <= ch <= "鿿" or "㐀" <= ch <= "䶿"


def clean_word(w):
    """Benchmark rule (common.py kept): keep ASCII apostrophe and Unicode categories L*/N*."""
    return "".join(ch for ch in w if ch == "'" or unicodedata.category(ch)[0] in "LN")


def w2v_unit_tokens(unit, vocab_lower):
    """aligners.py W2V2HF/W2V2Torchaudio.unit_tokens: lower -> NFKD -> drop combining -> vocab or -1 (wildcard)."""
    u = unicodedata.normalize("NFKD", unit.lower())
    return [vocab_lower.get(c, -1) for c in u if not unicodedata.combining(c)]


def dolphin_unit_tokens(unit, symtab, char_fallback):
    """aligners.py Dolphin.unit_tokens, with the sentencepiece branch replaced by the precomputed table."""
    ids = []
    for ch in unit:
        if ch in symtab:
            ids.append(symtab[ch])
        elif "▁" + ch in symtab:
            ids.append(symtab["▁" + ch])
        else:
            ids.extend(char_fallback.get(ch, [-1]))
    return ids


def build_targets(units, unit_tokens, sep_token=None):
    """Concatenate unit token lists (inserting the word delimiter between units). Returns targets, owner."""
    targets, owner = [], []
    for ui, u in enumerate(units):
        if sep_token is not None and ui > 0:
            targets.append(sep_token)
            owner.append(-1)
        toks = unit_tokens(u) or [-1]
        for t in toks:
            targets.append(t)
            owner.append(ui)
    return targets, owner


# ----------------------------------------------------------------------------------------------- CTC windows
def ctc_emissions(audio, forward, stride_s, win=30.0, ctx=2.0, max_pass_s=34.0):
    """aligners.py CTCBase.emissions: one pass for <= 34 s, else 30 s windows with 2 s context, stitched.
    forward(x) -> log-probs [T_valid, V] for an unpadded 16 kHz chunk x (padding/cutting is forward's job)."""
    n = len(audio)
    if n <= max_pass_s * CTC_SR:
        return forward(audio)
    out, a, dur = [], 0.0, n / CTC_SR
    while a < dur:
        b = min(dur, a + win)
        s0, s1 = max(0.0, a - ctx), min(dur, b + ctx)
        e = forward(audio[int(s0 * CTC_SR):int(s1 * CTC_SR)])
        k0, k1 = int(round((a - s0) / stride_s)), int(round((b - s0) / stride_s))
        out.append(e[k0:min(k1, e.shape[0])])
        a = b
    return np.concatenate(out, 0)


def ctc_align(em, targets, owner, n_units, blank, stride_s):
    """Viterbi via torchaudio.functional.forced_align (the benchmark's implementation) with the WhisperX wildcard
    column for -1 targets. em: [T, V] log-probs (float32). Returns [(start, end) | None] per unit (seconds)."""
    import torch
    import torchaudio.functional as F
    em = torch.from_numpy(np.ascontiguousarray(em, dtype=np.float32))
    if any(t == -1 for t in targets):
        nb = torch.cat([em[:, :blank], em[:, blank + 1:]], 1)
        em = torch.cat([em, nb.max(1, keepdim=True).values], 1)
        W = em.shape[1] - 1
        targets = [W if t == -1 else t for t in targets]
    T = em.shape[0]
    need = len(targets) + sum(1 for i in range(1, len(targets)) if targets[i] == targets[i - 1])
    if need > T:
        raise RuntimeError(f"audio too short for text: frames={T} need={need}")
    ali, scores = F.forced_align(em.unsqueeze(0), torch.tensor([targets], dtype=torch.int32), blank=blank)
    spans = F.merge_tokens(ali[0], scores[0].exp())
    res = [None] * n_units
    for sp, ow in zip(spans, owner):
        if ow < 0:
            continue
        s, e = sp.start * stride_s, sp.end * stride_s
        if res[ow] is None:
            res[ow] = [s, e]
        else:
            res[ow][1] = e
    return [tuple(r) if r else None for r in res]


# ----------------------------------------------------------------------------------------------- synthetic audio
def synth_voice(n, sr, seed=7, stereo=False):
    """Deterministic singing-like test signal (no dataset audio): glottal-pulse source with vibrato and gliding f0,
    two moving formant resonators, syllable envelope with short gaps, a little noise. Peak 0.5."""
    rng = np.random.default_rng(seed)
    t = np.arange(n) / sr
    f0 = 180.0 + 60.0 * np.sin(2 * np.pi * 0.23 * t) + 6.0 * np.sin(2 * np.pi * 5.5 * t)
    ph = 2 * np.pi * np.cumsum(f0) / sr
    src = sum((0.8 ** k) * np.sin(k * ph) for k in range(1, 25))
    out = np.zeros(n)
    for fc, bw, rate in ((700.0, 120.0, 0.7), (1800.0, 200.0, 1.1)):
        fcm = fc * (1.0 + 0.25 * np.sin(2 * np.pi * rate * t))
        r = np.exp(-np.pi * bw / sr)
        y1 = y2 = 0.0
        y = np.empty(n)
        for i in range(n):                                       # time-varying two-pole resonator
            c = 2 * r * np.cos(2 * np.pi * fcm[i] / sr)
            y0 = src[i] + c * y1 - r * r * y2
            y[i] = y0
            y2, y1 = y1, y0
        out += y / np.max(np.abs(y))
    syl = 0.5 * (1 - np.cos(2 * np.pi * np.mod(t, 0.42) / 0.42))
    syl *= (np.mod(t, 2.9) < 2.5)                                # a gap every 2.9 s
    x = out * syl + 0.01 * rng.standard_normal(n)
    if stereo:
        bed = 0.15 * np.sin(2 * np.pi * 110.0 * t) * (1 + 0.5 * np.sin(2 * np.pi * 2.0 * t))   # "accompaniment"
        clicks = np.zeros(n)
        clicks[:: int(sr * 0.5)] = 1.0
        clicks = np.convolve(clicks, np.exp(-np.arange(int(sr * 0.03)) / (sr * 0.004)), mode="same")
        x = np.stack([0.9 * x + bed + 0.3 * clicks, 0.7 * x + bed - 0.2 * clicks])
    return (0.5 * x / np.max(np.abs(x))).astype(np.float32)
