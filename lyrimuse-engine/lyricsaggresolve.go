package main

// 新聚合管线接进自动解析(docs/research/lyrics-rewrite/06-engine-integration.md)。
//
// 自动解析(首次解析、首轮先上屏、升级重试、补空、重评、手动重新匹配、按组重搜)不再「各源打分、取分最高的那一份」:
// 过了身份 / 版本闸的候选全部交给 lyricsagg.Aggregate,按固定优先级(applemusic > amll > netease > qq > soda > kugou >
// musixmatch > 其余)逐项取用正文、逐句时间、逐字时间、逐音节、读音、演唱者、背景人声,译文另按 netease > qq > applemusic >
// 其余(lyricsagg.FeaturePriority),合成一份;正在放的播放器自己给的
// 那一份在对得上时当时间基准(TimeBasePlayerNative)。结果写回原来的正文格式(LRC / YRC / 译文 LRC / 罗马音 LRC / 背景
// 人声轨),现有的渲染、导出、灵动岛、菜单栏、歌词管理照常读;出处记进条目的 lyrics_aggregation(跟 App 约定的 JSON),
// TTML 落进 lyrimuse-lyrics-ttml/(lyricsttmlstore.go)。
//
// 打分那一步还在跑:手动搜索弹窗(search-lyrics)照旧按它排序、摊开分项;身份 / 版本闸的判据(判废、版本不符、末句超长……)
// 也出自它。自动解析只拿它回答「这一份是不是这首歌、这一版」,谁的分高不再决定显示哪一份(aggGateReason)。

import (
	"context"
	"fmt"
	"log/slog"
	"math"
	"slices"
	"sort"
	"strconv"
	"strings"
	"time"

	"github.com/Yudaotor/lyrimuse/lyrimuse-engine/lyricsagg"
)

// lyricsAggregation 是条目里的 lyrics_aggregation:当前这份歌词是哪一轮聚合合成的、各项特性取自哪个来源、每个候选的结局。
// 字段形状是跟 App 约定的契约(06-engine-integration.md §3),改名、删字段要两边一起改。features / candidates 原样是
// lyricsagg.Provenance 的那两项(特性名换成契约里的写法,见 aggFeatureNames),引擎身份闸挡下的候选也在 candidates 里
// (status rejected)。只在歌词是自动聚合出来的时候有;手改、采纳、文件自带歌词优先、清空之后清掉(clearLyricsAggregation)。
type lyricsAggregation struct {
	Pipeline   int                       `json:"pipeline"`
	At         string                    `json:"at"`
	TextSource string                    `json:"text_source"`
	TimeBase   string                    `json:"time_base"`
	Features   []lyricsagg.FeatureProv   `json:"features"`
	Candidates []lyricsagg.CandidateProv `json:"candidates"`
	// Audio:App 交来的音频对齐结果并进来之后的仲裁摘要(lyricsaudioalign.go);没并过时为 null(不省略:契约里这个键一直在)。
	// 不是 null 就是「这条对过音频」:对齐结果本身存在 TTML 旁边的时间材料里,下一次自动重新聚合时按它重新仲裁一遍
	// (reapplyStoredAudio),不会悄悄丢掉。
	Audio *lyricsAggAudio `json:"audio"`
	// TTML:这首的 TTML 相对配置目录的路径(lyrimuse-lyrics-ttml/<名字>.ttml);还没写成时为空串。
	TTML string `json:"ttml"`

	// 下面两项是契约之外的可选键(App 的解码器不认识的键直接跳过,老版本读到也不出错),记的是这份结果配上的是哪一条:
	// 自动解析不再写判决之后,后面那几处(学歌手别名、专辑回填的旁证、MV 的歌曲版时长、候选封面兜底)改读它们
	// (aggregationMatchDecision)。
	//
	// Matched:正文来源那一条候选报的身份(匹配到的歌手 / 歌名 / 专辑 / 曲长 / 封面),空的省略。
	Matched *lyricsAggMatch `json:"matched,omitempty"`
	// Covers:对上了的其余候选自带的封面(去重、最多 lyricsAggCoversMax 张,跟 Matched 那张重复的不记),按优先级排。
	Covers []lyricsAggCover `json:"covers,omitempty"`
	// Priority:合成时用的来源名次的指纹(lyricsagg.PrioritySignature,全局名次和按部分覆盖的名次一起算),也是契约之外的
	// 可选键。名次改了之后(2026-11-30 把 Musixmatch 调到酷狗之后、译文单独一套名次),对不上的条目在下次播到时按新名次重新合成
	// 一次(needsLyricsReaggregate);老条目没有这个键,也算对不上。合成规则改了看的是 Pipeline。
	Priority string `json:"priority,omitempty"`
}

// lyricsAggMatch:lyrics_aggregation.matched。
type lyricsAggMatch struct {
	Source string `json:"source"`
	Artist string `json:"artist,omitempty"`
	Title  string `json:"title,omitempty"`
	Album  string `json:"album,omitempty"`
	// DurationSecs:这首歌「歌曲版」的长度,给 MV 这类时长带片头片尾或没有时长的流当兜底(App 的进度条、Apple 专辑回填)。
	// 正文来源自报的曲长;它没报时用它借来的那个(amll,BorrowedDurationSecs);还没有就取对上了的候选自报曲长的中位数
	// (同判决里 song_duration_secs 的取法)。都没有时省略。
	DurationSecs float64 `json:"duration_secs,omitempty"`
	Cover        string  `json:"cover,omitempty"`
}

// lyricsAggCover:lyrics_aggregation.covers 的一项。Album 是那个源报的专辑(候选封面兜底要核专辑对不对得上本地这张)。
type lyricsAggCover struct {
	Source string `json:"source"`
	URL    string `json:"url"`
	Album  string `json:"album,omitempty"`
}

// lyricsAggCoversMax:covers 最多记几张。
const lyricsAggCoversMax = 5

