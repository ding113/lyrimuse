package main

import (
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"testing"
	"time"

	"github.com/Yudaotor/lyrimuse/lyrimuse-engine/lyricsagg"
)

// 自动解析改用聚合管线(lyricsaggresolve.go,06-engine-integration.md)的用例。正文一律是合成的词(树名、「山水木火」这类),
// 不放任何真实歌词。

// aggTestLRC:合成的逐行 LRC,从 startMs 起每 4 秒一行。
func aggTestLRC(startMs int, lines ...string) string {
	var b strings.Builder
	for i, l := range lines {
		b.WriteString(formatLRCStamp(startMs+i*4000) + l + "\n")
	}
	return b.String()
}

// aggTestYRC:跟 aggTestLRC 同一套行时间的逐字 YRC,每行 3 秒,按空格分词平分(词自带后面的空格)。
func aggTestYRC(startMs int, lines ...string) string {
	var b strings.Builder
	for i, l := range lines {
		st := startMs + i*4000
		words := strings.Fields(l)
		b.WriteString("[" + strconv.Itoa(st) + ",3000]")
		for j, w := range words {
			dur := 3000 / len(words)
			text := w
			if j < len(words)-1 {
				text += " "
			}
			b.WriteString("(" + strconv.Itoa(st+j*dur) + "," + strconv.Itoa(dur) + ",0)" + text)
		}
		b.WriteString("\n")
	}
	return b.String()
}

var aggTestLines = []string{"amber birch cedar", "dune elm fern", "grove heath iris", "juniper kelp larch", "maple nettle oak"}

func withAggTestFeatures(t *testing.T) {
	t.Helper()
	saved := features()
	t.Cleanup(func() { setFeatures(saved) })
	setFeatures(featureFlags{LyricsAutoUpgrade: true, LyricsTranslationLanguage: "zh"})
	savedNow := lyricsAggregationNow
	lyricsAggregationNow = func() time.Time { return time.Date(2026, 11, 29, 15, 4, 5, 0, time.UTC) }
	t.Cleanup(func() { lyricsAggregationNow = savedNow })
}

// 分数不再决定显示哪份:酷狗那份分高、带逐字,Apple 那份分低、只有逐行;聚合按固定优先级拿 Apple 的正文与逐句时间,
// 逐字从酷狗投过来。旧打分管线的冠军(pickLyricCandidate)是酷狗,自动解析写进条目的却是聚合结果。
func TestAutoLyricsAggregateBeatsHigherScore(t *testing.T) {
	withAggTestFeatures(t)
	lrc := aggTestLRC(1000, aggTestLines...)
	scored := []scoredLyricCandidateResult{
		{Source: "kugou", Score: 1500, Lyrics: lrc, LyricsYRC: aggTestYRC(1000, aggTestLines...), HasWordTiming: true},
		{Source: "applemusic", Score: 300, Lyrics: lrc},
	}
	if old := pickLyricCandidate(scored); old == nil || old.Source != "kugou" {
		t.Fatalf("测试前提:旧管线按分数选酷狗, got %+v", old)
	}
	e, picked, _ := lyricsEntryFromScored(lyricsDecisionPathFirstResolve, "Artist", "Song", "Album", 25, neteaseInfo{}, scored, nil, nil, false, "")
	if picked == nil || e.LyricsSource != "applemusic" || e.LyricsScore != 0 {
		t.Fatalf("正文来源该是优先级第一的 applemusic、不记分数: picked=%+v source=%q score=%d", picked, e.LyricsSource, e.LyricsScore)
	}
	agg := e.LyricsAggregation
	if agg == nil || agg.TextSource != "applemusic" || agg.TimeBase != "applemusic" {
		t.Fatalf("出处: %+v", agg)
	}
	var syl *lyricsagg.FeatureProv
	for i := range agg.Features {
		if agg.Features[i].Name == "syllables" {
			syl = &agg.Features[i]
		}
	}
	if syl == nil || syl.Source != "kugou" || e.LyricsYRC.IsZero() {
		t.Fatalf("逐字该从酷狗投到 Apple 的正文上: %+v yrc=%q", agg.Features, e.LyricsYRC)
	}
	var texts []string
	for _, l := range lyricsagg.ParseLRC(e.Lyrics.String()) {
		if l.Text != "" {
			texts = append(texts, l.Text) // 只有时间戳的是行尾标记
		}
	}
	if !slices.Equal(texts, aggTestLines) {
		t.Fatalf("写回的 LRC: %q", e.Lyrics)
	}
	if got := lyricsagg.ParseYRC(e.LyricsYRC.String()); len(got) != len(aggTestLines) || len(got[0].Syl) != 3 || got[0].Text != aggTestLines[0] {
		t.Fatalf("写回的 YRC: %q", e.LyricsYRC)
	}
}

