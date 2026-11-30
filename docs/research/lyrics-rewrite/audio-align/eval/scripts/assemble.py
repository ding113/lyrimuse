"""Assemble docs/research/lyrics-rewrite/audio-align/eval-results.md from report/part_*.md + results/*.csv.
<!--T:<header>--> placeholders take the table under that '#### ' header in results/tables.md;
{{KEY}} placeholders are filled from the CSVs below."""
import json
import os
import re
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import numpy as np
import pandas as pd

from common import AE

RES, REP = f"{AE}/results", f"{AE}/report"
OUT = "/Users/ding/Github/lyrimuse/docs/research/lyrics-rewrite/audio-align/eval-results.md"
S = {l: pd.read_csv(f"{RES}/summary_{l}.csv") for l in ["en", "zh", "zhgt"]}
RT = {l: pd.read_csv(f"{RES}/rt_summary_{l}.csv") for l in ["en", "zh"] if os.path.exists(f"{RES}/rt_summary_{l}.csv")}
F = {l: pd.read_csv(f"{RES}/failure_{l}.csv") for l in ["en", "zh"] if os.path.exists(f"{RES}/failure_{l}.csv")}


def g(lang, model, cond, proto, col):
    d = S[lang]
    r = d[(d.model == model) & (d.cond == cond) & (d.proto == proto)]
    return None if r.empty else float(r.iloc[0][col])


def pct(x):
    return "–" if x is None or np.isnan(x) else f"{100 * x:.1f}%"


def sec(x, p=3):
    return "–" if x is None or np.isnan(x) else f"{x:.{p}f} s"


def pin(lang, model, cond):
    d = F[lang]
    vals = []
    for pr in ["SEG", "LW", "RT"]:
        r = d[(d.model == model) & (d.cond == cond) & (d.proto == pr)]
        vals.append("–" if r.empty else f"{100 * r.iloc[0].pinned:.0f}%")
    return " / ".join(vals)


def rtv(lang, model, cond, col):
    d = RT[lang]
    r = d[(d.model == model) & (d.cond == cond)]
    return None if r.empty else float(r.iloc[0][col])


def timing_lat(lang, model):
    p = f"{RES}/raw_timing/{lang}/{model}/htdemucs_ft_RT.jsonl"
    if not os.path.exists(p):
        return None
    return float(np.median([json.loads(l)["secs"] for l in open(p)]))


qen = "qwen3_pt" if g("en", "qwen3_pt", "mdx", "SEG", "pco03") is not None else "qwen3_mlx4"
V = {
    "EN_BEST_SEG": f"{pct(g('en', 'w2v_en_large', 'mdx', 'SEG', 'pco03'))}（MAE {sec(g('en', 'w2v_en_large', 'mdx', 'SEG', 'mae'))}，中位 {sec(g('en', 'w2v_en_large', 'mdx', 'SEG', 'medae'))}）",
    "EN_BEST_FS": f"≤0.3 s 命中 {pct(g('en', 'w2v_en_large', 'mdx', 'FS', 'pco03'))}、中位误差 {sec(g('en', 'w2v_en_large', 'mdx', 'FS', 'medae'))}",
    "ZH_BEST_SEG_MIX": pct(g("zh", "dolphin_base", "mix", "SEG", "pco03")),
    "ZH_BEST_SEG_MDX": pct(g("zh", "dolphin_base", "mdx", "SEG", "pco03")),
    "ZH_FS_MAE": f"{sec(g('zh', 'dolphin_base', 'mdx', 'FS', 'mae'))}（MDX 分离）/ {sec(g('zh', 'dolphin_base', 'mix', 'FS', 'mae'))}（原混音）",
    "ZHGT_BEST": f"{pct(g('zhgt', 'dolphin_base', 'clean', 'SEG', 'pco03'))}",
    "EN_QWEN_SEG": pct(g("en", qen, "mdx", "SEG", "pco03")),
    "ZH_QWEN_SEG": pct(g("zh", "qwen3_pt", "mdx", "SEG", "pco03")),
    "EN_MIX_SEG": pct(g("en", "w2v_en_large", "mix", "SEG", "pco03")),
    "EN_MDX_SEG": pct(g("en", "w2v_en_large", "mdx", "SEG", "pco03")),
    "SEP_COMPARE": f"wav2vec2-large {pct(g('en', 'w2v_en_large', 'mdx', 'SEG', 'pco03'))}（MDX）对 {pct(g('en', 'w2v_en_large', 'htdemucs_ft', 'SEG', 'pco03'))}（htdemucs_ft）；普通话 Dolphin base {pct(g('zh', 'dolphin_base', 'mdx', 'SEG', 'pco03'))} 对 {pct(g('zh', 'dolphin_base', 'htdemucs_ft', 'SEG', 'pco03'))}",
    "RT_ZH_OFF": sec(rtv("zh", "dolphin_base", "mdx", "off3"), 2),
    "RT_ZH_OK": pct(rtv("zh", "dolphin_base", "mdx", "off3_ok")),
    "RT_EN_OFF": sec(rtv("en", "w2v_en_large", "mdx", "off3"), 2),
    "RT_EN_OK": pct(rtv("en", "w2v_en_large", "mdx", "off3_ok")),
    "ZH_WANG_CMP": f"{sec(g('zh', 'dolphin_base', 'mdx', 'FS', 'mae'), 4)} / {sec(g('zh', 'dolphin_base', 'htdemucs_ft', 'FS', 'mae'), 4)} / {sec(g('zh', 'dolphin_base', 'mix', 'FS', 'mae'), 4)}",
    "Q_FIRST_REST": "–",
    "VAD_BEFORE": pct(g("en", qen, "mdx", "SEG", "pco03")),
    "VAD_AFTER": pct(g("en", "qwen3_pt_vad", "mdx", "SEG", "pco03")),
    "LW_SEG_LINE": f"单行窗口 {pct(g('en', 'w2v_en_large', 'mdx', 'LW', 'line_pco03'))}，多行分段 {pct(g('en', 'w2v_en_large', 'mdx', 'SEG', 'line_pco03'))}",
}
if "en" in F:
    r = F["en"][(F["en"].model == qen) & (F["en"].cond == "mdx") & (F["en"].proto == "LW")]
    if not r.empty:
        V["Q_FIRST_REST"] = f"{r.iloc[0].first_mae:.2f} s，其余词是 {r.iloc[0].rest_mae:.2f} s"
    V["PIN_EN_Q_MDX"], V["PIN_EN_Q_MIX"] = pin("en", qen, "mdx"), pin("en", qen, "mix")
    V["PIN_ZH_Q_MDX"], V["PIN_ZH_Q_MIX"] = pin("zh", "qwen3_pt", "mdx"), pin("zh", "qwen3_pt", "mix")
    fe, fz = F["en"], F["zh"]
    ce = lambda c: fe[(fe.model == "w2v_en_large") & (fe.cond == c) & (fe.proto == "SEG")].pinned.iloc[0]
    cz = lambda c: fz[(fz.model == "dolphin_base") & (fz.cond == c) & (fz.proto == "SEG")].pinned.iloc[0]
    V["PIN_CTC_MDX"] = f"{100 * ce('mdx'):.0f}% / {100 * cz('mdx'):.0f}%"
    V["PIN_CTC_MIX"] = f"{100 * ce('mix'):.0f}% / {100 * cz('mix'):.0f}%"
