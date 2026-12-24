package lyricsagg

import "testing"

// 句尾被截短的补齐(lineends.go)。歌词全是合成的假词。

// endsCase:四行、每行 6 秒;第 1 行的三个词从 7000 起,最后一个词的结束由 lastEnd 定。
func endsWords(src string, lastEnd int) Candidate {
	c := Candidate{Source: src}
	for i, s := range parenSpecs[:4] {
		c.Lines = append(c.Lines, wordLine(1000+i*6000, s))
	}
	syl := c.Lines[1].Syl
	syl[len(syl)-1].End = lastEnd
	c.Lines[1].End = lastEnd
	return c
}

func endsPlain(src string, end int) Candidate {
	c := Candidate{Source: src}
	for i, s := range parenSpecs[:4] {
		c.Lines = append(c.Lines, Line{Start: 1000 + i*6000, Text: s})
	}
	c.Lines[1].End = end
	return c
}

func TestShortLineEnds(t *testing.T) {
	short := endsWords("soda", 0)
	short = endsWords("soda", short.Lines[1].Syl[len(short.Lines[1].Syl)-1].Start+130) // 拖长音的最后一个字只给了 130ms
	cut := short.Lines[1].End
	for _, c := range []struct {
		name  string
		cands []Candidate
		want  int
	}{
		{"官方行尾晚两秒多:补到它", []Candidate{endsPlain("applemusic", cut+2200), short}, cut + 2200},
		{"官方行尾只晚一点:不动", []Candidate{endsPlain("applemusic", cut+300), short}, cut},
		{"官方行尾越过下一行开头(叠唱):照补", []Candidate{endsPlain("applemusic", 13900), endsWords("soda", 11000)}, 13900},
		{"晚得太多(行尾填到了间奏后面):不补", []Candidate{endsPlain("applemusic", cut+4500), short}, cut},
		{"没有官方行尾:两家都说唱得更久,补到早的那个", []Candidate{endsPlain("applemusic", 0), short, endsWords("musixmatch", cut+1500), endsWords("kuwo", cut+1800)}, cut + 1500},
		{"没有官方行尾、同一个上游的两家不算两家", []Candidate{endsPlain("applemusic", 0), short, endsWords("kugou", cut+1500), endsWords("kuwo", cut+1500)}, cut},
		{"逐字 TTML 来源的字不补", []Candidate{endsPlain("applemusic", cut+2200), endsWords("amll", cut)}, cut},
	} {
		doc, err := Aggregate(Track{DurationMs: 60000}, c.cands, opts())
		if err != nil {
			t.Fatal(err)
		}
		l := doc.Lines[1]
		got := 0
		for _, p := range l.Pieces {
			if p.Timed {
				got = max(got, p.End)
			}
		}
		if got != c.want {
			t.Errorf("%s: 最后一个字到 %d, want %d", c.name, got, c.want)
		}
	}
}

func TestAgreedEnd(t *testing.T) {
	for _, c := range []struct {
		name string
		ends map[string]int
		want int
	}{
		{"两家差不多", map[string]int{"tme": 3000, "musixmatch": 3400, "soda": 1000}, 3000},
		{"只有一家晚", map[string]int{"tme": 3000, "soda": 1000}, 0},
		{"两家说的不是一回事", map[string]int{"tme": 3000, "musixmatch": 4000}, 0},
		{"取最早的一对", map[string]int{"a": 5000, "b": 5200, "c": 3000, "d": 3300}, 3000},
	} {
		if got := agreedEnd(c.ends, 2000); got != c.want {
			t.Errorf("%s: %d, want %d", c.name, got, c.want)
		}
	}
}

