package main

import (
	"os"
	"path/filepath"
	"testing"
	"time"
)

// 这个文件原来钉的是「匹配算法:顺序优先」(lyrics_source_mode = priority、lyrics_source_order)的挑法:按用户排的源序取第一个
// 干净候选、升级重试按名次换、排前面的源缺席就重试、首轮先上屏等排前面的源回话。自动解析改用聚合管线之后
// (06-engine-integration.md)这三项设置照常读、不再起作用,那几条规则随设置一起退役(priorityPick / priorityTiers /
// priorityRank / priorityUpgradeVerdict / priorityPickSettled / lyricsAheadSourceAbsent 都删了)。下面改钉「设置不再起作用」。

// withPriorityOrder 把进程内的设置换成「顺序优先 + 只开 order 里这几个源」。LyricsSources 这张表在测试里照旧能把一轮限到
// 这几个(假)源上;LyricsSourceMode / LyricsSourceOrder 不再有任何效果。
func withPriorityOrder(t *testing.T, order ...string) {
	t.Helper()
	saved := features()
	t.Cleanup(func() { setFeatures(saved) })
	enabled := map[string]bool{}
	for _, s := range order {
		enabled[s] = true
	}
	setFeatures(featureFlags{LyricsSources: enabled, LyricsSourceMode: lyricsModePriority, LyricsSourceOrder: order,
		LyricsAutoUpgrade: true, PreferLocalFileLyrics: resolvePreferLocalFileLyrics(nil, lyricsModePriority)})
}

// features.json 里关掉的源、选的「顺序优先」和排的顺序都照常读进来,但每一轮照问全部没下架的源。
func TestLyricsSourceSettingsAreReadButIgnored(t *testing.T) {
	saved := features()
	t.Cleanup(func() {
		setFeatures(saved)
		setLyricSourcesPath("")
	})
	path := filepath.Join(t.TempDir(), "features.json")
	body := `{"lyrics_sources":["netease"],"lyrics_source_mode":"priority","lyrics_source_order":["kugou","netease"]}`
	if err := os.WriteFile(path, []byte(body), 0o644); err != nil {
		t.Fatal(err)
	}
	f := loadFeatureFlags(path)
	if f.LyricsSourceMode != lyricsModePriority {
		t.Errorf("lyrics_source_mode 照常读进来(只给 prefer_local_file_lyrics 补缺省): %q", f.LyricsSourceMode)
	}
	setFeatures(f)
	setLyricSourcesPath(path)
	for _, s := range lyricSourceNames {
		if !lyricSourceEnabled(s) {
			t.Errorf("设置里关掉的 %s 照样要问", s)
		}
	}
	if got := len(enabledNetworkLyricSources()); got != len(lyricSourceNames) {
		t.Errorf("全部没下架的源都该在名单里: %d / %d", got, len(lyricSourceNames))
	}
}

// 旧打分管线的冠军(只剩开发用的命令行与金标在读)也不再看「顺序优先」:照分数取最高的那一条。
func TestPickLyricCandidateIgnoresPriorityMode(t *testing.T) {
	withPriorityOrder(t, "qq", "netease", "kugou")
	versionOff := scoredLyricCandidateResult{Source: "qq", Score: 1, ScoreTerms: []scoreTerm{{Kind: scoreTermVersionTags, Points: -600}}}
	clean := scoredLyricCandidateResult{Source: "kugou", Score: 900}
	if got := pickLyricCandidate([]scoredLyricCandidateResult{clean, versionOff}); got == nil || got.Source != "kugou" {
		t.Fatalf("不按设置里的源序挑, got %+v", got)
	}
}

// 显示哪份歌词由聚合按固定优先级定,设置里的模式和顺序换来换去结果都一样。
func TestAutoLyricsIgnoresSourceOrderAndMode(t *testing.T) {
	lrc := aggTestLRC(0, "amber birch cedar", "dune elm fern", "grove heath iris", "juniper kelp larch")
	scored := []scoredLyricCandidateResult{
		{Source: "kugou", Score: 1200, Lyrics: lrc},
		{Source: "netease", Score: 300, Lyrics: lrc},
		{Source: "qq", Score: 700, Lyrics: lrc},
	}
	withPriorityOrder(t, "kugou", "qq", "netease")
	a := autoLyricsFor("Artist", "Song", "Album", 60, scored, "")
	featuresRef().LyricsSourceMode = lyricsModeSmart
	featuresRef().LyricsSourceOrder = []string{"qq", "kugou", "netease"}
	b := autoLyricsFor("Artist", "Song", "Album", 60, scored, "")
	if a == nil || b == nil || a.pick.Source != "netease" || b.pick.Source != "netease" || a.pick.Lyrics != b.pick.Lyrics {
		t.Fatalf("聚合按固定优先级取网易云当正文,不看设置: a=%+v b=%+v", a, b)
	}
}

// 旧「顺序优先」下排在当前来源前面的源缺席会越过「有逐字就不重试」那道闸;那条规则退役了,有逐字照旧不重试。
func TestNeedsLyricsRetryIgnoresPriorityOrder(t *testing.T) {
	withPriorityOrder(t, "qq", "netease")
	e := enrichEntry{Lyrics: bt("[00:01.00]x"), LyricsYRC: bt("[1000,500](1000,500,0)x"), LyricsSource: "netease",
		LyricsSourcesResponded: []string{"netease"}, TS: time.Now().Add(-7 * time.Hour).Unix()}
	if needsLyricsRetry(e, false, false, true) {
		t.Error("有逐字就不重试,设置里的源序不再越过这道闸")
	}
}
