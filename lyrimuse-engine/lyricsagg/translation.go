package lyricsagg

import (
	"regexp"
	"strings"
	"unicode"
)

// 译文行数跟原文对不上时的处理,和译文里逗号的规范化(2026-11-30 用户定,见 docs/research/lyrics-rewrite/06-engine-integration.md
// §12)。聚合的译文那一步(Aggregate 第 11 步)和引擎旧的借译文路径(borrowtranslation.go)都用这里的函数,所有表面拿到同一份。
//
//   - 两行原文对着来源的一行(行对齐的 2:1 配对),那一行的译文原来只挂在第一行:按逗号拆给两行,挑最接近两行原文字数比例的
//     切口;没有逗号就两行都挂整句(SplitTranslation)。
//   - 来源的译文行数比原文少(译文把两句写成了一行),空出来的行紧跟在有译文的一行后面:上一行的译文有逗号的,从后往前
//     一段给一行、上一行留前面剩下的;逗号不够分的、没有逗号的,复制上一行(留下的那段)(FillTranslationGaps)。
//   - 最后把译文里剩下的逗号都换成空格(NormalizeTranslationCommas)。顿号「、」不算逗号,一律不动。

const (
	// translationFillMinShare:该有译文的行里有译文的占这么多以上,才算「行数没对上」、去补空行;覆盖得少的(整段没译)不补。
	translationFillMinShare = 2.0 / 3
	// translationFillMaxRun:一处最多连着补这么多行;更长的一段空着多半是整段没译。
	translationFillMaxRun = 3
)

// translationInterludeRe:整行是间奏、前奏之类的标注(去掉括号、标点之后)。
var translationInterludeRe = regexp.MustCompile(`(?i)^(?:间奏|間奏|前奏|尾奏|interlude|instrumental|music|纯音乐|純音樂)$`)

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

// translationSegments:按逗号切开的各段在 text 里的字节区间(去掉首尾空白之后的;空段不要)。
func translationSegments(text string) [][2]int {
	var out [][2]int
	add := func(from, to int) {
		seg := text[from:to]
		lead := len(seg) - len(strings.TrimLeftFunc(seg, unicode.IsSpace))
		core := strings.TrimSpace(seg)
		if core != "" {
			out = append(out, [2]int{from + lead, from + lead + len(core)})
		}
	}
	from := 0
	for i, r := range text {
		if isTranslationComma(r) {
			add(from, i)
			from = i + len(string(r))
		}
	}
	add(from, len(text))
	return out
}

