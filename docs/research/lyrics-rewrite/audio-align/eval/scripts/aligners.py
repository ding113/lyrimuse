"""Aligner adapters. Each adapter: align(audio16: np.ndarray, units: list[str], lang) -> list[(start, end) | None]
(times in seconds relative to the start of `audio16`). Units are words (en) or single characters (zh).
Model-specific imports live inside the classes so this file loads in every env."""
import os
import time

import numpy as np

from common import AE, SR, is_cjk

HF = f"{AE}/models/hf/hub"


def hf_path(repo):
    d = f"{HF}/models--{repo.replace('/', '--')}/snapshots"
    return os.path.join(d, sorted(os.listdir(d))[-1])


def map_by_text(units, out_tokens, out_times):
    """Map aligner output tokens back to reference units by greedy character matching (fallback path)."""
    import difflib
    a = [u.lower() for u in units]
    b = [t.lower() for t in out_tokens]
    res = [None] * len(units)
    sm = difflib.SequenceMatcher(a=a, b=b, autojunk=False)
    for tag, i1, i2, j1, j2 in sm.get_opcodes():
        if tag in ("equal", "replace") and (i2 - i1) == (j2 - j1):
            for k in range(i2 - i1):
                res[i1 + k] = out_times[j1 + k]
    return res


# ----------------------------------------------------------------------------------------- Qwen3 (PyTorch)
class Qwen3PT:
    name = "qwen3_pt"

    def __init__(self, device="mps", dtype="bf16"):
        import torch
        from qwen_asr import Qwen3ForcedAligner
        self.torch = torch
        dt = {"bf16": torch.bfloat16, "fp16": torch.float16, "fp32": torch.float32}[dtype]
        self.m = Qwen3ForcedAligner.from_pretrained(hf_path("Qwen/Qwen3-ForcedAligner-0.6B"), dtype=dt,
                                                    device_map=device)
        self.device = device

    def align(self, audio, units, lang):
        text = " ".join(units)
        r = self.m.align(audio=(audio.astype(np.float32), SR), text=text,
                         language="Chinese" if lang == "zh" else "English")[0]
        if self.device == "mps":
            self.torch.mps.synchronize()
        toks = [it.text for it in r]
        times = [(it.start_time, it.end_time) for it in r]
        if len(toks) == len(units):
            return times
        return map_by_text(units, toks, times)


# ----------------------------------------------------------------------------------------- Qwen3 (MLX)
class Qwen3MLX:
    def __init__(self, repo="mlx-community/Qwen3-ForcedAligner-0.6B-4bit"):
        from mlx_audio.stt import load
        self.name = "qwen3_mlx" + repo.rsplit("-", 1)[-1].replace("bit", "")
        self.m = load(hf_path(repo))

    def align(self, audio, units, lang):
        r = self.m.generate(audio=audio.astype(np.float32), text=" ".join(units),
                            language="Chinese" if lang == "zh" else "English")
        toks = [it.text for it in r]
        times = [(it.start_time, it.end_time) for it in r]
        if len(toks) == len(units):
            return times
        return map_by_text(units, toks, times)


