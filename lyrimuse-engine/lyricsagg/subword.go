package lyricsagg

import (
	"sort"
	"strings"
	"unicode"
)

// 逐音节:beat-by-beat 歌词里一个词再切成几段的那一级(Apple 的 TTML 里就是同一个词拆成几个相邻、中间没有空白的 <span>)。
// 设计见 docs/research/lyrics-rewrite/21-syllable-layer.md。只在字母文字上判:这些文字里逐字层的单位是词,词里还有音节;
// 中日韩一个字就是一个音节,按字给时间的逐字层本来就是逐音节,不进这一层;越南语一个词就是一个音节,泰语这类不用空格分词的
// 判不出来。

const (
	// 判逐音节来源的门槛(§3.2):整首切开的词至少 subwordMinWords 个、分布在至少 subwordMinLines 行、占多字母词的比例
	// 不低于 subwordMinShare。宁可漏判:漏判的来源它切开的那几个词照样按它给的时间留在逐字层里,只是不拿它去细分别家。
	subwordMinWords = 3
	subwordMinLines = 2
	subwordMinShare = 0.05
	// subwordDisorderMs:词里后一截的起点比前一截早这么多以内不算倒序(同投影的乱序容差)。
	subwordDisorderMs = 50
	// 合并(§4.3):两家这一行各词起点差的中位数不超过 subwordMergeMedianMs、对得上(差不超过 subwordMergeWordMs)的词
	// 至少一半,才把逐音节来源的切分并进逐字层;单个词差超过 subwordMergeWordMs 的不切。
	subwordMergeMedianMs = 150
	subwordMergeWordMs   = 400
)

// IsSubwordCandidate:这份候选是不是逐音节来源(§3.2)。只看主唱行、只看候选自己的计时单元(投影不会把切口吸到正文的词界上,
// 词级来源投出来也可能在词中间切出段,不能拿投影结果判):字母文字里切开的词(§3.1)至少 3 个、分布在至少 2 行、占多字母词
// 的 5% 以上,而且有字母挨着字母的切口的词里逐字母切的不过半(过半是来源按字母插值的伪逐字,整首不算)。纯函数。
func IsSubwordCandidate(c Candidate) bool {
	st := subwordStatsOf(c)
	if st.perLetter*2 > st.joined {
		return false
	}
	return st.split >= subwordMinWords && st.lines >= subwordMinLines && float64(st.split) >= subwordMinShare*float64(st.words)
}

// subwordStats 是一份候选主唱行里「切开的词」的统计。
type subwordStats struct {
	words     int // 字母文字里至少两个字母的词
	split     int // 按 §3.1 算切开的词
	lines     int // 有切开的词的行
	perLetter int // 逐字母切的词
	joined    int // 有字母挨着字母的切口的词(切开的、逐字母的、假切分的都算),判逐字母的分母
}

func subwordStatsOf(c Candidate) subwordStats {
	var st subwordStats
	for _, l := range c.Lines {
		lineSplit := false
		for _, w := range lineWords(l.Syl) {
			v := judgeWord(w)
			if v == wordSkip {
				continue
			}
			st.words++
			switch v {
			case wordSplit:
				st.split++
				st.joined++
				lineSplit = true
			case wordPerLetter:
				st.perLetter++
				st.joined++
			case wordArtifact:
				st.joined++
			}
		}
		if lineSplit {
			st.lines++
		}
	}
	return st
}

// swPiece 是一个词里属于同一个计时单元的那一截字。
type swPiece struct {
	text       []rune
	start, end int
}

// lineWords 把一行的计时单元按空白切成词:没有空白隔开的相邻单元属于同一个词;一个单元里夹着空白(来源把两个词写进了
// 一个单元)就在空白处断开,两边各算一截,时间都是这个单元的。
func lineWords(syl []Syllable) [][]swPiece {
	var words [][]swPiece
	var cur []swPiece
	for _, s := range syl {
		open := false // 这个单元在当前词里已经开了一截
		for _, r := range s.Text {
			if unicode.IsSpace(r) {
				if len(cur) > 0 {
					words = append(words, cur)
					cur = nil
				}
				open = false
				continue
			}
			if !open {
				cur = append(cur, swPiece{start: s.Start, end: s.End})
				open = true
			}
			cur[len(cur)-1].text = append(cur[len(cur)-1].text, r)
		}
	}
	if len(cur) > 0 {
		words = append(words, cur)
	}
	return words
}

