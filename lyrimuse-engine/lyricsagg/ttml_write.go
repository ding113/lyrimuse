package lyricsagg

import (
	"fmt"
	"strings"
)

const (
	nsTT     = "http://www.w3.org/ns/ttml"
	nsTTM    = "http://www.w3.org/ns/ttml#metadata"
	nsITunes = "http://music.apple.com/lyric-ttml-internal"
	nsLM     = "https://github.com/Yudaotor/lyrimuse/ns/ttml/1"
)

// esc / attr 只转 & < > "(属性里),不写数字字符引用:有的解析器不认 &#39; 这类写法(见 edge-cases 调研)。
// 控制字符(除换行、制表)直接丢掉,XML 1.0 本来也不允许。
var textEscaper = strings.NewReplacer("&", "&amp;", "<", "&lt;", ">", "&gt;")
var attrEscaper = strings.NewReplacer("&", "&amp;", "<", "&lt;", ">", "&gt;", `"`, "&quot;")

func stripControl(s string) string {
	return strings.Map(func(r rune) rune {
		if r < 0x20 && r != '\n' && r != '\t' {
			return -1
		}
		return r
	}, s)
}

func esc(s string) string  { return textEscaper.Replace(stripControl(s)) }
func attr(s string) string { return attrEscaper.Replace(stripControl(s)) }

