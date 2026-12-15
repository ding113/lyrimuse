package lyricsagg

import (
	"math"
	"strings"
	"unicode"
	"unicode/utf8"
)

// 译文按词分到基准各行(24-translation-alignment.md §4)。
//
// 来源的译文是照来源自己的分行一句对一句写的,基准(正文来源)的分行跟它常常不一样:一句拆成两行、两句并成一行、拆的地方
// 错开(来源「A B」「C」,基准「A」「B C」)、基准多出回声行。按行配对(AlignLines 的 1:1 / 1:2 / 2:1)只能表示前两种,而且
// 一配错就整段串行。这里换成按词:两边的原文切成词(拉丁字母等按空格分词,中日韩、泰文这类一个字算一个词),整首做一次单调对齐
// (加权最长公共子序列,连着对上的加一点分),看来源每一句的词落到了基准哪几行、各占多少,再分这一句的译文:
//
//   - 只落在一行:整句给这一行;
//   - 落在几行(每行至少占这一句对上部分的 transferRecipientShare):按逗号、分号、句中的句号问号叹号、中日文之间的空格切开,
//     切口挑最接近各行所占比例的。这几行都是这一句拆出来的(各行对上的内容大半来自这一句,「干净的拆法」)时照 06 章 §12 的
//     规则:有切口就切,没有切口每行都挂整句;拆的地方跟别的句子错开的(不干净),切口跟比例差得不多才切,否则整句给占得最多的
//     那一行;
//   - 份额不够、但整行就是这一句的一小段的(一句开头的称呼、结尾的两三个词单独成行,「零头」):连它一起切、切口都跟比例
//     对得上才切给它一段,否则它挂整句;只有语气词的行、重复上一行结尾的回声行不算零头,不分;
//   - 基准一行收到几句的(两句并成一行),按来源的先后用空格接起来。
//
// 来源这一句在基准里对上的太少(不到这一句的 transferMinSrc,落到的那一行基准也不到 transferMinBase 是它),这句译文不用。
const (
	// transferMaxCells:两边词数的乘积超过它就不做逐词对齐,退回按行对齐(lineCoverage)。
	transferMaxCells = 4_000_000
	// transferMaxFuzzyCells:两边不同的词数的乘积超过它就只认一模一样的词(不算近似拼写)。
	transferMaxFuzzyCells = 1_000_000
	// transferRecipientShare:来源一句落到基准某一行的部分占这一句对上部分的比例,至少这么多,这一行才算主要的一行;不够的是
	// 零头,只有这一行就是这一句拆出来的(transferMadeOf)才分(distributeLine 的 extra)。
	transferRecipientShare = 0.25
	// transferMadeOf:基准一行的内容至少这么多来自来源这一句,算这一行就是这一句拆出来的。
	transferMadeOf = 0.6
	// transferMinSrc / transferMinBase:来源一句至少这么多对上了基准,或者它落得最多的那一行基准至少这么多是它,这句译文才用。
	transferMinSrc  = 0.4
	transferMinBase = 0.6
	// transferSplitTolerance:不干净的拆法按切口分,切口跟各行所占比例(累计)最多差这么多。
	transferSplitTolerance = 0.2
	// 对齐的计分:一个字(归一后的一个字符)对上得 tokenUnit 分;近似拼写的词按公共字数每个字得 tokenFuzzyUnit 分;
	// 紧接着上一对也对上了(两边都连着)再加 tokenRunBonus 分,让对齐偏向成片地对上(回声行、重复词不抢走前一行的词)。
	tokenUnit      = 10
	tokenFuzzyUnit = 8
	tokenRunBonus  = 2
	// cutCommaPenalty / cutSpacePenalty:挑切口时,逗号、空格比句中的句号问号叹号各让这么多(加在跟目标比例的差上):差不多远的
	// 几个切口里取断得更重的那个(「……？噢 兄弟」切在问号后面,不切在「噢」后面)。
	cutCommaPenalty = 0.02
	cutSpacePenalty = 0.05
)

