package main

import (
	"context"
	"encoding/json"
	"errors"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"
	"time"

	"github.com/Yudaotor/lyrimuse/lyrimuse-engine/lyricsagg"
)

// App 交来的音频对齐结果(lyricsaudioalign.go):核请求、不联网仲裁、写回、时间材料跟着 TTML 走、重新聚合时不丢。全部是合成的词。

// audioAlignTestScored:网易云、QQ 两家(不同上游)给的是同一份逐字,时间一致。
func audioAlignTestScored(lines ...string) []scoredLyricCandidateResult {
	if len(lines) == 0 {
		lines = aggTestLines
	}
	return []scoredLyricCandidateResult{
		{Source: "netease", Score: 800, Lyrics: aggTestLRC(1000, lines...), LyricsYRC: aggTestYRC(1000, lines...), HasWordTiming: true},
		{Source: "qq", Score: 900, Lyrics: aggTestLRC(1000, lines...), LyricsYRC: aggTestYRC(1000, lines...), HasWordTiming: true},
	}
}

// audioAlignTestEntry:一条落过盘的聚合条目(TTML、时间材料都在临时配置目录里),返回 key。
func audioAlignTestEntry(t *testing.T) string {
	t.Helper()
	withAggTestFeatures(t)
	return audioAlignTestEntryWith(t)
}

// audioAlignTestEntryWith 同 audioAlignTestEntry,特性开关由调用方先设好;scored 为空时用 audioAlignTestScored。
func audioAlignTestEntryWith(t *testing.T, scored ...scoredLyricCandidateResult) string {
	t.Helper()
	withTempDecisionCache(t)
	key := enrichKey("Artist", "Song", "Album")
	if len(scored) == 0 {
		scored = audioAlignTestScored()
	}
	e, picked, _ := lyricsEntryFromScored(lyricsDecisionPathFirstResolve, "Artist", "Song", "Album", 60, neteaseInfo{},
		scored, nil, nil, false, "")
	if picked == nil || e.LyricsAggregation == nil || e.lyricsTimingPending == nil {
		t.Fatalf("测试前提:聚合出结果、带着时间材料: %+v", e.LyricsAggregation)
	}
	e.LyricsTr = bt(aggTestLRC(1000, "山", "水", "木", "火", "金")) // 机翻那一路给的译文:按主句时间戳配对
	e.LyricsTrSource = lyricsTrSourceMachine
	enrichMu.Lock()
	enrichCache[key] = e
	enrichDirty = true
	enrichMu.Unlock()
	saveEnrichCache()
	return key
}

// audioAlignTestOnDisk:条目、它盘上的 TTML 字节、旁边的时间材料。
func audioAlignTestOnDisk(t *testing.T, key string) (enrichEntry, []byte, lyricsTimingSidecar) {
	t.Helper()
	e, ok := cacheEntry(t, key)
	if !ok || e.LyricsAggregation == nil || e.LyricsAggregation.TTML == "" || e.lyricsTTMLPending != nil {
		t.Fatalf("测试前提:落过盘的聚合条目: %+v", e.LyricsAggregation)
	}
	ttml, err := os.ReadFile(lyricsTTMLAbsPath(e.LyricsAggregation.TTML))
	if err != nil {
		t.Fatal(err)
	}
	sc, err := readLyricsTimingForTTML(e.LyricsAggregation.TTML)
	if err != nil {
		t.Fatalf("时间材料没写成: %v", err)
	}
	return e, ttml, sc
}

// alignmentFromDoc:按合成结果每一行的逐字造一份对齐结果,第 j 行整体平移 shifts[j](缺的按 0)。
func alignmentFromDoc(d lyricsagg.Doc, conf float64, shifts ...int) lyricsagg.AudioAlignment {
	aa := lyricsagg.AudioAlignment{Model: "ctc-test", CapturedAt: "2026-11-29T15:30:00Z"}
	for j, l := range d.Lines {
		sh := 0
		if j < len(shifts) {
			sh = shifts[j]
		}
		al := lyricsagg.AudioLine{Key: l.Key, Conf: conf, Voiced: 0.9}
		for _, p := range l.Pieces {
			if p.Timed {
				al.Syl = append(al.Syl, lyricsagg.AudioSyllable{Start: p.Start + sh, End: p.End + sh, Text: p.Text, Conf: conf})
			}
		}
		if len(al.Syl) > 0 {
			al.Start, al.End = al.Syl[0].Start, al.Syl[len(al.Syl)-1].End
		}
		aa.Lines = append(aa.Lines, al)
	}
	return aa
}

