package lyricsagg

import (
	"sort"
	"strings"
	"unicode"
)

// 写在括号里的另一位歌手(26-second-voice.md)。两个人同时各唱一句的歌,没有演唱者标记的来源把其中一位写成主句、另一位写进括号:
// 「甲的一句 (乙的一句)」,或者括号单独成一行。一律当背景人声(bgparen.go)的话,乙整首都是主句下面的小字;而且文本只能一先一后写,
// 照着它对出来的逐字总有一句被压扁(一个字二三十毫秒),乙那一句在句尾一闪就过去了。
//
// 括号默认还是背景人声。同时满足下面几条才把乙拆成单独的一行,跟甲分两边:
//   - 署名里有两位以上的歌手(Track.Duet),没有一家标了演唱者,也没有结构化的背景人声(x-bg:有人专门判过那是背景人声);
//   - 带括号的行里一半以上,括号里那句跟主句差不多长、词却不同(voiceOwn),而且至少有 duetMinOwn 种(重复的副歌只算一次);
//     连同两个人唱同一句的(voiceSame)占七成以上。回声、和声、语气词都到不了这个数。
//
// 拆出来以后:正文都记 v1(主歌谁唱的没有来源知道,不猜),括号里那一位记 v2;两个人同时唱同一句的只显示一遍。乙自己的逐字时间像是
// 真唱的就用它(一问一答);被压扁的、只有逐行时间的,按主句同一个节奏走。

const (
	duetMinOwn = 4
	// duetMinAnswerKinds:只署了一位歌手时,一问一答的句子至少这么多种(重复的只算一次)。一种句子反复喊的是口号、和声。
	duetMinAnswerKinds = 2
	duetOwnShare       = 0.5
	duetPairShare      = 0.7
	// 括号里那句的音节数是主句的这么多倍以内算差不多长。
	duetSizeMin, duetSizeMax = 0.6, 1.67
	// duetSameShare:两句的词有这么多一样,或者只差一个词(转写出入),就是同一句。
	duetSameShare = 0.9
	// 一个音节不到 crushedSyllableMs,或者不到主句的 crushedPace 倍:不是真唱的时间,是文本排在中间被压扁的。
	crushedSyllableMs = 90
	crushedPace       = 0.5
)

type voiceKind int

const (
	voiceOther voiceKind = iota // 和声、语气词、跟主句长短差得多的
	voiceSame                   // 跟主句同一句
	voiceOwn                    // 跟主句差不多长、词不同:另一位自己的一句
)

// voiceKindOf:括号里那句 other 跟主句 main 是什么关系。
func voiceKindOf(tz *tokenizer, main, other string) voiceKind {
	a, b := tz.tokens(main, 0, nil), tz.tokens(other, 0, nil)
	if len(a) == 0 || len(b) == 0 || isInterjectionLine(other) {
		return voiceOther
	}
	if r := float64(syllableCount(other)) / float64(syllableCount(main)); r < duetSizeMin || r > duetSizeMax {
		return voiceOther
	}
	pairs, ok := alignTokens(tz, a, b, newMatcher(tz, a, b))
	if !ok {
		return voiceOther
	}
	got, hitA, hitB := int32(0), map[int]bool{}, map[int]bool{}
	for _, p := range pairs {
		got += p.w
		hitA[p.a], hitB[p.b] = true, true
	}
	if float64(got) >= duetSameShare*float64(max(tokensWeight(a), tokensWeight(b))) || max(len(a)-len(hitA), len(b)-len(hitB)) < 2 {
		return voiceSame
	}
	return voiceOwn
}

// bracketEvidence:判括号里是不是另一位歌手要的别的材料。credited:署名里有两位以上的歌手(Track.Duet);sung:各行括号里那一句在
// 别家写成主唱的样子(parentiming.go);bgSyl:各行背景人声的逐字取自哪一家(pickBackgroundVocals);base:正文基准。
type bracketEvidence struct {
	credited bool
	sung     []parenSung
	bgSyl    []string
	base     string
}