# ----------------------------------------------------------------------------------------- CTC family
class CTCBase:
    """Emissions (log-probs, [T, V]) -> torchaudio.functional.forced_align (Viterbi) -> unit spans.
    Long audio: emissions are computed in 30 s windows with 2 s context and stitched (ctc-forced-aligner style).
    Characters missing from the vocabulary map to a WhisperX-style wildcard column (max over non-blank)."""
    blank = 0
    stride = 0.02
    sep_token = None      # word separator token id (e.g. '|') inserted between words, or None
    win, ctx = 30.0, 2.0

    def emissions_chunk(self, x):  # -> torch.Tensor [T, V] log-probs (cpu, float32)
        raise NotImplementedError

    def unit_tokens(self, unit, lang):  # -> list of token ids (may include -1 for wildcard)
        raise NotImplementedError

    BUCKET = 2 * SR   # pad every forward pass to a multiple of 2 s: bounded number of shapes on MPS

    def prep(self, x):  # model-specific waveform normalisation applied before zero-padding
        return x

    def _em(self, x):
        n = len(x)
        x = self.prep(np.asarray(x, dtype=np.float32))
        x = np.concatenate([x, np.zeros((-n) % self.BUCKET, dtype=np.float32)])
        e = self.emissions_chunk(x)
        return e[: int(np.ceil(n / (self.stride * SR)))]

    def emissions(self, audio):
        import torch
        n = len(audio)
        if n <= (self.win + 2 * self.ctx) * SR:
            return self._em(audio)
        out, a = [], 0.0
        dur = n / SR
        while a < dur:
            b = min(dur, a + self.win)
            s0 = max(0.0, a - self.ctx)
            s1 = min(dur, b + self.ctx)
            e = self._em(audio[int(s0 * SR):int(s1 * SR)])
            k0 = int(round((a - s0) / self.stride))
            k1 = int(round((b - s0) / self.stride))
            out.append(e[k0:min(k1, e.shape[0])])
            a = b
        return torch.cat(out, 0)

    def align(self, audio, units, lang):
        import torch
        import torchaudio.functional as F
        em = self.emissions(audio).float()
        targets, owner = [], []
        for ui, u in enumerate(units):
            if self.sep_token is not None and ui > 0:
                targets.append(self.sep_token); owner.append(-1)
            toks = self.unit_tokens(u, lang)
            if not toks:
                toks = [-1]
            for t in toks:
                targets.append(t); owner.append(ui)
        if any(t == -1 for t in targets):
            nb = torch.cat([em[:, :self.blank], em[:, self.blank + 1:]], 1)
            wc = nb.max(1, keepdim=True).values
            em = torch.cat([em, wc], 1)
            W = em.shape[1] - 1
            targets = [W if t == -1 else t for t in targets]
        T = em.shape[0]
        need = len(targets) + sum(1 for i in range(1, len(targets)) if targets[i] == targets[i - 1])
        if need > T:
            raise RuntimeError(f"audio too short for text: frames={T} need={need}")
        ali, scores = F.forced_align(em.unsqueeze(0), torch.tensor([targets], dtype=torch.int32), blank=self.blank)
        spans = F.merge_tokens(ali[0], scores[0].exp())
        assert len(spans) == len(targets)
        res = [None] * len(units)
        for sp, ow in zip(spans, owner):
            if ow < 0:
                continue
            s, e = sp.start * self.stride, sp.end * self.stride
            if res[ow] is None:
                res[ow] = [s, e]
            else:
                res[ow][1] = e
        return [tuple(r) if r else None for r in res]


class W2V2Torchaudio(CTCBase):
    """torchaudio WAV2VEC2_ASR_BASE_960H (the WhisperX English default)."""
    name = "w2v_en_base"

    def __init__(self, device="mps"):
        import torch
        import torchaudio
        b = torchaudio.pipelines.WAV2VEC2_ASR_BASE_960H
        self.torch, self.device = torch, device
        self.m = b.get_model().to(device).eval()
        self.labels = b.get_labels()
        self.vocab = {c.lower(): i for i, c in enumerate(self.labels)}
        self.blank = 0
        self.sep_token = self.vocab["|"]

    def emissions_chunk(self, x):
        t = self.torch
        with t.inference_mode():
            e, _ = self.m(t.from_numpy(x.astype(np.float32)).unsqueeze(0).to(self.device))
            return t.log_softmax(e[0].float(), -1).cpu()

    def unit_tokens(self, unit, lang):
        import unicodedata
        u = unicodedata.normalize("NFKD", unit.lower())
        return [self.vocab[c] if c in self.vocab else -1 for c in u if not unicodedata.combining(c)]


