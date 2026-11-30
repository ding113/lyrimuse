# 自动生成的结果表（make_tables.py）

#### en · SEG（分段）：≤0.3 s % / MAE s / MedAE s

| 模型 | mix | MDX Voc_FT | htdemucs_ft |
|---|---|---|---|
| wav2vec2-large-960h-lv60-self CTC | 81.7 / 0.397 / 0.060 | 95.5 / 0.125 / 0.050 | 95.2 / 0.122 / 0.050 |
| wav2vec2-base-960h CTC | 78.9 / 0.413 / 0.060 | 92.7 / 0.121 / 0.044 | 92.8 / 0.131 / 0.044 |
| MMS_FA CTC (NC) | 87.0 / 0.232 / 0.041 | 90.8 / 0.248 / 0.038 | 91.2 / 0.203 / 0.038 |
| Qwen3-FA 0.6B (MLX 4-bit) | 74.0 / 0.543 / 0.061 | 85.3 / 0.338 / 0.050 | 85.1 / 0.323 / 0.051 |
| Qwen3-FA 0.6B + energy-VAD trim (PyTorch) | – | 84.9 / 0.386 / 0.050 | 85.0 / 0.354 / 0.049 |
| Qwen3-FA 0.6B (PyTorch bf16, MPS) | 74.5 / 0.554 / 0.060 | 84.8 / 0.387 / 0.050 | 84.9 / 0.355 / 0.049 |
| stable-ts + Whisper large-v3-turbo | 79.5 / 0.272 / 0.101 | 81.6 / 0.242 / 0.098 | 81.4 / 0.246 / 0.099 |
| Apple SpeechTranscriber + text match | 70.4 / 0.821 / 0.127 | 75.4 / 0.870 / 0.118 | 73.7 / 0.943 / 0.123 |
| (baseline) noisy LRC prior, no audio | 57.2 / 0.339 / 0.252 | 57.2 / 0.339 / 0.252 | 57.2 / 0.339 / 0.252 |

#### en · FS（整首）：≤0.3 s % / MAE s / MedAE s

| 模型 | mix | MDX Voc_FT | htdemucs_ft |
|---|---|---|---|
| wav2vec2-large-960h-lv60-self CTC | 75.4 / 3.674 / 0.066 | 94.3 / 0.505 / 0.050 | 94.4 / 0.441 / 0.050 |
| wav2vec2-base-960h CTC | 70.0 / 3.633 / 0.070 | 92.7 / 0.544 / 0.043 | 93.3 / 0.320 / 0.043 |
| MMS_FA CTC (NC) | 77.1 / 2.500 / 0.048 | 86.6 / 1.510 / 0.041 | 81.2 / 3.612 / 0.044 |
| Qwen3-FA 0.6B (MLX 4-bit) | 60.1 / 5.854 / 0.108 | 68.9 / 4.478 / 0.077 | 71.3 / 2.748 / 0.076 |
| stable-ts + Whisper large-v3-turbo | 61.9 / 13.933 / 0.151 | 66.5 / 11.750 / 0.130 | 67.3 / 11.003 / 0.131 |
| Apple SpeechTranscriber + text match | 58.1 / 9.913 / 0.184 | 63.0 / 7.018 / 0.157 | 61.2 / 11.912 / 0.168 |
| Qwen3-FA 0.6B (PyTorch fp32, CPU; FS only) | 48.2 / 9.848 / 0.399 | 53.9 / 8.232 / 0.172 | 57.8 / 7.675 / 0.128 |

#### en · LW（单行）：≤0.3 s % / MAE s / MedAE s

| 模型 | mix | MDX Voc_FT | htdemucs_ft |
|---|---|---|---|
| wav2vec2-large-960h-lv60-self CTC | 77.3 / 0.287 / 0.067 | 89.3 / 0.164 / 0.054 | 89.6 / 0.163 / 0.055 |
| MMS_FA CTC (NC) | 80.0 / 0.236 / 0.048 | 85.3 / 0.190 / 0.043 | 84.3 / 0.206 / 0.044 |
| Apple SpeechTranscriber + text match | 80.3 / 0.226 / 0.098 | 81.9 / 0.236 / 0.100 | 80.7 / 0.233 / 0.100 |
| wav2vec2-base-960h CTC | 69.0 / 0.353 / 0.079 | 80.0 / 0.253 / 0.055 | 80.5 / 0.250 / 0.054 |
| Qwen3-FA 0.6B (MLX 4-bit) | 67.5 / 0.486 / 0.072 | 79.9 / 0.288 / 0.056 | 79.8 / 0.286 / 0.057 |
| Qwen3-FA 0.6B + energy-VAD trim (PyTorch) | – | 79.7 / 0.290 / 0.055 | 79.8 / 0.293 / 0.057 |
| Qwen3-FA 0.6B (PyTorch bf16, MPS) | 67.1 / 0.493 / 0.073 | 79.7 / 0.290 / 0.055 | 79.8 / 0.292 / 0.057 |
| stable-ts + Whisper large-v3-turbo | 76.5 / 0.258 / 0.105 | 79.2 / 0.229 / 0.100 | 79.2 / 0.229 / 0.100 |
| (baseline) noisy LRC prior, no audio | 57.2 / 0.339 / 0.252 | 57.2 / 0.339 / 0.252 | 57.2 / 0.339 / 0.252 |

#### zh · SEG（分段）：≤0.3 s % / MAE s / MedAE s

| 模型 | mix | MDX Voc_FT | htdemucs_ft | clean vocal |
|---|---|---|---|---|
| MMS_FA CTC (NC) | 98.1 / 0.052 / 0.028 | 99.5 / 0.039 / 0.027 | 99.2 / 0.043 / 0.027 | 99.8 / 0.036 / 0.024 |
| Dolphin base CTC | 99.2 / 0.046 / 0.032 | 99.6 / 0.043 / 0.032 | 99.5 / 0.043 / 0.032 | 99.7 / 0.042 / 0.031 |
| wav2vec2-xlsr-53-zh-cn CTC | 90.5 / 0.140 / 0.041 | 99.4 / 0.044 / 0.029 | 98.9 / 0.048 / 0.029 | 99.1 / 0.055 / 0.027 |
| Dolphin small CTC | 98.7 / 0.050 / 0.032 | 98.9 / 0.048 / 0.033 | 98.9 / 0.047 / 0.032 | 98.9 / 0.049 / 0.033 |
| Qwen3-FA 0.6B (PyTorch bf16, MPS) | 68.4 / 0.481 / 0.073 | 95.2 / 0.083 / 0.036 | 94.6 / 0.094 / 0.040 | 98.5 / 0.060 / 0.041 |
| Qwen3-FA 0.6B + energy-VAD trim (PyTorch) | – | 95.1 / 0.087 / 0.037 | 94.6 / 0.094 / 0.040 | 98.5 / 0.060 / 0.043 |
| Qwen3-FA 0.6B (MLX 4-bit) | 68.8 / 0.451 / 0.070 | 94.9 / 0.085 / 0.038 | 94.8 / 0.093 / 0.040 | 98.3 / 0.063 / 0.042 |
| Apple SpeechTranscriber + text match | 75.3 / 0.362 / 0.093 | 72.7 / 0.393 / 0.097 | 66.5 / 0.442 / 0.111 | 82.5 / 0.228 / 0.080 |
| stable-ts + Whisper large-v3-turbo | 75.5 / 0.284 / 0.148 | 78.9 / 0.251 / 0.140 | 77.9 / 0.249 / 0.141 | 77.9 / 0.261 / 0.147 |
| FunASR fa-zh | 62.7 / 0.394 / 0.144 | 63.5 / 0.326 / 0.147 | 62.7 / 0.332 / 0.145 | 64.3 / 0.302 / 0.143 |
| (baseline) noisy LRC prior, no audio | 51.9 / 0.378 / 0.284 | 51.9 / 0.378 / 0.284 | 51.9 / 0.378 / 0.284 | 51.9 / 0.378 / 0.284 |

#### zh · FS（整首）：≤0.3 s % / MAE s / MedAE s

| 模型 | mix | MDX Voc_FT | htdemucs_ft | clean vocal |
|---|---|---|---|---|
| Dolphin base CTC | 99.4 / 0.042 / 0.031 | 99.9 / 0.039 / 0.032 | 99.7 / 0.040 / 0.032 | 100.0 / 0.039 / 0.032 |
| MMS_FA CTC (NC) | 98.2 / 0.052 / 0.027 | 99.8 / 0.036 / 0.025 | 99.3 / 0.040 / 0.026 | 99.8 / 0.035 / 0.023 |
| Dolphin small CTC | 99.6 / 0.041 / 0.033 | 99.5 / 0.043 / 0.033 | 99.7 / 0.043 / 0.032 | 99.1 / 0.047 / 0.033 |
| wav2vec2-xlsr-53-zh-cn CTC | 88.6 / 0.235 / 0.042 | 99.3 / 0.044 / 0.028 | 99.0 / 0.048 / 0.028 | 97.2 / 0.144 / 0.027 |
| Qwen3-FA 0.6B (PyTorch bf16, MPS) | 63.6 / 2.453 / 0.086 | 95.9 / 0.077 / 0.037 | 94.9 / 0.089 / 0.040 | 98.8 / 0.054 / 0.040 |
| Qwen3-FA 0.6B (MLX 4-bit) | 71.5 / 0.770 / 0.067 | 95.9 / 0.083 / 0.039 | 95.0 / 0.090 / 0.040 | 98.8 / 0.058 / 0.040 |
| FunASR fa-zh | 39.6 / 0.884 / 0.408 | 75.6 / 0.264 / 0.103 | 54.8 / 0.528 / 0.230 | 92.2 / 0.120 / 0.074 |
| Apple SpeechTranscriber + text match | 65.3 / 2.639 / 0.127 | 69.9 / 0.417 / 0.102 | 62.2 / 0.774 / 0.141 | 82.4 / 0.233 / 0.080 |
| stable-ts + Whisper large-v3-turbo | 66.0 / 1.216 / 0.178 | 72.0 / 0.967 / 0.152 | 67.6 / 2.037 / 0.168 | 71.0 / 1.087 / 0.163 |

#### zh · LW（单行）：≤0.3 s % / MAE s / MedAE s