// splitSecondVoice 把括号里的另一位歌手拆成单独的行(见文件头注)。out 是挑好背景人声的各行,bounds 是挑背景人声之前各行的起止(挂
// 背景人声时行界被它撑大过),sources 是背景人声的来源,aux 按括号里的原文找它的译文、读音。perLine 跟着行重排。返回提供第二位歌手
// 最多的来源;不是这种歌时原样返回,来源为空。
//
// 署名里有两位以上歌手的(ev.credited)照上面的判据。只署了一位的不看署名,看一问一答(answers):这样的行至少 duetMinOwn 行、
// 至少 duetMinAnswerKinds 种、占带括号的行一半以上,就只拆这几行,别的括号照旧是背景人声(28-call-and-response.md)。
func splitSecondVoice(norm Normalizer, out []OutLine, bounds [][2]int, sources []bgSource, perLine [][]textTiming, ev bracketEvidence,
	aux func(text string) (translation, translit string)) ([]OutLine, [][]textTiming, string) {
	for _, s := range sources {
		if s.structured {
			return out, perLine, ""
		}
	}
	tz := newTokenizer(norm)
	kinds := make([]voiceKind, len(out))
	answered := make([]bool, len(out))
	total, own, same, answer := 0, 0, 0, 0
	distinct, answerKinds, from := map[string]bool{}, map[string]bool{}, map[string]int{}
	for j, l := range out {
		if l.BG == nil {
			continue
		}
		total++
		text := bgText(l.BG)
		switch kinds[j] = voiceKindOf(tz, l.Text(), text); kinds[j] {
		case voiceOwn:
			own++
			distinct[norm.NormString(text)] = true
			from[l.BGSource]++
			if j < len(ev.sung) && answers(norm, l, ev.sung[j], sources, ev.base, j) {
				answered[j] = true
				answer++
				answerKinds[norm.NormString(text)] = true
			}
		case voiceSame:
			same++
		}
	}
	credited := ev.credited && len(distinct) >= duetMinOwn && float64(own) >= duetOwnShare*float64(total) &&
		float64(own+same) >= duetPairShare*float64(total)
	if !credited && (answer < duetMinOwn || len(answerKinds) < duetMinAnswerKinds || float64(answer) < duetOwnShare*float64(total)) {
		return out, perLine, ""
	}

	type row struct {
		l  OutLine
		pl []textTiming
	}
	rows := make([]row, 0, len(out)+own)
	for j, l := range out {
		l.Agent = "v1"
		bg, kind := l.BG, kinds[j]
		ownTime := bg != nil && sungTiming(l, bg)
		if kind == voiceOther || kind == voiceSame && ownTime && bg.Start >= lastWordStart(l.Pieces) || !credited && !answered[j] {
			rows = append(rows, row{l, perLine[j]}) // 没有括号的、和声、唱完之后的回声(只署一位的:不是一问一答的):照旧
			continue
		}
		l.BG, l.BGSource = nil, ""
		l.Start, l.End = bounds[j][0], bounds[j][1]
		if kind == voiceSame {
			rows = append(rows, row{l, perLine[j]})
			continue // 两个人同时唱同一句:只显示一遍
		}
		text := strings.TrimSpace(stripParenRunes(bgText(bg)))
		second := OutLine{Start: l.Start, End: l.End, Agent: "v2", Pieces: []Piece{{Text: text}}}
		second.Translation, second.Translit = aux(bgText(bg))
		switch {
		case ownTime:
			second.Pieces, second.SylSource = stripParenPieces(bg.Pieces), out[j].BGSource
			if j < len(ev.bgSyl) && ev.bgSyl[j] != "" {
				second.SylSource = ev.bgSyl[j]
			}
			second.Start, second.End = timedSpan(second.Pieces)
			// 先唱完括号那一句、再唱主句(一问一答):主句从它自己的第一个字算起,不跟着那一句一起亮。
			if first, _ := timedSpan(l.Pieces); l.Timed() && second.End <= first+parenEdgeMs {
				l.Start = max(l.Start, first)
			}
		case l.Timed():
			// 行的起止跟主句一样:两句一起进、一起退。
			second.Pieces, second.SylSource = singAlong(l.Pieces, text), l.SylSource
		}
		rows = append(rows, row{l, perLine[j]}, row{second, nil})
	}
	sort.SliceStable(rows, func(a, b int) bool { return rows[a].l.Start < rows[b].l.Start })
	lines, timings := make([]OutLine, len(rows)), make([][]textTiming, len(rows))
	for i, r := range rows {
		lines[i], timings[i] = r.l, r.pl
	}
	return lines, timings, sourcesByCount(from)[0]
}

// sungTiming:背景人声自己的逐字时间像不像真唱的(sungPace)。
func sungTiming(main OutLine, bg *OutVocal) bool { return sungPace(main.Pieces, bg.Pieces) }

// sungPace:pieces 的逐字时间像不像真唱的:有逐字,一个音节的时长(中位数)不短得离谱,也不比主句 main 快一倍以上。
func sungPace(main, pieces []Piece) bool {
	pace, n := paceOf(pieces)
	if n < 2 || pace < crushedSyllableMs {
		return false
	}
	mainPace, _ := paceOf(main)
	return float64(pace) >= crushedPace*float64(mainPace)
}

// paceOf:一个音节唱多久(各计时段的中位数),以及有几个计时段。
func paceOf(ps []Piece) (ms, n int) {
	var durs []int
	for _, p := range ps {
		if p.Timed && containsLetter(p.Text) {
			durs = append(durs, (p.End-p.Start)/syllableCount(p.Text))
		}
	}
	return medianInts(durs), len(durs)
}

// lastWordStart:最后一个字开始唱的时刻。
func lastWordStart(ps []Piece) int {
	at := 0
	for _, p := range ps {
		if p.Timed && containsLetter(p.Text) {
			at = p.Start
		}
	}
	return at
}

