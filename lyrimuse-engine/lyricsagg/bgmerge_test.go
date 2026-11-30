package lyricsagg

import (
	"strings"
	"testing"
)

// 背景人声按行合并(bgmerge.go)的用例。正文、背景人声全是合成的假词,不放任何真实歌词。

// bgVocal:一段合成的背景人声,每个词 300ms。
func bgVocal(start int, text string) *Vocal {
	v := &Vocal{Start: start, Text: text}
	t := start
	words := strings.Fields(text)
	for i, w := range words {
		if i < len(words)-1 {
			w += " "
		}
		v.Syl = append(v.Syl, Syllable{Start: t, End: t + 300, Text: w})
		t += 300
	}
	v.End = t
	return v
}

// bgCands:正文基准 Apple Music(只有逐行、没有背景人声)加若干逐字来源(各行同 parenSpecs、每行 6 秒),shift 是那家整体
// 平移的毫秒数。
func bgBase() Candidate {
	c := Candidate{Source: "applemusic"}
	for i, s := range parenSpecs {
		c.Lines = append(c.Lines, Line{Start: 1000 + i*6000, Text: s})
	}
	return c
}

func bgWordSource(src string, shift int) Candidate {
	c := Candidate{Source: src}
	for i, s := range parenSpecs {
		c.Lines = append(c.Lines, wordLine(1000+i*6000+shift, s))
	}
	return c
}

func bgSources(doc Doc) []string {
	out := make([]string, len(doc.Lines))
	for j, l := range doc.Lines {
		out[j] = l.BGSource
	}
	return out
}

// 两家在不同行有背景人声:合并;出处记挂行最多的那家,另一家记在 others 里。
func TestBGMergeAcrossSources(t *testing.T) {
	ne := bgWordSource("netease", 0)
	ne.Lines[0].BG = bgVocal(2900, "(glow glow)")
	ne.Lines[3].BG = bgVocal(20900, "(maple maple)")
	qq := bgWordSource("qq", 0)
	qq.Lines[2].BG = bgVocal(14900, "(iris iris)")
	doc, err := Aggregate(Track{DurationMs: 60000}, []Candidate{bgBase(), ne, qq}, opts())
	if err != nil {
		t.Fatal(err)
	}
	if got := strings.Join(bgSources(doc), "|"); got != "netease||qq|netease|" {
		t.Fatalf("按行合并: %s", got)
	}
	if doc.Lines[2].BG.Start != 14900 || doc.Lines[0].BG.Start != 2900 {
		t.Errorf("时间: %+v %+v", doc.Lines[0].BG, doc.Lines[2].BG)
	}
	f := featureNamed(doc.Prov.Features, "backgroundVocals")
	if f.Source != "netease" || len(f.Others) != 1 || f.Others[0] != (FeaturePart{Source: "qq", Lines: 1}) || f.Note != "mixed:netease,qq" {
		t.Errorf("出处: %+v", f)
	}
	if !strings.Contains(WriteTTML(doc), `<lm:feature name="backgroundVocals" source="netease" note="mixed:netease,qq"/>`) {
		t.Error("TTML 出处带 mixed 备注")
	}
}

// 同一行两家都有:结构化的 x-bg 先;都不是 x-bg 的按名次。
func TestBGSameLineStructuredThenRank(t *testing.T) {
	amll := bgWordSource("amll", 0)
	amll.Lines[0].BG = bgVocal(2900, "(glow rising)")
	ne := bgWordSource("netease", 0)
	ne.Lines[0].BG = bgVocal(2900, "(other echo)")
	ne.Lines[1].BG = bgVocal(8900, "(dune dune)")
	qq := bgWordSource("qq", 0)
	qq.Lines[1].BG = bgVocal(8900, "(fern fern)")
	doc, err := Aggregate(Track{DurationMs: 60000}, []Candidate{bgBase(), qq, ne, amll}, opts())
	if err != nil {
		t.Fatal(err)
	}
	if got := strings.Join(bgSources(doc), "|"); got != "amll|netease|||" {
		t.Fatalf("第 0 行取 x-bg(AMLL),第 1 行按名次取网易云: %s", got)
	}
	if bgText(doc.Lines[1].BG) != "(dune dune)" {
		t.Errorf("第 1 行的内容: %q", bgText(doc.Lines[1].BG))
	}
}

// 两家把同一句挂在相邻两行、时间又重叠:只留名次高的那家,挂在它那一行。
func TestBGAdjacentDuplicateDropped(t *testing.T) {
	ne := bgWordSource("netease", 0)
	ne.Lines[1].BG = bgVocal(8900, "(echo of dune)")
	qq := bgWordSource("qq", 0)
	qq.Lines[2].BG = bgVocal(9000, "(echo of dune)")
	doc, err := Aggregate(Track{DurationMs: 60000}, []Candidate{bgBase(), ne, qq}, opts())
	if err != nil {
		t.Fatal(err)
	}
	if got := strings.Join(bgSources(doc), "|"); got != "|netease|||" {
		t.Fatalf("相邻两行重复只留一份: %s", got)
	}
	// 文字不一样的不去重。
	qq.Lines[2].BG = bgVocal(9000, "(something else entirely)")
	doc, _ = Aggregate(Track{DurationMs: 60000}, []Candidate{bgBase(), ne, qq}, opts())
	if got := strings.Join(bgSources(doc), "|"); got != "|netease|qq||" {
		t.Errorf("不一样的两句都留: %s", got)
	}
}

