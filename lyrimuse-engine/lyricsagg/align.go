package lyricsagg

import (
	"math"
	"sort"
)

// ---------- 共识聚类 ----------

// Consensus 按全文字符二元组 Dice ≥ threshold 连边、取连通块,返回主簇的下标。主簇的选法:
// 优先级最高的候选所在的簇,只要它有 ≥2 个成员,或者全场没有 ≥2 个成员的簇;否则选最大的簇
// (同样大时比各簇里最高的优先级)。prio 越小越优先。
func Consensus(texts [][]rune, prio []int, threshold float64) (main []int) {
	n := len(texts)
	if n == 0 {
		return nil
	}
	parent := make([]int, n)
	for i := range parent {
		parent[i] = i
	}
	var find func(int) int
	find = func(x int) int {
		for parent[x] != x {
			parent[x] = parent[parent[x]]
			x = parent[x]
		}
		return x
	}
	for i := 0; i < n; i++ {
		for j := i + 1; j < n; j++ {
			if Dice(texts[i], texts[j]) >= threshold {
				parent[find(i)] = find(j)
			}
		}
	}
	groups := map[int][]int{}
	for i := 0; i < n; i++ {
		r := find(i)
		groups[r] = append(groups[r], i)
	}
	best := func(g []int) int {
		b := math.MaxInt
		for _, i := range g {
			b = min(b, prio[i])
		}
		return b
	}
	top := 0
	for i := 1; i < n; i++ {
		if prio[i] < prio[top] {
			top = i
		}
	}
	topGroup := groups[find(top)]
	anyMulti := false
	for _, g := range groups {
		if len(g) >= 2 {
			anyMulti = true
		}
	}
	if len(topGroup) >= 2 || !anyMulti {
		main = topGroup
	} else {
		var chosen []int
		for _, g := range groups {
			if chosen == nil || len(g) > len(chosen) || (len(g) == len(chosen) && best(g) < best(chosen)) {
				chosen = g
			}
		}
		main = chosen
	}
	sort.Ints(main)
	return main
}

// ---------- 行对齐 ----------

// LinePair 是一组对上的行:Base / Cand 各 1 或 2 行(拆并)。
type LinePair struct {
	Base []int
	Cand []int
	Sim  float64
}

// AlignOptions 是行对齐的阈值。
type AlignOptions struct {
	MinSim float64 // 一组行能算对上的最低相似度
	// OffsetHint 非空时,时间差偏离提示值超过 HintTolerance 的配对打折(重复副歌消歧)。
	OffsetHint    *int
	HintTolerance int
}

// AlignLines 在两份行序列上做单调动态规划:1:1、1:2、2:1、跳过。得分 = 相似度之和,跳过不得分。
// baseTimes / candTimes 只在给了 OffsetHint 时用。
func AlignLines(base, cand [][]rune, baseTimes, candTimes []int, opt AlignOptions) []LinePair {
	if opt.MinSim == 0 {
		opt.MinSim = 0.5
	}
	if opt.HintTolerance == 0 {
		opt.HintTolerance = 8000
	}
	n, m := len(base), len(cand)
	const neg = -1e18
	dp := make([][]float64, n+1)
	from := make([][]int8, n+1) // 0 起点 1 跳 base 2 跳 cand 3 1:1 4 1:2 5 2:1
	for i := range dp {
		dp[i] = make([]float64, m+1)
		from[i] = make([]int8, m+1)
		for j := range dp[i] {
			dp[i][j] = neg
		}
	}
	dp[0][0] = 0
	concat := func(a, b []rune) []rune {
		r := make([]rune, 0, len(a)+len(b))
		return append(append(r, a...), b...)
	}
	penal := func(sim float64, bi, cj int) float64 {
		if opt.OffsetHint == nil || bi >= len(baseTimes) || cj >= len(candTimes) {
			return sim
		}
		d := baseTimes[bi] - candTimes[cj] - *opt.OffsetHint
		if d < 0 {
			d = -d
		}
		if d > opt.HintTolerance {
			return sim * 0.3
		}
		return sim
	}
	for i := 0; i <= n; i++ {
		for j := 0; j <= m; j++ {
			cur := dp[i][j]
			if cur == neg {
				continue
			}
			relax := func(ni, nj int, v float64, how int8) {
				if v > dp[ni][nj] {
					dp[ni][nj] = v
					from[ni][nj] = how
				}
			}
			if i < n {
				relax(i+1, j, cur, 1)
			}
			if j < m {
				relax(i, j+1, cur, 2)
			}
			if i < n && j < m {
				if s := penal(LineSim(base[i], cand[j]), i, j); s >= opt.MinSim {
					relax(i+1, j+1, cur+s, 3)
				}
			}
			if i < n && j+1 < m {
				cc := concat(cand[j], cand[j+1])
				if s := penal(LineSim(base[i], cc), i, j); s >= opt.MinSim && mergeAdds(base[i], cand[j], cand[j+1], cc) {
					relax(i+1, j+2, cur+s*1.6, 4)
				}
			}
			if i+1 < n && j < m {
				bb := concat(base[i], base[i+1])
				if s := penal(LineSim(bb, cand[j]), i, j); s >= opt.MinSim && mergeAdds(cand[j], base[i], base[i+1], bb) {
					relax(i+2, j+1, cur+s*1.6, 5)
				}
			}
		}
	}
	var pairs []LinePair
	i, j := n, m
	for i > 0 || j > 0 {
		switch from[i][j] {
		case 1:
			i--
		case 2:
			j--
		case 3:
			pairs = append(pairs, LinePair{Base: []int{i - 1}, Cand: []int{j - 1}, Sim: LineSim(base[i-1], cand[j-1])})
			i, j = i-1, j-1
		case 4:
			pairs = append(pairs, LinePair{Base: []int{i - 1}, Cand: []int{j - 2, j - 1}, Sim: LineSim(base[i-1], concat(cand[j-2], cand[j-1]))})
			i, j = i-1, j-2
		case 5:
			pairs = append(pairs, LinePair{Base: []int{i - 2, i - 1}, Cand: []int{j - 1}, Sim: LineSim(concat(base[i-2], base[i-1]), cand[j-1])})
			i, j = i-2, j-1
		default:
			i, j = 0, 0
		}
	}
	for a, b := 0, len(pairs)-1; a < b; a, b = a+1, b-1 {
		pairs[a], pairs[b] = pairs[b], pairs[a]
	}
	return pairs
}

