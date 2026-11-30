import Foundation

/// Lyrimuse TTML Profile v1 的解析(02-implementation-plan.md §1)。也认 AMLL 的内联方言(`ttm:role="x-translation"` /
/// `x-roman`)和旧的「v1：」文字前缀。
///
/// 一律按 localName 认元素和属性,前缀是什么都行(`ttm:`、`itunes:`、`amll:`、不带前缀)。时间同时认 clock-time
/// (`h:mm:ss.fff`、`m:ss.fff`、`ss.fff`)和 offset-time(`12.345s`、`500ms`、`1.5m`、`1h`),裸数字按秒。
///
/// 空白语义:span 之间的空白文本是词界;只有换行缩进的空白不算,除非整份文档一个普通空格都没有(美化排版、
/// 全文没空格的那种写法,换行才是词界)。span 里带首尾空格(现有导出这样写)也算词界。
public enum StageTTMLParser {
    public enum ParseError: Error, Equatable {
        case malformed(String)
        case notTTML
    }

    public struct Options: Sendable {
        /// 想要的译文语言,按顺序挑;都没有时取文档里第一份 subtitle 译文。
        public var preferredTranslationLanguages: [String]
        public var preferredTransliterationLanguages: [String]

        public init(preferredTranslationLanguages: [String] = ["zh-Hans", "zh-CN", "zh", "zh-Hant", "en"],
                    preferredTransliterationLanguages: [String] = []) {
            self.preferredTranslationLanguages = preferredTranslationLanguages
            self.preferredTransliterationLanguages = preferredTransliterationLanguages
        }
    }

    public static func parse(_ text: String, options: Options = Options()) throws -> StageDocument {
        let root = try parseTree(text)
        return try interpret(root, options: options)
    }

