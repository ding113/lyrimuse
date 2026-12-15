package lyricsagg

import "testing"

// 正文基准是不是正在放的这一份录音(recording.go)。歌词全是合成的假词。

var recordingLines = []string{"amber glow rising", "cedar dune fern", "grove heath iris", "kelp larch maple", "nettle olive pine", "quartz reed sage",
	"thistle umber vale", "willow yarrow zinnia"}

// take:一份录音的歌词:每行隔 stepMs、第一行 firstMs 起,自报曲长 durMs、专辑 album。
func take(src string, firstMs, stepMs, durMs int, album string) Candidate {
	c := Candidate{Source: src, Meta: Meta{DurationMs: durMs, Album: album}}
	for i, s := range recordingLines {
		c.Lines = append(c.Lines, Line{Start: firstMs + i*stepMs, Text: s})
	}
	return c
}

func TestRecordingCheck(t *testing.T) {
	const playing = 60000
	type want struct {
		text, time string
		first      int
	}
	other := take("applemusic", 10000, 6000, 48000, "Single") // 另一份录音:更快、更短
	for _, c := range []struct {
		name  string
		track Track
		cands []Candidate
		want  want
	}{
		{"基准曲长差得远、两家对得上又一致:按那两家的时间轴,正文一样的还用基准的", Track{DurationMs: playing},
			[]Candidate{take("applemusic", 5000, 6000, 63000, ""), take("netease", 3000, 6000, 60000, ""), take("qq", 3100, 6000, 60000, "")},
			want{"applemusic", "netease", 3000}},
		{"基准是另一种速度的重录版:连正文一起换", Track{DurationMs: playing},
			[]Candidate{other, take("netease", 3000, 7000, 60000, ""), take("musixmatch", 3100, 7000, 60000, "")},
			want{"netease", "netease", 3000}},
		{"基准曲长对得上:别家再多也不换", Track{DurationMs: playing},
			[]Candidate{take("applemusic", 5000, 6000, 60000, ""), take("netease", 3000, 6000, 60000, ""), take("qq", 3100, 6000, 60000, ""), take("soda", 3000, 6000, 60000, "")},
			want{"applemusic", "applemusic", 5000}},
		{"对得上的只有一家、基准只差一点:不换", Track{DurationMs: playing},
			[]Candidate{take("applemusic", 5000, 6000, 63000, ""), take("netease", 3000, 6000, 60000, "")},
			want{"applemusic", "applemusic", 5000}},
		{"对得上的只有一家、基准差得很远:换", Track{DurationMs: playing},
			[]Candidate{take("applemusic", 5000, 6000, 66000, ""), take("netease", 3000, 6000, 60000, "")},
			want{"applemusic", "netease", 3000}},
		{"同一个上游的两家只算一家", Track{DurationMs: playing},
			[]Candidate{take("applemusic", 5000, 6000, 63000, ""), take("qq", 3000, 6000, 60000, ""), take("kugou", 3000, 6000, 60000, "")},
			want{"applemusic", "applemusic", 5000}},
		{"对得上的几家跟基准的时间轴一致:不换", Track{DurationMs: playing},
			[]Candidate{take("applemusic", 3000, 6000, 66000, ""), take("netease", 3100, 6000, 60000, ""), take("qq", 2900, 6000, 60000, "")},
			want{"applemusic", "applemusic", 3000}},
		{"播放器认定的那一条就是基准:曲长对不上也不换", Track{DurationMs: playing, PlayerSource: "applemusic"},
			[]Candidate{take("applemusic", 5000, 6000, 66000, ""), take("netease", 3000, 6000, 60000, ""), take("qq", 3100, 6000, 60000, "")},
			want{"applemusic", "applemusic", 5000}},
		{"曲长不知道:专辑不是这一张、别家是而且一致,换", Track{Album: "Ideas"},
			[]Candidate{other, take("netease", 3000, 7000, 60000, "Ideas"), take("qq", 3100, 7000, 60000, "Ideas (Explicit)")},
			want{"netease", "netease", 3000}},
		{"曲长不知道、专辑就是这一张:不换", Track{Album: "Ideas"},
			[]Candidate{take("applemusic", 5000, 6000, 48000, "Ideas - EP"), take("netease", 3000, 6000, 60000, "Ideas"), take("qq", 3100, 6000, 60000, "Ideas")},
			want{"applemusic", "applemusic", 5000}},
		{"曲长、专辑都不知道:不换", Track{},
			[]Candidate{take("applemusic", 5000, 6000, 48000, ""), take("netease", 3000, 6000, 60000, ""), take("qq", 3100, 6000, 60000, "")},
			want{"applemusic", "applemusic", 5000}},
	} {
		doc, err := Aggregate(c.track, c.cands, opts())
		if err != nil {
			t.Fatalf("%s: %v", c.name, err)
		}
		if got := (want{doc.Prov.TextSource, doc.Prov.TimeBase, doc.Lines[0].Start}); got != c.want {
			t.Errorf("%s: got %+v, want %+v", c.name, got, c.want)
		}
	}
}

