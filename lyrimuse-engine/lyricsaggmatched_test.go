package main

import (
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"
	"time"
)

// lyrics_aggregation.matched / covers:自动解析不再写判决之后,原来读存档判决的那几处(学歌手别名、专辑回填的旁证、MV 的歌曲版
// 时长、候选封面兜底、补封面换歌手写法、编目署名、同一首歌的证据)改读这两项。下面每个用例钉一处,老条目照旧读判决的那一支由各自
// 原有的测试守着。全部是合成的名字和词。

// aggTestEntry:一条聚合出来的条目,matched 报的署名是 credit。stale 非空时还带着一份换词之前的旧判决(署的是另一个人)。
func aggTestEntry(credit, title, album, stale string) enrichEntry {
	e := enrichEntry{Lyrics: bt(aggTestLRC(1000, aggTestLines...)), LyricsSource: "qq",
		LyricsAggregation: &lyricsAggregation{Pipeline: 1, TextSource: "qq",
			Matched: &lyricsAggMatch{Source: "qq", Artist: credit, Title: title, Album: album, DurationSecs: 159}}}
	if stale != "" {
		d := &lyricsDecision{Winner: "kugou", WinnerArtist: stale, Candidates: []lyricsDecisionCandidate{{Source: "kugou", Score: 900, Artist: stale}}}
		e.LyricsDecision, e.LyricsDecisionApplied = d, d
	}
	return e
}

// matched 照正文基准那一条报的写;曲长依次取它自报的、它借来的(amll)、对上了的候选自报曲长的中位数;covers 只收对上了的、
// 去掉跟 matched 那张重复的和彼此重复的,按优先级排、最多 5 张,被闸挡下的不收。
func TestAggMatchedIdentity(t *testing.T) {
	withAggTestFeatures(t)
	at := func(ms int) string { return aggTestLRC(ms, aggTestLines...) }
	cover := func(s string) string { return "https://img.example/" + s + ".jpg" }
	scored := []scoredLyricCandidateResult{
		{Source: "netease", Score: 900, Lyrics: at(1050), Album: "Album", CoverURL: cover("n"), SourceReportedDurationSecs: 60},
		{Source: "applemusic", Score: 500, Lyrics: at(1000), Artist: " Gloam Pine ", Title: "Song", Album: "Album", CoverURL: cover("a")},
		{Source: "qq", Score: 800, Lyrics: at(1100), CoverURL: cover("a"), SourceReportedDurationSecs: 62},
		{Source: "soda", Score: 700, Lyrics: at(1150), CoverURL: cover("s"), SourceReportedDurationSecs: 61},
		{Source: "kugou", Score: 600, Lyrics: at(1200), CoverURL: cover("n")},
		{Source: "lrclib", Score: 600, Lyrics: at(1250), CoverURL: cover("l")},
		{Source: "kuwo", Score: 600, Lyrics: at(1300), CoverURL: cover("k")},
		{Source: "migu", Score: 600, Lyrics: at(1350), CoverURL: cover("m")},
		{Source: "deezer", Score: 600, Lyrics: at(1400), CoverURL: cover("d")},
		{Source: "genie", Score: 1, Lyrics: at(1000), CoverURL: cover("g"), ScoreTerms: []scoreTerm{{Kind: scoreTermVersionTags, Points: -600}}},
	}
	al := autoLyricsFor("Artist", "Song", "Album", 60, scored, "")
	if al == nil || al.agg == nil {
		t.Fatal("要聚合出结果")
	}
	want := &lyricsAggMatch{Source: "applemusic", Artist: "Gloam Pine", Title: "Song", Album: "Album", DurationSecs: 61, Cover: cover("a")}
	if !reflect.DeepEqual(al.agg.Matched, want) {
		t.Errorf("matched: %+v", al.agg.Matched)
	}
	var urls []string
	for _, c := range al.agg.Covers {
		urls = append(urls, c.Source+"="+c.URL)
	}
	if got := strings.Join(urls, " "); got != "netease="+cover("n")+" soda="+cover("s")+" lrclib="+cover("l")+" kuwo="+cover("k")+" migu="+cover("m") {
		t.Errorf("covers: %s", got)
	}
	if al.agg.Covers[0].Album != "Album" {
		t.Errorf("covers 带着那个源报的专辑(候选封面兜底要核专辑): %+v", al.agg.Covers[0])
	}

	// amll 自己没有曲长,用它借来的那个,不取中位数。
	scored = []scoredLyricCandidateResult{
		{Source: "amll", Lyrics: at(1000), BorrowedDurationSecs: 59.5},
		{Source: "netease", Lyrics: at(1050), SourceReportedDurationSecs: 61},
	}
	if al := autoLyricsFor("Artist", "Song", "Album", 60, scored, ""); al == nil || al.agg.Matched.Source != "amll" || al.agg.Matched.DurationSecs != 59.5 {
		t.Errorf("借来的曲长: %+v", al)
	}
}