| 模型 | mix | MDX Voc_FT | htdemucs_ft | clean vocal |
|---|---|---|---|---|
| MMS_FA CTC (NC) | 95.5 / 0.080 / 0.029 | 97.9 / 0.057 / 0.027 | 97.7 / 0.061 / 0.028 | 99.0 / 0.044 / 0.025 |
| Dolphin base CTC | 97.4 / 0.063 / 0.032 | 98.3 / 0.057 / 0.032 | 97.5 / 0.062 / 0.033 | 98.6 / 0.053 / 0.033 |
| wav2vec2-xlsr-53-zh-cn CTC | 87.0 / 0.180 / 0.041 | 97.2 / 0.074 / 0.029 | 95.8 / 0.086 / 0.030 | 98.4 / 0.055 / 0.026 |
| Qwen3-FA 0.6B (PyTorch bf16, MPS) | 67.1 / 0.455 / 0.071 | 93.8 / 0.095 / 0.038 | 93.8 / 0.100 / 0.041 | 97.7 / 0.070 / 0.043 |
| Qwen3-FA 0.6B + energy-VAD trim (PyTorch) | – | 94.0 / 0.093 / 0.038 | 93.8 / 0.100 / 0.041 | 97.7 / 0.070 / 0.044 |
| Dolphin small CTC | 96.2 / 0.075 / 0.033 | 97.4 / 0.065 / 0.033 | 96.6 / 0.071 / 0.033 | 97.0 / 0.068 / 0.033 |
| Qwen3-FA 0.6B (MLX 4-bit) | 66.0 / 0.462 / 0.075 | 93.9 / 0.094 / 0.038 | 93.5 / 0.102 / 0.041 | 97.4 / 0.073 / 0.043 |
| Apple SpeechTranscriber + text match | 86.5 / 0.189 / 0.069 | 88.4 / 0.135 / 0.065 | 86.0 / 0.162 / 0.065 | 90.9 / 0.129 / 0.065 |
| stable-ts + Whisper large-v3-turbo | 82.0 / 0.201 / 0.128 | 85.4 / 0.180 / 0.121 | 84.2 / 0.184 / 0.121 | 84.6 / 0.187 / 0.126 |
| FunASR fa-zh | 70.6 / 0.278 / 0.122 | 66.9 / 0.303 / 0.134 | 67.9 / 0.300 / 0.128 | 63.9 / 0.327 / 0.150 |
| (baseline) noisy LRC prior, no audio | 51.9 / 0.378 / 0.284 | 51.9 / 0.378 / 0.284 | 51.9 / 0.378 / 0.284 | 51.9 / 0.378 / 0.284 |

#### zhgt · SEG（分段）：≤0.3 s % / MAE s / MedAE s

| 模型 | clean vocal |
|---|---|
| Dolphin base CTC | 99.6 / 0.062 / 0.051 |
| MMS_FA CTC (NC) | 99.6 / 0.055 / 0.042 |
| Dolphin small CTC | 99.0 / 0.061 / 0.047 |
| wav2vec2-xlsr-53-zh-cn CTC | 97.9 / 0.131 / 0.058 |
| Qwen3-FA 0.6B (MLX 4-bit) | 97.4 / 0.056 / 0.030 |
| Qwen3-FA 0.6B (PyTorch bf16, MPS) | 97.3 / 0.056 / 0.030 |
| Apple SpeechTranscriber + text match | 82.6 / 0.213 / 0.073 |
| stable-ts + Whisper large-v3-turbo | 77.2 / 0.261 / 0.140 |
| FunASR fa-zh | 54.0 / 0.444 / 0.250 |
| (baseline) noisy LRC prior, no audio | 35.0 / 0.619 / 0.459 |

#### zhgt · FS（整首）：≤0.3 s % / MAE s / MedAE s

| 模型 | clean vocal |
|---|---|
| Dolphin base CTC | 99.7 / 0.060 / 0.050 |
| MMS_FA CTC (NC) | 99.6 / 0.054 / 0.042 |
| Dolphin small CTC | 99.4 / 0.057 / 0.047 |
| wav2vec2-xlsr-53-zh-cn CTC | 96.7 / 0.192 / 0.057 |
| Qwen3-FA 0.6B (PyTorch fp32, CPU; FS only) | 95.5 / 0.099 / 0.030 |
| Qwen3-FA 0.6B (MLX 4-bit) | 95.3 / 0.109 / 0.030 |
| Apple SpeechTranscriber + text match | 81.2 / 0.837 / 0.074 |
| FunASR fa-zh | 76.7 / 0.286 / 0.146 |
| stable-ts + Whisper large-v3-turbo | 75.1 / 0.326 / 0.144 |

#### zhgt · LW（单行）：≤0.3 s % / MAE s / MedAE s

| 模型 | clean vocal |
|---|---|
| Dolphin base CTC | 99.5 / 0.063 / 0.051 |
| MMS_FA CTC (NC) | 99.3 / 0.056 / 0.042 |
| Dolphin small CTC | 98.3 / 0.069 / 0.047 |
| wav2vec2-xlsr-53-zh-cn CTC | 98.2 / 0.089 / 0.057 |
| Qwen3-FA 0.6B (MLX 4-bit) | 97.0 / 0.061 / 0.030 |
| Qwen3-FA 0.6B (PyTorch bf16, MPS) | 97.0 / 0.060 / 0.029 |
| Apple SpeechTranscriber + text match | 85.9 / 0.177 / 0.067 |
| stable-ts + Whisper large-v3-turbo | 80.7 / 0.224 / 0.130 |
| FunASR fa-zh | 61.9 / 0.378 / 0.200 |
| (baseline) noisy LRC prior, no audio | 35.0 / 0.619 / 0.459 |

#### en · SEG

| 模型 | 输入 | MAE s | MedAE s | ≤0.3 s % | ≤0.1 s % | >1 s % | 行首 MAE s | 行首 ≤0.3 s % | 任务失败 % | 整首崩溃 % |
|---|---|---|---|---|---|---|---|---|---|---|
| (baseline) noisy LRC prior, no audio | - | 0.34 | 0.252 | 57.2 | 21.2 | 4.5 | 0.20 | 74.9 | 0.0 | – |
| MMS_FA CTC (NC) | mix | 0.23 | 0.041 | 87.0 | 76.2 | 7.2 | 0.26 | 84.8 | 0.0 | 0.0 |
| wav2vec2-large-960h-lv60-self CTC | mix | 0.40 | 0.060 | 81.7 | 67.1 | 10.1 | 0.50 | 77.6 | 0.0 | 15.0 |
| stable-ts + Whisper large-v3-turbo | mix | 0.27 | 0.101 | 79.5 | 49.6 | 5.5 | 0.80 | 26.0 | 0.0 | 5.0 |
| wav2vec2-base-960h CTC | mix | 0.41 | 0.060 | 78.9 | 63.6 | 10.6 | 0.50 | 72.8 | 0.0 | 15.0 |
| Qwen3-FA 0.6B (PyTorch bf16, MPS) | mix | 0.55 | 0.060 | 74.5 | 62.3 | 16.2 | 0.57 | 68.7 | 0.0 | 20.0 |
| Qwen3-FA 0.6B (MLX 4-bit) | mix | 0.54 | 0.061 | 74.0 | 61.7 | 16.1 | 0.56 | 68.8 | 0.0 | 20.0 |
| Apple SpeechTranscriber + text match | mix | 0.82 | 0.127 | 70.4 | 41.2 | 16.0 | 0.83 | 64.1 | 4.8 | 35.0 |
| wav2vec2-large-960h-lv60-self CTC | MDX Voc_FT | 0.12 | 0.050 | 95.5 | 78.5 | 2.4 | 0.14 | 92.7 | 0.0 | 0.0 |
| wav2vec2-base-960h CTC | MDX Voc_FT | 0.12 | 0.044 | 92.7 | 77.5 | 2.3 | 0.14 | 90.2 | 0.0 | 0.0 |
| MMS_FA CTC (NC) | MDX Voc_FT | 0.25 | 0.038 | 90.8 | 79.6 | 6.3 | 0.25 | 89.8 | 0.0 | 0.0 |
| Qwen3-FA 0.6B (MLX 4-bit) | MDX Voc_FT | 0.34 | 0.050 | 85.3 | 71.6 | 9.0 | 0.35 | 82.3 | 0.0 | 10.0 |
| Qwen3-FA 0.6B + energy-VAD trim (PyTorch) | MDX Voc_FT | 0.39 | 0.050 | 84.9 | 71.5 | 9.5 | 0.41 | 81.2 | 0.0 | 20.0 |
| Qwen3-FA 0.6B (PyTorch bf16, MPS) | MDX Voc_FT | 0.39 | 0.050 | 84.8 | 71.3 | 9.6 | 0.41 | 80.9 | 0.0 | 20.0 |
| stable-ts + Whisper large-v3-turbo | MDX Voc_FT | 0.24 | 0.098 | 81.6 | 50.7 | 4.6 | 0.64 | 39.8 | 0.0 | 5.0 |
| Apple SpeechTranscriber + text match | MDX Voc_FT | 0.87 | 0.118 | 75.4 | 43.7 | 12.4 | 0.85 | 68.4 | 2.4 | 35.0 |
| wav2vec2-large-960h-lv60-self CTC | htdemucs_ft | 0.12 | 0.050 | 95.2 | 78.1 | 2.5 | 0.14 | 92.6 | 0.0 | 0.0 |
| wav2vec2-base-960h CTC | htdemucs_ft | 0.13 | 0.044 | 92.8 | 77.3 | 2.9 | 0.15 | 89.9 | 0.0 | 0.0 |
| MMS_FA CTC (NC) | htdemucs_ft | 0.20 | 0.038 | 91.2 | 80.4 | 5.4 | 0.23 | 89.3 | 0.0 | 0.0 |
| Qwen3-FA 0.6B (MLX 4-bit) | htdemucs_ft | 0.32 | 0.051 | 85.1 | 70.8 | 8.7 | 0.34 | 81.2 | 0.0 | 15.0 |
| Qwen3-FA 0.6B + energy-VAD trim (PyTorch) | htdemucs_ft | 0.35 | 0.049 | 85.0 | 71.4 | 9.1 | 0.41 | 80.0 | 0.0 | 10.0 |
| Qwen3-FA 0.6B (PyTorch bf16, MPS) | htdemucs_ft | 0.35 | 0.049 | 84.9 | 71.4 | 9.1 | 0.41 | 79.8 | 0.0 | 15.0 |
| stable-ts + Whisper large-v3-turbo | htdemucs_ft | 0.25 | 0.099 | 81.4 | 50.5 | 4.7 | 0.63 | 39.9 | 0.0 | 5.0 |
| Apple SpeechTranscriber + text match | htdemucs_ft | 0.94 | 0.123 | 73.7 | 42.5 | 15.1 | 1.03 | 65.9 | 1.8 | 40.0 |

#### en · LW

