package main

import "testing"

// 「优先用歌曲文件自带的歌词」:没写过时跟着匹配算法取缺省,写过就照写的。
func TestResolvePreferLocalFileLyrics(t *testing.T) {
	yes, no := true, false
	cases := []struct {
		p    *bool
		mode string
		want bool
	}{
		{nil, lyricsModePriority, true},
		{nil, lyricsModeSmart, false},
		{nil, "", false},
		{&no, lyricsModePriority, false},
		{&yes, lyricsModeSmart, true},
	}
	for _, c := range cases {
		if got := resolvePreferLocalFileLyrics(c.p, c.mode); got != c.want {
			t.Errorf("resolvePreferLocalFileLyrics(%v, %q) = %v, want %v", c.p, c.mode, got, c.want)
		}
	}
}

func withSmartPrefer(t *testing.T, prefer bool) {
	t.Helper()
	saved := features()
	t.Cleanup(func() { setFeatures(saved) })
	setFeatures(featureFlags{LyricsSources: map[string]bool{"netease": true, "qq": true}, LyricsSourceMode: lyricsModeSmart,
		LyricsAutoUpgrade: true, PreferLocalFileLyrics: prefer})
}

// 智能算法下打开:文件自带的干净就直接用,不比分;带扣分项的、只有纯文本的不算;关着照分数挑。
func TestSmartPickPrefersCleanLocalFile(t *testing.T) {
	netease := scoredLyricCandidateResult{Source: "netease", Score: 1139}
	lrc := scoredLyricCandidateResult{Source: localFileLyricsSource, Score: 672,
		ScoreTerms: []scoreTerm{{Kind: scoreTermNativeSource, Points: 250}}}
	offLrc := scoredLyricCandidateResult{Source: localFileLyricsSource, Score: 1,
		ScoreTerms: []scoreTerm{{Kind: "durationOff", Points: -500}, {Kind: scoreTermNativeSource, Points: 250}}}
	plainLrc := scoredLyricCandidateResult{Source: localFileLyricsSource, Score: -1}

	withSmartPrefer(t, true)
	if got := pickLyricCandidate([]scoredLyricCandidateResult{netease, lrc}); got == nil || got.Source != localFileLyricsSource {
		t.Fatalf("打开时文件自带的干净那份直接用, got %+v", got)
	}
	if !earlyLyricsPenaltyTerms["durationOff"] {
		t.Fatal("测试前提:durationOff 是扣分项")
	}
	if got := pickLyricCandidate([]scoredLyricCandidateResult{netease, offLrc}); got == nil || got.Source != "netease" {
		t.Fatalf("文件自带的带扣分项(时长对不上)不优先, got %+v", got)
	}
	if got := pickLyricCandidate([]scoredLyricCandidateResult{netease, plainLrc}); got == nil || got.Source != "netease" {
		t.Fatalf("只有纯文本的不顶掉带时间的, got %+v", got)
	}
	if earlyLyricsVerdict([]scoredLyricCandidateResult{lrc}, &lrc, func(string) bool { return false }, false, 0) != earlyLyricsTrust {
		t.Error("打开时文件自带的那份不用等别的源回话就先上屏")
	}
	if earlyLyricsVerdict([]scoredLyricCandidateResult{offLrc}, &offLrc, func(string) bool { return false }, false, 0) == earlyLyricsTrust {
		t.Error("文件自带的带扣分项(给别的版本的)不直接先上屏")
	}

	withSmartPrefer(t, false)
	if got := pickLyricCandidate([]scoredLyricCandidateResult{netease, lrc}); got == nil || got.Source != "netease" {
		t.Fatalf("关着照分数挑, got %+v", got)
	}
}

// 自动解析按聚合定显示哪份(06-engine-integration.md):打开「优先用歌曲文件自带的歌词」时文件自带的干净那份原样用、不聚合
// (lyrics_aggregation 不写);关着时它只是一个普通候选,按固定优先级排在各联网源后面,正文取网易云。原来这里钉的是「顺序优先」
// 的名次表(priorityRank),随那项设置一起退役。
func TestAutoLyricsLocalFilePreference(t *testing.T) {
	file := aggTestLRC(0, "amber birch cedar", "dune elm fern", "grove heath iris", "juniper kelp larch")
	online := aggTestLRC(0, "amber birch cedar", "dune elm fern", "grove heath iris", "juniper kelp larch")
	lrc := scoredLyricCandidateResult{Source: localFileLyricsSource, Score: 672, Lyrics: file,
		ScoreTerms: []scoreTerm{{Kind: scoreTermNativeSource, Points: 250}}}
	netease := scoredLyricCandidateResult{Source: "netease", Score: 1139, Lyrics: online}

	withSmartPrefer(t, true)
	al := autoLyricsFor("A", "Song", "Album", 60, []scoredLyricCandidateResult{netease, lrc}, "")
	if al == nil || al.pick.Source != localFileLyricsSource || al.agg != nil || al.pick.Lyrics != file || al.pick.Score != 0 {
		t.Fatalf("打开时文件自带的原样用、不聚合、不留分数: %+v", al)
	}
	withSmartPrefer(t, false)
	al = autoLyricsFor("A", "Song", "Album", 60, []scoredLyricCandidateResult{netease, lrc}, "")
	if al == nil || al.pick.Source != "netease" || al.agg == nil {
		t.Fatalf("关着时照聚合,正文取优先级更高的网易云: %+v", al)
	}
}

