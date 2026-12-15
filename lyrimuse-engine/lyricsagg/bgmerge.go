package lyricsagg

import (
	"sort"
	"strings"
)

// 背景人声按行合并(2026-11-30,06 章 §13)。原来一首歌的背景人声只取一个来源;现在每一行单独挑:这一行有背景人声的来源里,
// 结构化的(逐字 TTML 的 x-bg)在前,再按背景人声这一部分的名次,取第一家 —— 不同的行可以来自不同的来源(括号拆出来的
// 背景人声也算,第 1 步 SplitParenBackground)。
//
//   - 每家的背景人声按它自己的时间映射搬到终态时间轴上;它的一行对着正文基准两行(2:1)时,按背景人声开头落在哪一行的时间里
//     挂哪一行(原来一律挂第一行,唱在第二行的背景人声会给第一行拖一串长尾巴、跟第二行假重叠);
//   - 只有逐行时间的,借同一行别家文字一样、带逐字的那段的时间;行尾不知道的补到下一行开头,不再往后补;
//   - 跟附近一行主唱同一句、时间重叠的不挂(bgRepeatsMain);这一行主唱正文里本来就留着同一段括号(结构化来源把它判成主唱)
//     的也不挂;
//   - 这一家没写成主唱、写成了背景人声,正文基准却写成了主唱行的,先按正文基准的角色去掉(bgmain.go);
//   - 两家把同一句挂在挨着的几行(各家断行不同)、时间又重叠的,只留名次高的那家、挂在它那一行(bgRepeatsBetter)。
//
// 背景人声唱进下一行的长度只来自来源自己的数据:App 那边一行唱完要等背景人声唱完、背景人声越过下一行行首 ≥ 100 ms 算真重叠
// (LyricsSyncEngine.overlapHoldEnds、StageTimeline),这里不人为加长,免得造出假重叠。

const (
	// bgSimilarDup:两段背景人声算同一句的相似度门槛(归一后的 LineSim);名次低的那份有这么多的词在名次高的里面也算。
	bgSimilarDup = 0.8
	// bgDupReach:同一句最多隔几行去重(中间夹着很短的一行时,两家会挂到隔一行的两行上)。
	bgDupReach = 3
	// bgDupNearMs:名次低的那份把几段和声接成了一段时,名次高的那几段离它多远以内算在一起比。
	bgDupNearMs = 6000
)

// placedBG 是某个来源挂在正文基准某一行上的背景人声(终态时间轴)。worded:来源给了逐字(只有逐行时间的可以借别家的)。
type placedBG struct {
	v      *OutVocal
	worded bool
}

// bgSource 是一个有背景人声的来源:每一行挂了什么。
type bgSource struct {
	src        string
	structured bool
	placed     map[int]placedBG
}

// placeBG:一个来源的背景人声各挂到正文基准的哪一行。1:1 的挂对上的那一行;这家一行对基准两行(2:1)的按开头时间挑;
// 这家两行对基准一行(1:2)的两段都挂这一行,按时间先后拼起来。正文基准自己(isBase)照原行。
func placeBG(out []OutLine, a *aligned, f func(int) int, isBase bool) map[int]placedBG {
	placed := map[int]placedBG{}
	for _, p := range a.pairs {
		for _, ci := range p.Cand {
			if ci < 0 || ci >= len(a.c.Lines) {
				continue
			}
			v := a.c.Lines[ci].BG
			if v == nil || strings.TrimSpace(v.Text) == "" {
				continue
			}
			pb := placedBG{v: vocalPieces(*v, f), worded: len(v.Syl) > 0}
			j := p.Base[0]
			if !isBase && len(p.Base) > 1 {
				j = bgLineByTime(out, p.Base, pb.v.Start)
			}
			if prev, ok := placed[j]; ok {
				pb = mergePlacedBG(prev, pb)
			}
			placed[j] = pb
		}
	}
	return placed
}

// bgLineByTime:几行里挑背景人声开头落在它时间里的那一行(行首不晚于开头的最后一行);开头比它们都早就挂第一行。
func bgLineByTime(out []OutLine, lines []int, start int) int {
	j := lines[0]
	for _, k := range lines {
		if k >= 0 && k < len(out) && out[k].Start <= start {
			j = k
		}
	}
	return j
}

