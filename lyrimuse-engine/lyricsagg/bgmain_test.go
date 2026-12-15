package lyricsagg

import (
	"strings"
	"testing"
)

// 同一段人声被两家写成两种角色(bgmain.go)。正文、背景人声全是合成的假词,不放任何真实歌词。

// duetBase:正文基准(Apple Music,逐行)把两个人唱的都写成主唱行:甲唱长句,乙的两句短句叠在下面。
func duetBase() Candidate {
	return Candidate{Source: "applemusic", Lines: []Line{
		{Start: 1000, End: 6000, Text: "amber glow rising", Agent: "v1"},
		{Start: 7000, End: 12000, Text: "cedar dune fern", Agent: "v1"},
		{Start: 13000, End: 15000, Text: "grove, heath, iris", Agent: "v2"},
		{Start: 13100, End: 18000, Text: "kelp larch maple", Agent: "v1"},
		{Start: 15000, End: 17500, Text: "nettle, olive, pine", Agent: "v2"},
		{Start: 19000, End: 24000, Text: "quartz reed sage", Agent: "v1"},
	}}
}

// duetOther:别家只把甲写成主唱,乙的两句合成一段、挂成叠着的那一句的背景人声。
func duetOther(src string, bg *Vocal) Candidate {
	c := Candidate{Source: src, Lines: []Line{
		wordLine(1000, "amber glow rising"), wordLine(7000, "cedar dune fern"), wordLine(13100, "kelp larch maple"), wordLine(19000, "quartz reed sage"),
	}}
	c.Lines[2].BG = bg
	return c
}

func docBGs(doc Doc) string {
	var out []string
	for _, l := range doc.Lines {
		if l.BG != nil {
			out = append(out, bgText(l.BG))
		}
	}
	return strings.Join(out, "|")
}

// 一段背景人声对着基准两行主唱:不挂,两行主唱用它的逐字时间。
func TestBGSpanningTwoMainLinesIsTheSameVocal(t *testing.T) {
	amll := duetOther("amll", bgVocal(13000, "(grove heath iris nettle olive pine)"))
	for i := range amll.Lines[2].BG.Syl { // 一个词 660ms:后三个词从 14980 起,正好是乙的第二句
		s := &amll.Lines[2].BG.Syl[i]
		s.Start, s.End = 13000+i*660, 13660+i*660
	}
	amll.Lines[2].BG.End = 16960
	doc, err := Aggregate(Track{DurationMs: 60000}, []Candidate{duetBase(), amll}, opts())
	if err != nil {
		t.Fatal(err)
	}
	if got := docBGs(doc); got != "" {
		t.Fatalf("基准已经写成主唱行的不再挂背景人声: %q", got)
	}
	for _, c := range []struct{ line, start, end int }{{2, 13000, 14980}, {4, 14980, 16960}} {
		l := doc.Lines[c.line]
		first, last := -1, 0
		for _, p := range l.Pieces {
			if p.Timed {
				if first < 0 {
					first = p.Start
				}
				last = p.End
			}
		}
		if l.SylSource != "amll" || first != c.start || last != c.end {
			t.Errorf("第 %d 行该用那段背景人声的逐字: src=%q %d-%d", c.line, l.SylSource, first, last)
		}
	}
	if amll.Lines[2].BG == nil {
		t.Error("传进来的候选不该被改")
	}
}

// 只有逐行时间的括号(开头只知道是那一行的行首):照样认得出来;基准里没有的那一对括号留下。
func TestBGParenPartlyInMainKeepsTheRest(t *testing.T) {
	ne := duetOther("netease", &Vocal{Start: 13100, End: 18000, Text: "(grove heath iris) (willow yarrow)"})
	doc, err := Aggregate(Track{DurationMs: 60000}, []Candidate{duetBase(), ne}, opts())
	if err != nil {
		t.Fatal(err)
	}
	if got := docBGs(doc); got != "(willow yarrow)" {
		t.Fatalf("只留基准里没有的那一对括号: %q", got)
	}
	if bg := doc.Lines[3].BG; bg == nil || bg.Start <= 13100 || bg.End > 18000 {
		t.Errorf("剩下的按它在整段里的位置折算时间: %+v", bg)
	}
}

// 基准一行被别家拆成挨着的两段背景人声:合起来看,两段都不挂。
func TestBGTwoPartsMakeOneMainLine(t *testing.T) {
	base := duetBase()
	base.Lines = append(base.Lines[:2:2], Line{Start: 13000, End: 18000, Text: "grove heath iris nettle olive pine", Agent: "v2"},
		Line{Start: 13100, End: 15500, Text: "kelp larch maple", Agent: "v1"}, Line{Start: 15600, End: 18000, Text: "thistle umber vale", Agent: "v1"},
		Line{Start: 19000, End: 24000, Text: "quartz reed sage", Agent: "v1"})
	other := Candidate{Source: "netease", Lines: []Line{wordLine(1000, "amber glow rising"), wordLine(7000, "cedar dune fern"),
		wordLine(13100, "kelp larch maple"), wordLine(15600, "thistle umber vale"), wordLine(19000, "quartz reed sage")}}
	other.Lines[2].BG = bgVocal(13000, "grove heath iris")
	other.Lines[3].BG = bgVocal(15500, "nettle olive pine")
	doc, err := Aggregate(Track{DurationMs: 60000}, []Candidate{base, other}, opts())
	if err != nil {
		t.Fatal(err)
	}
	if got := docBGs(doc); got != "" {
		t.Fatalf("两段合起来就是基准那一行: %q", got)
	}
	if l := doc.Lines[2]; l.SylSource != "netease" || !l.Timed() {
		t.Errorf("那一行用两段接起来的逐字: %q", l.SylSource)
	}
}

