package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"log"
	"math"
	"net/http"
	neturl "net/url"
	"os"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"
	"unicode/utf8"
)

// musixmatchLyric 是 Musixmatch 这一路:西方曲库覆盖最好的歌词库,逐行 + 词级逐字(richsync)+ 社区译文 + 社区罗马音。
// 用的是它移动客户端的非官方接口(没有官方文档,syncedlyrics、Lyricify Lyrics Helper 等大量开源项目都在用)。
// 这个源 09 章决策 370 下架过(连同缓存一起清掉),2026-11-29 按仓库主人的决定接回来:新聚合管线(lyricsagg)里排第二,
// 旧打分管线里只是众多源之一。下架前那一版的 token 落盘、单飞、反爬暂停、ISRC / 平台 ID 直取原样接回;按名字搜的
// track.search → track.subtitle.get → track.richsync.get 三段式、Clash 换节点、演唱者标注、800 档封面核验没有接回。
//
// 一首歌只发一次 macro.subtitles.get(musixmatchMacroGet):服务器在一次调用里依次跑 matcher.track.get、
// track.subtitles.get、track.lyrics.get,optional_calls 带上 track.richsync 时连逐字一起给 —— 匹配、逐行、逐字、纯文本
// 一次拿齐。有录音级身份(播放器给的 Spotify / Apple 曲目 ID、ISRC)时先按身份问,没成才按歌名 + 歌手 + 时长问(这时
// 一首歌最多两次)。社区译文(crowd.track.translations.get)和日文 / 韩文的社区罗马音打不进 macro,各另问一次:只在原文
// 不是目标语言时问译文,只在正文是日文 / 韩文时问罗马音。
//
// 对它客气:
//   - 匿名 usertoken 落盘(musixmatchTokenPath,数据目录),新鲜期 24 小时,常驻引擎和一次性子命令共用;换 token 单飞,
//     要不到之后冷却 5 分钟,期间退回上一个 token。
//   - 数据接口回 401 + hint=captcha(反爬拦下这个出口)时按源暂停(sourcebreaker.go「反爬拦截」,15 分钟起翻倍,存盘),
//     暂停期一个请求都不发;HTTP 429 / 5xx 走歌词源熔断(Retry-After)。token 失效(别的 401,如 hint=renew)当场丢掉重换。
//   - 令牌桶、在途上限、后台小时额度见 hostRateFor / lyricSourceInflightCaps / lyricSourceHourlyBudget。
//
// 用 apic-appmobile(mac-ios-v2.0)这组 host + app_id:apic-desktop(web-desktop-app-v1.0)的 token.get 稳定回
// 401 hint=captcha,换 token 只给全零的占位值,macro 答 200 却是诱饵数据。主机清单见 sourcefallback.go 的 musixmatchBases。
//
// 逐字:richsync 的每个词条是「行始 ts + 偏移 o」(秒),词的结束取下一个非空白词条的开始、最后一个取行末 te,空白词条
// 并进前一个词(richsyncToYRC)。同一套读法在 Lyricify Lyrics Helper(Apache-2.0)的 MusixmatchParser /
// Optimization.Musixmatch 里也是这样做的,两边对过。
const musixmatchAppID = "mac-ios-v2.0"

type musixmatchResult struct {
	lrc string
	yrc string // 归一化成 YRCParser 语法后的逐字数据(绝对毫秒),没有则空串
	// tr / trLang:社区译文(逐行 LRC,沿用原文时间戳)和它的语言(ISO 639-1),没有则空串。
	tr, trLang string
	// roma:社区罗马音(逐行 LRC),只给日文 / 韩文正文,见 musixmatchRomaLanguage。
	roma string
	// title/artist/album/cover/isrc:Musixmatch 曲库里匹配到的这一条的信息,给候选展示和聚合管线的元数据用。
	title, artist, album, cover, isrc string
	// durationSecs:这份逐行歌词对应的曲长(subtitle_length),没有时取曲目的 track_length;0 = 都没给。
	durationSecs float64
	// songwriters:「Writer(s): …」那一行拆出来的词曲作者。
	songwriters []string
	// plainOnly:lrc 装的是没有时间戳的纯文本(只有词、没人做时间轴),语义同 lrclibResult.plainOnly。
	plainOnly bool
	// instrumental:源明确说这首是纯音乐(matcher 那一行 instrumental=1,而且既没有字幕也没有词)。跟 lrc 互斥。
	instrumental bool
}

func (r musixmatchResult) empty() bool { return r.lrc == "" && !r.instrumental }

var (
	musixmatchMu    sync.Mutex
	musixmatchCache = map[string]musixmatchResult{}

	musixmatchTokenMu     sync.Mutex // 只保护下面几个值本身,不跨 I/O 持有
	musixmatchToken       string
	musixmatchTokenExpiry time.Time
	// musixmatchLastToken / musixmatchLastTokenAt:上一个拿到过的 token 和拿到的时刻,过了新鲜期也留着,token.get 被拒时
	// 退回它(musixmatchStaleToken),最多 musixmatchStaleTokenMaxAge。数据接口明确说它失效才丢(musixmatchRejectToken)。
	musixmatchLastToken   string
	musixmatchLastTokenAt time.Time
	// musixmatchFetchFailedAt:上次 token.get 没要到的时刻,musixmatchTokenFetchCooldown 内不再去要。
	musixmatchFetchFailedAt time.Time

	// musixmatchTokenFetchMu 是单飞锁:同一时刻只有一个 goroutine 真的去换 token(读磁盘 + 必要时发请求),其余排队等它
	// 做完再复查缓存。批量解析时很多首同时开搜,各自发一次 token.get 的话,反爬会把第一个之外的全按 captcha 拒掉。
	musixmatchTokenFetchMu sync.Mutex

	// musixmatchLastFailureReason:诊断用的只读旁路(同 ytmusicLastFailureReason),给设置页「测试」和搜索弹窗的
	// 「歌词源可用情况」用。存的是稳定代码(lyricsourcefailure.go)。
	musixmatchLastFailureMu     sync.Mutex
	musixmatchLastFailureReason string
)

// musixmatchAnySuccess:这个进程里数据接口(不含 token.get)答过一次 status_code 200。搜索弹窗据此不把早先记下的失败原因
// 报成「这一轮没给出候选」的原因(同 neteaseSawSuccessNow)。
var musixmatchAnySuccess atomic.Bool

func musixmatchSawSuccessNow() bool { return musixmatchAnySuccess.Load() }

func musixmatchSetLastFailureReason(reason string) {
	musixmatchLastFailureMu.Lock()
	musixmatchLastFailureReason = reason
	musixmatchLastFailureMu.Unlock()
}

// musixmatchLastFailureReasonNow:本进程最近一次识别出的具体失败原因,识别不出就是空串。
func musixmatchLastFailureReasonNow() string {
	musixmatchLastFailureMu.Lock()
	defer musixmatchLastFailureMu.Unlock()
	return musixmatchLastFailureReason
}

// musixmatchHeaderOf 取应答 message.header 的 status_code 和 hint,解不开是 0 和空串。
func musixmatchHeaderOf(body []byte) (status int, hint string) {
	var out struct {
		Message struct {
			Header struct {
				StatusCode int    `json:"status_code"`
				Hint       string `json:"hint"`
			} `json:"header"`
		} `json:"message"`
	}
	if json.Unmarshal(body, &out) != nil {
		return 0, ""
	}
	return out.Message.Header.StatusCode, out.Message.Header.Hint
}

