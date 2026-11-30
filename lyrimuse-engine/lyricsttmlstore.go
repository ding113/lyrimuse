package main

import (
	"log"
	"log/slog"
	"os"
	"path/filepath"
	"strings"
)

// 聚合结果的 TTML 落盘:`<配置目录>/lyrimuse-lyrics-ttml/<sha256(key) 前 32 位十六进制>.ttml`,一首一个,照
// lyrimuse-lyrics-bodies/ 的规矩(enrichindex.go):
//
//   - 名字:跟正文小文件、判决旁路文件同一个 key 摘要(decisionSidecarName),只是后缀换成 .ttml;
//   - 写:只在保存那一步写(saveEnrichCacheChecked 取快照时 prepareLyricsTTMLLocked 摘下待写的那份,锁外 writeFileAtomic),
//     排在正文小文件和主缓存之前 —— 主缓存里那条的 lyrics_aggregation.ttml 一落盘,读的一方就会去找这个文件;
//   - 删:条目的歌词不再是聚合结果(手改、采纳候选、清空、文件自带歌词优先……,出处被清掉)或者条目没了,下一次保存删掉它的
//     TTML;常驻进程启动时 sweepLyricsTTMLDir 再扫一遍,删掉没有哪条出处指着的文件和写到一半的临时文件。
//
// 文件名按 key 定,出处里的路径就对着这条的 key。歌词族字段从别的条目整套搬过来的(同曲共享、跨专辑复用、KKBOX 歌手写法复用、
// key 归一改名)路径对不上这条的 key:保存时从原路径复制一份过来、改记成自己的(复制失败就清空路径,等下一次聚合重写)。
//
// TTML 是派生数据:写失败只记一行错误、清空出处里的路径,不卡歌词落盘。正文几块(LRC / YRC / 译文 / 罗马音 / 背景人声)仍是
// 现有各个展示面读的那一份。
//
// 每份 TTML 旁边跟着一份同名的时间材料 <名字>.timings.json.gz(lyricsaudioalign.go 的 lyricsTimingSidecar:并音频之前的合成
// 结果、各文本来源的逐字时间、并进来的音频对齐结果),写、复制、删、启动清理都跟着它的 TTML 走:同一个写的活里先写 TTML 再写
// 它(里面记着这份 TTML 的 sha256),复制时一起复制,删时一起删,TTML 没人指着了它也删。

var (
	// lyricsTTMLKnown:这个进程认为盘上有 TTML 的 key(这个进程写过的,或者第一次保存时条目上就带着自己的路径的)。
	// enrichSaveMu 保护;nil = 还没种过。
	lyricsTTMLKnown    map[string]bool
	lyricsTTMLKnownDir string
	// lyricsTTMLRelMemo:key → 相对路径,省得每次保存给每条聚合条目算一遍摘要。enrichSaveMu 保护。
	lyricsTTMLRelMemo map[string]string
)

// lyricsTTMLDirName:目录名,也是出处里相对路径的第一段。
var lyricsTTMLDirName = clientName + "-lyrics-ttml"

// lyricsTTMLDir:TTML 目录;没有落盘路径(测试、只读子命令)时为空。
func lyricsTTMLDir() string {
	if enrichPath == "" {
		return ""
	}
	return filepath.Join(filepath.Dir(enrichPath), lyricsTTMLDirName)
}

// lyricsTTMLName:这条的 TTML 文件名。
func lyricsTTMLName(key string) string {
	return strings.TrimSuffix(decisionSidecarName(key), ".json") + ".ttml"
}

// lyricsTTMLRelPath:这条的 TTML 相对配置目录的路径(写进 lyrics_aggregation.ttml)。
func lyricsTTMLRelPath(key string) string {
	return lyricsTTMLDirName + "/" + lyricsTTMLName(key)
}

// lyricsTTMLRelMemoized:同 lyricsTTMLRelPath,按 key 记着。调用方持 enrichSaveMu。
func lyricsTTMLRelMemoized(key string) string {
	if lyricsTTMLRelMemo == nil {
		lyricsTTMLRelMemo = map[string]string{}
	}
	if rel, ok := lyricsTTMLRelMemo[key]; ok {
		return rel
	}
	rel := lyricsTTMLRelPath(key)
	lyricsTTMLRelMemo[key] = rel
	return rel
}

