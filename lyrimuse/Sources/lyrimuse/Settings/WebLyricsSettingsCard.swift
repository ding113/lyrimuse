import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import LyrimuseCore
import SwiftUI

/// 「歌词显示 › 歌词窗口」的「网页歌词」那一组:编辑台工具栏「网页歌词」浮层和「全部设置」抽屉的「网页歌词」组都调它
/// (同另外几组,一份视图两个宿主;排法同悬浮歌词的 `OverlayObsSettingsRows`)。样式就是歌词窗口完整尺寸那一套。见 19 章。
struct LyricsWindowWebSettingsRows: View {
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var server = WebLyricsServer.screen
    @State private var links = WebLyricsLANLinks()

    var body: some View {
        SettingsRowGroupStack {
            SettingsRowGroup {
                // 行上不挂 Beta:宿主(歌词窗口设置里「网页歌词」那张组卡)的标题上已经标了。
                SettingsRow(icon: "globe", title: L10n.t("网页歌词"),
                            subtitle: L10n.t("在浏览器中显示歌词窗口")) {
                    Toggle("", isOn: $settings.webLyricsEnabled)
                }
                CardDivider()
                SettingsRow(icon: "safari", title: L10n.t("本机地址"), subtitle: server.localURL.absoluteString) {
                    WebLyricsOpenButton(title: L10n.t("在浏览器中打开"), url: server.localURL, enabled: server.isRunning)
                }
                WebLyricsProblemRow(server: server)
            }
            SettingsRowGroup(title: L10n.t("局域网")) {
                SettingsRow(icon: "wifi", title: L10n.t("允许局域网访问"),
                            subtitle: L10n.t("同一网络中的设备可通过带密钥的链接访问")) {
                    Toggle("", isOn: $settings.webLyricsAllowLAN)
                }
                if settings.webLyricsAllowLAN {
                    WebLyricsFirewallRow()
                    CardDivider()
                    SettingsRow(icon: "playpause", title: L10n.t("允许远程控制"),
                                subtitle: L10n.t("可在其他设备上控制播放、跳转歌词")) {
                        Toggle("", isOn: $settings.webLyricsAllowLANControl)
                    }
                    WebLyricsLANLinkRows(links: links, remoteViewers: server.remoteViewerCount, qrCaption: L10n.t("使用相机扫描二维码"))
                    CardDivider()
                    WebLyricsRegenerateRow { settings.regenerateWebLyricsToken() }
                }
            }
            SettingsRowGroup(title: L10n.t("高级")) {
                WebLyricsPortRow(value: $settings.webLyricsPort, otherPort: settings.obsLyricsPort,
                                 duplicateMessage: L10n.t("该端口已被 OBS 输出使用"),
                                 note: settings.webLyricsAllowLAN ? L10n.t("更改后需重新扫码连接") : L10n.t("更改后需重新打开本机地址"))
            }
        }
        .onAppear {
            links.refresh(server)
            if settings.webLyricsAllowLAN { WebLyricsFirewallStatus.shared.refresh() }
        }
        .onChange(of: settings.webLyricsAllowLAN) { _, on in
            links.refresh(server)
            if on { WebLyricsFirewallStatus.shared.refresh() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if settings.webLyricsAllowLAN { WebLyricsFirewallStatus.shared.refresh() }
        }
        .onChange(of: settings.webLyricsToken) { _, _ in links.refresh(server) }
        .onChange(of: settings.webLyricsPort) { _, _ in links.refresh(server) }
        .onChange(of: server.state) { _, _ in links.refresh(server) }
    }
}

/// 「歌词显示 › 悬浮歌词」的「OBS」那一组(15 章):同一个服务两种样式,各一条浏览器源地址、各自的尺寸和帧率。样式本身没有
/// 单独的设置:悬浮歌词样式跟上面「悬浮歌词」那几组走,歌词窗口样式跟「歌词窗口」那几组走(画面是同一套歌词舞台画的)。
/// 开关、局域网、密钥、端口沿用原来 OBS 那一份。
struct OverlayObsSettingsRows: View {
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var server = WebLyricsServer.obs
    @State private var links = ObsLANLinks()