// wordVerdict 是一个词的判法(§3.1)。
type wordVerdict int

const (
	wordSkip      wordVerdict = iota // 不判:不是字母文字,或者不到两个字母
	wordWhole                        // 没切开
	wordSplit                        // 切开了:被切成了音节
	wordPerLetter                    // 逐字母切(每截一个字母为主),多半是来源按字母插值的伪逐字
	wordArtifact                     // 有字母挨着字母的切口,但都是假的:附加符号造成的断开、倒序
)

// judgeWord 判一个词是不是被切成了音节(§3.1):
//   - 只判字母文字、至少两个字母的词;
//   - 没有字母的截(标点、撇号、连字符)、零时长的截先并进相邻那截,不算一段;
//   - 只认字母挨着字母的切口:切在连字符、撇号后面的(复合词、缩写尾巴)是两个词,不算;
//   - 逐字母切(每截字母数的中位数不到 2、截数多于字母数的一半)不算;
//   - 切口一侧是单独一个带附加符号的字母(修词只删空格不并段、PetitLyrics 并词被非 ASCII 字母打断,都会留下这种截)不算;
//   - 后一截起点比前一截早 subwordDisorderMs 以上(倒序)不算。
func judgeWord(w []swPiece) wordVerdict {
	letters := 0
	for _, p := range w {
		for _, r := range p.text {
			if !unicode.IsLetter(r) {
				continue
			}
			if !isAlphabetic(r) {
				return wordSkip
			}
			letters++
		}
	}
	if letters < 2 {
		return wordSkip
	}
	ps := mergeWordPieces(w)
	joints, genuine := 0, 0
	disorder, zero := false, false
	for _, p := range ps {
		if p.end <= p.start {
			zero = true // 全都是零时长、并不掉的(absorbPieces 原样交回)
		}
	}
	for i := 0; i+1 < len(ps); i++ {
		a, b := ps[i], ps[i+1]
		if !endsWithLetter(a.text) || !startsWithLetter(b.text) {
			continue
		}
		joints++
		if b.start+subwordDisorderMs < a.start {
			disorder = true
		}
		if markedSingleLetter(a.text) || markedSingleLetter(b.text) {
			continue
		}
		genuine++
	}
	switch {
	case joints == 0:
		return wordWhole
	case perLetterPieces(ps):
		return wordPerLetter
	case genuine == 0 || disorder || zero:
		return wordArtifact
	}
	return wordSplit
}

// mergeWordPieces:没有字母的截、零时长的截并进相邻那截(§3.1 第 3、8 条)。
func mergeWordPieces(w []swPiece) []swPiece {
	ps := absorbPieces(w, func(p swPiece) bool { return letterCount(p.text) == 0 })
	return absorbPieces(ps, func(p swPiece) bool { return p.end <= p.start })
}

// absorbPieces:drop 判中的截并进前一截(词首的并进后一截),文字接上、时间取并集。全都该并时原样交回。in 不改。
func absorbPieces(in []swPiece, drop func(swPiece) bool) []swPiece {
	out := make([]swPiece, 0, len(in))
	var lead []swPiece
	for _, p := range in {
		switch {
		case !drop(p):
			for i := len(lead) - 1; i >= 0; i-- {
				p = joinPieces(lead[i], p)
			}
			lead = nil
			out = append(out, p)
		case len(out) > 0:
			out[len(out)-1] = joinPieces(out[len(out)-1], p)
		default:
			lead = append(lead, p)
		}
	}
	if len(out) == 0 {
		return in
	}
	return out
}