// lyricsTTMLAbsPath:出处里的相对路径 → 绝对路径。不在 TTML 目录里的(写坏的、别人写的)返回空串,不去碰。
func lyricsTTMLAbsPath(rel string) string {
	dir := lyricsTTMLDir()
	name, ok := strings.CutPrefix(rel, lyricsTTMLDirName+"/")
	if dir == "" || !ok || name == "" || strings.ContainsAny(name, `/\`) || !strings.HasSuffix(name, ".ttml") {
		return ""
	}
	return filepath.Join(dir, name)
}

// lyricsTTMLJob:一次保存要做的一件文件事(TTML 和它旁边的时间材料一起)。
type lyricsTTMLJob struct {
	key      string
	content  *string              // 写这一份
	timing   *lyricsTimingSidecar // 跟 content 一起写的时间材料;nil = 没有(旧的那份删掉)
	copyFrom string               // 从这个相对路径复制过来(content 为 nil 时),时间材料一起复制
	remove   bool
}

// beginLyricsTTMLSaveLocked:保存取快照之前调,返回这一次要不要按「第一次保存」种 lyricsTTMLKnown。调用方持 enrichSaveMu。
func beginLyricsTTMLSaveLocked() (seed bool) {
	dir := lyricsTTMLDir()
	if lyricsTTMLKnown == nil || lyricsTTMLKnownDir != dir {
		lyricsTTMLKnown, lyricsTTMLKnownDir = map[string]bool{}, dir
		return true
	}
	return false
}

// prepareLyricsTTMLLocked:保存取快照时对每一条调一次(持 enrichSaveMu 与 enrichMu),摘下待写的 TTML、把出处里的路径改成这条
// 自己的,要做的文件事追加进 jobs。返回改过的条目(整条替换,不原地改)和改没改。
func prepareLyricsTTMLLocked(key string, e enrichEntry, seed bool, jobs *[]lyricsTTMLJob) (enrichEntry, bool) {
	if lyricsTTMLDir() == "" {
		// 不落盘的运行模式:没有地方写,待写的那份丢掉(出处里的路径留空)。
		if e.lyricsTTMLPending != nil || e.lyricsTimingPending != nil {
			e.lyricsTTMLPending, e.lyricsTimingPending = nil, nil
			return e, true
		}
		return e, false
	}
	agg := e.LyricsAggregation
	if agg == nil && e.lyricsTTMLPending == nil && e.lyricsTimingPending == nil && !lyricsTTMLKnown[key] {
		return e, false // 绝大多数非聚合条目:什么都不用算
	}
	changed := false
	if e.lyricsTTMLPending == nil && e.lyricsTimingPending != nil {
		e.lyricsTimingPending = nil // 时间材料总是跟一份新的 TTML 一起写;单独剩下的(不该有)丢掉
		changed = true
	}
	rel := lyricsTTMLRelMemoized(key)
	if seed && agg != nil && agg.TTML == rel {
		lyricsTTMLKnown[key] = true // 读进来的条目带着自己的路径:文件当它在(保存总是先写 TTML 再写主缓存)
	}
	switch {
	case e.lyricsTTMLPending != nil:
		content, timing := e.lyricsTTMLPending, e.lyricsTimingPending
		e.lyricsTTMLPending, e.lyricsTimingPending = nil, nil
		if agg == nil {
			if lyricsTTMLKnown[key] {
				*jobs = append(*jobs, lyricsTTMLJob{key: key, remove: true})
				delete(lyricsTTMLKnown, key)
			}
			return e, true
		}
		if agg.TTML != rel {
			a := *agg
			a.TTML = rel
			e.LyricsAggregation = &a
		}
		*jobs = append(*jobs, lyricsTTMLJob{key: key, content: content, timing: timing})
		lyricsTTMLKnown[key] = true
		return e, true
	case agg != nil && agg.TTML != "" && agg.TTML != rel:
		a := *agg
		a.TTML = rel
		e.LyricsAggregation = &a
		*jobs = append(*jobs, lyricsTTMLJob{key: key, copyFrom: agg.TTML})
		lyricsTTMLKnown[key] = true
		return e, true
	case agg == nil && lyricsTTMLKnown[key]:
		*jobs = append(*jobs, lyricsTTMLJob{key: key, remove: true})
		delete(lyricsTTMLKnown, key)
	}
	return e, changed
}

// lyricsTTMLOrphanJobsLocked:这个进程知道有 TTML、条目却已经不在快照里的(删了、撤回、并掉了),删它们的文件。
// 调用方持 enrichSaveMu。
func lyricsTTMLOrphanJobsLocked(snapshot map[string]enrichEntry) []lyricsTTMLJob {
	var jobs []lyricsTTMLJob
	for k := range lyricsTTMLKnown {
		if _, ok := snapshot[k]; !ok {
			jobs = append(jobs, lyricsTTMLJob{key: k, remove: true})
			delete(lyricsTTMLKnown, k)
		}
	}
	return jobs
}

// runLyricsTTMLJobs 在锁外做文件事:先写、再复制、最后删(复制的源可能正是这一批里要删的那条)。返回没做成的写 / 复制
// 对应的 key:调用方把它们出处里的路径清空。调用方持 enrichSaveMu。
func runLyricsTTMLJobs(jobs []lyricsTTMLJob) (failed []string) {
	if len(jobs) == 0 {
		return nil
	}
	dir := lyricsTTMLDir()
	if dir == "" {
		return nil
	}
	needDir := false
	for _, j := range jobs {
		if !j.remove {
			needDir = true
			break
		}
	}
	if needDir {
		if err := os.MkdirAll(dir, 0o755); err != nil {
			slog.Error("lyrics ttml: mkdir", "err", err)
			for _, j := range jobs {
				if !j.remove {
					failed = append(failed, j.key)
				}
			}
			return failed
		}
	}
	written := 0
	for _, j := range jobs {
		if j.content == nil {
			continue
		}
		if err := writeFileAtomic(filepath.Join(dir, lyricsTTMLName(j.key)), []byte(*j.content)); err != nil {
			failed = append(failed, j.key)
			continue
		}
		written++
		writeLyricsTimingFile(dir, j.key, j.timing, *j.content)
	}
	for _, j := range jobs {
		if j.content != nil || j.remove {
			continue
		}
		from := lyricsTTMLAbsPath(j.copyFrom)
		b, err := os.ReadFile(from)
		if err != nil || from == "" {
			if from != "" {
				noteFileErr("read", from, err)
			}
			failed = append(failed, j.key)
			continue
		}
		if err := writeFileAtomic(filepath.Join(dir, lyricsTTMLName(j.key)), b); err != nil {
			failed = append(failed, j.key)
			continue
		}
		written++
		// 时间材料跟着一起复制(里面记的 sha256 对的就是这份一字不差的 TTML);源那边没有就把这边旧的删掉。
		timingPath := filepath.Join(dir, lyricsTimingNameForTTML(lyricsTTMLName(j.key)))
		if tb, err := os.ReadFile(lyricsTimingAbsPathForTTML(j.copyFrom)); err == nil {
			_ = writeFileAtomic(timingPath, tb)
		} else if err := os.Remove(timingPath); err != nil && !os.IsNotExist(err) {
			noteFileErr("remove", timingPath, err)
		}
	}
	for _, j := range jobs {
		if !j.remove {
			continue
		}
		for _, path := range []string{filepath.Join(dir, lyricsTTMLName(j.key)), filepath.Join(dir, lyricsTimingNameForTTML(lyricsTTMLName(j.key)))} {
			if err := os.Remove(path); err != nil && !os.IsNotExist(err) {
				noteFileErr("remove", path, err)
			}
		}
	}
	if written > 50 {
		log.Printf("lyrics ttml: wrote %d file(s)", written)
	}
	for _, k := range failed {
		delete(lyricsTTMLKnown, k)
	}
	return failed
}

// writeLyricsTimingFile:跟 TTML content 同一个写的活里写它旁边的时间材料(sha256 按 content 记);没有时间材料、或者没写成,
// 就把旧的那份删掉 —— 旧的对着的是上一份 TTML,留着只会被当成配不上号(请求那边按 sha256 核)。调用方持 enrichSaveMu。
func writeLyricsTimingFile(dir, key string, sc *lyricsTimingSidecar, content string) {
	path := filepath.Join(dir, lyricsTimingNameForTTML(lyricsTTMLName(key)))
	if sc != nil {
		b, err := encodeLyricsTiming(*sc, content)
		if err == nil && writeFileAtomic(path, b) == nil {
			return
		}
		if err != nil {
			slog.Error("lyrics timing: encode", "key", key, "err", err)
		}
	}
	if err := os.Remove(path); err != nil && !os.IsNotExist(err) {
		noteFileErr("remove", path, err)
	}
}

// clearFailedLyricsTTMLPaths:TTML 没写成的那几条,出处里的路径清空(还指着自己的话);下一次保存把改过的条目落盘。
// 调用方持 enrichSaveMu、不持 enrichMu。
func clearFailedLyricsTTMLPaths(keys []string) {
	if len(keys) == 0 {
		return
	}
	enrichMu.Lock()
	defer enrichMu.Unlock()
	for _, k := range keys {
		e, ok := enrichCache[k]
		if !ok || e.LyricsAggregation == nil || e.LyricsAggregation.TTML != lyricsTTMLRelMemoized(k) {
			continue
		}
		a := *e.LyricsAggregation
		a.TTML = ""
		e.LyricsAggregation = &a
		enrichCache[k] = e
		enrichDirty = true
	}
}

// sweepLyricsTTMLDir:常驻进程启动时调一次(refreshEnrichIndexAtStartup):删掉没有哪条出处指着的 TTML(条目没了、已经不是
// 聚合结果)和写到一半留下的临时文件;出处里指着、文件却不在的(撤销恢复了一份旧出处、上次写失败)清空路径。
func sweepLyricsTTMLDir() {
	dir := lyricsTTMLDir()
	if dir == "" {
		return
	}
	enrichSaveMu.Lock()
	defer enrichSaveMu.Unlock()
	names, err := os.ReadDir(dir)
	if err != nil && !os.IsNotExist(err) {
		noteFileErr("read", dir, err)
		return
	}
	present := make(map[string]bool, len(names))
	for _, n := range names {
		if !n.IsDir() {
			present[n.Name()] = true
		}
	}
	enrichMu.Lock()
	want := map[string]bool{}
	known := map[string]bool{}
	cleared := 0
	for k, e := range enrichCache {
		if e.LyricsAggregation == nil || e.LyricsAggregation.TTML == "" || e.lyricsTTMLPending != nil {
			continue
		}
		// 出处里指着的文件都留着,包括别的 key 名下的:搬过来(key 归一改名、同曲共享)、还没复制成自己的那几条,下一次保存要从那里复制。
		name, ok := strings.CutPrefix(e.LyricsAggregation.TTML, lyricsTTMLDirName+"/")
		if !ok || name == "" {
			continue
		}
		if !present[name] {
			a := *e.LyricsAggregation
			a.TTML = ""
			e.LyricsAggregation = &a
			enrichCache[k] = e
			cleared++
			continue
		}
		want[name] = true
		if name == lyricsTTMLName(k) {
			known[k] = true
		}
	}
	if cleared > 0 {
		enrichDirty = true
	}
	enrichMu.Unlock()
	removed := 0
	for name := range present {
		stale := strings.Contains(name, ".ttml.tmp.") || strings.Contains(name, lyricsTimingSuffix+".tmp.")
		switch {
		case stale:
		case strings.HasSuffix(name, ".ttml") && !want[name]:
		case strings.HasSuffix(name, lyricsTimingSuffix) && !want[strings.TrimSuffix(name, lyricsTimingSuffix)+".ttml"]:
			// 时间材料跟着它的 TTML:TTML 没人指着了(或者根本不在)它也不留。
		default:
			continue
		}
		if os.Remove(filepath.Join(dir, name)) == nil {
			removed++
		}
	}
	lyricsTTMLKnown, lyricsTTMLKnownDir = known, dir
	if removed > 0 || cleared > 0 {
		log.Printf("lyrics ttml: removed %d orphaned file(s), cleared %d missing path(s)", removed, cleared)
	}
}
