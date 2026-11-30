package lyricsagg

import (
	"strings"
	"testing"
)

// 逐音节层(docs/research/lyrics-rewrite/21-syllable-layer.md)的用例。正文全是合成的假词(拉丁字母拼的、汉字只用「山水木火」
// 这类单字),不放任何真实歌词。

// subwordSpecs:五行合成歌词,词用空格分、音节用 | 分。
var subwordSpecs = []string{"lu|men a|ri|on ve|lo", "so|ra mi|ne|ral tun", "ka|la|ri drift on", "pe|ra|la nim|bus ta|ro",
	"o|ri|el fen sa|li|ma"}

// specLine:按 spec 造一行,每个音节 200ms、首尾相接;whole 为真时一个词一个计时单元(时长是它几个音节之和),就是同一份
// 时间的词级写法。词尾的空格挂在词的最后一个单元上(YRC 的口径)。
func specLine(start int, spec string, whole bool) Line {
	l := Line{Start: start, Text: strings.ReplaceAll(spec, "|", "")}
	t := start
	words := strings.Fields(spec)
	for wi, w := range words {
		parts := strings.Split(w, "|")
		dur := 200
		if whole {
			dur *= len(parts)
			parts = []string{strings.Join(parts, "")}
		}
		for pi, p := range parts {
			text := p
			if pi == len(parts)-1 && wi < len(words)-1 {
				text += " "
			}
			l.Syl = append(l.Syl, Syllable{Start: t, End: t + dur, Text: text})
			t += dur
		}
	}
	l.End = t
	return l
}

// specCandidate:specs 每行一条,第 i 行从 start + 4s·i 开始。
func specCandidate(src string, start int, whole bool, specs ...string) Candidate {
	c := Candidate{Source: src}
	for i, s := range specs {
		c.Lines = append(c.Lines, specLine(start+i*4000, s, whole))
	}
	return c
}

// wordOf:一个词的几截,每截 200ms、首尾相接。
func wordOf(parts ...string) []swPiece {
	var w []swPiece
	t := 0
	for _, p := range parts {
		w = append(w, swPiece{text: []rune(p), start: t, end: t + 200})
		t += 200
	}
	return w
}

func pieceTexts(ps []Piece) []string {
	out := make([]string, len(ps))
	for i, p := range ps {
		out[i] = p.Text
	}
	return out
}

// §3.1:一个词算不算被切成了音节。
func TestSubwordJudgeWord(t *testing.T) {
	cases := []struct {
		name string
		w    []swPiece
		want wordVerdict
	}{
		{"两个音节", wordOf("lu", "men"), wordSplit},
		{"三个音节、头一截一个字母", wordOf("a", "ri", "on"), wordSplit},
		{"没切开", wordOf("drift"), wordWhole},
		{"逐字母", wordOf("s", "o", "l", "a"), wordPerLetter},
		{"切在连字符后:复合词", wordOf("well-", "known"), wordWhole},
		{"缩写尾巴", wordOf("don", "'t"), wordWhole},
		{"单独一个带附加符号的字母", wordOf("vel", "é"), wordArtifact},
		{"组合附加符号也算", wordOf("ve", "e\u0301", "ra"), wordArtifact},
		{"只有一个字母", wordOf("a"), wordSkip},
		{"不是字母文字", wordOf("山", "水"), wordSkip},
		{"只有标点的截并进相邻那截", wordOf("lu", "men", ","), wordSplit},
	}
	for _, c := range cases {
		if got := judgeWord(c.w); got != c.want {
			t.Errorf("%s: got %d want %d", c.name, got, c.want)
		}
	}
	// 零时长的截并进前一截:ve + l(0ms) + ora → vel + ora,照样算切开;词首零时长的并进后一截,剩一截就是没切开。
	zero := []swPiece{{text: []rune("ve"), start: 0, end: 200}, {text: []rune("l"), start: 200, end: 200}, {text: []rune("ora"), start: 200, end: 400}}
	if got := judgeWord(zero); got != wordSplit {
		t.Errorf("中间零时长: %d", got)
	}
	lead := []swPiece{{text: []rune("s"), start: 0, end: 0}, {text: []rune("ol"), start: 0, end: 300}}
	if got := judgeWord(lead); got != wordWhole {
		t.Errorf("词首零时长: %d", got)
	}
	// 倒序:后一截比前一截早 300ms。
	back := []swPiece{{text: []rune("lu"), start: 1000, end: 1200}, {text: []rune("men"), start: 700, end: 900}}
	if got := judgeWord(back); got != wordArtifact {
		t.Errorf("倒序: %d", got)
	}
	// 一个单元里写了两个词(中间有空格):在空格处断开,两边各算一截。
	words := lineWords([]Syllable{{0, 200, "Hel"}, {200, 600, "lo wor"}, {600, 800, "ld"}})
	if len(words) != 2 || len(words[0]) != 2 || string(words[0][1].text) != "lo" || len(words[1]) != 2 || string(words[1][0].text) != "wor" {
		t.Fatalf("lineWords: %+v", words)
	}
}

