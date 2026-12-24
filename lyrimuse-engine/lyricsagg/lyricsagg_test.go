package lyricsagg

import (
	"strings"
	"testing"
	"time"
)

// 测试用的逐字繁转简表:只覆盖用到的字。
var testT2STable = map[rune]rune{'過': '过', '緩': '缓', '盪': '荡', '這': '这', '個': '个', '會': '会', '們': '们',
	'愛': '爱', '說': '说', '時': '时', '聽': '听', '見': '见', '從': '从', '來': '来', '樂': '乐', '頭': '头', '雲': '云',
	'煙': '烟', '裡': '里', '於': '于', '風': '风', '夢': '梦', '終': '终', '長': '长', '還': '还', '難': '难'}

func testT2S(s string) string {
	rs := []rune(s)
	for i, r := range rs {
		if v, ok := testT2STable[r]; ok {
			rs[i] = v
		}
	}
	return string(rs)
}

var fixedNow = func() time.Time { return time.Date(2026, 11, 29, 12, 0, 0, 0, time.UTC) }

func opts() Options { return Options{T2S: testT2S, Now: fixedNow} }

func TestParseTime(t *testing.T) {
	cases := map[string]int{"0:15.813": 15813, "1:02.5": 62500, "01:02:03.456": 3723456, "12.345s": 12345,
		"350ms": 350, "12": 12000, "00:00:01:12": 1000, "1.5m": 90000}
	for in, want := range cases {
		got, ok := ParseTime(in)
		if !ok || got != want {
			t.Errorf("ParseTime(%q) = %d,%v want %d", in, got, ok, want)
		}
	}
	if FormatTime(62500) != "1:02.500" || FormatTime(3723456) != "1:02:03.456" {
		t.Errorf("FormatTime: %s %s", FormatTime(62500), FormatTime(3723456))
	}
}

func TestParseLRCMultiStampOffsetFraction(t *testing.T) {
	lines := ParseLRC("[ti:x]\n[offset:+100]\n[00:01.5][00:10.05]副歌\n[00:05.005]<00:05.10>逐<00:05.30>字\n")
	if len(lines) != 3 {
		t.Fatalf("lines = %d", len(lines))
	}
	if lines[0].Start != 1400 || lines[0].Text != "副歌" || lines[1].Start != 4905 || lines[1].Text != "逐字" || lines[2].Start != 9950 {
		t.Fatalf("got %+v", lines)
	}
}

func TestParseYRCLiteralParensAndBadPairs(t *testing.T) {
	ls := ParseYRC("[1000,3000]前(1000,500,0)我(1500,500,0)(oh)(2000,1000,0)yeah(18040,2255)!\n{\"t\":0}\n")
	if len(ls) != 1 {
		t.Fatalf("lines = %d", len(ls))
	}
	l := ls[0]
	if l.Start != 1000 || l.End != 4000 || len(l.Syl) != 3 {
		t.Fatalf("got %+v", l)
	}
	if l.Syl[0].Text != "前我" || l.Syl[1].Text != "(oh)" || l.Syl[2].Text != "yeah!" {
		t.Fatalf("syl %+v", l.Syl)
	}
}

func TestNormalize(t *testing.T) {
	n := Normalizer{T2S: testT2S, Chinese: true}
	got := n.NormString("Ｈｅｌｌｏ， 這個  世界！")
	if got != "hello这个世界" {
		t.Fatalf("got %q", got)
	}
	j := Normalizer{T2S: testT2S, Chinese: false}
	if j.NormString("カタカナ 這") != "かたかな這" {
		t.Fatalf("japanese: %q", j.NormString("カタカナ 這"))
	}
}

func rs(ss ...string) [][]rune {
	n := Normalizer{}
	out := make([][]rune, len(ss))
	for i, s := range ss {
		out[i] = n.Norm(s).R
	}
	return out
}

func TestAlignLinesSplitMerge(t *testing.T) {
	base := rs("hello darkness my old friend", "i've come to talk", "with you again")
	cand := rs("hello darkness", "my old friend", "i've come to talk with you again")
	pairs := AlignLines(base, cand, nil, nil, AlignOptions{})
	if len(pairs) != 2 || len(pairs[0].Cand) != 2 || len(pairs[1].Base) != 2 {
		t.Fatalf("pairs %+v", pairs)
	}
}

