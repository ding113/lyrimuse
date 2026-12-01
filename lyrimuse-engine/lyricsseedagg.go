package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"time"
)

// 「搜索候选歌词」面板搜完自动聚合(见 docs/research/lyrics-rewrite/23-search-sheet-aggregation.md)。
//
// 面板那一轮多轮搜索(search-lyrics 子进程,searchcli.go)正常搜完、有能用的候选时,子进程把最后那份候选写进引擎请求目录下的
// 种子目录(-candidates-out),App 带着这个文件发一次「重新自动匹配」请求(lyricsRematchRequest.Seed)。这一轮不再联网:
// scoredLyricCandidatesStreaming 开头认出 ctx 上的种子就原样交回去,后面照「重新自动匹配」走 —— rescoreLyricsWith /
// retryLyricsUpgradeWith 的手动口径、撤销记录、结论、状态文件、共享组跟随,一处都不另写。
//
// 跟「重新自动匹配」只差一处:正文是用户自己给的不换 —— 手改过(lyricsHandEdited,结论 kept_edited),或者用的是采用进来的
// 导入文件(结论 kept_imported,面板上写着「采用后不会被自动匹配替换」)。按钮是用户点的,手改的也照换;这里只是一轮搜索搜完了。
// 原样采纳的候选(manual_pick_sha 对得上正文,锁没锁都算)照换,两个标记照「重新自动匹配」那样清。
//
// 种子文件只认种子目录这一层里、名字是字母数字加 -_ 的 .json;读之前查清楚不是软链接、不超过 lyricsSeedMaxBytes,源名都认得;
// 取过(读成、读不成)就删。没人来取的(搜完没聚合、App 退了)由 sweepStaleLyricsSeeds 清。

const (
	// lyricsSeedDirName:种子目录,在引擎请求目录(enrichEditDir,lyrimuse-enrich-requests)下面一层。跟 App 侧
	// LyricsSearchService.seedDirectoryName 逐字节一致(TestLyricsSeedDirMatchesSwift 对着查)。不放请求目录本层:那一层的 .json
	// 都会被当成改动请求认领(processEnrichEditRequests)。
	lyricsSeedDirName = "search-seeds"
	// lyricsSeedVersion:种子文件的格式版本,对不上整份不用。App 和引擎是同一次构建打的包,对不上只可能是新旧进程交接那一下。
	lyricsSeedVersion = 1
	// lyricsSeedMaxBytes:一份种子大过这个不读、不写。十几个源各带整首正文、逐字、译文、读音,一首也就几 MB。
	lyricsSeedMaxBytes = 16 << 20
	// lyricsSeedMaxCandidates:一份种子最多几条候选(一个源可能带回好几条:别名轮、换时长那一轮)。
	lyricsSeedMaxCandidates = 256
	// lyricsSeedStaleAfter:种子目录里放了这么久还没人取的,当成没人要了。
	lyricsSeedStaleAfter = 10 * time.Minute
)

// lyricsSeedBusyWait / lyricsSeedBusyPoll:这一首正在别处搜索(首次解析、后台升级重试)时先等它一会儿再聚合,不像按钮那样当场报
// busy —— 面板搜完就该聚合,不该让人为这个再搜一遍。等的上限低于 App 那边「多久没动静就当这一轮没了」(LyricsRematch.stallTimeout)。
// 测试里改短。
var (
	lyricsSeedBusyWait = 60 * time.Second
	lyricsSeedBusyPoll = 500 * time.Millisecond
)

// lyricsSeedNameRe:种子文件名。App 用 UUID 起名(LyricsSearchService.newSeedURL)。
var lyricsSeedNameRe = regexp.MustCompile(`^[A-Za-z0-9][A-Za-z0-9_-]{0,127}\.json$`)

// lyricsSeedFile 是种子文件的内容:search-lyrics 最后那一份候选。
type lyricsSeedFile struct {
	Version    int                          `json:"version"`
	Candidates []scoredLyricCandidateResult `json:"candidates"`
}

// lyricsSeedDir:种子目录。常驻进程按 main() 登记的请求目录算;一次性子命令(search-lyrics)没登记,按数据目录拼出同一个位置
// (App 起子进程时带着 LYRIMUSE_CONFIG_DIR,两边是同一个目录)。拿不到数据目录时为空串,什么都不认。
func lyricsSeedDir() string {
	if enrichEditDir != "" {
		return filepath.Join(enrichEditDir, lyricsSeedDirName)
	}
	if configDir() == "" {
		return ""
	}
	return filepath.Join(configFilePath(clientName+"-enrich-requests"), lyricsSeedDirName)
}

