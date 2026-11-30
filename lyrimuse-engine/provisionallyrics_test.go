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
	notifyProvisionalLyrics(ctx, neteaseInfo{}, []scoredLyricCandidateResult{{Source: "qq", Score: 950}})
	if len(calls) != 1 || calls[0] != 900 {
		t.Fatalf("同一个 ctx 至多回调一次、用第一次的结果: %v", calls)
	}

	cancelled, cancel := context.WithCancel(withProvisionalLyrics(context.Background(), func(neteaseInfo, []scoredLyricCandidateResult) {
		t.Fatal("已取消不该回调")
	}))
	cancel()
	notifyProvisionalLyrics(cancelled, neteaseInfo{}, usable)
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

// 接线守卫:首次解析挂上首轮先上屏的回调;三个补查轮(别名 / 主唱变体 / 标题反查)入口各通知一次。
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
		"primary != \"\" && usableLyricSourceCount(results) < targetSources {\n\t\tnotifyProvisionalLyrics(ctx, ne, results)\n",
		"\n\tif usableLyricSourceCount(results) < targetSources {\n\t\tnotifyProvisionalLyrics(ctx, ne, results)\n",
	} {
		if !containsCode(src, needle) {
			t.Errorf("enrich.go 缺 %q", needle)
		}
	}
}

// 「歌词先上屏」一首只记一行 Info:第一次记;同一来源的第二次落 Debug;来源换了照样记,带上首轮那份的来源。
func TestEarlyCommitLogOneInfoLinePerSource(t *testing.T) {
	var buf bytes.Buffer
	prev := log.Writer()
	log.SetOutput(&buf)
	defer log.SetOutput(prev)

	var l earlyCommitLog
	l.note("A|T|Al", "qq")
	l.note("A|T|Al", "qq")
	if n := strings.Count(buf.String(), "committed early"); n != 1 {
		t.Fatalf("同一来源两次只该落一行 Info,got %d: %q", n, buf.String())
	}
	l.note("A|T|Al", "kugou")
	if !strings.Contains(buf.String(), "(source=kugou, replacing the first-round qq)") {
		t.Fatalf("来源换了要记下来、带上首轮那份的来源: %q", buf.String())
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
