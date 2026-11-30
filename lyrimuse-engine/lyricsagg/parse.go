package lyricsagg

import (
	"fmt"
	"math"
	"regexp"
	"sort"
	"strconv"
	"strings"
)

// FormatTime 把毫秒写成 TTML 时间:不满一小时 "m:ss.mmm",满一小时 "h:mm:ss.mmm"。
func FormatTime(ms int) string {
	if ms < 0 {
		ms = 0
	}
	h, rest := ms/3600000, ms%3600000
	m, rest := rest/60000, rest%60000
	s, f := rest/1000, rest%1000
	if h > 0 {
		return fmt.Sprintf("%d:%02d:%02d.%03d", h, m, s, f)
	}
	return fmt.Sprintf("%d:%02d.%03d", m, s, f)
}

// ParseTime 读 TTML 的 clock-time("1:02.345"、"01:02:03.456"、帧数段忽略)和 offset-time
// ("12.345s"、"350ms"、"1.5m"、"0.01h"、纯数字按秒)。读不出返回 false。
func ParseTime(s string) (int, bool) {
	s = strings.TrimSpace(s)
	if s == "" {
		return 0, false
	}
	unit := 1000.0
	switch {
	case strings.HasSuffix(s, "ms"):
		unit, s = 1, strings.TrimSuffix(s, "ms")
	case strings.HasSuffix(s, "s"):
		s = strings.TrimSuffix(s, "s")
	case strings.HasSuffix(s, "m") && !strings.Contains(s, ":"):
		unit, s = 60000, strings.TrimSuffix(s, "m")
	case strings.HasSuffix(s, "h") && !strings.Contains(s, ":"):
		unit, s = 3600000, strings.TrimSuffix(s, "h")
	}
	if !strings.Contains(s, ":") {
		v, err := strconv.ParseFloat(s, 64)
		if err != nil || v < 0 || math.IsInf(v, 0) || math.IsNaN(v) {
			return 0, false
		}
		return int(math.Round(v * unit)), true
	}
	parts := strings.Split(s, ":")
	if len(parts) == 4 { // hh:mm:ss:frames —— 帧数段丢掉
		parts = parts[:3]
	}
	if len(parts) < 2 || len(parts) > 3 {
		return 0, false
	}
	sec, err := strconv.ParseFloat(parts[len(parts)-1], 64)
	if err != nil || sec < 0 {
		return 0, false
	}
	total := sec
	mult := 60.0
	for i := len(parts) - 2; i >= 0; i-- {
		v, err := strconv.Atoi(parts[i])
		if err != nil || v < 0 {
			return 0, false
		}
		total += float64(v) * mult
		mult *= 60
	}
	return int(math.Round(total * 1000)), true
}

var (
	lrcStampRe   = regexp.MustCompile(`^\[(\d{1,3}):(\d{1,2})(?:[.:](\d{1,3}))?\]`)
	lrcOffsetRe  = regexp.MustCompile(`(?i)^\[offset:\s*([+-]?\d+)\s*\]`)
	lrcInlineRe  = regexp.MustCompile(`<\d{1,3}:\d{1,2}(?:[.:]\d{1,3})?>|\[\d{1,3}:\d{1,2}(?:[.:]\d{1,3})?\]`)
	yrcHeadRe    = regexp.MustCompile(`^\[(\d+),(\d+)\]`)
	yrcTupleRe   = regexp.MustCompile(`\((\d+),(\d+),-?\d+\)`)
	yrcBadPairRe = regexp.MustCompile(`\(\d+,\d+\)`)
)

// lrcFraction:小数位 1–3 位按右补零读成毫秒(".5"=500、".05"=50、".005"=5),跟引擎和 App 两边口径一致。
func lrcFraction(f string) int {
	if f == "" {
		return 0
	}
	for len(f) < 3 {
		f += "0"
	}
	v, _ := strconv.Atoi(f[:3])
	return v
}