// 这一家自己也把那一句写成了主唱(回声、和声):是两段人声,照挂。基准没有的背景人声也照挂。
func TestBGEchoOfItsOwnMainLineKept(t *testing.T) {
	full := Candidate{Source: "amll"}
	for _, l := range duetBase().Lines {
		w := wordLine(l.Start, strings.ReplaceAll(l.Text, ",", ""))
		full.Lines = append(full.Lines, w)
	}
	full.Lines[5].BG = bgVocal(20500, "(quartz reed)")
	full.Lines[0].BG = bgVocal(3000, "(willow yarrow)")
	full.Lines[3].BG = bgVocal(16500, "(nettle olive)") // 乙那一句(15000)唱过之后的回声
	doc, err := Aggregate(Track{DurationMs: 60000}, []Candidate{duetBase(), full}, opts())
	if err != nil {
		t.Fatal(err)
	}
	if got := docBGs(doc); got != "(willow yarrow)|(nettle olive)|(quartz reed)" {
		t.Fatalf("回声、和声、基准没有的都照挂: %q", got)
	}
}

// 基准那一行比这一家的主唱多几个词,多出来的就是这一家的背景人声:不再挂一遍。个别词转写不同不算。
func TestBGInlineTailInMainLine(t *testing.T) {
	base := duetBase()
	base.Lines[1].Text = "cedar dune fern, thistle umber vale"
	other := duetOther("amll", nil)
	other.Lines[1].BG = bgVocal(9000, "(thistle umber vale)")
	other.Lines[0].BG = bgVocal(3000, "(rising willow yarrow zinnia)") // 基准这一行没多写词
	doc, err := Aggregate(Track{DurationMs: 60000}, []Candidate{base, other}, opts())
	if err != nil {
		t.Fatal(err)
	}
	if got := docBGs(doc); got != "(rising willow yarrow zinnia)" {
		t.Fatalf("写在主唱行尾的那几个词不再挂一遍: %q", got)
	}
}

// 中文(按字对,繁简不同):一段对两行。
func TestBGSpanningChineseMainLines(t *testing.T) {
	base := Candidate{Source: "applemusic", Lines: []Line{
		{Start: 1000, End: 6000, Text: "甲乙丙丁戊"}, {Start: 7000, End: 12000, Text: "己庚辛壬癸"},
		{Start: 13000, End: 15000, Text: "東南西北風"}, {Start: 13100, End: 18000, Text: "子丑寅卯辰"}, {Start: 15000, End: 17500, Text: "巳午未申酉"},
	}}
	amll := Candidate{Source: "amll", Lines: []Line{{Start: 1000, End: 6000, Text: "甲乙丙丁戊"}, {Start: 7000, End: 12000, Text: "己庚辛壬癸"},
		{Start: 13100, End: 18000, Text: "子丑寅卯辰", BG: &Vocal{Start: 13000, End: 17500, Text: "(东南西北风 巳午未申酉)"}}}}
	o := opts()
	o.T2S = func(s string) string { return strings.NewReplacer("東", "东", "風", "风").Replace(s) }
	doc, err := Aggregate(Track{DurationMs: 60000}, []Candidate{base, amll}, o)
	if err != nil {
		t.Fatal(err)
	}
	if got := docBGs(doc); got != "" {
		t.Fatalf("繁简不同也认得出是同一段: %q", got)
	}
}

// 几家背景人声的去重(bgRepeatsBetter):隔一行的同一句;几声语气词遍数不同;一家拆成几段、另一家接成一段。
func TestBGRepeatsAcrossNearbyLines(t *testing.T) {
	v := func(start, end int, text string) *OutVocal {
		return &OutVocal{Start: start, End: end, Pieces: []Piece{{Text: text, Timed: true, Start: start, End: end}}}
	}
	for _, c := range []struct {
		name   string
		bgs    []*OutVocal
		chosen []int
		line   int
		want   bool
	}{
		{"隔一行、时间重叠的同一句", []*OutVocal{v(1000, 2200, "(amber glow)"), nil, v(900, 1600, "(amber glow)")}, []int{0, -1, 1}, 2, true},
		{"名次高的那份不动", []*OutVocal{v(1000, 2200, "(amber glow)"), nil, v(900, 1600, "(amber glow)")}, []int{0, -1, 1}, 0, false},
		{"时间不重叠是两遍", []*OutVocal{v(1000, 2200, "(amber glow)"), v(3000, 4000, "(amber glow)")}, []int{0, 1}, 1, false},
		{"同一家挂的不去", []*OutVocal{v(1000, 2200, "(amber glow)"), v(2000, 4000, "(amber glow)")}, []int{0, 0}, 1, false},
		{"语气词遍数不同", []*OutVocal{v(1000, 5000, "(oh, oh, oh)"), v(900, 1500, "oh, oh-oh, oh-oh")}, []int{0, 1}, 1, true},
		{"几段接成一段", []*OutVocal{v(1000, 2000, "(amber glow)"), v(3000, 4000, "(cedar dune)"), v(5000, 8000, "(fern grove)"),
			v(7000, 12000, "(amber glow) (cedar dune) (fern grove)")}, []int{0, 0, 0, 1}, 3, true},
		{"还有别的内容的留着", []*OutVocal{v(1000, 2000, "(amber)"), v(1500, 5000, "(amber cedar dune fern)")}, []int{0, 1}, 1, false},
	} {
		if got := bgRepeatsBetter(Normalizer{}, c.bgs, c.chosen, c.line); got != c.want {
			t.Errorf("%s: %v", c.name, got)
		}
	}
}
