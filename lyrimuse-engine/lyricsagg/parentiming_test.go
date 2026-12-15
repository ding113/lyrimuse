package lyricsagg

import (
	"reflect"
	"strings"
	"testing"
)

// 括号里那一句取自把它写成主唱的来源、只署一位歌手的一问一答(parentiming.go、duet.go)。歌词全是合成的假词。

// callLine:一行里先唱的那一句(正文基准写在括号里)和接着唱的主句。
type callLine struct{ call, main string }

var callLines = func() []callLine {
	verse := func(texts ...string) []callLine {
		var out []callLine
		for _, t := range texts {
			out = append(out, callLine{main: t})
		}
		return out
	}
	hook := []callLine{{"kelp larch maple oak", "amber glow rising on hill"}, {"quartz river pine fern", "cedar dune falling to sea"},
		{"kelp larch maple oak", "grove heath iris in bloom"}, {"", "thistle umber vale below"}}
	out := verse("dawn breaks over silver lake", "wind turns the paper kite", "north stars hum a quiet tune", "rain taps on the copper roof")
	out = append(out, hook...)
	out = append(out, verse("lanterns drift along the shore", "fields of barley sway in gold", "an owl calls from the birch", "embers glow beside the door")...)
	return append(out, hook...)
}()

const (
	callLineMs = 5000
	callWordMs = 400 // 先唱的那一句一个词 400 毫秒,四个词唱完主句才开始:主句的第一个字比行首晚 1.8 秒
)

// callTimes:第 i 行先唱的那一句、主句各词的起点。
func callTimes(i int, l callLine) (call, main []int) {
	at := 10000 + i*callLineMs + 100
	for range strings.Fields(l.call) {
		call = append(call, at)
		at += callWordMs
	}
	if l.call != "" {
		at += 100
	}
	for range strings.Fields(l.main) {
		main = append(main, at)
		at += 300
	}
	return call, main
}

func wordSyl(text string, starts []int, step int) []Syllable {
	var out []Syllable
	words := strings.Fields(text)
	for k, w := range words {
		if k < len(words)-1 {
			w += " "
		}
		out = append(out, Syllable{Start: starts[k], End: starts[k] + step, Text: w})
	}
	return out
}

// callBase:正文基准,逐行歌词,先唱的那一句写在主句前面的括号里。
func callBase(src string) Candidate {
	c := Candidate{Source: src}
	for i, l := range callLines {
		text := l.main
		if l.call != "" {
			text = "(" + l.call + ") " + l.main
		}
		c.Lines = append(c.Lines, Line{Start: 10000 + i*callLineMs, Text: text})
	}
	return c
}

// callWords:带逐字、把先唱的那一句写成主唱的来源。apart:那一句单独成行;否则跟主句写在同一行。paren:写进括号(这一家判它是背景人声)。
func callWords(src string, apart, paren bool) Candidate {
	c := Candidate{Source: src}
	for i, l := range callLines {
		cs, ms := callTimes(i, l)
		call, main := wordSyl(l.call, cs, callWordMs-20), wordSyl(l.main, ms, 280)
		if paren && len(call) > 0 {
			call[0].Text = "(" + call[0].Text
			call[len(call)-1].Text += ")"
		}
		line := func(syl []Syllable) Line {
			return Line{Start: syl[0].Start, End: syl[len(syl)-1].End, Text: joinSyllables(syl), Syl: syl}
		}
		switch {
		case len(call) == 0:
			c.Lines = append(c.Lines, line(main))
		case apart:
			c.Lines = append(c.Lines, line(call), line(main))
		default:
			call[len(call)-1].Text += " "
			c.Lines = append(c.Lines, line(append(call, main...)))
		}
	}
	return c
}

