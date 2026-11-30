package lyricsagg

import (
	"encoding/xml"
	"io"
	"strings"
)

// xnode 是读 TTML 用的极简 DOM:元素名、属性都按 local name 认(不看命名空间前缀),
// 这样 Apple 方言、AMLL 方言、本项目旧导出(lyrimuse:/amll: 前缀)都能读。
type xnode struct {
	name string
	attr map[string]string
	kids []*xnode
	text string
}

func parseXML(s string) (*xnode, error) {
	dec := xml.NewDecoder(strings.NewReader(s))
	dec.Strict = false
	dec.AutoClose = xml.HTMLAutoClose
	dec.Entity = xml.HTMLEntity
	root := &xnode{name: "#root"}
	stack := []*xnode{root}
	for {
		tok, err := dec.Token()
		if err == io.EOF {
			break
		}
		if err != nil {
			return root, err
		}
		parent := stack[len(stack)-1]
		switch t := tok.(type) {
		case xml.StartElement:
			n := &xnode{name: t.Name.Local, attr: map[string]string{}}
			for _, a := range t.Attr {
				n.attr[a.Name.Local] = a.Value
			}
			parent.kids = append(parent.kids, n)
			stack = append(stack, n)
		case xml.EndElement:
			if len(stack) > 1 {
				stack = stack[:len(stack)-1]
			}
		case xml.CharData:
			parent.kids = append(parent.kids, &xnode{name: "#text", text: string(t)})
		}
	}
	return root, nil
}

func (n *xnode) find(name string, fn func(*xnode)) {
	for _, k := range n.kids {
		if k.name == name {
			fn(k)
		} else if k.name != "#text" {
			k.find(name, fn)
		}
	}
}

func (n *xnode) textContent() string {
	if n.name == "#text" {
		return n.text
	}
	var b strings.Builder
	for _, k := range n.kids {
		b.WriteString(k.textContent())
	}
	return b.String()
}