// 写回原来的正文格式:译文取另一个来源时记成借来的;演唱者编成行首前缀;只有逐行时间的那几行在 YRC 里整句一个词;
// 背景人声轨的行头是主句的起止;唱完离下一句还远时补一行行尾标记。
func TestAutoLyricsWriteBackFormat(t *testing.T) {
	withAggTestFeatures(t)
	lines := []string{"男：amber birch", "女：cedar dune", "男：elm fern", "女：grove heath"}
	plain := []string{"amber birch", "cedar dune", "elm fern", "grove heath"}
	var lrc strings.Builder
	for i, l := range lines {
		lrc.WriteString(formatLRCStamp(1000+i*4000) + l + "\n")
	}
	lrc.WriteString(formatLRCStamp(30000) + "\n") // 最后一句唱完的标记,后面是长尾奏
	yrc := aggTestYRC(1000, plain[:3]...)         // 逐字只覆盖前三行
	tr := aggTestLRC(1000, "山水", "木火", "金土", "日月")
	bg := "[1000,3000](1500,800,0)(oh)\n"
	scored := []scoredLyricCandidateResult{
		{Source: "qq", Score: 900, Lyrics: lrc.String(), LyricsYRC: yrc, HasWordTiming: true, LyricsBG: bg},
		{Source: "netease", Score: 400, Lyrics: lrc.String(), LyricsTr: tr, LyricsTrLang: "zh"},
	}
	al := autoLyricsFor("Artist", "Song", "Album", 60, scored, "")
	if al == nil || al.agg == nil {
		t.Fatal("没有聚合结果")
	}
	p := al.pick
	if p.Source != "netease" {
		t.Fatalf("两份正文一样,正文来源取优先级更高的网易云, got %q", p.Source)
	}
	if !strings.Contains(p.Lyrics, "]v1：amber birch\n") || !strings.Contains(p.Lyrics, "]v2：cedar dune\n") {
		t.Errorf("对唱要编回行首前缀(v1/v2): %q", p.Lyrics)
	}
	if !strings.HasSuffix(p.Lyrics, "\n[00:30.00]\n") {
		t.Errorf("最后一句唱完要有行尾标记(末尾换行跟着来源): %q", p.Lyrics)
	}
	yl := lyricsagg.ParseYRC(p.LyricsYRC)
	if len(yl) != 4 {
		t.Fatalf("逐字覆盖过半时每一行都写进 YRC: %q", p.LyricsYRC)
	}
	if last := yl[3]; len(last.Syl) != 2 || !strings.HasSuffix(last.Text, "grove heath") || last.Syl[1].Text != "grove heath" {
		t.Errorf("只有逐行时间的一句整句一个词(前缀词之后): %+v", last)
	}
	if !strings.HasPrefix(p.LyricsYRC, "[1000,") || !strings.Contains(p.LyricsYRC, "(1000,0,0)v1：") {
		t.Errorf("YRC 的前缀词同 TTML 来源那套写法: %q", p.LyricsYRC)
	}
	if p.LyricsTrFrom != "" || p.LyricsTrLang != "zh" || len(lyricsagg.ParseLRC(p.LyricsTr)) != 4 {
		t.Errorf("译文: from=%q lang=%q tr=%q", p.LyricsTrFrom, p.LyricsTrLang, p.LyricsTr)
	}
	if !strings.HasPrefix(p.LyricsBG, "[1000,") || !strings.Contains(p.LyricsBG, "(1500,800,0)(oh)") {
		t.Errorf("背景人声轨的行头是主句的起止: %q", p.LyricsBG)
	}
	// 译文只有 QQ 那份带(正文来源换成网易云时):记成借来的。
	scored[0].LyricsTr, scored[0].LyricsTrLang = tr, "zh"
	scored[1].LyricsTr, scored[1].LyricsTrLang = "", ""
	al = autoLyricsFor("Artist", "Song", "Album", 60, scored, "")
	if al == nil || al.pick.LyricsTrFrom != "qq" || lyricsTrSourceFor(&al.pick) != lyricsTrSourceBorrowedPrefix+"qq" {
		t.Errorf("译文跟正文不是一个来源时记成借来的: %+v", al)
	}
}

// 逐字覆盖不到一半时不写 YRC(App 用逐字那份时缺的行会整句不显示),TTML 里照样有逐字。
func TestAutoLyricsSkipsSparseYRC(t *testing.T) {
	withAggTestFeatures(t)
	seven := append(slices.Clone(aggTestLines), "pine quince rowan", "sage thyme umber")
	scored := []scoredLyricCandidateResult{
		{Source: "applemusic", Score: 300, Lyrics: aggTestLRC(1000, seven...)},
		// QQ 只有前三行的逐字(逐字行数够它自己逐行的一半,转候选时用逐字那几行)。
		{Source: "qq", Score: 900, Lyrics: aggTestLRC(1000, seven[:6]...), LyricsYRC: aggTestYRC(1000, seven[:3]...), HasWordTiming: true},
	}
	al := autoLyricsFor("Artist", "Song", "Album", 60, scored, "")
	if al == nil || al.pick.Source != "applemusic" {
		t.Fatalf("测试前提: %+v", al)
	}
	if al.pick.LyricsYRC != "" || al.pick.HasWordTiming {
		t.Fatalf("七行里只有三行有逐字,不写 YRC: %q", al.pick.LyricsYRC)
	}
	if !strings.Contains(al.ttml, `itunes:timing="Word"`) {
		t.Errorf("TTML 里逐字照写")
	}
}

