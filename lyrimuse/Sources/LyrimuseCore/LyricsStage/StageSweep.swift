import CoreGraphics
import Foundation

/// 逐字填色(Apple 的 `LineProgressGradientLayer` + `lineProgressionGradientFeather`):每个折行一条渐变遮罩,
/// 每帧按时间算出它的色标。纯函数。
///
/// 一个词有一条「边」:边以左全亮,边往右一个软边宽(feather)里从亮渐到暗。
/// - 词开始前:边在词外 −F(整个软边在词左边,词全暗)。
/// - 没有预填(enterFromOutside):随进度 p(0…W)走,边 = p − F·(1 − p/W),软边从词外整段滑入,词唱完时边正好到词尾。
/// - 有预填:提前 80–240ms 从 −F 走到 0,开唱后边 = p。
/// - 音节之间的空隙里停住;同一个词里后一个音节从前一个的结束开始(串行化在排版时做了)。
/// 软边只作用在本词的字形上:词与词之间的色标在空白处插值,空白里没有字,看不出来。所以前一个词唱完、后一个词没开始时,
/// 后一个词是全暗的,不会被前一个词的软边带亮。
public struct StageSweepStop: Equatable, Sendable {
    /// 折行坐标。
    public var x: CGFloat
    /// 亮度 0(未唱)… 1(已唱)。
    public var lit: Double

    public init(x: CGFloat, lit: Double) {
        self.x = x
        self.lit = lit
    }
}

public enum StageSweep {
    /// 词在 t 时刻的边(相对词左边,点)。
    public static func edge(_ piece: StageWordPiece, at t: Double, fontSize: CGFloat) -> CGFloat {
        let feather = max(0.5, piece.featherEm * fontSize)
        let width = max(0.5, piece.x1 - piece.x0)
        if t >= piece.endMs { return width }
        if t <= piece.epochMs, t < piece.startMs { return -feather }
        if t < piece.startMs {
            // 预填阶段。
            let span = max(1, piece.startMs - piece.epochMs)
            return -feather + feather * CGFloat((t - piece.epochMs) / span)
        }
        var progress: CGFloat = 0
        for seg in piece.segments {
            // 进度坐标:从词的起始侧量起。从右往左的词从右边量。
            let segStart = piece.rightToLeft ? piece.x1 - seg.x1 : seg.x0 - piece.x0
            let segEnd = piece.rightToLeft ? piece.x1 - seg.x0 : seg.x1 - piece.x0
            if t >= seg.endMs {
                progress = segEnd
                continue
            }
            if t > seg.beginMs, seg.endMs > seg.beginMs {
                progress = segStart + (segEnd - segStart) * CGFloat((t - seg.beginMs) / (seg.endMs - seg.beginMs))
            }
            break
        }
        progress = min(width, max(0, progress))
        return piece.enterFromOutside ? progress - feather * (1 - progress / width) : progress
    }

    /// 一个词在 t 时刻的色标(折行坐标,按 x 升序)。
    public static func stops(_ piece: StageWordPiece, at t: Double, fontSize: CGFloat) -> [StageSweepStop] {
        let feather = max(0.5, piece.featherEm * fontSize)
        let width = piece.x1 - piece.x0
        let e = edge(piece, at: t, fontSize: fontSize)
        func lit(_ local: CGFloat) -> Double { Double(min(1, max(0, (e + feather - local) / feather))) }
        if e >= width { return [StageSweepStop(x: piece.x0, lit: 1), StageSweepStop(x: piece.x1, lit: 1)] }
        if e + feather <= 0 { return [StageSweepStop(x: piece.x0, lit: 0), StageSweepStop(x: piece.x1, lit: 0)] }
        // 先在进度坐标里算,再映射回折行坐标(从右往左的词镜像)。
        var local: [(CGFloat, Double)] = [(0, lit(0))]
        if e > 0, e < width { local.append((e, 1)) }
        if e + feather > 0, e + feather < width { local.append((e + feather, 0)) }
        local.append((width, lit(width)))
        let mapped = local.map { StageSweepStop(x: piece.rightToLeft ? piece.x1 - $0.0 : piece.x0 + $0.0, lit: $0.1) }
        return piece.rightToLeft ? mapped.reversed() : mapped
    }

    /// 一个折行在 t 时刻的色标:各词的色标按 x 接起来。`uniform` 给值时整行一个亮度(逐行歌词一起亮)。
    public static func rowStops(_ pieces: [StageWordPiece], at t: Double, fontSize: CGFloat, uniform: Double? = nil) -> [StageSweepStop] {
        guard !pieces.isEmpty else { return [] }
        if let uniform {
            let minX = pieces.map(\.x0).min() ?? 0, maxX = pieces.map(\.x1).max() ?? 0
            return [StageSweepStop(x: minX, lit: uniform), StageSweepStop(x: maxX, lit: uniform)]
        }
        var out: [StageSweepStop] = []
        for piece in pieces.sorted(by: { $0.x0 < $1.x0 }) {
            for stop in stops(piece, at: t, fontSize: fontSize) {
                if let last = out.last, abs(last.x - stop.x) < 0.01, last.lit == stop.lit { continue }
                out.append(stop)
            }
        }
        // 相邻同值的中间点去掉,色标越少渐变层越省。
        var compact: [StageSweepStop] = []
        for (i, stop) in out.enumerated() {
            if i > 0, i < out.count - 1, out[i - 1].lit == stop.lit, out[i + 1].lit == stop.lit { continue }
            compact.append(stop)
        }
        return compact
    }

    /// 逐行歌词「整行一起亮」的亮度:行首起 `fadeMs` 内淡亮。
    public static func lineSyncedLit(at t: Double, beginMs: Double, fadeMs: Double) -> Double {
        guard t > beginMs else { return 0 }
        guard fadeMs > 0 else { return 1 }
        return StageEasing.smoothstep((t - beginMs) / fadeMs)
    }

    /// 一段人声的填色全部走完的时刻(各词段的结束取最大;没有词段时 −∞)。
    public static func fillEndMs(_ pieces: [StageWordPiece]) -> Double {
        pieces.map(\.endMs).max() ?? -Double.infinity
    }

    /// 句末补满的动画(AM `lineFinishProgressAnimationDuration`,16 审计第 17 条):一行在 `releasedAtMs`(歌曲时间)被
    /// 取消选中时填色还没走完(`fillEndMs` 在它之后),接下来 `durationMs` 里把剩下的进度补满,不停在半截再淡掉。
    /// 返回画填色(和逐词运动)要用的时间:放开前就是 t;放开后在 t 上加一段从 0 缓到「剩下那一截」的提前量(easeOut),
    /// 时间只往前走、连续,`durationMs` 一到就过了 `fillEndMs`。
    public static func finishingTime(at t: Double, releasedAtMs: Double, fillEndMs: Double, durationMs: Double) -> Double {
        guard t > releasedAtMs, fillEndMs > releasedAtMs else { return t }
        guard durationMs > 0 else { return max(t, fillEndMs) }
        let u = StageEasing.cubicBezier(0, 0, 0.58, 1, (t - releasedAtMs) / durationMs)
        return t + (fillEndMs - releasedAtMs) * u
    }
}
