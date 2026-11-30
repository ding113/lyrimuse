"""PyTorch reference models (fp32, CPU) and the wrappers that are traced for Core ML.

Each loader reproduces how the benchmark (docs/research/lyrics-rewrite/audio-align/eval/scripts/aligners.py,
separate.py) built the model, but with torch.load(weights_only=True) and without importing any download.
"""
import importlib.util
import math
import os
import sys
import types

import numpy as np
import torch
import torch.nn.functional as F
from torch import nn

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from aa_common import model_file  # noqa: E402


# ----------------------------------------------------------------------------------------------- MDX Voc_FT
class OnnxMDX(nn.Module):
    """The UVR ONNX graph re-expressed as torch ops (8 op types). Weights come from the ONNX initializers;
    the ONNX file is parsed as data, no ONNX code is run."""
    OPS = {"Conv", "ConvTranspose", "BatchNormalization", "Relu", "Add", "Mul", "MatMul", "Transpose"}

    def __init__(self, onnx_path):
        super().__init__()
        import onnx
        from onnx import helper, numpy_helper
        m = onnx.load(onnx_path)
        g = m.graph
        self._p = {}
        for i, t in enumerate(g.initializer):
            name = f"w{i}"
            self.register_buffer(name, torch.from_numpy(numpy_helper.to_array(t).astype(np.float32).copy()))
            self._p[t.name] = name
        self.nodes = []
        for n in g.node:
            if n.op_type not in self.OPS:
                raise NotImplementedError(n.op_type)
            at = {a.name: helper.get_attribute_value(a) for a in n.attribute}
            self.nodes.append((n.op_type, list(n.input), list(n.output), at))
        self.inp, self.outp = g.input[0].name, g.output[0].name

    def forward(self, x):
        env = {self.inp: x}

        def get(k):
            return getattr(self, self._p[k]) if k in self._p else env[k]

        for op, ins, outs, at in self.nodes:
            a = [get(k) for k in ins if k]
            if op == "Conv":
                p = at.get("pads", [0, 0, 0, 0])
                assert p[0] == p[2] and p[1] == p[3]
                y = F.conv2d(a[0], a[1], a[2] if len(a) > 2 else None, stride=tuple(at.get("strides", [1, 1])),
                             padding=(p[0], p[1]), dilation=tuple(at.get("dilations", [1, 1])), groups=at.get("group", 1))
            elif op == "ConvTranspose":
                p = at.get("pads", [0, 0, 0, 0])
                y = F.conv_transpose2d(a[0], a[1], a[2] if len(a) > 2 else None, stride=tuple(at["strides"]),
                                       padding=(p[0], p[1]), output_padding=tuple(at.get("output_padding", [0, 0])),
                                       groups=at.get("group", 1), dilation=tuple(at.get("dilations", [1, 1])))
            elif op == "BatchNormalization":   # inputs: X, scale, bias, mean, var
                y = F.batch_norm(a[0], a[3], a[4], a[1], a[2], training=False, eps=at.get("epsilon", 1e-5))
            elif op == "Relu":
                y = F.relu(a[0])
            elif op == "Add":
                y = a[0] + a[1]
            elif op == "Mul":
                y = a[0] * a[1]
            elif op == "MatMul":
                y = torch.matmul(a[0], a[1])
            else:  # Transpose
                y = a[0].permute(*at["perm"])
            env[outs[0]] = y
        return env[self.outp]


def load_mdx():
    return OnnxMDX(model_file("mdx-voc-ft", "UVR-MDX-NET-Voc_FT.onnx")).eval()


def ort_mdx_session(threads=0):
    import onnxruntime as ort
    so = ort.SessionOptions()
    so.log_severity_level = 3
    if threads:
        so.intra_op_num_threads = threads
    return ort.InferenceSession(model_file("mdx-voc-ft", "UVR-MDX-NET-Voc_FT.onnx"), sess_options=so,
                                providers=["CPUExecutionProvider"])


# ----------------------------------------------------------------------------------------------- wav2vec2-large (HF)
def _drop_weight_norm(conv):
    if hasattr(conv, "parametrizations") and "weight" in conv.parametrizations:
        torch.nn.utils.parametrize.remove_parametrizations(conv, "weight", leave_parametrized=True)
    elif hasattr(conv, "weight_g"):
        torch.nn.utils.remove_weight_norm(conv)