type token struct {
	id   int32 // 归一后的字串在 tokenizer.strs 里的下标
	w    int32 // 归一后的字数
	line int32
}

type tokenizer struct {
	norm  Normalizer
	ids   map[string]int32
	strs  [][]rune
	solid []bool // 一个字一个词的(中日韩、泰文这类):不算近似拼写
}

func newTokenizer(norm Normalizer) *tokenizer {
	return &tokenizer{norm: norm, ids: map[string]int32{}}
}

// unspaced:不用空格分词的文字,一个字算一个词。
func unspaced(r rune) bool {
	return isHan(r) || isKana(r) || isHangul(r) ||
		r >= 0x0E00 && r <= 0x0EFF || // 泰文、老挝文
		r >= 0x1000 && r <= 0x109F || // 缅甸文
		r >= 0x1780 && r <= 0x17FF // 高棉文
}

func isApostrophe(r rune) bool {
	switch r {
	case '\'', '’', 'ʼ', '‘', '`', '´':
		return true
	}
	return false
}

// tokens 把一行原文切成词。拉丁字母等按非字母断开,词里、词头的撇号不断词(don't、'cause);不用空格分词的文字一个字一个词。
func (tz *tokenizer) tokens(text string, line int, out []token) []token {
	out, _ = tz.tokenSpans(text, line, out, nil)
	return out
}

// tokenSpans 同 tokens,另外给出每个词在 text 里的字节区间。
func (tz *tokenizer) tokenSpans(text string, line int, out []token, spans [][2]int) ([]token, [][2]int) {
	var word []rune
	from, to := 0, 0 // 正在攒的词的字节区间
	add := func(s string, solid bool, from, to int) {
		r := []rune(tz.norm.NormString(s))
		if len(r) == 0 {
			return
		}
		key := string(r)
		id, ok := tz.ids[key]
		if !ok {
			id = int32(len(tz.strs))
			tz.ids[key] = id
			tz.strs = append(tz.strs, r)
			tz.solid = append(tz.solid, solid)
		}
		out = append(out, token{id: id, w: int32(len(r)), line: int32(line)})
		spans = append(spans, [2]int{from, to})
	}
	flush := func() {
		if len(word) > 0 {
			add(string(word), false, from, to)
			word = word[:0]
		}
	}
	for i, r := range text {
		switch {
		case unspaced(r):
			flush()
			add(string(r), true, i, i+utf8.RuneLen(r))
		case unicode.IsLetter(r) || unicode.IsDigit(r) || unicode.In(r, unicode.Mn, unicode.Mc):
			if len(word) == 0 {
				from = i
			}
			to = i + utf8.RuneLen(r)
			word = append(word, r)
		case isApostrophe(r):
		default:
			flush()
		}
	}
	flush()
	return out, spans
}

// matcher 给两个词打分:一模一样得 tokenUnit × 字数;都是按空格分的词、都至少 3 个字、公共子序列占长的那个的 3/4 以上
// (textin / texting、woah / whoa)得 tokenFuzzyUnit × 公共字数;其余 0(对不上)。
type matcher struct {
	tz       *tokenizer
	aIdx     map[int32]int32
	bIdx     map[int32]int32
	nb       int
	fuzzy    []int32 // [aIdx × nb + bIdx],-1 = 还没算
	useFuzzy bool
}

func newMatcher(tz *tokenizer, a, b []token) *matcher {
	m := &matcher{tz: tz, aIdx: map[int32]int32{}, bIdx: map[int32]int32{}}
	for _, t := range a {
		if _, ok := m.aIdx[t.id]; !ok {
			m.aIdx[t.id] = int32(len(m.aIdx))
		}
	}
	for _, t := range b {
		if _, ok := m.bIdx[t.id]; !ok {
			m.bIdx[t.id] = int32(len(m.bIdx))
		}
	}
	m.nb = len(m.bIdx)
	if len(m.aIdx)*m.nb <= transferMaxFuzzyCells {
		m.useFuzzy = true
		m.fuzzy = make([]int32, len(m.aIdx)*m.nb)
		for i := range m.fuzzy {
			m.fuzzy[i] = -1
		}
	}
	return m
}

