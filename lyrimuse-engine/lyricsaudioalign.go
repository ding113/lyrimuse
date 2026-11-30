package main

import (
	"bytes"
	"compress/gzip"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strings"
	"time"

	"github.com/Yudaotor/lyrimuse/lyrimuse-engine/lyricsagg"
)

// App 内的音频对齐:接收的这一侧(06-engine-integration.md §10)。
//
// App 把一首歌录下的音频(可以分几次播放采齐,alignment.passes 记着拼了几次)跑 CTC 强制对齐,每份结果写一个请求文件
// `<配置目录>/lyrimuse-audio-alignment/<uuid>.json`(原子写),内容是 audioAlignmentRequest:这首的 key、它对齐时用的那份 TTML
// 的相对路径和 sha256、对齐结果本身(lyricsagg.AudioAlignment,时间在 TTML / 歌曲时间轴上,行按 TTML 的 key 对)。
//
// 常驻进程盯着这个目录(requestWakeups:kqueue,盯不了退回定时器),一份一份处理:
//
//   - 先核:条目还在、还是自动聚合的结果(有 lyrics_aggregation)、不是手改 / 采纳 / 校准过的;请求里的 TTML 路径就是出处里那条,
//     盘上那份文件的 sha256 跟请求里的一样(对齐时用的就是现在这份);TTML 旁边的时间材料是同一份 TTML 的。哪条不成立就作废,
//     删掉请求、记一行日志。这条正有后台解析在跑、或者新的 TTML 还没落盘时先放着,下一拍再看(放太久照样作废)。
//   - 再仲裁:不联网。时间材料里存着并音频之前的那份合成结果和各文本来源的逐字时间(聚合那一刻 lyricsagg.AggregateDetailed
//     交出来的),按 lyricsagg.ApplyAudio 的规则跟对齐结果逐行仲裁(偏差小用模型、偏差大看各家文本是不是互相印证……见
//     lyricsagg.AudioOptions)。
//   - 后写回:TTML、LRC / YRC / 背景人声按聚合的写回规则重写,译文、读音的时间戳跟着主句挪;lyrics_aggregation 只改 audio
//     (仲裁摘要)和逐字那一项出处,其余原样。对齐结果本身存进时间材料:之后自动重新聚合(重评、升级重试、按组重搜)时按它
//     再仲裁一遍(reapplyStoredAudio),正文变了才丢,丢的时候记一行日志。
//
// 手改、采纳、校准过的条目一律不碰:前两种出处已经清掉了(没有 lyrics_aggregation),校准的偏移对着的是这一份时间轴,
// 换了时间轴偏移就对不上了。

// audioAlignmentDirName:请求目录名(配置目录下)。
var audioAlignmentDirName = clientName + "-audio-alignment"

const (
	// audioAlignmentRequestVersion:请求文件的 version。
	audioAlignmentRequestVersion = 1
	// audioAlignmentPollInterval:盯不了目录时多久看一次。
	audioAlignmentPollInterval = 5 * time.Second
	// audioAlignmentBusyMaxAge:请求因为条目正忙(后台解析在跑、新的 TTML 还没落盘)被放着,最多放这么久,再忙就作废。
	audioAlignmentBusyMaxAge = 30 * time.Minute
	// lyricsTimingVersion:时间材料的版本。
	lyricsTimingVersion = 1
	// lyricsTimingSuffix:时间材料的后缀,跟 TTML 同名(<名字>.ttml → <名字>.timings.json.gz)。
	lyricsTimingSuffix = ".timings.json.gz"
)

// lyricsAggAudio:lyrics_aggregation.audio,音频仲裁的摘要。逐行结论(lyricsagg.AudioVerdict)只按结论数行数
// (verdicts:audio / text / audio-only / text-only / no-audio → 行数),完整的存在时间材料里。
type lyricsAggAudio struct {
	Model      string         `json:"model"`
	CapturedAt string         `json:"captured_at,omitempty"`
	Passes     int            `json:"passes,omitempty"` // 这份对齐结果拼了几次播放(请求里没写时不记)
	Applied    bool           `json:"applied"`
	Reason     string         `json:"reason,omitempty"`
	OffsetMs   int            `json:"offset_ms,omitempty"`
	Blocks     int            `json:"blocks,omitempty"`
	Verdicts   map[string]int `json:"verdicts,omitempty"`
}