func TestEstimateTimeMapGlobalAndBlocks(t *testing.T) {
	var p [][2]int
	for i := 0; i < 10; i++ {
		p = append(p, [2]int{10000 + i*4000, 10000 + i*4000 - 300})
	}
	tm := EstimateTimeMap(p, TimeMapOptions{})
	if !tm.OK || len(tm.Blocks) != 1 || tm.Blocks[0].Offset != -300 || tm.Map(20000) != 19700 || tm.Inverse(19700) != 20000 {
		t.Fatalf("global: %+v", tm)
	}
	// 后半首整体再晚 6 秒(另一个版本的间奏更长)。
	var q [][2]int
	for i := 0; i < 12; i++ {
		off := 0
		if i >= 6 {
			off = 6000
		}
		q = append(q, [2]int{10000 + i*4000, 10000 + i*4000 + off})
	}
	tm2 := EstimateTimeMap(q, TimeMapOptions{})
	if len(tm2.Blocks) != 2 || tm2.Blocks[1].Offset != 6000 || tm2.Map(40000) != 46000 || tm2.Map(15000) != 15000 {
		t.Fatalf("blocks: %+v", tm2)
	}
}

func TestProjectWordLevelOntoTraditionalBase(t *testing.T) {
	// 基准是繁体、计时源是简体按词给时间;投影后保留"按词"的粒度,正文用基准的。
	n := Normalizer{T2S: testT2S, Chinese: true}
	syl := []Syllable{{0, 800, "荡过"}, {800, 1200, "去 "}, {1500, 2000, "缓缓"}}
	pr := ProjectSyllables("盪過去 緩緩", syl, func(x int) int { return x + 100 }, n, ProjectOptions{})
	if !pr.OK || pr.Coverage != 1 {
		t.Fatalf("projection %+v", pr)
	}
	var texts []string
	for _, p := range pr.Pieces {
		texts = append(texts, p.Text)
	}
	if strings.Join(texts, "|") != "盪過|去| |緩緩" || pr.Pieces[0].Start != 100 || pr.Pieces[3].End != 2100 {
		t.Fatalf("pieces %+v", pr.Pieces)
	}
}

func TestProjectUncoveredInterpolated(t *testing.T) {
	n := Normalizer{}
	// 计时源少了 "my" 这个词:插值到前后两词之间。
	syl := []Syllable{{0, 500, "hello "}, {1500, 2000, "friend"}}
	pr := ProjectSyllables("hello my friend", syl, func(x int) int { return x }, n, ProjectOptions{MinCoverage: 0.6})
	if !pr.OK {
		t.Fatalf("not ok %+v", pr)
	}
	var mid Piece
	for _, p := range pr.Pieces {
		if p.Text == "my" {
			mid = p
		}
	}
	if mid.Start != 500 || mid.End != 1500 {
		t.Fatalf("interpolated %+v (all %+v)", mid, pr.Pieces)
	}
}

func sylLine(start int, words ...string) Line {
	l := Line{Start: start}
	t := start
	for _, w := range words {
		l.Syl = append(l.Syl, Syllable{Start: t, End: t + 400, Text: w})
		t += 400
	}
	l.End = t
	return l
}

func appleCandidate() Candidate {
	return Candidate{Source: "applemusic", Lines: []Line{
		sylLine(10000, "Hello ", "darkness ", "my ", "old ", "friend"),
		sylLine(14000, "I've ", "come ", "to ", "talk ", "with ", "you ", "again"),
		sylLine(19000, "Because ", "a ", "vision ", "softly ", "creeping"),
		sylLine(24000, "Left ", "its ", "seeds ", "while ", "I ", "was ", "sleeping"),
	}}
}

func neteaseLate() Candidate {
	lines := []Line{{Start: 10300, Text: "Hello darkness my old friend"}, {Start: 14300, Text: "I've come to talk with you again"},
		{Start: 19300, Text: "Because a vision softly creeping"}, {Start: 24300, Text: "Left its seeds while I was sleeping"}}
	return Candidate{Source: "netease", Lines: lines, Trans: []TextTrack{{Lang: "zh", Lines: []TimedText{
		{Start: 10300, Text: "你好黑暗 我的老朋友"}, {Start: 14300, Text: "我又来和你交谈"}, {Start: 19300, Text: "因为一个幻象悄悄爬来"},
		{Start: 24300, Text: "在我熟睡时留下种子"}}}}}
}

