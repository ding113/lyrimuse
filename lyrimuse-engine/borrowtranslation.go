package main

import (
	"sort"
	"strings"

	"github.com/Yudaotor/lyrimuse/lyrimuse-engine/lyricsagg"
)

// 候选自己没有可用译文时借别的候选的译文(scoredLyricCandidateResult.LyricsTrFrom)。见 10 章决策 42。
//
// 译文是各源照自己正文的时间戳写的。借的时候先在供体那边按时间戳把译文配到正文行上,供体的译文行数比它的正文少时(译文把
// 几句写成了一行)在供体自己的行上补空行(lyricsagg.FillOwnTranslationGaps);再按词把供体各行的译文分到这一份的正文行上
// (lyricsagg.TransferTranslation:两份正文整首按词对齐,一句拆成几行时按逗号、中日文之间的空格拆,没有切口每行都挂整句;
// 两句并成一行时接起来),挂到这一份那一行的原样时间戳下,App 按时间戳和原文把它贴回这一行;最后把逗号规范成空格
// (lyricsagg.NormalizeTranslationCommas)。跟聚合的译文同一套(06 章 §12,24-translation-alignment.md)。
// 两份正文整首的字符二元组 Dice 不到 borrowTranslationMinDice(不是同一首词)不借;分到译文的行不到这一份正文行数的
// borrowTranslationMinShare 或不到 borrowTranslationMinLines 行,这个供体不用。供体按名次挑第一个够数的,自己就是借来的不当供体。
//   - 放在打分和排序之后:借来的译文不加 translation 那 +50,名次不变。
//   - 自己的译文对当前目标语言可用的不借;借来的整份还要过 usableValueAdd。
const (
	borrowTranslationMinShare     = 0.6
	borrowTranslationMinLines     = 4
	borrowTranslationStampSlackMs = 20
	// borrowTranslationMinDice:两份正文整首(归一后)的字符二元组 Dice 至少这么多才算同一首词,跟聚合的共识门槛一样。
	borrowTranslationMinDice = 0.5
)

// lyricsTrSourceBorrowedPrefix + 供体源名 是借来的译文写进 enrichEntry.LyricsTrSource 的取值。
const lyricsTrSourceBorrowedPrefix = "borrowed:"

// lyricsTrSourceFor:把候选写进条目时 LyricsTrSource 填什么。自带的社区译文是空串。
func lyricsTrSourceFor(c *scoredLyricCandidateResult) string {
	if c.LyricsTrFrom == "" {
		return ""
	}
	return lyricsTrSourceBorrowedPrefix + c.LyricsTrFrom
}

type borrowLine struct {
	stamp string // 原样的时间戳,如 [01:02.34]
	ms    int
	norm  string
	text  string
	sung  string // 剥掉演唱者标签的正文
}

// borrowLRCLines 把 LRC 展开成逐戳的行,按时刻排序;署名行和归一后为空的行不要。演唱者标签先认(isCreditLineWithSpeakers):
// 「男：」这种标签本身就是「短汉字 + 冒号」,先判署名会把整句对唱摘掉。
func borrowLRCLines(lrc string) []borrowLine {
	speakers := lyricSpeakerLabels(lrc)
	var out []borrowLine
	for _, line := range strings.Split(lrc, "\n") {
		stamps := lrcTimestampCaptureRe.FindAllStringSubmatch(line, -1)
		if len(stamps) == 0 {
			continue
		}
		text := strings.TrimSpace(lrcTimestampRe.ReplaceAllString(line, ""))
		if text == "" || isCreditLineWithSpeakers(text, speakers) {
			continue
		}
		sung := timelineSungText(text, speakers)
		n := normTimelineText(sung)
		if n == "" {
			continue
		}
		for _, s := range stamps {
			out = append(out, borrowLine{stamp: s[0], ms: lrcStampMs(s), norm: n, text: text, sung: sung})
		}
	}
	sort.SliceStable(out, func(i, j int) bool { return out[i].ms < out[j].ms })
	return out
}