// 打开时:升级重试和重评都换成文件自带的;现存的是文件自带的、这一轮没读到文件时不换走。判的是自动解析现在用的
// autoLyricsUpgradeApplies / autoLyricsKeeps(不比分数),「文件自带优先」那条照旧先拍板。
func TestPreferLocalFileUpgradeAndRescore(t *testing.T) {
	onlineBody := aggTestLRC(1000, "山水木火", "金土日月", "风云雷电", "春夏秋冬")
	fileBody := aggTestLRC(1000, "东南西北", "上下左右", "前后里外", "天地人和")
	online := enrichEntry{Lyrics: bt(onlineBody), LyricsSource: "netease"}
	local := enrichEntry{Lyrics: bt(fileBody), LyricsSource: localFileLyricsSource}
	lrc := scoredLyricCandidateResult{Source: localFileLyricsSource, Score: 672, Lyrics: fileBody}
	netease := scoredLyricCandidateResult{Source: "netease", Score: 1139, Lyrics: onlineBody}

	withSmartPrefer(t, true)
	pickFile := autoLyricsFor("A", "Song", "Album", 60, []scoredLyricCandidateResult{netease, lrc}, "")
	pickOnline := autoLyricsFor("A", "Song", "Album", 60, []scoredLyricCandidateResult{netease}, "")
	if pickFile == nil || pickFile.pick.Source != localFileLyricsSource || pickOnline == nil || pickOnline.pick.Source != "netease" {
		t.Fatalf("测试前提: file=%+v online=%+v", pickFile, pickOnline)
	}
	if !autoLyricsUpgradeApplies(online, "A|Song|Album", []scoredLyricCandidateResult{netease, lrc}, pickFile, 0) {
		t.Error("打开时升级重试换成文件自带的")
	}
	if autoLyricsUpgradeApplies(local, "A|Song|Album", []scoredLyricCandidateResult{netease}, pickOnline, 0) {
		t.Error("现存的是文件自带的、这一轮没读到文件时不换走")
	}
	if autoLyricsKeeps(online, pickFile, false, false) {
		t.Error("打开时重评不留网上那份")
	}
	if !autoLyricsKeeps(local, pickOnline, false, false) {
		t.Error("打开时重评留住文件自带的")
	}
	if _, decided := preferLocalFileUpgradeVerdict(local, &netease, 0, true); decided {
		t.Error("手动重新匹配不替它拍板,照原来的规则")
	}
	shortCut := local
	shortCut.ResolvedDurationSecs, shortCut.DurationSecs = 240, 330
	if _, decided := preferLocalFileUpgradeVerdict(shortCut, &netease, 330, false); decided {
		t.Error("现存那份是给短一版选的、现在放的是加长版:不替它拍板")
	}
	if !localFileLyricsWorthRecheck(enrichEntry{LyricsSource: "netease", LyricsSourcesSeen: []string{localFileLyricsSource}},
		"com.foobar2000.mac", false, true, true) {
		t.Error("打开时见过文件自带的、现存却不是它:再来一次")
	}

	withSmartPrefer(t, false)
	if _, decided := preferLocalFileUpgradeVerdict(online, &lrc, 0, false); decided {
		t.Error("关着时不插手,照原来的分数规则")
	}
	if localFileLyricsWorthRecheck(enrichEntry{LyricsSource: "netease", LyricsSourcesSeen: []string{localFileLyricsSource}},
		"com.foobar2000.mac", false, true, true) {
		t.Error("关着时见过就不再来")
	}
}

// 各源都还没回话、文件自带的那份带扣分项(给别的版本的)时,不先上屏。原来是「顺序优先」下的用例,设置退役后照旧成立。
func TestEarlyLyricsWaitsOnPenalizedLocalFile(t *testing.T) {
	withPriorityOrder(t, "qq", "netease")
	offLrc := scoredLyricCandidateResult{Source: localFileLyricsSource, Score: 1,
		ScoreTerms: []scoreTerm{{Kind: "durationOff", Points: -500}, {Kind: scoreTermNativeSource, Points: 250}}}
	scored := []scoredLyricCandidateResult{offLrc}
	picked := pickLyricCandidate(scored)
	if picked == nil || picked.Source != localFileLyricsSource {
		t.Fatalf("测试前提:找不到干净候选时退回文件自带的那份, got %+v", picked)
	}
	if got := earlyLyricsVerdict(scored, picked, func(string) bool { return false }, false, 0); got != earlyLyricsWait {
		t.Errorf("带扣分项的文件自带歌词要等别的源回话, got %q", got)
	}
}
