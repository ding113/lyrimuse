package lyricsagg

import (
	"sort"
	"strings"
)

// TextTimings 是音频仲裁要的、只有合成那一刻才有的材料:每一行(按 OutLine.Key)上投影成功的各文本来源的逐字时间,
// 按优先级排(第一个就是这一行逐字时间的来源),时间已经在终态时间轴上;Chinese 是合成时的归一化口径。合成之后存下来,
// 不用再拿一遍候选也能把一份音频对齐结果并进这份合成结果(ApplyAudio)。
type TextTimings struct {
	Chinese bool                      `json:"chinese,omitempty"`
	Lines   map[string][]SourceTiming `json:"lines,omitempty"`
}

// SourceTiming 是一个文本来源在某一行上的逐字时间(投影到基准正文上的分段)。
type SourceTiming struct {
	Source string  `json:"source"`
	Pieces []Piece `json:"pieces"`
}

// ApplyAudio 把一份音频对齐结果并进一份已经合成好的结果 d:按 tt(合成时存下的各文本来源逐字时间)逐行仲裁,规则同
// Aggregate 的 AudioTiming(applyAudio、AudioOptions):先按音频估整体(分段)偏移,把文本整体搬到音频的时间轴上,再逐行
// 比局部偏差。整首判不用模型(Applied=false:对上的行太少,或判模型错的行太多)时正文的时间一点都不动,只交回仲裁摘要;
// 用了的话行界按并进来的音节再修一遍(finishLineBounds),换成音频音节的那几行逐音节读音丢掉(对不上新的音节了,整行读音
// 留着),换成音频音节的行原来有逐音节的记成音频的,出处里逐字、逐音节两项按各行现在的来源重算。d 不改,返回新的一份;
// tt、aa 不改。
func ApplyAudio(d Doc, tt TextTimings, aa AudioAlignment, opt Options) Doc {
	lines := cloneLines(d.Lines)
	perLine := make([][]textTiming, len(lines))
	for j, l := range lines {
		for _, st := range tt.Lines[l.Key] {
			perLine[j] = append(perLine[j], textTiming{source: st.Source, family: sourceFamily(st.Source),
				pieces: append([]Piece(nil), st.Pieces...)})
		}
	}
	norm := Normalizer{T2S: opt.T2S, Chinese: tt.Chinese}
	rep := applyAudio(lines, &aa, perLine, norm, opt.AudioOpt)
	out := d
	out.Audio = &rep
	if !rep.Applied {
		return out
	}
	for j := range lines {
		if lines[j].SylSource != "audio" {
			continue
		}
		// App 交来的 atom 照 TTML 的 <span> 切(词被切成音节时在音节边界切开,10-audio-alignment.md §4):原来有逐音节的行,
		// 并进来的音频时间也是逐音节的(21-syllable-layer.md §4.6)。
		if lines[j].SubwordSource != "" {
			lines[j].SubwordSource = "audio"
		}
		// 音频的音节只带「基准正文里的那几个字」,词间空格、标点不一定在里面(对齐的一方照 TTML 的 <span> 切,空格是
		// span 之间的文本节点):按音节的时间投回这一行原来的正文,空格和标点照原样留着。投不上的(不该有)才用音节原样拼的那份。
		if pr := ProjectSyllables(d.Lines[j].Text(), timedSyllables(lines[j].Pieces), func(t int) int { return t }, norm, ProjectOptions{}); pr.OK {
			lines[j].Pieces = pr.Pieces
		}
		lines[j].TranslitPieces = nil
	}
	finishLineBounds(lines, d.DurationMs)
	out.Lines = lines
	out.Prov.Features = withSyllableFeature(d.Prov.Features, lines)
	return out
}

// timedSyllables:分段里计时的那几段当成音节(投影用)。
func timedSyllables(ps []Piece) []Syllable {
	out := make([]Syllable, 0, len(ps))
	for _, p := range ps {
		if p.Timed {
			out = append(out, Syllable{Start: p.Start, End: p.End, Text: p.Text})
		}
	}
	return out
}