// SplitTranslation 把一句译文分给 n 行,第 0 行是它原来挂的那一行。按逗号切成几段:
//   - weights(各行原文的字数)跟 n 一样长、段数又够分时,挑最接近原文字数比例的切口(只对 n = 2 做,行对齐的配对最多两行);
//   - 否则从后往前一行一段:最后一行拿最后一段,倒数第二行拿倒数第二段……第 0 行留下前面剩下的;段数不够时,前面分不到的
//     行复制第 0 行留下的那一段;
//   - 没有逗号就每行都是整句。
//
// 分出去的段去掉了逗号和首尾的空白、标点;第 0 行留下的那段内部原样(后面统一做逗号规范化)。
func SplitTranslation(text string, n int, weights []int) []string {
	out := make([]string, max(n, 1))
	segs := translationSegments(text)
	if n <= 1 || len(segs) <= 1 {
		for i := range out {
			out[i] = trimTranslationEdge(text)
		}
		return out
	}
	span := func(a, b int) string { return trimTranslationEdge(text[segs[a][0]:segs[b-1][1]]) }
	k := len(segs)
	if n == 2 && len(weights) == 2 && weights[0]+weights[1] > 0 {
		total := 0
		for _, s := range segs {
			total += len([]rune(text[s[0]:s[1]]))
		}
		want := float64(weights[0]) / float64(weights[0]+weights[1])
		best, bestD := k-1, 2.0
		cum := 0
		for c := 1; c < k; c++ {
			cum += len([]rune(text[segs[c-1][0]:segs[c-1][1]]))
			d := float64(cum)/float64(total) - want
			if d < 0 {
				d = -d
			}
			if d <= bestD { // 一样近的取后面的切口(跟「从后往前」一致)
				best, bestD = c, d
			}
		}
		return []string{span(0, best), span(best, k)}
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

// translationLineWanted:这一行原文该不该有译文:有字母,不是整行括号(背景人声、标注),不是署名行,不是间奏标注。
func translationLineWanted(text string) bool {
	if !strings.ContainsFunc(text, unicode.IsLetter) || parenOnlyLine(text) || IsDefaultCreditLine(text) {
		return false
	}
	core := strings.TrimFunc(text, func(r rune) bool { return unicode.IsSpace(r) || unicode.IsPunct(r) || unicode.IsSymbol(r) })
	return !translationInterludeRe.MatchString(core)
}

// FillTranslationGaps:译文行数比原文少时补空行。lines 是各行原文、tr 是各行译文(空串 = 没有),按行序一一对应;返回补过
// 的一份,tr 不改。该有译文的行(translationLineWanted)里有译文的不到 2/3 时不补(整段没译,不是行数没对上);空行要
// 紧跟在有译文的一行后面、连续不超过 translationFillMaxRun 行,用上一行的译文按 SplitTranslation 从后往前分(上一行留前面
// 剩下的那段)。调用方先确认这家的译文行数确实比原文少。
func FillTranslationGaps(lines, tr []string) []string {
	out := append([]string(nil), tr...)
	if len(out) != len(lines) {
		return out
	}
	wanted, have := 0, 0
	for j, l := range lines {
		if translationLineWanted(l) {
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
			return k < len(lines) && strings.TrimSpace(out[k]) == "" && translationLineWanted(lines[k])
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
			parts := SplitTranslation(out[j-1], run+1, nil)
			for k, p := range parts {
				out[j-1+k] = p
			}
		}
		j = e
	}
	return out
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

// fixTranslationLines:聚合第 11 步挑中的那一份译文(got:基准行号 → 译文)按行数规则补齐、再做逗号规范化。a 是这家对基准
// 的对齐结果(base 为真时它就是正文基准,没有 2:1 配对);own 是这家自己的行、ownTr 是这条译文轨的行(判这家的译文行数是不是
// 比原文少)。got 不改,返回新的一份。
func fixTranslationLines(out []OutLine, got map[int]TimedText, a *aligned, base bool, own []Line, ownTr []TimedText) map[int]TimedText {
	res := make(map[int]TimedText, len(got))
	for j, t := range got {
		res[j] = t
	}
	text := func(j int) string { return strings.TrimSpace(res[j].Text) }
	// 两行原文对来源的一行:按逗号拆给两行(挑最接近原文字数比例的切口),没有逗号两行都挂整句。
	if !base && a != nil {
		for _, p := range a.pairs {
			if len(p.Base) != 2 {
				continue
			}
			b0, b1 := p.Base[0], p.Base[1]
			if text(b0) == "" || text(b1) != "" || !translationLineWanted(out[b1].Text()) {
				continue
			}
			parts := SplitTranslation(res[b0].Text, 2, []int{letterRunes(out[b0].Text()), letterRunes(out[b1].Text())})
			t0, t1 := res[b0], TimedText{Start: out[b1].Start}
			t0.Text, t0.Syl = parts[0], nil
			t1.Text = parts[1]
			res[b0], res[b1] = t0, t1
		}
	}
	// 这家的译文行数比它自己的原文行数少:译文把几句写成了一行,补空行。
	wantedOwn, trLines := 0, 0
	for _, l := range own {
		if translationLineWanted(l.Text) {
			wantedOwn++
		}
	}
	for _, t := range ownTr {
		if strings.TrimSpace(t.Text) != "" {
			trLines++
		}
	}
	if trLines < wantedOwn {
		lines := make([]string, len(out))
		tr := make([]string, len(out))
		for j := range out {
			lines[j] = out[j].Text()
			tr[j] = res[j].Text
		}
		for j, s := range FillTranslationGaps(lines, tr) {
			if strings.TrimSpace(s) != "" && strings.TrimSpace(res[j].Text) == "" {
				res[j] = TimedText{Start: out[j].Start, Text: s}
			} else if s != res[j].Text {
				t := res[j]
				t.Text, t.Syl = s, nil
				res[j] = t
			}
		}
	}
	// 逗号规范化:所有行、所有来源的译文都做;换完空了的行不要。
	for j, t := range res {
		t.Text = NormalizeTranslationCommas(t.Text)
		if t.Text == "" {
			delete(res, j)
			continue
		}
		res[j] = t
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