    var body: some View {
        SettingsRowGroupStack {
            SettingsRowGroup {
                SettingsRow(icon: "video", title: L10n.t("OBS 输出"),
                            subtitle: L10n.t("在 OBS 中添加浏览器源，填入下面的地址；画面跟 App 里的悬浮歌词、歌词窗口一样")) {
                    Toggle("", isOn: $settings.obsLyricsEnabled)
                }
                WebLyricsProblemRow(server: server)
            }
            SettingsRowGroup(title: L10n.t("悬浮歌词样式")) {
                ObsAddressRow(server: server, style: .overlay,
                              help: L10n.t("透明底，跟上面的悬浮歌词设置走：字号、行距、宽度、对齐、对唱、阴影、译文、读音、下一句"))
                CardDivider()
                ObsSizeRow(style: .overlay, selection: $settings.obsOverlaySize)
                CardDivider()
                ObsFrameRateRow(selection: $settings.obsOverlayFrameRate)
            }
            SettingsRowGroup(title: L10n.t("歌词窗口样式")) {
                ObsAddressRow(server: server, style: .window,
                              help: L10n.t("跟「歌词窗口」的设置走：字体、字号、对齐、行距、景深、动态背景、背景亮度"))
                CardDivider()
                ObsSizeRow(style: .window, selection: $settings.obsWindowSize)
                CardDivider()
                ObsFrameRateRow(selection: $settings.obsWindowFrameRate)
                CardDivider()
                SettingsRow(icon: "photo", title: L10n.t("显示封面和歌名"),
                            help: L10n.t("左边画专辑封面、歌名和歌手，同歌词窗口的左栏；播放控制在直播画面里点不了，不画")) {
                    Toggle("", isOn: $settings.obsWindowShowsArtwork)
                }
                CardDivider()
                SettingsRow(icon: "square.dashed", title: L10n.t("透明背景"),
                            help: L10n.t("不画背景，歌词直接叠在直播画面上。歌词窗口的字没有阴影，浅色画面上不易读；要叠在画面上，建议用悬浮歌词样式")) {
                    Toggle("", isOn: $settings.obsWindowTransparent)
                }
            }
            SettingsRowGroup(title: L10n.t("局域网")) {
                SettingsRow(icon: "wifi", title: L10n.t("允许局域网访问"),
                            subtitle: L10n.t("同一网络中的设备可通过带密钥的链接访问")) {
                    Toggle("", isOn: $settings.obsLyricsAllowLAN)
                }
                if settings.obsLyricsAllowLAN {
                    WebLyricsFirewallRow()
                    ObsLANLinkRows(links: links, remoteViewers: server.remoteViewerCount)
                    CardDivider()
                    WebLyricsRegenerateRow { settings.regenerateObsLyricsToken() }
                }
            }
            SettingsRowGroup(title: L10n.t("高级")) {
                WebLyricsPortRow(value: $settings.obsLyricsPort, otherPort: settings.webLyricsPort,
                                 duplicateMessage: L10n.t("该端口已被网页歌词使用"), note: L10n.t("更改后需同步修改 OBS 中的地址"))
            }
        }
        .onAppear {
            links.refresh(server)
            if settings.obsLyricsAllowLAN { WebLyricsFirewallStatus.shared.refresh() }
        }
        .onChange(of: settings.obsLyricsAllowLAN) { _, on in
            links.refresh(server)
            if on { WebLyricsFirewallStatus.shared.refresh() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if settings.obsLyricsAllowLAN { WebLyricsFirewallStatus.shared.refresh() }
        }
        .onChange(of: settings.obsLyricsToken) { _, _ in links.refresh(server) }
        .onChange(of: settings.obsLyricsPort) { _, _ in links.refresh(server) }
        .onChange(of: server.state) { _, _ in links.refresh(server) }
    }
}

/// 一种样式的浏览器源地址(本机,不带密钥):「预览」在浏览器里开(带棋盘格底,看得见透明),「拷贝」拷给 OBS。
private struct ObsAddressRow: View {
    @ObservedObject var server: WebLyricsServer
    let style: ObsStageStyle
    let help: String

