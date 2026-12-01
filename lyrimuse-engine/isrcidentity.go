package main

import (
	"context"
	"encoding/json"
	"fmt"
	"log"
	"log/slog"
	"os"
	"slices"
	"strings"
	"sync"
	"time"
)

// 按 ISRC 认出这一条录音在各曲库的署名,当别名轮的查询身份(22-exhaustive-search.md §3)。
//
// 本地署名跟各家曲库对不上的两种常见形状,原有的别名来源都够不着:
//   - 本地是罗马字 / 英文写法(「Fei Xu」「Zhen Tian」「Finn」),国内几家按中文名收录。MusicBrainz、QQ 歌手建议从歌手名出发,
//     查不到这位或查成同名的另一位;区服遍历按专辑名定位,资料库里自己拼的合辑在商店里没有这张专辑;
//   - 本地署名是另一个人(Apple Music 把一首单曲挂在「CoCo」名下,各家收在原唱名下):从歌手名出发查到的别名都是 CoCo 本人的。
//
// 手上有这一条录音的 ISRC 时(trustedRecordingISRC:播放器给的、已被认可的 Apple Music / Deezer 候选报的、缓存里核对过的),
// 直接问各商店这条录音署的是谁:Apple Music 曲库按 ISRC 查(appleMusicRecordingByISRC,按文字系统挑商店,isrcIdentityStorefronts),
// Apple 没给出别的写法时再问 Deezer(按 ISRC 直取)。跟本地写法不同的署名当别名(出处 isrc-recording),在别名轮里排最前:
// ISRC 是录音级的身份,不用再核曲名、时长(按 ISRC 挂着几个发行时 pickISRCSong 照旧按时长挑一条)。
//
// 请求:每个 ISRC 在每个商店至多问一次(appleMusicRecordingByISRC 进程内记着结论,含查空),Deezer 至多一次(isrcDeezerAsked)。
// 查到的署名落盘(lyrimuse-isrc-artist-cache.json),下次启动同一条录音不再问;查空、没问成都不落盘(这个进程里也只有查空的记着)。

// isrcIdentityMaxStorefronts:按 ISRC 问署名最多问几个 Apple 商店。
const isrcIdentityMaxStorefronts = 4

// isrcArtistDeezerKey:落盘那份里 Deezer 那一项的键(其余是 Apple 商店的小写区码)。
const isrcArtistDeezerKey = "deezer"

// isrcArtistCacheVersion:落盘格式版本。isrcArtistCacheMax:最多记多少个 ISRC,满了丢一条再放新的(丢掉的只是一次能重问的请求)。
const (
	isrcArtistCacheVersion = 1
	isrcArtistCacheMax     = 4096
)

type isrcArtistFile struct {
	Version int                          `json:"version"`
	Entries map[string]map[string]string `json:"entries"`
}

var (
	isrcArtistMu sync.Mutex
	// isrcArtistCache:ISRC → 商店(小写区码,或 "deezer")→ 那边这条录音的署名。只记查到了署名的。
	isrcArtistCache  = map[string]map[string]string{}
	isrcArtistPath   string // 空 = 只用内存不持久化(单测 / 没读它的一次性子命令)
	isrcArtistDirty  bool
	isrcArtistSaveMu sync.Mutex
	// isrcDeezerAsked:这个进程里按 ISRC 问过 Deezer 的时刻(查到的进 isrcArtistCache;没有这条录音、没问成的只记在这里,
	// isrcDeezerRecheck 之内不再问)。
	isrcDeezerAsked = map[string]time.Time{}
)

// isrcDeezerRecheck:按 ISRC 问过 Deezer、没拿到署名的,多久之后才再问(没问成的那次也算在里面:Deezer 只是兜底,不为它重试)。
const isrcDeezerRecheck = 6 * time.Hour

// isrcArtistCacheFilePath:落盘位置,跟别的查询缓存一起放缓存目录。
func isrcArtistCacheFilePath() string { return cacheFilePath(clientName + "-isrc-artist-cache.json") }

