#!/bin/bash
# 装机前后核对悬浮歌词的状态有没有变(开关、各屏位置、家屏、锁定、几项自动隐藏、阴影那一档、随背景自动调整、
# 译文 / 读音 / 下一句字号)。
#
#   prefs.sh snapshot <文件>          装机前记一份(文件放在仓库外面,里面有这台机器的屏幕标识)
#   prefs.sh compare <装机前> <装机后>  逐项比,一样就打「一致」,不一样就列出来、退出码 1
#
# 只读 defaults,不改任何东西。
set -u
DOMAIN="${DOMAIN:-io.github.ding113.cantilena}"
KEYS=(np:classicOverlayEnabled np:floatingLyricsPlacements np:floatingLyricsHomeScreen np:lockPosition
      np:hideDuringScreenCapture np:hideWhenNotPlaying np:hideWhenNoLyrics np:overlayHideInFullScreen
      np:overlayFollowsActiveScreen np:floatingLyricsShadow np:floatingLyricsAdaptiveShadow
      np:floatingLyricsFontSize np:floatingLyricsTranslationScale np:floatingLyricsTransliterationScale
      np:floatingLyricsNextLineScale)

snapshot() {
  for k in "${KEYS[@]}"; do
    printf "%s = %s\n" "$k" "$(defaults read "$DOMAIN" "$k" 2>/dev/null | tr '\n' ' ' || true)"
  done
}

case "${1:-}" in
  snapshot)
    [ -n "${2:-}" ] || { echo "用法: prefs.sh snapshot <文件>"; exit 2; }
    snapshot > "$2"
    echo "记下 ${#KEYS[@]} 项 → $2"
    ;;
  compare)
    [ -n "${2:-}" ] && [ -n "${3:-}" ] || { echo "用法: prefs.sh compare <装机前> <装机后>"; exit 2; }
    if diff -u "$2" "$3"; then echo "一致"; else exit 1; fi
    ;;
  *)
    echo "用法: prefs.sh snapshot <文件> | prefs.sh compare <装机前> <装机后>"
    exit 2
    ;;
esac