    var body: some View {
        SettingsRow(icon: "link", title: L10n.t("浏览器源地址"), subtitle: server.localURL(for: style).absoluteString) {
            HStack(spacing: 8) {
                WebLyricsOpenButton(title: L10n.t("预览"), url: server.previewURL(for: style), enabled: server.isRunning)
                CopyLinkButton(url: server.localURL(for: style))
            }
        }
        .help(help)
    }
}

/// 输出尺寸:只给预设(`ObsStageSize`),说明里写浏览器源该设成多大。
private struct ObsSizeRow: View {
    let style: ObsStageStyle
    @Binding var selection: String

    private var size: ObsStageSize { ObsStageSize.stored(selection, style: style) }

    var body: some View {
        SettingsRow(icon: "aspectratio", title: L10n.t("尺寸"), subtitle: note) {
            SettingsGlassMenuPicker(
                selection: Binding(get: { size }, set: { next in
                    if next.id != selection { selection = next.id }
                }),
                options: ObsStageSize.presets(for: style),
                label: Self.label,
                compact: true)
        }
    }

    private var note: String {
        let text = Self.label(size)
        return style == .overlay
            ? String(format: L10n.t("浏览器源宽高设为 %@，也可设为整个画布（歌词贴在底部）"), text)
            : String(format: L10n.t("浏览器源宽高设为 %@"), text)
    }

    static func label(_ size: ObsStageSize) -> String { "\(size.width) × \(size.height)" }
}

/// 输出帧率:24 / 30 / 60。
private struct ObsFrameRateRow: View {
    @Binding var selection: Int

    var body: some View {
        SettingsRow(icon: "speedometer", title: L10n.t("帧率"), help: L10n.t("30 帧已经够顺；60 帧更顺，App 和 OBS 的开销都翻倍")) {
            SettingsPillSegmentedControl(
                selection: Binding(get: { ObsStageFrameRate.clamped(selection) }, set: { next in
                    if next != selection { selection = next }
                }),
                options: ObsStageFrameRate.options, label: { "\($0)" })
        }
    }
}

/// 局域网的两种样式各两条链接:`.local`(换了 IP 也有效)和 IP(认不了 `.local` 的设备用)。没有局域网 IP 时都不给;拿不到
/// `.local` 名字时只给 IP 那一条(同网页歌词那一组,`WebLyricsLANLinks`)。
struct ObsLANLinks {
    var overlayHost: URL?
    var overlayIP: URL?
    var windowHost: URL?
    var windowIP: URL?

    @MainActor
    mutating func refresh(_ server: WebLyricsServer) {
        guard let overlayIPURL = server.lanIPURL(for: .overlay), let windowIPURL = server.lanIPURL(for: .window) else {
            self = ObsLANLinks()
            return
        }
        if let overlayHostURL = server.lanHostURL(for: .overlay), let windowHostURL = server.lanHostURL(for: .window) {
            overlayHost = overlayHostURL
            windowHost = windowHostURL
            overlayIP = overlayIPURL
            windowIP = windowIPURL
        } else {
            overlayHost = overlayIPURL
            windowHost = windowIPURL
            overlayIP = nil
            windowIP = nil
        }
    }
}

/// 局域网链接那几行:行上只显示地址(带路径、不带密钥:设置页常驻在屏上,直播、录屏会拍进去),拷贝按钮拷的才是带密钥的完整链接。
private struct ObsLANLinkRows: View {
    let links: ObsLANLinks
    let remoteViewers: Int

