package lyricsagg

import (
	"strings"
	"testing"
)

// 译文行数对不上的补齐、逗号规范化(translation.go)。正文是合成的假词,译文是合成的短语,不放任何真实歌词。

func TestSplitTranslation(t *testing.T) {
	cases := []struct {
		text    string
		n       int
		weights []int
		want    []string
	}{
		{"甲乙，丙丁", 2, nil, []string{"甲乙", "丙丁"}},                                    // 一个逗号、一个空行
		{"甲，乙，丙", 3, nil, []string{"甲", "乙", "丙"}},                                 // 两个逗号、两个空行
		{"甲，乙，丙", 2, nil, []string{"甲，乙", "丙"}},                                    // 从后往前:上一行留前面剩下的
		{"甲，乙", 3, nil, []string{"甲", "甲", "乙"}},                                   // 逗号不够:分不到的复制上一行留下的那段
		{"甲乙丙", 2, nil, []string{"甲乙丙", "甲乙丙"}},                                    // 没有逗号:整句复制
		{"rain falls, light fades", 2, nil, []string{"rain falls", "light fades"}}, // 英文逗号
		{"甲﹐乙", 2, nil, []string{"甲", "乙"}},                                        // 全角小逗号
		{"甲、乙、丙", 2, nil, []string{"甲、乙、丙", "甲、乙、丙"}},                              // 顿号不算逗号
		{"甲乙，", 2, nil, []string{"甲乙", "甲乙"}},                                      // 句尾的逗号不算一段
		{"a，bb，cccc", 2, []int{6, 1}, []string{"a，bb", "cccc"}},                    // 按原文字数比例挑切口
		{"a，bb，cccc", 2, []int{1, 6}, []string{"a", "bb，cccc"}},
	}
	for _, c := range cases {
		got := SplitTranslation(c.text, c.n, c.weights)
		if strings.Join(got, "|") != strings.Join(c.want, "|") {
			t.Errorf("SplitTranslation(%q, %d, %v) = %q, want %q", c.text, c.n, c.weights, got, c.want)
		}
	}
}

func TestFillTranslationGaps(t *testing.T) {
	lines := []string{"amber birch", "cedar dune", "elm fern", "grove heath", "iris juniper", "kelp larch", "maple nettle"}
	run := func(tr ...string) string { return strings.Join(FillTranslationGaps(lines, tr), "|") }
	if got := run("一", "二甲，二乙", "", "四", "五", "六", "七"); got != "一|二甲|二乙|四|五|六|七" {
		t.Errorf("一个逗号一个空行: %s", got)
	}
	if got := run("一", "二，三，四", "", "", "五", "六", "七"); got != "一|二|三|四|五|六|七" {
		t.Errorf("两个逗号两个空行: %s", got)
	}
	if got := run("一", "二，四", "", "", "五", "六", "七"); got != "一|二|二|四|五|六|七" {
		t.Errorf("逗号不够: %s", got)
	}
	if got := run("一", "二三", "", "四", "五", "六", "七"); got != "一|二三|二三|四|五|六|七" {
		t.Errorf("没有逗号整句复制: %s", got)
	}
	if got := run("一", "", "", "", "", "六", "七"); got != "一|||||六|七" {
		t.Errorf("覆盖不到 2/3:不补: %s", got)
	}
	if got := run("", "", "", "", "", "", ""); got != "||||||" {
		t.Errorf("整首没有译文:不补: %s", got)
	}
	// 空行前一行没有译文、整行括号、没有字母、署名、间奏标注的行都不补。
	other := []string{"amber birch", "cedar dune", "(oh oh)", "• • •", "作词：某某", "（间奏）", "grove heath", "iris juniper", "kelp larch", "maple nettle"}
	got := FillTranslationGaps(other, []string{"一", "二，三", "", "", "", "", "四", "五", "六", "七"})
	if strings.Join(got, "|") != "一|二，三|||||四|五|六|七" {
		t.Errorf("不该补的行: %q", got)
	}
	// 连着空了四行(整段没译):不补。
	long := []string{"a1 b1", "a2 b2", "a3 b3", "a4 b4", "a5 b5", "a6 b6", "a7 b7", "a8 b8", "a9 b9", "a10 b10", "a11 b11", "a12 b12", "a13 b13", "a14 b14"}
	tr := []string{"一", "二", "三", "四", "五", "六，七", "", "", "", "", "八", "九", "十", "十一"}
	if got := FillTranslationGaps(long, tr); got[6] != "" || got[5] != "六，七" {
		t.Errorf("连着空四行不补: %q", got)
	}
}

func TestNormalizeTranslationCommas(t *testing.T) {
	cases := map[string]string{
		"你好，世界":          "你好 世界",
		"hello, world":   "hello world",
		"hello , world":  "hello world",
		"你好，":            "你好",
		"，你好":            "你好",
		"甲，，乙":           "甲 乙",
		"a ﹐ b":          "a b",
		"甲、乙 丙":          "甲、乙 丙",
		"  前后有空白  ":      "前后有空白",
		"no commas here": "no commas here",
		"，":              "",
	}
	for in, want := range cases {
		if got := NormalizeTranslationCommas(in); got != want {
			t.Errorf("NormalizeTranslationCommas(%q) = %q, want %q", in, got, want)
		}
	}
}

