package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"log"
	"log/slog"
	"math"
	"os"
	"slices"
	"sort"
	"strings"
	"sync"
	"time"
)

// 播放器报的是 Apple Music 给的英文译名时找原名(06 章 §15)。
//
// Apple Music 给一部分中文(还有日文、韩文)歌登记了英文译名:美区默认就按这一份显示,中文区的 Music.app 界面是英文时也显示它
// (像单测里合成的「Glass Lighthouse」之于「玻璃灯塔」)。本地标签跟着这么写,而网易云、QQ、酷狗、酷我、咪咕、汽水收的是原名,拿译名一条都搜不到。
// 原有的几路救法都够不到:别名轮只换歌手;标题反查里网易云那两路(专辑曲目表、歌手泛搜)只凭时长猜,区服遍历按专辑名定位
// (专辑名同样是译名,中文区按它搜不到,美区还会撞上别人同名的单曲),按歌词搜要先有歌词。
//
// 原名在 Apple 自己的曲库里就有:按本地的歌手 + 歌名在 Apple Music 曲库里找到这一条(去掉括号部分后歌名逐字对上、歌手对上、
// 时长差 appleStorefrontCrossScriptToleranceSecs 以内,pickLocalizedAppleSong),再拿它的曲目 id 到中文区(cn 简体、tw / hk
// 繁体)、日区、韩区问一次 —— 同一个 id 在那边叫原名。那边没上架这个 id 时按这条录音的 ISRC 问(同一份录音在那边可能挂在
// 另一个 id 下),都没有再按 ISRC 问 Deezer。只认去掉括号部分之后换了一套文字的(crossScriptBase)。
//
// 什么时候问(对 Apple、对歌词源都要温和):
//   - 标题反查轮最先走这一路(titleReverseLocalized):本地歌名只有拉丁字母、有这首是中日韩文歌的迹象(localizedTitleHints);
//     迹象只有「账号在中日韩的商店」「歌名像拼音」这种弱的时,还要首轮一个能用的候选都没有。查到了只多问一轮(按原名,各源
//     身份与时长闸照旧),网易云那两路、区服遍历、按歌词搜都不再跑;
//   - 首轮之前(localizedOriginalPreRound):学习表 / 条目上记着这首的原名(上次按原名配上过),或者同一歌手别的歌按原名配上过
//     (这时先查这一首的原名),直接按原名整个重入一次,不再拿译名白问一轮全源。
//
// Apple 那几次请求串行、一首最多 localizedLookupMaxRequests 次,只要 developer token(不碰用户的 Apple Music 令牌)。结论这个
// 进程里按「歌手|歌名|专辑」记住;按原名配上了(那一轮有能用的候选)才记进学习表(lyrimuse-localized-titles.json,派生数据,
// 丢了重查)和条目(lyrics_original_title / lyrics_original_artist,歌词管理显示「按原名「…」匹配」);每个请求都答了、确实
// 没有别的写法的也记进学习表,localizedNegativeRecheck 之内不再问。用户手动改过的歌词不动(各写入口的手动闸照旧);手动搜索时
// 用户把歌名改成了原文(带汉字),这一路不走。

const (
	// localizedLookupMaxRequests:找一首的原名最多发几次 Apple / Deezer 请求(搜索、按 id、按 ISRC 都算;各区的语言表每个进程
	// 每个区只问一次,不算)。常见的是一次搜索加一次按 id(两次)。
	localizedLookupMaxRequests = 7
	// localizedMaxStorefronts:按 id / ISRC 最多问几个区。localizedMaxSearches:在曲库里找这一条最多搜几次。
	localizedMaxStorefronts = 3
	localizedMaxSearches    = 3
	// localizedNegativeRecheck:「查过了,没有别的写法」的结论多久之后再问一次(曲库会补译名、补上架)。
	localizedNegativeRecheck = 30 * 24 * time.Hour
	localizedMemoMax         = 1024
	localizedTitlesMax       = 4096
	localizedTitlesVersion   = 1
)

// 原名是从哪儿查到的(localizedOriginal.Via)。
const (
	localizedViaAppleID    = "apple-id"
	localizedViaAppleISRC  = "apple-isrc"
	localizedViaDeezerISRC = "deezer-isrc"
)

// localizedOriginal:这首在 Apple 曲库里的原名。Title 为空 = 查过了、没有别的写法(只出现在学习表的否定结论里)。
type localizedOriginal struct {
	Title string `json:"title,omitempty"`
	// Artist:原名那边的署名,跟本地写法一样(normLoose)时为空。
	Artist string `json:"artist,omitempty"`
	// ISRC:这条录音的 ISRC(Apple 曲库那一条报的,或调用方给的),按原名那一轮挂在 ctx 上给能按 ISRC 直取的源。
	ISRC string `json:"isrc,omitempty"`
	Via  string `json:"via,omitempty"`
	// At:记进学习表的时刻(Unix 秒)。
	At int64 `json:"at,omitempty"`
}

type localizedMemoEntry struct {
	orig  localizedOriginal
	found bool
}

