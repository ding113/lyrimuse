package main

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"
)

// 播放器报 Apple 英文译名时找原名(localizedtitle.go)。全部是合成的歌手、歌名和词;Apple Music 曲库、Deezer 都是假服务器。

// localizedFakeCatalog:假曲库。search 按「区|语言|搜索词」,ids 按「区|曲目 id」,isrc 按「区|ISRC」,deezer 按 ISRC。
type localizedFakeCatalog struct {
	search map[string][]applemusicSong
	ids    map[string]applemusicSong
	isrc   map[string][]applemusicSong
	deezer map[string]deezerTrack

	mu   sync.Mutex
	reqs []string
}

func (f *localizedFakeCatalog) requests() []string {
	f.mu.Lock()
	defer f.mu.Unlock()
	return append([]string(nil), f.reqs...)
}

func (f *localizedFakeCatalog) note(s string) {
	f.mu.Lock()
	f.reqs = append(f.reqs, s)
	f.mu.Unlock()
}

// withLocalizedLive:找原名换回真的联网那一段(fetchLocalizedOriginal),Apple / Deezer 指到假服务器;账号在美区;
// 清空这个进程的结论和学习表、ISRC 查曲库的缓存,用例结束换回原样。
func withLocalizedLive(t *testing.T, f *localizedFakeCatalog) {
	t.Helper()
	withTestDevToken(t)
	resetOriginTitleState(t)
	savedFetch, savedSF := localizedAppleFetch, localizedUserStorefront
	localizedMu.Lock()
	savedMemo, savedTitles, savedPath, savedDirty := localizedMemo, localizedTitles, localizedTitlesPath, localizedTitlesDirty
	localizedMemo, localizedTitles, localizedTitlesPath, localizedTitlesDirty = map[string]localizedMemoEntry{}, map[string]localizedOriginal{}, "", false
	localizedMu.Unlock()
	applemusicEnglishTagMu.Lock()
	savedTags := applemusicEnglishTags
	applemusicEnglishTags = map[string]string{}
	applemusicEnglishTagMu.Unlock()
	t.Cleanup(func() {
		localizedAppleFetch, localizedUserStorefront = savedFetch, savedSF
		localizedMu.Lock()
		localizedMemo, localizedTitles, localizedTitlesPath, localizedTitlesDirty = savedMemo, savedTitles, savedPath, savedDirty
		localizedMu.Unlock()
		applemusicEnglishTagMu.Lock()
		applemusicEnglishTags = savedTags
		applemusicEnglishTagMu.Unlock()
	})
	localizedAppleFetch = fetchLocalizedOriginal
	localizedUserStorefront = func() string { return "us" }
	const catalog = "https://amp-api.music.apple.com/v1/catalog/"
	withAMLLFake(t, func(w http.ResponseWriter, r *http.Request, target string) {
		q := r.URL.Query()
		write := func(v any) {
			b, _ := json.Marshal(v)
			_, _ = w.Write(b)
		}
		switch {
		case strings.HasPrefix(target, "https://amp-api.music.apple.com/v1/storefronts/"):
			sf := strings.TrimPrefix(target, "https://amp-api.music.apple.com/v1/storefronts/")
			def, sup := "en-US", []string{"en-US", "es-MX"}
			if sf == "cn" {
				def, sup = "zh-Hans-CN", []string{"zh-Hans-CN", "en-GB"}
			}
			write(map[string]any{"data": []any{map[string]any{"attributes": map[string]any{"defaultLanguageTag": def, "supportedLanguageTags": sup}}}})
		case strings.HasPrefix(target, catalog) && strings.HasSuffix(target, "/search"):
			sf := strings.TrimSuffix(strings.TrimPrefix(target, catalog), "/search")
			key := sf + "|" + q.Get("l") + "|" + q.Get("term")
			f.note("search " + key)
			var out struct {
				Results struct {
					Songs struct {
						Data []applemusicSong `json:"data"`
					} `json:"songs"`
				} `json:"results"`
			}
			out.Results.Songs.Data = f.search[key]
			write(out)
		case strings.HasPrefix(target, catalog) && strings.HasSuffix(target, "/songs"):
			sf := strings.TrimSuffix(strings.TrimPrefix(target, catalog), "/songs")
			var data []applemusicSong
			if id := q.Get("ids"); id != "" {
				f.note("ids " + sf + "|" + id)
				if s, ok := f.ids[sf+"|"+id]; ok {
					data = append(data, s)
				}
			} else {
				code := q.Get("filter[isrc]")
				f.note("isrc " + sf + "|" + code)
				data = f.isrc[sf+"|"+code]
			}
			write(map[string]any{"data": data})
		case strings.HasPrefix(target, "https://api.deezer.com/track/isrc:"):
			code := strings.TrimPrefix(target, "https://api.deezer.com/track/isrc:")
			f.note("deezer " + code)
			if tr, ok := f.deezer[code]; ok {
				write(tr)
				return
			}
			write(map[string]any{"error": map[string]any{"type": "DataException", "message": "no data", "code": 800}})
		default:
			w.WriteHeader(http.StatusNotFound)
		}
	})
}

