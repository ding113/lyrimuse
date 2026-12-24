package main

import (
	"context"
	"net/http"
	"slices"
	"sync/atomic"
	"testing"
	"time"
)

func TestLyricsRecoveryCountsDistinctUnreachableSources(t *testing.T) {
	setupRescoreTest(t, []string{"netease", "qq", "kugou", "kuwo", "soda", "lrclib"}, nil)
	ctx, round := withLyricSourceRound(context.Background())
	fail := func(host string, err error) {
		t.Helper()
		req, _ := http.NewRequestWithContext(ctx, "GET", "https://"+host+"/search", nil)
		cli := &http.Client{Transport: roundTripFunc(func(*http.Request) (*http.Response, error) {
			return nil, err
		})}
		if _, got := doHTTPTrackedOnce(cli, req); got == nil {
			t.Fatal("模拟的连接失败没传回来")
		}
	}
	fail("music.163.com", context.DeadlineExceeded)
	fail("interface.music.163.com", context.DeadlineExceeded)
	fail("c.y.qq.com", context.DeadlineExceeded)
	fail("lrclib.net", context.Canceled)
	round.markSkippedBecause("soda", lyricSourceCooldownReasonRateLimited)
	round.markSkippedBecause("kuwo", lyricSourceCooldownReasonServerError)
	if got := round.networkMisses(); got != nil {
		t.Fatalf("同源重试、主动取消、限流和 HTTP 错误不能凑成断网: %v", got)
	}
	round.markSkippedBecause("kugou", lyricSourceCooldownReasonNetwork)
	if got := round.networkMisses(); !slices.Equal(got, []string{"netease", "qq", "kugou"}) {
		t.Fatalf("断网缺席的来源: %v", got)
	}
	round.markReached("qq")
	if got := round.networkMisses(); got != nil {
		t.Fatalf("同源补查成功后还在算失败: %v", got)
	}
}

func TestLyricsRecoveryWindow(t *testing.T) {
	now := time.Now()
	savedOK, savedBreaker := lastNetworkOK.Load(), sharedLyricSourceBreaker()
	defer func() { lastNetworkOK.Store(savedOK); setSharedLyricSourceBreaker(savedBreaker) }()
	b := newLyricSourceBreaker(func() time.Time { return now })
	setSharedLyricSourceBreaker(b)
	e := enrichEntry{TS: now.Unix(), Lyrics: bt("[00:01.00]amber"), LyricsSource: "applemusic",
		LyricsNetworkMisses: []string{"netease", "qq", "kugou"}}
	lastNetworkOK.Store(e.TS - 10)
	if lyricsRecoveryDue(e, now) || !lyricsRecoveryDue(e, now.Add(30*time.Second)) {
		t.Fatal("故障之前的成功不能提前唤醒,没有流量时留一次试探")
	}
	lastNetworkOK.Store(e.TS + 1)
	now = now.Add(2 * time.Second)
	if !lyricsRecoveryDue(e, now) {
		t.Fatal("网络已经恢复,不应等六小时")
	}
	for _, host := range []string{"music.163.com", "c.y.qq.com"} {
		b.observe(host, context.DeadlineExceeded, 0, "")
		b.observe(host, context.DeadlineExceeded, 0, "")
	}
	if lyricsRecoveryDue(e, now) {
		t.Fatal("主要来源还在冷却")
	}
	now = now.Add(31 * time.Second)
	if !lyricsRecoveryDue(e, now) {
		t.Fatal("冷却后应当再搜")
	}
	e.LyricsRetryTS = now.Unix()
	if lyricsRecoveryDue(e, now.Add(time.Minute)) {
		t.Fatal("试探仍然离线,不能不停重试")
	}
	lastNetworkOK.Store(now.Unix() + 1)
	if !lyricsRecoveryDue(e, now.Add(time.Minute)) {
		t.Fatal("试探之后恢复联网,要能再搜")
	}
	for _, protect := range []func(*enrichEntry){
		func(v *enrichEntry) { v.LyricsNetworkMisses = nil },
		func(v *enrichEntry) { v.LyricsRetryCount = 1 },
		func(v *enrichEntry) { v.LyricsYRC = bt("word timing") },
		func(v *enrichEntry) { v.ManualLyrics = true },
		func(v *enrichEntry) { v.ManualPickSHA = manualPickFingerprint(v.Lyrics.String()) },
		func(v *enrichEntry) { v.LyricsSourceChoice = "qq" },
		func(v *enrichEntry) { v.Instrumental = true },
		func(v *enrichEntry) { v.LyricsSource = importLyricsSource },
	} {
		v := e
		protect(&v)
		if lyricsRecoveryDue(v, now.Add(time.Minute)) {
			t.Fatal("已有逐字、用户选择、普通缺席或已经成功查过的条目不能快速重试")
		}
	}
}