// dependsOn:这份聚合结果用到了哪些来源的东西(正文、逐句、逐字、逐音节、译文、读音)。升级重试、重评判这一轮能不能推翻它时,
// 这些来源这一轮都得回了话(autoLyricsDecidable)。
func (a *lyricsAggregation) dependsOn() []string {
	if a == nil {
		return nil
	}
	var out []string
	add := func(s string) {
		if s != "" && s != "audio" && !slices.Contains(out, s) {
			out = append(out, s)
		}
	}
	add(a.TextSource)
	add(a.TimeBase)
	for _, f := range a.Features {
		switch f.Name {
		case "text", "line_timing", "syllables", "subword_timing", "translation", "transliteration":
			add(f.Source)
			if rest, ok := strings.CutPrefix(f.Note, "mixed:"); ok {
				for _, s := range strings.Split(rest, ",") {
					add(strings.TrimSpace(s))
				}
			}
		}
	}
	return out
}

// lyricsAggregationNow:出处里的时刻(at),测试换成固定时间。
var lyricsAggregationNow = time.Now

// aggFeatureNames:lyricsagg 出处里的特性名 → lyrics_aggregation 里的写法(契约)。TTML 的 lm:provenance 照旧用 lyricsagg
// 自己的写法(02-implementation-plan.md §1.1),只有条目里这份换名。
var aggFeatureNames = map[string]string{
	"text":             "text",
	"lineTiming":       "line_timing",
	"syllableTiming":   "syllables",
	"subwordTiming":    "subword_timing", // 逐音节(21-syllable-layer.md);故意不叫 syllable…,App 把那几个名字都认成逐字层
	"translation":      "translation",
	"transliteration":  "transliteration",
	"agents":           "speakers",
	"backgroundVocals": "background",
}

func aggFeatureName(n string) string {
	if v, ok := aggFeatureNames[n]; ok {
		return v
	}
	return n
}

// needsLyricsReaggregate:这条的歌词是按旧的来源名次(lyrics_aggregation.priority 跟现在的 lyricsagg.PrioritySignature
// 对不上,老条目没有这个键也算)或者旧的合成规则(lyrics_aggregation.pipeline 小于现在的 lyricsagg.PipelineVersion,比如
// 加逐音节层之前合成的)聚合出来的,播到时按现在的名次和规则重新合成一次(调用方走 rescoreLyrics)。两样一次就都跟上了:
// 跟名次调整同一版发,每首只重搜一轮。
//
// 名次、规则改了**不动**打分版本号:版本号一落后,全量扫库(lyricsFullScanTier 第 2 层)和按组重搜(songShareState.due)会把整个库
// 重新过一遍,对歌词源不温和。这里只在这首被播到时做,一首一首来。闸跟 needsLyricsRescore 一样:手改、纯音乐、钉过时间轴、
// 关了「自动跟进算法升级」的都不动;节流跟它共用一套计数(这一版打分规则下试满次数不再试,两次之间至少隔
// lyricsRescoreDeferInterval),来源没回话、没能重新合成的那几首不会每次播放都重搜一轮。纯函数,时间由调用方给。
func needsLyricsReaggregate(e enrichEntry, pinned, autoUpgrade bool, now time.Time) bool {
	if a := e.LyricsAggregation; a == nil || (a.Priority == lyricsagg.PrioritySignature() && a.Pipeline >= lyricsagg.PipelineVersion) {
		return false
	}
	return lyricsReaggregateAllowed(e, pinned, autoUpgrade, now)
}

// recordingOffSecs:时间基准那一家自报的曲长跟正在放的差出这么多,就不是同一份录音(同 lyricsagg 的 recordingOtherMs)。
const recordingOffSecs = 2.5

// needsRecordingRecheck:这份是不知道曲长时合成的(ResolvedDurationSecs 为 0:电台开播那一拍、播放器没报),现在知道曲长了,时间基准
// 那一家自报的曲长却对不上 —— 整首的时间轴可能是另一个版本的,按曲长重新合成一次(25-recording-and-roles.md §3)。合成过之后
// ResolvedDurationSecs 就有了,不会再来。闸和节流同 needsLyricsReaggregate。纯函数。
func needsRecordingRecheck(e enrichEntry, durationSecs float64, pinned, autoUpgrade bool, now time.Time) bool {
	a := e.LyricsAggregation
	if a == nil || a.Matched == nil || a.TimeBase != a.TextSource || e.ResolvedDurationSecs > 0 || durationSecs <= 0 ||
		a.Matched.DurationSecs <= 0 || math.Abs(a.Matched.DurationSecs-durationSecs) <= recordingOffSecs {
		return false
	}
	return lyricsReaggregateAllowed(e, pinned, autoUpgrade, now)
}

// aggBackgroundSourcesAnswered:条目现在这份背景人声取自的那几家,这一轮都回了话。没回话的那家的背景人声这一轮拿不到,不能当它没有。
func aggBackgroundSourcesAnswered(e enrichEntry, scored []scoredLyricCandidateResult) bool {
	if e.LyricsAggregation == nil {
		return false
	}
	responded := lyricSourcesResponded(scored)
	for _, f := range e.LyricsAggregation.Features {
		if f.Name != "background" {
			continue
		}
		if !containsString(responded, f.Source) {
			return false
		}
		for _, o := range f.Others {
			if !containsString(responded, o.Source) {
				return false
			}
		}
	}
	return true
}

// lyricsReaggregateAllowed:播到时重新合成的闸和节流。
func lyricsReaggregateAllowed(e enrichEntry, pinned, autoUpgrade bool, now time.Time) bool {
	if e.Lyrics.IsZero() || e.ManualLyrics || e.Instrumental || pinned || !autoUpgrade {
		return false
	}
	if e.lyricsRescoreScoring() == currentLyricsScoring && e.LyricsRescoreCount >= lyricsRescoreMaxAttempts {
		return false
	}
	if e.LyricsRescoreTS > 0 && now.Unix()-e.LyricsRescoreTS < int64(lyricsRescoreDeferInterval/time.Second) {
		return false
	}
	return true
}

// lyricsAggPriority:聚合时的来源优先级。用户导入的歌词(importstore.go,「优先使用」那种)排第一 —— 那是用户这首要用它的
// 意思,跟旧管线「顺序优先」把它排在各源前面同一个口径;接着是 lyricsagg.DefaultPriority;再是播放器自己的本地歌词(只有
// 用那个播放器放时才有,主要当时间基准,见 aggPlayerSource);最后是转手的聚合接口 lrcmux。每个来源一个名次,不会有两个
// 来源同名次再按别的(分数)决先后。
func lyricsAggPriority() []string {
	out := make([]string, 0, len(lyricsagg.DefaultPriority)+8)
	out = append(out, importLyricsSource)
	out = append(out, lyricsagg.DefaultPriority...)
	for _, s := range []string{spotifyLocalLyricsSource, kkboxLocalLyricsSource, amazonLocalLyricsSource, lxMusicLocalLyricsSource,
		localFileLyricsSource, lyricSourceLRCMux} {
		if !slices.Contains(out, s) {
			out = append(out, s)
		}
	}
	// 名单里没有的联网源(以后新接的)按 lyricSourceNames 的固定顺序垫在最后,不按到达或分数。
	for _, s := range lyricSourceNames {
		if !slices.Contains(out, s) {
			out = append(out, s)
		}
	}
	return out
}

