package main

import (
	"encoding/json"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// 录下来的应答(testdata/lrcmux,2026-11-29 实测 Ed Sheeran《Perfect》,上游是 Deezer 的逐字,只留前四行)。
func readLrcmuxFixture(t *testing.T) lrcmuxResponse {
	t.Helper()
	b, err := os.ReadFile(filepath.Join("testdata", "lrcmux", "perfect-word.json"))
	if err != nil {
		t.Fatal(err)
	}
	var resp lrcmuxResponse
	if err := json.Unmarshal(b, &resp); err != nil {
		t.Fatal(err)
	}
	return resp
}

func TestLrcmuxResultFromRecorded(t *testing.T) {
	r := lrcmuxResultFrom(readLrcmuxFixture(t), "Ed Sheeran", "Perfect", 263, "")
	if !strings.HasPrefix(r.lyrics, "[00:02.92]golf hotel india juliet kilo lima\n[00:10.25]india juliet, kilo lima mike november alpha bravo charlie delta\n") {
		t.Errorf("逐行: %q", r.lyrics)
	}
	// 逐字:整曲绝对毫秒,词的起止用接口给的,词自带的尾随空格原样留着。
	first := strings.SplitN(r.yrc, "\n", 2)[0]
	want := "[2925,4337](2925,12,0)golf (3150,300,0)hotel (3525,12,0)india (3637,475,0)juliet (6025,112,0)kilo (7175,87,0)lima"
	if first != want {
		t.Errorf("YRC 第一行:\n got %s\nwant %s", first, want)
	}
	if r.via != lyricSourceDeezer || r.isrc != "GBAHS1700024" || r.durationSecs != 263 || r.album != "÷ (Deluxe)" || r.plainOnly {
		t.Errorf("元数据: %+v", r)
	}
	if !strings.HasSuffix(r.cover, "/500x500-000000-80-0-0.jpg") {
		t.Errorf("封面取最大的一档: %q", r.cover)
	}
}

// 身份闸:歌名 / 歌手对不上、时长差太多都不收;按 ISRC 问、回的正是这条 ISRC 时不过名称闸。
func TestLrcmuxIdentityGates(t *testing.T) {
	resp := readLrcmuxFixture(t)
	if r := lrcmuxResultFrom(resp, "Ed Sheeran", "Shape of You", 263, ""); r.lyrics != "" {
		t.Error("歌名对不上不收")
	}
	if r := lrcmuxResultFrom(resp, "Adele", "Perfect", 263, ""); r.lyrics != "" {
		t.Error("歌手对不上不收")
	}
	if r := lrcmuxResultFrom(resp, "Ed Sheeran", "Perfect", 180, ""); r.lyrics != "" {
		t.Error("时长差太多不收")
	}
	if r := lrcmuxResultFrom(resp, "艾德·希兰", "完美", 263, "GBAHS1700024"); r.lyrics == "" {
		t.Error("按 ISRC 认出的这条不过名称闸")
	}
	if r := lrcmuxResultFrom(resp, "艾德·希兰", "完美", 263, "USUM71234567"); r.lyrics != "" {
		t.Error("回的 ISRC 不是这条时照常过名称闸")
	}
}

// 逐行那一档没有逐字;纯文本那一档交成 plainOnly;空句写成只有时间戳的行,纯空白词条并进前一个词。
func TestLrcmuxLevels(t *testing.T) {
	ms := func(v int64) *int64 { return &v }
	base := readLrcmuxFixture(t)
	line := base
	line.Meta.Level = "line"
	line.Lines = []lrcmuxLine{{Text: "First line", Start: ms(1000), End: ms(3000)}, {Text: "", Start: ms(3000), End: ms(5000)},
		{Text: "Second", Start: ms(5000), End: ms(7000)}, {Text: "Third", Start: ms(8000), End: ms(9000)}}
	r := lrcmuxResultFrom(line, "Ed Sheeran", "Perfect", 263, "")
	if r.lyrics != "[00:01.00]First line\n[00:03.00]\n[00:05.00]Second\n[00:08.00]Third\n" || r.yrc != "" || r.plainOnly {
		t.Errorf("逐行: %+v", r)
	}
	none := base
	none.Meta.Level = "none"
	none.Lines = []lrcmuxLine{{Text: "First line"}, {Text: ""}, {Text: "Second"}}
	if r := lrcmuxResultFrom(none, "Ed Sheeran", "Perfect", 263, ""); r.lyrics != "First line\n\nSecond" || !r.plainOnly {
		t.Errorf("纯文本: %+v", r)
	}
	got := lrcmuxBuildYRC([]lrcmuxLine{{Text: "我爱你", Start: ms(1000), End: ms(2500), Words: []lrcmuxWord{
		{Text: "我", Start: 1000, End: 1300}, {Text: " ", Start: 1300, End: 1350}, {Text: "爱", Start: 1400, End: 1800}, {Text: "你", Start: 1800, End: 2400}}}})
	if got != "[1000,1500](1000,300,0)我 (1400,400,0)爱(1800,600,0)你\n" {
		t.Errorf("逐字: %q", got)
	}
}

func TestLrcmuxUpstreamSource(t *testing.T) {
	for in, want := range map[string]string{
		"deezer": "deezer", "Kugou": "kugou", "netease": "netease", "lrclib": "lrclib", "ytmusic": "lyricfind",
		"musixmatch": "musixmatch", "genius": "lrcmux:genius", "": "",
	} {
		if got := lrcmuxUpstreamSource(in); got != want {
			t.Errorf("lrcmuxUpstreamSource(%q) = %q, want %q", in, got, want)
		}
	}
}

func TestLrcmuxRequestURL(t *testing.T) {
	u := lrcmuxRequestURL("Ed Sheeran", "Perfect", "÷", 262.6, "GBAHS1700024")
	for _, want := range []string{"https://api.lrcmux.dev/get?", "artist=Ed+Sheeran", "title=Perfect", "album=%C3%B7", "duration=263",
		"isrc=GBAHS1700024", "level=word", "format=json"} {
		if !strings.Contains(u, want) {
			t.Errorf("缺 %s: %s", want, u)
		}
	}
	if u := lrcmuxRequestURL("A", "B", "", 0, ""); strings.Contains(u, "album=") || strings.Contains(u, "duration=") || strings.Contains(u, "isrc=") {
		t.Errorf("空的不带: %s", u)
	}
}

// 答了「没有」(404)的存下来,30 分钟内同一首不再问;没问成(429)的不存,下次照问。User-Agent 写明 App 名和联系网址。
func TestLrcmuxCachesAnswersNotFailures(t *testing.T) {
	lrcmuxMu.Lock()
	lrcmuxAnswers = map[string]lrcmuxAnswer{}
	lrcmuxMu.Unlock()
	t.Cleanup(func() {
		lrcmuxMu.Lock()
		lrcmuxAnswers = map[string]lrcmuxAnswer{}
		lrcmuxMu.Unlock()
	})
	status := http.StatusNotFound
	var ua string
	f := withKugouFakeReq(t, func(r *http.Request, target string) (int, string) {
		ua = r.Header.Get("User-Agent")
		return status, `{"title":"Not Found","status":404}`
	})
	const get = "https://api.lrcmux.dev/get"
	if r := lrcmuxLyric(qqRoundCtx(), "Nobody", "Nothing", "", 200, ""); r.lyrics != "" {
		t.Fatal("404 没有结果")
	}
	lrcmuxLyric(qqRoundCtx(), "Nobody", "Nothing", "", 200, "")
	if n := f.count(get); n != 1 {
		t.Errorf("404 存下来,不再问: %d", n)
	}
	if !strings.HasPrefix(ua, clientName+"/") || !strings.Contains(ua, "https://") {
		t.Errorf("User-Agent: %q", ua)
	}
	status = http.StatusTooManyRequests
	lrcmuxLyric(qqRoundCtx(), "Somebody", "Else", "", 200, "")
	lrcmuxLyric(qqRoundCtx(), "Somebody", "Else", "", 200, "")
	if n := f.count(get); n != 3 {
		t.Errorf("429 不存,下次照问: %d", n)
	}
	// 存的答复过期之后再问。
	saved := lrcmuxNow
	lrcmuxNow = func() time.Time { return time.Now().Add(lrcmuxAnswerTTL + time.Minute) }
	t.Cleanup(func() { lrcmuxNow = saved })
	status = http.StatusNotFound
	lrcmuxLyric(qqRoundCtx(), "Nobody", "Nothing", "", 200, "")
	if n := f.count(get); n != 4 {
		t.Errorf("过期之后再问: %d", n)
	}
}

// 进打分:跟上游直取的那份对得上的整条不要;对不上的留下,带上游名(ViaSource),跨源共识里算上游那一家。
func TestRankLyricSourceResultsLrcmux(t *testing.T) {
	mux := lrcmuxResultFrom(readLrcmuxFixture(t), "Ed Sheeran", "Perfect", 263, "")
	muxRaw := lyricSourceResult{source: "lrcmux", lyr: mux.lyrics, yrc: mux.yrc, matchTitle: mux.title, matchArtist: mux.artist,
		matchAlbum: mux.album, srcDur: mux.durationSecs, isrc: mux.isrc, via: mux.via}
	has := func(results []scoredLyricCandidateResult, source string) *scoredLyricCandidateResult {
		for i := range results {
			if results[i].Source == source {
				return &results[i]
			}
		}
		return nil
	}
	alone := rankLyricSourceResults("Ed Sheeran", "Perfect", "÷", 263, map[string]lyricSourceResult{"lrcmux": muxRaw})
	c := has(alone, "lrcmux")
	if c == nil || c.ViaSource != "deezer" || c.LyricsYRC == "" || c.ISRC != "GBAHS1700024" {
		t.Fatalf("上游没直取到时留下: %+v", alone)
	}
	dup := rankLyricSourceResults("Ed Sheeran", "Perfect", "÷", 263, map[string]lyricSourceResult{
		"lrcmux": muxRaw,
		"deezer": {source: "deezer", lyr: mux.lyrics, matchTitle: "Perfect", matchArtist: "Ed Sheeran", srcDur: 263},
	})
	if has(dup, "lrcmux") != nil || has(dup, "deezer") == nil {
		t.Errorf("跟上游直取的同一份词不重复出候选: %+v", dup)
	}
	other := "[00:01.00]Completely different words here\n[00:05.00]Nothing like the other one at all\n[00:09.00]Another unrelated line of text\n"
	kept := rankLyricSourceResults("Ed Sheeran", "Perfect", "÷", 263, map[string]lyricSourceResult{
		"lrcmux": muxRaw,
		"deezer": {source: "deezer", lyr: other, matchTitle: "Perfect", matchArtist: "Ed Sheeran", srcDur: 263},
	})
	if has(kept, "lrcmux") == nil {
		t.Errorf("上游直取的是另一份词时留下: %+v", kept)
	}
}

// 跨源共识按上游归家族:LRCMux 转来的 Deezer 那份不给 LyricFind 家族(deezer / lyricfind)当独立印证。
func TestLrcmuxConsensusFamily(t *testing.T) {
	lrc := "[00:01.00]alpha bravo charlie delta echo foxtrot golf hotel india\n[00:05.00]juliet kilo lima mike november oscar papa\n" +
		"[00:09.00]vale ridge heath upland quill sage reed pine brook\n[00:13.00]knoll opal willow cedar crest yarrow iris acorn flint knoll\n"
	cands := []lyricCandidate{
		{source: "lyricfind", lyrics: lrc},
		{source: "lrcmux", lyrics: lrc, viaSource: "deezer"},
	}
	peers, _ := contentConsensusPeers("Ed Sheeran", "Perfect", cands, 0)
	if len(peers["lyricfind"]) != 0 || len(peers["lrcmux"]) != 0 {
		t.Errorf("同一家的两条管道不互相印证: %v", peers)
	}
	cands[1].viaSource = "netease"
	peers, _ = contentConsensusPeers("Ed Sheeran", "Perfect", cands, 0)
	if len(peers["lyricfind"]) != 1 {
		t.Errorf("上游是别家时照常算一票: %v", peers)
	}
}
