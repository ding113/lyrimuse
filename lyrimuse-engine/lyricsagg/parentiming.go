package lyricsagg

// 括号里那一句的逐字时间,取自把它写成主唱的来源(28-call-and-response.md)。正文基准只有逐行时间、把一句写进括号时(Apple Music
// 的逐行歌词就这样写另一个声部),拆出来的背景人声只有整行的起止;别家常把同一句写成主唱:跟主句同一行、不加括号,或者单独一行,
// 带着自己的逐字。括号那一句唱在主句前面(或者后面)时,它的时间就是那一家这一行主句前面(后面)剩下的那几个字。
//
// 这也是判一问一答的证据(duet.go 的 answers):唱在自己的时段里,好几家都写成主唱、没有一家写成背景人声,括号里就是另一位主唱。

const (
	// parenEdgeMs:主句第一个字开始前(最后一个字结束后)这么多以内结束(开始)的字,还算主句外面的。
	parenEdgeMs = 50
	// parenReachMs:括号那一句离主句这么远以内才找:再远就是别的句子了。
	parenReachMs = 5000
)

// parenSung:基准一行括号里那一句,在把它写成主唱、自己计时的来源里的样子:各家按名次排的逐字(终态时间轴,文字是基准括号里的原文,
// 带着括号),和这样写的上游家族(sourceFamily)。
type parenSung struct {
	timings  []parenTiming
	families map[string]bool
}

// parenTiming:一家给括号那一句的逐字。sung:跟这一家自己的主句比,像是真唱的(sungPace)。
type parenTiming struct {
	source string
	v      *OutVocal
	sung   bool
}

func (s *parenSung) add(source string, paren, main projection) {
	s.timings = append(s.timings, parenTiming{source: source, v: &OutVocal{Start: paren.Start, End: paren.End, Pieces: paren.Pieces},
		sung: sungPace(main.Pieces, paren.Pieces)})
	if s.families == nil {
		s.families = map[string]bool{}
	}
	s.families[sourceFamily(source)] = true
}

// best:用哪一家的:名次最高的、像是真唱的那家;都不像就用名次最高的。名次最高的那家有时把这一句压扁了(一个字几十毫秒),别家是好的。
func (s parenSung) best() (parenTiming, bool) {
	for _, t := range s.timings {
		if t.sung {
			return t, true
		}
	}
	if len(s.timings) > 0 {
		return s.timings[0], true
	}
	return parenTiming{}, false
}

// parenFromMain:基准第 j 行括号里那一句 bg 在来源 a 里的逐字。a 把这一行的主句写在 a.byBase[j] 那几行,投上去占了 main 那一段;
// 括号那一句在这几行、连同紧挨着的没配上基准的行里,主句前面剩下的字上(基准写在主句前面的,bg.Side)或者后面剩下的字上(离主句
// parenReachMs 以内)。只看基准写的那一边:回声跟主句是同样的词,主句投到了回声那一遍上时,另一边剩下的正是主句,不能当成括号。
func parenFromMain(a *aligned, j int, bg Vocal, main projection, toFinal func(int) int, norm Normalizer) (projection, bool) {
	p, ok := a.byBase[j]
	if !ok || len(p.Cand) == 0 || bg.Side == "" {
		return projection{}, false
	}
	paired := map[int]bool{}
	for _, q := range a.pairs {
		for _, ci := range q.Cand {
			paired[ci] = true
		}
	}
	lo, hi := p.Cand[0], p.Cand[len(p.Cand)-1]
	for lo > 0 && !paired[lo-1] {
		lo--
	}
	for hi+1 < len(a.c.Lines) && !paired[hi+1] {
		hi++
	}
	var side []Syllable
	for ci := lo; ci <= hi; ci++ {
		for _, s := range a.c.Lines[ci].Syl {
			if !containsLetter(s.Text) {
				continue
			}
			st, en := toFinal(s.Start), toFinal(s.End)
			if bg.Side == VocalBefore && en <= main.Start+parenEdgeMs && st >= main.Start-parenReachMs ||
				bg.Side == VocalAfter && st >= main.End-parenEdgeMs && en <= main.End+parenReachMs {
				side = append(side, s)
			}
		}
	}
	pr := ProjectSyllables(bg.Text, side, toFinal, norm, ProjectOptions{})
	return pr, pr.OK
}

// answers:第 j 行括号里那一句是另一位主唱跟主句一问一答:有逐字、像是真唱的(sungTiming),跟主句的字不重叠(整句在主句前面或者
// 后面);至少两个上游家族把它写成主唱(sung),也没有别家带着逐字把它写进括号(base 是正文基准,括号就是它写的)。只有逐行时间的
// 来源写括号只说明这不是主句那个声部(Apple Music、Musixmatch 的逐行歌词是同一套写法,常常一字不差),不说明是和声;带着逐字还写
// 进括号的,是那一家判过它是背景人声。
func answers(norm Normalizer, l OutLine, sung parenSung, sources []bgSource, base string, j int) bool {
	bg := l.BG
	if bg == nil || len(sung.families) < 2 || !l.Timed() || !sungTiming(l, bg) {
		return false
	}
	first, last := timedSpan(l.Pieces)
	bgFirst, bgLast := timedSpan(bg.Pieces)
	if bgLast > first+parenEdgeMs && bgFirst < last-parenEdgeMs {
		return false
	}
	key := norm.NormString(bgText(bg))
	for _, s := range sources {
		if s.src == base {
			continue
		}
		if pb, ok := s.placed[j]; ok && pb.worded && LineSim(norm.Norm(bgText(pb.v)).R, []rune(key)) >= bgSimilarDup {
			return false
		}
	}
	return true
}
