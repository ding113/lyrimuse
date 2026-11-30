package lyricsagg

import (
	"regexp"
	"strings"
	"unicode"
	"unicode/utf8"
)

// 括号写的背景人声(和声、回声)。除了带结构化背景人声的 TTML 来源(AMLL、Apple Music 的逐字 TTML,背景人声是
// <span ttm:role="x-bg">),多数来源把背景人声写在括号里,有两种写法:
//
//   - 写在主句行内:「main words (echo)」;
//   - 单独成一行、整行都在括号里,时间跟上一行主句相同、重叠,或者紧挨着它的行尾。
//
// 聚合前(Clean 之后)把它们从正文里拆出来、挂成那一行主句的背景人声(Line.BG),行对齐、逐字投影、背景人声都按拆过的算;
// 不拆的话,单独成行的那几行会被当成主唱行(行数对不上、叠唱时几行同时亮),别家把同一句挂成背景人声时还会重复一遍。
// 括号段能不能拆的判据同引擎 bgparen.go 的 parenBGLine:标注(Live、Remix、x2、间奏……)、演唱者标签、署名与标题行、紧贴
// 前一个字的注释、嵌套或不成对的括号都不拆,拿不准就整行不拆。单独成行的括号行跟上一行主句隔得远(独白、旁白)时照旧
// 当主唱行。见 docs/research/lyrics-rewrite/06-engine-integration.md §11。

const (
	// parenSameStartMs:括号行跟上一行主句的行首差这么多以内算「同一时刻」(LRC 把主句和背景人声写成两行同一个时间戳)。
	parenSameStartMs = 100
	// parenAdjacentMs:括号行的行首晚于上一行主句的行尾不超过这么多算「紧挨着」(唱完一句接一句回声);早于行尾就是重叠。
	parenAdjacentMs = 300
	// parenLRCWindowMs:只有逐行时间、没有行尾的来源(LRC)看不出重叠,括号行的行首在上一行主句开唱后这么久以内就算跟着它的
	// 背景人声;隔得更久的(间奏之后单独念的一句)照旧当主唱行。
	parenLRCWindowMs = 10000
	// parenTrackToleranceMs:译文、读音里跟括号行同一时刻的那一行(时间戳差这么多以内)。
	parenTrackToleranceMs = 30
)

var (
	parenSegRe   = regexp.MustCompile(`[(（]([^()（）]*)[)）]`)
	parenDuetRe  = regexp.MustCompile(`^(?:v[1-8]|合|男|女)[:：]\s*`)
	parenCountRe = regexp.MustCompile(`(?i)^(?:[x×*]\s*\d+|\d+\s*[x×*]|repeat|rep|bis)$`)
	parenNoteRe  = regexp.MustCompile(`(?i)^(?:live|explicit|clean|remix|pt\.?\s*\d+|part\s*\d+|.*\bversion|ver\.?|.*\bedit|.*\bmix|instrumental|acoustic|demo|remaster(?:ed)?|intro|outro|chorus|verse.*|bridge|hook|pre-chorus|refrain|interlude|skit|spoken(?: word)?|laughs?|laughing|whispers?|whispering|(?:feat|ft|prod)\..*)$`)
	// parenNoteZhRe:中文的版本、段落标注。比引擎 parenBGLine 多认几个段落词:整行括号行要挂成背景人声,「(间奏)」这种行
	// 不能被当成和声挂上去。
	parenNoteZhRe     = regexp.MustCompile(`伴奏|现场|現場|电影|電影|电视剧|電視劇|插曲|主题曲|主題曲|片尾|片头|片頭|翻唱|原唱|版$|间奏|間奏|前奏|尾奏|副歌|主歌|纯音乐|純音樂`)
	parenCreditZhRe   = regexp.MustCompile(`制作|製作|作词|作詞|作曲|编曲|編曲|监制|監製|混音|录音|錄音|出品|发行|發行`)
	parenCreditEnRe   = regexp.MustCompile(`(?i)\b(?:recorded|mixed|mastered|produced|engineered|programm(?:ed|ing)|arranged|written|composed|strings|vocals)\s+by\b|©|℗|all rights reserved|\bpublishing\b`)
	parenCJKHyphenRe  = regexp.MustCompile(`[\p{Han}\p{Hiragana}\p{Katakana}\p{Hangul}]-|-[\p{Han}\p{Hiragana}\p{Katakana}\p{Hangul}]`)
	parenStructuredBG = map[string]bool{"applemusic": true, "amll": true}
)