// §3.2:整首判。
func TestIsSubwordCandidate(t *testing.T) {
	if !IsSubwordCandidate(specCandidate("amll", 1000, false, subwordSpecs...)) {
		t.Error("按音节切、切开的词够多:逐音节来源")
	}
	if IsSubwordCandidate(specCandidate("applemusic", 1000, true, subwordSpecs...)) {
		t.Error("一词一段:词级")
	}
	// 只在一个拖长音的词上切开(Apple 偶尔这样):不够 3 个,还是词级。
	oneOff := specCandidate("applemusic", 1000, true, subwordSpecs...)
	oneOff.Lines[0] = specLine(1000, "lumen arion ve|lo", false)
	if IsSubwordCandidate(oneOff) {
		t.Error("只切开一个词:词级")
	}
	// 标题、署名行按字母切(每个字母一段):逐字母,不算。
	letters := specCandidate("qq", 1000, true, subwordSpecs...)
	letters.Lines[0] = specLine(1000, "s|o|l|a|r k|a|l|e|n|o", false)
	letters.Lines[1] = specLine(5000, "v|e|l|o|r|a m|i|n|o", false)
	if IsSubwordCandidate(letters) {
		t.Error("逐字母:不算逐音节")
	}
	// 重音字母被单独切出来(修词、并词留下的):不算。
	accents := specCandidate("kugou", 1000, true, subwordSpecs...)
	accents.Lines[0] = specLine(1000, "vel|é ka|ñ|ori", false)
	accents.Lines[1] = specLine(5000, "bri|ü|sel sorn", false)
	accents.Lines[2] = specLine(9000, "ta|ï|ra fen", false)
	if IsSubwordCandidate(accents) {
		t.Error("附加符号造成的断开:不算逐音节")
	}
	// 中日韩一字一段:一个字就是一个音节,不进这一层。
	han := Candidate{Source: "netease", Lines: []Line{specLine(1000, "山|水|木|火", false), specLine(5000, "金|土|日|月", false),
		specLine(9000, "风|云|雷|电", false)}}
	if IsSubwordCandidate(han) {
		t.Error("中日韩不判")
	}
}

// §4.3 情况 1:逐字层的来源本身就是逐音节来源 —— 分段原样带着词内切分,逐音节也记它;出处多一项,候选标 subword。
func TestAggregateSubwordSourceAlone(t *testing.T) {
	doc, err := Aggregate(Track{DurationMs: 60000}, []Candidate{specCandidate("amll", 1000, false, subwordSpecs...)}, opts())
	if err != nil {
		t.Fatal(err)
	}
	if PipelineVersion < 2 || doc.Prov.Pipeline != PipelineVersion {
		t.Errorf("管线版本: %d", doc.Prov.Pipeline)
	}
	for _, l := range doc.Lines {
		if l.SylSource != "amll" || l.SubwordSource != "amll" {
			t.Fatalf("每一行逐字、逐音节都取 amll: %+v", l)
		}
	}
	if got := strings.Join(pieceTexts(doc.Lines[0].Pieces), "|"); got != "lu|men| |a|ri|on| |ve|lo" {
		t.Errorf("分段: %s", got)
	}
	if f := featureNamed(doc.Prov.Features, "subwordTiming"); f.Source != "amll" || f.Coverage != 1 {
		t.Errorf("出处: %+v", f)
	}
	if len(doc.Prov.Candidates) != 1 || !doc.Prov.Candidates[0].Subword {
		t.Errorf("候选标逐音节: %+v", doc.Prov.Candidates)
	}
	// 只有词级来源时没有这一项,行上也不记。
	word, err := Aggregate(Track{DurationMs: 60000}, []Candidate{specCandidate("applemusic", 1000, true, subwordSpecs...)}, opts())
	if err != nil {
		t.Fatal(err)
	}
	if f := featureNamed(word.Prov.Features, "subwordTiming"); f.Name != "" || word.Lines[0].SubwordSource != "" || word.Prov.Candidates[0].Subword {
		t.Errorf("词级来源不出逐音节: %+v %+v", f, word.Lines[0])
	}
}

