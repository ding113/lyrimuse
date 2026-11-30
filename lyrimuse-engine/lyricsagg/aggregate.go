package lyricsagg

import (
	"errors"
	"sort"
	"strings"
	"time"
)

// DefaultPriority 是固定的来源优先级(2026-11-29 定):Apple Music 第一,Musixmatch 第二、AMLL 社区第三,
// 其后是网易云、QQ、汽水、酷狗,再往后是补充来源。
var DefaultPriority = []string{
	"applemusic", "musixmatch", "amll", "netease", "qq", "soda", "kugou",
	"lrclib", "kuwo", "migu", "lyricfind", "deezer", "vibe", "genie", "petitlyrics", "zing", "megalobiz",
}

// 时间基准策略。
const (
	TimeBasePlayerNative = "playerNative" // 主簇里有播放器自家的源、且对得上,就以它的时间轴为准(默认)
	TimeBasePriority     = "priority"     // 按固定优先级
)

// ErrNoCandidates:清洗、过滤之后一个能用的候选都没有。
var ErrNoCandidates = errors.New("lyricsagg: no usable candidates")

// Options 是一轮聚合的设置。
type Options struct {
	Priority           []string
	TimeBase           string
	TranslationLang    string
	T2S                func(string) string
	IsCreditLine       func(string) bool
	Now                func() time.Time
	ConsensusThreshold float64
	// MinLineMatch:候选的行要对上基准这么多比例才参与取特性。
	MinLineMatch float64
	// AudioTiming 是本机录音跑出来的逐字对齐(可选);有它时按 AudioOpt 的规则逐行跟文本来源仲裁。
	AudioTiming *AudioAlignment
	AudioOpt    AudioOptions
}

func (o *Options) defaults() {
	if len(o.Priority) == 0 {
		o.Priority = DefaultPriority
	}
	if o.TimeBase == "" {
		o.TimeBase = TimeBasePlayerNative
	}
	if o.TranslationLang == "" {
		o.TranslationLang = "zh-Hans"
	}
	if o.Now == nil {
		o.Now = time.Now
	}
	if o.ConsensusThreshold == 0 {
		o.ConsensusThreshold = 0.5
	}
	if o.MinLineMatch == 0 {
		o.MinLineMatch = 0.3
	}
}

func (o Options) rank(src string) int {
	for i, s := range o.Priority {
		if s == src {
			return i
		}
	}
	return len(o.Priority) + 100
}

// aligned 是一个候选对基准的对齐结果。
type aligned struct {
	c         Candidate
	idx       int
	pairs     []LinePair
	tm        TimeMap
	lineMatch float64
	timing    bool // 时间类特性能不能用
	byBase    map[int]LinePair
}

// Aggregate 跑一轮聚合,返回合成好的文档。流程见包注释和 02-implementation-plan.md §2.3。
func Aggregate(track Track, in []Candidate, opt Options) (Doc, error) {
	doc, _, err := AggregateDetailed(track, in, opt)
	return doc, err
}

