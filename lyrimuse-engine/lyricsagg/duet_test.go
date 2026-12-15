package lyricsagg

import (
	"reflect"
	"strings"
	"testing"
)

// 括号里的另一位歌手(duet.go)。歌词全是合成的假词。

// sungPair:主句和括号里的那一句。answer:括号里那句是接在主句后面唱的,别的都是同时唱。
type sungPair struct {
	main, other string
	answer      bool
}

var duetPairs = []sungPair{
	{main: "甲乙丙丁戊己庚"},
	{main: "东风南风西风北", other: "东云南云西云北"},
	{main: "春山夏山秋山冬", other: "春水夏水秋水冬"},
	{main: "梅兰竹菊松柏槐", other: "梅兰竹菊松柏槐"},
	{main: "金石木石水石火", other: "木沙水沙火"},
	{main: "星月日光明", other: "雨雪霜露寒", answer: true},
	{main: "红花黄花蓝花白", other: "红叶黄叶蓝叶白"},
	{main: "子丑寅卯辰巳午"},
}

// duetSong 照来源的写法排:一句主句 7 秒;同时唱的那一句单独成行、排在下一行前 280 毫秒;一问一答的接在主句后面 2 秒。红花那一句后面
// 隔着 20 秒间奏。words:带逐字,一个字 250 毫秒,同时唱的那一句被压扁。
func duetSong(src string, words bool) Candidate {
	c := Candidate{Source: src}
	at := 10000
	for i, p := range duetPairs {
		next := at + 7000
		if i == 6 {
			next += 20000
		}
		add := func(start, step int, text string) {
			l := Line{Start: start, Text: text}
			if words {
				for k, r := range []rune(text) {
					l.Syl = append(l.Syl, Syllable{Start: start + k*step, End: start + (k+1)*step, Text: string(r)})
				}
				l.End = l.Syl[len(l.Syl)-1].End
			}
			c.Lines = append(c.Lines, l)
		}
		add(at, 250, p.main)
		switch {
		case p.answer:
			add(at+2000, 250, "("+p.other+")")
		case p.other != "":
			add(next-280, 30, "("+p.other+")")
		}
		at = next
	}
	return c
}

func sungLines(doc Doc) []string {
	var out []string
	for _, l := range doc.Lines {
		s := l.Agent + " " + l.Text()
		if l.BG != nil {
			s += " [" + bgText(l.BG) + "]"
		}
		out = append(out, s)
	}
	return out
}

func TestBracketsHoldTheSecondSinger(t *testing.T) {
	doc, err := Aggregate(Track{DurationMs: 120000, Duet: true}, []Candidate{duetSong("applemusic", false), duetSong("qq", true)}, opts())
	if err != nil {
		t.Fatal(err)
	}
	want := []string{"v1 甲乙丙丁戊己庚", "v1 东风南风西风北", "v2 东云南云西云北", "v1 春山夏山秋山冬", "v2 春水夏水秋水冬", "v1 梅兰竹菊松柏槐",
		"v1 金石木石水石火", "v2 木沙水沙火", "v1 星月日光明", "v2 雨雪霜露寒", "v1 红花黄花蓝花白", "v2 红叶黄叶蓝叶白", "v1 子丑寅卯辰巳午"}
	if got := sungLines(doc); !reflect.DeepEqual(got, want) {
		t.Fatalf("两个人各自成行,同时唱同一句的只显示一遍:\n got %q\nwant %q", got, want)
	}
	span := func(i int) [4]int {
		l := doc.Lines[i]
		first, last := 0, 0
		for _, p := range l.Pieces {
			if p.Timed && first == 0 {
				first = p.Start
			}
			last = max(last, p.End)
		}
		return [4]int{l.Start, l.End, first, last}
	}
	for _, c := range []struct {
		name string
		line int
		want [4]int // 行首、行尾、第一个字开始、最后一个字结束
	}{
		{"同时唱的跟主句一起进、一起走", 2, [4]int{17000, 18750, 17000, 18750}},
		{"比主句少两个字的对齐句尾", 7, [4]int{38000, 39750, 38500, 39750}},
		{"一问一答的用自己的时间", 9, [4]int{47250, 48500, 47250, 48500}},
		{"隔着间奏、排在下一段前面的也是上一句的", 11, [4]int{52000, 53750, 52000, 53750}},
	} {
		if got := span(c.line); got != c.want {
			t.Errorf("%s: %v, want %v", c.name, got, c.want)
		}
	}
	if len(doc.Agents) != 2 || doc.Agents[0].ID != "v1" || doc.Agents[1].ID != "v2" {
		t.Errorf("演唱者: %+v", doc.Agents)
	}
	found := false
	for _, f := range doc.Prov.Features {
		found = found || f.Name == "agents" && f.Source == "applemusic" && f.Note == "brackets"
		if f.Name == "backgroundVocals" {
			t.Errorf("背景人声一段都不剩: %+v", f)
		}
	}
	if !found {
		t.Errorf("出处: %+v", doc.Prov.Features)
	}
}