func aggPriorityRank(prio []string, src string) int {
	if i := slices.Index(prio, src); i >= 0 {
		return i
	}
	return len(prio) + slices.Index(lyricCandidateTieOrder, src) + 1
}

// aggGateReason:身份 / 版本闸。空串 = 这一份可以交给聚合;否则是剔除它的简短机读原因(进 lyrics_aggregation.candidates,
// status rejected)。这些都是「这一份是不是这首歌、这一版」的校验,出自打分那一步的判废与重扣项,不是排名:
//   - 判废(负分):没有时间戳的(untimed,纯文本另走兜底)、语言对不上的(identity-mismatch,歌手 / 歌名配不上这份正文)、
//     只有署名的、本地是伴奏版的(instrumental-version)、连续混音配不上的(version-mismatch);
//   - 版本限定词对不上(live / remix / 另一种语言版……)、两场不同的现场(version-mismatch;只有这一条时交给聚合再核对一次时间轴,
//     见 aggVersionTagsOnly);
//   - 末句比曲长晚 5 秒以上(duration-overshoot,旧管线的时长物理矛盾,聚合自己也会判一次);
//   - 还原不了的乱码、别家有干净的(garbled);间奏里插进来一段别处的词(timeline-intrusion,聚合认不出来)。
//
// 时长差一点、末句早于曲长(长尾奏)、自报曲长对不上(另一次录音)、整体平移这些不在这里挡:聚合按时长、时间映射、斜率自己判
// (lyricsagg.durationVerdict / EstimateTimeMap),正文照用、时间轴不用。
func aggGateReason(c scoredLyricCandidateResult) string {
	if c.PlainTextOnly {
		return "untimed"
	}
	if c.Score < 0 {
		kind := ""
		if len(c.ScoreTerms) > 0 {
			kind = c.ScoreTerms[0].Kind
		}
		switch kind {
		case scoreRejectNotTimed, scoreRejectNoLastTimestamp, scoreRejectPlainTextOnly:
			return "untimed"
		case scoreRejectWrongLanguage:
			return "identity-mismatch"
		case scoreRejectCreditOnly:
			return "credits-only"
		case scoreRejectInstrumentalTrack:
			return "instrumental-version"
		case scoreRejectContinuousMix:
			return "version-mismatch"
		case scoreRejectSourceDurationOff, scoreRejectDurationMismatch:
			return "duration-mismatch"
		}
		return "invalid"
	}
	switch {
	case c.hasScoreTerm(scoreTermVersionTags), c.hasScoreTerm(scoreTermLiveAlbumConflict):
		return "version-mismatch"
	case c.hasScoreTerm(scoreTermDurationOvershoot):
		return "duration-overshoot"
	case c.hasScoreTerm(scoreTermGarbledText):
		return "garbled" // 别家有干净的(applyGarbledTextPenalty);只有它一家时交给聚合自己的乱码判据
	case c.hasScoreTerm(scoreTermTimelineIntrusion):
		return "timeline-intrusion"
	}
	return ""
}

// aggVersionTagsOnly:只因为版本限定词、现场专辑名对不上被挡的,没有别的硬伤。
func aggVersionTagsOnly(c scoredLyricCandidateResult) bool {
	return c.Score >= 0 && !c.PlainTextOnly && !c.hasScoreTerm(scoreTermDurationOvershoot) && !c.hasScoreTerm(scoreTermGarbledText) &&
		!c.hasScoreTerm(scoreTermTimelineIntrusion)
}

// aggPlayerSource:这一轮里正在放的播放器自己给的那一份的来源名 —— 它自家的歌词源、身份由播放器本地数据给定(同源加权的
// 那条准入,identityFromLocalClient),或者读它本机缓存来的那几家(isPlayerLocalLyricSource)。没有为空。聚合按
// TimeBasePlayerNative 在它对得上时拿它当时间基准:它跟耳朵里那个母版对得上。
func aggPlayerSource(cands []scoredLyricCandidateResult) string {
	for _, c := range cands {
		if c.questioned == "" && playerOwnsLyricSource(c.Source) && (c.IdentityFromLocalClient || isPlayerLocalLyricSource(c.Source)) {
			return c.Source
		}
	}
	return ""
}

// autoLyrics 是自动解析这一轮要显示的歌词。
type autoLyrics struct {
	// pick:原来的正文格式。聚合结果时 Source 是正文来源、正文几块是写回的那一份、Score 为 0;文件自带歌词优先时就是那一条候选
	// (分数同样记成 0:自动解析不留分数,跨专辑复用那条「分高的赢」对这些条目不起作用)。
	pick scoredLyricCandidateResult
	// lead:这一轮里正文来源那条真实候选(带打分的分项),给只看证据的判断用:首轮先上屏够不够格、现有歌词是不是另一首歌的词。
	lead *scoredLyricCandidateResult
	// agg / ttml:出处和 TTML;不是聚合结果(文件自带歌词优先)时都是空。
	agg  *lyricsAggregation
	ttml string
	// textDoc / timings:并音频之前的那份合成结果和各文本来源的逐字时间(lyricsagg.AggregateDetailed),写进 TTML 旁边的时间
	// 材料,App 交来音频对齐结果时不用再搜一轮就能仲裁(lyricsaudioalign.go)。
	textDoc lyricsagg.Doc
	timings lyricsagg.TextTimings
	// alignment / report:并进来的那份音频对齐结果和完整的逐行仲裁结论(withAudio);没并过时为 nil。
	alignment *lyricsagg.AudioAlignment
	report    *lyricsagg.AudioReport
}

// picked:给沿用 *scoredLyricCandidateResult 的那几处(写条目字段、比较上屏形态、先翻译)。nil 安全。
func (a *autoLyrics) picked() *scoredLyricCandidateResult {
	if a == nil {
		return nil
	}
	return &a.pick
}

