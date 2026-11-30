"""Sequential model downloads from official hubs only (HF / ModelScope / pytorch.org)."""
import sys, time, traceback
from huggingface_hub import snapshot_download
HF = [
    ("Qwen/Qwen3-ForcedAligner-0.6B", None),
    ("jonatasgrosman/wav2vec2-large-xlsr-53-chinese-zh-cn", ["*.json", "*.txt", "pytorch_model.bin", "*.md"]),
    ("facebook/wav2vec2-large-960h-lv60-self", ["*.json", "*.txt", "pytorch_model.bin", "*.md"]),
    ("funasr/fa-zh", None),
]
for repo, pats in HF:
    for k in range(5):
        try:
            p = snapshot_download(repo, allow_patterns=pats)
            print("OK", repo, p, flush=True); break
        except Exception as e:
            print("RETRY", repo, k, repr(e)[:200], flush=True); time.sleep(15)
    else:
        print("FAIL", repo, flush=True)
import torchaudio
for name in ["WAV2VEC2_ASR_BASE_960H", "MMS_FA"]:
    try:
        b = getattr(torchaudio.pipelines, name); m = b.get_model(); print("OK", name, flush=True); del m
    except Exception:
        print("FAIL", name, traceback.format_exc()[-300:], flush=True)
print("ALLDONE", flush=True)
