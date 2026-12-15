# 对齐模型的 Core ML 转换管线

把歌词对齐用的四个模型转换成 Core ML，和原始 Python 模型逐项对照，导出测试向量，最后装进 App 的数据目录。

- 接口说明（`metadata.json` schema、前端、测试向量）：`docs/research/lyrics-rewrite/audio-align/coreml-models.md`
- 为什么选这几个模型：`docs/research/lyrics-rewrite/audio-align/eval-results.md`

| 模型 id | 用途 | 上游 | 许可 |
|---|---|---|---|
| `mdx-voc-ft` | 人声分离 | UVR MDX-Net Voc_FT（ONNX） | MIT，需署名 UVR |
| `dolphin-base-ctc` | 普通话（粤/日/韩未测）CTC | DataoceanAI Dolphin base | Apache-2.0 |
| `wav2vec2-large-960h-lv60-self` | 英语 CTC（推荐） | facebook，HF | Apache-2.0 |
| `wav2vec2-base-960h` | 英语 CTC（省空间） | fairseq → torchaudio | MIT |

## 环境

只用 PyPI 的包，全部锁定版本（`pyproject.toml` + `uv.lock`）。coremltools 9.0 测试到 torch 2.7.0，所以这里固定用 torch 2.7.0。

```sh
cd scripts/audio-align
export UV_PROJECT_ENVIRONMENT=$HOME/.cache/cantilena-audio-align/env   # venv 放在仓库外
export AA_WORK=$HOME/.cache/cantilena-audio-align/work                  # 下载、转换产物、报告
uv sync --frozen
alias aa='uv run --frozen python -I'
```

- `python -I` 是隔离模式：不读 `PYTHONPATH`、用户 site，也不把当前目录放进 `sys.path`。脚本只会显式加入自己所在的目录。
- 下载的文件都当作**不可信数据**：每个来源单独一个目录（`$AA_WORK/dl/<id>/`），只读，不执行里面的任何东西。ONNX 只当 protobuf 读出权重；`.pt`/`.pth`/`.bin` 一律用 `torch.load(weights_only=True)`。
- `dataoceanai-dolphin` 只用到 `dolphin/model.py`。它的 `__init__.py` 会拉 modelscope/funasr，所以在 `pyproject.toml` 里用 `override-dependencies` 排除了这两个依赖，导入时也绕开了 `__init__`。

## 步骤

```sh
aa fetch.py                                   # 1. 从官方地址下载，逐个校验 sha256（--seed DIR 可复用已有下载）
aa convert.py mdx-voc-ft --int8 --check       # 2. 转换：mlprogram / macOS 14 / FP16；--int8 另出 8 bit 权重版
aa convert.py dolphin-base-ctc --int8 --check
aa convert.py wav2vec2-large-960h-lv60-self --int8 --check
aa convert.py wav2vec2-base-960h --int8 --check
aa export_testvectors.py <id>                 # 3. 测试向量 + 前端常量表（合成信号，不含任何数据集音频）
aa parity.py <id> --data <bench>/work/data    # 4. 和原始模型逐窗对照（需要评测数据，见下）
aa e2e.py run --data <bench>/work/data --lang en --variant coreml-fp16      # 5. 分离 + 对齐的端到端指标
aa e2e.py score --data <bench>/work/data --lang en --bench-raw <bench>/results/raw --variants coreml-fp16
aa bench.py <id> --units cpu,gpu,ane          # 6. 各计算单元的速度、加载时间、峰值内存
aa install.py --int8 <通过精度检查的 id,...>   # 7. 装到 ~/Library/Application Support/io.github.ding113.cantilena/models/audio-align/
aa package.py                                 # 8. 打成 App 一键下载用的 zip（$AA_WORK/release/）
```

### 给 App 的一键下载发新版模型

App 的「设置 › 歌词 › 时间与断句 › 音频对齐」从本仓库的 release 下载模型（清单在 `lyrimuse/Sources/LyrimuseCore/AudioAlign/AlignModelDownload.swift` 的 `AudioAlignModelCatalog`）。

1. `aa package.py`：从装好的模型里挑出运行时要读的文件（`metadata.json`、默认变体的 `.mlpackage`、`frontend/`、分词表）和 `LICENSE`、`ATTRIBUTION.md`，先核对 `.mlpackage` 的 `sha256_tree`，再用 `ditto` 打成不带扩展属性的 `<id>.zip`。测试向量和别的变体不打进去。终端和 `packages.json` 里有每个包的大小和 sha256。
2. 传到一个新的 release：tag 不以 `v` 开头（`release.yml` 遇到 `v*` 会构建 App），也不要设成 latest（App 的更新源读 `releases/latest`）。例如：

   ```sh
   gh release create audio-align-models-v2 $AA_WORK/release/*.zip --latest=false --title "Audio alignment models v2" --notes "…"
   ```
