package main

import (
	"bytes"
	"context"
	"log"
	"os"
	"strings"
	"testing"
)

func TestNotifyProvisionalLyrics(t *testing.T) {
	usable := []scoredLyricCandidateResult{{Source: "kugou", Score: 900, Lyrics: "[00:01.00]hi"}}
	unusable := []scoredLyricCandidateResult{{Source: "qq", Score: -1}}

	notifyProvisionalLyrics(context.Background(), neteaseInfo{}, usable) // 没挂回调:什么都不做

	var calls []int
	ctx := withProvisionalLyrics(context.Background(), func(_ neteaseInfo, r []scoredLyricCandidateResult) {
		calls = append(calls, r[0].Score)
	})
	notifyProvisionalLyrics(ctx, neteaseInfo{}, unusable)
	notifyProvisionalLyrics(ctx, neteaseInfo{}, nil)
	if len(calls) != 0 {
		t.Fatalf("没有可用候选不该回调: %v", calls)
	}
	notifyProvisionalLyrics(ctx, neteaseInfo{}, usable)
	notifyProvisionalLyrics(ctx, neteaseInfo{}, usable)
	if len(calls) != 1 || calls[0] != 900 {
		t.Fatalf("同一批候选只交一次: %v", calls)
	}
	// 换了个源、上屏一样(只差元信息标签):不再交。
	sameShown := []scoredLyricCandidateResult{{Source: "qq", Score: 950, Lyrics: "[ti:x]\n[00:01.000]hi"}}
	notifyProvisionalLyrics(ctx, neteaseInfo{}, sameShown)
	if len(calls) != 1 {
		t.Fatalf("屏上看不出差别不该再交: %v", calls)
	}
	// 补查轮补到一份屏上看得出差别的:一路更新,再交一次(22-exhaustive-search.md §5)。
	better := []scoredLyricCandidateResult{{Source: "qq", Score: 950, Lyrics: "[00:01.00]hi\n[00:03.00]there"}}
	notifyProvisionalLyrics(ctx, neteaseInfo{}, better)
	if len(calls) != 2 || calls[1] != 950 {
		t.Fatalf("看得出差别的该一路更新: %v", calls)
	}
	// 只在还什么都没交出去时才交的那种(救急并发支线):交过了就不再交。
	notifyProvisionalLyricsFirst(ctx, neteaseInfo{}, []scoredLyricCandidateResult{{Source: "kugou", Score: 800, Lyrics: "[00:02.00]other"}})
	if len(calls) != 2 {
		t.Fatalf("交过之后支线不该再交: %v", calls)
	}
	// 交出去过之后不接着更新(预取的歌):recommit 为假时停在第一份。
	var first []int
	ctx2 := withProvisionalLyrics(context.Background(), func(_ neteaseInfo, r []scoredLyricCandidateResult) { first = append(first, r[0].Score) })
	setProvisionalRecommit(ctx2, func() bool { return false })
	notifyProvisionalLyricsFirst(ctx2, neteaseInfo{}, usable)
	notifyProvisionalLyrics(ctx2, neteaseInfo{}, better)
	if len(first) != 1 || first[0] != 900 {
		t.Fatalf("不接着更新时只交第一份: %v", first)
	}

	cancelled, cancel := context.WithCancel(withProvisionalLyrics(context.Background(), func(neteaseInfo, []scoredLyricCandidateResult) {
		t.Fatal("已取消不该回调")
	}))
	cancel()
	notifyProvisionalLyrics(cancelled, neteaseInfo{}, usable)
}

