package lyricsagg

import (
	"strings"
	"unicode"
)

// Script 是一首歌的主书写系统,决定比对时做不做繁转简、读音该是什么样。
type Script int

const (
	ScriptOther Script = iota
	ScriptLatin
	ScriptChinese
	ScriptJapanese
	ScriptKorean
)

func (s Script) String() string {
	switch s {
	case ScriptLatin:
		return "latin"
	case ScriptChinese:
		return "chinese"
	case ScriptJapanese:
		return "japanese"
	case ScriptKorean:
		return "korean"
	}
	return "other"
}

func isHan(r rune) bool { return unicode.Is(unicode.Han, r) }
func isKana(r rune) bool {
	return unicode.Is(unicode.Hiragana, r) || unicode.Is(unicode.Katakana, r) || r == 'ー'
}
func isHangul(r rune) bool { return unicode.Is(unicode.Hangul, r) }
func isLatinLetter(r rune) bool {
	return unicode.Is(unicode.Latin, r) && unicode.IsLetter(r)
}

// DetectScript 按全部文字的字母分布定主书写系统:假名占 CJK 字的 5% 以上就是日文(日文歌里汉字比假名多很常见);
// 谚文占三成以上是韩文;汉字占三成以上是中文;拉丁字母占三成以上是拉丁文字。
func DetectScript(texts ...string) Script {
	var han, kana, hangul, latin int
	for _, t := range texts {
		for _, r := range t {
			switch {
			case isKana(r):
				kana++
			case isHan(r):
				han++
			case isHangul(r):
				hangul++
			case isLatinLetter(r):
				latin++
			}
		}
	}
	letters := han + kana + hangul + latin
	if letters == 0 {
		return ScriptOther
	}
	if kana >= 3 && kana*20 >= han+kana {
		return ScriptJapanese
	}
	if hangul*10 >= letters*3 {
		return ScriptKorean
	}
	if han*10 >= letters*3 {
		return ScriptChinese
	}
	if latin*10 >= letters*3 {
		return ScriptLatin
	}
	return ScriptOther
}

// compareAsChinese:比对时做不做繁转简(Normalizer.Chinese)。中文歌做;日文歌不做(汉字不能转);其余的歌里有汉字也做:中英混唱的歌
// 按字母数常常凑不够三成汉字(一个汉字一个音节,一个英文词好几个字母),判不成中文歌,不转的话繁体的正文跟简体的逐字来源连一字
// 不差的一句也对不上,逐字时间整行投不上去。只影响比对,不影响这首歌算哪种文字(译文、读音、语言标签照旧看 DetectScript)。
func compareAsChinese(s Script, texts []string) bool {
	switch s {
	case ScriptChinese:
		return true
	case ScriptJapanese:
		return false
	}
	for _, t := range texts {
		if hasHan(t) {
			return true
		}
	}
	return false
}

// NormText 是比对用的归一化文字,Orig[i] 是第 i 个归一字在原文 []rune 里的下标。
type NormText struct {
	R    []rune
	Orig []int
}

// Normalizer 做"只用于比对"的归一化:全角转半角、小写、去标点符号空白和组合符、常见拉丁变音折成基本字母、
// 片假名折成平假名、(中文歌时)繁转简。存储的正文不经过它。
type Normalizer struct {
	// T2S 是逐字繁转简;nil 就不转。只在 Chinese 为真时用(日文歌的汉字不能转)。
	T2S     func(string) string
	Chinese bool
}

// Norm 归一化一段文字,保留到原文的下标映射。
func (n Normalizer) Norm(s string) NormText {
	runes := []rune(s)
	out := NormText{R: make([]rune, 0, len(runes)), Orig: make([]int, 0, len(runes))}
	for i, r := range runes {
		r = foldWidth(r)
		if unicode.IsSpace(r) || unicode.IsPunct(r) || unicode.IsSymbol(r) || unicode.IsControl(r) || unicode.Is(unicode.Mn, r) {
			continue
		}
		r = unicode.ToLower(r)
		r = foldDiacritic(r)
		if r >= 0x30A1 && r <= 0x30F6 { // 片假名 → 平假名
			r -= 0x60
		}
		if n.Chinese && n.T2S != nil && isHan(r) {
			if conv := []rune(n.T2S(string(r))); len(conv) == 1 {
				r = conv[0]
			}
		}
		out.R = append(out.R, r)
		out.Orig = append(out.Orig, i)
	}
	return out
}

// NormString 只要归一后的文字。
func (n Normalizer) NormString(s string) string { return string(n.Norm(s).R) }

func foldWidth(r rune) rune {
	switch {
	case r >= 0xFF01 && r <= 0xFF5E:
		return r - 0xFEE0
	case r == 0x3000:
		return ' '
	}
	return r
}

var diacriticFold = func() map[rune]rune {
	pairs := "àaáaâaãaäaåaāaăaąaçcćcčcďdèeéeêeëeēeėeęeěeìiíiîiïiīiįiñnńnňnòoóoôoõoöoøoōoőoùuúuûuüuūuůuűuųuýyÿyźzżzžzśsšsşsłlřrťtğgı"
	m := map[rune]rune{}
	rs := []rune(pairs)
	for i := 0; i+1 < len(rs); i += 2 {
		m[rs[i]] = rs[i+1]
	}
	return m
}()

func foldDiacritic(r rune) rune {
	if v, ok := diacriticFold[r]; ok {
		return v
	}
	return r
}

// compactSpaces 把连续空白折成一个空格并去首尾。
func compactSpaces(s string) string { return strings.Join(strings.Fields(s), " ") }