func (a *autoLyrics) leadCandidate() *scoredLyricCandidateResult {
	if a == nil {
		return nil
	}
	return a.lead
}

// autoLyricsFor 按一轮候选给出自动解析要显示的那一份;一份能用的都没有(播放器说是纯音乐、全被身份闸挡下、没有带时间戳的)
// 时为 nil,纯音乐 / 纯文本兜底由调用方照旧处理。artist / title / album 是这一轮的检索名,durationSecs 是本地曲长(0 = 不知道)。
// sourceChoice 非空时只在那个源的候选里聚合(LyricsSourceChoice,眼下没有写入方)。
func autoLyricsFor(artist, title, album string, durationSecs float64, scored []scoredLyricCandidateResult, sourceChoice string) *autoLyrics {
	// 播放器自己说这一条是纯音乐:它说的就是这一条录音,别的源的词一条都不用(同 lyricCandidateUsable)。
	if playerSaysInstrumental(scored) {
		return nil
	}
	cands := scored
	if sourceChoice != "" {
		cands = make([]scoredLyricCandidateResult, 0, len(scored))
		for _, c := range scored {
			if c.Source == sourceChoice {
				cands = append(cands, c)
			}
		}
	}
	usable := lyricCandidateUsable(scored)
	// 「优先用歌曲文件自带的歌词」(用户的设置,保留):文件自带的那份干净、能用就原样用它,不聚合(lyrics_aggregation 不写)。
	if features().PreferLocalFileLyrics {
		if c := preferredLocalFileCandidate(cands, usable); c != nil {
			pick := *c
			pick.Score, pick.ScoreTerms = 0, nil
			lead := *c
			return &autoLyrics{pick: pick, lead: &lead}
		}
	}
	prio := lyricsAggPriority()
	var pass []scoredLyricCandidateResult
	var rejected []lyricsagg.CandidateProv
	sure := 0
	for _, c := range cands {
		if c.Instrumental || c.TrackFoundNoLyrics {
			continue // 搭车的标记,不是候选
		}
		reason := aggGateReason(c)
		if reason == "version-mismatch" && aggVersionTagsOnly(c) {
			c.questioned = reason // 只是限定词对不上:交给聚合核对时间轴(lyricsagg 的 Questioned)
			pass = append(pass, c)
			continue
		}
		if reason == "" && !usable(c) {
			reason = "version-mismatch" // 有纯音乐标记时,吃过版本 / 超长扣分的(上面已经挡了),兜底
		}
		if reason != "" {
			rejected = append(rejected, lyricsagg.CandidateProv{Source: c.Source, Status: "rejected", Reason: reason,
				Lines: timedNonEmptyLRCLines(c.Lyrics), Syllables: c.HasWordTiming})
			continue
		}
		pass = append(pass, c)
		sure++
	}
	if sure == 0 {
		return nil
	}
	// 交给聚合的顺序按优先级(同名次时 lyricsagg 保持输入顺序):scored 是按分数排的,别让分数从这里漏进去。
	sort.SliceStable(pass, func(i, j int) bool {
		return aggPriorityRank(prio, pass[i].Source) < aggPriorityRank(prio, pass[j].Source)
	})
	track := lyricsagg.Track{Title: title, Artist: artist, Album: album, DurationMs: int(math.Round(durationSecs * 1000)),
		PlayerSource: aggPlayerSource(pass), Duet: aggDuetCredited(artist, title, pass)}
	opt := aggOptionsFor(lyricsagg.TimeBasePlayerNative, pass)
	opt.Priority = prio
	opt.TranslationLang = features().LyricsTranslationLanguage
	opt.Now = lyricsAggregationNow
	doc, timings, err := lyricsagg.AggregateDetailed(track, aggCandidatesFromScored(pass), opt)
	if err != nil || len(doc.Lines) == 0 {
		return nil
	}
	lead := aggTextBaseCandidate(pass, doc)
	if lead == nil {
		return nil
	}
	b := aggBodiesFromDoc(doc)
	// 末尾换行跟着给出那一块的来源走:只有一个来源、什么都没改时,写回的就是它那份原文。
	b.lrc = aggTrailingNewline(lead.Lyrics, b.lrc)
	b.yrc = aggTrailingNewline(lead.LyricsYRC, b.yrc)
	b.bg = aggTrailingNewline(lead.LyricsBG, b.bg)
	if c := scoredCandidateFor(pass, doc.TranslationSource); c != nil {
		b.tr = aggTrailingNewline(c.LyricsTr, b.tr)
	}
	if c := scoredCandidateFor(pass, doc.TranslitSource); c != nil {
		b.roma = aggTrailingNewline(c.LyricsRoma, b.roma)
	}
	// 元数据(匹配到的歌名 / 歌手 / 专辑 / 封面 / ISRC / 来源页 / 语种……)跟着正文来源那一条走;正文几块换成聚合写回的那一份。
	pick := *lead
	pick.Lyrics, pick.LyricsYRC, pick.HasWordTiming = b.lrc, b.yrc, b.yrc != ""
	pick.LyricsTr, pick.LyricsTrLang, pick.LyricsTrFrom = b.tr, b.trLang, ""
	if b.tr != "" && doc.TranslationSource != "" && doc.TranslationSource != lead.Source {
		pick.LyricsTrFrom = doc.TranslationSource // 写进条目是 borrowed:<源>(lyricsTrSourceFor),界面照实标
	}
	pick.LyricsRoma, pick.LyricsBG = b.roma, b.bg
	pick.Score, pick.ScoreTerms, pick.ConsensusPeers = 0, nil, nil
	pick.unmasked = nil
	if len(doc.Songwriters) > 0 {
		pick.Songwriters = doc.Songwriters
	}
	agg := &lyricsAggregation{
		Pipeline:   doc.Prov.Pipeline,
		At:         doc.Prov.Generated,
		TextSource: doc.Prov.TextSource,
		TimeBase:   doc.Prov.TimeBase,
		Features:   aggFeatures(doc.Prov.Features),
		Candidates: aggCandidateList(doc.Prov.Candidates, rejected, prio),
		Priority:   lyricsagg.PrioritySignature(),
	}
	agg.Matched, agg.Covers = aggMatchedIdentity(lead, agg.Candidates, pass)
	return &autoLyrics{pick: pick, lead: lead, agg: agg, ttml: lyricsagg.WriteTTML(doc), textDoc: doc, timings: timings}
}

