package main

// 新聚合管线(lyricsagg 包)的胶水与命令行。旧的打分选源完全不动:这里只把各源的抓取结果
// (scoredLyricCandidateResult,经现有各源适配器转好的 LRC + YRC + 副轨)转成 lyricsagg.Candidate,
// 跑一轮聚合,写出 TTML 与报告。见 docs/research/lyrics-rewrite/02-implementation-plan.md §2。
//
//	lyrimuse-engine aggregate-lyrics -title T -artist A -album B -duration 215 [-player com.apple.Music] [-out x.ttml] [-save corpus.json]
//	lyrimuse-engine aggregate-lyrics -corpus corpus.json [-out x.ttml] [-report r.json]
//	lyrimuse-engine aggregate-lyrics-batch -corpus-dir DIR [-fetch] [-limit N] [-sleep 4s] [-out-dir DIR]
//
// 联网收集候选走同一个二进制的 search-lyrics 子命令(子进程):它的初始化(各种缓存、播放器同源、限流、熔断)
// 跟 App 的手动搜索完全一致,这里不再复制一遍。

import (
	"bufio"
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"flag"
	"fmt"
	"log"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"time"

	"github.com/Yudaotor/lyrimuse/lyrimuse-engine/lyricsagg"
)

// aggCorpusEntry 是一首歌的离线语料:本地这首的元数据 + 各源原始候选。
type aggCorpusEntry struct {
	Key        string                       `json:"key"`
	Track      lyricsagg.Track              `json:"track"`
	PlayerID   string                       `json:"player_bundle_id,omitempty"`
	OldSource  string                       `json:"old_lyrics_source,omitempty"`
	FetchedAt  string                       `json:"fetched_at,omitempty"`
	Candidates []scoredLyricCandidateResult `json:"candidates"`
}

func aggOptions(timeBase string) lyricsagg.Options {
	return lyricsagg.Options{
		TimeBase:        timeBase,
		T2S:             toSimplified,
		IsCreditLine:    func(s string) bool { return isCreditLine(s) || lyricsagg.IsDefaultCreditLine(s) },
		FeaturePriority: aggFeaturePriority(),
	}
}

// aggFeaturePriority:包里按部分覆盖的名次表(现在只有译文:网易云 › QQ › Apple Music),每张表最前面加上用户导入、选了
// 「优先使用」的那一份(importLyricsSource)。那是用户点名这首要用的歌词,它的每一部分都排第一,单独定了名次的译文也一样
// (2026-11-30 定)。没有表的部分照全局名次,import 本来就在 lyricsAggPriority 的第一位。
func aggFeaturePriority() map[string][]string {
	out := make(map[string][]string, len(lyricsagg.FeaturePriority))
	for feature, order := range lyricsagg.FeaturePriority {
		out[feature] = append([]string{importLyricsSource}, order...)
	}
	return out
}

// aggOptionsFor:同 aggOptions,署名判断放过这一轮候选里认出的演唱者标签(lyricSpeakerLabels,isCreditLineWithSpeakers):
// 引擎的 isCreditLine 有一条「1~8 个汉字 + 冒号」的结构判定,不放过的话对唱歌里「男：」「女：」「合：」开头的每一行都会被
// 清洗当成署名删掉,整份候选只剩零行。
func aggOptionsFor(timeBase string, results []scoredLyricCandidateResult) lyricsagg.Options {
	opt := aggOptions(timeBase)
	speakers := map[string]bool{}
	for _, r := range results {
		for label := range lyricSpeakerLabels(r.Lyrics) {
			speakers[label] = true
		}
	}
	if len(speakers) > 0 {
		opt.IsCreditLine = func(s string) bool {
			return isCreditLineWithSpeakers(s, speakers) || lyricsagg.IsDefaultCreditLine(s)
		}
	}
	return opt
}