// audioSummary:仲裁报告压成 lyrics_aggregation.audio。
func audioSummary(rep *lyricsagg.AudioReport, aa lyricsagg.AudioAlignment) *lyricsAggAudio {
	if rep == nil {
		return nil
	}
	s := &lyricsAggAudio{Model: rep.Model, CapturedAt: aa.CapturedAt, Passes: aa.Passes, Applied: rep.Applied, Reason: rep.Reason,
		OffsetMs: rep.OffsetMs, Blocks: rep.Blocks}
	if s.Model == "" {
		s.Model = aa.Model
	}
	for _, v := range rep.Verdicts {
		if s.Verdicts == nil {
			s.Verdicts = map[string]int{}
		}
		s.Verdicts[v.Decision]++
	}
	return s
}

// lyricsTimingSidecar:TTML 旁边那份只给引擎自己读的时间材料(lyrimuse-lyrics-ttml/<名字>.timings.json.gz,gzip 过的 JSON)。
// Doc 是并音频之前的那份合成结果(TTML 并过音频之后就跟它不一样了,不能从 TTML 读回来:分段偏移的映射没法从摘要里倒推,
// 拿并过的再并一次还会叠上去),Timings 是各文本来源的逐字时间;Alignment / Report 是并进来的那份音频对齐结果和完整的逐行
// 结论,没并过时为空。TTMLSHA 是同一次写的那份 TTML 的 sha256:请求核对的就是它。
type lyricsTimingSidecar struct {
	Version   int                       `json:"v"`
	TTMLSHA   string                    `json:"ttml_sha256,omitempty"`
	Doc       lyricsagg.Doc             `json:"doc"`
	Timings   lyricsagg.TextTimings     `json:"timings"`
	Alignment *lyricsagg.AudioAlignment `json:"alignment,omitempty"`
	Report    *lyricsagg.AudioReport    `json:"report,omitempty"`
}

// timingSidecar:这份聚合结果要写进时间材料的那一份(TTMLSHA 写盘时按 TTML 填)。不是聚合结果时为 nil。
func (a *autoLyrics) timingSidecar() *lyricsTimingSidecar {
	if a == nil || a.agg == nil {
		return nil
	}
	return &lyricsTimingSidecar{Version: lyricsTimingVersion, Doc: a.textDoc, Timings: a.timings, Alignment: a.alignment, Report: a.report}
}

// encodeLyricsTiming:时间材料写成 gzip 过的 JSON,TTMLSHA 按同一次写的 ttml 填。
func encodeLyricsTiming(sc lyricsTimingSidecar, ttml string) ([]byte, error) {
	sc.TTMLSHA = sha256Hex([]byte(ttml))
	raw, err := json.Marshal(sc)
	if err != nil {
		return nil, err
	}
	var b bytes.Buffer
	w := gzip.NewWriter(&b)
	if _, err := w.Write(raw); err != nil {
		return nil, err
	}
	if err := w.Close(); err != nil {
		return nil, err
	}
	return b.Bytes(), nil
}

// decodeLyricsTiming:encodeLyricsTiming 的反面。版本不认识的当读不出来。
func decodeLyricsTiming(b []byte) (lyricsTimingSidecar, error) {
	var sc lyricsTimingSidecar
	r, err := gzip.NewReader(bytes.NewReader(b))
	if err != nil {
		return sc, err
	}
	raw, err := io.ReadAll(r)
	if err != nil {
		return sc, err
	}
	if err := json.Unmarshal(raw, &sc); err != nil {
		return sc, err
	}
	if sc.Version != lyricsTimingVersion {
		return sc, fmt.Errorf("lyrics timing: unsupported version %d", sc.Version)
	}
	return sc, nil
}

func sha256Hex(b []byte) string {
	h := sha256.Sum256(b)
	return hex.EncodeToString(h[:])
}

// lyricsTimingNameForTTML:TTML 文件名 → 它旁边那份时间材料的文件名。
func lyricsTimingNameForTTML(name string) string {
	return strings.TrimSuffix(name, ".ttml") + lyricsTimingSuffix
}

// lyricsTimingAbsPathForTTML:出处里 TTML 的相对路径 → 时间材料的绝对路径;路径不对(不在 TTML 目录里)时为空。
func lyricsTimingAbsPathForTTML(rel string) string {
	p := lyricsTTMLAbsPath(rel)
	if p == "" {
		return ""
	}
	return filepath.Join(filepath.Dir(p), lyricsTimingNameForTTML(filepath.Base(p)))
}