// WriteTTML 按 Lyrimuse TTML Profile v1 写出合成结果(02-implementation-plan.md §1)。
func WriteTTML(d Doc) string {
	var b strings.Builder
	timedAny := false
	for _, l := range d.Lines {
		if l.Timed() {
			timedAny = true
			break
		}
	}
	timing := "Line"
	if timedAny {
		timing = "Word"
	}
	lang := d.Lang
	if lang == "" {
		lang = "und"
	}
	b.WriteString(`<?xml version="1.0" encoding="UTF-8"?>` + "\n")
	fmt.Fprintf(&b, `<tt xmlns="%s" xmlns:ttm="%s" xmlns:itunes="%s" xmlns:lm="%s" itunes:timing="%s" xml:lang="%s">`+"\n",
		nsTT, nsTTM, nsITunes, nsLM, timing, attr(lang))
	b.WriteString("<head>\n<metadata>\n")
	for _, a := range d.Agents {
		fmt.Fprintf(&b, `<ttm:agent type="%s" xml:id="%s"/>`+"\n", attr(a.Type), attr(a.ID))
	}
	hasTr, hasTl := false, false
	for _, l := range d.Lines {
		if l.Translation != "" {
			hasTr = true
		}
		if l.Translit != "" || len(l.TranslitPieces) > 0 {
			hasTl = true
		}
	}
	if hasTr || hasTl || len(d.Songwriters) > 0 {
		fmt.Fprintf(&b, `<iTunesMetadata xmlns="%s">`+"\n", nsITunes)
		if hasTr {
			fmt.Fprintf(&b, `<translations><translation type="subtitle" xml:lang="%s" lm:source="%s" lm:auto="%t">`+"\n",
				attr(d.TranslationLang), attr(d.TranslationSource), d.TranslationAuto)
			for _, l := range d.Lines {
				if l.Translation != "" {
					fmt.Fprintf(&b, `<text for="%s">%s</text>`+"\n", l.Key, esc(l.Translation))
				}
			}
			b.WriteString("</translation></translations>\n")
		}
		if hasTl {
			fmt.Fprintf(&b, `<transliterations><transliteration xml:lang="%s" lm:source="%s" lm:auto="%t">`+"\n",
				attr(d.TranslitLang), attr(d.TranslitSource), d.TranslitAuto)
			for _, l := range d.Lines {
				switch {
				case len(l.TranslitPieces) > 0:
					fmt.Fprintf(&b, `<text for="%s">`, l.Key)
					writePieces(&b, l.TranslitPieces)
					b.WriteString("</text>\n")
				case l.Translit != "":
					fmt.Fprintf(&b, `<text for="%s">%s</text>`+"\n", l.Key, esc(l.Translit))
				}
			}
			b.WriteString("</transliteration></transliterations>\n")
		}
		if len(d.Songwriters) > 0 {
			b.WriteString("<songwriters>")
			for _, s := range d.Songwriters {
				fmt.Fprintf(&b, "<songwriter>%s</songwriter>", esc(s))
			}
			b.WriteString("</songwriters>\n")
		}
		b.WriteString("</iTunesMetadata>\n")
	}
	p := d.Prov
	fmt.Fprintf(&b, `<lm:provenance pipeline="%d" generated="%s" textSource="%s" timeBase="%s">`+"\n",
		p.Pipeline, attr(p.Generated), attr(p.TextSource), attr(p.TimeBase))
	for _, f := range p.Features {
		fmt.Fprintf(&b, `<lm:feature name="%s"`, attr(f.Name))
		if f.Source != "" {
			fmt.Fprintf(&b, ` source="%s"`, attr(f.Source))
		}
		if f.Lang != "" {
			fmt.Fprintf(&b, ` lang="%s"`, attr(f.Lang))
		}
		if f.Coverage > 0 {
			fmt.Fprintf(&b, ` coverage="%g"`, f.Coverage)
		}
		if f.Note != "" {
			fmt.Fprintf(&b, ` note="%s"`, attr(f.Note))
		}
		b.WriteString("/>\n")
	}
	for _, c := range p.Candidates {
		fmt.Fprintf(&b, `<lm:candidate source="%s" status="%s"`, attr(c.Source), attr(c.Status))
		if c.Reason != "" {
			fmt.Fprintf(&b, ` reason="%s"`, attr(c.Reason))
		}
		if c.Status == "aligned" {
			fmt.Fprintf(&b, ` offsetMs="%d" lineMatch="%g" residualMs="%d"`, c.OffsetMs, c.LineMatch, c.Residual)
			if c.Blocks > 1 {
				fmt.Fprintf(&b, ` blocks="%d"`, c.Blocks)
			}
		}
		if c.Subword {
			b.WriteString(` subword="true"`) // 整首判成逐音节来源(21-syllable-layer.md §4.7)
		}
		b.WriteString("/>\n")
	}
	b.WriteString("</lm:provenance>\n</metadata>\n</head>\n")

	end := 0
	if len(d.Lines) > 0 {
		end = d.Lines[len(d.Lines)-1].End
		for _, l := range d.Lines {
			end = max(end, l.End)
		}
	}
	dur := d.DurationMs
	if dur <= 0 {
		dur = end
	}
	fmt.Fprintf(&b, `<body dur="%s">`+"\n", FormatTime(dur))
	if len(d.Lines) > 0 {
		fmt.Fprintf(&b, `<div begin="%s" end="%s">`+"\n", FormatTime(d.Lines[0].Start), FormatTime(end))
		for _, l := range d.Lines {
			fmt.Fprintf(&b, `<p begin="%s" end="%s" itunes:key="%s"`, FormatTime(l.Start), FormatTime(l.End), l.Key)
			if l.Agent != "" {
				fmt.Fprintf(&b, ` ttm:agent="%s"`, attr(l.Agent))
			}
			if !l.Timed() {
				b.WriteString(` lm:sync="line"`)
			}
			b.WriteString(">")
			switch {
			case l.Timed():
				writePieces(&b, l.Pieces)
			case timedAny:
				// 逐字文档里只有逐行时间的一句:整句写成一个 span(AMLL 系的解析器会丢掉 <p> 里不计时的正文),
				// lm:sync="line" 告诉我们自己的渲染器这一句按行处理。
				fmt.Fprintf(&b, `<span begin="%s" end="%s">%s</span>`, FormatTime(l.Start), FormatTime(l.End), esc(strings.TrimSpace(l.Text())))
			default:
				b.WriteString(esc(strings.TrimSpace(l.Text())))
			}
			if l.BG != nil {
				b.WriteString(`<span ttm:role="x-bg">`)
				writePieces(&b, l.BG.Pieces)
				b.WriteString("</span>")
			}
			b.WriteString("</p>\n")
		}
		b.WriteString("</div>\n")
	}
	b.WriteString("</body>\n</tt>\n")
	return b.String()
}

func writePieces(b *strings.Builder, ps []Piece) {
	for _, p := range ps {
		if p.Timed {
			fmt.Fprintf(b, `<span begin="%s" end="%s">%s</span>`, FormatTime(p.Start), FormatTime(p.End), esc(p.Text))
		} else {
			b.WriteString(esc(p.Text))
		}
	}
}
