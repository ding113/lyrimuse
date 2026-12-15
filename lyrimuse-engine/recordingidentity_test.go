package main

import (
	"context"
	"fmt"
	"strings"
	"testing"
	"time"

	"github.com/Yudaotor/lyrimuse/lyrimuse-engine/lyricsagg"
)

// 歌词取自正在放的这一份录音(25-recording-and-roles.md §3)。歌名、歌词都是编的。

func rankedIDs(songs []applemusicSong, artist, title, album string, secs float64) string {
	var out []string
	for _, s := range applemusicRankCandidates(songs, artist, title, album, secs) {
		out = append(out, s.ID)
	}
	return strings.Join(out, ",")
}

// Apple 搜索结果里同名的几条:挑正在放的这一份录音,不是谁排在搜索结果前面就用谁。
func TestApplemusicRankPicksThePlayingRecording(t *testing.T) {
	remake := amTestSong("remake", "Pastimes", "Ada Reed & The Larks", "Pastimes - Single", 209748, true)
	album := amTestSong("album", "Pastimes", "Ada Reed", "Plain Ideas", 221051, true)
	single := amTestSong("single", "Pastimes", "Ada Reed", "Pastimes - Single", 221051, true)
	long := amTestSong("long", "Pastimes", "Ada Reed", "Pastimes - Single", 224059, true)
	plain := amTestSong("plain", "Pastimes", "Ada Reed", "Plain Ideas", 221051, false)
	for _, c := range []struct {
		name  string
		songs []applemusicSong
		album string
		secs  float64
		want  string
	}{
		{"曲长未知:专辑对得上的在前,合唱重录版最后", []applemusicSong{remake, album, single}, "Plain Ideas", 0, "album,single,remake"},
		{"曲长、专辑都未知:署名一样的在前,其余按搜索先后", []applemusicSong{remake, single, album}, "", 0, "single,album,remake"},
		{"知道曲长:同一份录音里专辑对得上的在前", []applemusicSong{remake, single, album}, "Plain Ideas", 221.051, "album,single,remake"},
		{"只差三秒的另一版也排在后面(原来按比例取整同分)", []applemusicSong{long, album}, "Pastimes", 221, "album,long"},
		{"都对不上时差得少的在前,专辑不压过它", []applemusicSong{album, remake}, "Plain Ideas", 205, "remake,album"},
		{"有时间轴的照旧先于没有的", []applemusicSong{plain, remake}, "Plain Ideas", 0, "remake,plain"},
	} {
		if got := rankedIDs(c.songs, "Ada Reed", "Pastimes", c.album, c.secs); got != c.want {
			t.Errorf("%s: got %s, want %s", c.name, got, c.want)
		}
	}
}