func amSong(id, name, artist, album string, ms int, isrc, locale string) applemusicSong {
	var s applemusicSong
	s.ID = id
	s.Attributes.Name, s.Attributes.ArtistName, s.Attributes.AlbumName = name, artist, album
	s.Attributes.DurationInMillis, s.Attributes.Isrc, s.Attributes.AudioLocale = ms, isrc, locale
	s.Attributes.HasLyrics = true
	return s
}

const (
	locArtist  = "雾岛 Mistisle"
	locOrigArt = "雾岛"
)

// 译名搜不到、按 Apple 曲库的 id 找到原名:美区按「歌手 歌名」搜到这一条(同名的别人那首、同一位的现场版都不认),
// 拿它的 id 到中国区问一次就是原名;标题反查最先走这一路、署名换成原名那边的写法。同一首再问不发请求。
func TestLocalizedOriginalByAppleID(t *testing.T) {
	f := &localizedFakeCatalog{
		search: map[string][]applemusicSong{
			"us||" + locArtist + " Glass Lighthouse": {
				amSong("1700000009", "Glass Lighthouse", "Harbor Echo", "Glass Lighthouse", 237000, "USX012600009", "en-US"),
				amSong("1700000008", "Glass Lighthouse (Live)", locArtist, "Live at Pier", 262000, "CNA012600008", "zh-Hans-CN"),
				amSong("1700000001", "Glass Lighthouse", locArtist, "Glass Lighthouse - Single", 237200, "CNA012600001", "zh-Hans-CN"),
			},
		},
		ids: map[string]applemusicSong{
			"cn|1700000001": amSong("1700000001", "玻璃灯塔", locOrigArt, "玻璃灯塔 - Single", 237200, "CNA012600001", "zh-Hans-CN"),
		},
	}
	withLocalizedLive(t, f)
	ctx := qqRoundCtx()
	corrected, method, queryArtist := titleReverseLookup(ctx, locArtist, "Glass Lighthouse", "Glass Lighthouse - Single", 237, nil, "", false)
	if corrected != "玻璃灯塔" || method != lyricQueryReasonTitleLocalized || queryArtist != locOrigArt {
		t.Fatalf("got corrected=%q method=%q artist=%q", corrected, method, queryArtist)
	}
	want := []string{"search us||" + locArtist + " Glass Lighthouse", "ids cn|1700000001"}
	if got := f.requests(); strings.Join(got, ",") != strings.Join(want, ",") {
		t.Errorf("请求不对(一次搜索、一次按 id):\n got %q\nwant %q", got, want)
	}
	orig, ok := lookupLocalizedOriginal(ctx, locArtist, "Glass Lighthouse", "Glass Lighthouse - Single", 237, "")
	if !ok || orig.ISRC != "CNA012600001" || orig.Via != localizedViaAppleID {
		t.Errorf("结论该记住、带着 ISRC: %+v", orig)
	}
	if n := len(f.requests()); n != 2 {
		t.Errorf("同一首再问不该再发请求,共 %d 次", n)
	}
	// 按原名那一轮挂上这条录音的 ISRC。
	if got := lyricSourceISRC(localizedRoundISRC(ctx, lyricQueryReasonTitleLocalized, locArtist, "Glass Lighthouse", "Glass Lighthouse - Single"), "x", "y", ""); got != "CNA012600001" {
		t.Errorf("按原名那一轮该挂上 ISRC,got %q", got)
	}
	if got := lyricSourceISRC(localizedRoundISRC(ctx, lyricQueryReasonTitleAlbum, locArtist, "Glass Lighthouse", "Glass Lighthouse - Single"), "x", "y", ""); got != "" {
		t.Errorf("别的轮次不挂,got %q", got)
	}
}