// §4.3 情况 2:Apple 一词一段(名次第一)、AMLL 按音节切(名次第二)。逐字层照旧取 Apple,词的起止是 Apple 的,词内按 AMLL
// 的时间比例切开;Apple 自己切开的词不动;AMLL 起点差太多的词不切;整行对不上的那一行不合并。
func TestAggregateMergesSubwordIntoWordLayer(t *testing.T) {
	apple := specCandidate("applemusic", 1000, true, subwordSpecs...)
	// Apple 在第一行最后一个词上自己切了一刀(拖长音),时间跟 AMLL 的不一样。
	apple.Lines[0] = Line{Start: 1000, End: 2400, Text: "lumen arion velo", Syl: []Syllable{
		{1000, 1400, "lumen "}, {1400, 2000, "arion "}, {2000, 2100, "ve"}, {2100, 2400, "lo"}}}
	amll := specCandidate("amll", 1000, false, subwordSpecs...)
	// AMLL 第一行头一个词一短一长:lu 100ms、men 400ms,整个词比 Apple 的长 100ms。
	amll.Lines[0].Syl[0] = Syllable{1000, 1100, "lu"}
	amll.Lines[0].Syl[1] = Syllable{1100, 1500, "men "}
	// 第四行最后一个词 AMLL 晚 600ms:这个词不切,同一行别的词照切。
	for k := range amll.Lines[3].Syl {
		if s := amll.Lines[3].Syl[k]; s.Text == "ta" || s.Text == "ro" {
			amll.Lines[3].Syl[k].Start, amll.Lines[3].Syl[k].End = s.Start+600, s.End+600
		}
	}
	// 第五行 AMLL 整行晚 700ms:这一行不合并。
	amll.Lines[4].Start += 700
	for k := range amll.Lines[4].Syl {
		amll.Lines[4].Syl[k].Start += 700
		amll.Lines[4].Syl[k].End += 700
	}
	doc, err := Aggregate(Track{DurationMs: 60000}, []Candidate{amll, apple}, opts())
	if err != nil {
		t.Fatal(err)
	}
	l := doc.Lines[0]
	if l.SylSource != "applemusic" || l.SubwordSource != "amll" {
		t.Fatalf("逐字取 Apple、逐音节取 AMLL: %+v", l)
	}
	want := []Piece{{Text: "lu", Timed: true, Start: 1000, End: 1080}, {Text: "men", Timed: true, Start: 1080, End: 1400}, {Text: " "},
		{Text: "a", Timed: true, Start: 1400, End: 1600}, {Text: "ri", Timed: true, Start: 1600, End: 1800}, {Text: "on", Timed: true, Start: 1800, End: 2000},
		{Text: " "}, {Text: "ve", Timed: true, Start: 2000, End: 2100}, {Text: "lo", Timed: true, Start: 2100, End: 2400}}
	if len(l.Pieces) != len(want) {
		t.Fatalf("分段: %+v", l.Pieces)
	}
	for i := range want {
		if l.Pieces[i] != want[i] {
			t.Errorf("第 %d 段: got %+v want %+v", i, l.Pieces[i], want[i])
		}
	}
	if got := strings.Join(pieceTexts(doc.Lines[3].Pieces), "|"); got != "pe|ra|la| |nim|bus| |taro" {
		t.Errorf("起点差 600ms 的词不切: %s", got)
	}
	if doc.Lines[4].SubwordSource != "" || strings.Join(pieceTexts(doc.Lines[4].Pieces), "|") != "oriel| |fen| |salima" {
		t.Errorf("整行晚 700ms:不合并: %+v", doc.Lines[4])
	}
	if f := featureNamed(doc.Prov.Features, "syllableTiming"); f.Source != "applemusic" || f.Coverage != 1 {
		t.Errorf("逐字那一项: %+v", f)
	}
	if f := featureNamed(doc.Prov.Features, "subwordTiming"); f.Source != "amll" || f.Coverage != 0.8 {
		t.Errorf("逐音节那一项: %+v", f)
	}
	for _, c := range doc.Prov.Candidates {
		if c.Subword != (c.Source == "amll") {
			t.Errorf("只有 AMLL 标逐音节: %+v", c)
		}
	}
	// TTML:同一个词的音节写成相邻的 span、中间没有空白;出处里有这一项、候选上有标记。读回来照样判成逐音节来源。
	x := WriteTTML(doc)
	for _, s := range []string{`<span begin="0:01.000" end="0:01.080">lu</span><span begin="0:01.080" end="0:01.400">men</span> <span`,
		`<lm:feature name="subwordTiming" source="amll" coverage="0.8"/>`, `subword="true"`, `itunes:timing="Word"`} {
		if !strings.Contains(x, s) {
			t.Fatalf("TTML 里缺 %q:\n%s", s, x)
		}
	}
	if strings.Count(x, `subword="true"`) != 1 {
		t.Errorf("只有 AMLL 那条候选带标记")
	}
	back, err := ReadTTML("rt", x)
	if err != nil {
		t.Fatal(err)
	}
	if len(back.Lines) != 5 || len(back.Lines[0].Syl) != 7 || !IsSubwordCandidate(back) {
		t.Errorf("读回来: %d 行,第一行 %d 段", len(back.Lines), len(back.Lines[0].Syl))
	}
}