// 电台开播那一拍:等后台那次目录查询,等到了用它的曲长、记下目录 id;不是电台、知道曲长、查不到、核对不上、超时都照原样。
func TestAwaitRadioAnchor(t *testing.T) {
	const id, artist, title, album = int64(1512319335), "Ada Reed", "Pastimes", "Plain Ideas"
	savedWait := radioAnchorWait
	t.Cleanup(func() { radioAnchorWait = savedWait })
	setup := func(t *testing.T, inflight bool) {
		seedAnchorCache(t)
		appleCatalogMu.Lock()
		appleCatalogCache = map[string]appleCatalogTrack{}
		appleCatalogInflight = map[int64]bool{id: inflight}
		appleCatalogMu.Unlock()
		playbackTrackIDMu.Lock()
		playbackTrackIDHints = map[string]playbackTrackIDs{}
		playbackTrackIDMu.Unlock()
		pendingAppleAnchorMu.Lock()
		pendingAppleAnchors = map[string]pendingAppleAnchor{}
		pendingAppleAnchorMu.Unlock()
		notePendingAppleAnchor(appleMusicBundleID, id, 5, artist, title, album)
		wantRadioAnchor(legacyEnrichKey(artist, title, album), true)
	}
	arrive := func(track appleCatalogTrack) {
		time.Sleep(80 * time.Millisecond)
		appleCatalogMu.Lock()
		appleCatalogCache["1512319335"] = track
		delete(appleCatalogInflight, id)
		appleCatalogMu.Unlock()
	}
	right := appleCatalogTrack{TrackName: title, AlbumName: album, TrackNumber: 5, DurationSecs: 221.051}
	radio := context.Background()

	radioAnchorWait = 5 * time.Second
	setup(t, true)
	go arrive(right)
	if got := awaitRadioAnchor(radio, artist, title, album, 0); got != 221.051 {
		t.Errorf("等到目录:曲长 %v", got)
	}
	if got, _ := playbackTrackIDsFor(artist, title, album); got != "1512319335" {
		t.Errorf("等到目录:目录 id %q", got)
	}

	setup(t, true)
	go arrive(appleCatalogTrack{TrackName: "Another Song", AlbumName: album, TrackNumber: 5, DurationSecs: 180})
	if got := awaitRadioAnchor(radio, artist, title, album, 0); got != 0 {
		t.Errorf("目录核对不上不用它的曲长: %v", got)
	}
	if got, _ := playbackTrackIDsFor(artist, title, album); got != "" {
		t.Errorf("核对不上不记目录 id: %q", got)
	}

	setup(t, false) // 查完了、没查到
	began := time.Now()
	if got := awaitRadioAnchor(radio, artist, title, album, 0); got != 0 || time.Since(began) > time.Second {
		t.Errorf("没在查就不等: %v %v", got, time.Since(began))
	}
	radioAnchorWait = 120 * time.Millisecond
	setup(t, true)
	if got := awaitRadioAnchor(radio, artist, title, album, 0); got != 0 {
		t.Errorf("超时照原样: %v", got)
	}
	// 不是电台了(或者曲长报上来了):不等,哪怕查询还在路上。
	radioAnchorWait = 5 * time.Second
	setup(t, true)
	wantRadioAnchor(legacyEnrichKey(artist, title, album), false)
	began = time.Now()
	if got := awaitRadioAnchor(radio, artist, title, album, 0); got != 0 || time.Since(began) > time.Second {
		t.Errorf("没在等的不等: %v %v", got, time.Since(began))
	}
	setup(t, true)
	began = time.Now()
	if got := awaitRadioAnchor(radio, artist, title, album, 200); got != 200 || time.Since(began) > time.Second {
		t.Errorf("已经知道曲长的不等: %v %v", got, time.Since(began))
	}
}

// 不知道曲长时合成的、后来知道了对不上:重新合成一次。
func TestNeedsRecordingRecheck(t *testing.T) {
	now := time.Unix(1_800_000_000, 0)
	e := enrichEntry{Lyrics: bt("[00:01.00]x"), LyricsAggregation: &lyricsAggregation{TextSource: "applemusic", TimeBase: "applemusic",
		Pipeline: lyricsagg.PipelineVersion, Priority: lyricsagg.PrioritySignature(), Matched: &lyricsAggMatch{Source: "applemusic", DurationSecs: 209.748}}}
	if !needsRecordingRecheck(e, 221.051, false, true, now) {
		t.Error("曲长对不上该重来")
	}
	for name, change := range map[string]func(*enrichEntry, *float64){
		"对得上":       func(_ *enrichEntry, d *float64) { *d = 211 },
		"现在还不知道曲长":  func(_ *enrichEntry, d *float64) { *d = 0 },
		"本来就按曲长合成的": func(e *enrichEntry, _ *float64) { e.ResolvedDurationSecs = 221 },
		"手改过":       func(e *enrichEntry, _ *float64) { e.ManualLyrics = true },
		"时间基准是另一家": func(e *enrichEntry, _ *float64) {
			a := *e.LyricsAggregation
			a.TimeBase = "netease"
			e.LyricsAggregation = &a
		},
	} {
		c, d := e, 221.051
		change(&c, &d)
		if needsRecordingRecheck(c, d, false, true, now) {
			t.Errorf("%s:不该重来", name)
		}
	}
	if needsRecordingRecheck(e, 221.051, true, true, now) || needsRecordingRecheck(e, 221.051, false, false, now) {
		t.Error("校准过时间轴、关了自动跟进的不动")
	}
}