var (
	localizedMu sync.Mutex
	// localizedMemo:这个进程里查过的结论,键 localizedMemoKey。查到了的、每个请求都答了的查空才记。
	localizedMemo = map[string]localizedMemoEntry{}
	// localizedTitles:学习表,键 localizedSongKey。Title 非空是按原名配上过的,空的是查过、没有别的写法。
	localizedTitles       = map[string]localizedOriginal{}
	localizedTitlesPath   string // 空 = 只用内存(单测、一次性子命令没读它时)
	localizedTitlesDirty  bool
	localizedTitlesSaveMu sync.Mutex
)

// localizedAppleFetch:联网找原名那一段(fetchLocalizedOriginal)。complete:每个请求都答了(查空的结论才可信)。单测换成假的。
var localizedAppleFetch = fetchLocalizedOriginal

// localizedUserStorefront:用户 Apple Music 账号所在区,没连账号时为空。单测换成假的。
var localizedUserStorefront = func() string {
	_, sf := applemusicLoadUserToken()
	return sf
}

func localizedMemoKey(artist, title, album string) string {
	return normLoose(artist) + "|" + normLoose(title) + "|" + normLoose(album)
}

// localizedSongKey:学习表的键。按歌手 + 歌名,不带专辑:单曲、专辑里的同一首是同一个原名。
func localizedSongKey(artist, title string) string {
	return normLoose(cleanMediaTag(artist)) + "|" + normLoose(cleanMediaTag(title))
}

// localizedTitleShape:本地歌名去掉括号部分之后只有拉丁字母(数字、标点不算)。
func localizedTitleShape(title string) bool {
	return latinOnlyLetters(stripParens(cleanMediaTag(title)))
}

// ---- 查 ----

// lookupLocalizedOriginal:这首(本地歌名是 Apple 的英文译名)的原名。先看这个进程里的结论、学习表,再联网查
// (localizedAppleFetch)。本地歌名不只有拉丁字母、时长不知道或太短(同名短曲最容易撞,见 appleTitleSearchMinDurationSecs)
// 时不查。isrcHint:手上已有的这条录音的 ISRC(播放器给的、缓存里核对过的),没有为空。
func lookupLocalizedOriginal(ctx context.Context, artist, title, album string, durationSecs float64, isrcHint string) (localizedOriginal, bool) {
	if durationSecs < appleTitleSearchMinDurationSecs || !localizedTitleShape(title) {
		return localizedOriginal{}, false
	}
	key := localizedMemoKey(artist, title, album)
	// 「没有别的写法」是在不知道这条录音的 ISRC 时得出的(o.ISRC 为空:曲库里没认出这一条、调用方也没给),这一次手上却有 ISRC:
	// 那个结论不算数 —— 按 ISRC 问的那几步当时没走。带着 ISRC 重查一次(22-exhaustive-search.md §2)。
	hasHint := normalizeISRC(isrcHint) != ""
	stale := func(o localizedOriginal, found bool) bool { return !found && o.ISRC == "" && hasHint }
	localizedMu.Lock()
	m, ok := localizedMemo[key]
	localizedMu.Unlock()
	if ok && !stale(m.orig, m.found) {
		return m.orig, m.found
	}
	if o, checked := learnedLocalizedTitle(artist, title); checked && !stale(o, o.Title != "") {
		rememberLocalized(key, o, o.Title != "")
		return o, o.Title != ""
	}
	o, complete := localizedAppleFetch(ctx, artist, title, album, durationSecs, isrcHint)
	found := o.Title != ""
	switch {
	case found:
		log.Printf("lyrics: %q - %q is Apple's localized title; original %q by %q (%s)", artist, title, o.Title, o.Artist, o.Via)
	case complete && o.ISRC != "":
		log.Printf("lyrics: %q - %q has no other-script title in Apple's catalog", artist, title)
		noteLocalizedNegative(artist, title, o.ISRC)
	case complete:
		// 没认出这一条、也没有 ISRC:只在这个进程里记着(不带 ISRC 的调用不再问),不进学习表 —— 下一次手上有 ISRC 时还要再查。
		log.Printf("lyrics: %q - %q has no other-script title in Apple's catalog (recording not identified; not remembered across runs)", artist, title)
	}
	if found || complete {
		rememberLocalized(key, o, found)
	}
	return o, found
}

func rememberLocalized(key string, o localizedOriginal, found bool) {
	localizedMu.Lock()
	defer localizedMu.Unlock()
	if _, exists := localizedMemo[key]; !exists && len(localizedMemo) >= localizedMemoMax {
		localizedMemo = map[string]localizedMemoEntry{}
	}
	localizedMemo[key] = localizedMemoEntry{orig: o, found: found}
}

