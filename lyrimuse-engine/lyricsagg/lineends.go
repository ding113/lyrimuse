package lyricsagg

import "unicode"

// 句尾被截短(25-recording-and-roles.md §4)。舞台按「唱完即滚」换句,一句唱到几点看最后一个字的结束。有的来源把拖长音
// 的最后一个字只给一两百毫秒,逐字时间取自它时,这一句早两秒就算唱完:还在拖音就滚到了下一句,本该叠着的两句也叠不上。
//
// 正文基准(Apple Music 逐行)每一行自带官方的结束时间:最后一个字比它早 endShortMs 以上就补到它。没有官方行尾时看别家:两个以上不同
// 上游的来源都说这一句唱得更久、彼此又差不多,补到其中早的那个,不越过下一行开头、也不越过接在后面的背景人声。逐字 TTML 来源(Apple Music 逐字、AMLL)的字是
// 人工对过的,不补。

const (
	endShortMs = 500
	// endAgreeMs:两家的句尾差这么多以内算说的是同一个时刻。
	endAgreeMs = 500
	// endMaxStretchMs:补出来超过这么久的不补:多半是来源把行尾填到了下一行开头(中间是间奏),不是一直在唱。
	endMaxStretchMs = 4000
)

// lineEndOf:候选 a 对基准第 j 行给的句尾(候选自己的时间轴);没对上、这一行的最后一个字不是候选那一行的最后一个字、没有行尾时为 0。
func lineEndOf(a *aligned, base Candidate, j int, norm Normalizer) int {
	p, ok := a.byBase[j]
	if !ok || p.Base[len(p.Base)-1] != j {
		return 0
	}
	l := a.c.Lines[p.Cand[len(p.Cand)-1]]
	x, y := norm.Norm(base.Lines[j].Text).R, norm.Norm(l.Text).R
	if len(x) == 0 || len(y) == 0 || x[len(x)-1] != y[len(y)-1] {
		return 0
	}
	if n := len(l.Syl); n > 0 {
		return l.Syl[n-1].End
	}
	return l.End
}

// stretchShortEnds:逐字的行,最后一个字被截短的补到真正唱完的时刻。official(j) 是官方行尾(终态时间轴,没有是 0),others(j) 是别家
// 给的句尾,按上游家族;echo(j) 是接在这一句后面的背景人声几点开始(没有是 0)。
func stretchShortEnds(out []OutLine, official func(int) int, others func(int) map[string]int, echo func(int) int) {
	for j := range out {
		l := &out[j]
		if l.SylSource == "" || parenStructuredBG[l.SylSource] {
			continue
		}
		last := -1
		for k, p := range l.Pieces {
			if p.Timed && containsLetter(p.Text) {
				last = k
			}
		}
		if last < 0 {
			continue
		}
		cur := l.Pieces[last].End
		end := official(j)
		if end <= 0 {
			end = agreedEnd(others(j), cur+endShortMs)
			if j+1 < len(out) && out[j+1].Start > cur {
				end = min(end, out[j+1].Start)
			}
			if e := echo(j); e > l.Pieces[last].Start {
				end = min(end, e)
			}
		}
		if end < cur+endShortMs || end > cur+endMaxStretchMs {
			continue
		}
		// 各行的分段跟音频仲裁的材料共用一份底层数组,换之前复制。
		l.Pieces = append([]Piece(nil), l.Pieces...)
		l.Pieces[last].End = end
		l.End = max(l.End, end)
	}
}

// agreedEnd:两个以上家族给的、不早于 from、彼此差 endAgreeMs 以内的句尾里,早的那个;没有返回 0。
func agreedEnd(ends map[string]int, from int) int {
	best := 0
	for f, x := range ends {
		if x < from {
			continue
		}
		for g, y := range ends {
			if f != g && y >= x && y-x <= endAgreeMs && (best == 0 || x < best) {
				best = x
			}
		}
	}
	return best
}

func containsLetter(s string) bool {
	for _, r := range s {
		if unicode.IsLetter(r) || unicode.IsDigit(r) {
			return true
		}
	}
	return false
}