// 正文一样、这一轮只是背景人声少了几段(跟主唱重复的去掉了):条目上旧的背景人声跟着换掉;那几段的来源这一轮没回话时留着。
func TestRescoreDropsRepeatedBackground(t *testing.T) {
	const title, album = "Roles Song", "Some Album"
	for _, c := range []struct {
		name, source string
		want         bool // 旧的背景人声还在
	}{{"来源回了话", "deezer", false}, {"来源没回话", "amll", true}} {
		setupRescoreTest(t, []string{"deezer"}, func(context.Context) {})
		key := enrichKey(rescoreTestArtist, title, album)
		seeds := []scoredLyricCandidateResult{{Source: "deezer", Title: title, Artist: rescoreTestArtist, Lyrics: lyricsSeedTestBody, Score: 900}}
		al := autoLyricsFor(rescoreTestArtist, title, album, 180, seeds, "")
		if al == nil || al.agg == nil {
			t.Fatal("前提:种子聚合得出来")
		}
		agg := *al.agg
		agg.Features = append(agg.Features, lyricsagg.FeatureProv{Name: "background", Source: c.source})
		enrichMu.Lock()
		enrichCache[key] = enrichEntry{Lyrics: bt(al.pick.Lyrics), LyricsSource: "deezer", LyricsAggregation: &agg, DurationSecs: 180,
			LyricsBG: bt("[5000,9000](5000,500,0)(echo)"), LyricsBGChecked: lyricsBGParserVersion, TS: 1}
		enrichMu.Unlock()
		rescoreLyrics(withSeededLyricCandidates(context.Background(), seeds), key, rescoreTestArtist, title, album, 180)
		enrichMu.Lock()
		got := enrichCache[key]
		enrichMu.Unlock()
		if !got.LyricsBG.IsZero() != c.want {
			t.Errorf("%s: 背景人声 %q", c.name, got.LyricsBG.String())
		}
	}
}

// 逐行 TTML 的行尾:解析时另记一份,转成聚合候选时按行首挂回去(LRC 写不下行尾,叠唱的两行靠它)。
func TestLineEndsReachAggregation(t *testing.T) {
	const ttml = `<tt xmlns="http://www.w3.org/ns/ttml" xmlns:itunes="http://music.apple.com/lyric-ttml-internal" itunes:timing="Line"><body><div>` +
		`<p begin="1.237" end="6.132">amber glow</p><p begin="5.000" end="8.500">cedar dune</p><p begin="5.000" end="7.000">fern grove</p></div></body></tt>`
	p, ok := applemusicParseTTML(ttml)
	if !ok || p.lineEnds != "[1237,4895]\n[5000,3500]\n[5000,2000]\n" {
		t.Fatalf("行尾: %v %q", ok, p.lineEnds)
	}
	r := applemusicResultFrom(amTestSong("1", "x", "y", "z", 9000, true), p, false)
	c := aggCandidatesFromScored([]scoredLyricCandidateResult{{Source: "applemusic", Lyrics: r.lyrics, LyricsLineEnds: r.lineEnds}})
	if len(c) != 1 || len(c[0].Lines) != 3 || c[0].Lines[0].End != 6132 || c[0].Lines[1].End != 8500 || c[0].Lines[2].End != 7000 {
		t.Errorf("挂回候选: %+v", c)
	}
	if w, _ := applemusicParseTTML(appleTTMLSample); w.lineEnds != "" {
		t.Errorf("逐字的行尾在 YRC 行头里,不重复记: %q", w.lineEnds)
	}
}