// 双语署名「中文名 English Name」按全名搜不到时拿英文那半搜;搜到的那条只署了英文那半也认(别人的名字不认)。
func TestLocalizedOriginalLatinHalfSearch(t *testing.T) {
	f := &localizedFakeCatalog{
		search: map[string][]applemusicSong{
			"us||Mistisle Ember Road": {
				amSong("1700000031", "Ember Road", "Harbor Echo", "Ember Road", 222000, "USX012600031", "en-US"),
				amSong("1700000030", "Ember Road", "Mistisle", "Ember Road - Single", 222500, "CNA012600030", "zh-Hans-CN"),
			},
		},
		ids: map[string]applemusicSong{
			"cn|1700000030": amSong("1700000030", "余烬之路", locOrigArt, "余烬之路 - Single", 222500, "CNA012600030", "zh-Hans-CN"),
		},
	}
	withLocalizedLive(t, f)
	orig, ok := lookupLocalizedOriginal(qqRoundCtx(), locArtist, "Ember Road", "Ember Road - Single", 222, "")
	if !ok || orig.Title != "余烬之路" || orig.Artist != locOrigArt {
		t.Fatalf("ok=%v %+v", ok, orig)
	}
	want := []string{"search us||" + locArtist + " Ember Road", "search us||Mistisle Ember Road", "ids cn|1700000030"}
	if got := f.requests(); strings.Join(got, ",") != strings.Join(want, ",") {
		t.Errorf("请求:\n got %q\nwant %q", got, want)
	}
	for _, c := range []struct {
		cand, local string
		want        bool
	}{
		{locArtist, locArtist, true},
		{"Mistisle", locArtist, true},
		{locOrigArt, locArtist, true},
		{locArtist, "Mistisle", true},
		{"Harbor Echo", locArtist, false},
		{"北岸", locArtist, false},
		{"Mistisle", "Harbor Echo", false},
	} {
		if got := localizedArtistMatches(c.cand, c.local); got != c.want {
			t.Errorf("localizedArtistMatches(%q, %q) = %v, want %v", c.cand, c.local, got, c.want)
		}
	}
}

// 按 id 在原产地的区都没上架时按 ISRC 问(同一份录音挂在那边另一个 id 下);Apple 哪儿都没有,手上又有 ISRC 时问 Deezer。
func TestLocalizedOriginalISRCFallback(t *testing.T) {
	const artist = "北岸 Northshore"
	f := &localizedFakeCatalog{
		search: map[string][]applemusicSong{
			"us||" + artist + " Winter Letters": {amSong("1700000003", "Winter Letters", artist, "Winter Letters - Single", 214000, "TWB012600003", "zh-Hant-TW")},
		},
		ids: map[string]applemusicSong{},
		isrc: map[string][]applemusicSong{
			"tw|TWB012600003": {amSong("1700000013", "冬日信箋", "北岸", "冬日信箋", 214100, "TWB012600003", "zh-Hant-TW")},
		},
		deezer: map[string]deezerTrack{
			"TWB012600004": {ID: 4, Title: "夜行列車", Duration: 190, ISRC: "TWB012600004", Artist: struct {
				Name string `json:"name"`
			}{Name: "北岸"}},
		},
	}
	withLocalizedLive(t, f)
	ctx := qqRoundCtx()
	orig, ok := lookupLocalizedOriginal(ctx, artist, "Winter Letters", "Winter Letters - Single", 214, "")
	if !ok || orig.Title != "冬日信箋" || orig.Artist != "北岸" || orig.Via != localizedViaAppleISRC || orig.ISRC != "TWB012600003" {
		t.Fatalf("按 ISRC 该查到原名: ok=%v %+v", ok, orig)
	}
	want := []string{"search us||" + artist + " Winter Letters", "ids tw|1700000003", "isrc tw|TWB012600003"}
	if got := f.requests(); strings.Join(got, ",") != strings.Join(want, ",") {
		t.Errorf("繁体歌先问台区,按 id 没有再按 ISRC:\n got %q\nwant %q", got, want)
	}

	// 曲库里搜不到这一条,但手上有 ISRC(播放器给的、缓存里核对过的):按 ISRC 问几个区都没有,最后问 Deezer。
	orig, ok = lookupLocalizedOriginal(ctx, artist, "Night Train", "Night Train - Single", 190, "TWB012600004")
	if !ok || orig.Title != "夜行列車" || orig.Via != localizedViaDeezerISRC {
		t.Fatalf("Deezer 那一道该查到: ok=%v %+v", ok, orig)
	}
	var deezer, total int
	for _, r := range f.requests()[len(want):] {
		total++
		if strings.HasPrefix(r, "deezer ") {
			deezer++
		}
	}
	if deezer != 1 || total > localizedLookupMaxRequests {
		t.Errorf("Deezer 问一次、总请求不超过上限: deezer=%d total=%d %q", deezer, total, f.requests())
	}
}