// x-bg 和括号混合:x-bg 那一行取 x-bg,别的行取括号拆出来的;逐行的背景人声唱到下一行开头为止,不拖进下一行。
func TestBGMixedStructuredAndParen(t *testing.T) {
	apple := bgBase()
	apple.Lines = append(apple.Lines[:3], append([]Line{{Start: 15000, Text: "(heath heath)"}}, apple.Lines[3:]...)...)
	amll := bgWordSource("amll", 0)
	amll.Lines[0].BG = bgVocal(2900, "(glow rising)")
	doc, err := Aggregate(Track{DurationMs: 60000}, []Candidate{apple, amll}, opts())
	if err != nil {
		t.Fatal(err)
	}
	if len(doc.Lines) != len(parenSpecs) {
		t.Fatalf("括号行拆走了: %d 行", len(doc.Lines))
	}
	if got := strings.Join(bgSources(doc), "|"); got != "amll||applemusic||" {
		t.Fatalf("x-bg 那行取 AMLL,括号那行取 Apple Music: %s", got)
	}
	if bg := doc.Lines[2].BG; bg.Start != 15000 || bg.End != doc.Lines[3].Start {
		t.Errorf("逐行的背景人声唱到下一行开头: %+v", bg)
	}
	for j := 0; j+1 < len(doc.Lines); j++ {
		if doc.Lines[j].End > doc.Lines[j+1].Start {
			t.Errorf("第 %d 行拖进了下一行: %d > %d", j, doc.Lines[j].End, doc.Lines[j+1].Start)
		}
	}
}

// 两家时间映射不同:各按自己的映射搬到终态时间轴上。
func TestBGTimeMapsDiffer(t *testing.T) {
	qq := bgWordSource("qq", 500) // 整体晚 500ms
	qq.Lines[1].BG = bgVocal(7000+500+1900, "(dune again)")
	ne := bgWordSource("netease", 0)
	ne.Lines[3].BG = bgVocal(19000+1900, "(larch again)")
	doc, err := Aggregate(Track{DurationMs: 60000}, []Candidate{bgBase(), ne, qq}, opts())
	if err != nil {
		t.Fatal(err)
	}
	if bg := doc.Lines[1].BG; bg == nil || bg.Start != 7000+1900 || doc.Lines[1].BGSource != "qq" {
		t.Fatalf("QQ 的背景人声搬回终态时间轴: %+v", bg)
	}
	if bg := doc.Lines[3].BG; bg == nil || bg.Start != 19000+1900 {
		t.Fatalf("网易云的照原样: %+v", bg)
	}
}

// 这家一行对正文基准两行(2:1),背景人声唱在第二行的时间里:挂第二行,不给第一行拖长尾巴。
func TestBGTwoToOnePlacedByTime(t *testing.T) {
	base := Candidate{Source: "applemusic", Lines: []Line{{Start: 1000, Text: "amber glow"}, {Start: 3000, Text: "rising sun"},
		{Start: 7000, Text: "cedar dune fern"}, {Start: 13000, Text: "grove heath iris"}, {Start: 19000, Text: "kelp larch maple"}}}
	ne := Candidate{Source: "netease", Lines: []Line{{Start: 1000, Text: "amber glow rising sun"}, {Start: 7000, Text: "cedar dune fern"},
		{Start: 13000, Text: "grove heath iris"}, {Start: 19000, Text: "kelp larch maple"}}}
	ne.Lines[0].BG = bgVocal(4500, "(sun sun)")
	doc, err := Aggregate(Track{DurationMs: 60000}, []Candidate{base, ne}, opts())
	if err != nil {
		t.Fatal(err)
	}
	if doc.Lines[0].BG != nil || doc.Lines[1].BG == nil || doc.Lines[1].BGSource != "netease" {
		t.Fatalf("挂到第二行: %+v / %+v", doc.Lines[0].BG, doc.Lines[1].BG)
	}
	if doc.Lines[0].End > doc.Lines[1].Start {
		t.Errorf("第一行不该拖进第二行: %d > %d", doc.Lines[0].End, doc.Lines[1].Start)
	}
}

