import CoreGraphics
import Foundation

/// 悬浮歌词(新歌词引擎的悬浮窗)在一块屏幕上的位置。按屏幕各存一份(屏幕 UUID → 这一份),都存成相对所在屏幕可见区的比例:
/// 换分辨率、Dock 换边、外接屏拔了又插回来,位置都跟着可见区走,不会漂到屏幕外。
///
/// - `centerX`:内容水平中点在可见区里的比例(0 = 左边,1 = 右边)。
/// - `edgeY`:内容锚定的那条边离可见区底边的比例。贴底(`anchorsTop` 为假)时是内容底边,内容往上长;贴顶时是内容顶边,
///   内容往下长。哪条边由放在屏幕上半还是下半决定(拖完松手时定),用户摆的那条边始终不动。
/// - `snappedX`:吸附在竖直中线上。为真时不看 `centerX`,一直取可见区正中(换分辨率、Dock 换边以后照样居中)。
/// - `snappedY`:吸附在默认高度上(`StageOverlayStyle.bottomOffsetFraction`),同理一直取默认高度。
public struct StageOverlayPlacement: Codable, Equatable, Sendable {
    public var centerX: Double
    public var edgeY: Double
    public var anchorsTop: Bool
    public var snappedX: Bool
    public var snappedY: Bool

    public init(centerX: Double = 0.5, edgeY: Double, anchorsTop: Bool = false, snappedX: Bool = true, snappedY: Bool = true) {
        self.centerX = centerX
        self.edgeY = edgeY
        self.anchorsTop = anchorsTop
        self.snappedX = snappedX
        self.snappedY = snappedY
    }

    /// 默认位置:水平居中,内容底边在可见区底边往上 `bottomFraction` 处。
    public static func defaultPlacement(bottomFraction: Double) -> StageOverlayPlacement {
        StageOverlayPlacement(centerX: 0.5, edgeY: bottomFraction, anchorsTop: false, snappedX: true, snappedY: true)
    }

    /// 内容锚定那条边、水平中点在这块屏上的绝对坐标(AppKit 全局坐标,y 向上)。
    public func anchorPoint(in visible: CGRect, defaultBottomFraction: Double) -> CGPoint {
        let x = snappedX ? visible.midX : visible.minX + visible.width * CGFloat(Self.clamp01(centerX))
        let fraction = snappedY && !anchorsTop ? defaultBottomFraction : edgeY
        return CGPoint(x: x, y: visible.minY + visible.height * CGFloat(Self.clamp01(fraction)))
    }

    static func clamp01(_ v: Double) -> Double { min(1, max(0, v.isFinite ? v : 0.5)) }
}

/// 悬浮歌词的几何:面板 frame、吸附、拖动松手后存哪一份。纯函数,selftest 覆盖(多屏、插拔这些没法在单屏机器上真机验)。
public enum StageOverlayGeometry {
    /// 面板 frame。`size` 是面板尺寸,`bottomInset` / `topInset` 是内容边到面板边的距离(阴影留白;贴顶时再加退场余量)。
    /// 结果夹回可见区:内容锚定的那条边至少留在可见区里 `minVisibleMargin` 以内,面板左右不出可见区。
    public static func panelFrame(for placement: StageOverlayPlacement, visible: CGRect, size: CGSize, bottomInset: CGFloat,
                                  topInset: CGFloat, defaultBottomFraction: Double) -> CGRect {
        let anchor = placement.anchorPoint(in: visible, defaultBottomFraction: defaultBottomFraction)
        var x = anchor.x - size.width / 2
        // 面板比可见区还宽时以可见区左边为准;否则左右都不出去。
        x = size.width >= visible.width ? visible.minX + (visible.width - size.width) / 2
            : min(max(x, visible.minX), visible.maxX - size.width)
        var y: CGFloat
        if placement.anchorsTop {
            let edge = min(max(anchor.y, visible.minY + minVisibleMargin), visible.maxY)
            y = edge + topInset - size.height
        } else {
            let edge = min(max(anchor.y, visible.minY), visible.maxY - minVisibleMargin)
            y = edge - bottomInset
        }
        return CGRect(x: x.rounded(), y: y.rounded(), width: size.width, height: size.height)
    }

    /// 锚定的那条边离可见区边至少留这么多(点),拖不出去。
    public static let minVisibleMargin: CGFloat = 24

    /// 水平吸附:内容中点离竖直中线不到 `threshold` 时吸到中线上。
    public static func snapX(_ x: CGFloat, visible: CGRect, threshold: CGFloat) -> (x: CGFloat, snapped: Bool) {
        abs(x - visible.midX) <= threshold ? (visible.midX, true) : (x, false)
    }

    /// 竖直吸附:内容底边离默认高度不到 `threshold` 时吸过去。只在贴底排(放在屏幕下半)时吸,贴顶时没有默认高度可吸。
    public static func snapY(_ y: CGFloat, visible: CGRect, defaultBottomFraction: Double, threshold: CGFloat,
                             anchorsTop: Bool) -> (y: CGFloat, snapped: Bool) {
        guard !anchorsTop else { return (y, false) }
        let target = visible.minY + visible.height * CGFloat(defaultBottomFraction)
        return abs(y - target) <= threshold ? (target, true) : (y, false)
    }