// 同名不同歌不误配:别人的同名歌、同一位歌手另一个剪辑(时长差太多)、现场版都不认;对上了这一条、但别的区写的也是拉丁字母
// (没有别的写法)也不认。两种都查全了,记成「没有别的写法」,不再问。
func TestLocalizedOriginalNoMismatch(t *testing.T) {
	f := &localizedFakeCatalog{
		search: map[string][]applemusicSong{
			"us||" + locArtist + " Salt Moon": {
				amSong("1700000020", "Salt Moon", "Harbor Echo", "Salt Moon", 180000, "USX012600020", "en-US"),
				amSong("1700000021", "Salt Moon", locArtist, "Salt Moon (Extended)", 240000, "CNA012600021", "zh-Hans-CN"),
				amSong("1700000022", "Salt Moon (Live)", locArtist, "Live at Pier", 181000, "CNA012600022", "zh-Hans-CN"),
			},
			"us||Salt Moon": {amSong("1700000020", "Salt Moon", "Harbor Echo", "Salt Moon", 180000, "USX012600020", "en-US")},
			"us||" + locArtist + " Blue Ferry": {
				amSong("1700000005", "Blue Ferry", locArtist, "Blue Ferry - Single", 205000, "CNA012600005", "zh-Hans-CN"),
			},
		},
		ids: map[string]applemusicSong{
			"cn|1700000005": amSong("1700000005", "Blue Ferry", locArtist, "Blue Ferry - Single", 205000, "CNA012600005", "zh-Hans-CN"),
			"tw|1700000005": amSong("1700000005", "Blue Ferry", locArtist, "Blue Ferry - Single", 205000, "CNA012600005", "zh-Hans-CN"),
		},
	}
	withLocalizedLive(t, f)
	ctx := qqRoundCtx()
	if orig, ok := lookupLocalizedOriginal(ctx, locArtist, "Salt Moon", "Salt Moon - Single", 180, ""); ok {
		t.Fatalf("同名的别人那首、另一个剪辑、现场版都不该认: %+v", orig)
	}
	for _, r := range f.requests() {
		if !strings.HasPrefix(r, "search ") {
			t.Errorf("没对上这一条就不该按 id / ISRC 问: %q", r)
		}
	}
	if orig, ok := lookupLocalizedOriginal(ctx, locArtist, "Blue Ferry", "Blue Ferry - Single", 205, ""); ok {
		t.Fatalf("别的区也写拉丁字母时没有原名可换: %+v", orig)
	}
	before := len(f.requests())
	if _, ok := lookupLocalizedOriginal(ctx, locArtist, "Blue Ferry", "Blue Ferry - Single", 205, ""); ok || len(f.requests()) != before {
		t.Errorf("查全了的「没有别的写法」该记住,不再发请求")
	}
	// 「Salt Moon」没在曲库里认出这一条、调用方也没给 ISRC:否定结论只在这个进程里记着(不带 ISRC 再问不发请求),不进学习表;
	// 认出了这一条(带着它的 ISRC)的「Blue Ferry」照记(22-exhaustive-search.md §2)。
	if o, checked := learnedLocalizedTitle(locArtist, "Salt Moon"); checked {
		t.Errorf("没认出这一条、也没有 ISRC 的否定结论不该进学习表: %+v", o)
	}
	if o, checked := learnedLocalizedTitle(locArtist, "Blue Ferry"); !checked || o.Title != "" || o.ISRC != "CNA012600005" {
		t.Errorf("认出了这一条的否定结论该带着它的 ISRC 记进学习表: checked=%v %+v", checked, o)
	}
	before = len(f.requests())
	if _, ok := lookupLocalizedOriginal(ctx, locArtist, "Salt Moon", "Salt Moon - Single", 180, ""); ok || len(f.requests()) != before {
		t.Errorf("不带 ISRC 再问「Salt Moon」该用这个进程里记着的结论,不发请求")
	}

	// 挑选本身:分不出是哪一条(专辑一样对得上、时长只差零点几秒)又是两份录音(ISRC 不同)时不认;同一份录音挂在两个发行下照认。
	a := amSong("1", "Salt Moon", locArtist, "Salt Moon", 180000, "CNA000000001", "zh-Hans-CN")
	b := amSong("2", "Salt Moon", locArtist, "Salt Moon", 180300, "CNA000000002", "zh-Hans-CN")
	if _, ok := pickLocalizedAppleSong([]applemusicSong{a, b}, locArtist, "Salt Moon", "Salt Moon", 180); ok {
		t.Error("两份录音分不开时不该认")
	}
	b.Attributes.Isrc = a.Attributes.Isrc
	if s, ok := pickLocalizedAppleSong([]applemusicSong{b, a}, locArtist, "Salt Moon", "Salt Moon", 180); !ok || s.ID != "1" {
		t.Errorf("同一份录音取时长最近的: ok=%v id=%q", ok, s.ID)
	}
}

