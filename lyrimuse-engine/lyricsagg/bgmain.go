package lyricsagg

import (
	"strings"
)

// 同一段人声,两家写成了两种角色(25-recording-and-roles.md §1)。对唱、叠唱的歌里,正文基准把另一个人唱的几句写成
// 单独的主唱行,别家把它们写成主句下面的背景人声(x-bg 或者括号),断句还常常不一样:一段背景人声对着基准两三行。两边都留,
// 同一段人声就在屏上出现两遍。bgRepeatsMain 只认「整段跟一行主句一字不差、同时开始」,一段对几行的、只有逐行时间(开头不准)的
// 都认不出来。
//
// 判据不是文字像不像,是这一家自己有没有把那一句写成主唱:基准的一行(或者一行里的几个词)在这一家的主唱里没有、却在它同一时刻的
// 背景人声里有,就是同一段人声换了个角色。这一家主唱、背景人声都写了的(回声、和声)是两段人声,照挂。
//
// 认出来以后角色照正文基准:背景人声里重复的那一部分去掉(整段重复就整段不挂),它的逐字时间给基准那一行用 —— 基准这几行在这一家
// 没有对应的主唱行,不这样就只剩逐行时间。

const (
	// bgMainSlackMs:背景人声跟基准那一行的时间差这么多以内算同一时刻(两家的行首、行尾本来就有出入)。
	bgMainSlackMs = 1000
	// bgMainPairMs:行对齐把基准一行配给了这一家的某一行主唱、两边却差出这么多:多半是配到了重复句的另一遍,不算这一家写了这一句。
	bgMainPairMs = 4000
	// bgMainOpenEndMs:没有行尾的行(LRC)按唱这么久算。
	bgMainOpenEndMs = 8000
	// bgMainLineShare:基准一行里这一家主唱没写的部分,至少这么多在背景人声里,才算同一段人声。一行可以对着挨着的几段背景人声。
	bgMainLineShare = 0.6
	// bgMainInlineShare:基准那一行这一家也写了主唱、只是少几个词时,背景人声至少这么多是那几个词才算(个别词转写不同不算)。
	bgMainInlineShare = 0.6
	// bgMainKeepShare:一段(一对括号里的,或者没有括号的整段)去掉重复的部分以后,剩下的不到这么多就整段不要(少一个语气词、个别词
	// 转写不同)。没碰到的段原样留着。
	bgMainKeepShare = 0.5
)

// bgPart 是一段要核对的背景人声:在候选的哪一行、原文(有逐字时是计时单元连起来的)、各词在原文里的位置和属于第几段、基准里跟它
// 同一时刻又缺在这一家主唱里的行。
type bgPart struct {
	line   int
	v      *Vocal
	text   string
	end    int // 补好的行尾
	toks   []token
	spans  [][2]int
	starts []int
	near   map[int]bool
	drop   []bool
}