// parenRoleLabels:括号里写的是谁在唱(「(男)」「（合）」「(rap)」),不是和声。比对前转小写。
var parenRoleLabels = map[string]bool{
	"男": true, "女": true, "合": true, "合唱": true, "齐唱": true, "齊唱": true, "伴唱": true, "和声": true, "和聲": true,
	"独白": true, "獨白": true, "念白": true, "白": true, "说唱": true, "說唱": true, "旁白": true, "童声": true, "童聲": true,
	"男声": true, "女声": true, "男聲": true, "女聲": true, "男女": true, "rap": true, "all": true, "both": true,
	"国": true, "國": true, "粤": true, "粵": true, "国语": true, "國語": true, "粤语": true, "粵語": true, "台语": true, "台語": true,
}

type parenScript int

const (
	parenScriptOther parenScript = iota
	parenScriptLatin
	parenScriptCJK
)

func parenRuneScript(r rune) parenScript {
	switch {
	case isHan(r) || isKana(r) || isHangul(r):
		return parenScriptCJK
	case unicode.Is(unicode.Latin, r):
		return parenScriptLatin
	}
	return parenScriptOther
}

// parenTextScript:一段文字的文字系统,有中日韩字就算中日韩。
func parenTextScript(s string) parenScript {
	out := parenScriptOther
	for _, r := range s {
		switch parenRuneScript(r) {
		case parenScriptCJK:
			return parenScriptCJK
		case parenScriptLatin:
			out = parenScriptLatin
		}
	}
	return out
}

func parenHasWord(s string) bool {
	return strings.ContainsFunc(s, func(r rune) bool { return unicode.IsLetter(r) || unicode.IsDigit(r) })
}

// parenBalanced:括号成对、不嵌套(多层括号、不成对的都不拆)。
func parenBalanced(s string) bool {
	depth := 0
	for _, r := range s {
		switch r {
		case '(', '（':
			depth++
			if depth > 1 {
				return false
			}
		case ')', '）':
			depth--
			if depth < 0 {
				return false
			}
		}
	}
	return depth == 0
}

// parenContentOK:一段括号里的内容像不像唱出来的背景人声:要有字母,不能是人名清单(带「/」)、演唱者标签、重复次数、版本或
// 段落标注。
func parenContentOK(content string) bool {
	content = strings.TrimSpace(content)
	if !strings.ContainsFunc(content, unicode.IsLetter) || strings.Contains(content, "/") {
		return false
	}
	lower := strings.ToLower(content)
	return !parenRoleLabels[lower] && !parenCountRe.MatchString(lower) && !parenNoteRe.MatchString(lower) && !parenNoteZhRe.MatchString(content)
}

// parenCreditLine:署名行、版权行、标题行「歌手-歌名」。
func parenCreditLine(body string) bool {
	if parenCreditZhRe.MatchString(body) || parenCreditEnRe.MatchString(body) {
		return true
	}
	return strings.Contains(body, "-") && parenCJKHyphenRe.MatchString(body)
}

// parenSkipLine:整行就不该拆的:标签行、带冒号(署名、对白标注)、带「 - 」这类标题写法的。
func parenSkipLine(body string) bool {
	return body == "" || strings.HasPrefix(body, "[") || strings.Contains(body, " - ") || strings.Contains(body, " – ") ||
		strings.Contains(body, " — ") || strings.Contains(body, ":") || strings.Contains(body, "：")
}