// knownLocalizedOriginal:不联网就知道的原名 —— 这个进程里查到过、学习表里记着、条目上记着(lyrics_original_title)。
func knownLocalizedOriginal(artist, title, album string) (localizedOriginal, bool) {
	localizedMu.Lock()
	m, ok := localizedMemo[localizedMemoKey(artist, title, album)]
	localizedMu.Unlock()
	if ok && m.found {
		return m.orig, true
	}
	if o, checked := learnedLocalizedTitle(artist, title); checked && o.Title != "" {
		return o, true
	}
	// 条目只按 key 直接找(新旧两种 key),不走宽松匹配(canonicalEnrichKey 撞不上时要扫全表,而这里每一轮首轮之前都要过一遍)。
	enrichMu.Lock()
	e, ok := enrichCache[enrichKey(artist, title, album)]
	if !ok {
		e, ok = enrichCache[legacyEnrichKey(artist, title, album)]
	}
	enrichMu.Unlock()
	if ok && strings.TrimSpace(e.LyricsOriginalTitle) != "" {
		return localizedOriginal{Title: strings.TrimSpace(e.LyricsOriginalTitle), Artist: strings.TrimSpace(e.LyricsOriginalArtist)}, true
	}
	return localizedOriginal{}, false
}

// learnedLocalizedTitle:学习表里这首的结论。checked:有结论 —— 原名(Title 非空),或者还没过期的「没有别的写法」。
func learnedLocalizedTitle(artist, title string) (localizedOriginal, bool) {
	localizedMu.Lock()
	o, ok := localizedTitles[localizedSongKey(artist, title)]
	localizedMu.Unlock()
	if !ok {
		return localizedOriginal{}, false
	}
	if o.Title == "" && time.Since(time.Unix(o.At, 0)) > localizedNegativeRecheck {
		return localizedOriginal{}, false
	}
	return o, true
}

// learnedLocalizedArtist:这位歌手名下有没有别的歌按原名配上过(学习表)。有的话这一首多半也是译名,首轮之前先查原名。
func learnedLocalizedArtist(artist, title string) bool {
	a := normLoose(cleanMediaTag(artist))
	if a == "" {
		return false
	}
	self := localizedSongKey(artist, title)
	localizedMu.Lock()
	defer localizedMu.Unlock()
	for k, o := range localizedTitles {
		if o.Title != "" && k != self && strings.HasPrefix(k, a+"|") {
			return true
		}
	}
	return false
}

// ---- 联网那一段 ----

// localizedLookup:一次联网查找的请求额度和「发出去的请求都答了没有」(complete)。额度用完、搜够次数是有意停下,不算没查全;
// 只有请求没问成(网络、限流、令牌)才算。
type localizedLookup struct {
	ctx      context.Context
	budget   int
	complete bool
}

// spend:再发一次请求;额度用完时返回 false。
func (l *localizedLookup) spend() bool {
	if l.budget <= 0 {
		return false
	}
	l.budget--
	return true
}

// fetchLocalizedOriginal:联网查原名(见文件头注)。先在 Apple Music 曲库里找本地标签说的这一条(findAppleSong);
// 找到了按它的 audioLocale 定问哪几个区(没报语种时按标签里的文字猜),按曲目 id 问,那个区没上架这个 id 时按 ISRC 问;
// 都没有再按 ISRC 问 Deezer。没找到这一条、手上又有 ISRC 时直接走按 ISRC 那几步。
func fetchLocalizedOriginal(ctx context.Context, artist, title, album string, durationSecs float64, isrcHint string) (localizedOriginal, bool) {
	l := &localizedLookup{ctx: ctx, budget: localizedLookupMaxRequests, complete: true}
	devToken := applemusicEnsureDeveloperToken(ctx)
	if devToken == "" {
		return localizedOriginal{}, false
	}
	song, searched, matched := l.findAppleSong(artist, title, album, durationSecs, devToken)
	isrc := normalizeISRC(isrcHint)
	if matched {
		if c := normalizeISRC(song.Attributes.Isrc); c != "" {
			isrc = c
		}
	}
	if !matched && isrc == "" {
		return localizedOriginal{}, l.complete
	}
	locale := ""
	if matched {
		locale = song.Attributes.AudioLocale
	}
	targets := localizedTargetStorefronts(locale, artist, album, searched, matched)
	if len(targets) == 0 {
		// 曲库说这首唱的是英文、没有人声这类:不是换了文字的那种,不再问。
		return localizedOriginal{ISRC: isrc}, l.complete
	}
	for _, sf := range targets {
		available := false
		if matched && l.spend() {
			songs, ok := appleCatalogSongsByID(ctx, sf, []string{song.ID})
			if !ok {
				l.complete = false
				continue
			}
			if s, has := songs[song.ID]; has {
				available = true
				if crossScriptBase(title, s.title) && localizedDurationFits(durationSecs, s.durationSecs) {
					return localizedOriginal{Title: strings.TrimSpace(s.title), Artist: localizedArtistIfDifferent(artist, s.artist),
						ISRC: firstNonEmptyString(normalizeISRC(s.isrc), isrc), Via: localizedViaAppleID}, true
				}
			}
		}
		if available || isrc == "" || !l.spend() {
			continue
		}
		rec, answered := appleMusicRecordingByISRCAnswered(ctx, isrc, sf, durationSecs)
		if !answered {
			l.complete = false
			continue
		}
		if rec.title != "" && crossScriptBase(title, rec.title) {
			return localizedOriginal{Title: rec.title, Artist: localizedArtistIfDifferent(artist, rec.artist), ISRC: isrc, Via: localizedViaAppleISRC}, true
		}
	}
	// Deezer 是最后一道:它没问成时不算没查全(appleMusicRecordingByISRCAnswered 那几步才是主证据,它们都答了还没有别的写法,
	// Deezer 多半也没有)。
	if isrc != "" && l.spend() {
		if t, ok := deezerTrackByISRC(ctx, isrc); ok && crossScriptBase(title, t.Title) && localizedDurationFits(durationSecs, float64(t.Duration)) {
			return localizedOriginal{Title: strings.TrimSpace(t.Title), Artist: localizedArtistIfDifferent(artist, t.Artist.Name), ISRC: isrc, Via: localizedViaDeezerISRC}, true
		}
	}
	return localizedOriginal{ISRC: isrc}, l.complete
}

