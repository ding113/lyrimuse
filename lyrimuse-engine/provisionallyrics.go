package main

import (
	"context"
	"hash/fnv"
	"log"
	"slices"
	"strconv"
	"strings"
	"sync"
)

// 首轮先上屏、补查轮一路更新:scoredLyricCandidatesStreaming 首轮检索完、接着跑补查轮(别名 / 首歌手变体 / 标题反查 / 原产地曲名 /
// 曲名变体……)的整个过程里,每到一个发布点(首轮收齐、每一轮补查并进新候选之后)就把到这一刻为止的全部候选交给 ctx 上挂的钩子:
// 按这批候选重新聚合一遍(pick,首次解析挂的是 autoLyricsFor),聚合出来的跟上一次交出去的那一份上屏后看得出差别(shownAggregate:
// 正文、逐行时间、逐字 / 逐音节时间、译文、读音、背景人声、TTML)才回调提交,看不出差别不提交。补查轮常常还要十几秒,首轮挑得出
// 歌词时先上屏,之后每补到一份能让屏上变样的候选就当场换上,不等整轮跑完(09 章决策 102、22-exhaustive-search.md §5)。
//
// 一个可用候选都没有时不回调:救急轮(标题拆分 / 翻唱者 / 别名救急)进到递归调用里拿到结果时,由递归那一层的发布点回调。
//
// 正在播的这首还可能在首轮中途就先上屏一次(showEarly,见 earlylyrics.go),只在还什么都没交出去时;之后照上面的规矩比着它来。
//
// 回调分两种:首次解析挂的 fn 只管提交(每次都算交出去了);升级重试、重评、手动重新匹配挂的 commit 自己按收尾那套规则判这一份
// 换不换(livelyrics.go),返回有没有写回 —— 没写回的不算交出去,屏上还是原来那份。交出去过一次之后还要不要接着更新由 recommit 定
// (首次解析:这首此刻还在播,预取的歌没人看,收尾那一次提交就够了)。
type provisionalLyricsKey struct{}

type provisionalLyricsHook struct {
	mu sync.Mutex
	// shown:上一次交出去的那一份的上屏形态;nil = 还没交出去过。commit 没收的那一份不记:它判的是这一刻能不能换
	// (比如现在这份歌词依赖的源还没回话),之后候选多了同一份可能就换得上了。
	shown *shownAggregate
	// sig / sigSet:上一次发布点这批候选的指纹(provisionalResultsSig);没变就不重新聚合。
	sig    uint64
	sigSet bool
	fn     func(neteaseInfo, []scoredLyricCandidateResult)
	// commit:非 nil 时代替 fn,自己判换不换,返回有没有写回(livelyrics.go)。
	commit func(neteaseInfo, []scoredLyricCandidateResult, *autoLyrics) bool
	// recommit:交出去过之后还接不接着更新;nil = 一直更新。
	recommit func() bool
	// ready:这一刻交不交得出去(一路更新只写正在放的那首);为假时这个发布点连聚合都不做。nil = 一直交得出去。
	ready func() bool
	// pick:这一刻到手的候选会上屏的那一份(首次解析挂的是聚合,autoLyricsFor);nil 时退回旧的 pickLyricCandidate(只剩单测)。
	pick func([]scoredLyricCandidateResult) *autoLyrics
}

// withProvisionalLyrics 挂回调。fn 在检索 goroutine 里同步执行,只该做提交这种快操作。
func withProvisionalLyrics(ctx context.Context, fn func(neteaseInfo, []scoredLyricCandidateResult)) context.Context {
	return context.WithValue(ctx, provisionalLyricsKey{}, &provisionalLyricsHook{fn: fn})
}

// withProvisionalLyricsPicking 同 withProvisionalLyrics,另外告诉钩子每个发布点上屏的是哪一份(pick):首轮中途先上屏、首轮
// 收齐、每一轮补查之后,都按这一刻到手的候选重新聚合一遍(见 earlylyrics.go)。
func withProvisionalLyricsPicking(ctx context.Context, pick func([]scoredLyricCandidateResult) *autoLyrics,
	fn func(neteaseInfo, []scoredLyricCandidateResult)) context.Context {
	return context.WithValue(ctx, provisionalLyricsKey{}, &provisionalLyricsHook{fn: fn, pick: pick})
}

