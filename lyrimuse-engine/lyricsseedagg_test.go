package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"
)

// 搜完自动聚合(lyricsseedagg.go)的用例。歌词都是编的占位句,不是任何一首真歌的词。

const lyricsSeedTestBody = "[00:05.00]Seed first line\n[00:15.00]Seed second line\n[00:25.00]Seed third line\n" +
	"[00:35.00]Seed fourth line\n[00:45.00]Seed fifth line\n[02:50.00]Seed last line"

// useLyricsSeedDir:请求目录换到临时目录(种子目录在它下面),建好种子目录,返回它。
func useLyricsSeedDir(t *testing.T) string {
	t.Helper()
	saved := enrichEditDir
	t.Cleanup(func() { enrichEditDir = saved })
	enrichEditDir = filepath.Join(t.TempDir(), clientName+"-enrich-requests")
	dir := lyricsSeedDir()
	if err := os.MkdirAll(dir, 0o700); err != nil {
		t.Fatal(err)
	}
	return dir
}

func writeRawSeed(t *testing.T, path string, data []byte) {
	t.Helper()
	if err := os.WriteFile(path, data, 0o600); err != nil {
		t.Fatal(err)
	}
}

func seedJSON(t *testing.T, version int, cands ...scoredLyricCandidateResult) []byte {
	t.Helper()
	data, err := json.Marshal(lyricsSeedFile{Version: version, Candidates: cands})
	if err != nil {
		t.Fatal(err)
	}
	return data
}

func fileGone(path string) bool {
	_, err := os.Lstat(path)
	return errors.Is(err, fs.ErrNotExist)
}

// App 的请求多带一个 seed;不带时跟原来一样。
func TestParseLyricsRematchRequestSeed(t *testing.T) {
	req, ok := parseLyricsRematchRequest([]byte(`{"id":"r1","key":"a|b|c","seed":"/x/search-seeds/A-1.json"}`))
	if !ok || req.Seed != "/x/search-seeds/A-1.json" || req.Key != "a|b|c" {
		t.Errorf("带种子: %+v %v", req, ok)
	}
	if req, ok := parseLyricsRematchRequest([]byte(`{"id":"r1","key":"a|b|c"}`)); !ok || req.Seed != "" {
		t.Errorf("不带种子: %+v %v", req, ok)
	}
}

// 种子路径:只认种子目录这一层里、名字合规的绝对路径;种子目录是软链接时一概不认;数据目录前面那段经软链接的照认。
func TestLyricsSeedPathCheck(t *testing.T) {
	dir := useLyricsSeedDir(t)
	good := filepath.Join(dir, "0F8E2C1A-77B4-4C1E-9A3F-0123456789AB.json")
	if err := lyricsSeedPathCheck(good); err != nil {
		t.Fatalf("合规的种子路径: %v", err)
	}
	outside := t.TempDir()
	for _, bad := range []string{
		"",
		lyricsSeedDirName + "/A.json", // 相对路径
		dir + "/../" + lyricsSeedDirName + "/A.json", // 没 Clean 过
		dir + "//A.json",                                     // 没 Clean 过
		filepath.Join(outside, "A.json"),                     // 别的目录
		filepath.Join(filepath.Dir(dir), "A.json"),           // 请求目录本层
		filepath.Join(dir, "sub", "A.json"),                  // 再往下一层
		filepath.Join(dir, ".A.json"),                        // 名字不合规
		filepath.Join(dir, "A.txt"),                          //
		filepath.Join(dir, "A B.json"),                       //
		filepath.Join(dir, "A.json.tmp.123"),                 //
		filepath.Join(dir, strings.Repeat("a", 200)+".json"), //
	} {
		if err := lyricsSeedPathCheck(bad); err == nil {
			t.Errorf("%q 应当不认", bad)
		}
	}

	// 请求目录经一个软链接也能到:按 inode 比,照认。
	link := filepath.Join(t.TempDir(), "via-link")
	if err := os.Symlink(filepath.Dir(dir), link); err != nil {
		t.Fatal(err)
	}
	if err := lyricsSeedPathCheck(filepath.Join(link, lyricsSeedDirName, "A.json")); err != nil {
		t.Errorf("经软链接到种子目录的路径应当认: %v", err)
	}

	// 种子目录本身被换成软链接(指去别处):什么都不认,也不清扫那边的文件。
	elsewhere := t.TempDir()
	victim := filepath.Join(elsewhere, "keep.json")
	writeRawSeed(t, victim, []byte("{}"))
	old := time.Now().Add(-time.Hour)
	if err := os.Chtimes(victim, old, old); err != nil {
		t.Fatal(err)
	}
	if err := os.Remove(dir); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(elsewhere, dir); err != nil {
		t.Fatal(err)
	}
	if err := lyricsSeedPathCheck(filepath.Join(dir, "keep.json")); err == nil {
		t.Error("种子目录是软链接时不该认")
	}
	sweepStaleLyricsSeeds(time.Now())
	discardLyricsSeed(filepath.Join(dir, "keep.json"))
	if fileGone(victim) {
		t.Error("种子目录是软链接时不该删到别处去")
	}
}

