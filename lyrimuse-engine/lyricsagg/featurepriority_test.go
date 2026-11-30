package lyricsagg

import "testing"

// 按部分覆盖名次(FeaturePriority):2026-11-30 用户定译文名次 网易云 › QQ 音乐 › Apple Music › 其余(其余照全局名次),
// 正文、逐句、逐字这些部分照旧按全局名次。正文是合成的词,译文是合成的标记,不放真实歌词。
func TestTranslationFeaturePriority(t *testing.T) {
	if got := FeaturePriority["translation"]; len(got) != 3 || got[0] != "netease" || got[1] != "qq" || got[2] != "applemusic" {
		t.Fatalf("译文名次: %v", got)
	}
	lines := []string{"amber birch cedar", "dune elm fern", "grove heath iris", "juniper kelp larch"}
	withTr := func(src string) Candidate {
		c := Candidate{Source: src}
		var tr []TimedText
		for i, l := range lines {
			c.Lines = append(c.Lines, Line{Start: 1000 + i*4000, Text: l})
			tr = append(tr, TimedText{Start: 1000 + i*4000, Text: src + " 译文 " + itoa(i+1)})
		}
		c.Trans = []TextTrack{{Lang: "zh-Hans", Lines: tr}}
		return c
	}
	run := func(o Options, cs ...Candidate) Doc {
		t.Helper()
		doc, err := Aggregate(Track{DurationMs: 60000}, cs, o)
		if err != nil {
			t.Fatal(err)
		}
		return doc
	}
	all := []Candidate{withTr("applemusic"), withTr("amll"), withTr("kugou"), withTr("qq"), withTr("netease")}
	doc := run(opts(), all...)
	if doc.TranslationSource != "netease" || doc.Lines[0].Translation != "netease 译文 1" {
		t.Errorf("译文先取网易云: %s %q", doc.TranslationSource, doc.Lines[0].Translation)
	}
	if doc.Prov.TextSource != "applemusic" || featureNamed(doc.Prov.Features, "translation").Source != "netease" {
		t.Errorf("正文照旧按全局名次(Apple Music),出处里译文记网易云: %+v", doc.Prov)
	}
	if got := run(opts(), all[:4]...).TranslationSource; got != "qq" {
		t.Errorf("没有网易云取 QQ: %s", got)
	}
	if got := run(opts(), all[:3]...).TranslationSource; got != "applemusic" {
		t.Errorf("再往后是 Apple Music: %s", got)
	}
	if got := run(opts(), all[1:3]...).TranslationSource; got != "amll" {
		t.Errorf("其余照全局名次(AMLL 在酷狗前面): %s", got)
	}
	// 不覆盖(空表)时译文跟别的部分一样按全局名次:Apple Music 第一。
	plain := opts()
	plain.FeaturePriority = map[string][]string{}
	if got := run(plain, all...).TranslationSource; got != "applemusic" {
		t.Errorf("空表就是全局名次: %s", got)
	}
	// 名次指纹把按部分覆盖的表也算进去:没有覆盖时跟只算全局名次一样,有覆盖就不一样。
	if PrioritySignatureFor(DefaultPriority, nil) != PrioritySignatureOf(DefaultPriority) ||
		PrioritySignature() == PrioritySignatureOf(DefaultPriority) ||
		PrioritySignature() != PrioritySignatureFor(DefaultPriority, FeaturePriority) {
		t.Error("名次指纹要连按部分覆盖的表一起算")
	}
	o := Options{Priority: []string{"applemusic", "amll", "netease", "qq"}, FeaturePriority: FeaturePriority}
	if o.rankFor("translation", "netease") != 0 || o.rankFor("translation", "applemusic") != 2 ||
		o.rankFor("translation", "amll") != 4 || o.rankFor("text", "netease") != 2 {
		t.Error("rankFor:表里的按表的顺序在前,其余按全局名次跟在后面;没有表的部分就是全局名次")
	}
}
