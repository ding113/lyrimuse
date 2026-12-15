package lyricsagg

import (
	"regexp"
	"strings"
	"unicode"
	"unicode/utf8"
)

// 括号写的背景人声(和声、回声)。没有用结构化标记(TTML 的 <span ttm:role="x-bg">)标成背景人声、但写在括号里的,一律当背景人声
// (2026-11-30 用户定),有两种写法:
//
//   - 写在主句行内:「main words (echo)」;
//   - 单独成一行、整行都在括号里。
//
// 聚合前(Clean 之后)把它们从正文里拆出来、挂成主句的背景人声(Line.BG),行对齐、逐字投影、背景人声都按拆过的算;不拆的话,
// 单独成行的那几行会被当成主唱行(行数对不上、叠唱时几行同时亮),别家把同一句挂成背景人声时还会重复一遍。所有来源都拆,
// 逐字 TTML 来源(AMLL、Apple Music)也一样:它们的 x-bg 照旧算结构化的背景人声、挑的时候优先,没标 x-bg 的括号同样拆出来。
// 括号段能不能拆的判据同引擎 bgparen.go 的 parenBGLine:标注(Live、Remix、x2、间奏……)、演唱者标签、署名与标题行、紧贴
// 前一个字的注释、嵌套或不成对的括号都不拆,拿不准就整行不拆。整行括号行挂到上一行主句(紧跟着它的),挂不上的挂到离得近的
// 那一行(下一行主句的开头也行);两边都隔得很远的(间奏里单独唱的一句)照旧当主唱行。见 docs/research/lyrics-rewrite/
// 06-engine-integration.md §11、§14。