// 读种子:超过上限、软链接、源名认不出、版本不对、解不开、一条都没有,都不用;取过就删(读不成也删),路径不合规的不碰。
func TestTakeLyricsSeedValidates(t *testing.T) {
	resetFeaturesForTest(t)
	setFeatures(featureFlags{})
	dir := useLyricsSeedDir(t)
	ok := scoredLyricCandidateResult{Source: "deezer", Lyrics: "[00:01.00]x", Score: 10}

	path := filepath.Join(dir, "good.json")
	writeRawSeed(t, path, seedJSON(t, lyricsSeedVersion, ok, scoredLyricCandidateResult{Source: "lrclib", Instrumental: true, Score: -1}))
	got, err := takeLyricsSeed(path)
	if err != nil || len(got) != 2 || got[0].Source != "deezer" || !got[1].Instrumental {
		t.Fatalf("合规的种子: %+v %v", got, err)
	}
	if !fileGone(path) {
		t.Error("取过的种子要删掉")
	}

	oversize := filepath.Join(dir, "big.json")
	f, err := os.Create(oversize)
	if err != nil {
		t.Fatal(err)
	}
	if err := f.Truncate(lyricsSeedMaxBytes + 1); err != nil {
		t.Fatal(err)
	}
	f.Close()

	target := filepath.Join(t.TempDir(), "elsewhere.json")
	writeRawSeed(t, target, seedJSON(t, lyricsSeedVersion, ok))
	link := filepath.Join(dir, "link.json")
	if err := os.Symlink(target, link); err != nil {
		t.Fatal(err)
	}

	tooMany := make([]scoredLyricCandidateResult, lyricsSeedMaxCandidates+1)
	for i := range tooMany {
		tooMany[i] = ok
	}
	cases := map[string][]byte{
		"unknown.json":  seedJSON(t, lyricsSeedVersion, ok, scoredLyricCandidateResult{Source: "../../etc", Lyrics: "x"}),
		"version.json":  seedJSON(t, lyricsSeedVersion+1, ok),
		"broken.json":   []byte(`{"version":1,"candidates":[`),
		"empty.json":    seedJSON(t, lyricsSeedVersion),
		"too-many.json": seedJSON(t, lyricsSeedVersion, tooMany...),
	}
	for name, data := range cases {
		writeRawSeed(t, filepath.Join(dir, name), data)
	}
	for _, name := range []string{"big.json", "link.json", "unknown.json", "version.json", "broken.json", "empty.json", "too-many.json"} {
		p := filepath.Join(dir, name)
		if got, err := takeLyricsSeed(p); err == nil {
			t.Errorf("%s 应当不用: %+v", name, got)
		}
		if !fileGone(p) {
			t.Errorf("%s 读不成也要删掉", name)
		}
	}
	if fileGone(target) {
		t.Error("软链接只删链接本身,不删它指的文件")
	}

	// 路径不合规:不读、不删。
	outside := filepath.Join(t.TempDir(), "A.json")
	writeRawSeed(t, outside, seedJSON(t, lyricsSeedVersion, ok))
	if _, err := takeLyricsSeed(outside); err == nil {
		t.Error("种子目录外的文件不该用")
	}
	discardLyricsSeed(outside)
	if fileGone(outside) {
		t.Error("种子目录外的文件不该删")
	}
}