// withLiveLyricsCommit 挂一路更新的钩子:每个发布点按 pick 聚合,看得出差别时交给 commit,commit 自己判换不换、返回有没有写回
// (升级重试、重评、手动重新匹配,见 livelyrics.go)。ready 为假的发布点(这首此刻没在放)不聚合,ready 为 nil 时一直聚合。
func withLiveLyricsCommit(ctx context.Context, ready func() bool, pick func([]scoredLyricCandidateResult) *autoLyrics,
	commit func(neteaseInfo, []scoredLyricCandidateResult, *autoLyrics) bool) context.Context {
	return context.WithValue(ctx, provisionalLyricsKey{}, &provisionalLyricsHook{commit: commit, pick: pick, ready: ready})
}

// setProvisionalRecommit:给 ctx 上已经挂着的钩子定「交出去过之后还接不接着更新」。没挂钩子时什么都不做。
func setProvisionalRecommit(ctx context.Context, recommit func() bool) {
	if h, _ := ctx.Value(provisionalLyricsKey{}).(*provisionalLyricsHook); h != nil {
		h.mu.Lock()
		h.recommit = recommit
		h.mu.Unlock()
	}
}

// provisionalShows:ctx 上的钩子最后交出去的那一份,上屏后跟 pick(连同它的 TTML)看不出差别。没挂钩子、还没交出去过时为假。
// 首次解析收尾时先提交一次歌词,已经一路更新到这一份的就不再重复提交。
func provisionalShows(ctx context.Context, pick *scoredLyricCandidateResult, ttml string) bool {
	h, _ := ctx.Value(provisionalLyricsKey{}).(*provisionalLyricsHook)
	if h == nil || pick == nil {
		return false
	}
	form := shownAggregateOf(&autoLyrics{pick: *pick, ttml: ttml})
	h.mu.Lock()
	defer h.mu.Unlock()
	return h.shown != nil && h.shown.equal(form)
}

// pickFor:这一刻到手的候选会上屏的那一份。
func (h *provisionalLyricsHook) pickFor(results []scoredLyricCandidateResult) *autoLyrics {
	if h.pick != nil {
		return h.pick(results)
	}
	if p := pickLyricCandidate(results); p != nil {
		return &autoLyrics{pick: *p, lead: p}
	}
	return nil
}

// deliverLocked:把这一份交给回调,返回交出去了没有。调用方持 h.mu(回调在锁里跑:几个发布点并发时一份一份来,后到的不会被
// 先到的旧结果盖回去)。
func (h *provisionalLyricsHook) deliverLocked(ne neteaseInfo, results []scoredLyricCandidateResult, al *autoLyrics) bool {
	if h.commit != nil {
		return h.commit(ne, results, al)
	}
	h.fn(ne, results)
	return true
}

// showEarly 由 earlyLyricsWatch 在首轮中途调用:同一个 ctx 上至多一次,而且只在还什么都没交出去时。picked 是 results 挑出来的那份。
func (h *provisionalLyricsHook) showEarly(ctx context.Context, ne neteaseInfo, results []scoredLyricCandidateResult,
	picked *scoredLyricCandidateResult) bool {
	if picked == nil {
		return false
	}
	return h.showEarlyAggregate(ctx, ne, results, &autoLyrics{pick: *picked})
}

// showEarlyAggregate 同 showEarly,带着整份聚合结果(连同 TTML,之后比差别时一起比)。
func (h *provisionalLyricsHook) showEarlyAggregate(ctx context.Context, ne neteaseInfo, results []scoredLyricCandidateResult, al *autoLyrics) bool {
	if ctx.Err() != nil || al == nil {
		return false
	}
	h.mu.Lock()
	defer h.mu.Unlock()
	if h.shown != nil {
		return false
	}
	form := shownAggregateOf(al)
	if !h.deliverLocked(ne, results, al) {
		return false
	}
	h.shown = &form
	return true
}

// notifyProvisionalLyrics 在每个发布点调用(首轮收齐、每一轮补查并进候选之后):这批候选重新聚合出来的那一份跟上一次交出去的
// 上屏后看得出差别(换了个源、内容一样不算)才回调,见文件头注。同一批候选(指纹没变)不重新聚合。
func notifyProvisionalLyrics(ctx context.Context, ne neteaseInfo, results []scoredLyricCandidateResult) {
	notifyProvisionalLyricsWhen(ctx, ne, results, false)
}

// notifyProvisionalLyricsFirst 同 notifyProvisionalLyrics,只在还什么都没交出去时回调。救急时并发跑的别名支线用它(rescuefanout.go):
// 哪一支先查到可用歌词就先上屏;之后按顺序取用的那几支由主循环的发布点接着更新,没被取用的支线不该把屏上换来换去。
func notifyProvisionalLyricsFirst(ctx context.Context, ne neteaseInfo, results []scoredLyricCandidateResult) {
	notifyProvisionalLyricsWhen(ctx, ne, results, true)
}