// parenSegments:一行行内能拆的括号段(判据同引擎 bgparen.go 的 parenBGLine)。返回去掉括号段之后的主句、各段在 text 里的
// 字节区间(带括号);有一段拿不准、或者拆完主句没有字(整行都在括号里,那是 parenOnlyLine 的事),ok=false。
func parenSegments(text string) (main string, segs [][2]int, ok bool) {
	prefix := parenDuetRe.FindString(text)
	body := text[len(prefix):]
	if parenSkipLine(body) || !parenBalanced(body) {
		return "", nil, false
	}
	ms := parenSegRe.FindAllStringSubmatchIndex(body, -1)
	if len(ms) == 0 {
		return "", nil, false
	}
	kana := strings.ContainsFunc(body, isKana)
	for _, m := range ms {
		content := strings.TrimSpace(body[m[2]:m[3]])
		if !parenContentOK(content) {
			return "", nil, false
		}
		before := body[:m[0]]
		if strings.TrimSpace(before) == "" {
			// 行首括号里只有几个中日韩字、后面还有正文:多半是演唱者名字。
			if parenTextScript(content) == parenScriptCJK && !strings.ContainsFunc(content, func(r rune) bool { return unicode.Is(unicode.Latin, r) }) &&
				utf8.RuneCountInString(content) <= 4 && strings.TrimSpace(body[m[1]:]) != "" {
				return "", nil, false
			}
		} else if prev, _ := utf8.DecodeLastRuneInString(before); !unicode.IsSpace(prev) {
			// 紧贴前一个字:换了文字的是注释(「Einstein(愛因斯坦)」),带假名的行是读音注释。
			if kana || parenRuneScript(prev) != parenTextScript(content) {
				return "", nil, false
			}
		}
		if next, _ := utf8.DecodeRuneInString(body[m[1]:]); unicode.IsLetter(next) || unicode.IsDigit(next) || next == '-' {
			return "", nil, false
		}
		segs = append(segs, [2]int{len(prefix) + m[0], len(prefix) + m[1]})
	}
	main = parenRemoveSegs(body, ms)
	if !parenHasWord(main) || parenCreditLine(body) {
		return "", nil, false
	}
	return prefix + main, segs, true
}

// parenRemoveSegs:去掉 body 里这几段括号(parenSegRe 的匹配位置),连同每段前面的空白;在行首时去掉它后面的空白。
func parenRemoveSegs(body string, ms [][]int) string {
	var b strings.Builder
	last := 0
	for _, m := range ms {
		kept := body[last:m[0]]
		if strings.TrimSpace(b.String()+kept) == "" {
			b.Reset()
			kept = ""
		} else {
			kept = strings.TrimRightFunc(kept, unicode.IsSpace)
		}
		b.WriteString(kept)
		last = m[1]
		if strings.TrimSpace(b.String()) == "" {
			for last < len(body) {
				r, size := utf8.DecodeRuneInString(body[last:])
				if !unicode.IsSpace(r) {
					break
				}
				last += size
			}
		}
	}
	b.WriteString(body[last:])
	return strings.TrimSpace(b.String())
}

// parenOnlyLine:整行都在括号里(一段或几段,括号外没有字),每一段都像唱出来的背景人声。
func parenOnlyLine(text string) bool {
	body := strings.TrimSpace(text)
	if parenSkipLine(body) || !parenBalanced(body) || parenCreditLine(body) {
		return false
	}
	ms := parenSegRe.FindAllStringSubmatchIndex(body, -1)
	if len(ms) == 0 || parenHasWord(parenRemoveSegs(body, ms)) {
		return false
	}
	for _, m := range ms {
		if !parenContentOK(body[m[2]:m[3]]) {
			return false
		}
	}
	return true
}

// parenStripAux:译文 / 读音里同一行的括号段整段去掉(那是背景人声的译文 / 读音)。只要括号配对、每段有字母、去掉之后还有字;
// 拿不准就原样。
func parenStripAux(text string) (string, bool) {
	prefix := parenDuetRe.FindString(text)
	body := text[len(prefix):]
	if !parenBalanced(body) {
		return text, false
	}
	ms := parenSegRe.FindAllStringSubmatchIndex(body, -1)
	if len(ms) == 0 {
		return text, false
	}
	for _, m := range ms {
		if !strings.ContainsFunc(body[m[2]:m[3]], unicode.IsLetter) {
			return text, false
		}
	}
	main := parenRemoveSegs(body, ms)
	if !parenHasWord(main) {
		return text, false
	}
	return prefix + main, true
}