// 换了正文基准之后,原来那家在出处里记成另一份录音。
func TestRecordingCheckReason(t *testing.T) {
	doc, err := Aggregate(Track{DurationMs: 60000}, []Candidate{take("applemusic", 10000, 6000, 48000, ""), take("netease", 3000, 7000, 60000, ""),
		take("qq", 3100, 7000, 60000, "")}, opts())
	if err != nil {
		t.Fatal(err)
	}
	for _, p := range doc.Prov.Candidates {
		if p.Source == "applemusic" && p.Reason != "other-recording" {
			t.Errorf("出处: %+v", p)
		}
	}
}

func TestAlbumCore(t *testing.T) {
	for in, want := range map[string]string{
		"Ideas - Single": "Ideas", "Ideas (Explicit)": "Ideas", "Ideas (Deluxe Edition) - EP": "Ideas", "Ideas (2nd Edition)": "Ideas",
		"Ideas (sunset sessions) - EP": "Ideas (sunset sessions)", "Ideas (Live)": "Ideas (Live)", "(Explicit)": "(Explicit)", "": "",
	} {
		if got := albumCore(in); got != want {
			t.Errorf("albumCore(%q) = %q, want %q", in, got, want)
		}
	}
}

// 版本闸有疑问的(Questioned):时间轴跟没有疑问的来源逐行对得上就照常用,名次高的连正文也用它的;对不上的剔除、原因照记;全都有疑问时不合成。
func TestQuestionedVersionCheckedByTimeline(t *testing.T) {
	words := func(src string, firstMs, stepMs int) Candidate {
		c := take(src, firstMs, stepMs, 60000, "")
		for i := range c.Lines {
			c.Lines[i] = wordLine(c.Lines[i].Start, c.Lines[i].Text)
		}
		c.Questioned = "version-mismatch"
		return c
	}
	drift := words("kugou", 5000, 6000) // 另一场演出:每一句早晚不一
	for i := range drift.Lines {
		for k := range drift.Lines[i].Syl {
			drift.Lines[i].Syl[k].Start += i % 3 * 450
			drift.Lines[i].Syl[k].End += i % 3 * 450
		}
		drift.Lines[i].Start += i % 3 * 450
	}
	longer := words("qq", 5200, 6000)
	longer.Meta.DurationMs = 64000
	apple := take("applemusic", 5100, 6000, 60000, "")
	apple.Questioned = "version-mismatch"
	for _, c := range []struct {
		name            string
		cands           []Candidate
		text, syllables string
		rejected        string
	}{
		{"同一条时间轴", []Candidate{take("applemusic", 5000, 6000, 60000, ""), words("qq", 5200, 6000)}, "applemusic", "qq", ""},
		{"整体差十几秒(剪掉了开头)", []Candidate{take("applemusic", 17000, 5000, 60000, ""), words("qq", 5000, 5000)}, "applemusic", "", "qq"},
		{"时间轴一样、自报曲长差四秒", []Candidate{take("applemusic", 5000, 6000, 60000, ""), longer}, "applemusic", "", "qq"},
		{"另一场演出", []Candidate{take("applemusic", 5000, 6000, 60000, ""), drift}, "applemusic", "", "kugou"},
		{"名次高的核对过了照样当正文", []Candidate{take("netease", 5000, 6000, 60000, ""), apple}, "applemusic", "", ""},
	} {
		doc, err := Aggregate(Track{DurationMs: 60000}, c.cands, opts())
		if err != nil {
			t.Fatalf("%s: %v", c.name, err)
		}
		if doc.Prov.TextSource != c.text || doc.Lines[0].SylSource != c.syllables {
			t.Errorf("%s: 正文 %s、逐字 %q", c.name, doc.Prov.TextSource, doc.Lines[0].SylSource)
		}
		for _, p := range doc.Prov.Candidates {
			if (p.Status == "rejected") != (p.Source == c.rejected) || p.Status == "rejected" && p.Reason != "version-mismatch" {
				t.Errorf("%s: 出处 %+v", c.name, p)
			}
		}
	}
	if _, err := Aggregate(Track{DurationMs: 60000}, []Candidate{apple, words("qq", 5200, 6000)}, opts()); err != ErrNoCandidates {
		t.Errorf("全都有疑问: %v", err)
	}
}