func notifyProvisionalLyricsWhen(ctx context.Context, ne neteaseInfo, results []scoredLyricCandidateResult, firstOnly bool) {
	h, _ := ctx.Value(provisionalLyricsKey{}).(*provisionalLyricsHook)
	if h == nil || ctx.Err() != nil || !hasUsableLyricCandidate(results) {
		return
	}
	h.mu.Lock()
	defer h.mu.Unlock()
	if h.shown != nil && (firstOnly || (h.recommit != nil && !h.recommit())) {
		return
	}
	if h.ready != nil && !h.ready() {
		return
	}
	sig := provisionalResultsSig(results)
	if h.sigSet && sig == h.sig {
		return
	}
	h.sig, h.sigSet = sig, true
	al := h.pickFor(results)
	if al == nil {
		return
	}
	form := shownAggregateOf(al)
	if h.shown != nil && h.shown.equal(form) {
		return
	}
	if h.deliverLocked(ne, results, al) {
		h.shown = &form
	}
}

// shownAggregate:一份歌词上屏后看得出来的样子 —— 正文(连同逐行时间)、逐字、译文、罗马音、背景人声各按 shownLyricsForm 规整,
// 加上 TTML 去掉出处那一段(lm:provenance 里是生成时刻和各候选的结局,屏上看不到)。ttml 为空 = 不知道(旧的 pickLyricCandidate
// 那条、首轮中途先上屏那一份),比较时两边都有才比。
type shownAggregate struct {
	lyrics, yrc, tr, roma, bg []string
	ttml                      string
}

func shownAggregateOf(al *autoLyrics) shownAggregate {
	p := al.pick
	return shownAggregate{
		lyrics: shownLyricsForm(p.Lyrics), yrc: shownLyricsForm(p.LyricsYRC), tr: shownLyricsForm(p.LyricsTr),
		roma: shownLyricsForm(p.LyricsRoma), bg: shownLyricsForm(p.LyricsBG), ttml: ttmlWithoutProvenance(al.ttml),
	}
}

func (a shownAggregate) equal(b shownAggregate) bool {
	return slices.Equal(a.lyrics, b.lyrics) && slices.Equal(a.yrc, b.yrc) && slices.Equal(a.tr, b.tr) &&
		slices.Equal(a.roma, b.roma) && slices.Equal(a.bg, b.bg) && (a.ttml == "" || b.ttml == "" || a.ttml == b.ttml)
}

// ttmlWithoutProvenance:TTML 去掉 <lm:provenance …>…</lm:provenance> 那一段(lyricsagg.WriteTTML 写的出处)。没有那一段时原样。
func ttmlWithoutProvenance(ttml string) string {
	i := strings.Index(ttml, "<lm:provenance")
	if i < 0 {
		return ttml
	}
	const end = "</lm:provenance>"
	j := strings.Index(ttml[i:], end)
	if j < 0 {
		return ttml[:i]
	}
	return ttml[:i] + ttml[i+j+len(end):]
}

// provisionalResultsSig:一批候选里会影响聚合的那几样的指纹(源、分数和扣分项、正文几块、标记),给发布点判「跟上一次一样,不用
// 重新聚合」。只用来省一次聚合,碰撞了顶多少一次更新(收尾那一次照常按全部候选聚合)。
func provisionalResultsSig(results []scoredLyricCandidateResult) uint64 {
	h := fnv.New64a()
	w := func(s string) {
		_, _ = h.Write([]byte(s))
		_, _ = h.Write([]byte{0})
	}
	for _, r := range results {
		w(r.Source)
		w(strconv.Itoa(r.Score))
		for _, t := range r.ScoreTerms {
			w(t.Kind)
		}
		w(r.Lyrics)
		w(r.LyricsYRC)
		w(r.LyricsTr)
		w(r.LyricsRoma)
		w(r.LyricsBG)
		w(strconv.FormatBool(r.Instrumental) + strconv.FormatBool(r.PlayerInstrumental) + strconv.FormatBool(r.TrackFoundNoLyrics) +
			strconv.FormatBool(r.PlainTextOnly))
	}
	return h.Sum64()
}

// neteasePeripheralFields 网易云这一趟带回的外围字段(封面、单曲链接)和曲长。
func neteasePeripheralFields(ne neteaseInfo, durationSecs float64) enrichEntry {
	var e enrichEntry
	e.CoverURL = ne.Cover
	if e.CoverURL != "" {
		e.CoverSource = "netease"
		e.CoverAlbum = ne.Album
	}
	e.NeteaseURL = ne.SongURL
	e.DurationSecs = durationSecs
	return e
}