| 模型 | 输入 | MAE s | MedAE s | ≤0.3 s % | ≤0.1 s % | >1 s % | 行首 MAE s | 行首 ≤0.3 s % | 任务失败 % | 整首崩溃 % |
|---|---|---|---|---|---|---|---|---|---|---|
| (baseline) noisy LRC prior, no audio | - | 0.34 | 0.252 | 57.2 | 21.2 | 4.5 | 0.20 | 74.9 | 0.0 | – |
| Apple SpeechTranscriber + text match | mix | 0.23 | 0.098 | 80.3 | 47.3 | 4.5 | 0.20 | 78.1 | 10.1 | 0.0 |
| MMS_FA CTC (NC) | mix | 0.24 | 0.048 | 80.0 | 68.8 | 7.7 | 0.30 | 69.1 | 0.0 | 0.0 |
| wav2vec2-large-960h-lv60-self CTC | mix | 0.29 | 0.067 | 77.3 | 61.4 | 8.6 | 0.30 | 67.5 | 0.0 | 5.0 |
| stable-ts + Whisper large-v3-turbo | mix | 0.26 | 0.105 | 76.5 | 48.6 | 6.2 | 0.78 | 8.4 | 0.0 | 0.0 |
| wav2vec2-base-960h CTC | mix | 0.35 | 0.079 | 69.0 | 54.3 | 11.6 | 0.42 | 52.9 | 0.0 | 10.0 |
| Qwen3-FA 0.6B (MLX 4-bit) | mix | 0.49 | 0.072 | 67.5 | 56.5 | 19.5 | 0.65 | 35.4 | 0.0 | 15.0 |
| Qwen3-FA 0.6B (PyTorch bf16, MPS) | mix | 0.49 | 0.073 | 67.1 | 56.2 | 19.8 | 0.67 | 34.2 | 0.0 | 15.0 |
| wav2vec2-large-960h-lv60-self CTC | MDX Voc_FT | 0.16 | 0.054 | 89.3 | 72.4 | 4.4 | 0.22 | 79.1 | 0.0 | 0.0 |
| MMS_FA CTC (NC) | MDX Voc_FT | 0.19 | 0.043 | 85.3 | 74.4 | 6.1 | 0.28 | 72.5 | 0.0 | 0.0 |
| Apple SpeechTranscriber + text match | MDX Voc_FT | 0.24 | 0.100 | 81.9 | 47.6 | 4.9 | 0.20 | 79.6 | 7.4 | 0.0 |
| wav2vec2-base-960h CTC | MDX Voc_FT | 0.25 | 0.055 | 80.0 | 66.5 | 8.6 | 0.35 | 63.2 | 0.0 | 0.0 |
| Qwen3-FA 0.6B (MLX 4-bit) | MDX Voc_FT | 0.29 | 0.056 | 79.9 | 66.5 | 10.8 | 0.54 | 50.9 | 0.0 | 0.0 |
| Qwen3-FA 0.6B (PyTorch bf16, MPS) | MDX Voc_FT | 0.29 | 0.055 | 79.7 | 66.6 | 10.9 | 0.54 | 50.1 | 0.0 | 5.0 |
| Qwen3-FA 0.6B + energy-VAD trim (PyTorch) | MDX Voc_FT | 0.29 | 0.055 | 79.7 | 66.6 | 10.9 | 0.54 | 50.2 | 0.0 | 5.0 |
| stable-ts + Whisper large-v3-turbo | MDX Voc_FT | 0.23 | 0.100 | 79.2 | 50.1 | 4.8 | 0.62 | 29.1 | 0.0 | 0.0 |
| wav2vec2-large-960h-lv60-self CTC | htdemucs_ft | 0.16 | 0.055 | 89.6 | 72.4 | 4.2 | 0.21 | 80.9 | 0.0 | 0.0 |
| MMS_FA CTC (NC) | htdemucs_ft | 0.21 | 0.044 | 84.3 | 73.1 | 7.2 | 0.28 | 72.2 | 0.0 | 0.0 |
| Apple SpeechTranscriber + text match | htdemucs_ft | 0.23 | 0.100 | 80.7 | 47.2 | 4.4 | 0.21 | 78.6 | 8.6 | 0.0 |
| wav2vec2-base-960h CTC | htdemucs_ft | 0.25 | 0.054 | 80.5 | 66.8 | 8.7 | 0.35 | 64.2 | 0.0 | 0.0 |
| Qwen3-FA 0.6B + energy-VAD trim (PyTorch) | htdemucs_ft | 0.29 | 0.057 | 79.8 | 66.5 | 10.9 | 0.54 | 50.2 | 0.0 | 0.0 |
| Qwen3-FA 0.6B (PyTorch bf16, MPS) | htdemucs_ft | 0.29 | 0.057 | 79.8 | 66.5 | 11.0 | 0.54 | 50.5 | 0.0 | 0.0 |
| Qwen3-FA 0.6B (MLX 4-bit) | htdemucs_ft | 0.29 | 0.057 | 79.8 | 66.5 | 10.8 | 0.53 | 50.9 | 0.0 | 0.0 |
| stable-ts + Whisper large-v3-turbo | htdemucs_ft | 0.23 | 0.100 | 79.2 | 50.2 | 5.0 | 0.62 | 29.0 | 0.0 | 0.0 |

#### en · FS

| 模型 | 输入 | MAE s | MedAE s | ≤0.3 s % | ≤0.1 s % | >1 s % | 行首 MAE s | 行首 ≤0.3 s % | 任务失败 % | 整首崩溃 % |
|---|---|---|---|---|---|---|---|---|---|---|
| MMS_FA CTC (NC) | mix | 2.50 | 0.048 | 77.1 | 68.2 | 19.2 | 2.99 | 75.7 | 0.0 | 50.0 |
| wav2vec2-large-960h-lv60-self CTC | mix | 3.67 | 0.066 | 75.4 | 62.7 | 20.1 | 4.58 | 71.0 | 0.0 | 55.0 |
| wav2vec2-base-960h CTC | mix | 3.63 | 0.070 | 70.0 | 57.6 | 23.2 | 4.72 | 61.9 | 0.0 | 65.0 |
| stable-ts + Whisper large-v3-turbo | mix | 13.93 | 0.151 | 61.9 | 39.2 | 29.0 | 17.57 | 23.4 | 0.0 | 45.0 |
| Qwen3-FA 0.6B (MLX 4-bit) | mix | 5.85 | 0.108 | 60.1 | 48.7 | 30.9 | 7.27 | 54.8 | 0.0 | 80.0 |
| Apple SpeechTranscriber + text match | mix | 9.91 | 0.184 | 58.1 | 34.9 | 32.6 | 11.29 | 48.4 | 0.0 | 70.0 |
| Qwen3-FA 0.6B (PyTorch fp32, CPU; FS only) | mix | 9.85 | 0.399 | 48.2 | 38.9 | 43.7 | 12.05 | 41.7 | 0.0 | 85.0 |
| wav2vec2-large-960h-lv60-self CTC | MDX Voc_FT | 0.50 | 0.050 | 94.3 | 78.0 | 4.6 | 0.52 | 92.6 | 0.0 | 15.0 |
| wav2vec2-base-960h CTC | MDX Voc_FT | 0.54 | 0.043 | 92.7 | 77.8 | 4.5 | 0.60 | 90.0 | 0.0 | 20.0 |
| MMS_FA CTC (NC) | MDX Voc_FT | 1.51 | 0.041 | 86.6 | 76.5 | 11.1 | 1.63 | 85.1 | 0.0 | 30.0 |
| Qwen3-FA 0.6B (MLX 4-bit) | MDX Voc_FT | 4.48 | 0.077 | 68.9 | 55.8 | 24.1 | 6.19 | 63.8 | 0.0 | 70.0 |
| stable-ts + Whisper large-v3-turbo | MDX Voc_FT | 11.75 | 0.130 | 66.5 | 42.3 | 24.1 | 15.08 | 32.4 | 0.0 | 40.0 |
| Apple SpeechTranscriber + text match | MDX Voc_FT | 7.02 | 0.157 | 63.0 | 36.7 | 27.3 | 8.36 | 53.8 | 0.0 | 60.0 |
| Qwen3-FA 0.6B (PyTorch fp32, CPU; FS only) | MDX Voc_FT | 8.23 | 0.172 | 53.9 | 42.6 | 39.8 | 10.44 | 44.7 | 0.0 | 85.0 |
| wav2vec2-large-960h-lv60-self CTC | htdemucs_ft | 0.44 | 0.050 | 94.4 | 78.1 | 4.0 | 0.43 | 92.9 | 0.0 | 20.0 |
| wav2vec2-base-960h CTC | htdemucs_ft | 0.32 | 0.043 | 93.3 | 78.0 | 3.3 | 0.41 | 90.8 | 0.0 | 10.0 |
| MMS_FA CTC (NC) | htdemucs_ft | 3.61 | 0.044 | 81.2 | 72.2 | 16.5 | 4.25 | 78.8 | 0.0 | 40.0 |
| Qwen3-FA 0.6B (MLX 4-bit) | htdemucs_ft | 2.75 | 0.076 | 71.3 | 56.3 | 20.3 | 3.79 | 64.9 | 0.0 | 60.0 |
| stable-ts + Whisper large-v3-turbo | htdemucs_ft | 11.00 | 0.131 | 67.3 | 41.9 | 23.3 | 13.84 | 34.2 | 0.0 | 35.0 |
| Apple SpeechTranscriber + text match | htdemucs_ft | 11.91 | 0.168 | 61.2 | 35.3 | 29.5 | 12.00 | 53.5 | 0.0 | 55.0 |
| Qwen3-FA 0.6B (PyTorch fp32, CPU; FS only) | htdemucs_ft | 7.67 | 0.128 | 57.8 | 46.1 | 35.7 | 9.89 | 49.1 | 0.0 | 80.0 |

#### en · 实时窗口（10 s 窗，前 5 行；不校正时整体偏移中位 0.89 s）

