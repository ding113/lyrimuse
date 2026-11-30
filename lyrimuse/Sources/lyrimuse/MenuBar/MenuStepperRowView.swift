import AppKit
import Combine
import LyrimuseCore

// 菜单里嵌的「− 数值 + ↺」那一行(原来跟旧悬浮歌词的 ⚙ 菜单写在一个文件里,旧悬浮歌词退役时挪出来;菜单栏右键菜单、
// 歌词窗口的「⋯」菜单还在用)。

/// 菜单里一行「标题  [−] 数值 [+] ↺」。−/+ 是 NSButton,点击由按钮自己收走,NSMenu 不当它选中了一项,所以菜单不关、
/// 可以连着调。数值订阅外面给的 `state`:菜单开着时主线程跑在 event tracking 模式,@Published 的 sink 是同步回调,
/// 不经 runloop 调度,照样实时刷新。每次弹出整棵重建,这一行跟着菜单项一起释放、订阅随之取消。
@MainActor
final class MenuStepperRowView: NSView {
    struct State {
        var text: String
        var canReset: Bool
        var canDecrease = true
        var canIncrease = true
    }

    private let valueLabel = NSTextField(labelWithString: "")
    private let minusButton: MenuStepButton
    private let plusButton: MenuStepButton
    private let resetButton: MenuStepButton
    private let onStep: (Int) -> Void
    private let onReset: (() -> Void)?
    private var subscription: AnyCancellable?

    /// `minus` / `plus`:SF Symbol 名 + 悬停提示(也是读屏标签)。`resetHelp` 为 nil 时没有归零键,位置仍空出来,
    /// 两行的 − / + 上下对齐。`titleInset`:标题离左边多远,要跟同一个菜单里普通菜单项的文字对齐 —— 菜单里有
    /// 勾选列时是 22,没有时(菜单栏右键菜单的顶层)是 16。
    init(title: String, minus: (symbol: String, help: String), plus: (symbol: String, help: String),
         resetHelp: String?, titleInset: CGFloat = 22, state: AnyPublisher<State, Never>,
         onStep: @escaping (Int) -> Void, onReset: (() -> Void)?) {
        self.onStep = onStep
        self.onReset = onReset
        minusButton = MenuStepButton(symbol: minus.symbol, help: minus.help, filled: true)
        plusButton = MenuStepButton(symbol: plus.symbol, help: plus.help, filled: true)
        resetButton = MenuStepButton(symbol: "arrow.counterclockwise", help: resetHelp, filled: false)
        // 宽度按标题算:定死 260 时按钮区占掉 158,英文「Lyrics Offset」被截成「Lyrics Off…」,读起来像「歌词已关」。
        // 菜单会撑到最宽那一项,这里只保证标题放得下。
        let titleWidth = ceil((title as NSString).size(withAttributes: [.font: NSFont.menuFont(ofSize: 0)]).width)
        let width = max(260, titleInset + titleWidth + 12 + Self.controlsWidth)
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 30))
        autoresizingMask = [.width]

        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = .menuFont(ofSize: 0)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        valueLabel.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        valueLabel.alignment = .center
        valueLabel.textColor = .labelColor
        valueLabel.lineBreakMode = .byClipping

        minusButton.target = self
        minusButton.action = #selector(stepDown)
        plusButton.target = self
        plusButton.action = #selector(stepUp)
        resetButton.target = self
        resetButton.action = #selector(reset)
        resetButton.isHidden = true

        let views: [NSView] = [titleLabel, minusButton, valueLabel, plusButton, resetButton]
        for view in views {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        // 数值定宽:「0.0s」变「+10.5s」时两侧按钮不跟着挪。
        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: titleInset),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            minusButton.leadingAnchor.constraint(greaterThanOrEqualTo: titleLabel.trailingAnchor, constant: 12),
            minusButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            minusButton.widthAnchor.constraint(equalToConstant: 30),
            minusButton.heightAnchor.constraint(equalToConstant: 22),
            valueLabel.leadingAnchor.constraint(equalTo: minusButton.trailingAnchor, constant: 4),
            valueLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            valueLabel.widthAnchor.constraint(equalToConstant: 54),
            plusButton.leadingAnchor.constraint(equalTo: valueLabel.trailingAnchor, constant: 4),
            plusButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            plusButton.widthAnchor.constraint(equalToConstant: 30),
            plusButton.heightAnchor.constraint(equalToConstant: 22),
            resetButton.leadingAnchor.constraint(equalTo: plusButton.trailingAnchor, constant: 4),
            resetButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            resetButton.widthAnchor.constraint(equalToConstant: 22),
            resetButton.heightAnchor.constraint(equalToConstant: 22),
            resetButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
        ])

        subscription = state.sink { [weak self] in self?.apply($0) }
    }

    /// 标题右边那一截(间距 + − / 数值 / ＋ / 归零 + 右边距)的宽度,跟下面的约束一一对应。
    private static let controlsWidth: CGFloat = 30 + 4 + 54 + 4 + 30 + 4 + 22 + 10

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func apply(_ state: State) {
        valueLabel.stringValue = state.text
        resetButton.isHidden = onReset == nil || !state.canReset
        minusButton.isEnabled = state.canDecrease
        plusButton.isEnabled = state.canIncrease
    }

    @objc private func stepDown() { onStep(-1) }
    @objc private func stepUp() { onStep(1) }
    @objc private func reset() { onReset?() }
}