// 写种子(search-lyrics 收尾那一步):种子目录没有就建、只给自己读写;搭车的纯音乐 / 有歌无词标记留着,关掉的源滤掉;
// 种子目录外的路径不写。
func TestWriteLyricsSeedFileKeepsMarkers(t *testing.T) {
	resetFeaturesForTest(t)
	setFeatures(featureFlags{LyricsSources: map[string]bool{"deezer": true, "lrclib": true, "netease": true}})
	saved := enrichEditDir
	t.Cleanup(func() { enrichEditDir = saved })
	enrichEditDir = filepath.Join(t.TempDir(), clientName+"-enrich-requests")
	path := filepath.Join(lyricsSeedDir(), "W-1.json")
	results := []scoredLyricCandidateResult{
		{Source: "deezer", Lyrics: "[00:01.00]x", Score: 100},
		{Source: "lrclib", Instrumental: true, Score: -1},
		{Source: "netease", TrackFoundNoLyrics: true, Score: -1, Title: "t"},
		{Source: "qq", Lyrics: "[00:01.00]y", Score: 90}, // 关着的源
	}
	if err := writeLyricsSeedFile(path, results); err != nil {
		t.Fatal(err)
	}
	if fi, err := os.Stat(lyricsSeedDir()); err != nil || fi.Mode().Perm() != 0o700 {
		t.Errorf("种子目录只给自己读写: %v %v", fi.Mode(), err)
	}
	if fi, err := os.Stat(path); err != nil || fi.Mode().Perm()&0o077 != 0 {
		t.Errorf("种子文件只给自己读写: %v %v", fi.Mode(), err)
	}
	got, err := takeLyricsSeed(path)
	if err != nil {
		t.Fatal(err)
	}
	var sources []string
	for _, c := range got {
		sources = append(sources, c.Source)
	}
	if !slices.Equal(sources, []string{"deezer", "lrclib", "netease"}) || !got[1].Instrumental || !got[2].TrackFoundNoLyrics {
		t.Errorf("种子 %+v", got)
	}
	if err := writeLyricsSeedFile(filepath.Join(t.TempDir(), "W-2.json"), results); err == nil {
		t.Error("种子目录外不该写")
	}
}

// 放久了没人取的种子(连写到一半留下的临时文件)清掉,新的留着;子目录不碰。
func TestSweepStaleLyricsSeeds(t *testing.T) {
	dir := useLyricsSeedDir(t)
	stale, fresh, temp := filepath.Join(dir, "old.json"), filepath.Join(dir, "new.json"), filepath.Join(dir, "old.json.tmp.42")
	for _, p := range []string{stale, fresh, temp} {
		writeRawSeed(t, p, []byte("{}"))
	}
	if err := os.Mkdir(filepath.Join(dir, "sub"), 0o700); err != nil {
		t.Fatal(err)
	}
	old := time.Now().Add(-lyricsSeedStaleAfter - time.Minute)
	for _, p := range []string{stale, temp, filepath.Join(dir, "sub")} {
		if err := os.Chtimes(p, old, old); err != nil {
			t.Fatal(err)
		}
	}
	sweepStaleLyricsSeeds(time.Now())
	if !fileGone(stale) || !fileGone(temp) || fileGone(fresh) || fileGone(filepath.Join(dir, "sub")) {
		t.Errorf("清扫: stale gone=%v temp gone=%v fresh gone=%v sub gone=%v",
			fileGone(stale), fileGone(temp), fileGone(fresh), fileGone(filepath.Join(dir, "sub")))
	}
}