// lyricsEntryFromScored 按一轮检索结果拼出条目里歌词那部分:网易云封面与链接、各源到场情况、聚合出的歌词与它的出处。
// 首次解析的最终结果和首轮先上屏的那一份都走这里,两份字段口径一致:每个发布点都按这一刻到手的候选重新聚合一遍
// (autoLyricsFor)。选不出歌词时 picked 为 nil,纯音乐 / 纯文本兜底由调用方处理。
//
// 返回的判决只给调用方记各源近况统计用(noteLyricSourceDecision),不写进条目:自动解析不再产出 lyrics_decision /
// lyrics_decision_applied(06-engine-integration.md)。日志一首只记一行("lyrics aggregation"):provisional 落 Debug;最终定案时
// shownFirst 是最早上屏那一份的正文来源("" = 没有先上屏),跟最终的不同就带上 provisional_text_source。
func lyricsEntryFromScored(decisionPath, artist, title, album string, durationSecs float64, ne neteaseInfo,
	scored []scoredLyricCandidateResult, skipped []string, queries []lyricQueryRecord,
	provisional bool, shownFirst string) (enrichEntry, *scoredLyricCandidateResult, *lyricsDecision) {
	e := neteasePeripheralFields(ne, durationSecs)
	// 不管选没选中,都记下这一轮到底有哪些源真的给出了可用候选 —— needsLyricsRetry
	// 靠"有启用的源这轮没露面"来判断这次结果是不是在信息不全的情况下做的决定。
	e.LyricsSourcesSeen = lyricSourcesWithCandidates(scored)
	e.LyricsSourcesResponded = lyricSourcesResponded(scored)
	e.LyricsSourcesSkipped = lyricSourcesSkippedForRetry(skipped)
	e.LyricsSongwriters = songwritersFromScored(scored)
	al := autoLyricsFor(artist, title, album, durationSecs, scored, "")
	d := autoLyricsRoundDecision(decisionPath, artist, title, album, durationSecs, scored, al)
	d.SourcesSkipped = skipped
	d.QueriesTried = queries
	var extra []any
	if !provisional && shownFirst != "" && (al == nil || al.pick.Source != shownFirst) {
		extra = append(extra, "provisional_text_source", shownFirst)
	}
	logLyricsAggregation(decisionPath, artist, title, album, scored, al, provisional, extra...)
	if al == nil {
		return e, nil, d
	}
	picked := al.picked()
	e.Lyrics = bt(picked.Lyrics)
	e.LyricsSource, e.LyricsSourceURL = picked.Source, picked.SourceURL
	e.LyricsScore = 0
	e.stampLyricsScoring()
	e.ResolvedDurationSecs = durationSecs
	e.LyricsTr, e.LyricsRoma, e.LyricsYRC = bt(picked.LyricsTr), bt(picked.LyricsRoma), bt(picked.LyricsYRC)
	e.LyricsBG, e.LyricsBGChecked = bt(picked.LyricsBG), lyricsBGParserVersion
	if len(picked.Songwriters) > 0 && len(e.LyricsSongwriters) == 0 {
		e.LyricsSongwriters = picked.Songwriters
	}
	refreshKana(&e, scored)
	e.SongLanguage = entrySongLanguage(picked.Lyrics, picked.LyricsRoma, scored)
	e.dropHokkienRoma()
	e.dropUnusableCantoneseRoma()
	// 这里只做粤拼(纯查表)。helper 那一步要起子进程,排在出词之后由 resolveTrackEnrichment 补。
	e.maybeGenerateJyutpingRoma()
	// 译文换人了,描述译文的两个字段必须跟着换:语言(否则拿旧语言判新译文),
	// 来源(否则上一轮机翻留下的 "machine" 会让新来的社区译文被标成机翻)。
	e.LyricsTrLang, e.LyricsTrSource = picked.LyricsTrLang, lyricsTrSourceFor(picked)
	e.setLyricsAggregation(al)
	return e, picked, d
}

// earlyCommitLog 给「歌词先上屏」那个回调记日志。首轮先上屏(首轮中途或收齐时)、之后每一轮补查一路更新都走同一个回调,
// 每次回调都是屏上看得出差别的一次更新(provisionalLyricsHook 已经滤掉了看不出差别的):第一次记「先上屏」,之后每次记一行
// 「更新」,带上这一份和上一份的正文来源。回调可能来自检索的并发协程,加锁。
type earlyCommitLog struct {
	mu      sync.Mutex
	source  string
	updates int
}