// 同一个源来了两条(别名轮各带回一条):出处只记源名,当了正文基准的是正文跟聚合结果对得上的那条,身份、元数据都跟它走,
// 不是分数高、排在前面的那条离群的。
func TestAggTextBaseAmongSameSourceCandidates(t *testing.T) {
	withAggTestFeatures(t)
	other := []string{"zinc yarrow willow", "quartz reed sage", "basalt thistle vine", "cobalt fennel moss", "garnet lichen palm"}
	scored := []scoredLyricCandidateResult{
		{Source: "netease", Score: 900, Lyrics: aggTestLRC(1000, other...), Artist: "Wrong Credit", CoverURL: "https://img.example/wrong.jpg"},
		{Source: "netease", Score: 800, Lyrics: aggTestLRC(1000, aggTestLines...), Artist: "Right Credit", CoverURL: "https://img.example/right.jpg"},
		{Source: "qq", Score: 700, Lyrics: aggTestLRC(1100, aggTestLines...), CoverURL: "https://img.example/q.jpg"},
	}
	al := autoLyricsFor("Artist", "Song", "Album", 60, scored, "")
	if al == nil || al.agg.TextSource != "netease" {
		t.Fatalf("测试前提:网易云当正文基准: %+v", al)
	}
	if m := al.agg.Matched; m.Artist != "Right Credit" || m.Cover != "https://img.example/right.jpg" || al.picked().Artist != "Right Credit" {
		t.Errorf("身份要跟当了基准的那条走: matched=%+v picked=%q", m, al.picked().Artist)
	}
	if len(al.agg.Covers) != 1 || al.agg.Covers[0].Source != "qq" {
		t.Errorf("covers: %+v", al.agg.Covers)
	}
}

// matched / covers 拼成判决的形状:胜者是正文来源,每条都算正分;没有聚合结果(或老的聚合结果没带 matched)时为 nil,
// 调用方读回存着的那一槽判决。聚合结果在时,换词之前存着的旧判决不再读。
func TestAggregationMatchDecision(t *testing.T) {
	latest := &lyricsDecision{Winner: "kugou", WinnerArtist: "Stale Credit"}
	applied := &lyricsDecision{Winner: "kugou", WinnerArtist: "Stale Applied"}
	e := enrichEntry{LyricsDecision: latest, LyricsDecisionApplied: applied, LyricsAggregation: &lyricsAggregation{TextSource: "applemusic",
		Matched: &lyricsAggMatch{Source: "applemusic", Artist: "Gloam Pine", Title: "Song", Album: "Zircon Tides", DurationSecs: 61,
			Cover: "https://img.example/a.jpg"},
		Covers: []lyricsAggCover{{Source: "netease", URL: "https://img.example/n.jpg", Album: "Album"}, {Source: "qq", URL: "https://img.example/q.jpg"}}}}
	d := e.aggregationMatchDecision()
	if d == nil || d.Winner != "applemusic" || decisionWinnerArtist(d) != "Gloam Pine" || decisionSongDurationSecs(d) != 61 {
		t.Fatalf("判决形状: %+v", d)
	}
	if c, src, alb := winnerCandidateCover(d, "Album"); c != "https://img.example/n.jpg" || src != "netease" || alb != "Album" {
		t.Errorf("matched 那张专辑对不上本地这张,按顺序取专辑对得上的: %q %q %q", c, src, alb)
	}
	if c, src, _ := winnerCandidateCover(d, ""); c != "https://img.example/a.jpg" || src != "applemusic" {
		t.Errorf("本地没报专辑时先取正文来源那张: %q %q", c, src)
	}
	if got := decisionCandidateCovers("k", d); len(got) != 3 || got[0].url != "https://img.example/a.jpg" || got[2].source != "qq" {
		t.Errorf("候选封面: %+v", got)
	}
	if got := coverRetryArtistNames(d, "山水乐队"); !reflect.DeepEqual(got, []string{"Gloam Pine"}) {
		t.Errorf("补封面换的歌手写法: %v", got)
	}
	if got := e.matchedOrAppliedDecision(); got == applied || got.Winner != "applemusic" {
		t.Errorf("有聚合结果时不读换词之前的旧判决: %+v", got)
	}
	if got := e.matchedOrLatestDecision(); got == latest || got.Winner != "applemusic" {
		t.Errorf("有聚合结果时不读换词之前的旧判决: %+v", got)
	}
	legacy := enrichEntry{LyricsDecision: latest, LyricsDecisionApplied: applied}
	if legacy.aggregationMatchDecision() != nil || legacy.matchedOrAppliedDecision() != applied || legacy.matchedOrLatestDecision() != latest {
		t.Error("老条目照旧读判决两槽")
	}
	noMatch := enrichEntry{LyricsDecisionApplied: applied, LyricsAggregation: &lyricsAggregation{TextSource: "qq"}}
	if noMatch.matchedOrAppliedDecision() != applied {
		t.Error("没带 matched 的聚合结果读回判决")
	}
}