// claimMainFromBG 把候选 a 的背景人声里跟正文基准主唱重复的部分去掉(改的是 a.c 自己的一份行,不动传进来的候选),并把重复部分的
// 逐字时间按基准行记进 a.bgSyl。时间一律换到基准的时间轴上比。
func claimMainFromBG(base Candidate, a *aligned, norm Normalizer) {
	if !a.timing || !hasBG(a.c) {
		return
	}
	tz := newTokenizer(norm)
	memo := map[int][]token{}
	missingIn := func(k int) []token {
		t, ok := memo[k]
		if !ok {
			t = missingFromMain(tz, base, a, k)
			memo[k] = t
		}
		return t
	}
	lineEnd := func(k int) int {
		l := base.Lines[k]
		if l.End > l.Start {
			return l.End
		}
		for n := k + 1; n < len(base.Lines); n++ {
			if base.Lines[n].Start > l.Start {
				return min(base.Lines[n].Start, l.Start+bgMainOpenEndMs)
			}
		}
		return l.Start + bgMainOpenEndMs
	}
	// 一段背景人声可以对着基准几行,基准一行也可以对着挨着的几段:同一时刻碰得到的背景人声和基准行连成一组,一组一起对。
	var groups [][]*bgPart
	reach := map[int]bool{} // 最后一组碰到的基准行
	for ci, l := range a.c.Lines {
		if l.BG == nil || strings.TrimSpace(l.BG.Text) == "" {
			continue
		}
		p := &bgPart{line: ci, v: l.BG, text: l.BG.Text, end: l.BG.End, near: map[int]bool{}}
		if len(l.BG.Syl) > 0 {
			p.text = joinSyllables(l.BG.Syl)
		}
		if p.end <= p.v.Start {
			p.end = p.v.Start + bgMainOpenEndMs
			if ci+1 < len(a.c.Lines) && a.c.Lines[ci+1].Start > p.v.Start {
				p.end = min(p.end, a.c.Lines[ci+1].Start)
			}
		}
		from, to := a.tm.Map(p.v.Start)-bgMainSlackMs, a.tm.Map(p.end)+bgMainSlackMs
		joins := false
		for k := range base.Lines {
			if base.Lines[k].Start <= to && lineEnd(k) >= from && len(missingIn(k)) > 0 {
				p.near[k] = true
				joins = joins || reach[k]
			}
		}
		if len(p.near) == 0 {
			continue
		}
		p.toks, p.spans = tz.tokenSpans(p.text, 0, nil, nil)
		p.starts = tokenStarts(p.v.Syl, p.spans)
		p.drop = make([]bool, len(p.toks))
		if joins {
			groups[len(groups)-1] = append(groups[len(groups)-1], p)
		} else {
			groups = append(groups, []*bgPart{p})
			reach = map[int]bool{}
		}
		for k := range p.near {
			reach[k] = true
		}
	}
	lines := append([]Line(nil), a.c.Lines...)
	changed := false
	for _, g := range groups {
		claimGroup(tz, base, a, g, missingIn, lineEnd)
		for _, p := range g {
			if v, ok := p.remainder(); ok {
				lines[p.line].BG, changed = v, true
			}
		}
	}
	if changed {
		a.c.Lines = lines
	}
}

// claimGroup 对一组背景人声和它们碰得到的基准行,标出各段里跟基准主唱重复的词,整行都由背景人声写出来的基准行记下逐字时间。
func claimGroup(tz *tokenizer, base Candidate, a *aligned, g []*bgPart, missingIn func(int) []token, lineEnd func(int) int) {
	var bg, pool []token
	var at [][2]int // bg 的每个词在第几段的第几个词
	lines := map[int]bool{}
	for pi, p := range g {
		for t := range p.toks {
			bg = append(bg, p.toks[t])
			at = append(at, [2]int{pi, t})
		}
		for k := range p.near {
			lines[k] = true
		}
	}
	for k := range base.Lines {
		if lines[k] {
			pool = append(pool, missingIn(k)...)
		}
	}
	pairs, ok := alignTokens(tz, bg, pool, newMatcher(tz, bg, pool))
	if !ok {
		return
	}
	type run struct {
		first, last int
		got         int32
	}
	runs := map[int]map[int]*run{} // 基准行 → 第几段 → 对上的那一截
	got := map[int]int32{}
	for _, x := range pairs {
		k, pi, t := int(pool[x.b].line), at[x.a][0], at[x.a][1]
		p := g[pi]
		if !p.near[k] {
			continue
		}
		if p.starts != nil {
			s := a.tm.Map(p.starts[t])
			if s < base.Lines[k].Start-bgMainSlackMs || s > max(lineEnd(k), base.Lines[k].Start+bgMainOpenEndMs) {
				continue
			}
		}
		if runs[k] == nil {
			runs[k] = map[int]*run{}
		}
		r := runs[k][pi]
		if r == nil {
			r = &run{first: t, last: t}
			runs[k][pi] = r
		}
		r.first, r.last, r.got = min(r.first, t), max(r.last, t), r.got+x.w
		got[k] += x.w
	}
	for k, parts := range runs {
		want := missingIn(k)
		if float64(got[k]) < bgMainLineShare*float64(tokensWeight(want)) {
			continue
		}
		whole := len(want) == len(tz.tokens(base.Lines[k].Text, k, nil))
		worded := true
		var syl []Syllable
		for pi, p := range g {
			r := parts[pi]
			if r == nil {
				continue
			}
			if !whole && float64(r.got) < bgMainInlineShare*float64(tokensWeight(p.toks)) {
				continue
			}
			for t := r.first; t <= r.last; t++ {
				p.drop[t] = true
			}
			worded = worded && len(p.v.Syl) > 0
			syl = append(syl, syllablesOver(p.v.Syl, p.spans[r.first][0], p.spans[r.last][1])...)
		}
		if whole && worded && len(syl) > 0 {
			if a.bgSyl == nil {
				a.bgSyl = map[int][]Syllable{}
			}
			a.bgSyl[k] = syl
		}
	}
}