// 没有带时间戳的候选过关时退回纯文本:文件自带的排第一,其余按聚合的固定优先级(不看分数、不看到达顺序)。
func TestAutoLyricsUntimedFallback(t *testing.T) {
	withAggTestFeatures(t)
	text := "amber birch\ncedar dune\nelm fern"
	scored := []scoredLyricCandidateResult{
		{Source: "lrclib", Score: -1, PlainTextOnly: true, Lyrics: "lrclib " + text, ScoreTerms: []scoreTerm{{Kind: scoreRejectPlainTextOnly}}},
		{Source: "netease", Score: -1, PlainTextOnly: true, Lyrics: "netease " + text, ScoreTerms: []scoreTerm{{Kind: scoreRejectPlainTextOnly}}},
		// 带时间戳的那份是另一个版本(版本限定词对不上):身份闸挡下,不算「有带时间戳的候选」。
		{Source: "kugou", Score: 1, Lyrics: aggTestLRC(1000, aggTestLines...), ScoreTerms: []scoreTerm{{Kind: scoreTermVersionTags, Points: -600}}},
	}
	if al := autoLyricsFor("Artist", "Song", "Album", 60, scored, ""); al != nil {
		t.Fatalf("唯一一份带时间戳的被身份闸挡下了,不该有结果: %+v", al)
	}
	if lyrics, source := plainTextFallbackFromScored(scored); source != "netease" || !strings.HasPrefix(lyrics, "netease ") {
		t.Errorf("纯文本按优先级取网易云(高于 lrclib), got %q", source)
	}
	scored = append(scored, scoredLyricCandidateResult{Source: localFileLyricsSource, Score: -1, PlainTextOnly: true, Lyrics: "file " + text})
	if _, source := plainTextFallbackFromScored(scored); source != localFileLyricsSource {
		t.Errorf("文件自带的纯文本排第一, got %q", source)
	}
	e, picked, _ := lyricsEntryFromScored(lyricsDecisionPathFirstResolve, "Artist", "Song", "Album", 60, neteaseInfo{}, scored, nil, nil, false, "")
	if picked != nil || !e.Lyrics.IsZero() || e.LyricsAggregation != nil {
		t.Errorf("没有带时间戳的结果时条目里不写正文和出处: %+v", e)
	}
}