    var body: some View {
        CardDivider()
        if let host = links.overlayHost, let window = links.windowHost {
            // 两种样式各一条:悬浮歌词是根路径,歌词窗口带 `/window`,行上的地址一眼分得开。
            SettingsRow(icon: "link", title: L10n.t("访问链接"), subtitle: address(host, viewers: remoteViewers)) {
                CopyLinkButton(url: host)
            }
            CardDivider()
            SettingsRow(icon: "link", title: L10n.t("访问链接"), subtitle: address(window, viewers: 0)) {
                CopyLinkButton(url: window)
            }
            if let overlayIP = links.overlayIP, let windowIP = links.windowIP {
                CardDivider()
                SettingsRow(icon: "network", title: L10n.t("备用链接（IP 地址）"), subtitle: address(overlayIP, viewers: 0)) {
                    CopyLinkButton(url: overlayIP)
                }
                CardDivider()
                SettingsRow(icon: "network", title: L10n.t("备用链接（IP 地址）"), subtitle: address(windowIP, viewers: 0)) {
                    CopyLinkButton(url: windowIP)
                }
            }
        } else {
            SettingsRow(icon: "link", title: L10n.t("访问链接"), subtitle: L10n.t("未连接局域网")) { EmptyView() }
        }
    }

    private func address(_ link: URL, viewers: Int) -> String {
        let text = WebLyricsLANPathAddress.text(of: link) ?? ""
        guard viewers > 0 else { return text }
        return String(format: L10n.t("%@ · 已连接 %lld 台设备"), text, viewers)
    }
}

// MARK: - 网页歌词和 OBS 两组共用的零件(各自的设置分开存,只是长得一样)

extension WebLyricsServer {
    var isRunning: Bool {
        if case .running = state { return true }
        return false
    }
}

/// 局域网链接那几行显示的地址(Core `WebLyricsLANAddress`),有别的设备连着时加「已连接 N 台设备」(这台 Mac 自己开的不算)。
enum WebLyricsLANSummary {
    @MainActor
    static func address(_ link: URL, remoteViewers: Int = 0) -> String {
        let address = WebLyricsLANAddress.text(of: link) ?? ""
        guard remoteViewers > 0 else { return address }
        return String(format: L10n.t("%@ · 已连接 %lld 台设备"), address, remoteViewers)
    }
}

/// 局域网的两条链接:`.local`(二维码用它,换了 IP 也有效)和 IP。没有局域网 IP 时都不给(`.local` 名字断网时也拿得到,
/// 但那时谁也连不上);拿不到 `.local` 名字时 `host` 退回 IP、不另给 IP 那一条。
struct WebLyricsLANLinks {
    var host: URL?
    var ip: URL?

    @MainActor
    mutating func refresh(_ server: WebLyricsServer) {
        guard let ipURL = server.lanIPURL else {
            host = nil
            ip = nil
            return
        }
        if let hostURL = server.lanHostURL {
            host = hostURL
            ip = ipURL
        } else {
            host = ipURL
            ip = nil
        }
    }
}

/// 局域网链接那几行:访问链接(可带二维码)和备用链接(IP 地址)。行上只显示地址不带密钥(OBS 那一组在「全部设置」里
/// 常驻显示,直播、录屏时会拍进画面),访问链接那一行后面带上别的设备连进来几个页面。
///
/// 两个链接都有时二维码并排两个:主机名那个地址不随网络变,但不少安卓浏览器解析不了 `.local`,扫了打不开;IP 那个安卓也能开。
/// 按设备标(iPhone、iPad / 安卓),扫的人不用懂两种链接的区别。只有 IP 时就一个、不标。
private struct WebLyricsLANLinkRows: View {
    let links: WebLyricsLANLinks
    let remoteViewers: Int
    let qrCaption: String?