| 模型 | 输入 | 窗口数 | 失败 % | 行首误差中位 s | ≤0.3 s % | ≤0.5 s % | ≤1 s % | 偏移估计误差中位（1/3/5 行）s | 3 行后误差≤0.3 s 的歌 % | 5 行后 % | 每窗耗时 中位/p95 s |
|---|---|---|---|---|---|---|---|---|---|---|---|
| Apple SpeechTranscriber + text match | mix | 100 | 4.0 | 0.148 | 62.0 | 71.0 | 85.0 | 0.15/0.11/0.10 | 80.0 | 80.0 | 0.160/0.301 |
| MMS_FA CTC (NC) | mix | 100 | 0.0 | 0.077 | 60.0 | 61.0 | 65.0 | 0.06/0.07/0.05 | 65.0 | 60.0 | 0.140/0.166 |
| wav2vec2-large-960h-lv60-self CTC | mix | 100 | 0.0 | 0.144 | 56.0 | 56.0 | 64.0 | 0.07/0.08/0.08 | 70.0 | 60.0 | 0.166/0.199 |
| wav2vec2-base-960h CTC | mix | 100 | 0.0 | 0.861 | 42.0 | 43.0 | 53.0 | 0.09/0.58/0.96 | 50.0 | 35.0 | 0.163/0.205 |
| Qwen3-FA 0.6B (MLX 4-bit) | mix | 100 | 0.0 | 2.086 | 30.0 | 31.0 | 39.0 | 0.19/2.04/2.25 | 35.0 | 25.0 | 0.347/0.411 |
| Qwen3-FA 0.6B (PyTorch bf16, MPS) | mix | 100 | 0.0 | 2.091 | 30.0 | 30.0 | 39.0 | 0.19/2.04/2.25 | 35.0 | 25.0 | 0.177/0.531 |
| stable-ts + Whisper large-v3-turbo | mix | 100 | 0.0 | 0.715 | 8.0 | 19.0 | 75.0 | 0.64/0.63/0.70 | 15.0 | 0.0 | 0.715/1.425 |
| Apple SpeechTranscriber + text match | MDX Voc_FT | 100 | 0.0 | 0.130 | 70.0 | 78.0 | 91.0 | 0.09/0.10/0.10 | 85.0 | 85.0 | 0.285/0.433 |
| wav2vec2-large-960h-lv60-self CTC | MDX Voc_FT | 100 | 0.0 | 0.071 | 67.0 | 68.0 | 74.0 | 0.05/0.05/0.04 | 80.0 | 70.0 | 0.171/0.201 |
| MMS_FA CTC (NC) | MDX Voc_FT | 100 | 0.0 | 0.086 | 63.0 | 65.0 | 69.0 | 0.07/0.05/0.06 | 80.0 | 65.0 | 0.130/0.160 |
| wav2vec2-base-960h CTC | MDX Voc_FT | 100 | 0.0 | 0.202 | 54.0 | 54.0 | 62.0 | 0.05/0.07/0.54 | 70.0 | 50.0 | 0.221/0.255 |
| Qwen3-FA 0.6B (MLX 4-bit) | MDX Voc_FT | 100 | 0.0 | 0.416 | 50.0 | 50.0 | 57.0 | 0.06/0.47/0.50 | 50.0 | 50.0 | 0.170/0.198 |
| Qwen3-FA 0.6B (PyTorch bf16, MPS) | MDX Voc_FT | 100 | 0.0 | 0.628 | 48.0 | 48.0 | 56.0 | 0.07/0.17/1.34 | 55.0 | 45.0 | 0.319/0.355 |
| Qwen3-FA 0.6B + energy-VAD trim (PyTorch) | MDX Voc_FT | 100 | 0.0 | 0.678 | 47.0 | 47.0 | 55.0 | 0.07/0.21/1.34 | 55.0 | 45.0 | 0.305/0.374 |
| stable-ts + Whisper large-v3-turbo | MDX Voc_FT | 100 | 0.0 | 0.447 | 46.0 | 51.0 | 82.0 | 0.09/0.31/0.44 | 50.0 | 40.0 | 1.530/3.035 |
| Apple SpeechTranscriber + text match | htdemucs_ft | 100 | 1.0 | 0.128 | 77.0 | 84.0 | 91.0 | 0.11/0.07/0.09 | 85.0 | 95.0 | 0.153/0.219 |
| MMS_FA CTC (NC) | htdemucs_ft | 100 | 0.0 | 0.094 | 65.0 | 66.0 | 71.0 | 0.06/0.06/0.07 | 80.0 | 60.0 | 0.155/0.192 |
| wav2vec2-large-960h-lv60-self CTC | htdemucs_ft | 100 | 0.0 | 0.090 | 63.0 | 65.0 | 71.0 | 0.04/0.05/0.04 | 75.0 | 70.0 | 0.132/0.147 |
| wav2vec2-base-960h CTC | htdemucs_ft | 100 | 0.0 | 0.171 | 56.0 | 56.0 | 64.0 | 0.05/0.06/0.15 | 80.0 | 55.0 | 0.272/0.312 |
| Qwen3-FA 0.6B (MLX 4-bit) | htdemucs_ft | 100 | 0.0 | 0.415 | 50.0 | 50.0 | 57.0 | 0.06/0.21/0.69 | 55.0 | 50.0 | 0.112/0.227 |
| Qwen3-FA 0.6B (PyTorch bf16, MPS) | htdemucs_ft | 100 | 0.0 | 0.578 | 49.0 | 49.0 | 56.0 | 0.05/0.47/0.69 | 50.0 | 50.0 | 0.169/0.190 |
| Qwen3-FA 0.6B + energy-VAD trim (PyTorch) | htdemucs_ft | 100 | 0.0 | 0.578 | 49.0 | 49.0 | 56.0 | 0.05/0.47/0.68 | 50.0 | 50.0 | 0.329/0.515 |
| stable-ts + Whisper large-v3-turbo | htdemucs_ft | 100 | 0.0 | 0.528 | 42.0 | 48.0 | 81.0 | 0.09/0.40/0.55 | 40.0 | 25.0 | 0.790/1.533 |

#### zh · SEG

| 模型 | 输入 | MAE s | MedAE s | ≤0.3 s % | ≤0.1 s % | >1 s % | 行首 MAE s | 行首 ≤0.3 s % | 任务失败 % | 整首崩溃 % |
|---|---|---|---|---|---|---|---|---|---|---|
| (baseline) noisy LRC prior, no audio | - | 0.38 | 0.284 | 51.9 | 19.5 | 6.4 | 0.18 | 82.9 | 0.0 | – |
| Dolphin base CTC | mix | 0.05 | 0.032 | 99.2 | 94.3 | 0.1 | 0.07 | 96.8 | 0.0 | 0.0 |
| Dolphin small CTC | mix | 0.05 | 0.032 | 98.7 | 94.2 | 0.6 | 0.09 | 93.7 | 0.0 | 0.0 |
| MMS_FA CTC (NC) | mix | 0.05 | 0.028 | 98.1 | 92.2 | 0.5 | 0.09 | 95.6 | 0.0 | 0.0 |
| wav2vec2-xlsr-53-zh-cn CTC | mix | 0.14 | 0.041 | 90.5 | 78.9 | 3.5 | 0.20 | 84.5 | 0.0 | 0.0 |
| stable-ts + Whisper large-v3-turbo | mix | 0.28 | 0.148 | 75.5 | 31.6 | 5.8 | 0.93 | 18.6 | 0.0 | 0.0 |
| Apple SpeechTranscriber + text match | mix | 0.36 | 0.093 | 75.3 | 51.7 | 9.9 | 0.72 | 43.2 | 0.0 | 0.0 |
| Qwen3-FA 0.6B (MLX 4-bit) | mix | 0.45 | 0.070 | 68.8 | 56.1 | 16.0 | 0.46 | 61.1 | 0.0 | 5.9 |
| Qwen3-FA 0.6B (PyTorch bf16, MPS) | mix | 0.48 | 0.073 | 68.4 | 55.3 | 17.1 | 0.50 | 60.3 | 0.0 | 5.9 |
| FunASR fa-zh | mix | 0.39 | 0.144 | 62.7 | 37.8 | 9.0 | 0.46 | 62.3 | 0.0 | 5.9 |
| Dolphin base CTC | MDX Voc_FT | 0.04 | 0.032 | 99.6 | 95.0 | 0.2 | 0.06 | 98.0 | 0.0 | 0.0 |
| MMS_FA CTC (NC) | MDX Voc_FT | 0.04 | 0.027 | 99.5 | 94.7 | 0.1 | 0.04 | 98.4 | 0.0 | 0.0 |
| wav2vec2-xlsr-53-zh-cn CTC | MDX Voc_FT | 0.04 | 0.029 | 99.4 | 92.1 | 0.1 | 0.04 | 98.0 | 0.0 | 0.0 |
| Dolphin small CTC | MDX Voc_FT | 0.05 | 0.033 | 98.9 | 94.6 | 0.4 | 0.09 | 94.0 | 0.0 | 0.0 |
| Qwen3-FA 0.6B (PyTorch bf16, MPS) | MDX Voc_FT | 0.08 | 0.036 | 95.2 | 87.0 | 1.5 | 0.10 | 93.2 | 0.0 | 0.0 |
| Qwen3-FA 0.6B + energy-VAD trim (PyTorch) | MDX Voc_FT | 0.09 | 0.037 | 95.1 | 87.0 | 1.7 | 0.11 | 92.9 | 0.0 | 0.0 |
| Qwen3-FA 0.6B (MLX 4-bit) | MDX Voc_FT | 0.08 | 0.038 | 94.9 | 86.0 | 1.4 | 0.10 | 92.9 | 0.0 | 0.0 |
| stable-ts + Whisper large-v3-turbo | MDX Voc_FT | 0.25 | 0.140 | 78.9 | 33.6 | 4.3 | 0.69 | 39.3 | 0.0 | 0.0 |
| Apple SpeechTranscriber + text match | MDX Voc_FT | 0.39 | 0.097 | 72.7 | 50.6 | 12.5 | 0.78 | 36.5 | 1.6 | 0.0 |
| FunASR fa-zh | MDX Voc_FT | 0.33 | 0.147 | 63.5 | 36.4 | 6.4 | 0.27 | 65.5 | 0.0 | 0.0 |
| Dolphin base CTC | htdemucs_ft | 0.04 | 0.032 | 99.5 | 94.9 | 0.1 | 0.06 | 97.2 | 0.0 | 0.0 |
| MMS_FA CTC (NC) | htdemucs_ft | 0.04 | 0.027 | 99.2 | 94.0 | 0.3 | 0.05 | 97.6 | 0.0 | 0.0 |
| wav2vec2-xlsr-53-zh-cn CTC | htdemucs_ft | 0.05 | 0.029 | 98.9 | 90.5 | 0.2 | 0.06 | 96.8 | 0.0 | 0.0 |
| Dolphin small CTC | htdemucs_ft | 0.05 | 0.032 | 98.9 | 94.2 | 0.3 | 0.08 | 94.8 | 0.0 | 0.0 |
| Qwen3-FA 0.6B (MLX 4-bit) | htdemucs_ft | 0.09 | 0.040 | 94.8 | 84.2 | 1.8 | 0.11 | 92.5 | 0.0 | 0.0 |
| Qwen3-FA 0.6B (PyTorch bf16, MPS) | htdemucs_ft | 0.09 | 0.040 | 94.6 | 84.2 | 1.8 | 0.11 | 92.5 | 0.0 | 0.0 |
| Qwen3-FA 0.6B + energy-VAD trim (PyTorch) | htdemucs_ft | 0.09 | 0.040 | 94.6 | 84.7 | 1.8 | 0.11 | 92.5 | 0.0 | 0.0 |
| stable-ts + Whisper large-v3-turbo | htdemucs_ft | 0.25 | 0.141 | 77.9 | 33.9 | 4.4 | 0.70 | 35.3 | 0.0 | 0.0 |
| Apple SpeechTranscriber + text match | htdemucs_ft | 0.44 | 0.111 | 66.5 | 47.4 | 14.5 | 0.80 | 34.9 | 1.6 | 0.0 |
| FunASR fa-zh | htdemucs_ft | 0.33 | 0.145 | 62.7 | 36.4 | 6.6 | 0.30 | 64.7 | 0.0 | 0.0 |
| MMS_FA CTC (NC) | clean vocal | 0.04 | 0.024 | 99.8 | 95.0 | 0.1 | 0.03 | 99.6 | 0.0 | 0.0 |
| Dolphin base CTC | clean vocal | 0.04 | 0.031 | 99.7 | 95.1 | 0.2 | 0.05 | 98.8 | 0.0 | 0.0 |
| wav2vec2-xlsr-53-zh-cn CTC | clean vocal | 0.06 | 0.027 | 99.1 | 93.1 | 0.4 | 0.06 | 98.8 | 0.0 | 0.0 |
| Dolphin small CTC | clean vocal | 0.05 | 0.033 | 98.9 | 93.3 | 0.4 | 0.08 | 94.4 | 0.0 | 0.0 |
| Qwen3-FA 0.6B (PyTorch bf16, MPS) | clean vocal | 0.06 | 0.041 | 98.5 | 88.3 | 0.4 | 0.09 | 95.2 | 0.0 | 0.0 |
| Qwen3-FA 0.6B + energy-VAD trim (PyTorch) | clean vocal | 0.06 | 0.043 | 98.5 | 88.6 | 0.4 | 0.08 | 95.2 | 0.0 | 0.0 |
| Qwen3-FA 0.6B (MLX 4-bit) | clean vocal | 0.06 | 0.042 | 98.3 | 87.4 | 0.4 | 0.09 | 94.8 | 0.0 | 0.0 |
| Apple SpeechTranscriber + text match | clean vocal | 0.23 | 0.080 | 82.5 | 57.2 | 5.2 | 0.63 | 42.5 | 0.0 | 0.0 |
| stable-ts + Whisper large-v3-turbo | clean vocal | 0.26 | 0.147 | 77.9 | 32.3 | 4.8 | 0.72 | 35.7 | 0.0 | 0.0 |
| FunASR fa-zh | clean vocal | 0.30 | 0.143 | 64.3 | 36.9 | 5.2 | 0.23 | 67.5 | 0.0 | 0.0 |