// 什么时候问:西文歌(标签、正文、别名都没有中日韩的迹象)一个请求都不发;只有「账号在中文区」这种弱迹象时,首轮已经有能用的
// 候选就不问;首轮之前按原名试过了也不问。
func TestLocalizedOriginalGate(t *testing.T) {
	f := &localizedFakeCatalog{search: map[string][]applemusicSong{}}
	withLocalizedLive(t, f)
	ctx := qqRoundCtx()
	if _, ok := titleReverseLocalized(ctx, "Kite Runners", "Paper Planes", "Paper Planes - Single", 200, nil, "", false); ok || len(f.requests()) != 0 {
		t.Fatalf("没有迹象不该问: %q", f.requests())
	}
	localizedUserStorefront = func() string { return "cn" }
	usable := []scoredLyricCandidateResult{{Source: "lrclib", Score: 300}}
	if _, ok := titleReverseLocalized(withLocalizedCandidateHints(ctx, usable), "Kite Runners", "Paper Planes", "Paper Planes - Single", 200, nil, "", false); ok || len(f.requests()) != 0 {
		t.Fatalf("只有弱迹象、首轮有能用的候选时不该问: %q", f.requests())
	}
	if _, ok := titleReverseLocalized(withLocalizedCandidateHints(ctx, nil), "Kite Runners", "Paper Planes", "Paper Planes - Single", 200, nil, "", false); ok || len(f.requests()) == 0 {
		t.Fatalf("弱迹象、首轮一个能用的都没有时该问一次: %q", f.requests())
	}
	n := len(f.requests())
	if _, ok := titleReverseLocalized(withLocalizedOriginalTried(ctx), locArtist, "Glass Lighthouse", "", 237, nil, "", false); ok || len(f.requests()) != n {
		t.Errorf("首轮之前按原名试过了,不该再问")
	}
	if _, ok := titleReverseLocalized(ctx, locArtist, "玻璃灯塔", "", 237, nil, "", false); ok || len(f.requests()) != n {
		t.Errorf("本地歌名带汉字时不该问")
	}
	if hints := localizedTitleHints(ctx, locArtist, "Glass Lighthouse", "", nil, "", false); strings.Join(hints, ",") != "tags,storefront" {
		t.Errorf("迹象: %q", hints)
	}
	// 别的源报的中文歌名:判废的(多半是别的歌)不算,认出了这首、只是没词的算。
	localizedUserStorefront = func() string { return "us" }
	rejected := []scoredLyricCandidateResult{{Source: "qq", Score: -1, Title: "别的歌"}}
	if hints := localizedTitleHints(withLocalizedCandidateHints(ctx, rejected), "Kite Runners", "Paper Planes", "", nil, "", false); len(hints) != 0 {
		t.Errorf("判废的候选不该算迹象: %q", hints)
	}
	noLyrics := []scoredLyricCandidateResult{{Source: "qq", Score: -1, TrackFoundNoLyrics: true, Title: "纸飞机"}}
	if hints := localizedTitleHints(withLocalizedCandidateHints(ctx, noLyrics), "Kite Runners", "Paper Planes", "", nil, "", false); strings.Join(hints, ",") != "candidates" {
		t.Errorf("认出了这首、只是没词的该算: %q", hints)
	}
}