// AggregateDetailed 同 Aggregate,另外交出音频仲裁要的那份材料(TextTimings):每一行投影成功的各文本来源的逐字时间。
// 存下来之后,不用再拿一遍候选也能把一份音频对齐结果并进这份合成结果(ApplyAudio)。opt.AudioTiming 非空时返回的文档
// 已经并过音频,TextTimings 仍是并音频之前的那一份。
func AggregateDetailed(track Track, in []Candidate, opt Options) (Doc, TextTimings, error) {
	opt.defaults()
	prov := Provenance{Pipeline: PipelineVersion, Generated: opt.Now().UTC().Format(time.RFC3339)}

	// 1. 清洗、时长过滤。
	type kept struct {
		c      Candidate
		timing bool
	}
	var cands []kept
	for _, c := range in {
		c = Clean(c, CleanOptions{IsCreditLine: opt.IsCreditLine, Title: track.Title, Artist: track.Artist, Norm: Normalizer{T2S: opt.T2S, Chinese: true}})
		cp := CandidateProv{Source: c.Source, Lines: len(c.Lines), Syllables: hasSyllables(c)}
		if len(c.Lines) < 2 {
			cp.Status, cp.Reason = "rejected", "too-few-lines"
			if len(c.Lines) == 0 {
				cp.Reason = "untimed" // 只有纯文本(没有时间戳),当不了计时歌词
			}
			prov.Candidates = append(prov.Candidates, cp)
			continue
		}
		if garbled(c) {
			cp.Status, cp.Reason = "rejected", "garbled-text"
			prov.Candidates = append(prov.Candidates, cp)
			continue
		}
		timing := true
		switch durationVerdict(c, track.DurationMs) {
		case "overshoot":
			cp.Status, cp.Reason = "rejected", "duration-overshoot"
			prov.Candidates = append(prov.Candidates, cp)
			continue
		case "source-duration":
			timing = false // 正文还能用(译文、读音),时间轴不能用
		}
		cands = append(cands, kept{c, timing})
	}
	if len(cands) == 0 {
		return Doc{Prov: prov}, TextTimings{}, ErrNoCandidates
	}

	// 2. 书写系统、归一化。
	var allText []string
	for _, k := range cands {
		for _, l := range k.c.Lines {
			allText = append(allText, l.Text)
		}
	}
	script := DetectScript(allText...)
	norm := Normalizer{T2S: opt.T2S, Chinese: script == ScriptChinese}
	lineNorm := make([][][]rune, len(cands))
	full := make([][]rune, len(cands))
	rank := make([]int, len(cands))
	for i, k := range cands {
		lineNorm[i] = make([][]rune, len(k.c.Lines))
		for j, l := range k.c.Lines {
			lineNorm[i][j] = norm.Norm(l.Text).R
			full[i] = append(full[i], lineNorm[i][j]...)
		}
		rank[i] = opt.rank(k.c.Source)
	}

	// 3. 共识聚类,主簇之外的剔除。
	main := Consensus(full, rank, opt.ConsensusThreshold)
	inMain := map[int]bool{}
	for _, i := range main {
		inMain[i] = true
	}
	order := append([]int(nil), main...)
	sort.SliceStable(order, func(a, b int) bool { return rank[order[a]] < rank[order[b]] })

	// 4. 文本基准 = 主簇里优先级最高的。
	T := order[0]
	base := cands[T].c

	// 5. 逐候选对齐到基准。
	al := map[int]*aligned{}
	starts := func(c Candidate) []int {
		s := make([]int, len(c.Lines))
		for i, l := range c.Lines {
			s[i] = l.Start
		}
		return s
	}
	baseStarts := starts(base)
	for _, i := range order {
		k := cands[i]
		a := &aligned{c: k.c, idx: i, timing: k.timing, byBase: map[int]LinePair{}}
		if i == T {
			for j := range base.Lines {
				a.pairs = append(a.pairs, LinePair{Base: []int{j}, Cand: []int{j}, Sim: 1})
			}
			a.tm, a.lineMatch = Identity(), 1
		} else {
			cs := starts(k.c)
			p1 := AlignLines(lineNorm[T], lineNorm[i], baseStarts, cs, AlignOptions{})
			tm1 := EstimateTimeMap(pairTimes(p1, base, k.c), TimeMapOptions{})
			hint := 0
			if len(tm1.Blocks) > 0 {
				hint = medianOffset(tm1)
			}
			a.pairs = AlignLines(lineNorm[T], lineNorm[i], baseStarts, cs, AlignOptions{OffsetHint: &hint})
			a.pairs = FilterRepeatOutliers(a.pairs, lineNorm[T], baseStarts, cs, 0)
			a.tm = EstimateTimeMap(pairTimes(a.pairs, base, k.c), TimeMapOptions{})
			matched := 0
			for _, p := range a.pairs {
				matched += len(p.Base)
			}
			a.lineMatch = float64(matched) / float64(len(base.Lines))
			if !a.tm.OK {
				a.timing = false
			}
		}
		for _, p := range a.pairs {
			for _, b := range p.Base {
				a.byBase[b] = p
			}
		}
		al[i] = a
	}
	usable := func(i int) bool { return al[i] != nil && al[i].lineMatch >= opt.MinLineMatch }

	// 6. 时间基准。
	TB := -1
	if opt.TimeBase == TimeBasePlayerNative && track.PlayerSource != "" {
		for _, i := range order {
			if cands[i].c.Source == track.PlayerSource && usable(i) && al[i].timing && al[i].lineMatch >= 0.6 {
				TB = i
				break
			}
		}
	}
	if TB < 0 {
		for _, i := range order {
			if usable(i) && al[i].timing {
				TB = i
				break
			}
		}
	}
	if TB < 0 {
		TB = T
	}
	fromBase := func(t int) int { // 基准时间 → 终态时间
		if TB == T {
			return t
		}
		return al[TB].tm.Inverse(t)
	}
	toFinal := func(i int) func(int) int {
		if i == TB {
			return func(t int) int { return t }
		}
		tm := al[i].tm
		return func(t int) int { return fromBase(tm.Map(t)) }
	}

	// 7. 行与逐句时间。
	out := make([]OutLine, len(base.Lines))
	for j, l := range base.Lines {
		st := fromBase(l.Start)
		en := 0
		if l.End > 0 {
			en = fromBase(l.End)
		}
		if TB != T {
			if p, ok := al[TB].byBase[j]; ok && p.Base[0] == j {
				tl := al[TB].c.Lines[p.Cand[0]]
				st = tl.Start
				last := al[TB].c.Lines[p.Cand[len(p.Cand)-1]]
				if len(p.Base) == 1 {
					en = last.End
				}
			}
		}
		out[j] = OutLine{Key: "L" + itoa(j+1), Start: st, End: en, Agent: l.Agent, Pieces: []Piece{{Text: l.Text}}}
	}

	// 8. 逐字时间:每一行取优先级最高、投影成功、跟行首对得上的那个源。
	perLine := make([][]textTiming, len(out)) // 每行投影成功的全部文本来源,给音频仲裁用
	for j := range out {
		for _, i := range order {
			a := al[i]
			if !usable(i) || !a.timing && i != T || !hasSyllables(a.c) {
				continue
			}
			p, ok := a.byBase[j]
			if !ok || len(p.Base) != 1 {
				continue
			}
			var syl []Syllable
			for _, ci := range p.Cand {
				syl = append(syl, a.c.Lines[ci].Syl...)
			}
			if len(syl) == 0 {
				continue
			}
			pr := ProjectSyllables(base.Lines[j].Text, syl, toFinal(i), norm, ProjectOptions{})
			if !pr.OK {
				continue
			}
			if i != TB && abs(pr.Start-out[j].Start) > 1500 {
				continue // 这一行映射过来跟逐句时间差太多,不可信
			}
			perLine[j] = append(perLine[j], textTiming{source: a.c.Source, family: sourceFamily(a.c.Source), pieces: pr.Pieces})
			if out[j].SylSource == "" {
				out[j].Pieces = pr.Pieces
				out[j].SylSource = a.c.Source
			}
		}
	}

	doc := Doc{DurationMs: track.DurationMs}

	// 9. 行界修正:有逐字的行,行界包住全部音节;缺的行尾补上。音频对齐(可选)不在这里并:等整份合成好再按存下来的逐字
	// 时间仲裁(ApplyAudio),跟引擎事后拿 App 交来的对齐结果走同一条路;背景人声、逐音节读音也就跟着整体偏移一起搬。
	finishLineBounds(out, track.DurationMs)

	// 10. 演唱者、背景人声:取优先级最高、带这两项、对得上的源。
	agentSrc, bgSrc := -1, -1
	for _, i := range order {
		if !usable(i) {
			continue
		}
		if agentSrc < 0 && hasAgents(cands[i].c) {
			agentSrc = i
		}
		if bgSrc < 0 && al[i].timing && hasBG(cands[i].c) {
			bgSrc = i
		}
	}
	if agentSrc >= 0 {
		a := al[agentSrc]
		for j := range out {
			if p, ok := a.byBase[j]; ok {
				if ag := a.c.Lines[p.Cand[0]].Agent; ag != "" {
					out[j].Agent = ag
				}
			}
		}
	}
	if bgSrc >= 0 {
		a := al[bgSrc]
		f := toFinal(bgSrc)
		for j := range out {
			p, ok := a.byBase[j]
			if !ok || p.Base[0] != j {
				continue
			}
			if v := a.c.Lines[p.Cand[0]].BG; v != nil && strings.TrimSpace(v.Text) != "" {
				out[j].BG = vocalPieces(*v, f)
				out[j].End = max(out[j].End, out[j].BG.End)
			}
		}
	}

	// 11. 译文:按优先级取一个来源。
	chineseSong := script == ScriptChinese
	if !(chineseSong && strings.HasPrefix(strings.ToLower(opt.TranslationLang), "zh")) {
	transLoop:
		for _, i := range order {
			if !usable(i) {
				continue
			}
			for _, tr := range cands[i].c.Trans {
				if !langMatches(tr.Lang, opt.TranslationLang, trackSample(tr)) {
					continue
				}
				got := onBase(i, T, al[i], tr)
				if !coverageOK(got, len(out)) || mostlyRestates(norm, out, got) {
					continue
				}
				for j, t := range got {
					out[j].Translation = t.Text
				}
				doc.TranslationLang = normLang(tr.Lang, opt.TranslationLang)
				doc.TranslationSource, doc.TranslationAuto = cands[i].c.Source, tr.Auto
				prov.Features = append(prov.Features, FeatureProv{Name: "translation", Source: cands[i].c.Source, Lang: doc.TranslationLang, Coverage: ratio(len(got), len(out))})
				break transLoop
			}
		}
	}

	// 12. 读音:按优先级取一个来源;逐音节的只在它就是这一行逐字时间的来源时保留逐音节。
romaLoop:
	for _, i := range order {
		if !usable(i) {
			continue
		}
		for _, tr := range cands[i].c.Roma {
			if !romaFits(script, trackSample(tr)) {
				continue
			}
			got := onBase(i, T, al[i], tr)
			if !coverageOK(got, len(out)) {
				continue
			}
			f := toFinal(i)
			for j, t := range got {
				out[j].Translit = t.Text
				if len(t.Syl) > 0 && out[j].SylSource == cands[i].c.Source {
					out[j].TranslitPieces = piecesFromSyllables(t.Syl, f)
				}
			}
			doc.TranslitLang = romaLang(script, tr.Lang)
			doc.TranslitSource, doc.TranslitAuto = cands[i].c.Source, tr.Auto
			prov.Features = append(prov.Features, FeatureProv{Name: "transliteration", Source: cands[i].c.Source, Lang: doc.TranslitLang, Coverage: ratio(len(got), len(out))})
			break romaLoop
		}
	}

	// 13. 歌词作者。
	for _, i := range order {
		if len(cands[i].c.Meta.Songwriters) > 0 {
			doc.Songwriters = cands[i].c.Meta.Songwriters
			break
		}
	}

	// 14. 收尾:key、演唱者声明、语言、出处。
	agents := map[string]bool{}
	for j := range out {
		out[j].Key = "L" + itoa(j+1)
		if out[j].Agent != "" {
			agents[out[j].Agent] = true
		}
	}
	for id := range agents {
		typ := "person"
		if id == "v1000" || len(id) >= 5 {
			typ = "group"
		}
		doc.Agents = append(doc.Agents, Agent{ID: id, Type: typ})
	}
	sort.Slice(doc.Agents, func(a, b int) bool { return agentOrder(doc.Agents[a].ID) < agentOrder(doc.Agents[b].ID) })
	doc.Lines = out
	doc.Lang = docLang(script, base, opt.T2S)

	prov.TextSource = base.Source
	prov.TimeBase = cands[TB].c.Source
	prov.Features = append([]FeatureProv{
		{Name: "text", Source: base.Source},
		{Name: "lineTiming", Source: cands[TB].c.Source},
	}, prov.Features...)
	if f, ok := syllableFeature(out); ok {
		prov.Features = append(prov.Features, f)
	}
	if agentSrc >= 0 {
		prov.Features = append(prov.Features, FeatureProv{Name: "agents", Source: cands[agentSrc].c.Source})
	}
	if bgSrc >= 0 {
		prov.Features = append(prov.Features, FeatureProv{Name: "backgroundVocals", Source: cands[bgSrc].c.Source})
	}
	for i, k := range cands {
		cp := CandidateProv{Source: k.c.Source, Lines: len(k.c.Lines), Syllables: hasSyllables(k.c)}
		switch {
		case !inMain[i]:
			cp.Status, cp.Reason = "rejected", "outlier"
		case i == T:
			cp.Status = "text-base"
		default:
			a := al[i]
			cp.Status = "aligned"
			if a.lineMatch < opt.MinLineMatch {
				cp.Status, cp.Reason = "rejected", "unaligned"
			} else if !a.timing {
				cp.Reason = "timing-unusable"
			}
			cp.OffsetMs, cp.Blocks, cp.LineMatch = medianOffset(a.tm), len(a.tm.Blocks), round2(a.lineMatch)
			cp.Residual, cp.Slope = a.tm.MedianResidual, round4(a.tm.Slope)
		}
		prov.Candidates = append(prov.Candidates, cp)
	}
	doc.Prov = prov
	timings := TextTimings{Chinese: norm.Chinese}
	for j := range out {
		for _, t := range perLine[j] {
			if timings.Lines == nil {
				timings.Lines = map[string][]SourceTiming{}
			}
			timings.Lines[out[j].Key] = append(timings.Lines[out[j].Key], SourceTiming{Source: t.source, Pieces: append([]Piece(nil), t.pieces...)})
		}
	}
	if opt.AudioTiming != nil {
		doc = ApplyAudio(doc, timings, *opt.AudioTiming, opt)
	}
	return doc, timings, nil
}

