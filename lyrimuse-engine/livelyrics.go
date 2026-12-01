package main

import (
	"context"
	"log"
	"strings"
	"sync"
)

// 升级重试、补空、重评(含播到时按新规则重新合成)、手动「重新自动匹配」的一路更新(22-exhaustive-search.md §5)。
//
// 这几条路原来要等整轮检索(首轮 + 全部补查轮)跑完才写回一次,补查轮动辄十几秒,正在放的这首一直挂着旧词。现在每个发布点
// (provisionallyrics.go:首轮收齐、每一轮补查并进新候选之后)按到这一刻为止的全部候选重新聚合,用收尾那一次同一套规则判一次:
//   - 手改锁、改动序号(这期间「歌词管理」改过这首就作废)、校准过时间轴,跟收尾那一次一样先挡;
//   - 升级重试 / 补空按 autoLyricsUpgradeAppliesFor(能判、换上去看得出差别、用户自己给的那份不动);
//   - 重评按 autoLyricsDecidable(或当前这份跟这一轮哪份都对不上)和 autoLyricsKeeps;
//   - 另外中途不让屏上先少东西:现在这份依赖的来源这一轮还没补到能用的候选时不换(liveCoversCurrent),现在有的逐字、背景人声、
//     换正文时的译文这一份没有时也不换(liveSwapLosesShown),都留给收尾按规则定;
//
// 判得过就当场写回(歌词那几块、出处、聚合结果)、落单条快照、导出、通知重推。只在这首此刻正在放时这么做:没在放的歌没人看,
// 收尾那一次就够了。慢的几样(读音生成要起子进程、换正文前先翻好译文要联网)、记账(各源到场名单、重试计数、打分版本)、共享组跟随、
// 跨专辑对齐、结论,全留给收尾那一次:它照旧整套跑,只是「动手之前的样子」取第一次中途写回之前那一刻(baseline),中途换过词时
// 照样算换了词(机翻、导出、共享组跟上)。手动重新匹配只留一份撤销记录:第一次写回时记下动手之前的条目,收尾那次接着用同一份,
// 撤销回到重新匹配之前。

// liveLyricsRun:一轮里的一路更新。nil 安全:各方法对 nil 都是空操作(没挂的路径)。
type liveLyricsRun struct {
	key   string
	stamp uint64
	// manual:手动重新匹配(人工修正过的照换,换上之后清掉两个标记,同收尾那一次)。
	manual bool
	// undo:手动重新匹配那一份撤销记录的去处(lyricsRescoreOpts.undo);nil = 这一轮不留撤销。
	undo **enrichUndoRecord

	mu      sync.Mutex
	before  *enrichEntry // 第一次中途写回之前那一刻的条目;nil = 一次都没写回
	commits int
}

func newLiveLyricsRun(key string, stamp uint64, opts lyricsRescoreOpts) *liveLyricsRun {
	return &liveLyricsRun{key: key, stamp: stamp, manual: opts.manual, undo: opts.undo}
}

// liveLyricsApply:判这一份(al,scored 是聚合它的那批候选)换不换;换就把要写的字段写进 e 并返回 true。调用方持 enrichMu。
type liveLyricsApply func(e *enrichEntry, scored []scoredLyricCandidateResult, al *autoLyrics) bool

// attach:在 ctx 上挂一路更新的钩子(withLiveLyricsCommit)。pick 是收尾那一次同样的聚合(autoLyricsFor + reapplyStoredAudio)。
func (r *liveLyricsRun) attach(ctx context.Context, pick func([]scoredLyricCandidateResult) *autoLyrics, apply liveLyricsApply) context.Context {
	if r == nil {
		return ctx
	}
	return withLiveLyricsCommit(ctx, func() bool { return isEnrichPlayingKey(r.key) }, pick,
		func(_ neteaseInfo, scored []scoredLyricCandidateResult, al *autoLyrics) bool {
			return r.commit(scored, al, apply)
		})
}

// commit:一个发布点上的一次写回,见文件头注。返回写回了没有。
func (r *liveLyricsRun) commit(scored []scoredLyricCandidateResult, al *autoLyrics, apply liveLyricsApply) bool {
	if r == nil || al == nil || !isEnrichPlayingKey(r.key) {
		return false
	}
	pins, pinContent := lyricsPinSnapshot() // 读文件,拿 enrichMu 之前取
	enrichMu.Lock()
	e, ok := enrichCache[r.key]
	if !ok || (e.ManualLyrics && !r.manual) || enrichEditedSinceLocked(r.key, r.stamp) ||
		(!r.manual && lyricsCalibratedLocked(r.key, pins, pinContent)) {
		enrichMu.Unlock()
		return false
	}
	prev := e
	if !apply(&e, scored, al) {
		enrichMu.Unlock()
		return false
	}
	var rec *enrichUndoRecord
	if r.undo != nil {
		if *r.undo == nil {
			*r.undo = beginRematchUndoLocked(r.key) // 改之前记,撤销回到重新匹配之前
		}
		rec = *r.undo
	}
	r.mu.Lock()
	if r.before == nil {
		r.before = &prev
	}
	r.commits++
	n := r.commits
	r.mu.Unlock()
	enrichCache[r.key] = e
	enrichDirty = true
	if rec != nil {
		rec.finishLocked(nil)
		rec.seq = enrichEditSeq
	}
	enrichMu.Unlock()
	commitEnrichSave(r.key)
	exportLyricsFilesFor(r.key)
	nudgeEnrichPush()
	log.Printf("lyrics: live update %d for %q while the alternate rounds run (source=%s, %d candidates)", n, r.key, e.LyricsSource, len(scored))
	return true
}