// ParseLRC 读逐行 LRC:一行几个时间戳就展开成几行;正文里残留的逐字时间标记去掉;[offset:] 按 LRC 惯例
// (正值让歌词提前)折进时间戳,绝对值超过 10 秒的不认。没有时间戳的行(元信息标签)丢掉。结果按时间稳定排序。
func ParseLRC(s string) []TimedText {
	offset := 0
	var out []TimedText
	for _, raw := range splitLines(s) {
		line := strings.TrimSpace(raw)
		if m := lrcOffsetRe.FindStringSubmatch(line); m != nil {
			if v, err := strconv.Atoi(m[1]); err == nil && v >= -10000 && v <= 10000 {
				offset = v
			}
			continue
		}
		var starts []int
		for {
			m := lrcStampRe.FindStringSubmatch(line)
			if m == nil {
				break
			}
			mm, _ := strconv.Atoi(m[1])
			ss, _ := strconv.Atoi(m[2])
			starts = append(starts, mm*60000+ss*1000+lrcFraction(m[3]))
			line = line[len(m[0]):]
		}
		if len(starts) == 0 {
			continue
		}
		text := strings.TrimSpace(lrcInlineRe.ReplaceAllString(line, ""))
		for _, st := range starts {
			out = append(out, TimedText{Start: st, Text: text})
		}
	}
	for i := range out {
		out[i].Start = max(0, out[i].Start-offset)
	}
	sort.SliceStable(out, func(i, j int) bool { return out[i].Start < out[j].Start })
	return out
}

// ParseYRC 读 YRC 语法 "[行始,行长](词始,词长,0)词…":词始是整曲绝对毫秒。词里的字面括号("(oh)")照常保留,
// 缺了第三段的畸形二段元组整个切掉;行头和首个元组之间的字并进首词;一个非空词都没有的行跳过。
func ParseYRC(s string) []Line {
	var out []Line
	for _, raw := range splitLines(s) {
		raw = strings.TrimSpace(raw)
		head := yrcHeadRe.FindStringSubmatch(raw)
		if head == nil {
			continue
		}
		lineStart, _ := strconv.Atoi(head[1])
		lineDur, _ := strconv.Atoi(head[2])
		body := raw[len(head[0]):]
		// 先把三段式元组之外的二段式删掉:把三段式临时换成占位,删二段式,再换回来。
		tuples := yrcTupleRe.FindAllString(body, -1)
		masked := yrcTupleRe.ReplaceAllString(body, "\x00")
		masked = yrcBadPairRe.ReplaceAllString(masked, "")
		k := 0
		var b strings.Builder
		for _, r := range masked {
			if r == 0 && k < len(tuples) {
				b.WriteString(tuples[k])
				k++
				continue
			}
			b.WriteRune(r)
		}
		body = b.String()
		locs := yrcTupleRe.FindAllStringSubmatchIndex(body, -1)
		if len(locs) == 0 {
			continue
		}
		prefix := body[:locs[0][0]]
		var syl []Syllable
		for i, m := range locs {
			st, _ := strconv.Atoi(body[m[2]:m[3]])
			du, _ := strconv.Atoi(body[m[4]:m[5]])
			end := len(body)
			if i+1 < len(locs) {
				end = locs[i+1][0]
			}
			text := body[m[1]:end]
			if i == 0 {
				text = prefix + text
			}
			syl = append(syl, Syllable{Start: st, End: st + max(0, du), Text: text})
		}
		nonEmpty := false
		var text strings.Builder
		for _, x := range syl {
			if strings.TrimSpace(x.Text) != "" {
				nonEmpty = true
			}
			text.WriteString(x.Text)
		}
		if !nonEmpty {
			continue
		}
		l := Line{Start: lineStart, Text: strings.TrimSpace(text.String()), Syl: syl}
		if lineDur > 0 {
			l.End = lineStart + lineDur
		}
		out = append(out, l)
	}
	return out
}

func splitLines(s string) []string {
	s = strings.ReplaceAll(s, "\r\n", "\n")
	s = strings.ReplaceAll(s, "\r", "\n")
	return strings.Split(s, "\n")
}