// aggCandidatesFromScored 把各源结果转成聚合候选。规则:
//   - YRC 行数够(≥ 逐行的一半)就用 YRC 的行(带逐字),否则用 LRC 的行;用 YRC 的行、又带着译文或读音时,LRC 的行留作
//     Grid:来源的副轨多半照 LRC 的时间戳写(网易云的 tlyric 跟 lrc 一个时间戳,跟 yrc 的行首常差几百毫秒到两秒),聚合按它挂行
//     (docs/research/lyrics-rewrite/24-translation-alignment.md §3);
//   - 用 LRC 的行时,来源另带的行尾(LyricsLineEnds,Apple Music 逐行 TTML 的 `<p end>`)按行首挂回去:LRC 写不下行尾;
//   - 背景人声轨按行头(= 所属主句的行首)挂回主句,±30ms 优先、放宽到 ±300ms;
//   - 借来的译文(lyrics_tr_from 是别的源)丢掉:那份译文在它自己的源那条候选里会按优先级参与;
//   - 正文为空的候选跳过。
func aggCandidatesFromScored(results []scoredLyricCandidateResult) []lyricsagg.Candidate {
	var out []lyricsagg.Candidate
	for _, r := range results {
		if strings.TrimSpace(r.Lyrics) == "" && strings.TrimSpace(r.LyricsYRC) == "" {
			continue
		}
		c := lyricsagg.Candidate{Source: r.Source, Meta: lyricsagg.Meta{
			Title: r.Title, Artist: r.Artist, Album: r.Album, DurationMs: int(r.SourceReportedDurationSecs * 1000),
			ISRC: r.ISRC, Songwriters: r.Songwriters, Language: r.Language,
		}, Questioned: r.questioned}
		lrc := lyricsagg.ParseLRC(r.Lyrics)
		yrc := lyricsagg.ParseYRC(r.LyricsYRC)
		nonEmpty := 0
		for _, t := range lrc {
			if strings.TrimSpace(t.Text) != "" {
				nonEmpty++
			}
		}
		fromYRC := len(yrc) > 0 && len(yrc)*2 >= nonEmpty
		if fromYRC {
			c.Lines = yrc
		} else {
			for _, t := range lrc {
				c.Lines = append(c.Lines, lyricsagg.Line{Start: t.Start, Text: t.Text})
			}
			attachLineEnds(c.Lines, r.LyricsLineEnds)
			c.LooseLines = r.BakedTranslationLines > 0
		}
		for _, b := range lyricsagg.ParseYRC(r.LyricsBG) {
			best, bestD := -1, 301
			for i, l := range c.Lines {
				if d := absInt(l.Start - b.Start); d < bestD {
					best, bestD = i, d
				}
			}
			if best >= 0 {
				v := &lyricsagg.Vocal{Start: b.Start, End: b.End, Text: b.Text, Syl: b.Syl}
				if len(b.Syl) > 0 {
					v.Start, v.End = b.Syl[0].Start, b.Syl[len(b.Syl)-1].End
				}
				c.Lines[best].BG = v
			}
		}
		if strings.TrimSpace(r.LyricsTr) != "" && (r.LyricsTrFrom == "" || r.LyricsTrFrom == r.Source) {
			c.Trans = []lyricsagg.TextTrack{{Lang: r.LyricsTrLang, Lines: lyricsagg.ParseLRC(r.LyricsTr)}}
		}
		if strings.TrimSpace(r.LyricsRoma) != "" {
			c.Roma = []lyricsagg.TextTrack{{Lines: lyricsagg.ParseLRC(r.LyricsRoma)}}
		}
		if fromYRC && (len(c.Trans) > 0 || len(c.Roma) > 0) {
			for _, t := range lrc {
				c.Grid = append(c.Grid, lyricsagg.Line{Start: t.Start, Text: t.Text})
			}
		}
		out = append(out, c)
	}
	return out
}

// lineEndRe:LyricsLineEnds 的一条 `[行始,行长]`。
var lineEndRe = regexp.MustCompile(`\[(\d+),(\d+)\]`)

