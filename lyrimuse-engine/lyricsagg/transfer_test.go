package lyricsagg

import (
	"fmt"
	"strings"
	"testing"
)

// 译文对行(24-translation-alignment.md):挂行、按词分到基准行、切口、语气词行、行对齐不并不相干的邻行、重复句过滤、提示偏移、
// 挑译文来源。正文是合成的假词,译文是合成的短语,不放任何真实歌词。

func TestTranslationCuts(t *testing.T) {
	cases := []struct {
		text string
		want []string // 按切口切开的几段
	}{
		{"甲甲 乙乙", []string{"甲甲", "乙乙"}},                      // 中文短语之间的空格
		{"かなかな ひらがな", []string{"かなかな", "ひらがな"}},              // 假名之间的空格
		{"甲甲，乙乙；丙丙", []string{"甲甲", "乙乙", "丙丙"}},             // 逗号、分号
		{"甲甲？乙乙", []string{"甲甲？", "乙乙"}},                     // 句中的问号留在左边
		{"甲、乙、丙", []string{"甲、乙、丙"}},                         // 顿号不算
		{"amber birch cedar", []string{"amber birch cedar"}}, // 拉丁字母之间是词间空格
		{"하나 둘 셋", []string{"하나 둘 셋"}},                       // 韩文之间也是词间空格
		{"甲甲 baby", []string{"甲甲 baby"}},                     // 一边是拉丁字母:不算
		{"甲甲，", []string{"甲甲，"}},                             // 句尾的逗号:右边没有字
		{"，甲甲", []string{"，甲甲"}},                             // 句首的逗号:左边没有字
	}
	for _, c := range cases {
		cuts := translationCuts(c.text)
		var got []string
		from := 0
		for _, k := range cuts {
			got = append(got, c.text[from:k.left])
			from = k.right
		}
		got = append(got, c.text[from:])
		if strings.Join(got, "|") != strings.Join(c.want, "|") {
			t.Errorf("translationCuts(%q) = %q, want %q", c.text, got, c.want)
		}
	}
}

func TestSplitTranslationSharesTolerance(t *testing.T) {
	// 干净的拆法(几行都是这一句拆出来的):有切口就切,挑最近的,哪怕比例差得多。
	if got := SplitTranslationShares("甲 乙乙乙乙乙乙乙", []float64{0.5, 0.5}, true); strings.Join(got, "|") != "甲|乙乙乙乙乙乙乙" {
		t.Errorf("干净的拆法照切: %q", got)
	}
	// 没有切口:干净的每行整句,不干净的整句给占得多的那一行。
	if got := SplitTranslationShares("甲乙丙", []float64{0.4, 0.6}, true); strings.Join(got, "|") != "甲乙丙|甲乙丙" {
		t.Errorf("干净、没有切口: %q", got)
	}
	if got := SplitTranslationShares("甲乙丙", []float64{0.4, 0.6}, false); strings.Join(got, "|") != "|甲乙丙" {
		t.Errorf("不干净、没有切口: %q", got)
	}
	// 不干净的拆法:切口跟比例差 0.2 以内才切。
	if got := SplitTranslationShares("甲甲 乙乙乙", []float64{0.45, 0.55}, false); strings.Join(got, "|") != "甲甲|乙乙乙" {
		t.Errorf("不干净、切口对得上: %q", got)
	}
	if got := SplitTranslationShares("甲 乙乙乙乙乙乙乙", []float64{0.6, 0.4}, false); strings.Join(got, "|") != "甲 乙乙乙乙乙乙乙|" {
		t.Errorf("不干净、切口对不上:整句给占得多的: %q", got)
	}
	// 三行。
	if got := SplitTranslationShares("甲甲，乙乙，丙丙", []float64{0.3, 0.4, 0.3}, true); strings.Join(got, "|") != "甲甲|乙乙|丙丙" {
		t.Errorf("三行: %q", got)
	}
}