// 行尾几乎都是下一行的开头:发行方的 LRC 转出来的,不说明唱到几点,不挂;对不上的那几行(间奏前)是真的,照挂。
func TestFilledLineEndsDropped(t *testing.T) {
	lines := func() (out []lyricsagg.Line) {
		for i := 0; i < 12; i++ {
			out = append(out, lyricsagg.Line{Start: i * 4000, Text: "x"})
		}
		return out
	}
	ends := func(dur func(i int) int) string {
		var b strings.Builder
		for i := 0; i < 12; i++ {
			fmt.Fprintf(&b, "[%d,%d]\n", i*4000, dur(i))
		}
		return b.String()
	}
	filled, real := lines(), lines()
	attachLineEnds(filled, ends(func(i int) int {
		if i == 5 {
			return 1500
		}
		return 4000
	}))
	attachLineEnds(real, ends(func(i int) int { return 4000 - i%3*700 }))
	if filled[4].End != 0 || filled[5].End != 21500 {
		t.Errorf("填的不挂、真的照挂: %d %d", filled[4].End, filled[5].End)
	}
	if real[3].End != 16000 || real[4].End != 19300 {
		t.Errorf("人工打的轴全部照挂: %d %d", real[3].End, real[4].End)
	}
	overlapped := lines()
	attachLineEnds(overlapped, ends(func(i int) int {
		if i == 5 {
			return 5000
		}
		return 4000
	}))
	if overlapped[4].End != 20000 || overlapped[5].End != 25000 {
		t.Errorf("有叠唱的是人工打的轴: %d %d", overlapped[4].End, overlapped[5].End)
	}
}

// 署名里有没有两位以上的歌手:本地歌手栏、歌名里的 feat.,或者两个以上来源的署名。
func TestAggDuetCredited(t *testing.T) {
	one := scoredLyricCandidateResult{Source: "qq", Artist: "甲/乙"}
	two := scoredLyricCandidateResult{Source: "netease", Artist: "甲 & 乙"}
	for _, c := range []struct {
		artist, title string
		results       []scoredLyricCandidateResult
		want          bool
	}{
		{"甲/乙", "歌", nil, true}, {"甲", "歌 (feat. 乙)", nil, true}, {"甲", "歌", nil, false},
		{"甲", "歌", []scoredLyricCandidateResult{one, one}, false}, {"甲", "歌", []scoredLyricCandidateResult{one, two}, true},
	} {
		if got := aggDuetCredited(c.artist, c.title, c.results); got != c.want {
			t.Errorf("%q %q %d 条: %v", c.artist, c.title, len(c.results), got)
		}
	}
}

// 只因为版本限定词对不上的来源(整张现场专辑的歌名都不写 Live):时间轴跟 Apple Music 那一份逐行对得上就用它的逐字;还有别的硬伤的、
// 时间轴对不上的照旧挡下;没有一家是没有疑问的就不合成。
func TestVersionTagsCheckedByTimeline(t *testing.T) {
	withAggTestFeatures(t)
	tags := scoreTerm{Kind: scoreTermVersionTags, Points: -600}
	apple := scoredLyricCandidateResult{Source: "applemusic", Score: 800, Lyrics: aggTestLRC(1000, aggTestLines...)}
	qq := func(start int, terms ...scoreTerm) scoredLyricCandidateResult {
		return scoredLyricCandidateResult{Source: "qq", Score: 400, Lyrics: aggTestLRC(start, aggTestLines...), LyricsYRC: aggTestYRC(start, aggTestLines...),
			HasWordTiming: true, ScoreTerms: terms}
	}
	for _, c := range []struct {
		name  string
		qq    scoredLyricCandidateResult
		words bool
	}{
		{"同一条时间轴", qq(1200, tags), true},
		{"差了八秒", qq(9000, tags), false},
		{"间奏里还插进来一段别处的词", qq(1200, tags, scoreTerm{Kind: scoreTermTimelineIntrusion, Points: -600}), false},
	} {
		al := autoLyricsFor("Artist", "Song (Live)", "Album (Live)", 60, []scoredLyricCandidateResult{c.qq, apple}, "")
		if al == nil || al.pick.Source != "applemusic" || al.pick.HasWordTiming != c.words {
			t.Errorf("%s: %+v", c.name, al)
		}
	}
	if al := autoLyricsFor("Artist", "Song (Live)", "Album (Live)", 60, []scoredLyricCandidateResult{qq(1200, tags)}, ""); al != nil {
		t.Errorf("只有存疑的一家时不合成: %+v", al.agg)
	}
}