// writeAlignmentRequest:按 App 的写法放一份请求进请求目录,返回路径。
func writeAlignmentRequest(t *testing.T, name string, req any) string {
	t.Helper()
	dir := audioAlignmentDir()
	if err := os.MkdirAll(dir, 0o755); err != nil {
		t.Fatal(err)
	}
	var raw []byte
	switch r := req.(type) {
	case string:
		raw = []byte(r)
	default:
		var err error
		if raw, err = json.Marshal(r); err != nil {
			t.Fatal(err)
		}
	}
	path := filepath.Join(dir, name+".json")
	if err := os.WriteFile(path, raw, 0o644); err != nil {
		t.Fatal(err)
	}
	return path
}

// withNoNetwork:这一段里谁要是经歌词源的传输层发请求,用例直接挂。
func withNoNetwork(t *testing.T) {
	t.Helper()
	saved := sharedLyricSourceTransport()
	t.Cleanup(func() { setSharedLyricSourceTransport(saved) })
	setSharedLyricSourceTransport(&http.Transport{DialContext: func(_ context.Context, _, addr string) (net.Conn, error) {
		t.Errorf("音频仲裁不该联网,却连了 %s", addr)
		return nil, errors.New("offline in tests")
	}})
}

func fileExists(p string) bool {
	_, err := os.Stat(p)
	return err == nil
}

// 偏差小:整首用模型的时间,TTML、LRC、YRC 跟着改,译文时间戳跟着主句挪;出处只改 audio 和逐字那一项;对齐结果存进时间材料;
// 请求删掉。全程不联网。
func TestAudioAlignmentRequestApplied(t *testing.T) {
	key := audioAlignTestEntry(t)
	before, ttml, sc := audioAlignTestOnDisk(t, key)
	withNoNetwork(t)
	req := audioAlignmentRequest{Version: 1, Key: key, TTML: before.LyricsAggregation.TTML, TTMLSHA256: sha256Hex(ttml),
		Alignment: alignmentFromDoc(sc.Doc, 0.9, 120, 120, 120, 120, 120)}
	path := writeAlignmentRequest(t, "0001-small", req)

	if n := processAudioAlignmentRequests(time.Now()); n != 1 || fileExists(path) {
		t.Fatalf("处理掉了 %d 份、请求还在=%v", n, fileExists(path))
	}
	after, _ := cacheEntry(t, key)
	a, b := after.LyricsAggregation, before.LyricsAggregation
	if a == nil || a.Audio == nil || !a.Audio.Applied || a.Audio.Model != "ctc-test" || a.Audio.CapturedAt != "2026-11-29T15:30:00Z" ||
		a.Audio.OffsetMs != 120 || !reflect.DeepEqual(a.Audio.Verdicts, map[string]int{"audio": 5}) {
		t.Fatalf("lyrics_aggregation.audio: %+v", a.Audio)
	}
	if a.Pipeline != b.Pipeline || a.At != b.At || a.TextSource != b.TextSource || a.TimeBase != b.TimeBase || a.TTML != b.TTML ||
		!reflect.DeepEqual(a.Candidates, b.Candidates) || !reflect.DeepEqual(a.Matched, b.Matched) {
		t.Errorf("出处其余部分原样留着:\n got %+v\nwant %+v", a, b)
	}
	if f := aggFeature(a.Features, "syllables"); f.Source != "audio" {
		t.Errorf("逐字那一项记成音频: %+v", a.Features)
	}
	if !strings.HasPrefix(after.Lyrics.String(), "[00:01.12]amber birch cedar") || !strings.HasPrefix(after.LyricsYRC.String(), "[1120,") {
		t.Errorf("正文按音频的时间重写: %q / %q", after.Lyrics, after.LyricsYRC)
	}
	if !strings.HasPrefix(after.LyricsTr.String(), "[00:01.12]山") || after.LyricsTrSource != lyricsTrSourceMachine {
		t.Errorf("译文跟着主句挪时间戳、来源不变: %q %q", after.LyricsTr, after.LyricsTrSource)
	}
	saveEnrichCache()
	disk, err := os.ReadFile(lyricsTTMLAbsPath(a.TTML))
	if err != nil || !strings.Contains(string(disk), `begin="0:01.120"`) {
		t.Fatalf("盘上的 TTML 改成音频的时间: %v", err)
	}
	stored, err := readLyricsTimingForTTML(a.TTML)
	if err != nil || stored.TTMLSHA != sha256Hex(disk) || stored.Alignment == nil || stored.Report == nil ||
		stored.Doc.Lines[0].Pieces[0].Start != 1000 {
		t.Fatalf("时间材料:sha 对着新 TTML、存着对齐结果、合成结果还是并音频之前的那份: %v %+v", err, stored.Doc.Lines[0])
	}
}

