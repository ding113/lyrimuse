package lyricsagg

import (
	"strings"
	"testing"
)

// 括号写的背景人声(bgparen.go)的用例。正文全是合成的假词,照真实歌词的结构仿写,不放任何真实歌词。

// 行内哪些括号段能拆、哪些不拆(判据同引擎 bgparen.go 的 parenBGLine)。
func TestParenSegmentsRules(t *testing.T) {
	split := map[string]string{
		"glow and fade (fade away)":   "glow and fade",
		"(echo) glow and fade":        "glow and fade",
		"glow (softly) and fade":      "glow and fade",
		"山水木火（木火）":                    "山水木火",
		"山水 (木火) 金土":                  "山水 金土",
		"glow and fade (fade) (away)": "glow and fade",
		"lumen arion （velora）":        "lumen arion",
		"男：glow and fade (fade away)": "男：glow and fade",
	}
	for in, want := range split {
		main, segs, ok := parenSegments(in)
		if !ok || main != want || len(segs) == 0 {
			t.Errorf("%q 该拆: ok=%v main=%q segs=%v", in, ok, main, segs)
		}
	}
	keep := []string{
		"glow and fade (Live)",     // 版本标注
		"glow and fade (x2)",       // 重复次数
		"(Chorus) glow and fade",   // 段落标注
		"(男) 山水木火",                 // 演唱者标签
		"（林木）山水木火",                 // 行首括号里几个中日韩字:演唱者名字
		"Lumen(光明) arion",          // 紧贴前一个字、换了文字:注释
		"作曲：glow (fade)",           // 署名
		"glow (and (fade))",        // 嵌套
		"glow and fade (fade away", // 不成对
		"glow and fade) away (",    // 不成对
		"(fade away)",              // 整行都在括号里:不是行内的事
		"glow (fade/away)",         // 人名清单
		"glow (fade)away",          // 右括号后面紧跟着字
		"glow - fade (away)",       // 标题写法
		"glow and fade (间奏)",       // 中文段落标注
	}
	for _, in := range keep {
		if _, _, ok := parenSegments(in); ok {
			t.Errorf("%q 不该拆", in)
		}
	}
	only := map[string]bool{"(fade away)": true, "（山水木火）": true, "(oh) (yeah)": true, "(Live)": false, "(间奏)": false,
		"((fade away))": false, "(fade away": false, "glow (fade)": false, "(男)": false, "(x2)": false}
	for in, want := range only {
		if got := parenOnlyLine(in); got != want {
			t.Errorf("parenOnlyLine(%q) = %v, want %v", in, got, want)
		}
	}
}

// 行内括号:有逐字的按计时单元拆,背景人声带自己的逐字;一个单元跨着括号边界就整行不拆。没有逐字的按文字拆。
func TestSplitParenInline(t *testing.T) {
	l := Line{Start: 1000, End: 3000, Text: "glow and fade (fade away)", Syl: []Syllable{
		{1000, 1400, "glow "}, {1400, 1800, "and "}, {1800, 2200, "fade "}, {2200, 2600, "(fade "}, {2600, 3000, "away)"}}}
	got, ok := splitInlineParen(l)
	if !ok || got.Text != "glow and fade" || len(got.Syl) != 3 || got.BG == nil {
		t.Fatalf("拆: ok=%v %+v", ok, got)
	}
	if got.BG.Text != "(fade away)" || got.BG.Start != 2200 || got.BG.End != 3000 || len(got.BG.Syl) != 2 {
		t.Errorf("背景人声带自己的逐字: %+v", got.BG)
	}
	glued := Line{Start: 1000, Text: "glow fade(fade)", Syl: []Syllable{{1000, 1400, "glow "}, {1400, 1800, "fade("}, {1800, 2200, "fade)"}}}
	if _, ok := splitInlineParen(glued); ok {
		t.Error("一个单元跨着括号边界:不拆")
	}
	plain := Line{Start: 5000, End: 8000, Text: "山水木火（木火）"}
	got, ok = splitInlineParen(plain)
	if !ok || got.Text != "山水木火" || got.BG == nil || got.BG.Text != "（木火）" || got.BG.Start != 5000 || got.BG.End != 8000 {
		t.Errorf("没有逐字按文字拆,背景人声用这一行的起止: ok=%v %+v %+v", ok, got, got.BG)
	}
}