    var body: some View {
        CardDivider()
        SettingsRow(icon: "link", title: L10n.t("访问链接"),
                    subtitle: links.host.map { WebLyricsLANSummary.address($0, remoteViewers: remoteViewers) }
                        ?? L10n.t("未连接局域网")) {
            if let host = links.host { CopyLinkButton(url: host) }
        }
        if let qrCaption, let host = links.host {
            VStack(spacing: 6) {
                HStack(alignment: .top, spacing: 24) {
                    qrTile(host, label: links.ip == nil ? nil : L10n.t("iPhone、iPad"))
                    if let ip = links.ip { qrTile(ip, label: L10n.t("Android")) }
                }
                Text(qrCaption)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.bottom, 12)
        }
        if let ip = links.ip {
            CardDivider()
            SettingsRow(icon: "network", title: L10n.t("备用链接（IP 地址）"), subtitle: WebLyricsLANSummary.address(ip)) {
                CopyLinkButton(url: ip)
            }
        }
    }
}

extension WebLyricsLANLinkRows {
    @ViewBuilder
    private func qrTile(_ url: URL, label: String?) -> some View {
        if let qr = WebLyricsQRCode.image(for: url.absoluteString) {
            VStack(spacing: 4) {
                Image(nsImage: qr)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: 120, height: 120)
                    .padding(8)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                if let label {
                    Text(label)
                        .font(.caption)
                        .fontWeight(.medium)
                }
            }
        }
    }
}

/// 「重置访问密钥」:点一次变成「确认重置」,4 秒内再点才换密钥(放在浮层里,不弹确认框)。
private struct WebLyricsRegenerateRow: View {
    let regenerate: () -> Void
    @State private var armed = false
    /// 每次进入「确认重置」加一;4 秒到点时对不上就不收(期间确认过又重新点了「重置」,上一次的计时不能提前收掉新的)。
    @State private var armToken = 0

    var body: some View {
        SettingsRow(icon: "arrow.triangle.2.circlepath", title: L10n.t("重置访问密钥"), subtitle: L10n.t("已分享的链接将失效")) {
            Button(armed ? L10n.t("确认重置") : L10n.t("重置")) {
                if armed {
                    armed = false
                    regenerate()
                } else {
                    armed = true
                    armToken += 1
                    let token = armToken
                    Task {
                        try? await Task.sleep(for: .seconds(4))
                        if armToken == token { armed = false }
                    }
                }
            }
            .controlSize(.small)
            .settingsGlassButtons()
            .buttonBorderShape(.capsule)
            .tint(armed ? .red : nil)
        }
    }
}

/// 端口输入:回车或离开输入框时提交,不在范围里、跟另一个服务的端口相同都不改、提示一行。
private struct WebLyricsPortRow: View {
    @Binding var value: Int
    let otherPort: Int
    let duplicateMessage: String
    let note: String
    @State private var text = ""
    @State private var problem: String?
    @FocusState private var focused: Bool

    var body: some View {
        SettingsRow(icon: "number", title: L10n.t("端口"), subtitle: problem ?? note) {
            TextField("", text: $text)
                .textFieldStyle(.plain)
                .multilineTextAlignment(.center)
                .font(.system(size: 12, design: .monospaced))
                .frame(width: 56)
                .padding(.vertical, 3)
                .padding(.horizontal, 6)
                .settingsSearchFieldBackground(cornerRadius: 6)
                .focused($focused)
                .onSubmit(commit)
                .onChange(of: focused) { _, isFocused in if !isFocused { commit() } }
                .onChange(of: text) { _, _ in problem = nil }
                .accessibilityLabel(L10n.t("端口"))
        }
        .onAppear {
            text = String(value)
            // 浮层弹出时系统会把焦点给第一个输入框;端口框不该一打开就接键盘输入。
            DispatchQueue.main.async { focused = false }
        }
        .onChange(of: value) { _, newValue in text = String(newValue) }
    }

