import AppKit
import SwiftUI

/// 状态栏菜单和 App 主菜单(显示 Dock 图标时屏幕顶上那一条)共用的几样动作,两边点了去同一个地方。
@MainActor
enum AppMenuActions {
    /// 翻到设置的「关于」页(一次性信箱 `AppActions.pendingSettingsSelection`),不弹系统那张标准关于面板。
    static func openAbout() {
        AppActions.shared.requestSettings(.tab(.about))
        AppActions.shared.openSettings?()
    }

    /// 引导可以重来:走完的人后来想重新配一遍(换了播放器、服务被自己关掉了、想重新给权限)也得有入口。
    /// 窗口开着时也从第一页重来、重放开场(`onboardingRestartRequests`)。
    static func rerunOnboarding() {
        AppActions.shared.openOnboarding?()
        AppActions.shared.onboardingRestartRequests.send()
    }

    /// 「帮助」菜单那几项,主菜单和状态栏菜单共用(原在设置「关于」页,关于页精简时挪来,见 07 章)。反馈都走 FeedbackReporter。
    static func reportIssue() { FeedbackReporter.openNewIssue() }
    static func emailFeedback() { FeedbackReporter.openEmail() }
    static func openHelpForum() { FeedbackReporter.openHelpForum() }
    static func openFeatureList() { FeedbackReporter.openFeatureList() }
    /// 版权说明、第三方许可、开源许可证。GPLv3 §5(d):有交互界面的程序要留一处看得到版权和许可证的入口;关于页只剩图标、名字和
    /// 版本号以后,这三项放在「帮助」菜单(怎么打开见 LegalNotices)。
    static func openUsageNotice() { LegalNotices.openUsageNotice() }
    static func openThirdPartyLicenses() { LegalNotices.openThirdPartyLicenses() }
    static func openLicense() { LegalNotices.openLicense() }

    /// .accessory 策略下 Sparkle 弹出的检查更新界面得先手动激活 App,不然点了没反应(没有活跃窗口打底)。
    static func checkForUpdates() {
        NSApp.activate(ignoringOtherApps: true)
        SparkleUpdaterManager.shared.checkForUpdates()
    }

    static func openSoftwareUpdate() {
        AppActions.shared.requestSettings(.softwareUpdate)
        AppActions.shared.openSettings?()
    }

    /// 查到还没装的新版本时那一项的标题,跟面板底栏同一句(06 章决策 46)。
    static func updateTitle(_ update: SparkleUpdaterManager.AvailableUpdate) -> String {
        String(format: update.downloaded ? L10n.t("%@ 已下载，点按安装") : L10n.t("有新版本 %@"), update.version)
    }
}

/// App 主菜单:「关于 Cantilena」翻到设置的关于页,下面跟着「检查更新…」(查到新版本时换成那一句);「帮助」是反馈问题、
/// 邮件反馈、使用求助、功能清单,版权说明、第三方许可、开源许可证,重新运行引导,跟状态栏菜单的「帮助」一样。
/// 「窗口」菜单里打开歌词窗口用自己这一项(走 `openLyricsWindow`):歌词窗口是 AppKit 窗口(`StageLyricsWindowController`),
/// 不是 SwiftUI 场景,不会被自动列进去。
struct AppMainMenuCommands: Commands {
    @ObservedObject private var updater = SparkleUpdaterManager.shared

    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button(L10n.t("关于 Cantilena")) { AppMenuActions.openAbout() }
            if let update = updater.availableUpdate {
                Button(AppMenuActions.updateTitle(update)) { AppMenuActions.openSoftwareUpdate() }
            } else {
                Button(L10n.t("检查更新…")) { AppMenuActions.checkForUpdates() }
            }
        }
        CommandGroup(after: .singleWindowList) {
            Button(L10n.t("打开歌词窗口")) { AppActions.shared.openLyricsWindow?() }
        }
        CommandGroup(replacing: .help) {
            Button(L10n.t("反馈问题…")) { AppMenuActions.reportIssue() }
            Button(L10n.t("邮件反馈")) { AppMenuActions.emailFeedback() }
            Button(L10n.t("使用求助")) { AppMenuActions.openHelpForum() }
            Button(L10n.t("功能清单")) { AppMenuActions.openFeatureList() }
            Divider()
            Button(L10n.t("版权说明")) { AppMenuActions.openUsageNotice() }
            Button(L10n.t("第三方许可")) { AppMenuActions.openThirdPartyLicenses() }
            Button(L10n.t("开源许可证")) { AppMenuActions.openLicense() }
            Divider()
            Button(L10n.t("重新运行引导…")) { AppMenuActions.rerunOnboarding() }
        }
    }
}

/// 系统在帮助菜单打开时插进来的「将 Lyrimuse 的使用反馈发送给 Apple」:它打开的是 Apple 的反馈助理,反馈到不了
/// 这个项目,插进来就当场移掉。替换 `.help` 那组命令、撤掉 `NSApp.helpMenu` 都挡不住它。按 action 认,不按标题
/// (随系统语言变);系统换了 action 名就认不出、照常留着,不会误删别的项。
enum HelpMenuFeedbackItem {
    static let action = Selector(("_openFeedbackAssistant:"))

    /// App 启动时调一次。
    static func installRemoval() {
        // queue: nil = 在插入它的那个线程(主线程)上同步收到。不在通知里当场删:插入方返回后可能还按原下标接着操作这个菜单,
        // 删掉一项会让它越界抛 NSRangeException。挪到这一轮 run loop 之后(common 模式,菜单跟踪期间也会跑),删前按 action 重找。
        NotificationCenter.default.addObserver(forName: NSMenu.didAddItemNotification, object: nil, queue: nil) { note in
            guard let menu = note.object as? NSMenu,
                  let index = note.userInfo?["NSMenuItemIndex"] as? Int,
                  menu.items.indices.contains(index),
                  menu.items[index].action == action else { return }
            RunLoop.main.perform(inModes: [.common]) {
                MainActor.assumeIsolated {
                    if let current = menu.items.firstIndex(where: { $0.action == action }) {
                        menu.removeItem(at: current)
                    }
                }
            }
        }
    }
}