// findAppleSong:在 Apple Music 曲库里找本地标签说的这一条,最多搜 localizedMaxSearches 次,依次:用户所在区(没连账号时美区)
// 按默认语言搜「歌手 歌名」;那个区默认不是英文时按它的英文标签再搜一次(中文区的 Music.app 界面是英文时显示的是这一份);
// 署名是「中文名 English Name」这种双语写法时拿英文那半搜一次;只拿歌名搜一次(挑的时候歌手照样要对上);没连账号时再按
// 中国区的英文标签搜。
// searched:对上的那一次搜的是哪个区、哪种语言。
func (l *localizedLookup) findAppleSong(artist, title, album string, durationSecs float64, devToken string) (applemusicSong, applemusicSearchVariant, bool) {
	sf := strings.ToLower(strings.TrimSpace(localizedUserStorefront()))
	connected := sf != ""
	if !connected {
		sf = "us"
	}
	searches := 0
	try := func(v applemusicSearchVariant, queryArtist string) (applemusicSong, bool) {
		if searches >= localizedMaxSearches || !l.spend() {
			return applemusicSong{}, false
		}
		searches++
		songs, err := applemusicSearch(l.ctx, v.storefront, v.lang, queryArtist, title, devToken)
		if err != nil {
			l.complete = false
			return applemusicSong{}, false
		}
		return pickLocalizedAppleSong(songs, artist, title, album, durationSecs)
	}
	v := applemusicSearchVariant{sf, ""}
	if s, ok := try(v, artist); ok {
		return s, v, true
	}
	if tag := applemusicStorefrontEnglishTag(l.ctx, sf, devToken); tag != "" {
		if s, ok := try(applemusicSearchVariant{sf, tag}, artist); ok {
			return s, applemusicSearchVariant{sf, tag}, true
		}
	}
	if _, latin, ok := bilingualArtistHalves(artist); ok && latin != "" {
		if s, ok := try(v, latin); ok {
			return s, v, true
		}
	}
	if s, ok := try(v, ""); ok {
		return s, v, true
	}
	if !connected {
		if tag := applemusicStorefrontEnglishTag(l.ctx, "cn", devToken); tag != "" {
			if s, ok := try(applemusicSearchVariant{"cn", tag}, artist); ok {
				return s, applemusicSearchVariant{"cn", tag}, true
			}
		}
	}
	return applemusicSong{}, applemusicSearchVariant{}, false
}

// pickLocalizedAppleSong:搜索结果里本地标签说的那一条 —— 去掉括号部分后歌名归一相等、版本不冲突、歌手对得上
// (localizedArtistMatches)、时长差 appleStorefrontCrossScriptToleranceSecs 以内(拿它的 id 认原名,同名的另一首、另一个
// 剪辑都不能进来)。几条都对得上时专辑对得上的优先、再比时长;排第二的跟第一分不开(专辑一样对得上、时长差不到
// appleStorefrontTrackAmbiguityMarginSecs)又报着另一个 ISRC(另一份录音)时不认。纯函数。
func pickLocalizedAppleSong(songs []applemusicSong, artist, title, album string, durationSecs float64) (applemusicSong, bool) {
	want := normLoose(stripParens(cleanMediaTag(title)))
	if want == "" || durationSecs <= 0 {
		return applemusicSong{}, false
	}
	type hit struct {
		s       applemusicSong
		albumSc int
		diff    float64
	}
	var hits []hit
	for _, s := range songs {
		a := s.Attributes
		name := cleanMediaTag(a.Name)
		if strings.TrimSpace(s.ID) == "" || normLoose(stripParens(name)) != want || a.DurationInMillis <= 0 {
			continue
		}
		if versionTagsMismatch(title, album, name, a.AlbumName) || !localizedArtistMatches(a.ArtistName, artist) {
			continue
		}
		d := math.Abs(float64(a.DurationInMillis)/1000 - durationSecs)
		if d > appleStorefrontCrossScriptToleranceSecs {
			continue
		}
		hits = append(hits, hit{s, albumScore(a.AlbumName, album), d})
	}
	if len(hits) == 0 {
		return applemusicSong{}, false
	}
	sort.SliceStable(hits, func(i, j int) bool {
		if hits[i].albumSc != hits[j].albumSc {
			return hits[i].albumSc > hits[j].albumSc
		}
		return hits[i].diff < hits[j].diff
	})
	best := hits[0]
	bestISRC := normalizeISRC(best.s.Attributes.Isrc)
	for _, h := range hits[1:] {
		other := normalizeISRC(h.s.Attributes.Isrc)
		if h.albumSc == best.albumSc && h.diff-best.diff <= appleStorefrontTrackAmbiguityMarginSecs &&
			other != "" && bestISRC != "" && other != bestISRC {
			return applemusicSong{}, false
		}
	}
	return best.s, true
}