// attachLineEnds:ends 里各行的行尾按行首(LRC 只到 10 毫秒,差 30 毫秒以内)挂到 lines 上。两边都按先后排,同一时刻的几行依次对。
//
// 发行方交的是 LRC 时,Apple 那边的行尾是填的:正好是下一行的开头,有的连二十秒的间奏也填满。这种行尾不说明一句真正唱到几点,拿它补最后
// 一个字会把每个停顿都唱满(26-second-voice.md §4)。几乎每一行都这样、又没有一行越过下一行开头的(填出来的不会重叠)就当是填的,不挂;
// 剩下对不上的几行(间奏前)是真的,照挂。
func attachLineEnds(lines []lyricsagg.Line, ends string) {
	type span struct {
		start, end int
		filled     bool
	}
	var all []span
	filled, overlaps := 0, 0
	for _, m := range lineEndRe.FindAllStringSubmatch(ends, -1) {
		start, _ := strconv.Atoi(m[1])
		dur, _ := strconv.Atoi(m[2])
		if n := len(all); n > 0 && all[n-1].end >= start-20 && all[n-1].end <= start+20 {
			all[n-1].filled = true
			filled++
		} else if n > 0 && all[n-1].end > start {
			overlaps++
		}
		all = append(all, span{start: start, end: start + dur})
	}
	drop := overlaps == 0 && float64(filled) >= lineEndsFilledShare*float64(len(all)-1)
	next := 0
	for _, e := range all {
		for i := next; i < len(lines) && lines[i].Start <= e.start+30; i++ {
			if e.start-lines[i].Start <= 30 {
				next = i + 1
				if !drop || !e.filled {
					lines[i].End = e.end
				}
				break
			}
		}
	}
}

// lineEndsFilledShare:这么多行的行尾正好是下一行的开头,就当行尾是填出来的。人工打的轴有换气、停顿,到不了这个数。
const lineEndsFilledShare = 0.9

// aggDuetCredited:署名里有两位以上的歌手:本地的歌手栏、歌名里的 feat.,或者两个以上来源的署名。
func aggDuetCredited(artist, title string, results []scoredLyricCandidateResult) bool {
	if len(creditCoArtists(artist, title)) > 0 {
		return true
	}
	sources := map[string]bool{}
	for _, r := range results {
		if len(creditCoArtists(r.Artist, r.Title)) > 0 {
			sources[r.Source] = true
		}
	}
	return len(sources) >= 2
}

// aggFetchViaSearch 用同一个二进制的 search-lyrics 子命令收集全部源的候选,取最后一条 NDJSON 更新。
func aggFetchViaSearch(ctx context.Context, artist, title, album string, durationSecs float64, player, key string) ([]scoredLyricCandidateResult, error) {
	self, err := os.Executable()
	if err != nil {
		return nil, err
	}
	args := []string{"search-lyrics", "-title", title, "-artist", artist, "-album", album}
	if durationSecs > 0 {
		args = append(args, "-duration", strconv.FormatFloat(durationSecs, 'f', 3, 64))
	}
	if player != "" {
		args = append(args, "-player", player)
	}
	if key != "" {
		args = append(args, "-key", key)
	}
	cmd := exec.CommandContext(ctx, self, args...)
	var stdout, stderr bytes.Buffer
	cmd.Stdout, cmd.Stderr = &stdout, &stderr
	if err := cmd.Run(); err != nil {
		return nil, fmt.Errorf("search-lyrics: %v: %s", err, lastLines(stderr.String(), 3))
	}
	var last searchLyricsUpdate
	found := false
	sc := bufio.NewScanner(&stdout)
	sc.Buffer(make([]byte, 0, 1<<20), 64<<20)
	for sc.Scan() {
		var u searchLyricsUpdate
		if json.Unmarshal(sc.Bytes(), &u) == nil {
			last, found = u, true
		}
	}
	if !found {
		return nil, fmt.Errorf("search-lyrics: no output")
	}
	return last.Candidates, nil
}

func lastLines(s string, n int) string {
	ls := strings.Split(strings.TrimSpace(s), "\n")
	if len(ls) > n {
		ls = ls[len(ls)-n:]
	}
	return strings.Join(ls, " | ")
}

// aggReport 是一首歌一轮聚合的摘要。
type aggReport struct {
	Key        string                    `json:"key"`
	Title      string                    `json:"title"`
	Artist     string                    `json:"artist"`
	OldSource  string                    `json:"old_lyrics_source,omitempty"`
	Error      string                    `json:"error,omitempty"`
	Lang       string                    `json:"lang,omitempty"`
	Lines      int                       `json:"lines"`
	TimedLines int                       `json:"timed_lines"`
	Prov       lyricsagg.Provenance      `json:"provenance"`
	Sample     []string                  `json:"sample,omitempty"`
	TTMLPath   string                    `json:"ttml_path,omitempty"`
	Candidates []lyricsagg.CandidateProv `json:"-"`
}