// remainder:去掉重复的词以后剩下的背景人声(nil = 整段不要)。没有要去的词时 ok 为假。
func (p *bgPart) remainder() (v *Vocal, ok bool) {
	// 一对括号算一段,括号外连着的算一段。
	seg := make([]int, len(p.toks))
	n, t := 0, 0
	for i, r := range p.text {
		for t < len(p.spans) && p.spans[t][0] <= i {
			seg[t] = n
			t++
		}
		if strings.ContainsRune("()（）", r) {
			n++
		}
	}
	gone, all := map[int]int32{}, map[int]int32{}
	for t := range p.toks {
		all[seg[t]] += p.toks[t].w
		if p.drop[t] {
			gone[seg[t]] += p.toks[t].w
		}
	}
	if len(gone) == 0 {
		return nil, false
	}
	left := false
	for t := range p.toks {
		s := seg[t]
		if gone[s] > 0 && float64(all[s]-gone[s]) < bgMainKeepShare*float64(all[s]) {
			p.drop[t] = true
		}
		left = left || !p.drop[t]
	}
	if !left {
		return nil, true
	}
	return trimVocal(*p.v, p.text, p.end, p.spans, p.drop), true
}

// missingFromMain:基准第 k 行的词里,这一家对上的主唱行没有写的(没对上、或者对到很远的另一遍上时是整行)。
func missingFromMain(tz *tokenizer, base Candidate, a *aligned, k int) []token {
	own := tz.tokens(base.Lines[k].Text, k, nil)
	p, ok := a.byBase[k]
	if !ok || abs(a.tm.Map(a.c.Lines[p.Cand[0]].Start)-base.Lines[p.Base[0]].Start) > bgMainPairMs {
		return own
	}
	var all, main []token
	for _, b := range p.Base {
		all = tz.tokens(base.Lines[b].Text, b, all)
	}
	for _, c := range p.Cand {
		main = tz.tokens(a.c.Lines[c].Text, c, main)
	}
	pairs, ok := alignTokens(tz, all, main, newMatcher(tz, all, main))
	if !ok {
		return nil
	}
	has := make([]bool, len(all))
	for _, x := range pairs {
		has[x.a] = true
	}
	var out []token
	for i, t := range all {
		if int(t.line) == k && !has[i] {
			out = append(out, t)
		}
	}
	return out
}

func tokensWeight(ts []token) int32 {
	w := int32(0)
	for _, t := range ts {
		w += tokenUnit * t.w
	}
	return w
}

// tokenStarts:每个词的开头落在哪个计时单元、那个单元几点开始;没有逐字时为 nil。spans 是词在整段文字(计时单元连起来)里的字节区间。
func tokenStarts(syl []Syllable, spans [][2]int) []int {
	if len(syl) == 0 {
		return nil
	}
	out := make([]int, len(spans))
	s, pos := 0, 0
	for i, sp := range spans {
		for s+1 < len(syl) && pos+len(syl[s].Text) <= sp[0] {
			pos += len(syl[s].Text)
			s++
		}
		out[i] = syl[s].Start
	}
	return out
}