class W2V2HF(CTCBase):
    """HF Wav2Vec2ForCTC (facebook/wav2vec2-large-960h-lv60-self for en; jonatasgrosman zh-cn for zh)."""

    def __init__(self, repo, name, device="mps"):
        import torch
        from transformers import Wav2Vec2ForCTC, Wav2Vec2Processor
        p = hf_path(repo)
        self.name, self.torch, self.device = name, torch, device
        self.proc = Wav2Vec2Processor.from_pretrained(p)
        self.m = Wav2Vec2ForCTC.from_pretrained(p).to(device).eval()
        vocab = self.proc.tokenizer.get_vocab()
        self.vocab = {k.lower() if len(k) == 1 else k: v for k, v in vocab.items()}
        self.blank = self.proc.tokenizer.pad_token_id
        self.sep_token = self.vocab.get("|") if name.startswith("w2v_en") else None
        self.zh = not name.startswith("w2v_en")

    def prep(self, x):
        if self.proc.feature_extractor.do_normalize:
            x = (x - x.mean()) / np.sqrt(x.var() + 1e-7)
        return x

    def emissions_chunk(self, x):
        t = self.torch
        with t.inference_mode():
            lg = self.m(t.from_numpy(x).unsqueeze(0).to(self.device)).logits[0].float()
            return t.log_softmax(lg, -1).cpu()

    def unit_tokens(self, unit, lang):
        import unicodedata
        if self.zh:
            return [self.vocab.get(c, -1) for c in unit]
        u = unicodedata.normalize("NFKD", unit.lower())
        return [self.vocab.get(c, -1) for c in u if not unicodedata.combining(c)]


class MMSFA(CTCBase):
    """torchaudio MMS_FA (CC BY-NC 4.0 weights; evaluation only). Text romanized with uroman."""
    name = "mms_fa"

    def __init__(self, device="mps"):
        import torch
        import torchaudio
        import uroman
        b = torchaudio.pipelines.MMS_FA
        self.torch, self.device = torch, device
        self.m = b.get_model(with_star=False).to(device).eval()
        self.vocab = b.get_dict(star=None)
        self.blank = self.vocab["-"]
        self.ur = uroman.Uroman()
        self.sep_token = None

    def emissions_chunk(self, x):
        t = self.torch
        with t.inference_mode():
            e, _ = self.m(t.from_numpy(x.astype(np.float32)).unsqueeze(0).to(self.device))
            return t.log_softmax(e[0].float(), -1).cpu()

    def unit_tokens(self, unit, lang):
        r = self.ur.romanize_string(unit).lower()
        return [self.vocab[c] for c in r if c in self.vocab and c != "-"]


class Dolphin(CTCBase):
    """Dolphin (DataoceanAI) CTC branch, official `dataoceanai-dolphin` package; zh only (no English)."""

    def __init__(self, size="base", device="mps"):
        import torch
        import dolphin
        from dolphin.processor import extract_feats
        from dolphin.tokenizer import init_tokenizer
        self.name = f"dolphin_{size}"
        self.torch, self.device, self.extract_feats = torch, device, extract_feats
        # load on CPU, then move to MPS as float32 (the package's MPS path trips over float64 CMVN buffers)
        self.m = dolphin.load_model(size, model_dir=f"{AE}/models/dolphin/{size}", device="cpu")
        mdl = self.m.model if hasattr(self.m, "model") else self.m
        mdl.to(device=device, dtype=torch.float32).eval()
        self.tok = init_tokenizer(self.m.model_configs)
        self.tok._build_sp()
        self.st = self.tok.symbol_table
        self.blank = 0
        self.stride = 0.04
        self.sep_token = None

    def emissions_chunk(self, x):
        t = self.torch
        with t.inference_mode():
            b = self.extract_feats([t.from_numpy(x.astype(np.float32)).unsqueeze(0)], self.m.model_configs)
            f, fl = b["feats"].float().to(self.device), b["feats_lengths"].to(self.device)
            mdl = self.m.model if hasattr(self.m, "model") else self.m
            enc, _ = mdl._forward_encoder(f, fl)
            return mdl.ctc_logprobs(enc)[0].float().cpu()

    def unit_tokens(self, unit, lang):
        ids = []
        for ch in unit:
            if ch in self.st:
                ids.append(self.st[ch]); continue
            if "▁" + ch in self.st:
                ids.append(self.st["▁" + ch]); continue
            ps = [p for p in self.tok.sp.EncodeAsPieces(ch) if p != "▁"]
            ids.extend(self.st.get(p, -1) for p in ps)
        return ids


