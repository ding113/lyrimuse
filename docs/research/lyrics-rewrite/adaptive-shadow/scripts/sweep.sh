#!/bin/bash
# 可读性台批量跑:每个 s 一份调参文件(默认两层阴影一起乘 s,即 overlay.shadowStrength),9 个有必读字的时刻 × 背景组,6 个并行。
#
#   sweep.sh <输出目录> <s ...>
#   例: sweep.sh /tmp/sweep 0.3 0.4 0.5 0.6 0.7 0.8 0.9 1.0 1.1 1.2 1.33      两层一起乘 s 扫一遍(标定用)
#       EXTRA="--adaptive area" sweep.sh /tmp/ad 0.72 1.0 1.35              自适应 × 柔和 / 标准 / 加强
#       EXTRA="--adaptive point" sweep.sh /tmp/adp 0.72 1.0 1.35            网格按逐点取样缩
#   环境变量:BGSET=standard|calibration|all(默认 all);EXTRA=多给 bench 的参数;PARAMS_TEMPLATE=调参文件模板(里面的 @S@ 换成 s)。
#
# 要先编好 lyrimuse/.build/debug/lyrimuse(`swift build`)。别开太多并行:几十个进程一起跑时偶尔有一帧没画上字(p10 = 1.00)。
HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$HERE/../../../../.." && pwd)"
B="$REPO/lyrimuse/.build/debug/lyrimuse"
F="$REPO/lyrimuse/Fixtures/lyrics-stage"
OUT="${1:?用法: sweep.sh <输出目录> <s ...>}"; shift
CASES=("duet-overlap 3.5" "duet-overlap 11.6" "duet-overlap 18.5" "long-notes-latin 16.5" "long-notes-latin 4.0" "cjk-mixed 3.0"
       "cjk-mixed 12.0" "background-carry 2.5" "amll-inline 6.5")
mkdir -p "$OUT/jobs"
n=0
for s in "$@"; do
  if [ -n "${PARAMS_TEMPLATE:-}" ]; then
    sed "s/@S@/$s/g" "$PARAMS_TEMPLATE" > "$OUT/p-$s.json"
  else
    echo "{\"overlay\": {\"overlay\": {\"shadowStrength\": $s}}}" > "$OUT/p-$s.json"
  fi
  for c in "${CASES[@]}"; do
    set -- $c
    d="$OUT/s$s/$1-t$2"
    mkdir -p "$d"
    n=$((n + 1))
    echo "$B --lyrics-stage-render --surface bench --ttml $F/$1.ttml --time $2 --out-dir $d --backgrounds ${BGSET:-all} --params $OUT/p-$s.json ${EXTRA:-} > $d/out.txt 2>&1" > "$OUT/jobs/$n.sh"
  done
done
ls "$OUT"/jobs/*.sh | xargs -n 1 -P 6 sh
echo done