    private func commit() {
        guard let port = WebLyricsPort.parse(text) else {
            problem = String(format: L10n.t("端口须介于 %lld 至 %lld 之间"),
                             WebLyricsPort.range.lowerBound, WebLyricsPort.range.upperBound)
            return
        }
        guard port != otherPort else {
            problem = duplicateMessage
            return
        }
        problem = nil
        if port != value { value = port }
    }
}

/// 启动失败的说明(端口被占用、跟另一个撞了、别的错误),开关关着时不显示。
/// 这台 Mac 的应用防火墙挡不挡 Lyrimuse 的传入连接(`ApplicationFirewall`)。网页歌词、OBS 两组共用一份;局域网开关开着时,
/// 设置页出现、开关打开、App 回到前台(用户可能刚去系统设置里改过)时各查一次,`socketfilterfw` 在后台线程跑。
@MainActor
final class WebLyricsFirewallStatus: ObservableObject {
    static let shared = WebLyricsFirewallStatus()

    @Published private(set) var blocksIncoming = false
    private var checking = false

    private init() {}

    func refresh() {
        guard !checking, let path = Bundle.main.executablePath else { return }
        checking = true
        DispatchQueue.global(qos: .utility).async {
            let blocked = ApplicationFirewall.blocksIncoming(executablePath: path)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.blocksIncoming = blocked
                    self.checking = false
                }
            }
        }
    }
}

/// 局域网访问开着、系统防火墙却挡着别的设备时的那一行:别的设备连得上端口、却收不到任何回应,不说出来用户只会以为链接坏了。
private struct WebLyricsFirewallRow: View {
    @ObservedObject private var firewall = WebLyricsFirewallStatus.shared
    private static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.Network-Settings.extension?Firewall")!

    var body: some View {
        if firewall.blocksIncoming {
            CardDivider()
            SettingsRow(icon: "exclamationmark.triangle.fill", iconTint: .orange, title: L10n.t("系统防火墙挡住了其他设备"),
                        subtitle: L10n.t("在防火墙设置中允许 Cantilena 的传入连接后，其他设备才能打开链接")) {
                Button(L10n.t("打开防火墙设置")) { NSWorkspace.shared.open(Self.settingsURL) }
                    .controlSize(.small)
                    .settingsGlassButtons()
                    .buttonBorderShape(.capsule)
            }
        }
    }
}

private struct WebLyricsProblemRow: View {
    @ObservedObject var server: WebLyricsServer

    var body: some View {
        if let text = problem {
            CardDivider()
            SettingsRow(icon: "exclamationmark.triangle.fill", iconTint: .orange, title: text) { EmptyView() }
        }
    }

    private var problem: String? {
        switch server.state {
        case .portInUse:
            return String(format: L10n.t("端口 %lld 已被占用，服务无法启动"), server.port)
        case .failed(let reason):
            return String(format: L10n.t("服务无法启动：%@"), reason)
        case .off, .running:
            return nil
        }
    }
}

/// 「在浏览器中打开」「预览」:服务没在跑时打开只会是连不上的页面,按钮置灰。
private struct WebLyricsOpenButton: View {
    let title: String
    let url: URL
    let enabled: Bool

    var body: some View {
        Button {
            NSWorkspace.shared.open(url)
        } label: {
            HStack(spacing: 4) {
                Text(title)
                Image(systemName: "arrow.up.forward")
                    .font(.system(size: 9, weight: .semibold))
            }
            .font(.system(size: 11, weight: .medium))
        }
        .controlSize(.small)
        .settingsGlassButtons()
        .buttonBorderShape(.capsule)
        .disabled(!enabled)
    }
}

/// 链接的二维码(纠错 M 档,按整数倍放大成位图,显示时不插值)。
@MainActor
enum WebLyricsQRCode {
    /// 按链接各存一份:访问链接、备用链接两个二维码并排画,只存一张的话每次重画两张互相挤掉、都要重算。
    /// 链接只在换网络、换端口、重置密钥时变,攒到 8 张就清空重来。
    private static var cache: [String: NSImage] = [:]

    static func image(for text: String) -> NSImage? {
        if let cached = cache[text] { return cached }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)),
              let cg = CIContext().createCGImage(output, from: output.extent) else { return nil }
        let image = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        if cache.count >= 8 { cache.removeAll() }
        cache[text] = image
        return image
    }
}
