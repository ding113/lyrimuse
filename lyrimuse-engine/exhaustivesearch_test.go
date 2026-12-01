package main

import (
	"context"
	"encoding/json"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/Yudaotor/lyrimuse/lyrimuse-engine/lyricsagg"
)

// 22-exhaustive-search.md 的回归测试。歌词正文、歌名、署名全是编的,不是任何真歌。

// ---- R1:补查轮的曲长 ----

func TestLyricAltRoundDuration(t *testing.T) {
	saved := lyricAltDurationMatch
	t.Cleanup(func() { lyricAltDurationMatch = saved })
	asked := 0
	catalog := 0.0
	lyricAltDurationMatch = func(context.Context, string, string, string) appleMusicMatch {
		asked++
		return appleMusicMatch{durationSecs: catalog}
	}
	ctx := context.Background()
	apple := scoredLyricCandidateResult{Source: "applemusic", Score: 1200, IdentityFromLocalClient: true, SourceReportedDurationSecs: 231.429, Lyrics: "[00:01.00]a"}
	qqLocal := scoredLyricCandidateResult{Source: "qq", Score: 900, IdentityFromLocalClient: true, SourceReportedDurationSecs: 230, Lyrics: "[00:01.00]a"}

	if d, from := lyricAltRoundDuration(ctx, "A", "T", "Al", 200, []scoredLyricCandidateResult{apple}); d != 200 || from != "" || asked != 0 {
		t.Fatalf("播放器报了曲长就用它、不问目录: %v %q asked=%d", d, from, asked)
	}
	if d, from := lyricAltRoundDuration(ctx, "A", "T", "Al", 0, []scoredLyricCandidateResult{qqLocal, apple}); d != 231.429 || from != "applemusic" || asked != 0 {
		t.Fatalf("本机播放器认出来的 applemusic 那份优先: %v %q asked=%d", d, from, asked)
	}
	if d, from := lyricAltRoundDuration(ctx, "A", "T", "Al", 0, []scoredLyricCandidateResult{qqLocal}); d != 230 || from != "qq" || asked != 0 {
		t.Fatalf("别的源的本机身份也算: %v %q", d, from)
	}
	rejected := apple
	rejected.Score = -1
	searched := apple
	searched.IdentityFromLocalClient = false
	catalog = 231.0
	kugou := scoredLyricCandidateResult{Source: "kugou", Score: 800, SourceReportedDurationSecs: 231.2, Lyrics: "[00:01.00]a"}
	if d, from := lyricAltRoundDuration(ctx, "A", "T", "Al", 0, []scoredLyricCandidateResult{rejected, searched, kugou}); d != 231 || from != "apple-catalog" || asked != 1 {
		t.Fatalf("判废的、搜出来的不算本机身份,退到 Apple 目录: %v %q asked=%d", d, from, asked)
	}
	other := kugou
	other.SourceReportedDurationSecs = 180
	if d, _ := lyricAltRoundDuration(ctx, "A", "T", "Al", 0, []scoredLyricCandidateResult{other}); d != 0 {
		t.Fatalf("目录的曲长跟报了曲长的可用候选一个都对不上(多半是别的版本)时不用: %v", d)
	}
	if d, _ := lyricAltRoundDuration(ctx, "A", "T", "Al", 0, nil); d != 231 {
		t.Fatalf("没有候选报曲长时用目录的: %v", d)
	}
	if d, _ := lyricAltRoundDuration(withoutAltRoundDuration(ctx), "A", "T", "Al", 0, []scoredLyricCandidateResult{apple}); d != 0 {
		t.Fatalf("故意不带时长的那一轮(手动搜索换时长)不补: %v", d)
	}
	catalog = 0
	if d, from := lyricAltRoundDuration(ctx, "A", "T", "Al", 0, nil); d != 0 || from != "" {
		t.Fatalf("取不到就是 0: %v %q", d, from)
	}
}

// ---- R2:不知道曲长时得出的结论不缓存 ----