// 种子目录名跟 App 侧 LyricsSearchService.seedDirectoryName 一致:App 往这里写、引擎只认这里。
func TestLyricsSeedDirMatchesSwift(t *testing.T) {
	src, err := os.ReadFile("../lyrimuse/Sources/lyrimuse/LyricsManager/LyricsSearchService.swift")
	if err != nil {
		t.Fatal(err)
	}
	if want := fmt.Sprintf("static let seedDirectoryName = %q", lyricsSeedDirName); !strings.Contains(string(src), want) {
		t.Errorf("LyricsSearchService.swift 里没有 %s", want)
	}
	if want := `["-candidates-out", seed.path]`; !strings.Contains(string(src), want) {
		t.Errorf("LyricsSearchService.swift 没按 -candidates-out 交种子路径(找 %s)", want)
	}
}

// 搜索那一步一开头就认种子:挂着种子时不问任何源,原样交回,这一轮记成答过话的联网源连上了。
func TestSeededCandidatesSkipTheSearch(t *testing.T) {
	setupRescoreTest(t, []string{"deezer"}, func(context.Context) { t.Error("挂着种子时不该去问歌词源") })
	seeds := []scoredLyricCandidateResult{
		{Source: "deezer", Lyrics: lyricsSeedTestBody, Score: 100},
		{Source: localFileLyricsSource, Lyrics: lyricsSeedTestBody, Score: 50},
	}
	ctx, round := withLyricSourceRound(withSeededLyricCandidates(context.Background(), seeds))
	ne, got := scoredLyricCandidatesStreaming(ctx, rescoreTestArtist, "Seeded", "Some Album", 180, nil)
	if ne != (neteaseInfo{}) || len(got) != 2 || got[0].Lyrics != lyricsSeedTestBody {
		t.Errorf("种子原样交回: %+v", got)
	}
	if !round.reachedSource("deezer") || round.reachedSource(localFileLyricsSource) {
		t.Error("答过话的联网源记成连上了,本地的不记")
	}
	got[0].Lyrics = "changed"
	if again, _ := seededLyricCandidates(ctx); again[0].Lyrics != lyricsSeedTestBody {
		t.Error("交出去的是副本,改了不影响种子")
	}
	src, err := os.ReadFile("enrich.go")
	if err != nil {
		t.Fatal(err)
	}
	body := string(src)
	i := strings.Index(body, "func scoredLyricCandidatesStreaming(")
	if i < 0 {
		t.Fatal("找不到 scoredLyricCandidatesStreaming")
	}
	body = body[i:]
	seed := strings.Index(body, "if seeds, ok := seededLyricCandidates(ctx); ok {\n\t\treturn neteaseInfo{}, seeds\n\t}")
	if first := strings.Index(body, "ctx = withLyricDeadlineMisses(ctx)"); seed < 0 || first < 0 || seed > first {
		t.Error("认种子那一句要排在 scoredLyricCandidatesStreaming 最前面")
	}
}

// setUpSeedRematchTest:重新匹配撤销那套环境(只开假 deezer、缓存落盘、编辑通道、撤销记录)加上状态文件。
func setUpSeedRematchTest(t *testing.T, entries map[string]enrichEntry) string {
	t.Helper()
	root := setUpRematchUndoTest(t, entries, false)
	setupLyricsRematchTest(t)
	return root
}

// searchSeedFor:按假 deezer 返回 body 真搜一轮(同 search-lyrics),把结果交回;之后 deezer 再被问就判失败(种子那一轮不该联网)。
func searchSeedFor(t *testing.T, artist, title, album, body string) []scoredLyricCandidateResult {
	t.Helper()
	resetDeezerCacheForTest(t)
	deezerResolve = func(_ context.Context, a, ti, _ string, _ float64, _ string) deezerResult {
		return deezerResult{lyrics: body, title: ti, artist: a, durationSecs: 180}
	}
	qa, qt, qal := searchQueryFields(artist, title, album)
	_, scored := scoredLyricCandidates(context.Background(), qa, qt, qal, 180)
	if !hasUsableLyricCandidate(scored) {
		t.Fatalf("前提:假 deezer 那一轮要有能用的候选: %+v", scored)
	}
	resetDeezerCacheForTest(t)
	deezerResolve = func(context.Context, string, string, string, float64, string) deezerResult {
		t.Error("带种子的那一轮不该去问歌词源")
		return deezerResult{}
	}
	return scored
}