// commit 那种回调(升级重试、重评的一路更新)没收的那一份不算交出去:之后同一份再来照样问它(那时可能就换得上了);收了之后
// 同一份不再问。交不出去(这首没在放)的发布点不聚合、不记指纹。provisionalShows 认的是最后交出去的那一份。
func TestLiveLyricsCommitHookRetriesDeclined(t *testing.T) {
	accept := false
	var asked []string
	ready := false
	ctx := withLiveLyricsCommit(context.Background(), func() bool { return ready }, func(r []scoredLyricCandidateResult) *autoLyrics {
		if p := pickLyricCandidate(r); p != nil {
			return &autoLyrics{pick: *p, ttml: "<tt>" + p.Lyrics + "</tt>"}
		}
		return nil
	}, func(_ neteaseInfo, r []scoredLyricCandidateResult, al *autoLyrics) bool {
		asked = append(asked, al.pick.Source)
		return accept
	})
	a := []scoredLyricCandidateResult{{Source: "kugou", Score: 900, Lyrics: "[00:01.00]hi"}}
	notifyProvisionalLyrics(ctx, neteaseInfo{}, a)
	if len(asked) != 0 {
		t.Fatalf("交不出去(没在放)时连聚合都不做: %v", asked)
	}
	ready = true
	notifyProvisionalLyrics(ctx, neteaseInfo{}, a)
	// 多了一条判废的候选:聚合出来还是同一份,这时换得上了。
	b := append([]scoredLyricCandidateResult{{Source: "qq", Score: -1}}, a...)
	accept = true
	notifyProvisionalLyrics(ctx, neteaseInfo{}, b)
	if len(asked) != 2 {
		t.Fatalf("没收的那一份之后照样再问: %v", asked)
	}
	if !provisionalShows(ctx, &a[0], "<tt>"+a[0].Lyrics+"</tt>") || provisionalShows(ctx, &a[0], "<tt>other</tt>") {
		t.Fatal("provisionalShows 认最后交出去的那一份(连同 TTML)")
	}
	c := append([]scoredLyricCandidateResult{{Source: "lrclib", Score: -1}}, b...)
	notifyProvisionalLyrics(ctx, neteaseInfo{}, c)
	if len(asked) != 2 {
		t.Fatalf("收了之后同一份不再问: %v", asked)
	}
}

// 上屏形态的比较:TTML 去掉出处那一段再比(生成时刻、各候选结局屏上看不到);两边有一边不知道 TTML 时不比它。
func TestShownAggregateComparesTTMLWithoutProvenance(t *testing.T) {
	ttml := func(gen, body string) string {
		return `<tt><head><lm:provenance pipeline="6" generated="` + gen + `"><lm:candidate source="x"/></lm:provenance></head><body>` + body + `</body></tt>`
	}
	pick := scoredLyricCandidateResult{Lyrics: "[00:01.00]hi"}
	a := shownAggregateOf(&autoLyrics{pick: pick, ttml: ttml("2026-11-30T10:00:00Z", "<p>hi</p>")})
	if !a.equal(shownAggregateOf(&autoLyrics{pick: pick, ttml: ttml("2026-11-30T10:00:09Z", "<p>hi</p>")})) {
		t.Error("只差生成时刻不算差别")
	}
	if a.equal(shownAggregateOf(&autoLyrics{pick: pick, ttml: ttml("2026-11-30T10:00:00Z", `<p><span>h</span><span>i</span></p>`)})) {
		t.Error("TTML 正文(逐音节)不同算差别")
	}
	if !a.equal(shownAggregateOf(&autoLyrics{pick: pick})) {
		t.Error("一边不知道 TTML 时不比它")
	}
	if got := ttmlWithoutProvenance("<a><lm:provenance x=\"1\">y</lm:provenance><b/></a>"); got != "<a><b/></a>" {
		t.Errorf("got %q", got)
	}
}

