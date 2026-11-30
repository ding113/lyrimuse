package lyricsagg

import (
	"encoding/json"
	"reflect"
	"strings"
	"testing"
)

// 合成词的候选:五行,每行三个词,每个词 400ms,行首从 10s 起每 4s 一行。
func synthAudioCandidate(src string, shift int) Candidate {
	words := [][]string{{"amber ", "birch ", "cedar"}, {"dune ", "elm ", "fern"}, {"grove ", "heath ", "iris"},
		{"juniper ", "kelp ", "larch"}, {"maple ", "nettle ", "oak"}}
	c := Candidate{Source: src}
	for i, ws := range words {
		c.Lines = append(c.Lines, sylLine(10000+i*4000+shift, ws...))
	}
	return c
}

// synthAlignment:按 synthAudioCandidate 的词造一份音频对齐结果,第 j 行整体平移 shifts[j] 毫秒(缺的按 0)。
func synthAlignment(conf float64, shifts ...int) AudioAlignment {
	base := synthAudioCandidate("x", 0)
	aa := AudioAlignment{Model: "ctc-test", CapturedAt: "2026-11-29T12:00:00Z"}
	for j, l := range base.Lines {
		sh := 0
		if j < len(shifts) {
			sh = shifts[j]
		}
		al := AudioLine{Key: "L" + itoa(j+1), Conf: conf, Voiced: 0.9}
		for _, s := range l.Syl {
			al.Syl = append(al.Syl, AudioSyllable{Start: s.Start + sh, End: s.End + sh, Text: s.Text, Conf: conf})
		}
		al.Start, al.End = al.Syl[0].Start, al.Syl[len(al.Syl)-1].End
		aa.Lines = append(aa.Lines, al)
	}
	return aa
}

// 引擎事后并音频(ApplyAudio,存下的逐字时间 + 对齐结果)跟一次带着 AudioTiming 的聚合是同一个结果;存下的逐字时间经过一次
// JSON 往返照样能用。
func TestApplyAudioMatchesAggregateWithAudio(t *testing.T) {
	cands := []Candidate{synthAudioCandidate("applemusic", 0), synthAudioCandidate("qq", 40)}
	aa := synthAlignment(0.9, 120, 120, 120, 120, 120)
	textDoc, tt, err := AggregateDetailed(Track{DurationMs: 60000}, cands, opts())
	if err != nil || textDoc.Audio != nil || len(tt.Lines) != len(textDoc.Lines) {
		t.Fatalf("测试前提:%v audio=%v timings=%d", err, textDoc.Audio, len(tt.Lines))
	}
	raw, _ := json.Marshal(tt)
	var stored TextTimings
	if err := json.Unmarshal(raw, &stored); err != nil {
		t.Fatal(err)
	}
	o := opts()
	o.AudioTiming = &aa
	want, err := Aggregate(Track{DurationMs: 60000}, cands, o)
	if err != nil {
		t.Fatal(err)
	}
	got := ApplyAudio(textDoc, stored, aa, opts())
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("事后并的跟聚合时并的不一样:\n got %+v\nwant %+v", got.Lines[0], want.Lines[0])
	}
	if !got.Audio.Applied || got.Lines[0].SylSource != "audio" || got.Lines[0].Pieces[0].Start != 10120 {
		t.Fatalf("偏差小用模型: %+v %+v", got.Audio, got.Lines[0])
	}
	if f := featureNamed(got.Prov.Features, "syllableTiming"); f.Source != "audio" || f.Coverage != 1 {
		t.Errorf("出处里逐字那一项按并过之后的重算: %+v", f)
	}
	if textDoc.Lines[0].SylSource != "applemusic" || textDoc.Lines[0].Pieces[0].Start != 10000 {
		t.Errorf("传进去的那份不改: %+v", textDoc.Lines[0])
	}
}

