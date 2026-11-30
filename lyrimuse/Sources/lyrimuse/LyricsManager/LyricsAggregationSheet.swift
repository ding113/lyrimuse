import AppKit
import LyrimuseCore
import SwiftUI

/// 「聚合来源」只读弹窗:这份歌词的各部分分别取自哪个来源、每个候选这一轮的结局、音频对齐做没做。
///
/// 取代上游的「解析决策」(`LyricsDecisionSheet`,旧打分选源那一轮的存档):聚合管线下不再给来源打分、也不再"选用某一个源",
/// 没有"谁赢了、凭什么"可解释,能说的是「正文、逐句时间、逐字时间、译文、读音各取自谁」。数据是条目上的
/// `lyrics_aggregation`(`LyricsAggregationRecord`),打开那一刻解一次;引擎版本更新加的字段这里不认识就不显示。
struct LyricsAggregationSheet: View {
    let summary: EnrichCacheStore.Summary
    let record: LyricsAggregationRecord
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    featuresSection
                    candidatesSection
                    audioSection
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            HStack {
                Button(copied ? L10n.t("已拷贝") : L10n.t("拷贝")) { copyRecord() }
                    .help(L10n.t("拷贝这份聚合记录（JSON），反馈问题时附上"))
                Spacer()
                Button(L10n.t("完成")) { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(14)
        }
        .frame(width: 540, height: 580)
    }

