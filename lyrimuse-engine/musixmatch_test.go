package main

import (
	"context"
	"encoding/json"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// 录下来的应答(testdata/musixmatch,2026-11-29 实测 Ed Sheeran《Perfect》,只留前几行):macro.subtitles.get 一次带回匹配、逐行、
// 纯文本、逐字;crowd.track.translations.get 带回中文社区译文。
func readMusixmatchFixture(t *testing.T, name string) []byte {
	t.Helper()
	b, err := os.ReadFile(filepath.Join("testdata", "musixmatch", name))
	if err != nil {
		t.Fatal(err)
	}
	return b
}

func TestParseMusixmatchMacroRecorded(t *testing.T) {
	m, ok := parseMusixmatchMacro(readMusixmatchFixture(t, "macro-perfect.json"))
	if !ok {
		t.Fatal("录下来的 macro 应答没认出曲目")
	}
	if m.match.trackID != 472658206 || m.match.title != "Perfect" || m.match.artist != "Ed Sheeran" || m.match.album != "÷ (Deluxe)" {
		t.Errorf("匹配到的曲目: %+v", m.match)
	}
	if m.match.isrc != "GBAHS1700024" || m.match.durationSecs != 263 || !m.match.hasRichsync || m.match.instrumental {
		t.Errorf("ISRC / 时长 / 逐字标记: %+v", m.match)
	}
	if !strings.HasPrefix(m.match.cover, "https://s.mxmcdn.net/") || !strings.HasSuffix(m.match.cover, "_500_500.jpg") {
		t.Errorf("800 档为空时用 500 档封面: %q", m.match.cover)
	}
	if !strings.HasPrefix(m.lrc, "[00:02.96] Amber birch cedar dune ember fern\n") || m.subLength != 263 || m.lrcLang != "en" {
		t.Errorf("逐行: lang=%q len=%v %q", m.lrcLang, m.subLength, m.lrc)
	}
	if m.plain != "" {
		t.Errorf("有逐行时不带纯文本: %q", m.plain)
	}
	if len(m.songwriters) != 1 || m.songwriters[0] != "Ed Sheeran" {
		t.Errorf("词曲作者: %v", m.songwriters)
	}
	if !m.hasTranslation("zht") || !m.hasTranslation("ZHO") || m.hasTranslation("kor") || m.subFailed {
		t.Errorf("译文可用状态: %v subFailed=%v", m.trTo, m.subFailed)
	}
	// 逐字:行头、词都是整曲绝对毫秒(ts + o),空白并进前一个词,词尾取下一个非空白词条的开始,最后一个词到行末 te。
	first := strings.SplitN(m.yrc, "\n", 2)[0]
	want := "[2960,4449](2960,100,0)Amber (3060,330,0)birch (3390,80,0)cedar (3470,2390,0)dune (5860,110,0)ember (5970,1439,0)fern"
	if first != want {
		t.Errorf("richsync 第一行转成的 YRC:\n got %s\nwant %s", first, want)
	}
	if n := strings.Count(strings.TrimSpace(m.yrc), "\n") + 1; n != 3 {
		t.Errorf("三行 richsync 该转出三行 YRC,实际 %d 行:\n%s", n, m.yrc)
	}
}

// 逐字那一块:限流 / 验证码这类没问成标成不完整(不进缓存);404 是这首没有,不算。
func TestParseMusixmatchMacroRichsyncStatus(t *testing.T) {
	var fixture map[string]any
	if err := json.Unmarshal(readMusixmatchFixture(t, "macro-perfect.json"), &fixture); err != nil {
		t.Fatal(err)
	}
	calls := fixture["message"].(map[string]any)["body"].(map[string]any)["macro_calls"].(map[string]any)
	for code, wantFailed := range map[int]bool{401: true, 404: false, 503: true} {
		calls["track.richsync.get"] = map[string]any{"message": map[string]any{"header": map[string]any{"status_code": code}, "body": ""}}
		raw, _ := json.Marshal(fixture)
		m, ok := parseMusixmatchMacro(raw)
		if !ok || m.yrc != "" || m.subFailed != wantFailed {
			t.Errorf("richsync %d: ok=%v yrc=%q subFailed=%v,期望 subFailed=%v", code, ok, m.yrc, m.subFailed, wantFailed)
		}
	}
	if _, ok := parseMusixmatchMacro([]byte(`{"message":{"body":{"macro_calls":{"matcher.track.get":{"message":{"header":{"status_code":404}}}}}}}`)); ok {
		t.Error("matcher 没认出曲目时应返回 ok=false")
	}
}

// 只有词、没人做时间轴(has_subtitles=0)的曲目:纯文本交出去;受限的不收。纯音乐行(instrumental=1、没字幕没词)记成纯音乐。
func TestParseMusixmatchMacroPlainAndInstrumental(t *testing.T) {
	wrap := func(code int, body any) map[string]any {
		return map[string]any{"message": map[string]any{"header": map[string]any{"status_code": code}, "body": body}}
	}
	build := func(track map[string]any, lyrics map[string]any) []byte {
		calls := map[string]any{
			"matcher.track.get":   wrap(200, map[string]any{"track": track}),
			"track.subtitles.get": wrap(404, ""),
			"track.richsync.get":  wrap(404, ""),
		}
		if lyrics != nil {
			calls["track.lyrics.get"] = wrap(200, map[string]any{"lyrics": lyrics})
		} else {
			calls["track.lyrics.get"] = wrap(404, "")
		}
		b, _ := json.Marshal(wrap(200, map[string]any{"macro_calls": calls}))
		return b
	}
	track := map[string]any{"track_id": 7, "track_name": "Song", "artist_name": "Singer", "has_subtitles": 0, "has_lyrics": 1, "has_richsync": 0}
	m, ok := parseMusixmatchMacro(build(track, map[string]any{"lyrics_body": "line one\nline two\n\n(1409618012345)", "lyrics_language": "en"}))
	if !ok || m.lrc != "" || m.plain != "line one\nline two" || m.lrcLang != "en" {
		t.Errorf("纯文本: ok=%v lrc=%q plain=%q", ok, m.lrc, m.plain)
	}
	if m, _ := parseMusixmatchMacro(build(track, map[string]any{"lyrics_body": "line one", "restricted": 1})); m.plain != "" {
		t.Errorf("受限的纯文本不收: %q", m.plain)
	}
	inst := map[string]any{"track_id": 8, "track_name": "Interlude", "artist_name": "Band", "has_subtitles": 0, "has_lyrics": 0, "instrumental": 1}
	if m, ok := parseMusixmatchMacro(build(inst, nil)); !ok || !m.match.instrumental || m.lrc != "" || m.plain != "" {
		t.Errorf("纯音乐: ok=%v %+v", ok, m)
	}
	// 有词的那一行哪怕标了 instrumental,也不算纯音乐。
	track["instrumental"] = 1
	if m, _ := parseMusixmatchMacro(build(track, map[string]any{"lyrics_body": "words"})); m.match.instrumental {
		t.Error("有词的行不当纯音乐")
	}
}

func TestMusixmatchTranslationsRecorded(t *testing.T) {
	m, _ := parseMusixmatchMacro(readMusixmatchFixture(t, "macro-perfect.json"))
	tr := parseMusixmatchTranslations(context.Background(), readMusixmatchFixture(t, "translations-perfect-zh.json"), m.lrc)
	want := "[00:02.96]山水木火土日月星山云风花\n[00:10.28]草风云，石田江山土河湖海风天地\n[00:17.69]山水木火土日人心，土日手口目耳手云人心\n"
	if tr != want {
		t.Errorf("译文按原文的时间戳贴回:\n got %q\nwant %q", tr, want)
	}
	// 没问成(401 / 5xx)记一次子请求失败,结果不进缓存。
	ctx, sub := withLyricSubFetch(context.Background())
	if got := parseMusixmatchTranslations(ctx, []byte(`{"message":{"header":{"status_code":401,"hint":"captcha"},"body":""}}`), m.lrc); got != "" || sub.complete(ctx) {
		t.Errorf("被拒的译文请求: %q complete=%v", got, sub.complete(ctx))
	}
	ctx, sub = withLyricSubFetch(context.Background())
	if got := parseMusixmatchTranslations(ctx, []byte(`{"message":{"header":{"status_code":404},"body":""}}`), m.lrc); got != "" || !sub.complete(ctx) {
		t.Errorf("404 是这首没有,不算没问成: %q complete=%v", got, sub.complete(ctx))
	}
}

func TestMusixmatchTranslationForPrefersExactLine(t *testing.T) {
	items := []musixmatchTranslationItem{}
	add := func(matched, desc string) {
		var it musixmatchTranslationItem
		it.Translation.SubtitleMatchedLine, it.Translation.Description = matched, desc
		items = append(items, it)
	}
	add("Amber dune willow", "山风竹")
	add("Amber dune willow elm", "山风竹米羊")
	add("Oh", "哦")
	if got := musixmatchTranslationFor("Amber dune willow elm", items); got != "山风竹米羊" {
		t.Errorf("逐字相等的那条优先: %q", got)
	}
	if got := musixmatchTranslationFor("Oh my god", items); got != "" {
		t.Errorf("太短的子串说明不了是同一句: %q", got)
	}
}

func TestMusixmatchWantsTranslation(t *testing.T) {
	en := "[00:01.00]Hello from the other side\n[00:05.00]I must have called"
	zh := "[00:01.00]我在这里等你\n[00:05.00]一直到天亮"
	for _, c := range []struct {
		lang, lrc, target string
		want              bool
	}{
		{"en", en, "zh", true},
		{"en", en, "en", false}, // 原文就是目标语言
		{"", en, "", false},     // 没设目标语言
		{"zh", zh, "zh-Hans", false},
		{"", zh, "zh", false}, // 没标语言、正文本来就是中文
		{"", zh, "en", true},
		{"es", en, "en-US", true},
	} {
		if got := musixmatchWantsTranslation(c.lang, c.lrc, c.target); got != c.want {
			t.Errorf("musixmatchWantsTranslation(%q, …, %q) = %v, want %v", c.lang, c.target, got, c.want)
		}
	}
}

func TestMusixmatchWriters(t *testing.T) {
	for in, want := range map[string]string{
		"Writer(s): Ed Sheeran\n":                          "Ed Sheeran",
		"Writer(s): Amy Wadge, Ed Sheeran / Foy Vance & X": "Amy Wadge|Ed Sheeran|Foy Vance|X",
		"Copyright: Sony\nWriter(s): A、B\n":                "A|B",
		"Lyrics powered by www.musixmatch.com":             "",
	} {
		if got := strings.Join(musixmatchWriters(in), "|"); got != want {
			t.Errorf("musixmatchWriters(%q) = %q, want %q", in, got, want)
		}
	}
}

// 整句只算一个词的 richsync 是行级时间,不当逐字。
func TestMusixmatchRichsyncLineLevel(t *testing.T) {
	line := func(text string) musixmatchRichsyncLine {
		return musixmatchRichsyncLine{Ts: 1, Te: 3, L: []musixmatchRichsyncWord{{C: text, O: 0}}}
	}
	var whole []musixmatchRichsyncLine
	for _, s := range []string{"我在这里等你", "一直到天亮", "风吹过的街", "你说的再见", "不再回来了"} {
		whole = append(whole, line(s))
	}
	if !musixmatchRichsyncIsLineLevel(whole) {
		t.Error("五行整句一个词元的该判成行级")
	}
	raw, _ := json.Marshal(whole)
	if musixmatchRichsyncBodyToYRC(string(raw)) != "" {
		t.Error("行级的 richsync 不转 YRC")
	}
	var words []musixmatchRichsyncLine
	for range 5 {
		words = append(words, musixmatchRichsyncLine{Ts: 1, Te: 3, L: []musixmatchRichsyncWord{{C: "Hello", O: 0}, {C: " ", O: 0.4}, {C: "there", O: 0.5}}})
	}
	if musixmatchRichsyncIsLineLevel(words) {
		t.Error("一行好几个词的是逐字")
	}
}

// 行首就是空白的给下一个词当前缀;没有词条的行只写行头。
func TestRichsyncToYRCEdges(t *testing.T) {
	got := richsyncToYRC([]musixmatchRichsyncLine{
		{Ts: 10.5, Te: 12, L: []musixmatchRichsyncWord{{C: " ", O: 0}, {C: "Go", O: 0.2}, {C: "!", O: 0.9}}},
		{Ts: 20, Te: 21},
	})
	want := "[10500,1500](10700,700,0) Go(11400,600,0)!\n[20000,1000]\n"
	if got != want {
		t.Errorf("got %q\nwant %q", got, want)
	}
}

func TestSanitizeMusixmatchPlainLyrics(t *testing.T) {
	in := "Line one\nLine two (x2)\n\n******* This Lyrics is NOT for Commercial use *******\n(1409618012345)"
	if got := sanitizeMusixmatchPlainLyrics(in); got != "Line one\nLine two (x2)" {
		t.Errorf("水印和它后面的都不要: %q", got)
	}
	if got := sanitizeMusixmatchPlainLyrics("Count (2)\nAgain (123)"); got != "Count (2)\nAgain (123)" {
		t.Errorf("(2) 这类标注不是追踪号: %q", got)
	}
}

func TestMusixmatchIDDurationFits(t *testing.T) {
	for _, c := range []struct {
		local, src float64
		want       bool
	}{{194, 194, true}, {194, 197, true}, {194, 198, false}, {400, 407, true}, {400, 409, false}, {0, 200, false}, {200, 0, false}} {
		if got := musixmatchIDDurationFits(c.local, c.src); got != c.want {
			t.Errorf("musixmatchIDDurationFits(%v, %v) = %v, want %v", c.local, c.src, got, c.want)
		}
	}
}

// resetMusixmatchStateForTest 清掉进程级的 token、缓存、失败原因、主机偏好,用例结束再清一次。
func resetMusixmatchStateForTest(t *testing.T) {
	t.Helper()
	reset := func() {
		musixmatchTokenMu.Lock()
		musixmatchToken, musixmatchTokenExpiry = "", time.Time{}
		musixmatchLastToken, musixmatchLastTokenAt = "", time.Time{}
		musixmatchFetchFailedAt = time.Time{}
		musixmatchTokenMu.Unlock()
		musixmatchMu.Lock()
		musixmatchCache = map[string]musixmatchResult{}
		musixmatchMu.Unlock()
		musixmatchHostMu.Lock()
		musixmatchPreferBase, musixmatchPreferUntil = "", time.Time{}
		musixmatchHostMu.Unlock()
		musixmatchSetLastFailureReason("")
		musixmatchDoFetchToken = nil
	}
	reset()
	t.Cleanup(reset)
	t.Setenv("LYRIMUSE_CACHE_DIR", t.TempDir())
}

// withMusixmatchFake:Musixmatch 两台主机的请求都落到本地假服务器(主机名照旧,经共享传输层改道),token.get 也在这里答。
func withMusixmatchFake(t *testing.T, handle func(r *http.Request, action string) (int, string)) *kgFake {
	t.Helper()
	resetMusixmatchStateForTest(t)
	return withKugouFakeReq(t, func(r *http.Request, target string) (int, string) {
		action := target[strings.LastIndex(target, "/")+1:]
		if action == "token.get" {
			return http.StatusOK, `{"message":{"header":{"status_code":200},"body":{"user_token":"2611290f0e3c4a5b6c7d8e9fa0b1c2d3e4f5a6b7c8d9e0f1a2b3c4d5e6f7"}}}`
		}
		return handle(r, action)
	})
}

const mxmMainHost = "https://apic-appmobile.musixmatch.com/ws/1.1/"

// 整条:没有平台 ID 时只发一次按名字的 macro,再为中文目标语言要一次译文;结果带逐字(绝对毫秒)、译文、ISRC、作者;
// token 落盘,第二次进程内命中缓存一个请求都不发。
func TestMusixmatchLyricEndToEnd(t *testing.T) {
	macro := readMusixmatchFixture(t, "macro-perfect.json")
	trans := readMusixmatchFixture(t, "translations-perfect-zh.json")
	var macroQuery, trLang string
	f := withMusixmatchFake(t, func(r *http.Request, action string) (int, string) {
		switch action {
		case "macro.subtitles.get":
			macroQuery = r.URL.RawQuery
			return http.StatusOK, string(macro)
		case "crowd.track.translations.get":
			trLang = r.URL.Query().Get("selected_language")
			return http.StatusOK, string(trans)
		}
		return http.StatusNotFound, ""
	})
	ctx := qqRoundCtx()
	r := musixmatchLyric(ctx, "Ed Sheeran", "Perfect", 263, "zh", "")
	if r.lrc == "" || r.yrc == "" || r.plainOnly || r.instrumental {
		t.Fatalf("该拿到逐行 + 逐字: %+v", r)
	}
	if !strings.Contains(r.yrc, "(2960,100,0)Amber ") {
		t.Errorf("逐字是整曲绝对毫秒: %q", r.yrc)
	}
	if r.trLang != "zh" || !strings.HasPrefix(r.tr, "[00:02.96]山水木火土日月星山云风花\n") || trLang != "zh" {
		t.Errorf("中文社区译文: lang=%q 请求的=%q %q", r.trLang, trLang, r.tr)
	}
	if r.isrc != "GBAHS1700024" || r.durationSecs != 263 || r.title != "Perfect" || len(r.songwriters) != 1 {
		t.Errorf("元数据: %+v", r)
	}
	for _, want := range []string{"q_track=Perfect", "q_artist=Ed+Sheeran", "q_duration=263", "f_subtitle_length=263",
		"optional_calls=track.richsync", "app_id=mac-ios-v2.0", "usertoken="} {
		if !strings.Contains(macroQuery, want) {
			t.Errorf("macro 请求缺 %s: %s", want, macroQuery)
		}
	}
	if n := f.count(mxmMainHost + "macro.subtitles.get"); n != 1 {
		t.Errorf("一首歌一次 macro,实际 %d 次", n)
	}
	if n := f.count(mxmMainHost + "track.search"); n != 0 {
		t.Errorf("不再走 track.search: %d", n)
	}
	b, err := os.ReadFile(musixmatchTokenPath())
	if err != nil || !strings.Contains(string(b), `"token":"2611290f`) {
		t.Errorf("token 该落盘: %v %s", err, b)
	}
	again := musixmatchLyric(ctx, "Ed Sheeran", "Perfect", 263, "zh", "")
	if again.lrc != r.lrc || f.count(mxmMainHost+"macro.subtitles.get") != 1 || f.count(mxmMainHost+"token.get") != 1 {
		t.Errorf("同一首第二次命中进程内缓存,不再请求: macro=%d token=%d", f.count(mxmMainHost+"macro.subtitles.get"), f.count(mxmMainHost+"token.get"))
	}
}

// 原文就是目标语言时不要译文(省一个请求)。
func TestMusixmatchSkipsTranslationForSameLanguage(t *testing.T) {
	macro := readMusixmatchFixture(t, "macro-perfect.json")
	f := withMusixmatchFake(t, func(r *http.Request, action string) (int, string) {
		if action == "macro.subtitles.get" {
			return http.StatusOK, string(macro)
		}
		return http.StatusOK, `{"message":{"header":{"status_code":404},"body":""}}`
	})
	r := musixmatchLyric(qqRoundCtx(), "Ed Sheeran", "Perfect", 263, "en", "")
	if r.lrc == "" || r.tr != "" {
		t.Fatalf("%+v", r)
	}
	if n := f.count(mxmMainHost + "crowd.track.translations.get"); n != 0 {
		t.Errorf("英文歌、英文目标不该要译文: %d", n)
	}
}

// 按平台 ID 认出的那条,字幕曲长对不上本地时长(差 > 3 秒)就不收,退回按名字问;名字那一问拿回同一条也照样不收。
func TestMusixmatchIDPathRejectsDurationMismatch(t *testing.T) {
	macro := readMusixmatchFixture(t, "macro-perfect.json")
	var queries []string
	withMusixmatchFake(t, func(r *http.Request, action string) (int, string) {
		if action == "macro.subtitles.get" {
			queries = append(queries, r.URL.RawQuery)
			return http.StatusOK, string(macro)
		}
		return http.StatusOK, `{"message":{"header":{"status_code":404},"body":""}}`
	})
	ctx := withMusixmatchPlaybackIDs(qqRoundCtx(), "", "0tgVpDi06FyKpA1z0VMD4v")
	r := musixmatchLyric(ctx, "Ed Sheeran", "Perfect", 240, "en", "")
	if !r.empty() {
		t.Errorf("曲长 263 对不上本地 240,两条路都不收: %+v", r)
	}
	if len(queries) != 2 || !strings.Contains(queries[0], "track_spotify_id=0tgVpDi06FyKpA1z0VMD4v") || !strings.Contains(queries[1], "q_track=Perfect") {
		t.Errorf("先按 Spotify ID、再按名字: %v", queries)
	}
	// 时长对得上时按 ID 那一次就收下,不再按名字问。
	queries = nil
	musixmatchMu.Lock()
	musixmatchCache = map[string]musixmatchResult{}
	musixmatchMu.Unlock()
	if r := musixmatchLyric(ctx, "Ed Sheeran", "Perfect", 262, "en", ""); r.lrc == "" || len(queries) != 1 {
		t.Errorf("按 ID 收下: %d 次请求 %+v", len(queries), r)
	}
}

// 按名字问回来的不是这首歌(歌名对不上)就不要。
func TestMusixmatchNameGate(t *testing.T) {
	macro := readMusixmatchFixture(t, "macro-perfect.json")
	withMusixmatchFake(t, func(r *http.Request, action string) (int, string) {
		if action == "macro.subtitles.get" {
			return http.StatusOK, string(macro)
		}
		return http.StatusNotFound, ""
	})
	if r := musixmatchLyric(qqRoundCtx(), "Ed Sheeran", "Shape of You", 263, "en", ""); !r.empty() {
		t.Errorf("歌名对不上不收: %+v", r)
	}
	if r := musixmatchLyric(qqRoundCtx(), "Taylor Swift", "Perfect", 263, "en", ""); !r.empty() {
		t.Errorf("歌手对不上不收: %+v", r)
	}
}

// 数据接口回 401 + captcha:按源暂停(反爬拦截),记下失败原因;暂停期内一个请求都不发。
func TestMusixmatchCaptchaPausesSource(t *testing.T) {
	f := withMusixmatchFake(t, func(r *http.Request, action string) (int, string) {
		return http.StatusOK, `{"message":{"header":{"status_code":401,"hint":"captcha"},"body":""}}`
	})
	if r := musixmatchLyric(qqRoundCtx(), "Ed Sheeran", "Perfect", 263, "en", ""); !r.empty() {
		t.Fatalf("被拦下时没有结果: %+v", r)
	}
	if _, blocked := sharedLyricSourceBreaker().blockedFor(lyricSourceMusixmatch); !blocked {
		t.Error("被反爬拦下要按源暂停")
	}
	if musixmatchLastFailureReasonNow() != lyricFailureReasonMusixmatchRateLimited {
		t.Errorf("失败原因: %q", musixmatchLastFailureReasonNow())
	}
	before := f.count(mxmMainHost + "macro.subtitles.get")
	musixmatchLyric(qqRoundCtx(), "Ed Sheeran", "Thinking Out Loud", 281, "en", "")
	if after := f.count(mxmMainHost + "macro.subtitles.get"); after != before {
		t.Errorf("暂停期内不该再请求: %d → %d", before, after)
	}
}

// 数据接口说 token 失效(401 非 captcha,如 renew):内存和磁盘里的那个一起丢掉,不暂停整个源。
func TestMusixmatchRejectedTokenDropped(t *testing.T) {
	withMusixmatchFake(t, func(r *http.Request, action string) (int, string) {
		return http.StatusOK, `{"message":{"header":{"status_code":401,"hint":"renew"},"body":""}}`
	})
	musixmatchLyric(qqRoundCtx(), "Ed Sheeran", "Perfect", 263, "en", "")
	if musixmatchCachedToken() != "" || musixmatchStaleToken() != "" {
		t.Error("失效的 token 要丢掉")
	}
	if _, err := os.Stat(musixmatchTokenPath()); !os.IsNotExist(err) {
		t.Errorf("磁盘上的那份也删掉: %v", err)
	}
	if _, blocked := sharedLyricSourceBreaker().blockedFor(lyricSourceMusixmatch); blocked {
		t.Error("token 失效不是被反爬拦下,不暂停")
	}
}

// 磁盘上新鲜的 token 直接用,不去 token.get;占位值不认。
func TestMusixmatchTokenFromDisk(t *testing.T) {
	resetMusixmatchStateForTest(t)
	calls := 0
	musixmatchDoFetchToken = func(context.Context) string { calls++; return "fresh-from-network" }
	now := time.Now()
	musixmatchSaveTokenFile("disk-token-abc", now, now.Add(time.Hour))
	if got := musixmatchEnsureToken(context.Background()); got != "disk-token-abc" || calls != 0 {
		t.Errorf("新鲜的磁盘 token: %q,换 token %d 次", got, calls)
	}
	resetMusixmatchStateForTest(t)
	musixmatchDoFetchToken = func(context.Context) string { calls++; return "" }
	musixmatchSaveTokenFile("UpgradeOnlyUpgradeOnlyUpgradeOnly", now, now.Add(time.Hour))
	if got := musixmatchEnsureToken(context.Background()); got != "" || calls != 1 {
		t.Errorf("占位 token 不认、要去换: %q %d", got, calls)
	}
	// 换不到之后冷却期内不再去换。
	musixmatchEnsureToken(context.Background())
	if calls != 1 {
		t.Errorf("冷却期内不再换 token: %d", calls)
	}
}

// 进打分:逐字、译文(语言取请求时那个)、罗马音、作者、ISRC 都带进候选;纯音乐断言成为纯音乐标记。
func TestRankLyricSourceResultsMusixmatch(t *testing.T) {
	m, _ := parseMusixmatchMacro(readMusixmatchFixture(t, "macro-perfect.json"))
	tr := parseMusixmatchTranslations(context.Background(), readMusixmatchFixture(t, "translations-perfect-zh.json"), m.lrc)
	saved := featuresRef().LyricsTranslationLanguage
	featuresRef().LyricsTranslationLanguage = "zh"
	t.Cleanup(func() { featuresRef().LyricsTranslationLanguage = saved })
	raw := map[string]lyricSourceResult{"musixmatch": {source: "musixmatch", lyr: m.lrc, yrc: m.yrc, tr: tr, trLang: "zh",
		matchTitle: "Perfect", matchArtist: "Ed Sheeran", matchAlbum: "÷ (Deluxe)", srcDur: 263, isrc: "GBAHS1700024", songwriters: []string{"Ed Sheeran"}}}
	results := rankLyricSourceResults("Ed Sheeran", "Perfect", "÷", 263, raw)
	var got *scoredLyricCandidateResult
	for i := range results {
		if results[i].Source == "musixmatch" {
			got = &results[i]
		}
	}
	if got == nil {
		t.Fatalf("没有 musixmatch 候选: %+v", results)
	}
	if got.LyricsYRC == "" || !got.HasWordTiming || got.ISRC != "GBAHS1700024" || len(got.Songwriters) != 1 || got.SourceReportedDurationSecs != 263 {
		t.Errorf("逐字 / ISRC / 作者 / 自报时长: %+v", got)
	}
	if got.LyricsTrLang != "zh" || !strings.Contains(got.LyricsTr, "山水木火土日月星山云风花") {
		t.Errorf("译文: %q %q", got.LyricsTrLang, got.LyricsTr)
	}
	inst := rankLyricSourceResults("Band", "Interlude", "", 120, map[string]lyricSourceResult{
		"musixmatch": {source: "musixmatch", instrumental: true, matchTitle: "Interlude", matchArtist: "Band"}})
	if len(inst) != 1 || inst[0].Source != "musixmatch" || !inst[0].Instrumental || inst[0].Score != -1 {
		t.Errorf("纯音乐标记: %+v", inst)
	}
}