# ----------------------------------------------------------------------------------------- FunASR fa-zh
class FAZH:
    name = "fazh"

    def __init__(self, device="cpu"):
        from funasr import AutoModel
        self.m = AutoModel(model=hf_path("funasr/fa-zh"), device=device, disable_update=True,
                           disable_pbar=True, disable_log=True)

    def align(self, audio, units, lang):
        res = self.m.generate(input=(audio.astype(np.float32), " ".join(units)), data_type=("sound", "text"),
                              disable_pbar=True)
        ts = res[0]["timestamp"]
        toks = res[0]["text"].split()
        times = [(a / 1000.0, b / 1000.0) for a, b in ts]
        if len(times) == len(units):
            return times
        return map_by_text(units, toks, times)


# ----------------------------------------------------------------------------------------- stable-ts (Whisper)
class StableTS:
    name = "stable_turbo"

    def __init__(self, repo="mlx-community/whisper-large-v3-turbo"):
        import stable_whisper
        self.m = stable_whisper.load_mlx_whisper(hf_path(repo))

    def align(self, audio, units, lang):
        text = " ".join(units) if lang == "en" else "".join(units)
        r = self.m.align(audio.astype(np.float32), text, language=lang, verbose=None)
        if r is None:
            raise RuntimeError("stable-ts returned None")
        words = r.all_words()
        if lang == "en":
            toks = ["".join(ch for ch in w.word if ch.isalnum() or ch == "'") for w in words]
            return map_by_text(units, toks, [(w.start, w.end) for w in words])
        # zh: words may span several characters; spread each word's span evenly over its characters
        chars, times = [], []
        for w in words:
            cs = [c for c in w.word if is_cjk(c)]
            if not cs:
                continue
            step = (w.end - w.start) / len(cs)
            for k, c in enumerate(cs):
                chars.append(c); times.append((w.start + k * step, w.start + (k + 1) * step))
        return map_by_text(units, chars, times)


# ----------------------------------------------------------------------------------------- Apple SpeechTranscriber
class AppleST:
    """macOS 26+ SpeechTranscriber (system model, zero download) + text alignment to the known lyrics:
    transcript tokens are matched to reference units (zh via toneless pinyin, en via lowercase words);
    unmatched units are interpolated between matched anchors."""
    name = "apple_st"
    BIN = f"{AE}/scripts/swift/st_server"

    def __init__(self):
        import subprocess
        import tempfile
        self.p = subprocess.Popen([self.BIN], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, bufsize=1)
        self.tmp = tempfile.mkdtemp(dir=f"{AE}/work")
        from pypinyin import lazy_pinyin
        self.py = lazy_pinyin

    def _transcribe(self, audio, locale):
        import json
        import soundfile as sf
        path = f"{self.tmp}/w.wav"
        sf.write(path, audio.astype(np.float32), SR, subtype="FLOAT")
        self.p.stdin.write(json.dumps(dict(wav=path, locale=locale)) + "\n"); self.p.stdin.flush()
        r = json.loads(self.p.stdout.readline())
        if r["err"]:
            raise RuntimeError(r["err"][:120])
        return r["runs"]

    def align(self, audio, units, lang):
        import difflib
        runs = self._transcribe(audio, "zh-CN" if lang == "zh" else "en-US")
        toks, times = [], []
        for text, s, e in runs:
            if lang == "zh":
                cs = [c for c in text if is_cjk(c)]
                for k, c in enumerate(cs):
                    step = (e - s) / len(cs)
                    toks.append(c); times.append((s + k * step, s + (k + 1) * step))
            else:
                ws = ["".join(ch for ch in w.lower() if ch.isalnum() or ch == "'") for w in text.split()]
                ws = [w for w in ws if w]
                for k, w in enumerate(ws):
                    step = (e - s) / len(ws)
                    toks.append(w); times.append((s + k * step, s + (k + 1) * step))
        if lang == "zh":
            a = self.py(units); b = self.py(toks) if toks else []
        else:
            a = [u.lower() for u in units]; b = toks
        res = [None] * len(units)
        sm = difflib.SequenceMatcher(a=a, b=b, autojunk=False)
        for blk in sm.get_matching_blocks():
            for k in range(blk.size):
                res[blk.a + k] = times[blk.b + k]
        anchors = [i for i, r in enumerate(res) if r is not None]
        if not anchors:
            raise RuntimeError("no transcript token matched the lyrics")
        on = np.array([res[i][0] for i in anchors]); idx = np.array(anchors, dtype=float)
        out = []
        for i in range(len(units)):
            if res[i] is not None:
                out.append(res[i]); continue
            if i < anchors[0]:
                s = max(0.0, on[0] - 0.3 * (anchors[0] - i))
            elif i > anchors[-1]:
                s = on[-1] + 0.3 * (i - anchors[-1])
            else:
                s = float(np.interp(i, idx, on))
            out.append((s, s + 0.2))
        return out