// 合成规则的边角:两边词对不上(正文不同)不合并;逐字层自己切开的词、不是字母文字的词不细分;按比例映射。
func TestMergeSubwordEdges(t *testing.T) {
	timed := func(text string, st, en int) Piece { return Piece{Text: text, Timed: true, Start: st, End: en} }
	base := []Piece{timed("lumen", 0, 400), {Text: " "}, timed("山水", 400, 800)}
	syl := []Piece{timed("lu", 0, 100), timed("men", 100, 500), {Text: " "}, timed("山", 400, 600), timed("水", 600, 800)}
	out, ok := mergeSubword(base, syl)
	if !ok || strings.Join(pieceTexts(out), "|") != "lu|men| |山水" {
		t.Fatalf("字母文字的词按比例切开、中文那段不动(补字不在这次范围): ok=%v %+v", ok, out)
	}
	if out[0].End != 80 || out[1].Start != 80 || out[1].End != 400 {
		t.Errorf("按 AMLL 的比例映射到逐字层的起止: %+v", out[:2])
	}
	if _, ok := mergeSubword(base, []Piece{timed("lu", 0, 100), timed("men", 100, 500)}); ok {
		t.Error("两边的词数不一样:不合并")
	}
	if _, ok := mergeSubword([]Piece{timed("lumen", 0, 400)}, []Piece{timed("lu", 0, 100), timed("nar", 100, 400)}); ok {
		t.Error("两边的词对不上:不合并")
	}
	split := []Piece{timed("lum", 0, 300), timed("en", 300, 400)}
	if out, ok := mergeSubword(split, []Piece{timed("lu", 0, 100), timed("men", 100, 400)}); !ok || out[0].Text != "lum" {
		t.Errorf("逐字层自己切开的词不再细分: %+v", out)
	}
	if _, ok := subdivideWord(timed("lumen", 0, 400), []Piece{timed("lu", 200, 300), timed("men", 100, 400)}); ok {
		t.Error("倒序的不切")
	}
}

// 并音频之后:有逐音节的行换成音频音节,逐音节记成 audio;出处里逐音节那一项紧跟在逐字后面重算。
func TestApplyAudioKeepsSubwordLayer(t *testing.T) {
	c := specCandidate("amll", 10000, false, subwordSpecs...)
	textDoc, tt, err := AggregateDetailed(Track{DurationMs: 60000}, []Candidate{c}, opts())
	if err != nil {
		t.Fatal(err)
	}
	aa := AudioAlignment{Model: "ctc-test", CapturedAt: "2026-11-29T12:00:00Z"}
	for j, l := range c.Lines {
		al := AudioLine{Key: "L" + itoa(j+1), Conf: 0.9, Voiced: 0.9}
		for _, s := range l.Syl {
			al.Syl = append(al.Syl, AudioSyllable{Start: s.Start + 120, End: s.End + 120, Text: s.Text, Conf: 0.9})
		}
		al.Start, al.End = al.Syl[0].Start, al.Syl[len(al.Syl)-1].End
		aa.Lines = append(aa.Lines, al)
	}
	got := ApplyAudio(textDoc, tt, aa, opts())
	if !got.Audio.Applied || got.Lines[0].SylSource != "audio" || got.Lines[0].SubwordSource != "audio" {
		t.Fatalf("用了模型:逐字、逐音节都记 audio: %+v %+v", got.Audio, got.Lines[0])
	}
	if got := strings.Join(pieceTexts(got.Lines[0].Pieces), "|"); got != "lu|men| |a|ri|on| |ve|lo" {
		t.Errorf("音频的音节照样是逐音节: %s", got)
	}
	syl, sub := -1, -1
	for i, f := range got.Prov.Features {
		switch f.Name {
		case "syllableTiming":
			syl = i
		case "subwordTiming":
			sub = i
			if f.Source != "audio" {
				t.Errorf("逐音节那一项按并过之后的重算: %+v", f)
			}
		}
	}
	if syl < 0 || sub != syl+1 {
		t.Errorf("逐音节紧跟在逐字后面: %+v", got.Prov.Features)
	}
	if textDoc.Lines[0].SubwordSource != "amll" {
		t.Errorf("传进去的那份不改: %+v", textDoc.Lines[0])
	}
}