// ReadTTML 把一份 TTML(Apple 方言、AMLL 内联方言、本项目旧导出都认)读成候选:
// 行(含逐字、演唱者、背景人声)、iTunesMetadata 里按 key 挂的译文 / 音译、内联的 x-translation / x-roman、歌词作者。
// 没有 itunes:key 的 <p> 照常读,按出现顺序补 key(不像 AMLL 那样静默丢掉)。
func ReadTTML(source, s string) (Candidate, error) {
	root, err := parseXML(s)
	c := Candidate{Source: source}
	if root == nil {
		return c, err
	}
	agentType := map[string]string{}
	root.find("agent", func(n *xnode) {
		if id := n.attr["id"]; id != "" {
			agentType[id] = n.attr["type"]
		}
	})
	normAgent := func(id string) string {
		if id == "" {
			return ""
		}
		if agentType[id] == "group" {
			return "v1000"
		}
		return id
	}
	tracks := func(container, item string, into *[]TextTrack) {
		root.find(container, func(cn *xnode) {
			cn.find(item, func(tn *xnode) {
				tr := TextTrack{Lang: tn.attr["lang"]}
				if tn.attr["auto"] == "true" || strings.EqualFold(tn.attr["automaticallyCreated"], "true") {
					tr.Auto = true
				}
				tn.find("text", func(x *xnode) {
					tt := TimedText{Key: x.attr["for"], Text: compactSpaces(x.textContent())}
					tt.Syl = collectSyllables(x)
					tr.Lines = append(tr.Lines, tt)
				})
				if len(tr.Lines) > 0 {
					*into = append(*into, tr)
				}
			})
		})
	}
	tracks("translations", "translation", &c.Trans)
	tracks("transliterations", "transliteration", &c.Roma)
	root.find("songwriter", func(n *xnode) {
		if s := strings.TrimSpace(n.textContent()); s != "" {
			c.Meta.Songwriters = append(c.Meta.Songwriters, s)
		}
	})

	inlineTr := map[string]*TextTrack{}
	inlineRoma := &TextTrack{}
	var body *xnode
	root.find("body", func(n *xnode) {
		if body == nil {
			body = n
		}
	})
	if body == nil {
		return c, err
	}
	idx := 0
	body.find("p", func(p *xnode) {
		idx++
		key := p.attr["key"]
		if key == "" {
			key = "L" + itoa(idx)
		}
		st, _ := ParseTime(p.attr["begin"])
		en, ok := ParseTime(p.attr["end"])
		if !ok {
			if d, ok2 := ParseTime(p.attr["dur"]); ok2 {
				en = st + d
			}
		}
		if en < st {
			en = 0 // end 早于 begin 当缺失
		}
		l := Line{Start: st, End: en, Agent: normAgent(p.attr["agent"])}
		var bg *Vocal
		var plain strings.Builder
		pendingPrefix := ""
		var walk func(n *xnode, top bool)
		walk = func(n *xnode, top bool) {
			for _, k := range n.kids {
				if k.name == "#text" {
					t := k.text
					if strings.TrimSpace(t) == "" {
						if len(l.Syl) > 0 && !strings.HasSuffix(l.Syl[len(l.Syl)-1].Text, " ") {
							l.Syl[len(l.Syl)-1].Text += " "
						}
						plain.WriteString(" ")
						continue
					}
					if len(l.Syl) > 0 {
						l.Syl[len(l.Syl)-1].Text += t
					} else {
						pendingPrefix += t // 第一个 span 之前的字:并进第一个音节,不丢
					}
					plain.WriteString(t)
					continue
				}
				if k.name != "span" {
					walk(k, top)
					continue
				}
				switch k.attr["role"] {
				case "x-bg":
					v := Vocal{Syl: collectSyllables(k), Text: compactSpaces(k.textContent())}
					if len(v.Syl) > 0 {
						v.Start, v.End = v.Syl[0].Start, v.Syl[len(v.Syl)-1].End
					} else {
						v.Start, _ = ParseTime(k.attr["begin"])
						v.End, _ = ParseTime(k.attr["end"])
					}
					bg = &v
					continue
				case "x-translation":
					lang := k.attr["lang"]
					tr := inlineTr[lang]
					if tr == nil {
						tr = &TextTrack{Lang: lang}
						inlineTr[lang] = tr
					}
					tr.Lines = append(tr.Lines, TimedText{Key: key, Start: st, Text: compactSpaces(k.textContent())})
					continue
				case "x-roman":
					inlineRoma.Lines = append(inlineRoma.Lines, TimedText{Key: key, Start: st, Text: compactSpaces(k.textContent())})
					continue
				}
				b, okb := ParseTime(k.attr["begin"])
				e, oke := ParseTime(k.attr["end"])
				if okb && !hasTimedChild(k) {
					t := k.textContent()
					if pendingPrefix != "" {
						t, pendingPrefix = pendingPrefix+t, ""
					}
					if !oke {
						e = -1 // 没给 end:稍后用下一个音节的开始或行尾补
					}
					l.Syl = append(l.Syl, Syllable{Start: b, End: e, Text: t})
					plain.WriteString(k.textContent())
					continue
				}
				walk(k, false)
			}
		}
		walk(p, true)
		for k := range l.Syl {
			if l.Syl[k].End >= 0 {
				continue
			}
			switch {
			case k+1 < len(l.Syl):
				l.Syl[k].End = max(l.Syl[k].Start, l.Syl[k+1].Start)
			case en > l.Syl[k].Start:
				l.Syl[k].End = en
			default:
				l.Syl[k].End = l.Syl[k].Start
			}
		}
		if p.attr["sync"] == "line" && len(l.Syl) == 1 {
			l.Syl = nil // 我们自己写的"整句一个 span"的逐行句
		}
		if len(l.Syl) > 0 {
			l.Text = strings.TrimSpace(joinSyllables(l.Syl))
		} else {
			l.Text = compactSpaces(plain.String())
		}
		l.BG = bg
		if l.End == 0 && len(l.Syl) > 0 {
			l.End = l.Syl[len(l.Syl)-1].End
		}
		c.Lines = append(c.Lines, l)
		c.Keys = append(c.Keys, key)
	})
	for _, tr := range inlineTr {
		c.Trans = append(c.Trans, *tr)
	}
	if len(inlineRoma.Lines) > 0 {
		c.Roma = append(c.Roma, *inlineRoma)
	}
	return c, err
}

func hasTimedChild(n *xnode) bool {
	for _, k := range n.kids {
		if k.name == "span" {
			if _, ok := ParseTime(k.attr["begin"]); ok {
				return true
			}
			if hasTimedChild(k) {
				return true
			}
		}
	}
	return false
}

// collectSyllables 取一个元素里所有带 begin/end 的叶子 span(嵌套的往里找),词间空白并进前一个音节。
func collectSyllables(n *xnode) []Syllable {
	var out []Syllable
	var walk func(*xnode)
	walk = func(x *xnode) {
		for _, k := range x.kids {
			if k.name == "#text" {
				if len(out) > 0 {
					if strings.TrimSpace(k.text) == "" {
						if !strings.HasSuffix(out[len(out)-1].Text, " ") {
							out[len(out)-1].Text += " "
						}
					} else {
						out[len(out)-1].Text += k.text
					}
				}
				continue
			}
			if k.name != "span" {
				walk(k)
				continue
			}
			b, okb := ParseTime(k.attr["begin"])
			e, oke := ParseTime(k.attr["end"])
			if okb && oke && !hasTimedChild(k) {
				out = append(out, Syllable{Start: b, End: max(b, e), Text: k.textContent()})
				continue
			}
			walk(k)
		}
	}
	walk(n)
	return out
}