// vocalOfLine:整行括号行当成背景人声:有逐字的按逐字的起止,没有的按行的起止(行尾可能是 0,合成时补成主句的行尾)。
func vocalOfLine(l Line) Vocal {
	v := Vocal{Start: l.Start, End: l.End, Text: strings.TrimSpace(l.Text), Syl: append([]Syllable(nil), l.Syl...)}
	if len(v.Syl) > 0 {
		v.Start = v.Syl[0].Start
		for _, s := range v.Syl {
			v.End = max(v.End, s.End)
		}
	}
	return v
}

// mergeVocal:把 b 接在已有的背景人声 a 后面(一行主句下面有两段和声)。两边都有逐字才保留逐字,否则按整段的起止。
func mergeVocal(a *Vocal, b Vocal) *Vocal {
	if a == nil || strings.TrimSpace(a.Text) == "" {
		return &b
	}
	out := Vocal{Start: min(a.Start, b.Start), End: max(a.End, b.End), Text: strings.TrimSpace(a.Text) + " " + strings.TrimSpace(b.Text)}
	if len(a.Syl) > 0 && len(b.Syl) > 0 {
		out.Syl = append([]Syllable(nil), a.Syl...)
		if last := &out.Syl[len(out.Syl)-1]; !strings.HasSuffix(last.Text, " ") {
			last.Text += " "
		}
		out.Syl = append(out.Syl, b.Syl...)
	}
	return &out
}

// splitInlineParen:行内的括号段拆成背景人声。有逐字的按计时单元分:整个单元都在括号段里的归背景人声,都在外面的归主句,
// 一个单元跨着括号边界(「word(」)就整行不拆。没有逐字的按文字拆,背景人声用这一行的起止。
func splitInlineParen(l Line) (Line, bool) {
	if len(l.Syl) == 0 {
		main, segs, ok := parenSegments(l.Text)
		if !ok {
			return l, false
		}
		parts := make([]string, len(segs))
		for i, s := range segs {
			parts[i] = l.Text[s[0]:s[1]]
		}
		l.BG = mergeVocal(l.BG, Vocal{Start: l.Start, End: l.End, Text: strings.Join(parts, " ")})
		l.Text = main
		return l, true
	}
	joined := joinSyllables(l.Syl)
	_, segs, ok := parenSegments(joined)
	if !ok {
		return l, false
	}
	inSeg := func(pos int) bool {
		for _, s := range segs {
			if pos >= s[0] && pos < s[1] {
				return true
			}
		}
		return false
	}
	var mainSyl, bgSyl []Syllable
	pos := 0
	for _, s := range l.Syl {
		in, out := 0, 0
		for i, r := range s.Text {
			if unicode.IsSpace(r) {
				continue
			}
			if inSeg(pos + i) {
				in++
			} else {
				out++
			}
		}
		pos += len(s.Text)
		switch {
		case in > 0 && out > 0:
			return l, false
		case in > 0:
			bgSyl = append(bgSyl, s)
		default:
			mainSyl = append(mainSyl, s)
		}
	}
	if len(bgSyl) == 0 || len(mainSyl) == 0 {
		return l, false
	}
	l.Syl = mainSyl
	l.Text = strings.TrimSpace(joinSyllables(mainSyl))
	l.BG = mergeVocal(l.BG, vocalOfLine(Line{Start: bgSyl[0].Start, Text: joinSyllables(bgSyl), Syl: bgSyl}))
	return l, true
}

// hasStructuredBG:结构化的背景人声(逐字 TTML 来源的 x-bg)。有它的候选不拆括号:正文里剩下的括号是来源判成主唱的部分。
func hasStructuredBG(c Candidate) bool {
	return parenStructuredBG[c.Source] && hasSyllables(c) && hasBG(c)
}