// musixmatchBlockedByCaptcha:应答是反爬拦截(401 + hint=captcha)。这是这个出口被拦了,不是 token 的事:刚换的 token 照样被拒。
func musixmatchBlockedByCaptcha(body []byte) bool {
	status, hint := musixmatchHeaderOf(body)
	return status == 401 && hint == "captcha"
}

// musixmatchRejectsToken:应答是在说 token 失效(401 且不是 captcha,如 hint=renew)。
func musixmatchRejectsToken(body []byte) bool {
	status, hint := musixmatchHeaderOf(body)
	return status == 401 && hint != "captcha"
}

// errMusixmatchBlocked:被反爬拦着的那段时间里,musixmatchDoOnce 不发请求、直接返回它。
var errMusixmatchBlocked = errors.New("paused after being blocked by its anti-bot check")

// ---- 结果缓存 ----

// isrc:这次播放的这条录音的 ISRC(lyricSourceISRC),空串 = 只按名字问。trLang:要的译文语言(ISO 639-1)。
func musixmatchLyric(ctx context.Context, artist, title string, durationSecs float64, trLang, isrc string) musixmatchResult {
	if title == "" {
		return musixmatchResult{}
	}
	// 时长(取整秒)进键:同一条曲目按不同时长取回的是不同的时间轴(macro 的 f_subtitle_length 挑那一份)。
	// ISRC 和播放器给的 ID 也进键:首播那一拍还没有,不区分的话那次「按名字问」的结果会把后面每一次都挡住。
	key := artist + "|" + title + "|" + strconv.Itoa(int(math.Round(durationSecs))) + "|" + trLang + "|" + isrc + "|" +
		musixmatchPlaybackIDsFrom(ctx).cacheKey()
	musixmatchMu.Lock()
	if v, ok := musixmatchCache[key]; ok {
		musixmatchMu.Unlock()
		return v
	}
	musixmatchMu.Unlock()

	ctx, sub := withLyricSubFetch(ctx)
	r := musixmatchResolve(ctx, artist, title, durationSecs, trLang, isrc)
	// 只缓存完整的结果:逐字 / 译文 / 罗马音哪一个子请求没问成,这份结果就缺了那一块,见 lyricsubfetch.go。
	if !r.empty() && sub.complete(ctx) {
		musixmatchMu.Lock()
		if len(musixmatchCache) >= musixmatchCacheMax {
			musixmatchCache = map[string]musixmatchResult{}
		}
		musixmatchCache[key] = r
		musixmatchMu.Unlock()
	}
	return r
}

// musixmatchCacheMax:进程内结果缓存的条数上限,满了整份清掉(全量扫库时常驻进程能攒很多首)。
const musixmatchCacheMax = 2048

// musixmatchResolve 可换,只为单测;生产路径永远是 resolveMusixmatchLyric。
var musixmatchResolve = resolveMusixmatchLyric

func resolveMusixmatchLyric(ctx context.Context, artist, title string, durationSecs float64, trLang, isrc string) musixmatchResult {
	ids := musixmatchPlaybackIDsFrom(ctx)
	ids.isrc = isrc
	m, ok, rejected := musixmatchMacroByID(ctx, ids, durationSecs)
	if !ok {
		m, ok = musixmatchMacroByName(ctx, artist, title, durationSecs)
		// 按身份认出、却因为字幕曲长对不上没收下的那一条,按名字又找回来时照样不要。
		if ok && rejected != 0 && m.match.trackID == rejected {
			ok = false
		}
	}
	if !ok {
		return musixmatchResult{}
	}
	return musixmatchFinish(ctx, m, trLang)
}

// musixmatchFinish 在 macro 拿到的逐行 / 逐字之外补上译文与罗马音(这两样打不进 macro),整理成结果。
//
// 译文语言是中文、按 zh 取回空、而 macro 的译文可用状态里列了 zht 时,再按 zht 取一次繁体、转成简体:两个是各自独立的社区
// 译文,有的曲目只有繁体那份。
func musixmatchFinish(ctx context.Context, m musixmatchMacro, trLang string) musixmatchResult {
	if m.subFailed {
		noteLyricSubFetchFailure(ctx)
	}
	base := musixmatchResult{title: m.match.title, artist: m.match.artist, album: m.match.album, cover: m.match.cover,
		isrc: m.match.isrc, durationSecs: m.match.durationSecs, songwriters: m.songwriters}
	if m.subLength > 0 {
		base.durationSecs = m.subLength
	}
	switch {
	case m.lrc != "":
	case m.plain != "":
		// 只有词、没人做时间轴:交成纯文本(分数恒 -1,只在搜索弹窗里由用户采纳),不取译文、罗马音 —— 它们要贴回时间戳。
		base.lrc, base.plainOnly = m.plain, true
		return base
	case m.match.instrumental:
		base.instrumental = true
		return base
	default:
		return musixmatchResult{}
	}
	base.lrc, base.yrc = m.lrc, m.yrc
	var roma string
	var wg sync.WaitGroup
	if lang := musixmatchRomaLanguage(m.lrc); lang != "" {
		wg.Add(1)
		go func() {
			defer wg.Done()
			roma = musixmatchRomanizationLRC(ctx, m.match.trackID, m.lrc, lang)
		}()
	}
	var tr string
	if musixmatchWantsTranslation(m.lrcLang, m.lrc, trLang) {
		tr = musixmatchTranslationLRC(ctx, m.match.trackID, m.lrc, trLang)
		if tr == "" && musixmatchBaseLang(trLang) == "zh" && m.hasTranslation("zht") {
			if hant := musixmatchTranslationLRC(ctx, m.match.trackID, m.lrc, "zht"); hant != "" {
				tr = toSimplified(hant)
			}
		}
	}
	wg.Wait()
	base.roma = roma
	if tr != "" {
		base.tr, base.trLang = tr, trLang
	}
	return base
}

// musixmatchBaseLang:语言代码的主语言子标签,小写(zh-Hans → zh)。
func musixmatchBaseLang(s string) string {
	if i := strings.IndexAny(s, "-_"); i >= 0 {
		s = s[:i]
	}
	return strings.ToLower(strings.TrimSpace(s))
}

// musixmatchWantsTranslation:要不要为这份正文问一次社区译文。没设目标语言、原文就是目标语言(Musixmatch 标的
// subtitle_language,或者目标是中文而正文本来就是中文)时不问 —— 问回来也会被 usableValueAdd 判成不可用,白白多一个请求。
// 纯函数,便于单测。
func musixmatchWantsTranslation(lyricsLang, lrc, trLang string) bool {
	target := musixmatchBaseLang(trLang)
	if target == "" {
		return false
	}
	if l := musixmatchBaseLang(lyricsLang); l != "" && l == target {
		return false
	}
	if target == "zh" && cjkRatio(lrc) > 0.5 && kanaRatio(lrc) <= 0.05 {
		return false
	}
	return true
}

// musixmatchRomaLanguage 按正文的文字系统选社区罗马音的语言代码:日文 rj、韩文 rk;别的不问(中文拼音、别的文字本机生成)。
// 这两个代码走的是跟译文同一个 crowd.track.translations.get。注意 ro 是罗马尼亚语,不是罗马音。
func musixmatchRomaLanguage(lyrics string) string {
	switch romaScriptOf(lyrics) {
	case scriptKana:
		return "rj"
	case scriptHangul:
		return "rk"
	}
	return ""
}