// 差不多远的两个切口:取断得更重的(问号比空格重);空格近得多时还是取空格。
func TestSplitTranslationPrefersStrongerCut(t *testing.T) {
	if got := SplitTranslationShares("甲甲甲甲？乙 丙丙丙丙丙", []float64{0.47, 0.53}, true); strings.Join(got, "|") != "甲甲甲甲？|乙 丙丙丙丙丙" {
		t.Errorf("问号和空格差不多远: %q", got)
	}
	if got := SplitTranslationShares("甲甲甲？乙乙乙 丙丙丙丙", []float64{0.62, 0.38}, true); strings.Join(got, "|") != "甲甲甲？乙乙乙|丙丙丙丙" {
		t.Errorf("空格近得多: %q", got)
	}
}

func TestSplitTranslationCJKSpace(t *testing.T) {
	if got := SplitTranslation("甲甲 乙乙", 2, nil); strings.Join(got, "|") != "甲甲|乙乙" {
		t.Errorf("中文短语之间的空格当逗号: %q", got)
	}
	if got := SplitTranslation("amber birch", 2, nil); strings.Join(got, "|") != "amber birch|amber birch" {
		t.Errorf("英文的空格不切: %q", got)
	}
	// 按原文字数比例挑切口(三行)。
	if got := SplitTranslation("甲，乙乙，丙丙丙", 3, []int{1, 2, 3}); strings.Join(got, "|") != "甲|乙乙|丙丙丙" {
		t.Errorf("三行按比例: %q", got)
	}
}

func TestIsInterjectionLine(t *testing.T) {
	for text, want := range map[string]bool{
		"Oh, whoa": true, "Ooh, yeah": true, "La la la": true, "Lalala": true, "Na-na-na": true, "Mmm": true,
		"Woah oh oh": true, "Hey, hey!": true, "Ahh": true, "Hah": true, "Ah, hoo": true, "Mhmm": true, "Uh-huh": true, "Yuh": true,
		"Oh my love": false, "No, no, no": false, "Baby": false, "amber": false, "甲乙": false, "": false,
	} {
		if got := isInterjectionLine(text); got != want {
			t.Errorf("isInterjectionLine(%q) = %v, want %v", text, got, want)
		}
	}
}

// 来源的译文行数比原文少,但空着的那一行只有语气词:不拿上一行的译文去补(来源本来就不译这种行)。
func TestFillTranslationGapsSkipsInterjections(t *testing.T) {
	lines := []string{"amber birch", "cedar dune elm", "Oh, whoa", "fern grove", "heath iris"}
	tr := []string{"一", "二甲 二乙", "", "三", "四"}
	got := FillOwnTranslationGaps(lines, tr, 4)
	if strings.Join(got, "|") != "一|二甲 二乙||三|四" {
		t.Errorf("语气词行不补: %q", got)
	}
	lines[2] = "Hah"
	if got = FillOwnTranslationGaps(lines, tr, 4); strings.Join(got, "|") != "一|二甲 二乙||三|四" {
		t.Errorf("衬词行不补: %q", got)
	}
	// 同样的结构、空着的是一句正经词:按切口补(按两行原文字数挑切口)。
	lines[2] = "kelp larch"
	got = FillOwnTranslationGaps(lines, tr, 4)
	if strings.Join(got, "|") != "一|二甲|二乙|三|四" {
		t.Errorf("正经词行照补: %q", got)
	}
}