func loadISRCArtistCache(path string) {
	isrcArtistMu.Lock()
	isrcArtistPath = path
	isrcArtistMu.Unlock()
	data, err := os.ReadFile(path)
	if err != nil {
		noteFileErr("read", path, err)
		return
	}
	var f isrcArtistFile
	if json.Unmarshal(data, &f) != nil || f.Version != isrcArtistCacheVersion || f.Entries == nil {
		return
	}
	isrcArtistMu.Lock()
	isrcArtistCache = f.Entries
	isrcArtistMu.Unlock()
	noteCacheLoaded(path, fmt.Sprintf("%d ISRC artist entries", len(f.Entries)))
}

// saveISRCArtistCache:有改动就落盘。先读回盘上那份并进来(手动搜索是另一个进程,也往里记),再整份写。
func saveISRCArtistCache() {
	isrcArtistSaveMu.Lock()
	defer isrcArtistSaveMu.Unlock()
	isrcArtistMu.Lock()
	path, dirty := isrcArtistPath, isrcArtistDirty
	isrcArtistMu.Unlock()
	if !dirty || path == "" {
		return
	}
	var onDisk isrcArtistFile
	if data, err := os.ReadFile(path); err == nil && json.Unmarshal(data, &onDisk) == nil && onDisk.Version != isrcArtistCacheVersion {
		onDisk.Entries = nil
	}
	isrcArtistMu.Lock()
	for isrc, stores := range onDisk.Entries {
		m, ok := isrcArtistCache[isrc]
		if !ok {
			if len(isrcArtistCache) >= isrcArtistCacheMax {
				continue
			}
			m = map[string]string{}
			isrcArtistCache[isrc] = m
		}
		for where, name := range stores {
			if _, has := m[where]; !has && strings.TrimSpace(name) != "" {
				m[where] = name
			}
		}
	}
	entries := make(map[string]map[string]string, len(isrcArtistCache))
	for k, v := range isrcArtistCache {
		cp := make(map[string]string, len(v))
		for where, name := range v {
			cp[where] = name
		}
		entries[k] = cp
	}
	data, err := json.Marshal(isrcArtistFile{Version: isrcArtistCacheVersion, Entries: entries})
	isrcArtistDirty = false
	isrcArtistMu.Unlock()
	if err != nil {
		return
	}
	if err := writeFileAtomic(path, data); err != nil {
		slog.Error("save isrc artist cache", "err", err)
		isrcArtistMu.Lock()
		isrcArtistDirty = true
		isrcArtistMu.Unlock()
	}
}

// isrcArtistCached:落盘那份里这个 ISRC 在 where(商店区码或 "deezer")的署名。
func isrcArtistCached(isrc, where string) (string, bool) {
	isrcArtistMu.Lock()
	defer isrcArtistMu.Unlock()
	name, ok := isrcArtistCache[isrc][where]
	return name, ok
}

// rememberISRCArtist:记下一个查到的署名(只改内存、标脏;落盘由调用方问完一轮之后调 saveISRCArtistCache)。
func rememberISRCArtist(isrc, where, name string) {
	name = strings.TrimSpace(name)
	if name == "" {
		return
	}
	isrcArtistMu.Lock()
	m, ok := isrcArtistCache[isrc]
	if !ok {
		if len(isrcArtistCache) >= isrcArtistCacheMax {
			for old := range isrcArtistCache {
				delete(isrcArtistCache, old)
				break
			}
		}
		m = map[string]string{}
		isrcArtistCache[isrc] = m
	}
	if m[where] == name {
		isrcArtistMu.Unlock()
		return
	}
	m[where] = name
	isrcArtistDirty = true
	isrcArtistMu.Unlock()
}

