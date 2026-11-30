package lyricsagg

import (
	"sort"
	"strings"
)

// AudioSyllable 是音频对齐模型给出的一个单元的时间(终态时间轴,毫秒)。Text 是基准正文里的那几个字。
type AudioSyllable struct {
	Start int     `json:"start"`
	End   int     `json:"end"`
	Text  string  `json:"text"`
	Conf  float64 `json:"conf,omitempty"`
}

// AudioLine 是一行的音频对齐结果。模型是对着合成好的正文做强制对齐的,所以按 Key 对行,不需要再做文字投影。
// Conf 是这一行的对齐置信度(0…1);Voiced 是这一行时间窗里检出人声的占比(0…1)。
type AudioLine struct {
	Key    string          `json:"key"`
	Start  int             `json:"start"`
	End    int             `json:"end"`
	Syl    []AudioSyllable `json:"syl"`
	Conf   float64         `json:"conf"`
	Voiced float64         `json:"voiced"`
}

// AudioAlignment 是一首歌录下的音频跑出来的对齐结果。Passes 是这份结果拼了几次播放(App 一首歌可以分几次采齐,
// 可选,缺省按 1 算),只记着,不参与仲裁。
type AudioAlignment struct {
	Model      string      `json:"model"`
	CapturedAt string      `json:"captured_at,omitempty"`
	Passes     int         `json:"passes,omitempty"`
	Lines      []AudioLine `json:"lines"`
}

// AudioOptions 是音频与文本仲裁的阈值(02-implementation-plan.md §0「音频与文本偏差的仲裁规则」)。
type AudioOptions struct {
	SmallMedianMs   int     // 音节开始时间差的中位数不超过它、且行首差不超过 SmallLineMs:用模型
	SmallLineMs     int     //
	LargeMedianMs   int     // 中位数超过它、或行首差超过 LargeLineMs:判"偏差大",进仲裁
	LargeLineMs     int     //
	AgreeMs         int     // 两份时间"吻合"的门槛(中位数)
	HighConf        float64 // 只有一个文本来源时,模型置信度到这个值、且人声覆盖到 MinVoiced 才信模型
	MinVoiced       float64 //
	MiddleConf      float64 // 介于大小之间时,置信度到这个值就用模型
	MaxWrongRatio   float64 // 判"模型错"的行超过这个比例,整首不用模型
	MinCoveredRatio float64 // 模型对上的行少于这个比例,整首不用模型
}

func (o *AudioOptions) defaults() {
	if o.SmallMedianMs == 0 {
		o.SmallMedianMs = 250
	}
	if o.SmallLineMs == 0 {
		o.SmallLineMs = 400
	}
	if o.LargeMedianMs == 0 {
		o.LargeMedianMs = 600
	}
	if o.LargeLineMs == 0 {
		o.LargeLineMs = 1000
	}
	if o.AgreeMs == 0 {
		o.AgreeMs = 250
	}
	if o.HighConf == 0 {
		o.HighConf = 0.8
	}
	if o.MinVoiced == 0 {
		o.MinVoiced = 0.6
	}
	if o.MiddleConf == 0 {
		o.MiddleConf = 0.7
	}
	if o.MaxWrongRatio == 0 {
		o.MaxWrongRatio = 0.3
	}
	if o.MinCoveredRatio == 0 {
		o.MinCoveredRatio = 0.5
	}
}

// AudioVerdict 是一行的仲裁结论。
type AudioVerdict struct {
	Key      string `json:"key"`
	Decision string `json:"decision"` // audio / text / audio-only / text-only / no-audio
	Reason   string `json:"reason,omitempty"`
	MedianMs int    `json:"median_ms"`
	LineMs   int    `json:"line_ms"`
}

// AudioReport 是整首的仲裁摘要。
type AudioReport struct {
	Model    string         `json:"model"`
	Applied  bool           `json:"applied"`
	Reason   string         `json:"reason,omitempty"`
	OffsetMs int            `json:"offset_ms,omitempty"` // 文本整体搬到音频时间轴上的偏移(中位数)
	Blocks   int            `json:"blocks,omitempty"`
	Verdicts []AudioVerdict `json:"verdicts"`
}

// textTiming 是某个文本来源在这一行上的逐字时间(投影后、终态时间轴)。
type textTiming struct {
	source string
	family string
	pieces []Piece
	// subword:这个来源整首判成了逐音节来源(IsSubwordCandidate)。只在合成第 8b 步用,存下来的 TextTimings 里没有。
	subword bool
}