func (m *matcher) score(a, b token) int32 {
	if a.id == b.id {
		return tokenUnit * a.w
	}
	if !m.useFuzzy || m.tz.solid[a.id] || m.tz.solid[b.id] {
		return 0
	}
	k := int(m.aIdx[a.id])*m.nb + int(m.bIdx[b.id])
	if v := m.fuzzy[k]; v >= 0 {
		return v
	}
	ra, rb := m.tz.strs[a.id], m.tz.strs[b.id]
	var v int32
	if len(ra) >= 3 && len(rb) >= 3 {
		if l := LCSLen(ra, rb); l*4 >= max(len(ra), len(rb))*3 {
			v = int32(tokenFuzzyUnit * l)
		}
	}
	m.fuzzy[k] = v
	return v
}

// tokenPair 是对齐里对上的一对词:a、b 是两边的下标,w 是这一对记到覆盖里的分。一个词对上两个连写的词(barroom / bar room)
// 时拆成两对,各记各的那部分。
type tokenPair struct {
	a, b int
	w    int32
}

// joinedIDs:toks 里相邻两个按空格分的词连起来正好是另一边出现过的某个词时,记下那个词的编号(拼写只差空格、连字符:
// barroom / bar room、tonight / to-night);否则 -1。下标 k 指 toks[k] 和 toks[k+1]。
func joinedIDs(tz *tokenizer, toks []token) []int32 {
	out := make([]int32, len(toks))
	for k := range toks {
		out[k] = -1
		if k+1 >= len(toks) || tz.solid[toks[k].id] || tz.solid[toks[k+1].id] {
			continue
		}
		if id, ok := tz.ids[string(tz.strs[toks[k].id])+string(tz.strs[toks[k+1].id])]; ok {
			out[k] = id
		}
	}
	return out
}