// 同一句副歌唱了三遍。第一遍逐字是均分的,第二遍把后面的和声也算进去了,末遍一直拖进尾奏。
// 三遍的行首都准,要核对行尾才能看出来。正文用假词。
func TestProjectedTimingAcrossRefrains(t *testing.T) {
	const hook = "松林山谷白云石桥"
	base := Candidate{Source: "applemusic", Lines: []Line{
		{Start: 1000, End: 4000, Text: "青山绿水"},
		{Start: 5000, End: 13000, Text: hook},
		{Start: 16000, End: 24000, Text: hook},
		{Start: 22000, End: 30000, Text: "(silver sky)"},
		{Start: 31000, End: 34000, Text: "小船过河"},
		{Start: 35000, End: 43000, Text: hook},
	}}
	words := func(src string, offset int) Candidate {
		c := Candidate{Source: src}
		for i, l := range base.Lines {
			if i == 3 {
				continue
			}
			durations := []int{300, 400, 500, 1800}
			if l.Text == hook {
				durations = []int{300, 400, 500, 350, 400, 1800, 450, 3800}
			}
			if src == "netease" {
				switch i {
				case 1:
					durations = []int{550, 550, 550, 550, 550, 550, 550, 555}
				case 2:
					durations = []int{300, 400, 500, 5500, 12260, 6150, 450, 200}
				case 5:
					durations = []int{5000, 5000, 5000, 5000, 5000, 5000, 5000, 5000}
				}
			}
			l.Start += offset
			l.End = l.Start
			for j, r := range []rune(l.Text) {
				l.Syl = append(l.Syl, Syllable{Start: l.End, End: l.End + durations[j], Text: string(r)})
				l.End += durations[j]
			}
			c.Lines = append(c.Lines, l)
		}
		return c
	}
	ne, qq := words("netease", 120), words("qq", -80)
	for _, player := range []string{"applemusic", "netease"} {
		doc, tt, err := AggregateDetailed(Track{PlayerSource: player, DurationMs: 80000}, []Candidate{base, ne, qq}, opts())
		if err != nil || len(doc.Lines) != 5 {
			t.Fatalf("%s: %d lines, err %v", player, len(doc.Lines), err)
		}
		shift := 0
		if player == "netease" {
			shift = 120
		}
		for i, l := range doc.Lines {
			if len(tt.Lines[l.Key]) == 0 || len(l.Pieces) < 4 {
				t.Fatalf("%s %s: 缺逐字时间", player, l.Key)
			}
			want := "netease"
			if l.Text() == hook {
				want = "qq"
				_, end := timedSpan(l.Pieces)
				if end != l.Start+8000 || l.Pieces[3].Start != l.Start+1200 {
					t.Errorf("%s %s: 主唱逐字时间不对,第 4 字 %d、行尾 %d", player, l.Key, l.Pieces[3].Start, end)
				}
			}
			if l.SylSource != want || tt.Lines[l.Key][0].Source != want {
				t.Errorf("%s %s: 逐字来源 %s、音频仲裁首选 %s, want %s", player, l.Key, l.SylSource, tt.Lines[l.Key][0].Source, want)
			}
			if end := []int{4000, 13000, 30000, 34000, 43000}[i] + shift; l.End != end {
				t.Errorf("%s %s: 行尾 %d, want %d", player, l.Key, l.End, end)
			}
		}
		if bg := doc.Lines[2].BG; bg == nil || bg.Start != 22000+shift || bg.End != 30000+shift {
			t.Errorf("%s: 和声起止 %+v", player, bg)
		}
	}
}

func TestProjectedTimingEndGuard(t *testing.T) {
	// 逐字来源只剩一家时,越过可信行尾太多就只用逐行时间。没有可靠的主唱行尾时保留原来的逐字。
	for _, c := range []struct {
		name     string
		base     Candidate
		words    Candidate
		wantEnd  int
		wantWord bool
	}{
		{"只剩错轴", endsPlain("applemusic", 9000), endsWords("qq", 20000), 9000, false},
		{"尾音略长", endsPlain("applemusic", 9000), endsWords("qq", 11300), 11300, true},
		{"官方叠唱", endsPlain("applemusic", 19500), endsWords("qq", 20000), 20000, true},
		{"缺行尾", endsPlain("applemusic", 0), endsWords("qq", 20000), 20000, true},
		{"普通逐行来源", endsPlain("netease", 9000), endsWords("qq", 20000), 20000, true},
		{"逐字 TTML", endsPlain("applemusic", 9000), endsWords("amll", 20000), 20000, true},
	} {
		doc, err := Aggregate(Track{DurationMs: 60000}, []Candidate{c.base, c.words}, opts())
		if err != nil {
			t.Fatal(err)
		}
		if l := doc.Lines[1]; l.End != c.wantEnd || l.Timed() != c.wantWord {
			t.Errorf("%s: 行尾 %d、逐字 %v, want %d / %v", c.name, l.End, l.Timed(), c.wantEnd, c.wantWord)
		}
	}
}