    // MARK: - 头部

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(L10n.t("聚合来源"))
                .font(.title3.weight(.semibold))
            Text(summary.artist.isEmpty ? summary.title : "\(summary.title) — \(summary.artist)")
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            if let date = record.generatedAt {
                Text(String(format: L10n.t("合成于 %@"),
                            date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: L10n.locale))))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(20)
    }

    // MARK: - 各部分取自

    private var featuresSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle(L10n.t("各部分取自"))
            ForEach(LyricsAggregationRecord.Kind.allCases, id: \.self) { kind in
                if let feature = record.feature(kind), let source = feature.source, !source.isEmpty {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 8) {
                            Text(Self.title(kind))
                                .foregroundStyle(.secondary)
                                .frame(width: 92, alignment: .leading)
                            sourceLabel(source)
                            if let lang = feature.lang, !lang.isEmpty, kind == .translation || kind == .transliteration {
                                Text(lang)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                            if let coverage = feature.coverage, coverage > 0, coverage < 0.995 {
                                Text(String(format: L10n.t("覆盖 %@"), Self.percent(coverage)))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                        }
                        // 按行混用了几家(背景人声按行挑,06 章 §13):其余各家各取了几行。
                        ForEach(Array((feature.others ?? []).enumerated()), id: \.offset) { _, part in
                            Text(Self.othersText(part))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .padding(.leading, 100)
                        }
                    }
                }
            }
        }
    }

    // MARK: - 候选

    private var candidatesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle(L10n.t("候选"))
            ForEach(Array(record.orderedCandidates.enumerated()), id: \.offset) { _, candidate in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    sourceLabel(candidate.source)
                        .frame(width: 150, alignment: .leading)
                    Text(Self.candidateSummary(candidate))
                        .font(.callout)
                        .foregroundStyle(candidate.isRejected ? Color.secondary : Color.primary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .opacity(candidate.isRejected ? 0.75 : 1)
            }
        }
    }

    // MARK: - 音频对齐

    private var audioSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionTitle(L10n.t("音频对齐"))
            Text(Self.audioSummary(record.audio))
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            if let audio = record.audio, audio.applied == true, audio.audioLines + audio.textLines > 0 {
                Text(String(format: L10n.t("%1$@ 行采用音频时间，%2$@ 行保留文本时间"), "\(audio.audioLines)", "\(audio.textLines)"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let passes = record.audio?.passes, passes > 1 {
                Text(String(format: L10n.plural("这份逐字时间拼了 %@ 次播放", count: passes), "\(passes)"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let model = record.audio?.model, !model.isEmpty {
                Text(model)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
            }
            // App 这边记着的:开头几句测出的整体偏移(下次播放直接沿用)、还没凑够的逐字结果。
            let memory = AudioAlignmentService.shared.records(forEntryKey: summary.key)
            if let ms = memory.textMinusAudioMs {
                Text(AudioAlignmentService.memoryText(textMinusAudioMs: ms))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if record.audio == nil, let coverage = memory.pendingCoverage {
                Text(String(format: L10n.t("这首已采到 %@，下次播到剩下的部分时补上"), AudioAlignmentService.percentText(coverage)))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - 零件

    private func sectionTitle(_ text: String) -> some View {
        Text(text)
            .font(.headline)
    }

    private func sourceLabel(_ source: String) -> some View {
        HStack(spacing: 6) {
            Circle()
                .fill(sourceColor(source))
                .frame(width: 8, height: 8)
            Text(sourceDisplayName(source))
                .lineLimit(1)
        }
    }

    private func copyRecord() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(record), let text = String(data: data, encoding: .utf8) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copied = true
    }

    // MARK: - 措辞(静态,selftest 可以直接核)

    static func title(_ kind: LyricsAggregationRecord.Kind) -> String {
        switch kind {
        case .text: return L10n.t("正文")
        case .lineTiming: return L10n.t("逐句时间")
        case .syllableTiming: return L10n.t("逐字时间")
        case .subwordTiming: return L10n.t("逐音节时间")
        case .translation: return L10n.t("译文")
        case .transliteration: return L10n.t("读音")
        case .agents: return L10n.t("演唱者")
        case .backgroundVocals: return L10n.t("背景人声")
        }
    }

    /// 「另有 N 行取自 X」:一部分按行混用了几家时,主来源之外的一家。
    static func othersText(_ part: LyricsAggregationRecord.Feature.Part) -> String {
        let lines = part.lines ?? 0
        return String(format: L10n.plural("另有 %1$@ 行取自 %2$@", count: lines), "\(lines)", sourceDisplayName(part.source))
    }

    /// 剔除原因:聚合器(lyricsagg)和引擎身份闸给的机器代码翻成人话;不认识的代码原样显示,比"未知原因"好查。
    static func reasonText(_ code: String) -> String {
        switch code {
        case "duration-overshoot": return L10n.t("时长不符")
        case "too-few-lines": return L10n.t("歌词行太少")
        case "garbled-text": return L10n.t("乱码")
        case "outlier": return L10n.t("与其他来源不一致")
        case "unaligned": return L10n.t("无法与正文对齐")
        case "untimed": return L10n.t("没有时间轴")
        case "identity-mismatch": return L10n.t("歌曲不符")
        case "version-mismatch": return L10n.t("版本不符")
        case "text-changed": return L10n.t("正文已改动")
        case "credits-only": return L10n.t("只有制作信息")
        case "instrumental-version": return L10n.t("伴奏版")
        case "garbled": return L10n.t("乱码")
        case "timeline-intrusion": return L10n.t("间奏里多出歌词行")
        default: return code
        }
    }

    static func candidateSummary(_ c: LyricsAggregationRecord.Candidate) -> String {
        if c.isRejected {
            return String(format: L10n.t("已剔除：%@"), reasonText(c.reason ?? ""))
        }
        var parts: [String] = [c.isTextBase ? L10n.t("正文基准") : L10n.t("已对齐")]
        if let offset = c.offsetMs, offset != 0 {
            parts.append(String(format: L10n.t("偏移 %@ 毫秒"), offset > 0 ? "+\(offset)" : "\(offset)"))
        }
        if !c.isTextBase, let match = c.lineMatch, match > 0 {
            parts.append(String(format: L10n.t("行匹配 %@"), percent(match)))
        }
        if let lines = c.lines, lines > 0 {
            parts.append(String(format: L10n.t("%@ 行"), "\(lines)"))
        }
        // 逐音节来源(词被切成音节)也带逐字,标更细的那一级就够了。
        if c.subword == true {
            parts.append(L10n.t("逐音节"))
        } else if c.syllables == true {
            parts.append(L10n.t("逐字"))
        }
        return parts.joined(separator: " · ")
    }

    static func audioSummary(_ audio: LyricsAggregationRecord.Audio?) -> String {
        guard let audio else { return L10n.t("还没有对这首歌做过音频对齐") }
        if audio.applied == true {
            let offset = audio.offsetMs ?? 0
            return String(format: L10n.t("已采用，整体偏移 %@ 毫秒"), offset > 0 ? "+\(offset)" : "\(offset)")
        }
        return String(format: L10n.t("未采用：%@"), audioReasonText(audio.reason ?? ""))
    }

    /// 整首没用音频时间的原因(lyricsagg.applyAudio 的 Reason)。跟候选的剔除原因分开:同一个 too-few-lines 在这里是
    /// "模型对上的行太少",不是"这份候选的行太少"。
    static func audioReasonText(_ code: String) -> String {
        switch code {
        case "too-many-deviations": return L10n.t("偏差过大的行太多")
        case "too-few-lines": return L10n.t("模型对上的行太少")
        case "no-common-onsets": return L10n.t("找不到可对照的起音点")
        case "text-changed": return L10n.t("正文已改动")
        default: return reasonText(code)
        }
    }

    static func percent(_ value: Double) -> String {
        value.formatted(.percent.precision(.fractionLength(0)).locale(L10n.locale))
    }
}

/// 这首没有聚合记录时(旧版本选定的歌词、手动改过或采纳过别的候选)那一页。
struct LyricsAggregationUnavailableSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 16) {
            ContentUnavailableView(L10n.t("这首歌的歌词没有聚合记录"), systemImage: "square.stack.3d.up",
                                   description: Text(L10n.t("手动修改、采纳候选或旧版本选定的歌词不经过聚合；重新自动匹配后可以查看")))
            HStack {
                Spacer()
                Button(L10n.t("完成")) { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 400, height: 260)
    }
}