// AudioTextMatches:aa 里带音节的行有几行(aligned),其中正文跟 d 里同一个 key 的那一行归一之后一样的有几行(matched)。
// 对齐结果是对着某一版正文做的;正文变了(换了正文来源、多了一行、key 挪了位)就不该再拿它来仲裁。
func AudioTextMatches(d Doc, tt TextTimings, aa AudioAlignment, opt Options) (matched, aligned int) {
	norm := Normalizer{T2S: opt.T2S, Chinese: tt.Chinese}
	byKey := make(map[string]string, len(d.Lines))
	for _, l := range d.Lines {
		byKey[l.Key] = l.Text()
	}
	for _, al := range aa.Lines {
		if len(al.Syl) == 0 {
			continue
		}
		aligned++
		var b strings.Builder
		for _, s := range al.Syl {
			b.WriteString(s.Text)
		}
		if text, ok := byKey[al.Key]; ok && norm.NormString(b.String()) == norm.NormString(text) {
			matched++
		}
	}
	return matched, aligned
}

// syllableFeature:出处里逐字那一项,按各行现在的逐字来源数(行数多的在前,一样多按名字)。一行都没有逐字时 ok=false。
func syllableFeature(out []OutLine) (FeatureProv, bool) {
	count := map[string]int{}
	total := 0
	for _, l := range out {
		if l.SylSource != "" {
			count[l.SylSource]++
			total++
		}
	}
	if total == 0 {
		return FeatureProv{}, false
	}
	srcs := sourcesByCount(count)
	note := ""
	if len(srcs) > 1 {
		note = "mixed:" + strings.Join(srcs, ",")
	}
	return FeatureProv{Name: "syllableTiming", Source: srcs[0], Coverage: ratio(total, len(out)), Note: note}, true
}

// sourcesByCount:来源名按行数从多到少排,一样多按名字。
func sourcesByCount(count map[string]int) []string {
	srcs := make([]string, 0, len(count))
	for s := range count {
		srcs = append(srcs, s)
	}
	sort.Slice(srcs, func(a, b int) bool {
		if count[srcs[a]] != count[srcs[b]] {
			return count[srcs[a]] > count[srcs[b]]
		}
		return srcs[a] < srcs[b]
	})
	return srcs
}

// withSyllableFeature:features 里逐字、逐音节那两项换成按 lines 重算的,逐音节紧跟在逐字后面;原来没有的话插在演唱者、
// 背景人声之前。重算出来没有的那一项就去掉。不改 features。
func withSyllableFeature(features []FeatureProv, lines []OutLine) []FeatureProv {
	var fresh []FeatureProv
	if f, ok := syllableFeature(lines); ok {
		fresh = append(fresh, f)
	}
	if f, ok := subwordFeature(lines); ok {
		fresh = append(fresh, f)
	}
	out := make([]FeatureProv, 0, len(features)+len(fresh))
	placed := false
	place := func() {
		if !placed {
			out = append(out, fresh...)
			placed = true
		}
	}
	for _, x := range features {
		switch x.Name {
		case "syllableTiming", "subwordTiming":
			place()
			continue
		case "agents", "backgroundVocals":
			place()
		}
		out = append(out, x)
	}
	place()
	return out
}

// cloneLines:行的深拷贝(分段、背景人声、逐音节读音各自一份),改拷贝不碰原来的。
func cloneLines(in []OutLine) []OutLine {
	out := make([]OutLine, len(in))
	for i, l := range in {
		l.Pieces = append([]Piece(nil), l.Pieces...)
		l.TranslitPieces = append([]Piece(nil), l.TranslitPieces...)
		if len(l.TranslitPieces) == 0 {
			l.TranslitPieces = nil
		}
		if l.BG != nil {
			bg := *l.BG
			bg.Pieces = append([]Piece(nil), bg.Pieces...)
			l.BG = &bg
		}
		out[i] = l
	}
	return out
}