// writeSearchSeed:searchSeedFor 搜到的写成种子文件(同 search-lyrics 的 -candidates-out),返回路径。
func writeSearchSeed(t *testing.T, name, artist, title, album, body string) string {
	t.Helper()
	path := filepath.Join(lyricsSeedDir(), name+".json")
	if err := writeLyricsSeedFile(path, searchSeedFor(t, artist, title, album, body)); err != nil {
		t.Fatal(err)
	}
	return path
}

// 整条路:带种子的请求不联网,按种子聚合、写回、报 changed 带 undo_id,种子删掉;撤销之后条目和整棵目录跟之前一样。
func TestSeededRematchAggregatesWithoutSearching(t *testing.T) {
	const title = "Seed Song"
	key := enrichKey(rescoreTestArtist, title, "Some Album")
	root := setUpSeedRematchTest(t, map[string]enrichEntry{key: {
		TS: 1, Lyrics: bt("[00:05.00]Old line one\n[00:15.00]Old line two"), LyricsSource: "deezer",
		LyricsScoringVersion: lyricsScoringVersion - 1,
	}})
	before, beforeJSON := undoTree(t, root), undoEntryJSON(t, key)
	seed := writeSearchSeed(t, "S-1", rescoreTestArtist, title, "Some Album", lyricsSeedTestBody)

	runLyricsRematch(context.Background(), lyricsRematchRequest{ID: "s1", Key: key, Seed: seed})

	s := readLyricsRematchStatusFile(t)
	if s.ID != "s1" || s.Running || s.Result == nil || s.Result.Outcome != lyricsRematchChanged || s.Result.UndoID == "" {
		t.Fatalf("结论 %+v", s.Result)
	}
	e, _ := cacheEntry(t, key)
	if !strings.HasPrefix(e.Lyrics.String(), "[00:05.00]Seed first line") || e.LyricsSource != "deezer" || e.LyricsAggregation == nil {
		t.Fatalf("应按种子聚合写回: source=%q agg=%v lyrics=%q", e.LyricsSource, e.LyricsAggregation != nil, e.Lyrics)
	}
	if !fileGone(seed) {
		t.Error("用过的种子要删掉")
	}
	if r := undoEdit(s.Result.UndoID); !r.OK {
		t.Fatalf("撤销: %+v", r)
	}
	if got := undoEntryJSON(t, key); got != beforeJSON {
		t.Errorf("撤销后条目:\n之前 %s\n之后 %s", beforeJSON, got)
	}
	diffUndoTree(t, "搜完自动聚合", before, undoTree(t, root))
}

// 原样采纳的候选(锁着,同「搜索歌词…」开着「锁定手选歌词」时采纳的那一条)照「重新自动匹配」换掉,两个标记清掉;
// 没锁的采纳同样换。
func TestSeededRematchReplacesAdoptedPick(t *testing.T) {
	const adopted = "[00:05.00]Adopted first line\n[00:15.00]Adopted second line\n[00:25.00]Adopted third line"
	locked := enrichKey(rescoreTestArtist, "Seed Locked Pick", "Some Album")
	loose := enrichKey(rescoreTestArtist, "Seed Loose Pick", "Some Album")
	setUpSeedRematchTest(t, map[string]enrichEntry{
		locked: {TS: 1, Lyrics: bt(adopted), LyricsSource: "deezer", ManualLyrics: true, ManualPickSHA: manualPickFingerprint(adopted)},
		loose:  {TS: 1, Lyrics: bt(adopted), LyricsSource: "deezer", ManualPickSHA: manualPickFingerprint(adopted)},
	})
	for _, c := range []struct{ key, title string }{{locked, "Seed Locked Pick"}, {loose, "Seed Loose Pick"}} {
		seed := writeSearchSeed(t, "P-"+strings.ReplaceAll(c.title, " ", "-"), rescoreTestArtist, c.title, "Some Album", lyricsSeedTestBody)
		got := runSeededLyricsRematch(context.Background(), c.key, seed, nil)
		e, _ := cacheEntry(t, c.key)
		if got.Outcome != lyricsRematchChanged || got.UndoID == "" || !strings.HasPrefix(e.Lyrics.String(), "[00:05.00]Seed first line") {
			t.Errorf("%s 采纳的候选应换成聚合结果: %+v lyrics=%q", c.title, got, e.Lyrics)
		}
		if e.ManualLyrics || e.lyricsFromUser() {
			t.Errorf("%s 换上之后不再是用户选的: manual=%v sha=%q", c.title, e.ManualLyrics, e.ManualPickSHA)
		}
	}
}