// readLyricsTimingForTTML:读 TTML(相对路径)旁边那份时间材料。
func readLyricsTimingForTTML(rel string) (lyricsTimingSidecar, error) {
	p := lyricsTimingAbsPathForTTML(rel)
	if p == "" {
		return lyricsTimingSidecar{}, errors.New("lyrics timing: no path")
	}
	b, err := os.ReadFile(p)
	if err != nil {
		return lyricsTimingSidecar{}, err
	}
	return decodeLyricsTiming(b)
}

// audioArbitrationOptions:并音频用的设置,归一化口径同聚合(aggOptions:繁转简;中文与否按时间材料里记的)。
func audioArbitrationOptions() lyricsagg.Options {
	return aggOptions(lyricsagg.TimeBasePlayerNative)
}

// withAudio:这份聚合结果并上一份音频对齐结果之后的样子(lyricsagg.ApplyAudio):正文几块按聚合的写回规则重写(末尾换行跟着
// 原来那一份),TTML 重写,出处里 audio 记上摘要、逐字那一项按并过之后的重算,其余不动;时间材料记下对齐结果和完整结论。
// a 不改。不是聚合结果时原样返回。
func (a *autoLyrics) withAudio(aa lyricsagg.AudioAlignment) *autoLyrics {
	if a == nil || a.agg == nil {
		return a
	}
	final := lyricsagg.ApplyAudio(a.textDoc, a.timings, aa, audioArbitrationOptions())
	cp := *a
	b := aggBodiesFromDoc(final)
	pick := a.pick
	pick.Lyrics = aggTrailingNewline(a.pick.Lyrics, b.lrc)
	pick.LyricsYRC = aggTrailingNewline(firstNonEmpty(a.pick.LyricsYRC, a.pick.Lyrics), b.yrc)
	pick.HasWordTiming = b.yrc != ""
	pick.LyricsBG = aggTrailingNewline(firstNonEmpty(a.pick.LyricsBG, a.pick.Lyrics), b.bg)
	pick.LyricsTr = aggTrailingNewline(a.pick.LyricsTr, b.tr)
	pick.LyricsRoma = aggTrailingNewline(a.pick.LyricsRoma, b.roma)
	cp.pick = pick
	agg := *a.agg
	agg.Audio = audioSummary(final.Audio, aa)
	agg.Features = aggFeatures(final.Prov.Features)
	cp.agg = &agg
	cp.ttml = lyricsagg.WriteTTML(final)
	al := aa
	cp.alignment, cp.report = &al, final.Audio
	return &cp
}

// reapplyStoredAudio:自动重新聚合(重评、升级重试、按组重搜、resync-lyrics)要拿新的一份顶掉 key 这条之前,这条对过音频
// (lyrics_aggregation.audio 不是 null)的话,把存着的对齐结果按新的这份重新仲裁一遍再交回去,不悄悄丢掉。正文变了(对齐结果
// 带音节的行有哪一行跟新的对不上)就不再用它,记一行日志。读时间材料是文件操作:调用方不能持有 enrichMu。
func reapplyStoredAudio(key string, al *autoLyrics) *autoLyrics {
	if al == nil || al.agg == nil {
		return al
	}
	enrichMu.Lock()
	e, ok := enrichCache[key]
	var pending *lyricsTimingSidecar
	if ok {
		pending = e.lyricsTimingPending
	}
	enrichMu.Unlock()
	if !ok || e.LyricsAggregation == nil || e.LyricsAggregation.Audio == nil {
		return al
	}
	var sc lyricsTimingSidecar
	if pending != nil {
		sc = *pending
	} else {
		var err error
		if sc, err = readLyricsTimingForTTML(e.LyricsAggregation.TTML); err != nil {
			slog.Info("audio alignment: not carried into the new aggregate, timing material unreadable", "key", key, "err", err)
			return al
		}
	}
	if sc.Alignment == nil {
		return al
	}
	matched, aligned := lyricsagg.AudioTextMatches(al.textDoc, al.timings, *sc.Alignment, audioArbitrationOptions())
	if aligned == 0 || matched < aligned {
		slog.Info("audio alignment: dropped, the new aggregate's text differs from the aligned one", "key", key,
			"model", sc.Alignment.Model, "matched_lines", matched, "aligned_lines", aligned)
		return al
	}
	return al.withAudio(*sc.Alignment)
}

// ---- 请求 ----

// audioAlignmentRequest:App 写的请求文件。
type audioAlignmentRequest struct {
	Version    int                      `json:"version"`
	Key        string                   `json:"key"`
	TTML       string                   `json:"ttml"`
	TTMLSHA256 string                   `json:"ttml_sha256"`
	Alignment  lyricsagg.AudioAlignment `json:"alignment"`
}