// aggTextBaseCandidate:pass 里当了正文基准的那一条。出处只记源名,同一个源可能来了好几条(别名轮、换时长那一轮各带回一条):
// 只有一条时就是它;好几条时取正文跟聚合结果对上行数最多的那条(基准行的正文就是它的原文),一样多取排在前面的。
func aggTextBaseCandidate(pass []scoredLyricCandidateResult, doc lyricsagg.Doc) *scoredLyricCandidateResult {
	var same []int
	for i := range pass {
		if pass[i].Source == doc.Prov.TextSource {
			same = append(same, i)
		}
	}
	switch len(same) {
	case 0:
		return nil
	case 1:
		return &pass[same[0]]
	}
	want := map[string]int{}
	for _, l := range doc.Lines {
		want[aggLineKey(l.Text())]++
	}
	best, bestHits := same[0], -1
	for _, i := range same {
		hits, used := 0, map[string]int{}
		for _, c := range aggCandidatesFromScored(pass[i : i+1]) {
			for _, l := range c.Lines {
				if k := aggLineKey(l.Text); used[k] < want[k] {
					used[k]++
					hits++
				}
			}
		}
		if hits > bestHits {
			best, bestHits = i, hits
		}
	}
	return &pass[best]
}

// aggLineKey:比两行正文是不是同一句时用的写法(不分大小写、不看空白)。
func aggLineKey(s string) string {
	return strings.Join(strings.Fields(strings.ToLower(s)), "")
}

// aggMatchedIdentity:matched(正文基准那一条候选报的身份)和 covers(对上了的其余候选自带的封面)。prov 是排好序的出处候选,
// pass 是交给聚合的那几条(按源找回它们报的元数据)。同一个源来了好几条、又不是每条都对上了的,分不清哪条对上了,封面不取。
func aggMatchedIdentity(lead *scoredLyricCandidateResult, prov []lyricsagg.CandidateProv, pass []scoredLyricCandidateResult) (*lyricsAggMatch, []lyricsAggCover) {
	m := &lyricsAggMatch{Source: lead.Source, Artist: strings.TrimSpace(lead.Artist), Title: strings.TrimSpace(lead.Title),
		Album: strings.TrimSpace(lead.Album), DurationSecs: lead.SourceReportedDurationSecs, Cover: strings.TrimSpace(lead.CoverURL)}
	if m.DurationSecs <= 0 {
		m.DurationSecs = lead.BorrowedDurationSecs
	}
	count := map[string]int{}
	for _, c := range pass {
		count[c.Source]++
	}
	unsure := map[string]bool{}
	for _, p := range prov {
		if p.Status == "rejected" && count[p.Source] > 1 {
			unsure[p.Source] = true
		}
	}
	var aligned []float64
	var covers []lyricsAggCover
	seen := map[string]bool{m.Cover: m.Cover != ""}
	for _, p := range prov {
		if p.Status != "aligned" || unsure[p.Source] {
			continue
		}
		c := scoredCandidateFor(pass, p.Source)
		if c == nil {
			continue
		}
		if c.SourceReportedDurationSecs > 0 {
			aligned = append(aligned, c.SourceReportedDurationSecs)
		}
		url := strings.TrimSpace(c.CoverURL)
		if url == "" || seen[url] || len(covers) == lyricsAggCoversMax {
			continue
		}
		seen[url] = true
		covers = append(covers, lyricsAggCover{Source: c.Source, URL: url, Album: strings.TrimSpace(c.Album)})
	}
	if m.DurationSecs <= 0 && len(aligned) > 0 {
		sort.Float64s(aligned)
		m.DurationSecs = aligned[len(aligned)/2]
	}
	return m, covers
}

// aggregationMatchDecision:lyrics_aggregation 里 matched / covers 拼成判决的形状(胜出的是正文来源,每一条都算能用,没有分数),
// 给原来读存档判决的那几处用:decisionWinnerArtist(学歌手别名、专辑回填的旁证)、decisionSongDurationSecs(MV 的歌曲版时长)、
// winnerCandidateCover / decisionCandidateCovers / coverRetryArtistNames(候选封面兜底、补封面换歌手写法)。不是聚合结果
// (老条目、文件自带歌词优先、手改)时为 nil,调用方照旧读存着的那一槽判决。
func (e enrichEntry) aggregationMatchDecision() *lyricsDecision {
	a := e.LyricsAggregation
	if a == nil || a.Matched == nil || a.Matched.Source == "" {
		return nil
	}
	m := a.Matched
	d := &lyricsDecision{Path: "aggregation", Winner: m.Source, Applied: true, WinnerArtist: m.Artist, SongDurationSecs: m.DurationSecs,
		Candidates: []lyricsDecisionCandidate{{Source: m.Source, Score: 1, Title: m.Title, Artist: m.Artist, Album: m.Album,
			CoverURL: m.Cover, SourceReportedDurationSecs: m.DurationSecs}}}
	for _, c := range a.Covers {
		d.Candidates = append(d.Candidates, lyricsDecisionCandidate{Source: c.Source, Score: 1, Album: c.Album, CoverURL: c.URL})
	}
	return d
}

// matchedOrAppliedDecision:「当前这份歌词配上的是哪一条」—— 聚合结果读 lyrics_aggregation(aggregationMatchDecision),老条目
// 读 LyricsDecisionApplied。
func (e enrichEntry) matchedOrAppliedDecision() *lyricsDecision {
	if d := e.aggregationMatchDecision(); d != nil {
		return d
	}
	return e.LyricsDecisionApplied
}

// matchedOrLatestDecision:同上,老条目读最近一次评估那一槽(LyricsDecision),给候选封面兜底那几处。
func (e enrichEntry) matchedOrLatestDecision() *lyricsDecision {
	if d := e.aggregationMatchDecision(); d != nil {
		return d
	}
	return e.LyricsDecision
}

func aggFeatures(in []lyricsagg.FeatureProv) []lyricsagg.FeatureProv {
	out := make([]lyricsagg.FeatureProv, 0, len(in))
	for _, f := range in {
		f.Name = aggFeatureName(f.Name)
		out = append(out, f)
	}
	return out
}