// 正文是用户自己给的不动:手改过的(锁着、指纹对不上或没有)、采用进来的导入文件(锁没锁都算)。结论分别是 kept_edited /
// kept_imported,种子照样删掉,没有 undo_id,条目一个字节都不变。
func TestSeededRematchKeepsUserLyrics(t *testing.T) {
	const hand = "[00:05.00]My own first line\n[00:15.00]My own second line"
	const imported = "[00:05.00]Imported first line\n[00:15.00]Imported second line"
	cases := []struct {
		title string
		entry enrichEntry
		want  string
	}{
		{"Seed Hand", enrichEntry{TS: 1, Lyrics: bt(hand), ManualLyrics: true}, lyricsRematchKeptEdited},
		{"Seed Hand After Pick", enrichEntry{TS: 1, Lyrics: bt(hand), LyricsSource: "deezer", ManualLyrics: true,
			ManualPickSHA: manualPickFingerprint(lyricsSeedTestBody)}, lyricsRematchKeptEdited},
		{"Seed Import Locked", enrichEntry{TS: 1, Lyrics: bt(imported), LyricsSource: importLyricsSource, ManualLyrics: true,
			ManualPickSHA: manualPickFingerprint(imported)}, lyricsRematchKeptImported},
		{"Seed Import Loose", enrichEntry{TS: 1, Lyrics: bt(imported), LyricsSource: importLyricsSource,
			ManualPickSHA: manualPickFingerprint(imported)}, lyricsRematchKeptImported},
	}
	entries := map[string]enrichEntry{}
	for _, c := range cases {
		entries[enrichKey(rescoreTestArtist, c.title, "Some Album")] = c.entry
	}
	setUpSeedRematchTest(t, entries)
	for _, c := range cases {
		key := enrichKey(rescoreTestArtist, c.title, "Some Album")
		beforeJSON := undoEntryJSON(t, key)
		seed := writeSearchSeed(t, "K-"+strings.ReplaceAll(c.title, " ", "-"), rescoreTestArtist, c.title, "Some Album", lyricsSeedTestBody)
		got := runSeededLyricsRematch(context.Background(), key, seed, nil)
		if got.Outcome != c.want || got.UndoID != "" || !got.HadLyrics {
			t.Errorf("%s: %+v", c.title, got)
		}
		if after := undoEntryJSON(t, key); after != beforeJSON {
			t.Errorf("%s 不该动:\n之前 %s\n之后 %s", c.title, beforeJSON, after)
		}
		if !fileGone(seed) {
			t.Errorf("%s 没用上的种子也要删掉", c.title)
		}
	}
	// 「重新自动匹配」按钮照旧换手改的(用户点的):两条路只差这一处。
	key := enrichKey(rescoreTestArtist, "Seed Hand", "Some Album")
	deezerResolve = func(_ context.Context, a, ti, _ string, _ float64, _ string) deezerResult {
		return deezerResult{lyrics: rescoreTestNewBody, title: ti, artist: a, durationSecs: 180}
	}
	if got := runLyricsRematchOne(context.Background(), key, nil); got.Outcome != lyricsRematchChanged {
		t.Errorf("「重新自动匹配」照旧换手改的: %+v", got)
	}
}