// isrcIdentityStorefronts:按 ISRC 问署名问哪几个 Apple 商店(小写),依次:ISRC 的登记国(isrcOriginStorefront);样本(署名、曲名、
// 专辑名、首轮歌词正文)的文字系统按 appleStorefrontsFor 在基线 CN / US 之外加进来的(假名 jp、谚文 kr……);有以汉字为主的样本时
// 三个中文区(chineseOriginStorefronts 的顺序:有繁体 tw、hk、cn,否则 cn、tw、hk);本地署名带非拉丁文字时最后问 us(拿国际通行的
// 写法:「王子」对「Prince」)。最多 isrcIdentityMaxStorefronts 个。全是拉丁字母、ISRC 又不登记在中日韩泰俄时为空:这时各家曲库
// 多半按同一种写法收录,不问。纯函数。
func isrcIdentityStorefronts(isrc, localArtist string, samples ...string) []string {
	var out []string
	add := func(c string) {
		c = strings.ToLower(strings.TrimSpace(c))
		if c != "" && !slices.Contains(out, c) && len(out) < isrcIdentityMaxStorefronts {
			out = append(out, c)
		}
	}
	add(isrcOriginStorefront(isrc))
	for _, c := range appleStorefrontsFor(samples...) {
		if c != "CN" && c != "US" {
			add(c)
		}
	}
	for _, c := range chineseOriginStorefronts(samples...) {
		add(c)
	}
	if len(out) > 0 && hasNonLatinLetter(localArtist) {
		add("us")
	}
	return out
}

// isrcRecordingIdentitiesFetch:按 ISRC 查署名那一段(isrcRecordingNames),单测换成假的。
var isrcRecordingIdentitiesFetch = isrcRecordingNames

// isrcRecordingIdentities:这一条录音(isrc)在各曲库署的名字里,跟本地写法(normLoose)不同、各歌词源认得的文字写的那几个
// (lyricAliasScriptUsable),按问的先后排。isrc 为空、不像 ISRC、样本里看不出该问哪个商店时为空。samples 同
// lyricSamplesForStorefront(首轮歌词正文片段)。
func isrcRecordingIdentities(ctx context.Context, artist, title, album string, durationSecs float64, isrc string, samples []string) []string {
	isrc = normalizeISRC(isrc)
	if isrc == "" {
		return nil
	}
	stores := isrcIdentityStorefronts(isrc, artist, append([]string{artist, title, album}, samples...)...)
	if len(stores) == 0 {
		return nil
	}
	seen := map[string]bool{normLoose(artist): true}
	var out []string
	for _, n := range isrcRecordingIdentitiesFetch(ctx, isrc, durationSecs, stores, artist) {
		k := normLoose(n)
		if strings.TrimSpace(n) == "" || k == "" || seen[k] || !lyricAliasScriptUsable(n, artist) {
			continue
		}
		seen[k] = true
		out = append(out, n)
	}
	if len(out) > 0 {
		log.Printf("lyrics: isrc %s of %q - %q is credited as %v", isrc, artist, title, out)
	}
	return out
}

// isrcRecordingNames:isrc 在 stores 这几个 Apple 商店、和 Deezer 的署名(原样,不去重),按问的先后排。先看落盘那份,没有的才问;
// Apple 那几个一个跟本地写法(localArtist,normLoose)不同的署名都没给时(或者拿不到 developer token)才问 Deezer,而且只在
// Deezer 这个歌词源开着时问。
func isrcRecordingNames(ctx context.Context, isrc string, durationSecs float64, stores []string, localArtist string) []string {
	defer saveISRCArtistCache() // 这一轮查到的一起落盘(没有改动时它直接返回)
	var out []string
	for _, sf := range stores {
		if ctx.Err() != nil {
			return out
		}
		if name, ok := isrcArtistCached(isrc, sf); ok {
			out = append(out, name)
			continue
		}
		rec := appleMusicRecordingByISRC(ctx, isrc, sf, durationSecs)
		if rec.artist == "" {
			continue
		}
		rememberISRCArtist(isrc, sf, rec.artist)
		out = append(out, rec.artist)
	}
	if namesOtherThan(out, localArtist) || !lyricSourceEnabled("deezer") || ctx.Err() != nil {
		return out
	}
	if name, ok := isrcArtistCached(isrc, isrcArtistDeezerKey); ok {
		return append(out, name)
	}
	isrcArtistMu.Lock()
	at, asked := isrcDeezerAsked[isrc]
	isrcArtistMu.Unlock()
	if asked && time.Since(at) < isrcDeezerRecheck {
		return out
	}
	t, ok := deezerTrackByISRC(ctx, isrc)
	if ctx.Err() != nil {
		return out
	}
	isrcArtistMu.Lock()
	if len(isrcDeezerAsked) >= isrcArtistCacheMax {
		clear(isrcDeezerAsked)
	}
	isrcDeezerAsked[isrc] = time.Now()
	isrcArtistMu.Unlock()
	// 时长闸同 resolveDeezerLyric 的按 ISRC 直取那一支:ISRC 偶有脏数据(占位号查得到一首不相干的歌),时长差一大截就不是这一条。
	if ok && sourceDurationFits(durationSecs, float64(t.Duration)) && strings.TrimSpace(t.Artist.Name) != "" {
		rememberISRCArtist(isrc, isrcArtistDeezerKey, t.Artist.Name)
		out = append(out, strings.TrimSpace(t.Artist.Name))
	}
	return out
}