// 问哪几个区:按某个区的英文标签搜到的,那个区排第一;按语种排中文区;不报语种按标签文字猜;报英文的不问。
func TestLocalizedTargetStorefronts(t *testing.T) {
	for _, c := range []struct {
		name, locale, artist string
		searched             applemusicSearchVariant
		matched              bool
		want                 string
	}{
		{"美区默认语言搜到、简体", "zh-Hans-CN", locArtist, applemusicSearchVariant{"us", ""}, true, "cn,tw,hk"},
		{"繁体", "zh-Hant-TW", locArtist, applemusicSearchVariant{"us", ""}, true, "tw,hk,cn"},
		{"中国区英文标签搜到", "zh-Hans-CN", locArtist, applemusicSearchVariant{"cn", "en-GB"}, true, "cn,tw,hk"},
		{"台区默认语言搜到的就是译名:台区不问", "zh-Hant-TW", locArtist, applemusicSearchVariant{"tw", ""}, true, "hk,cn"},
		{"日文", "ja", "Akari", applemusicSearchVariant{"us", ""}, true, "jp"},
		{"英文歌不问", "en-US", locArtist, applemusicSearchVariant{"us", ""}, true, ""},
		{"没报语种、标签里有假名", "", "あかり Akari", applemusicSearchVariant{}, false, "jp,cn,tw"},
		{"没报语种", "", locArtist, applemusicSearchVariant{}, false, "cn,tw,jp"},
	} {
		if got := strings.Join(localizedTargetStorefronts(c.locale, c.artist, "", c.searched, c.matched), ","); got != c.want {
			t.Errorf("%s: got %q, want %q", c.name, got, c.want)
		}
	}
}

// localizedOnlyDeezer:只开 Deezer 这一个源,按给定的歌名回一份合成的词(别的歌名回空);记下每次问的署名、歌名、ISRC。
func localizedOnlyDeezer(t *testing.T, answers map[string]string) func() []string {
	t.Helper()
	saved := features()
	t.Cleanup(func() { setFeatures(saved) })
	resetDeezerCacheForTest(t)
	featuresRef().LyricsSources = map[string]bool{"deezer": true}
	var mu sync.Mutex
	var calls []string
	deezerResolve = func(ctx context.Context, artist, title, album string, durationSecs float64, isrc string) deezerResult {
		mu.Lock()
		calls = append(calls, artist+"|"+title+"|"+isrc)
		mu.Unlock()
		origArtist, ok := answers[title]
		if !ok {
			return deezerResult{}
		}
		var b strings.Builder
		for i := 0; i < 12; i++ {
			fmt.Fprintf(&b, "[%02d:%02d.00]synthetic line %d\n", (5+i*19)/60, (5+i*19)%60, i+1)
		}
		return deezerResult{lyrics: strings.TrimSpace(b.String()), title: title, artist: origArtist, durationSecs: durationSecs}
	}
	return func() []string {
		mu.Lock()
		defer mu.Unlock()
		return append([]string(nil), calls...)
	}
}