// App 分几次播放采齐的结果带着 alignment.passes:仲裁照旧,摘要和时间材料里记着拼了几次;没写的不记(老格式照收)。
func TestAudioAlignmentRequestCarriesPasses(t *testing.T) {
	key := audioAlignTestEntry(t)
	before, ttml, sc := audioAlignTestOnDisk(t, key)
	withNoNetwork(t)
	al := alignmentFromDoc(sc.Doc, 0.9, 120, 120, 120, 120, 120)
	al.Passes = 2
	raw, err := json.Marshal(audioAlignmentRequest{Version: 1, Key: key, TTML: before.LyricsAggregation.TTML, TTMLSHA256: sha256Hex(ttml),
		Alignment: al})
	if err != nil || !strings.Contains(string(raw), `"passes":2`) {
		t.Fatalf("请求里的 passes 跟 App 写的一样在 alignment 里: %v %s", err, raw)
	}
	path := writeAlignmentRequest(t, "0001-passes", audioAlignmentRequest{Version: 1, Key: key, TTML: before.LyricsAggregation.TTML,
		TTMLSHA256: sha256Hex(ttml), Alignment: al})
	if n := processAudioAlignmentRequests(time.Now()); n != 1 || fileExists(path) {
		t.Fatalf("处理掉了 %d 份、请求还在=%v", n, fileExists(path))
	}
	after, _ := cacheEntry(t, key)
	if a := after.LyricsAggregation.Audio; a == nil || !a.Applied || a.Passes != 2 {
		t.Fatalf("摘要记着拼了 2 次: %+v", a)
	}
	saveEnrichCache()
	stored, err := readLyricsTimingForTTML(after.LyricsAggregation.TTML)
	if err != nil || stored.Alignment == nil || stored.Alignment.Passes != 2 {
		t.Fatalf("时间材料里的对齐结果也记着(重新聚合时再仲裁带着它): %v %+v", err, stored.Alignment)
	}
	summary, _ := json.Marshal(audioSummary(&lyricsagg.AudioReport{Model: "m", Applied: true}, lyricsagg.AudioAlignment{Model: "m"}))
	if strings.Contains(string(summary), "passes") {
		t.Errorf("没写 passes 的请求摘要里不出现这个键: %s", summary)
	}
}