// musixmatchRomanizationLRC 取社区罗马音,按行贴回 lrc 的时间戳。结果的主要文字不是拉丁字母时整份不要(社区条目偶有把
// 原文原样贴回来的)。
func musixmatchRomanizationLRC(ctx context.Context, trackID int64, lrc, lang string) string {
	roma := musixmatchTranslationLRC(ctx, trackID, lrc, lang)
	if roma == "" || dominantScript(lrcTimestampRe.ReplaceAllString(roma, "")) != scriptLatin {
		return ""
	}
	return roma
}

// ---- token ----

// musixmatchDoFetchToken 是「真的去换一个新 token」这一步。nil(默认)= 用 musixmatchFetchToken。声明成变量是给单测留的缝
// (验证单飞、冷却不碰网络)。不能直接写成 `= musixmatchFetchToken`:那会形成初始化环
// (musixmatchFetchToken → musixmatchDo → musixmatchEnsureToken → 这个变量)。
var musixmatchDoFetchToken func(ctx context.Context) string

// musixmatchCachedToken 只读当前内存里的 token,不碰磁盘 / 网络。
func musixmatchCachedToken() string {
	musixmatchTokenMu.Lock()
	defer musixmatchTokenMu.Unlock()
	if musixmatchToken != "" && time.Now().Before(musixmatchTokenExpiry) {
		return musixmatchToken
	}
	return ""
}

// musixmatchEnsureToken 返回一个可用的 usertoken:内存里新鲜的直接用,否则看磁盘,再不行才去 token.get(单飞)。
func musixmatchEnsureToken(ctx context.Context) string {
	if t := musixmatchCachedToken(); t != "" {
		return t
	}
	musixmatchTokenFetchMu.Lock()
	defer musixmatchTokenFetchMu.Unlock()
	// 排队这段时间里前一个持锁者可能已经换好了,拿到锁之后必须再查一遍。
	if t := musixmatchCachedToken(); t != "" {
		return t
	}
	if t := musixmatchLoadTokenFile(); t != "" {
		return t
	}
	stale := musixmatchStaleToken()
	if musixmatchInFetchCooldown() {
		return stale
	}
	var t string
	if musixmatchDoFetchToken != nil {
		t = musixmatchDoFetchToken(ctx)
	} else {
		t = musixmatchFetchToken(ctx, stale != "")
	}
	musixmatchTokenMu.Lock()
	if t != "" {
		musixmatchFetchFailedAt = time.Time{}
	} else if ctx.Err() == nil && !isBackgroundOutbound(ctx) {
		// 后台那一路要不到(多半是额度用完、出站闸拦下)不让前台跟着等:冷却只记前台的失败。
		musixmatchFetchFailedAt = time.Now().Round(0)
	}
	musixmatchTokenMu.Unlock()
	if t == "" && stale != "" {
		log.Printf("musixmatch: token.get refused; reusing the previous token")
		return stale
	}
	return t
}

const (
	// musixmatchTokenFreshFor:拿到的 token 按这么久算新鲜。匿名 usertoken 实际能用一天以上,而 token.get 是最容易被按 IP
	// 限流的一步;真失效了由数据接口的非 captcha 401 当场丢掉重换。必须短于 musixmatchStaleTokenMaxAge。
	musixmatchTokenFreshFor = 24 * time.Hour
	// musixmatchStaleTokenMaxAge:要不到新 token 时,上一个 token 最多再用多久(按拿到的时刻算)。
	musixmatchStaleTokenMaxAge = 7 * 24 * time.Hour
	// musixmatchTokenFetchCooldown:token.get 没要到之后,隔多久再去要。被拒之后每首歌都再要一遍只会被拦得更久。
	musixmatchTokenFetchCooldown = 5 * time.Minute
)

// musixmatchStaleToken 返回上一个拿到过的 token(不看新鲜期);没有、太旧或已被拒返回空。
func musixmatchStaleToken() string {
	musixmatchTokenMu.Lock()
	defer musixmatchTokenMu.Unlock()
	if musixmatchLastToken == "" || time.Since(musixmatchLastTokenAt) >= musixmatchStaleTokenMaxAge {
		return ""
	}
	return musixmatchLastToken
}

func musixmatchInFetchCooldown() bool {
	musixmatchTokenMu.Lock()
	defer musixmatchTokenMu.Unlock()
	return !musixmatchFetchFailedAt.IsZero() && time.Since(musixmatchFetchFailedAt) < musixmatchTokenFetchCooldown
}

// musixmatchRejectToken:数据接口说这个 token 失效了,内存和磁盘里的都丢掉。
func musixmatchRejectToken(token string) {
	musixmatchTokenMu.Lock()
	dropped := false
	if musixmatchToken == token {
		musixmatchToken, musixmatchTokenExpiry = "", time.Time{}
		dropped = true
	}
	if musixmatchLastToken == token {
		musixmatchLastToken, musixmatchLastTokenAt = "", time.Time{}
		dropped = true
	}
	musixmatchTokenMu.Unlock()
	if path := musixmatchTokenPath(); path != "" {
		if raw, err := os.ReadFile(path); err == nil {
			var f musixmatchTokenFile
			if json.Unmarshal(raw, &f) == nil && f.Token == token {
				noteFileErr("remove", path, os.Remove(path))
			}
		} else {
			noteFileErr("read", path, err)
		}
	}
	if dropped {
		log.Printf("musixmatch: token rejected by the API; dropping it")
	}
}

// musixmatchTokenPath 是 token 的磁盘缓存位置(数据目录里的缓存文件)。落盘之后常驻引擎和一次性子命令(手动搜索、设置页
// 测试)共用同一个 token,新鲜期内不管起多少个进程都只换一次。
func musixmatchTokenPath() string {
	if cacheDir() == "" {
		return ""
	}
	return cacheFilePath(clientName + "-musixmatch-token.json")
}

type musixmatchTokenFile struct {
	Token     string `json:"token"`
	Expiry    int64  `json:"expiry"`
	FetchedAt int64  `json:"fetched_at,omitempty"`
}

func musixmatchLoadTokenFile() string {
	path := musixmatchTokenPath()
	if path == "" {
		return ""
	}
	raw, err := os.ReadFile(path)
	if err != nil {
		noteFileErr("read", path, err)
		return ""
	}
	var f musixmatchTokenFile
	if json.Unmarshal(raw, &f) != nil || f.Token == "" || musixmatchPlaceholderToken(f.Token) {
		return ""
	}
	fetchedAt := time.Unix(f.FetchedAt, 0)
	if f.FetchedAt == 0 {
		fetchedAt = time.Unix(f.Expiry, 0).Add(-musixmatchTokenFreshFor)
	}
	musixmatchTokenMu.Lock()
	defer musixmatchTokenMu.Unlock()
	// 过了有效期也记成「上一个」:token.get 被拒时还能退回它,见 musixmatchStaleToken。
	if fetchedAt.After(musixmatchLastTokenAt) {
		musixmatchLastToken, musixmatchLastTokenAt = f.Token, fetchedAt
	}
	if time.Now().Unix() >= f.Expiry {
		return ""
	}
	musixmatchToken = f.Token
	musixmatchTokenExpiry = time.Unix(f.Expiry, 0)
	return f.Token
}

