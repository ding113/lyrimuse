import SwiftUI

/// 入口在 `AppEntry`(StorageMigrationRunner.swift):先搬数据目录,再调这里的 `main()`。
struct LyrimuseApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    // 只为了让各个 Window 的标题在手动切换语言时跟着重新解析:界面语言一变就重新构造 Scene 树。
    // 只订阅语言这一项,别整体观察 AppSettings:那样任何一项设置变化都会让所有窗口场景重算(14 章决策 185)。
    @ObservedObject private var languageSettings: AppLanguageObserver

    init() {
        // 这是整个进程第一次碰 AppSettings.shared 的地方(比 applicationDidFinishLaunching 早):它的 init()
        // 末尾就按字体族名解析悬浮歌词 / 灵动岛的字体,用户导入的字体这时必须已经注册进 Core Text,否则静默
        // 落回系统字体、直到下次改字体设置才纠正(见 CustomFontStore 头注)。属性初值会在 init 体之前求值,
        // 所以不能写成 `= AppSettings.shared`。
        _ = CustomFontStore.shared
        HelpMenuFeedbackItem.installRemoval()
        _languageSettings = ObservedObject(wrappedValue: AppLanguageObserver.shared)
    }

    var body: some Scene {
        // 这里**没有** MenuBarExtra。状态栏那一项改成自建 NSStatusItem 了
        // (MenuBar/MenuBarStatusItem.swift,由 AppDelegate 启动),因为 MenuBarExtra 是把
        // label 快照成一张图塞进状态栏按钮的,视图侧没有活的图层可以挂动画,滚动歌词只能
        // 每帧换图、顺滑度受主线程调度摆布 —— 详见 MenuBarScrollingLabel 顶部那段实测。
        //
        // 下面这几扇窗仍然是 SwiftUI 场景,**故意不一起搬走**:Settings 场景顺带提供了
        // "Lyrimuse ▸ 设置… ⌘," 那个主菜单项(在 Dock 中显示时才有主菜单),Window(id:)
        // 也白拿了位置/尺寸的自动存档。打开它们需要的环境 action 由一扇隐藏的锚点窗口
        // 捕获,见 MenuBar/MenuBarSceneActions.swift。
        Settings {
            SettingsView()
        }
        // 主菜单的「关于」「检查更新…」「帮助」跟状态栏菜单对齐,见 AppMainMenuCommands。
        .commands { AppMainMenuCommands() }
        // 工具栏样式**不在这里改**:`Settings` 场景把 NSWindow 的 toolbarStyle 钉成了
        // `.preference`(标题独占一行、整体居中),SwiftUI 的 `.windowToolbarStyle(.unified)`
        // 盖不住它(实测加了没有任何变化)。真正生效的那一处在 SettingsWindowConfigurator,
        // 直接写 NSWindow —— 理由与实测都在那边。
        Window(L10n.t("歌词管理"), id: "lyrics-manager") {
            LyricsManagerView()
        }
        .defaultSize(LyricsManagerView.defaultWindowSize)
        // 标题栏透明、内容铺到顶:红绿灯落在歌词管理的浮动侧栏里。别改成在 NSWindow 上手设,理由见
        // SheetWindowAffordances.swift 的 EmptyUnifiedToolbar。
        .windowStyle(.hiddenTitleBar)
        // 「搜索歌词…」独立窗口:悬浮窗 ⚙、菜单栏、快捷键、歌词窗口和歌词管理都开这一扇,点了只弹这一个搜索页面,
        // 不连带拉起别的窗口(见 LyricsQuickSearchWindow 头注)。
        Window(L10n.t("搜索歌词…"), id: "lyrics-quick-search") {
            LyricsQuickSearchWindow()
        }
        .defaultSize(LyricsSearchSheet.defaultSize)
        // 「窗口」菜单里不列这扇一次性小窗(开着时照样在底下的已打开窗口清单里)。
        .commandsRemoved()
        // 标题栏透明、内容铺到顶:红绿灯落在搜索面板的浮动侧栏里(LyricsSearchSheet.sidebar 顶上那一截)。
        // 别改成在 NSWindow 上手设,理由见 SheetWindowAffordances.swift 的 EmptyUnifiedToolbar。
        .windowStyle(.hiddenTitleBar)
        // 「分享歌词」独立窗口:歌词窗口「⋯ › 分享歌词…」和深链 lyrics-share 开它(见 LyricShareWindow 头注)。
        Window(L10n.t("分享歌词"), id: "lyrics-share") {
            LyricShareWindow()
        }
        .defaultSize(width: 860, height: 640)
        .commandsRemoved()
        // 「本次更新」卡片:面板顶部「已更新到 X」、右键菜单「查看本次更新…」和深链 whats-new 开它(见 WhatsNewWindow 头注)。
        Window(String(format: L10n.t("%@ 更新内容"), SparkleUpdaterManager.appVersionString), id: WhatsNewWindow.sceneID) {
            WhatsNewWindow()
        }
        // 标题只在卡片里写一遍:标题栏透明、不显示文字,红绿灯浮在背景上。
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
        .commandsRemoved()
        // 歌词窗口不在这里:它是 AppKit 窗口(歌词舞台:Metal 背景 + Core Animation 文字),由
        // `StageLyricsWindowController` 建和管,入口是 `AppActions.openLyricsWindow`。
        // 固定尺寸的一次性向导,不需要用户手动拖拽调整——.windowResizability(.contentSize)
        // 让窗口尺寸完全跟着 OnboardingView 自己声明的 .frame(width:height:) 走。
        // .hiddenTitleBar 是给整窗玻璃底让路(玻璃要通到窗顶);标题文字由
        // OnboardingWindowBackground 设回可见,见那边的头注。
        Window(L10n.t("欢迎使用 Cantilena"), id: "onboarding") {
            OnboardingView()
        }
        // 引导不常驻「窗口」菜单,重来走「帮助 › 重新运行引导…」。
        .commandsRemoved()
        .windowResizability(.contentSize)
        .windowStyle(.hiddenTitleBar)
    }
}