// localizedTargetStorefronts:按 id / ISRC 问哪几个区(小写,最多 localizedMaxStorefronts 个)。
//   - 是按某个区的英文标签搜到的:那个区的默认语言就是原文,它排第一;
//   - 曲库报了演唱语种:中文 cn、tw、hk(繁体、粤语 tw、hk、cn),日文 jp,韩文 kr(localeOriginStorefronts);报的是别的语种
//     (英文、没有人声……)时不问 —— 这首不是换了文字的那种;
//   - 没报语种:按标签里的文字猜,有假名 jp、有谚文 kr 排前面,其余按简体、繁体、日文、韩文的顺序(cn、tw、jp、kr)。
//
// 按默认语言搜到的那个区(那边写的就是这份译名)不问。
func localizedTargetStorefronts(locale, artist, album string, searched applemusicSearchVariant, matched bool) []string {
	var out []string
	add := func(c string) {
		if c != "" && !slices.Contains(out, c) && !(matched && searched.lang == "" && c == searched.storefront) {
			out = append(out, c)
		}
	}
	if matched && searched.lang != "" {
		add(searched.storefront)
	}
	if loc := strings.TrimSpace(locale); loc != "" {
		stores := localeOriginStorefronts(loc)
		if len(stores) == 0 {
			if len(out) > 0 {
				return out[:1]
			}
			return nil
		}
		for _, c := range stores {
			add(c)
		}
	} else {
		tags := artist + " " + album
		if containsKana(tags) {
			add("jp")
		}
		if containsHangul(tags) {
			add("kr")
		}
		for _, c := range []string{"cn", "tw", "jp", "kr"} {
			add(c)
		}
	}
	if len(out) > localizedMaxStorefronts {
		out = out[:localizedMaxStorefronts]
	}
	return out
}

// appleMusicRecordingByISRCAnswered 同 appleMusicRecordingByISRC,另外说 Apple 这次答没答(答了的结论才进那边的缓存;没问成
// 时它也回零值,分不出「这个区没有这条录音」)。
func appleMusicRecordingByISRCAnswered(ctx context.Context, isrc, storefront string, durationSecs float64) (originRecording, bool) {
	rec := appleMusicRecordingByISRC(ctx, isrc, storefront, durationSecs)
	appleMusicISRCMu.Lock()
	_, answered := appleMusicISRCCache[isrc+"|"+storefront]
	appleMusicISRCMu.Unlock()
	return rec, answered
}

// localizedArtistMatches:搜索结果的署名跟本地对得上 —— lyricSourceArtistMatches,或者有一边是「中文名 English Name」这种双语
// 写法(bilingualArtistHalves)、另一边只写了其中一半,或两边都是双语写法、有一半相同(Apple 在不同语言下常只给一半)。歌名、
// 时长另有严格的闸,这里只放宽双语署名这一种形状。
func localizedArtistMatches(candidate, local string) bool {
	if lyricSourceArtistMatches(candidate, local) {
		return true
	}
	eq := func(a, b string) bool {
		na, nb := normLoose(a), normLoose(b)
		return na != "" && na == nb
	}
	cc, cl, _ := bilingualArtistHalves(candidate)
	lc, ll, _ := bilingualArtistHalves(local)
	return eq(candidate, lc) || eq(candidate, ll) || eq(local, cc) || eq(local, cl) || eq(cc, lc) || eq(cl, ll)
}

// localizedDurationFits:别处报的时长跟本地对得上(没报时不拦)。
func localizedDurationFits(local, other float64) bool {
	return other <= 0 || local <= 0 || math.Abs(other-local) <= appleStorefrontCrossScriptToleranceSecs
}

// localizedArtistIfDifferent:原名那边的署名,跟本地写法一样时为空。
func localizedArtistIfDifferent(local, found string) string {
	f := strings.TrimSpace(found)
	if f == "" || normLoose(f) == normLoose(local) {
		return ""
	}
	return f
}

func firstNonEmptyString(vals ...string) string {
	for _, v := range vals {
		if v != "" {
			return v
		}
	}
	return ""
}

// ---- 什么时候问 ----