// lyrics_aggregation 的 JSON 形状就是跟 App 约定的那一份:八个键都在(audio 恒为 null),特性名用契约里的写法,
// 引擎身份闸挡下的候选也在 candidates 里(status rejected + 简短原因)。
func TestLyricsAggregationJSONShape(t *testing.T) {
	withAggTestFeatures(t)
	lrc := aggTestLRC(1000, aggTestLines...)
	shifted := aggTestLRC(1200, aggTestLines...)
	scored := []scoredLyricCandidateResult{
		{Source: "qq", Score: 900, Lyrics: shifted, LyricsYRC: aggTestYRC(1200, aggTestLines...), HasWordTiming: true,
			Album: "Album", CoverURL: "https://img.example/qq.jpg", SourceReportedDurationSecs: 61},
		{Source: "applemusic", Score: 500, Lyrics: lrc, Artist: " Gloam Pine ", Title: "Song", Album: "Album",
			SourceReportedDurationSecs: 61.5, CoverURL: "https://img.example/apple.jpg"},
		{Source: "kugou", Score: 1, Lyrics: lrc, ScoreTerms: []scoreTerm{{Kind: scoreTermVersionTags, Points: -600}},
			CoverURL: "https://img.example/kugou.jpg"},
		{Source: "migu", Score: -1, Lyrics: lrc, ScoreTerms: []scoreTerm{{Kind: scoreRejectWrongLanguage}}},
		{Source: "lrclib", Score: -1, PlainTextOnly: true, Lyrics: "amber birch", ScoreTerms: []scoreTerm{{Kind: scoreRejectPlainTextOnly}}},
		{Source: "netease", Score: -1, TrackFoundNoLyrics: true},
	}
	e, _, _ := lyricsEntryFromScored(lyricsDecisionPathFirstResolve, "Artist", "Song", "Album", 60, neteaseInfo{}, scored, nil, nil, false, "")
	b, err := json.Marshal(e)
	if err != nil {
		t.Fatal(err)
	}
	var top map[string]json.RawMessage
	if err := json.Unmarshal(b, &top); err != nil {
		t.Fatal(err)
	}
	var agg map[string]json.RawMessage
	if err := json.Unmarshal(top["lyrics_aggregation"], &agg); err != nil {
		t.Fatalf("lyrics_aggregation 不在条目里: %s", b)
	}
	want := []string{"pipeline", "at", "text_source", "time_base", "features", "candidates", "audio", "ttml"}
	for _, k := range want {
		if _, ok := agg[k]; !ok {
			t.Errorf("缺键 %q: %s", k, top["lyrics_aggregation"])
		}
	}
	// 契约的八个键之外只许有两个可选键:matched(正文基准那一条的身份)、covers(对上了的其余候选的封面)。
	for k := range agg {
		if !slices.Contains(want, k) && k != "matched" && k != "covers" {
			t.Errorf("多出了契约之外的键 %q: %s", k, top["lyrics_aggregation"])
		}
	}
	// matched 照正文基准(applemusic)那一条报的写;covers 只收对上了的(qq),被闸挡下的 kugou 那张不收。
	if got := string(agg["matched"]); got != `{"source":"applemusic","artist":"Gloam Pine","title":"Song","album":"Album","duration_secs":61.5,"cover":"https://img.example/apple.jpg"}` {
		t.Errorf("matched: %s", got)
	}
	if got := string(agg["covers"]); got != `[{"source":"qq","url":"https://img.example/qq.jpg","album":"Album"}]` {
		t.Errorf("covers: %s", got)
	}
	if string(agg["pipeline"]) != "1" || string(agg["at"]) != `"2026-11-29T15:04:05Z"` || string(agg["audio"]) != "null" ||
		string(agg["text_source"]) != `"applemusic"` || string(agg["time_base"]) != `"applemusic"` {
		t.Errorf("标量: %s", top["lyrics_aggregation"])
	}
	var features []map[string]any
	if err := json.Unmarshal(agg["features"], &features); err != nil || len(features) == 0 {
		t.Fatalf("features: %s", agg["features"])
	}
	allowed := map[string]bool{"text": true, "line_timing": true, "syllables": true, "translation": true, "transliteration": true,
		"speakers": true, "background": true}
	for _, f := range features {
		if !allowed[f["name"].(string)] {
			t.Errorf("特性名不在契约里: %v", f)
		}
	}
	var cands []lyricsagg.CandidateProv
	if err := json.Unmarshal(agg["candidates"], &cands); err != nil {
		t.Fatal(err)
	}
	byName := map[string]lyricsagg.CandidateProv{}
	for _, c := range cands {
		byName[c.Source] = c
	}
	if c := byName["applemusic"]; c.Status != "text-base" {
		t.Errorf("applemusic: %+v", c)
	}
	if c := byName["qq"]; c.Status != "aligned" || c.OffsetMs != -200 || c.LineMatch != 1 || !c.Syllables || c.Lines != len(aggTestLines) {
		t.Errorf("qq 对上了、整体晚 200ms: %+v", c)
	}
	for src, reason := range map[string]string{"kugou": "version-mismatch", "migu": "identity-mismatch", "lrclib": "untimed"} {
		if c := byName[src]; c.Status != "rejected" || c.Reason != reason {
			t.Errorf("%s 被身份闸挡下(%s): %+v", src, reason, c)
		}
	}
	if _, ok := byName["netease"]; ok {
		t.Errorf("「曲库里有、没有词」的标记不是候选,不进 candidates")
	}
	if cands[0].Source != "applemusic" {
		t.Errorf("候选按固定优先级排: %+v", cands)
	}
	if !strings.Contains(string(top["lyrics_aggregation"]), `"ttml":""`) {
		t.Errorf("TTML 还没写盘时路径为空: %s", top["lyrics_aggregation"])
	}
	if _, ok := top["lyrics_decision"]; ok {
		t.Errorf("自动解析不再写 lyrics_decision")
	}
}

// 身份 / 版本闸的原因。
func TestAggGateReason(t *testing.T) {
	cases := map[string]scoredLyricCandidateResult{
		"":                     {Score: 500},
		"untimed":              {Score: -1, ScoreTerms: []scoreTerm{{Kind: scoreRejectNotTimed}}},
		"identity-mismatch":    {Score: -1, ScoreTerms: []scoreTerm{{Kind: scoreRejectWrongLanguage}}},
		"credits-only":         {Score: -1, ScoreTerms: []scoreTerm{{Kind: scoreRejectCreditOnly}}},
		"instrumental-version": {Score: -1, ScoreTerms: []scoreTerm{{Kind: scoreRejectInstrumentalTrack}}},
		"version-mismatch":     {Score: 1, ScoreTerms: []scoreTerm{{Kind: scoreTermLiveAlbumConflict, Points: -500}}},
		"duration-overshoot":   {Score: 1, ScoreTerms: []scoreTerm{{Kind: scoreTermDurationOvershoot, Points: -700}}},
		"timeline-intrusion":   {Score: 1, ScoreTerms: []scoreTerm{{Kind: scoreTermTimelineIntrusion, Points: -500}}},
	}
	for want, c := range cases {
		if got := aggGateReason(c); got != want {
			t.Errorf("%+v: got %q, want %q", c, got, want)
		}
	}
	// 末句早于曲长、自报曲长对不上这些交给聚合自己判,不在身份闸里挡。
	for _, kind := range []string{scoreTermDurationOff, scoreTermSourceDurationOff, scoreTermTimelineOffset, scoreTermSourceDurationNearMiss} {
		if got := aggGateReason(scoredLyricCandidateResult{Score: 1, ScoreTerms: []scoreTerm{{Kind: kind, Points: -400}}}); got != "" {
			t.Errorf("%s 不该挡: %q", kind, got)
		}
	}
}