// 学歌手别名、专辑回填的旁证、MV 的歌曲版时长:聚合出来的条目读 matched,换词之前存着的旧判决(署的是另一个人)不算。
func TestAliasAndAlbumHintReadAggregationMatched(t *testing.T) {
	withEnrichCache(t, map[string]enrichEntry{
		"山水乐队|Song A|": aggTestEntry("Mountain Water", "Song A", "", "Stale Credit"),
		"山水乐队|Song B|": aggTestEntry("Mountain Water", "Song B", "", ""),
		// 手改的条目不算(lyricsFromUser),它的聚合结果早被清掉,剩下的旧判决也不读。
		"山水乐队|Song C|": func() enrichEntry {
			e := aggTestEntry("", "", "", "Someone Else")
			e.LyricsAggregation, e.ManualLyrics = nil, true
			return e
		}(),
	})
	if got := learnedSourceArtistAlias("山水乐队", ""); got != "Mountain Water" {
		t.Errorf("学到的别名 = %q", got)
	}
	enrichMu.Lock()
	enrichCache["山水乐队|Song A|"] = func() enrichEntry {
		e := enrichCache["山水乐队|Song A|"]
		e.CanonicalArtist = "山水乐队"
		return e
	}()
	enrichMu.Unlock()
	if got := lyricResolvedArtists("山水乐队", "Song A", ""); !reflect.DeepEqual(got, []string{"山水乐队", "Mountain Water"}) {
		t.Errorf("专辑回填的旁证: %v", got)
	}
	mv := snapshot{Artist: "山水乐队", Title: "Song A", Duration: 244.2, NotAudio: true}
	if got := albumHintDurationSecs(mv); got != 159 {
		t.Errorf("MV 用 matched.duration_secs: %v", got)
	}
}

// 歌手别名表:常驻进程重算(读内存里的条目)、一次性子命令读盘(只解几个字段),聚合出来的条目都读 matched 的署名。
func TestArtistSourceAliasesReadAggregationMatched(t *testing.T) {
	withArtistSourceAliases(t, artistSourceAliasTable{}, time.Time{})
	withEnrichCache(t, map[string]enrichEntry{
		"山水乐队|Song A|":     aggTestEntry("Mountain Water", "Song A", "", "Stale Credit"),
		"山水乐队|Song B|Alb":  aggTestEntry("Mountain Water", "Song B", "", ""),
		"山水乐队|Song C|Alb2": aggTestEntry("Mountain Water", "Song C", "", ""),
	})
	refreshArtistSourceAliases(time.Date(2026, 1, 1, 0, 0, 0, 0, time.UTC))
	if got := artistAlternateNames("山水乐队"); !reflect.DeepEqual(got, []string{"Mountain Water"}) {
		t.Errorf("常驻进程: %v", got)
	}

	withArtistSourceAliases(t, artistSourceAliasTable{}, time.Time{})
	path := filepath.Join(t.TempDir(), "lyrimuse-enrich-cache.json")
	agg := func(credit string) map[string]any {
		return map[string]any{"lyrics_aggregation": map[string]any{"text_source": "qq", "matched": map[string]any{"source": "qq", "artist": credit}},
			// 换词之前存着的旧判决署的是另一个人:不读。
			"lyrics_decision_applied": map[string]any{"winner": "kugou", "winner_artist": "Stale Credit"}}
	}
	data, err := json.Marshal(map[string]any{"山水乐队|Song A|": agg("Mountain Water"), "山水乐队|Song B|": agg("Mountain Water"),
		"山水乐队|Song C|": agg("Mountain Water")})
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, data, 0o600); err != nil {
		t.Fatal(err)
	}
	loadArtistSourceAliases(path)
	if got := artistAlternateNames("山水乐队"); !reflect.DeepEqual(got, []string{"Mountain Water"}) {
		t.Errorf("读盘: %v", got)
	}
}