// audioAlignmentDir:请求目录;没有落盘路径(测试、只读子命令)时为空。
func audioAlignmentDir() string {
	if enrichPath == "" {
		return ""
	}
	return filepath.Join(filepath.Dir(enrichPath), audioAlignmentDirName)
}

// startAudioAlignmentWatcher:常驻进程里盯请求目录(run() 单开 goroutine,ctx 取消时退出)。目录不在就先建上,盯得住才能
// 一有请求就处理;盯不了退回 audioAlignmentPollInterval 的定时器。放着没处理完的(条目正忙)由定时器那一拍再看。
func startAudioAlignmentWatcher(ctx context.Context) {
	dir := audioAlignmentDir()
	if dir == "" {
		return
	}
	if err := os.MkdirAll(dir, 0o755); err != nil {
		noteFileErr("mkdir", dir, err)
	}
	writes, ticker := requestWakeups(ctx, dir, audioAlignmentPollInterval)
	defer ticker.Stop()
	processAudioAlignmentRequests(time.Now())
	for {
		select {
		case <-ctx.Done():
			return
		case <-writes:
		case <-ticker.C:
		}
		processAudioAlignmentRequests(time.Now())
	}
}

// processAudioAlignmentRequests:请求目录里现有的请求按名字逐份处理一遍,返回处理掉(并进去或作废)的份数。
func processAudioAlignmentRequests(now time.Time) int {
	dir := audioAlignmentDir()
	if dir == "" {
		return 0
	}
	names, err := os.ReadDir(dir)
	if err != nil {
		if !os.IsNotExist(err) {
			noteFileErr("read", dir, err)
		}
		return 0
	}
	sort.Slice(names, func(i, j int) bool { return names[i].Name() < names[j].Name() })
	done := 0
	for _, n := range names {
		name := n.Name()
		if n.IsDir() || strings.HasPrefix(name, ".") || !strings.HasSuffix(name, ".json") {
			continue // 写到一半的临时文件、别的东西
		}
		path := filepath.Join(dir, name)
		o := handleAudioAlignmentRequest(path, now)
		if o.keep {
			continue
		}
		if err := os.Remove(path); err != nil && !os.IsNotExist(err) {
			noteFileErr("remove", path, err)
		}
		done++
		args := []any{"key", o.key, "outcome", o.outcome, "request", name}
		if o.report != nil {
			args = append(args, "model", o.report.Model, "applied", o.report.Applied, "reason", o.report.Reason,
				"offset_ms", o.report.OffsetMs, "verdicts", o.report.Verdicts)
			if o.report.Passes > 1 {
				args = append(args, "passes", o.report.Passes)
			}
		}
		if o.detail != "" {
			args = append(args, "detail", o.detail)
		}
		slog.Info("audio alignment", args...)
	}
	return done
}

// audioAlignmentOutcome:一份请求的结局。keep = 这一拍先放着(条目正忙),下一拍再看。
type audioAlignmentOutcome struct {
	key     string
	outcome string // applied / not-applied / rejected:<原因>
	detail  string
	report  *lyricsAggAudio
	keep    bool
}

func rejectAlignment(key, reason, detail string) audioAlignmentOutcome {
	return audioAlignmentOutcome{key: key, outcome: "rejected:" + reason, detail: detail}
}

var sha256HexRe = regexp.MustCompile(`^[0-9a-fA-F]{64}$`)

