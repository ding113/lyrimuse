import LyrimuseCore

extension PlatformLinks.Platform {
    /// 平台在界面上的名字(网页歌词「⋯ › 简介」里「网页」那一行)。
    var displayName: String {
        switch self {
        case .appleMusic: return L10n.t("Apple Music")
        case .qqMusic: return L10n.t("QQ 音乐")
        case .netease: return L10n.t("网易云音乐")
        case .spotify: return "Spotify"
        case .kkbox: return "KKBOX"
        case .amazonMusic: return "Amazon Music"
        case .youtubeMusic: return "YouTube Music"
        case .soda: return L10n.t("汽水音乐")
        case .kuwo: return L10n.t("酷我音乐")
        case .kugou: return L10n.t("酷狗音乐")
        }
    }
}
