"""Build markdown tables from results/*.csv.  usage: make_tables.py  -> results/tables.md (+ rt_summary_<lang>.csv)"""
import glob
import os
import re
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import numpy as np
import pandas as pd

from common import AE

RES = f"{AE}/results"
NAMES = {
    "qwen3_pt": "Qwen3-FA 0.6B (PyTorch bf16, MPS)", "qwen3_mlx4": "Qwen3-FA 0.6B (MLX 4-bit)",
    "w2v_en_base": "wav2vec2-base-960h CTC", "w2v_en_large": "wav2vec2-large-960h-lv60-self CTC",
    "w2v_zh": "wav2vec2-xlsr-53-zh-cn CTC", "dolphin_base": "Dolphin base CTC", "dolphin_small": "Dolphin small CTC",
    "mms_fa": "MMS_FA CTC (NC)", "fazh": "FunASR fa-zh", "stable_turbo": "stable-ts + Whisper large-v3-turbo",
    "apple_st": "Apple SpeechTranscriber + text match", "text_prior": "(baseline) noisy LRC prior, no audio",
    "qwen3_pt_vad": "Qwen3-FA 0.6B + energy-VAD trim (PyTorch)", "qwen3_pt_fp32cpu": "Qwen3-FA 0.6B (PyTorch fp32, CPU; FS only)",
}
CONDS = ["mix", "mdx", "htdemucs_ft", "clean"]
CN = {"mix": "mix", "mdx": "MDX Voc_FT", "htdemucs_ft": "htdemucs_ft", "clean": "clean vocal", "-": "-"}


def f(x, p=2, pct=False):
    if x is None or (isinstance(x, float) and np.isnan(x)):
        return "–"
    return f"{100 * x:.1f}" if pct else f"{x:.{p}f}"


def async_tables(lang, out):
    S = pd.read_csv(f"{RES}/summary_{lang}.csv")
    for proto in ["SEG", "LW", "FS"]:
        d = S[S.proto == proto]
        if d.empty:
            continue
        out.append(f"\n#### {lang} · {proto}\n")
        out.append("| 模型 | 输入 | MAE s | MedAE s | ≤0.3 s % | ≤0.1 s % | >1 s % | 行首 MAE s | 行首 ≤0.3 s % | 任务失败 % | 整首崩溃 % |")
        out.append("|---|---|---|---|---|---|---|---|---|---|---|")
        d = d.assign(ci=d.cond.map(lambda c: CONDS.index(c) if c in CONDS else -1))
        for _, r in d.sort_values(["ci", "pco03"], ascending=[True, False]).iterrows():
            out.append(f"| {NAMES.get(r.model, r.model)} | {CN.get(r.cond, r.cond)} | {f(r.mae)} | {f(r.medae, 3)} | "
                       f"{f(r.pco03, pct=True)} | {f(r.pco01, pct=True)} | {f(r.gross1, pct=True)} | {f(r.line_mae)} | "
                       f"{f(r.line_pco03, pct=True)} | {f(r.task_fail_rate, pct=True)} | {f(r.get('song_catastrophic'), pct=True)} |")