// 单独成行的括号行:紧挨着、重叠、同一时刻的挂到上一行主句;挂不上的挂到离得近的那一行(开头那一行挂到下一行主句,隔几秒的
// 挂回上一行);嵌套的不拆;只有逐行时间的看主句开唱后 10 秒以内,两边都隔 10 秒以上的照旧当主唱行。挂走的括号行在译文里
// 对应的那一行一起去掉。
func TestSplitParenWholeLines(t *testing.T) {
	c := Candidate{Source: "qq", Lines: []Line{
		{Start: 500, End: 900, Text: "(prelude hum)"},       // 开头的括号行,前面没有主句:挂到下一行主句
		{Start: 1000, End: 3000, Text: "amber glow rising"}, // 主句
		{Start: 3000, End: 3800, Text: "(glow rising)"},     // 紧挨着行尾:挂上
		{Start: 4000, End: 6000, Text: "cedar dune fern"},
		{Start: 5500, End: 6500, Text: "(dune fern)"}, // 早于行尾(重叠):挂上
		{Start: 7000, End: 9000, Text: "grove heath iris"},
		{Start: 12000, End: 13000, Text: "(whispered aside)"}, // 行尾之后 3 秒、离下一行 7 秒:挂回上一行
		{Start: 20000, End: 22000, Text: "kelp larch maple"},
		{Start: 20000, End: 21000, Text: "（山水木火）"},     // 同一时刻:挂上
		{Start: 24000, End: 26000, Text: "((nested))"}, // 嵌套:留着
	}, Trans: []TextTrack{{Lang: "zh-Hans", Lines: []TimedText{
		{Start: 1000, Text: "主句一"}, {Start: 3000, Text: "（回声一）"}, {Start: 4000, Text: "主句二"}, {Start: 5500, Text: "（回声二）"},
		{Start: 20000, Text: "主句三"}, {Start: 20000, Text: "（回声三）"},
	}}}}
	got, ok := SplitParenBackground(c)
	if !ok {
		t.Fatal("该拆")
	}
	var texts []string
	for _, l := range got.Lines {
		texts = append(texts, l.Text)
	}
	want := []string{"amber glow rising", "cedar dune fern", "grove heath iris", "kelp larch maple", "((nested))"}
	if strings.Join(texts, "|") != strings.Join(want, "|") {
		t.Fatalf("行: %q", texts)
	}
	if bg := got.Lines[0].BG; bg == nil || bg.Text != "(prelude hum) (glow rising)" || bg.Start != 500 || bg.End != 3800 {
		t.Errorf("开头的括号行挂到下一行主句、接着是紧挨着的那句,按时间先后: %+v", got.Lines[0].BG)
	}
	if bg := got.Lines[1].BG; bg == nil || bg.Text != "(dune fern)" {
		t.Errorf("重叠: %+v", got.Lines[1].BG)
	}
	if bg := got.Lines[2].BG; bg == nil || bg.Text != "(whispered aside)" {
		t.Errorf("离上一行近:挂回上一行: %+v", got.Lines[2].BG)
	}
	if bg := got.Lines[3].BG; bg == nil || bg.Text != "（山水木火）" {
		t.Errorf("同一时刻: %+v", got.Lines[3].BG)
	}
	var tr []string
	for _, l := range got.Trans[0].Lines {
		tr = append(tr, l.Text)
	}
	if strings.Join(tr, "|") != "主句一|主句二|主句三" {
		t.Errorf("挂走的括号行的译文一起去掉: %q", tr)
	}
	if len(c.Lines) != 10 || c.Lines[2].Text != "(glow rising)" {
		t.Error("传进去的那份不改")
	}
	// 只有逐行时间(LRC,没有行尾):主句开唱后 10 秒以内的括号行挂上,更晚的留着。
	lrc := Candidate{Source: "netease", Lines: []Line{
		{Start: 1000, Text: "amber glow rising"}, {Start: 4000, Text: "(glow rising)"},
		{Start: 8000, Text: "cedar dune fern"}, {Start: 30000, Text: "(whispered aside)"},
	}}
	got, _ = SplitParenBackground(lrc)
	if len(got.Lines) != 3 || got.Lines[0].BG == nil || got.Lines[0].BG.Start != 4000 || got.Lines[2].Text != "(whispered aside)" {
		t.Errorf("LRC: %+v", got.Lines)
	}
}