// aggCandidateList:聚合的出处候选 + 身份闸挡下的那些,按优先级排(同名次保持原顺序)。
func aggCandidateList(prov, rejected []lyricsagg.CandidateProv, prio []string) []lyricsagg.CandidateProv {
	out := make([]lyricsagg.CandidateProv, 0, len(prov)+len(rejected))
	out = append(out, prov...)
	out = append(out, rejected...)
	sort.SliceStable(out, func(i, j int) bool {
		return aggPriorityRank(prio, out[i].Source) < aggPriorityRank(prio, out[j].Source)
	})
	return out
}

// aggBodies:聚合结果写回原来的正文格式。
type aggBodies struct {
	lrc, yrc, tr, trLang, roma, bg string
}

// aggYRCMinCoverage:有逐字时间的行占全部行的这个比例以上才写 YRC(同 wordTimingCoverageFloor 的 0.5)。写了 YRC 时每一行
// 都写进去,只有逐行时间的那几行整句写成一个词(同 TTML 的 lm:sync="line"):App 的 LyricsSyncEngine 逐字行数够了正文一半就
// 只用逐字那一份(usingWords),YRC 里缺的行会整句不显示。
const aggYRCMinCoverage = 0.5

// aggEndMarkGapMs:一句唱完(聚合给的行尾)到下一句开始隔这么久以上,在唱完那一刻补一行只有时间戳的 LRC。打轴的人就是这么标
// 「这句到这儿唱完」的,App 的行级歌词靠它知道一句唱到几点(LRCParser.parseEndMarks)。末句也补。
const aggEndMarkGapMs = 1000

// aggBodiesFromDoc 把聚合结果写成 LRC(行)、YRC(逐字)、译文 LRC + 语言、罗马音 LRC、背景人声轨(YRC 语法,行头是所属
// 主句的起止)。演唱者照 TTML 来源的老写法编进行首前缀(amllSpeakerPrefixes:合唱「合：」,两位以上独唱 v1：v2：……,只有一位
// 不写),App 的 LyricDuet 认这一套。时间戳写法跟仓库既有导出一致:LRC [mm:ss.xx],YRC 毫秒。
func aggBodiesFromDoc(d lyricsagg.Doc) aggBodies {
	prefixes := aggSpeakerPrefixes(d.Agents)
	timed := 0
	for _, l := range d.Lines {
		if l.Timed() {
			timed++
		}
	}
	writeYRC := timed > 0 && float64(timed) >= aggYRCMinCoverage*float64(len(d.Lines))
	var lrc, yrc, tr, roma, bg strings.Builder
	for j, l := range d.Lines {
		prefix := ""
		if p := prefixes[l.Agent]; p != "" {
			prefix = p + "："
		}
		text := strings.TrimSpace(l.Text())
		stamp := formatLRCStamp(l.Start)
		lrc.WriteString(stamp + prefix + text + "\n")
		next := -1
		if j+1 < len(d.Lines) {
			next = d.Lines[j+1].Start
		}
		if l.End > l.Start && (next >= 0 && next-l.End >= aggEndMarkGapMs || next < 0 && !aggSyntheticLastEnd(d, l)) {
			lrc.WriteString(formatLRCStamp(l.End) + "\n")
		}
		if writeYRC {
			yrc.WriteString(aggYRCLine(l, prefix, text) + "\n")
		}
		if t := strings.TrimSpace(l.Translation); t != "" {
			tr.WriteString(stamp + t + "\n")
		}
		if t := strings.TrimSpace(l.Translit); t != "" {
			roma.WriteString(stamp + t + "\n")
		}
		if s := aggBGLine(l); s != "" {
			bg.WriteString(s + "\n")
		}
	}
	// 行与行之间换行、末尾不留空行(跟各源原样给的写法一样;只有一个来源、什么都没改时写回的就是它那份)。
	trim := func(b *strings.Builder) string { return strings.TrimSuffix(b.String(), "\n") }
	b := aggBodies{lrc: trim(&lrc), yrc: trim(&yrc), tr: trim(&tr), roma: trim(&roma), bg: trim(&bg)}
	if b.tr != "" {
		b.trLang = amllTrLangTag(d.TranslationLang)
	}
	return b
}

// aggTrailingNewline:out 非空、来源那一块 src 以换行结尾时,out 也补一个。
func aggTrailingNewline(src, out string) string {
	if out != "" && strings.HasSuffix(src, "\n") {
		return out + "\n"
	}
	return out
}

// aggSyntheticLastEnd:末句的行尾是不是聚合自己补的(来源没给:min(曲长, 行首 + 8 秒),曲长未知时行首 + 5 秒,见
// lyricsagg.Aggregate 第 9 步)。补的那个不写成行尾标记:来源没标「到这儿唱完」,旧的展示面照旧让末句亮到曲终。
func aggSyntheticLastEnd(d lyricsagg.Doc, l lyricsagg.OutLine) bool {
	if l.Timed() || l.BG != nil {
		return false
	}
	if d.DurationMs > l.Start && l.End == min(d.DurationMs, l.Start+8000) {
		return true
	}
	return l.End == l.Start+5000
}

// aggSpeakerPrefixes:演唱者 → 行首前缀,规则同 amllSpeakerPrefixes(head 里 group 类型的写「合」,独唱两位以上按 v1、v2……
// 编号、最多到 v8,只有一位独唱不写)。d.Agents 已经按编号排好。
func aggSpeakerPrefixes(agents []lyricsagg.Agent) map[string]string {
	out := map[string]string{}
	var persons []string
	for _, a := range agents {
		if a.Type == "group" {
			out[a.ID] = "合"
			continue
		}
		persons = append(persons, a.ID)
	}
	if len(persons) < 2 {
		return out
	}
	for i, id := range persons {
		if i >= 8 {
			break
		}
		out[id] = "v" + strconv.Itoa(i+1)
	}
	return out
}

// aggYRCLine:一行 YRC。行头 [行始,行长];有演唱者前缀时照 buildYRCLine 写一个零时长的前缀词;只有逐行时间的一句整句一个词。
func aggYRCLine(l lyricsagg.OutLine, prefix, text string) string {
	var b strings.Builder
	fmt.Fprintf(&b, "[%d,%d]", l.Start, max(0, l.End-l.Start))
	if prefix != "" {
		fmt.Fprintf(&b, "(%d,0,0)%s", l.Start, prefix)
	}
	if !l.Timed() {
		fmt.Fprintf(&b, "(%d,%d,0)%s", l.Start, max(0, l.End-l.Start), text)
		return b.String()
	}
	writeYRCWords(&b, l.Pieces)
	return b.String()
}