// SplitParenBackground 把一份候选里括号写的背景人声拆出来挂成背景人声(见本文件头注),返回拆过的一份和有没有拆。c 不改。
// 逐字 TTML 来源(AMLL、Apple Music 逐字)不动:它们的背景人声有结构化标记,没有标记的括号是它们判成主唱的。
//
// 单独成行的括号行挂到上一行主句上,要满足之一:行首跟主句的行首差不超过 parenSameStartMs;主句(连同它已经挂上的背景人声)
// 有行尾时,早于行尾(重叠)或者晚于行尾不超过 parenAdjacentMs(紧挨着);主句没有行尾(LRC)时,在主句开唱后
// parenLRCWindowMs 以内。都不满足(独白、旁白)、或者前面没有主句的,照旧当主唱行。
// 挂走的括号行在译文、读音里对应的那一行一起去掉(按 itunes:key,或者同一时刻的那一行),免得它们挂到别的行上;行内拆过的,
// 译文、读音同一行里的括号段一起去掉。
func SplitParenBackground(c Candidate) (Candidate, bool) {
	if parenStructuredBG[c.Source] && hasSyllables(c) {
		return c, false
	}
	type moved struct {
		start     int
		key       string
		sameStart bool
	}
	var gone, inline []moved
	lines := make([]Line, 0, len(c.Lines))
	keys := make([]string, 0, len(c.Lines))
	anchor := -1 // lines 里最近的一行主句
	for i, l := range c.Lines {
		key := ""
		if i < len(c.Keys) {
			key = c.Keys[i]
		}
		if parenOnlyLine(l.Text) {
			if anchor >= 0 {
				p := &lines[anchor]
				pEnd := p.End
				if p.BG != nil {
					pEnd = max(pEnd, p.BG.End)
				}
				same := abs(l.Start-p.Start) <= parenSameStartMs
				near := l.Start-p.Start <= parenLRCWindowMs
				if pEnd > 0 {
					near = l.Start-pEnd <= parenAdjacentMs
				}
				if same || near {
					p.BG = mergeVocal(p.BG, vocalOfLine(l))
					gone = append(gone, moved{l.Start, key, same})
					continue
				}
			}
			lines = append(lines, l)
			keys = append(keys, key)
			continue
		}
		if nl, ok := splitInlineParen(l); ok {
			l = nl
			inline = append(inline, moved{start: l.Start, key: key})
		}
		lines = append(lines, l)
		keys = append(keys, key)
		anchor = len(lines) - 1
	}
	if len(gone) == 0 && len(inline) == 0 {
		return c, false
	}
	out := c
	out.Lines = lines
	if len(c.Keys) > 0 {
		out.Keys = keys
	}
	fix := func(tracks []TextTrack) []TextTrack {
		if len(tracks) == 0 {
			return tracks
		}
		res := make([]TextTrack, len(tracks))
		for ti, tr := range tracks {
			res[ti] = tr
			var kept []TimedText
		next:
			for _, t := range tr.Lines {
				for _, g := range gone {
					if t.Key != "" && t.Key == g.key || t.Key == "" && abs(t.Start-g.start) <= parenTrackToleranceMs &&
						(!g.sameStart || parenOnlyLine(t.Text)) {
						continue next
					}
				}
				for _, m := range inline {
					if t.Key != "" && t.Key == m.key || t.Key == "" && abs(t.Start-m.start) <= parenTrackToleranceMs {
						if s, ok := parenStripAux(t.Text); ok {
							t.Text, t.Syl = s, nil
						}
						break
					}
				}
				kept = append(kept, t)
			}
			res[ti].Lines = kept
		}
		return res
	}
	out.Trans, out.Roma = fix(c.Trans), fix(c.Roma)
	return out, true
}

// bgRepeatsMain:要挂到第 j 行的背景人声跟附近(前两行到后三行)另一行主句的正文一样、时间又重叠 —— 那一句正文里已经有了
// (背景人声来源把它挂成和声,正文基准却把它当主唱写成了单独一行),再挂上去同一时刻就显示两遍。时间不重叠的不算:先唱一句
// 括号里的回声、下一行主唱再唱一遍是常见的写法。跟自己这一行一样的也不算(「Kills me slowly (slowly)」这种回声本来就该挂)。
func bgRepeatsMain(norm Normalizer, out []OutLine, j int, bg *OutVocal) bool {
	var b strings.Builder
	for _, p := range bg.Pieces {
		b.WriteString(p.Text)
	}
	key := norm.NormString(b.String())
	if key == "" {
		return false
	}
	for k := max(0, j-2); k <= min(len(out)-1, j+3); k++ {
		if k == j {
			continue
		}
		if out[k].Start < bg.End && out[k].End > bg.Start && norm.NormString(out[k].Text()) == key {
			return true
		}
	}
	return false
}
