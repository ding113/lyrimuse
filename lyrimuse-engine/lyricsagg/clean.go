package lyricsagg

import (
	"regexp"
	"sort"
	"strings"
	"unicode/utf8"
)

// CleanOptions 是清洗时可注入的判断:引擎那边有更全的署名行规则(shared/lyric-notices.json 生成的),
// 通过 IsCreditLine 传进来;不传就用这里的一套保守规则。
type CleanOptions struct {
	IsCreditLine func(text string) bool
	// Title / Artist 是本地这首的歌名与歌手:前 8 行里写着"歌名 - 歌手"的标题卡要去掉。
	Title, Artist string
	// Artists 是这首歌手的各种写法(归一过,一人一个):本地署名和各来源报的署名拆开来的(creditedNames)。
	Artists []string
	// Norm 是比对用的归一化(认标题卡用);零值也能用。
	Norm Normalizer
}

var (
	speakerLabelRe = regexp.MustCompile(`^\s*[(（]?([^\s:：()（）\[\]]{1,10})[)）]?\s*[:：]\s*`)
	agentIDRe      = regexp.MustCompile(`^v\d{1,4}$`)
	defaultCredit  = regexp.MustCompile(`(?i)^\s*(作词|作曲|编曲|作詞|編曲|词曲|詞曲|詞|曲|词|制作人|製作人|制作团队|製作團隊|监制|監製|主唱|演唱|原唱|翻唱|和音|伴唱|人声|人聲|混音|录音|錄音|母带|母帶|和声|和聲|吉他|贝斯|貝斯|鼓|键盘|鍵盤|弦乐|弦樂|出品|发行|發行|出品人|统筹|統籌|策划|策劃|文案|封面|OP|SP|ISRC|Vocals?|Guitar|Bass|Drums|Keyboards?|Strings|Lyricist|Lyrics|Lyrics by|Composer|Composed by|Music by|Arranger|Arranged by|Producer|Produced by|Mixed by|Mastered by|Recorded by|Vocal Producer)\s*[:：/]`)
	noticeRe       = regexp.MustCompile(`著作权|著作權|享有本|版权所有|版權所有|未经许可|未經許可|未经著作权人|纯音乐，请欣赏|純音樂，請欣賞|此歌曲为没有填词的纯音乐|暂无歌词|暫無歌詞`)
	knownGroup     = map[string]bool{"合": true}
	creditLabelRe  = regexp.MustCompile(`(?i)^(作词|作曲|编曲|作詞|編曲|词|曲|詞|制作|製作|制作人|製作人|监制|監製|主唱|演唱|原唱|翻唱|和声|和聲|和音|伴唱|人声|人聲|混音|录音|錄音|母带|母帶|吉他|贝斯|貝斯|鼓|键盘|鍵盤|弦乐|弦樂|出品|发行|發行|统筹|統籌|策划|策劃|文案|封面|op|sp|isrc|lyricist|lyrics|composer|arranger|producer|vocal|vocals|mix|mixed|master|mastered|recording|guitar|bass|drums|keyboard|strings)`)
	knownPerson    = map[string]bool{"男": true, "女": true}
)

// IsDefaultCreditLine 是不传 IsCreditLine 时用的署名 / 声明行判断。
func IsDefaultCreditLine(text string) bool {
	return defaultCredit.MatchString(text) || noticeRe.MatchString(text)
}