// lyricsSeedDirReady:种子目录在、是个真目录(不是软链接:跟着它走就会去读、去删别处的文件)。
func lyricsSeedDirReady(dir string) error {
	if dir == "" {
		return errors.New("no seed directory")
	}
	fi, err := os.Lstat(dir)
	if err != nil {
		return err
	}
	if !fi.IsDir() {
		return fmt.Errorf("seed directory %s is not a plain directory", tildeHome(dir))
	}
	return nil
}

// lyricsSeedPathCheck:path 是不是种子目录里一份合规的种子文件路径(只看路径和目录,不碰文件本身):绝对路径、Clean 过、名字合规、
// 上一层就是种子目录(字面不同时按 inode 比:数据目录前面那段可以经软链接),种子目录本身不是软链接。
func lyricsSeedPathCheck(path string) error {
	dir := lyricsSeedDir()
	switch {
	case dir == "":
		return errors.New("no seed directory")
	case path == "" || !filepath.IsAbs(path) || filepath.Clean(path) != path:
		return fmt.Errorf("seed path %q is not a clean absolute path", path)
	case !lyricsSeedNameRe.MatchString(filepath.Base(path)):
		return fmt.Errorf("unexpected seed file name %q", filepath.Base(path))
	}
	if err := lyricsSeedDirReady(dir); err != nil {
		return err
	}
	if filepath.Dir(path) == dir {
		return nil
	}
	parent, err := os.Stat(filepath.Dir(path))
	if err != nil {
		return err
	}
	seeds, err := os.Stat(dir)
	if err != nil {
		return err
	}
	if !os.SameFile(parent, seeds) {
		return fmt.Errorf("seed path %q is outside the seed directory", path)
	}
	return nil
}

// knownLyricSource:s 是引擎认得的歌词源名(联网的、播放器本地的、导入的)。
func knownLyricSource(s string) bool {
	return s != "" && (slices.Contains(lyricSourceNames, s) || slices.Contains(lyricCandidateTieOrder, s))
}

// lyricsSeedCandidates:写进种子的那一份 —— search-lyrics 最后那一行的候选,只是不滤掉搭车的标记(纯音乐、有歌无词):写回那一层
// 要靠它们判纯音乐、判当前来源这一轮答没答话。关掉的源照样滤掉(同一轮真去搜不会问它)。不改传进来的切片。
func lyricsSeedCandidates(results []scoredLyricCandidateResult) []scoredLyricCandidateResult {
	out := make([]scoredLyricCandidateResult, 0, len(results))
	for _, r := range results {
		if lyricSourceEnabled(r.Source) {
			out = append(out, r)
		}
	}
	return out
}

// writeLyricsSeedFile:search-lyrics 收尾时写种子(-candidates-out)。路径不合规不写;种子目录没有就建(只给自己读写)。
// 原子写(writeFileAtomic):App 等子进程退出才去看,看到的不会是半截。
func writeLyricsSeedFile(path string, results []scoredLyricCandidateResult) error {
	dir := lyricsSeedDir()
	if dir == "" {
		return errors.New("no seed directory")
	}
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return err
	}
	if err := lyricsSeedPathCheck(path); err != nil {
		return err
	}
	data, err := json.Marshal(lyricsSeedFile{Version: lyricsSeedVersion, Candidates: lyricsSeedCandidates(results)})
	if err != nil {
		return err
	}
	if len(data) > lyricsSeedMaxBytes {
		return fmt.Errorf("candidates are %d bytes, over the %d byte cap", len(data), lyricsSeedMaxBytes)
	}
	return writeFileAtomic(path, data)
}

// readLyricsSeedFile 读一份种子:先 Lstat 认准是普通文件(不是软链接)、不超过上限,打开之后核对打开的就是 Lstat 看到的那个文件
// (两步之间被换成软链接的不认),再解 JSON(parseLyricsSeed)。
func readLyricsSeedFile(path string) ([]scoredLyricCandidateResult, error) {
	li, err := os.Lstat(path)
	if err != nil {
		return nil, err
	}
	if !li.Mode().IsRegular() {
		return nil, fmt.Errorf("seed %s is not a regular file", tildeHome(path))
	}
	if li.Size() > lyricsSeedMaxBytes {
		return nil, fmt.Errorf("seed is %d bytes, over the %d byte cap", li.Size(), lyricsSeedMaxBytes)
	}
	f, err := os.Open(path)
	if err != nil {
		noteFileErr("read", path, err)
		return nil, err
	}
	defer f.Close()
	if fi, err := f.Stat(); err != nil || !os.SameFile(li, fi) {
		return nil, fmt.Errorf("seed %s changed while it was opened", tildeHome(path))
	}
	data, err := io.ReadAll(io.LimitReader(f, lyricsSeedMaxBytes+1))
	if err != nil {
		noteFileErr("read", path, err)
		return nil, err
	}
	if len(data) > lyricsSeedMaxBytes {
		return nil, fmt.Errorf("seed is over the %d byte cap", lyricsSeedMaxBytes)
	}
	return parseLyricsSeed(data)
}

