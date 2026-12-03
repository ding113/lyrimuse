package lyricsagg

import (
	"sort"
	"strings"
)

// 副轨(译文、读音)挂行。来源的副轨是照它自己某一份行的时间戳写的:多半是逐行歌词(LRC),候选的 Lines 却可能取自逐字歌词
// (YRC),两份的行首常差几百毫秒到两秒(网易云尤其多)。所以先挑时间戳对得上的那一份行(trackSource),在那一份上按时间
// 单调地挂(attachByTime),要落到 Lines 上的再按正文把那一份对到 Lines(gridToLines)。见 24-translation-alignment.md §3。

const (
	// trackStampSlackMs:副轨这一行的时间戳跟某一行的行首差这么多以内,算「同一个时间戳」(挑哪一份行、同一时刻几条拼成一条)。
	trackStampSlackMs = 30
	// trackAttachMaxMs:副轨一行最远挂到离它这么远的行上;再远就不挂。
	trackAttachMaxMs = 3000
	// trackAttachSkipMs:副轨一行挂不上的代价(按毫秒算,跟时间差同一把尺子):差得比它还远的,宁可不挂,除非不挂会挤歪别的行。
	trackAttachSkipMs = 2000
	// trackJitterMaxMs / trackJitterMinLines:挂好之后,各条跟行首的时间差去掉整体偏移(中位数),剩下的出入的中位数超过
	// trackJitterMaxMs 的,这条副轨不是照这一份行写的(另一个版本的时间轴:原版的译文贴在混音版的歌词上),整条不挂 —— 挂上去
	// 多半整段错开一行。不到 trackJitterMinLines 条的不判。语料里照这一份行写的副轨这个数都在 100ms 以内(整体偏几百毫秒的
	// 也是),逐行歌词的副轨硬挂到逐字行上最多 490ms,不是这一份的那条 750ms(24-translation-alignment.md §3.3)。
	trackJitterMaxMs    = 500
	trackJitterMinLines = 8
)

// trackSource:一条副轨照着写的那一份行(下标就是 own 的键)和挂在上面的副轨。
//   - 有 itunes:key 的按 key 挂在 Lines 上;
//   - 候选有 Grid(Lines 取自逐字歌词)时,副轨的时间戳落在哪一份的行首上(±trackStampSlackMs)多就用哪一份,一样多用 Lines;
//   - 按时间单调地挂(attachByTime)。
//
// onGrid 为真时 lines 是 c.Grid。
func trackSource(c Candidate, tr TextTrack) (lines []Line, own map[int]TimedText, onGrid bool) {
	if keyed(tr) && len(c.Keys) > 0 {
		return c.Lines, attachByKey(c, tr), false
	}
	lines = c.Lines
	if len(c.Grid) > 0 && stampHits(c.Grid, tr.Lines) > stampHits(c.Lines, tr.Lines) {
		lines, onGrid = c.Grid, true
	}
	return lines, attachByTime(lines, tr.Lines), onGrid
}

// attachTrack 把一条副轨挂到它所在候选自己的行(c.Lines 的下标)上:挂在 Grid 上的,再按正文对到 Lines(一行 Grid 对两行
// Lines 时挂第一行,两行 Grid 对一行 Lines 时拼起来)。同一行挂到多条时按时间顺序拼起来。
func attachTrack(c Candidate, tr TextTrack) map[int]TimedText {
	lines, own, onGrid := trackSource(c, tr)
	if !onGrid {
		return own
	}
	to := gridToLines(c.Lines, lines)
	keys := make([]int, 0, len(own))
	for g := range own {
		keys = append(keys, g)
	}
	sort.Ints(keys)
	out := map[int]TimedText{}
	for _, g := range keys {
		i, ok := to[g]
		if !ok {
			continue
		}
		t := own[g]
		if prev, ok := out[i]; ok {
			prev.Text = strings.TrimSpace(prev.Text + " " + t.Text)
			prev.Syl = append(prev.Syl, t.Syl...)
			out[i] = prev
			continue
		}
		out[i] = t
	}
	return out
}

func keyed(tr TextTrack) bool {
	for _, t := range tr.Lines {
		if t.Key != "" {
			return true
		}
	}
	return false
}