func aggRun(e aggCorpusEntry, timeBase string) (lyricsagg.Doc, aggReport) {
	rep := aggReport{Key: e.Key, Title: e.Track.Title, Artist: e.Track.Artist, OldSource: e.OldSource}
	e.Track.Duet = aggDuetCredited(e.Track.Artist, e.Track.Title, e.Candidates)
	doc, err := lyricsagg.Aggregate(e.Track, aggCandidatesFromScored(e.Candidates), aggOptionsFor(timeBase, e.Candidates))
	rep.Prov = doc.Prov
	if err != nil {
		rep.Error = err.Error()
		return doc, rep
	}
	rep.Lang, rep.Lines = doc.Lang, len(doc.Lines)
	for i, l := range doc.Lines {
		if l.Timed() {
			rep.TimedLines++
		}
		if i < 3 {
			s := fmt.Sprintf("%s %s", lyricsagg.FormatTime(l.Start), l.Text())
			if l.Translation != "" {
				s += " ／ " + l.Translation
			}
			if l.Translit != "" {
				s += " ／ " + l.Translit
			}
			rep.Sample = append(rep.Sample, s)
		}
	}
	return doc, rep
}

func runAggregateLyricsCLI(args []string) {
	fs := flag.NewFlagSet("aggregate-lyrics", flag.ExitOnError)
	artist := fs.String("artist", "", "track artist")
	title := fs.String("title", "", "track title")
	album := fs.String("album", "", "track album")
	duration := fs.Float64("duration", 0, "track duration in seconds")
	player := fs.String("player", "", "bundle id of the player (its own lyric source becomes the time base)")
	key := fs.String("key", "", "cache key as stored")
	corpus := fs.String("corpus", "", "offline: read candidates from this corpus JSON instead of searching")
	save := fs.String("save", "", "save the collected candidates as a corpus JSON")
	outPath := fs.String("out", "", "write the TTML here (default: stdout)")
	reportPath := fs.String("report", "", "write the JSON report here")
	timeBase := fs.String("timebase", lyricsagg.TimeBasePlayerNative, "playerNative | priority")
	if err := fs.Parse(args); err != nil {
		log.Fatalf("aggregate-lyrics: %v", err)
	}
	var e aggCorpusEntry
	if *corpus != "" {
		b, err := os.ReadFile(*corpus)
		if err != nil {
			log.Fatalf("aggregate-lyrics: %v", err)
		}
		if err := json.Unmarshal(b, &e); err != nil {
			log.Fatalf("aggregate-lyrics: corpus: %v", err)
		}
	} else {
		if *title == "" {
			fmt.Fprintln(os.Stderr, "aggregate-lyrics: -title or -corpus is required")
			os.Exit(2)
		}
		e = aggCorpusEntry{Key: *key, PlayerID: *player, Track: lyricsagg.Track{Title: *title, Artist: *artist, Album: *album,
			DurationMs: int(*duration * 1000), PlayerSource: playerNativeLyricSource(playerForBundleID(*player))}}
		ctx, cancel := context.WithTimeout(context.Background(), 3*time.Minute)
		defer cancel()
		cands, err := aggFetchViaSearch(ctx, *artist, *title, *album, *duration, *player, *key)
		if err != nil {
			log.Fatalf("aggregate-lyrics: %v", err)
		}
		e.Candidates, e.FetchedAt = cands, time.Now().UTC().Format(time.RFC3339)
		if *save != "" {
			writeJSONFile(*save, e)
		}
	}
	doc, rep := aggRun(e, *timeBase)
	if rep.Error != "" {
		log.Printf("aggregate-lyrics: %s", rep.Error)
	}
	x := lyricsagg.WriteTTML(doc)
	if *outPath != "" {
		if err := os.WriteFile(*outPath, []byte(x), 0o644); err != nil {
			log.Fatalf("aggregate-lyrics: %v", err)
		}
		rep.TTMLPath = *outPath
	} else {
		fmt.Print(x)
	}
	if *reportPath != "" {
		writeJSONFile(*reportPath, rep)
	}
}

