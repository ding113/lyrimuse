package lyricsagg

import (
	"regexp"
	"strings"
	"unicode"
)

// 译文挂到基准行上(Aggregate 第 11 步)。整套做法见 docs/research/lyrics-rewrite/24-translation-alignment.md,用户定的拆分、
// 补空行、逗号规则见 06-engine-integration.md §12:
//
//  1. 挂行:译文先挂到来源里它照着写时间戳的那一份行上(trackSource:逐字行和逐行歌词时间戳不是一份时挑对得上的那份),
//     按时间单调地挂;译文轨里只有符号的行(「♪」)不算译文。
//  2. 补空行(06 章 §12 的第二层,改在来源自己的行上做):来源该有译文的行比挂上译文的行多(译文把两句写成了一行),空出来的行
//     紧跟在有译文的一行后面时,用上一行的译文按切口分(FillTranslationGaps)。只有语气词的行(oh、yeah、la la……)本来就不译,
//     不算空行。
//  3. 分到基准行上:按词对齐两边的原文,看来源每一句落到基准哪几行(TransferTranslation;06 章 §12 第一层的「两行原文对来源的一行,
//     按逗号拆给两行」是它的一种情况)。
//  4. 最后把译文里剩下的逗号都换成空格(NormalizeTranslationCommas)。顿号「、」不算逗号,一律不动。
//
// 引擎旧的借译文路径(borrowtranslation.go)用同一套函数。

const (
	// translationFillMinShare:来源该有译文的行里有译文的占这么多以上,才算「行数没对上」、去补空行;覆盖得少的(整段没译)不补。
	translationFillMinShare = 2.0 / 3
	// translationFillMaxRun:一处最多连着补这么多行;更长的一段空着多半是整段没译。
	translationFillMaxRun = 3
	// translationCoverageSlack:挑译文来源时,名次靠前的那家分到的(按字数,translationWeight)可以比最好的那家少这么多(占全首的
	// 比例),再少就看下一家。
	translationCoverageSlack = 0.1
)

// translationInterludeRe:整行是间奏、前奏之类的标注(去掉括号、标点之后)。
var translationInterludeRe = regexp.MustCompile(`(?i)^(?:间奏|間奏|前奏|尾奏|interlude|instrumental|music|纯音乐|純音樂)$`)

// interjectionWordRe:只有语气词、拟声的衬词的一个词(oh、woah、yeah、hah、hoo、la、na、mm、mhm……,字母可以拉长)。
var interjectionWordRe = regexp.MustCompile(`^(?:o+h*|o+w+|w+h*o+a*h*|a+h*|a+w+|y+e+a*h*|y+a+h*|y+u+h+|h+e+y+|(?:h+a+)+h*|h+e+h+|h+o{2,}h*|h+u+h+|u+h+|e+a*h+|a+y+e*|y+o+|(?:l+a+)+|(?:n+a+)+|(?:d+a+)+|(?:d+o+)+|(?:d+u+)+|(?:d+i+)+|(?:b+a+)+|h*m+|m+h+m+)$`)

// isInterjectionLine:整行只有语气词、衬词(拉丁字母写的)。来源多半不译这种行:补空行时不算「空着」,不拿上一行的译文去补。
func isInterjectionLine(text string) bool {
	words := strings.FieldsFunc(strings.ToLower(text), func(r rune) bool {
		return !unicode.IsLetter(r) && !isApostrophe(r)
	})
	if len(words) == 0 {
		return false
	}
	for _, w := range words {
		w = strings.Map(func(r rune) rune {
			if isApostrophe(r) {
				return -1
			}
			return r
		}, w)
		if !interjectionWordRe.MatchString(w) {
			return false
		}
	}
	return true
}

// isTranslationComma:拆分、规范化用的逗号:中英文逗号、全角小逗号这类同义符号;顿号「、」(和它的半角、小写变体)不算。
func isTranslationComma(r rune) bool {
	switch r {
	case ',', '，', '﹐', '︐':
		return true
	}
	return false
}

// trimTranslationEdge:去掉一段译文首尾的空白和拆分剩下的标点(逗号、顿号、分号)。
func trimTranslationEdge(s string) string {
	return strings.TrimFunc(s, func(r rune) bool {
		return unicode.IsSpace(r) || isTranslationComma(r) || r == '、' || r == ';' || r == '；'
	})
}