// parseLyricsSeed:版本对、条数不超、每条的源名都认得(有一条认不出整份不用);关掉的源丢掉。一条能用的都不剩也不用。
func parseLyricsSeed(data []byte) ([]scoredLyricCandidateResult, error) {
	var seed lyricsSeedFile
	if err := json.Unmarshal(data, &seed); err != nil {
		return nil, err
	}
	if seed.Version != lyricsSeedVersion {
		return nil, fmt.Errorf("seed version %d, want %d", seed.Version, lyricsSeedVersion)
	}
	if len(seed.Candidates) > lyricsSeedMaxCandidates {
		return nil, fmt.Errorf("seed has %d candidates, over the %d cap", len(seed.Candidates), lyricsSeedMaxCandidates)
	}
	out := make([]scoredLyricCandidateResult, 0, len(seed.Candidates))
	for _, c := range seed.Candidates {
		if !knownLyricSource(c.Source) {
			return nil, fmt.Errorf("seed names an unknown lyric source %q", c.Source)
		}
		if lyricSourceEnabled(c.Source) {
			out = append(out, c)
		}
	}
	if len(out) == 0 {
		return nil, errors.New("seed has no candidates")
	}
	return out, nil
}

// takeLyricsSeed 取走一份种子:路径合规才碰它;读完(读不成也一样)就删,一份种子只用一次。
func takeLyricsSeed(path string) ([]scoredLyricCandidateResult, error) {
	if err := lyricsSeedPathCheck(path); err != nil {
		return nil, err
	}
	defer func() { noteFileErr("remove", path, removeIfExists(path)) }()
	return readLyricsSeedFile(path)
}

// discardLyricsSeed:没用上的种子(这一轮没开跑就收场)删掉。路径不合规的不碰:那可能根本不是种子。
func discardLyricsSeed(path string) {
	if path == "" || lyricsSeedPathCheck(path) != nil {
		return
	}
	noteFileErr("remove", path, removeIfExists(path))
}

// sweepStaleLyricsSeeds 清掉种子目录里放了 lyricsSeedStaleAfter 还没人取的文件(连 writeFileAtomic 半路留下的临时文件)。
// 只看这一层的普通文件;种子目录是软链接时不动。
func sweepStaleLyricsSeeds(now time.Time) {
	dir := lyricsSeedDir()
	if lyricsSeedDirReady(dir) != nil {
		return
	}
	entries, err := os.ReadDir(dir)
	if err != nil {
		noteFileErr("read", dir, err)
		return
	}
	for _, ent := range entries {
		if !ent.Type().IsRegular() {
			continue
		}
		info, err := ent.Info()
		if err != nil || now.Sub(info.ModTime()) < lyricsSeedStaleAfter {
			continue
		}
		path := filepath.Join(dir, ent.Name())
		noteFileErr("remove", path, removeIfExists(path))
	}
}

// ---- 不联网的那一轮 ----

type lyricsSeedKey struct{}

// withSeededLyricCandidates:这一轮(重评、补空)不去搜,拿 seeds 当搜索结果(scoredLyricCandidatesStreaming 开头认它)。
func withSeededLyricCandidates(ctx context.Context, seeds []scoredLyricCandidateResult) context.Context {
	return context.WithValue(ctx, lyricsSeedKey{}, slices.Clone(seeds))
}

// seededLyricCandidates:ctx 上挂着搜索面板交来的种子时返回它的一份副本(调用方随便改)。顺带把这一轮记成这些联网源答过话:
// 真去搜时由 doHTTPTracked 记,写回那一层据它判这一轮连没连上歌词源(round.reachedAny)。
func seededLyricCandidates(ctx context.Context) ([]scoredLyricCandidateResult, bool) {
	if ctx == nil {
		return nil, false
	}
	seeds, ok := ctx.Value(lyricsSeedKey{}).([]scoredLyricCandidateResult)
	if !ok {
		return nil, false
	}
	round := lyricSourceRoundFrom(ctx)
	for _, s := range lyricSourcesResponded(seeds) {
		if slices.Contains(lyricSourceNames, s) {
			round.markReached(s)
		}
	}
	return slices.Clone(seeds), true
}

// lyricsRematchSeededRun 跑一轮带种子的「重新自动匹配」(搜索面板搜完自动聚合)。单测换成假的。
var lyricsRematchSeededRun = runSeededLyricsRematch