// localizedTitleHints:这首是中日韩文歌的迹象,给日志看是哪几条。
//   - tags:歌手、专辑或歌名的括号里有中日韩文字(「某某 English Name」这种双语署名);
//   - sung-in-chinese / lyrics:首轮候选的正文以中日韩文字为主(titleReverseSungInChinese、lyricSamplesForStorefront);
//   - isrc:这条录音的 ISRC 登记在中日韩(isrcOriginStorefront);
//   - alias:这位歌手已知的别名有中日韩文字(手工表、MusicBrainz / QQ 查过的缓存,不联网);
//   - candidates:别的源认出了这首(候选没判废,或者判废只因为没词、只有纯文本)、报的歌名或歌手有中日韩文字;
//   - learned:这位歌手别的歌按原名配上过(学习表);
//   - storefront:用户的 Apple Music 账号在中日韩的商店(弱);
//   - pinyin:歌名一字一词、每个词都是普通话音节(弱)。
func localizedTitleHints(ctx context.Context, artist, title, album string, samples []string, isrc string, chinese bool) []string {
	var out []string
	if containsCJKScript(artist) || containsCJKScript(album) || containsCJKScript(title) {
		out = append(out, "tags")
	}
	if chinese {
		out = append(out, "sung-in-chinese")
	}
	for _, s := range samples {
		if sc := dominantScript(s); sc == scriptHan || sc == scriptKana || sc == scriptHangul {
			out = append(out, "lyrics")
			break
		}
	}
	if isrcOriginStorefront(isrc) != "" {
		out = append(out, "isrc")
	}
	if containsCJKScript(knownArtistAlias(artist)) || containsCJKScript(resolvedArtistCJKHint(artist)) {
		out = append(out, "alias")
	}
	if info, ok := ctx.Value(localizedCandidateKey{}).(localizedCandidateInfo); ok && info.cjkMeta {
		out = append(out, "candidates")
	}
	if learnedLocalizedArtist(artist, title) {
		out = append(out, "learned")
	}
	if appleCJKStorefront(localizedUserStorefront()) {
		out = append(out, "storefront")
	}
	if _, spaced := pinyinTitleReadings(title); spaced {
		out = append(out, "pinyin")
	}
	return out
}

// localizedWeakHints:单凭它们不够去问的迹象 —— 还要首轮一个能用的候选都没有。
var localizedWeakHints = map[string]bool{"storefront": true, "pinyin": true}

// localizedHintsEnough:迹象够不够去 Apple 曲库问。没挂首轮结果(localizedCandidateInfo)时按救急算。
func localizedHintsEnough(ctx context.Context, hints []string) bool {
	if len(hints) == 0 {
		return false
	}
	for _, h := range hints {
		if !localizedWeakHints[h] {
			return true
		}
	}
	info, ok := ctx.Value(localizedCandidateKey{}).(localizedCandidateInfo)
	return !ok || !info.usable
}

// appleCJKStorefront:中日韩的 Apple Music 商店。
func appleCJKStorefront(sf string) bool {
	switch strings.ToLower(strings.TrimSpace(sf)) {
	case "cn", "tw", "hk", "mo", "jp", "kr":
		return true
	}
	return false
}

type localizedCandidateKey struct{}

// localizedCandidateInfo:标题反查那一刻手上这批候选的两条事实 —— 有没有别的源认出了这首、报的是中日韩文字的歌名 / 歌手
// (cjkMeta),有没有能用的(usable)。
type localizedCandidateInfo struct {
	cjkMeta, usable bool
}

// withLocalizedCandidateHints 把这批候选的那两条事实挂到 ctx 上,给标题反查判要不要找原名(localizedTitleHints)。
func withLocalizedCandidateHints(ctx context.Context, results []scoredLyricCandidateResult) context.Context {
	info := localizedCandidateInfo{usable: hasUsableLyricCandidate(results)}
	for _, r := range results {
		// 判废的候选多半是别的歌,它的歌名不算这首的迹象;身份对上了、只是没词或只有纯文本的照算。
		if r.Score < 0 && !r.TrackFoundNoLyrics && !r.PlainTextOnly {
			continue
		}
		if containsCJKScript(r.Title) || containsCJKScript(r.Artist) {
			info.cjkMeta = true
			break
		}
	}
	return context.WithValue(ctx, localizedCandidateKey{}, info)
}

type localizedTriedKey struct{}

// withLocalizedOriginalTried:首轮之前已经按原名重入过、没救回来。后面标题反查不再走找原名那一路(结论一样,再问一轮是白问)。
func withLocalizedOriginalTried(ctx context.Context) context.Context {
	return context.WithValue(ctx, localizedTriedKey{}, true)
}

func localizedOriginalTried(ctx context.Context) bool {
	v, _ := ctx.Value(localizedTriedKey{}).(bool)
	return v
}

// titleReverseLocalized:标题反查最先走的一路(titleReverseLookup)。首轮之前已经按原名试过、本地歌名不是只有拉丁字母、
// 时长太短、迹象不够(localizedHintsEnough)时不问。
func titleReverseLocalized(ctx context.Context, artist, title, album string, durationSecs float64, samples []string, isrc string, chinese bool) (localizedOriginal, bool) {
	if localizedOriginalTried(ctx) || !localizedTitleShape(title) || durationSecs < appleTitleSearchMinDurationSecs {
		return localizedOriginal{}, false
	}
	if hints := localizedTitleHints(ctx, artist, title, album, samples, isrc, chinese); !localizedHintsEnough(ctx, hints) {
		return localizedOriginal{}, false
	}
	return lookupLocalizedOriginal(ctx, artist, title, album, durationSecs, isrc)
}