// mergeAdds:一边两行 x、y 并成 xy 去配另一边的一行 one 时,两行都得真有内容对上:one 跟 xy 的公共部分,比只用 x 多出 y 的
// 4 成以上,也比只用 y 多出 x 的 4 成以上。不然只是把一行不相干的邻行(语气词、回声、别处的半句)捎进了一对本来就对得上的
// 1:1 —— 并行配对按 1.6 倍计分,只要并起来的相似度还过得了门槛,就会吃掉那一对 1:1,后面跟着串行(24-translation-alignment.md
// §2)。4 成而不是一半:两家歌词版本不同时,真该并的那一行也常常只有一半上下对得上。
func mergeAdds(one, x, y, xy []rune) bool {
	whole := LCSLen(one, xy)
	return 5*(whole-LCSLen(one, x)) >= 2*len(y) && 5*(whole-LCSLen(one, y)) >= 2*len(x)
}

// ---------- 时间映射 ----------

// Block 是时间映射里的一段:候选时间 ≥ FromCand(直到下一段)时,基准时间 = 候选时间 + Offset。
type Block struct {
	FromCand int `json:"from_cand"`
	Offset   int `json:"offset"`
}

// TimeMap 把候选时间映射到基准时间:分段常数偏移(处理整体提前 / 滞后、不同前奏长度)。
type TimeMap struct {
	Blocks         []Block
	Slope          float64
	MedianResidual int
	Inliers        int
	Pairs          int
	OK             bool
}

// Identity 是基准自己。
func Identity() TimeMap {
	return TimeMap{Blocks: []Block{{FromCand: math.MinInt32, Offset: 0}}, Slope: 1, OK: true}
}

// Map 候选时间 → 基准时间。
func (t TimeMap) Map(x int) int {
	if len(t.Blocks) == 0 {
		return x
	}
	off := t.Blocks[0].Offset
	for _, b := range t.Blocks {
		if x >= b.FromCand {
			off = b.Offset
		}
	}
	return x + off
}

// Inverse 基准时间 → 候选时间:找基准时间落在哪一段的像里;落在两段之间的空当就用离得近的那段。
func (t TimeMap) Inverse(y int) int {
	if len(t.Blocks) == 0 {
		return y
	}
	bestOff, bestDist := t.Blocks[0].Offset, math.MaxInt
	for k, b := range t.Blocks {
		lo := b.FromCand + b.Offset
		if b.FromCand == math.MinInt32 {
			lo = math.MinInt32
		}
		hi := math.MaxInt32
		if k+1 < len(t.Blocks) {
			hi = t.Blocks[k+1].FromCand + b.Offset
		}
		if y >= lo && y < hi {
			return y - b.Offset
		}
		d := 0
		if y < lo {
			d = lo - y
		} else {
			d = y - hi
		}
		if d < bestDist {
			bestDist, bestOff = d, b.Offset
		}
	}
	return y - bestOff
}