// 单曲专辑名只是曲名、本地署名跟商店那位不同(同一份录音换了写法):不知道曲长的那一次认不出来,不能留下空结论,之后带着曲长的
// 那一次照样能认出来。两首用户报的歌(CoCo、Echo 那两首单曲)卡的就是这一步。
func TestStorefrontIdentitiesWithoutDurationLeaveNoNegative(t *testing.T) {
	search := `{"results":[{"collectionName":"玻璃鸟 - Single","collectionId":7,"artistName":"林子轩","trackName":"玻璃鸟"}]}`
	tracks := `{"results":[{"wrapperType":"collection","collectionName":"玻璃鸟 - Single"},` +
		`{"wrapperType":"track","trackName":"玻璃鸟","collectionName":"玻璃鸟 - Single","artistName":"林子轩","trackTimeMillis":231429}]}`
	withStorefrontFake(t,
		func(string) (int, string) { return 200, search },
		func(string) (int, string) { return 200, tracks })
	ctx := context.Background()
	const artist, title, album = "Coco Star", "玻璃鸟", "玻璃鸟 - Single"
	if names := appleStorefrontArtistIdentities(ctx, artist, title, album, 0, nil); len(names) != 0 {
		t.Fatalf("不知道曲长时认不出换了写法的同一份单曲: %v", names)
	}
	key := normLoose(artist) + "|" + normLoose(album)
	appleStorefrontArtistMu.Lock()
	_, namesCached := appleStorefrontArtistCache[key]
	appleStorefrontArtistMu.Unlock()
	appleStorefrontTitleMu.Lock()
	_, titleCached := appleStorefrontTitleCache[key+"|"+titleCacheKeyPart(title)]
	appleStorefrontTitleMu.Unlock()
	if namesCached || titleCached {
		t.Fatalf("不知道曲长时的空结论不该记(署名 %v、曲名 %v)", namesCached, titleCached)
	}
	if names := appleStorefrontArtistIdentities(ctx, artist, title, album, 231.429, nil); len(names) != 1 || names[0] != "林子轩" {
		t.Fatalf("带着曲长再问要认出来: %v", names)
	}
	// 带着曲长得出的结论照常记。
	appleStorefrontTitleMu.Lock()
	_, titleCached = appleStorefrontTitleCache[key+"|"+titleCacheKeyPart(title)]
	appleStorefrontTitleMu.Unlock()
	if !titleCached {
		t.Error("带着曲长查过的曲名结论该记下")
	}
}

// Apple 目录匹配同理:单曲专辑名只是曲名、署名对不上、不知道曲长时没配上曲目页,不记负缓存、不记只有封面的半份。
func TestAppleMatchWithoutDurationLeavesNoMiss(t *testing.T) {
	resetAppleMatchCaches(t)
	const url = "https://music.apple.com/cn/album/x/7?i=8"
	search := `{"results":[{"wrapperType":"track","trackName":"玻璃鸟","artistName":"林子轩","collectionName":"玻璃鸟 - Single",` +
		`"collectionId":7,"trackViewUrl":"` + url + `","artworkUrl100":"https://a/100x100bb.jpg","trackTimeMillis":231429}]}`
	tracks := `{"results":[{"wrapperType":"collection","collectionName":"玻璃鸟 - Single","artworkUrl100":"https://a/100x100bb.jpg"},` +
		`{"wrapperType":"track","trackName":"玻璃鸟","collectionName":"玻璃鸟 - Single","artistName":"林子轩","collectionId":7,` +
		`"trackViewUrl":"` + url + `","artworkUrl100":"https://a/100x100bb.jpg","trackTimeMillis":231429}]}`
	withStorefrontFake(t,
		func(string) (int, string) { return 200, search },
		func(string) (int, string) { return 200, tracks })
	ctx := context.Background()
	const artist, title, album = "Coco Star", "玻璃鸟", "玻璃鸟 - Single"
	if m := appleMusicMatchCached(ctx, artist, title, album, 0); m.url != "" {
		t.Fatalf("不知道曲长时认不出换了写法的同一份单曲: %+v", m)
	}
	key := artist + "|" + title + "|" + album
	appleURLMu.Lock()
	_, cached := appleURLCache[key]
	appleURLMu.Unlock()
	if cached || appleMatchInMissWindow(key, time.Now()) {
		t.Fatalf("不知道曲长时没配上的结论不该记(缓存 %v)", cached)
	}
	if m := appleMusicMatchCached(ctx, artist, title, album, 231.429); m.url != url {
		t.Fatalf("带着曲长再问要配上: %+v", m)
	}
}

// 原名那一路(localizedtitle.go):没认出这一条、调用方也没给 ISRC 时的「没有别的写法」不进学习表,带着 ISRC 再问要重查一次;
// 认出了这一条(带着 ISRC)的否定结论照记。
func TestLocalizedNegativeWithoutISRCIsNotFinal(t *testing.T) {
	savedFetch := localizedAppleFetch
	localizedMu.Lock()
	savedMemo, savedTitles, savedPath, savedDirty := localizedMemo, localizedTitles, localizedTitlesPath, localizedTitlesDirty
	localizedMemo, localizedTitles, localizedTitlesPath, localizedTitlesDirty = map[string]localizedMemoEntry{}, map[string]localizedOriginal{}, "", false
	localizedMu.Unlock()
	t.Cleanup(func() {
		localizedAppleFetch = savedFetch
		localizedMu.Lock()
		localizedMemo, localizedTitles, localizedTitlesPath, localizedTitlesDirty = savedMemo, savedTitles, savedPath, savedDirty
		localizedMu.Unlock()
	})
	var hints []string
	localizedAppleFetch = func(_ context.Context, _, _, _ string, _ float64, isrcHint string) (localizedOriginal, bool) {
		hints = append(hints, isrcHint)
		return localizedOriginal{ISRC: normalizeISRC(isrcHint)}, true // 每个请求都答了、确实没有别的写法
	}
	ctx := context.Background()
	const artist, title = "Coco Star", "Glass Bird"
	if _, ok := lookupLocalizedOriginal(ctx, artist, title, "", 231, ""); ok {
		t.Fatal("假的查找什么都没给")
	}
	if _, ok := lookupLocalizedOriginal(ctx, artist, title, "", 231, ""); ok || len(hints) != 1 {
		t.Fatalf("不带 ISRC 再问用这个进程里记着的结论: %q", hints)
	}
	if _, checked := learnedLocalizedTitle(artist, title); checked {
		t.Fatal("没认出这一条、也没有 ISRC 的否定结论不该进学习表")
	}
	if _, ok := lookupLocalizedOriginal(ctx, artist, title, "", 231, "CNX012600001"); ok || len(hints) != 2 || hints[1] != "CNX012600001" {
		t.Fatalf("手上有了 ISRC 要带着它重查: %q", hints)
	}
	if o, checked := learnedLocalizedTitle(artist, title); !checked || o.ISRC != "CNX012600001" {
		t.Fatalf("带着 ISRC 查过的否定结论记进学习表: checked=%v %+v", checked, o)
	}
	if _, ok := lookupLocalizedOriginal(ctx, artist, title, "", 231, "CNX012600001"); ok || len(hints) != 2 {
		t.Fatalf("带着 ISRC 查过之后不再问: %q", hints)
	}
}