func musixmatchSaveTokenFile(token string, fetchedAt, expiry time.Time) {
	path := musixmatchTokenPath()
	if path == "" {
		return
	}
	raw, err := json.Marshal(musixmatchTokenFile{Token: token, Expiry: expiry.Unix(), FetchedAt: fetchedAt.Unix()})
	if err != nil {
		return
	}
	// 先写临时文件再 rename:两个进程同时刷新 token 时不会读到半份内容。
	_ = writeFileAtomic(path, raw)
}

// musixmatchFetchToken 请求一个新 token。被拒(401)不在这里退避重试:记下原因,交给 musixmatchEnsureToken 的冷却;
// 手里也没有旧 token 可退(haveStale 为假)时,这个出口多半整个被拦了,按源暂停(noteBlocked)。
func musixmatchFetchToken(ctx context.Context, haveStale bool) string {
	body, err := musixmatchDo(ctx, "token.get", neturl.Values{"user_language": {"en"}})
	if err != nil {
		return ""
	}
	var out struct {
		Message struct {
			Header struct {
				StatusCode int    `json:"status_code"`
				Hint       string `json:"hint"`
			} `json:"header"`
			Body struct {
				UserToken string `json:"user_token"`
			} `json:"body"`
		} `json:"message"`
	}
	if json.Unmarshal(body, &out) != nil {
		return ""
	}
	if out.Message.Header.StatusCode == 401 {
		musixmatchSetLastFailureReason(lyricFailureReasonMusixmatchRateLimited)
		if out.Message.Header.Hint == "captcha" && !haveStale {
			sharedLyricSourceBreaker().noteBlocked(lyricSourceMusixmatch)
		}
		return ""
	}
	token := out.Message.Body.UserToken
	if token == "" || musixmatchPlaceholderToken(token) {
		return ""
	}
	now := time.Now()
	expiry := now.Add(musixmatchTokenFreshFor)
	musixmatchTokenMu.Lock()
	musixmatchToken, musixmatchTokenExpiry = token, expiry
	musixmatchLastToken, musixmatchLastTokenAt = token, now
	musixmatchTokenMu.Unlock()
	musixmatchSaveTokenFile(token, now, expiry)
	return token
}

// musixmatchPlaceholderToken:token.get 答了 200、给的却是占位值(客户端标识被封时回 `UpgradeOnlyUpgradeOnly…`,或者整串都是
// 同一个字符)。当成没拿到:不缓存、不写盘、不当「上一个」留着。
func musixmatchPlaceholderToken(t string) bool {
	if strings.Contains(strings.ToLower(t), "upgradeonly") {
		return true
	}
	for i := 1; i < len(t); i++ {
		if t[i] != t[0] {
			return false
		}
	}
	return true
}

// ---- 请求 ----

// musixmatchDo 发一次请求(musixmatchDoOnce),再按应答头处理数据接口的结果:正经答了 200 撤掉暂停、清掉失败原因;被反爬
// 拦下(401 + captcha)按源暂停。token.get 不在此列(见 musixmatchFetchToken)。
func musixmatchDo(ctx context.Context, action string, params neturl.Values) ([]byte, error) {
	body, err := musixmatchDoOnce(ctx, action, params)
	if err != nil || action == "token.get" {
		return body, err
	}
	status, _ := musixmatchHeaderOf(body)
	switch {
	case status == 200:
		musixmatchAnySuccess.Store(true)
		// 答上来了就撤掉早先记下的失败原因:常驻进程里它别无清除之处,留着会让别名重查一直跳过这个源。
		musixmatchSetLastFailureReason("")
		sharedLyricSourceBreaker().clearBlocked(lyricSourceMusixmatch)
	case musixmatchBlockedByCaptcha(body):
		musixmatchSetLastFailureReason(lyricFailureReasonMusixmatchRateLimited)
		sharedLyricSourceBreaker().noteBlocked(lyricSourceMusixmatch)
	}
	return body, nil
}

// musixmatchDoOnce 发一次带统一身份参数(app_id / usertoken / t)的请求。token.get 不带 usertoken。
// 主机按 musixmatchHostOrder 的顺序试:这台没问成(传输失败、非 200、不是 Musixmatch 的应答格式)才换下一台,答了就停 ——
// 包括答 404、答 captcha。被反爬拦着的这段时间一个请求都不发,token.get 也不发。
func musixmatchDoOnce(ctx context.Context, action string, params neturl.Values) ([]byte, error) {
	if left, blocked := sharedLyricSourceBreaker().blockedFor(lyricSourceMusixmatch); blocked {
		return nil, fmt.Errorf("musixmatch %s: %w, %s left", action, errMusixmatchBlocked, left.Round(time.Second))
	}
	var usedToken string
	if action != "token.get" {
		token := musixmatchEnsureToken(ctx)
		if token == "" {
			return nil, fmt.Errorf("musixmatch %s: no user token", action)
		}
		params.Set("usertoken", token)
		usedToken = token
	}
	params.Set("app_id", musixmatchAppID)
	// 防缓存参数取到秒:取毫秒的话同一首歌并发的几个请求 URL 几乎总不一样,同 URL 合并(httpcoalesce.go)合并不了。
	params.Set("t", strconv.FormatInt(time.Now().Unix(), 10))
	query := params.Encode()
	order := musixmatchHostOrder()
	var firstErr error
	for i, base := range order {
		body, err := musixmatchDoAt(ctx, base, action, query)
		if err == nil {
			if i > 0 {
				musixmatchNoteHostAnswered(base)
				log.Printf("musixmatch: %s did not answer (%v); %s did", musixmatchBaseHost(order[0]), musixmatchLogCause(firstErr), musixmatchBaseHost(base))
			}
			if usedToken != "" && musixmatchRejectsToken(body) {
				musixmatchRejectToken(usedToken)
			}
			return body, nil
		}
		if firstErr == nil {
			firstErr = err
		}
		if !musixmatchHostFailed(ctx, err) {
			return nil, err
		}
	}
	return nil, firstErr
}

// musixmatchDoAt 向一台主机发这次请求。没问成(传输失败、HTTP 非 200、读不完、答的不是 Musixmatch 的应答格式)返回错误。
func musixmatchDoAt(ctx context.Context, base, action, query string) ([]byte, error) {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, base+action+"?"+query, nil)
	if err != nil {
		return nil, err
	}
	req.Header.Set("User-Agent", "Mozilla/5.0")
	req.Header.Set("Accept", "application/json")
	resp, err := doHTTPTracked(lyricHTTPClient(musixmatchHTTPTimeout), req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("musixmatch %s: status %d", action, resp.StatusCode)
	}
	// 空应答体按这个接口被拒记一次(lyricsourcebody.go)。
	body, err := readLyricSourceBody(req, resp, lyricSourceResponseMaxBytes)
	if err != nil {
		return nil, err
	}
	// 业务结果(查无、限流、token 失效)都在 HTTP 200 的 message.header.status_code 里;解不出这个字段的 200(维护页、网关错误页)
	// 是这台主机没答上来。被反爬拦下不在这里记接口被拒:那由 musixmatchDo 按源暂停,接口熔断再叠一层只会把暂停拉得更乱。
	if status, _ := musixmatchHeaderOf(body); status == 0 {
		reportEndpointRejected(req.URL)
		return nil, fmt.Errorf("musixmatch %s: response is not a musixmatch envelope", action)
	}
	reportEndpointAccepted(req.URL)
	return body, nil
}