// TimeMapOptions 是时间映射的阈值。
type TimeMapOptions struct {
	BlockSplitMs int     // 相邻配对的偏移跳变超过它、并且后两对也认同新偏移,就切一段
	OutlierMs    int     // 偏离本段中位数超过它的配对不参与估计
	MinBlock     int     // 一段至少几对,不够并进相邻段
	MaxSlopeDev  float64 // |斜率−1| 超过它就判时间轴不可用(变速、别的版本)
}

func (o *TimeMapOptions) defaults() {
	if o.BlockSplitMs == 0 {
		o.BlockSplitMs = 3000
	}
	if o.OutlierMs == 0 {
		o.OutlierMs = 4000
	}
	if o.MinBlock == 0 {
		o.MinBlock = 4
	}
	if o.MaxSlopeDev == 0 {
		o.MaxSlopeDev = 0.01
	}
}

// EstimateTimeMap 从配对的 (候选行首, 基准行首) 估计分段偏移。pairs 按候选时间排好。
func EstimateTimeMap(pairs [][2]int, opt TimeMapOptions) TimeMap {
	opt.defaults()
	tm := TimeMap{Pairs: len(pairs), Slope: 1}
	if len(pairs) == 0 {
		return tm
	}
	diffs := make([]int, len(pairs))
	for i, p := range pairs {
		diffs[i] = p[1] - p[0]
	}
	// 分段:新偏移要被后面两对确认,单个离群点不切段。
	type seg struct{ from, to int } // [from, to)
	var segs []seg
	start := 0
	for i := 1; i < len(diffs); i++ {
		med := medianInts(diffs[start:i])
		if abs(diffs[i]-med) <= opt.BlockSplitMs {
			continue
		}
		confirmed := true
		for k := i + 1; k <= i+2 && k < len(diffs); k++ {
			if abs(diffs[k]-diffs[i]) > 1000 {
				confirmed = false
			}
		}
		if i+2 >= len(diffs) {
			confirmed = false
		}
		if confirmed {
			segs = append(segs, seg{start, i})
			start = i
		}
	}
	segs = append(segs, seg{start, len(diffs)})
	// 太短的段并进相邻段。
	for changed := true; changed && len(segs) > 1; {
		changed = false
		for k, s := range segs {
			if s.to-s.from >= opt.MinBlock {
				continue
			}
			if k == 0 {
				segs[1].from = s.from
			} else {
				segs[k-1].to = s.to
			}
			segs = append(segs[:k], segs[k+1:]...)
			changed = true
			break
		}
	}
	var residuals []int
	biggest := 0
	for k, s := range segs {
		med := medianInts(diffs[s.from:s.to])
		from := pairs[s.from][0]
		if k == 0 {
			from = math.MinInt32
		} else {
			// 段界放在上一段最后一对和这一段第一对的候选时间中点。
			from = (pairs[s.from-1][0] + pairs[s.from][0]) / 2
		}
		tm.Blocks = append(tm.Blocks, Block{FromCand: from, Offset: med})
		for i := s.from; i < s.to; i++ {
			if r := abs(diffs[i] - med); r <= opt.OutlierMs {
				residuals = append(residuals, r)
				tm.Inliers++
			}
		}
		if s.to-s.from > segs[biggest].to-segs[biggest].from {
			biggest = k
		}
	}
	tm.MedianResidual = medianInts(residuals)
	// 斜率:只在最大的一段里估(跨段会被跳变带偏),配对要跨过 20 秒以上才可信。
	s := segs[biggest]
	if s.to-s.from >= 4 && pairs[s.to-1][0]-pairs[s.from][0] >= 20000 {
		tm.Slope = theilSen(pairs[s.from:s.to])
	}
	tm.OK = tm.Inliers >= max(2, (len(pairs)*3+9)/10) && math.Abs(tm.Slope-1) <= opt.MaxSlopeDev
	return tm
}

// theilSen 是配对斜率的中位数(只用横向相隔 5 秒以上的点对)。
func theilSen(p [][2]int) float64 {
	var slopes []float64
	for i := 0; i < len(p); i++ {
		for j := i + 1; j < len(p); j++ {
			dx := p[j][0] - p[i][0]
			if dx < 5000 {
				continue
			}
			slopes = append(slopes, float64(p[j][1]-p[i][1])/float64(dx))
		}
	}
	if len(slopes) == 0 {
		return 1
	}
	sort.Float64s(slopes)
	return slopes[len(slopes)/2]
}