func (l *earlyCommitLog) note(key, source string) {
	l.mu.Lock()
	prev := l.source
	l.source = source
	if prev != "" {
		l.updates++
	}
	n := l.updates
	l.mu.Unlock()
	if prev == "" {
		log.Printf("lyrics: committed early for %q (source=%s), peripheral fields still resolving", key, source)
		return
	}
	log.Printf("lyrics: updated %q as the alternate rounds found more (source=%s, was %s, update %d), peripheral fields still resolving",
		key, source, prev, n)
}

// sameShownLyrics:两份候选上屏后看不看得出差别。整行正文、逐字、译文、罗马音、背景人声逐一按 shownLyricsForm 比,
// 任何一处不同(时间差 1 毫秒也算)都是不同。
func sameShownLyrics(a, b scoredLyricCandidateResult) bool {
	return slices.Equal(shownLyricsForm(a.Lyrics), shownLyricsForm(b.Lyrics)) &&
		slices.Equal(shownLyricsForm(a.LyricsYRC), shownLyricsForm(b.LyricsYRC)) &&
		slices.Equal(shownLyricsForm(a.LyricsTr), shownLyricsForm(b.LyricsTr)) &&
		slices.Equal(shownLyricsForm(a.LyricsRoma), shownLyricsForm(b.LyricsRoma)) &&
		slices.Equal(shownLyricsForm(a.LyricsBG), shownLyricsForm(b.LyricsBG))
}

// lyricsCandidateAddsNothingShown:把条目现存这份换成候选 c,屏上看不出多了或改了什么 —— 整行正文与时间轴上屏后一样
// (shownLyricsForm 的口径);逐字、译文、罗马音、背景人声这几份,c 要么没给、要么跟现存那份一样。现存那份多出来的
// (机翻补的译文、引擎生成的罗马音、c 没给的逐字)不算差别:不换就不会丢。
func lyricsCandidateAddsNothingShown(e enrichEntry, c scoredLyricCandidateResult) bool {
	if e.Lyrics.IsZero() || !slices.Equal(shownLyricsForm(e.Lyrics.String()), shownLyricsForm(c.Lyrics)) {
		return false
	}
	covered := func(current, candidate string) bool {
		return candidate == "" || slices.Equal(shownLyricsForm(current), shownLyricsForm(candidate))
	}
	return covered(e.LyricsYRC.String(), c.LyricsYRC) && covered(e.LyricsTr.String(), c.LyricsTr) &&
		covered(e.LyricsRoma.String(), c.LyricsRoma) && covered(e.LyricsBG.String(), c.LyricsBG)
}

// keepsShownLyricsOver:重评、升级重试的冠军跟条目现存这份原文不同,换上去屏上却看不出差别(lyricsCandidateAddsNothingShown)
// 时留着现存这份。原文相同的不归这里管(补逐字、换源记账照旧)。见 09 章决策 203。
func keepsShownLyricsOver(e enrichEntry, picked *scoredLyricCandidateResult) bool {
	return picked != nil && !e.Lyrics.EqualString(picked.Lyrics) && lyricsCandidateAddsNothingShown(e, *picked)
}

// shownLyricsForm 把一份歌词换成只留上屏看得出的部分:LRC 行的时间标签换算成毫秒(`[00:01.5]` 与 `[00:01.500]` 相同),
// 逐字行(`[1000,500]…`)原样;[offset:] 不为 0 时单记一项;元信息行(`[ti:]`、`[id:]`)、不带时间的行、行首尾空白都不算。
func shownLyricsForm(s string) []string {
	var out []string
	if off := lrcOffsetTagMs(s); off != 0 {
		out = append(out, "offset:"+strconv.Itoa(off))
	}
	for _, raw := range strings.Split(s, "\n") {
		line := strings.TrimSpace(raw)
		if m := lrcLinePattern.FindStringSubmatch(line); m != nil {
			var b strings.Builder
			for _, tag := range lrcTimeTagPattern.FindAllString(m[1], -1) {
				if st := lrcTimestampCaptureRe.FindStringSubmatch(tag); st != nil {
					b.WriteString("[" + strconv.Itoa(lrcStampMs(st)) + "]")
				} else {
					b.WriteString(tag)
				}
			}
			out = append(out, b.String()+strings.TrimSpace(m[2]))
		} else if len(line) > 1 && line[0] == '[' && line[1] >= '0' && line[1] <= '9' {
			out = append(out, line)
		}
	}
	return out
}
