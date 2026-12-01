package main

import (
	"context"
	"log"
	"strings"
)

// 补查轮穷尽(22-exhaustive-search.md):每首歌、每个还缺着可用候选的源(lyricSourcesWorthAliasRetry),换问法的几路
// (别名轮、首歌手变体、标题反查、原产地曲名、曲名变体、按 ISRC 补取)一律照跑,只问缺着的源;这里放这件事里不属于哪一路的几样。

// lyricAltDurationMatch:补查轮曲长兜底那一步问 Apple 目录(appleMusicMatchCached,同 searchcli.go 那一处),单测换成假的。
var lyricAltDurationMatch = func(ctx context.Context, artist, title, album string) appleMusicMatch {
	return appleMusicMatchCached(ctx, artist, title, album, 0)
}

// lyricAltRoundDuration:补查轮用的曲长。播放器报了曲长(durationSecs > 0)就用它;没报时(Apple Music 换歌那一拍常报 0 秒)
// 从这一条录音本身取:
//  1. 播放器本机数据认出来的那一份候选(identityFromLocalClient:Music.app 自己缓存的这一条、QQ 音乐客户端正在放的这一首……)
//     自报的曲长,Apple Music 那份排最前;
//  2. 都没有时问 Apple 目录(同 searchcli.go 那一处兜底)。首轮已经有可用候选报了曲长、却没有一个跟它对得上时不用:多半是
//     目录配到了另一个版本。
//
// 补查轮要靠曲长的地方很多:区服遍历认单曲专辑里换了写法的署名(appleSameSingleByAnotherName)、按跨文字系统的曲名在专辑曲目表
// 里认这一首、按曲名反查署名(appleTitleSearchIdentities)、标题反查的网易云两路、按原名找译名的那一路 —— 曲长是 0 时这些全部
// 认不出,补查轮整轮白跑。首轮照旧按播放器报的曲长(这一步排在首轮之后,不拖首轮出词)。from 是取自哪里,给日志用;取不到
// 返回 0。
func lyricAltRoundDuration(ctx context.Context, artist, title, album string, durationSecs float64, results []scoredLyricCandidateResult) (secs float64, from string) {
	if durationSecs > 0 || altRoundDurationOff(ctx) {
		return durationSecs, ""
	}
	if d, src := localClientRecordingDuration(results); d > 0 {
		return d, src
	}
	if ctx.Err() != nil {
		return 0, ""
	}
	m := lyricAltDurationMatch(ctx, artist, title, album)
	if m.durationSecs <= 0 || !durationFitsSomeCandidate(m.durationSecs, results) {
		return 0, ""
	}
	return m.durationSecs, "apple-catalog"
}

type altRoundDurationOffKey struct{}

// withoutAltRoundDuration:这一轮故意不带曲长搜(手动搜索按原时长一个能用的都没有、换成不带时长再搜的那一轮,searchcli.go),
// 补查轮也别替它补上曲长。
func withoutAltRoundDuration(ctx context.Context) context.Context {
	return context.WithValue(ctx, altRoundDurationOffKey{}, true)
}

func altRoundDurationOff(ctx context.Context) bool {
	v, _ := ctx.Value(altRoundDurationOffKey{}).(bool)
	return v
}

// localClientRecordingDuration:这一批里身份由播放器本机数据给定(identityFromLocalClient)、没被判废的候选自报的曲长,applemusic
// 那份优先,其余按出现顺序取第一个。没有返回 0。纯函数。
func localClientRecordingDuration(results []scoredLyricCandidateResult) (float64, string) {
	pick := func(apple bool) (float64, string) {
		for _, r := range results {
			if !r.IdentityFromLocalClient || r.Score < 0 || r.Instrumental || r.SourceReportedDurationSecs <= 0 ||
				(r.Source == "applemusic") != apple {
				continue
			}
			return r.SourceReportedDurationSecs, r.Source
		}
		return 0, ""
	}
	if d, src := pick(true); d > 0 {
		return d, src
	}
	return pick(false)
}