# ----------------------------------------------------------------------------------------- energy-VAD trimming wrapper
class VADTrim:
    """Trim the window to the span of vocal activity before aligning (only meaningful on separated vocals).
    Activity = 20 ms RMS above max(-50 dBFS, window peak - 35 dB); keep 0.15 s margin on both sides."""

    def __init__(self, inner, name):
        self.inner, self.name = inner, name

    def align(self, audio, units, lang):
        hop = int(0.02 * SR)
        n = len(audio) // hop
        if n < 10:
            return self.inner.align(audio, units, lang)
        fr = audio[: n * hop].reshape(n, hop)
        db = 10 * np.log10(np.mean(fr ** 2, axis=1) + 1e-10)
        db = np.convolve(db, np.ones(5) / 5, mode="same")
        act = np.where(db > max(-50.0, db.max() - 35.0))[0]
        if len(act) == 0:
            return self.inner.align(audio, units, lang)
        a = max(0, act[0] * hop - int(0.15 * SR))
        b = min(len(audio), (act[-1] + 1) * hop + int(0.15 * SR))
        if (b - a) < 0.5 * SR:
            a, b = 0, len(audio)
        r = self.inner.align(audio[a:b], units, lang)
        off = a / SR
        return [None if x is None else (x[0] + off, x[1] + off) for x in r]


def build(name):
    if name.endswith("_vad"):
        return VADTrim(build(name[:-4]), name)
    if name == "qwen3_pt":
        return Qwen3PT()
    if name == "qwen3_pt_fp32cpu":
        a = Qwen3PT(device="cpu", dtype="fp32"); a.name = name; return a
    if name.startswith("qwen3_mlx"):
        bits = name[len("qwen3_mlx"):]
        return Qwen3MLX(f"mlx-community/Qwen3-ForcedAligner-0.6B-{bits}bit")
    if name == "w2v_en_base":
        return W2V2Torchaudio()
    if name == "w2v_en_large":
        return W2V2HF("facebook/wav2vec2-large-960h-lv60-self", name)
    if name == "w2v_zh":
        return W2V2HF("jonatasgrosman/wav2vec2-large-xlsr-53-chinese-zh-cn", name)
    if name == "mms_fa":
        return MMSFA()
    if name.startswith("dolphin_"):
        return Dolphin(name.split("_", 1)[1])
    if name == "fazh":
        return FAZH()
    if name == "stable_turbo":
        return StableTS()
    if name == "apple_st":
        return AppleST()
    raise ValueError(name)