// mergePlacedBG:同一家挂到同一行的两段背景人声按时间先后接成一段(中间一个空格)。两段都有逐字才算有逐字。
func mergePlacedBG(a, b placedBG) placedBG {
	if b.v.Start < a.v.Start {
		a, b = b, a
	}
	ps := append([]Piece(nil), a.v.Pieces...)
	ps = append(ps, Piece{Text: " "})
	ps = append(ps, b.v.Pieces...)
	return placedBG{v: &OutVocal{Start: min(a.v.Start, b.v.Start), End: max(a.v.End, b.v.End), Pieces: ps}, worded: a.worded && b.worded}
}

func cloneOutVocal(v *OutVocal) *OutVocal {
	c := *v
	c.Pieces = append([]Piece(nil), v.Pieces...)
	return &c
}

// bgText:一段背景人声的文字(各段拼起来)。
func bgText(v *OutVocal) string {
	var b strings.Builder
	for _, p := range v.Pieces {
		b.WriteString(p.Text)
	}
	return b.String()
}

// bgInMainParens:这一行主唱正文里本来就留着同一段括号(结构化来源把括号判成了主唱、没拆),再挂成背景人声就显示两遍。
func bgInMainParens(norm Normalizer, line OutLine, bg *OutVocal) bool {
	key := norm.NormString(bgText(bg))
	if key == "" {
		return false
	}
	for _, m := range parenSegRe.FindAllStringSubmatch(line.Text(), -1) {
		if norm.NormString(m[1]) == key {
			return true
		}
	}
	return false
}

// pickBackgroundVocals:每一行单独挑背景人声(见文件头注),挂到 out 上:out[j].BG、BGSource,行尾包住背景人声。sources 已经
// 按优先次序排好(x-bg 的在前,再按名次)。只有逐行时间、也借不到别家背景人声的,借别家写成主唱的那几个字的时间(sung,
// parentiming.go)。返回每一行背景人声的逐字取自哪一家(只有逐行时间的为空)。
func pickBackgroundVocals(norm Normalizer, out []OutLine, sources []bgSource, sung []parenSung) []string {
	chosen := make([]int, len(out))
	bgs := make([]*OutVocal, len(out))
	sylFrom := make([]string, len(out))
	for j := range out {
		chosen[j] = -1
		for si, s := range sources {
			pb, ok := s.placed[j]
			if !ok {
				continue
			}
			bg, from := cloneOutVocal(pb.v), ""
			if pb.worded {
				from = s.src
			} else {
				// 只有逐行时间:借同一行别家文字一样、带逐字的那段的时间(内容归一后一样,文字取那一家的);没有的话借别家写成主唱的。
				key := norm.NormString(bgText(bg))
				for sk, s2 := range sources {
					if q, ok := s2.placed[j]; ok && sk != si && q.worded && key != "" && norm.NormString(bgText(q.v)) == key {
						bg, from = cloneOutVocal(q.v), s2.src
						break
					}
				}
				if t, ok := sung[j].best(); from == "" && ok && key != "" && norm.NormString(bgText(t.v)) == key {
					bg, from = cloneOutVocal(t.v), t.source
				}
			}
			if bg.End <= bg.Start {
				// 没有行尾(LRC 里单独成行的括号行):唱到下一行开始,没有下一行就到这一行的行尾。
				end := out[j].End
				if j+1 < len(out) {
					end = max(end, out[j+1].Start)
				}
				bg.End = max(bg.Start, end)
				for k := range bg.Pieces {
					if bg.Pieces[k].Timed && bg.Pieces[k].End <= bg.Pieces[k].Start {
						bg.Pieces[k].End = bg.End
					}
				}
			}
			if bgRepeatsMain(norm, out, j, bg) || bgInMainParens(norm, out[j], bg) {
				continue
			}
			chosen[j], bgs[j], sylFrom[j] = si, bg, from
			break
		}
	}
	// 挨着的几行挂了同一句(各家断行不同):只留优先的那家。
	var repeats []int
	for j := range out {
		if chosen[j] >= 0 && bgRepeatsBetter(norm, bgs, chosen, j) {
			repeats = append(repeats, j)
		}
	}
	for _, j := range repeats {
		chosen[j], bgs[j], sylFrom[j] = -1, nil, ""
	}
	for j := range out {
		if chosen[j] < 0 {
			continue
		}
		out[j].BG = bgs[j]
		out[j].BGSource = sources[chosen[j]].src
		out[j].End = max(out[j].End, bgs[j].End)
		if bgs[j].Start < out[j].Start && (j == 0 || bgs[j].Start > out[j-1].Start) {
			// 背景人声在主唱之前就开始唱(开头的括号行挂到了这一行):这一行从背景人声开唱算起,TTML 的 <p> 包住它(同 Apple 的
			// 写法);不往前越过上一行的开头。上一行的行尾要是补出来的(补到了这一行原来的开头)、它自己的主唱和背景人声早就唱完了,
			// 收回到新的开头。
			out[j].Start = bgs[j].Start
			if j > 0 && out[j-1].End > out[j].Start && lineContentEnd(out[j-1]) <= out[j].Start {
				out[j-1].End = out[j].Start
			}
		}
	}
	return sylFrom
}

