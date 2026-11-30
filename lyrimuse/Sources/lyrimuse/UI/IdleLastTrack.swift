import AppKit
import LyrimuseCore
import SwiftUI

/// 停播前最后那首。LocalPlaybackSource 停播时把曲目清掉,只有这三个键还记得(灵动岛停播卡、菜单栏面板停播卡读的
/// 都是同三个键)。
struct IdleLastTrack: Equatable {
    let title: String
    let artist: String
    /// 旧安装第一次停播前是空的(这个键比另外两个晚加),空就只显示歌手。
    let album: String
    /// 最后一次真在放这首的时刻(`np:lastTrackPlayedAt`,在放时最多每分钟写一次)。比这个键早的安装没有。
    var playedAt: Date?

    var key: String { artist + "|" + title + "|" + album }

    static var current: IdleLastTrack {
        let d = UserDefaults.standard
        return IdleLastTrack(title: d.string(forKey: "np:lastTrackTitle") ?? "",
                             artist: d.string(forKey: "np:lastTrackArtist") ?? "",
                             album: d.string(forKey: "np:lastTrackAlbum") ?? "",
                             playedAt: (d.object(forKey: "np:lastTrackPlayedAt") as? Double).map(Date.init(timeIntervalSince1970:)))
    }

    /// 缓存里这首的封面地址。EnrichCacheReader 只许在主线程用(静态缓存没有锁)。
    @MainActor
    func coverURL() -> URL? {
        EnrichCacheReader.coverURL(artist: artist, title: title, album: album)
    }

    /// 从这首歌词里挑出的候选乐句(每条 1~3 行原文)。歌词正文在主线程读,解析与选句放后台。
    ///
    /// 必须走 LRCParser:酷狗那批 CRLF 歌词自己按换行切不开,会把整首歌当成一行。排序 / 剥对唱标记 /
    /// 挡署名 / 把被拆成多行的碎片并回整句 / 收尾复验,整条链都在 `LyricQuotePicker`(selftest 钉着),
    /// 跟完整停播页同一个挑法。
    @MainActor
    func loadQuotes() async -> [[String]] {
        let lyrics = EnrichCacheReader.lookup(artist: artist, title: title, album: album)?.lyrics ?? ""
        guard !lyrics.isEmpty else { return [] }
        let title = self.title, artist = self.artist
        return await Task.detached(priority: .userInitiated) {
            let parsed = LRCParser.parse(lyrics)
                .map { LyricQuotePicker.Line(timeMs: $0.timeMs, text: $0.text) }
            return LyricQuotePicker.phrases(parsed, trackTitle: title, trackArtist: artist)
        }.value
    }
}