// SplitTranslation 把一句译文分给 n 行,第 0 行是它原来挂的那一行。切口见 translationCuts(逗号、分号、句中的句号问号叹号、
// 中日文之间的空格;顿号不算):
//   - weights(各行原文的字数)跟 n 一样长、切口够分时,挑累计比例最接近各行原文字数比例的切口;
//   - 否则从后往前一行一段:最后一行拿最后一段,倒数第二行拿倒数第二段……第 0 行留下前面剩下的;段数不够时,前面分不到的
//     行复制第 0 行留下的那一段;
//   - 没有切口就每行都是整句。
//
// 分出去的段去掉了逗号和首尾的空白、标点;第 0 行留下的那段内部原样(后面统一做逗号规范化)。
func SplitTranslation(text string, n int, weights []int) []string {
	out := make([]string, max(n, 1))
	cuts := translationCuts(text)
	if n <= 1 || len(cuts) == 0 {
		for i := range out {
			out[i] = trimTranslationEdge(text)
		}
		return out
	}
	total := 0
	for _, w := range weights {
		total += w
	}
	if len(weights) == n && total > 0 && len(cuts) >= n-1 {
		shares := make([]float64, n)
		for i, w := range weights {
			shares[i] = float64(w) / float64(total)
		}
		return SplitTranslationShares(text, shares, true)
	}
	// 段:切口之间的几段。span(a, b) 是第 a 段到第 b-1 段连起来。
	k := len(cuts) + 1
	span := func(a, b int) string {
		from, to := 0, len(text)
		if a > 0 {
			from = cuts[a-1].right
		}
		if b < k {
			to = cuts[b-1].left
		}
		return trimTranslationEdge(text[from:to])
	}
	give := min(n-1, k-1)
	kept := span(0, k-give)
	out[0] = kept
	for t := 0; t < give; t++ {
		out[n-1-t] = span(k-1-t, k-t)
	}
	for i := 1; i < n-give; i++ {
		out[i] = kept
	}
	return out
}

// TranslationLineWanted:这一行原文该不该有译文:有字母,不是整行括号(背景人声、标注),不是署名行,不是间奏标注。
func TranslationLineWanted(text string) bool {
	if !strings.ContainsFunc(text, unicode.IsLetter) || parenOnlyLine(text) || IsDefaultCreditLine(text) {
		return false
	}
	core := strings.TrimFunc(text, func(r rune) bool { return unicode.IsSpace(r) || unicode.IsPunct(r) || unicode.IsSymbol(r) })
	return !translationInterludeRe.MatchString(core)
}

// TranslationLineTakes:按词分译文时,这一行原文能不能分到译文:有字母,不是署名行,不是间奏标注。整行括号的行能分 —— 只有来源
// 那一句对得上它才会分到(结尾一问一答写在括号里的那半句、括号里的整句和声),补空行时才不补它们(TranslationLineWanted)。
func TranslationLineTakes(text string) bool {
	if !strings.ContainsFunc(text, unicode.IsLetter) || IsDefaultCreditLine(text) {
		return false
	}
	core := strings.TrimFunc(text, func(r rune) bool { return unicode.IsSpace(r) || unicode.IsPunct(r) || unicode.IsSymbol(r) })
	return !translationInterludeRe.MatchString(core)
}

// translationWeight:比几家译文覆盖得多少时这一行算多少:该有译文、又不是只有语气词的行按字数(字母、数字)算,其余 0。
func translationWeight(text string) int {
	if !TranslationLineWanted(text) || isInterjectionLine(text) {
		return 0
	}
	return letterRunes(text)
}

// translationLineFillable:补空行时这一行算不算「该有译文却空着」:该有译文(TranslationLineWanted),又不是只有语气词的行。
func translationLineFillable(text string) bool {
	return TranslationLineWanted(text) && !isInterjectionLine(text)
}