func TestTransferTranslation(t *testing.T) {
	run := func(base, src, tr []string) string {
		return strings.Join(TransferTranslation(base, src, tr, Normalizer{}, TranslationLineTakes), "|")
	}
	// 一模一样的分行。
	if got := run([]string{"amber birch", "cedar dune"}, []string{"amber birch", "cedar dune"}, []string{"一", "二"}); got != "一|二" {
		t.Errorf("一对一: %s", got)
	}
	// 来源一句拆成基准两行,译文中间有空格:切开。
	if got := run([]string{"amber birch", "cedar dune elm"}, []string{"amber birch, cedar dune elm"}, []string{"甲甲 乙乙乙"}); got != "甲甲|乙乙乙" {
		t.Errorf("一句拆两行、按空格切: %s", got)
	}
	// 没有切口:两行都挂整句(06 章 §12)。
	if got := run([]string{"amber birch", "cedar dune"}, []string{"amber birch cedar dune"}, []string{"甲乙丙"}); got != "甲乙丙|甲乙丙" {
		t.Errorf("一句拆两行、没有切口: %s", got)
	}
	// 来源两句并成基准一行:接起来。
	if got := run([]string{"amber birch cedar dune"}, []string{"amber birch", "cedar dune"}, []string{"甲", "乙"}); got != "甲 乙" {
		t.Errorf("两句并一行: %s", got)
	}
	// 分行错开:来源「A B」「C」,基准「A」「B C」。第一句的译文按切口拆,后半段接到基准第二行前面。
	got := run([]string{"amber birch cedar", "dune elm fern grove heath"},
		[]string{"amber birch cedar dune elm", "fern grove heath"}, []string{"甲甲甲 乙乙", "丙丙丙"})
	if got != "甲甲甲|乙乙 丙丙丙" {
		t.Errorf("分行错开: %s", got)
	}
	// 基准多一行回声(只占来源那一句的一小部分):回声行不分,整句给前一行。
	if got := run([]string{"amber birch cedar dune elm fern", "fern"}, []string{"amber birch cedar dune elm fern"}, []string{"甲甲 乙乙"}); got != "甲甲 乙乙|" {
		t.Errorf("回声行: %s", got)
	}
	// 基准的一行分到来源一句开头的一个词(少于这一句的四分之一):不分。
	if got := run([]string{"amber birch cedar baby", "baby dune elm fern grove"}, []string{"amber birch cedar", "baby baby dune elm fern grove"},
		[]string{"一", "宝贝 宝贝 二二二"}); got != "一|宝贝 宝贝 二二二" {
		t.Errorf("一个词的零头: %s", got)
	}
	// 一句开头的称呼单独成行(不到这一句的四分之一,但这一行就是这一句拆出来的),译文的切口跟比例对得上:称呼归称呼那一行。
	if got := run([]string{"Hey, amber", "birch cedar dune elm fern grove"}, []string{"Hey amber! Birch cedar dune elm fern grove"},
		[]string{"嘿 甲！乙乙乙乙乙乙乙乙"}); got != "嘿 甲！|乙乙乙乙乙乙乙乙" {
		t.Errorf("称呼单独成行: %s", got)
	}
	// 一句结尾的两个词单独成行,译文没有切口 / 切口跟比例对不上:两行都挂整句(06 章 §12)。
	if got := run([]string{"amber birch cedar dune elm fern grove", "heath iris"}, []string{"amber birch cedar dune elm fern grove heath iris"},
		[]string{"甲甲甲甲甲甲"}); got != "甲甲甲甲甲甲|甲甲甲甲甲甲" {
		t.Errorf("零头、没有切口: %s", got)
	}
	if got := run([]string{"amber birch cedar dune elm fern grove", "heath iris"}, []string{"amber birch cedar dune elm fern grove heath iris"},
		[]string{"甲 乙乙乙乙乙乙乙"}); got != "甲 乙乙乙乙乙乙乙|甲 乙乙乙乙乙乙乙" {
		t.Errorf("零头、切口对不上: %s", got)
	}
	// 来源把回声写在同一行的括号里、基准单独一行:回声行重复的是上一行结尾的词,不分。
	if got := run([]string{"amber birch cedar dune elm fern", "Fern"}, []string{"amber birch cedar dune elm fern (fern)"},
		[]string{"甲甲 乙乙"}); got != "甲甲 乙乙|" {
		t.Errorf("括号里的回声: %s", got)
	}
	// 句尾的语气词单独成行:不分。
	if got := run([]string{"amber birch cedar dune elm fern grove", "Oh, yeah"}, []string{"amber birch cedar dune elm fern grove, oh yeah"},
		[]string{"甲甲甲甲"}); got != "甲甲甲甲|" {
		t.Errorf("句尾的语气词: %s", got)
	}
	// 拼写只差空格(barroom / bar room)也对得上。
	if got := run([]string{"amber birchwood cedar"}, []string{"amber birch", "wood cedar"}, []string{"甲", "乙"}); got != "甲 乙" {
		t.Errorf("连写的词: %s", got)
	}
	// 来源有一句基准里没有(别的版本多唱的一句):它的译文不用。
	if got := run([]string{"amber birch", "cedar dune"}, []string{"amber birch", "kelp larch maple", "cedar dune"}, []string{"一", "多", "二"}); got != "一|二" {
		t.Errorf("基准里没有的一句: %s", got)
	}
	// 整行括号的基准行:来源有对得上它的一句才分到(结尾一问一答写在括号里的那半句)。
	if got := run([]string{"amber birch cedar", "(dune elm)"}, []string{"amber birch cedar", "dune elm"}, []string{"一", "二"}); got != "一|二" {
		t.Errorf("整行括号: %s", got)
	}
	// 间奏标注的行不分。
	if got := run([]string{"amber birch", "Interlude"}, []string{"amber birch", "Interlude"}, []string{"一", "间奏"}); got != "一|" {
		t.Errorf("间奏标注: %s", got)
	}
	// 中文正文按字对(繁简靠 T2S)。
	gotZH := TransferTranslation([]string{"這個時候", "我們"}, []string{"这个时候我们"}, []string{"at this time, we"},
		Normalizer{T2S: testT2S, Chinese: true}, TranslationLineTakes)
	if strings.Join(gotZH, "|") != "at this time|we" {
		t.Errorf("中文按字: %q", gotZH)
	}
}