// 逐字的正文基准(Apple Music)把括号写在主唱里、没标 x-bg:照样拆成它自己的背景人声,别家同一句不再重复挂。
func TestBGBracketInWordTimedBaseSplit(t *testing.T) {
	apple := Candidate{Source: "applemusic"}
	ne := Candidate{Source: "netease"}
	for i, s := range parenSpecs {
		st := 1000 + i*6000
		if i == 0 {
			s += " (echo)"
		}
		apple.Lines = append(apple.Lines, wordLine(st, s))
		ne.Lines = append(ne.Lines, Line{Start: st, Text: s})
	}
	doc, err := Aggregate(Track{DurationMs: 60000}, []Candidate{apple, ne}, opts())
	if err != nil {
		t.Fatal(err)
	}
	l := doc.Lines[0]
	if strings.ContainsAny(l.Text(), "()") || l.BG == nil || bgText(l.BG) != "(echo)" || l.BGSource != "applemusic" {
		t.Fatalf("括号拆成背景人声、取正文基准那一家: %q %+v %s", l.Text(), l.BG, l.BGSource)
	}
	if doc.Lines[1].BG != nil {
		t.Errorf("网易云同一句不该再挂到别的行: %+v", doc.Lines[1].BG)
	}
}

// 开头的括号行(前面没有主句)挂到第一行主句的开头:这一行从背景人声开唱算起,不当主唱行;两边都隔 10 秒以上的照旧当主唱行。
func TestBGLeadingBracketLinesJoinNextLine(t *testing.T) {
	apple := Candidate{Source: "applemusic", Lines: []Line{
		{Start: 1000, Text: "(hum hum hum)"}, {Start: 3000, Text: "(hum hum hum)"},
		{Start: 5000, Text: "amber glow rising"}, {Start: 9000, Text: "cedar dune fern"},
		{Start: 40000, Text: "(lonely aside)"}, // 前后都隔 30 秒:间奏里单独唱的,留着
		{Start: 70000, Text: "grove heath iris"}, {Start: 74000, Text: "kelp larch maple"},
	}}
	doc, err := Aggregate(Track{DurationMs: 120000}, []Candidate{apple}, opts())
	if err != nil {
		t.Fatal(err)
	}
	var texts []string
	for _, l := range doc.Lines {
		texts = append(texts, l.Text())
	}
	if strings.Join(texts, "|") != "amber glow rising|cedar dune fern|(lonely aside)|grove heath iris|kelp larch maple" {
		t.Fatalf("行: %q", texts)
	}
	first := doc.Lines[0]
	if first.BG == nil || first.Start != 1000 || bgText(first.BG) != "(hum hum hum) (hum hum hum)" {
		t.Errorf("开头的两行括号挂到第一行、第一行从它们开唱算起: start=%d %+v", first.Start, first.BG)
	}
}

// LRC 把背景人声写在主句前面、跟主句同一个时间戳:挂那一行主句,不挂上一行。
func TestBGBracketSameStampAsNextLine(t *testing.T) {
	apple := Candidate{Source: "applemusic", Lines: []Line{
		{Start: 1000, Text: "amber glow rising"}, {Start: 5000, Text: "(dune dune)"}, {Start: 5000, Text: "cedar dune fern"},
		{Start: 9000, Text: "grove heath iris"}, {Start: 13000, Text: "kelp larch maple"},
	}}
	doc, err := Aggregate(Track{DurationMs: 60000}, []Candidate{apple}, opts())
	if err != nil {
		t.Fatal(err)
	}
	if len(doc.Lines) != 4 || doc.Lines[0].BG != nil || doc.Lines[1].BG == nil || bgText(doc.Lines[1].BG) != "(dune dune)" {
		t.Fatalf("同一时刻的括号挂到后面那一行: %d 行 %+v / %+v", len(doc.Lines), doc.Lines[0].BG, doc.Lines[1].BG)
	}
}

// 接在一句后面、把整句再唱一遍的回声(挂在下一行的开头),哪怕跟那一句的尾巴重叠也照挂;几乎同时开始的同一句才算重复。
func TestBGEchoOfPreviousLineKept(t *testing.T) {
	ne := bgWordSource("netease", 0)
	// 第 1 行 7000 开始、唱到 8800;它的回声 8500 起唱,挂在第 2 行(13000 开始)的开头。
	ne.Lines[2].BG = bgVocal(8500, "(cedar dune fern)")
	doc, err := Aggregate(Track{DurationMs: 60000}, []Candidate{bgBase(), ne}, opts())
	if err != nil {
		t.Fatal(err)
	}
	if doc.Lines[2].BG == nil || doc.Lines[2].Start != 8500 {
		t.Fatalf("回声照挂,这一行从回声开唱算起: %+v start=%d", doc.Lines[2].BG, doc.Lines[2].Start)
	}
	// 同一句、几乎同时开始(差 500ms):是重复,不挂。
	ne.Lines[2].BG = bgVocal(7500, "(cedar dune fern)")
	doc, _ = Aggregate(Track{DurationMs: 60000}, []Candidate{bgBase(), ne}, opts())
	if doc.Lines[2].BG != nil {
		t.Errorf("同时开始的同一句不挂: %+v", doc.Lines[2].BG)
	}
}