// Clean 洗一份候选,顺序固定:
//  1. 纯空白词条并进前一个词并把前词延到它的终点(QRC/KRC 把空格当独立计时条目,会占走前词的演唱时长);
//     零时长、只有演唱者前缀的词条去掉;
//  2. 演唱者标记(TTML 转来的 "v1："、LRC 里的 "男：" "合：" 以及反复出现的人名前缀)剥成 Agent,
//     独占一行的标记整行去掉、只用来给后面的行定演唱者;
//  3. 署名、版权声明、"纯音乐"说明去掉;
//  4. 空行去掉,但它的时间戳用来补上一行缺的行尾;
//  5. 行按开始时间稳定排序(LRC 一行多时间戳展开后会乱序)。
func Clean(c Candidate, opt CleanOptions) Candidate {
	isCredit := opt.IsCreditLine
	if isCredit == nil {
		isCredit = IsDefaultCreditLine
	}
	lines := make([]Line, 0, len(c.Lines))
	keys := make([]string, 0, len(c.Lines))
	if fakeWordTiming(c.Lines) {
		// 假逐字:每个词时长几乎一样(来源把整行时长均分了),当成逐行歌词处理。
		for i := range c.Lines {
			c.Lines[i].Syl = nil
		}
	}
	for i, l := range c.Lines {
		if l.End > 0 && l.End < l.Start {
			l.End = 0 // end 早于 begin:当缺失
		}
		for k := range l.Syl {
			if l.Syl[k].End < l.Syl[k].Start {
				l.Syl[k].End = l.Syl[k].Start
			}
		}
		l.Syl = mergeWhitespaceSyllables(l.Syl)
		if len(l.Syl) > 0 {
			l.Text = joinSyllables(l.Syl)
		}
		l.Text = strings.TrimSpace(l.Text)
		lines = append(lines, l)
		if i < len(c.Keys) {
			keys = append(keys, c.Keys[i])
		} else {
			keys = append(keys, "")
		}
	}
	// 署名、声明先去掉,再认演唱者:网易云常把"制作人：""监制："在开头、结尾各写一遍,
	// 不先去掉会被当成"反复出现的人名前缀"。
	kept := lines[:0:0]
	keptKeys := keys[:0:0]
	for i, l := range lines {
		if strings.TrimSpace(l.Text) != "" && isCredit(l.Text) {
			continue
		}
		if i < 8 && isTitleCard(l.Text, opt) && !sungTitle(l, opt) {
			continue
		}
		kept = append(kept, l)
		keptKeys = append(keptKeys, keys[i])
	}
	lines, keys = assignSpeakers(kept), keptKeys

	out := make([]Line, 0, len(lines))
	outKeys := make([]string, 0, len(lines))
	for i, l := range lines {
		if strings.TrimSpace(l.Text) == "" {
			if len(out) > 0 && out[len(out)-1].End == 0 && l.Start > out[len(out)-1].Start {
				out[len(out)-1].End = l.Start
			}
			continue
		}
		out = append(out, l)
		outKeys = append(outKeys, keys[i])
	}
	idx := make([]int, len(out))
	for i := range idx {
		idx[i] = i
	}
	sort.SliceStable(idx, func(a, b int) bool { return out[idx[a]].Start < out[idx[b]].Start })
	sorted := make([]Line, len(out))
	sortedKeys := make([]string, len(out))
	for i, j := range idx {
		sorted[i] = out[j]
		sortedKeys[i] = outKeys[j]
	}
	c.Lines = sorted
	if len(c.Keys) > 0 {
		c.Keys = sortedKeys
	} else {
		c.Keys = nil
	}
	for ti := range c.Trans {
		c.Trans[ti].Lines = cleanTrackLines(c.Trans[ti].Lines, isCredit)
	}
	for ti := range c.Roma {
		c.Roma[ti].Lines = cleanTrackLines(c.Roma[ti].Lines, isCredit)
	}
	return c
}

func cleanTrackLines(in []TimedText, isCredit func(string) bool) []TimedText {
	out := in[:0:0]
	for _, t := range in {
		t.Text = strings.TrimSpace(t.Text)
		if t.Text == "" || isCredit(t.Text) || t.Text == "//" {
			continue
		}
		out = append(out, t)
	}
	return out
}

func joinSyllables(syl []Syllable) string {
	var b strings.Builder
	for _, s := range syl {
		b.WriteString(s.Text)
	}
	return b.String()
}

// mergeWhitespaceSyllables:只有空白的词条并进前一个词(前词文字补上空格、终点延到它的终点);
// 行首的空白词条直接丢掉。
func mergeWhitespaceSyllables(in []Syllable) []Syllable {
	if len(in) == 0 {
		return in
	}
	out := make([]Syllable, 0, len(in))
	for _, s := range in {
		if strings.TrimSpace(s.Text) == "" {
			if len(out) == 0 {
				continue
			}
			p := &out[len(out)-1]
			if !strings.HasSuffix(p.Text, " ") {
				p.Text += " "
			}
			p.End = max(p.End, s.End)
			continue
		}
		out = append(out, s)
	}
	return out
}

