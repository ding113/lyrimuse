package main

import (
	"context"
	"errors"
	"fmt"
	"math"
	"net/http"
	neturl "net/url"
	"strconv"
	"strings"
	"sync"
	"time"
)

// lrcmuxLyric 是 LRCMux(lrcmux.dev,MIT 开源的歌词聚合接口)这一路:服务端替我们问一圈公开歌词源(Deezer、酷狗、网易云、
// LRCLIB、YouTube Music、Genius……),挑一份最好的回来,带逐字(上游有时)或逐行,带 ISRC、时长、封面。不要账号、不要 key。
// 移植自 NotchMuse(Xiye88/NotchMuse,MIT)的 LRCMuxLyricsSource:同一个 /get 接口、同一套 JSON 形状;它那边要的是
// level=line&strict=true,这里要 level=word(拿不到逐字时服务端退到逐行 / 纯文本,strict 不开)。
//
// 定位是**低优先级的后备**:它回的就是那几家的词,而那几家这里大多已经直接问了。它的用处在直连问不到的时候 —— 当前网络连不上
// 国内源、或我们自己的适配器按名字没搜中而它搜中了。所以:
//   - 跟上游直取的那份正文对得上(lrcmuxDuplicatesDirect)的候选整个不要,不重复计票;对不上的留下,但跨源共识里算作上游那一家
//     (lyricCandidate.viaSource),不冒充独立印证。新聚合管线的优先级表里没有它,排在最后。
//   - 只在播放那一侧问(lyricSourceOnDemandOnly),而且只在首轮问:公共实例按 IP 限流(配置样例是每小时 45 次、一次最多 10 个),
//     429 带 Retry-After,走歌词源熔断;令牌桶见 hostRateFor。答过的(含 404「没有」)存 lrcmuxAnswerTTL,同一首不重问。
//   - 请求带写明 App 名和联系网址的 User-Agent(它的文档建议这样做)。
//
// 身份:按 ISRC 问的(lyricSourceISRC 有值时一起带上,服务端 ISRC 优先于歌名歌手)且它回的 ISRC 正是这一条时不过名称闸,
// 只过时长;否则歌名过 lyricTitleAccepted、歌手过 lyricSourceArtistMatches,跟别的源同一套口径。
type lrcmuxResult struct {
	lyrics, yrc                       string
	title, artist, album, cover, isrc string
	durationSecs                      float64
	// via:这份歌词在 LRCMux 那边来自哪个上游,换成本仓库的源名(lrcmuxUpstreamSource);认不出的是「lrcmux:<id>」。
	via string
	// plainOnly:lyrics 装的是没有时间戳的纯文本(上游只有纯文本),语义同 lrclibResult.plainOnly。
	plainOnly bool
}

const (
	lrcmuxAPIBase = "https://api.lrcmux.dev"
	// lrcmuxAnswerTTL:同一个请求地址的答复(拿到的、答了「没有」的)存多久。没问成的(429、5xx、网络)不存。
	lrcmuxAnswerTTL = 30 * time.Minute
	// lrcmuxAnswerMax:存的地址数上限,满了先丢过期的,还满就整份清掉。
	lrcmuxAnswerMax = 512
)

var (
	lrcmuxMu      sync.Mutex
	lrcmuxAnswers = map[string]lrcmuxAnswer{}
	lrcmuxNow     = time.Now
)

type lrcmuxAnswer struct {
	at time.Time
	r  lrcmuxResult
}

// lrcmuxStatusError:LRCMux 回了非 200。404(没有)、400(参数不合它的意,比如只有纯文本却要逐行格式)是答了「没有」;429 / 5xx 是没问成。
type lrcmuxStatusError int

func (e lrcmuxStatusError) Error() string { return fmt.Sprintf("status %d", int(e)) }

func lrcmuxAnsweredNone(err error) bool {
	var se lrcmuxStatusError
	return errors.As(err, &se) && (se == http.StatusNotFound || se == http.StatusBadRequest)
}

// lrcmuxUserAgent:写明 App 名和联系网址,同 megalobizUserAgent。
func lrcmuxUserAgent() string {
	return clientName + "/" + clientVersion + " (+https://github.com/Yudaotor/lyrimuse)"
}

// lrcmuxRequestURL 拼 /get 的地址。时长按整秒给,0 不给;ISRC、专辑空时不带。纯函数,便于单测。
func lrcmuxRequestURL(artist, title, album string, durationSecs float64, isrc string) string {
	q := neturl.Values{}
	q.Set("artist", artist)
	q.Set("title", title)
	if album != "" {
		q.Set("album", album)
	}
	if d := int(math.Round(durationSecs)); d > 0 {
		q.Set("duration", strconv.Itoa(d))
	}
	if isrc != "" {
		q.Set("isrc", isrc)
	}
	q.Set("level", "word")
	q.Set("format", "json")
	return lrcmuxAPIBase + "/get?" + q.Encode()
}