func TestAggregatePriorityPerFeature(t *testing.T) {
	qq := neteaseLate()
	qq.Source = "qq"
	qq.Trans[0].Lines[0].Text = "QQ 的译文"
	doc, err := Aggregate(Track{DurationMs: 200000}, []Candidate{qq, neteaseLate(), appleCandidate()}, opts())
	if err != nil {
		t.Fatal(err)
	}
	if doc.Prov.TextSource != "applemusic" || doc.Prov.TimeBase != "applemusic" {
		t.Fatalf("bases %+v", doc.Prov)
	}
	if len(doc.Lines) != 4 || doc.Lines[0].SylSource != "applemusic" || doc.Lines[0].Start != 10000 {
		t.Fatalf("lines %+v", doc.Lines[0])
	}
	if doc.TranslationSource != "netease" || doc.Lines[1].Translation != "我又来和你交谈" {
		t.Fatalf("translation from %s: %q", doc.TranslationSource, doc.Lines[1].Translation)
	}
	found := false
	for _, c := range doc.Prov.Candidates {
		if c.Source == "netease" && c.Status == "aligned" && c.OffsetMs == -300 {
			found = true
		}
	}
	if !found {
		t.Fatalf("netease offset missing: %+v", doc.Prov.Candidates)
	}
}

func TestAggregatePlayerNativeTimeBase(t *testing.T) {
	doc, err := Aggregate(Track{DurationMs: 200000, PlayerSource: "netease"}, []Candidate{neteaseLate(), appleCandidate()}, opts())
	if err != nil {
		t.Fatal(err)
	}
	if doc.Prov.TimeBase != "netease" || doc.Lines[0].Start != 10300 {
		t.Fatalf("time base %s start %d", doc.Prov.TimeBase, doc.Lines[0].Start)
	}
	// Apple 的逐字跟着平移 300ms 到网易云的时间轴上。
	if p := doc.Lines[0].Pieces[0]; !p.Timed || p.Start != 10300 {
		t.Fatalf("first piece %+v", p)
	}
}

func TestAggregateRejectsOutlierAndOvershoot(t *testing.T) {
	other := Candidate{Source: "kugou", Lines: []Line{{Start: 1000, Text: "完全不同的一首歌"}, {Start: 5000, Text: "另外一段歌词内容"}, {Start: 9000, Text: "再来一句不相干"}}}
	long := neteaseLate()
	long.Source = "soda"
	long.Lines = append(long.Lines, Line{Start: 260000, Text: "extra verse"})
	doc, err := Aggregate(Track{DurationMs: 200000}, []Candidate{other, long, neteaseLate(), appleCandidate()}, opts())
	if err != nil {
		t.Fatal(err)
	}
	st := map[string]string{}
	for _, c := range doc.Prov.Candidates {
		st[c.Source] = c.Status + ":" + c.Reason
	}
	if st["kugou"] != "rejected:outlier" || st["soda"] != "rejected:duration-overshoot" {
		t.Fatalf("statuses %+v", st)
	}
}

func TestAggregateLineOnlyBaseGetsSyllablesFromLowerPriority(t *testing.T) {
	// 网易云只有逐行(简体),酷狗有逐字(繁体、整体晚 200ms):逐字取酷狗,投到网易云的正文上。
	ne := Candidate{Source: "netease", Lines: []Line{{Start: 1000, Text: "这个世界"}, {Start: 5000, Text: "从来不会说爱"}, {Start: 9000, Text: "听见风的声音"}}}
	kg := Candidate{Source: "kugou", Lines: []Line{
		{Start: 1200, Syl: []Syllable{{1200, 1500, "這"}, {1500, 1800, "個"}, {1800, 2400, "世界"}}},
		{Start: 5200, Syl: []Syllable{{5200, 5600, "從來"}, {5600, 6000, "不會"}, {6000, 6600, "說愛"}}},
		{Start: 9200, Syl: []Syllable{{9200, 9600, "聽見"}, {9600, 10000, "風的"}, {10000, 10600, "聲音"}}},
	}}
	doc, err := Aggregate(Track{DurationMs: 60000}, []Candidate{kg, ne}, opts())
	if err != nil {
		t.Fatal(err)
	}
	l := doc.Lines[0]
	if doc.Prov.TextSource != "netease" || l.SylSource != "kugou" || l.Text() != "这个世界" {
		t.Fatalf("line %+v src %s", l, doc.Prov.TextSource)
	}
	if l.Pieces[0].Text != "这" || l.Pieces[0].Start != 1000 || l.Pieces[2].Text != "世界" {
		t.Fatalf("pieces %+v", l.Pieces)
	}
}