// 首次解析的歌词部分按聚合合成(06-engine-integration.md):正文、逐字取自聚合,分数记 0、打分版本推到当前,出处记进
// lyrics_aggregation、TTML 待写;判决不再写进条目(两槽都是空的),只在内存里给各源近况统计用(第三个返回值)。
func TestLyricsEntryFromScored(t *testing.T) {
	lrc := aggTestLRC(1000, "amber birch", "cedar dune", "elm fern", "grove heath")
	scored := []scoredLyricCandidateResult{
		{Source: "kugou", Score: 900, Lyrics: lrc, LyricsYRC: aggTestYRC(1000, "amber birch", "cedar dune", "elm fern", "grove heath"),
			HasWordTiming: true},
		{Source: "qq", Score: -1},
	}
	ne := neteaseInfo{Cover: "https://example.invalid/c.jpg", Album: "A", SongURL: "https://example.invalid/s"}
	q := []lyricQueryRecord{{Artist: "x", Title: "y"}}
	e, picked, d := lyricsEntryFromScored(lyricsDecisionPathFirstResolve, "x", "y", "A", 200, ne, scored, []string{"lrclib"}, q, false, "")
	if picked == nil || picked.Source != "kugou" {
		t.Fatalf("picked=%+v", picked)
	}
	if e.Lyrics.IsZero() || e.LyricsSource != "kugou" || e.LyricsScore != 0 || e.LyricsYRC.IsZero() ||
		e.lyricsScoring() != currentLyricsScoring || e.ResolvedDurationSecs != 200 || e.DurationSecs != 200 {
		t.Fatalf("歌词字段: %+v", e)
	}
	if e.CoverURL != ne.Cover || e.CoverSource != "netease" || e.CoverAlbum != "A" || e.NeteaseURL != ne.SongURL {
		t.Fatalf("网易云封面与链接: %+v", e)
	}
	if e.LyricsDecision != nil || e.LyricsDecisionApplied != nil {
		t.Fatalf("自动解析不再写判决: %+v / %+v", e.LyricsDecision, e.LyricsDecisionApplied)
	}
	if e.LyricsAggregation == nil || e.LyricsAggregation.TextSource != "kugou" || e.lyricsTTMLPending == nil || len(e.LyricsSourcesSkipped) != 1 {
		t.Fatalf("聚合出处: %+v", e.LyricsAggregation)
	}
	if d == nil || d.Winner != "kugou" || len(d.QueriesTried) != 1 || len(d.SourcesSkipped) != 1 {
		t.Fatalf("内存里那份判决(各源近况统计用): %+v", d)
	}

	e, picked, d = lyricsEntryFromScored(lyricsDecisionPathFirstResolve, "x", "y", "A", 200, ne, scored[1:], nil, nil, false, "")
	if picked != nil || !e.Lyrics.IsZero() || e.LyricsDecisionApplied != nil || e.LyricsDecision != nil || e.LyricsAggregation != nil || d == nil {
		t.Fatalf("选不出歌词:条目里什么出处都不写 %+v", e)
	}
}

// 接线守卫:首次解析挂上首轮先上屏、一路更新的回调;补查轮入口、每一轮并进候选之后各通知一次。
// 整条检索要联网,单测跑不了,只能钉源码。
func TestProvisionalLyricsIsWired(t *testing.T) {
	data, err := os.ReadFile("enrich.go")
	if err != nil {
		t.Fatal(err)
	}
	src := string(data)
	for _, needle := range []string{
		"roundCtx = withProvisionalLyricsPicking(roundCtx, pick, func(ne neteaseInfo, scored []scoredLyricCandidateResult) {",
		"return autoLyricsFor(artist, title, searchAlbum, durationSecs, scored, \"\")",
		"e, picked, decision := lyricsEntryFromScored(decisionPath, artist, title, searchAlbum, durationSecs, ne, scored,",
		"round.skippedSources(), queries.queries(), false, provisionalSource)",
		"\tif rescue || romaRetry || len(missing) > 0 {\n\t\tnotifyProvisionalLyrics(ctx, ne, results)\n",
		"primary != \"\" && variantNeeded() {\n\t\tnotifyProvisionalLyrics(ctx, ne, results)\n",
		"\tif usableLyricSourceCount(results) < targetSources || lyricSourcesStillMissing(ctx, results) {\n\t\tnotifyProvisionalLyrics(ctx, ne, results)\n",
		// 一路更新:每一轮补查并进候选之后都是一个发布点(别名轮、首歌手变体、标题反查;原产地曲名、曲名变体、按 ISRC 的署名在各自的文件里)。
		"\t\t\tresults = merged\n\t\t\t// 补到了新候选:按到这一刻为止的全部候选重新聚合,屏上看得出差别就当场更新(provisionallyrics.go)。\n\t\t\tnotifyProvisionalLyrics(ctx, ne, results)\n",
		"ne.SongURL = altNe.SongURL\n\t\t\t}\n\t\t\tnotifyProvisionalLyrics(ctx, ne, results)\n\t\t}\n\t\ttryVariant(artistIdentity{name: primary})",
		"ne.SongURL = altNe.SongURL\n\t\t\t}\n\t\t\tnotifyProvisionalLyrics(ctx, ne, results)\n\t\t\tif retryMethod == lyricQueryReasonTitleStorefront {",
		// 预取的歌只交第一份;收尾那次提交已经一路更新到的那一份不再重复交。
		"setProvisionalRecommit(roundCtx, func() bool { return earlyLyricsTargetPlaying(ctx) })",
		"if onLyrics != nil && !e.Lyrics.IsZero() && !provisionalShows(roundCtx, picked, finalTTML) {",
	} {
		if !containsCode(src, needle) {
			t.Errorf("enrich.go 缺 %q", needle)
		}
	}
}