const (
	// parenSameStartMs:括号行跟上一行主句的行首差这么多以内算「同一时刻」(LRC 把主句和背景人声写成两行同一个时间戳)。
	parenSameStartMs = 100
	// parenAdjacentMs:括号行的行首晚于上一行主句的行尾不超过这么多算「紧挨着」(唱完一句接一句回声);早于行尾就是重叠。
	parenAdjacentMs = 300
	// parenLRCWindowMs:只有逐行时间、没有行尾的来源(LRC)看不出重叠,括号行的行首在上一行主句开唱后这么久以内就算跟着它的
	// 背景人声。
	parenLRCWindowMs = 10000
	// parenFarMs:挂不到上一行的整行括号行,挂到离得近的那一行(上一行主句之后、或者下一行主句之前),这么远以内才挂;两边都
	// 隔得更远的(间奏里单独唱的一句)照旧当主唱行,免得给某一行拖出一大段尾巴、或者让它提前十几秒亮起来。
	parenFarMs = 10000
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

// vocalOfLine:整行括号行当成背景人声:有逐字的按逐字的起止,没有的按行的起止(行尾可能是 0,合成时补成主句的行尾)。side:挂在
// 下一行(VocalBefore)还是上一行(VocalAfter)主句上;有逐字的不记。
func vocalOfLine(l Line, side string) Vocal {
	v := Vocal{Start: l.Start, End: l.End, Text: strings.TrimSpace(l.Text), Syl: append([]Syllable(nil), l.Syl...)}
	if len(v.Syl) == 0 {
		v.Side = side
	}
	if len(v.Syl) > 0 {
		v.Start = v.Syl[0].Start
		for _, s := range v.Syl {
			v.End = max(v.End, s.End)
		}
	}
	return v
}

// mergeVocal:把两段背景人声按时间先后接成一段(一行主句下面有两段和声)。两边都有逐字才保留逐字,否则按整段的起止。
func mergeVocal(a *Vocal, b Vocal) *Vocal {
	if a == nil || strings.TrimSpace(a.Text) == "" {
		return &b
	}
	if b.Start < a.Start {
		first := b
		return mergeVocal(&first, *a)
	}
	out := Vocal{Start: min(a.Start, b.Start), End: max(a.End, b.End), Text: strings.TrimSpace(a.Text) + " " + strings.TrimSpace(b.Text)}
	if a.Side == b.Side {
		out.Side = a.Side
	}
	if len(a.Syl) > 0 && len(b.Syl) > 0 {
		out.Syl = append([]Syllable(nil), a.Syl...)
		if last := &out.Syl[len(out.Syl)-1]; !strings.HasSuffix(last.Text, " ") {
			last.Text += " "
		}
		out.Syl = append(out.Syl, b.Syl...)
	}
	return &out
}

// parenSide:行内的括号段 segs 都在主句前面(VocalBefore)、都在后面(VocalAfter),还是两边都有(空)。
func parenSide(text string, segs [][2]int) string {
	outside := func(from, to int) bool { // [from, to) 里括号段外面有没有字
		for i, r := range text[from:to] {
			at := from + i
			inSeg := false
			for _, s := range segs {
				inSeg = inSeg || at >= s[0] && at < s[1]
			}
			if !inSeg && (unicode.IsLetter(r) || unicode.IsDigit(r)) {
				return true
			}
		}
		return false
	}
	switch {
	case !outside(0, segs[len(segs)-1][0]):
		return VocalBefore
	case !outside(segs[0][1], len(text)):
		return VocalAfter
	}
	return ""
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
		l.BG = mergeVocal(l.BG, Vocal{Start: l.Start, End: l.End, Text: strings.Join(parts, " "), Side: parenSide(l.Text, segs)})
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
	l.BG = mergeVocal(l.BG, vocalOfLine(Line{Start: bgSyl[0].Start, Text: joinSyllables(bgSyl), Syl: bgSyl}, ""))
	return l, true
}

// hasStructuredBG:结构化的背景人声(逐字 TTML 来源的 x-bg)。有它的候选不拆括号:正文里剩下的括号是来源判成主唱的部分。
func hasStructuredBG(c Candidate) bool {
	return parenStructuredBG[c.Source] && hasSyllables(c) && hasBG(c)
}

// SplitParenBackground 把一份候选里括号写的背景人声拆出来挂成背景人声(见本文件头注),返回拆过的一份和有没有拆。c 不改。
// 所有来源都拆,逐字 TTML 来源已有的 x-bg 保留(拆出来的接在后面)。
//
// 单独成行的括号行先看能不能挂到上一行主句上:行首跟主句的行首差不超过 parenSameStartMs;主句(连同它已经挂上的背景人声)
// 有行尾时,早于行尾(重叠)或者晚于行尾不超过 parenAdjacentMs(紧挨着);主句没有行尾(LRC)时,在主句开唱后
// parenLRCWindowMs 以内。挂不上的(开头那几行、间隔长一点的)等下一行主句出现,挂到离得近的那一边:上一行主句之后、
// 或者下一行主句之前,隔着 parenFarMs 以内;两边都更远的照旧当主唱行。
// 挂走的括号行在译文、读音里对应的那一行一起去掉(按 itunes:key,或者同一时刻的那一行),免得它们挂到别的行上;行内拆过的,
// 译文、读音同一行里的括号段一起去掉。
func SplitParenBackground(c Candidate) (Candidate, bool) {
	type moved struct {
		start     int
		key       string
		sameStart bool
		text      string // 括号里的原文
	}
	type waitingLine struct {
		line Line
		key  string
	}
	var gone, inline []moved
	var waiting []waitingLine // 挂不到上一行的整行括号行,等下一行主句出现再按远近定
	crushed := 0              // 挂到上一行、离下一行近得唱不完的整行括号行有几行
	lines := make([]Line, 0, len(c.Lines))
	keys := make([]string, 0, len(c.Lines))
	anchor := -1 // lines 里最近的一行主句
	// prevEnd:上一行主句(连同它已经挂上的背景人声)的行尾;没有行尾的(LRC)按行首算。
	prevEnd := func() int {
		p := lines[anchor]
		end := p.End
		if p.BG != nil {
			end = max(end, p.BG.End)
		}
		if end <= 0 {
			end = p.Start
		}
		return end
	}
	// nearPrev:括号行紧跟着上一行主句:同一时刻、重叠、紧挨着行尾,或者(LRC)在主句开唱后 parenLRCWindowMs 以内。
	nearPrev := func(l Line) (near, same bool) {
		p := lines[anchor]
		pEnd := p.End
		if p.BG != nil {
			pEnd = max(pEnd, p.BG.End)
		}
		same = abs(l.Start-p.Start) <= parenSameStartMs
		near = l.Start-p.Start <= parenLRCWindowMs
		if pEnd > 0 {
			near = l.Start-pEnd <= parenAdjacentMs
		}
		return near || same, same
	}
	// resolve:等着的括号行在下一行主句 next 出现时(next 为 nil:后面没有主句了)定下来。连着的几行括号(相邻两行隔
	// parenFarMs 以内;没有行尾的按行首算)当一组:挂到离得近的那一边 —— 上一行主句之后、或者下一行主句之前,隔着 parenFarMs
	// 以内;两边都更远的(间奏里单独唱的几句)照旧当主唱行。组跟组之间隔得远的,前一组只看上一行、后一组只看下一行,中间的留着。
	resolve := func(next *Line) {
		// 跟上一行主句是一对、离下一行又近得唱不完:两个人同时唱,LRC 把另一位那一句排在了下一行前面。隔着间奏也挂上一行,来源给
		// 这一句的时间不作数,跟着主句(26-second-voice.md §3)。
		if next != nil && anchor >= 0 && len(waiting) == 1 && crushedBefore(waiting[0].line, next.Start) {
			w, prev := waiting[0], &lines[anchor]
			if voiceKindOf(newTokenizer(Normalizer{}), prev.Text, w.line.Text) != voiceOther && (crushed >= 3 || closerText(w.line.Text, prev.Text, next.Text)) {
				prev.BG = mergeVocal(prev.BG, Vocal{Start: prev.Start, End: prev.End, Text: strings.TrimSpace(w.line.Text), Side: VocalAfter})
				gone = append(gone, moved{start: w.line.Start, key: w.key, text: w.line.Text})
				waiting = nil
			}
		}
		end := func(l Line) int {
			if l.End > 0 {
				return l.End
			}
			return l.Start
		}
		var groups [][]waitingLine
		for _, w := range waiting {
			if n := len(groups); n > 0 {
				last := groups[n-1][len(groups[n-1])-1].line
				if w.line.Start-end(last) <= parenFarMs {
					groups[n-1] = append(groups[n-1], w)
					continue
				}
			}
			groups = append(groups, []waitingLine{w})
		}
		for gi, g := range groups {
			dPrev, dNext := 1<<31-1, 1<<31-1
			if gi == 0 && anchor >= 0 {
				dPrev = max(0, g[0].line.Start-prevEnd())
			}
			if gi == len(groups)-1 && next != nil {
				dNext = max(0, next.Start-end(g[len(g)-1].line))
			}
			for _, w := range g {
				switch {
				case dNext <= dPrev && dNext <= parenFarMs:
					next.BG = mergeVocal(next.BG, vocalOfLine(w.line, VocalBefore))
					gone = append(gone, moved{start: w.line.Start, key: w.key, text: w.line.Text})
				case dPrev <= parenFarMs:
					lines[anchor].BG = mergeVocal(lines[anchor].BG, vocalOfLine(w.line, VocalAfter))
					gone = append(gone, moved{start: w.line.Start, key: w.key, text: w.line.Text})
				default:
					lines = append(lines, w.line)
					keys = append(keys, w.key)
				}
			}
		}
		waiting = nil
	}
	for i, l := range c.Lines {
		key := ""
		if i < len(c.Keys) {
			key = c.Keys[i]
		}
		if parenOnlyLine(l.Text) {
			// 跟后面那一行主句同一时刻(LRC 把背景人声写在主句前面、同一个时间戳):挂那一行,不看上一行。
			sameAsNext := false
			for k := i + 1; k < len(c.Lines); k++ {
				if !parenOnlyLine(c.Lines[k].Text) {
					sameAsNext = abs(c.Lines[k].Start-l.Start) <= parenSameStartMs
					break
				}
			}
			if anchor >= 0 && len(waiting) == 0 && !sameAsNext {
				if near, same := nearPrev(l); near {
					lines[anchor].BG = mergeVocal(lines[anchor].BG, vocalOfLine(l, VocalAfter))
					gone = append(gone, moved{l.Start, key, same, l.Text})
					if i+1 < len(c.Lines) && crushedBefore(l, c.Lines[i+1].Start) {
						crushed++
					}
					continue
				}
			}
			waiting = append(waiting, waitingLine{l, key})
			continue
		}
		if nl, ok := splitInlineParen(l); ok {
			m := moved{start: l.Start, key: key}
			if l.BG == nil {
				m.text = nl.BG.Text
			}
			l = nl
			inline = append(inline, m)
		}
		resolve(&l)
		lines = append(lines, l)
		keys = append(keys, key)
		anchor = len(lines) - 1
	}
	resolve(nil)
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
			paren := map[string]string{}
			var kept []TimedText
		next:
			for _, t := range tr.Lines {
				for _, g := range gone {
					if t.Key != "" && t.Key == g.key || t.Key == "" && abs(t.Start-g.start) <= parenTrackToleranceMs &&
						(!g.sameStart || parenOnlyLine(t.Text)) {
						paren[g.text] = t.Text
						continue next
					}
				}
				for _, m := range inline {
					if t.Key != "" && t.Key == m.key || t.Key == "" && abs(t.Start-m.start) <= parenTrackToleranceMs {
						if s, ok := parenStripAux(t.Text); ok {
							if m.text != "" {
								paren[m.text] = strings.Join(parenSegRe.FindAllString(t.Text, -1), " ")
							}
							t.Text, t.Syl = s, nil
						}
						break
					}
				}
				kept = append(kept, t)
			}
			res[ti].Lines = kept
			if len(paren) > 0 {
				res[ti].Paren = paren
			}
		}
		return res
	}
	out.Trans, out.Roma = fix(c.Trans), fix(c.Roma)
	return out, true
}