func TestLyricsRecoveryDuringPlayback(t *testing.T) {
	withAggTestFeatures(t)
	setupRescoreTest(t, []string{"deezer", "musixmatch"}, nil)
	restoreEnrichPendingOnCleanup(t)
	resetMusixmatchStateForTest(t)
	featuresRef().LyricsMachineTranslation = false
	oldMx, oldOK := musixmatchResolve, lastNetworkOK.Load()
	t.Cleanup(func() { musixmatchResolve = oldMx; lastNetworkOK.Store(oldOK) })
	var calls atomic.Int32
	body := aggTestLRC(5000, aggTestLines...)
	deezerResolve = func(ctx context.Context, a, ti, al string, d float64, isrc string) deezerResult {
		lyricSourceRoundFrom(ctx).markReached("deezer")
		return deezerResult{lyrics: body, title: ti, artist: a, album: al, durationSecs: 60}
	}
	musixmatchResolve = func(ctx context.Context, a, ti string, d float64, trLang, isrc string) musixmatchResult {
		calls.Add(1)
		return musixmatchResult{lrc: body, yrc: aggTestYRC(5000, aggTestLines...), title: ti, artist: a, album: "Test Album", durationSecs: 60}
	}
	s := snapshot{Artist: rescoreTestArtist, Title: "Recovery Song", Album: "Test Album", Duration: 60, Playing: true}
	key := enrichKey(s.Artist, s.Title, s.Album)
	p := poller{cur: s, sess: &playSession{key: s.key(), meta: s}}
	now := time.Now()
	e := enrichEntry{Lyrics: bt(body), LyricsSource: "deezer", DurationSecs: 60, ResolvedDurationSecs: 60,
		LyricsScoringVersion: lyricsScoringVersion, LyricsScoringRevision: lyricsScoringRevision,
		TS: now.Unix() - 5, PeripheralTS: now.Unix(), LyricsNetworkMisses: []string{"musixmatch", "qq", "netease"}}
	enrichCache = map[string]enrichEntry{key: e}
	enrichPlayingKey.Store(&key)
	// 通过同一条 HTTP 观察路径模拟网络恢复,不向外发请求。
	lastNetworkOK.Store(0)
	p.retryInterruptedLyrics(now)
	if enrichInflight[key] {
		t.Fatal("离线时不应马上重搜")
	}
	req, _ := http.NewRequest("GET", "https://example.invalid/ping", nil)
	cli := &http.Client{Transport: roundTripFunc(func(req *http.Request) (*http.Response, error) {
		return &http.Response{StatusCode: http.StatusOK, Body: http.NoBody, Request: req}, nil
	})}
	resp, err := doHTTPTrackedOnce(cli, req)
	if err != nil {
		t.Fatal(err)
	}
	resp.Body.Close()
	if lyricsRecheckForLocked(key, e, lyricsRecheckScene{pinned: true}).recovery {
		t.Fatal("校准过的歌不重搜")
	}
	p.retryInterruptedLyrics(now)
	p.retryInterruptedLyrics(now)
	waitUntil(t, "网络恢复后当场补齐", func() bool {
		enrichMu.Lock()
		defer enrichMu.Unlock()
		return !enrichInflight[key]
	})
	p.retryInterruptedLyrics(now)
	got := enrichCache[key]
	if got.LyricsYRC.IsZero() || len(got.LyricsNetworkMisses) != 0 || calls.Load() != 1 || got.LyricsRetryCount != 1 {
		t.Fatalf("应当只补查一次并拿到逐字: calls=%d retries=%d timed=%v missing=%v", calls.Load(), got.LyricsRetryCount, !got.LyricsYRC.IsZero(), got.LyricsNetworkMisses)
	}
}