// 「歌词先上屏」那个回调每次都是屏上看得出差别的一次更新:第一次记「先上屏」,之后每次记一行「更新」,带上这一份和上一份的来源。
func TestEarlyCommitLogOneLinePerUpdate(t *testing.T) {
	var buf bytes.Buffer
	prev := log.Writer()
	log.SetOutput(&buf)
	defer log.SetOutput(prev)

	var l earlyCommitLog
	l.note("A|T|Al", "qq")
	if n := strings.Count(buf.String(), "committed early"); n != 1 {
		t.Fatalf("第一次记先上屏,got %d: %q", n, buf.String())
	}
	l.note("A|T|Al", "qq")
	l.note("A|T|Al", "kugou")
	if strings.Count(buf.String(), "committed early") != 1 || !strings.Contains(buf.String(), "(source=qq, was qq, update 1)") ||
		!strings.Contains(buf.String(), "(source=kugou, was qq, update 2)") {
		t.Fatalf("之后每次更新记一行、带上上一份的来源: %q", buf.String())
	}
}

// 上屏后看不看得出差别:元信息标签、时间写法、[offset:0] 不算;正文、时间、译文任何一处不同都算。
func TestSameShownLyrics(t *testing.T) {
	kugou := scoredLyricCandidateResult{Source: "kugou",
		Lyrics:    "[ti:自由的你]\n[ar:G.E.M.]\n[00:12.5]当眼泪模糊了生活\n[00:16.30]当自我磨平了轮廓\n",
		LyricsYRC: "[id:$00000000]\n[12500,3000](12500,400,0)当(12900,400,0)眼"}
	qq := scoredLyricCandidateResult{Source: "qq",
		Lyrics:    "[ti:自由的你]\n[offset:0]\n[00:12.500] 当眼泪模糊了生活 \n\n[00:16.300]当自我磨平了轮廓",
		LyricsYRC: "[offset:0]\n[12500,3000](12500,400,0)当(12900,400,0)眼\n"}
	if !sameShownLyrics(kugou, qq) {
		t.Fatalf("只差元信息标签、时间写法和空白,该算一样: %q vs %q", shownLyricsForm(kugou.Lyrics), shownLyricsForm(qq.Lyrics))
	}
	for name, mutate := range map[string]func(*scoredLyricCandidateResult){
		"时间差 1 毫秒": func(c *scoredLyricCandidateResult) {
			c.Lyrics = strings.Replace(c.Lyrics, "[00:16.300]", "[00:16.301]", 1)
		},
		"正文一个字": func(c *scoredLyricCandidateResult) { c.Lyrics = strings.Replace(c.Lyrics, "轮廓", "轮阔", 1) },
		"逐字时间": func(c *scoredLyricCandidateResult) {
			c.LyricsYRC = strings.Replace(c.LyricsYRC, "(12900,400,0)", "(12950,350,0)", 1)
		},
		"多一份译文": func(c *scoredLyricCandidateResult) { c.LyricsTr = "[00:12.50]When tears blur life" },
		"整体偏移": func(c *scoredLyricCandidateResult) {
			c.Lyrics = strings.Replace(c.Lyrics, "[offset:0]", "[offset:300]", 1)
		},
		"背景人声": func(c *scoredLyricCandidateResult) { c.LyricsBG = "[13000,500](13000,500,0)啊" },
	} {
		changed := qq
		mutate(&changed)
		if sameShownLyrics(kugou, changed) {
			t.Errorf("%s: 该算不同", name)
		}
	}
}

// 原来这里钉「最终定案挑出来的是别的源、跟屏上那份看不出差别时留在屏上那个源」(keepShownLyrics,日志带
// kept_on_screen_over)。自动解析改按聚合之后,每个发布点显示的都是那一刻全部候选聚合出来的那一份,没有「换了个源、内容一样」
// 要挑的事,这条规则和 keepShownLyrics 一起删了;发布点之间看不看得出差别照旧用 sameShownLyrics(上面那个用例)。