func TestCallAndResponseWithoutCredit(t *testing.T) {
	// Musixmatch 的逐行歌词照正文基准一样写括号:只说明不是主句那个声部,不算有一家判成背景人声。
	doc, err := Aggregate(Track{DurationMs: 100000}, []Candidate{callBase("applemusic"), callWords("qq", false, false), callWords("netease", true, false),
		callBase("musixmatch")}, opts())
	if err != nil {
		t.Fatal(err)
	}
	var want []string
	for _, l := range callLines {
		if l.call != "" {
			want = append(want, "v2 "+l.call)
		}
		want = append(want, "v1 "+l.main)
	}
	if got := sungLines(doc); !reflect.DeepEqual(got, want) {
		t.Fatalf("先唱的那一句拆成另一位歌手的一行、排在主句前面:\n got %q\nwant %q", got, want)
	}
	call, main := callTimes(4, callLines[4])
	late := 100 // 来源整首比正文基准晚 100 毫秒
	v2, v1 := doc.Lines[4], doc.Lines[5]
	if first, _ := timedSpan(v2.Pieces); !v2.Timed() || first != call[0]-late || v2.Start != first {
		t.Errorf("另一位用别家写成主唱的那几个字的时间: %+v", v2)
	}
	if first, _ := timedSpan(v1.Pieces); !v1.Timed() || first != main[0]-late || v1.Start != first {
		t.Errorf("主句晚 1.8 秒开唱也照样有逐字,从自己的第一个字算起: %+v", v1)
	}
	found := false
	for _, f := range doc.Prov.Features {
		found = found || f.Name == "agents" && f.Note == "brackets"
		if f.Name == "syllableTiming" && f.Coverage != 1 {
			t.Errorf("逐字覆盖: %+v", f)
		}
	}
	if !found {
		t.Errorf("出处: %+v", doc.Prov.Features)
	}
}

// 括号照旧是背景人声的:写成主唱的只有一个上游家族;有一家带着逐字写进括号;先唱的那句只有一种。
func TestCallStaysBackground(t *testing.T) {
	one := func(c Candidate) Candidate {
		for i := range c.Lines {
			if strings.HasPrefix(c.Lines[i].Text, "quartz") || strings.Contains(c.Lines[i].Text, "(quartz") {
				c.Lines[i].Text = strings.Replace(c.Lines[i].Text, "quartz river pine fern", "kelp larch maple oak", 1)
			}
			for k := range c.Lines[i].Syl {
				c.Lines[i].Syl[k].Text = strings.NewReplacer("quartz", "kelp", "river", "larch", "pine", "maple", "fern", "oak").Replace(c.Lines[i].Syl[k].Text)
			}
		}
		return c
	}
	for _, c := range []struct {
		name  string
		cands []Candidate
	}{
		{"写成主唱的只有一家上游", []Candidate{callBase("applemusic"), callWords("qq", false, false), callWords("kugou", true, false)}},
		{"有一家带着逐字写进括号", []Candidate{callBase("applemusic"), callWords("qq", false, false), callWords("netease", true, false), callWords("soda", true, true)}},
		{"先唱的那句只有一种", []Candidate{one(callBase("applemusic")), one(callWords("qq", false, false)), one(callWords("netease", true, false))}},
	} {
		doc, err := Aggregate(Track{DurationMs: 100000}, c.cands, opts())
		if err != nil {
			t.Fatal(err)
		}
		if len(doc.Agents) > 0 || docBGs(doc) == "" {
			t.Errorf("%s: 括号该还是背景人声: %q", c.name, sungLines(doc))
		}
	}
}