// finishLineBounds:行界修正(合成第 9 步;并音频之后再走一遍)。有逐字的行,行界包住全部音节;跟下一行的重叠按 AMLL 的
// 规则分级、噪声裁掉;缺的行尾补上。对已经修过的结果再走一遍不变。
func finishLineBounds(out []OutLine, durationMs int) {
	for j := range out {
		l := &out[j]
		if l.Timed() {
			first, last := -1, 0
			for _, p := range l.Pieces {
				if !p.Timed {
					continue
				}
				if first < 0 || p.Start < first {
					first = p.Start
				}
				last = max(last, p.End)
			}
			l.Start = min(l.Start, first)
			l.End = max(l.End, last)
		}
	}
	// 重叠分级(AMLL 的规则):跟下一行重叠 ≥500ms 是有意的;100–500ms 且超过下一行时长 10% 也算有意;
	// 其余是时间戳噪声,把这一行的行尾裁到下一行起点 —— 但这一行还有音节唱到下一行起点 100ms 之后的,是真重叠,不裁。
	for j := 0; j+1 < len(out); j++ {
		l, next := &out[j], out[j+1]
		if l.End <= next.Start || next.Start < l.Start {
			continue
		}
		overlap := l.End - next.Start
		lastSyl := 0
		for _, p := range l.Pieces {
			if p.Timed {
				lastSyl = max(lastSyl, p.End)
			}
		}
		if lastSyl > next.Start+100 || overlap >= 500 || overlap > 100 && overlap*10 > next.End-next.Start {
			continue
		}
		l.End = max(next.Start, lastSyl, l.Start)
	}
	for j := range out {
		l := &out[j]
		if l.End > l.Start {
			continue
		}
		next := -1
		for k := j + 1; k < len(out); k++ {
			if out[k].Start > l.Start {
				next = out[k].Start
				break
			}
		}
		switch {
		case next > 0:
			l.End = next
		case durationMs > l.Start:
			l.End = min(durationMs, l.Start+8000)
		default:
			l.End = l.Start + 5000
		}
	}
}