// assignSpeakers 识别行首的演唱者标记。认的条件(防止把正文里的"注意："之类当成标记):
// v1…v9999、已知的合唱 / 男女声标记,或者同一个前缀在全曲出现至少 2 次。
// 认出来的标记从正文和首个词条里剥掉;独占一行的标记行文字清空(后面的清洗会去掉这一行)。
// 演唱者沿用:一旦出现过标记,没标的行沿用上一个演唱者。
func assignSpeakers(lines []Line) []Line {
	counts := map[string]int{}
	for _, l := range lines {
		if m := speakerLabelRe.FindStringSubmatch(l.Text); m != nil {
			counts[canonicalLabel(m[1])]++
		}
	}
	// 反复出现的人名前缀:至少两个不同的前缀、各出现 ≥2 次才认(只有一个前缀反复出现,多半是正文格式,
	// 比如每行都是"Oh:"),而且前缀不能像署名项(主唱、和声、制作人……)。
	// 不认识的人名前缀要过闸(跟旧管线 LyricDuet 同一口径):至少 2 种、合计 ≥3 处、至少一个出现 ≥2 次,
	// 而且长得像名字(见 nameShaped),不像署名项。
	unknownKinds, unknownTotal, unknownRepeated := 0, 0, false
	for lo, n := range counts {
		if agentIDRe.MatchString(lo) || knownGroup[lo] || knownPerson[lo] || creditLabelRe.MatchString(lo) || !nameShaped(lo) {
			continue
		}
		unknownKinds++
		unknownTotal += n
		if n >= 2 {
			unknownRepeated = true
		}
	}
	unknownOK := unknownKinds >= 2 && unknownTotal >= 3 && unknownRepeated
	accept := func(label string) bool {
		lo := canonicalLabel(label)
		if agentIDRe.MatchString(lo) || knownGroup[lo] || knownPerson[lo] {
			return true
		}
		return unknownOK && counts[lo] >= 1 && nameShaped(lo) && !creditLabelRe.MatchString(lo)
	}
	ids := map[string]string{}
	nextPerson := 1
	idFor := func(label string) string {
		lo := canonicalLabel(label)
		if agentIDRe.MatchString(lo) {
			return lo
		}
		if knownGroup[lo] {
			return "v1000"
		}
		if id, ok := ids[lo]; ok {
			return id
		}
		for {
			id := "v" + itoa(nextPerson)
			nextPerson++
			used := false
			for _, v := range ids {
				if v == id {
					used = true
				}
			}
			if !used {
				ids[lo] = id
				return id
			}
		}
	}
	current := ""
	seen := false
	for i := range lines {
		l := &lines[i]
		m := speakerLabelRe.FindStringSubmatchIndex(l.Text)
		if m != nil {
			label := l.Text[m[2]:m[3]]
			if accept(label) {
				seen = true
				current = idFor(label)
				if l.Agent == "" {
					l.Agent = current
				}
				prefix := l.Text[:m[1]]
				l.Text = strings.TrimSpace(l.Text[m[1]:])
				l.Syl = stripSyllablePrefix(l.Syl, prefix)
				continue
			}
		}
		if l.Agent != "" {
			current, seen = l.Agent, true
			continue
		}
		if seen {
			l.Agent = current
		}
	}
	return lines
}

// stripSyllablePrefix 从词条序列前端按字符数剥掉 prefix;剥到半个词时保留这个词剩下的部分和它的时间。
func stripSyllablePrefix(syl []Syllable, prefix string) []Syllable {
	n := len([]rune(prefix))
	out := syl[:0:0]
	for _, s := range syl {
		if n <= 0 {
			out = append(out, s)
			continue
		}
		rs := []rune(s.Text)
		if len(rs) <= n {
			n -= len(rs)
			continue
		}
		s.Text = string(rs[n:])
		n = 0
		if strings.TrimSpace(s.Text) != "" {
			s.Text = strings.TrimLeft(s.Text, " ")
			out = append(out, s)
		}
	}
	return out
}

func itoa(i int) string {
	if i == 0 {
		return "0"
	}
	var b []byte
	for i > 0 {
		b = append([]byte{byte('0' + i%10)}, b...)
		i /= 10
	}
	return string(b)
}

// artistSepRe:署名里几位歌手之间的写法。
var artistSepRe = regexp.MustCompile(`(?i)[/&、,，;；+×]|\b(?:feat|ft|featuring|with|x)\b\.?`)

// creditedNames:本地署名和各来源报的署名里的每一位歌手,归一过、去重;一个字的不要。
func creditedNames(track Track, in []Candidate, norm Normalizer) []string {
	credits := []string{track.Artist}
	for _, c := range in {
		credits = append(credits, c.Meta.Artist)
	}
	var out []string
	seen := map[string]bool{}
	for _, credit := range credits {
		for _, part := range artistSepRe.Split(credit, -1) {
			if name := norm.NormString(part); len([]rune(name)) >= 2 && !seen[name] {
				seen[name] = true
				out = append(out, name)
			}
		}
	}
	return out
}

