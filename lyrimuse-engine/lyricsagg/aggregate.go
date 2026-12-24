package lyricsagg

import (
	"errors"
	"sort"
	"strings"
	"time"
)

// DefaultPriority 是固定的来源优先级(全局名次),正文、逐句、逐字、逐音节、读音、演唱者、背景人声都按它;FeaturePriority
// 里有表的部分(现在只有译文)按那张表覆盖。Apple Music 第一,AMLL 社区第二,网易云第三,其后是 QQ、汽水、酷狗、Musixmatch,
// 再往后是补充来源。2026-11-29 定;2026-11-30 用户把 Musixmatch 调到酷狗之后(原来排第二)。名次一改 PrioritySignature
// 就变,已经聚合过的条目在下次播到时按新名次重新合成(引擎 needsLyricsReaggregate),不碰打分版本号。
var DefaultPriority = []string{
	"applemusic", "amll", "netease", "qq", "soda", "kugou", "musixmatch",
	"lrclib", "kuwo", "migu", "lyricfind", "deezer", "vibe", "genie", "petitlyrics", "zing", "megalobiz",
}

// FeaturePriority:按部分覆盖名次。某一部分(特性名同出处里的写法:text、lineTiming、syllableTiming、subwordTiming、
// translation、transliteration、agents、backgroundVocals)在这里有一张表时,这一部分按「表里的来源按表的顺序在前,其余照全局
// 名次」挑来源(Options.rankFor);没有表的部分照全局名次。2026-11-30 用户定译文名次:网易云 › QQ 音乐 › Apple Music ›
// 其余(其余照全局名次,LRCMux 仍在最后)。
var FeaturePriority = map[string][]string{
	"translation": {"netease", "qq", "applemusic"},
}

// PrioritySignature:DefaultPriority 连同 FeaturePriority 的指纹。引擎把它记进条目的 lyrics_aggregation.priority;条目上记的
// 跟它对不上,就是按旧名次合成的。
func PrioritySignature() string { return PrioritySignatureFor(DefaultPriority, FeaturePriority) }

// PrioritySignatureOf:一张全局名次表(没有按部分覆盖)的指纹。
func PrioritySignatureOf(order []string) string { return PrioritySignatureFor(order, nil) }