// onBase 把候选 i 的一条副轨挂到基准行上。
func onBase(i, T int, a *aligned, tr TextTrack) map[int]TimedText {
	own := attachTrack(a.c, tr)
	if i == T {
		return own
	}
	return transferToBase(own, a.pairs)
}

func coverageOK(got map[int]TimedText, n int) bool { return n > 0 && len(got)*2 >= n }

func mostlyRestates(norm Normalizer, out []OutLine, got map[int]TimedText) bool {
	same := 0
	for j, t := range got {
		if restates(norm, out[j].Text(), t.Text) {
			same++
		}
	}
	return len(got) > 0 && same*2 >= len(got)
}

// durationVerdict:"overshoot" = 末句比曲长晚 5 秒以上(剔除);"source-duration" = 来源自报的曲长与本地差
// max(5 秒, 12%) 以上(跟旧管线的 sourceDurationOff 同一口径;时间轴不能用,正文照用);"" = 没问题或没法判断。
// 末句远早于曲长(长尾奏)不算问题。小一些的版本差异交给时间映射(分段偏移、斜率)去判。
func durationVerdict(c Candidate, trackMs int) string {
	if trackMs <= 0 {
		return ""
	}
	last := 0
	for _, l := range c.Lines {
		last = max(last, l.Start)
	}
	if last > trackMs+5000 {
		return "overshoot"
	}
	if d := c.Meta.DurationMs; d > 0 && abs(d-trackMs) > max(5000, trackMs*12/100) {
		return "source-duration"
	}
	return ""
}