// musixmatchHostFailed:这次没问成该不该换下一台主机。调用方取消 / 到期、被本地出站闸拦下(hostguard.go)都不换 —— 前者问哪台
// 都一样,后者换主机等于绕过本地限速。
func musixmatchHostFailed(ctx context.Context, err error) bool {
	return ctx.Err() == nil && !errors.Is(err, errHostGuarded)
}

// musixmatchPreferBackupFor:主用没问成、备用答上来之后,这么久里先问备用(到期再从主用试起)。只在进程内存里。
const musixmatchPreferBackupFor = 30 * time.Minute

var (
	musixmatchHostMu      sync.Mutex
	musixmatchPreferBase  string
	musixmatchPreferUntil time.Time
)

// musixmatchHostOrder 返回这次请求依次要试的主机。
func musixmatchHostOrder() []string {
	bases := musixmatchBases
	musixmatchHostMu.Lock()
	prefer := ""
	if time.Now().Before(musixmatchPreferUntil) && slices.Contains(bases, musixmatchPreferBase) {
		prefer = musixmatchPreferBase
	}
	musixmatchHostMu.Unlock()
	if prefer == "" {
		return bases
	}
	order := []string{prefer}
	for _, b := range bases {
		if b != prefer {
			order = append(order, b)
		}
	}
	return order
}

// musixmatchNoteHostAnswered:排在前面的没问成,base 答上来了。base 是主用时撤掉偏好。
func musixmatchNoteHostAnswered(base string) {
	musixmatchHostMu.Lock()
	defer musixmatchHostMu.Unlock()
	if len(musixmatchBases) > 0 && base == musixmatchBases[0] {
		musixmatchPreferBase, musixmatchPreferUntil = "", time.Time{}
		return
	}
	musixmatchPreferBase, musixmatchPreferUntil = base, time.Now().Add(musixmatchPreferBackupFor)
}

// musixmatchLogCause 给日志用:*url.Error 只取下层错误 —— 它的 Error() 带完整请求 URL,URL 里有 usertoken。
func musixmatchLogCause(err error) error {
	var ue *neturl.Error
	if errors.As(err, &ue) {
		return ue.Err
	}
	return err
}

func musixmatchBaseHost(base string) string {
	if u, err := neturl.Parse(base); err == nil && u.Host != "" {
		return u.Host
	}
	return base
}

// ---- macro.subtitles.get ----

// musixmatchTrackMatch 是 matcher.track.get 认出的那一条。
type musixmatchTrackMatch struct {
	trackID                           int64
	title, artist, album, cover, isrc string
	durationSecs                      float64 // track_length,0 = 没给
	hasRichsync                       bool
	instrumental                      bool // instrumental=1 且既没有字幕也没有词
}

// musixmatchTrackRow 是 matcher.track.get 应答里用得上的曲目字段。
type musixmatchTrackRow struct {
	TrackID              int64  `json:"track_id"`
	TrackName            string `json:"track_name"`
	ArtistName           string `json:"artist_name"`
	AlbumName            string `json:"album_name"`
	AlbumCoverart500x500 string `json:"album_coverart_500x500"`
	AlbumCoverart800x800 string `json:"album_coverart_800x800"`
	TrackISRC            string `json:"track_isrc"`
	TrackLength          int    `json:"track_length"`
	HasSubtitles         int    `json:"has_subtitles"`
	HasLyrics            int    `json:"has_lyrics"`
	HasRichsync          int    `json:"has_richsync"`
	Instrumental         int    `json:"instrumental"`
}

// musixmatchMacro 是一次 macro.subtitles.get 里用得上的部分。
type musixmatchMacro struct {
	match musixmatchTrackMatch
	lrc   string // 逐行 LRC;受限(restricted)或不是真同步的留空
	// lrcLang:Musixmatch 给这份词标的语言(subtitle_language / lyrics_language),ISO 639-1,可空。
	lrcLang string
	yrc     string // 逐字,已转成 YRC
	// plain:没有逐行时 track.lyrics.get 那份没有时间戳的正文(清洗过),受限 / 纯音乐时为空。
	plain string
	// subLength:这份逐行歌词对应的曲长(秒)。matcher 回的 track_length 有时是 0,这个字段有值。
	subLength float64
	// trTo:有社区译文的语言(Musixmatch 的三字母代码,如 zht)。只当「有」的证据用:这份列表不全,不能拿「没列」当「没有」。
	trTo []string
	// subFailed:逐字这一块服务器说没问成(不是 404),整份结果不该缓存,见 lyricsubfetch.go。
	subFailed bool
	// songwriters:「Writer(s): …」那一行拆出来的词曲作者。
	songwriters []string
}

// musixmatchMacroGet 发一次 macro.subtitles.get。请求本身没成、matcher 没认出曲目都返回 ok=false。
func musixmatchMacroGet(ctx context.Context, params neturl.Values) (musixmatchMacro, bool) {
	params.Set("namespace", "lyrics_richsynched")
	params.Set("subtitle_format", "lrc")
	params.Set("optional_calls", "track.richsync")
	params.Set("part", "track_lyrics_translation_status")
	params.Set("format", "json")
	body, err := musixmatchDo(ctx, "macro.subtitles.get", params)
	if err != nil {
		return musixmatchMacro{}, false
	}
	return parseMusixmatchMacro(body)
}