func TestAttachByTime(t *testing.T) {
	lines := []Line{{Start: 0}, {Start: 3000}, {Start: 6000}, {Start: 9000}, {Start: 12000}}
	tr := []TimedText{{Start: 300, Text: "一"}, {Start: 2400, Text: "二"}, {Start: 7200, Text: "三"}, {Start: 8900, Text: "四"}, {Start: 12100, Text: "五"}}
	got := attachByTime(lines, tr)
	var parts []string
	for i := range lines {
		parts = append(parts, got[i].Text)
	}
	// 「三」离第 2 行 1.2 秒、离第 3 行 1.7 秒,第 3 行留给「四」:按先后单调地挂,不会挂到别处、也不会丢。
	if strings.Join(parts, "|") != "一|二|三|四|五" {
		t.Errorf("单调挂行: %q", parts)
	}
	// 同一时刻两条、对面只有一行:拼成一条。
	got = attachByTime([]Line{{Start: 0}, {Start: 4000}}, []TimedText{{Start: 0, Text: "甲"}, {Start: 10, Text: "乙"}, {Start: 4000, Text: "丙"}})
	if got[0].Text != "甲 乙" || got[1].Text != "丙" {
		t.Errorf("同一时刻两条: %+v", got)
	}
	// 同一时刻两条、对面也有两行:各配各的。
	got = attachByTime([]Line{{Start: 0}, {Start: 0}}, []TimedText{{Start: 0, Text: "甲"}, {Start: 0, Text: "乙"}})
	if got[0].Text != "甲" || got[1].Text != "乙" {
		t.Errorf("同一时刻两行: %+v", got)
	}
	// 离哪一行都超过 3 秒:不挂。
	got = attachByTime([]Line{{Start: 0}, {Start: 4000}}, []TimedText{{Start: 0, Text: "甲"}, {Start: 20000, Text: "乙"}})
	if len(got) != 1 || got[0].Text != "甲" {
		t.Errorf("太远不挂: %+v", got)
	}
}