// alignTokens:两串词的全局单调对齐,返回对上的词(按先后)。计分见 matcher 和 tokenRunBonus,对不上、跳过不扣分;除了一个词
// 对一个词,一个词也能对另一边连着的两个词(joinedIDs)。两边乘积超过 transferMaxCells 时返回 nil, false。
func alignTokens(tz *tokenizer, a, b []token, m *matcher) ([]tokenPair, bool) {
	n, k := len(a), len(b)
	if n == 0 || k == 0 {
		return nil, true
	}
	if n*k > transferMaxCells {
		return nil, false
	}
	joinA, joinB := joinedIDs(tz, a), joinedIDs(tz, b)
	const neg = math.MinInt32 / 4
	// 两种状态:M 以对上收尾,G 以跳过收尾。trace 每格一个字节:低两位是 G 从哪来(0 上 M、1 上 G、2 左 M、3 左 G);
	// 第 3 位是 M 从哪来(0 M、1 G);第 4 位是 M 这一格成立;第 5、6 位是 M 的走法(0 一对一、1 a 一个对 b 两个、2 a 两个对 b 一个)。
	rowM := [3][]int32{make([]int32, k+1), make([]int32, k+1), make([]int32, k+1)}
	rowG := [3][]int32{make([]int32, k+1), make([]int32, k+1), make([]int32, k+1)}
	for r := 0; r < 3; r++ {
		for j := range rowM[r] {
			rowM[r][j] = neg
		}
	}
	trace := make([]uint8, n*k)
	for i := 1; i <= n; i++ {
		cur, up, up2 := i%3, (i+2)%3, (i+1)%3 // 第 i 行、第 i-1 行、第 i-2 行
		curM, curG, upM, upG := rowM[cur], rowG[cur], rowM[up], rowG[up]
		curM[0], curG[0] = neg, 0
		for j := 1; j <= k; j++ {
			var tr uint8
			best := int32(neg)
			try := func(fromM, fromG, s int32, move uint8) {
				if v := fromM + s + tokenRunBonus; v >= fromG+s && v > best {
					best, tr = v, move<<4|1<<3
				} else if v := fromG + s; v > best {
					best, tr = v, move<<4|1<<3|1<<2
				}
			}
			if s := m.score(a[i-1], b[j-1]); s > 0 {
				try(upM[j-1], upG[j-1], s, 0)
			}
			if j >= 2 && joinB[j-2] >= 0 && joinB[j-2] == a[i-1].id {
				try(upM[j-2], upG[j-2], tokenUnit*a[i-1].w, 1)
			}
			if i >= 2 && joinA[i-2] >= 0 && joinA[i-2] == b[j-1].id {
				try(rowM[up2][j-1], rowG[up2][j-1], tokenUnit*b[j-1].w, 2)
			}
			g, how := upM[j], uint8(0)
			if upG[j] > g {
				g, how = upG[j], 1
			}
			if curM[j-1] > g {
				g, how = curM[j-1], 2
			}
			if curG[j-1] > g {
				g, how = curG[j-1], 3
			}
			curM[j], curG[j] = best, g
			trace[(i-1)*k+j-1] = tr | how
		}
	}
	var pairs []tokenPair
	i, j := n, k
	last := n % 3
	inM := rowM[last][k] > rowG[last][k]
	for i > 0 && j > 0 {
		tr := trace[(i-1)*k+j-1]
		if inM && tr&(1<<3) != 0 {
			fromG := tr&(1<<2) != 0
			switch tr >> 4 & 3 {
			case 0:
				pairs = append(pairs, tokenPair{i - 1, j - 1, m.score(a[i-1], b[j-1])})
				i, j = i-1, j-1
			case 1: // a[i-1] 对 b[j-2] b[j-1]
				pairs = append(pairs, tokenPair{i - 1, j - 1, tokenUnit * b[j-1].w}, tokenPair{i - 1, j - 2, tokenUnit * b[j-2].w})
				i, j = i-1, j-2
			default: // a[i-2] a[i-1] 对 b[j-1]
				pairs = append(pairs, tokenPair{i - 1, j - 1, tokenUnit * a[i-1].w}, tokenPair{i - 2, j - 1, tokenUnit * a[i-2].w})
				i, j = i-2, j-1
			}
			inM = !fromG
			continue
		}
		switch tr & 3 {
		case 0:
			i, inM = i-1, true
		case 1:
			i, inM = i-1, false
		case 2:
			j, inM = j-1, true
		default:
			j, inM = j-1, false
		}
	}
	for x, y := 0, len(pairs)-1; x < y; x, y = x+1, y-1 {
		pairs[x], pairs[y] = pairs[y], pairs[x]
	}
	return pairs, true
}

// coverage 是对齐的结果:来源每一句落到基准各行的分(按基准行号从小到大),和两边每一行的满分(全部词都对上的分)。
type coverage struct {
	bySrc   [][]lineShare
	baseLen []int32
	srcLen  []int32
}

type lineShare struct {
	line int
	w    int32
}

// add 记来源第 s 句的一个词落在基准第 b 行。对齐是单调的,同一句落到的基准行号只增不减,所以只看最后一项。
func (c *coverage) add(s, b int, w int32) {
	row := c.bySrc[s]
	if n := len(row); n > 0 && row[n-1].line == b {
		row[n-1].w += w
		return
	}
	c.bySrc[s] = append(row, lineShare{line: b, w: w})
}