func pairTimes(pairs []LinePair, base, cand Candidate) [][2]int {
	out := make([][2]int, 0, len(pairs))
	for _, p := range pairs {
		out = append(out, [2]int{cand.Lines[p.Cand[0]].Start, base.Lines[p.Base[0]].Start})
	}
	sort.SliceStable(out, func(a, b int) bool { return out[a][0] < out[b][0] })
	return out
}

func medianOffset(tm TimeMap) int {
	if len(tm.Blocks) == 0 {
		return 0
	}
	offs := make([]int, len(tm.Blocks))
	for i, b := range tm.Blocks {
		offs[i] = b.Offset
	}
	return medianInts(offs)
}

func hasSyllables(c Candidate) bool {
	for _, l := range c.Lines {
		if len(l.Syl) > 0 {
			return true
		}
	}
	return false
}

func hasAgents(c Candidate) bool {
	seen := map[string]bool{}
	for _, l := range c.Lines {
		if l.Agent != "" {
			seen[l.Agent] = true
		}
	}
	return len(seen) >= 1
}

func hasBG(c Candidate) bool {
	for _, l := range c.Lines {
		if l.BG != nil && strings.TrimSpace(l.BG.Text) != "" {
			return true
		}
	}
	return false
}

func trackSample(tr TextTrack) string {
	var b strings.Builder
	for i, t := range tr.Lines {
		if i > 40 {
			break
		}
		b.WriteString(t.Text)
		b.WriteByte(' ')
	}
	return b.String()
}