// localizedRoundISRC:按原名那一轮(标题反查改写成原名)挂上找原名时拿到的 ISRC,能按 ISRC 直取的源(Apple Music、Deezer、
// Musixmatch、amll)直接取这一条录音。别的轮次、没有 ISRC 时原样返回。
func localizedRoundISRC(ctx context.Context, method, artist, title, album string) context.Context {
	if method != lyricQueryReasonTitleLocalized {
		return ctx
	}
	localizedMu.Lock()
	m, ok := localizedMemo[localizedMemoKey(artist, title, album)]
	localizedMu.Unlock()
	if !ok || !m.found || m.orig.ISRC == "" {
		return ctx
	}
	return withRecordingISRC(ctx, m.orig.ISRC)
}

// ---- 首轮之前 ----

// localizedOriginalPreRound:首轮之前,知道这首原名时(knownLocalizedOriginal;同一歌手别的歌按原名配上过时先联网查这一首)
// 直接按原名整个重入一次(localizedOriginalRound)。救回来(有能用的候选)就用这一份,ok 为 true;救不回来照常走首轮,返回的
// ctx 记着「原名已经试过」。只在最外层(首轮那一层,lyricQueryReasonFrom 为空)、本地歌名只有拉丁字母时走。
func localizedOriginalPreRound(ctx context.Context, artist, title, album string, durationSecs float64, onUpdate lyricSearchUpdateFunc) (context.Context, neteaseInfo, []scoredLyricCandidateResult, bool) {
	if lyricQueryReasonFrom(ctx) != lyricQueryReasonPrimary || !localizedTitleShape(title) {
		return ctx, neteaseInfo{}, nil, false
	}
	orig, ok := knownLocalizedOriginal(artist, title, album)
	if !ok && learnedLocalizedArtist(artist, title) {
		orig, ok = lookupLocalizedOriginal(ctx, artist, title, album, durationSecs, "")
	}
	if !ok {
		return ctx, neteaseInfo{}, nil, false
	}
	ne, results := localizedOriginalRound(ctx, artist, title, album, durationSecs, orig, onUpdate)
	if !hasUsableLyricCandidate(results) {
		log.Printf("lyrics: original title %q of %q - %q found nothing usable; searching the reported title", orig.Title, artist, title)
		return withLocalizedOriginalTried(ctx), neteaseInfo{}, nil, false
	}
	log.Printf("lyrics: %q - %q searched by its original title %q: candidates=%d sources=%v",
		artist, title, orig.Title, len(results), lyricSourcesWithCandidates(results))
	confirmLocalizedOriginal(artist, title, orig, results)
	return ctx, ne, results, true
}

// localizedOriginalRound:按原名(和原名那边的署名)整个重入 scoredLyricCandidatesStreaming 一次,别名轮、曲名变体、按 ISRC 补取
// 全套照跑,打分按原名算(同「署名 - 曲名」拆分重入)。找原名时拿到的 ISRC 挂在 ctx 上。候选打上按原名搜到的记号
// (RetryMethod / RetriedTitle / RetriedArtist),里面几轮自己打过记号的照留。
func localizedOriginalRound(ctx context.Context, artist, title, album string, durationSecs float64, orig localizedOriginal, onUpdate lyricSearchUpdateFunc) (neteaseInfo, []scoredLyricCandidateResult) {
	qa := artist
	if orig.Artist != "" {
		qa = orig.Artist
	}
	octx := withLyricQueryReason(ctx, lyricQueryReasonTitleLocalized)
	if orig.ISRC != "" {
		octx = withRecordingISRC(octx, orig.ISRC)
	}
	ne, results := scoredLyricCandidatesStreaming(octx, qa, orig.Title, album, durationSecs, onUpdate)
	markLocalizedResults(results, artist, orig.Title, qa)
	return ne, results
}

// markLocalizedResults:按原名那一轮的候选打上记号。RetriedArtist 只在拿去问的署名跟本地不同时记。
func markLocalizedResults(results []scoredLyricCandidateResult, artist, origTitle, queryArtist string) {
	qa := localizedArtistIfDifferent(artist, queryArtist)
	for i := range results {
		if results[i].RetryMethod != "" {
			continue
		}
		results[i].RetryMethod, results[i].RetriedTitle, results[i].RetriedArtist = lyricQueryReasonTitleLocalized, origTitle, qa
	}
}

// ---- 学到 ----

// confirmLocalizedOriginal:按原名那一轮有被认可的候选(按原名搜到、分数不为负),原名记进学习表。没有时不记:原名查到了却一条
// 能用的都没有,不能说明它对。
func confirmLocalizedOriginal(artist, title string, orig localizedOriginal, results []scoredLyricCandidateResult) {
	if orig.Title == "" || !slices.ContainsFunc(results, func(r scoredLyricCandidateResult) bool {
		return r.Score >= 0 && r.RetryMethod == lyricQueryReasonTitleLocalized
	}) {
		return
	}
	orig.At = time.Now().Unix()
	key := localizedSongKey(artist, title)
	localizedMu.Lock()
	cur, had := localizedTitles[key]
	if had && cur.Title == orig.Title && cur.Artist == orig.Artist && time.Since(time.Unix(cur.At, 0)) < 24*time.Hour {
		localizedMu.Unlock()
		return
	}
	putLocalizedTitleLocked(key, orig)
	localizedMu.Unlock()
	saveLocalizedTitles()
}