// lrcmuxResponse 是 /get?format=json 的应答(上游 internal/format/json.go 的 JSONResponse)。
type lrcmuxResponse struct {
	Track struct {
		Cover struct {
			Small  string `json:"small"`
			Medium string `json:"medium"`
			Big    string `json:"big"`
		} `json:"cover"`
		ISRC     string  `json:"isrc"`
		Title    string  `json:"title"`
		Artist   string  `json:"artist"`
		Album    string  `json:"album"`
		Duration float64 `json:"duration"`
	} `json:"track"`
	Meta struct {
		Source *struct {
			ID   string `json:"id"`
			Name string `json:"name"`
			URL  string `json:"url"`
		} `json:"source"`
		Level        string `json:"level"`
		Instrumental bool   `json:"instrumental"`
	} `json:"meta"`
	Lines []lrcmuxLine `json:"lines"`
}

type lrcmuxLine struct {
	Text  string       `json:"text"`
	Start *int64       `json:"start"`
	End   *int64       `json:"end"`
	Words []lrcmuxWord `json:"words"`
}

type lrcmuxWord struct {
	Text  string `json:"text"`
	Start int64  `json:"start"`
	End   int64  `json:"end"`
}

func lrcmuxLyric(ctx context.Context, artist, title, album string, durationSecs float64, isrc string) lrcmuxResult {
	if title == "" || (artist == "" && isrc == "") {
		return lrcmuxResult{}
	}
	u := lrcmuxRequestURL(artist, title, album, durationSecs, isrc)
	lrcmuxMu.Lock()
	if a, ok := lrcmuxAnswers[u]; ok && lrcmuxNow().Sub(a.at) < lrcmuxAnswerTTL {
		lrcmuxMu.Unlock()
		return a.r
	}
	lrcmuxMu.Unlock()
	var resp lrcmuxResponse
	err := lrcmuxGetJSON(ctx, u, &resp)
	if err != nil && !lrcmuxAnsweredNone(err) {
		return lrcmuxResult{}
	}
	var r lrcmuxResult
	if err == nil {
		r = lrcmuxResultFrom(resp, artist, title, durationSecs, isrc)
	}
	lrcmuxMu.Lock()
	defer lrcmuxMu.Unlock()
	now := lrcmuxNow()
	if len(lrcmuxAnswers) >= lrcmuxAnswerMax {
		for k, a := range lrcmuxAnswers {
			if now.Sub(a.at) >= lrcmuxAnswerTTL {
				delete(lrcmuxAnswers, k)
			}
		}
		if len(lrcmuxAnswers) >= lrcmuxAnswerMax {
			lrcmuxAnswers = map[string]lrcmuxAnswer{}
		}
	}
	lrcmuxAnswers[u] = lrcmuxAnswer{at: now, r: r}
	return r
}

func lrcmuxGetJSON(ctx context.Context, u string, out any) error {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, u, nil)
	if err != nil {
		return err
	}
	req.Header.Set("Accept", "application/json")
	req.Header.Set("User-Agent", lrcmuxUserAgent())
	resp, err := doHTTPTracked(lyricHTTPClient(lrcmuxHTTPTimeout), req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return lrcmuxStatusError(resp.StatusCode)
	}
	return decodeLyricSourceJSON(req, resp, lyricSourceResponseMaxBytes, out)
}

// lrcmuxResultFrom 把应答整理成结果:过身份闸,拼 LRC / YRC。过不了闸、没有正文的返回空结果。纯函数,便于单测。
func lrcmuxResultFrom(resp lrcmuxResponse, artist, title string, durationSecs float64, isrc string) lrcmuxResult {
	t := resp.Track
	byISRC := isrc != "" && strings.EqualFold(strings.TrimSpace(t.ISRC), isrc)
	if !byISRC && !(lyricTitleAccepted(t.Title, title) && lyricSourceArtistMatches(t.Artist, artist)) {
		return lrcmuxResult{}
	}
	if !sourceDurationFits(durationSecs, t.Duration) {
		return lrcmuxResult{}
	}
	r := lrcmuxResult{title: t.Title, artist: t.Artist, album: t.Album, isrc: strings.ToUpper(strings.TrimSpace(t.ISRC)),
		durationSecs: t.Duration, cover: lrcmuxCover(t.Cover.Big, t.Cover.Medium, t.Cover.Small)}
	if resp.Meta.Source != nil {
		r.via = lrcmuxUpstreamSource(resp.Meta.Source.ID)
	}
	switch strings.ToLower(resp.Meta.Level) {
	case "word", "line":
		r.lyrics = lrcmuxBuildLRC(resp.Lines)
		if !isTimedLRC(r.lyrics) {
			return lrcmuxResult{}
		}
		if strings.EqualFold(resp.Meta.Level, "word") {
			r.yrc = lrcmuxBuildYRC(resp.Lines)
		}
	case "none":
		r.lyrics = lrcmuxPlainText(resp.Lines)
		if strings.TrimSpace(r.lyrics) == "" {
			return lrcmuxResult{}
		}
		r.plainOnly = true
	default:
		return lrcmuxResult{}
	}
	return r
}

func lrcmuxCover(urls ...string) string {
	for _, u := range urls {
		if u = strings.TrimSpace(u); strings.HasPrefix(u, "https://") {
			return u
		}
	}
	return ""
}