// parseMusixmatchMacro 解析 macro.subtitles.get 的应答。纯函数,便于单测。
func parseMusixmatchMacro(body []byte) (musixmatchMacro, bool) {
	var out struct {
		Message struct {
			Body struct {
				MacroCalls map[string]json.RawMessage `json:"macro_calls"`
			} `json:"body"`
		} `json:"message"`
	}
	if json.Unmarshal(body, &out) != nil {
		return musixmatchMacro{}, false
	}
	call := func(name string, v any) int {
		var w struct {
			Message struct {
				Header struct {
					StatusCode int `json:"status_code"`
				} `json:"header"`
				Body json.RawMessage `json:"body"`
			} `json:"message"`
		}
		raw, ok := out.Message.Body.MacroCalls[name]
		if !ok || json.Unmarshal(raw, &w) != nil {
			return 0
		}
		if w.Message.Header.StatusCode == 200 {
			_ = json.Unmarshal(w.Message.Body, v)
		}
		return w.Message.Header.StatusCode
	}
	var matched struct {
		Track struct {
			musixmatchTrackRow
			TranslationStatus []struct {
				To string `json:"to"`
			} `json:"track_lyrics_translation_status"`
		} `json:"track"`
	}
	if call("matcher.track.get", &matched) != 200 || matched.Track.TrackID == 0 {
		return musixmatchMacro{}, false
	}
	row := matched.Track.musixmatchTrackRow
	m := musixmatchMacro{match: musixmatchTrackMatch{
		trackID: row.TrackID, title: row.TrackName, artist: row.ArtistName, album: row.AlbumName,
		cover: musixmatchLargestCover(row), isrc: strings.ToUpper(strings.TrimSpace(row.TrackISRC)),
		durationSecs: float64(row.TrackLength), hasRichsync: row.HasRichsync == 1,
		instrumental: row.Instrumental == 1 && row.HasSubtitles != 1 && row.HasLyrics != 1,
	}}
	for _, s := range matched.Track.TranslationStatus {
		if s.To != "" {
			m.trTo = append(m.trTo, s.To)
		}
	}
	var subs struct {
		SubtitleList []struct {
			Subtitle struct {
				Body       string  `json:"subtitle_body"`
				Length     float64 `json:"subtitle_length"`
				Language   string  `json:"subtitle_language"`
				Restricted int     `json:"restricted"`
				Copyright  string  `json:"lyrics_copyright"`
			} `json:"subtitle"`
		} `json:"subtitle_list"`
	}
	if call("track.subtitles.get", &subs) == 200 && len(subs.SubtitleList) > 0 {
		s := subs.SubtitleList[0].Subtitle
		if s.Restricted == 0 && isTimedLRC(s.Body) {
			m.lrc, m.subLength, m.lrcLang = s.Body, s.Length, s.Language
		}
		m.songwriters = musixmatchWriters(s.Copyright)
	}
	var lyr struct {
		Lyrics struct {
			Body         string `json:"lyrics_body"`
			Language     string `json:"lyrics_language"`
			Restricted   int    `json:"restricted"`
			Instrumental int    `json:"instrumental"`
			Copyright    string `json:"lyrics_copyright"`
		} `json:"lyrics"`
	}
	if call("track.lyrics.get", &lyr) == 200 {
		l := lyr.Lyrics
		if m.lrcLang == "" {
			m.lrcLang = l.Language
		}
		if len(m.songwriters) == 0 {
			m.songwriters = musixmatchWriters(l.Copyright)
		}
		if m.lrc == "" && l.Restricted == 0 && l.Instrumental == 0 {
			plain := sanitizeMusixmatchPlainLyrics(l.Body)
			// 万一这份回了带时间戳的内容:按正常的逐行收,别降级成要用户手点的纯文本。
			if isTimedLRC(plain) {
				m.lrc = plain
			} else {
				m.plain = plain
			}
		}
	}
	var rs struct {
		Richsync struct {
			Body string `json:"richsync_body"`
		} `json:"richsync"`
	}
	switch code := call("track.richsync.get", &rs); {
	case code == 200:
		m.yrc = musixmatchRichsyncBodyToYRC(rs.Richsync.Body)
	case musixmatchSubStatusFailed(code) && m.match.hasRichsync:
		m.subFailed = true
	}
	return m, true
}

// musixmatchSubStatusFailed:子请求应答里的 status_code 是不是「没问成」。200 是拿到了,404 是这首没有这一块,其余(401 限流 /
// 验证码、5xx,macro 里压根没有这一块时的 0)都算没问成。
func musixmatchSubStatusFailed(code int) bool {
	return code != 200 && code != 404
}

var (
	// musixmatchWritersRe:lyrics_copyright 里「Writer(s): A, B」那一行。
	musixmatchWritersRe = regexp.MustCompile(`(?im)^\s*writer\(s\)\s*:\s*(.+?)\s*$`)
	// musixmatchWriterSepRe:那一行里几位作者之间的分隔。
	musixmatchWriterSepRe = regexp.MustCompile(`\s*(?:,|/|&|、)\s*`)
)

// musixmatchWriters 从 lyrics_copyright 里拆出词曲作者,按逗号 / 斜杠 / 「&」分开,去重保序。没有这一行时为 nil。纯函数。
func musixmatchWriters(copyright string) []string {
	m := musixmatchWritersRe.FindStringSubmatch(copyright)
	if m == nil {
		return nil
	}
	var out []string
	for _, part := range musixmatchWriterSepRe.Split(m[1], -1) {
		if p := strings.TrimSpace(part); p != "" && !slices.Contains(out, p) {
			out = append(out, p)
		}
	}
	return out
}

// musixmatchIDDurationFits:按 ID 认出来的曲目,时长差在 3 秒或 2% 以内(取大)才算同一条录音。比 sourceDurationFits 的 25%
// 紧得多:ID 这条不过名称闸,时长是唯一挡得住「ID 本身错了」的证据。本地时长未知不放行。
func musixmatchIDDurationFits(localSecs, sourceSecs float64) bool {
	if localSecs <= 0 || sourceSecs <= 0 {
		return false
	}
	return math.Abs(localSecs-sourceSecs) <= math.Max(3, 0.02*localSecs)
}

// musixmatchMacroByID 按录音级身份取:Spotify 曲目 ID、Apple 目录 ID、ISRC,有哪个用哪个(Spotify 在前:缓存里的 Apple ID 可能
// 是按歌名在 iTunes 搜出来的)。不过名称闸 —— Musixmatch 对不少日文 / 韩文歌只登记罗马字写法,名称对不上是常态;但字幕曲长必须
// 对得很紧(musixmatchIDDurationFits)。一个都没有就不发请求。
//
// rejected:认出了曲目、但它的字幕曲长跟本地时长对不上而没收下时,那条曲目的 id;别的情况为 0。
func musixmatchMacroByID(ctx context.Context, ids musixmatchTrackIDs, durationSecs float64) (m musixmatchMacro, ok bool, rejected int64) {
	p := neturl.Values{}
	switch {
	case ids.spotifyTrackID != "":
		p.Set("track_spotify_id", ids.spotifyTrackID)
	case ids.appleCatalogID != "":
		p.Set("track_itunes_id", ids.appleCatalogID)
	case ids.isrc != "":
		p.Set("track_isrc", ids.isrc)
	default:
		return musixmatchMacro{}, false, 0
	}
	m, ok = musixmatchMacroGet(ctx, p)
	if !ok || m.lrc == "" {
		return musixmatchMacro{}, false, 0
	}
	if !musixmatchIDDurationFits(durationSecs, m.subLength) {
		if durationSecs > 0 && m.subLength > 0 {
			rejected = m.match.trackID
		}
		return musixmatchMacro{}, false, rejected
	}
	return m, true, 0
}

// musixmatchMacroByName 按歌名 + 歌手 + 时长取(服务器按时长挑逐行歌词的版本),返回的曲目过名称闸(musixmatchNameAccepted)
// 和 sourceDurationFits。
func musixmatchMacroByName(ctx context.Context, artist, title string, durationSecs float64) (musixmatchMacro, bool) {
	p := neturl.Values{"q_track": {title}, "q_artist": {artist}}
	if durationSecs > 0 {
		d := strconv.Itoa(int(math.Round(durationSecs)))
		p.Set("q_duration", d)
		p.Set("f_subtitle_length", d)
	}
	m, ok := musixmatchMacroGet(ctx, p)
	if !ok || !musixmatchNameAccepted(m.match, artist, title) {
		return musixmatchMacro{}, false
	}
	dur := m.subLength
	if dur <= 0 {
		dur = m.match.durationSecs
	}
	if !sourceDurationFits(durationSecs, dur) {
		return musixmatchMacro{}, false
	}
	return m, true
}

// musixmatchNameAccepted:按名字认出的这一条过不过名称闸 —— 歌名过 lyricTitleAccepted、歌手过 lyricSourceArtistMatches,
// 跟别的源同一套采纳口径。
func musixmatchNameAccepted(m musixmatchTrackMatch, artist, title string) bool {
	return lyricTitleAccepted(m.title, title) && lyricSourceArtistMatches(m.artist, artist)
}