// 逐字 TTML 来源(AMLL、Apple Music 逐字)没标 x-bg 的括号同样拆(2026-11-30 用户定:括号一律当背景人声);已有的 x-bg 保留,
// 拆出来的按时间接在后面,挑的时候它照旧算结构化的背景人声。
func TestSplitParenStructuredTTML(t *testing.T) {
	amll := Candidate{Source: "amll", Lines: []Line{
		sylLine(1000, "glow ", "and ", "(fade)"),
		sylLine(5000, "cedar ", "dune"),
		{Start: 7000, End: 8000, Text: "(dune fern)", Syl: []Syllable{{7000, 7500, "(dune "}, {7500, 8000, "fern)"}}},
	}}
	amll.Lines[0].Text = "glow and (fade)"
	amll.Lines[1].Text = "cedar dune"
	got, ok := SplitParenBackground(amll)
	if !ok || len(got.Lines) != 2 || got.Lines[0].Text != "glow and" || got.Lines[0].BG == nil || got.Lines[0].BG.Text != "(fade)" {
		t.Fatalf("AMLL 逐字的括号照样拆: ok=%v %+v", ok, got.Lines)
	}
	if bg := got.Lines[1].BG; bg == nil || bg.Text != "(dune fern)" || len(bg.Syl) != 2 {
		t.Errorf("整行括号行挂到上一行,带自己的逐字: %+v", bg)
	}
	apple := amll
	apple.Source = "applemusic"
	apple.Lines = append([]Line(nil), amll.Lines...)
	apple.Lines[1].BG = &Vocal{Start: 6000, End: 6500, Text: "(oh)", Syl: []Syllable{{6000, 6500, "(oh)"}}}
	if !hasStructuredBG(apple) {
		t.Fatal("测试前提:逐字 + x-bg")
	}
	got, ok = SplitParenBackground(apple)
	if !ok || got.Lines[1].BG == nil || got.Lines[1].BG.Text != "(oh) (dune fern)" || got.Lines[1].BG.Start != 6000 {
		t.Errorf("Apple Music 逐字:已有的 x-bg 保留,括号行接在后面: %+v", got.Lines[1].BG)
	}
	// Apple Music 只有逐行的那份(没有逐字)照样拆。
	lineOnly := Candidate{Source: "applemusic", Lines: []Line{{Start: 1000, Text: "amber glow rising"}, {Start: 3000, Text: "(glow rising)"}}}
	if got, ok := SplitParenBackground(lineOnly); !ok || len(got.Lines) != 1 || got.Lines[0].BG == nil {
		t.Errorf("逐行的 Apple Music: %+v", got)
	}
}

// specs:合成的五句主唱;括号行是它们的回声。
var parenSpecs = []string{"amber glow rising", "cedar dune fern", "grove heath iris", "kelp larch maple", "nettle oak pine"}

// wordLine:一行逐字,每个词 600ms,行尾跟最后一个词。
func wordLine(start int, text string) Line {
	l := Line{Start: start, Text: text}
	t := start
	words := strings.Fields(text)
	for i, w := range words {
		if i < len(words)-1 {
			w += " "
		}
		l.Syl = append(l.Syl, Syllable{Start: t, End: t + 600, Text: w})
		t += 600
	}
	l.End = t
	return l
}

// 跟这首歌一样的结构:正文基准(Apple Music,只有逐行)把和声写成单独一行、整行括号;QQ 逐字,同样单独成行;网易云的和声
// 已经挂成背景人声,其中一句其实是正文基准里的一行主唱。修好之后:括号行不再是主唱行、行数对上,背景人声取正文基准那一家、
// 借 QQ 的逐字时间,不跟主唱重复,没有因为背景人声多出来的叠行。
func TestAggregateParenBackgroundLikeRealSong(t *testing.T) {
	apple := Candidate{Source: "applemusic"}
	qq := Candidate{Source: "qq"}
	ne := Candidate{Source: "netease"}
	for i, s := range parenSpecs {
		st := 1000 + i*6000
		apple.Lines = append(apple.Lines, Line{Start: st, Text: s})
		qq.Lines = append(qq.Lines, wordLine(st, s))
		ne.Lines = append(ne.Lines, Line{Start: st, Text: s})
		if i == 0 || i == 2 {
			echo := "(" + strings.Join(strings.Fields(s)[1:], " ") + ")"
			apple.Lines = append(apple.Lines, Line{Start: st + 2000, Text: echo})
			q := wordLine(st+1900, strings.Trim(echo, "()"))
			q.Text = echo
			q.Syl[0].Text = "(" + q.Syl[0].Text
			q.Syl[len(q.Syl)-1].Text += ")"
			qq.Lines = append(qq.Lines, q)
		}
	}
	// 网易云把第四句(正文基准里是一行主唱)挂成了第三句的背景人声。
	ne.Lines[2].BG = &Vocal{Start: 18500, End: 19500, Text: "(kelp larch maple)", Syl: []Syllable{{18500, 19500, "(kelp larch maple)"}}}
	doc, err := Aggregate(Track{DurationMs: 60000}, []Candidate{ne, qq, apple}, opts())
	if err != nil {
		t.Fatal(err)
	}
	if len(doc.Lines) != len(parenSpecs) {
		t.Fatalf("括号行不再是主唱行: %d 行", len(doc.Lines))
	}
	for j, l := range doc.Lines {
		if l.Text() != parenSpecs[j] {
			t.Errorf("第 %d 行正文: %q", j, l.Text())
		}
		if j+1 < len(doc.Lines) && l.End > doc.Lines[j+1].Start {
			t.Errorf("第 %d 行跟下一行叠在一起: %d > %d", j, l.End, doc.Lines[j+1].Start)
		}
		if strings.ContainsAny(l.Text(), "()（）") {
			t.Errorf("第 %d 行主唱里还有括号", j)
		}
	}
	if f := featureNamed(doc.Prov.Features, "backgroundVocals"); f.Source != "applemusic" {
		t.Errorf("背景人声取正文基准那一家: %+v", f)
	}
	for _, j := range []int{0, 2} {
		bg := doc.Lines[j].BG
		if bg == nil || len(bg.Pieces) < 3 || bg.Pieces[0].Start != 1000+j*6000+1900 {
			t.Errorf("第 %d 行的背景人声借 QQ 的逐字时间: %+v", j, bg)
		}
	}
	for _, j := range []int{1, 3, 4} {
		if doc.Lines[j].BG != nil {
			t.Errorf("第 %d 行不该有背景人声(网易云那句跟主唱重复,不取): %+v", j, doc.Lines[j].BG)
		}
	}
	if doc.Lines[0].SylSource != "qq" {
		t.Errorf("逐字照旧取 QQ: %s", doc.Lines[0].SylSource)
	}
}