// joinPieces:a 在前、b 在后接成一截(新的一份文字,不碰两边原来的)。
func joinPieces(a, b swPiece) swPiece {
	text := make([]rune, 0, len(a.text)+len(b.text))
	text = append(append(text, a.text...), b.text...)
	return swPiece{text: text, start: min(a.start, b.start), end: max(a.end, b.end)}
}

// perLetterPieces:每截字母数的中位数不到 2,而且截数多于字母数的一半(§3.1 第 4 条)。
func perLetterPieces(ps []swPiece) bool {
	counts := make([]int, 0, len(ps))
	total := 0
	for _, p := range ps {
		if n := letterCount(p.text); n > 0 {
			counts = append(counts, n)
			total += n
		}
	}
	if len(counts) < 2 {
		return false
	}
	sort.Ints(counts)
	m := len(counts)
	median2 := counts[m/2] * 2 // 中位数的两倍:偶数截时是中间两个之和,免得算小数
	if m%2 == 0 {
		median2 = counts[m/2-1] + counts[m/2]
	}
	return median2 < 4 && m*2 > total
}

// markedSingleLetter:这一截只有一个字母,而且它带附加符号(预组合的非 ASCII 拉丁字母,比如 é ñ ü,也算上 ß ø 这类;
// 或者后面跟着组合附加符号)。
func markedSingleLetter(rs []rune) bool {
	letter, n, marked := rune(0), 0, false
	for _, r := range rs {
		switch {
		case isMark(r):
			marked = true
		case unicode.IsLetter(r):
			letter = r
			n++
		}
	}
	if n != 1 {
		return false
	}
	return marked || letter > 0x7F && unicode.Is(unicode.Latin, letter)
}

// isAlphabetic:字母文字的字母(拉丁、希腊、西里尔、亚美尼亚、格鲁吉亚、阿拉伯、希伯来)。
func isAlphabetic(r rune) bool {
	return unicode.IsLetter(r) && unicode.In(r, unicode.Latin, unicode.Greek, unicode.Cyrillic, unicode.Armenian,
		unicode.Georgian, unicode.Arabic, unicode.Hebrew)
}

func isMark(r rune) bool { return unicode.In(r, unicode.Mn, unicode.Me) }

// endsWithLetter:最后一个字(跳过组合附加符号)是字母。
func endsWithLetter(rs []rune) bool {
	for i := len(rs) - 1; i >= 0; i-- {
		if isMark(rs[i]) {
			continue
		}
		return unicode.IsLetter(rs[i])
	}
	return false
}

func startsWithLetter(rs []rune) bool { return len(rs) > 0 && unicode.IsLetter(rs[0]) }

func letterCount(rs []rune) int {
	n := 0
	for _, r := range rs {
		if unicode.IsLetter(r) {
			n++
		}
	}
	return n
}

// hasAlphaWord:这段文字里有没有字母文字的、至少两个字母的词(按空白分词;词里夹着中日韩字的不算)。逐音节层只在这样的行上记。
func hasAlphaWord(text string) bool {
	for _, f := range strings.Fields(text) {
		n, ok := 0, true
		for _, r := range f {
			if !unicode.IsLetter(r) {
				continue
			}
			if !isAlphabetic(r) {
				ok = false
				break
			}
			n++
		}
		if ok && n >= 2 {
			return true
		}
	}
	return false
}

// ---------- 合成:把逐音节来源的词内切分并进逐字层(§4.3) ----------

// pieceSpan 是一行分段里一个词占的下标区间 [from, to):连续的计时段,词与词之间是不计时的段(空白)。
type pieceSpan struct{ from, to int }

// pieceWords 把一行的分段按不计时的段切成词。
func pieceWords(ps []Piece) []pieceSpan {
	var out []pieceSpan
	from := -1
	for i, p := range ps {
		if p.Timed {
			if from < 0 {
				from = i
			}
			continue
		}
		if from >= 0 {
			out = append(out, pieceSpan{from, i})
			from = -1
		}
	}
	if from >= 0 {
		out = append(out, pieceSpan{from, len(ps)})
	}
	return out
}

