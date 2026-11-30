import Foundation

/// 已经下线的歌词源名。老版本写的设置文件(`lyrics_sources` / `lyrics_source_order`)里还带着它们,读的时候先剔掉:
/// 设置读取对不认识的源名是原样保留、写回时带上的(留给更新的版本加的源),下线的源不剔掉就会一直留在文件里。
/// 剔掉之后其余源名和顺序不动,写回时自然不再有它们。
public enum RetiredLyricsSources {
    // musixmatch 曾在这里(上游 09 章决策 370 下架),Fork 重新接回后移出;名单必须与引擎 retiredLyricSources 一致。
    public static let names: Set<String> = []

    /// 去掉下线的源名,其余按原顺序返回;nil(文件里没写这个键)原样返回 nil。`retired` 默认就是 `names`,
    /// 单列出来是给 selftest 用:名单眼下是空的(Fork 接回了 musixmatch),剔除逻辑得拿一个假的下线源名来测。
    public static func dropping(_ stored: [String]?, retired: Set<String> = names) -> [String]? {
        stored?.filter { !retired.contains($0) }
    }
}