#### zh · LW

| 模型 | 输入 | MAE s | MedAE s | ≤0.3 s % | ≤0.1 s % | >1 s % | 行首 MAE s | 行首 ≤0.3 s % | 任务失败 % | 整首崩溃 % |
|---|---|---|---|---|---|---|---|---|---|---|
| (baseline) noisy LRC prior, no audio | - | 0.38 | 0.284 | 51.9 | 19.5 | 6.4 | 0.18 | 82.9 | 0.0 | – |
| Dolphin base CTC | mix | 0.06 | 0.032 | 97.4 | 91.9 | 1.1 | 0.11 | 92.1 | 0.0 | 0.0 |
| Dolphin small CTC | mix | 0.08 | 0.033 | 96.2 | 91.0 | 1.9 | 0.18 | 85.3 | 0.0 | 0.0 |
| MMS_FA CTC (NC) | mix | 0.08 | 0.029 | 95.5 | 89.6 | 1.8 | 0.07 | 96.0 | 0.0 | 0.0 |
| wav2vec2-xlsr-53-zh-cn CTC | mix | 0.18 | 0.041 | 87.0 | 75.1 | 5.5 | 0.16 | 86.5 | 0.0 | 0.0 |
| Apple SpeechTranscriber + text match | mix | 0.19 | 0.069 | 86.5 | 62.1 | 2.6 | 0.15 | 84.9 | 3.2 | 0.0 |
| stable-ts + Whisper large-v3-turbo | mix | 0.20 | 0.128 | 82.0 | 38.9 | 2.0 | 0.37 | 59.9 | 0.0 | 0.0 |
| FunASR fa-zh | mix | 0.28 | 0.122 | 70.6 | 40.9 | 6.0 | 0.22 | 72.6 | 0.0 | 0.0 |
| Qwen3-FA 0.6B (PyTorch bf16, MPS) | mix | 0.46 | 0.071 | 67.1 | 55.0 | 19.1 | 0.59 | 40.5 | 0.0 | 5.9 |
| Qwen3-FA 0.6B (MLX 4-bit) | mix | 0.46 | 0.075 | 66.0 | 54.3 | 19.8 | 0.59 | 40.1 | 0.0 | 5.9 |
| Dolphin base CTC | MDX Voc_FT | 0.06 | 0.032 | 98.3 | 93.6 | 0.9 | 0.10 | 93.7 | 0.0 | 0.0 |
| MMS_FA CTC (NC) | MDX Voc_FT | 0.06 | 0.027 | 97.9 | 93.0 | 0.8 | 0.07 | 96.0 | 0.0 | 0.0 |
| Dolphin small CTC | MDX Voc_FT | 0.06 | 0.033 | 97.4 | 92.4 | 1.4 | 0.14 | 89.3 | 0.0 | 0.0 |
| wav2vec2-xlsr-53-zh-cn CTC | MDX Voc_FT | 0.07 | 0.029 | 97.2 | 90.8 | 1.8 | 0.06 | 96.4 | 0.0 | 0.0 |
| Qwen3-FA 0.6B + energy-VAD trim (PyTorch) | MDX Voc_FT | 0.09 | 0.038 | 94.0 | 86.1 | 2.0 | 0.21 | 81.0 | 0.0 | 0.0 |
| Qwen3-FA 0.6B (MLX 4-bit) | MDX Voc_FT | 0.09 | 0.038 | 93.9 | 85.0 | 1.9 | 0.21 | 82.1 | 0.0 | 0.0 |
| Qwen3-FA 0.6B (PyTorch bf16, MPS) | MDX Voc_FT | 0.10 | 0.038 | 93.8 | 85.3 | 2.0 | 0.21 | 81.8 | 0.0 | 0.0 |
| Apple SpeechTranscriber + text match | MDX Voc_FT | 0.13 | 0.065 | 88.4 | 64.0 | 1.1 | 0.13 | 86.5 | 3.2 | 0.0 |
| stable-ts + Whisper large-v3-turbo | MDX Voc_FT | 0.18 | 0.121 | 85.4 | 40.8 | 1.1 | 0.27 | 74.6 | 0.0 | 0.0 |
| FunASR fa-zh | MDX Voc_FT | 0.30 | 0.134 | 66.9 | 39.0 | 6.7 | 0.26 | 67.5 | 0.0 | 0.0 |
| MMS_FA CTC (NC) | htdemucs_ft | 0.06 | 0.028 | 97.7 | 92.3 | 1.0 | 0.07 | 94.4 | 0.0 | 0.0 |
| Dolphin base CTC | htdemucs_ft | 0.06 | 0.033 | 97.5 | 92.2 | 1.2 | 0.14 | 89.3 | 0.0 | 0.0 |
| Dolphin small CTC | htdemucs_ft | 0.07 | 0.033 | 96.6 | 91.7 | 1.6 | 0.17 | 85.7 | 0.0 | 0.0 |
| wav2vec2-xlsr-53-zh-cn CTC | htdemucs_ft | 0.09 | 0.030 | 95.8 | 89.0 | 2.3 | 0.08 | 94.0 | 0.0 | 0.0 |
| Qwen3-FA 0.6B (PyTorch bf16, MPS) | htdemucs_ft | 0.10 | 0.041 | 93.8 | 83.4 | 2.1 | 0.24 | 79.0 | 0.0 | 0.0 |
| Qwen3-FA 0.6B + energy-VAD trim (PyTorch) | htdemucs_ft | 0.10 | 0.041 | 93.8 | 83.4 | 2.1 | 0.24 | 79.0 | 0.0 | 0.0 |
| Qwen3-FA 0.6B (MLX 4-bit) | htdemucs_ft | 0.10 | 0.041 | 93.5 | 83.0 | 2.2 | 0.24 | 79.0 | 0.0 | 0.0 |
| Apple SpeechTranscriber + text match | htdemucs_ft | 0.16 | 0.065 | 86.0 | 63.4 | 2.3 | 0.18 | 80.6 | 4.0 | 0.0 |
| stable-ts + Whisper large-v3-turbo | htdemucs_ft | 0.18 | 0.121 | 84.2 | 41.3 | 1.3 | 0.27 | 73.4 | 0.0 | 0.0 |
| FunASR fa-zh | htdemucs_ft | 0.30 | 0.128 | 67.9 | 39.3 | 7.5 | 0.25 | 68.2 | 0.0 | 0.0 |
| MMS_FA CTC (NC) | clean vocal | 0.04 | 0.025 | 99.0 | 94.5 | 0.4 | 0.06 | 96.8 | 0.0 | 0.0 |
| Dolphin base CTC | clean vocal | 0.05 | 0.033 | 98.6 | 93.7 | 0.8 | 0.08 | 95.6 | 0.0 | 0.0 |
| wav2vec2-xlsr-53-zh-cn CTC | clean vocal | 0.05 | 0.026 | 98.4 | 92.7 | 0.8 | 0.04 | 97.6 | 0.0 | 0.0 |
| Qwen3-FA 0.6B (PyTorch bf16, MPS) | clean vocal | 0.07 | 0.043 | 97.7 | 87.1 | 0.8 | 0.15 | 89.3 | 0.0 | 0.0 |
| Qwen3-FA 0.6B + energy-VAD trim (PyTorch) | clean vocal | 0.07 | 0.044 | 97.7 | 87.2 | 0.8 | 0.15 | 89.3 | 0.0 | 0.0 |
| Qwen3-FA 0.6B (MLX 4-bit) | clean vocal | 0.07 | 0.043 | 97.4 | 86.8 | 1.0 | 0.16 | 88.1 | 0.0 | 0.0 |
| Dolphin small CTC | clean vocal | 0.07 | 0.033 | 97.0 | 91.5 | 1.5 | 0.18 | 85.7 | 0.0 | 0.0 |
| Apple SpeechTranscriber + text match | clean vocal | 0.13 | 0.065 | 90.9 | 64.7 | 1.0 | 0.14 | 86.9 | 0.4 | 0.0 |
| stable-ts + Whisper large-v3-turbo | clean vocal | 0.19 | 0.126 | 84.6 | 38.6 | 1.3 | 0.25 | 75.4 | 0.0 | 0.0 |
| FunASR fa-zh | clean vocal | 0.33 | 0.150 | 63.9 | 35.3 | 7.8 | 0.27 | 63.5 | 0.0 | 0.0 |

#### zh · FS