// 编目匹配的歌词署名:聚合出来的条目给 matched 的署名、不算 pending;没搜到词的新条目没有判决也没有聚合结果,
// 有源回过话就算解析完了(不再一直 pending),一个源都没回话的照旧 pending。
func TestCatalogLyricsIdentityReadsAggregationMatched(t *testing.T) {
	savedCache, savedPath := enrichCache, enrichPath
	t.Cleanup(func() {
		enrichMu.Lock()
		enrichCache, enrichPath = savedCache, savedPath
		enrichMu.Unlock()
	})
	enrichMu.Lock()
	enrichPath = filepath.Join(t.TempDir(), "enrich.json")
	enrichCache = map[string]enrichEntry{
		enrichKey("山水乐队", "Song A", ""): aggTestEntry("Mountain Water", "Song A", "", "Stale Credit"),
		enrichKey("山水乐队", "Song B", ""): {LyricsSourcesResponded: []string{"qq", "netease"}},
		enrichKey("山水乐队", "Song C", ""): {},
	}
	enrichMu.Unlock()
	if names, pending := enrichLyricsWinnerArtists("山水乐队", "Song A"); pending || !reflect.DeepEqual(names, []string{"Mountain Water"}) {
		t.Errorf("聚合出来的条目: %v pending=%v", names, pending)
	}
	if names, pending := enrichLyricsWinnerArtists("山水乐队", "Song B"); pending || names != nil {
		t.Errorf("没搜到词、有源回过话: %v pending=%v", names, pending)
	}
	if _, pending := enrichLyricsWinnerArtists("山水乐队", "Song C"); !pending {
		t.Error("一个源都没回过话的照旧 pending")
	}
}

// 后台补封面开头那一步:聚合出来的条目按 matched / covers 补(matched 那张专辑对不上时取专辑对得上的 covers),
// 不按换词之前存着的旧判决里那张。
func TestCoverSweepFillsFromAggregation(t *testing.T) {
	staleCover := &lyricsDecision{Winner: "soda", Candidates: []lyricsDecisionCandidate{{Source: "soda", Score: 1300, Album: "Alb", CoverURL: "https://s/stale.jpg"}}}
	withEnrichCache(t, map[string]enrichEntry{
		"A|matched|Alb": func() enrichEntry {
			e := aggTestEntry("Mountain Water", "matched", "Alb", "")
			e.LyricsAggregation.Matched.Cover = "https://img.example/a.jpg"
			e.LyricsDecision = staleCover
			return e
		}(),
		"A|covers|Alb": func() enrichEntry {
			e := aggTestEntry("Mountain Water", "covers", "Zircon Tides", "")
			e.LyricsAggregation.Matched.Cover = "https://img.example/a.jpg"
			e.LyricsAggregation.Covers = []lyricsAggCover{{Source: "netease", URL: "https://img.example/n.jpg", Album: "Alb"}}
			return e
		}(),
	})
	if n := coverSweepFillFromDecisions(); n != 2 {
		t.Fatalf("补上 %d 条,要 2", n)
	}
	enrichMu.Lock()
	defer enrichMu.Unlock()
	if e := enrichCache["A|matched|Alb"]; e.CoverURL != "https://img.example/a.jpg" || e.CoverSource != "qq" || e.CoverAlbum != "Alb" {
		t.Errorf("matched 那张: %+v", e)
	}
	if e := enrichCache["A|covers|Alb"]; e.CoverURL != "https://img.example/n.jpg" || e.CoverSource != "netease" || e.CoverAlbum != "Alb" {
		t.Errorf("covers 里专辑对得上的那张: %+v", e)
	}
}