// 正在放的播放器自己给的那一份(身份由播放器本地数据给定)对得上时当时间基准,正文照旧按优先级取。
func TestAutoLyricsPlayerNativeTimeBase(t *testing.T) {
	withAggTestFeatures(t)
	isolateEarlyLyricsState(t)
	setNativeLyricSourcesForPlayer(qqMusicBundleID)
	scored := []scoredLyricCandidateResult{
		{Source: "applemusic", Score: 500, Lyrics: aggTestLRC(1000, aggTestLines...)},
		{Source: "qq", Score: 900, Lyrics: aggTestLRC(1300, aggTestLines...), IdentityFromLocalClient: true},
	}
	al := autoLyricsFor("Artist", "Song", "Album", 60, scored, "")
	if al == nil || al.agg.TextSource != "applemusic" || al.agg.TimeBase != "qq" {
		t.Fatalf("正文取 Apple、时间基准取在放的 QQ: %+v", al.agg)
	}
	if got := lyricsagg.ParseLRC(al.pick.Lyrics); len(got) == 0 || got[0].Start != 1300 {
		t.Errorf("逐句时间按 QQ 的时间轴: %+v", got)
	}
	// 搜出来的 QQ(不是播放器本地给的)不当时间基准。
	scored[1].IdentityFromLocalClient = false
	if al := autoLyricsFor("Artist", "Song", "Album", 60, scored, ""); al == nil || al.agg.TimeBase != "applemusic" {
		t.Errorf("搜出来的同源候选不当时间基准: %+v", al)
	}
}

// 升级重试、重评换不换都不比分数:现在这份依赖的来源这一轮回了话才判;换上去屏上看不出差别的不换;用户采纳的那份留着,
// 手动重新匹配照换。
func TestAutoLyricsReplaceRules(t *testing.T) {
	withAggTestFeatures(t)
	lrc := aggTestLRC(1000, aggTestLines...)
	round := []scoredLyricCandidateResult{
		{Source: "applemusic", Score: 100, Lyrics: lrc},
		{Source: "netease", Score: 2000, Lyrics: aggTestLRC(1000, "山水木火", "金土日月", "风云雷电", "春夏秋冬", "东南西北")},
	}
	al := autoLyricsFor("Artist", "Song", "Album", 60, round, "")
	if al == nil || al.pick.Source != "applemusic" {
		t.Fatalf("测试前提: %+v", al)
	}
	const key = "Artist|Song|Album"
	old := enrichEntry{Lyrics: bt("[00:01.00]old one\n[00:05.00]old two"), LyricsSource: "kugou", LyricsScore: 1800}
	if autoLyricsDecidable(old, key, round) || autoLyricsUpgradeApplies(old, key, round, al, 60) {
		t.Error("现存那份的来源(酷狗)这一轮没回话:不判,不换")
	}
	old.LyricsSource = "netease"
	if !autoLyricsDecidable(old, key, round) || !autoLyricsUpgradeApplies(old, key, round, al, 60) {
		t.Error("现存那份的来源回了话、聚合结果看得出差别:换(分数再高也换)")
	}
	if autoLyricsKeeps(old, al, false, false) {
		t.Error("重评同样换")
	}
	same := enrichEntry{Lyrics: bt(al.pick.Lyrics), LyricsSource: "applemusic"}
	if autoLyricsUpgradeApplies(same, key, round, al, 60) || !autoLyricsKeeps(same, al, false, false) {
		t.Error("屏上看不出差别:不换")
	}
	adopted := old
	adopted.ManualPickSHA = manualPickFingerprint(adopted.Lyrics.String())
	if autoLyricsUpgradeAppliesFor(adopted, key, round, al, 60, false) || !autoLyricsKeeps(adopted, al, false, false) {
		t.Error("用户采纳的那份还原样在:自动路径不换")
	}
	if !autoLyricsUpgradeAppliesFor(adopted, key, round, al, 60, true) || autoLyricsKeeps(adopted, al, true, false) {
		t.Error("手动重新匹配照换")
	}
	// 现在这份是聚合结果:它出处里的来源这一轮都得回话。
	agg := enrichEntry{Lyrics: bt(lrc), LyricsSource: "applemusic", LyricsAggregation: &lyricsAggregation{TextSource: "applemusic",
		TimeBase: "applemusic", Features: []lyricsagg.FeatureProv{{Name: "syllables", Source: "qq", Note: "mixed:qq,kugou"}}}}
	if autoLyricsDecidable(agg, key, round) {
		t.Error("逐字来源 qq / kugou 这一轮没回话:不判")
	}
	round = append(round, scoredLyricCandidateResult{Source: "qq", Score: -1}, scoredLyricCandidateResult{Source: "kugou", Score: 5})
	if !autoLyricsDecidable(agg, key, round) {
		t.Error("出处里的来源都回了话(哪怕给的不能用):可判")
	}
	if empty := (enrichEntry{}); !autoLyricsUpgradeApplies(empty, key, nil, al, 60) {
		t.Error("没歌词时有结果就填")
	}
}