// ---- R3:按 ISRC 认出这一条录音在各曲库的署名 ----

// resetISRCArtistState:清空按 ISRC 查到的署名(内存、落盘路径、问过 Deezer 的记录),用例结束换回原样。
func resetISRCArtistState(t *testing.T) {
	t.Helper()
	isrcArtistMu.Lock()
	savedCache, savedPath, savedDirty, savedAsked := isrcArtistCache, isrcArtistPath, isrcArtistDirty, isrcDeezerAsked
	isrcArtistCache, isrcArtistPath, isrcArtistDirty, isrcDeezerAsked = map[string]map[string]string{}, "", false, map[string]time.Time{}
	isrcArtistMu.Unlock()
	t.Cleanup(func() {
		isrcArtistMu.Lock()
		isrcArtistCache, isrcArtistPath, isrcArtistDirty, isrcDeezerAsked = savedCache, savedPath, savedDirty, savedAsked
		isrcArtistMu.Unlock()
	})
}

func TestISRCIdentityStorefronts(t *testing.T) {
	cases := []struct {
		isrc, artist string
		samples      []string
		want         string
	}{
		// 登记在香港、简体中文曲名:香港排最前,再按简体的顺序接中文区。
		{"HKX012300001", "Coco Star", []string{"Coco Star", "玻璃鸟", "玻璃鸟 - Single"}, "hk,cn,tw"},
		// 繁体曲名:台湾、香港在前。
		{"TWX012300001", "Finn Lee", []string{"Finn Lee", "一顆流星"}, "tw,hk,cn"},
		// 假名正文:日区。
		{"JPX012300001", "Aki Mori", []string{"Aki Mori", "Hoshi", "[00:01.00]ほしのうた"}, "jp"},
		// 本地署名是中文、录音可能是英文名:最后接美区。
		{"CNX012300001", "王小星", []string{"王小星", "Star Song"}, "cn,tw,hk,us"},
		// 全是拉丁字母、ISRC 登记在美国:不问。
		{"USX012300001", "Some Band", []string{"Some Band", "Song", "Album"}, ""},
	}
	for _, c := range cases {
		if got := strings.Join(isrcIdentityStorefronts(c.isrc, c.artist, c.samples...), ","); got != c.want {
			t.Errorf("%s %v: got %q want %q", c.isrc, c.samples, got, c.want)
		}
	}
}

