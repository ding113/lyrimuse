import CoreFoundation
import Foundation

/// 配置备份里的「Apple Music 登录」一段(07 章 §8.1)。这里是纯逻辑:导出时从令牌文件和保险箱拼出这一段,导入时判断能不能
/// 写回、写回后令牌文件长什么样。读写钥匙串和文件在 App 侧(`ConfigPortability`、`AppleMusicConnection.restoreLogin`)。
///
/// 只带恢复登录必需的两样:令牌(钥匙串保险箱里的 `media_user_token`)和令牌文件里的店面、保存时间、到期时间。
/// 不带 apple.com 的 WebKit cookie(只有登录窗口那一下用,登录完引擎和设置页都不读),也不带引擎写的
/// `lyrimuse-applemusic-status.json`(引擎对某一份令牌的观察,换了令牌按指纹失效)。
///
/// 令牌绝不进日志:`Login` 的文字描述里令牌一律打码。
public enum AppleMusicBackup {
    /// 备份包里这一段的键(备份格式版本 2 起才有,见 `ConfigBundleMigration`)。
    public static let sectionKey = "appleMusic"

    /// 写回用的登录:令牌 + 店面 + 两个时间。
    public struct Login: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
        public let token: String
        public let storefront: String
        public let savedAt: Date?
        public let expiresAt: Date?

        public init(token: String, storefront: String, savedAt: Date?, expiresAt: Date?) {
            self.token = token
            self.storefront = storefront
            self.savedAt = savedAt
            self.expiresAt = expiresAt
        }