func TestAggregateRomanizationAndSpeakers(t *testing.T) {
	ja := Candidate{Source: "netease", Lines: []Line{{Start: 1000, Text: "男：君の名は"}, {Start: 4000, Text: "女：ありがとう"}, {Start: 7000, Text: "合：さよなら"}},
		Roma: []TextTrack{{Lines: []TimedText{{Start: 1000, Text: "kimi no na wa"}, {Start: 4000, Text: "arigatou"}, {Start: 7000, Text: "sayonara"}}}}}
	doc, err := Aggregate(Track{DurationMs: 60000}, []Candidate{ja}, opts())
	if err != nil {
		t.Fatal(err)
	}
	if doc.Lang != "ja" || doc.Lines[0].Text() != "君の名は" || doc.Lines[0].Agent != "v1" || doc.Lines[1].Agent != "v2" || doc.Lines[2].Agent != "v1000" {
		t.Fatalf("lines %+v", doc.Lines)
	}
	if doc.TranslitSource != "netease" || doc.Lines[1].Translit != "arigatou" || doc.TranslitLang != "ja-Latn" {
		t.Fatalf("translit %+v", doc)
	}
}

func TestAggregateChineseSongSkipsChineseTranslation(t *testing.T) {
	ne := Candidate{Source: "netease", Lines: []Line{{Start: 1000, Text: "这个世界"}, {Start: 5000, Text: "从来不会说爱"}},
		Trans: []TextTrack{{Lang: "zh", Lines: []TimedText{{Start: 1000, Text: "这个世界"}, {Start: 5000, Text: "从来不会说爱"}}}}}
	doc, _ := Aggregate(Track{DurationMs: 60000}, []Candidate{ne}, opts())
	if doc.TranslationSource != "" {
		t.Fatalf("should skip: %s", doc.TranslationSource)
	}
}

func TestTTMLRoundTrip(t *testing.T) {
	qq := neteaseLate()
	qq.Source = "qq"
	apple := appleCandidate()
	apple.Lines[1].Agent = "v2"
	apple.Lines[2].BG = &Vocal{Start: 21000, End: 22000, Text: "(oh yeah)", Syl: []Syllable{{21000, 21500, "(oh "}, {21500, 22000, "yeah)"}}}
	doc, err := Aggregate(Track{DurationMs: 200000}, []Candidate{qq, apple}, opts())
	if err != nil {
		t.Fatal(err)
	}
	x := WriteTTML(doc)
	for _, want := range []string{`itunes:timing="Word"`, `itunes:key="L1"`, `ttm:agent="v2"`, `ttm:role="x-bg"`, `<text for="L2">我又来和你交谈</text>`, `lm:provenance`} {
		if !strings.Contains(x, want) {
			t.Fatalf("missing %q in\n%s", want, x)
		}
	}
	back, err := ReadTTML("rt", x)
	if err != nil {
		t.Fatal(err)
	}
	if len(back.Lines) != 4 || back.Lines[0].Text != "Hello darkness my old friend" || len(back.Lines[0].Syl) != 5 {
		t.Fatalf("back %+v", back.Lines[0])
	}
	if back.Lines[0].Syl[1].Start != 10400 || back.Lines[1].Agent != "v2" || back.Lines[2].BG == nil || back.Lines[2].BG.Text != "(oh yeah)" {
		t.Fatalf("back details %+v %+v", back.Lines[1], back.Lines[2].BG)
	}
	if len(back.Trans) != 1 || back.Trans[0].Lines[1].Key != "L2" || back.Trans[0].Lines[1].Text != "我又来和你交谈" {
		t.Fatalf("back trans %+v", back.Trans)
	}
}

