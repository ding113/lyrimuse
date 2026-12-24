// Package lyricsagg 是新的本地歌词聚合管线:不给来源打分,把各来源的候选对齐到同一条时间轴上,
// 按特性(逐句、逐字、译文、读音、背景人声、演唱者)各自按固定优先级取用,合成一份 TTML。
//
// 只放纯函数:不联网、不读写缓存,输入输出都是值,方便离线重跑、写测试。规格见
// docs/research/lyrics-rewrite/02-implementation-plan.md §1(TTML 契约)、§2(流水线)。
package lyricsagg

// PipelineVersion 是这套聚合规则的版本号,写进 TTML 的出处(lm:provenance pipeline=)。
// 规则改了就 +1,存量 TTML 按它判断要不要离线重合成。
//
// 2 = 2026-11-30 加了逐音节层(docs/research/lyrics-rewrite/21-syllable-layer.md):判哪份候选是逐音节来源,把它的词内切分
// 并进逐字层。3 = 同一天:括号写的背景人声(行内的、单独成行的)拆出来挂成背景人声(bgparen.go,06 章 §11);译文行数对不上的
// 按逗号拆 / 补空行、译文逗号换成空格(translation.go,06 章 §12)。4 = 同一天,管线 3 已经装到用户机器上之后:背景人声
// 按行从多个来源挑、相邻两行重复的去重(bgmerge.go,06 章 §13)。5 = 同一天,管线 4 装上之后:没标 x-bg 的括号一律当背景人声
// (逐字 TTML 来源也拆),挂不到上一行的整行括号行挂到离得近的那一行(06 章 §14)。6 = 同一天:合成规则本身没变,换的是喂给它
// 的候选 —— 检索的补查轮改成每首歌都尽量跑完(曲长未知时按这条录音补上曲长、按 ISRC 查这条录音在各曲库的署名、缺着的源一律
// 换问法再问),一轮补到新候选就重新合成、当场更新(docs/research/lyrics-rewrite/22-exhaustive-search.md)。升这一版是为了
// 存量条目在下次播到时按新的补查轮重搜一轮。7 = 2026-12-02:译文换了一套对行的办法(docs/research/lyrics-rewrite/
// 24-translation-alignment.md):副轨先挂到时间戳对得上的那一份行上(逐字行和逐行歌词的时间戳不是一份)、按时间单调挂(挂完
// 出入太乱的 —— 照另一版时间轴写的 —— 整条不用);译文按词(中日韩按字)把来源的原文跟基准的原文整首对一遍,按每一句落到
// 基准哪几行分(一句拆成几行时按逗号、中日文之间的空格拆;补空行改在来源自己的行上做、语气词行不补);行对齐不再把不相干的
// 邻行并进 2:1 / 1:2 配对,重复句的配对只在换到另一遍更对得上时才丢。引擎按条目上记的版本号,在播到时重新合成落后的条目
// (needsLyricsReaggregate),不扫库。8:(docs/research/lyrics-rewrite/25-recording-and-roles.md):别家写成背景人声、
// 正文基准写成主唱行的同一段人声不再挂两遍,它的逐字时间给主唱行用(bgmain.go);几家背景人声的去重不再只看相邻两行;正文基准
// 自报的曲长(曲长不知道时看专辑)说它是另一份录音时,按对得上的那几家的时间轴(recording.go);逐行来源的行尾带进来,被截短的最后一个字补到真正唱完的时刻(lineends.go)。
// 9(docs/research/lyrics-rewrite/26-second-voice.md):两个人同时各唱一句、另一位写在括号里的歌,拆成两行分两边(duet.go);填出来的
// 行尾、行内括号的行尾不再拿来补最后一个字;译文烘在正文里的那一家行首忽早忽晚时不当时间基准;版本限定词对不上的来源按
// 时间轴复核;标题卡认各家的署名写法。10(docs/research/lyrics-rewrite/28-call-and-response.md):中英混唱的歌比对时也繁转简;
// 正文基准写进括号、别家写成主唱的那一句,逐字取自那几家;只署一位歌手的一问一答也拆成两边;投影时一位数按英文读法比。
// 11:借用逐字时间时核对官方主唱行尾,跳过把和声、尾奏算进去或按错误时长均分的行(lineends.go)。
// 12:开头有演唱时间、恰好只唱歌名的句子不再当作标题卡删掉(clean.go)。
const PipelineVersion = 12

// Syllable 是一个计时单元:可能是一个字、一个音节或一个词,粒度跟来源走。时间是整曲绝对毫秒,End 不含。
type Syllable struct {
	Start int    `json:"start"`
	End   int    `json:"end"`
	Text  string `json:"text"`
}

// Vocal 是挂在某一行主唱下面的背景人声。
type Vocal struct {
	Start int        `json:"start"`
	End   int        `json:"end"`
	Text  string     `json:"text"`
	Syl   []Syllable `json:"syl,omitempty"`
	// Side:括号拆出来、没有逐字的背景人声,来源把它写在主句前面(VocalBefore)还是后面(VocalAfter);两边都有、看不出来的为空。
	// 找它的逐字时去主句那一边找(parentiming.go)。
	Side string `json:"side,omitempty"`
}