// piecesFromSyllables 把一串音节变成输出段:音节文字首尾的空白拆成不计时的文本节点。
func piecesFromSyllables(syl []Syllable, f func(int) int) []Piece {
	var ps []Piece
	for _, s := range syl {
		t := s.Text
		lead := len(t) - len(strings.TrimLeft(t, " "))
		trail := len(t) - len(strings.TrimRight(t, " "))
		core := strings.TrimSpace(t)
		if lead > 0 && len(ps) > 0 && ps[len(ps)-1].Timed {
			ps = append(ps, Piece{Text: " "})
		}
		if core != "" {
			st, en := f(s.Start), f(s.End)
			ps = append(ps, Piece{Text: core, Timed: true, Start: st, End: max(st, en)})
		}
		if trail > 0 {
			ps = append(ps, Piece{Text: " "})
		}
	}
	return trimPieces(ps)
}

func vocalPieces(v Vocal, f func(int) int) *OutVocal {
	var ps []Piece
	if len(v.Syl) > 0 {
		ps = piecesFromSyllables(v.Syl, f)
	}
	st, en := f(v.Start), f(v.End)
	if len(ps) == 0 {
		ps = []Piece{{Text: strings.TrimSpace(v.Text), Timed: true, Start: st, End: max(st, en)}}
	}
	for _, p := range ps {
		if p.Timed {
			st = min(st, p.Start)
			en = max(en, p.End)
		}
	}
	return &OutVocal{Start: st, End: en, Pieces: ps}
}