// handleAudioAlignmentRequest:核一份请求、仲裁、写回(见文件头)。now 用来判放了多久。
func handleAudioAlignmentRequest(path string, now time.Time) audioAlignmentOutcome {
	raw, err := os.ReadFile(path)
	if err != nil {
		if os.IsNotExist(err) {
			return audioAlignmentOutcome{keep: true} // 刚被别处拿走了
		}
		return rejectAlignment("", "unreadable", err.Error())
	}
	var req audioAlignmentRequest
	if err := json.Unmarshal(raw, &req); err != nil {
		return rejectAlignment("", "malformed", err.Error())
	}
	key := req.Key
	switch {
	case req.Version != audioAlignmentRequestVersion:
		return rejectAlignment(key, "unsupported-version", fmt.Sprint(req.Version))
	case key == "" || req.TTML == "" || !sha256HexRe.MatchString(req.TTMLSHA256):
		return rejectAlignment(key, "incomplete", "")
	case len(req.Alignment.Lines) == 0:
		return rejectAlignment(key, "empty-alignment", "")
	}
	busy := func(why string) audioAlignmentOutcome {
		if st, err := os.Stat(path); err == nil && now.Sub(st.ModTime()) > audioAlignmentBusyMaxAge {
			return rejectAlignment(key, "busy", why)
		}
		return audioAlignmentOutcome{key: key, keep: true}
	}

	// 1. 条目这一刻的样子(只读,文件操作都放在锁外)。
	pins, pinContent := lyricsPinSnapshot()
	enrichMu.Lock()
	e, ok := enrichCache[key]
	stamp := enrichEditStampLocked()
	inflight := enrichInflight[key]
	calibrated := ok && lyricsCalibratedLocked(key, pins, pinContent)
	enrichMu.Unlock()
	switch {
	case !ok:
		return rejectAlignment(key, "no-entry", "")
	case e.LyricsAggregation == nil:
		return rejectAlignment(key, "not-aggregated", "")
	case e.lyricsFromUser():
		return rejectAlignment(key, "user-lyrics", "")
	case calibrated:
		return rejectAlignment(key, "calibrated", "")
	case e.LyricsAggregation.TTML != req.TTML:
		return rejectAlignment(key, "ttml-path-changed", e.LyricsAggregation.TTML)
	case inflight:
		return busy("background resolve in flight")
	case e.lyricsTTMLPending != nil || e.lyricsTimingPending != nil:
		return busy("new TTML not saved yet")
	}

	// 2. 对齐用的就是盘上这份 TTML、旁边的时间材料是同一份的。
	ttmlPath := lyricsTTMLAbsPath(req.TTML)
	if ttmlPath == "" {
		return rejectAlignment(key, "ttml-path-invalid", req.TTML)
	}
	ttmlBytes, err := os.ReadFile(ttmlPath)
	if err != nil {
		return rejectAlignment(key, "ttml-missing", err.Error())
	}
	if !strings.EqualFold(sha256Hex(ttmlBytes), req.TTMLSHA256) {
		return rejectAlignment(key, "ttml-sha-mismatch", "")
	}
	sc, err := readLyricsTimingForTTML(req.TTML)
	if err != nil {
		return rejectAlignment(key, "no-timings", err.Error())
	}
	if !strings.EqualFold(sc.TTMLSHA, req.TTMLSHA256) {
		return rejectAlignment(key, "timings-stale", "")
	}
	opt := audioArbitrationOptions()
	if matched, aligned := lyricsagg.AudioTextMatches(sc.Doc, sc.Timings, req.Alignment, opt); aligned == 0 || matched < aligned {
		return rejectAlignment(key, "text-mismatch", fmt.Sprintf("%d/%d aligned lines match", matched, aligned))
	}

	// 3. 仲裁(不联网):并音频之前的那份 + 各文本来源的逐字时间 + 这份对齐结果。
	final := lyricsagg.ApplyAudio(sc.Doc, sc.Timings, req.Alignment, opt)
	if !final.Audio.Applied && sc.Alignment != nil && sc.Report != nil && sc.Report.Applied {
		// 新的这份整首判不用,之前并进来的那份是用了的:留着之前那份,不拿一份判错的顶掉它。
		return audioAlignmentOutcome{key: key, outcome: "not-applied", detail: "kept the previously applied alignment",
			report: audioSummary(final.Audio, req.Alignment)}
	}
	b := aggBodiesFromDoc(final)
	ttml := lyricsagg.WriteTTML(final)
	aa := req.Alignment
	stored := &lyricsTimingSidecar{Version: lyricsTimingVersion, Doc: sc.Doc, Timings: sc.Timings, Alignment: &aa, Report: final.Audio}
	summary := audioSummary(final.Audio, aa)

	// 4. 写回:这期间条目变了(换了词、改了、又有后台解析在跑、新的 TTML 排上了)就先放着,下一拍按新的样子再核。
	enrichMu.Lock()
	cur, ok := enrichCache[key]
	if !ok || cur.LyricsAggregation == nil || cur.LyricsAggregation.TTML != req.TTML || cur.LyricsAggregation.At != e.LyricsAggregation.At ||
		enrichEditedSinceLocked(key, stamp) || enrichInflight[key] || cur.lyricsTTMLPending != nil || cur.lyricsTimingPending != nil ||
		cur.lyricsFromUser() || !cur.Lyrics.Equal(e.Lyrics) {
		enrichMu.Unlock()
		return busy("entry changed while arbitrating")
	}
	changed := applyAudioBodiesLocked(&cur, b)
	agg := *cur.LyricsAggregation
	agg.Audio = summary
	agg.Features = aggFeatures(final.Prov.Features)
	cur.LyricsAggregation = &agg
	cur.lyricsTTMLPending = &ttml
	cur.lyricsTimingPending = stored
	enrichCache[key] = cur
	enrichDirty = true
	enrichMu.Unlock()
	commitEnrichSave(key)
	if changed {
		exportLyricsFilesFor(key)
	}
	if enrichNotify != nil {
		select {
		case enrichNotify <- struct{}{}:
		default:
		}
	}
	o := audioAlignmentOutcome{key: key, outcome: "applied", report: summary}
	if !summary.Applied {
		o.outcome = "not-applied"
	}
	return o
}