// runSeededLyricsRematch:种子取不出来就什么都不做(seed_invalid);正文是用户自己给的不动(seededRematchKeeps);别的交给
// runLyricsRematchOne(ctx 上挂着种子,不联网)。这一首正在别处搜索时隔一会儿再试(seededRematchWaits),等过 lyricsSeedBusyWait
// 才照那一次的结论报。
func runSeededLyricsRematch(ctx context.Context, key, seedPath string, progress func(done, total int)) lyricsRematchResult {
	sweepStaleLyricsSeeds(time.Now())
	seeds, err := takeLyricsSeed(seedPath)
	if err != nil {
		slog.Warn("lyrics rematch: search seed unusable", "key", key, "err", err)
		return lyricsRematchResult{Outcome: lyricsRematchSeedInvalid}
	}
	slog.Info("lyrics rematch: aggregating the search candidates", "key", key, "candidates", len(seeds),
		"sources", len(lyricSourcesWithCandidates(seeds)))
	seeded := withSeededLyricCandidates(ctx, seeds)
	deadline := time.Now().Add(lyricsSeedBusyWait)
	for {
		if kept, ok := seededRematchKeeps(key); ok {
			return kept
		}
		result := runLyricsRematchOne(seeded, key, progress)
		if !seededRematchWaits(key, result) || !time.Now().Before(deadline) {
			return undoSeededOverUserLyrics(key, result)
		}
		select {
		case <-ctx.Done():
			return lyricsRematchResult{Outcome: lyricsRematchCancelled}
		case <-time.After(lyricsSeedBusyPoll):
		}
	}
}

// seededRematchWaits:这一次没跑成,是因为这首正在别处搜索 —— busy,或者首次解析还在飞、条目还没建出来(runLyricsRematchOne
// 先看条目在不在,那时报的是 missing)。真没有这首(删了)不等。
func seededRematchWaits(key string, r lyricsRematchResult) bool {
	switch r.Outcome {
	case lyricsRematchBusy:
		return true
	case lyricsRematchMissing:
		enrichMu.Lock()
		defer enrichMu.Unlock()
		return enrichInflight[key]
	}
	return false
}

// seededAggregationKeeps:搜完自动聚合不动这一条时给出结论码,动的话是空串。手改过的正文(lyricsHandEdited)、用的是采用进来的
// 导入文件(来源 import、正文还是用户给的那份,lyricsFromUser)都不动。原样采纳的候选、自动选的照换。
func seededAggregationKeeps(e enrichEntry) string {
	switch {
	case e.lyricsHandEdited():
		return lyricsRematchKeptEdited
	case e.LyricsSource == importLyricsSource && e.lyricsFromUser():
		return lyricsRematchKeptImported
	}
	return ""
}

// seededRematchKeeps:这一首此刻的正文是用户自己给的时给出「没动」的结论。缓存里没有这首时交给 runLyricsRematchOne 报 missing。
func seededRematchKeeps(key string) (lyricsRematchResult, bool) {
	enrichMu.Lock()
	e, ok := enrichCache[key]
	enrichMu.Unlock()
	if !ok {
		return lyricsRematchResult{}, false
	}
	outcome := seededAggregationKeeps(e)
	if outcome == "" {
		return lyricsRematchResult{}, false
	}
	slog.Info("lyrics rematch: kept the user's own lyrics, not aggregating the search candidates", "key", key, "outcome", outcome)
	return lyricsRematchResult{Outcome: outcome, Previous: e.LyricsSource, HadLyrics: !e.Lyrics.IsZero()}, true
}

// undoSeededOverUserLyrics:核对(seededRematchKeeps)之后、那一轮记下改动序号之前恰好落下一笔手改时,那一轮按手动口径照换了 ——
// 撤销记录里这一首写回之前的样子就是用户给的那份。这时当场撤回(undo_edit,同 App 点「撤销」),结论改成没动。撤不回(之后又被
// 改过)就照原结论报。
func undoSeededOverUserLyrics(key string, result lyricsRematchResult) lyricsRematchResult {
	if result.UndoID == "" {
		return result
	}
	var before enrichEntry
	keep := ""
	enrichMu.Lock()
	if rec := enrichUndos[result.UndoID]; rec != nil {
		if s := rec.slots[key]; s != nil && s.existed {
			before, keep = s.before, seededAggregationKeeps(s.before)
		}
	}
	enrichMu.Unlock()
	if keep == "" {
		return result
	}
	if res := applyEnrichEdit(enrichEditRequest{ID: "search-seed-guard", Op: "undo_edit", UndoID: result.UndoID}); !res.OK {
		slog.Warn("lyrics rematch: could not put back the user's lyrics replaced by a search aggregation", "key", key, "err", res.Error)
		return result
	}
	slog.Info("lyrics rematch: put back the user's lyrics edited while the search candidates were aggregated", "key", key)
	return lyricsRematchResult{Outcome: keep, Previous: before.LyricsSource, HadLyrics: !before.Lyrics.IsZero()}
}