def rt_tables(lang, out):
    p = f"{RES}/rt_{lang}.csv"
    if not os.path.exists(p):
        return
    D = pd.read_csv(p)
    rows = []
    for (m, c), g in D.groupby(["model", "cond"]):
        e = g.err.abs()
        n = len(g)
        off = {1: [], 3: [], 5: []}
        for sid, gs in g.groupby("sid"):
            gs = gs.sort_values("line")
            delta = gs.delta.iloc[0]
            o = (gs.est - gs.prior).values  # ~ -delta when the model is right
            for k in off:
                ok = o[:k][~np.isnan(o[:k])]
                off[k].append(abs(np.median(ok) + delta) if len(ok) else abs(delta))
        rows.append(dict(model=m, cond=c, windows=n, fail=g.fail.mean(), med=np.nanmedian(e),
                         p03=(e < 0.3).sum() / n, p05=(e < 0.5).sum() / n, p10=(e < 1.0).sum() / n,
                         off1=np.median(off[1]), off3=np.median(off[3]), off5=np.median(off[5]),
                         off3_ok=np.mean(np.array(off[3]) < 0.3), off5_ok=np.mean(np.array(off[5]) < 0.3),
                         lat_med=g.secs.median(), lat_p95=g.secs.quantile(0.95),
                         no_corr=np.median(np.abs(g.groupby("sid").delta.first()))))
    R = pd.DataFrame(rows)
    R.to_csv(f"{RES}/rt_summary_{lang}.csv", index=False, float_format="%.4f")
    out.append(f"\n#### {lang} · 实时窗口（10 s 窗，前 5 行；不校正时整体偏移中位 {R.no_corr.iloc[0]:.2f} s）\n")
    out.append("| 模型 | 输入 | 窗口数 | 失败 % | 行首误差中位 s | ≤0.3 s % | ≤0.5 s % | ≤1 s % | 偏移估计误差中位（1/3/5 行）s | 3 行后误差≤0.3 s 的歌 % | 5 行后 % | 每窗耗时 中位/p95 s |")
    out.append("|---|---|---|---|---|---|---|---|---|---|---|---|")
    R = R.assign(ci=R.cond.map(lambda c: CONDS.index(c)))
    for _, r in R.sort_values(["ci", "p03"], ascending=[True, False]).iterrows():
        out.append(f"| {NAMES.get(r.model, r.model)} | {CN[r.cond]} | {r.windows} | {f(r.fail, pct=True)} | {f(r.med, 3)} | "
                   f"{f(r.p03, pct=True)} | {f(r.p05, pct=True)} | {f(r.p10, pct=True)} | {f(r.off1)}/{f(r.off3)}/{f(r.off5)} | "
                   f"{f(r.off3_ok, pct=True)} | {f(r.off5_ok, pct=True)} | {f(r.lat_med, 3)}/{f(r.lat_p95, 3)} |")


def footprint(lang, model):
    vals = []
    for lg in glob.glob(f"{AE}/logs/runs/{lang}_{model}_*.log"):
        m = re.search(r"(\d+)\s+peak memory footprint", open(lg, errors="ignore").read())
        if m:
            vals.append(int(m.group(1)))
    return max(vals) / 2**30 if vals else None


def runtime_table(out):
    out.append("\n#### 运行时与内存（M3 Max；RTF = 计算时间 / 处理的音频时长，不含加载）\n")
    out.append("| 模型 | 语言 | RTF 整首(FS) | RTF 分段(SEG) | RTF 单行(LW) | 加载 s | 进程峰值内存 GB | 加速器峰值 GB |")
    out.append("|---|---|---|---|---|---|---|---|")
    for lang in ["en", "zh"]:
        p = f"{RES}/summary_{lang}.csv"
        if not os.path.exists(p):
            continue
        S = pd.read_csv(p)
        for m, g in S[S.model != "text_prior"].groupby("model"):
            r = {pr: g[g.proto == pr].rtf.median() for pr in ["FS", "SEG", "LW"]}
            fp = footprint(lang, m)
            out.append(f"| {NAMES.get(m, m)} | {lang} | {f(r['FS'], 4)} | {f(r['SEG'], 4)} | {f(r['LW'], 4)} | "
                       f"{f(g.load_s.max(), 1)} | {f(fp, 2)} | {f(g.accel_peak_mb.max() / 1024, 2)} |")


def sep_table(out):
    p = f"{RES}/sep_times.csv"
    if not os.path.exists(p):
        return
    D = pd.read_csv(p)
    out.append("\n#### 人声分离耗时\n")
    out.append("| 分离器 | 语言 | 首数 | 音频总长 min | 每首耗时 中位 s | RTF（总计算/总时长） | 加载 s |")
    out.append("|---|---|---|---|---|---|---|")
    for (sep, lang), g in D.groupby(["sep", "lang"]):
        out.append(f"| {sep} | {lang} | {len(g)} | {g.dur_s.sum() / 60:.1f} | {g.sep_s.median():.1f} | "
                   f"{g.sep_s.sum() / g.dur_s.sum():.3f} | {g.load_s.iloc[0]:.1f} |")