// 偏差大:两家不同上游的文本互相印证时这一行留文本,其余行用音频。
func TestApplyAudioLargeDeviationKeepsAgreeingText(t *testing.T) {
	cands := []Candidate{synthAudioCandidate("applemusic", 0), synthAudioCandidate("netease", 0)}
	textDoc, tt, err := AggregateDetailed(Track{DurationMs: 60000}, cands, opts())
	if err != nil {
		t.Fatal(err)
	}
	got := ApplyAudio(textDoc, tt, synthAlignment(0.9, 60, 60, 1500, 60, 60), opts())
	if !got.Audio.Applied || got.Lines[2].SylSource != "applemusic" || got.Lines[1].SylSource != "audio" {
		t.Fatalf("verdicts %+v", got.Audio.Verdicts)
	}
	if v := got.Audio.Verdicts[2]; v.Decision != "text" || v.Reason != "sources-agree" {
		t.Fatalf("verdict %+v", v)
	}
}

// 整首判不用模型(判模型错的行太多):正文的时间一点都不动(整体偏移也不搬),只交回摘要。
func TestApplyAudioNotAppliedLeavesTimingUntouched(t *testing.T) {
	cands := []Candidate{synthAudioCandidate("applemusic", 0), synthAudioCandidate("netease", 0)}
	textDoc, tt, err := AggregateDetailed(Track{DurationMs: 60000}, cands, opts())
	if err != nil {
		t.Fatal(err)
	}
	got := ApplyAudio(textDoc, tt, synthAlignment(0.9, 2000, 1500, 1800, 0, 0), opts())
	if got.Audio == nil || got.Audio.Applied || got.Audio.Reason != "too-many-deviations" {
		t.Fatalf("audio %+v", got.Audio)
	}
	want := textDoc
	want.Audio = got.Audio
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("不用模型时正文不该动: %+v", got.Lines[0])
	}
}

// 对齐的一方照 TTML 的 <span> 切音节,词间空格不在音节里:用了模型的行照样留着原来正文的空格(按音节时间投回原文)。
func TestApplyAudioKeepsLineSpacing(t *testing.T) {
	textDoc, tt, err := AggregateDetailed(Track{DurationMs: 60000}, []Candidate{synthAudioCandidate("applemusic", 0)}, opts())
	if err != nil {
		t.Fatal(err)
	}
	aa := synthAlignment(0.9, 100, 100, 100, 100, 100)
	for j := range aa.Lines {
		for k := range aa.Lines[j].Syl {
			aa.Lines[j].Syl[k].Text = strings.TrimSpace(aa.Lines[j].Syl[k].Text)
		}
	}
	got := ApplyAudio(textDoc, tt, aa, opts())
	if !got.Audio.Applied || got.Lines[0].SylSource != "audio" {
		t.Fatalf("audio %+v", got.Audio)
	}
	for j, l := range got.Lines {
		if l.Text() != textDoc.Lines[j].Text() {
			t.Errorf("第 %d 行正文变了: %q → %q", j+1, textDoc.Lines[j].Text(), l.Text())
		}
	}
	if p := got.Lines[0].Pieces; len(p) != 5 || p[0].Text != "amber" || p[0].Start != 10100 || p[1].Timed || p[1].Text != " " {
		t.Errorf("分段: %+v", p)
	}
}

// 对齐结果是对着另一版正文做的:带音节的行里有对不上的就数出来,引擎据此不拿它仲裁。
func TestAudioTextMatches(t *testing.T) {
	textDoc, tt, err := AggregateDetailed(Track{DurationMs: 60000}, []Candidate{synthAudioCandidate("applemusic", 0)}, opts())
	if err != nil {
		t.Fatal(err)
	}
	aa := synthAlignment(0.9)
	if m, a := AudioTextMatches(textDoc, tt, aa, opts()); m != 5 || a != 5 {
		t.Fatalf("同一版正文: %d/%d", m, a)
	}
	aa.Lines[1].Syl[0].Text = "quartz "
	aa.Lines = append(aa.Lines, AudioLine{Key: "L9"}) // 没有音节的行不算
	if m, a := AudioTextMatches(textDoc, tt, aa, opts()); m != 4 || a != 5 {
		t.Fatalf("改了一行: %d/%d", m, a)
	}
}

func featureNamed(fs []FeatureProv, name string) FeatureProv {
	for _, f := range fs {
		if f.Name == name {
			return f
		}
	}
	return FeatureProv{}
}
