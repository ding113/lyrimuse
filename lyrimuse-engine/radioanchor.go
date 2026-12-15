package main

import (
	"context"
	"log"
	"sync"
	"time"
)

// Apple Music 电台开播那一拍等一下目录锚点再找歌词(25-recording-and-roles.md §3)。
//
// 电台的曲长只认 Apple 目录(radioduration.go),第一次放到的歌要后台查一次才有,换歌那一拍曲长是 0、目录 id 也还没核对过。不等就起
// 首次解析,各源按「曲长未知」挑,Apple Music 只能按歌名搜:搜索结果里排第一的同名重录版跟正在放的那一版分不开,整首就按另一份录音
// 的时间轴显示。那次查询跟首次解析同一拍发出去,一般几百毫秒就回来;等到了,曲长和目录 id 都有,取的就是正在放的这一条。
//
// 只管电台、只管曲长未知的这一拍;查询没回来、核对不上(本地专辑名跟目录写法不同)、超过 radioAnchorWait 就照原样往下走。

// radioAnchorWait:最多等多久。
var radioAnchorWait = 2500 * time.Millisecond

// radioAnchorPoll:多久看一次查回来没有。
const radioAnchorPoll = 50 * time.Millisecond

// pendingAppleAnchor:正在用 Apple Music 放、目录锚点还没立起来的一首:系统报的曲目 id、音轨号和原样的歌名、专辑。
type pendingAppleAnchor struct {
	trackID      int64
	trackNumber  int
	title, album string
	// wanted:此刻是电台在放、曲长还不知道,见 wantRadioAnchor。
	wanted bool
}

var (
	pendingAppleAnchorMu sync.Mutex
	// pendingAppleAnchors 的键同 playbackTrackIDHints(legacyEnrichKey)。
	pendingAppleAnchors = map[string]pendingAppleAnchor{}
)

// notePendingAppleAnchor:锚点这一拍没立起来时记下要等的是哪一条;id 不像目录 id 的(本地文件)不记。
func notePendingAppleAnchor(bundle string, trackID int64, trackNumber int, artist, title, album string) {
	if bundle != appleMusicBundleID || title == "" || !appleCatalogPlausibleID(trackID) {
		return
	}
	pendingAppleAnchorMu.Lock()
	defer pendingAppleAnchorMu.Unlock()
	if len(pendingAppleAnchors) >= playbackTrackIDHintCap {
		pendingAppleAnchors = map[string]pendingAppleAnchor{}
	}
	key := legacyEnrichKey(artist, title, album)
	if p, ok := pendingAppleAnchors[key]; ok && p.trackID == trackID {
		return // 每一拍都会走到这里,wanted 别清掉
	}
	pendingAppleAnchors[key] = pendingAppleAnchor{trackID: trackID, trackNumber: trackNumber, title: title, album: album}
}

// wantRadioAnchor:key(legacyEnrichKey)这首此刻是 Apple Music 电台在放、曲长还不知道(want),找歌词之前要等目录锚点;不是了就撤掉。
func wantRadioAnchor(key string, want bool) {
	pendingAppleAnchorMu.Lock()
	defer pendingAppleAnchorMu.Unlock()
	if p, ok := pendingAppleAnchors[key]; ok && p.wanted != want {
		p.wanted = want
		pendingAppleAnchors[key] = p
	}
}

// awaitRadioAnchor:这首在等目录锚点(wantRadioAnchor)时等它,立起来了返回目录给的曲长(顺带记下目录 id,歌词按它直取);不用等、
// 等不到时原样返回 durationSecs。
func awaitRadioAnchor(ctx context.Context, artist, title, album string, durationSecs float64) float64 {
	if durationSecs > 0 {
		return durationSecs
	}
	pendingAppleAnchorMu.Lock()
	p, ok := pendingAppleAnchors[legacyEnrichKey(artist, title, album)]
	pendingAppleAnchorMu.Unlock()
	if !ok || !p.wanted {
		return durationSecs
	}
	start := time.Now()
	for {
		// 先看在不在查、再看缓存:反过来的话,两步之间查询正好写完缓存收工,会被当成「没查到」。
		appleCatalogMu.Lock()
		inflight := appleCatalogInflight[p.trackID]
		appleCatalogMu.Unlock()
		if t, cached := appleCatalogTrackCachedOnly(p.trackID); cached {
			t, verified := appleCatalogAnchorVerified(t, p.trackNumber, p.title, p.album)
			if !verified || t.DurationSecs <= 0 {
				return durationSecs
			}
			notePlayingAppleCatalogID(artist, p.title, p.album, p.trackID)
			log.Printf("lyrics: %q - %q is on Apple Music radio, waited %dms for its catalog entry (%.3fs)",
				artist, title, time.Since(start).Milliseconds(), t.DurationSecs)
			return t.DurationSecs
		}
		if !inflight || time.Since(start) >= radioAnchorWait {
			return durationSecs
		}
		select {
		case <-ctx.Done():
			return durationSecs
		case <-time.After(radioAnchorPoll):
		}
	}
}
