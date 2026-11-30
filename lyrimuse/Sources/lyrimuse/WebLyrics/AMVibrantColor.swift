import LyrimuseCore
import SwiftUI

/// AM 式 vibrancy 染色(太阳之子截图逐通道反解):左栏次级元素=**背景色相的亮化低饱和
/// 版**,不是半透明白 —— 纯白 alpha 的三通道等效透明度应相等,而实测副行是
/// r0.74/g0.58/b0.49(暖倾斜)。h/s 来自烘焙背景的 CIAreaAverage(见
/// WindowBackgroundLayers.tintHue),brightness/satScale 按元素档位:副行 0.5×/v0.85、
/// 时间行 0.62×/v0.68、进度已播段 0.5×/v0.92。背景层还没到(刚开窗)回退半透明白。
///
/// minContrastToBackground:固定 brightness 档是从**暗封面**反解的,背景自己亮起来
/// (bgV≈0.7)时标签亮度会撞上背景直接隐形。传入后保证与背景的亮度差 ≥ 该值,方向是
/// **提亮** —— 同帧对拍 AM 亮橙背景上歌手行 S0.27 V1.00、时间行 S0.39 V0.94、播控近白,
/// **全部比背景亮**。别改成压暗(压成 V0.42 深棕会被看出"字颜色没统一"):AM 的统一感
/// = 次级元素清一色淡奶油,对比度靠 文字淡 vs 背景艳 的饱和度差。唯一压暗分支:背景
/// 又亮又淡(近白封面,bgV>0.75 且 S<0.5),淡奶油提不出对比,退成 bgV−0.32 的深色
/// (AM 白封面同款)。只给文字类调用用 —— 进度条已播段是控件,别传。
func amVibrantColor(layers: WindowBackgroundLayers?, satScale: Double, satCap: Double,
                            brightness: Double, fallback: Color,
                            minContrastToBackground: Double? = nil) -> Color {
    guard let layers, layers.tintSaturation > 0.01 else { return fallback }
    // 亮度档与对比度保护的算术在 Core(`AMVibrancy.brightness`,selftest 钉着提亮 / 压暗两支)。
    let v = AMVibrancy.brightness(base: brightness, backgroundBrightness: layers.tintBrightness,
                                  backgroundSaturation: layers.tintSaturation,
                                  minContrast: minContrastToBackground)
    return Color(hue: layers.tintHue,
                 saturation: min(satCap, layers.tintSaturation * satScale),
                 brightness: v)
}