// borrowedTranslation 把供体的译文 donorTr(照 donorLyrics 的时间戳写的)搬到 lyrics 的时间轴上。
// 不够数时 ok 为假。纯函数。
func borrowedTranslation(lyrics, donorLyrics, donorTr string) (string, bool) {
	own := borrowLRCLines(lyrics)
	donor := borrowLRCLines(donorLyrics)
	var trLines []borrowLine
	for _, line := range strings.Split(donorTr, "\n") {
		stamps := lrcTimestampCaptureRe.FindAllStringSubmatch(line, -1)
		text := strings.TrimSpace(lrcTimestampRe.ReplaceAllString(line, ""))
		if text == "" {
			continue
		}
		for _, s := range stamps {
			trLines = append(trLines, borrowLine{ms: lrcStampMs(s), text: text})
		}
	}
	sort.SliceStable(trLines, func(i, j int) bool { return trLines[i].ms < trLines[j].ms })
	// 供体正文同一时刻有几行、译文也有几条时按先后一一配对;译文条数不够时后面那行沿用窗口里的第一条。
	donorTrText := make([]string, len(donor))
	used := make([]bool, len(trLines))
	for j, d := range donor {
		first := -1
		k := sort.Search(len(trLines), func(k int) bool { return trLines[k].ms >= d.ms-borrowTranslationStampSlackMs })
		for ; k < len(trLines) && trLines[k].ms <= d.ms+borrowTranslationStampSlackMs; k++ {
			if first < 0 {
				first = k
			}
			if !used[k] {
				break
			}
		}
		switch {
		case k < len(trLines) && trLines[k].ms <= d.ms+borrowTranslationStampSlackMs:
			used[k] = true
			donorTrText[j] = trLines[k].text
		case first >= 0:
			donorTrText[j] = trLines[first].text
		}
	}
	if !borrowSameLyrics(own, donor) {
		return "", false
	}
	ownTexts := make([]string, len(own))
	for k, l := range own {
		ownTexts[k] = l.sung
	}
	donorTexts := make([]string, len(donor))
	for j, d := range donor {
		donorTexts[j] = d.sung
	}
	// 供体的译文行数比它的正文少:译文把几句写成了一行,在供体自己的行上补空行。
	donorTrText = lyricsagg.FillOwnTranslationGaps(donorTexts, donorTrText, len(trLines))
	norm := lyricsagg.Normalizer{T2S: toSimplified, Chinese: lyricsagg.DetectScript(ownTexts...) == lyricsagg.ScriptChinese}
	ownTr := lyricsagg.TransferTranslation(ownTexts, donorTexts, donorTrText, norm, lyricsagg.TranslationLineTakes)
	var out []string
	if tag := lrcOffsetTagRe.FindString(lyrics); tag != "" {
		out = append(out, tag)
	}
	n := 0
	for k, l := range own {
		if t := lyricsagg.NormalizeTranslationCommas(ownTr[k]); t != "" {
			out = append(out, l.stamp+t)
			n++
		}
	}
	if n < borrowTranslationMinLines || float64(n) < borrowTranslationMinShare*float64(len(own)) {
		return "", false
	}
	return strings.Join(out, "\n"), true
}

// borrowSameLyrics:两份正文是不是同一首词:整首(归一后连起来)的字符二元组 Dice 至少 borrowTranslationMinDice。
func borrowSameLyrics(own, donor []borrowLine) bool {
	join := func(ls []borrowLine) []rune {
		var b strings.Builder
		for _, l := range ls {
			b.WriteString(l.norm)
		}
		return []rune(b.String())
	}
	return lyricsagg.Dice(join(own), join(donor)) >= borrowTranslationMinDice
}

// applyBorrowedTranslations 给自己没有可用译文的候选借一份。results 已按名次排好;两条流水线都在排序之后调。
func applyBorrowedTranslations(results []scoredLyricCandidateResult) {
	target := features().LyricsTranslationLanguage
	if target == "" {
		return
	}
	for i := range results {
		r := &results[i]
		if r.Score < 0 || r.Lyrics == "" {
			continue
		}
		if own, _ := usableValueAdd(r.Lyrics, r.LyricsTr, r.LyricsTrLang, "", target); own {
			continue
		}
		for j := range results {
			d := &results[j]
			// 供体没有译文就不解析两份正文去配对:每到一个源都要重排一次,多数候选不带译文。
			if j == i || d.Score < 0 || d.Lyrics == "" || d.LyricsTr == "" || d.LyricsTrFrom != "" {
				continue
			}
			tr, ok := borrowedTranslation(r.Lyrics, d.Lyrics, d.LyricsTr)
			if !ok {
				continue
			}
			if usable, _ := usableValueAdd(r.Lyrics, tr, d.LyricsTrLang, "", target); !usable {
				continue
			}
			r.LyricsTr, r.LyricsTrLang, r.LyricsTrFrom = tr, d.LyricsTrLang, d.Source
			break
		}
	}
}

// gainBorrowedTranslation:条目自己没有可用译文、这一轮有候选借到了译文时,按条目自己的正文再对齐一次补进条目
// (正文没换、只差几个时间戳时也补得上,对不齐就不补)。升级重试与重新打分两条路在正文没换时调。
func gainBorrowedTranslation(e *enrichEntry, scored []scoredLyricCandidateResult) bool {
	target := myMemoryLangCode(features().LyricsTranslationLanguage)
	if target == "" || e.Instrumental || e.Lyrics.IsZero() || translationUsable(*e, target) {
		return false
	}
	// 聚合结果的译文由聚合按优先级挑过(各源自带的译文都参与了,覆盖不够、照抄原文的不要):不再绕过它另借一份。
	if e.LyricsAggregation != nil {
		return false
	}
	for i := range scored {
		c := &scored[i]
		if c.Score < 0 || c.LyricsTrFrom == "" {
			continue
		}
		tr := c.LyricsTr
		if !e.Lyrics.EqualString(c.Lyrics) {
			var ok bool
			if tr, ok = borrowedTranslation(e.Lyrics.String(), c.Lyrics, c.LyricsTr); !ok {
				continue
			}
		}
		e.LyricsTr, e.LyricsTrLang, e.LyricsTrSource = bt(tr), c.LyricsTrLang, lyricsTrSourceFor(c)
		return true
	}
	return false
}