// tokenCoverage:按词对齐两边的原文。词太多做不了时 ok 为假。
func tokenCoverage(base, src []string, norm Normalizer) (coverage, bool) {
	tz := newTokenizer(norm)
	var a, b []token
	for i, s := range base {
		a = tz.tokens(s, i, a)
	}
	for i, s := range src {
		b = tz.tokens(s, i, b)
	}
	cv := coverage{bySrc: make([][]lineShare, len(src)), baseLen: make([]int32, len(base)), srcLen: make([]int32, len(src))}
	for _, t := range a {
		cv.baseLen[t.line] += tokenUnit * t.w
	}
	for _, t := range b {
		cv.srcLen[t.line] += tokenUnit * t.w
	}
	m := newMatcher(tz, a, b)
	pairs, ok := alignTokens(tz, a, b, m)
	if !ok {
		return cv, false
	}
	for _, p := range pairs {
		cv.add(int(b[p.b].line), int(a[p.a].line), p.w)
	}
	return cv, true
}

// lineCoverage:词太多时退回按行对齐(AlignLines):配上的两边按各行的字数算分。
func lineCoverage(base, src []string, norm Normalizer) coverage {
	cv := coverage{bySrc: make([][]lineShare, len(src)), baseLen: make([]int32, len(base)), srcLen: make([]int32, len(src))}
	a := make([][]rune, len(base))
	b := make([][]rune, len(src))
	for i, s := range base {
		a[i] = norm.Norm(s).R
		cv.baseLen[i] = tokenUnit * int32(len(a[i]))
	}
	for i, s := range src {
		b[i] = norm.Norm(s).R
		cv.srcLen[i] = tokenUnit * int32(len(b[i]))
	}
	for _, p := range AlignLines(a, b, nil, nil, AlignOptions{}) {
		for _, s := range p.Cand {
			for _, x := range p.Base {
				w := min(cv.baseLen[x], cv.srcLen[s])
				if len(p.Cand) > 1 {
					w = cv.srcLen[s]
				} else if len(p.Base) > 1 {
					w = cv.baseLen[x]
				}
				cv.add(s, x, w)
			}
		}
	}
	return cv
}

// TransferTranslation 把来源各行的译文(srcTr 跟 src 一一对应,空串 = 这一行没有)分到基准各行上,返回跟 base 一一对应的译文。
// 规则见文件开头。base / src 是两边的原文;wanted 判基准一行该不该有译文(nil = 都该有),不该有的行不分。分好的译文没做逗号
// 规范化。
func TransferTranslation(base, src, srcTr []string, norm Normalizer, wanted func(string) bool) []string {
	out := make([]string, len(base))
	cv, ok := tokenCoverage(base, src, norm)
	if !ok {
		cv = lineCoverage(base, src, norm)
	}
	for s, tr := range srcTr {
		if s >= len(src) || strings.TrimSpace(tr) == "" {
			continue
		}
		lines, shares, clean, extra := distributeLine(cv, s, base, wanted)
		for k, part := range splitWithExtras(tr, shares, clean, extra) {
			if part = strings.TrimSpace(part); part == "" {
				continue
			}
			if b := lines[k]; out[b] == "" {
				out[b] = part
			} else {
				out[b] += " " + part
			}
		}
	}
	return out
}