// 整首只有逐行时间:两句的起止一样。
func TestSecondSingerLineTimed(t *testing.T) {
	doc, err := Aggregate(Track{DurationMs: 120000, Duet: true}, []Candidate{duetSong("netease", false)}, opts())
	if err != nil {
		t.Fatal(err)
	}
	a, b := doc.Lines[1], doc.Lines[2]
	if b.Agent != "v2" || b.Timed() || a.Start != b.Start || a.End != b.End {
		t.Errorf("%+v / %+v", a, b)
	}
}

// 括号照旧是背景人声的:只署了一位歌手;有来源标了演唱者;括号是回声、和声;另一位自己的句子只有一两种;结构化的 x-bg。
func TestBracketsStayBackground(t *testing.T) {
	labelled := duetSong("netease", false)
	labelled.Lines[0].Text = "女：" + labelled.Lines[0].Text
	labelled.Lines[1].Text = "男：" + labelled.Lines[1].Text
	change := func(f func(i int, l *Line)) Candidate {
		c := duetSong("applemusic", false)
		for i := range c.Lines {
			f(i, &c.Lines[i])
		}
		return c
	}
	prev := ""
	echo := change(func(i int, l *Line) {
		if strings.HasPrefix(l.Text, "(") {
			l.Text = "(" + prev + ")"
		}
		prev = l.Text
	})
	few := change(func(i int, l *Line) {
		if strings.HasPrefix(l.Text, "(") && i > 4 {
			l.Text = "(oh oh oh)"
		}
	})
	structured := duetSong("amll", true)
	structured.Lines = append(structured.Lines[:0:0], structured.Lines...)
	structured.Lines[0].BG = bgVocal(11000, "(庚辛)")
	for _, c := range []struct {
		name  string
		duet  bool
		cands []Candidate
	}{
		{"只署了一位歌手", false, []Candidate{duetSong("applemusic", false), duetSong("qq", true)}},
		{"有来源标了演唱者", true, []Candidate{duetSong("applemusic", false), labelled}},
		{"回声", true, []Candidate{echo}},
		{"另一位自己的句子太少", true, []Candidate{few}},
		{"结构化的背景人声", true, []Candidate{structured}},
	} {
		doc, err := Aggregate(Track{DurationMs: 120000, Duet: c.duet}, c.cands, opts())
		if err != nil {
			t.Fatal(err)
		}
		if docBGs(doc) == "" {
			t.Errorf("%s: 括号该还是背景人声: %q", c.name, sungLines(doc))
		}
	}
}