/// 菜单里那一行的 − / + / ↺。菜单开着时系统不给按钮画悬停态,这里自己画:指针移上去底色加深、按下再深一档,
/// 跟菜单项的高亮一样告诉人「这里能点」。底色用 labelColor 调透明度,浅色深色菜单各自深一档、浅一档。
@MainActor
final class MenuStepButton: NSButton {
    /// true:平时就带一层浅底(− / +);false:平时透明、只在悬停和按下时出底(↺)。
    private let filled: Bool
    private var hoverArea: NSTrackingArea?
    private var hovering = false {
        didSet {
            guard hovering != oldValue else { return }
            updateTint()
            needsDisplay = true
        }
    }

    init(symbol: String, help: String?, filled: Bool) {
        self.filled = filled
        super.init(frame: .zero)
        let config = NSImage.SymbolConfiguration(pointSize: 12, weight: .medium)
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: help)?.withSymbolConfiguration(config)
        imagePosition = .imageOnly
        isBordered = false
        toolTip = help
        updateTint()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isEnabled: Bool {
        didSet { needsDisplay = true }
    }

    // 只放图标的无边框按钮会把 SF Symbol 自带的对齐边距当成自己的,约束管的是扣掉边距之后的那块:
    // minus 和 plus 两枚符号的边距不同,同样 30×22 的约束画出来一矮一高。归零后约束多大底色就多大。
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsetsZero }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    // ↺ 平时是次要色,指针移上去换成正文色;− / + 一直是正文色,变灰交给 NSButton 自己的禁用态。
    private func updateTint() {
        contentTintColor = filled || hovering ? .labelColor : .secondaryLabelColor
    }

    override func draw(_ dirtyRect: NSRect) {
        let alpha: CGFloat
        if !isEnabled {
            alpha = filled ? 0.04 : 0
        } else if cell?.isHighlighted == true {
            alpha = 0.24
        } else if hovering {
            alpha = 0.16
        } else {
            alpha = filled ? 0.07 : 0
        }
        if alpha > 0 {
            NSColor.labelColor.withAlphaComponent(alpha).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 5, yRadius: 5).fill()
        }
        super.draw(dirtyRect)
    }
}

extension MenuStepperRowView {
    /// 「歌词偏移」一行,⚙ 菜单和菜单栏右键菜单共用:值是**这首歌**那一部分(同灵动岛的偏移控件,不含设置里的
    /// 全局基准),− 延后、+ 提前,步长读设置里的「步长」;不为 0 时右边出 ↺ 归零。`titleInset` 见 init。
    static func lyricsOffset(titleInset: CGFloat = 22) -> MenuStepperRowView {
        let step = AppSettings.shared.lyricsOffsetStepMs
        let seconds = "\(AppSettings.formattedSeconds(ms: step))\(L10n.t("秒"))"
        return MenuStepperRowView(
            title: L10n.t("歌词偏移"),
            minus: ("minus", "\(L10n.t("延后")) \(seconds)"),
            plus: ("plus", "\(L10n.t("提前")) \(seconds)"),
            resetHelp: L10n.t("重置"),
            titleInset: titleInset,
            state: PlaybackCoordinator.shared.$trackLyricsOffsetMs
                .map { ms in
                    MenuStepperRowView.State(text: "\(AppSettings.signedSeconds(ms: ms))s", canReset: ms != 0)
                }
                .eraseToAnyPublisher(),
            onStep: { direction in
                _ = PlaybackCoordinator.shared.nudgeLyricsOffset(by: direction * AppSettings.shared.lyricsOffsetStepMs)
            },
            onReset: { PlaybackCoordinator.shared.resetLyricsOffset() })
    }
}