// 时间基准(播放器自己的逐行歌词)没给行尾时,留着正文基准的行尾,叠唱的两行不被截成首尾相接。
func TestLineEndKeptWhenTimeBaseHasNone(t *testing.T) {
	base := endsPlain("applemusic", 13800) // 第 1 行唱到第 2 行开头之后
	player := endsPlain("spotify", 0)
	for i := range player.Lines {
		player.Lines[i].Start -= 160
	}
	o := opts()
	o.Priority = append(append([]string(nil), DefaultPriority...), "spotify")
	doc, err := Aggregate(Track{DurationMs: 60000, PlayerSource: "spotify"}, []Candidate{base, player}, o)
	if err != nil {
		t.Fatal(err)
	}
	if doc.Prov.TimeBase != "spotify" || doc.Lines[1].Start != 6840 || doc.Lines[1].End != 13640 {
		t.Errorf("time base %s, line %d-%d", doc.Prov.TimeBase, doc.Lines[1].Start, doc.Lines[1].End)
	}
}

// 行内写着括号的一行,官方行尾是括号里那一句的:不拿它补主句。后面接着背景人声的,别家再说唱得久也不越过它的开头。
func TestLineEndsWithBrackets(t *testing.T) {
	cut := 8930
	inline := endsPlain("applemusic", cut+2200)
	inline.Lines[1].Text += " (willow yarrow)"
	echo := endsPlain("applemusic", 0)
	echo.Lines[1].BG = &Vocal{Start: cut + 700, End: cut + 2000, Text: "(willow yarrow)"}
	for _, c := range []struct {
		name  string
		cands []Candidate
		want  int
	}{
		{"行内括号", []Candidate{inline, endsWords("soda", cut)}, cut},
		{"后面接着背景人声", []Candidate{echo, endsWords("soda", cut), endsWords("musixmatch", cut+1500), endsWords("kuwo", cut+1800)}, cut + 700},
	} {
		doc, err := Aggregate(Track{DurationMs: 60000}, c.cands, opts())
		if err != nil {
			t.Fatal(err)
		}
		got := 0
		for _, p := range doc.Lines[1].Pieces {
			got = max(got, p.End)
		}
		if got != c.want {
			t.Errorf("%s: 最后一个字到 %d, want %d", c.name, got, c.want)
		}
	}
}

// 译文原来烘在正文里的逐行歌词(LooseLines):跟有逐字的一家比忽早忽晚,不当时间基准,哪怕它是播放器自己的;整体只差一个偏移的照用。
func TestLooseLinesAreNotTheTimeBase(t *testing.T) {
	for _, c := range []struct {
		name   string
		jitter []int
		loose  bool
		want   string
	}{
		{"忽早忽晚", []int{-900, -500, -1200, -650, -800, -400, -1100, -700}, true, "qq"},
		{"整体早一点", []int{-700, -700, -710, -700, -690, -700, -700, -700}, true, "netease"},
		{"不是烘过译文的", []int{-900, -500, -1200, -650, -800, -400, -1100, -700}, false, "netease"},
	} {
		ne, qq := take("netease", 10000, 5000, 60000, ""), take("qq", 10000, 5000, 60000, "")
		ne.LooseLines = c.loose
		for i := range ne.Lines {
			ne.Lines[i].Start += c.jitter[i]
			qq.Lines[i] = wordLine(qq.Lines[i].Start, qq.Lines[i].Text)
		}
		doc, err := Aggregate(Track{DurationMs: 60000, PlayerSource: "netease"}, []Candidate{ne, qq}, opts())
		if err != nil {
			t.Fatal(err)
		}
		if doc.Prov.TextSource != "netease" || doc.Prov.TimeBase != c.want {
			t.Errorf("%s: 正文 %s、时间 %s", c.name, doc.Prov.TextSource, doc.Prov.TimeBase)
		}
	}
}