lat_zh, lat_en = timing_lat("zh", "dolphin_base"), timing_lat("en", "w2v_en_large")
V["RT_LAT"] = f"Dolphin base {sec(lat_zh, 3)}，wav2vec2-large {sec(lat_en, 3)}" if lat_zh else "见 §5"
p = f"{RES}/sep_times_isolated.csv"
if os.path.exists(p):
    D = pd.read_csv(p)
    r = {s: d.sep_s.sum() / d.dur_s.sum() for s, d in D.groupby("sep")}
    V["SEP_RTF"] = f"{r.get('mdx', float('nan')):.3f} 对 {r.get('htdemucs_ft', float('nan')):.3f}"
else:
    V["SEP_RTF"] = "见 §5"
p = f"{RES}/sep_window_latency.csv"
if os.path.exists(p):
    W = {l.split(",")[0]: l.strip().split(",") for l in open(p) if l.strip()}
    V["SEP_WIN"] = f"{float(W['mdx'][1]):.2f} s 对 {float(W['htdemucs_ft'][1]):.2f} s" if "mdx" in W and "htdemucs_ft" in W else "见 §5"
    V["SEP_WIN_DETAIL"] = "；".join(f"{k}：中位 {float(v[1]):.3f} s，p95 {float(v[2]):.3f} s" for k, v in W.items())
else:
    V["SEP_WIN"] = V["SEP_WIN_DETAIL"] = "见 §5"
names = {"w2v_en_large": "wav2vec2-large-960h-lv60-self", "w2v_en_base": "wav2vec2-base-960h", "w2v_zh": "wav2vec2-xlsr-53-zh-cn",
         "dolphin_base": "Dolphin base", "dolphin_small": "Dolphin small", "mms_fa": "MMS_FA", "qwen3_pt": "Qwen3-FA（PyTorch）",
         "qwen3_mlx4": "Qwen3-FA（MLX 4-bit）", "stable_turbo": "stable-ts + Whisper turbo", "fazh": "FunASR fa-zh",
         "apple_st": "Apple SpeechTranscriber"}
rows = []
for m, n in names.items():
    b = [g("en", m, "mdx", "SEG", "bias"), g("zh", m, "mdx", "SEG", "bias"), g("zhgt", m, "clean", "SEG", "bias")]
    rows.append(f"| {n} | " + " | ".join("–" if x is None or np.isnan(x) else f"{1000 * x:+.0f} ms" for x in b) + " |")
V["BIAS_ROWS"] = "\n".join(rows)

# tables from tables.md, keyed by header line
T, cur = {}, None
for line in open(f"{RES}/tables.md", encoding="utf-8"):
    if line.startswith("#### "):
        cur = line[5:].strip(); T[cur] = []
    elif cur is not None:
        T[cur].append(line.rstrip("\n"))


def table(key):
    for k, v in T.items():
        if k.startswith(key):
            body = "\n".join(v).strip()
            return f"**{k}**\n\n{body}"
    return f"（缺表：{key}）"


parts = ["part_head", "part_setup", "part_results", "part_runtime", "part_rt", "part_fail", "part_rec", "part_swift", "part_tail"]
doc = "\n\n".join(open(f"{REP}/{p}.md", encoding="utf-8").read().strip() for p in parts if os.path.exists(f"{REP}/{p}.md"))
doc = re.sub(r"<!--T:(.*?)-->", lambda m: table(m.group(1)), doc)
missing = sorted(set(re.findall(r"\{\{(\w+)\}\}", doc)) - set(V))
doc = re.sub(r"\{\{(\w+)\}\}", lambda m: V.get(m.group(1), "{{" + m.group(1) + "}}"), doc)
open(OUT, "w", encoding="utf-8").write(doc + "\n")
print("wrote", OUT, len(doc), "chars; unresolved:", missing)