// crushedBefore:整行括号行 l 到下一行开头 next 之间唱不完:一个音节不到 crushedSyllableMs。不是在那儿唱的,是文本只能一先一后写。
func crushedBefore(l Line, next int) bool {
	return next > l.Start && next-l.Start < crushedSyllableMs*syllableCount(l.Text)
}

// closerText:text 的字更像 a 还是更像 b。
func closerText(text, a, b string) bool {
	var n Normalizer
	t := n.Norm(text).R
	return LineSim(t, n.Norm(a).R) > LineSim(t, n.Norm(b).R)
}

// bgRepeatsMain:要挂到第 j 行的背景人声跟附近(前两行到后三行)另一行主句的正文一样、时间又重叠,而且几乎同时开始(行首差
// 1 秒以内)—— 那是同一句被两家写成了两样(背景人声来源把它挂成和声,正文基准却把它当主唱写成了单独一行),再挂上去同一时刻
// 就显示两遍。开头隔得开的不算:接在一句后面、把整句再唱一遍的回声(哪怕跟那一句的尾巴重叠)本来就该挂;时间不重叠的也不算;
// 跟自己这一行一样的也不算(「Kills me slowly (slowly)」)。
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
		if out[k].Start < bg.End && out[k].End > bg.Start && abs(out[k].Start-bg.Start) <= 1000 && norm.NormString(out[k].Text()) == key {
			return true
		}
	}
	return false
}