    public static func parse(data: Data, options: Options = Options()) throws -> StageDocument {
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16) else {
            throw ParseError.malformed("not UTF-8")
        }
        return try parse(text, options: options)
    }

    // MARK: - 时间

    /// TTML 时间 → 毫秒。负数夹到 0;认不出(帧 `f`、tick `t`、四段 SMPTE)返回 nil。
    public static func parseTime(_ raw: String?) -> Int? {
        guard var s = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
        var multiplier = 1000.0
        if s.hasSuffix("ms") {
            multiplier = 1
            s.removeLast(2)
        } else if let last = s.last, "hms".contains(last), !s.contains(":") {
            multiplier = last == "h" ? 3_600_000 : last == "m" ? 60_000 : 1000
            s.removeLast()
        } else if let last = s.last, last == "f" || last == "t" {
            return nil
        }
        if s.contains(":") {
            let parts = s.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
            guard parts.count <= 3 else { return nil }
            var total = 0.0
            for part in parts {
                guard let v = Double(part), v.isFinite else { return nil }
                total = total * 60 + v
            }
            return max(0, Int((total * 1000).rounded()))
        }
        guard let v = Double(s), v.isFinite else { return nil }
        return max(0, Int((v * multiplier).rounded()))
    }

    // MARK: - 极简 DOM

    final class Node {
        let name: String
        var attributes: [String: String]
        var children: [Child] = []

        enum Child {
            case element(Node)
            case text(String)
        }

        init(name: String, attributes: [String: String]) {
            self.name = name
            self.attributes = attributes
        }

        func attr(_ name: String) -> String? { attributes[name] }

        var elements: [Node] {
            children.compactMap { if case let .element(n) = $0 { return n } else { return nil } }
        }

        /// 子树里第一个叫 `name` 的元素(先序)。
        func first(_ name: String) -> Node? {
            for child in elements {
                if child.name == name { return child }
                if let hit = child.first(name) { return hit }
            }
            return nil
        }

        /// 子树里所有叫 `name` 的元素(先序,不进入命中的元素内部)。
        func all(_ name: String) -> [Node] {
            var out: [Node] = []
            for child in elements {
                if child.name == name { out.append(child) } else { out.append(contentsOf: child.all(name)) }
            }
            return out
        }

        /// 子树全部文字。`skippingRoles` 里的 span 不算。
        func textContent(skippingRoles: Set<String> = []) -> String {
            var out = ""
            for child in children {
                switch child {
                case let .text(t): out += t
                case let .element(e):
                    if let role = e.attr("role"), skippingRoles.contains(role) { continue }
                    if e.name == "br" { out += "\n" } else { out += e.textContent(skippingRoles: skippingRoles) }
                }
            }
            return out
        }
    }

    private final class TreeBuilder: NSObject, XMLParserDelegate {
        var stack: [Node] = []
        var root: Node?
        var text = ""

        private static func localName(_ qualified: String) -> String {
            guard let colon = qualified.lastIndex(of: ":") else { return qualified }
            return String(qualified[qualified.index(after: colon)...])
        }

        private func flushText() {
            guard !text.isEmpty, let top = stack.last else {
                text = ""
                return
            }
            top.children.append(.text(text))
            text = ""
        }

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                    qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
            flushText()
            var attrs: [String: String] = [:]
            for (k, v) in attributeDict {
                let local = Self.localName(k)
                // 同名时带前缀的不盖掉不带前缀的(`begin` 不会有前缀,`agent`/`key` 这类只会出现一次)。
                if attrs[local] == nil || !k.contains(":") { attrs[local] = v }
            }
            let node = Node(name: Self.localName(elementName), attributes: attrs)
            stack.last?.children.append(.element(node))
            if root == nil { root = node }
            stack.append(node)
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            flushText()
            _ = stack.popLast()
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            text += string
        }

        func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
            text += String(data: CDATABlock, encoding: .utf8) ?? ""
        }
    }

    static func parseTree(_ raw: String) throws -> Node {
        var text = raw
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        if let node = buildTree(text) { return node }
        // 修复两样常见的坏输入:裸 `&`,以及被当成 JSON 字符串转义过的整份 TTML(`\"`)。
        let ampersand = try! NSRegularExpression(pattern: "&(?!(amp|lt|gt|quot|apos|#[0-9]+|#x[0-9a-fA-F]+);)")
        let escaped = ampersand.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "&amp;")
        if let node = buildTree(escaped) { return node }
        let unquoted = escaped.replacingOccurrences(of: "\\\"", with: "\"").replacingOccurrences(of: "\\n", with: "\n")
        if let node = buildTree(unquoted) { return node }
        throw ParseError.malformed("XML parse failed")
    }

    private static func buildTree(_ text: String) -> Node? {
        guard let data = text.data(using: .utf8) else { return nil }
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = false
        parser.shouldReportNamespacePrefixes = false
        let builder = TreeBuilder()
        parser.delegate = builder
        guard parser.parse(), let root = builder.root else { return nil }
        return root
    }

    // MARK: - 解读

    private struct RawToken {
        var text: String
        var begin: Int?
        var end: Int?
        var spaceAfter = false
        /// 换行缩进带来的词界(只在全文没有普通空格时才算):两个汉字 / 假名之间不补空格。
        var softSpaceAfter = false
        var charOffsets: [Int]?
    }

    private struct ParagraphContent {
        var main: [RawToken] = []
        var background: [RawToken] = []
        var inlineTranslation: String?
        var inlineRoman: String?
        /// 背景人声 span 里自己的内联译文、读音(AMLL 方言:x-bg 里面再嵌 x-translation / x-roman)。
        var inlineBackgroundTranslation: String?
        var inlineBackgroundRoman: String?
    }

    private static let roleTranslation: Set<String> = ["x-translation"]
    private static let roleRoman: Set<String> = ["x-roman", "x-romanization", "x-transliteration"]
    private static let roleBackground = "x-bg"

    static func interpret(_ root: Node, options: Options) throws -> StageDocument {
        guard root.name == "tt" else { throw ParseError.notTTML }
        let timing: StageDocument.Timing
        switch root.attr("timing")?.lowercased() {
        case "line": timing = .line
        case "none": timing = .none
        default: timing = .word
        }
        let language = root.attr("lang")
        let head = root.first("head")
        let body = root.first("body")

        // 演唱者:head 里的 agent 元素。
        var agents: [StageAgent] = []
        for node in head?.all("agent") ?? [] {
            guard let id = node.attr("id"), !id.isEmpty else { continue }
            let kind = StageAgent.Kind(rawValue: node.attr("type")?.lowercased() ?? "") ?? StageDuet.kind(forUndeclared: id)
            if !agents.contains(where: { $0.id == id }) { agents.append(StageAgent(id: id, kind: kind)) }
        }

        // iTunesMetadata 里的译文、音译、作者。
        let metadata = head?.first("iTunesMetadata")
        let translation = pickTrack(metadata?.all("translation") ?? [], preferred: options.preferredTranslationLanguages,
                                    excludeTypes: ["replacement"])
        let transliteration = pickTrack(metadata?.all("transliteration") ?? [], preferred: options.preferredTransliterationLanguages,
                                        excludeTypes: [])
        var translations: [String: String] = [:]
        var backgroundTranslations: [String: String] = [:]
        for text in translation?.all("text") ?? [] {
            guard let key = text.attr("for") else { continue }
            let value = collapse(text.textContent(skippingRoles: [roleBackground]))
            if !value.isEmpty { translations[key] = value }
            // 背景人声的译文:同一个 `<text for>` 里的 x-bg 段(Apple TTML 的写法)。
            let bg = collapse(backgroundText(text))
            if !bg.isEmpty { backgroundTranslations[key] = bg }
        }
        var transliterations: [String: StageTransliteration] = [:]
        var backgroundTransliterations: [String: StageTransliteration] = [:]
        let spacesInDocument = documentHasPlainSpaces(body)
        for text in transliteration?.all("text") ?? [] {
            guard let key = text.attr("for") else { continue }
            var content = ParagraphContent()
            collect(text, bounds: (nil, nil), into: &content, background: false, newlineIsBoundary: !spacesInDocument)
            let plain = collapse(text.textContent(skippingRoles: [roleBackground]))
            if !plain.isEmpty {
                let timed = content.main.contains { $0.begin != nil }
                let syllables = timed ? finalize(content.main, lineBegin: nil, lineEnd: nil) : nil
                transliterations[key] = StageTransliteration(text: plain, syllables: syllables)
            }
            // 背景人声的读音:同一个 `<text for>` 里的 x-bg 段,可以逐音节带时间。
            let bgPlain = collapse(backgroundText(text))
            if !bgPlain.isEmpty {
                let timed = content.background.contains { $0.begin != nil }
                let syllables = timed ? finalize(content.background, lineBegin: nil, lineEnd: nil) : nil
                backgroundTransliterations[key] = StageTransliteration(text: bgPlain, syllables: syllables)
            }
        }
        let songwriters = (metadata?.all("songwriter") ?? []).map { collapse($0.textContent()) }.filter { !$0.isEmpty }

        // 正文。
        let paragraphs = body?.all("p") ?? []
        // 没有时间轴的文档(timing="None"):<p> 不带时间也收(行首当 0,整页由舞台静态排),每个 <div>(除第一个)的
        // 第一行记成「新的一段」。
        var stanzaStarts = Set<Int>()
        if timing == .none {
            var index = 0
            for (n, div) in (body?.all("div") ?? []).enumerated() {
                let count = div.all("p").count
                if n > 0, count > 0 { stanzaStarts.insert(index) }
                index += count
            }
        }
        var lines: [StageLine] = []
        var pendingEnds: [Int] = []  // 没有行尾时先记下,排好序后用下一行行首补
        // 没有 itunes:key 的行补一个 L<n>,跳过文档里已经用掉的号。
        var usedKeys = Set(paragraphs.compactMap { $0.attr("key") }.filter { !$0.isEmpty })
        var nextAutoKey = 1
        func autoKey() -> String {
            while usedKeys.contains("L\(nextAutoKey)") { nextAutoKey += 1 }
            usedKeys.insert("L\(nextAutoKey)")
            return "L\(nextAutoKey)"
        }
        for (paragraphIndex, p) in paragraphs.enumerated() {
            let key = p.attr("key").flatMap { $0.isEmpty ? nil : $0 } ?? autoKey()
            var content = ParagraphContent()
            let pBegin = parseTime(p.attr("begin"))
            var pEnd = parseTime(p.attr("end"))
            if pEnd == nil, let pBegin, let dur = parseTime(p.attr("dur")) { pEnd = pBegin + dur }
            collect(p, bounds: (pBegin, pEnd), into: &content, background: false, newlineIsBoundary: !spacesInDocument)

            var agentID = p.attr("agent").flatMap { $0.isEmpty ? nil : $0 }
            if agentID == nil, let (prefix, index) = legacyAgentPrefix(content.main) {
                agentID = prefix
                stripLegacyPrefix(&content.main, upTo: index)
            }
            // `itunes:timing="Line"` 的文档正常就没有音节 span;真带了有时间的 span 就照用,不丢数据。
            let forcedLineSync = p.attr("sync")?.lowercased() == "line"
            let mainTimed = content.main.contains { $0.begin != nil }
            let allTokens = content.main + content.background
            let tokenBegin = allTokens.compactMap(\.begin).min()
            let tokenEnd = allTokens.compactMap { $0.end ?? $0.begin }.max()
            // 行窗口 = <p> 声明、主唱音节、背景人声音节三者的并集;主唱自己的起止另由 `StageLine.mainBeginMs/mainEndMs` 给。
            guard let begin = [pBegin, tokenBegin].compactMap({ $0 }).min() ?? (timing == .none ? 0 : nil) else { continue }
            let declaredEnd = pEnd ?? tokenEnd
            let lineEndGuess = declaredEnd ?? begin
            var main: [StageSyllable]
            var lineSynced = false
            if mainTimed && !forcedLineSync {
                main = finalize(content.main, lineBegin: begin, lineEnd: lineEndGuess)
            } else {
                lineSynced = true
                let text = collapse(joinTokens(content.main))
                main = text.isEmpty ? [] : [StageSyllable(text: text, beginMs: begin, endMs: max(begin, lineEndGuess))]
            }
            let background = content.background.isEmpty ? []
                : finalize(content.background, lineBegin: begin, lineEnd: lineEndGuess)
            if main.isEmpty && background.isEmpty { continue }
            if main.isEmpty {
                // 只有背景人声的行:主唱空着不画,背景人声照常。
                lineSynced = false
            }
            var line = StageLine(index: 0, key: key, beginMs: begin, endMs: declaredEnd ?? begin, agentID: agentID,
                                 lineSynced: lineSynced, main: main, background: background,
                                 translation: translations[key] ?? content.inlineTranslation.map(collapse),
                                 transliteration: transliterations[key]
                                    ?? content.inlineRoman.map { StageTransliteration(text: collapse($0)) })
            if line.translation?.isEmpty == true { line.translation = nil }
            line.backgroundTranslation = backgroundTranslations[key] ?? content.inlineBackgroundTranslation.map(collapse)
            if line.backgroundTranslation?.isEmpty == true { line.backgroundTranslation = nil }
            line.backgroundTransliteration = backgroundTransliterations[key]
                ?? content.inlineBackgroundRoman.map { StageTransliteration(text: collapse($0)) }
            if line.backgroundTransliteration?.text.isEmpty == true { line.backgroundTransliteration = nil }
            line.startsStanza = stanzaStarts.contains(paragraphIndex)
            lines.append(line)
            pendingEnds.append(declaredEnd == nil ? 1 : 0)
        }

        // 按行首稳定排序(同起点保持文档顺序)。
        let order = lines.indices.sorted { a, b in
            lines[a].beginMs != lines[b].beginMs ? lines[a].beginMs < lines[b].beginMs : a < b
        }
        var sorted = order.map { lines[$0] }
        let missingEnd = order.map { pendingEnds[$0] == 1 }
        for i in sorted.indices {
            sorted[i].index = i
            if missingEnd[i], sorted[i].endMs <= sorted[i].beginMs {
                // 没有行尾也没有音节:取下一行行首,最后一行 +5s。
                let next = i + 1 < sorted.count ? sorted[i + 1].beginMs : sorted[i].beginMs + 5000
                let end = max(sorted[i].beginMs, next)
                sorted[i].endMs = end
                if sorted[i].lineSynced, !sorted[i].main.isEmpty { sorted[i].main[0].endMs = end }
            }
        }

        // 行上引用了 head 里没声明的 agent:补一条。
        for line in sorted {
            guard let id = line.agentID, !agents.contains(where: { $0.id == id }) else { continue }
            agents.append(StageAgent(id: id, kind: StageDuet.kind(forUndeclared: id)))
        }

        return StageDocument(
            timing: timing, language: language, durationMs: parseTime(body?.attr("dur")), agents: agents, lines: sorted,
            songwriters: songwriters, translationLanguage: translation?.attr("lang"), transliterationLanguage: transliteration?.attr("lang"),
            translationAutomaticallyCreated: isAutomaticallyCreated(translation),
            transliterationAutomaticallyCreated: isAutomaticallyCreated(transliteration))
    }

    /// 选中的那份副轨是不是机器自动生成:Apple TTML 的 `automaticallyCreated="true"`、聚合 TTML 的 `lm:auto="true"`
    /// (属性按本地名存,前缀已去掉)。判据同引擎 `lyricsagg/ttml_read.go`。
    private static func isAutomaticallyCreated(_ track: Node?) -> Bool {
        guard let track else { return false }
        return track.attr("automaticallyCreated")?.lowercased() == "true" || track.attr("auto")?.lowercased() == "true"
    }

    /// 一个元素里 x-bg 段的文字(多段用空格接起来;x-bg 可能包在别的 span 里)。
    private static func backgroundText(_ node: Node) -> String {
        var parts: [String] = []
        func visit(_ n: Node) {
            for child in n.elements {
                if child.attr("role") == roleBackground { parts.append(child.textContent()) } else { visit(child) }
            }
        }
        visit(node)
        return parts.joined(separator: " ")
    }

    /// 同一类副轨(译文或音译)有多份时挑一份:先按想要的语言精确匹配,再按主语言,最后取第一份。
    private static func pickTrack(_ nodes: [Node], preferred: [String], excludeTypes: Set<String>) -> Node? {
        let usable = nodes.filter { !excludeTypes.contains(($0.attr("type") ?? "").lowercased()) }
        guard !usable.isEmpty else { return nil }
        for want in preferred {
            if let hit = usable.first(where: { ($0.attr("lang") ?? "").caseInsensitiveCompare(want) == .orderedSame }) { return hit }
        }
        for want in preferred {
            let primary = want.split(separator: "-").first.map(String.init)?.lowercased() ?? want.lowercased()
            if let hit = usable.first(where: {
                ($0.attr("lang") ?? "").lowercased().split(separator: "-").first.map(String.init) == primary
            }) { return hit }
        }
        return usable.first
    }

    /// 整份正文里有没有普通空格(不是只有换行缩进的空白)。没有时换行才算词界(美化排版又全文无空格的文档)。
    private static func documentHasPlainSpaces(_ body: Node?) -> Bool {
        guard let body else { return false }
        func scan(_ node: Node) -> Bool {
            for child in node.children {
                switch child {
                case let .text(t):
                    let trimmed = t.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmed.isEmpty {
                        if t.contains(" ") && !t.contains("\n") && !t.contains("\r") { return true }
                    } else if t.contains(" ") {
                        return true
                    }
                case let .element(e):
                    // 内联译文、音译里的空格不算正文的空格。
                    if let role = e.attr("role"), roleTranslation.contains(role) || roleRoman.contains(role) { continue }
                    if scan(e) { return true }
                }
            }
            return false
        }
        return scan(body)
    }

    /// 把一个元素的子节点收成计时单元。`bounds` 是最近一层带时间的祖先给的范围,给没有时间的单元定界。
    private static func collect(_ node: Node, bounds: (Int?, Int?), into content: inout ParagraphContent, background: Bool,
                                newlineIsBoundary: Bool) {
        func markBoundary(soft: Bool = false) {
            if background {
                guard !content.background.isEmpty else { return }
                if soft { content.background[content.background.count - 1].softSpaceAfter = true }
                else { content.background[content.background.count - 1].spaceAfter = true }
            } else if !content.main.isEmpty {
                if soft { content.main[content.main.count - 1].softSpaceAfter = true }
                else { content.main[content.main.count - 1].spaceAfter = true }
            }
        }
        func isNewline(_ s: Substring) -> Bool { s.contains("\n") || s.contains("\r") }
        func append(_ token: RawToken) {
            if background { content.background.append(token) } else { content.main.append(token) }
        }
        /// 普通空格、制表符是词界;带换行的空白(美化排版的缩进)只在整份文档没有普通空格时才算。
        func isBoundaryWhitespace(_ s: Substring) -> Bool {
            guard !s.isEmpty else { return false }
            if s.contains("\n") || s.contains("\r") { return newlineIsBoundary }
            return true
        }
        /// 一段文字:首尾空白按词界处理,中间的按空白拆成几个没有时间的单元。
        func appendText(_ raw: String, begin: Int?, end: Int?, charOffsets: [Int]? = nil) {
            let leading = raw.prefix { $0.isWhitespace }
            let trailing = raw.reversed().prefix { $0.isWhitespace }
            let core = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            // span 里自带的首尾空格(「Hel 」「 lo」)总是词界,不管文档别处怎么写。
            if !leading.isEmpty, isBoundaryWhitespace(Substring(leading)) || (begin != nil && leading.contains(" ")) {
                markBoundary(soft: isNewline(Substring(leading)) && !leading.contains(" "))
            }
            guard !core.isEmpty else { return }
            if begin != nil {
                append(RawToken(text: collapse(core), begin: begin, end: end, charOffsets: charOffsets))
            } else {
                let words = core.split(whereSeparator: { $0.isWhitespace })
                for (i, word) in words.enumerated() {
                    append(RawToken(text: String(word), begin: nil, end: nil, spaceAfter: i < words.count - 1))
                }
            }
            let trailingText = Substring(String(trailing.reversed()))
            if !trailing.isEmpty, isBoundaryWhitespace(trailingText) || (begin != nil && trailing.contains(" ")) {
                markBoundary(soft: isNewline(trailingText) && !trailingText.contains(" "))
            }
        }

        for child in node.children {
            switch child {
            case let .text(t):
                if t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    if isBoundaryWhitespace(Substring(t)) { markBoundary(soft: isNewline(Substring(t))) }
                } else {
                    appendText(t, begin: nil, end: nil)
                }
            case let .element(e):
                if e.name == "br" {
                    markBoundary()
                    continue
                }
                guard e.name == "span" else {
                    collect(e, bounds: bounds, into: &content, background: background, newlineIsBoundary: newlineIsBoundary)
                    continue
                }
                let role = e.attr("role")
                if role == roleBackground {
                    let b = parseTime(e.attr("begin")) ?? bounds.0
                    let en = parseTime(e.attr("end")) ?? bounds.1
                    collect(e, bounds: (b, en), into: &content, background: true, newlineIsBoundary: newlineIsBoundary)
                    continue
                }
                if let role, roleTranslation.contains(role) {
                    // 背景人声 span 里的内联译文是背景人声自己的,不能拿来当主句的译文(AMLL 把它写在 x-bg 里面,排在主句译文前)。
                    if background {
                        if content.inlineBackgroundTranslation == nil { content.inlineBackgroundTranslation = e.textContent() }
                    } else if content.inlineTranslation == nil {
                        content.inlineTranslation = e.textContent()
                    }
                    continue
                }
                if let role, roleRoman.contains(role) {
                    if background {
                        if content.inlineBackgroundRoman == nil { content.inlineBackgroundRoman = e.textContent() }
                    } else if content.inlineRoman == nil {
                        content.inlineRoman = e.textContent()
                    }
                    continue
                }
                let begin = parseTime(e.attr("begin"))
                var end = parseTime(e.attr("end"))
                if end == nil, let begin, let dur = parseTime(e.attr("dur")) { end = begin + dur }
                let hasChildSpans = e.elements.contains { $0.name == "span" }
                if hasChildSpans {
                    // 包装 span(带不带时间都一样):子 span 自己的时间说了算,外层只给没时间的子单元定界。
                    collect(e, bounds: (begin ?? bounds.0, end ?? bounds.1), into: &content, background: background,
                            newlineIsBoundary: newlineIsBoundary)
                    continue
                }
                let charOffsets = e.attr("charTimes").map {
                    $0.split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
                }
                let text = e.textContent()
                if let begin {
                    appendText(text, begin: begin, end: end ?? begin, charOffsets: charOffsets)
                } else {
                    appendText(text, begin: nil, end: nil)
                }
            }
        }
    }

    /// 计时单元 → 音节:没有时间的单元在前后有时间的邻居之间按字数插值,行首的从行首开始、行尾的到行尾为止。
    private static func finalize(_ tokens: [RawToken], lineBegin: Int?, lineEnd: Int?) -> [StageSyllable] {
        var tokens = tokens.filter { !$0.text.isEmpty }
        guard !tokens.isEmpty else { return [] }
        var i = 0
        while i < tokens.count {
            guard tokens[i].begin == nil else {
                i += 1
                continue
            }
            var j = i
            while j < tokens.count, tokens[j].begin == nil { j += 1 }
            let start = i > 0 ? (tokens[i - 1].end ?? tokens[i - 1].begin ?? 0) : (lineBegin ?? tokens[j < tokens.count ? j : i].begin ?? 0)
            let stop = j < tokens.count ? (tokens[j].begin ?? start) : (lineEnd ?? start)
            let span = max(0, stop - start)
            let weights = tokens[i..<j].map { max(1, $0.text.count) }
            let total = weights.reduce(0, +)
            var cursor = Double(start)
            for (k, index) in (i..<j).enumerated() {
                let length = Double(span) * Double(weights[k]) / Double(total)
                tokens[index].begin = Int(cursor.rounded())
                cursor += length
                tokens[index].end = Int(cursor.rounded())
            }
            i = j
        }
        return tokens.enumerated().map { index, token in
            let begin = token.begin ?? 0
            let end = max(begin, token.end ?? begin)
            let offsets = token.charOffsets.flatMap { $0.count == token.text.count ? $0 : nil }
            var space = token.spaceAfter
            if !space, token.softSpaceAfter, index + 1 < tokens.count {
                let cjkPair = token.text.last.map { StageScript.isCJKGrapheme($0) } == true
                    && tokens[index + 1].text.first.map { StageScript.isCJKGrapheme($0) } == true
                space = !cjkPair
            }
            return StageSyllable(text: token.text, beginMs: begin, endMs: end,
                                 spaceAfter: space && index < tokens.count - 1, charOffsetsMs: offsets)
        }
    }

    private static func joinTokens(_ tokens: [RawToken]) -> String {
        var out = ""
        for (i, t) in tokens.enumerated() {
            out += t.text
            if t.spaceAfter, i < tokens.count - 1 { out += " " }
        }
        return out
    }

    /// 旧写法:正文开头的「v1：」「v2:」是演唱者,不是歌词。
    private static let legacyPrefix = try! NSRegularExpression(pattern: #"^\s*(v[0-9]{1,4})\s*[:：]\s*"#, options: [.caseInsensitive])

    private static func legacyAgentPrefix(_ tokens: [RawToken]) -> (String, Int)? {
        // 前缀可能被拆在前几个单元里(「v1」「：」),拼起开头几个单元再认。
        var joined = ""
        for (i, token) in tokens.prefix(4).enumerated() {
            joined += token.text
            let range = NSRange(joined.startIndex..., in: joined)
            if let m = legacyPrefix.firstMatch(in: joined, range: range), let r = Range(m.range(at: 1), in: joined) {
                return (joined[r].lowercased(), i)
            }
        }
        return nil
    }

    private static func stripLegacyPrefix(_ tokens: inout [RawToken], upTo index: Int) {
        var consumed = 0
        var joined = ""
        for i in 0...index { joined += tokens[i].text }
        let range = NSRange(joined.startIndex..., in: joined)
        guard let m = legacyPrefix.firstMatch(in: joined, range: range) else { return }
        var remove = m.range.length
        while consumed <= index, remove > 0, !tokens.isEmpty {
            let length = (tokens[0].text as NSString).length
            if length <= remove {
                remove -= length
                tokens.removeFirst()
                consumed += 1
            } else {
                tokens[0].text = (tokens[0].text as NSString).substring(from: remove).trimmingCharacters(in: .whitespaces)
                remove = 0
            }
        }
        while let first = tokens.first, first.text.isEmpty { tokens.removeFirst() }
    }

    /// 连续空白压成一个空格、去首尾。
    static func collapse(_ s: String) -> String {
        s.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }
}