| 模型 | 输入 | MAE s | MedAE s | ≤0.3 s % | ≤0.1 s % | >1 s % | 行首 MAE s | 行首 ≤0.3 s % | 任务失败 % | 整首崩溃 % |
|---|---|---|---|---|---|---|---|---|---|---|
| Dolphin small CTC | mix | 0.04 | 0.033 | 99.6 | 94.8 | 0.1 | 0.05 | 98.4 | 0.0 | 0.0 |
| Dolphin base CTC | mix | 0.04 | 0.031 | 99.4 | 94.4 | 0.1 | 0.05 | 98.4 | 0.0 | 0.0 |
| MMS_FA CTC (NC) | mix | 0.05 | 0.027 | 98.2 | 92.6 | 0.4 | 0.09 | 95.6 | 0.0 | 0.0 |
| wav2vec2-xlsr-53-zh-cn CTC | mix | 0.24 | 0.042 | 88.6 | 77.5 | 5.4 | 0.35 | 80.2 | 0.0 | 5.9 |
| Qwen3-FA 0.6B (MLX 4-bit) | mix | 0.77 | 0.067 | 71.5 | 57.1 | 14.2 | 0.90 | 69.0 | 0.0 | 11.8 |
| stable-ts + Whisper large-v3-turbo | mix | 1.22 | 0.178 | 66.0 | 26.3 | 15.7 | 1.97 | 7.5 | 0.0 | 23.5 |
| Apple SpeechTranscriber + text match | mix | 2.64 | 0.127 | 65.3 | 44.2 | 18.5 | 2.74 | 32.5 | 0.0 | 23.5 |
| Qwen3-FA 0.6B (PyTorch bf16, MPS) | mix | 2.45 | 0.086 | 63.6 | 51.9 | 23.9 | 2.32 | 61.5 | 0.0 | 17.6 |
| FunASR fa-zh | mix | 0.88 | 0.408 | 39.6 | 21.3 | 26.7 | 1.00 | 38.5 | 0.0 | 23.5 |
| Dolphin base CTC | MDX Voc_FT | 0.04 | 0.032 | 99.9 | 95.4 | 0.0 | 0.04 | 99.6 | 0.0 | 0.0 |
| MMS_FA CTC (NC) | MDX Voc_FT | 0.04 | 0.025 | 99.8 | 95.0 | 0.1 | 0.04 | 98.4 | 0.0 | 0.0 |
| Dolphin small CTC | MDX Voc_FT | 0.04 | 0.033 | 99.5 | 95.2 | 0.1 | 0.06 | 98.0 | 0.0 | 0.0 |
| wav2vec2-xlsr-53-zh-cn CTC | MDX Voc_FT | 0.04 | 0.028 | 99.3 | 91.9 | 0.1 | 0.05 | 98.4 | 0.0 | 0.0 |
| Qwen3-FA 0.6B (MLX 4-bit) | MDX Voc_FT | 0.08 | 0.039 | 95.9 | 86.5 | 1.2 | 0.09 | 95.6 | 0.0 | 0.0 |
| Qwen3-FA 0.6B (PyTorch bf16, MPS) | MDX Voc_FT | 0.08 | 0.037 | 95.9 | 87.8 | 1.3 | 0.09 | 96.4 | 0.0 | 0.0 |
| FunASR fa-zh | MDX Voc_FT | 0.26 | 0.103 | 75.6 | 48.1 | 5.1 | 0.38 | 71.4 | 0.0 | 0.0 |
| stable-ts + Whisper large-v3-turbo | MDX Voc_FT | 0.97 | 0.152 | 72.0 | 30.9 | 11.2 | 1.58 | 25.8 | 0.0 | 17.6 |
| Apple SpeechTranscriber + text match | MDX Voc_FT | 0.42 | 0.102 | 69.9 | 49.0 | 12.6 | 0.86 | 31.8 | 0.0 | 11.8 |
| Dolphin base CTC | htdemucs_ft | 0.04 | 0.032 | 99.7 | 94.7 | 0.0 | 0.04 | 98.8 | 0.0 | 0.0 |
| Dolphin small CTC | htdemucs_ft | 0.04 | 0.032 | 99.7 | 95.0 | 0.1 | 0.06 | 98.4 | 0.0 | 0.0 |
| MMS_FA CTC (NC) | htdemucs_ft | 0.04 | 0.026 | 99.3 | 94.0 | 0.1 | 0.05 | 97.6 | 0.0 | 0.0 |
| wav2vec2-xlsr-53-zh-cn CTC | htdemucs_ft | 0.05 | 0.028 | 99.0 | 90.8 | 0.2 | 0.06 | 97.2 | 0.0 | 0.0 |
| Qwen3-FA 0.6B (MLX 4-bit) | htdemucs_ft | 0.09 | 0.040 | 95.0 | 84.1 | 1.4 | 0.11 | 93.7 | 0.0 | 0.0 |
| Qwen3-FA 0.6B (PyTorch bf16, MPS) | htdemucs_ft | 0.09 | 0.040 | 94.9 | 84.4 | 1.3 | 0.08 | 95.2 | 0.0 | 0.0 |
| stable-ts + Whisper large-v3-turbo | htdemucs_ft | 2.04 | 0.168 | 67.6 | 29.4 | 16.3 | 2.51 | 25.8 | 0.0 | 23.5 |
| Apple SpeechTranscriber + text match | htdemucs_ft | 0.77 | 0.141 | 62.2 | 42.5 | 19.9 | 1.10 | 30.9 | 0.0 | 17.6 |
| FunASR fa-zh | htdemucs_ft | 0.53 | 0.230 | 54.8 | 31.0 | 15.1 | 0.78 | 49.6 | 0.0 | 11.8 |
| Dolphin base CTC | clean vocal | 0.04 | 0.032 | 100.0 | 95.1 | 0.0 | 0.04 | 100.0 | 0.0 | 0.0 |
| MMS_FA CTC (NC) | clean vocal | 0.04 | 0.023 | 99.8 | 94.8 | 0.0 | 0.03 | 99.2 | 0.0 | 0.0 |
| Dolphin small CTC | clean vocal | 0.05 | 0.033 | 99.1 | 93.9 | 0.2 | 0.08 | 96.8 | 0.0 | 0.0 |
| Qwen3-FA 0.6B (PyTorch bf16, MPS) | clean vocal | 0.05 | 0.040 | 98.8 | 89.5 | 0.1 | 0.05 | 98.8 | 0.0 | 0.0 |
| Qwen3-FA 0.6B (MLX 4-bit) | clean vocal | 0.06 | 0.040 | 98.8 | 88.3 | 0.1 | 0.08 | 97.2 | 0.0 | 0.0 |
| wav2vec2-xlsr-53-zh-cn CTC | clean vocal | 0.14 | 0.027 | 97.2 | 91.0 | 2.1 | 0.13 | 96.8 | 0.0 | 0.0 |
| FunASR fa-zh | clean vocal | 0.12 | 0.074 | 92.2 | 62.2 | 0.9 | 0.10 | 93.2 | 0.0 | 0.0 |
| Apple SpeechTranscriber + text match | clean vocal | 0.23 | 0.080 | 82.4 | 57.4 | 5.9 | 0.70 | 36.1 | 0.0 | 0.0 |
| stable-ts + Whisper large-v3-turbo | clean vocal | 1.09 | 0.163 | 71.0 | 27.8 | 12.1 | 1.57 | 25.8 | 0.0 | 17.6 |

#### zh · 实时窗口（10 s 窗，前 5 行；不校正时整体偏移中位 0.98 s）