// sungTitle:一句恰好只唱歌名。先保住有演唱时间的正文,包括前几行里的每一次重复。
// 「歌名 - 歌手」即使有时间戳也不放行。开头几秒的标题卡有时被逐字摊满整个前奏,
// 这时至少要有两个分开唱的字,排除过短的署名时间和整段前奏的占位时间。
func sungTitle(l Line, opt CleanOptions) bool {
	if opt.Norm.NormString(l.Text) != opt.Norm.NormString(opt.Title) {
		return false
	}
	const introMs = 5000
	if len(l.Syl) <= 1 {
		// 逐行时间或整行只给一个词,要有独立行尾。只有 LRC 行首时不猜。
		return l.Start >= introMs && l.End-l.Start >= crushedSyllableMs
	}
	first := -1
	for _, s := range l.Syl {
		if !containsLetter(s.Text) {
			continue
		}
		pace := (s.End - s.Start) / syllableCount(s.Text)
		if pace < crushedSyllableMs || l.Start < introMs && pace > 1200 {
			continue
		}
		if first < 0 {
			first = s.Start
		} else if s.Start-first >= crushedSyllableMs {
			return true
		}
	}
	return false
}

// isTitleCard:只看文字,是否像前几行里的标题卡。只有歌名的还要核对时间(sungTitle)。
func isTitleCard(text string, opt CleanOptions) bool {
	if opt.Title == "" {
		return false
	}
	n := opt.Norm
	t, title, artist := n.NormString(text), n.NormString(opt.Title), n.NormString(opt.Artist)
	if t == "" || title == "" {
		return false
	}
	// 横线一边正好是歌名、另一边写着这首的某位歌手(同一个人,各家有的写本名、有的写艺名)。
	for i, r := range text {
		if !strings.ContainsRune("-–—", r) {
			continue
		}
		left, right := n.NormString(text[:i]), n.NormString(text[i+utf8.RuneLen(r):])
		for _, name := range opt.Artists {
			if left == title && strings.Contains(right, name) || right == title && strings.Contains(left, name) {
				return true
			}
		}
	}
	if t == title {
		return strings.ContainsAny(text, "-–—") || len([]rune(t)) > 2 && strings.TrimSpace(text) == strings.TrimSpace(opt.Title)
	}
	return artist != "" && strings.Contains(t, title) && strings.Contains(t, artist) && len([]rune(t)) <= len([]rune(title))+len([]rune(artist))+4
}

// fakeWordTiming:至少 3 个词的行里,七成以上各词时长相差不到 6ms、而且每个都长于 1.2 秒 —— 来源把整行时长
// 均分给了几个词,不是真逐字(Spicy-Player 的判据)。
func fakeWordTiming(lines []Line) bool {
	multi, uniform := 0, 0
	for _, l := range lines {
		var durs []int
		for _, s := range l.Syl {
			if strings.TrimSpace(s.Text) != "" {
				durs = append(durs, s.End-s.Start)
			}
		}
		if len(durs) < 3 {
			continue
		}
		multi++
		lo, hi := durs[0], durs[0]
		for _, d := range durs {
			lo, hi = min(lo, d), max(hi, d)
		}
		if hi-lo < 6 && lo > 1200 {
			uniform++
		}
	}
	return multi >= 3 && uniform*10 >= multi*7
}

// canonicalLabel 把同一个人的几种写法认成一个:男 / 男声 / male / m → 男,女 / 女声 / female / f → 女,
// 合 / 合唱 / all / both / 男女 → 合。
func canonicalLabel(label string) string {
	lo := strings.ToLower(strings.TrimSpace(label))
	switch lo {
	case "男", "男声", "男聲", "male", "m", "boy", "男生":
		return "男"
	case "女", "女声", "女聲", "female", "f", "girl", "女生":
		return "女"
	case "合", "合唱", "all", "both", "男女", "女男", "合唱团", "合聲", "合声", "together":
		return "合"
	}
	return lo
}

// nameShaped:像个人名(或艺名):不超过 10 个字、没有数字和句末标点、拉丁字母的不超过三个词。
func nameShaped(label string) bool {
	rs := []rune(label)
	if len(rs) == 0 || len(rs) > 10 {
		return false
	}
	for _, r := range rs {
		if r >= '0' && r <= '9' || strings.ContainsRune("。，,.!?！？…", r) {
			return false
		}
	}
	return len(strings.Fields(label)) <= 3
}