// 聚合第 11 步:两行原文对来源的一行(2:1)按逗号拆、没有逗号两行都挂;来源的译文行数少的补空行;所有译文的逗号换成空格。
func TestAggregateTranslationLineCounts(t *testing.T) {
	tr := func(lines ...TimedText) []TextTrack { return []TextTrack{{Lang: "zh-Hans", Lines: lines}} }
	apple := Candidate{Source: "applemusic", Lines: []Line{
		{Start: 1000, Text: "amber birch cedar"}, {Start: 5000, Text: "dune elm"}, {Start: 7000, Text: "fern grove"},
		{Start: 9000, Text: "heath iris juniper"}, {Start: 13000, Text: "kelp larch"}, {Start: 15000, Text: "maple nettle"},
		{Start: 17000, Text: "oak pine quince"}}}
	ne := Candidate{Source: "netease", Lines: []Line{
		{Start: 1000, Text: "amber birch cedar"}, {Start: 5000, Text: "dune elm fern grove"}, {Start: 9000, Text: "heath iris juniper"},
		{Start: 13000, Text: "kelp larch maple nettle"}, {Start: 17000, Text: "oak pine quince"}},
		Trans: tr(TimedText{Start: 1000, Text: "甲甲，乙乙"}, TimedText{Start: 5000, Text: "丙丙丙，丁丁丁"}, TimedText{Start: 9000, Text: "戊戊"},
			TimedText{Start: 13000, Text: "己己己己"}, TimedText{Start: 17000, Text: "庚，辛，壬"})}
	doc, err := Aggregate(Track{DurationMs: 60000}, []Candidate{apple, ne}, opts())
	if err != nil {
		t.Fatal(err)
	}
	var got []string
	for _, l := range doc.Lines {
		got = append(got, l.Translation)
	}
	want := []string{"甲甲 乙乙", "丙丙丙", "丁丁丁", "戊戊", "己己己己", "己己己己", "庚 辛 壬"}
	if doc.TranslationSource != "netease" || strings.Join(got, "|") != strings.Join(want, "|") {
		t.Fatalf("译文: %s %q", doc.TranslationSource, got)
	}
	// 来源自己的行跟正文一一对上,但译文少一行(把两句写成了一句):补空行。
	qq := Candidate{Source: "qq", Lines: []Line{
		{Start: 1000, Text: "amber birch"}, {Start: 4000, Text: "cedar dune"}, {Start: 7000, Text: "elm fern"},
		{Start: 10000, Text: "grove heath"}, {Start: 13000, Text: "iris juniper"}, {Start: 16000, Text: "kelp larch"}},
		Trans: tr(TimedText{Start: 1000, Text: "一"}, TimedText{Start: 4000, Text: "二甲，二乙"}, TimedText{Start: 10000, Text: "四"},
			TimedText{Start: 13000, Text: "五"}, TimedText{Start: 16000, Text: "六"})}
	base := Candidate{Source: "applemusic", Lines: append([]Line(nil), qq.Lines...)}
	doc, err = Aggregate(Track{DurationMs: 60000}, []Candidate{base, qq}, opts())
	if err != nil {
		t.Fatal(err)
	}
	got = got[:0]
	for _, l := range doc.Lines {
		got = append(got, l.Translation)
	}
	if strings.Join(got, "|") != "一|二甲|二乙|四|五|六" {
		t.Errorf("译文行数少:补空行: %q", got)
	}
	// 译文行数跟正文一样多(只是这一行没挂上):不补。
	qq3 := qq
	qq3.Trans = tr(TimedText{Start: 1000, Text: "一"}, TimedText{Start: 4000, Text: "二"}, TimedText{Start: 9000, Text: "三"},
		TimedText{Start: 10000, Text: "四"}, TimedText{Start: 13000, Text: "五"}, TimedText{Start: 16000, Text: "六"})
	qq3.Trans[0].Lines[2].Start = 30000 // 离哪一行都远:挂不上
	doc, err = Aggregate(Track{DurationMs: 60000}, []Candidate{base, qq3}, opts())
	if err != nil {
		t.Fatal(err)
	}
	if doc.Lines[2].Translation != "" {
		t.Errorf("译文行数没少:不补: %q", doc.Lines[2].Translation)
	}
	// 时间戳偏了 1.5 秒、前后次序对得上的:照样挂上(按时间单调地挂,不是只找 ±0.7 秒内最近的)。
	qq3.Trans[0].Lines[2].Start = 8500
	doc, err = Aggregate(Track{DurationMs: 60000}, []Candidate{base, qq3}, opts())
	if err != nil {
		t.Fatal(err)
	}
	if doc.Lines[2].Translation != "三" {
		t.Errorf("偏了 1.5 秒的译文行: %q", doc.Lines[2].Translation)
	}
}