// PrioritySignatureFor:全局名次 order 加上按部分覆盖的名次 overrides 的指纹:源名按名次用 ">" 连起来,有覆盖的部分按特性名
// 排好、各写成「特性名=表」接在后面(用 ";" 隔开),整串算 FNV-1a 64 位、写成 16 位十六进制。没有覆盖时跟只算全局名次的
// 那个写法一样。
func PrioritySignatureFor(order []string, overrides map[string][]string) string {
	parts := []string{strings.Join(order, ">")}
	features := make([]string, 0, len(overrides))
	for f, list := range overrides {
		if len(list) > 0 {
			features = append(features, f)
		}
	}
	sort.Strings(features)
	for _, f := range features {
		parts = append(parts, f+"="+strings.Join(overrides[f], ">"))
	}
	h := uint64(14695981039346656037)
	for _, c := range []byte(strings.Join(parts, ";")) {
		h ^= uint64(c)
		h *= 1099511628211
	}
	const digits = "0123456789abcdef"
	out := make([]byte, 16)
	for i := len(out) - 1; i >= 0; i-- {
		out[i] = digits[h&0xf]
		h >>= 4
	}
	return string(out)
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
	// Priority 是全局名次;FeaturePriority 是按部分覆盖的名次(nil 时用包里的 FeaturePriority,要不覆盖就传空表)。
	Priority           []string
	FeaturePriority    map[string][]string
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
	if o.FeaturePriority == nil {
		o.FeaturePriority = FeaturePriority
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

// rankFor:某一部分的名次。这一部分在 FeaturePriority 里有表时,表里的来源按表的顺序排在最前,其余按全局名次跟在后面;
// 没有表就是全局名次。
func (o Options) rankFor(feature, src string) int {
	head := o.FeaturePriority[feature]
	for i, s := range head {
		if s == src {
			return i
		}
	}
	return len(head) + o.rank(src)
}

// aligned 是一个候选对基准的对齐结果。
type aligned struct {
	c         Candidate
	idx       int
	pairs     []LinePair
	tm        TimeMap
	lineMatch float64
	timing    bool // 时间类特性能不能用
	subword   bool // 整首判成了逐音节来源(IsSubwordCandidate)
	byBase    map[int]LinePair
	// bgSyl:基准的某一行这一家没写成主唱、写成了背景人声时,那段背景人声的逐字时间(这一家自己的时间轴,claimMainFromBG)。
	bgSyl map[int][]Syllable
}

// looseResidualMs:行首跟有逐字的来源对好偏移之后,还差这么多(中位数)以上,就是忽早忽晚。
const looseResidualMs = 80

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

	// 1. 清洗、时长过滤;括号写的背景人声拆出来挂成背景人声(SplitParenBackground,拆之前先记下有没有结构化的背景人声);
	// 顺带判一次是不是逐音节来源(在候选自己的计时单元上判,21-syllable-layer.md §3)。
	type kept struct {
		c            Candidate
		timing       bool
		subword      bool
		bgStructured bool
	}
	var cands []kept
	cleanOpt := CleanOptions{IsCreditLine: opt.IsCreditLine, Title: track.Title, Artist: track.Artist, Norm: Normalizer{T2S: opt.T2S, Chinese: true}}
	cleanOpt.Artists = creditedNames(track, in, cleanOpt.Norm)
	for _, c := range in {
		c = Clean(c, cleanOpt)
		bgStructured := hasStructuredBG(c)
		c = splitParenWithGrid(c, cleanOpt)
		subword := IsSubwordCandidate(c)
		cp := CandidateProv{Source: c.Source, Lines: len(c.Lines), Syllables: hasSyllables(c), Subword: subword}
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
		cands = append(cands, kept{c, timing, subword, bgStructured})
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
	norm := Normalizer{T2S: opt.T2S, Chinese: compareAsChinese(script, allText)}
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

	// 逐候选对齐:候选 i 对候选 b。
	starts := func(c Candidate) []int {
		s := make([]int, len(c.Lines))
		for i, l := range c.Lines {
			s[i] = l.Start
		}
		return s
	}
	alignedTo := map[[2]int]*aligned{}
	alignTo := func(b, i int) *aligned {
		if a := alignedTo[[2]int{b, i}]; a != nil {
			return a
		}
		base, k := cands[b].c, cands[i]
		a := &aligned{c: k.c, idx: i, timing: k.timing, subword: k.subword, byBase: map[int]LinePair{}}
		if i == b {
			for j := range base.Lines {
				a.pairs = append(a.pairs, LinePair{Base: []int{j}, Cand: []int{j}, Sim: 1})
			}
			a.tm, a.lineMatch = Identity(), 1
		} else {
			baseStarts, cs := starts(base), starts(k.c)
			// 第一遍不看时间,拿各对的偏移中位数当第二遍的提示(重复的副歌按它消歧)。按配对取中位数,不按时间映射的段:
			// 候选少了一遍副歌时,第一遍可能把最后几行对到另一遍上、自成一段,两段取「中位」会取到那一段(24 章 §2)。
			hint := pairsMedianOffset(AlignLines(lineNorm[b], lineNorm[i], baseStarts, cs, AlignOptions{}), baseStarts, cs)
			a.pairs = AlignLines(lineNorm[b], lineNorm[i], baseStarts, cs, AlignOptions{OffsetHint: &hint})
			a.pairs = FilterRepeatOutliers(a.pairs, lineNorm[b], lineNorm[i], baseStarts, cs, 0)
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
			for _, j := range p.Base {
				a.byBase[j] = p
			}
		}
		alignedTo[[2]int{b, i}] = a
		return a
	}

	// 3. 共识聚类,主簇之外的剔除。版本闸有疑问的(Questioned)不参加,聚完再核对:时间轴跟主簇里某一家逐行对得上、自报的曲长也不矛盾,
	// 就是同一份录音,照常用;对不上的剔除。
	var sure, doubted []int
	var sureText [][]rune
	var sureRank []int
	for i, k := range cands {
		if k.c.Questioned != "" {
			doubted = append(doubted, i)
			continue
		}
		sure, sureText, sureRank = append(sure, i), append(sureText, full[i]), append(sureRank, rank[i])
	}
	if len(sure) == 0 {
		return Doc{Prov: prov}, TextTimings{}, ErrNoCandidates
	}
	var main []int
	for _, i := range Consensus(sureText, sureRank, opt.ConsensusThreshold) {
		main = append(main, sure[i])
	}
	trusted := len(main)
	for _, i := range doubted {
		if d := cands[i].c.Meta.DurationMs; d > 0 && track.DurationMs > 0 && abs(d-track.DurationMs) > recordingOtherMs {
			continue
		}
		for _, b := range main[:trusted] {
			if cands[b].timing && cands[i].timing && sameRecordingLines(alignTo(b, i)) {
				main = append(main, i)
				break
			}
		}
	}
	inMain := map[int]bool{}
	for _, i := range main {
		inMain[i] = true
	}
	order := append([]int(nil), main...)
	sort.SliceStable(order, func(a, b int) bool { return rank[order[a]] < rank[order[b]] })
	// orderFor:某一部分挑来源的次序。这一部分在 opt.FeaturePriority 里有表时按 rankFor 把主簇重排一遍(稳定排序),没有表
	// 就是全局名次 order。下面每一部分都经它挑,按部分覆盖名次不用写特例分支。
	orderFor := func(feature string) []int {
		if len(opt.FeaturePriority[feature]) == 0 {
			return order
		}
		o := append([]int(nil), order...)
		sort.SliceStable(o, func(a, b int) bool {
			return opt.rankFor(feature, cands[o[a]].c.Source) < opt.rankFor(feature, cands[o[b]].c.Source)
		})
		return o
	}

	// 4. 文本基准 = 主簇里正文这一部分名次最高的。它自报的曲长(曲长不知道时看专辑)说它不是正在放的这一份录音、别家有对得上而且
	// 彼此一致的,时间轴按那一组(group);正文跟那一组不一样时连正文一起换(recording.go)。
	T := orderFor("text")[0]
	var group map[int]bool
	if lead := recordingLead(T, order, func(i int) Candidate { return cands[i].c }, func(i int) bool { return cands[i].timing },
		track, norm, opt.MinLineMatch, alignTo); lead >= 0 {
		group = map[int]bool{lead: true}
		for _, i := range order {
			if cands[i].timing && sameTimeline(alignTo(lead, i), opt.MinLineMatch) {
				group[i] = true
			}
		}
		delete(group, T)
		if !sameTextAsGroup(T, group, order, len(cands[T].c.Lines), alignTo) {
			for _, i := range orderFor("text") {
				if group[i] {
					T = i
					break
				}
			}
		}
	}
	base := cands[T].c

	// 5. 逐候选对齐到基准。别家写成背景人声、基准写成主唱的,在这里认出来(bgmain.go)。
	al := map[int]*aligned{}
	for _, i := range order {
		al[i] = alignTo(T, i)
		if i != T {
			claimMainFromBG(base, al[i], norm)
		}
	}
	usable := func(i int) bool { return al[i] != nil && al[i].lineMatch >= opt.MinLineMatch }
	// onRecording:时间类的东西能不能取自候选 i。基准拿错了版本时(group 非空)只认对得上的那一组。
	onRecording := func(i int) bool { return group == nil || group[i] }

	// 6. 时间基准。LooseLines 的那一家,跟有逐字的来源差得忽早忽晚时不用:它的行首不是开唱的时刻,别家准的逐字会跟着一起搬歪。
	TB := -1
	lineOrder := orderFor("lineTiming")
	loose := func(i int) bool {
		if !cands[i].c.LooseLines {
			return false
		}
		for _, k := range lineOrder {
			if k != i && usable(k) && al[k].timing && onRecording(k) && hasSyllables(cands[k].c) &&
				max(al[i].tm.MedianResidual, al[k].tm.MedianResidual) > looseResidualMs {
				return true
			}
		}
		return false
	}
	if opt.TimeBase == TimeBasePlayerNative && track.PlayerSource != "" {
		for _, i := range lineOrder {
			if cands[i].c.Source == track.PlayerSource && usable(i) && al[i].timing && onRecording(i) && al[i].lineMatch >= 0.6 && !loose(i) {
				TB = i
				break
			}
		}
	}
	if TB < 0 {
		for _, i := range lineOrder {
			if usable(i) && al[i].timing && onRecording(i) && !loose(i) {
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
				// 时间基准没给行尾(LRC)时留着正文基准自己的。
				if len(p.Base) == 1 && last.End > 0 {
					en = last.End
				}
			}
		}
		out[j] = OutLine{Key: "L" + itoa(j+1), Start: st, End: en, Agent: l.Agent, Pieces: []Piece{{Text: l.Text}}}
	}

	// 校验逐字和补齐尾音用同一个主唱行尾。只认这一份录音的 Apple Music 逐行歌词,不拿行内括号的结束当主唱结束。
	officialEnd := func(j int) int {
		l := base.Lines[j]
		if base.Source != "applemusic" || group != nil || len(l.Syl) != 0 || l.End <= l.Start {
			return 0
		}
		if l.BG != nil && l.BG.Start <= l.Start && l.BG.End >= l.End {
			return 0
		}
		return fromBase(l.End)
	}

	// 8. 逐字时间:每一行取优先级最高、投影成功、跟行首行尾对得上的那个源。基准括号里那一句只有整行的起止、这一家把它写成主唱的,
	// 顺带取它的逐字(sung,parentiming.go);行首按两句里先唱的那句比:括号那一句唱在前面时,主句本来就比行首晚。
	perLine := make([][]textTiming, len(out)) // 每行投影成功的全部文本来源,给音频仲裁用
	sung := make([]parenSung, len(out))
	sylOrder := orderFor("syllableTiming")
	if group != nil {
		// 另一份录音唱的每个字不在同一个时刻:对得上的那一组先来,其余(按时间映射搬过来的)垫底。
		sylOrder = append([]int(nil), sylOrder...)
		sort.SliceStable(sylOrder, func(a, b int) bool { return group[sylOrder[a]] && !group[sylOrder[b]] })
	}
	for j := range out {
		end := officialEnd(j)
		for _, i := range sylOrder {
			a := al[i]
			if !usable(i) || !a.timing && i != T || !hasSyllables(a.c) {
				continue
			}
			// 这一家没把这一行写成主唱、写成了背景人声的,用那段背景人声的逐字(bgSyl)。
			syl := append([]Syllable(nil), a.bgSyl[j]...)
			if len(syl) == 0 {
				p, ok := a.byBase[j]
				if !ok || len(p.Base) != 1 {
					continue
				}
				for _, ci := range p.Cand {
					syl = append(syl, a.c.Lines[ci].Syl...)
				}
			}
			if len(syl) == 0 {
				continue
			}
			pr := ProjectSyllables(base.Lines[j].Text, syl, toFinal(i), norm, ProjectOptions{})
			if !pr.OK {
				continue
			}
			start := pr.Start
			var paren projection
			if bg := base.Lines[j].BG; i != T && bg != nil && len(bg.Syl) == 0 && len(a.bgSyl[j]) == 0 {
				if pp, ok := parenFromMain(a, j, *bg, pr, toFinal(i), norm); ok {
					paren, start = pp, min(start, pp.Start)
				}
			}
			if i != TB && abs(start-out[j].Start) > projectionSlackMs {
				continue // 这一行映射过来跟逐句时间差太多,不可信
			}
			if !parenStructuredBG[a.c.Source] && a.c.Source != "import" && missesLineEnd(pr, end) {
				if i == TB {
					out[j].End = end // 第 7 步也从这一家取了行尾
				}
				continue
			}
			if paren.OK {
				sung[j].add(a.c.Source, paren, pr)
			}
			perLine[j] = append(perLine[j], textTiming{source: a.c.Source, family: sourceFamily(a.c.Source), pieces: pr.Pieces, subword: a.subword})
			if out[j].SylSource == "" {
				out[j].Pieces = pr.Pieces
				out[j].SylSource = a.c.Source
			}
		}
	}

	// 8b. 逐音节(21-syllable-layer.md §4.3),只看有字母文字多字母词的行:逐字层的来源本身是逐音节来源的,这一行的分段已经
	// 带着词内切分,直接记;否则按逐音节这一部分的名次找投影成功的逐音节来源,把它的词内切分并进逐字层(词的起止留逐字层的,
	// mergeSubword),头一家对不上(两家这一行的时间不是同一份)就看下一家。perLine 里各家的分段不动,音频仲裁照旧拿各家自己的。
	for j := range out {
		if out[j].SylSource == "" || len(perLine[j]) == 0 || !hasAlphaWord(out[j].Text()) {
			continue
		}
		if perLine[j][0].subword {
			out[j].SubwordSource = out[j].SylSource
			continue
		}
		rest := append([]textTiming(nil), perLine[j][1:]...)
		sort.SliceStable(rest, func(a, b int) bool {
			return opt.rankFor("subwordTiming", rest[a].source) < opt.rankFor("subwordTiming", rest[b].source)
		})
		for _, t := range rest {
			if !t.subword {
				continue
			}
			if merged, ok := mergeSubword(out[j].Pieces, t.pieces); ok {
				out[j].Pieces = merged
				out[j].SubwordSource = t.source
				break
			}
		}
	}

	doc := Doc{DurationMs: track.DurationMs}

	// 8c. 最后一个字被截短的补到真正唱完的时刻(lineends.go)。
	stretchShortEnds(out, officialEnd, func(j int) map[string]int {
		ends := map[string]int{}
		for _, i := range order {
			if i == T || !usable(i) || !al[i].timing || !onRecording(i) {
				continue
			}
			if e := lineEndOf(al[i], base, j, norm); e > 0 {
				f := sourceFamily(cands[i].c.Source)
				ends[f] = max(ends[f], toFinal(i)(e))
			}
		}
		return ends
	}, func(j int) int {
		if bg := base.Lines[j].BG; bg != nil {
			return fromBase(bg.Start)
		}
		return 0
	})

	// 9. 行界修正:有逐字的行,行界包住全部音节;缺的行尾补上。音频对齐(可选)不在这里并:等整份合成好再按存下来的逐字
	// 时间仲裁(ApplyAudio),跟引擎事后拿 App 交来的对齐结果走同一条路;背景人声、逐音节读音也就跟着整体偏移一起搬。
	finishLineBounds(out, track.DurationMs)

	// 10. 演唱者:按演唱者这一部分的名次,取最靠前、带这一项、对得上的源。
	agentSrc := -1
	for _, i := range orderFor("agents") {
		if usable(i) && hasAgents(cands[i].c) {
			agentSrc = i
			break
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
	// 10b. 背景人声:每一行单独挑,不同的行可以来自不同的来源(结构化的 x-bg 在前,再按背景人声这一部分的名次;括号拆出来的
	// 也算),相邻两行重复的只留一份(bgmerge.go,06 章 §13)。
	var bgSources []bgSource
	for _, i := range orderFor("backgroundVocals") {
		if !usable(i) || !al[i].timing || !hasBG(cands[i].c) {
			continue
		}
		bgSources = append(bgSources, bgSource{src: cands[i].c.Source, structured: cands[i].bgStructured,
			placed: placeBG(out, al[i], toFinal(i), i == T)})
	}
	sortBGSources(bgSources)
	bounds := make([][2]int, len(out)) // 挂背景人声之前各行的起止
	for j := range out {
		bounds[j] = [2]int{out[j].Start, out[j].End}
	}
	bgSyl := pickBackgroundVocals(norm, out, bgSources, sung)

	// 11. 译文:按译文这一部分的名次取一个来源(FeaturePriority 里有一张:网易云 › QQ › Apple Music › 其余照全局名次)。
	// 挂行、补空行、按词分到基准行、逗号规范化见 translation.go(24-translation-alignment.md)。每一家都先分好,按名次取第一家
	// 分到的不比最好的那家少一成以上的:名次靠前的那家歌词不全(只到第二段副歌)时,不该让后半首没有译文。分到多少按字数算、
	// 只有语气词的行不算(translationWeight):有的来源连语气词、一个词的回声也译,有的不译,这几行不该压过名次。
	chineseSong := script == ScriptChinese
	var translation, translit TextTrack // 用上的那一条
	if !(chineseSong && strings.HasPrefix(strings.ToLower(opt.TranslationLang), "zh")) {
		type trChoice struct {
			i   int
			tr  TextTrack
			got map[int]TimedText
			w   int // 分到译文的行的字数(translationWeight)
		}
		var choices []trChoice
		most := 0
		for _, i := range orderFor("translation") {
			if !usable(i) {
				continue
			}
			for _, tr := range cands[i].c.Trans {
				if !langMatches(tr.Lang, opt.TranslationLang, trackSample(tr)) {
					continue
				}
				got := translationOnBase(out, cands[i].c, tr, i == T, norm)
				if !coverageOK(got, len(out)) || mostlyRestates(norm, out, got) {
					continue
				}
				w := 0
				for j := range got {
					w += translationWeight(out[j].Text())
				}
				choices = append(choices, trChoice{i, tr, got, w})
				most = max(most, w)
				break
			}
		}
		total := 0
		for j := range out {
			total += translationWeight(out[j].Text())
		}
		for _, ch := range choices {
			if float64(most-ch.w) > translationCoverageSlack*float64(total) {
				continue
			}
			for j, t := range ch.got {
				out[j].Translation = t.Text
			}
			translation = ch.tr
			doc.TranslationLang = normLang(ch.tr.Lang, opt.TranslationLang)
			doc.TranslationSource, doc.TranslationAuto = cands[ch.i].c.Source, ch.tr.Auto
			prov.Features = append(prov.Features, FeatureProv{Name: "translation", Source: cands[ch.i].c.Source, Lang: doc.TranslationLang, Coverage: ratio(len(ch.got), len(out))})
			break
		}
	}

	// 12. 读音:按读音这一部分的名次取一个来源;逐音节的只在它就是这一行逐字时间的来源时保留逐音节。
romaLoop:
	for _, i := range orderFor("transliteration") {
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
			translit = tr
			doc.TranslitLang = romaLang(script, tr.Lang)
			doc.TranslitSource, doc.TranslitAuto = cands[i].c.Source, tr.Auto
			prov.Features = append(prov.Features, FeatureProv{Name: "transliteration", Source: cands[i].c.Source, Lang: doc.TranslitLang, Coverage: ratio(len(got), len(out))})
			break romaLoop
		}
	}

	// 12b. 没有一家标演唱者:括号里写的要是另一位歌手(不是和声),拆成单独的行、跟主句分两边(duet.go)。署名有两位以上歌手的看括号里
	// 的句子;只署了一位的,要有一问一答的证据(别家写成主唱、唱在自己的时段里,28 章)。
	secondVoice := ""
	if agentSrc < 0 {
		ev := bracketEvidence{credited: track.Duet, sung: sung, bgSyl: bgSyl, base: base.Source}
		out, perLine, secondVoice = splitSecondVoice(norm, out, bounds, bgSources, perLine, ev, func(text string) (string, string) {
			find := func(tr TextTrack) string {
				for k, v := range tr.Paren {
					if norm.NormString(k) == norm.NormString(text) {
						return strings.TrimSpace(stripParenRunes(v))
					}
				}
				return ""
			}
			return NormalizeTranslationCommas(find(translation)), find(translit)
		})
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
	if f, ok := subwordFeature(out); ok {
		prov.Features = append(prov.Features, f)
	}
	if agentSrc >= 0 {
		prov.Features = append(prov.Features, FeatureProv{Name: "agents", Source: cands[agentSrc].c.Source})
	} else if secondVoice != "" {
		prov.Features = append(prov.Features, FeatureProv{Name: "agents", Source: secondVoice, Note: "brackets"})
	}
	if f, ok := bgFeature(out); ok {
		prov.Features = append(prov.Features, f)
	}
	for i, k := range cands {
		cp := CandidateProv{Source: k.c.Source, Lines: len(k.c.Lines), Syllables: hasSyllables(k.c), Subword: k.subword}
		switch {
		case !inMain[i]:
			cp.Status, cp.Reason = "rejected", "outlier"
			if k.c.Questioned != "" {
				cp.Reason = k.c.Questioned
			}
		case i == T:
			cp.Status = "text-base"
		default:
			a := al[i]
			cp.Status = "aligned"
			if a.lineMatch < opt.MinLineMatch {
				cp.Status, cp.Reason = "rejected", "unaligned"
			} else if group != nil && !group[i] && recordingFitOf(k.c, track, norm) == fitOther {
				cp.Reason = "other-recording"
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

// splitParenWithGrid:括号写的背景人声拆出来(SplitParenBackground)。候选有 Grid(副轨照着写时间戳的逐行歌词)时,Grid 跟
// Lines 走同一套清洗、拆括号,正文才对得上 Lines 和基准;SplitParenBackground 按时间戳认出副轨里跟着拆的那几行,所以每条副轨
// 按它照着写时间戳的那一份(trackSource 的挑法)去拆。
func splitParenWithGrid(c Candidate, opt CleanOptions) Candidate {
	if len(c.Grid) == 0 {
		c, _ = SplitParenBackground(c)
		return c
	}
	g := Clean(Candidate{Source: c.Source, Lines: c.Grid}, opt)
	onGrid := func(tr TextTrack) bool {
		return !(keyed(tr) && len(c.Keys) > 0) && stampHits(g.Lines, tr.Lines) > stampHits(c.Lines, tr.Lines)
	}
	trOn := make([]bool, len(c.Trans))
	for i, tr := range c.Trans {
		trOn[i] = onGrid(tr)
	}
	romaOn := make([]bool, len(c.Roma))
	for i, tr := range c.Roma {
		romaOn[i] = onGrid(tr)
	}
	g.Trans, g.Roma = c.Trans, c.Roma
	gs, _ := SplitParenBackground(g)
	out, _ := SplitParenBackground(c)
	// 没拆到括号时 SplitParenBackground 原样交回,副轨的切片跟调用方共用:先复制一份再换。
	out.Trans = append([]TextTrack(nil), out.Trans...)
	out.Roma = append([]TextTrack(nil), out.Roma...)
	for i := range out.Trans {
		if trOn[i] {
			out.Trans[i] = gs.Trans[i]
		}
	}
	for i := range out.Roma {
		if romaOn[i] {
			out.Roma[i] = gs.Roma[i]
		}
	}
	out.Grid = gs.Lines
	return out
}

// onBase 把候选 i 的一条副轨挂到基准行上(读音走这条;译文见 translationOnBase)。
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

// pairsMedianOffset:各对(按各自第一行)基准行首减候选行首的中位数;没有配对是 0。
func pairsMedianOffset(pairs []LinePair, baseStarts, candStarts []int) int {
	offs := make([]int, 0, len(pairs))
	for _, p := range pairs {
		offs = append(offs, baseStarts[p.Base[0]]-candStarts[p.Cand[0]])
	}
	return medianInts(offs)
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
