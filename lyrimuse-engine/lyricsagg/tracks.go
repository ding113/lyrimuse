package lyricsagg

import (
	"sort"
	"strings"
)

// attachTrack 把一条副轨挂到它所在候选自己的行上,返回 行下标 → 副轨那一行。
// 有 itunes:key 的按 key 挂;否则先找时间戳 ±150ms 内最近、还没被占的行,再放宽到 ±700ms。
// 同一行挂到多条时按时间顺序拼起来(来源把一句译文拆成了两行)。
func attachTrack(c Candidate, tr TextTrack) map[int]TimedText {
	out := map[int]TimedText{}
	if len(c.Lines) == 0 {
		return out
	}
	keyIndex := map[string]int{}
	for i, k := range c.Keys {
		if k != "" {
			keyIndex[k] = i
		}
	}
	taken := map[int]bool{}
	put := func(i int, t TimedText) {
		if prev, ok := out[i]; ok {
			prev.Text = strings.TrimSpace(prev.Text + " " + t.Text)
			prev.Syl = append(prev.Syl, t.Syl...)
			out[i] = prev
			return
		}
		out[i] = t
		taken[i] = true
	}
	lines := append([]TimedText(nil), tr.Lines...)
	sort.SliceStable(lines, func(a, b int) bool { return lines[a].Start < lines[b].Start })
	for _, t := range lines {
		if t.Key != "" {
			if i, ok := keyIndex[t.Key]; ok {
				put(i, t)
			}
			continue
		}
		best, bestD := -1, 1<<31
		for _, tol := range []int{150, 700} {
			for i, l := range c.Lines {
				d := abs(l.Start - t.Start)
				if d <= tol && d < bestD && !taken[i] {
					best, bestD = i, d
				}
			}
			if best >= 0 {
				break
			}
		}
		if best < 0 {
			// 被占了也允许挂上去(拼接),只要时间戳几乎相等。
			for i, l := range c.Lines {
				if abs(l.Start-t.Start) <= 30 {
					best = i
					break
				}
			}
		}
		if best >= 0 {
			put(best, t)
		}
	}
	return out
}

// transferToBase 沿着行对齐结果把候选自己行上的副轨搬到基准行上。1:2(候选两行对基准一行)时拼起来;
// 2:1(基准两行对候选一行)时挂到第一行。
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