// ---------- 字符对齐 ----------

// AlignChars 在两段归一文字上做 Needleman–Wunsch(相等 +2、不等 −1、空位 −1),
// 返回 cand 每个下标对上的 base 下标,没对上为 −1。只有"相等"的配对算对上。
func AlignChars(base, cand []rune) []int {
	n, m := len(base), len(cand)
	out := make([]int, m)
	for i := range out {
		out[i] = -1
	}
	if n == 0 || m == 0 {
		return out
	}
	score := make([][]int32, n+1)
	for i := range score {
		score[i] = make([]int32, m+1)
		score[i][0] = int32(-i)
	}
	for j := 0; j <= m; j++ {
		score[0][j] = int32(-j)
	}
	for i := 1; i <= n; i++ {
		for j := 1; j <= m; j++ {
			d := score[i-1][j-1] - 1
			if base[i-1] == cand[j-1] {
				d = score[i-1][j-1] + 2
			}
			u := score[i-1][j] - 1
			l := score[i][j-1] - 1
			score[i][j] = max(d, max(u, l))
		}
	}
	i, j := n, m
	for i > 0 && j > 0 {
		match := base[i-1] == cand[j-1]
		d := score[i-1][j-1] - 1
		if match {
			d = score[i-1][j-1] + 2
		}
		switch {
		case score[i][j] == d:
			if match {
				out[j-1] = i - 1
			}
			i, j = i-1, j-1
		case score[i][j] == score[i-1][j]-1:
			i--
		default:
			j--
		}
	}
	return out
}

// ---------- 小工具 ----------

func abs(x int) int {
	if x < 0 {
		return -x
	}
	return x
}

func medianInts(xs []int) int {
	if len(xs) == 0 {
		return 0
	}
	c := append([]int(nil), xs...)
	sort.Ints(c)
	return c[len(c)/2]
}

// FilterRepeatOutliers 去掉"副歌对错了位置"的配对。只看 1:1 的配对,而且这一对的文字在基准或候选里出现不止一次:它的偏移
// 跟前后各 3 对的中位偏移差超过 tolMs,并且换成同一句的另一遍(基准那边的另一遍对这一行候选,或者候选那边的另一遍对这一行
// 基准)偏移能跟前后对得更好(好过 tolMs 以上),就判为对到了另一遍上,丢掉。
//
// 只看偏移不看「换一遍是不是更好」会把对的配对当成对错了遍:候选的行首本来就可能差一两秒(逐字歌词的行首跟逐行歌词不是一份,
// 前后又有 2:1 配对按第一行算偏移),前后几对的中位数被带偏时,对得好好的副歌行也会被丢掉(24-translation-alignment.md §2)。
func FilterRepeatOutliers(pairs []LinePair, base, cand [][]rune, baseStarts, candStarts []int, tolMs int) []LinePair {
	if tolMs == 0 {
		tolMs = 750
	}
	occ := func(lines [][]rune) map[string][]int {
		m := map[string][]int{}
		for i, l := range lines {
			m[string(l)] = append(m[string(l)], i)
		}
		return m
	}
	baseOcc, candOcc := occ(base), occ(cand)
	offs := make([]int, len(pairs))
	for k, p := range pairs {
		offs[k] = baseStarts[p.Base[0]] - candStarts[p.Cand[0]]
	}
	out := pairs[:0:0]
	for k, p := range pairs {
		if len(p.Base) == 1 && len(p.Cand) == 1 {
			b, c := p.Base[0], p.Cand[0]
			bo, co := baseOcc[string(base[b])], candOcc[string(cand[c])]
			if len(bo) > 1 || len(co) > 1 {
				var nb []int
				for d := -3; d <= 3; d++ {
					if d != 0 && k+d >= 0 && k+d < len(pairs) {
						nb = append(nb, offs[k+d])
					}
				}
				if len(nb) >= 2 {
					med := medianInts(nb)
					if dev := abs(offs[k] - med); dev > tolMs {
						better := false
						for _, o := range bo {
							if o != b && abs(baseStarts[o]-candStarts[c]-med)+tolMs < dev {
								better = true
							}
						}
						for _, o := range co {
							if o != c && abs(baseStarts[b]-candStarts[o]-med)+tolMs < dev {
								better = true
							}
						}
						if better {
							continue
						}
					}
				}
			}
		}
		out = append(out, p)
	}
	return out
}
