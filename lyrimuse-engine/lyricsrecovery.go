package main

import (
	"sync/atomic"
	"time"
)

// 首次解析有本机逐行歌词时,断网也能得到一份看似完整的结果。按源记录这一轮真正的连接失败,
// 不把同一家的多个域名算成多家,也不把未收录、限流、用户取消算成断网。
func (r *lyricSourceRound) noteTransportMiss(host string) {
	if r == nil {
		return
	}
	src := lyricSourceForHost(host)
	if src == "" {
		return
	}
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.transportMiss == nil {
		r.transportMiss = make(map[string]bool)
	}
	r.transportMiss[src] = true
}

// 多家同时连不上才提前重试。补查期间同一家已经正常应答(包括 404)的排除掉。
func (r *lyricSourceRound) networkMisses() []string {
	if r == nil {
		return nil
	}
	r.mu.Lock()
	defer r.mu.Unlock()
	var missing []string
	for _, s := range r.enabled {
		if !r.reached[s] && (r.transportMiss[s] || r.skipReason[s] == lyricSourceCooldownReasonNetwork) {
			missing = append(missing, s)
		}
	}
	if len(missing) < 3 || len(missing) < len(r.reached) {
		return nil
	}
	return missing
}

// 最近一次正常的 HTTPS 应答。只用来唤醒有断网记录的歌,不参与判定某一轮搜索是否成功。
var lastNetworkOK atomic.Int64

func lyricsRecoveryDue(e enrichEntry, now time.Time) bool {
	if len(e.LyricsNetworkMisses) == 0 || !e.LyricsYRC.IsZero() || e.Instrumental || e.lyricsFromUser() ||
		e.LyricsSourceChoice != "" || e.LyricsSource == importLyricsSource || e.LyricsRetryCount > 0 || e.LyricsFillCount > 0 {
		return false
	}
	// 搜索收尾后有新应答,下一拍就能补查。期间没有其它请求时,等 30 秒允许试一次。
	// 那次也没连上时计数仍为零,后续须有新应答并至少间隔 30 秒,不能每拍都搜。
	tried := max(e.LyricsRetryTS, e.LyricsFillTS)
	base := max(e.TS, tried, e.LyricsRescoreTS)
	ready := now.Unix()-base >= int64(lyricsFillSkippedReadyRetryInterval/time.Second)
	recovered := lastNetworkOK.Load() > base
	if tried > 0 {
		if !recovered || !ready {
			return false
		}
	} else if !recovered && !ready {
		return false
	}
	// 仍在冷却的源照常跳过。至少一半缺席的源能问了再起一轮,不让一家的长暂停拖住其它家。
	cooling := sharedLyricSourceBreaker().planRound(e.LyricsNetworkMisses)
	return 2*len(cooling) <= len(e.LyricsNetworkMisses)
}

// 已有歌词时,没有配置网页中继等上送目标的用户在同一首歌里可能不会再调用 trackEnrichment。
// 定时轮询只为当前这首有恢复机会的歌重走原入口,那里统一核对校准、在途任务和其它重搜理由。
func (p *poller) retryInterruptedLyrics(now time.Time) {
	if p.sess == nil || !p.cur.Playing || p.curStale || p.sess.isAd || p.sess.isSpoken || p.cur.Remote ||
		p.cur.SodaPreviewPending || !features().LyricsAutoUpgrade {
		return
	}
	key := enrichPlayingKey.Load()
	if key == nil {
		return
	}
	enrichMu.Lock()
	e, ok := enrichCache[*key]
	busy := enrichInflight[*key]
	enrichMu.Unlock()
	if ok && !busy && lyricsRecoveryDue(e, now) {
		trackEnrichment(p.cur.Artist, p.cur.Title, p.cur.Album, p.cur.Bundle, p.cur.lyricsDurationSecs(), false, p.cur.Radio)
	}
}