// distributeLine:来源第 s 句的译文分给基准哪几行(lines,按行序)、各占多少(shares,加起来是 1)。clean 为真表示主要的那几行
// (份额够 transferRecipientShare 的,和占得最多的那一行)都是这一句拆出来的(各行对上的内容至少 transferMadeOf 来自这一句)。
// extra[k] 为真的是零头:份额不够,但这一行基准就是这一句拆出来的(一句开头的称呼、结尾的两三个词单独成行),没有别的句子可分;
// 只有语气词的行、重复上一行结尾的回声行(echoesTail)不算零头,照旧不分。这句译文不用时 lines 为空。
func distributeLine(cv coverage, s int, base []string, wanted func(string) bool) (lines []int, shares []float64, clean bool, extra []bool) {
	row := cv.bySrc[s]
	var total int32
	dom := -1
	for k, x := range row {
		total += x.w
		if dom < 0 || x.w > row[dom].w {
			dom = k
		}
	}
	if total == 0 {
		return nil, nil, false, nil
	}
	d := row[dom]
	if float64(total) < transferMinSrc*float64(cv.srcLen[s]) && float64(d.w) < transferMinBase*float64(cv.baseLen[d.line]) {
		return nil, nil, false, nil
	}
	ok := func(b int) bool { return wanted == nil || wanted(base[b]) }
	madeOf := func(x lineShare) bool { return float64(x.w) >= transferMadeOf*float64(cv.baseLen[x.line]) }
	var rec []lineShare
	for k, x := range row {
		switch {
		case !ok(x.line):
		case k == dom || float64(x.w) >= transferRecipientShare*float64(total):
			rec = append(rec, x)
			extra = append(extra, false)
		case madeOf(x) && !isInterjectionLine(base[x.line]) && !(k > 0 && row[k-1].line == x.line-1 && echoesTail(base[x.line-1], base[x.line])):
			rec = append(rec, x)
			extra = append(extra, true)
		}
	}
	main := 0
	for _, e := range extra {
		if !e {
			main++
		}
	}
	if main == 0 {
		// 占得最多的那一行不该有译文(整行括号、署名):给剩下占得最多的、够份额的。
		best := -1
		for k, x := range row {
			if ok(x.line) && float64(x.w) >= transferRecipientShare*float64(total) && (best < 0 || x.w > row[best].w) {
				best = k
			}
		}
		if best < 0 {
			return nil, nil, false, nil
		}
		rec, extra = []lineShare{row[best]}, []bool{false}
	}
	var sum int32
	clean = true
	for k, x := range rec {
		sum += x.w
		if !extra[k] && !madeOf(x) {
			clean = false
		}
	}
	lines = make([]int, len(rec))
	shares = make([]float64, len(rec))
	for k, x := range rec {
		lines[k], shares[k] = x.line, float64(x.w)/float64(sum)
	}
	return lines, shares, clean, extra
}

// echoesTail:x 这一行是不是上一行 prev 结尾的回声 —— x 的词都在 prev 结尾的那几个词里(「…… the summer」「Summer」)。
func echoesTail(prev, x string) bool {
	pw, xw := plainWords(prev), plainWords(x)
	if len(xw) == 0 || len(pw) < len(xw) {
		return false
	}
	tail := pw[len(pw)-len(xw):]
	for _, w := range xw {
		found := false
		for _, t := range tail {
			if t == w {
				found = true
				break
			}
		}
		if !found {
			return false
		}
	}
	return true
}

// plainWords:一行原文按非字母、数字断开的词(小写,去掉撇号)。
func plainWords(s string) []string {
	words := strings.FieldsFunc(strings.ToLower(s), func(r rune) bool {
		return !unicode.IsLetter(r) && !unicode.IsDigit(r) && !isApostrophe(r)
	})
	out := words[:0]
	for _, w := range words {
		w = strings.Map(func(r rune) rune {
			if isApostrophe(r) {
				return -1
			}
			return r
		}, w)
		if w != "" {
			out = append(out, w)
		}
	}
	return out
}

// splitWithExtras:一句译文分给 distributeLine 挑出来的几行。没有零头(extra)时就是 SplitTranslationShares。有零头时先连零头
// 一起分,切口都跟各行所占比例对得上(差不超过 transferSplitTolerance)才这么分(「嘿 兄弟！……」的称呼归称呼那一行);对不上
// 的,主要的几行照没有零头时那样分,零头那几行挂整句(06 章 §12:拆不开就重复上一句的译文)。
func splitWithExtras(text string, shares []float64, clean bool, extra []bool) []string {
	n := 0
	for _, e := range extra {
		if e {
			n++
		}
	}
	if n == 0 || len(extra) != len(shares) {
		return SplitTranslationShares(text, shares, clean)
	}
	if out, ok := splitNear(text, shares); ok {
		return out
	}
	var mainShares []float64
	sum := 0.0
	for k, sh := range shares {
		if !extra[k] {
			mainShares = append(mainShares, sh)
			sum += sh
		}
	}
	for k := range mainShares {
		mainShares[k] /= sum
	}
	parts := SplitTranslationShares(text, mainShares, clean)
	whole := trimTranslationEdge(text)
	out := make([]string, len(shares))
	m := 0
	for k := range shares {
		if extra[k] {
			out[k] = whole
			continue
		}
		out[k] = parts[m]
		m++
	}
	return out
}

