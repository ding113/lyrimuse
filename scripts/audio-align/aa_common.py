"""Shared registry, paths and hashing for the audio-align Core ML pipeline.

Every downloaded file is pinned to an official URL and its sha256. Downloads land in
$AA_WORK/dl/<group>/ (one directory per source); nothing inside them is ever executed.
"""
import hashlib
import json
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
WORK = os.environ.get("AA_WORK", os.path.join(HERE, "work"))
DL = os.path.join(WORK, "dl")
OUT = os.path.join(WORK, "out")            # converted .mlpackage files, metadata drafts, test vectors
REPORTS = os.path.join(WORK, "reports")    # parity / benchmark JSON
APP_SUPPORT = os.path.expanduser("~/Library/Application Support/io.github.ding113.cantilena")
INSTALL_ROOT = os.path.join(APP_SUPPORT, "models", "audio-align")

SR_CTC = 16000
SR_SEP = 44100
BUCKET = 32000          # CTC forward passes are zero-padded to a multiple of 2 s (aligners.py BUCKET)
MAX_PASS = 544000       # one forward pass covers <= 34 s (30 s window + 2 x 2 s context)
CTC_BUCKETS = [BUCKET * k for k in range(1, MAX_PASS // BUCKET + 1)]   # 2 s .. 34 s, 17 shapes


def F(name, url, sha256, size=None):
    return dict(name=name, url=url, sha256=sha256, size_bytes=size)


HF_W2V = "https://huggingface.co/facebook/wav2vec2-large-960h-lv60-self/resolve/54074b1c16f4de6a5ad59affb4caa8f2ea03a119"
MS_DOLPHIN = "https://www.modelscope.cn/models/DataoceanAI/dolphin-base/resolve/1ca65615ad6a8354641eaf90995b6f70fd634a1b"
GH_RAW = "https://raw.githubusercontent.com"

LICENSE_SOURCES = {
    # UVR: the GUI repo README is the only live licence statement; its LICENSE file was deleted on 2022-12-19
    # (commit 63a4cb69); this is the last version of that file. The model repo (TRvlvr/model_repo) has no licence.
    "uvr-readme": F("README.md", f"{GH_RAW}/Anjok07/ultimatevocalremovergui/a5f88453bfb2b38b05a965bcf67727243e0cbf19/README.md",
                    "393f5bc0c5152607b1b21b518309a8844cc9c7c1bb6c35d17797315e04dd3834"),
    "uvr-license-2022": F("LICENSE", f"{GH_RAW}/Anjok07/ultimatevocalremovergui/ca61edf1c0766267d5498f9a5bc704f19e394478/LICENSE",
                          "33337ea3a00d1fbec48b4569db8c0da4b2d1d4b6de3acdd01ca8e011b0ec41ff"),
    "kuielab-mdx-net": F("LICENSE", f"{GH_RAW}/kuielab/mdx-net/bbd46dbf2ceb26c3fbfbe412b5159bce2366c9c0/LICENSE",
                         "2b60d95083e4339de80ef81c029149bf9ce4535ac55312b569392bcfef22782d"),
    "dolphin": F("LICENSE", f"{GH_RAW}/DataoceanAI/Dolphin/78ea615194777f91a3970ff010b5d678d0bbf5f0/LICENSE",
                 "252bff52e32f4339afca6e035776043cb96cb611cd02f42eafa6758990cf4c71"),
    "fairseq": F("LICENSE", f"{GH_RAW}/facebookresearch/fairseq/3d262bb25690e4eb2e7d3c1309b1e9c406ca4b99/LICENSE",
                 "52412d7bc7ce4157ea628bbaacb8829e0a9cb3c58f57f99176126bc8cf2bfc85"),
    "torchaudio": F("LICENSE", f"{GH_RAW}/pytorch/audio/efaadd2ab0a31d871c9bb6b05262e302d07d4fe8/LICENSE",
                    "93a58861a858cc108e6b6b833e08e76e8b2a66339e4a8007c8a5a8c1ff9c40d6"),
    "apache-2.0": F("LICENSE-2.0.txt", "https://www.apache.org/licenses/LICENSE-2.0.txt",
                    "cfc7749b96f63bd31c3c42b5c471bf756814053e847c10f3eb003417bc523d30"),
}

REGISTRY = {
    "mdx-voc-ft": dict(
        kind="separator", name="UVR MDX-Net Voc_FT (vocal separation)", languages=[], languages_evaluated=[],
        sample_rate=SR_SEP, channels=2,
        source=dict(url="https://github.com/TRvlvr/model_repo/releases/tag/all_public_uvr_models",
                    revision="GitHub release 'all_public_uvr_models' (asset uploaded 2023-06-22)",
                    uvr_model_hash="77d07b2667ddf05b9e3175941b4454a0",
                    uvr_model_data={"compensate": 1.021, "mdx_dim_f_set": 3072, "mdx_dim_t_set": 8,
                                    "mdx_n_fft_scale_set": 7680, "primary_stem": "Vocals"},
                    reference_runtime="audio-separator 0.48.0 (ONNX Runtime)"),
        files=[F("UVR-MDX-NET-Voc_FT.onnx",
                 "https://github.com/TRvlvr/model_repo/releases/download/all_public_uvr_models/UVR-MDX-NET-Voc_FT.onnx",
                 "534b2070fcc7df514b13ef660dc8cbb328679c2374d04354a5c42bb14ecce111", 66762490)],
        licenses=["uvr-readme", "uvr-license-2022", "kuielab-mdx-net"],
        spdx="MIT"),
    "wav2vec2-large-960h-lv60-self": dict(
        kind="ctc", name="wav2vec2-large-960h-lv60-self (English CTC)", languages=["en"], languages_evaluated=["en"],
        sample_rate=SR_CTC, channels=1,
        source=dict(url="https://huggingface.co/facebook/wav2vec2-large-960h-lv60-self",
                    revision="54074b1c16f4de6a5ad59affb4caa8f2ea03a119", reference_runtime="transformers 4.57.6"),
        files=[F("pytorch_model.bin", f"{HF_W2V}/pytorch_model.bin",
                 "00b604cf4d28e86559e8adaeb3a186daa89dc37f5ab216771a0a15a26db0de9f", 1262055246),
               F("config.json", f"{HF_W2V}/config.json", "bcb82b508db66c6772b34a978bcc6a411f9ea99c33cd9dee337119b5f6ddb797", 1606),
               F("vocab.json", f"{HF_W2V}/vocab.json", "19727f8944fe6459fc3f240ae2c198395b740f6a029bd23e06656266b83bcf64", 291),
               F("preprocessor_config.json", f"{HF_W2V}/preprocessor_config.json",
                 "c403ce09975b90dff0dd8302c42d422e9de1f166cd7772df23490069893cb0cf", 158),
               F("README.md", f"{HF_W2V}/README.md", "c84b90c84e32773d67536fdd93ad4e0fd27a662e024c698bc62a66f0bae3c342", 4471)],
        licenses=["apache-2.0"], spdx="Apache-2.0"),
    "wav2vec2-base-960h": dict(
        kind="ctc", name="wav2vec2-base-960h (English CTC, torchaudio WAV2VEC2_ASR_BASE_960H)", languages=["en"],
        languages_evaluated=["en"], sample_rate=SR_CTC, channels=1,
        source=dict(url="https://pytorch.org/audio/2.7.0/generated/torchaudio.pipelines.WAV2VEC2_ASR_BASE_960H.html",
                    revision="download.pytorch.org object, Last-Modified 2021-10-15 (fairseq wav2vec2 base 960h)",
                    reference_runtime="torchaudio 2.7.0 pipelines.WAV2VEC2_ASR_BASE_960H"),
        files=[F("wav2vec2_fairseq_base_ls960_asr_ls960.pth",
                 "https://download.pytorch.org/torchaudio/models/wav2vec2_fairseq_base_ls960_asr_ls960.pth",
                 "488fd4f16de84438ffc945334278c1b9fb9b7159a806c1080b16111a958c945d", 377664473)],
        licenses=["fairseq", "torchaudio"], spdx="MIT"),
    "dolphin-base-ctc": dict(
        kind="ctc", name="Dolphin base, CTC branch (DataoceanAI)", languages=["zh", "yue", "ja", "ko"],
        languages_evaluated=["zh"], sample_rate=SR_CTC, channels=1,
        source=dict(url="https://www.modelscope.cn/models/DataoceanAI/dolphin-base",
                    revision="1ca65615ad6a8354641eaf90995b6f70fd634a1b (tag v20260508)",
                    reference_runtime="dataoceanai-dolphin 20260513 (dolphin/model.py)",
                    official_sha256_registry="dolphin.model_registry.MODELS['base']"),
        files=[F("base.pt", f"{MS_DOLPHIN}/base.pt", "688f0cdb26da2684a4eec200a432091920287585e8e332507cbe9c1ab6d77401", 561091890),
               F("train.yaml", f"{MS_DOLPHIN}/train.yaml", "8f1ea59adf48e47696e0f71b8f421a8201b464644cdcce2eb4efbec8dd7e2c93", 2333),
               F("feats_stats.npz", f"{MS_DOLPHIN}/feats_stats.npz", "5a37d00c07d595dbc2479b31be42b3c75de422469a947ce4b7bda193c3b1de7f", 1402),
               F("units.txt", f"{MS_DOLPHIN}/units.txt", "c3788261a51df1899ea4b210b552cd42139204de72c0ad60f6cebb199078872e", 504662),
               F("bpe.model", f"{MS_DOLPHIN}/bpe.model", "4b9102181ef1a2a3c42ce8fbca8a545ea4a55bce47ba7a5222951ab5bb21bb3c", 854022),
               F("README.md", f"{MS_DOLPHIN}/README.md", "e711cf37cae84cf56379b4114717c30e1c2c6289b57fd86dd36f0777c7e19374", 3906)],
        licenses=["dolphin"], spdx="Apache-2.0"),
}

MODEL_IDS = list(REGISTRY)


def sha256_file(path, bufsize=1 << 20):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        while True:
            b = f.read(bufsize)
            if not b:
                break
            h.update(b)
    return h.hexdigest()


def tree_files(root):
    out = []
    for dp, dn, fn in os.walk(root):
        dn.sort()
        for n in sorted(fn):
            p = os.path.join(dp, n)
            out.append((os.path.relpath(p, root), p))
    return sorted(out)


def sha256_tree(root):
    """sha256 over `relpath\\0sha256(content)\\n` lines of every file, sorted by relative path."""
    h = hashlib.sha256()
    for rel, p in tree_files(root):
        h.update(f"{rel}\0{sha256_file(p)}\n".encode())
    return h.hexdigest()


def tree_size(root):
    return sum(os.path.getsize(p) for _, p in tree_files(root))


def dl_path(group, name):
    return os.path.join(DL, group, name)


def model_file(model_id, name):
    p = dl_path(model_id, name)
    if not os.path.exists(p):
        sys.exit(f"missing {p}: run fetch.py {model_id} first")
    return p


def write_json(path, obj):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8") as f:
        json.dump(obj, f, ensure_ascii=False, indent=1)
        f.write("\n")


def read_json(path):
    with open(path, encoding="utf-8") as f:
        return json.load(f)


def out_dir(model_id):
    d = os.path.join(OUT, model_id)
    os.makedirs(d, exist_ok=True)
    return d