// 按 ISRC 问 Apple 各中文区:跟本地写法不同的署名(繁简归一后算一个)当别名;Apple 给出了别的写法就不问 Deezer;同一个 ISRC
// 再问不发请求;查到的落盘,下一个进程读回来不问。
func TestISRCRecordingIdentities(t *testing.T) {
	withTestDevToken(t)
	resetOriginTitleState(t)
	resetISRCArtistState(t)
	saved := features()
	t.Cleanup(func() { setFeatures(saved) })
	featuresRef().LyricsSources = map[string]bool{"deezer": true, "netease": true}
	var mu sync.Mutex
	var reqs []string
	catalog := isrcCatalogHandler(map[string][]applemusicSong{
		"hk|HKX012300001": {isrcSong("玻璃鸟", "林子軒", 231429)},
		"cn|HKX012300001": {isrcSong("玻璃鸟", "林子轩", 231429)},
		"tw|HKX012300001": {isrcSong("玻璃鸟", "林子軒", 231429)},
	}, &mu, &reqs)
	deezerAsked := 0
	withAMLLFake(t, func(w http.ResponseWriter, r *http.Request, target string) {
		if catalog(w, r, target) {
			return
		}
		if strings.HasPrefix(target, "https://api.deezer.com/track/isrc:") {
			mu.Lock()
			deezerAsked++
			mu.Unlock()
			_, _ = w.Write([]byte(`{"id":5,"title":"玻璃鸟","duration":231,"artist":{"name":"林子轩"}}`))
			return
		}
		w.WriteHeader(http.StatusNotFound)
	})
	useUnthrottledGuard(t)
	path := filepath.Join(t.TempDir(), "isrc-artist.json")
	isrcArtistMu.Lock()
	isrcArtistPath = path
	isrcArtistMu.Unlock()

	ctx := qqRoundCtx()
	const artist, title, album = "Coco Star", "玻璃鸟", "玻璃鸟 - Single"
	got := isrcRecordingIdentities(ctx, artist, title, album, 231.429, "HKX012300001", nil)
	if strings.Join(got, ",") != "林子軒" {
		t.Fatalf("got %v", got)
	}
	mu.Lock()
	asked, dz := strings.Join(reqs, ","), deezerAsked
	mu.Unlock()
	if asked != "hk|HKX012300001,cn|HKX012300001,tw|HKX012300001" || dz != 0 {
		t.Fatalf("Apple 问了 %q、Deezer 问了 %d 次(Apple 给出了别的写法就不问 Deezer)", asked, dz)
	}
	if again := isrcRecordingIdentities(ctx, artist, title, album, 231.429, "HKX012300001", nil); strings.Join(again, ",") != "林子軒" {
		t.Fatalf("再问 got %v", again)
	}
	mu.Lock()
	if len(reqs) != 3 {
		t.Errorf("同一个 ISRC 再问不该发请求: %v", reqs)
	}
	mu.Unlock()
	data, err := os.ReadFile(path)
	if err != nil {
		t.Fatalf("查到的署名该落盘: %v", err)
	}
	var f isrcArtistFile
	if json.Unmarshal(data, &f) != nil || f.Version != isrcArtistCacheVersion || f.Entries["HKX012300001"]["hk"] != "林子軒" ||
		f.Entries["HKX012300001"]["cn"] != "林子轩" {
		t.Fatalf("落盘内容: %s", data)
	}
	// 下一个进程:读回落盘那份,不再问。
	resetOriginTitleState(t)
	isrcArtistMu.Lock()
	isrcArtistCache = map[string]map[string]string{}
	isrcArtistMu.Unlock()
	loadISRCArtistCache(path)
	if got := isrcRecordingIdentities(ctx, artist, title, album, 231.429, "HKX012300001", nil); strings.Join(got, ",") != "林子軒" {
		t.Fatalf("读回来 got %v", got)
	}
	mu.Lock()
	if len(reqs) != 3 {
		t.Errorf("读回来之后不该再问 Apple: %v", reqs)
	}
	mu.Unlock()

	// Apple 那几个区都只给出本地写法(或没有这条录音):再问 Deezer,一个 ISRC 至多问一次;Deezer 报的时长对不上不收。
	got = isrcRecordingIdentities(ctx, "林子轩", title, album, 231.429, "HKX012300002", nil)
	mu.Lock()
	dz = deezerAsked
	mu.Unlock()
	if len(got) != 0 || dz != 1 {
		t.Fatalf("Deezer 报的跟本地写法一样:没有别名、问了一次 Deezer: %v / %d", got, dz)
	}
	if got := isrcRecordingIdentities(ctx, "Coco Star", title, album, 231.429, "HKX012300002", nil); strings.Join(got, ",") != "林子轩" {
		t.Fatalf("换个本地写法:Deezer 那条署名从落盘那份里取: %v", got)
	}
	mu.Lock()
	dz = deezerAsked
	mu.Unlock()
	if dz != 1 {
		t.Errorf("同一个 ISRC 不再问 Deezer: %d", dz)
	}
	if got := isrcRecordingIdentities(ctx, "Coco Star", title, album, 120, "HKX012300003", nil); len(got) != 0 {
		t.Errorf("Deezer 报的时长对不上(ISRC 脏数据)不收: %v", got)
	}
	if got := isrcRecordingIdentities(ctx, "Coco Star", title, album, 231, "", nil); got != nil {
		t.Errorf("没有 ISRC 什么都不问: %v", got)
	}
}