// applyAudioBodiesLocked:并过音频的正文几块写进条目。主句(LRC)、逐字(YRC)、背景人声按聚合的写回规则换成新的(末尾换行
// 跟着原来那一份);译文、读音不管是谁给的(聚合挑的、借来的、机翻、现生成的),按主句一行一行把时间戳挪过去,文字不动。
// 返回正文有没有变。调用方持 enrichMu。
func applyAudioBodiesLocked(e *enrichEntry, b aggBodies) bool {
	oldMain := e.Lyrics.String()
	newMain := aggTrailingNewline(oldMain, b.lrc)
	newYRC := aggTrailingNewline(firstNonEmpty(e.LyricsYRC.String(), oldMain), b.yrc)
	newBG := aggTrailingNewline(firstNonEmpty(e.LyricsBG.String(), oldMain), b.bg)
	changed := newMain != oldMain || !e.LyricsYRC.EqualString(newYRC) || !e.LyricsBG.EqualString(newBG)
	e.Lyrics, e.LyricsYRC, e.LyricsBG = bt(newMain), bt(newYRC), bt(newBG)
	if tr := e.LyricsTr.String(); tr != "" {
		if r := retimeSideLRC(tr, oldMain, newMain); r != tr {
			e.LyricsTr = bt(r)
			changed = true
		}
	}
	if roma := e.LyricsRoma.String(); roma != "" {
		if r := retimeSideLRC(roma, oldMain, newMain); r != roma {
			e.LyricsRoma = bt(r)
			changed = true
		}
	}
	return changed
}

// lrcLeadingStampsRe:一行开头的时间戳(可能连着好几个)。
var lrcLeadingStampsRe = regexp.MustCompile(`^((?:\[\d{1,3}:\d{2}(?:[.:]\d{1,3})?\])+)(.*)$`)

// retimeSideLRC:副轨(译文、读音)跟主句按时间戳一字不差配对(App 的 LyricsSyncEngine 就是这么配的)。主句的时间改了,副轨
// 每一行的时间戳换成同一行主句的新时间戳:按主句里有字的行的先后,第 k 个旧时间戳对第 k 个新时间戳(同一个时间戳出现几次
// 就按出现的顺序一个一个对)。主句前后行数对不上、或者某一行在旧主句里找不到的,那一行原样不动。
func retimeSideLRC(side, oldMain, newMain string) string {
	oldStamps, newStamps := lrcTextLineStamps(oldMain), lrcTextLineStamps(newMain)
	if len(oldStamps) == 0 || len(oldStamps) != len(newStamps) {
		return side
	}
	queue := map[string][]string{}
	for i, s := range oldStamps {
		queue[s] = append(queue[s], newStamps[i])
	}
	lines := strings.Split(side, "\n")
	for i, l := range lines {
		m := lrcLeadingStampsRe.FindStringSubmatch(l)
		if m == nil {
			continue
		}
		stamp := m[1]
		q := queue[stamp]
		if len(q) == 0 {
			continue
		}
		lines[i] = q[0] + m[2]
		if len(q) > 1 {
			queue[stamp] = q[1:]
		}
	}
	return strings.Join(lines, "\n")
}

// lrcTextLineStamps:LRC 里有字的那些行的(开头那串)时间戳,按先后。只有时间戳的行尾标记不算。
func lrcTextLineStamps(lrc string) []string {
	var out []string
	for _, l := range strings.Split(lrc, "\n") {
		m := lrcLeadingStampsRe.FindStringSubmatch(l)
		if m == nil || strings.TrimSpace(m[2]) == "" {
			continue
		}
		out = append(out, m[1])
	}
	return out
}