// 学到之后:同一首重搜时首轮之前直接按原名问(不再拿译名白问一轮,也不再问 Apple);同一歌手的另一首(学习表里没有)首轮之前
// 先查它的原名,查到了同样直接按原名问,并记进学习表。候选打上按原名搜到的记号,条目据此记下原名。
func TestLocalizedOriginalLearnedPreRound(t *testing.T) {
	f := &localizedFakeCatalog{
		search: map[string][]applemusicSong{
			"us||" + locArtist + " Paper Comet": {amSong("1700000002", "Paper Comet", locArtist, "Paper Comet - Single", 201000, "CNA012600002", "zh-Hans-CN")},
		},
		ids: map[string]applemusicSong{
			"cn|1700000002": amSong("1700000002", "纸彗星", locOrigArt, "纸彗星 - Single", 201000, "CNA012600002", "zh-Hans-CN"),
		},
	}
	withLocalizedLive(t, f)
	calls := localizedOnlyDeezer(t, map[string]string{"玻璃灯塔": locOrigArt, "纸彗星": locOrigArt})
	localizedMu.Lock()
	localizedTitles[localizedSongKey(locArtist, "Glass Lighthouse")] = localizedOriginal{Title: "玻璃灯塔", Artist: locOrigArt,
		ISRC: "CNA012600001", Via: localizedViaAppleID, At: time.Now().Unix()}
	localizedMu.Unlock()

	_, results := scoredLyricCandidatesStreaming(context.Background(), locArtist, "Glass Lighthouse", "Glass Lighthouse - Single", 237, nil)
	if !hasUsableLyricCandidate(results) || results[0].RetryMethod != lyricQueryReasonTitleLocalized ||
		results[0].RetriedTitle != "玻璃灯塔" || results[0].RetriedArtist != locOrigArt {
		t.Fatalf("记着原名的这首该直接按原名配上: %+v", results)
	}
	if got := calls(); strings.Join(got, ",") != locOrigArt+"|玻璃灯塔|CNA012600001" {
		t.Errorf("只该按原名问一次(带着 ISRC),不再拿译名问: %q", got)
	}
	if len(f.requests()) != 0 {
		t.Errorf("学习表里有的不该再问 Apple: %q", f.requests())
	}
	var e enrichEntry
	e.noteLyricsOriginalName(results)
	if e.LyricsOriginalTitle != "玻璃灯塔" || e.LyricsOriginalArtist != locOrigArt {
		t.Errorf("条目该记下原名: %q / %q", e.LyricsOriginalTitle, e.LyricsOriginalArtist)
	}

	_, results = scoredLyricCandidatesStreaming(context.Background(), locArtist, "Paper Comet", "Paper Comet - Single", 201, nil)
	if !hasUsableLyricCandidate(results) || results[0].RetriedTitle != "纸彗星" {
		t.Fatalf("同一歌手的另一首该先查原名、直接按原名配上: %+v", results)
	}
	got := calls()
	if strings.Join(got[1:], ",") != locOrigArt+"|纸彗星|CNA012600002" {
		t.Errorf("另一首也只按原名问一次: %q", got)
	}
	if want := "search us||" + locArtist + " Paper Comet,ids cn|1700000002"; strings.Join(f.requests(), ",") != want {
		t.Errorf("Apple 请求: %q", f.requests())
	}
	if o, checked := learnedLocalizedTitle(locArtist, "Paper Comet"); !checked || o.Title != "纸彗星" {
		t.Errorf("配上之后该记进学习表: %+v", o)
	}

	// 学习表丢了、条目上还记着原名(lyrics_original_title):照样首轮之前直接按它问。
	enrichMu.Lock()
	savedCache := enrichCache
	enrichCache = map[string]enrichEntry{enrichKey("北岸 Northshore", "Winter Letters", "Winter Letters - Single"): {
		LyricsOriginalTitle: "冬日信箋", LyricsOriginalArtist: "北岸"}}
	enrichMu.Unlock()
	t.Cleanup(func() {
		enrichMu.Lock()
		enrichCache = savedCache
		enrichMu.Unlock()
	})
	calls = localizedOnlyDeezer(t, map[string]string{"冬日信箋": "北岸"})
	_, results = scoredLyricCandidatesStreaming(context.Background(), "北岸 Northshore", "Winter Letters", "Winter Letters - Single", 214, nil)
	if !hasUsableLyricCandidate(results) || results[0].RetriedTitle != "冬日信箋" {
		t.Fatalf("条目上记着的原名该直接用上: %+v", results)
	}
	if got := calls(); strings.Join(got, ",") != "北岸|冬日信箋|" {
		t.Errorf("只按原名问一次: %q", got)
	}

	// 不是这位歌手的歌、也没记过原名:首轮之前那一步什么都不做(不问 Apple、不重入),照常按本地歌名走首轮。
	// (只调这一步:整条链往下走到救急轮会去问别的联网来路,单测里不跑。)
	before := len(calls())
	if _, _, _, ok := localizedOriginalPreRound(context.Background(), "Kite Runners", "Paper Planes", "Paper Planes - Single", 200, nil); ok ||
		len(calls()) != before {
		t.Errorf("没有原名的歌首轮之前不该重入: ok=%v calls=%q", ok, calls())
	}
	if want := "search us||" + locArtist + " Paper Comet,ids cn|1700000002"; strings.Join(f.requests(), ",") != want {
		t.Errorf("西文歌不该问 Apple: %q", f.requests())
	}
	// 重入那一轮(或别的补查轮)里不再套一层:ctx 上带着查询来路时这一步不走。
	if _, _, _, ok := localizedOriginalPreRound(withLyricQueryReason(context.Background(), lyricQueryReasonAliasRescue),
		locArtist, "Glass Lighthouse", "Glass Lighthouse - Single", 237, nil); ok {
		t.Error("补查轮里不该再按原名重入")
	}
}