// namesOtherThan:names 里有没有跟 local 写法不同(normLoose)的。
func namesOtherThan(names []string, local string) bool {
	l := normLoose(local)
	for _, n := range names {
		if k := normLoose(n); k != "" && k != l {
			return true
		}
	}
	return false
}

// isrcIdentityLateRounds:别名轮开查时还不知道这条录音的 ISRC(Apple Music / Deezer 是别名轮里才配上的)、别名轮跑完知道了时,
// 还缺着的源(lyricSourcesWorthAliasRetry)再拿按 ISRC 查到的署名(isrcRecordingIdentities)各问一遍。别名轮已经试过的名字(tried,
// 按 normLoose)不再问。每一遍只问那一刻还缺着的源;问到可用候选就并进来(mergeLyricCandidateRounds)、交给一路更新
// (notifyProvisionalLyrics)。没有 ISRC、没有缺着的源时原样返回。
func isrcIdentityLateRounds(ctx context.Context, artist, title, album string, durationSecs float64, isrc string, tried map[string]bool,
	ne neteaseInfo, results []scoredLyricCandidateResult, onUpdate lyricSearchUpdateFunc) (neteaseInfo, []scoredLyricCandidateResult) {
	if isrc == "" || len(lyricSourcesWorthAliasRetry(ctx, results)) == 0 {
		return ne, results
	}
	for _, name := range isrcRecordingIdentities(ctx, artist, title, album, durationSecs, isrc, lyricSamplesForStorefront(results)) {
		if tried[normLoose(name)] {
			continue
		}
		tried[normLoose(name)] = true
		only := lyricSourcesWorthAliasRetry(ctx, results)
		if len(only) == 0 || ctx.Err() != nil {
			break
		}
		update := mergedRoundUpdate(onUpdate, artist, title, album, durationSecs, results)
		altCtx := withLyricQueryOrigin(withLyricQueryReason(withLyricSourceOnly(ctx, only), lyricQueryReasonAliasMissing), lyricQueryOriginISRCRecording)
		altNe, altResults := fetchScoredLyricCandidatesStreaming(altCtx, name, title, album, durationSecs, update)
		altResults = keepLyricSources(altResults, only)
		if !hasUsableLyricCandidate(altResults) {
			continue
		}
		merged := mergeLyricCandidateRounds(artist, title, album, durationSecs, results, altResults)
		log.Printf("lyrics: artist alias fallback succeeded: original_artist=%q alias=%q origin=%q title=%q candidates=%d sources=%v",
			artist, name, lyricQueryOriginISRCRecording, title, len(altResults), lyricSourcesWithCandidates(altResults))
		if ne.Cover == "" && altNe.Cover != "" {
			ne = altNe
		}
		results = merged
		notifyProvisionalLyrics(ctx, ne, results)
	}
	return ne, results
}