// lrcmuxUpstreamSource 把 meta.source.id 换成本仓库的源名;认不出的写成「lrcmux:<id>」(跨源共识里自成一家)。纯函数。
func lrcmuxUpstreamSource(id string) string {
	id = strings.ToLower(strings.TrimSpace(id))
	switch id {
	case "":
		return ""
	case "deezer":
		return lyricSourceDeezer
	case "kugou":
		return lyricSourceKugou
	case "netease":
		return lyricSourceNetease
	case "lrclib":
		return lyricSourceLRCLIB
	case "qq", "qqmusic":
		return lyricSourceQQ
	case "ytmusic", "youtube", "youtubemusic":
		// YouTube Music 的歌词由 LyricFind 等几家供,这里的 lyricfind 源只收 LyricFind 那份;按同一家算,宁可少算一票独立印证。
		return lyricSourceLyricFind
	case "musixmatch", "spotify":
		return lyricSourceMusixmatch
	case "apple", "applemusic":
		return lyricSourceAppleMusic
	case "amll":
		return lyricSourceAMLL
	}
	return "lrcmux:" + id
}

// lrcmuxBuildLRC 把有时间的行拼成 LRC。空句写成只有时间戳的行(一段唱完、后面是间奏);时间倒退的行丢掉。纯函数。
func lrcmuxBuildLRC(lines []lrcmuxLine) string {
	var b strings.Builder
	last := int64(-1)
	for _, l := range lines {
		if l.Start == nil || *l.Start < 0 || *l.Start < last {
			continue
		}
		last = *l.Start
		b.WriteString(formatLRCStamp(int(*l.Start)) + strings.TrimSpace(l.Text) + "\n")
	}
	return b.String()
}

// lrcmuxBuildYRC 把带词的行拼成 YRC:「[行始,行长](词始,词长,0)词」,整曲绝对毫秒,词的起止用接口给的(上游自己的逐字时间,
// 跟 deezerBuildYRC 同一口径)。纯空白的词条并进前一个词,词自带的尾随空格原样留着(CJK 的词之间本来就没有空格)。
// 没有词的行(间奏、空句)跳过;行界包住全部词。纯函数,便于单测。
func lrcmuxBuildYRC(lines []lrcmuxLine) string {
	var b strings.Builder
	for _, l := range lines {
		var words []lrcmuxWord
		for _, w := range l.Words {
			if strings.TrimSpace(w.Text) == "" {
				if n := len(words); n > 0 {
					words[n-1].Text += w.Text
				}
				continue
			}
			if w.End < w.Start {
				w.End = w.Start
			}
			words = append(words, w)
		}
		if len(words) == 0 {
			continue
		}
		start, end := words[0].Start, words[len(words)-1].End
		if l.Start != nil && *l.Start < start {
			start = *l.Start
		}
		if l.End != nil && *l.End > end {
			end = *l.End
		}
		fmt.Fprintf(&b, "[%d,%d]", start, end-start)
		for _, w := range words {
			fmt.Fprintf(&b, "(%d,%d,0)%s", w.Start, w.End-w.Start, w.Text)
		}
		b.WriteByte('\n')
	}
	return b.String()
}

// lrcmuxPlainText:没有时间的那一档,一行一句,空句保留成空行(分段),首尾空行去掉。纯函数。
func lrcmuxPlainText(lines []lrcmuxLine) string {
	parts := make([]string, 0, len(lines))
	for _, l := range lines {
		parts = append(parts, strings.TrimSpace(l.Text))
	}
	return strings.TrimSpace(strings.Join(parts, "\n"))
}

// lrcmuxDirectLyrics:上游 source 这一轮直取的那份正文(还没有就空)。
func lrcmuxDirectLyrics(raw map[string]lyricSourceResult, source string) string {
	switch source {
	case "":
		return ""
	case lyricSourceNetease:
		return raw[lyricSourceNetease].ne.Lyrics
	case lyricSourceAMLL:
		return raw[lyricSourceAMLL].amll.lrc
	}
	return raw[source].lyr
}

// lrcmuxDuplicatesDirect:LRCMux 这份跟它上游那一家这一轮直取的正文对得上(跨源共识同一把尺子:lyricConsensusBody 归一后的
// 3-gram Jaccard 不低于 lyricConsensusSimThreshold)—— 同一份词,多一条候选只会重复计票。上游没直取到、或正文对不上(两边挑中的
// 不是同一版)时留着。
func lrcmuxDuplicatesDirect(raw map[string]lyricSourceResult, mux lyricSourceResult) bool {
	direct := lrcmuxDirectLyrics(raw, mux.via)
	if direct == "" || mux.lyr == "" {
		return false
	}
	a, b := lyricConsensusBody(direct), lyricConsensusBody(mux.lyr)
	if len([]rune(a)) < lyricConsensusMinBodyRunes || len([]rune(b)) < lyricConsensusMinBodyRunes {
		return a == b
	}
	return gramJaccard(lyricGram3Set(a), lyricGram3Set(b)) >= lyricConsensusSimThreshold
}