func TestReadTTMLAMLLInlineAndLegacyPrefix(t *testing.T) {
	x := `<tt xmlns="http://www.w3.org/ns/ttml" xmlns:ttm="http://www.w3.org/ns/ttml#metadata"><body><div>
<p begin="0:15.813" end="0:21.292"><span begin="0:15.813" end="0:15.813">v1：</span><span begin="0:15.813" end="0:17.386">盪過</span><span begin="0:17.386" end="0:18.348">去 </span><span begin="0:18.577" end="0:19.011">緩緩</span><span ttm:role="x-roman">dong6 gwo3 heoi3 wun4 wun4</span><span ttm:role="x-translation" xml:lang="en">swaying by</span></p>
<p begin="0:21.534" end="0:25.846"><span begin="0:21.534" end="0:21.534">v2：</span><span begin="0:21.534" end="0:22.086">流入</span></p>
</div></body></tt>`
	c, err := ReadTTML("applemusic", x)
	if err != nil {
		t.Fatal(err)
	}
	c = Clean(c, CleanOptions{})
	if len(c.Lines) != 2 || c.Lines[0].Agent != "v1" || c.Lines[0].Text != "盪過去 緩緩" || c.Lines[1].Agent != "v2" {
		t.Fatalf("lines %+v", c.Lines)
	}
	if len(c.Roma) != 1 || c.Roma[0].Lines[0].Text != "dong6 gwo3 heoi3 wun4 wun4" || len(c.Trans) != 1 || c.Trans[0].Lang != "en" {
		t.Fatalf("tracks %+v %+v", c.Roma, c.Trans)
	}
}

// 开头第 1、3 句和歌名完全一样,每个字都有各自的起止。早期上屏时只有正文来源也要保留。
func TestAggregateSungTitleAtOpening(t *testing.T) {
	const title = "青石桥"
	hook := func(start, end int) Line {
		return Line{Start: start, End: end, Text: title, Syl: []Syllable{
			{start, start + 559, "青"}, {start + 559, start + 897, "石"}, {start + 897, end, "桥"},
		}}
	}
	base := Candidate{Source: "applemusic", Lines: []Line{
		hook(32377, 34800), {Start: 35871, Text: "春风吹过来"},
		hook(39371, 41297), {Start: 41648, Text: "河水向东"},
	}, Keys: []string{"a", "b", "c", "d"}}
	base.Roma = []TextTrack{{Lang: "zh-Latn", Lines: []TimedText{
		{Key: "a", Text: "qing shi qiao"}, {Key: "b", Text: "chun feng chui guo lai"},
		{Key: "c", Text: "qing shi qiao"}, {Key: "d", Text: "he shui xiang dong"},
	}}}
	other := Candidate{Source: "netease", Lines: []Line{
		{Start: 0, Text: title + " - 阿青"},
		{Start: 32369, Text: "青石桥 春风吹过来"}, {Start: 39363, Text: "青石桥 河水向东"},
	}}
	for _, in := range [][]Candidate{{base}, {base, other}} {
		doc, err := Aggregate(Track{Title: title, Artist: "阿青"}, in, opts())
		if err != nil || len(doc.Lines) != len(base.Lines) {
			t.Fatalf("%d sources: got %d lines, err=%v", len(in), len(doc.Lines), err)
		}
		for i, l := range doc.Lines {
			want := base.Lines[i]
			if l.Text() != want.Text || l.Start != want.Start || l.Translit != base.Roma[0].Lines[i].Text {
				t.Errorf("line %d: %+v", i, l)
			}
			if want.Text == title && (l.SylSource != "applemusic" || l.End != want.End || len(l.Pieces) != 3 || l.Pieces[1].Start != want.Syl[1].Start) {
				t.Errorf("同名歌词的逐字时间应原样保留: %+v", l)
			}
		}
	}
}