// 请求哪一条不成立就作废:删掉请求,条目一点不动。
func TestAudioAlignmentRequestRejected(t *testing.T) {
	for _, c := range []struct {
		reason string
		setup  func(t *testing.T, key string, req *audioAlignmentRequest) any
	}{
		{"malformed", func(*testing.T, string, *audioAlignmentRequest) any { return "{" }},
		{"unsupported-version", func(_ *testing.T, _ string, r *audioAlignmentRequest) any { r.Version = 2; return *r }},
		{"incomplete", func(_ *testing.T, _ string, r *audioAlignmentRequest) any { r.TTMLSHA256 = "abc"; return *r }},
		{"no-entry", func(_ *testing.T, _ string, r *audioAlignmentRequest) any { r.Key = "Nobody|Nothing|"; return *r }},
		{"ttml-sha-mismatch", func(_ *testing.T, _ string, r *audioAlignmentRequest) any {
			r.TTMLSHA256 = sha256Hex([]byte("another version of the TTML"))
			return *r
		}},
		{"ttml-path-changed", func(_ *testing.T, _ string, r *audioAlignmentRequest) any {
			r.TTML = lyricsTTMLDirName + "/0000.ttml"
			return *r
		}},
		{"not-aggregated", func(_ *testing.T, key string, r *audioAlignmentRequest) any {
			mutateEntry(key, func(e *enrichEntry) { e.LyricsAggregation = nil })
			return *r
		}},
		{"user-lyrics", func(_ *testing.T, key string, r *audioAlignmentRequest) any {
			mutateEntry(key, func(e *enrichEntry) { e.ManualPickSHA = manualPickFingerprint(e.Lyrics.String()) })
			return *r
		}},
		{"calibrated", func(t *testing.T, key string, r *audioAlignmentRequest) any {
			pins := filepath.Join(t.TempDir(), "pins.json")
			data, _ := json.Marshal(lyricsPinsFile{Version: 1, Pins: map[string]int64{key: 1}})
			if err := os.WriteFile(pins, data, 0o600); err != nil {
				t.Fatal(err)
			}
			saved := lyricsPinsPath
			lyricsPinsPath = pins
			t.Cleanup(func() { lyricsPinsPath = saved })
			return *r
		}},
		{"no-timings", func(t *testing.T, _ string, r *audioAlignmentRequest) any {
			if err := os.Remove(lyricsTimingAbsPathForTTML(r.TTML)); err != nil {
				t.Fatal(err)
			}
			return *r
		}},
		{"timings-stale", func(t *testing.T, _ string, r *audioAlignmentRequest) any {
			sc, _ := readLyricsTimingForTTML(r.TTML)
			b, _ := encodeLyricsTiming(sc, "an older TTML")
			if err := os.WriteFile(lyricsTimingAbsPathForTTML(r.TTML), b, 0o644); err != nil {
				t.Fatal(err)
			}
			return *r
		}},
		{"text-mismatch", func(_ *testing.T, _ string, r *audioAlignmentRequest) any {
			r.Alignment.Lines[2].Syl[0].Text = "quartz "
			return *r
		}},
	} {
		t.Run(c.reason, func(t *testing.T) {
			key := audioAlignTestEntry(t)
			e, ttml, sc := audioAlignTestOnDisk(t, key)
			req := audioAlignmentRequest{Version: 1, Key: key, TTML: e.LyricsAggregation.TTML, TTMLSHA256: sha256Hex(ttml),
				Alignment: alignmentFromDoc(sc.Doc, 0.9, 120, 120, 120, 120, 120)}
			path := writeAlignmentRequest(t, "0002-"+c.reason, c.setup(t, key, &req))
			want, _ := cacheEntry(t, key)
			o := handleAudioAlignmentRequest(path, time.Now())
			if o.keep || o.outcome != "rejected:"+c.reason {
				t.Fatalf("结局 %+v", o)
			}
			if n := processAudioAlignmentRequests(time.Now()); n != 1 || fileExists(path) {
				t.Fatalf("作废的请求要删掉: %d %v", n, fileExists(path))
			}
			got, _ := cacheEntry(t, key)
			if !reflect.DeepEqual(got, want) {
				t.Errorf("条目不该动:\n got %+v\nwant %+v", got.LyricsAggregation, want.LyricsAggregation)
			}
		})
	}
}

func mutateEntry(key string, f func(*enrichEntry)) {
	enrichMu.Lock()
	defer enrichMu.Unlock()
	e := enrichCache[key]
	f(&e)
	enrichCache[key] = e
}

// 条目正忙(后台解析在跑、新的 TTML 还没落盘):请求先放着,下一拍再看;放太久照样作废。
func TestAudioAlignmentRequestWaitsWhileBusy(t *testing.T) {
	key := audioAlignTestEntry(t)
	e, ttml, sc := audioAlignTestOnDisk(t, key)
	req := audioAlignmentRequest{Version: 1, Key: key, TTML: e.LyricsAggregation.TTML, TTMLSHA256: sha256Hex(ttml),
		Alignment: alignmentFromDoc(sc.Doc, 0.9, 120, 120, 120, 120, 120)}
	path := writeAlignmentRequest(t, "0003-busy", req)
	suppressEnrichResolveForTest(t, key)
	if n := processAudioAlignmentRequests(time.Now()); n != 0 || !fileExists(path) {
		t.Fatalf("在飞的时候先放着: %d %v", n, fileExists(path))
	}
	if got, _ := cacheEntry(t, key); !reflect.DeepEqual(got, e) {
		t.Fatal("放着的时候条目不动")
	}
	old := time.Now().Add(-audioAlignmentBusyMaxAge - time.Minute)
	if err := os.Chtimes(path, old, old); err != nil {
		t.Fatal(err)
	}
	if o := handleAudioAlignmentRequest(path, time.Now()); o.outcome != "rejected:busy" {
		t.Fatalf("放太久作废: %+v", o)
	}
}