// FillTranslationGaps:来源的译文行数比它的原文少时(译文把几句写成了一行)补空行。lines 是来源自己各行原文、tr 是挂在这些行上的
// 译文(空串 = 没有),按行序一一对应;返回补过的一份,tr 不改。该补的行(translationLineFillable)里有译文的不到 2/3 时不补
// (整段没译,不是行数没对上);空行要紧跟在有译文的一行后面、连续不超过 translationFillMaxRun 行,用上一行的译文按
// SplitTranslation 分(上一行留前面那段,切口按各行原文的字数比例挑)。调用方先确认来源的译文行数确实比原文少。
func FillTranslationGaps(lines, tr []string) []string {
	out := append([]string(nil), tr...)
	if len(out) != len(lines) {
		return out
	}
	wanted, have := 0, 0
	for j, l := range lines {
		if translationLineFillable(l) {
			wanted++
			if strings.TrimSpace(out[j]) != "" {
				have++
			}
		}
	}
	if wanted == 0 || float64(have) < translationFillMinShare*float64(wanted) {
		return out
	}
	for j := 1; j < len(lines); {
		empty := func(k int) bool {
			return k < len(lines) && strings.TrimSpace(out[k]) == "" && translationLineFillable(lines[k])
		}
		if !empty(j) || strings.TrimSpace(out[j-1]) == "" {
			j++
			continue
		}
		e := j
		for empty(e) {
			e++
		}
		if run := e - j; run <= translationFillMaxRun {
			weights := make([]int, run+1)
			for k := range weights {
				weights[k] = letterRunes(lines[j-1+k])
			}
			parts := SplitTranslation(out[j-1], run+1, weights)
			for k, p := range parts {
				out[j-1+k] = p
			}
		}
		j = e
	}
	return out
}

// FillOwnTranslationGaps:来源自己的行(lines)上挂好了译文(tr);来源的译文轨一共 trackLines 行(不算空行),比该补的行
// (translationLineFillable)少时 —— 译文把几句写成了一行 —— 按 FillTranslationGaps 补。译文行数不少、只是有一行没挂上的不补
// (06 章 §12「翻译歌词和逐行歌词行数不对」)。
func FillOwnTranslationGaps(lines, tr []string, trackLines int) []string {
	wanted := 0
	for _, l := range lines {
		if translationLineFillable(l) {
			wanted++
		}
	}
	if trackLines >= wanted {
		return tr
	}
	return FillTranslationGaps(lines, tr)
}

// NormalizeTranslationCommas:译文里的逗号(isTranslationComma)换成空格,连续空白并成一个,去掉首尾空白(句尾的逗号就没了;
// 逗号旁边本来有空格的不会留下两个)。顿号「、」不动。只用于译文,正文和读音不动。
func NormalizeTranslationCommas(s string) string {
	var b strings.Builder
	gap := false
	for _, r := range s {
		if isTranslationComma(r) || unicode.IsSpace(r) {
			gap = true
			continue
		}
		if gap && b.Len() > 0 {
			b.WriteByte(' ')
		}
		gap = false
		b.WriteRune(r)
	}
	return b.String()
}

// translationOnBase:候选 c 的一条译文挂到基准各行(out)上,返回 基准行号 → 译文(已做逗号规范化,空的不要)。isBase 为真时
// c 就是正文基准(out 跟 c.Lines 一一对应)。
func translationOnBase(out []OutLine, c Candidate, tr TextTrack, isBase bool, norm Normalizer) map[int]TimedText {
	lines, own, onGrid := trackSource(c, tr)
	texts := make([]string, len(lines))
	trs := make([]string, len(lines))
	// 译文轨里只有符号的行(「♪」「……」)不是译文,不挂;行数照算(来源在这一行写了东西,不是「译文行数比原文少」)。
	for k, l := range lines {
		texts[k] = l.Text
		if letterRunes(own[k].Text) > 0 {
			trs[k] = own[k].Text
		}
	}
	trackLines := 0
	for _, t := range tr.Lines {
		if strings.TrimSpace(t.Text) != "" {
			trackLines++
		}
	}
	trs = FillOwnTranslationGaps(texts, trs, trackLines)
	per := trs
	if !isBase || onGrid {
		base := make([]string, len(out))
		for j := range out {
			base[j] = out[j].Text()
		}
		per = TransferTranslation(base, texts, trs, norm, TranslationLineTakes)
	}
	res := map[int]TimedText{}
	for j, s := range per {
		if j >= len(out) {
			break
		}
		if s = NormalizeTranslationCommas(s); s != "" {
			res[j] = TimedText{Start: out[j].Start, Text: s}
		}
	}
	return res
}

// letterRunes:一段文字里字母、数字的个数(按原文字数比例挑切口用)。
func letterRunes(s string) int {
	n := 0
	for _, r := range s {
		if unicode.IsLetter(r) || unicode.IsDigit(r) {
			n++
		}
	}
	return n
}
