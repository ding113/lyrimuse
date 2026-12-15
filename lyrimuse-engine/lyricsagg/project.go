package lyricsagg

import (
	"strings"
	"unicode"
)

// projection 是把一个候选的音节时间投到基准某一行正文上的结果。
type projection struct {
	OK       bool
	Pieces   []Piece
	Coverage float64 // 基准正文里被音节覆盖到的字占比
	Start    int     // 第一个计时段的开始(终态时间轴)
	End      int
}

// ProjectOptions 是投影的阈值。
type ProjectOptions struct {
	MinCoverage   float64 // 覆盖率低于它判投影失败(一行没被覆盖的字超过 20%)
	MaxDisorder   float64 // 乱序段占比超过它判失败
	DisorderSlack int     // 允许的倒退毫秒数
}

func (o *ProjectOptions) defaults() {
	if o.MinCoverage == 0 {
		o.MinCoverage = 0.8
	}
	if o.MaxDisorder == 0 {
		o.MaxDisorder = 0.1
	}
	if o.DisorderSlack == 0 {
		o.DisorderSlack = 50
	}
}

// ProjectSyllables 把 cand 的音节(时间先经 toFinal 映射到终态时间轴)投到基准正文 baseText 上。
//
// 做法:两边各自归一化,字符级全局对齐;每个基准字找到覆盖它的候选音节;连续属于同一音节的基准字合成一段
// (所以保留计时源的粒度:按字给就一字一段,按词给就一词一段);标点贴到前一段(行首的贴到后一段);
// 空白断段、写成不计时的文本节点;没被覆盖的字贴到同一个词里相邻的段,贴不上就在前后段之间插值。
// 同一个音节被拆到几段时按字数分它的时长。
func ProjectSyllables(baseText string, cand []Syllable, toFinal func(int) int, norm Normalizer, opt ProjectOptions) projection {
	opt.defaults()
	if len(cand) == 0 {
		return projection{}
	}
	// 候选正文与每个原文字属于哪个音节。基准没写数字时,候选单独成词的一位数按英文读法比(「one 2」对「one two」,
	// spelledDigit)。
	digits := strings.ContainsAny(baseText, "0123456789")
	var cb strings.Builder
	var sylOfCandRune []int
	for k, s := range cand {
		text := s.Text
		if !digits {
			text = spelledDigit(text)
		}
		for range []rune(text) {
			sylOfCandRune = append(sylOfCandRune, k)
		}
		cb.WriteString(text)
	}
	candNorm := norm.Norm(cb.String())
	baseNorm := norm.Norm(baseText)
	if len(baseNorm.R) == 0 {
		return projection{}
	}
	m := AlignChars(baseNorm.R, candNorm.R)
	// 基准归一下标 → 音节。
	sylOfBaseNorm := make([]int, len(baseNorm.R))
	for i := range sylOfBaseNorm {
		sylOfBaseNorm[i] = -1
	}
	for j, bi := range m {
		if bi >= 0 {
			sylOfBaseNorm[bi] = sylOfCandRune[candNorm.Orig[j]]
		}
	}
	baseRunes := []rune(baseText)
	normIdxOfRune := make([]int, len(baseRunes))
	for i := range normIdxOfRune {
		normIdxOfRune[i] = -1
	}
	for i, o := range baseNorm.Orig {
		normIdxOfRune[o] = i
	}
	covered := 0
	for _, s := range sylOfBaseNorm {
		if s >= 0 {
			covered++
		}
	}
	coverage := float64(covered) / float64(len(baseNorm.R))
	if coverage < opt.MinCoverage {
		return projection{Coverage: coverage}
	}

	// 分段:group.syl = 音节下标,-1 = 没覆盖,-2 = 空白(不计时)。
	type group struct {
		syl   int
		runes []rune
	}
	var groups []group
	pendingPunct := []rune{}
	lastWasSpace := true
	for p, r := range baseRunes {
		switch {
		case unicode.IsSpace(r):
			if len(groups) > 0 && groups[len(groups)-1].syl == -2 {
				break
			}
			groups = append(groups, group{syl: -2, runes: []rune{' '}})
			lastWasSpace = true
		case normIdxOfRune[p] < 0: // 标点、符号
			if !lastWasSpace && len(groups) > 0 && groups[len(groups)-1].syl != -2 {
				groups[len(groups)-1].runes = append(groups[len(groups)-1].runes, r)
			} else {
				pendingPunct = append(pendingPunct, r)
			}
		default:
			s := sylOfBaseNorm[normIdxOfRune[p]]
			if s == -1 && !lastWasSpace && len(groups) > 0 && groups[len(groups)-1].syl >= 0 {
				// 没覆盖的字贴进同一个词里前一段。
				s = groups[len(groups)-1].syl
			}
			if len(groups) > 0 && groups[len(groups)-1].syl == s && !lastWasSpace {
				groups[len(groups)-1].runes = append(groups[len(groups)-1].runes, r)
			} else {
				g := group{syl: s, runes: append(pendingPunct, r)}
				pendingPunct = []rune{}
				groups = append(groups, g)
			}
			lastWasSpace = false
		}
	}
	if len(pendingPunct) > 0 {
		if len(groups) > 0 {
			groups[len(groups)-1].runes = append(groups[len(groups)-1].runes, pendingPunct...)
		} else {
			groups = append(groups, group{syl: -2, runes: pendingPunct})
		}
	}
	// 行首没覆盖、后面紧跟同一个词里已覆盖的段:贴到后一段。
	for gi := len(groups) - 2; gi >= 0; gi-- {
		if groups[gi].syl == -1 && groups[gi+1].syl >= 0 {
			groups[gi+1].runes = append(groups[gi].runes, groups[gi+1].runes...)
			groups = append(groups[:gi], groups[gi+1:]...)
		}
	}
	// 一个音节被拆成几段时按字数分时长。
	runesOfSyl := map[int]int{}
	for _, g := range groups {
		if g.syl >= 0 {
			runesOfSyl[g.syl] += len(g.runes)
		}
	}
	usedOfSyl := map[int]int{}
	pieces := make([]Piece, 0, len(groups))
	for _, g := range groups {
		switch {
		case g.syl == -2:
			pieces = append(pieces, Piece{Text: string(g.runes)})
		case g.syl == -1:
			pieces = append(pieces, Piece{Text: string(g.runes), Timed: true, Start: -1, End: -1})
		default:
			s := cand[g.syl]
			st, en := toFinal(s.Start), toFinal(s.End)
			if total := runesOfSyl[g.syl]; total > len(g.runes) {
				dur := en - st
				a := st + dur*usedOfSyl[g.syl]/total
				usedOfSyl[g.syl] += len(g.runes)
				b := st + dur*usedOfSyl[g.syl]/total
				st, en = a, b
			}
			pieces = append(pieces, Piece{Text: string(g.runes), Timed: true, Start: st, End: max(st, en)})
		}
	}
	// 没覆盖的段在前后计时段之间插值。
	for i := range pieces {
		if !pieces[i].Timed || pieces[i].Start >= 0 {
			continue
		}
		prevEnd, nextStart := -1, -1
		for k := i - 1; k >= 0; k-- {
			if pieces[k].Timed && pieces[k].Start >= 0 {
				prevEnd = pieces[k].End
				break
			}
		}
		for k := i + 1; k < len(pieces); k++ {
			if pieces[k].Timed && pieces[k].Start >= 0 {
				nextStart = pieces[k].Start
				break
			}
		}
		switch {
		case prevEnd >= 0 && nextStart >= 0:
			pieces[i].Start, pieces[i].End = prevEnd, max(prevEnd, nextStart)
		case prevEnd >= 0:
			pieces[i].Start, pieces[i].End = prevEnd, prevEnd
		case nextStart >= 0:
			pieces[i].Start, pieces[i].End = nextStart, nextStart
		default:
			return projection{Coverage: coverage}
		}
	}
	// 乱序检查。
	disorder, timed := 0, 0
	last := -1 << 31
	first, lastEnd := -1, 0
	for _, p := range pieces {
		if !p.Timed {
			continue
		}
		timed++
		if p.Start+opt.DisorderSlack < last {
			disorder++
		}
		last = max(last, p.Start)
		if first < 0 {
			first = p.Start
		}
		lastEnd = max(lastEnd, p.End)
	}
	if timed == 0 || float64(disorder) > opt.MaxDisorder*float64(timed) {
		return projection{Coverage: coverage}
	}
	return projection{OK: true, Pieces: trimPieces(pieces), Coverage: coverage, Start: first, End: lastEnd}
}

// spelledDigit:一个计时段要是只有一位阿拉伯数字(前后可以带空格、标点),换成它的英文读法,前后的照留。歌词里拿数字代谐音的词
// 常见(「love me 2」「4 ever」),一家写数字、一家写词时逐字对不上;换成读法以后 two / too、four / for 也有大半的字对得上。
// 只用于投影时的比对。
func spelledDigit(s string) string {
	at := -1
	for i, r := range s {
		switch {
		case r >= '0' && r <= '9':
			if at >= 0 {
				return s
			}
			at = i
		case unicode.IsLetter(r) || unicode.IsDigit(r):
			return s
		}
	}
	if at < 0 {
		return s
	}
	words := [...]string{"zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine"}
	return s[:at] + words[s[at]-'0'] + s[at+1:]
}

// trimPieces 去掉首尾的空白文本节点。
func trimPieces(ps []Piece) []Piece {
	for len(ps) > 0 && !ps[0].Timed && strings.TrimSpace(ps[0].Text) == "" {
		ps = ps[1:]
	}
	for len(ps) > 0 && !ps[len(ps)-1].Timed && strings.TrimSpace(ps[len(ps)-1].Text) == "" {
		ps = ps[:len(ps)-1]
	}
	return ps
}