// 偏差大:两家文本互相印证的那一行留文本,其余行用音频;判模型错的行太多:整首不用,正文不动,出处里照样记下摘要,对齐结果
// 照样存着(之后重新聚合时再试)。
func TestAudioAlignmentArbitrationPaths(t *testing.T) {
	t.Run("一行偏差大", func(t *testing.T) {
		key := audioAlignTestEntry(t)
		e, ttml, sc := audioAlignTestOnDisk(t, key)
		writeAlignmentRequest(t, "0004-large", audioAlignmentRequest{Version: 1, Key: key, TTML: e.LyricsAggregation.TTML,
			TTMLSHA256: sha256Hex(ttml), Alignment: alignmentFromDoc(sc.Doc, 0.9, 60, 60, 1500, 60, 60)})
		processAudioAlignmentRequests(time.Now())
		got, _ := cacheEntry(t, key)
		if a := got.LyricsAggregation.Audio; a == nil || !a.Applied || !reflect.DeepEqual(a.Verdicts, map[string]int{"audio": 4, "text": 1}) {
			t.Fatalf("audio %+v", a)
		}
	})
	t.Run("整首不用", func(t *testing.T) {
		key := audioAlignTestEntry(t)
		e, ttml, sc := audioAlignTestOnDisk(t, key)
		writeAlignmentRequest(t, "0005-wrong", audioAlignmentRequest{Version: 1, Key: key, TTML: e.LyricsAggregation.TTML,
			TTMLSHA256: sha256Hex(ttml), Alignment: alignmentFromDoc(sc.Doc, 0.9, 2000, 1500, 1800, 0, 0)})
		processAudioAlignmentRequests(time.Now())
		got, _ := cacheEntry(t, key)
		if a := got.LyricsAggregation.Audio; a == nil || a.Applied || a.Reason != "too-many-deviations" {
			t.Fatalf("audio %+v", a)
		}
		if !got.Lyrics.Equal(e.Lyrics) || !got.LyricsYRC.Equal(e.LyricsYRC) || !got.LyricsTr.Equal(e.LyricsTr) {
			t.Errorf("不用模型时正文不动: %q", got.Lyrics)
		}
		saveEnrichCache()
		if stored, err := readLyricsTimingForTTML(got.LyricsAggregation.TTML); err != nil || stored.Alignment == nil {
			t.Errorf("对齐结果照样存着: %v", err)
		}
	})
	t.Run("之前用了的那份不被判错的顶掉", func(t *testing.T) {
		key := audioAlignTestEntry(t)
		e, ttml, sc := audioAlignTestOnDisk(t, key)
		writeAlignmentRequest(t, "0006-good", audioAlignmentRequest{Version: 1, Key: key, TTML: e.LyricsAggregation.TTML,
			TTMLSHA256: sha256Hex(ttml), Alignment: alignmentFromDoc(sc.Doc, 0.9, 120, 120, 120, 120, 120)})
		processAudioAlignmentRequests(time.Now())
		good, ttml2, _ := audioAlignTestOnDisk(t, key)
		path := writeAlignmentRequest(t, "0007-wrong", audioAlignmentRequest{Version: 1, Key: key, TTML: good.LyricsAggregation.TTML,
			TTMLSHA256: sha256Hex(ttml2), Alignment: alignmentFromDoc(sc.Doc, 0.9, 2000, 1500, 1800, 0, 0)})
		if o := handleAudioAlignmentRequest(path, time.Now()); o.outcome != "not-applied" || o.keep {
			t.Fatalf("结局 %+v", o)
		}
		processAudioAlignmentRequests(time.Now())
		got, _ := cacheEntry(t, key)
		if !reflect.DeepEqual(got, good) || fileExists(path) {
			t.Errorf("留着之前用了的那份、请求删掉: %+v", got.LyricsAggregation.Audio)
		}
	})
}