func TestCleanTitleCardsAndSungTitles(t *testing.T) {
	opt := CleanOptions{Title: "青石桥", Artist: "阿青", Artists: []string{"阿青"}}
	c := Candidate{Source: "netease", Lines: []Line{
		{Text: "青石桥"},
		{Start: 20, Text: "青石桥", Syl: []Syllable{{20, 40, "青"}, {40, 60, "石"}, {60, 80, "桥"}}},
		wordLine(1000, "青石桥 - 阿青"),
		{Start: 2500, End: 4200, Text: "青石桥", Syl: []Syllable{{2500, 2800, "青"}, {2800, 3000, "石"}, {3000, 4200, "桥"}}},
		{Start: 8000, End: 10000, Text: "青石桥"},
		{Start: 11000, Text: "松林深处"},
		{Start: 14000, Text: "青石桥", Syl: []Syllable{{14000, 14300, "青"}, {14300, 14600, "石"}, {14600, 15700, "桥"}}},
		{Start: 18000, End: 20500, Text: "青石桥", Syl: []Syllable{{18000, 20500, "青石桥"}}},
	}}
	got := Clean(c, opt).Lines
	if len(got) != 5 || got[0].Start != 2500 || got[1].Start != 8000 || got[2].Start != 11000 || got[3].Start != 14000 || got[4].Start != 18000 {
		t.Fatalf("标题卡要去掉,同名歌词要保留: %+v", got)
	}
	// 把整个前奏均分给歌名的占位时间不算演唱。
	c.Lines = []Line{{Start: 0, End: 18000, Text: "青石桥", Syl: []Syllable{{0, 6000, "青"}, {6000, 12000, "石"}, {12000, 18000, "桥"}}}}
	if len(Clean(c, opt).Lines) != 0 {
		t.Fatal("前奏里的标题卡不该显示")
	}
}

func TestCleanRepeatedCreditsAreNotSpeakers(t *testing.T) {
	c := Candidate{Source: "netease", Lines: []Line{
		{Start: 0, Text: "制作人：黎偌天"}, {Start: 1000, Text: "监制：李纤橙"},
		{Start: 17000, Text: "你的晚安 是下意识的恻隐"}, {Start: 24000, Text: "我留至夜深 治疗失眠梦呓"},
		{Start: 230000, Text: "主唱：王心怡"}, {Start: 231000, Text: "制作人：黎偌天"}, {Start: 232000, Text: "监制：李纤橙"},
	}}
	got := Clean(c, CleanOptions{})
	if len(got.Lines) != 2 {
		t.Fatalf("lines %+v", got.Lines)
	}
	for _, l := range got.Lines {
		if l.Agent != "" {
			t.Fatalf("credit label became a speaker: %+v", l)
		}
	}
}

// audioFor 按基准行(appleCandidate 的词)造一份音频对齐,每个词整体平移 shift 毫秒。
func audioFor(shift int, conf float64, lines ...int) *AudioAlignment {
	base := appleCandidate()
	aa := &AudioAlignment{Model: "test"}
	for _, j := range lines {
		l := base.Lines[j]
		al := AudioLine{Key: "L" + itoa(j+1), Conf: conf, Voiced: 0.9}
		for _, s := range l.Syl {
			al.Syl = append(al.Syl, AudioSyllable{Start: s.Start + shift, End: s.End + shift, Text: s.Text})
		}
		aa.Lines = append(aa.Lines, al)
	}
	return aa
}

func withSyl(src string, shift int) Candidate {
	c := appleCandidate()
	c.Source = src
	for i := range c.Lines {
		c.Lines[i].Start += shift
		c.Lines[i].End += shift
		for k := range c.Lines[i].Syl {
			c.Lines[i].Syl[k].Start += shift
			c.Lines[i].Syl[k].End += shift
		}
	}
	return c
}

func TestAudioSmallDeviationWins(t *testing.T) {
	o := opts()
	o.AudioTiming = audioFor(120, 0.5, 0, 1, 2, 3)
	doc, _ := Aggregate(Track{DurationMs: 200000}, []Candidate{appleCandidate()}, o)
	if doc.Audio == nil || !doc.Audio.Applied || doc.Lines[0].SylSource != "audio" || doc.Lines[0].Pieces[0].Start != 10120 {
		t.Fatalf("audio %+v line %+v", doc.Audio, doc.Lines[0])
	}
}