func agentOrder(id string) int {
	n := 0
	for _, r := range strings.TrimPrefix(id, "v") {
		if r < '0' || r > '9' {
			return 1 << 30
		}
		n = n*10 + int(r-'0')
	}
	return n
}

func normLang(lang, fallback string) string {
	l := strings.TrimSpace(lang)
	switch strings.ToLower(l) {
	case "", "chs", "cn", "zh", "zh-cn", "zh-sg":
		if strings.HasPrefix(strings.ToLower(fallback), "zh") {
			return "zh-Hans"
		}
		if l == "" {
			return fallback
		}
	case "cht", "zh-tw", "zh-hk":
		return "zh-Hant"
	}
	return l
}

func romaLang(s Script, lang string) string {
	if strings.Contains(lang, "-") {
		return lang
	}
	switch s {
	case ScriptJapanese:
		return "ja-Latn"
	case ScriptKorean:
		return "ko-Latn"
	case ScriptChinese:
		return "zh-Latn"
	}
	return "und-Latn"
}

func docLang(s Script, base Candidate, t2s func(string) string) string {
	switch s {
	case ScriptJapanese:
		return "ja"
	case ScriptKorean:
		return "ko"
	case ScriptChinese:
		if t2s != nil {
			changed, han := 0, 0
			for _, l := range base.Lines {
				for _, r := range l.Text {
					if isHan(r) {
						han++
						if t2s(string(r)) != string(r) {
							changed++
						}
					}
				}
			}
			if han > 0 && changed*20 > han {
				return "zh-Hant"
			}
		}
		return "zh-Hans"
	}
	if base.Meta.Language != "" {
		return base.Meta.Language
	}
	return "und"
}

func ratio(a, b int) float64 {
	if b == 0 {
		return 0
	}
	return round2(float64(a) / float64(b))
}

func round2(x float64) float64 { return float64(int(x*100+0.5)) / 100 }
func round4(x float64) float64 { return float64(int(x*10000+0.5)) / 10000 }

// garbled:正文里替换字符(U+FFFD)或典型的错码序列(UTF-8 被当成 cp1252 读的 "Ã" "â€" "Â")
// 每 200 个字超过 1 处,判为还原不了的乱码。引擎在源头已经修过一遍可修的(lyricmojibake.go),这里只拦修不回来的。
func garbled(c Candidate) bool {
	bad, total := 0, 0
	for _, l := range c.Lines {
		total += len([]rune(l.Text))
		bad += strings.Count(l.Text, "\uFFFD") + strings.Count(l.Text, "Ã") + strings.Count(l.Text, "â€") + strings.Count(l.Text, "Â")
	}
	return total > 0 && bad*200 > total
}