// 副轨不是照这一份行写的(另一个版本的时间轴):时间差忽前忽后一秒多,整条不挂;整体偏几百毫秒的照挂。
func TestAttachByTimeRejectsForeignTimeline(t *testing.T) {
	var lines []Line
	var foreign, shifted []TimedText
	wobble := []int{1400, -1300, 1500, -1400, 1300, -1500, 1400, -1300, 1500, -1400}
	for i, d := range wobble {
		at := 5000 + i*4000
		lines = append(lines, Line{Start: at})
		foreign = append(foreign, TimedText{Start: at + d, Text: fmt.Sprintf("译%d", i)})
		shifted = append(shifted, TimedText{Start: at + 700, Text: fmt.Sprintf("译%d", i)})
	}
	if got := attachByTime(lines, foreign); len(got) != 0 {
		t.Errorf("另一条时间轴上的副轨不该挂: %d 行", len(got))
	}
	got := attachByTime(lines, shifted)
	for i := range lines {
		if got[i].Text != fmt.Sprintf("译%d", i) {
			t.Errorf("整体偏 0.7 秒: 第 %d 行 %q", i, got[i].Text)
		}
	}
	// 行数太少(不到 8 条)不判。
	if got := attachByTime(lines[:5], foreign[:5]); len(got) != 5 {
		t.Errorf("行数少的不判: %d 行", len(got))
	}
}

// 逐字行的行首跟逐行歌词差一两秒,译文照逐行歌词的时间戳写:挂到时间戳对得上的 Grid 上,再按正文对到逐字行。
func TestTrackSourcePrefersMatchingGrid(t *testing.T) {
	texts := []string{"amber birch", "cedar dune", "elm fern", "grove heath", "iris juniper"}
	var lines, grid []Line
	var trl []TimedText
	jitter := []int{300, -1000, 600, 1500, -400}
	for i, s := range texts {
		lrc := 1000 + i*3000
		grid = append(grid, Line{Start: lrc, Text: s})
		lines = append(lines, Line{Start: lrc + jitter[i], Text: s, Syl: []Syllable{{Start: lrc + jitter[i], End: lrc + jitter[i] + 1000, Text: s}}})
		trl = append(trl, TimedText{Start: lrc, Text: fmt.Sprintf("译%d", i)})
	}
	c := Candidate{Source: "netease", Lines: lines, Grid: grid, Trans: []TextTrack{{Lang: "zh", Lines: trl}}}
	src, own, onGrid := trackSource(c, c.Trans[0])
	if !onGrid || len(src) != len(grid) || len(own) != 5 {
		t.Fatalf("应挂在 Grid 上: onGrid=%v own=%d", onGrid, len(own))
	}
	att := attachTrack(c, c.Trans[0])
	for i := range texts {
		if att[i].Text != fmt.Sprintf("译%d", i) {
			t.Errorf("第 %d 行: %q", i, att[i].Text)
		}
	}
	// 副轨照逐字行的时间戳写的:挂在 Lines 上。
	for i := range trl {
		trl[i].Start = lines[i].Start
	}
	if _, _, onGrid := trackSource(c, TextTrack{Lines: trl}); onGrid {
		t.Error("时间戳对得上 Lines 时用 Lines")
	}
}

// 聚合端到端:网易云这种逐字行跟逐行歌词时间戳不一样的来源,译文一行不丢、不串。
func TestAggregateTranslationOnGrid(t *testing.T) {
	texts := []string{"amber birch cedar", "dune elm", "fern grove heath", "iris juniper", "kelp larch maple", "nettle oak", "pine quince rowan", "sage teak"}
	// 逐字行的行首跟逐行歌词差 2~3 秒(超过按时间挂行能容的出入):只有挂到 Grid 上才一行不丢。
	jitter := []int{0, 2600, -2400, 2200, 2800, -2500, 2300, -2700}
	var apple, lines, grid []Line
	var trl []TimedText
	for i, s := range texts {
		at := 3000 + i*7000
		apple = append(apple, Line{Start: at, Text: s})
		grid = append(grid, Line{Start: at + 40, Text: s})
		y := at + 40 + jitter[i]
		lines = append(lines, Line{Start: y, Text: s, Syl: []Syllable{{Start: y, End: y + 1500, Text: s}}})
		trl = append(trl, TimedText{Start: at + 40, Text: fmt.Sprintf("第%d句", i)})
	}
	ne := Candidate{Source: "netease", Lines: lines, Grid: grid, Trans: []TextTrack{{Lang: "zh", Lines: trl}}}
	doc, err := Aggregate(Track{DurationMs: 70000}, []Candidate{{Source: "applemusic", Lines: apple}, ne}, opts())
	if err != nil {
		t.Fatal(err)
	}
	for i, l := range doc.Lines {
		if l.Translation != fmt.Sprintf("第%d句", i) {
			t.Errorf("第 %d 行译文 %q", i, l.Translation)
		}
	}
}