        /// 打日志、调试输出时令牌一律打码。
        public var description: String { "AppleMusicBackup.Login(storefront: \(storefront), token: <redacted>)" }
        public var debugDescription: String { description }
    }

    /// 导入时对这一段的判断。除了 `restore`,其余几种都不碰本机现有的登录。
    public enum ImportDecision: Equatable, Sendable {
        /// 包里没有这一段(版本 1 的文件,或导出那台没连 Apple Music)。
        case absent
        /// 这一段坏了(令牌不是非空字符串、店面不是字符串、时间不是正数)。
        case invalid
        /// 令牌已过期。
        case expired
        /// 能写回。
        case restore(Login)
    }

    /// 导出:从令牌文件(可能没有)和保险箱里的令牌拼出这一段。令牌跟登录窗口、引擎一样先认文件里的(只有钥匙串写不进时
    /// 才留在文件里,那时它是最新的),没有再取保险箱的;都没有(没连 Apple Music)返回 nil,包里就不写这一段。
    public static func section(tokenFile: Data?, vaultToken: String?) -> [String: Any]? {
        let file = tokenFile.flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] } ?? [:]
        let fileToken = ((file[CredentialVault.mediaUserTokenKey] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let vault = (vaultToken ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let token = fileToken.isEmpty ? vault : fileToken
        guard !token.isEmpty else { return nil }
        var out: [String: Any] = [
            CredentialVault.mediaUserTokenKey: token,
            "storefront": (file["storefront"] as? String) ?? "",
        ]
        if let saved = seconds(file["saved_at"]) { out["saved_at"] = saved }
        if let expires = seconds(file["expires_at"]) { out["expires_at"] = expires }
        return out
    }

    /// 导入:判断包里这一段能不能写回。`raw` 是包里 `appleMusic` 键的值,没有这个键就是 nil。
    public static func decide(_ raw: Any?, now: Date) -> ImportDecision {
        guard let raw, !(raw is NSNull) else { return .absent }
        guard let dict = raw as? [String: Any],
              let rawToken = dict[CredentialVault.mediaUserTokenKey] as? String else { return .invalid }
        let token = rawToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { return .invalid }
        let storefront = dict["storefront"]
        guard storefront == nil || storefront is String else { return .invalid }
        let savedRaw = dict["saved_at"]
        let expiresRaw = dict["expires_at"]
        guard savedRaw == nil || seconds(savedRaw) != nil, expiresRaw == nil || seconds(expiresRaw) != nil else { return .invalid }
        let expiresAt = seconds(expiresRaw).map { Date(timeIntervalSince1970: TimeInterval($0)) }
        if let expiresAt, expiresAt <= now { return .expired }
        let savedAt = seconds(savedRaw).map { Date(timeIntervalSince1970: TimeInterval($0)) }
        return .restore(Login(token: token, storefront: (storefront as? String) ?? "", savedAt: savedAt, expiresAt: expiresAt))
    }

    /// 写回后令牌文件的内容:只记店面和时间,令牌进钥匙串(跟登录窗口写的一样)。包里没有保存时间时用导入这一刻。
    public static func tokenFilePayload(_ login: Login, now: Date) -> [String: Any] {
        AppleMusicTokenFile.payload(token: nil, storefront: login.storefront, savedAt: login.savedAt ?? now, expiresAt: login.expiresAt)
    }

    /// 正的 Unix 秒(整数);布尔、字符串、非正数都不算。
    private static func seconds(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let v = number.doubleValue
        guard v.isFinite, v > 0, v < 1e12 else { return nil }
        return Int(v)
    }
}

/// 配置备份包的格式版本和迁移入口(07 章 §8.1)。
///
/// - 版本 1:`config`、`features`、`appSettings` 三段,加导出时间、机器名。
/// - 版本 2:多一段可选的 `appleMusic`(`AppleMusicBackup`)。
///
/// 1 → 2 不用改数据:没有 `appleMusic` 段就是「不带登录」,导入时本机现有的登录原样不动。新版本的包导进旧版 App 时,
/// 旧版忽略认不出的段,照样能导入。以后改键名、拆段都在 `migrate` 里做,导入只认迁移之后的包。
public enum ConfigBundleMigration {
    public static let currentVersion = 2

    /// 包里的版本号;没有或不是整数按 0(很早的包)算。
    public static func version(of bundle: [String: Any]) -> Int {
        (bundle["version"] as? Int) ?? 0
    }

    /// 把旧版本的包迁到当前格式。比当前还新的包原样返回(认不出的段导入时被忽略,认得的照用)。
    public static func migrate(_ bundle: [String: Any]) -> [String: Any] {
        guard version(of: bundle) < currentVersion else { return bundle }
        var out = bundle
        // 0 / 1 → 2:格式没有破坏性变化,只多了可选的 `appleMusic` 段,不用改数据。
        out["version"] = currentVersion
        return out
    }
}

/// 设置导出的键分类守卫(07 章 §8.1)。导出按前缀走(`np:`、`KeyboardShortcuts_`):新键不用登记就默认跟着备份走。
/// 不带这两个前缀的键不会被导出,必须明确列进「不导出」名单、写清理由,免得一个本该跟着人走的设置悄悄留在旧机器上。
public enum DefaultsKeyAudit {
    public static let exportedPrefixes = ["np:", "KeyboardShortcuts_"]

    public static func isExportedByPrefix(_ key: String) -> Bool {
        exportedPrefixes.contains { key.hasPrefix($0) }
    }

    public struct Report: Equatable, Sendable {
        /// 不带导出前缀、又没列进任何名单的键。
        public var unclassified: [String]
        /// 同时在「机器本地」和「死键」两张名单里的键:只能选一个去向。
        public var conflicting: [String]

        public init(unclassified: [String], conflicting: [String]) {
            self.unclassified = unclassified
            self.conflicting = conflicting
        }
    }

    public static func audit(usedKeys: Set<String>, machineLocal: Set<String>, obsolete: Set<String>,
                             notExported: Set<String>) -> Report {
        let unclassified = usedKeys.filter {
            !isExportedByPrefix($0) && !machineLocal.contains($0) && !obsolete.contains($0) && !notExported.contains($0)
        }
        return Report(unclassified: unclassified.sorted(), conflicting: machineLocal.intersection(obsolete).sorted())
    }
}
