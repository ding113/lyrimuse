#!/bin/bash
# 悬浮歌词「随背景自动调整」真机测试(13 章 §8.3)。要已经装好、正在跑的 Cantilena,屏幕录制权限已给。
#
#   onscreen.sh <输出目录> [fixture:time ...]
#   例: onscreen.sh /tmp/adaptive-onscreen duet-overlap:3.5 long-notes-latin:4.0 cjk-mixed:12.0
#
# 做什么:
#   1. 编 bgwin、生成背景网页(都放在输出目录里);
#   2. `debug/stage-overlay?…&invisible=1` 把悬浮歌词压到桌面以下(用户屏上看不见),读它的 frame;
#   3. bgwin 在它后面再低一层开自己的背景窗(纯黑、深色网页、深色代码、视频帧、系统自带的几张照片、纹理、白网页、纯白),
#      不挪、不挡用户的任何窗口;
#   4. 每个时刻 × 每种背景:`debug/overlay-backdrop?windows=<背景窗>` 让真取样只读那一扇,`adaptive=1` / `adaptive=0`
#      各等 3.2s 后 `debug/stage-capture` 截一张(只合成悬浮歌词和这扇背景窗);
#   5. 收尾:真取样回到正常(不限窗口)跑 3s,只把 `debug/state` 里的取样状态和读数存下来(不截图);
#      再 `debug/overlay-backdrop?off=1`、`debug/stage-close`,悬浮歌词回到原来的开关、位置和数据源。
#
# 输出:<输出目录>/results.tsv(p10、中位、样本数、贴字 / 大范围倍数(乘完「阴影」那一档)、读数)、每张的 PNG 和 json、
#       state-normal.json。不放音频,不碰播放器。
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$HERE/../../../../.." && pwd)"
F="$REPO/lyrimuse/Fixtures/lyrics-stage"
SCHEME="${SCHEME:-cantilena}"
DBG="$HOME/Library/Caches/io.github.ding113.cantilena/debug"
OUT="${1:?用法: onscreen.sh <输出目录> [fixture:time ...]}"; shift
CASES=("$@")
[ ${#CASES[@]} -eq 0 ] && CASES=("duet-overlap:3.5" "long-notes-latin:4.0" "cjk-mixed:12.0")
mkdir -p "$OUT/bin" "$OUT/bg"

link() { open -g "$SCHEME://debug/$1"; }
wait_file() { for _ in $(seq 1 80); do [ -s "$1" ] && return 0; sleep 0.25; done; return 1; }
state() { rm -f "$DBG/state.json"; link state; wait_file "$DBG/state.json" && sleep 0.3; }

# 1. 工具和背景。
if [ ! -x "$OUT/bin/bgwin" ]; then
  DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode-beta.app/Contents/Developer}" \
    swiftc -O -o "$OUT/bin/bgwin" "$HERE/bgwin.swift" || { echo "bgwin 编不过"; exit 1; }
fi
python3 "$HERE/make-backgrounds.py" "$OUT/bg" > /dev/null || exit 1
# 桌面层再往下 3 层:比调试悬浮歌词(桌面层 − 2,`WindowActivation.invisibleLevel`)还低,都在用户看得见的东西下面。
DESK=$(python3 -c 'import ctypes; cg = ctypes.CDLL("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics"); cg.CGWindowLevelForKey.restype = ctypes.c_int32; print(cg.CGWindowLevelForKey(2))')
BG_LEVEL=$((DESK - 3))

# 不管从哪一步退出,都把调试状态撤掉、悬浮歌词还回去、背景窗关掉。
BGPID=""
cleanup() {
  link "overlay-backdrop?off=1"
  link "stage-close"
  if [ -n "$BGPID" ]; then kill "$BGPID" 2>/dev/null; wait "$BGPID" 2>/dev/null; fi
}
trap cleanup EXIT

# 2. 调试悬浮歌词(压在桌面以下),读 frame,背景窗四周各多 40pt。
first="${CASES[0]}"
link "stage-overlay?ttml=$F/${first%%:*}.ttml&time=${first#*:}&paused=1&invisible=1"
sleep 2
state || { echo "读不到 debug/state"; exit 1; }
FRAME=$(python3 -c "
import json; f = json.load(open('$DBG/state.json'))['overlay']['frame']
print('%d,%d,%d,%d' % (f[0] - 40, f[1] - 40, f[2] + 80, f[3] + 80))") || { echo "悬浮歌词没在屏上"; exit 1; }
echo "背景窗框(AppKit 坐标): $FRAME,层级 $BG_LEVEL" | tee "$OUT/frame.txt"

# 3. 背景窗。照片用系统自带的桌面图片(在就用),不拷贝。
BGS=("pure-black=color:#000000" "page-dark=html:$OUT/bg/page-dark.html" "code-dark=html:$OUT/bg/code-dark.html"
     "video-frame=html:$OUT/bg/video-frame.html")
for p in "Sonoma.heic" ".thumbnails/The Beach.heic" ".thumbnails/Tree.heic"; do
  f="/System/Library/Desktop Pictures/$p"
  [ -f "$f" ] && BGS+=("photo-$(basename "$p" .heic | tr 'A-Z ' 'a-z-')=img:$f")
done
BGS+=("texture=html:$OUT/bg/texture.html" "page-white=html:$OUT/bg/page-white.html" "pure-white=color:#FFFFFF")
SPECS=(); for b in "${BGS[@]}"; do SPECS+=("${b#*=}@$FRAME"); done
BGWIN_LEVEL=$BG_LEVEL "$OUT/bin/bgwin" "${SPECS[@]}" > "$OUT/bgwin.out" 2>&1 &
BGPID=$!
for _ in $(seq 1 60); do grep -q READY "$OUT/bgwin.out" && break; sleep 0.25; done
NAMES=(); IDS=(); i=0
while IFS=$'\t' read -r id spec; do
  [ "$id" = "READY" ] && continue
  NAMES+=("${BGS[$i]%%=*}"); IDS+=("$id"); i=$((i + 1))
done < <(grep -v READY "$OUT/bgwin.out")
[ ${#IDS[@]} -eq ${#BGS[@]} ] || { echo "背景窗没开全: ${#IDS[@]}/${#BGS[@]}"; exit 1; }

# 4. 每个时刻 × 每种背景 × 自适应开 / 关。
printf "case\tbackground\tadaptive\tp10\tmedian\tsamples\ttight\twide\tmean\tbright\ttexture\n" > "$OUT/results.tsv"
for c in "${CASES[@]}"; do
  fx="${c%%:*}"; t="${c#*:}"
  link "stage-overlay?ttml=$F/$fx.ttml&time=$t&paused=1&invisible=1"
  sleep 1.2
  for k in "${!NAMES[@]}"; do
    name="${NAMES[$k]}"; wid="${IDS[$k]}"
    link "overlay-backdrop?windows=$wid"
    for a in 1 0; do
      link "overlay-backdrop?adaptive=$a"
      # 变弱要确认 0.9s、再缓 0.8s;取样器换窗要重开流:3.2s 够停稳。
      sleep 3.2
      cap="${fx}-t${t}-${name}-a${a}"
      rm -f "$DBG/stage-capture/$cap.json" "$DBG/stage-capture/$cap.png"
      link "stage-capture?name=$cap&windows=$wid&pad=24"
      if wait_file "$DBG/stage-capture/$cap.json"; then
        sleep 0.3
        cp "$DBG/stage-capture/$cap.json" "$OUT/" 2>/dev/null
        cp "$DBG/stage-capture/$cap.png" "$OUT/" 2>/dev/null
        python3 - "$OUT/$cap.json" "$fx-t$t" "$name" "$a" >> "$OUT/results.tsv" <<'PY'
import json, sys
path, case, bg, a = sys.argv[1:5]
d = json.load(open(path))
if "error" in d:
    print("\t".join([case, bg, a, "ERROR", d["error"]]))
    sys.exit()
s = d.get("adaptiveShadow", {})
e = s.get("effective", [0, 0])
r = s.get("reading", {})
print("\t".join([case, bg, a, "%.2f" % d.get("p10Contrast", 0), "%.2f" % d.get("medianContrast", 0), str(d.get("samples", 0)),
                 "%.2f" % e[0], "%.2f" % e[1], "%.3f" % r.get("mean", -1), "%.3f" % r.get("bright", -1),
                 "%.3f" % r.get("texture", -1)]))
PY
      else
        printf "%s\t%s\t%s\tTIMEOUT\n" "$fx-t$t" "$name" "$a" >> "$OUT/results.tsv"
      fi
    done
  done
done

# 5. 正常那条路(不限窗口,读的是用户屏上悬浮歌词那一块):只看取样器在跑、有帧、有读数,不截图。
link "overlay-backdrop?off=1"
sleep 3
state && python3 -c "
import json; o = json.load(open('$DBG/state.json'))['overlay']
json.dump(o.get('adaptiveShadow', {}), open('$OUT/state-normal.json', 'w'), indent=2, sort_keys=True)
a = o.get('adaptiveShadow', {}); s = a.get('scene', {})
print('normal path: running=%s frames=%s interval=%s stop=%s reading=%s effective=%s' % (a.get('running'), a.get('frames'),
      a.get('intervalSec'), a.get('stopReason'), s.get('reading'), s.get('effective')))" | tee "$OUT/normal.txt"
echo "done: $OUT/results.tsv"