// 译文轨里只有符号的行(「♪」)不是译文:那一行不挂。
func TestAggregateTranslationSkipsSymbolOnlyLines(t *testing.T) {
	texts := []string{"amber birch cedar", "dune elm", "fern grove heath", "iris juniper", "kelp larch maple", "nettle oak"}
	var apple, lines []Line
	var trl []TimedText
	for i, s := range texts {
		at := 3000 + i*5000
		apple = append(apple, Line{Start: at, Text: s})
		lines = append(lines, Line{Start: at, Text: s})
		trl = append(trl, TimedText{Start: at, Text: fmt.Sprintf("第%d句", i)})
	}
	trl[5].Text = "♪"
	ne := Candidate{Source: "netease", Lines: lines, Trans: []TextTrack{{Lang: "zh", Lines: trl}}}
	doc, err := Aggregate(Track{DurationMs: 40000}, []Candidate{{Source: "applemusic", Lines: apple}, ne}, opts())
	if err != nil {
		t.Fatal(err)
	}
	if doc.Lines[4].Translation != "第4句" || doc.Lines[5].Translation != "" {
		t.Errorf("只有符号的译文行: %q %q", doc.Lines[4].Translation, doc.Lines[5].Translation)
	}
}

// 行对齐:一对本来就对得上的 1:1 不该把下一行不相干的邻行并进来(2:1 按 1.6 倍计分会吃掉 1:1),后面也不跟着串行。
func TestAlignLinesDoesNotAbsorbUnrelatedLine(t *testing.T) {
	norm := Normalizer{}
	rs := func(ss ...string) [][]rune {
		var out [][]rune
		for _, s := range ss {
			out = append(out, norm.Norm(s).R)
		}
		return out
	}
	base := rs("kelp larch maple nettle", "oak pine", "quince rowan sage teak")
	cand := rs("kelp larch maple nettle", "oak pine quince", "rowan sage teak")
	pairs := AlignLines(base, cand, nil, nil, AlignOptions{})
	got := fmt.Sprint(pairs[0].Base, pairs[0].Cand)
	if got != "[0] [0]" {
		t.Errorf("第一行应一对一: %v", pairs)
	}
	// 真该并的(两行合起来才是对面那一行)照并。
	base = rs("amber birch", "cedar dune")
	cand = rs("amber birch cedar dune")
	if pairs = AlignLines(base, cand, nil, nil, AlignOptions{}); len(pairs) != 1 || len(pairs[0].Base) != 2 {
		t.Errorf("两行并一行: %v", pairs)
	}
}

// 重复句的配对:偏移跟前后差得多,但换到另一遍并不更好(只是候选行首有一两秒的出入)时留着;换到另一遍明显更好时才丢。
func TestFilterRepeatOutliersNeedsBetterRepeat(t *testing.T) {
	norm := Normalizer{}
	base := [][]rune{norm.Norm("amber").R, norm.Norm("birch cedar").R, norm.Norm("dune elm").R, norm.Norm("fern").R, norm.Norm("birch cedar").R, norm.Norm("grove").R}
	baseStarts := []int{0, 4000, 8000, 12000, 16000, 20000}
	cand := base
	pair := func(b, c int) LinePair { return LinePair{Base: []int{b}, Cand: []int{c}, Sim: 1} }
	pairs := []LinePair{pair(0, 0), pair(1, 1), pair(2, 2), pair(3, 3), pair(4, 4), pair(5, 5)}
	// 第 1 行候选的行首早了 1.6 秒:前后的偏移都是 0,差 1.6 秒 > 750ms,但换成第 4 行偏移差 16 秒 —— 不更好,留着。
	candStarts := []int{0, 2400, 8000, 12000, 16000, 20000}
	if got := FilterRepeatOutliers(pairs, base, cand, baseStarts, candStarts, 0); len(got) != 6 {
		t.Errorf("候选行首有出入的重复句应留着: %v", got)
	}
	// 第 4 行候选其实是第 1 遍(时间在 4 秒上):换到基准第 1 行偏移正好对上,丢掉这一对。
	candStarts = []int{0, 4000, 8000, 12000, 4100, 20000}
	got := FilterRepeatOutliers(pairs, base, cand, baseStarts, candStarts, 0)
	for _, p := range got {
		if p.Base[0] == 4 {
			t.Errorf("对错了遍的应丢掉: %v", got)
		}
	}
}