// Vocal.Side 的取值。
const (
	VocalBefore = "before"
	VocalAfter  = "after"
)

// Line 是候选里的一行主唱。Syl 为空表示这一行只有逐行时间;End 为 0 表示来源没给行尾。
type Line struct {
	Start int        `json:"start"`
	End   int        `json:"end,omitempty"`
	Text  string     `json:"text"`
	Syl   []Syllable `json:"syl,omitempty"`
	Agent string     `json:"agent,omitempty"`
	BG    *Vocal     `json:"bg,omitempty"`
}

// TimedText 是副轨(译文、读音)里的一行,时间是它所在候选自己的时间轴。Syl 只有逐音节音译才有。
type TimedText struct {
	Start int        `json:"start"`
	Text  string     `json:"text"`
	Syl   []Syllable `json:"syl,omitempty"`
	// Key 是 TTML 来源按 itunes:key 挂的行号("L3");有它时按它对行,不看时间。
	Key string `json:"key,omitempty"`
}

// TextTrack 是一条副轨。Auto 表示机器生成(Apple 的 automaticallyCreated、机翻)。
type TextTrack struct {
	Lang  string      `json:"lang,omitempty"`
	Auto  bool        `json:"auto,omitempty"`
	Lines []TimedText `json:"lines"`
	// Paren:正文里拆成背景人声的括号段(SplitParenBackground),在这条副轨里对应的文字,按括号里的原文查。背景人声不显示译文、读音;
	// 括号里其实是另一位歌手时(duet.go)给拆出来的那一行用。
	Paren map[string]string `json:"-"`
}

// Meta 是来源自报的元数据,只用来做时长过滤和取歌词作者,不参与选源。
type Meta struct {
	Title       string   `json:"title,omitempty"`
	Artist      string   `json:"artist,omitempty"`
	Album       string   `json:"album,omitempty"`
	DurationMs  int      `json:"duration_ms,omitempty"`
	ISRC        string   `json:"isrc,omitempty"`
	Songwriters []string `json:"songwriters,omitempty"`
	Language    string   `json:"language,omitempty"`
}

// Candidate 是一个来源给的一份歌词。
type Candidate struct {
	Source string      `json:"source"`
	Lines  []Line      `json:"lines"`
	Trans  []TextTrack `json:"trans,omitempty"`
	Roma   []TextTrack `json:"roma,omitempty"`
	Meta   Meta        `json:"meta,omitempty"`
	// Keys 与 Lines 一一对应,TTML 来源的 itunes:key;副轨按 key 挂行时用。其它来源为空。
	Keys []string `json:"keys,omitempty"`
	// Grid 是这个来源的逐行歌词(LRC 的行),只在 Lines 取自逐字歌词(YRC)、又带着副轨时才有:来源的译文、读音多半照逐行歌词
	// 的时间戳写(网易云的 tlyric 跟 lrc 一个时间戳,跟 yrc 的行首常差几百毫秒到两秒),副轨就先挂到时间戳对得上的那一份行上
	// (tracks.go 的 trackSource),译文再拿那一份行的原文去对基准(24-translation-alignment.md §3)。
	Grid []Line `json:"grid,omitempty"`
	// LooseLines:只有逐行时间、译文原来烘在正文里:原文行可能排在上一句译文收起来之后,不是开唱的时刻。拿有逐字的来源一比确实忽早忽晚时,
	// 不当时间基准(26-second-voice.md §5)。
	LooseLines bool `json:"loose_lines,omitempty"`
	// Questioned:引擎的版本闸对它有疑问(歌名、专辑名里的 Live、Remix 这类限定词跟本地对不上),值是剔除时记的原因。各家标注的习惯不同,
	// 整张现场专辑的歌名都不写 Live 是常事:时间轴跟没有疑问的来源逐行对得上就照常用(sameRecordingLines)。
	Questioned string `json:"questioned,omitempty"`
}

// Track 是本地正在放的这首:播放器报的元数据,外加播放器自家的歌词源(没有就空)。
type Track struct {
	Title        string `json:"title,omitempty"`
	Artist       string `json:"artist,omitempty"`
	Album        string `json:"album,omitempty"`
	DurationMs   int    `json:"duration_ms,omitempty"`
	PlayerSource string `json:"player_source,omitempty"`
	// Duet:署名里有两位以上的歌手(引擎按歌手栏、歌名里的 feat. 和各来源的署名判)。只有它为真才会把括号里的一句认成另一位歌手(duet.go)。
	Duet bool `json:"duet,omitempty"`
}

// Piece 是输出行里的一段:Timed 的写成 <span begin end>,其余(词间空格)写成文本节点。
type Piece struct {
	Text  string `json:"text"`
	Start int    `json:"start,omitempty"`
	End   int    `json:"end,omitempty"`
	Timed bool   `json:"timed,omitempty"`
}

// OutVocal 是输出里挂在主唱行下的背景人声。
type OutVocal struct {
	Start  int     `json:"start"`
	End    int     `json:"end"`
	Pieces []Piece `json:"pieces"`
}