func spanText(ps []Piece, s pieceSpan) string {
	var b strings.Builder
	for _, p := range ps[s.from:s.to] {
		b.WriteString(p.Text)
	}
	return b.String()
}

// mergeSubword 把逐音节来源在这一行的分段 syl 里的词内切分并进逐字层的分段 base。两份都投影在同一行正文上,词界都是正文里的
// 空白,所以按词一一对上。词的起止留 base 的,词内按 syl 里这个词各段的时间比例切开(subdivideWord)。不动的词:base 里已经
// 切开的(名次靠前那家自己切的,或者投影时切出来的)、不是字母文字的、两家起点差超过 subwordMergeWordMs 的。两家各词起点差的
// 中位数超过 subwordMergeMedianMs、对得上的词不到一半、或者两边的词对不上时,整行不合并,ok=false、原样交回。base、syl 不改。
func mergeSubword(base, syl []Piece) (out []Piece, ok bool) {
	bw, sw := pieceWords(base), pieceWords(syl)
	if len(bw) == 0 || len(bw) != len(sw) {
		return base, false
	}
	diffs := make([]int, len(bw))
	agree := 0
	for i := range bw {
		if spanText(base, bw[i]) != spanText(syl, sw[i]) {
			return base, false
		}
		diffs[i] = abs(base[bw[i].from].Start - syl[sw[i].from].Start)
		if diffs[i] <= subwordMergeWordMs {
			agree++
		}
	}
	if medianInts(diffs) > subwordMergeMedianMs || agree*2 < len(bw) {
		return base, false
	}
	out = make([]Piece, 0, len(base)+len(syl))
	prev := 0
	for i, w := range bw {
		out = append(out, base[prev:w.from]...)
		prev = w.to
		if w.to-w.from == 1 && diffs[i] <= subwordMergeWordMs && hasAlphaWord(spanText(base, w)) {
			if split, good := subdivideWord(base[w.from], syl[sw[i].from:sw[i].to]); good {
				out = append(out, split...)
				continue
			}
		}
		out = append(out, base[w.from:w.to]...)
	}
	return append(out, base[prev:]...), true
}

// subdivideWord 按 sp(逐音节来源里同一个词的几段)的时间把 a(逐字层里这个词的那一段)切开:sp 从第一段起点到最后一段终点
// 这一整段线性映射到 a 的起止上,各段的文字照 sp。sp 不到两段、有段不计时或时长为负、倒序、整段没有时长,或者 a 没有时长时
// 不切。
func subdivideWord(a Piece, sp []Piece) ([]Piece, bool) {
	if len(sp) < 2 || a.End <= a.Start {
		return nil, false
	}
	s0, s1 := sp[0].Start, sp[len(sp)-1].End
	if s1 <= s0 {
		return nil, false
	}
	for i, p := range sp {
		if !p.Timed || p.End < p.Start || i > 0 && p.Start < sp[i-1].Start {
			return nil, false
		}
	}
	scale := func(t int) int {
		v := a.Start + (t-s0)*(a.End-a.Start)/(s1-s0)
		return min(max(v, a.Start), a.End)
	}
	out := make([]Piece, len(sp))
	last := a.Start
	for i, p := range sp {
		st := max(scale(p.Start), last)
		out[i] = Piece{Text: p.Text, Timed: true, Start: st, End: max(st, scale(p.End))}
		last = st
	}
	return out, true
}

// subwordFeature:出处里逐音节那一项(§4.3),按各行的 SubwordSource 数(行数多的在前,一样多按名字);覆盖率的分母是有字母
// 文字多字母词的行。一行都没有逐音节时 ok=false。
func subwordFeature(out []OutLine) (FeatureProv, bool) {
	count := map[string]int{}
	total, judged := 0, 0
	for _, l := range out {
		if !hasAlphaWord(l.Text()) {
			continue
		}
		judged++
		if l.SubwordSource != "" {
			count[l.SubwordSource]++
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
	return FeatureProv{Name: "subwordTiming", Source: srcs[0], Coverage: ratio(total, judged), Note: note}, true
}