// 第二遍行对齐的提示偏移按各对取中位数:候选少了一遍副歌、第一遍把最后几行对到了后一遍上(自成一段)时,不被那一段带偏。
func TestPairsMedianOffsetIgnoresMinorityBlock(t *testing.T) {
	var base, cand [][]rune
	var bs, cs []int
	norm := Normalizer{}
	words := []string{"amber", "birch", "cedar", "dune", "elm", "fern", "grove", "heath", "iris", "juniper", "kelp", "larch"}
	for i, w := range words {
		base = append(base, norm.Norm(w).R)
		cand = append(cand, norm.Norm(w).R)
		bs = append(bs, i*4000)
		cs = append(cs, i*4000)
	}
	pairs := make([]LinePair, 0, 12)
	for i := 0; i < 8; i++ {
		pairs = append(pairs, LinePair{Base: []int{i}, Cand: []int{i}})
	}
	for i := 8; i < 12; i++ { // 最后四对偏了 18 秒
		pairs = append(pairs, LinePair{Base: []int{i}, Cand: []int{i}})
		bs[i] += 18000
	}
	if got := pairsMedianOffset(pairs, bs, cs); got != 0 {
		t.Errorf("提示偏移 = %d,想要 0", got)
	}
}

// 挑译文来源:名次靠前的那家歌词不全、分到的行比最好的那家少一成以上,用下一家。
func TestAggregateTranslationPrefersFullerSource(t *testing.T) {
	var apple, short, full []Line
	var shortTr, fullTr []TimedText
	for i := 0; i < 20; i++ {
		l := Line{Start: 2000 + i*3000, Text: fmt.Sprintf("amber birch line%c cedar", 'a'+i)}
		apple = append(apple, l)
		full = append(full, l)
		fullTr = append(fullTr, TimedText{Start: l.Start, Text: fmt.Sprintf("全%d", i)})
		if i < 14 {
			short = append(short, l)
			shortTr = append(shortTr, TimedText{Start: l.Start, Text: fmt.Sprintf("短%d", i)})
		}
	}
	cands := []Candidate{
		{Source: "applemusic", Lines: apple},
		{Source: "netease", Lines: short, Trans: []TextTrack{{Lang: "zh", Lines: shortTr}}},
		{Source: "qq", Lines: full, Trans: []TextTrack{{Lang: "zh", Lines: fullTr}}},
	}
	doc, err := Aggregate(Track{DurationMs: 70000}, cands, opts())
	if err != nil {
		t.Fatal(err)
	}
	if doc.TranslationSource != "qq" || doc.Lines[19].Translation != "全19" {
		t.Errorf("网易云只到第 14 行:应该用 QQ,得到 %s %q", doc.TranslationSource, doc.Lines[19].Translation)
	}
	// 网易云只少一行(不到一成):照名次用网易云。
	cands[1].Lines = full[:19]
	cands[1].Trans[0].Lines = append(shortTr, TimedText{Start: full[14].Start, Text: "短14"}, TimedText{Start: full[15].Start, Text: "短15"},
		TimedText{Start: full[16].Start, Text: "短16"}, TimedText{Start: full[17].Start, Text: "短17"}, TimedText{Start: full[18].Start, Text: "短18"})
	if doc, _ = Aggregate(Track{DurationMs: 70000}, cands, opts()); doc.TranslationSource != "netease" {
		t.Errorf("只少一行:照名次用网易云,得到 %s", doc.TranslationSource)
	}
}