// 首轮先上屏与收齐再比:每个发布点都按那一刻到手的候选重新聚合;收齐后聚合结果看得出差别就再提交一次。
func TestProvisionalLyricsReaggregate(t *testing.T) {
	withAggTestFeatures(t)
	pick := func(scored []scoredLyricCandidateResult) *autoLyrics {
		return autoLyricsFor("Artist", "Song", "Album", 60, scored, "")
	}
	var shown []string
	ctx := withProvisionalLyricsPicking(context.Background(), pick, func(_ neteaseInfo, r []scoredLyricCandidateResult) {
		if al := pick(r); al != nil {
			shown = append(shown, al.pick.Source)
		}
	})
	h := ctx.Value(provisionalLyricsKey{}).(*provisionalLyricsHook)
	first := []scoredLyricCandidateResult{{Source: "kugou", Score: 900, Lyrics: aggTestLRC(1000, aggTestLines...)}}
	al := h.pickFor(first)
	if al == nil || !h.showEarly(ctx, neteaseInfo{}, first, al.picked()) {
		t.Fatal("首轮中途先上屏")
	}
	// 收齐时多了 Apple 那份(同一段词):正文来源换成 Apple,但上屏看不出差别 —— 不再提交。
	same := append(slices.Clone(first), scoredLyricCandidateResult{Source: "applemusic", Score: 100, Lyrics: aggTestLRC(1000, aggTestLines...)})
	notifyProvisionalLyrics(ctx, neteaseInfo{}, same)
	if len(shown) != 1 {
		t.Fatalf("聚合结果看不出差别,不再提交: %v", shown)
	}
	// 另起一轮:收齐时多出的那份带着译文,聚合结果看得出差别 —— 再提交一次。
	shown = nil
	ctx = withProvisionalLyricsPicking(context.Background(), pick, func(_ neteaseInfo, r []scoredLyricCandidateResult) {
		if al := pick(r); al != nil {
			shown = append(shown, al.pick.Source)
		}
	})
	h = ctx.Value(provisionalLyricsKey{}).(*provisionalLyricsHook)
	al = h.pickFor(first)
	h.showEarly(ctx, neteaseInfo{}, first, al.picked())
	more := append(slices.Clone(first), scoredLyricCandidateResult{Source: "netease", Score: 100, Lyrics: aggTestLRC(1000, aggTestLines...),
		LyricsTr: aggTestLRC(1000, "山", "水", "木", "火", "金"), LyricsTrLang: "zh"})
	notifyProvisionalLyrics(ctx, neteaseInfo{}, more)
	if len(shown) != 2 || shown[1] != "netease" {
		t.Fatalf("聚合结果多了译文,再提交一次: %v", shown)
	}
}