// 同一首歌的证据:聚合出来的条目,当前歌词那个候选在源那边的歌名读 matched.title(同一种文字、对不上的不当独立旁证),
// matched 是网易云时它的歌名就是这条写法网易云 id 登记的歌名。
func TestSongEvidenceReadsAggregationMatched(t *testing.T) {
	dir := t.TempDir()
	wrong := aggTestEntry("Mountain Water", "Another Song", "", "")
	v := songVariantOf("山水乐队|Song A|", wrong, false)
	v.loadDecisionTitles(dir)
	if v.winnerTitle != "Another Song" || !songLyricsFromMismatchedCandidate(&v) {
		t.Errorf("对不上的候选歌名要认出来: %q", v.winnerTitle)
	}
	right := aggTestEntry("Mountain Water", "Song A", "", "")
	right.LyricsAggregation.Matched.Source, right.LyricsSource = "netease", "netease"
	right.NeteaseURL = "https://music.163.com/song?id=4242"
	v = songVariantOf("山水乐队|Song A|", right, false)
	v.loadDecisionTitles(dir)
	if v.winnerTitle != "Song A" || songLyricsFromMismatchedCandidate(&v) || v.registered[songIDNeteaseSong+":4242"] != "Song A" {
		t.Errorf("对得上的: winner=%q registered=%v", v.winnerTitle, v.registered)
	}
	if a, b := songEntityPrintOf(wrong, false), songEntityPrintOf(right, false); a.equal(b) {
		t.Error("matched 变了,建表指纹要变")
	}
}

// 补空「时长改了马上补」:新条目没有判决,看首次解析落成没歌词那一轮记下的曲长(lyrics_searched_duration_secs);
// 补过一次空(不管连没连上源)就照常退避,老条目判决里的时长补完不会更新,也不会每拍重搜。
func TestNeedsLyricsFirstFillSearchedDuration(t *testing.T) {
	now := time.Now().Unix()
	legacy := &lyricsDecision{DurationSecs: 199.779}
	for _, c := range []struct {
		name string
		e    enrichEntry
		want bool
	}{
		{"新条目按错的时长搜的 → 马上补", enrichEntry{TS: now - 10, DurationSecs: 105.378, LyricsSearchedDurationSecs: 199.779}, true},
		{"新条目时长只差几秒 → 等退避", enrichEntry{TS: now - 10, DurationSecs: 105.378, LyricsSearchedDurationSecs: 107}, false},
		{"新记的时长优先于老判决", enrichEntry{TS: now - 10, DurationSecs: 105.378, LyricsSearchedDurationSecs: 105, LyricsDecision: legacy}, false},
		{"老条目补过一次、没连上源(计数还是 0)→ 不再触发", enrichEntry{TS: now - 10, DurationSecs: 105.378, LyricsFillTS: now - 5, LyricsDecision: legacy}, false},
		{"老条目还没补过 → 照旧马上补", enrichEntry{TS: now - 10, DurationSecs: 105.378, LyricsDecision: legacy}, true},
	} {
		if got := needsLyricsFirstFill(c.e); got != c.want {
			t.Errorf("%s: needsLyricsFirstFill = %v, want %v", c.name, got, c.want)
		}
	}
	src, err := os.ReadFile("enrich.go")
	if err != nil {
		t.Fatal(err)
	}
	// 首次解析落成没歌词(又不是纯音乐)时记下这一轮的曲长;补空那一步清掉。
	for _, n := range []string{
		"if picked == nil {",
		"if ok, _ := instrumentalFromScored(scored, artist, title, album, durationSecs); ok {\n\t\t\te.Instrumental = true\n\t\t} else {",
		"e.LyricsSearchedDurationSecs = durationSecs",
		"e.LyricsFillTS = time.Now().Unix()\n\t\te.LyricsSearchedDurationSecs = 0",
	} {
		if !containsCode(string(src), n) {
			t.Errorf("enrich.go 缺 %q", n)
		}
	}
}

// 走一遍补空(离线、源这一轮没给词):补完记下补空时刻、清掉首次解析记的曲长,捷径不再触发。
func TestFirstFillRetiresSearchedDuration(t *testing.T) {
	setupRescoreTest(t, []string{"deezer"}, nil)
	deezerResolve = func(ctx context.Context, artist, title, album string, durationSecs float64, isrc string) deezerResult {
		return deezerResult{}
	}
	key := enrichKey(rescoreTestArtist, "Searched Duration Song", "")
	withEnrichCache(t, map[string]enrichEntry{key: {TS: time.Now().Unix() - 10, DurationSecs: 105.378, LyricsSearchedDurationSecs: 199.779}})
	enrichMu.Lock()
	before := enrichCache[key]
	enrichMu.Unlock()
	if !needsLyricsFirstFill(before) {
		t.Fatal("测试前提:按错的时长搜的,要马上补")
	}
	retryLyricsUpgrade(context.Background(), key, rescoreTestArtist, "Searched Duration Song", "", 105.378, true)
	enrichMu.Lock()
	e := enrichCache[key]
	enrichMu.Unlock()
	if e.LyricsFillTS == 0 || e.LyricsSearchedDurationSecs != 0 || needsLyricsFirstFill(e) {
		t.Errorf("补过一次之后: fill_ts=%d searched=%v needs=%v", e.LyricsFillTS, e.LyricsSearchedDurationSecs, needsLyricsFirstFill(e))
	}
}