// hasTranslation:译文可用状态里列了这个语言。只用来决定要不要多发一次请求,见 trTo 的注释。
func (m musixmatchMacro) hasTranslation(lang string) bool {
	return slices.ContainsFunc(m.trTo, func(to string) bool { return strings.EqualFold(to, lang) })
}

// musixmatchLargestCover:封面取最大的一档(800 字段常为空,那就用 500 的)。
func musixmatchLargestCover(r musixmatchTrackRow) string {
	if u := strings.TrimSpace(r.AlbumCoverart800x800); u != "" {
		return u
	}
	return strings.TrimSpace(r.AlbumCoverart500x500)
}

// sanitizeMusixmatchPlainLyrics 清洗 track.lyrics.get 的正文:去掉万一出现的商用免责水印(整行星号的围栏、
// 「not for commercial use」那句、它后面的一切)和末尾单独一行的追踪号 `(1409…)`。纯函数,便于单测。
func sanitizeMusixmatchPlainLyrics(s string) string {
	lines := strings.Split(strings.ReplaceAll(s, "\r\n", "\n"), "\n")
	kept := make([]string, 0, len(lines))
	for _, ln := range lines {
		if musixmatchNoticeLine(ln) {
			break
		}
		kept = append(kept, ln)
	}
	for len(kept) > 0 {
		last := strings.TrimSpace(kept[len(kept)-1])
		if last == "" || musixmatchTrackingNumberLine(last) {
			kept = kept[:len(kept)-1]
			continue
		}
		break
	}
	return strings.TrimSpace(strings.Join(kept, "\n"))
}

func musixmatchNoticeLine(line string) bool {
	t := strings.TrimSpace(line)
	if t == "" {
		return false
	}
	if strings.Count(t, "*") >= 3 && strings.Trim(t, "*") == "" {
		return true
	}
	return strings.Contains(strings.ToLower(t), "not for commercial use")
}

// musixmatchTrackingNumberLine:形如 `(1409618012345)` 的纯数字追踪号行(至少 6 位,不吃掉 `(2)`、`(x3)` 这类标注)。
func musixmatchTrackingNumberLine(t string) bool {
	if !strings.HasPrefix(t, "(") || !strings.HasSuffix(t, ")") {
		return false
	}
	inner := t[1 : len(t)-1]
	if len(inner) < 6 {
		return false
	}
	for _, r := range inner {
		if r < '0' || r > '9' {
			return false
		}
	}
	return true
}

// ---- 逐字(richsync)----

type musixmatchRichsyncWord struct {
	C string  `json:"c"` // 词文本(空白也是独立词条)
	O float64 `json:"o"` // 相对所在行行始的偏移,秒
}

type musixmatchRichsyncLine struct {
	Ts float64                  `json:"ts"` // 行始,绝对秒
	Te float64                  `json:"te"` // 行末,绝对秒
	L  []musixmatchRichsyncWord `json:"l"`
}

// musixmatchRichsyncBodyToYRC 把 richsync_body(一段 JSON 字符串)转成 YRC;空的、解不开的、只有行级时间的
// (musixmatchRichsyncIsLineLevel)返回空串。
func musixmatchRichsyncBodyToYRC(raw string) string {
	if raw == "" {
		return ""
	}
	var lines []musixmatchRichsyncLine
	if json.Unmarshal([]byte(raw), &lines) != nil || len(lines) == 0 {
		return ""
	}
	if musixmatchRichsyncIsLineLevel(lines) {
		return ""
	}
	return richsyncToYRC(lines)
}

// musixmatchRichsyncIsLineLevel:这份 richsync 其实只有行级时间 —— 八成以上有字的行整句只算一个「词」(一个非空白元素、文字
// 至少 4 个字)。中文 / 日文歌常见这种形状,转成 YRC 就是一行一个词、填色整行一起走,却照样拿逐字那一项加分。不到 5 行有字的
// 不判;「至少 4 个字」挡的是英文里本来就只有一个词的短行(「Yeah」「Oh-oh」)。纯函数。
func musixmatchRichsyncIsLineLevel(lines []musixmatchRichsyncLine) bool {
	withText, wholeLine := 0, 0
	for _, l := range lines {
		words, runes := 0, 0
		for _, w := range l.L {
			if t := strings.TrimSpace(w.C); t != "" {
				words++
				runes += utf8.RuneCountInString(t)
			}
		}
		if words == 0 {
			continue
		}
		withText++
		if words == 1 && runes >= 4 {
			wholeLine++
		}
	}
	return withText >= 5 && float64(wholeLine) > 0.8*float64(withText)
}

// richsyncToYRC 把 richsync 的行 / 词时间(ts + o,秒)转成 YRCParser 语法「[行始ms,行长ms](词始ms,词长ms,0)词」,时间是
// 整曲绝对毫秒。行末用 te;词长按「到下一个非空白词条开始」反推(richsync 不直接给词长),最后一个词到行末。
//
// 空白词条不独立成词:richsync 把空格作为独立计时条目,而空格常占走前一个词的大部分演唱时长(短词实测只剩二十来 ms),按
// 「到下一个条目」反推会把短词掏空、填色瞬间走完。所以空白并进前一个词的尾部;行首就是空白的给下一个词当前缀。没有词条的行
// (间奏)只写行头。纯函数,便于单测。
func richsyncToYRC(lines []musixmatchRichsyncLine) string {
	var b strings.Builder
	for _, ln := range lines {
		lineStartMs := int64(math.Round(ln.Ts * 1000))
		lineEndMs := int64(math.Round(ln.Te * 1000))
		if lineEndMs < lineStartMs {
			lineEndMs = lineStartMs
		}
		type mergedWord struct {
			startMs int64
			text    string
		}
		words := make([]mergedWord, 0, len(ln.L))
		prefix := ""
		for _, w := range ln.L {
			if strings.TrimSpace(w.C) == "" {
				if n := len(words); n > 0 {
					words[n-1].text += w.C
				} else {
					prefix += w.C
				}
				continue
			}
			words = append(words, mergedWord{lineStartMs + int64(math.Round(w.O*1000)), prefix + w.C})
			prefix = ""
		}
		fmt.Fprintf(&b, "[%d,%d]", lineStartMs, lineEndMs-lineStartMs)
		for j, w := range words {
			wordEndMs := lineEndMs
			if j+1 < len(words) {
				wordEndMs = words[j+1].startMs
			}
			if wordEndMs < w.startMs {
				wordEndMs = w.startMs
			}
			fmt.Fprintf(&b, "(%d,%d,0)%s", w.startMs, wordEndMs-w.startMs, w.text)
		}
		b.WriteByte('\n')
	}
	return b.String()
}

// ---- 社区译文 / 罗马音 ----

type musixmatchTranslationItem struct {
	Translation struct {
		SubtitleMatchedLine string `json:"subtitle_matched_line"`
		Matched             string `json:"matched_line"`
		Description         string `json:"description"`
	} `json:"translation"`
}

var musixmatchLRCLineRe = regexp.MustCompile(`^(\[\d{1,2}:\d{2}[.:]\d{1,3}\])(.*)$`)