// 核对之后、那一轮记改动序号之前恰好落下一笔手改:那一轮按手动口径照换了 —— 当场撤回,结论改成 kept_edited。
func TestSeededRematchPutsBackHandEditLandingMidway(t *testing.T) {
	const hand = "[00:05.00]My own first line\n[00:15.00]My own second line"
	key := enrichKey(rescoreTestArtist, "Seed Midway", "Some Album")
	setUpSeedRematchTest(t, map[string]enrichEntry{key: {TS: 1, Lyrics: bt(hand), ManualLyrics: true}})
	beforeJSON := undoEntryJSON(t, key)
	seeds := searchSeedFor(t, rescoreTestArtist, "Seed Midway", "Some Album", lyricsSeedTestBody)
	// 不经 runSeededLyricsRematch 的核对,直接按手动口径跑:就是手改恰好落在核对之后的样子。
	got := runLyricsRematchOne(withSeededLyricCandidates(context.Background(), seeds), key, nil)
	if got.Outcome != lyricsRematchChanged || got.UndoID == "" {
		t.Fatalf("前提:手动口径照换手改的: %+v", got)
	}
	got = undoSeededOverUserLyrics(key, got)
	if got.Outcome != lyricsRematchKeptEdited || got.UndoID != "" {
		t.Errorf("结论应改成 kept_edited: %+v", got)
	}
	if after := undoEntryJSON(t, key); after != beforeJSON {
		t.Errorf("手改的那份要放回去:\n之前 %s\n之后 %s", beforeJSON, after)
	}
	// 写回之前不是用户给的:原样报。
	if r := undoSeededOverUserLyrics(key, lyricsRematchResult{Outcome: lyricsRematchUnchanged}); r.Outcome != lyricsRematchUnchanged {
		t.Errorf("没有 undo_id 的原样报: %+v", r)
	}
}

// 这一首正在别处搜索(首次解析、后台升级重试):等它一会儿再聚合;等不到报 busy、什么都不写。补空扫描在跑:当场 busy,种子删掉。
func TestSeededRematchBusy(t *testing.T) {
	const title = "Seed Busy"
	key := enrichKey(rescoreTestArtist, title, "Some Album")
	setUpSeedRematchTest(t, map[string]enrichEntry{key: {TS: 1, Lyrics: bt("[00:05.00]Old line one\n[00:15.00]Old line two"),
		LyricsSource: "deezer"}})
	savedWait, savedPoll := lyricsSeedBusyWait, lyricsSeedBusyPoll
	t.Cleanup(func() { lyricsSeedBusyWait, lyricsSeedBusyPoll = savedWait, savedPoll })
	lyricsSeedBusyWait, lyricsSeedBusyPoll = 150*time.Millisecond, 10*time.Millisecond
	setInflight := func(v bool) {
		enrichMu.Lock()
		if v {
			enrichInflight[key] = true
		} else {
			delete(enrichInflight, key)
		}
		enrichMu.Unlock()
	}
	t.Cleanup(func() { setInflight(false) })
	beforeJSON := undoEntryJSON(t, key)

	setInflight(true)
	seed := writeSearchSeed(t, "B-1", rescoreTestArtist, title, "Some Album", lyricsSeedTestBody)
	if got := runSeededLyricsRematch(context.Background(), key, seed, nil); got.Outcome != lyricsRematchBusy {
		t.Errorf("一直在别处搜索: %+v", got)
	}
	if undoEntryJSON(t, key) != beforeJSON || !fileGone(seed) {
		t.Error("busy 时什么都不写,种子照样删掉")
	}

	// 等的这段时间里那边搜完了:接着聚合。
	lyricsSeedBusyWait = 5 * time.Second
	seed = writeSearchSeed(t, "B-2", rescoreTestArtist, title, "Some Album", lyricsSeedTestBody)
	setInflight(true)
	go func() {
		time.Sleep(50 * time.Millisecond)
		setInflight(false)
	}()
	if got := runSeededLyricsRematch(context.Background(), key, seed, nil); got.Outcome != lyricsRematchChanged {
		t.Errorf("那边搜完之后接着聚合: %+v", got)
	}

	// 首次解析还在飞、条目还没建出来:同样等它;建出来之后接着聚合。真没有这一首(没人在搜)当场 missing。
	enrichMu.Lock()
	saved := enrichCache[key]
	delete(enrichCache, key)
	enrichMu.Unlock()
	lyricsSeedBusyWait = 150 * time.Millisecond
	seed = writeSearchSeed(t, "B-M1", rescoreTestArtist, title, "Some Album", lyricsSeedTestBody)
	if got := runSeededLyricsRematch(context.Background(), key, seed, nil); got.Outcome != lyricsRematchMissing {
		t.Errorf("没有这一首、也没人在搜: %+v", got)
	}
	lyricsSeedBusyWait = 5 * time.Second
	seed = writeSearchSeed(t, "B-M2", rescoreTestArtist, title, "Some Album", lyricsSeedTestBody)
	setInflight(true)
	go func() {
		time.Sleep(50 * time.Millisecond)
		enrichMu.Lock()
		enrichCache[key] = saved
		delete(enrichInflight, key)
		enrichMu.Unlock()
	}()
	if got := runSeededLyricsRematch(context.Background(), key, seed, nil); got.Outcome != lyricsRematchUnchanged &&
		got.Outcome != lyricsRematchChanged {
		t.Errorf("首次解析建出条目之后接着聚合: %+v", got)
	}

	// 补空扫描在跑:不接,种子删掉。
	seed = writeSearchSeed(t, "B-3", rescoreTestArtist, title, "Some Album", lyricsSeedTestBody)
	lyricsFillSweepMu.Lock()
	lyricsFillSweepRunning = true
	lyricsFillSweepMu.Unlock()
	t.Cleanup(func() {
		lyricsFillSweepMu.Lock()
		lyricsFillSweepRunning = false
		lyricsFillSweepMu.Unlock()
	})
	runLyricsRematch(context.Background(), lyricsRematchRequest{ID: "b3", Key: key, Seed: seed})
	if s := readLyricsRematchStatusFile(t); s.Result == nil || s.Result.Outcome != lyricsRematchBusy {
		t.Errorf("补空扫描在跑: %+v", s.Result)
	}
	if !fileGone(seed) {
		t.Error("没开跑的那一轮种子也要删掉")
	}
}