| 模型 | 输入 | 窗口数 | 失败 % | 行首误差中位 s | ≤0.3 s % | ≤0.5 s % | ≤1 s % | 偏移估计误差中位（1/3/5 行）s | 3 行后误差≤0.3 s 的歌 % | 5 行后 % | 每窗耗时 中位/p95 s |
|---|---|---|---|---|---|---|---|---|---|---|---|
| Dolphin base CTC | mix | 85 | 0.0 | 0.033 | 89.4 | 90.6 | 90.6 | 0.02/0.02/0.02 | 100.0 | 100.0 | 0.138/0.188 |
| Dolphin small CTC | mix | 85 | 0.0 | 0.033 | 83.5 | 85.9 | 85.9 | 0.02/0.02/0.02 | 94.1 | 94.1 | 0.115/0.139 |
| wav2vec2-xlsr-53-zh-cn CTC | mix | 85 | 0.0 | 0.042 | 72.9 | 72.9 | 80.0 | 0.05/0.03/0.03 | 76.5 | 82.4 | 0.164/0.180 |
| MMS_FA CTC (NC) | mix | 85 | 0.0 | 0.041 | 71.8 | 71.8 | 74.1 | 0.04/0.03/0.03 | 88.2 | 82.4 | 0.361/0.443 |
| Apple SpeechTranscriber + text match | mix | 85 | 0.0 | 0.093 | 61.2 | 65.9 | 85.9 | 0.04/0.07/0.04 | 70.6 | 76.5 | 0.271/0.301 |
| stable-ts + Whisper large-v3-turbo | mix | 85 | 0.0 | 0.380 | 45.9 | 58.8 | 88.2 | 0.17/0.37/0.30 | 41.2 | 52.9 | 1.543/2.985 |
| FunASR fa-zh | mix | 85 | 0.0 | 0.589 | 28.2 | 41.2 | 54.1 | 0.34/0.50/1.01 | 35.3 | 29.4 | 0.252/0.296 |
| Qwen3-FA 0.6B (MLX 4-bit) | mix | 85 | 0.0 | 1.548 | 25.9 | 31.8 | 40.0 | 0.45/1.64/2.76 | 23.5 | 11.8 | 0.413/0.539 |
| Qwen3-FA 0.6B (PyTorch bf16, MPS) | mix | 85 | 0.0 | 1.548 | 25.9 | 31.8 | 40.0 | 0.45/1.64/2.76 | 23.5 | 11.8 | 0.635/0.811 |
| Dolphin base CTC | MDX Voc_FT | 85 | 0.0 | 0.033 | 92.9 | 92.9 | 92.9 | 0.02/0.02/0.02 | 100.0 | 100.0 | 0.073/0.096 |
| wav2vec2-xlsr-53-zh-cn CTC | MDX Voc_FT | 85 | 0.0 | 0.019 | 88.2 | 88.2 | 89.4 | 0.02/0.02/0.02 | 94.1 | 100.0 | 0.220/0.280 |
| Dolphin small CTC | MDX Voc_FT | 85 | 0.0 | 0.020 | 87.1 | 89.4 | 90.6 | 0.02/0.02/0.01 | 100.0 | 100.0 | 0.252/0.274 |
| MMS_FA CTC (NC) | MDX Voc_FT | 85 | 0.0 | 0.028 | 77.6 | 77.6 | 77.6 | 0.03/0.03/0.02 | 88.2 | 88.2 | 0.397/0.435 |
| stable-ts + Whisper large-v3-turbo | MDX Voc_FT | 85 | 0.0 | 0.084 | 71.8 | 74.1 | 89.4 | 0.07/0.05/0.03 | 82.4 | 82.4 | 1.496/2.882 |
| Apple SpeechTranscriber + text match | MDX Voc_FT | 85 | 1.2 | 0.114 | 62.4 | 65.9 | 82.4 | 0.06/0.09/0.10 | 64.7 | 58.8 | 0.276/0.293 |
| Qwen3-FA 0.6B (MLX 4-bit) | MDX Voc_FT | 85 | 0.0 | 0.063 | 57.6 | 58.8 | 60.0 | 0.04/0.05/1.55 | 64.7 | 47.1 | 0.394/0.480 |
| Qwen3-FA 0.6B (PyTorch bf16, MPS) | MDX Voc_FT | 85 | 0.0 | 0.063 | 57.6 | 57.6 | 58.8 | 0.04/0.05/1.55 | 64.7 | 47.1 | 0.611/0.708 |
| Qwen3-FA 0.6B + energy-VAD trim (PyTorch) | MDX Voc_FT | 85 | 0.0 | 0.064 | 57.6 | 57.6 | 58.8 | 0.03/0.05/1.55 | 64.7 | 47.1 | 0.522/0.915 |
| FunASR fa-zh | MDX Voc_FT | 85 | 0.0 | 0.595 | 29.4 | 44.7 | 51.8 | 0.32/1.22/1.12 | 35.3 | 29.4 | 0.371/0.443 |
| Dolphin base CTC | htdemucs_ft | 85 | 0.0 | 0.034 | 85.9 | 85.9 | 87.1 | 0.02/0.02/0.02 | 100.0 | 94.1 | 0.050/0.058 |
| wav2vec2-xlsr-53-zh-cn CTC | htdemucs_ft | 85 | 0.0 | 0.022 | 84.7 | 84.7 | 85.9 | 0.02/0.02/0.02 | 88.2 | 100.0 | 0.170/0.194 |
| Dolphin small CTC | htdemucs_ft | 85 | 0.0 | 0.028 | 82.4 | 85.9 | 87.1 | 0.03/0.02/0.01 | 88.2 | 88.2 | 0.251/0.276 |
| MMS_FA CTC (NC) | htdemucs_ft | 85 | 0.0 | 0.038 | 76.5 | 76.5 | 76.5 | 0.04/0.03/0.03 | 94.1 | 88.2 | 0.396/0.444 |
| stable-ts + Whisper large-v3-turbo | htdemucs_ft | 85 | 0.0 | 0.114 | 69.4 | 72.9 | 90.6 | 0.10/0.08/0.03 | 82.4 | 88.2 | 1.704/3.544 |
| Qwen3-FA 0.6B (MLX 4-bit) | htdemucs_ft | 85 | 0.0 | 0.074 | 57.6 | 57.6 | 60.0 | 0.05/0.07/2.02 | 64.7 | 47.1 | 0.409/0.483 |
| Qwen3-FA 0.6B (PyTorch bf16, MPS) | htdemucs_ft | 85 | 0.0 | 0.074 | 57.6 | 57.6 | 60.0 | 0.05/0.07/2.02 | 64.7 | 47.1 | 0.608/0.671 |
| Qwen3-FA 0.6B + energy-VAD trim (PyTorch) | htdemucs_ft | 85 | 0.0 | 0.074 | 57.6 | 57.6 | 60.0 | 0.05/0.07/2.02 | 64.7 | 47.1 | 0.321/0.687 |
| Apple SpeechTranscriber + text match | htdemucs_ft | 85 | 2.4 | 0.134 | 55.3 | 61.2 | 78.8 | 0.07/0.07/0.08 | 70.6 | 58.8 | 0.284/0.362 |
| FunASR fa-zh | htdemucs_ft | 85 | 0.0 | 0.790 | 29.4 | 44.7 | 50.6 | 0.34/1.22/1.10 | 35.3 | 29.4 | 0.308/0.436 |
| Dolphin base CTC | clean vocal | 85 | 0.0 | 0.032 | 98.8 | 98.8 | 98.8 | 0.03/0.03/0.03 | 100.0 | 100.0 | 0.059/0.084 |
| wav2vec2-xlsr-53-zh-cn CTC | clean vocal | 85 | 0.0 | 0.019 | 89.4 | 89.4 | 90.6 | 0.02/0.01/0.01 | 94.1 | 100.0 | 0.168/0.179 |
| MMS_FA CTC (NC) | clean vocal | 85 | 0.0 | 0.020 | 85.9 | 85.9 | 85.9 | 0.02/0.02/0.02 | 100.0 | 100.0 | 0.387/0.449 |
| Dolphin small CTC | clean vocal | 85 | 0.0 | 0.029 | 83.5 | 87.1 | 88.2 | 0.03/0.02/0.01 | 94.1 | 94.1 | 0.255/0.287 |
| stable-ts + Whisper large-v3-turbo | clean vocal | 85 | 0.0 | 0.094 | 71.8 | 75.3 | 92.9 | 0.08/0.05/0.03 | 88.2 | 94.1 | 0.856/1.711 |
| Qwen3-FA 0.6B (PyTorch bf16, MPS) | clean vocal | 85 | 0.0 | 0.050 | 68.2 | 68.2 | 68.2 | 0.04/0.05/0.06 | 82.4 | 70.6 | 0.596/0.658 |
| Qwen3-FA 0.6B + energy-VAD trim (PyTorch) | clean vocal | 85 | 0.0 | 0.046 | 68.2 | 68.2 | 68.2 | 0.03/0.04/0.05 | 82.4 | 70.6 | 0.131/0.299 |
| Qwen3-FA 0.6B (MLX 4-bit) | clean vocal | 85 | 0.0 | 0.060 | 64.7 | 64.7 | 64.7 | 0.05/0.05/0.06 | 82.4 | 64.7 | 0.395/0.463 |
| Apple SpeechTranscriber + text match | clean vocal | 85 | 0.0 | 0.128 | 58.8 | 64.7 | 82.4 | 0.07/0.13/0.13 | 58.8 | 58.8 | 0.263/0.335 |
| FunASR fa-zh | clean vocal | 85 | 0.0 | 0.536 | 28.2 | 47.1 | 52.9 | 0.34/0.48/1.69 | 29.4 | 29.4 | 0.320/0.409 |

#### zhgt · SEG

| 模型 | 输入 | MAE s | MedAE s | ≤0.3 s % | ≤0.1 s % | >1 s % | 行首 MAE s | 行首 ≤0.3 s % | 任务失败 % | 整首崩溃 % |
|---|---|---|---|---|---|---|---|---|---|---|
| (baseline) noisy LRC prior, no audio | - | 0.62 | 0.459 | 35.0 | 12.7 | 19.2 | 0.19 | 79.3 | 0.0 | – |
| Dolphin base CTC | clean vocal | 0.06 | 0.051 | 99.6 | 85.4 | 0.1 | 0.08 | 99.2 | 0.0 | 0.0 |
| MMS_FA CTC (NC) | clean vocal | 0.05 | 0.042 | 99.6 | 89.3 | 0.1 | 0.04 | 99.6 | 0.0 | 0.0 |
| Dolphin small CTC | clean vocal | 0.06 | 0.047 | 99.0 | 86.6 | 0.2 | 0.10 | 96.1 | 0.0 | 0.0 |
| wav2vec2-xlsr-53-zh-cn CTC | clean vocal | 0.13 | 0.058 | 97.9 | 80.6 | 1.3 | 0.13 | 98.0 | 0.0 | 5.3 |
| Qwen3-FA 0.6B (MLX 4-bit) | clean vocal | 0.06 | 0.030 | 97.4 | 91.2 | 0.4 | 0.05 | 97.6 | 0.0 | 0.0 |
| Qwen3-FA 0.6B (PyTorch bf16, MPS) | clean vocal | 0.06 | 0.030 | 97.3 | 90.9 | 0.5 | 0.06 | 96.9 | 0.0 | 0.0 |
| Apple SpeechTranscriber + text match | clean vocal | 0.21 | 0.073 | 82.6 | 59.5 | 4.6 | 0.48 | 63.2 | 0.0 | 0.0 |
| stable-ts + Whisper large-v3-turbo | clean vocal | 0.26 | 0.140 | 77.2 | 35.9 | 4.6 | 0.77 | 33.3 | 0.0 | 0.0 |
| FunASR fa-zh | clean vocal | 0.44 | 0.250 | 54.0 | 17.7 | 9.7 | 0.33 | 58.1 | 0.0 | 0.0 |

#### zhgt · LW

| 模型 | 输入 | MAE s | MedAE s | ≤0.3 s % | ≤0.1 s % | >1 s % | 行首 MAE s | 行首 ≤0.3 s % | 任务失败 % | 整首崩溃 % |
|---|---|---|---|---|---|---|---|---|---|---|
| (baseline) noisy LRC prior, no audio | - | 0.62 | 0.459 | 35.0 | 12.7 | 19.2 | 0.19 | 79.3 | 0.0 | – |
| Dolphin base CTC | clean vocal | 0.06 | 0.051 | 99.5 | 85.2 | 0.2 | 0.09 | 98.2 | 0.0 | 0.0 |
| MMS_FA CTC (NC) | clean vocal | 0.06 | 0.042 | 99.3 | 89.3 | 0.2 | 0.05 | 98.6 | 0.0 | 0.0 |
| Dolphin small CTC | clean vocal | 0.07 | 0.047 | 98.3 | 85.8 | 0.6 | 0.17 | 89.0 | 0.0 | 0.0 |
| wav2vec2-xlsr-53-zh-cn CTC | clean vocal | 0.09 | 0.057 | 98.2 | 80.8 | 1.0 | 0.05 | 99.0 | 0.0 | 0.0 |
| Qwen3-FA 0.6B (MLX 4-bit) | clean vocal | 0.06 | 0.030 | 97.0 | 90.5 | 0.7 | 0.09 | 93.5 | 0.0 | 0.0 |
| Qwen3-FA 0.6B (PyTorch bf16, MPS) | clean vocal | 0.06 | 0.029 | 97.0 | 90.6 | 0.7 | 0.10 | 92.9 | 0.0 | 0.0 |
| Apple SpeechTranscriber + text match | clean vocal | 0.18 | 0.067 | 85.9 | 62.1 | 3.2 | 0.10 | 95.7 | 0.0 | 0.0 |
| stable-ts + Whisper large-v3-turbo | clean vocal | 0.22 | 0.130 | 80.7 | 38.2 | 2.9 | 0.32 | 72.4 | 0.0 | 0.0 |
| FunASR fa-zh | clean vocal | 0.38 | 0.200 | 61.9 | 22.1 | 7.7 | 0.28 | 69.5 | 0.0 | 0.0 |

#### zhgt · FS