class W2VLargeCTC(nn.Module):
    """input `audio` [1, N] (already zero-mean/unit-variance normalised) -> log-probs [1, T, 32]."""

    def __init__(self, hf):
        super().__init__()
        self.m = hf

    def forward(self, audio):
        return torch.log_softmax(self.m(audio).logits, dim=-1)


def load_w2v_large():
    from transformers import Wav2Vec2ForCTC
    d = os.path.dirname(model_file("wav2vec2-large-960h-lv60-self", "pytorch_model.bin"))
    hf = Wav2Vec2ForCTC.from_pretrained(d, attn_implementation="eager").eval()
    _drop_weight_norm(hf.wav2vec2.encoder.pos_conv_embed.conv)
    return W2VLargeCTC(hf).eval()


def w2v_large_vocab():
    import json
    v = json.load(open(model_file("wav2vec2-large-960h-lv60-self", "vocab.json"), encoding="utf-8"))
    toks = [None] * len(v)
    for k, i in v.items():
        toks[i] = k
    return toks


# ----------------------------------------------------------------------------------------------- wav2vec2-base (torchaudio)
class W2VBaseCTC(nn.Module):
    """input `audio` [1, N] raw waveform (no normalisation) -> log-probs [1, T, 29]."""

    def __init__(self, m):
        super().__init__()
        self.m = m

    def forward(self, audio):
        e, _ = self.m(audio)
        return torch.log_softmax(e, dim=-1)


def load_w2v_base():
    import torchaudio
    from torchaudio.models import wav2vec2_model
    b = torchaudio.pipelines.WAV2VEC2_ASR_BASE_960H
    m = wav2vec2_model(**b._params)
    sd = torch.load(model_file("wav2vec2-base-960h", "wav2vec2_fairseq_base_ls960_asr_ls960.pth"),
                    map_location="cpu", weights_only=True)
    for key in ("aux.weight", "aux.bias"):           # torchaudio pipelines._wav2vec2.utils._remove_aux_axes
        mat = sd[key]
        sd[key] = torch.stack([mat[i] for i in range(mat.size(0)) if i not in b._remove_aux_axis])
    m.load_state_dict(sd)
    m.eval()
    assert not b._normalize_waveform
    _drop_weight_norm(m.encoder.transformer.pos_conv_embed.conv)
    return W2VBaseCTC(m).eval(), list(b.get_labels())


# ----------------------------------------------------------------------------------------------- Dolphin base (CTC branch)
def _import_dolphin_model():
    """Import dolphin/model.py without running dolphin/__init__.py (which pulls in modelscope/funasr)."""
    if "dolphin.model" in sys.modules:
        return sys.modules["dolphin.model"]
    spec = importlib.util.find_spec("dolphin")
    pkg = types.ModuleType("dolphin")
    pkg.__path__ = list(spec.submodule_search_locations)
    sys.modules["dolphin"] = pkg
    import dolphin.model as dm
    return dm


def _convert_v1_state_dict(sd):
    """dolphin/transcribe.py convert_v1_state_dict (copied: transcribe.py is not imported)."""
    d_model = sd["decoder.output_layer.weight"].size(-1)
    pe = torch.zeros(5000, d_model)
    position = torch.arange(0, 5000, dtype=torch.float32).unsqueeze(1)
    div_term = torch.exp(torch.arange(0, d_model, 2, dtype=torch.float32) * -(math.log(10000.0) / d_model))
    pe[:, 0::2] = torch.sin(position * div_term)
    pe[:, 1::2] = torch.cos(position * div_term)
    sd["encoder.global_cmvn.mean"] = sd.pop("normalize.mean")
    sd["encoder.global_cmvn.std"] = sd.pop("normalize.std")
    sd["decoder.embed.1.pe"] = pe.unsqueeze(0)
    sd.pop("frontend.logmel.melmat", None)
    return sd


