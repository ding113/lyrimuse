package lyricsagg

import (
	"regexp"
	"strings"
)

// 正文基准是不是正在放的这一份录音(25-recording-and-roles.md §2)。
//
// 名次只说明哪家的歌词好,不说明它这一次拿对了版本:同名的重录版、单曲版、另一场演出,歌名、歌手都对得上,时间轴是另一份录音的。
// 排第一的那家拿错版本时,整首都按错的时间轴显示,其余各家对的时间轴反而被判成「对不上」。
//
// 不按多数:排第一的那家拿对了、别家收的都是另一版,是常事(只有它有不插电版)。看证据:
//
//   - 播放器自己认定的那一条(track.PlayerSource)、或者自报曲长跟正在放的差不到 recordingSameMs 的,就是这一份;
//   - 自报曲长差出 recordingOtherMs 的不是这一份。曲长不知道时(电台开播那一拍)退而看专辑是不是同一张。
//
// 只有正文基准自己对不上时才往下看:对得上的那几家里,彼此时间轴一致的最多的一组(按上游家族数),比支持正文基准的多,并且不止
// 一家(播放器认定的、或者正文基准差得很远时一家就够),就按那一组的时间轴。基准的正文跟这一组几乎一样就还用它的正文,只换时间
// 轴;不一样(另一版的词多几句、少几句)连正文一起换。

const (
	// recordingSameMs / recordingOtherMs:自报曲长跟正在放的差多少以内算同一份录音、差多少以上算另一份。中间那一段不下结论:
	// 各家曲长有的取整到秒,母版前后的静音也差零点几秒到一两秒。
	recordingSameMs  = 2000
	recordingOtherMs = 2500
	// recordingFarMs:差出这么多肯定是另一份录音,对得上的只有一家也换。
	recordingFarMs = 5000
	// recordingAgreeMs:两家的时间轴整首只差一个不超过它的固定偏移,算同一条时间轴。
	recordingAgreeMs = 500
	// recordingTextMatch:两边至少这么多的行互相对得上,正文才算一样。
	recordingTextMatch = 0.9
	// recordingLineMs:对好偏移以后,各行的误差(中位数)在这么多以内,才算逐行对得上。
	recordingLineMs = 150
)

type recordingFit int

const (
	fitOther   recordingFit = -1 // 自报的曲长(曲长不知道时是专辑)说它是另一份录音
	fitUnknown recordingFit = 0
	fitSame    recordingFit = 1
	fitPlayer  recordingFit = 2 // 播放器自己认定的那一条
)

func recordingFitOf(c Candidate, track Track, norm Normalizer) recordingFit {
	if track.PlayerSource != "" && c.Source == track.PlayerSource {
		return fitPlayer
	}
	if track.DurationMs > 0 {
		if c.Meta.DurationMs <= 0 {
			return fitUnknown
		}
		switch d := abs(c.Meta.DurationMs - track.DurationMs); {
		case d <= recordingSameMs:
			return fitSame
		case d > recordingOtherMs:
			return fitOther
		}
		return fitUnknown
	}
	a, b := norm.NormString(albumCore(c.Meta.Album)), norm.NormString(albumCore(track.Album))
	switch {
	case a == "" || b == "":
		return fitUnknown
	case a == b:
		return fitSame
	}
	return fitOther
}

// albumCore:专辑名去掉发行形式和不影响录音的说明(「Bad Ideas (Explicit)」「X - Single」「X (Deluxe Edition)」)。别的括号留着:
// 「X (sunset sessions)」「X (Live)」是另一批录音。
var albumTailRe = regexp.MustCompile(`(?i)\s*(?:[(（\[【](?:explicit|clean|deluxe|expanded|bonus|special|豪华|豪華|\d+(?:st|nd|rd|th)\s+edition)[^)）\]】]*[)）\]】]|-\s*(?:single|ep))\s*$`)

func albumCore(s string) string {
	for {
		t := strings.TrimSpace(albumTailRe.ReplaceAllString(s, ""))
		if t == s || t == "" {
			return s
		}
		s = t
	}
}

// sameTimeline:候选跟基准整首只差一个很小的固定偏移。
func sameTimeline(a *aligned, minMatch float64) bool {
	if a == nil || !a.tm.OK || a.lineMatch < minMatch {
		return false
	}
	for _, b := range a.tm.Blocks {
		if abs(b.Offset) > recordingAgreeMs {
			return false
		}
	}
	return true
}

// sameRecordingLines:候选跟基准唱的是同一份录音:几乎每一行都对得上,整首只差一个很小的固定偏移,各行的误差也小。另一场演出、录音室版
// 和现场版做不到逐行对上(26-second-voice.md §6)。
func sameRecordingLines(a *aligned) bool {
	return sameTimeline(a, recordingTextMatch) && len(a.tm.Blocks) == 1 && a.tm.MedianResidual <= recordingLineMs
}

// sameText:两边的行几乎都互相对得上,时间也只差固定偏移、不是另一种速度。
func sameText(a *aligned, baseLines int) bool {
	if a == nil || !a.tm.OK || len(a.tm.Blocks) != 1 || a.lineMatch < recordingTextMatch || baseLines == 0 || len(a.c.Lines) == 0 {
		return false
	}
	cand := 0
	for _, p := range a.pairs {
		cand += len(p.Cand)
	}
	return float64(cand) >= recordingTextMatch*float64(len(a.c.Lines))
}

// sameTextAsGroup:正文基准 T 的正文跟对得上的那一组里某一家几乎一样(各家断行不同,跟一家对得上就算)。
func sameTextAsGroup(T int, group map[int]bool, order []int, baseLines int, alignTo func(b, i int) *aligned) bool {
	for _, i := range order {
		if group[i] && sameText(alignTo(T, i), baseLines) {
			return true
		}
	}
	return false
}

// recordingLead:正文基准 T 不是正在放的这一份录音、别家有对得上的时,返回该按谁的时间轴(对得上、彼此一致的那一组里名次最高的);
// 不用换返回 -1。alignTo(b, i) 给出候选 i 对 b 的对齐。
func recordingLead(T int, order []int, cand func(int) Candidate, timing func(int) bool, track Track, norm Normalizer, minMatch float64,
	alignTo func(b, i int) *aligned) int {
	if recordingFitOf(cand(T), track, norm) != fitOther {
		return -1
	}
	var fits []int
	for _, i := range order {
		if i != T && timing(i) && recordingFitOf(cand(i), track, norm) >= fitSame {
			fits = append(fits, i)
		}
	}
	// support:对得上的那几家里,时间轴跟 b 一致的有几个上游家族(b 自己对得上时算一个)。
	support := func(b int) int {
		fam := map[string]bool{}
		for _, i := range fits {
			if i == b || sameTimeline(alignTo(b, i), minMatch) {
				fam[sourceFamily(cand(i).Source)] = true
			}
		}
		return len(fam)
	}
	lead, best := -1, 0
	tried := map[string]bool{}
	for _, u := range fits {
		f := sourceFamily(cand(u).Source)
		if tried[f] {
			continue // 同一个上游的几家多半是同一份歌词,不重复试
		}
		tried[f] = true
		if n := support(u); n > best {
			lead, best = u, n
		}
	}
	if lead < 0 || best <= support(T) {
		return -1
	}
	far := track.DurationMs > 0 && abs(cand(T).Meta.DurationMs-track.DurationMs) > recordingFarMs
	if best < 2 && !far && recordingFitOf(cand(lead), track, norm) != fitPlayer {
		return -1
	}
	return lead
}