// syllablesOver:整段文字的字节区间 [from, to) 碰到的计时单元。
func syllablesOver(syl []Syllable, from, to int) []Syllable {
	var out []Syllable
	pos := 0
	for _, s := range syl {
		if pos < to && pos+len(s.Text) > from {
			out = append(out, s)
		}
		pos += len(s.Text)
	}
	return out
}

// trimVocal:背景人声去掉 drop 标着的词(spans 是各词在 text 里的字节区间,end 是补好的行尾)。有逐字的按计时单元去,碰到去掉的词的
// 单元整个去掉;没有逐字的按文字去,起止按剩下的词在整段里的位置折算。括号不成对了就重新包一层。一个字都不剩时返回 nil。
func trimVocal(v Vocal, text string, end int, spans [][2]int, drop []bool) *Vocal {
	gone := make([]bool, len(text))
	for t, sp := range spans {
		if drop[t] {
			for i := sp[0]; i < sp[1]; i++ {
				gone[i] = true
			}
		}
	}
	if len(v.Syl) > 0 {
		var kept []Syllable
		pos := 0
		for _, s := range v.Syl {
			hit := false
			for i := pos; i < pos+len(s.Text); i++ {
				hit = hit || gone[i]
			}
			pos += len(s.Text)
			if !hit {
				kept = append(kept, s)
			}
		}
		for len(kept) > 0 && !parenHasWord(kept[0].Text) {
			kept = kept[1:]
		}
		if len(kept) == 0 {
			return nil
		}
		kept = append([]Syllable(nil), kept...)
		if !parenBalanced(joinSyllables(kept)) {
			for i := range kept {
				kept[i].Text = stripParenRunes(kept[i].Text)
			}
			last := len(kept) - 1
			kept[0].Text = "(" + strings.TrimLeft(kept[0].Text, " ")
			kept[last].Text = strings.TrimRight(kept[last].Text, " ") + ")"
		}
		out := vocalOfLine(Line{Start: kept[0].Start, Text: joinSyllables(kept), Syl: kept}, "")
		return &out
	}
	// 没有逐字:去掉的词连同它们之间的标点、空白一起去。
	first, last, seen, total := -1, 0, 0, 0
	for t, sp := range spans {
		n := sp[1] - sp[0]
		if !drop[t] {
			if first < 0 {
				first = seen
			}
			last = seen + n
		}
		seen += n
		total = seen
	}
	var b strings.Builder
	for t := 0; t < len(spans); t++ {
		if drop[t] {
			continue
		}
		from, to := spans[t][0], spans[t][1]
		if t == 0 {
			from = 0
		}
		if t+1 == len(spans) {
			to = len(text)
		} else if !drop[t+1] {
			to = spans[t+1][0]
		}
		if b.Len() > 0 && t > 0 && drop[t-1] {
			b.WriteByte(' ')
		}
		b.WriteString(text[from:to])
	}
	rest := strings.TrimSpace(b.String())
	if !parenBalanced(rest) || !strings.ContainsAny(rest, "(（") {
		rest = "(" + strings.TrimSpace(stripParenRunes(rest)) + ")"
	}
	if first < 0 || !parenHasWord(rest) {
		return nil
	}
	out := Vocal{Start: v.Start, End: v.End, Text: rest}
	if span := end - v.Start; span > 0 && total > 0 {
		out.Start, out.End = v.Start+span*first/total, v.Start+span*last/total
	}
	return &out
}

func stripParenRunes(s string) string {
	return strings.Map(func(r rune) rune {
		if strings.ContainsRune("()（）", r) {
			return -1
		}
		return r
	}, s)
}