// baseline:第一次中途写回之前那一刻的条目;一次都没写回时 ok 为假。
func (r *liveLyricsRun) baseline() (enrichEntry, bool) {
	if r == nil {
		return enrichEntry{}, false
	}
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.before == nil {
		return enrichEntry{}, false
	}
	return *r.before, true
}

// changedFrom:中途写回过,而且 e 的歌词那几块(正文、逐字、来源、译文、罗马音、背景人声)跟写回之前不一样了。收尾那一次据此
// 照样当换了词处理(机翻、导出、共享组跟上)。
func (r *liveLyricsRun) changedFrom(e enrichEntry) bool {
	b, ok := r.baseline()
	if !ok {
		return false
	}
	return !b.Lyrics.Equal(e.Lyrics) || !b.LyricsYRC.Equal(e.LyricsYRC) || b.LyricsSource != e.LyricsSource ||
		!b.LyricsTr.Equal(e.LyricsTr) || !b.LyricsRoma.Equal(e.LyricsRoma) || !b.LyricsBG.Equal(e.LyricsBG)
}

// liveCoversCurrent:现在这份歌词依赖的每个来源(dependsOn:正文、逐句、逐字、译文、读音的来源;不是聚合结果时是它的来源)这一轮
// 都已经给出了能用的候选。中途聚合出来的那一份这时才用得上它们的东西,换上去不会因为某个源还没补到(要等别名轮、按 ISRC 补取
// 才找得到它)先少一块;没补到之前不中途换,收尾按规则定。播放器本地歌词(没有检索、此刻可能在别的播放器上放)不要求。
// 没有歌词时恒为真。纯函数。
func liveCoversCurrent(e enrichEntry, scored []scoredLyricCandidateResult) bool {
	if e.Lyrics.IsZero() {
		return true
	}
	var deps []string
	if e.LyricsAggregation != nil {
		deps = e.LyricsAggregation.dependsOn()
	} else if e.LyricsSource != "" {
		deps = []string{e.LyricsSource}
	}
	have := map[string]bool{}
	for _, c := range scored {
		if c.Score >= 0 && !c.Instrumental && !c.TrackFoundNoLyrics {
			have[c.Source] = true
		}
	}
	for _, d := range deps {
		if !have[d] && !isPlayerLocalLyricSource(d) {
			return false
		}
	}
	return true
}

// liveSwapLosesShown:把 e 换成 p,屏上会先少东西 —— 现在有逐字 / 背景人声而 p 没有;换正文时(或者 sameTextKeepsTr 为假:这条路
// 正文不变也整份换译文)现在有译文而 p 没有。这几种中途不换,留给收尾按规则定(收尾那一次会先翻好译文、生成读音)。纯函数。
func liveSwapLosesShown(e enrichEntry, p scoredLyricCandidateResult, sameTextKeepsTr bool) bool {
	lose := func(cur bodyText, next string) bool { return !cur.IsZero() && strings.TrimSpace(next) == "" }
	textChanges := !e.Lyrics.EqualString(p.Lyrics)
	return lose(e.LyricsYRC, p.LyricsYRC) || lose(e.LyricsBG, p.LyricsBG) ||
		((textChanges || !sameTextKeepsTr) && lose(e.LyricsTr, p.LyricsTr))
}