// durationFitsSomeCandidate:secs 跟这一批没被判废、报了曲长的候选里至少一份对得上(sourceDurationFits);没有一份报了曲长时也算。
// 纯函数。
func durationFitsSomeCandidate(secs float64, results []scoredLyricCandidateResult) bool {
	reported := false
	for _, r := range results {
		if r.Score < 0 || r.Instrumental || r.TrackFoundNoLyrics || r.SourceReportedDurationSecs <= 0 {
			continue
		}
		reported = true
		if sourceDurationFits(secs, r.SourceReportedDurationSecs) {
			return true
		}
	}
	return !reported
}

// noteAltRoundDuration:补查轮换上了取回来的曲长时记一行。
func noteAltRoundDuration(artist, title string, secs float64, from string) {
	log.Printf("lyrics: %q - %q has no duration from the player; the alternate rounds use %.3fs from %s", artist, title, secs, from)
}

// lyricSourcesStillMissing:还有没有值得换问法再问的源(lyricSourcesWorthAliasRetry 非空)。补查各路的触发口径。
func lyricSourcesStillMissing(ctx context.Context, results []scoredLyricCandidateResult) bool {
	return len(lyricSourcesWorthAliasRetry(ctx, results)) > 0
}

// lyricAltRoundCtx:补查的某一轮只问哪几个源。一个可用候选都没有(救急)时全源问;否则只问还缺着的(lyricSourcesWorthAliasRetry),
// 已经答上的源不再为这一轮多打一次。
func lyricAltRoundCtx(ctx context.Context, results []scoredLyricCandidateResult) context.Context {
	if !hasUsableLyricCandidate(results) {
		return ctx
	}
	return withLyricSourceOnly(ctx, lyricSourcesWorthAliasRetry(ctx, results))
}

// titleSearchIdentitiesWorth:按曲名反查署名(appleTitleSearchIdentities)这一首值不值得问。它只收换了文字系统的署名
// (artistScriptDiffers:本地署名一边有中日韩文字、一边没有),所以只有本地署名的文字跟这首歌看着的文字对不上时才可能有收获 ——
// 罗马字署名唱中文歌(「Fei Xu」配中文曲名)、中文署名唱英文名的歌(「王子」配「1999」)。歌看着是什么文字:曲名(去掉括号部分)
// 有中日韩文字,或者首轮歌词正文以汉字 / 假名 / 谚文为主。一个可用候选都没有(救急)时照旧问,见调用处。纯函数。
func titleSearchIdentitiesWorth(artist, title string, samples []string) bool {
	if strings.TrimSpace(artist) == "" {
		return true
	}
	song := containsCJKScript(stripParens(title))
	for _, s := range samples {
		if sc := dominantScript(s); sc == scriptHan || sc == scriptKana || sc == scriptHangul {
			song = true
			break
		}
	}
	return containsCJKScript(artist) != song
}

type titleReverseNeteaseKnownKey struct{}

// withTitleReverseNeteaseKnown:网易云已经按本地曲名给出了可用候选。标题反查里拿网易云猜曲名的几路(专辑曲目表、歌手泛搜、按歌词搜)
// 这时不跑:网易云按本地曲名就找得到这一首,它那几路反查出来的也只会是这一首在网易云的曲名,多打的几次网易云请求换不来新问法。
// 只在不是救急的时候挂。
func withTitleReverseNeteaseKnown(ctx context.Context) context.Context {
	return context.WithValue(ctx, titleReverseNeteaseKnownKey{}, true)
}

func titleReverseNeteaseKnown(ctx context.Context) bool {
	v, _ := ctx.Value(titleReverseNeteaseKnownKey{}).(bool)
	return v
}

// neteaseHasUsableCandidate:这一批里网易云给出了可用候选。
func neteaseHasUsableCandidate(results []scoredLyricCandidateResult) bool {
	for _, r := range results {
		if r.Source == "netease" && r.Score >= 0 && !r.Instrumental && !r.TrackFoundNoLyrics {
			return true
		}
	}
	return false
}
