import AppKit
import LyrimuseCore

/// 歌词窗口没有歌词时写在歌词位置的那一句(未在播放、纯音乐、暂无歌词、正在搜索……):跟歌词同一栏、同一个高度
/// (视口的 35%,同 `selectedLinePosition`),字号跟着窗口宽度走,半透明白字。不接鼠标:点按、拖窗照常落到下面。
@MainActor
final class StageStatusView: NSView {
    private let label = NSTextField(labelWithString: "")

    var text: String? {
        didSet {
            guard text != oldValue else { return }
            label.stringValue = text ?? ""
            needsLayout = true
        }
    }

    var alignment: StageAlignment = .start {
        didSet { if alignment != oldValue { needsLayout = true } }
    }

    /// 歌词栏让到哪一段(左栏「播放器」出来时,同歌词舞台那一份);nil = 整窗。
    var columnRegionProvider: ((CGSize) -> StageColumnRegion?)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        label.textColor = NSColor.white.withAlphaComponent(0.55)
        label.lineBreakMode = .byWordWrapping
        label.maximumNumberOfLines = 3
        label.cell?.wraps = true
        addSubview(label)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { !isHidden }

    override func layout() {
        super.layout()
        let width = bounds.width
        let x: CGFloat, columnWidth: CGFloat, size: CGFloat
        if let region = columnRegionProvider?(bounds.size) {
            // 让出左栏时:排满右边那一段,字号按栏宽算(整窗时栏宽 ≈ 0.85W、字号 0.045W,折成栏宽的 0.053)。
            x = region.minX
            columnWidth = max(120, region.width)
            size = min(40, max(20, columnWidth * 0.053))
        } else {
            let margin = max(28, width * 0.075)
            x = margin
            columnWidth = max(120, width - 2 * margin)
            size = min(40, max(20, width * 0.045))
        }
        label.font = NSFont.systemFont(ofSize: size, weight: .bold)
        label.alignment = alignment == .center ? .center : .left
        let fitted = label.sizeThatFits(CGSize(width: columnWidth, height: .greatestFiniteMagnitude))
        let y = bounds.height * 0.35
        label.frame = CGRect(x: x, y: y, width: columnWidth, height: ceil(fitted.height))
    }
}