// 时间材料跟着它的 TTML:一起写(sha256 对着 TTML)、搬到别的 key 时一起复制、出处清掉时一起删、启动清理时没人指着的也删。
func TestLyricsTimingSidecarFollowsTTML(t *testing.T) {
	key := audioAlignTestEntry(t)
	e, ttml, sc := audioAlignTestOnDisk(t, key)
	if sc.TTMLSHA != sha256Hex(ttml) || len(sc.Timings.Lines) != len(sc.Doc.Lines) || sc.Alignment != nil {
		t.Fatalf("写 TTML 时一起写: sha=%v lines=%d/%d", sc.TTMLSHA == sha256Hex(ttml), len(sc.Timings.Lines), len(sc.Doc.Lines))
	}
	timingA := lyricsTimingAbsPathForTTML(e.LyricsAggregation.TTML)
	ttmlA := lyricsTTMLAbsPath(e.LyricsAggregation.TTML)
	other := enrichKey("Artist", "Song", "Other Album")
	var copyB enrichEntry
	copyB.Lyrics = e.Lyrics
	copyB.copyLyricsAggregationFrom(e)
	enrichMu.Lock()
	enrichCache[other] = copyB
	enrichDirty = true
	enrichMu.Unlock()
	saveEnrichCache()
	timingB := lyricsTimingAbsPathForTTML(lyricsTTMLRelPath(other))
	ra, _ := os.ReadFile(timingA)
	rb, err := os.ReadFile(timingB)
	if err != nil || string(ra) != string(rb) {
		t.Fatalf("搬到别的 key 时一起复制: %v", err)
	}

	mutateEntry(key, func(e *enrichEntry) { e.clearLyricsAggregation() })
	enrichMu.Lock()
	enrichDirty = true
	enrichMu.Unlock()
	saveEnrichCache()
	if fileExists(ttmlA) || fileExists(timingA) {
		t.Fatalf("出处清掉时一起删: ttml=%v timing=%v", fileExists(ttmlA), fileExists(timingA))
	}

	dir := lyricsTTMLDir()
	orphan := filepath.Join(dir, "00000000000000000000000000000000"+lyricsTimingSuffix)
	tmp := filepath.Join(dir, lyricsTimingNameForTTML(lyricsTTMLName(other))+".tmp.123")
	for _, p := range []string{orphan, tmp} {
		if err := os.WriteFile(p, []byte("x"), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	sweepLyricsTTMLDir()
	if fileExists(orphan) || fileExists(tmp) || !fileExists(timingB) {
		t.Fatalf("启动清理: orphan=%v tmp=%v kept=%v", fileExists(orphan), fileExists(tmp), fileExists(timingB))
	}
}

// 对过音频的条目重新聚合(这一轮的正文没变):存着的对齐结果按新的这份再仲裁一遍,不悄悄丢掉;正文变了就不用它。
func TestReapplyStoredAudio(t *testing.T) {
	key := audioAlignTestEntry(t)
	e, ttml, sc := audioAlignTestOnDisk(t, key)
	writeAlignmentRequest(t, "0006-apply", audioAlignmentRequest{Version: 1, Key: key, TTML: e.LyricsAggregation.TTML,
		TTMLSHA256: sha256Hex(ttml), Alignment: alignmentFromDoc(sc.Doc, 0.9, 120, 120, 120, 120, 120)})
	processAudioAlignmentRequests(time.Now())
	saveEnrichCache()
	aligned, _ := cacheEntry(t, key)

	fresh := autoLyricsFor("Artist", "Song", "Album", 60, audioAlignTestScored(), "")
	got := reapplyStoredAudio(key, fresh)
	if got == fresh || got.agg.Audio == nil || !got.agg.Audio.Applied || got.alignment == nil {
		t.Fatalf("要按存着的对齐结果重新仲裁: %+v", got.agg.Audio)
	}
	if got.pick.Lyrics != aligned.Lyrics.String() || got.ttml == fresh.ttml {
		t.Errorf("重新仲裁出来的跟之前并过的一样: %q vs %q", got.pick.Lyrics, aligned.Lyrics)
	}
	if fresh.agg.Audio != nil || fresh.alignment != nil {
		t.Error("传进来的那份不改")
	}

	changed := autoLyricsFor("Artist", "Song", "Album", 60,
		audioAlignTestScored("zinc yarrow willow", "quartz reed sage", "basalt thistle vine", "cobalt fennel moss", "garnet lichen palm"), "")
	if got := reapplyStoredAudio(key, changed); got != changed || got.agg.Audio != nil {
		t.Errorf("正文变了就不用存着的对齐结果: %+v", got.agg.Audio)
	}
	if got := reapplyStoredAudio(enrichKey("Nobody", "Nothing", ""), fresh); got != fresh {
		t.Error("没对过音频的条目原样交回")
	}
}

// 走一遍重评:这一轮的正文跟对齐时一样(时间轴换了来源也一样),存着的对齐结果按新的这份重新仲裁,重评之后还是音频的时间;
// 按组重搜给对过音频的写法各自重新仲裁(那条要联网,钉源码)。
func TestRescoreKeepsAudioTiming(t *testing.T) {
	withAggTestFeatures(t)
	setupRescoreTest(t, []string{"deezer", "musixmatch"}, nil)
	savedMx := musixmatchResolve
	t.Cleanup(func() { musixmatchResolve = savedMx })
	// 条目当初就是这两个源给的(现在这份依赖的来源这一轮都回话,重评才判得了)。
	key := audioAlignTestEntryWith(t,
		scoredLyricCandidateResult{Source: "musixmatch", Lyrics: aggTestLRC(1000, aggTestLines...), LyricsYRC: aggTestYRC(1000, aggTestLines...),
			HasWordTiming: true},
		scoredLyricCandidateResult{Source: "deezer", Lyrics: aggTestLRC(1000, aggTestLines...)})
	artist, title, album := splitEnrichKey(key)
	deezerResolve = func(ctx context.Context, a, ti, al string, d float64, isrc string) deezerResult {
		return deezerResult{lyrics: aggTestLRC(1000, aggTestLines...), title: ti, artist: a, album: al, durationSecs: 60}
	}
	musixmatchResolve = func(ctx context.Context, a, ti string, d float64, trLang, isrc string) musixmatchResult {
		return musixmatchResult{lrc: aggTestLRC(1000, aggTestLines...), yrc: aggTestYRC(1000, aggTestLines...), title: ti, artist: a,
			album: album, durationSecs: 60}
	}
	e, ttml, sc := audioAlignTestOnDisk(t, key)
	writeAlignmentRequest(t, "0007-apply", audioAlignmentRequest{Version: 1, Key: key, TTML: e.LyricsAggregation.TTML,
		TTMLSHA256: sha256Hex(ttml), Alignment: alignmentFromDoc(sc.Doc, 0.9, 120, 120, 120, 120, 120)})
	processAudioAlignmentRequests(time.Now())
	aligned, _ := cacheEntry(t, key)
	if aligned.LyricsAggregation.Audio == nil || !strings.HasPrefix(aligned.Lyrics.String(), "[00:01.12]") {
		t.Fatal("测试前提:对过音频")
	}

	rescoreLyrics(context.Background(), key, artist, title, album, 60)

	got, _ := cacheEntry(t, key)
	if got.LyricsRescoreTS == aligned.LyricsRescoreTS {
		t.Fatal("测试前提:重评跑过、判得了")
	}
	if got.LyricsAggregation == nil || got.LyricsAggregation.Audio == nil || !got.LyricsAggregation.Audio.Applied {
		t.Fatalf("重评之后还记着对过音频: %+v", got.LyricsAggregation)
	}
	if !strings.HasPrefix(got.Lyrics.String(), "[00:01.12]amber birch cedar") {
		t.Errorf("重评之后还是音频的时间: %q", got.Lyrics)
	}
	share, err := os.ReadFile("songentityshare.go")
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(string(share), "memberAl[keys[i]] = reapplyStoredAudio(keys[i], al)") {
		t.Error("按组重搜给对过音频的写法各自重新仲裁")
	}
}

func aggFeature(fs []lyricsagg.FeatureProv, name string) lyricsagg.FeatureProv {
	for _, f := range fs {
		if f.Name == name {
			return f
		}
	}
	return lyricsagg.FeatureProv{}
}