// musixmatchTranslationLRC 取该 track_id 的社区翻译(crowd.track.translations.get),目标语言 lang(ISO 639-1 两位代码,或
// rj / rk / zht 这类 Musixmatch 自己的代码),按行贴回原文的时间戳。lang 为空时不发请求。
func musixmatchTranslationLRC(ctx context.Context, trackID int64, originalLRC, lang string) string {
	if lang == "" || trackID == 0 {
		return ""
	}
	body, err := musixmatchDo(ctx, "crowd.track.translations.get", neturl.Values{
		"track_id":               {strconv.FormatInt(trackID, 10)},
		"subtitle_format":        {"lrc"},
		"translation_fields_set": {"minimal"},
		"selected_language":      {lang},
	})
	if err != nil {
		noteLyricSubFetchFailure(ctx)
		return ""
	}
	return parseMusixmatchTranslations(ctx, body, originalLRC)
}

// parseMusixmatchTranslations 把 crowd.track.translations.get 的应答贴成一份跟原文时间轴对齐的 LRC。没问成(401 / 5xx)记一次
// 子请求失败;404、空列表是这首没有。原文是中文时它的「中文译文」常常只是繁简转写,见 dropScriptVariantLines。
func parseMusixmatchTranslations(ctx context.Context, body []byte, originalLRC string) string {
	// body 在出错 / 没有译文时是空字符串或空数组而不是对象(`"body":""`),先只认 header,body 是对象时再解。
	var out struct {
		Message struct {
			Header struct {
				StatusCode int `json:"status_code"`
			} `json:"header"`
			Body json.RawMessage `json:"body"`
		} `json:"message"`
	}
	if json.Unmarshal(body, &out) != nil {
		noteLyricSubFetchFailure(ctx)
		return ""
	}
	if code := out.Message.Header.StatusCode; code != 0 && musixmatchSubStatusFailed(code) {
		noteLyricSubFetchFailure(ctx)
		return ""
	}
	var list struct {
		TranslationsList []musixmatchTranslationItem `json:"translations_list"`
	}
	if raw := bytes.TrimSpace(out.Message.Body); len(raw) > 0 && raw[0] == '{' {
		if json.Unmarshal(raw, &list) != nil {
			noteLyricSubFetchFailure(ctx)
			return ""
		}
	}
	if len(list.TranslationsList) == 0 {
		return ""
	}
	tr := dropScriptVariantLines(originalLRC, buildTranslatedLRC(originalLRC, list.TranslationsList))
	if !isTimedLRC(tr) {
		return ""
	}
	return tr
}

// buildTranslatedLRC 把「原文行 → 译文」逐条映射,拼成一份沿用原文时间戳的 LRC。外层按原文的时间顺序遍历:重复的副歌每次出现
// 各自去找能对上的译文,输出天然按时间升序。翻译覆盖不全(有些行没有社区翻译)是正常情况,缺的行不补。
func buildTranslatedLRC(originalLRC string, items []musixmatchTranslationItem) string {
	var b strings.Builder
	for _, l := range strings.Split(strings.ReplaceAll(originalLRC, "\r\n", "\n"), "\n") {
		m := musixmatchLRCLineRe.FindStringSubmatch(strings.TrimSpace(l))
		if m == nil {
			continue
		}
		text := strings.TrimSpace(m[2])
		if text == "" {
			continue
		}
		if tr := musixmatchTranslationFor(text, items); tr != "" {
			b.WriteString(m[1])
			b.WriteString(tr)
			b.WriteByte('\n')
		}
	}
	return b.String()
}

// musixmatchSubstringMatchMinRatio:子串匹配时短的一方至少要有长的一方多长(按字数)。太短的子串(「Oh」对「Oh my god」)
// 说明不了是同一句。
const musixmatchSubstringMatchMinRatio = 0.6

// musixmatchTranslationFor 给原文一行挑译文:先找逐字相等的那条;没有才退到子串匹配,取长度最接近的一条,且短的一方不短于长的
// 一方的 musixmatchSubstringMatchMinRatio。
func musixmatchTranslationFor(text string, items []musixmatchTranslationItem) string {
	best, bestRatio := "", 0.0
	for _, item := range items {
		matched := strings.TrimSpace(item.Translation.SubtitleMatchedLine)
		if matched == "" {
			matched = strings.TrimSpace(item.Translation.Matched)
		}
		tr := strings.TrimSpace(item.Translation.Description)
		if matched == "" || tr == "" {
			continue
		}
		if matched == text {
			return tr
		}
		if !strings.Contains(text, matched) && !strings.Contains(matched, text) {
			continue
		}
		a, b := utf8.RuneCountInString(text), utf8.RuneCountInString(matched)
		ratio := float64(min(a, b)) / float64(max(a, b))
		if ratio >= musixmatchSubstringMatchMinRatio && ratio > bestRatio {
			best, bestRatio = tr, ratio
		}
	}
	return best
}

// ---- 录音级身份经 ctx 传进来 ----

// musixmatchTrackIDs:这次播放的这条录音在各平台上的身份。都可能为空。
type musixmatchTrackIDs struct {
	appleCatalogID, spotifyTrackID, isrc string
}

func (ids musixmatchTrackIDs) cacheKey() string {
	return ids.appleCatalogID + "|" + ids.spotifyTrackID + "|" + ids.isrc
}

type musixmatchPlaybackIDsKey struct{}

// withMusixmatchPlaybackIDs 挂上这首歌的 Apple 目录 ID / Spotify 曲目 ID(来源见 musixmatchTrackIDsFor)。
func withMusixmatchPlaybackIDs(ctx context.Context, appleCatalogID, spotifyTrackID string) context.Context {
	if appleCatalogID == "" && spotifyTrackID == "" {
		return ctx
	}
	return context.WithValue(ctx, musixmatchPlaybackIDsKey{}, musixmatchTrackIDs{appleCatalogID: appleCatalogID, spotifyTrackID: spotifyTrackID})
}

func musixmatchPlaybackIDsFrom(ctx context.Context) musixmatchTrackIDs {
	ids, _ := ctx.Value(musixmatchPlaybackIDsKey{}).(musixmatchTrackIDs)
	return ids
}

// musixmatchTrackIDsFor:这一拍播放器给的 ID 优先(platformtrackid.go,只对正在播的那首有),都没有再取缓存条目里存的
// (musixmatchCachedTrackIDs),所以补空扫描与手动搜索同样用得上。
func musixmatchTrackIDsFor(ctx context.Context, artist, title, album string) (appleCatalogID, spotifyTrackID string) {
	if a, s := playbackTrackIDsForRound(ctx, artist, title, album); a != "" || s != "" {
		return a, s
	}
	return musixmatchCachedTrackIDs(artist, title, album)
}

// musixmatchCachedTrackIDs:缓存条目里存着的身份 —— SpotifyTrackID 是 Spotify 客户端放这首时记下的(录音级),AppleURL 里的目录
// ID 可能是按歌名在 iTunes 搜出来的(不是播放器给的,靠 musixmatchIDDurationFits 兜住)。精确 key 查不到再按宽松 key 找
// (canonicalEnrichKey)。会取 enrichMu,调用方必须在锁外。
func musixmatchCachedTrackIDs(artist, title, album string) (appleCatalogID, spotifyTrackID string) {
	key := enrichKey(artist, title, album)
	enrichMu.Lock()
	e, ok := enrichCache[key]
	if !ok {
		if k, found := canonicalEnrichKey(key); found {
			e, ok = enrichCache[k], true
		}
	}
	enrichMu.Unlock()
	if !ok {
		return "", ""
	}
	return appleCatalogIDFromURL(e.AppleURL), e.SpotifyTrackID
}