// liveUpgradeApply:升级重试 / 补空这一路的判法和写法:换不换按 autoLyricsUpgradeAppliesFor(同收尾),写的字段同收尾换上冠军那一支,
// 只是读音生成、先翻好译文这两样留给收尾(见文件头注)。
func liveUpgradeApply(key string, durationSecs float64, manual bool) liveLyricsApply {
	return func(e *enrichEntry, scored []scoredLyricCandidateResult, al *autoLyrics) bool {
		picked := al.picked()
		if picked == nil || !autoLyricsUpgradeAppliesFor(*e, key, scored, al, durationSecs, manual) ||
			!liveCoversCurrent(*e, scored) || liveSwapLosesShown(*e, *picked, false) {
			return false
		}
		var keptRoma bodyText
		if picked.LyricsRoma == "" && e.Lyrics.EqualString(picked.Lyrics) {
			keptRoma = e.LyricsRoma
		}
		e.Lyrics = bt(picked.Lyrics)
		e.LyricsSource, e.LyricsSourceURL = picked.Source, picked.SourceURL
		e.LyricsScore = picked.Score
		e.ResolvedDurationSecs = durationSecs
		e.LyricsTr, e.LyricsRoma, e.LyricsYRC = bt(picked.LyricsTr), bt(picked.LyricsRoma), bt(picked.LyricsYRC)
		if !keptRoma.IsZero() {
			e.LyricsRoma = keptRoma
		}
		e.LyricsBG, e.LyricsBGChecked = bt(picked.LyricsBG), lyricsBGParserVersion
		e.SongLanguage = entrySongLanguage(picked.Lyrics, picked.LyricsRoma, scored)
		e.dropHokkienRoma()
		e.dropUnusableCantoneseRoma()
		e.LyricsTrLang, e.LyricsTrSource = picked.LyricsTrLang, lyricsTrSourceFor(picked)
		e.resetTranslationAttempts()
		if manual {
			e.ManualLyrics, e.LyricsSourceChoice = false, ""
		}
		e.dropLyricsReuseMarker()
		e.setLyricsAggregation(al)
		return true
	}
}

// liveRescoreApply:重评这一路的判法和写法:能不能判按 autoLyricsDecidable(对着开跑那一刻的条目 start,正文按这一轮补好的那份,
// 同收尾)或者当前这份跟这一轮哪份都对不上(rescoreCurrentContradicted);留不留按 autoLyricsKeeps;此外屏上看不出差别的不写
// (手动重新匹配收尾时会把来源记成冠军,中途不为只换来源写一次)。写的字段同收尾 default 那一支,读音生成、先翻好译文留给收尾。
func liveRescoreApply(key string, start enrichEntry, durationSecs float64, manual bool) liveLyricsApply {
	return func(e *enrichEntry, scored []scoredLyricCandidateResult, al *autoLyrics) bool {
		picked := al.picked()
		if picked == nil {
			return false
		}
		s := start
		s.Lyrics = unmaskedCounterpart(start.LyricsSource, start.Lyrics, scored)
		contradicted := rescoreCurrentContradicted(s.Lyrics.String(), scored, al.leadCandidate())
		if !autoLyricsDecidable(s, key, scored) && !contradicted {
			return false
		}
		// 现在这份是另一首歌的词(contradicted)时不等它的来源补到:它本来就该换掉。
		if autoLyricsKeeps(*e, al, manual, contradicted) || lyricsCandidateAddsNothingShown(*e, *picked) ||
			(!contradicted && !liveCoversCurrent(*e, scored)) || liveSwapLosesShown(*e, *picked, al.agg != nil) {
			return false
		}
		switch {
		case !e.Lyrics.EqualString(picked.Lyrics):
			e.Lyrics = bt(picked.Lyrics)
			e.LyricsTr, e.LyricsRoma, e.LyricsYRC = bt(picked.LyricsTr), bt(picked.LyricsRoma), bt(picked.LyricsYRC)
			e.LyricsBG, e.LyricsBGChecked = bt(picked.LyricsBG), lyricsBGParserVersion
			e.SongLanguage = entrySongLanguage(picked.Lyrics, picked.LyricsRoma, scored)
			e.dropHokkienRoma()
			e.dropUnusableCantoneseRoma()
			e.LyricsTrLang, e.LyricsTrSource = picked.LyricsTrLang, lyricsTrSourceFor(picked)
			e.resetTranslationAttempts()
		case al.agg != nil:
			// 正文一字不差:逐字、背景人声、来源自带的译文和读音按这一轮的聚合跟上(同收尾那一支)。
			e.LyricsYRC = bt(picked.LyricsYRC)
			e.LyricsBG, e.LyricsBGChecked = bt(picked.LyricsBG), lyricsBGParserVersion
			if picked.LyricsTr != "" && !e.LyricsTr.EqualString(picked.LyricsTr) {
				e.LyricsTr = bt(picked.LyricsTr)
				e.LyricsTrLang, e.LyricsTrSource = picked.LyricsTrLang, lyricsTrSourceFor(picked)
				e.resetTranslationAttempts()
			}
			if picked.LyricsRoma != "" && !e.LyricsRoma.EqualString(picked.LyricsRoma) {
				e.LyricsRoma = bt(picked.LyricsRoma)
			}
		case gainsWordTiming(*e, picked):
			e.LyricsYRC = bt(picked.LyricsYRC)
		}
		if manual {
			e.ManualLyrics, e.LyricsSourceChoice = false, ""
		}
		e.LyricsSource, e.LyricsSourceURL = picked.Source, picked.SourceURL
		e.LyricsScore = picked.Score
		e.ResolvedDurationSecs = durationSecs
		e.dropLyricsReuseMarker()
		e.setLyricsAggregation(al)
		return true
	}
}