// 学习表落盘:写回前读回盘上那份按时刻合并(手动搜索是另一个进程,也会往里记);读回来跟写进去的一样。
func TestLocalizedTitlesPersist(t *testing.T) {
	withLocalizedLive(t, &localizedFakeCatalog{})
	path := filepath.Join(t.TempDir(), "localized-titles.json")
	other := localizedTitlesFile{Version: localizedTitlesVersion, Songs: map[string]localizedOriginal{
		"another|song": {Title: "另一首", At: 100},
	}}
	b, _ := json.Marshal(other)
	if err := os.WriteFile(path, b, 0o600); err != nil {
		t.Fatal(err)
	}
	loadLocalizedTitles(path)
	if o, checked := learnedLocalizedTitle("Another", "Song"); !checked || o.Title != "另一首" {
		t.Fatalf("读进来的表该能查到(键按 normLoose 算): checked=%v %+v", checked, o)
	}
	localizedMu.Lock()
	localizedTitles = map[string]localizedOriginal{}
	localizedMu.Unlock()
	confirmLocalizedOriginal(locArtist, "Glass Lighthouse", localizedOriginal{Title: "玻璃灯塔", Artist: locOrigArt},
		[]scoredLyricCandidateResult{{Source: "qq", Score: 500, RetryMethod: lyricQueryReasonTitleLocalized}})
	got := readLocalizedTitles(path)
	if got["another|song"].Title != "另一首" || got[localizedSongKey(locArtist, "Glass Lighthouse")].Title != "玻璃灯塔" {
		t.Errorf("盘上那份该合并进来: %+v", got)
	}
	confirmLocalizedOriginal(locArtist, "Salt Moon", localizedOriginal{Title: "盐月"},
		[]scoredLyricCandidateResult{{Source: "qq", Score: -1, RetryMethod: lyricQueryReasonTitleLocalized}})
	if _, ok := readLocalizedTitles(path)[localizedSongKey(locArtist, "Salt Moon")]; ok {
		t.Error("按原名那一轮一条被认可的都没有,不该记")
	}
}

// 接线守卫:首轮之前那一步、标题反查最先那一路、按原名那一轮挂 ISRC、学到之后记表、各写入口记条目、各进程读学习表。
func TestLocalizedOriginalIsWired(t *testing.T) {
	read := func(name string) string {
		b, err := os.ReadFile(name)
		if err != nil {
			t.Fatal(err)
		}
		return string(b)
	}
	enrich := read("enrich.go")
	for _, n := range []string{
		"ctx, preNe, preResults, preOK := localizedOriginalPreRound(ctx, artist, title, album, durationSecs, onUpdate)",
		"titleCtx = localizedRoundISRC(titleCtx, retryMethod, artist, title, album)",
		"confirmLocalizedOriginalFromMemo(artist, title, album, results)",
		"ctx = withLocalizedCandidateHints(ctx, results)",
	} {
		if !containsCode(enrich, n) {
			t.Errorf("enrich.go 缺 %q", n)
		}
	}
	if n := strings.Count(enrich, "e.noteLyricsOriginalName(scored)"); n != 3 {
		t.Errorf("首次解析、升级重试、重评三处写条目都要记原名,找到 %d 处", n)
	}
	if !containsCode(read("titlereverse.go"), "if orig, ok := titleReverseLocalized(ctx, artist, title, album, durationSecs, samples, isrc, chinese); ok {") {
		t.Error("titlereverse.go 缺找原名那一路")
	}
	for _, name := range []string{"main.go", "searchcli.go", "resynclyricscli.go"} {
		if !containsCode(read(name), "loadLocalizedTitles(localizedTitlesFilePath())") {
			t.Errorf("%s 没读学习表", name)
		}
	}
}