// charStarts 把一行的计时段摊成"每个归一字的开始时间"(一段覆盖几个字时,在段内按字数线性插值),
// 只留段的第一个字(onset 才是可比的量)。返回 归一下标 → 开始时间。
func charStarts(pieces []Piece, norm Normalizer) map[int]int {
	out := map[int]int{}
	pos := 0
	for _, p := range pieces {
		n := len(norm.Norm(p.Text).R)
		if p.Timed && n > 0 {
			out[pos] = p.Start
		}
		pos += n
	}
	return out
}

// onsetDeviation 是两份逐字时间在共同 onset 上的开始时间差中位数,以及行首差。没有共同 onset 返回 ok=false。
func onsetDeviation(a, b []Piece, norm Normalizer) (median, line int, ok bool) {
	sa, sb := charStarts(a, norm), charStarts(b, norm)
	var diffs []int
	for k, va := range sa {
		if vb, ok := sb[k]; ok {
			diffs = append(diffs, abs(va-vb))
		}
	}
	if len(diffs) == 0 {
		return 0, 0, false
	}
	firstA, firstB := firstTimed(a), firstTimed(b)
	return medianInts(diffs), abs(firstA - firstB), true
}

func firstTimed(ps []Piece) int {
	for _, p := range ps {
		if p.Timed {
			return p.Start
		}
	}
	return 0
}

// sourceFamily:同一上游的几个来源只算一票(QQ、酷狗、酷我三家的逐字常常同出一源)。
func sourceFamily(src string) string {
	switch src {
	case "qq", "kugou", "kuwo":
		return "tme"
	}
	return src
}

// arbitrateLine 对一行做音频与文本的仲裁。texts 是这一行上投影成功的各文本来源(按优先级),可以为空。
func arbitrateLine(key string, audio AudioLine, texts []textTiming, norm Normalizer, opt AudioOptions) (AudioVerdict, []Piece) {
	ap := audioPieces(audio)
	if len(texts) == 0 {
		return AudioVerdict{Key: key, Decision: "audio-only"}, ap
	}
	def := texts[0]
	med, line, ok := onsetDeviation(ap, def.pieces, norm)
	v := AudioVerdict{Key: key, MedianMs: med, LineMs: line}
	if !ok {
		v.Decision, v.Reason = "text", "no-common-onsets"
		return v, def.pieces
	}
	if med <= opt.SmallMedianMs && line <= opt.SmallLineMs {
		v.Decision = "audio"
		return v, ap
	}
	if med > opt.LargeMedianMs || line > opt.LargeLineMs {
		// 偏差大:看文本来源之间是否互相印证(不同上游家族)。
		agreeing := map[string]bool{def.family: true}
		for _, t := range texts[1:] {
			if m, _, ok := onsetDeviation(t.pieces, def.pieces, norm); ok && m <= opt.AgreeMs {
				agreeing[t.family] = true
			}
		}
		if len(agreeing) >= 2 {
			v.Decision, v.Reason = "text", "sources-agree"
			return v, def.pieces
		}
		for _, t := range texts[1:] {
			if m, _, ok := onsetDeviation(ap, t.pieces, norm); ok && m <= opt.AgreeMs {
				v.Decision, v.Reason = "audio", "audio-matches-"+t.source
				return v, ap
			}
		}
		if len(texts) == 1 && audio.Conf >= opt.HighConf && audio.Voiced >= opt.MinVoiced {
			v.Decision, v.Reason = "audio", "single-source-high-conf"
			return v, ap
		}
		v.Decision, v.Reason = "text", "audio-deviates"
		return v, def.pieces
	}
	// 中间地带:按模型置信度二选一(第一版不做加权混合)。
	if audio.Conf >= opt.MiddleConf {
		v.Decision, v.Reason = "audio", "middle-high-conf"
		return v, ap
	}
	v.Decision, v.Reason = "text", "middle-low-conf"
	return v, def.pieces
}

func audioPieces(a AudioLine) []Piece {
	var ps []Piece
	for _, s := range a.Syl {
		t := s.Text
		lead := len(t) - len(strings.TrimLeft(t, " "))
		trail := len(t) - len(strings.TrimRight(t, " "))
		if lead > 0 && len(ps) > 0 && ps[len(ps)-1].Timed {
			ps = append(ps, Piece{Text: " "})
		}
		if core := strings.TrimSpace(t); core != "" {
			ps = append(ps, Piece{Text: core, Timed: true, Start: s.Start, End: max(s.Start, s.End)})
		}
		if trail > 0 {
			ps = append(ps, Piece{Text: " "})
		}
	}
	return trimPieces(ps)
}