// TTML 跟正文小文件同一套:保存那一步写(名字按 key、写进出处的路径),出处清掉或条目没了下一次保存删掉,搬过来的路径
// 复制成自己的,启动清理删孤儿、清空指着缺失文件的路径。
func TestLyricsTTMLWrittenAndCollected(t *testing.T) {
	withAggTestFeatures(t)
	dir := withTempDecisionCache(t)
	ttmlDir := filepath.Join(dir, clientName+"-lyrics-ttml")
	al := autoLyricsFor("Artist", "Song", "Album", 60,
		[]scoredLyricCandidateResult{{Source: "qq", Score: 900, Lyrics: aggTestLRC(1000, aggTestLines...)}}, "")
	if al == nil {
		t.Fatal("没有聚合结果")
	}
	const a, b = "Artist|Song|Album", "Artist|Song|Other Album"
	var e enrichEntry
	e.Lyrics, e.LyricsSource = bt(al.pick.Lyrics), al.pick.Source
	e.setLyricsAggregation(al)
	enrichMu.Lock()
	enrichCache[a] = e
	enrichDirty = true
	enrichMu.Unlock()
	saveEnrichCache()

	pathA := filepath.Join(ttmlDir, lyricsTTMLName(a))
	raw, err := os.ReadFile(pathA)
	if err != nil || !strings.Contains(string(raw), "<tt ") || !strings.Contains(string(raw), "amber birch cedar") {
		t.Fatalf("TTML 没写成: %v %q", err, raw)
	}
	enrichMu.Lock()
	got := enrichCache[a]
	enrichMu.Unlock()
	if got.lyricsTTMLPending != nil || got.LyricsAggregation == nil || got.LyricsAggregation.TTML != lyricsTTMLRelPath(a) ||
		!strings.HasPrefix(got.LyricsAggregation.TTML, "lyrimuse-lyrics-ttml/") || !strings.HasSuffix(got.LyricsAggregation.TTML, ".ttml") {
		t.Fatalf("出处里的路径: %+v", got.LyricsAggregation)
	}
	disk, _ := os.ReadFile(enrichPath)
	if !strings.Contains(string(disk), `"ttml":"`+lyricsTTMLRelPath(a)+`"`) {
		t.Errorf("主缓存里的出处带着路径: %s", disk)
	}

	// 同曲共享 / 跨专辑复用把出处整套搬到另一条:保存时复制一份成它自己的。
	var copyB enrichEntry
	copyB.Lyrics = got.Lyrics
	copyB.copyLyricsAggregationFrom(got)
	enrichMu.Lock()
	enrichCache[b] = copyB
	enrichDirty = true
	enrichMu.Unlock()
	saveEnrichCache()
	pathB := filepath.Join(ttmlDir, lyricsTTMLName(b))
	if rawB, err := os.ReadFile(pathB); err != nil || string(rawB) != string(raw) {
		t.Fatalf("搬过来的那条没复制成自己的: %v", err)
	}
	enrichMu.Lock()
	gotB := enrichCache[b]
	enrichMu.Unlock()
	if gotB.LyricsAggregation == nil || gotB.LyricsAggregation.TTML != lyricsTTMLRelPath(b) {
		t.Fatalf("复制之后路径改成自己的: %+v", gotB.LyricsAggregation)
	}

	// 歌词不再是聚合结果(出处清掉):下一次保存删掉它的 TTML;条目没了同样删。
	enrichMu.Lock()
	ea := enrichCache[a]
	ea.clearLyricsAggregation()
	enrichCache[a] = ea
	delete(enrichCache, b)
	enrichDirty = true
	enrichMu.Unlock()
	saveEnrichCache()
	if _, err := os.Stat(pathA); !os.IsNotExist(err) {
		t.Errorf("出处清掉之后 TTML 该删掉: %v", err)
	}
	if _, err := os.Stat(pathB); !os.IsNotExist(err) {
		t.Errorf("条目没了 TTML 该删掉: %v", err)
	}

	// 启动清理:孤儿文件、写到一半的临时文件删掉;出处指着、文件却不在的路径清空。
	orphan := filepath.Join(ttmlDir, "0123456789abcdef0123456789abcdef.ttml")
	tmp := filepath.Join(ttmlDir, lyricsTTMLName(a)+".tmp.123")
	for _, p := range []string{orphan, tmp} {
		if err := os.WriteFile(p, []byte("<tt/>"), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	missing := got
	// key 归一改了名的那一条:出处还指着旧 key 名下的文件,清理时留着它,下一次保存复制成自己的。
	const oldKey, newKey = "Old|Key|Name", "New|Key|Name"
	moved := filepath.Join(ttmlDir, lyricsTTMLName(oldKey))
	if err := os.WriteFile(moved, []byte("<tt>moved</tt>"), 0o644); err != nil {
		t.Fatal(err)
	}
	var renamed enrichEntry
	renamed.Lyrics = got.Lyrics
	renamed.LyricsAggregation = &lyricsAggregation{TextSource: "qq", TTML: lyricsTTMLRelPath(oldKey)}
	enrichMu.Lock()
	enrichCache[a] = missing // 出处指着 pathA,文件已经删了(撤销恢复了一份旧出处这类情况)
	enrichCache[newKey] = renamed
	enrichMu.Unlock()
	sweepLyricsTTMLDir()
	if _, err := os.Stat(moved); err != nil {
		t.Errorf("出处还指着的文件(别的 key 名下)启动清理时要留着: %v", err)
	}
	enrichMu.Lock()
	enrichDirty = true
	enrichMu.Unlock()
	saveEnrichCache()
	if b, err := os.ReadFile(filepath.Join(ttmlDir, lyricsTTMLName(newKey))); err != nil || string(b) != "<tt>moved</tt>" {
		t.Errorf("改名的那条保存时复制成自己的: %v %q", err, b)
	}
	for _, p := range []string{orphan, tmp} {
		if _, err := os.Stat(p); !os.IsNotExist(err) {
			t.Errorf("启动清理该删掉 %s", filepath.Base(p))
		}
	}
	enrichMu.Lock()
	swept := enrichCache[a]
	enrichMu.Unlock()
	if swept.LyricsAggregation == nil || swept.LyricsAggregation.TTML != "" {
		t.Errorf("文件不在时出处里的路径清空: %+v", swept.LyricsAggregation)
	}
}

// 手改 / 采纳候选之后歌词不再是自动聚合的那一份:lyrics_aggregation 清掉,盘上的 TTML 跟着删。
func TestManualEditClearsLyricsAggregation(t *testing.T) {
	withAggTestFeatures(t)
	al := autoLyricsFor("Edit Artist", "Edit Song", "Edit Album", 60,
		[]scoredLyricCandidateResult{{Source: "qq", Score: 900, Lyrics: aggTestLRC(1000, aggTestLines...)}}, "")
	if al == nil {
		t.Fatal("没有聚合结果")
	}
	var e enrichEntry
	e.Lyrics, e.LyricsSource = bt(al.pick.Lyrics), al.pick.Source
	e.setLyricsAggregation(al)
	setUpEnrichEditTest(t, map[string]enrichEntry{editKey: e})
	withAggTestFeatures(t)
	enrichMu.Lock()
	enrichDirty = true
	enrichMu.Unlock()
	saveEnrichCache()
	ttml := filepath.Join(lyricsTTMLDir(), lyricsTTMLName(editKey))
	if _, err := os.Stat(ttml); err != nil {
		t.Fatalf("测试前提:TTML 写好了: %v", err)
	}
	res := applyEnrichEdit(enrichEditRequest{Op: "save_edit", Key: editKey, Lyrics: aggTestLRC(1000, "hand made line", "second hand line"),
		Source: "qq", FromManualPick: true})
	if !res.OK {
		t.Fatalf("save_edit: %+v", res)
	}
	got, _ := cacheEntry(t, editKey)
	if got.LyricsAggregation != nil || got.lyricsTTMLPending != nil {
		t.Fatalf("采纳候选之后出处该清掉: %+v", got.LyricsAggregation)
	}
	if _, err := os.Stat(ttml); !os.IsNotExist(err) {
		t.Errorf("TTML 该跟着删: %v", err)
	}
	disk, _ := os.ReadFile(enrichPath)
	if strings.Contains(string(disk), "lyrics_aggregation") {
		t.Errorf("主缓存里不该再有 lyrics_aggregation: %s", disk)
	}
}

// 存量条目跟上聚合:按旧打分规则选的那份(版本落后)播到时 / 全量扫库时重评,按聚合重新合成一次 —— 正文换成优先级更高的
// Musixmatch(它这一轮回了话),出处写进 lyrics_aggregation,分数记 0、版本推到当前;条目上旧的判决两槽原样留着、不写新的。
// 走真实的 rescoreLyrics,歌词源只开 musixmatch、deezer 且都换成假的,不连外网。
func TestRescoreReaggregatesOldScorerEntryEndToEnd(t *testing.T) {
	withAggTestFeatures(t)
	// 跟别的重评用例同一套离线环境(歌词源传输拨号即失败、iTunes 指到本机、别名查过为空),只开两个假源。
	setupRescoreTest(t, []string{"deezer", "musixmatch"}, nil)
	savedMx := musixmatchResolve
	t.Cleanup(func() { musixmatchResolve = savedMx })
	const artist, title, album = rescoreTestArtist, "Aggregation Rescore Song", "Synthetic Album"
	key := enrichKey(artist, title, album)
	body := aggTestLRC(5000, aggTestLines...)
	deezerResolve = func(ctx context.Context, a, ti, al string, d float64, isrc string) deezerResult {
		return deezerResult{lyrics: body, title: ti, artist: a, album: al, durationSecs: 60}
	}
	musixmatchResolve = func(ctx context.Context, a, ti string, d float64, trLang, isrc string) musixmatchResult {
		return musixmatchResult{lrc: body, yrc: aggTestYRC(5000, aggTestLines...), title: ti, artist: a, album: album, durationSecs: 60}
	}
	savedCache := enrichCache
	t.Cleanup(func() {
		enrichMu.Lock()
		enrichCache = savedCache
		enrichMu.Unlock()
	})
	oldDecision := &lyricsDecision{Path: lyricsDecisionPathFirstResolve, DecidedAt: 7, Winner: "deezer", Applied: true}
	oldEntry := enrichEntry{Lyrics: bt(body), LyricsSource: "deezer", LyricsScore: 900, LyricsScoringVersion: lyricsScoringVersion,
		LyricsScoringRevision: lyricsScoringRevision - 1, LyricsDecision: oldDecision, LyricsDecisionApplied: oldDecision,
		DurationSecs: 60, ResolvedDurationSecs: 60}
	if !needsLyricsRescore(oldEntry, false, true) {
		t.Fatal("测试前提:按旧规则选的条目要重评")
	}
	enrichMu.Lock()
	enrichCache = map[string]enrichEntry{key: oldEntry}
	enrichMu.Unlock()

	rescoreLyrics(context.Background(), key, artist, title, album, 60)

	enrichMu.Lock()
	e := enrichCache[key]
	enrichMu.Unlock()
	if e.LyricsSource != "musixmatch" || e.LyricsScore != 0 || e.lyricsScoring() != currentLyricsScoring || e.LyricsYRC.IsZero() {
		t.Fatalf("重评要按聚合重新合成: source=%q score=%d scoring=%v yrc=%q", e.LyricsSource, e.LyricsScore, e.lyricsScoring(), e.LyricsYRC)
	}
	// TTML 要么还待写,要么(这一套环境里存过盘了)已经写好、出处里带着路径。
	if e.LyricsAggregation == nil || e.LyricsAggregation.TextSource != "musixmatch" ||
		e.lyricsTTMLPending == nil && e.LyricsAggregation.TTML != lyricsTTMLRelPath(key) {
		t.Fatalf("出处: %+v", e.LyricsAggregation)
	}
	if e.LyricsDecision != oldDecision || e.LyricsDecisionApplied != oldDecision {
		t.Errorf("旧判决两槽原样留着、不写新的: %+v / %+v", e.LyricsDecision, e.LyricsDecisionApplied)
	}
	if needsLyricsRescore(e, false, true) {
		t.Error("跟上之后不再重评")
	}
}