func TestAudioLargeDeviationAgainstAgreeingSources(t *testing.T) {
	// Apple 与网易云(不同上游)逐字一致,只有一行音频偏了 1.5 秒:这一行保留文本,其余三行用音频。
	o := opts()
	aa := audioFor(80, 0.9, 0, 1, 2, 3)
	for k := range aa.Lines[2].Syl {
		aa.Lines[2].Syl[k].Start += 1500
		aa.Lines[2].Syl[k].End += 1500
	}
	o.AudioTiming = aa
	doc, _ := Aggregate(Track{DurationMs: 200000}, []Candidate{appleCandidate(), withSyl("netease", 0)}, o)
	if !doc.Audio.Applied || doc.Lines[2].SylSource != "applemusic" || doc.Lines[1].SylSource != "audio" {
		t.Fatalf("verdicts %+v", doc.Audio.Verdicts)
	}
	if v := doc.Audio.Verdicts[2]; v.Decision != "text" || v.Reason != "sources-agree" {
		t.Fatalf("verdict %+v", v)
	}
}

func TestAudioGlobalOffsetFollowsAudio(t *testing.T) {
	// 文本整体比音频早 1.2 秒(两家文本互相一致):整体偏移以音频为准,逐行再比局部偏差。
	o := opts()
	o.AudioTiming = audioFor(1200, 0.6, 0, 1, 2, 3)
	doc, _ := Aggregate(Track{DurationMs: 200000}, []Candidate{appleCandidate(), withSyl("kugou", 300)}, o)
	if !doc.Audio.Applied || doc.Audio.OffsetMs != 1200 || doc.Lines[0].Start != 11200 || doc.Lines[0].SylSource != "audio" {
		t.Fatalf("audio %+v line %+v", doc.Audio, doc.Lines[0])
	}
}

func TestAudioMatchesSecondSourceWhenSourcesDisagree(t *testing.T) {
	// Apple 只有第 3 行整体偏了 1.2 秒,酷狗这一行是对的,音频跟酷狗一致:这一行用音频。
	o := opts()
	o.AudioTiming = audioFor(0, 0.6, 0, 1, 2, 3)
	apple := appleCandidate()
	for k := range apple.Lines[2].Syl {
		apple.Lines[2].Syl[k].Start += 1200
		apple.Lines[2].Syl[k].End += 1200
	}
	doc, _ := Aggregate(Track{DurationMs: 200000}, []Candidate{apple, withSyl("kugou", 0)}, o)
	if v := doc.Audio.Verdicts[2]; !doc.Audio.Applied || v.Decision != "audio" || v.Reason != "audio-matches-kugou" {
		t.Fatalf("verdicts %+v", doc.Audio.Verdicts)
	}
}

func TestAudioSingleSourceConfidence(t *testing.T) {
	// 只有一家文本,第 1 行音频偏了 900ms(其余行吻合):高置信度信音频,低置信度留文本。
	mk := func(conf float64) *AudioAlignment {
		aa := audioFor(0, conf, 0, 1, 2, 3)
		for k := range aa.Lines[0].Syl {
			aa.Lines[0].Syl[k].Start += 900
			aa.Lines[0].Syl[k].End += 900
		}
		return aa
	}
	o := opts()
	o.AudioTiming = mk(0.95)
	doc, _ := Aggregate(Track{DurationMs: 200000}, []Candidate{appleCandidate()}, o)
	if !doc.Audio.Applied || doc.Lines[0].SylSource != "audio" {
		t.Fatalf("high conf: %+v", doc.Audio)
	}
	o.AudioTiming = mk(0.4)
	doc, _ = Aggregate(Track{DurationMs: 200000}, []Candidate{appleCandidate()}, o)
	if !doc.Audio.Applied || doc.Lines[0].SylSource != "applemusic" || doc.Lines[1].SylSource != "audio" {
		t.Fatalf("low conf: %+v", doc.Audio.Verdicts)
	}
}