func attachByKey(c Candidate, tr TextTrack) map[int]TimedText {
	keyIndex := map[string]int{}
	for i, k := range c.Keys {
		if k != "" {
			keyIndex[k] = i
		}
	}
	out := map[int]TimedText{}
	for _, t := range tr.Lines {
		i, ok := keyIndex[t.Key]
		if !ok {
			continue
		}
		if prev, ok := out[i]; ok {
			prev.Text = strings.TrimSpace(prev.Text + " " + t.Text)
			prev.Syl = append(prev.Syl, t.Syl...)
			out[i] = prev
			continue
		}
		out[i] = t
	}
	return out
}

// stampHits:副轨有几行的时间戳正好落在 lines 某一行的行首上(±trackStampSlackMs)。
func stampHits(lines []Line, tr []TimedText) int {
	starts := make([]int, len(lines))
	for i, l := range lines {
		starts[i] = l.Start
	}
	sort.Ints(starts)
	n := 0
	for _, t := range tr {
		k := sort.SearchInts(starts, t.Start-trackStampSlackMs)
		if k < len(starts) && starts[k] <= t.Start+trackStampSlackMs {
			n++
		}
	}
	return n
}

// attachByTime 把副轨各行按时间挂到 lines 上,返回 行下标 → 副轨那一行。挂法是单调的(副轨的先后跟行的先后一致,一行只挂
// 一条),总时间差最小:离得超过 trackAttachMaxMs 的不挂,挂不上的一条按 trackAttachSkipMs 计代价。这样两份时间戳各自有几百
// 毫秒到一两秒的出入也挂得对,不会像「找最近的空行」那样一条挂歪、后面跟着串行。时间戳几乎相同的几条副轨(±trackStampSlackMs,
// 来源把一句拆成了两行),对面同一时刻的行不够分时先拼成一条;够分时(两行正文同一个时间戳)按先后一一配。挂好之后出入太乱的
// (trackJitterMaxMs)整条不挂。
func attachByTime(lines []Line, tr []TimedText) map[int]TimedText {
	out := map[int]TimedText{}
	if len(lines) == 0 {
		return out
	}
	var ts []TimedText
	for _, t := range tr {
		if strings.TrimSpace(t.Text) != "" {
			ts = append(ts, t)
		}
	}
	sort.SliceStable(ts, func(a, b int) bool { return ts[a].Start < ts[b].Start })
	idx := make([]int, len(lines))
	for i := range idx {
		idx[i] = i
	}
	sort.SliceStable(idx, func(a, b int) bool { return lines[idx[a]].Start < lines[idx[b]].Start })
	starts := make([]int, len(idx))
	for k, i := range idx {
		starts[k] = lines[i].Start
	}
	ts = mergeSameStamp(ts, starts)
	n, m := len(ts), len(starts)
	// cost[k][g]:副轨前 k 条、行的前 g 行的最小代价;from 记走法(0 行 g-1 空着,1 副轨 k-1 不挂,2 副轨 k-1 挂到行 g-1)。
	cost := make([][]int, n+1)
	from := make([][]uint8, n+1)
	for k := range cost {
		cost[k] = make([]int, m+1)
		from[k] = make([]uint8, m+1)
	}
	for k := 1; k <= n; k++ {
		cost[k][0] = cost[k-1][0] + trackAttachSkipMs
		from[k][0] = 1
	}
	for k := 1; k <= n; k++ {
		for g := 1; g <= m; g++ {
			best, how := cost[k][g-1], uint8(0)
			if v := cost[k-1][g] + trackAttachSkipMs; v < best {
				best, how = v, 1
			}
			if d := abs(ts[k-1].Start - starts[g-1]); d <= trackAttachMaxMs {
				if v := cost[k-1][g-1] + d; v < best {
					best, how = v, 2
				}
			}
			cost[k][g], from[k][g] = best, how
		}
	}
	var diffs []int
	for k, g := n, m; k > 0; {
		switch from[k][g] {
		case 0:
			g--
		case 1:
			k--
		default:
			out[idx[g-1]] = ts[k-1]
			diffs = append(diffs, ts[k-1].Start-starts[g-1])
			k, g = k-1, g-1
		}
	}
	if len(diffs) >= trackJitterMinLines {
		off := medianInts(diffs)
		for k := range diffs {
			diffs[k] = abs(diffs[k] - off)
		}
		if medianInts(diffs) > trackJitterMaxMs {
			return map[int]TimedText{}
		}
	}
	return out
}