    /// 内容在屏幕上半还是下半:决定贴顶还是贴底。按内容的竖直中点算。
    public static func anchorsTop(contentMidY: CGFloat, visible: CGRect) -> Bool {
        contentMidY > visible.midY
    }

    /// 拖完松手:字(`contentFrame`,屏幕坐标)落在哪块屏上(相交面积最大;一块都不沾时取中点最近的那块),就在那块屏上存一份。
    ///
    /// 水平存面板(栏)的中点;竖直存锚定的那条边:贴边方向没变时就是面板边减留白,从贴底换成贴顶(拖到了屏幕上半)时取字此刻的
    /// 顶边,反过来取底边 —— 换方向的那一下字不动。返回那块屏在 `screens` 里的下标和要存的位置。
    public static func placementAfterDrag(panelFrame: CGRect, contentFrame: CGRect, bottomInset: CGFloat, topInset: CGFloat,
                                          anchorsTopNow: Bool, snappedX: Bool, snappedY: Bool,
                                          screens: [CGRect]) -> (screen: Int, placement: StageOverlayPlacement)? {
        guard !screens.isEmpty else { return nil }
        var best: (Int, CGFloat)?
        for (i, s) in screens.enumerated() {
            let inter = s.intersection(contentFrame)
            guard !inter.isNull, !inter.isEmpty else { continue }
            let area = inter.width * inter.height
            if best == nil || area > best!.1 { best = (i, area) }
        }
        let index = best?.0 ?? screens.indices.min { a, b in
            hypot(screens[a].midX - panelFrame.midX, screens[a].midY - panelFrame.midY)
                < hypot(screens[b].midX - panelFrame.midX, screens[b].midY - panelFrame.midY)
        }!
        let visible = screens[index]
        let top = anchorsTop(contentMidY: contentFrame.midY, visible: visible)
        let edge: CGFloat
        switch (top, anchorsTopNow) {
        case (true, true): edge = panelFrame.maxY - topInset
        case (true, false): edge = contentFrame.maxY
        case (false, false): edge = panelFrame.minY + bottomInset
        case (false, true): edge = contentFrame.minY
        }
        let placement = StageOverlayPlacement(
            centerX: Double((panelFrame.midX - visible.minX) / max(1, visible.width)),
            edgeY: Double((edge - visible.minY) / max(1, visible.height)),
            anchorsTop: top, snappedX: snappedX, snappedY: snappedY && !top)
        return (index, placement)
    }

    /// 旧悬浮歌词的位置(`np:overlayPositionTop` 存的「x,顶边y」,窗口宽 `width`、默认高 120)迁过来:中点和底边换成所在屏幕
    /// 可见区里的比例;离中线不到 `snapThreshold` 的当作居中。找不到所在屏幕时返回 nil(用默认位置)。
    public static func migratedPlacement(legacyAnchor: String, legacyWidth: Double, legacyHeight: Double = 120,
                                         screens: [CGRect], snapThreshold: CGFloat) -> (screen: Int, placement: StageOverlayPlacement)? {
        let parts = legacyAnchor.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard parts.count == 2, parts.allSatisfy(\.isFinite), legacyWidth > 0 else { return nil }
        let frame = CGRect(x: parts[0], y: parts[1] - legacyHeight, width: legacyWidth, height: legacyHeight)
        var best: (Int, CGFloat)?
        for (i, s) in screens.enumerated() {
            let inter = s.intersection(frame)
            guard !inter.isNull, !inter.isEmpty else { continue }
            let area = inter.width * inter.height
            if best == nil || area > best!.1 { best = (i, area) }
        }
        guard let index = best?.0 else { return nil }
        let visible = screens[index]
        let top = anchorsTop(contentMidY: frame.midY, visible: visible)
        let snapped = abs(frame.midX - visible.midX) <= snapThreshold
        let edge = top ? frame.maxY : frame.minY
        let placement = StageOverlayPlacement(
            centerX: Double((frame.midX - visible.minX) / max(1, visible.width)),
            edgeY: Double((edge - visible.minY) / max(1, visible.height)),
            anchorsTop: top, snappedX: snapped, snappedY: false)
        return (index, placement)
    }

    /// 面板尺寸:宽 = 栏宽(可见宽 × 比例,至少 12 个字宽)+ 两边留白;高 = 字号 × `capacityEm` + 留白,不超过可见高 × 比例、
    /// 不低于 4 个字高。
    public static func panelSize(visible: CGRect, fontSize: CGFloat, maxWidthFraction: Double, paddingEm: Double,
                                 capacityEm: Double, maxHeightFraction: Double) -> CGSize {
        let padding = CGFloat(paddingEm) * fontSize
        let column = max(fontSize * 12, visible.width * CGFloat(min(1, max(0.2, maxWidthFraction))))
        let width = min(visible.width, column + 2 * padding)
        let wanted = fontSize * CGFloat(capacityEm) + 2 * padding
        let height = max(fontSize * 4, min(wanted, visible.height * CGFloat(min(1, max(0.2, maxHeightFraction)))))
        return CGSize(width: width.rounded(), height: height.rounded())
    }
}