// writeYRCWords:计时段一段一个词;不计时的文本(词间空格)接在前一个词后面,行首的接到后一个词前面 —— YRC 的词自带空白,
// 词拼起来就是整行正文。
func writeYRCWords(b *strings.Builder, ps []lyricsagg.Piece) {
	type word struct {
		start, end int
		text       string
	}
	var ws []word
	pending := ""
	for _, p := range ps {
		if !p.Timed {
			if len(ws) == 0 {
				pending += p.Text
			} else {
				ws[len(ws)-1].text += p.Text
			}
			continue
		}
		ws = append(ws, word{p.Start, p.End, pending + p.Text})
		pending = ""
	}
	for _, w := range ws {
		fmt.Fprintf(b, "(%d,%d,0)%s", w.start, max(0, w.end-w.start), w.text)
	}
}

// aggBGLine:这一句的背景人声写成一行背景人声轨(行头是主句的起止,跟 YRC 那一行的行头一样,App 靠它挂到主句下面)。没有为空。
func aggBGLine(l lyricsagg.OutLine) string {
	if l.BG == nil || len(l.BG.Pieces) == 0 {
		return ""
	}
	timed := false
	for _, p := range l.BG.Pieces {
		if p.Timed {
			timed = true
			break
		}
	}
	var b strings.Builder
	fmt.Fprintf(&b, "[%d,%d]", l.Start, max(0, l.End-l.Start))
	if !timed {
		var t strings.Builder
		for _, p := range l.BG.Pieces {
			t.WriteString(p.Text)
		}
		text := strings.TrimSpace(t.String())
		if text == "" {
			return ""
		}
		fmt.Fprintf(&b, "(%d,%d,0)%s", l.BG.Start, max(0, l.BG.End-l.BG.Start), text)
		return b.String()
	}
	writeYRCWords(&b, l.BG.Pieces)
	return b.String()
}

// ---- 写进条目 ----

// setLyricsAggregation:歌词刚按 al 写进条目,出处和待写的 TTML 跟着记上;al 不是聚合结果(文件自带歌词优先)时清掉。
func (e *enrichEntry) setLyricsAggregation(al *autoLyrics) {
	if al == nil || al.agg == nil {
		e.clearLyricsAggregation()
		return
	}
	cp := *al.agg
	e.LyricsAggregation = &cp
	t := al.ttml
	e.lyricsTTMLPending = &t
	e.lyricsTimingPending = al.timingSidecar()
}

// dropLyricsReuseMarker:自动解析按这一轮聚合重写了这条的歌词之后,LyricsDecisionApplied 里「这份是从别的写法同步 / 复用来的」
// 那条出处标记(按组重搜、跟着同组、跨专辑复用、KKBOX 别名复用)不再成立,去掉。原来换词时整槽改写成这一轮的判决,标记跟着
// 就没了;自动解析不再写判决,得单独去,不然 songShareFollower / songShareAutoCopyOf 还当它是别人的副本。别的旧判决原样留着。
func (e *enrichEntry) dropLyricsReuseMarker() {
	if d := e.LyricsDecisionApplied; d != nil && (d.Path == lyricsDecisionPathSongEntityShare ||
		d.Path == lyricsDecisionPathCrossAlbumReuse || d.Path == lyricsDecisionPathArtistAliasReuse) {
		e.LyricsDecisionApplied = nil
	}
}

// clearLyricsAggregation:歌词不再是自动聚合的那一份(手改、采纳候选、文件里改过、清空、文件自带歌词优先……)。盘上的 TTML 在下一次
// 保存时删掉(lyricsttmlstore.go)。
func (e *enrichEntry) clearLyricsAggregation() {
	e.LyricsAggregation = nil
	e.lyricsTTMLPending = nil
	e.lyricsTimingPending = nil
}

// copyLyricsAggregationFrom:歌词族字段从 src 整套搬过来(跨专辑复用、同曲共享、补外围收下的词)时出处一起搬。TTML 文件(连同
// 旁边的时间材料)按 key 命名,搬过来的路径对不上这条的 key,保存时复制一份过来(lyricsttmlstore.go)。
func (e *enrichEntry) copyLyricsAggregationFrom(src enrichEntry) {
	e.LyricsAggregation = src.LyricsAggregation
	e.lyricsTTMLPending = src.lyricsTTMLPending
	e.lyricsTimingPending = src.lyricsTimingPending
}

// ---- 能不能换 ----

// autoLyricsDecidable:这一轮能不能推翻条目现在这份歌词(升级重试、重评、按组重搜共用)。不比分数,只看这一轮的信息够不够:
// 现在这份依赖的来源这一轮都回了话 —— 是聚合结果时是它出处里正文、逐句、逐字、译文、读音的来源(dependsOn),不是聚合结果
// (旧打分管线选的、文件自带的)时是它的来源,口径同 rescoreDecidable。依赖的是播放器本地歌词、而这首此刻正用别的播放器放的,
// 不等它(rescorePlayerLocalUnreachable)。没有歌词时恒为真。
func autoLyricsDecidable(e enrichEntry, key string, scored []scoredLyricCandidateResult) bool {
	if e.Lyrics.IsZero() {
		return true
	}
	if e.LyricsAggregation == nil {
		return rescoreDecidable(scored, e.LyricsSource, false) || rescorePlayerLocalUnreachable(e.LyricsSource, key)
	}
	responded := lyricSourcesResponded(scored)
	for _, src := range e.LyricsAggregation.dependsOn() {
		if !containsString(responded, src) && !rescorePlayerLocalUnreachable(src, key) {
			return false
		}
	}
	return true
}