// applyAudio 把音频对齐结果并进合成结果。perLine[j] 是第 j 行上投影成功的文本来源(优先级顺序)。
// 整首判"模型错"的行超过 MaxWrongRatio,或者模型对上的行太少,整首不采用模型。
func applyAudio(out []OutLine, aa *AudioAlignment, perLine [][]textTiming, norm Normalizer, opt AudioOptions) AudioReport {
	opt.defaults()
	rep := AudioReport{Model: aa.Model}
	byKey := map[string]AudioLine{}
	for _, l := range aa.Lines {
		byKey[l.Key] = l
	}
	// 先估音频与文本的整体(分段)偏移:音频是播放器母版的真实时间,整体偏移以音频为准,
	// 把文本时间整体搬到音频的时间轴上;之后逐行只比剩下的局部偏差。
	var pairs [][2]int
	for j := range out {
		al, ok := byKey[out[j].Key]
		if !ok || len(al.Syl) == 0 || !out[j].Timed() {
			continue
		}
		pairs = append(pairs, [2]int{firstTimed(out[j].Pieces), al.Syl[0].Start})
	}
	sort.SliceStable(pairs, func(a, b int) bool { return pairs[a][0] < pairs[b][0] })
	if tm := EstimateTimeMap(pairs, TimeMapOptions{}); tm.OK && len(pairs) >= 3 {
		rep.OffsetMs = medianOffset(tm)
		rep.Blocks = len(tm.Blocks)
		if rep.OffsetMs != 0 || len(tm.Blocks) > 1 {
			shiftLines(out, tm.Map)
			for j := range perLine {
				for k := range perLine[j] {
					perLine[j][k].pieces = shiftPieces(perLine[j][k].pieces, tm.Map)
				}
			}
		}
	}
	type pending struct {
		j      int
		pieces []Piece
		dec    string
	}
	var plan []pending
	wrong, covered := 0, 0
	for j := range out {
		al, ok := byKey[out[j].Key]
		if !ok || len(al.Syl) == 0 {
			rep.Verdicts = append(rep.Verdicts, AudioVerdict{Key: out[j].Key, Decision: "no-audio"})
			continue
		}
		var at strings.Builder
		for _, s := range al.Syl {
			at.WriteString(s.Text)
		}
		if norm.NormString(at.String()) != norm.NormString(out[j].Text()) {
			// 模型是对着上一版正文对齐的,正文变了这一行就不认。
			rep.Verdicts = append(rep.Verdicts, AudioVerdict{Key: out[j].Key, Decision: "no-audio", Reason: "text-changed"})
			continue
		}
		covered++
		v, ps := arbitrateLine(out[j].Key, al, perLine[j], norm, opt)
		if v.Decision == "text" && (v.Reason == "sources-agree" || v.Reason == "audio-deviates") {
			wrong++
		}
		rep.Verdicts = append(rep.Verdicts, v)
		plan = append(plan, pending{j, ps, v.Decision})
	}
	switch {
	case len(out) == 0 || float64(covered) < opt.MinCoveredRatio*float64(len(out)):
		rep.Reason = "too-few-lines"
		return rep
	case float64(wrong) > opt.MaxWrongRatio*float64(covered):
		rep.Reason = "too-many-deviations"
		return rep
	}
	rep.Applied = true
	for _, p := range plan {
		if p.dec == "audio" || p.dec == "audio-only" {
			out[p.j].Pieces = p.pieces
			out[p.j].SylSource = "audio"
			first, last := -1, 0
			for _, pc := range p.pieces {
				if pc.Timed {
					if first < 0 {
						first = pc.Start
					}
					last = max(last, pc.End)
				}
			}
			if first >= 0 {
				out[p.j].Start = first
				out[p.j].End = max(out[p.j].End, last)
			}
		}
	}
	sort.SliceStable(rep.Verdicts, func(a, b int) bool {
		return agentOrder(strings.TrimPrefix(rep.Verdicts[a].Key, "L")) < agentOrder(strings.TrimPrefix(rep.Verdicts[b].Key, "L"))
	})
	return rep
}

func shiftPieces(ps []Piece, f func(int) int) []Piece {
	out := make([]Piece, len(ps))
	for i, p := range ps {
		if p.Timed {
			p.Start, p.End = f(p.Start), f(p.End)
		}
		out[i] = p
	}
	return out
}

// shiftLines 把整份结果的时间(行界、音节、背景人声)按 f 搬一遍。
func shiftLines(out []OutLine, f func(int) int) {
	for j := range out {
		l := &out[j]
		l.Start, l.End = f(l.Start), f(l.End)
		l.Pieces = shiftPieces(l.Pieces, f)
		if l.BG != nil {
			l.BG.Start, l.BG.End = f(l.BG.Start), f(l.BG.End)
			l.BG.Pieces = shiftPieces(l.BG.Pieces, f)
		}
		l.TranslitPieces = shiftPieces(l.TranslitPieces, f)
	}
}