def timing_table(out):
    """Isolated timing pass (nothing else running): RT window latency and SEG RTF on htdemucs_ft vocals."""
    base = f"{AE}/results/raw_timing"
    if not os.path.isdir(base):
        return
    import json
    out.append("\n#### 单独计时（无并发；htdemucs_ft 人声；不含模型加载）\n")
    out.append("| 模型 | 语言 | RT 每窗（10 s）中位 s | RT p95 s | SEG RTF | 每段（≤25 s）中位 s | 加载 s | 进程峰值内存 GB | 加速器峰值 GB |")
    out.append("|---|---|---|---|---|---|---|---|---|")
    for lang in ["en", "zh"]:
        for d in sorted(glob.glob(f"{base}/{lang}/*")):
            m = os.path.basename(d)
            rt = [json.loads(l) for l in open(f"{d}/htdemucs_ft_RT.jsonl")] if os.path.exists(f"{d}/htdemucs_ft_RT.jsonl") else []
            sg = [json.loads(l) for l in open(f"{d}/htdemucs_ft_SEG.jsonl")] if os.path.exists(f"{d}/htdemucs_ft_SEG.jsonl") else []
            meta = json.load(open(f"{d}/meta.json")) if os.path.exists(f"{d}/meta.json") else {}
            fp = None
            for lg in glob.glob(f"{AE}/logs/timing/{lang}_{m}_*.log"):
                mm = re.search(r"(\d+)\s+peak memory footprint", open(lg, errors="ignore").read())
                if mm:
                    fp = int(mm.group(1)) / 2**30
            rts = [r["secs"] for r in rt]
            sgs = [r["secs"] for r in sg]
            sga = sum(r["t1"] - r["t0"] for r in sg)
            out.append(f"| {NAMES.get(m, m)} | {lang} | {f(np.median(rts) if rts else None, 3)} | "
                       f"{f(np.quantile(rts, 0.95) if rts else None, 3)} | {f(sum(sgs) / sga if sga else None, 4)} | "
                       f"{f(np.median(sgs) if sgs else None, 3)} | {f(meta.get('load_s'), 1)} | {f(fp, 2)} | "
                       f"{f((meta.get('accel_peak_mb') or 0) / 1024, 2)} |")
    p = f"{AE}/results/sep_window_latency.csv"
    if os.path.exists(p):
        out.append("\n分离 10 s 窗口的延迟（单独计时）：")
        for line in open(p):
            sep, med, p95, n = line.strip().split(",")
            out.append(f"- {sep}：中位 {float(med):.3f} s，p95 {float(p95):.3f} s（n={n}）")
    p = f"{AE}/results/sep_times_isolated.csv"
    if os.path.exists(p):
        D = pd.read_csv(p)
        for sep, g in D.groupby("sep"):
            out.append(f"- {sep} 整首（3 首英语，单独计时）：RTF {g.sep_s.sum() / g.dur_s.sum():.3f}，每首 {g.sep_s.median():.1f} s")


def pivot(lang, proto, out, title):
    """Compact: one row per model, one column per input condition; cell = PCO@0.3 % / MAE s / MedAE s."""
    p = f"{RES}/summary_{lang}.csv"
    if not os.path.exists(p):
        return
    S = pd.read_csv(p)
    d = S[(S.proto == proto) & (S.model != "text_prior")]
    if d.empty:
        return
    conds = [c for c in CONDS if c in set(d.cond)]
    out.append(f"\n#### {title}\n")
    out.append("| 模型 | " + " | ".join(CN[c] for c in conds) + " |")
    out.append("|---|" + "---|" * len(conds))
    best = d.groupby("model").pco03.max().sort_values(ascending=False)
    for m in best.index:
        cells = []
        for c in conds:
            r = d[(d.model == m) & (d.cond == c)]
            if r.empty:
                cells.append("–"); continue
            r = r.iloc[0]
            cells.append(f"{f(r.pco03, pct=True)} / {f(r.mae, 3)} / {f(r.medae, 3)}")
        out.append(f"| {NAMES.get(m, m)} | " + " | ".join(cells) + " |")
    tp = S[(S.model == "text_prior") & (S.proto == proto)]
    if not tp.empty:
        r = tp.iloc[0]
        out.append(f"| {NAMES['text_prior']} | " + " | ".join([f"{f(r.pco03, pct=True)} / {f(r.mae, 3)} / {f(r.medae, 3)}"] * len(conds)) + " |")


out = ["# 自动生成的结果表（make_tables.py）"]
for lang in ["en", "zh", "zhgt"]:
    for proto, t in [("SEG", "分段"), ("FS", "整首"), ("LW", "单行")]:
        pivot(lang, proto, out, f"{lang} · {proto}（{t}）：≤0.3 s % / MAE s / MedAE s")
for lang in ["en", "zh", "zhgt"]:
    if os.path.exists(f"{RES}/summary_{lang}.csv"):
        async_tables(lang, out)
        rt_tables(lang, out)
runtime_table(out)
sep_table(out)
timing_table(out)
open(f"{RES}/tables.md", "w").write("\n".join(out) + "\n")
print("\n".join(out))