// 别名轮跑完才知道 ISRC:还缺着的源再拿按 ISRC 查到的署名问一遍,只问缺着的源,别名轮试过的名字不再问;问到可用候选就并进来、
// 一路更新。
func TestISRCIdentityLateRounds(t *testing.T) {
	saved, savedFetch := features(), isrcRecordingIdentitiesFetch
	t.Cleanup(func() { setFeatures(saved); isrcRecordingIdentitiesFetch = savedFetch })
	resetDeezerCacheForTest(t)
	featuresRef().LyricsSources = map[string]bool{"deezer": true, "applemusic": true}
	isrcRecordingIdentitiesFetch = func(context.Context, string, float64, []string, string) []string {
		return []string{"林子轩", "Tried Name"}
	}
	var mu sync.Mutex
	var asked []string
	deezerResolve = func(_ context.Context, artist, title, _ string, _ float64, _ string) deezerResult {
		mu.Lock()
		asked = append(asked, artist)
		mu.Unlock()
		if artist != "林子轩" {
			return deezerResult{}
		}
		return deezerResult{lyrics: "[00:05.00]Glass bird line one\n[00:15.00]Glass bird line two\n[00:25.00]Glass bird line three\n" +
			"[00:35.00]Glass bird line four\n[03:40.00]Glass bird last line", title: title, artist: artist, durationSecs: 231}
	}
	base := []scoredLyricCandidateResult{{Source: "applemusic", Score: 1200, ISRC: "HKX012300001", SourceReportedDurationSecs: 231.4,
		Lyrics: "[00:05.00]Glass bird line one\n[00:15.00]Glass bird line two"}}
	var shown []string
	ctx := withProvisionalLyrics(qqRoundCtx(), func(_ neteaseInfo, r []scoredLyricCandidateResult) {
		shown = append(shown, lyricSourcesWithCandidates(r)...)
	})
	tried := map[string]bool{normLoose("Tried Name"): true}
	_, got := isrcIdentityLateRounds(ctx, "Coco Star", "Glass Bird", "Glass Bird - Single", 231.4, "HKX012300001", tried, neteaseInfo{}, base, nil)
	var dz *scoredLyricCandidateResult
	for i := range got {
		if got[i].Source == "deezer" {
			dz = &got[i]
		}
	}
	if dz == nil || dz.Score < 0 {
		t.Fatalf("该按 ISRC 查到的署名补上 deezer: %+v", got)
	}
	mu.Lock()
	defer mu.Unlock()
	if strings.Join(asked, ",") != "林子轩" {
		t.Errorf("只拿没试过的名字问、只问缺着的源: %v", asked)
	}
	if len(shown) == 0 {
		t.Error("补到了候选要一路更新")
	}
	if !tried[normLoose("林子轩")] {
		t.Error("问过的名字记进 tried")
	}
}

// ---- R4:补查各路的触发口径 ----

func TestLyricAltRoundCtx(t *testing.T) {
	saved := features()
	t.Cleanup(func() { setFeatures(saved) })
	featuresRef().LyricsSources = map[string]bool{"netease": true, "qq": true, "kugou": true}
	base := qqRoundCtx()
	if lyricSourceOnlyFrom(lyricAltRoundCtx(base, nil)) != nil {
		t.Fatal("一个可用候选都没有(救急)时全源问")
	}
	usable := []scoredLyricCandidateResult{{Source: "netease", Score: 900, Lyrics: "[00:01.00]a"}}
	only := lyricSourceOnlyFrom(lyricAltRoundCtx(base, usable))
	if only["netease"] || !only["qq"] || !only["kugou"] {
		t.Fatalf("有可用候选时只问还缺着的源: %v", only)
	}
	if !neteaseHasUsableCandidate(usable) || neteaseHasUsableCandidate([]scoredLyricCandidateResult{{Source: "netease", Score: -1}}) {
		t.Fatal("neteaseHasUsableCandidate")
	}
	if !lyricSourcesStillMissing(base, usable) {
		t.Fatal("qq / kugou 还缺着")
	}
}

// 按曲名反查署名只收换了文字系统的署名:本地署名的文字跟这首歌看着的文字对不上时才问(救急另算,见调用处)。
func TestTitleSearchIdentitiesWorth(t *testing.T) {
	for _, c := range []struct {
		artist, title string
		samples       []string
		want          bool
	}{
		{"Fei Lin", "玻璃翅膀", nil, true},                           // 罗马字署名、中文曲名
		{"Aki Mori", "Hoshi", []string{"[00:01.00]ほしのうた"}, true}, // 罗马字署名、罗马字曲名、日文正文
		{"王小星", "Star Song", nil, true},                          // 中文署名、英文曲名
		{"Some Band", "Glass Bird", nil, false},                  // 都是拉丁字母
		{"王小星", "玻璃鸟", nil, false},                               // 都是中文
		{"", "玻璃鸟", nil, true},                                   // 没报署名
	} {
		if got := titleSearchIdentitiesWorth(c.artist, c.title, c.samples); got != c.want {
			t.Errorf("%q - %q %v: got %v want %v", c.artist, c.title, c.samples, got, c.want)
		}
	}
}

// 网易云已经按本地曲名答上了(不是救急):标题反查里拿网易云猜曲名的几路不跑,Apple 原产地那一路照问。
func TestTitleReverseSkipsNeteaseGuessesWhenNeteaseAnswered(t *testing.T) {
	savedAlbum, savedSearch, savedAliases := titleReverseAlbumSearch, titleReverseArtistSearch, titleReverseAliases
	t.Cleanup(func() {
		titleReverseAlbumSearch, titleReverseArtistSearch, titleReverseAliases = savedAlbum, savedSearch, savedAliases
	})
	resetOriginTitleState(t)
	calls := 0
	titleReverseAlbumSearch = func(context.Context, string, string, string, float64) (string, float64, bool, bool) {
		calls++
		return "猜出来的曲名", 0.1, false, true
	}
	titleReverseArtistSearch = func(context.Context, string, string, float64) (string, float64, bool) {
		calls++
		return "", 0, false
	}
	titleReverseAliases = func(context.Context, string) []string { return nil }
	// ctx 已取消:别的几路联网反查(Apple 原名、原产地)都拿不到东西,同 TestTitleReverseLookupDropsPicksThatReadDifferently。
	cancelled, cancel := context.WithCancel(context.Background())
	cancel()
	if corrected, _, _ := titleReverseLookup(withTitleReverseNeteaseKnown(cancelled), "Some Band", "Glass Bird", "Glass Bird", 231, nil, "", false); corrected != "" || calls != 0 {
		t.Fatalf("网易云已经答上了,不该拿它猜曲名: corrected=%q calls=%d", corrected, calls)
	}
	if corrected, _, _ := titleReverseLookup(cancelled, "Some Band", "Glass Bird", "Glass Bird", 231, nil, "", false); corrected != "猜出来的曲名" || calls == 0 {
		t.Fatalf("没挂标记时照旧: corrected=%q calls=%d", corrected, calls)
	}
}