// runAggregateLyricsBatchCLI:对本机 enrich 缓存里的歌批量聚合。-fetch 时先串行、限速地联网收集候选
// (已有语料的跳过),再离线聚合全部语料,写出 TTML、每首一份 JSON 报告和一份 Markdown 汇总。
func runAggregateLyricsBatchCLI(args []string) {
	fs := flag.NewFlagSet("aggregate-lyrics-batch", flag.ExitOnError)
	corpusDir := fs.String("corpus-dir", "", "directory of corpus JSON files (one per song)")
	outDir := fs.String("out-dir", "", "directory for TTML + reports (default: <corpus-dir>/out)")
	fetch := fs.Bool("fetch", false, "fetch missing candidates via search-lyrics for songs in the enrich cache")
	limit := fs.Int("limit", 0, "fetch at most N songs (0 = all)")
	sleep := fs.Duration("sleep", 4*time.Second, "pause between fetches (be gentle with the sources)")
	only := fs.String("only", "", "comma-separated song_language filter for fetching (e.g. cmn,yue,)")
	timeBase := fs.String("timebase", lyricsagg.TimeBasePlayerNative, "playerNative | priority")
	if err := fs.Parse(args); err != nil {
		log.Fatalf("aggregate-lyrics-batch: %v", err)
	}
	if *corpusDir == "" {
		log.Fatal("aggregate-lyrics-batch: -corpus-dir is required")
	}
	if *outDir == "" {
		*outDir = filepath.Join(*corpusDir, "out")
	}
	for _, d := range []string{*corpusDir, *outDir} {
		if err := os.MkdirAll(d, 0o755); err != nil {
			noteFileErr("mkdir", d, err)
		}
	}
	if *fetch {
		aggBatchFetch(*corpusDir, *limit, *sleep, *only)
	}
	files, _ := filepath.Glob(filepath.Join(*corpusDir, "*.json"))
	sort.Strings(files)
	var reps []aggReport
	for _, f := range files {
		b, err := os.ReadFile(f)
		if err != nil {
			noteFileErr("read", f, err)
			continue
		}
		var e aggCorpusEntry
		if json.Unmarshal(b, &e) != nil {
			continue
		}
		doc, rep := aggRun(e, *timeBase)
		base := strings.TrimSuffix(filepath.Base(f), ".json")
		if rep.Error == "" {
			p := filepath.Join(*outDir, base+".ttml")
			if writeFileAtomic(p, []byte(lyricsagg.WriteTTML(doc))) == nil { // 失败时 writeFileAtomic 自己记日志
				rep.TTMLPath = p
			}
		}
		writeJSONFile(filepath.Join(*outDir, base+".report.json"), rep)
		reps = append(reps, rep)
	}
	md := aggSummaryMarkdown(reps)
	_ = writeFileAtomic(filepath.Join(*outDir, "SUMMARY.md"), []byte(md)) // 失败时 writeFileAtomic 自己记日志
	fmt.Printf("aggregate-lyrics-batch: %d songs → %s\n", len(reps), filepath.Join(*outDir, "SUMMARY.md"))
}

func aggCorpusName(key string) string {
	h := sha256.Sum256([]byte(key))
	return hex.EncodeToString(h[:])[:32]
}

func aggBatchFetch(dir string, limit int, sleep time.Duration, only string) {
	path := filepath.Join(configDir(), clientName+"-enrich-cache.json")
	b, err := os.ReadFile(path)
	if err != nil {
		log.Fatalf("aggregate-lyrics-batch: read enrich cache: %v", err)
	}
	var cache map[string]map[string]json.RawMessage
	if err := json.Unmarshal(b, &cache); err != nil {
		log.Fatalf("aggregate-lyrics-batch: parse enrich cache: %v", err)
	}
	keys := make([]string, 0, len(cache))
	for k := range cache {
		keys = append(keys, k)
	}
	sort.Strings(keys)
	langs := map[string]bool{}
	if only != "" {
		for _, l := range strings.Split(only, ",") {
			langs[strings.TrimSpace(l)] = true
		}
	}
	fetched := 0
	for _, k := range keys {
		if limit > 0 && fetched >= limit {
			break
		}
		parts := strings.SplitN(k, "|", 3)
		if len(parts) != 3 {
			continue
		}
		e := cache[k]
		var lang, oldSrc string
		var dur float64
		var players []string
		_ = json.Unmarshal(e["song_language"], &lang)
		_ = json.Unmarshal(e["lyrics_source"], &oldSrc)
		if json.Unmarshal(e["resolved_duration_secs"], &dur) != nil || dur == 0 {
			_ = json.Unmarshal(e["duration_secs"], &dur)
		}
		_ = json.Unmarshal(e["players"], &players)
		if only != "" && !langs[lang] {
			continue
		}
		out := filepath.Join(dir, aggCorpusName(k)+".json")
		if _, err := os.Stat(out); err == nil {
			continue
		}
		player := ""
		if len(players) > 0 {
			player = players[0]
		}
		ctx, cancel := context.WithTimeout(context.Background(), 3*time.Minute)
		cands, err := aggFetchViaSearch(ctx, parts[0], parts[1], parts[2], dur, player, k)
		cancel()
		fetched++
		if err != nil {
			log.Printf("aggregate-lyrics-batch: %s: %v", k, err)
			time.Sleep(sleep)
			continue
		}
		entry := aggCorpusEntry{Key: k, PlayerID: player, OldSource: oldSrc, FetchedAt: time.Now().UTC().Format(time.RFC3339),
			Track: lyricsagg.Track{Artist: parts[0], Title: parts[1], Album: parts[2], DurationMs: int(dur * 1000),
				PlayerSource: playerNativeLyricSource(playerForBundleID(player))},
			Candidates: cands}
		writeJSONFile(out, entry)
		log.Printf("aggregate-lyrics-batch: [%d] %s — %d candidates", fetched, k, len(cands))
		time.Sleep(sleep)
	}
}