| 模型 | 输入 | MAE s | MedAE s | ≤0.3 s % | ≤0.1 s % | >1 s % | 行首 MAE s | 行首 ≤0.3 s % | 任务失败 % | 整首崩溃 % |
|---|---|---|---|---|---|---|---|---|---|---|
| Dolphin base CTC | clean vocal | 0.06 | 0.050 | 99.7 | 85.5 | 0.0 | 0.07 | 100.0 | 0.0 | 0.0 |
| MMS_FA CTC (NC) | clean vocal | 0.05 | 0.042 | 99.6 | 89.1 | 0.0 | 0.04 | 99.2 | 0.0 | 0.0 |
| Dolphin small CTC | clean vocal | 0.06 | 0.047 | 99.4 | 87.3 | 0.0 | 0.07 | 99.8 | 0.0 | 0.0 |
| wav2vec2-xlsr-53-zh-cn CTC | clean vocal | 0.19 | 0.057 | 96.7 | 80.6 | 2.0 | 0.23 | 96.9 | 0.0 | 10.5 |
| Qwen3-FA 0.6B (PyTorch fp32, CPU; FS only) | clean vocal | 0.10 | 0.030 | 95.5 | 89.4 | 1.4 | 0.11 | 95.5 | 0.0 | 0.0 |
| Qwen3-FA 0.6B (MLX 4-bit) | clean vocal | 0.11 | 0.030 | 95.3 | 89.0 | 1.6 | 0.12 | 95.5 | 0.0 | 0.0 |
| Apple SpeechTranscriber + text match | clean vocal | 0.84 | 0.074 | 81.2 | 58.7 | 6.5 | 1.59 | 44.1 | 0.0 | 2.6 |
| FunASR fa-zh | clean vocal | 0.29 | 0.146 | 76.7 | 30.9 | 5.7 | 0.40 | 73.2 | 0.0 | 0.0 |
| stable-ts + Whisper large-v3-turbo | clean vocal | 0.33 | 0.144 | 75.1 | 34.3 | 6.5 | 1.10 | 12.0 | 0.0 | 2.6 |

#### zhgt · 实时窗口（10 s 窗，前 5 行；不校正时整体偏移中位 0.95 s）

| 模型 | 输入 | 窗口数 | 失败 % | 行首误差中位 s | ≤0.3 s % | ≤0.5 s % | ≤1 s % | 偏移估计误差中位（1/3/5 行）s | 3 行后误差≤0.3 s 的歌 % | 5 行后 % | 每窗耗时 中位/p95 s |
|---|---|---|---|---|---|---|---|---|---|---|---|
| Dolphin base CTC | clean vocal | 187 | 0.0 | 0.084 | 96.8 | 96.8 | 96.8 | 0.12/0.08/0.08 | 100.0 | 100.0 | 0.209/0.259 |
| wav2vec2-xlsr-53-zh-cn CTC | clean vocal | 187 | 0.0 | 0.040 | 92.5 | 93.0 | 93.6 | 0.06/0.04/0.03 | 94.7 | 97.4 | 0.565/0.642 |
| Dolphin small CTC | clean vocal | 187 | 0.0 | 0.088 | 87.7 | 87.7 | 88.2 | 0.12/0.08/0.07 | 94.7 | 100.0 | 0.314/0.419 |
| MMS_FA CTC (NC) | clean vocal | 187 | 0.0 | 0.040 | 81.3 | 81.3 | 81.3 | 0.04/0.03/0.03 | 81.6 | 81.6 | 0.431/0.587 |
| stable-ts + Whisper large-v3-turbo | clean vocal | 187 | 0.0 | 0.172 | 65.8 | 71.1 | 94.1 | 0.18/0.12/0.12 | 76.3 | 76.3 | 0.745/1.546 |
| Apple SpeechTranscriber + text match | clean vocal | 187 | 0.5 | 0.131 | 62.6 | 62.6 | 77.0 | 0.06/0.09/0.13 | 65.8 | 57.9 | 0.368/0.462 |
| Qwen3-FA 0.6B (PyTorch bf16, MPS) | clean vocal | 187 | 0.0 | 0.036 | 62.6 | 62.6 | 62.6 | 0.00/0.03/0.04 | 63.2 | 57.9 | 0.254/0.325 |
| Qwen3-FA 0.6B (MLX 4-bit) | clean vocal | 187 | 0.0 | 0.037 | 61.5 | 61.5 | 61.5 | 0.00/0.04/0.04 | 63.2 | 55.3 | 0.103/0.113 |
| FunASR fa-zh | clean vocal | 187 | 0.0 | 1.462 | 25.1 | 35.3 | 46.5 | 0.31/1.93/1.93 | 21.1 | 21.1 | 0.268/0.310 |

#### 运行时与内存（M3 Max；RTF = 计算时间 / 处理的音频时长，不含加载）

| 模型 | 语言 | RTF 整首(FS) | RTF 分段(SEG) | RTF 单行(LW) | 加载 s | 进程峰值内存 GB | 加速器峰值 GB |
|---|---|---|---|---|---|---|---|
| Apple SpeechTranscriber + text match | en | 0.0084 | 0.0138 | 0.0228 | 0.1 | 0.30 | 0.00 |
| MMS_FA CTC (NC) | en | 0.0220 | 0.0182 | 0.0180 | 4.3 | 5.69 | 5.28 |
| Qwen3-FA 0.6B (MLX 4-bit) | en | 0.0119 | 0.0140 | 0.0317 | 2.3 | 6.60 | 3.80 |
| Qwen3-FA 0.6B (PyTorch bf16, MPS) | en | – | 0.0141 | 0.0397 | 7.6 | 52.19 | 8.96 |
| Qwen3-FA 0.6B (PyTorch fp32, CPU; FS only) | en | 0.0824 | – | – | 7.6 | 10.53 | 0.00 |
| Qwen3-FA 0.6B + energy-VAD trim (PyTorch) | en | – | 0.0379 | 0.0761 | 7.0 | 17.25 | 9.60 |
| stable-ts + Whisper large-v3-turbo | en | 0.0483 | 0.0600 | 0.1889 | 2.0 | 5.36 | 4.63 |
| wav2vec2-base-960h CTC | en | 0.0215 | 0.0183 | 0.0283 | 1.4 | 5.33 | 3.83 |
| wav2vec2-large-960h-lv60-self CTC | en | 0.0243 | 0.0182 | 0.0180 | 13.4 | 6.40 | 5.35 |
| Apple SpeechTranscriber + text match | zh | 0.0227 | 0.0293 | 0.0316 | 0.2 | 0.26 | 0.00 |
| Dolphin base CTC | zh | 0.0072 | 0.0065 | 0.0101 | 9.4 | 6.04 | 2.68 |
| Dolphin small CTC | zh | 0.0212 | 0.0211 | 0.0331 | 13.1 | 6.26 | 3.75 |
| FunASR fa-zh | zh | 0.0187 | 0.0211 | 0.0545 | 6.2 | 1.27 | 0.00 |
| MMS_FA CTC (NC) | zh | 0.0397 | 0.0365 | 0.0520 | 4.9 | 6.37 | 5.62 |
| Qwen3-FA 0.6B (MLX 4-bit) | zh | 0.0166 | 0.0270 | 0.0543 | 3.1 | 4.74 | 2.85 |
| Qwen3-FA 0.6B (PyTorch bf16, MPS) | zh | 0.0302 | 0.0420 | 0.0945 | 10.5 | 18.10 | 12.13 |
| Qwen3-FA 0.6B + energy-VAD trim (PyTorch) | zh | – | 0.0269 | 0.0546 | 7.3 | 13.28 | 7.04 |
| stable-ts + Whisper large-v3-turbo | zh | 0.0625 | 0.0884 | 0.2571 | 2.7 | 4.89 | 4.09 |
| wav2vec2-xlsr-53-zh-cn CTC | zh | 0.0244 | 0.0232 | 0.0222 | 3.7 | 7.73 | 5.61 |

#### 人声分离耗时

| 分离器 | 语言 | 首数 | 音频总长 min | 每首耗时 中位 s | RTF（总计算/总时长） | 加载 s |
|---|---|---|---|---|---|---|
| htdemucs_ft | en | 20 | 72.2 | 63.7 | 0.309 | 112.6 |
| htdemucs_ft | zh | 17 | 19.6 | 34.1 | 0.559 | 4.2 |
| mdx | en | 20 | 72.2 | 30.6 | 0.143 | 3.1 |
| mdx | zh | 17 | 19.6 | 19.6 | 0.386 | 3.2 |

#### 单独计时（无并发；htdemucs_ft 人声；不含模型加载）

| 模型 | 语言 | RT 每窗（10 s）中位 s | RT p95 s | SEG RTF | 每段（≤25 s）中位 s | 加载 s | 进程峰值内存 GB | 加速器峰值 GB |
|---|---|---|---|---|---|---|---|---|
| Apple SpeechTranscriber + text match | en | 0.132 | 0.196 | 0.0114 | 0.223 | 0.1 | 0.26 | 0.00 |
| MMS_FA CTC (NC) | en | 0.086 | 0.095 | 0.0118 | 0.262 | 3.1 | 4.42 | 3.52 |
| Qwen3-FA 0.6B (MLX 4-bit) | en | 0.093 | 0.103 | 0.0078 | 0.170 | 1.3 | 3.56 | 2.20 |
| Qwen3-FA 0.6B (PyTorch bf16, MPS) | en | 0.162 | 0.182 | 0.0155 | 0.302 | 4.7 | 13.10 | 8.38 |
| stable-ts + Whisper large-v3-turbo | en | 0.509 | 0.995 | 0.0437 | 0.594 | 1.7 | 4.26 | 3.63 |
| wav2vec2-base-960h CTC | en | 0.048 | 0.065 | 0.0060 | 0.132 | 0.9 | 3.90 | 3.20 |
| wav2vec2-large-960h-lv60-self CTC | en | 0.086 | 0.101 | 0.0119 | 0.269 | 3.5 | 5.07 | 4.54 |
| Apple SpeechTranscriber + text match | zh | 0.225 | 0.238 | 0.0193 | 0.410 | 0.1 | 0.23 | 0.00 |
| Dolphin base CTC | zh | 0.026 | 0.029 | 0.0028 | 0.054 | 4.6 | 3.06 | 1.61 |
| Dolphin small CTC | zh | 0.060 | 0.072 | 0.0069 | 0.142 | 5.7 | 4.68 | 2.64 |
| FunASR fa-zh | zh | 0.187 | 0.192 | 0.0121 | 0.245 | 4.1 | 0.79 | 0.00 |
| MMS_FA CTC (NC) | zh | 0.095 | 0.113 | 0.0133 | 0.284 | 2.9 | 4.39 | 3.52 |
| Qwen3-FA 0.6B (MLX 4-bit) | zh | 0.083 | 0.089 | 0.0070 | 0.146 | 1.3 | 3.33 | 2.20 |
| Qwen3-FA 0.6B (PyTorch bf16, MPS) | zh | 0.130 | 0.176 | 0.0131 | 0.263 | 4.7 | 7.51 | 5.01 |
| stable-ts + Whisper large-v3-turbo | zh | 0.485 | 0.968 | 0.0304 | 0.494 | 1.4 | 4.20 | 3.68 |
| wav2vec2-xlsr-53-zh-cn CTC | zh | 0.101 | 0.120 | 0.0138 | 0.286 | 3.4 | 5.00 | 4.36 |

分离 10 s 窗口的延迟（单独计时）：
- htdemucs_ft：中位 3.592 s，p95 3.615 s（n=12）
- mdx：中位 2.164 s，p95 2.186 s（n=12）
- htdemucs_ft 整首（3 首英语，单独计时）：RTF 0.246，每首 56.0 s
- mdx 整首（3 首英语，单独计时）：RTF 0.146，每首 34.2 s