3. 改 `AudioAlignModelCatalog`：`releaseTag`、每个模型的 `sha256`、`archiveBytes`、`installedBytes`。selftest 的 `audio-align-models` 组会核对清单的格式；装上以后用 `Cantilena --audio-align install --models <临时目录>` 走一遍真实下载。

- 第 4、5 步要用评测时的本地数据（JamendoLyrics 英语子集、MIR-1k-partial-align）。获取和准备方法见 `docs/research/lyrics-rewrite/audio-align/eval/scripts/`（`dl_*.sh`、`prep_*.py`、`separate.py`）。这些数据集**只用于本地评测**，不进仓库，也不随 App 分发。
- 所有脚本都不会打印或写出任何歌词文本；`e2e.py` 的输出里只有时间戳和单元下标。
- `e2e.py` 的任务协议（行先验噪声、分段、实时窗口）直接导入评测脚本 `eval/scripts/common.py`，和评测完全一致。

## 文件

| 文件 | 内容 |
|---|---|
| `aa_common.py` | 来源登记表（官方 URL、revision、sha256）、路径、目录哈希 |
| `aa_frontends.py` | **numpy 参考实现**，也就是 Swift 移植要对照的规格：MDX 的 STFT/iSTFT/分块交叉淡化、Dolphin 的 log-mel、wav2vec2 的归一化、补零档位、文本 → token、长音频分窗、Viterbi（torchaudio） |
| `aa_models.py` | 原始 PyTorch 模型的加载，以及用于 trace 的包装（MDX 由 ONNX 权重重建成 torch 图；Dolphin 只取 encoder + CTC 头） |
| `aa_vocab.py` | CTC 词表；Dolphin 的单字回退表和 unigram 分数（Swift 不需要 sentencepiece） |
| `fetch.py` / `convert.py` / `export_testvectors.py` / `parity.py` / `e2e.py` / `bench.py` / `install.py` / `package.py` | 见上面的步骤 |

## 转换要点

- 输入形状：MDX 固定为 `[1, 4, 3072, 256]`；CTC 用 `EnumeratedShapes`，2 s 到 34 s、每 2 s 一档，共 17 档（和评测的"补零到 2 s 整数倍"一致）。
- CTC 模型在图里做了 `log_softmax`，输出是对数后验。Dolphin 的输出是 float16（词表有 40,002 列）。
- 8 bit 变体：
  - 格式：`linear_symmetric` int8，按通道量化；小于 2048 个元素的张量仍是 FP16。macOS 14 支持这种格式；4 bit 需要 macOS 15，所以没做。
  - 量化范围：两个 wav2vec2 只量化 `linear` 层（`convert.py` 的 `INT8_OP_TYPES`），量化卷积特征编码器会明显掉精度；Dolphin 是全部层。
  - 单独重做量化：`convert.py <id> --only-int8`。
  - 这次安装了哪些变体，由端到端结果决定：

    ```sh
    aa install.py --int8 dolphin-base-ctc,wav2vec2-large-960h-lv60-self,wav2vec2-base-960h   # MDX 的 int8 不装
    ```
- Dolphin 的 `rel_shift` 用了 coremltools 不支持的 `view_as`，包装里换成了等价的 `reshape`（只改转换用的副本，参考模型不动）。
- 转换时用 `skip_model_load=True`，不在转换阶段加载模型。否则 coremltools 默认用 `ComputeUnit.ALL` 加载，会触发很慢的 ANE 编译（wav2vec2-large 超过 15 分钟）。

## 这次用到的端到端变体

```sh
E="aa e2e.py run --data <bench>/work/data --songs all --protos SEG,FS,RT"
$E --lang zh --variant coreml-fp16 --sep coreml --ctc coreml --units gpu                   # 评测增益链 + ffmpeg
$E --lang zh --variant mdx-ane --sep coreml --sep-units ane --ctc coreml --units gpu
$E --lang zh --variant app-natural --gain natural --resample poly --units gpu
$E --lang zh --variant ctc-int8 --sep-from coreml-fp16 --ctc coreml-int8 --units gpu
$E --lang en --variant coreml-fp16 --units gpu --models w2v_en_large,w2v_en_base           # 英语同理
$E --lang en --variant ctc-int8lin --sep-from coreml-fp16 --ctc coreml-int8 --units gpu
aa e2e.py score --data <bench>/work/data --lang zh --bench-raw <bench>/results/raw --variants coreml-fp16,mdx-ane,app-natural,ctc-int8
```