// mergeSameStamp:时间戳几乎相同(±trackStampSlackMs,首尾相接地算)的一串副轨行,对面同一时刻的行(starts 已排好)没那么多时,
// 把多出来的那几条按先后并进这一串里能分到行的最后一条(拼起来)。
func mergeSameStamp(ts []TimedText, starts []int) []TimedText {
	var out []TimedText
	for i := 0; i < len(ts); {
		j := i + 1
		for j < len(ts) && ts[j].Start-ts[j-1].Start <= trackStampSlackMs {
			j++
		}
		lo := sort.SearchInts(starts, ts[i].Start-trackStampSlackMs)
		hi := sort.SearchInts(starts, ts[j-1].Start+trackStampSlackMs+1)
		slots := max(hi-lo, 1)
		group := append([]TimedText(nil), ts[i:j]...)
		for len(group) > slots {
			last := &group[slots-1]
			extra := group[slots]
			last.Text = strings.TrimSpace(last.Text + " " + extra.Text)
			last.Syl = append(last.Syl, extra.Syl...)
			group = append(group[:slots], group[slots+1:]...)
		}
		out = append(out, group...)
		i = j
	}
	return out
}

// gridToLines:Grid 的行对到 Lines 的行(同一个来源的逐行歌词对逐字歌词,正文几乎一样、分行偶尔不同),返回 Grid 下标 → Lines
// 下标。按正文做行对齐(AlignLines,1:1、1:2、2:1),一行 Grid 对两行 Lines 时对第一行。
func gridToLines(lines, grid []Line) map[int]int {
	norm := Normalizer{}
	ln := func(ls []Line) ([][]rune, []int) {
		r := make([][]rune, len(ls))
		s := make([]int, len(ls))
		for i, l := range ls {
			r[i], s[i] = norm.Norm(l.Text).R, l.Start
		}
		return r, s
	}
	a, as := ln(lines)
	b, bs := ln(grid)
	out := map[int]int{}
	for _, p := range AlignLines(a, b, as, bs, AlignOptions{}) {
		for _, g := range p.Cand {
			out[g] = p.Base[0]
		}
	}
	return out
}

// transferToBase 沿着行对齐结果把候选自己行上的副轨搬到基准行上。1:2(候选两行对基准一行)时拼起来;
// 2:1(基准两行对候选一行)时挂到第一行。读音走这条路;译文按词分(transfer.go 的 TransferTranslation)。
func transferToBase(own map[int]TimedText, pairs []LinePair) map[int]TimedText {
	out := map[int]TimedText{}
	for _, p := range pairs {
		var parts []string
		var syl []Syllable
		for _, ci := range p.Cand {
			if t, ok := own[ci]; ok && strings.TrimSpace(t.Text) != "" {
				parts = append(parts, t.Text)
				syl = append(syl, t.Syl...)
			}
		}
		if len(parts) == 0 {
			continue
		}
		out[p.Base[0]] = TimedText{Text: strings.Join(parts, " "), Syl: syl}
	}
	return out
}

// langMatches:副轨的语言是不是目标语言。zh-Hans 目标认 zh / zh-CN / zh-SG / zh-Hans / chs,也认繁体
// (显示时 App 会按设置转);空语言按文字判:汉字为主就算中文。
func langMatches(lang, target string, sample string) bool {
	l := strings.ToLower(strings.TrimSpace(lang))
	t := strings.ToLower(target)
	if l == "" {
		if strings.HasPrefix(t, "zh") {
			return DetectScript(sample) == ScriptChinese
		}
		return false
	}
	if strings.HasPrefix(t, "zh") {
		return strings.HasPrefix(l, "zh") || l == "chs" || l == "cht" || l == "cn"
	}
	return strings.HasPrefix(l, strings.SplitN(t, "-", 2)[0])
}

// romaFits:读音轨的文字该是什么样。日文:罗马字或假名注音;韩文:罗马字;中文:拉丁字母(拼音 / 粤拼)。
// 读音轨里汉字占三成以上的(把译文当成了读音、或者"谐音")不要。
func romaFits(song Script, sample string) bool {
	s := DetectScript(sample)
	switch song {
	case ScriptJapanese:
		return s == ScriptLatin || s == ScriptJapanese && !hasHan(sample)
	case ScriptKorean, ScriptChinese, ScriptOther:
		return s == ScriptLatin
	}
	return false
}

func hasHan(s string) bool {
	for _, r := range s {
		if isHan(r) {
			return true
		}
	}
	return false
}

// restates:译文是不是照抄原文(归一后相同)。
func restates(norm Normalizer, original, tr string) bool {
	a, b := norm.NormString(original), norm.NormString(tr)
	return a != "" && a == b
}