// autoLyricsUpgradeApplies:升级重试 / 补空这一轮换不换(不比分数)。没有歌词时有结果就填;有歌词时这一轮要能判
// (autoLyricsDecidable),换上去屏上看得出差别(lyricsCandidateAddsNothingShown 的反面)。「优先用歌曲文件自带的歌词」照旧先判
// (preferLocalFileUpgradeVerdict)。锁内正式判一次、锁外按快照预判一次(prepareSwapTranslation),两处调这一个函数。
func autoLyricsUpgradeApplies(e enrichEntry, key string, scored []scoredLyricCandidateResult, al *autoLyrics, durationSecs float64) bool {
	if al == nil {
		return false
	}
	if e.Lyrics.IsZero() {
		return true
	}
	if applies, decided := preferLocalFileUpgradeVerdict(e, &al.pick, durationSecs, false); decided {
		return applies
	}
	return autoLyricsDecidable(e, key, scored) && !lyricsCandidateAddsNothingShown(e, al.pick)
}

// autoLyricsUpgradeAppliesFor:同 autoLyricsUpgradeApplies,另外护住用户自己给的那份(手改、或者采纳的候选还原样在,
// lyricsFromUser):自动路径不拿聚合结果顶掉它,手动重新匹配(manual)照换。旧管线靠「分数高出一截才换」护着采纳的那份,
// 聚合结果几乎总跟单个来源的候选不一样,不挡的话下一轮升级重试就把用户的选择换掉了。
func autoLyricsUpgradeAppliesFor(e enrichEntry, key string, scored []scoredLyricCandidateResult, al *autoLyrics, durationSecs float64, manual bool) bool {
	if !manual && !e.Lyrics.IsZero() && e.lyricsFromUser() {
		return false
	}
	return autoLyricsUpgradeApplies(e, key, scored, al, durationSecs)
}

// autoLyricsKeeps:重评可判、有结果时现在这份留不留。只有署名的、跟这一轮哪份都对不上的(contradicted)不留;「优先用歌曲文件
// 自带的歌词」照旧;其余换上去屏上看不出差别才留(手动重新匹配不算,同旧口径)。不比分数。
func autoLyricsKeeps(e enrichEntry, al *autoLyrics, manual, contradicted bool) bool {
	if al == nil || contradicted || lyricsAreCreditsOnly(e.Lyrics.String()) {
		return false
	}
	// 用户采纳的那份还原样在(没锁定时 ManualLyrics 为假,重评照样会跑到这里):自动重评留着它,见 autoLyricsUpgradeAppliesFor。
	if !manual && e.lyricsFromUser() {
		return true
	}
	if applies, decided := preferLocalFileUpgradeVerdict(e, &al.pick, 0, manual); decided {
		return !applies
	}
	return !manual && lyricsCandidateAddsNothingShown(e, al.pick)
}

// ---- 留痕 ----

// autoLyricsRoundDecision:这一轮的判决(胜者是正文来源),只在内存里用:各源近况统计(noteLyricSourceDecision)、同一轮里挑
// 候选自带的封面(winnerCandidateCover)。自动解析不再把判决写进条目(lyrics_decision / lyrics_decision_applied 退役),也不写
// 判决流水(lyrics-decision-trace);老条目上已有的两槽原样留着。
func autoLyricsRoundDecision(path, artist, title, album string, durationSecs float64, scored []scoredLyricCandidateResult, al *autoLyrics) *lyricsDecision {
	return newLyricsDecision(path, artist, title, album, durationSecs, scored, al.leadCandidate(), al != nil)
}

// scoredWinnerDecision:只用来挑封面的那份(胜者是 winner 那个源)。scored 为空时为 nil。
func scoredWinnerDecision(scored []scoredLyricCandidateResult, winner string) *lyricsDecision {
	if len(scored) == 0 {
		return nil
	}
	var lead *scoredLyricCandidateResult
	for i := range scored {
		if scored[i].Source == winner && !scored[i].Instrumental && !scored[i].TrackFoundNoLyrics {
			lead = &scored[i]
			break
		}
	}
	return newLyricsDecision("", "", "", "", 0, scored, lead, lead != nil)
}

// scoredCandidateFor:这一轮里 source 那条真实候选(标记不算);没有为 nil。
func scoredCandidateFor(scored []scoredLyricCandidateResult, source string) *scoredLyricCandidateResult {
	for i := range scored {
		if scored[i].Source == source && !scored[i].Instrumental && !scored[i].TrackFoundNoLyrics {
			return &scored[i]
		}
	}
	return nil
}

// logLyricsAggregation:一轮聚合压成一行日志(替代旧的 "lyrics decision" 那一行)。quiet 落 Debug;没在播的歌的重评也落 Debug
// (全量扫库一轮上千条)。
func logLyricsAggregation(path, artist, title, album string, scored []scoredLyricCandidateResult, al *autoLyrics, quiet bool, extra ...any) {
	cur := enrichPlayingKey.Load()
	playing := cur != nil && lyricsDecisionIsPlaying(&lyricsDecision{QueryArtist: artist, QueryTitle: title, QueryAlbum: album}, *cur)
	attrs := []any{"path", path, "playing", playing, "artist", artist, "title", title, "album", album}
	switch {
	case al == nil:
		attrs = append(attrs, "text_source", "(none)")
	case al.agg == nil:
		attrs = append(attrs, "text_source", al.pick.Source, "aggregated", false)
	default:
		var fs, cs []string
		for _, f := range al.agg.Features {
			s := f.Name + "=" + f.Source
			if f.Coverage > 0 && f.Coverage < 1 {
				s += fmt.Sprintf("(%.2f)", f.Coverage)
			}
			fs = append(fs, s)
		}
		for i, c := range al.agg.Candidates {
			if i == lyricsDecisionLogMaxCandidates {
				cs = append(cs, fmt.Sprintf("+%d", len(al.agg.Candidates)-i))
				break
			}
			s := c.Source + ":" + c.Status
			switch {
			case c.Reason != "":
				s += "(" + c.Reason + ")"
			case c.Status == "aligned":
				s += fmt.Sprintf("(%+dms)", c.OffsetMs)
			}
			cs = append(cs, s)
		}
		attrs = append(attrs, "text_source", al.agg.TextSource, "time_base", al.agg.TimeBase,
			"features", strings.Join(fs, " "), "candidates", strings.Join(cs, " "))
	}
	attrs = append(attrs, "responded", strings.Join(lyricSourcesResponded(scored), ","))
	attrs = append(attrs, extra...)
	level := slog.LevelInfo
	if quiet || path == lyricsDecisionPathRescore && !playing {
		level = slog.LevelDebug
	}
	slog.Log(context.Background(), level, "lyrics aggregation", attrs...)
}