// confirmLocalizedOriginalFromMemo:标题反查按原名问完、合并之后调:原名取这个进程里查到的那一份(lookupLocalizedOriginal)。
func confirmLocalizedOriginalFromMemo(artist, title, album string, results []scoredLyricCandidateResult) {
	localizedMu.Lock()
	m, ok := localizedMemo[localizedMemoKey(artist, title, album)]
	localizedMu.Unlock()
	if ok && m.found {
		confirmLocalizedOriginal(artist, title, m.orig, results)
	}
}

// noteLocalizedNegative:查全了、这首没有别的写法,记进学习表(localizedNegativeRecheck 之内不再问)。已经记着原名的不动。
// isrc 是得出这个结论时认定的这条录音的 ISRC(一起记下:没有它的否定结论,手上有 ISRC 时要重查,见 lookupLocalizedOriginal)。
func noteLocalizedNegative(artist, title, isrc string) {
	key := localizedSongKey(artist, title)
	localizedMu.Lock()
	if cur, ok := localizedTitles[key]; ok && cur.Title != "" {
		localizedMu.Unlock()
		return
	}
	putLocalizedTitleLocked(key, localizedOriginal{ISRC: isrc, At: time.Now().Unix()})
	localizedMu.Unlock()
	saveLocalizedTitles()
}

// putLocalizedTitleLocked:写一条,满了先丢最旧的一条。调用方持 localizedMu。
func putLocalizedTitleLocked(key string, o localizedOriginal) {
	if _, exists := localizedTitles[key]; !exists && len(localizedTitles) >= localizedTitlesMax {
		oldest, at := "", int64(math.MaxInt64)
		for k, v := range localizedTitles {
			if v.At < at {
				oldest, at = k, v.At
			}
		}
		delete(localizedTitles, oldest)
	}
	localizedTitles[key] = o
	localizedTitlesDirty = true
}

// noteLyricsOriginalName:这一轮用上的候选里有按原名搜到、被认可的,把原名记进条目(歌词管理显示「按原名「…」匹配」,重搜时
// localizedOriginalPreRound 直接按它问)。没有时原样不动:原名是这首歌的事实,下一轮哪怕没走到这一路也不该抹掉。
func (e *enrichEntry) noteLyricsOriginalName(scored []scoredLyricCandidateResult) {
	for _, r := range scored {
		if r.Score >= 0 && r.RetryMethod == lyricQueryReasonTitleLocalized && strings.TrimSpace(r.RetriedTitle) != "" {
			e.LyricsOriginalTitle = strings.TrimSpace(r.RetriedTitle)
			e.LyricsOriginalArtist = strings.TrimSpace(r.RetriedArtist)
			return
		}
	}
}

// ---- 学习表落盘 ----

type localizedTitlesFile struct {
	Version int                          `json:"version"`
	Songs   map[string]localizedOriginal `json:"songs"`
}

func localizedTitlesFilePath() string { return cacheFilePath(clientName + "-localized-titles.json") }

// readLocalizedTitles 读学习表;缺失、坏掉、版本对不上都是空表。
func readLocalizedTitles(path string) map[string]localizedOriginal {
	data, err := os.ReadFile(path)
	if err != nil {
		if !errors.Is(err, fs.ErrNotExist) {
			noteFileErr("read", path, err)
		}
		return map[string]localizedOriginal{}
	}
	var f localizedTitlesFile
	if json.Unmarshal(data, &f) != nil || f.Version != localizedTitlesVersion || f.Songs == nil {
		return map[string]localizedOriginal{}
	}
	return f.Songs
}

func loadLocalizedTitles(path string) {
	songs := readLocalizedTitles(path)
	localizedMu.Lock()
	localizedTitlesPath = path
	localizedTitles = songs
	localizedTitlesDirty = false
	localizedMu.Unlock()
	if len(songs) > 0 {
		noteCacheLoaded(path, fmt.Sprintf("%d localized title entries", len(songs)))
	}
}

// saveLocalizedTitles:有改动就落盘。先读回盘上那份按时刻合并(手动搜索是另一个进程,也会往里记),再整份写。
func saveLocalizedTitles() {
	localizedTitlesSaveMu.Lock()
	defer localizedTitlesSaveMu.Unlock()
	localizedMu.Lock()
	path, dirty := localizedTitlesPath, localizedTitlesDirty
	localizedMu.Unlock()
	if !dirty || path == "" {
		return
	}
	onDisk := readLocalizedTitles(path)
	localizedMu.Lock()
	for k, v := range onDisk {
		if cur, ok := localizedTitles[k]; !ok || v.At > cur.At {
			putLocalizedTitleLocked(k, v)
		}
	}
	songs := make(map[string]localizedOriginal, len(localizedTitles))
	for k, v := range localizedTitles {
		songs[k] = v
	}
	localizedTitlesDirty = false
	localizedMu.Unlock()
	data, err := json.Marshal(localizedTitlesFile{Version: localizedTitlesVersion, Songs: songs})
	if err != nil {
		return
	}
	if err := writeFileAtomic(path, data); err != nil {
		slog.Error("save localized titles", "err", err)
		localizedMu.Lock()
		localizedTitlesDirty = true
		localizedMu.Unlock()
	}
}