// 另一位那几句的译文、读音:来源在副轨里照样写着(单独成行,或者写在同一行的括号里)。
func TestSecondSingerKeepsTranslation(t *testing.T) {
	pairs := [][2]string{{"amber glow rising", "cedar dune falling"}, {"grove heath iris", "kelp larch maple"}, {"nettle olive pine", "quartz river maple"},
		{"thistle umber vale", "willow yarrow zinnia"}}
	whole := Candidate{Source: "netease", Trans: []TextTrack{{Lang: "zh"}}}
	inline := Candidate{Source: "netease", Trans: []TextTrack{{Lang: "zh"}}}
	zh := []string{"一", "二", "三", "四"}
	for i, p := range pairs {
		at := 10000 + i*6000
		whole.Lines = append(whole.Lines, Line{Start: at, Text: p[0]}, Line{Start: at + 5700, Text: "(" + p[1] + ")"})
		whole.Trans[0].Lines = append(whole.Trans[0].Lines, TimedText{Start: at, Text: "甲" + zh[i]}, TimedText{Start: at + 5700, Text: "(乙" + zh[i] + ")"})
		inline.Lines = append(inline.Lines, Line{Start: at, Text: p[0] + " (" + p[1] + ")"})
		inline.Trans[0].Lines = append(inline.Trans[0].Lines, TimedText{Start: at, Text: "甲" + zh[i] + " (乙" + zh[i] + ")"})
	}
	for name, c := range map[string]Candidate{"单独成行": whole, "写在同一行": inline} {
		o := opts()
		o.TranslationLang = "zh"
		doc, err := Aggregate(Track{DurationMs: 60000, Duet: true}, []Candidate{c}, o)
		if err != nil {
			t.Fatal(err)
		}
		if len(doc.Lines) != 8 {
			t.Fatalf("%s: %q", name, sungLines(doc))
		}
		for i := range pairs {
			if a, b := doc.Lines[2*i], doc.Lines[2*i+1]; a.Translation != "甲"+zh[i] || b.Translation != "乙"+zh[i] || b.Agent != "v2" {
				t.Errorf("%s 第 %d 对: %q / %q", name, i, a.Translation, b.Translation)
			}
		}
	}
}

func TestSingAlong(t *testing.T) {
	word := func(text string, start, end int) Piece { return Piece{Text: text, Timed: true, Start: start, End: end} }
	space := Piece{Text: " "}
	main := []Piece{word("amber", 1000, 1400), space, word("glow", 1500, 2000), space, word("rising", 2000, 3000)} // 2 + 1 + 2 个音节
	for _, c := range []struct {
		name, text string
		want       []Piece
	}{
		{"音节数一样:词的边界不同也按音节走", "fern maple iris", []Piece{word("fern", 1000, 1200), space, word("maple", 1200, 2000), space, word("iris", 2000, 3000)}},
		{"少的对齐句尾,标点跟着前一个词", "oak, pine", []Piece{word("oak,", 2000, 2500), space, word("pine", 2500, 3000)}},
		{"多的按比例从头摊到尾", "cedar river maple willow iris", []Piece{word("cedar", 1000, 1200), space, word("river", 1200, 1400), space,
			word("maple", 1500, 2000), space, word("willow", 2000, 2500), space, word("iris", 2500, 3000)}},
	} {
		if got := singAlong(main, c.text); !reflect.DeepEqual(got, c.want) {
			t.Errorf("%s:\n got %+v\nwant %+v", c.name, got, c.want)
		}
	}
}

func TestSyllableCount(t *testing.T) {
	for in, want := range map[string]int{"东风南风": 4, "amber glow": 3, "rhythm": 1, "don't": 1, "(olé)": 2, "love": 1, "the": 1, "maple": 2, "vale": 1, "": 1, "さくら": 3} {
		if got := syllableCount(in); got != want {
			t.Errorf("syllableCount(%q) = %d, want %d", in, got, want)
		}
	}
}

// 标题卡写着另一种署名(艺名)、署名行的职务写在一起:都不是歌词。
func TestTitleCardWithAnotherCredit(t *testing.T) {
	c := duetSong("netease", false)
	c.Meta.Artist = "阿青 & 阿白"
	c.Lines = append([]Line{{Start: 0, Text: "风与云-阿青/阿白"}, {Start: 900, Text: "词曲/制作团队：某某工作室"}}, c.Lines...)
	doc, err := Aggregate(Track{Title: "风与云", Artist: "李青/阿白", DurationMs: 120000}, []Candidate{c}, opts())
	if err != nil {
		t.Fatal(err)
	}
	if got := doc.Lines[0].Text(); got != duetPairs[0].main {
		t.Errorf("第一行该是歌词: %q", got)
	}
	opt := CleanOptions{Title: "风与云", Artist: "李青/阿白", Artists: []string{"李青", "阿白"}}
	for text, want := range map[string]bool{"风与云 - 阿白": true, "阿白 - 风与云": true, "风与云 吹过阿白": false, "风-云": false} {
		if got := isTitleCard(text, opt); got != want {
			t.Errorf("isTitleCard(%q) = %v", text, got)
		}
	}
}