// OutLine 是合成结果的一行。Pieces 拼起来就是整行正文;只有一个不计时的 Piece 时是逐行歌词。
type OutLine struct {
	Key    string    `json:"key"`
	Start  int       `json:"start"`
	End    int       `json:"end"`
	Agent  string    `json:"agent,omitempty"`
	Pieces []Piece   `json:"pieces"`
	BG     *OutVocal `json:"bg,omitempty"`
	// BGSource 是这一行背景人声取自哪个来源(背景人声按行挑,不同的行可以来自不同的来源,06 章 §13);没有背景人声为空。
	BGSource string `json:"bg_source,omitempty"`
	// SylSource 是这一行逐字时间的来源;逐行歌词为空。
	SylSource string `json:"syl_source,omitempty"`
	// SubwordSource 是这一行逐音节(词内再切开的那一级)取自哪个来源:跟 SylSource 同一家(它本身是逐音节来源),或者名次
	// 靠后、把词内切分并进来的那一家;并过音频的行是 "audio"。只在有字母文字多字母词的行上记;为空就是这一行只到词级。
	// 见 21-syllable-layer.md §4.3。
	SubwordSource  string  `json:"subword_source,omitempty"`
	Translation    string  `json:"translation,omitempty"`
	Translit       string  `json:"translit,omitempty"`
	TranslitPieces []Piece `json:"translit_pieces,omitempty"`
}

// Text 是整行正文。
func (l OutLine) Text() string {
	s := ""
	for _, p := range l.Pieces {
		s += p.Text
	}
	return s
}

// Timed 是不是这一行有逐字时间。
func (l OutLine) Timed() bool {
	for _, p := range l.Pieces {
		if p.Timed {
			return true
		}
	}
	return false
}

// Agent 是 TTML head 里声明的一位演唱者。Type 是 "person" 或 "group"(合唱)。
type Agent struct {
	ID   string `json:"id"`
	Type string `json:"type"`
}

// FeatureProv 记一项特性从哪个来源来。
type FeatureProv struct {
	Name       string  `json:"name"`
	Source     string  `json:"source,omitempty"`
	Lang       string  `json:"lang,omitempty"`
	Coverage   float64 `json:"coverage,omitempty"`
	Confidence float64 `json:"confidence,omitempty"`
	Note       string  `json:"note,omitempty"`
	// Others:这一项按行混用了几家时,Source(行数最多的那家)之外各家各取了几行,按行数从多到少。可选键,老版本 App
	// 不认识就跳过。现在只有背景人声填(06 章 §13)。
	Others []FeaturePart `json:"others,omitempty"`
}

// FeaturePart 是 FeatureProv.Others 的一项:某个来源在这一项里取了几行。
type FeaturePart struct {
	Source string `json:"source"`
	Lines  int    `json:"lines"`
}

// CandidateProv 记一个候选这一轮的结局:对上了(偏移、行匹配率、残差)、还是被剔除(原因)。
type CandidateProv struct {
	Source    string  `json:"source"`
	Status    string  `json:"status"` // text-base / aligned / rejected
	Reason    string  `json:"reason,omitempty"`
	OffsetMs  int     `json:"offset_ms,omitempty"`
	Blocks    int     `json:"blocks,omitempty"`
	LineMatch float64 `json:"line_match,omitempty"`
	Residual  int     `json:"residual_ms,omitempty"`
	Slope     float64 `json:"slope,omitempty"`
	Lines     int     `json:"lines"`
	Syllables bool    `json:"syllables,omitempty"`
	// Subword:这份候选整首判成逐音节来源(词被切成音节,21-syllable-layer.md §3.2)。可选键,老版本 App 不认识就跳过。
	Subword bool `json:"subword,omitempty"`
}

// Provenance 是整份结果的出处。
type Provenance struct {
	Pipeline   int             `json:"pipeline"`
	Generated  string          `json:"generated,omitempty"`
	TextSource string          `json:"text_source,omitempty"`
	TimeBase   string          `json:"time_base,omitempty"`
	Features   []FeatureProv   `json:"features,omitempty"`
	Candidates []CandidateProv `json:"candidates,omitempty"`
}

// Doc 是合成结果,WriteTTML 把它写成 TTML。
type Doc struct {
	Lang              string     `json:"lang,omitempty"`
	DurationMs        int        `json:"duration_ms,omitempty"`
	Agents            []Agent    `json:"agents,omitempty"`
	Lines             []OutLine  `json:"lines"`
	TranslationLang   string     `json:"translation_lang,omitempty"`
	TranslationSource string     `json:"translation_source,omitempty"`
	TranslationAuto   bool       `json:"translation_auto,omitempty"`
	TranslitLang      string     `json:"translit_lang,omitempty"`
	TranslitSource    string     `json:"translit_source,omitempty"`
	TranslitAuto      bool       `json:"translit_auto,omitempty"`
	Songwriters       []string   `json:"songwriters,omitempty"`
	Prov              Provenance `json:"provenance"`
	// Audio 是音频对齐的仲裁结果(只在传了 AudioTiming 时有)。
	Audio *AudioReport `json:"audio,omitempty"`
}