// SplitTranslationShares 把一句译文按比例 shares(各行所占,加起来是 1)分成 len(shares) 段,返回跟 shares 一一对应的几段:
//   - 有够用的切口(translationCuts)时,挑累计比例最接近的那几个切口切开;clean 为假时,切口跟累计比例差超过
//     transferSplitTolerance 的不切;
//   - 不切的:clean 为真每段都是整句(06 章 §12「没有逗号就两行都挂整句」),为假时整句只给占得最多的那一段、其余空着。
func SplitTranslationShares(text string, shares []float64, clean bool) []string {
	n := len(shares)
	out := make([]string, n)
	if n == 0 {
		return out
	}
	whole := trimTranslationEdge(text)
	if n == 1 {
		out[0] = whole
		return out
	}
	if parts, dev, ok := splitAtCuts(text, shares); ok && (clean || dev <= transferSplitTolerance) {
		return parts
	}
	if clean {
		for k := range out {
			out[k] = whole
		}
		return out
	}
	dom := 0
	for k := range shares {
		if shares[k] > shares[dom] {
			dom = k
		}
	}
	out[dom] = whole
	return out
}

// splitAtCuts:按比例 shares 挑切口(chooseCuts)把一句译文切成 len(shares) 段;dev 是挑中的切口跟累计比例差得最多的那个差。
// 切口不够时 ok 为假。
func splitAtCuts(text string, shares []float64) (parts []string, dev float64, ok bool) {
	n := len(shares)
	if n < 2 {
		return nil, 0, false
	}
	targets := make([]float64, n-1)
	acc := 0.0
	for k := 0; k < n-1; k++ {
		acc += shares[k]
		targets[k] = acc
	}
	cuts := translationCuts(text)
	sel, dev, ok := chooseCuts(cuts, targets)
	if !ok {
		return nil, 0, false
	}
	parts = make([]string, n)
	from := 0
	for k, c := range sel {
		parts[k] = trimTranslationEdge(text[from:cuts[c].left])
		from = cuts[c].right
	}
	parts[n-1] = trimTranslationEdge(text[from:])
	return parts, dev, true
}

// splitNear:按比例切开,而且挑中的切口都跟比例对得上(差不超过 transferSplitTolerance)。
func splitNear(text string, shares []float64) ([]string, bool) {
	parts, dev, ok := splitAtCuts(text, shares)
	if !ok || dev > transferSplitTolerance {
		return nil, false
	}
	return parts, true
}

// cut 是译文里一个能拆开的位置:左边一段到 left(不含),右边一段从 right 起;frac 是左边的字数占整句的比例;penalty 是这种
// 切口挑的时候让的分(句号问号叹号 0,逗号分号 cutCommaPenalty,空格 cutSpacePenalty)。
type cut struct {
	left, right int
	frac        float64
	penalty     float64
}