func writeJSONFile(path string, v any) {
	b, err := json.MarshalIndent(v, "", "  ")
	if err != nil {
		log.Printf("write %s: %v", path, err)
		return
	}
	if err := os.WriteFile(path, b, 0o644); err != nil {
		log.Printf("write %s: %v", path, err)
	}
}

func aggSummaryMarkdown(reps []aggReport) string {
	var b strings.Builder
	b.WriteString("# 聚合结果汇总\n\n")
	feat := func(p lyricsagg.Provenance, name string) string {
		for _, f := range p.Features {
			if f.Name == name {
				s := f.Source
				if f.Coverage > 0 && f.Coverage < 1 {
					s += fmt.Sprintf(" (%.0f%%)", f.Coverage*100)
				}
				if f.Note != "" {
					s += " " + f.Note
				}
				return s
			}
		}
		return "—"
	}
	counts := map[string]map[string]int{}
	bump := func(f, s string) {
		if counts[f] == nil {
			counts[f] = map[string]int{}
		}
		counts[f][s]++
	}
	b.WriteString("| 歌曲 | 旧管线 | 正文 | 时间基准 | 逐字 | 译文 | 读音 | 剔除 / 偏移 |\n|---|---|---|---|---|---|---|---|\n")
	for _, r := range reps {
		if r.Error != "" {
			fmt.Fprintf(&b, "| %s — %s | %s | 失败:%s | | | | | |\n", r.Artist, r.Title, r.OldSource, r.Error)
			continue
		}
		var notes []string
		for _, c := range r.Prov.Candidates {
			switch c.Status {
			case "rejected":
				notes = append(notes, c.Source+"✗"+c.Reason)
			case "aligned":
				s := fmt.Sprintf("%s%+dms", c.Source, c.OffsetMs)
				if c.Reason != "" {
					s += "(" + c.Reason + ")"
				}
				notes = append(notes, s)
			}
		}
		for _, n := range []string{"text", "syllableTiming", "translation", "transliteration"} {
			bump(n, strings.SplitN(feat(r.Prov, n), " ", 2)[0])
		}
		fmt.Fprintf(&b, "| %s — %s | %s | %s | %s | %s | %s | %s | %s |\n", r.Artist, r.Title, r.OldSource,
			feat(r.Prov, "text"), feat(r.Prov, "lineTiming"), feat(r.Prov, "syllableTiming"),
			feat(r.Prov, "translation"), feat(r.Prov, "transliteration"), strings.Join(notes, " "))
	}
	b.WriteString("\n## 各特性来源分布\n\n")
	for _, n := range []string{"text", "syllableTiming", "translation", "transliteration"} {
		var parts []string
		for s, k := range counts[n] {
			parts = append(parts, fmt.Sprintf("%s %d", s, k))
		}
		sort.Strings(parts)
		fmt.Fprintf(&b, "- %s:%s\n", n, strings.Join(parts, "、"))
	}
	return b.String()
}