// 接线守卫:补查各路按「还有源缺着」触发,只问缺着的源;按曲名反查署名不再只在救急时问;别名按证据排序,ISRC 那一组最前;
// 曲长取回来之后补查轮都按它。整条检索要联网,单测跑不了全程,只能钉源码。
func TestExhaustiveAlternateRoundsAreWired(t *testing.T) {
	src := string(mustRead(t, "enrich.go"))
	for _, needle := range []string{
		"if d, from := lyricAltRoundDuration(ctx, artist, title, album, durationSecs, results); d != durationSecs {",
		"durationSecs = d",
		"titleSearchIdentities = appleTitleSearchIdentities(ctx, artist, title, album, durationSecs)",
		"if rescue || titleSearchIdentitiesWorth(artist, title, samples) {",
		"isrcIdentities = isrcRecordingIdentities(ctx, artist, title, album, durationSecs, recISRC, samples)",
		"altIdentities := dedupeArtistIdentities(\n\t\t\tidentitiesFrom(isrcIdentities, lyricQueryOriginISRCRecording),\n\t\t\tidentitiesFrom(catalogIdentities, lyricQueryOriginAppleCatalog),\n\t\t\tidentitiesFrom(storefrontIdentities, lyricQueryOriginAppleStorefront),\n\t\t\tidentitiesFrom(titleSearchIdentities, lyricQueryOriginAppleTitle),\n\t\t\tretryIdentities)",
		"ne, results = isrcIdentityLateRounds(ctx, artist, title, album, durationSecs, recISRC, triedIdentities, ne, results, onUpdate)",
		"return usableLyricSourceCount(results) < targetSources || lyricSourcesStillMissing(ctx, results)",
		"variantCtx = lyricAltRoundCtx(variantCtx, results)",
		"titleCtx := withLyricQueryReason(ctx, retryMethod)\n\t\t\ttitleCtx = lyricAltRoundCtx(titleCtx, results)",
		"ctx = withTitleReverseNeteaseKnown(ctx)",
		"if reverseMethod != lyricQueryReasonTitleStorefront {",
	} {
		if !containsCode(src, needle) {
			t.Errorf("enrich.go 缺 %q", needle)
		}
	}
	// 按曲名反查署名不再挂在救急上。
	if containsCode(src, "if rescue {\n\t\t\t\tidentityWG.Add(1)\n\t\t\t\tgo func() {\n\t\t\t\t\tdefer identityWG.Done()\n\t\t\t\t\ttitleSearchIdentities") {
		t.Error("appleTitleSearchIdentities 又只在救急时问了")
	}
	for _, c := range []struct{ file, needle string }{
		{"origintitle.go", "results = merged\n\t\tnotifyProvisionalLyrics(ctx, ne, results)"},
		{"titlevariant.go", "results = merged\n\t\tnotifyProvisionalLyrics(ctx, ne, results)"},
		{"main.go", "loadISRCArtistCache(isrcArtistCacheFilePath())"},
		{"searchcli.go", "loadISRCArtistCache(isrcArtistCacheFilePath())"},
		// 手动搜索换成不带时长再搜的那一轮,补查轮不补曲长。
		{"searchcli.go", "searchCtx := withoutAltRoundDuration(searchCtx)\n\t\t_, loose := scoredLyricCandidatesStreaming(searchCtx, sArtist, sTitle, sAlbum, retryDuration,"},
	} {
		if !containsCode(string(mustRead(t, c.file)), c.needle) {
			t.Errorf("%s 缺 %q", c.file, c.needle)
		}
	}
}

// ---- R5:升级重试 / 重评 / 手动重新匹配的一路更新 ----

func TestLiveSwapLosesShown(t *testing.T) {
	e := enrichEntry{Lyrics: bt("[00:01.00]a"), LyricsYRC: bt("[1000,500](1000,500,0)a"), LyricsTr: bt("[00:01.00]译")}
	same := scoredLyricCandidateResult{Lyrics: "[00:01.00]a", LyricsYRC: "[1000,500](1000,500,0)a"}
	if liveSwapLosesShown(e, same, true) {
		t.Error("正文不变、逐字还在:重评那一路留着现在的译文,不算少东西")
	}
	if !liveSwapLosesShown(e, same, false) {
		t.Error("升级那一路正文不变也整份换译文:这一份没译文就算少东西")
	}
	noYRC := same
	noYRC.LyricsYRC = ""
	if !liveSwapLosesShown(e, noYRC, true) {
		t.Error("现在有逐字、这一份没有:算少东西")
	}
	newText := scoredLyricCandidateResult{Lyrics: "[00:01.00]b", LyricsYRC: "[1000,500](1000,500,0)b"}
	if !liveSwapLosesShown(e, newText, true) {
		t.Error("换正文、这一份没译文:算少东西")
	}
	newText.LyricsTr = "[00:01.00]新译"
	if liveSwapLosesShown(e, newText, true) {
		t.Error("该有的都有就不算")
	}
}