// translationCuts:一句译文里能拆开的位置,按先后:
//   - 逗号(isTranslationComma)、分号「；;」;
//   - 句中的「。」「？」「！」「?」「!」(标点留在左边一段);
//   - 两个中日文字(汉字、假名)之间的空白:网易云这类译文用空格当逗号。拉丁字母、韩文之间的空格是词间空格,不算。
//
// 顿号「、」不算(06 章 §12)。左边或右边没有字的(句首句尾的标点)不算。
func translationCuts(text string) []cut {
	total := letterRunes(text)
	if total == 0 {
		return nil
	}
	var out []cut
	seen := 0 // 到当前位置为止的字数
	prevRune, prevEnd := rune(0), 0
	for i := 0; i < len(text); {
		r, size := utf8.DecodeRuneInString(text[i:])
		switch {
		case isTranslationComma(r) || r == '；' || r == ';':
			if seen > 0 {
				out = append(out, cut{left: i, right: i + size, penalty: cutCommaPenalty})
			}
		case r == '。' || r == '？' || r == '！' || r == '?' || r == '!':
			if seen > 0 {
				out = append(out, cut{left: i + size, right: i + size})
			}
		case unicode.IsSpace(r):
			j := i
			for j < len(text) {
				r2, s2 := utf8.DecodeRuneInString(text[j:])
				if !unicode.IsSpace(r2) {
					break
				}
				j += s2
			}
			if j < len(text) && seen > 0 {
				next, _ := utf8.DecodeRuneInString(text[j:])
				if cjkPhraseRune(prevRune) && cjkPhraseRune(next) {
					out = append(out, cut{left: prevEnd, right: j, penalty: cutSpacePenalty})
				}
			}
			i = j
			continue
		}
		if unicode.IsLetter(r) || unicode.IsDigit(r) {
			seen++
		}
		if !unicode.IsSpace(r) {
			prevRune, prevEnd = r, i+size
		}
		i += size
	}
	// 去掉右边没有字的、跟前一个落在同一处的;算比例。
	var kept []cut
	for _, c := range out {
		left := letterRunes(text[:c.left])
		if left == 0 || left >= total {
			continue
		}
		c.frac = float64(left) / float64(total)
		if len(kept) > 0 && kept[len(kept)-1].frac == c.frac {
			c.penalty = math.Min(c.penalty, kept[len(kept)-1].penalty)
			kept[len(kept)-1] = c // 连着的几个标点:切在最后一个后面,按其中断得最重的算
			continue
		}
		kept = append(kept, c)
	}
	return kept
}

// cjkPhraseRune:中日文的字或中日文标点(空格挨着它们时是断句的空格)。
func cjkPhraseRune(r rune) bool {
	if isHan(r) || isKana(r) {
		return true
	}
	switch r {
	case '。', '？', '！', '」', '』', '）', '》', '”', '…':
		return true
	}
	return false
}

// chooseCuts:从 cuts 里按先后挑 len(targets) 个,使各自的比例跟 targets(累计比例,递增)差的绝对值(加上这种切口让的分
// cut.penalty)之和最小;一样小时取靠后的切口(跟「从后往前」一致)。返回挑中的下标、其中最大的偏差(不算让的分);切口不够时
// ok 为假。
func chooseCuts(cuts []cut, targets []float64) (sel []int, maxDev float64, ok bool) {
	q, r := len(cuts), len(targets)
	if r == 0 || q < r {
		return nil, 0, false
	}
	const inf = math.MaxFloat64
	cost := make([][]float64, r)
	from := make([][]int, r)
	for t := range cost {
		cost[t] = make([]float64, q)
		from[t] = make([]int, q)
		for c := range cost[t] {
			cost[t][c] = inf
			d := math.Abs(cuts[c].frac-targets[t]) + cuts[c].penalty
			if t == 0 {
				cost[t][c] = d
				continue
			}
			for p := 0; p < c; p++ {
				if cost[t-1][p] == inf {
					continue
				}
				if v := cost[t-1][p] + d; v <= cost[t][c] {
					cost[t][c], from[t][c] = v, p
				}
			}
		}
	}
	best := -1
	for c := 0; c < q; c++ {
		if cost[r-1][c] != inf && (best < 0 || cost[r-1][c] <= cost[r-1][best]) {
			best = c
		}
	}
	if best < 0 {
		return nil, 0, false
	}
	sel = make([]int, r)
	for t, c := r-1, best; t >= 0; t-- {
		sel[t] = c
		maxDev = math.Max(maxDev, math.Abs(cuts[c].frac-targets[t]))
		c = from[t][c]
	}
	return sel, maxDev, true
}