// 正规的背景人声优先:AMLL 逐字带 x-bg,名次更高的 Apple Music 只有逐行、和声写在括号行里 —— 背景人声取 AMLL。
func TestAggregateStructuredBGWins(t *testing.T) {
	apple := Candidate{Source: "applemusic"}
	amll := Candidate{Source: "amll"}
	for i, s := range parenSpecs {
		st := 1000 + i*6000
		apple.Lines = append(apple.Lines, Line{Start: st, Text: s})
		amll.Lines = append(amll.Lines, wordLine(st, s))
	}
	apple.Lines = append(apple.Lines[:1], append([]Line{{Start: 3000, Text: "(glow rising)"}}, apple.Lines[1:]...)...)
	amll.Lines[0].BG = &Vocal{Start: 2900, End: 4100, Text: "(glow rising)", Syl: []Syllable{{2900, 3500, "(glow "}, {3500, 4100, "rising)"}}}
	doc, err := Aggregate(Track{DurationMs: 60000}, []Candidate{apple, amll}, opts())
	if err != nil {
		t.Fatal(err)
	}
	if len(doc.Lines) != len(parenSpecs) || doc.Lines[0].BG == nil || doc.Lines[0].BG.Start != 2900 {
		t.Fatalf("背景人声取 AMLL 的 x-bg: %d 行 %+v", len(doc.Lines), doc.Lines[0].BG)
	}
	if f := featureNamed(doc.Prov.Features, "backgroundVocals"); f.Source != "amll" {
		t.Errorf("出处: %+v", f)
	}
}

// 背景人声来源把正文基准里的一行主唱挂成了和声:那一句不挂(重复),别的照挂。
func TestAggregateBGRepeatingMainLineDropped(t *testing.T) {
	apple := Candidate{Source: "applemusic"}
	ne := Candidate{Source: "netease"}
	for i, s := range parenSpecs {
		st := 1000 + i*6000
		apple.Lines = append(apple.Lines, Line{Start: st, Text: s})
		ne.Lines = append(ne.Lines, wordLine(st, s))
	}
	ne.Lines[0].BG = &Vocal{Start: 3000, End: 4000, Text: "(glow rising)", Syl: []Syllable{{3000, 4000, "(glow rising)"}}}
	ne.Lines[2].BG = &Vocal{Start: 18500, End: 19500, Text: "(kelp larch maple)", Syl: []Syllable{{18500, 19500, "(kelp larch maple)"}}}
	doc, err := Aggregate(Track{DurationMs: 60000}, []Candidate{apple, ne}, opts())
	if err != nil {
		t.Fatal(err)
	}
	if doc.Lines[0].BG == nil || doc.Lines[2].BG != nil {
		t.Errorf("跟下一行主唱一样的那句不挂,别的照挂: %+v / %+v", doc.Lines[0].BG, doc.Lines[2].BG)
	}
}