// 中途换不换要等现在这份依赖的来源补到能用的候选:依赖 deezer 的译文、deezer 这一轮还只给了判废的那条时不换。
func TestLiveCoversCurrent(t *testing.T) {
	agg := &lyricsAggregation{TextSource: "applemusic", TimeBase: "applemusic",
		Features: []lyricsagg.FeatureProv{{Name: "text", Source: "applemusic"}, {Name: "translation", Source: "deezer"}}}
	e := enrichEntry{Lyrics: bt("[00:01.00]a"), LyricsSource: "applemusic", LyricsAggregation: agg}
	apple := scoredLyricCandidateResult{Source: "applemusic", Score: 900}
	if liveCoversCurrent(e, []scoredLyricCandidateResult{apple, {Source: "deezer", Score: -1}}) {
		t.Error("deezer 还没给出能用的候选,不该中途换")
	}
	if !liveCoversCurrent(e, []scoredLyricCandidateResult{apple, {Source: "deezer", Score: 700}}) {
		t.Error("依赖的来源都到了,可以换")
	}
	if !liveCoversCurrent(enrichEntry{}, nil) {
		t.Error("没有歌词时恒为真")
	}
	if !liveCoversCurrent(enrichEntry{Lyrics: bt("[00:01.00]a"), LyricsSource: localFileLyricsSource}, nil) {
		t.Error("播放器本地 / 文件自带的歌词不要求这一轮检索到")
	}
	if liveCoversCurrent(enrichEntry{Lyrics: bt("[00:01.00]a"), LyricsSource: "qq"}, []scoredLyricCandidateResult{apple}) {
		t.Error("不是聚合结果时看它的来源")
	}
}

// 正在放的这首手动重新匹配:补查轮中途的发布点就把新的一份写回(屏上当场换),收尾那次照样按「动手之前」报 changed,只留一份
// 撤销记录、撤销回到重新匹配之前。中途那一次由假 deezer 在取词时调一次发布点模拟(整条补查轮要联网)。
func TestManualRematchUpdatesPlayingTrackMidRun(t *testing.T) {
	const artist, title, album = rescoreTestArtist, "Live Swap", "Some Album"
	key := enrichKey(artist, title, album)
	const oldBody = "[00:05.00]Old line one\n[00:15.00]Old line two"
	var midRun enrichEntry
	var midRunAt time.Time
	setupRescoreTest(t, []string{"deezer"}, func(ctx context.Context) {
		lyricSourceRoundFrom(ctx).markReached("deezer")
		notifyProvisionalLyrics(ctx, neteaseInfo{}, []scoredLyricCandidateResult{{Source: "deezer", Score: 900, Lyrics: rescoreTestNewBody,
			SourceReportedDurationSecs: 180, Title: title, Artist: artist}})
		enrichMu.Lock()
		midRun = enrichCache[key]
		enrichMu.Unlock()
		midRunAt = time.Now()
	})
	enrichMu.Lock()
	enrichCache = map[string]enrichEntry{key: {Lyrics: bt(oldBody), LyricsSource: "deezer", LyricsScoringVersion: lyricsScoringVersion - 1}}
	enrichMu.Unlock()
	playing := key
	enrichPlayingKey.Store(&playing)

	got := runLyricsRematchOne(context.Background(), key, nil)
	waitTranslationDone(t, key) // 正在放的这首换了词会起机翻,等它收尾再看条目

	if midRunAt.IsZero() || !strings.HasPrefix(midRun.Lyrics.String(), "[00:05.00]Brand new first line") || midRun.LyricsAggregation == nil {
		t.Fatalf("补查轮中途就该换上新的一份: %q", midRun.Lyrics)
	}
	if got.Outcome != lyricsRematchChanged || !got.TextChanged || got.Winner != "deezer" {
		t.Fatalf("收尾按动手之前算:换了正文: %+v", got)
	}
	if got.UndoID == "" {
		t.Fatal("中途写回过也只留一份撤销记录")
	}
	enrichMu.Lock()
	out := undoEnrichEditLocked(got.UndoID)
	e := enrichCache[key]
	enrichMu.Unlock()
	if out.err != nil || !e.Lyrics.EqualString(oldBody) {
		t.Fatalf("撤销要回到重新匹配之前: err=%v lyrics=%q", out.err, e.Lyrics)
	}
}