def load_dolphin_asr():
    """dolphin.load_model('base', device='cpu') followed by .float(), as the benchmark did."""
    import yaml
    dm = _import_dolphin_model()
    mid = "dolphin-base-ctc"
    with open(model_file(mid, "train.yaml")) as f:
        configs = yaml.load(f, Loader=yaml.SafeLoader)
    configs["cmvn_conf"]["cmvn_file"] = model_file(mid, "feats_stats.npz")
    configs["tokenizer_conf"]["symbol_table_path"] = model_file(mid, "units.txt")
    configs["tokenizer_conf"]["bpe_path"] = model_file(mid, "bpe.model")
    asr = dm.init_speech_model(configs)
    sd = torch.load(model_file(mid, "base.pt"), map_location="cpu", weights_only=True)
    if "normalize.mean" in sd:
        sd = _convert_v1_state_dict(sd)
    sd = {k: v for k, v in sd.items() if not k.startswith("context_module.")}
    asr.load_state_dict(sd)
    asr.eval()
    eps = float(configs.get("layer_norm_eps", 1e-5))     # load_model sets every LayerNorm eps from the config
    for mod in asr.modules():
        if isinstance(mod, nn.LayerNorm):
            mod.eps = eps
    return asr.to(torch.float32), configs


def dolphin_reference_logprobs(asr, fbank):
    """The benchmark path: asr._forward_encoder + ctc_logprobs on raw log-mel [1, T, 80]."""
    with torch.inference_mode():
        f = torch.from_numpy(np.ascontiguousarray(fbank, dtype=np.float32))
        fl = torch.tensor([f.shape[1]], dtype=torch.long)
        enc, _ = asr._forward_encoder(f.clone(), fl)
        return asr.ctc_logprobs(enc)[0].float().numpy()


def _rel_shift_traceable(self, x, zero_triu: bool = False):
    """dolphin RelPositionMultiHeadedAttention.rel_shift with view_as(x) written as reshape(x.size()); same math."""
    b, h, t1, t2 = x.size()
    zero_pad = torch.zeros((b, h, t1, 1), device=x.device, dtype=x.dtype)
    x_padded = torch.cat([zero_pad, x], dim=-1).view(b, h, t2 + 1, t1)
    return x_padded[:, :, 1:].reshape(b, h, t1, t2)[:, :, :, : t2 // 2 + 1]


class DolphinCTC(nn.Module):
    """input `fbank` [1, T_in, 80] raw log-mel -> log-probs [1, T, 40002].
    Same math as asr._forward_encoder (full attention, no padding mask) + ctc_logprobs, written so that
    torch.jit.trace keeps the time axis symbolic. GlobalMVN is part of the graph."""

    def __init__(self, asr, max_frames_out=1024):
        super().__init__()
        import copy
        enc = copy.deepcopy(asr.encoder)                # the reference `asr` keeps the original code path
        for layer in enc.encoders:                      # coremltools has no converter for aten::view_as
            layer.attn.rel_shift = types.MethodType(_rel_shift_traceable, layer.attn)
        self.register_buffer("mvn_mean", enc.global_cmvn.mean.detach().float().clone())
        self.register_buffer("mvn_std", enc.global_cmvn.std.detach().float().clone())
        self.conv = enc.embed.conv
        self.out = enc.embed.out
        pos = enc.embed.pos_enc
        self.xscale = pos.xscale
        c = pos.pe.size(1) // 2                       # relative positions -(L-1)..(L-1), centred at index c
        self.register_buffer("pe", pos.pe[:, c - (max_frames_out - 1): c + max_frames_out].detach().float().clone())
        self.pe_center = max_frames_out - 1
        self.layers = enc.encoders
        self.after_norm = enc.after_norm
        self.ctc_lo = asr.ctc.ctc_lo

    def forward(self, fbank):
        x = (fbank - self.mvn_mean) / self.mvn_std
        x = self.conv(x.unsqueeze(1))                 # [1, C, T, F']
        b, c, t, f = x.size()
        x = self.out(x.transpose(1, 2).contiguous().view(b, t, c * f))
        x = x * self.xscale
        pos_emb = self.pe[:, self.pe_center - t + 1: self.pe_center + t]
        fake = torch.ones((0, 0, 0), dtype=torch.bool)
        for layer in self.layers:
            x, _, _, _ = layer(x, fake, pos_emb, fake)
        x = self.after_norm(x)
        return torch.log_softmax(self.ctc_lo(x), dim=-1)


def load_dolphin():
    asr, configs = load_dolphin_asr()
    return DolphinCTC(asr).eval(), asr, configs


def dolphin_symtab():
    toks = []
    with open(model_file("dolphin-base-ctc", "units.txt"), encoding="utf-8") as f:
        for line in f:
            tok, i = line.rstrip("\n").rsplit(" ", 1)
            assert int(i) == len(toks)
            toks.append(tok)
    return toks
