# 悬浮歌词阴影随背景自动调整：测试脚本与标定数据

`13-overlay-adaptive-shadow.md` 的配套：真机测试、可读性台批量跑参和汇总的脚本，标定用到的数字。只有文字，不含图片和音频。

## scripts/

| 文件 | 用途 |
| --- | --- |
| `onscreen.sh` | 真机测试（13 章 §8.3）。要装好、正在跑的 Cantilena，屏幕录制权限已给。自己开背景窗，自适应开 / 关各截一张，出 `results.tsv`；最后只用 `debug/state` 看一眼正常取样，不截图 |
| `bgwin.swift` | 背景窗：图片、网页或纯色铺满一扇无边框窗口，不激活。`BGWIN_LEVEL` 给桌面层以下的值时用户屏上看不见，ScreenCaptureKit 照样截得到。`onscreen.sh` 自己编 |
| `make-backgrounds.py` | 生成背景网页：深色网页、白底网页、深色代码编辑器、视频帧、高频纹理。固定种子，lorem ipsum 和随机拼的通用代码，不含真实内容。照片用系统自带的桌面图片，不拷贝 |
| `prefs.sh` | 装机前后核对悬浮歌词的开关、各屏位置、家屏、锁定、几项自动隐藏、「阴影」那一档、「随背景自动调整」、字号和译文 / 读音 / 下一句字号。文件放仓库外面（里面有这台机器的屏幕标识） |
| `sweep.sh` | 可读性台批量跑：每个 s 一份调参文件，9 个时刻 × 背景组，6 个并行 |
| `summarize.py` | 两层一起乘 s 扫出来的结果：每种背景的 p10 最低值，插出「过 3.0 / 过 3.3 要多少 s」 |
| `summarize_adaptive.py` | `--adaptive` 跑出来的结果：p10 最低值、画上去的倍数（乘完那一档）、读数，列出不到 3.0 的 |
| `stack.py` | 几张可读性台的输出竖着拼成一张对照图（要 Pillow） |

## results/

| 文件 | 内容 |
| --- | --- |
| `uniform-sweep.tsv` | 两层一起乘 s 的扫描表（13 章 §3.3 的来源） |
| `final-bench.tsv` | 定稿策略：固定 / 自适应（按面积平均、逐点）× 柔和 / 标准 / 加强，25 种背景 |

## 常用命令

```
# 真机测试（先确认没人在装机、拿 install 锁）
docs/research/lyrics-rewrite/adaptive-shadow/scripts/onscreen.sh /tmp/adaptive-onscreen \
    duet-overlap:3.5 long-notes-latin:4.0 cjk-mixed:12.0

# 装机前后核对
docs/research/lyrics-rewrite/adaptive-shadow/scripts/prefs.sh snapshot /tmp/prefs-before.txt
docs/research/lyrics-rewrite/adaptive-shadow/scripts/prefs.sh snapshot /tmp/prefs-after.txt
docs/research/lyrics-rewrite/adaptive-shadow/scripts/prefs.sh compare /tmp/prefs-before.txt /tmp/prefs-after.txt

# 可读性台（要先 swift build）
EXTRA="--adaptive area" docs/research/lyrics-rewrite/adaptive-shadow/scripts/sweep.sh /tmp/ad 0.72 1.0 1.35
python3 docs/research/lyrics-rewrite/adaptive-shadow/scripts/summarize_adaptive.py /tmp/ad
```

单张：`lyrimuse/.build/debug/lyrimuse --lyrics-stage-render --surface bench --ttml <夹具> --time <秒> --out-dir <目录> [--backgrounds standard|calibration|all] [--adaptive area|point] [--policy p.json] [--params p.json]`。