// 没在放的歌不中途写回(收尾那一次照常换);中途被「歌词管理」改过的不写(收尾报 edited)。
func TestLiveUpdateOnlyForPlayingAndUnedited(t *testing.T) {
	const artist, title, album = rescoreTestArtist, "Quiet Swap", "Some Album"
	key := enrichKey(artist, title, album)
	const oldBody = "[00:05.00]Old line one\n[00:15.00]Old line two"
	var midRun enrichEntry
	edit := false
	setupRescoreTest(t, []string{"deezer"}, func(ctx context.Context) {
		lyricSourceRoundFrom(ctx).markReached("deezer")
		if edit {
			enrichMu.Lock()
			markEnrichEditedLocked(false, key)
			enrichMu.Unlock()
		}
		notifyProvisionalLyrics(ctx, neteaseInfo{}, []scoredLyricCandidateResult{{Source: "deezer", Score: 900, Lyrics: rescoreTestNewBody,
			SourceReportedDurationSecs: 180}})
		enrichMu.Lock()
		midRun = enrichCache[key]
		enrichMu.Unlock()
	})
	reset := func() {
		enrichMu.Lock()
		enrichCache = map[string]enrichEntry{key: {Lyrics: bt(oldBody), LyricsSource: "deezer", LyricsScoringVersion: lyricsScoringVersion - 1}}
		enrichMu.Unlock()
		resetDeezerCacheForTest(t)
	}
	reset()
	rescoreLyrics(context.Background(), key, artist, title, album, 180)
	enrichMu.Lock()
	final := enrichCache[key]
	enrichMu.Unlock()
	if !midRun.Lyrics.EqualString(oldBody) {
		t.Fatalf("没在放的歌不中途写回: %q", midRun.Lyrics)
	}
	if !strings.HasPrefix(final.Lyrics.String(), "[00:05.00]Brand new first line") {
		t.Fatalf("收尾那一次照常换: %q", final.Lyrics)
	}

	reset()
	edit = true
	playing := key
	enrichPlayingKey.Store(&playing)
	var res lyricsRematchResult
	rescoreLyricsWith(context.Background(), key, artist, title, album, 180, lyricsRescoreOpts{result: &res})
	waitTranslationDone(t, key)
	enrichMu.Lock()
	final = enrichCache[key]
	enrichMu.Unlock()
	if !midRun.Lyrics.EqualString(oldBody) || !final.Lyrics.EqualString(oldBody) || res.Outcome != lyricsRematchEdited {
		t.Fatalf("中途被改过就不写,收尾报 edited: mid=%q final=%q outcome=%q", midRun.Lyrics, final.Lyrics, res.Outcome)
	}
}

// 补空(条目没词)也一路更新:正在放的这首中途就先有词。
func TestLiveUpdateFillsEmptyPlayingEntry(t *testing.T) {
	const artist, title, album = rescoreTestArtist, "Live Fill", "Some Album"
	key := enrichKey(artist, title, album)
	var midRun enrichEntry
	setupRescoreTest(t, []string{"deezer"}, func(ctx context.Context) {
		lyricSourceRoundFrom(ctx).markReached("deezer")
		notifyProvisionalLyrics(ctx, neteaseInfo{}, []scoredLyricCandidateResult{{Source: "deezer", Score: 900, Lyrics: rescoreTestNewBody,
			SourceReportedDurationSecs: 180}})
		enrichMu.Lock()
		midRun = enrichCache[key]
		enrichMu.Unlock()
	})
	enrichMu.Lock()
	enrichCache = map[string]enrichEntry{key: {}}
	enrichMu.Unlock()
	playing := key
	enrichPlayingKey.Store(&playing)
	retryLyricsUpgrade(context.Background(), key, artist, title, album, 180, true)
	waitTranslationDone(t, key) // 中途换了词,收尾照换了词处理、会起机翻
	enrichMu.Lock()
	final := enrichCache[key]
	enrichMu.Unlock()
	if midRun.Lyrics.IsZero() || midRun.LyricsSource != "deezer" {
		t.Fatalf("补空中途就该先有词: %+v", midRun)
	}
	if final.Lyrics.IsZero() || final.LyricsFillTS == 0 {
		t.Fatalf("收尾照常记账: %+v", final)
	}
}

// ---- R6:管线版本 ----

// 升到 6:按 5 合成的条目播到时重搜一轮(needsLyricsReaggregate),走上面这一整套补查轮。
func TestPipelineVersionBumpReaggregatesOldEntries(t *testing.T) {
	if lyricsagg.PipelineVersion < 6 {
		t.Fatalf("PipelineVersion = %d", lyricsagg.PipelineVersion)
	}
	e := enrichEntry{Lyrics: bt("[00:01.00]x"), LyricsScoringVersion: lyricsScoringVersion, LyricsScoringRevision: lyricsScoringRevision,
		LyricsAggregation: &lyricsAggregation{TextSource: "applemusic", Priority: lyricsagg.PrioritySignature(), Pipeline: 5}}
	if !needsLyricsReaggregate(e, false, true, time.Now()) {
		t.Fatal("按管线 5 合成的条目要重新合成一次")
	}
	e.LyricsAggregation.Pipeline = lyricsagg.PipelineVersion
	if needsLyricsReaggregate(e, false, true, time.Now()) {
		t.Fatal("已经是当前管线的不动")
	}
}