// 重评按聚合换了词:matched 记的是这一轮的正文来源;条目原来是按组重搜同步来的,那条同步标记跟着去掉(原来换词时整槽改写成
// 这一轮的判决,标记自然没了),不然还被当成别人的副本(songShareFollower)。
func TestRescoreReplacementRecordsMatchedAndDropsShareMarker(t *testing.T) {
	withAggTestFeatures(t)
	setupRescoreTest(t, []string{"deezer", "musixmatch"}, nil)
	savedMx := musixmatchResolve
	t.Cleanup(func() { musixmatchResolve = savedMx })
	const artist, title, album = rescoreTestArtist, "Aggregation Marker Song", "Synthetic Album"
	key := enrichKey(artist, title, album)
	body := aggTestLRC(5000, aggTestLines...)
	deezerResolve = func(ctx context.Context, a, ti, al string, d float64, isrc string) deezerResult {
		return deezerResult{lyrics: body, title: ti, artist: a, album: al, durationSecs: 60}
	}
	musixmatchResolve = func(ctx context.Context, a, ti string, d float64, trLang, isrc string) musixmatchResult {
		return musixmatchResult{lrc: body, yrc: aggTestYRC(5000, aggTestLines...), title: ti, artist: a, album: album, durationSecs: 60}
	}
	latest := &lyricsDecision{Path: lyricsDecisionPathFirstResolve, DecidedAt: 7, Winner: "deezer", Applied: true}
	marker := &lyricsDecision{Path: lyricsDecisionPathSongEntityShare, DecidedAt: 8, ReusedFrom: "x|other|y"}
	withEnrichCache(t, map[string]enrichEntry{key: {Lyrics: bt(body), LyricsSource: "deezer", LyricsScore: 900,
		LyricsScoringVersion: lyricsScoringVersion, LyricsScoringRevision: lyricsScoringRevision - 1,
		LyricsDecision: latest, LyricsDecisionApplied: marker, DurationSecs: 60, ResolvedDurationSecs: 60}})
	enrichMu.Lock()
	if !songShareFollower(enrichCache[key]) {
		t.Fatal("测试前提:是按组重搜同步来的")
	}
	enrichMu.Unlock()

	rescoreLyrics(context.Background(), key, artist, title, album, 60)

	enrichMu.Lock()
	e := enrichCache[key]
	enrichMu.Unlock()
	if e.LyricsSource != "musixmatch" || e.LyricsAggregation == nil {
		t.Fatalf("测试前提:重评按聚合换成 musixmatch: %q %+v", e.LyricsSource, e.LyricsAggregation)
	}
	if m := e.LyricsAggregation.Matched; m == nil || m.Source != "musixmatch" || m.Artist != artist || m.Title != title || m.Album != album || m.DurationSecs != 60 {
		t.Errorf("matched: %+v", m)
	}
	if e.LyricsDecisionApplied != nil || songShareFollower(e) || e.LyricsDecision != latest {
		t.Errorf("同步标记去掉、最近一次评估那一槽原样留着: %+v / %+v", e.LyricsDecisionApplied, e.LyricsDecision)
	}
}

// 只去掉「从别的写法同步 / 复用来的」那几种标记,别的旧判决留着。
func TestDropLyricsReuseMarker(t *testing.T) {
	for path, dropped := range map[string]bool{lyricsDecisionPathSongEntityShare: true, lyricsDecisionPathCrossAlbumReuse: true,
		lyricsDecisionPathArtistAliasReuse: true, lyricsDecisionPathFirstResolve: false, lyricsDecisionPathRescore: false} {
		e := enrichEntry{LyricsDecisionApplied: &lyricsDecision{Path: path}}
		e.dropLyricsReuseMarker()
		if (e.LyricsDecisionApplied == nil) != dropped {
			t.Errorf("%s: 去掉=%v,要 %v", path, e.LyricsDecisionApplied == nil, dropped)
		}
	}
}