// 不是对唱的歌:括号那一句也用别家写成主唱的那几个字的时间;写在主句后面的到主句后面去找。
func TestBracketTimedFromMainLine(t *testing.T) {
	base := Candidate{Source: "applemusic", Lines: []Line{{Start: 10000, Text: "amber glow rising (kelp larch)"}, {Start: 15000, Text: "cedar dune falling"},
		{Start: 20000, Text: "(quartz river) grove heath iris"}, {Start: 25000, Text: "thistle umber vale"}}}
	src := Candidate{Source: "qq", Lines: []Line{
		{Start: 10100, Text: "amber glow rising kelp larch", Syl: wordSyl("amber glow rising kelp larch", []int{10100, 10400, 10700, 11200, 11500}, 280)},
		{Start: 15100, Text: "cedar dune falling", Syl: wordSyl("cedar dune falling", []int{15100, 15400, 15700}, 280)},
		{Start: 20100, Text: "quartz river grove heath iris", Syl: wordSyl("quartz river grove heath iris", []int{20100, 20400, 20800, 21100, 21400}, 280)},
		{Start: 25100, Text: "thistle umber vale", Syl: wordSyl("thistle umber vale", []int{25100, 25400, 25700}, 280)},
	}}
	doc, err := Aggregate(Track{DurationMs: 40000}, []Candidate{base, src}, opts())
	if err != nil {
		t.Fatal(err)
	}
	for _, c := range []struct {
		line        int
		bg          string
		first, last int
	}{{0, "(kelp larch)", 11100, 11680}, {2, "(quartz river)", 20000, 20580}} { // qq 整首晚 100 毫秒
		l := doc.Lines[c.line]
		if l.BG == nil || bgText(l.BG) != c.bg {
			t.Fatalf("第 %d 行: %q", c.line, sungLines(doc))
		}
		if first, last := timedSpan(l.BG.Pieces); first != c.first || last != c.last {
			t.Errorf("%s: %d-%d, want %d-%d", c.bg, first, last, c.first, c.last)
		}
	}
	if len(doc.Agents) > 0 {
		t.Errorf("只有两处,不是对唱: %q", sungLines(doc))
	}
}

// 中英混唱、按字母数判不成中文歌的:繁体的正文跟简体的逐字来源照样对得上。
func TestMixedSongComparesTraditional(t *testing.T) {
	lines := []string{"Now say you love me too, my boo", "這個時候", "Baby show me how you want it right now", "從來會說",
		"From the bottom to the top let me put you on the spot", "雲裡風", "Show me what you got baby tonight"}
	base, src := Candidate{Source: "applemusic"}, Candidate{Source: "qq"}
	for i, text := range lines {
		at := 10000 + i*4000
		base.Lines = append(base.Lines, Line{Start: at, Text: text})
		simp := testT2S(text)
		var syl []Syllable
		for k, w := range vocalUnits(simp) {
			if w.Timed {
				syl = append(syl, Syllable{Start: at + 100 + k*200, End: at + 280 + k*200, Text: w.Text})
			}
		}
		src.Lines = append(src.Lines, Line{Start: at + 100, Text: simp, Syl: syl})
	}
	if DetectScript(lines...) == ScriptChinese {
		t.Fatal("这份歌词该判不成中文歌")
	}
	doc, err := Aggregate(Track{DurationMs: 60000}, []Candidate{base, src}, opts())
	if err != nil {
		t.Fatal(err)
	}
	for _, l := range doc.Lines {
		if !l.Timed() {
			t.Errorf("没有逐字: %q", l.Text())
		}
	}
}

func TestSpelledDigit(t *testing.T) {
	for in, want := range map[string]string{"2": "two", "2 ": "two ", "(4,": "(four,", "21": "21", "U2": "U2", "love": "love", " ": " "} {
		if got := spelledDigit(in); got != want {
			t.Errorf("spelledDigit(%q) = %q, want %q", in, got, want)
		}
	}
	syl := []Syllable{{0, 100, "My "}, {100, 200, "one "}, {200, 300, "2 "}, {300, 400, "one "}, {400, 500, "2"}}
	if pr := ProjectSyllables("(My one two, one two)", syl, func(t int) int { return t }, Normalizer{}, ProjectOptions{}); !pr.OK || pr.Start != 0 || pr.End != 500 {
		t.Errorf("一家写数字、一家写词: %+v", pr)
	}
}