func TestAudioTooManyDeviationsRejectedWholesale(t *testing.T) {
	// 三行各自乱偏(不是整体偏移),只有一家文本、置信度低:超过 30% 的行判模型错,整首不用。
	o := opts()
	aa := audioFor(0, 0.3, 0, 1, 2, 3)
	for li, sh := range []int{0, 1500, -1400, 2000} {
		for k := range aa.Lines[li].Syl {
			aa.Lines[li].Syl[k].Start += sh
			aa.Lines[li].Syl[k].End += sh
		}
	}
	o.AudioTiming = aa
	doc, _ := Aggregate(Track{DurationMs: 200000}, []Candidate{appleCandidate()}, o)
	if doc.Audio.Applied || doc.Audio.Reason != "too-many-deviations" {
		t.Fatalf("audio %+v", doc.Audio)
	}
}

func TestAudioTextChangedLineIgnored(t *testing.T) {
	o := opts()
	aa := audioFor(50, 0.9, 0, 1, 2, 3)
	aa.Lines[0].Syl[0].Text = "Goodbye "
	o.AudioTiming = aa
	doc, _ := Aggregate(Track{DurationMs: 200000}, []Candidate{appleCandidate()}, o)
	if doc.Audio.Verdicts[0].Reason != "text-changed" || doc.Lines[0].SylSource != "applemusic" || doc.Lines[1].SylSource != "audio" {
		t.Fatalf("verdicts %+v", doc.Audio.Verdicts)
	}
}

func TestReadTTMLPrefixTextAndMissingEnd(t *testing.T) {
	x := `<tt xmlns="http://www.w3.org/ns/ttml"><body><div>
<p begin="0:01.000" end="0:03.000">“<span begin="0:01.000">Hel</span><span begin="0:01.400" end="0:01.800">lo</span></p></div></body></tt>`
	c, _ := ReadTTML("x", x)
	if len(c.Lines) != 1 || c.Lines[0].Text != "“Hello" || c.Lines[0].Syl[0].Text != "“Hel" || c.Lines[0].Syl[0].End != 1400 {
		t.Fatalf("%+v", c.Lines)
	}
}

func TestSpeakerLabelsCanonicalAndGate(t *testing.T) {
	c := Candidate{Source: "netease", Lines: []Line{
		{Start: 1000, Text: "男声：第一句"}, {Start: 2000, Text: "男：第二句"}, {Start: 3000, Text: "女声：第三句"}, {Start: 4000, Text: "合唱：第四句"},
	}}
	got := Clean(c, CleanOptions{})
	if got.Lines[0].Agent != got.Lines[1].Agent || got.Lines[2].Agent == got.Lines[0].Agent || got.Lines[3].Agent != "v1000" {
		t.Fatalf("%+v", got.Lines)
	}
	// 只出现一次的陌生前缀不认(像正文里的"注意：")。
	d := Clean(Candidate{Source: "qq", Lines: []Line{{Start: 1000, Text: "注意：别走"}, {Start: 2000, Text: "我在这里"}}}, CleanOptions{})
	if d.Lines[0].Agent != "" || d.Lines[0].Text != "注意：别走" {
		t.Fatalf("%+v", d.Lines)
	}
}

func TestGarbledCandidateRejected(t *testing.T) {
	bad := neteaseLate()
	bad.Source = "deezer"
	for i := range bad.Lines {
		bad.Lines[i].Text = "Ã¤Ã¶ " + bad.Lines[i].Text + " â€™"
	}
	doc, _ := Aggregate(Track{DurationMs: 200000}, []Candidate{appleCandidate(), bad}, opts())
	for _, c := range doc.Prov.Candidates {
		if c.Source == "deezer" && c.Reason != "garbled-text" {
			t.Fatalf("%+v", c)
		}
	}
}

func TestOverlapGradingTrimsNoiseKeepsRealOverlap(t *testing.T) {
	c := Candidate{Source: "applemusic", Lines: []Line{
		{Start: 1000, End: 4050, Text: "第一句歌词"}, // 跟下一句重叠 50ms:噪声,裁掉
		{Start: 4000, End: 9000, Text: "第二句歌词"}, // 跟下一句重叠 2 秒:有意的
		{Start: 7000, End: 12000, Text: "第三句歌词"},
	}}
	doc, _ := Aggregate(Track{DurationMs: 60000}, []Candidate{c}, opts())
	if doc.Lines[0].End != 4000 || doc.Lines[1].End != 9000 {
		t.Fatalf("%+v", doc.Lines)
	}
}