// bgRepeatsBetter:第 j 行挂的背景人声,名次更高的来源在附近几行已经挂了。要跟其中一段时间重叠,并且:
//   - 归一后跟它相同或高度相似;
//   - 或者两段都只有语气词、有一样的字(几声「oh」各家写的遍数不同);
//   - 或者它的词按顺序几乎都在附近那几段里(一家拆成几段挂在几行上,另一家接成一段挂在一行上)。
//
// 反过来,名次高的只是它的一小段时不算:它还有别的内容。
func bgRepeatsBetter(norm Normalizer, bgs []*OutVocal, chosen []int, j int) bool {
	low := bgs[j]
	text := bgText(low)
	l := norm.Norm(text).R
	if len(l) == 0 {
		return false
	}
	tz := newTokenizer(norm)
	a := tz.tokens(text, 0, nil)
	var b []token
	overlaps := false
	for k := max(0, j-bgDupReach); k <= min(len(bgs)-1, j+bgDupReach); k++ {
		if k == j || chosen[k] < 0 || chosen[k] >= chosen[j] {
			continue
		}
		high := bgs[k]
		if high.Start >= low.End+bgDupNearMs || low.Start >= high.End+bgDupNearMs {
			continue
		}
		toks := tz.tokens(bgText(high), k, nil)
		b = append(b, toks...)
		if high.Start >= low.End || low.Start >= high.End {
			continue
		}
		overlaps = true
		h := norm.Norm(bgText(high)).R
		if string(l) == string(h) || LineSim(l, h) >= bgSimilarDup ||
			isInterjectionLine(text) && isInterjectionLine(bgText(high)) && sharesToken(a, toks) {
			return true
		}
	}
	if !overlaps || len(a) == 0 {
		return false
	}
	pairs, ok := alignTokens(tz, a, b, newMatcher(tz, a, b))
	got := int32(0)
	for _, p := range pairs {
		got += p.w
	}
	return ok && float64(got) >= bgSimilarDup*float64(tokensWeight(a))
}

func sharesToken(a, b []token) bool {
	for _, x := range a {
		for _, y := range b {
			if x.id == y.id {
				return true
			}
		}
	}
	return false
}

// lineContentEnd:一行真正唱到哪儿(主唱计时段和背景人声里最晚的终点);只有逐行时间的看不出来,按行首算。
func lineContentEnd(l OutLine) int {
	end := l.Start
	for _, p := range l.Pieces {
		if p.Timed {
			end = max(end, p.End)
		}
	}
	if l.BG != nil {
		end = max(end, l.BG.End)
	}
	return end
}

// bgFeature:出处里背景人声那一项:Source 是挂了最多行的那家;几家混用时 Others 记其余各家各挂了几行(行数从多到少),
// Note 照逐字那一项的写法列全部来源。一行都没有时 ok=false。
func bgFeature(out []OutLine) (FeatureProv, bool) {
	count := map[string]int{}
	for _, l := range out {
		if l.BG != nil && l.BGSource != "" {
			count[l.BGSource]++
		}
	}
	if len(count) == 0 {
		return FeatureProv{}, false
	}
	srcs := sourcesByCount(count)
	f := FeatureProv{Name: "backgroundVocals", Source: srcs[0]}
	if len(srcs) > 1 {
		f.Note = "mixed:" + strings.Join(srcs, ",")
		for _, s := range srcs[1:] {
			f.Others = append(f.Others, FeaturePart{Source: s, Lines: count[s]})
		}
	}
	return f, true
}

// sortBGSources:x-bg 的在前,其余保持传进来的次序(背景人声这一部分的名次)。
func sortBGSources(s []bgSource) {
	sort.SliceStable(s, func(a, b int) bool { return s[a].structured && !s[b].structured })
}