func timedSpan(ps []Piece) (start, end int) {
	start = -1
	for _, p := range ps {
		if p.Timed {
			if start < 0 || p.Start < start {
				start = p.Start
			}
			end = max(end, p.End)
		}
	}
	return max(0, start), end
}

// beat 是主句的一个计时段:从第 at 个音节起,共 n 个音节。
type beat struct{ at, n, start, end int }

// singAlong:text 跟主句 main 同时唱,逐字时间按主句的节奏给。音节数一样就一个对一个;比主句少的对齐句尾(同一个韵脚落在一起,主句
// 多出来的在开头);比主句多的按比例摊。
func singAlong(main []Piece, text string) []Piece {
	var beats []beat
	total := 0
	for _, p := range main {
		if p.Timed && containsLetter(p.Text) {
			b := beat{total, syllableCount(p.Text), p.Start, p.End}
			beats = append(beats, b)
			total += b.n
		}
	}
	units := vocalUnits(text)
	n := 0
	for _, u := range units {
		if u.Timed {
			n += syllableCount(u.Text)
		}
	}
	if len(beats) == 0 || n == 0 {
		return []Piece{{Text: text}}
	}
	at, scale := float64(total-n), 1.0
	if n > total {
		at, scale = 0, float64(total)/float64(n)
	}
	for i := range units {
		if !units[i].Timed {
			continue
		}
		next := at + float64(syllableCount(units[i].Text))*scale
		units[i].Start, units[i].End = beatTime(beats, at, false), beatTime(beats, next, true)
		at = next
	}
	return units
}

// beatTime:唱到第 x 个音节是几点。正好在两段交界上时,句子的开头(end=false)取后一段的开始,结尾取前一段的结束。
func beatTime(beats []beat, x float64, end bool) int {
	const eps = 1e-6
	for i, b := range beats {
		stop := float64(b.at + b.n)
		if x < stop-eps || end && x <= stop+eps || i == len(beats)-1 {
			f := min(1, max(0, (x-float64(b.at))/float64(b.n)))
			return b.start + int(f*float64(b.end-b.start)+0.5)
		}
	}
	return 0
}

// vocalUnits 把一句切成计时单元:不用空格分词的文字一个字一个,其余一个词一个;标点跟着前一个单元(句首的跟着后一个),空格是不计时的
// 文本。时间还没填。
func vocalUnits(text string) []Piece {
	var out []Piece
	lead, word := "", false // word:最后一个单元还能接着加字母
	for _, r := range text {
		switch {
		case unicode.IsSpace(r):
			if len(out) > 0 && out[len(out)-1].Timed {
				out = append(out, Piece{Text: " "})
			}
			word = false
		case unspaced(r):
			out = append(out, Piece{Text: lead + string(r), Timed: true})
			lead, word = "", false
		case unicode.IsLetter(r) || unicode.IsDigit(r):
			if word {
				out[len(out)-1].Text += string(r)
				continue
			}
			out = append(out, Piece{Text: lead + string(r), Timed: true})
			lead, word = "", true
		case len(out) > 0 && out[len(out)-1].Timed:
			out[len(out)-1].Text += string(r)
		default:
			lead += string(r)
		}
	}
	return out
}

// stripParenPieces:背景人声的分段去掉括号,只剩括号的那几段不要。
func stripParenPieces(ps []Piece) []Piece {
	out := make([]Piece, 0, len(ps))
	for _, p := range ps {
		if p.Text = stripParenRunes(p.Text); p.Text != "" {
			out = append(out, p)
		}
	}
	return out
}

// syllableCount:一段文字大约几个音节:不用空格分词的文字一个字一个;其余按元音组数,词尾不发音的 e 不算(love、time;maple 这种算),
// 一个词至少一个。至少是 1。
func syllableCount(s string) int {
	isVowel := func(r rune) bool {
		return strings.ContainsRune("aeiouyàáâãäåèéêëìíîïòóôõöùúûüýÿæœаеёиоуыэюя", r)
	}
	n := 0
	var word []rune
	flush := func() {
		groups := 0
		for i, r := range word {
			if isVowel(r) && (i == 0 || !isVowel(word[i-1])) {
				groups++
			}
		}
		if k := len(word) - 1; k >= 2 && word[k] == 'e' && !isVowel(word[k-1]) && (word[k-1] != 'l' || isVowel(word[k-2])) {
			groups--
		}
		if len(word) > 0 {
			n += max(1, groups)
		}
		word = word[:0]
	}
	for _, r := range strings.ToLower(s) {
		switch {
		case unspaced(r):
			flush()
			n++
		case unicode.IsLetter(r) || unicode.IsDigit(r):
			word = append(word, r)
		case isApostrophe(r) || unicode.In(r, unicode.Mn, unicode.Mc):
		default:
			flush()
		}
	}
	flush()
	return max(1, n)
}