// 种子取不出来(路径不合规、内容不对):什么都不做,结论 seed_invalid;请求里没有种子的照旧走 lyricsRematchRun。
func TestSeededRematchInvalidSeed(t *testing.T) {
	key := enrichKey(rescoreTestArtist, "Seed Invalid", "Some Album")
	setUpSeedRematchTest(t, map[string]enrichEntry{key: {TS: 1, Lyrics: bt("[00:05.00]Old line one"), LyricsSource: "deezer"}})
	beforeJSON := undoEntryJSON(t, key)
	if err := os.MkdirAll(lyricsSeedDir(), 0o700); err != nil {
		t.Fatal(err)
	}
	broken := filepath.Join(lyricsSeedDir(), "I-1.json")
	writeRawSeed(t, broken, []byte("not json"))
	for _, seed := range []string{broken, filepath.Join(t.TempDir(), "I-2.json")} {
		if got := runSeededLyricsRematch(context.Background(), key, seed, nil); got.Outcome != lyricsRematchSeedInvalid {
			t.Errorf("%s: %+v", seed, got)
		}
	}
	if undoEntryJSON(t, key) != beforeJSON {
		t.Error("种子取不出来时什么都不写")
	}

	called := ""
	lyricsRematchRun = func(context.Context, string, func(int, int)) lyricsRematchResult {
		called = "plain"
		return lyricsRematchResult{Outcome: lyricsRematchUnchanged}
	}
	savedSeeded := lyricsRematchSeededRun
	t.Cleanup(func() { lyricsRematchSeededRun = savedSeeded })
	lyricsRematchSeededRun = func(_ context.Context, _ string, seed string, _ func(int, int)) lyricsRematchResult {
		called = "seeded:" + seed
		return lyricsRematchResult{Outcome: lyricsRematchUnchanged}
	}
	runLyricsRematch(context.Background(), lyricsRematchRequest{ID: "p", Key: key})
	if called != "plain" {
		t.Errorf("没带种子走 lyricsRematchRun: %q", called)
	}
	runLyricsRematch(context.Background(), lyricsRematchRequest{ID: "q", Key: key, Seed: "/s.json"})
	if called != "seeded:/s.json" {
		t.Errorf("带种子走 lyricsRematchSeededRun: %q", called)
	}
}
