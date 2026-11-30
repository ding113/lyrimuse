package lyricsagg

// Dice 是两段归一文字的字符二元组 Dice 系数(多重集),0…1。都短于 2 个字时退成单字比较。
func Dice(a, b []rune) float64 {
	if len(a) == 0 && len(b) == 0 {
		return 1
	}
	if len(a) < 2 || len(b) < 2 {
		if string(a) == string(b) {
			return 1
		}
		return 0
	}
	counts := make(map[[2]rune]int, len(a))
	for i := 0; i+1 < len(a); i++ {
		counts[[2]rune{a[i], a[i+1]}]++
	}
	inter := 0
	for i := 0; i+1 < len(b); i++ {
		k := [2]rune{b[i], b[i+1]}
		if counts[k] > 0 {
			counts[k]--
			inter++
		}
	}
	return 2 * float64(inter) / float64(len(a)-1+len(b)-1)
}

// LCSLen 是最长公共子序列长度,两行滚动数组。
func LCSLen(a, b []rune) int {
	if len(a) == 0 || len(b) == 0 {
		return 0
	}
	prev := make([]int, len(b)+1)
	cur := make([]int, len(b)+1)
	for i := 1; i <= len(a); i++ {
		for j := 1; j <= len(b); j++ {
			if a[i-1] == b[j-1] {
				cur[j] = prev[j-1] + 1
			} else if prev[j] >= cur[j-1] {
				cur[j] = prev[j]
			} else {
				cur[j] = cur[j-1]
			}
		}
		prev, cur = cur, prev
	}
	return prev[len(b)]
}

// LineSim 是两行的相似度:LCS / 较长那行的长度。两行都空算 1,一边空算 0。
func LineSim(a, b []rune) float64 {
	if len(a) == 0 && len(b) == 0 {
		return 1
	}
	if len(a) == 0 || len(b) == 0 {
		return 0
	}
	return float64(LCSLen(a, b)) / float64(max(len(a), len(b)))
}
