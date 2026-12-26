package main

import (
	"context"
	"net/http"
	"reflect"
	"strconv"
	"strings"
	"testing"
)

func TestLyricSearchQueries(t *testing.T) {
	sample := "[ti:烦]\n[00:00.00]烦 (Explicit) - 方大同\n[00:08.37]词：方大同\n[00:16.75]曲：方大同\n" +
		"[00:25.12]今天看电视告诉我\n[00:27.81]这回谁死谁拼了\n[00:30.00]能不能给我一点安静 逃难\n" +
		"[01:05.41](那么烦 烦 烦 烦)\n[01:08.06]<01:08.06>我好<01:09.00>烦我太烦了\n[01:10.00]今天看电视告诉我\n[01:12.00]最后这句被截"
	got := lyricSearchQueries([]string{sample})
	want := []string{"能不能给我一点安静 逃难", "今天看电视告诉我"}
	if !reflect.DeepEqual(got, want) {
		t.Errorf("字多的在前、最多两句: %q", got)
	}
	all := lyricSearchQueries([]string{sample, sample})
	if !reflect.DeepEqual(all, want) {
		t.Errorf("同一句只取一次: %q", all)
	}
	if got := lyricSearchQueries([]string{"[00:01.00]作词：方大同 作曲：方大同 编曲：方大同\n[00:02.00]短句\n[00:03.00](全在括号里的和声和声)\n[00:04.00]末尾"}); len(got) != 0 {
		t.Errorf("署名行(再长也不算)、短句、括号里的和声都不拿去搜: %q", got)
	}
	inline := lyricSearchQueries([]string{"[00:01.00]<00:01.00>我好<00:02.00>烦我太烦了啊\n[00:05.00]末尾"})
	if len(inline) != 1 || inline[0] != "我好烦我太烦了啊" {
		t.Errorf("逐字时间标签去掉: %q", inline)
	}
}

func TestRetryTitleFromLyricSearch(t *testing.T) {
	samples := []string{"[00:25.12]今天看电视告诉我\n[00:27.81]这回谁死谁拼了\n[00:29.93]谁犯了法谁醉了"}
	reply := ""
	withNeteaseFake(t, func(target string) (int, string) {
		if strings.HasSuffix(target, "/api/search/get") {
			return http.StatusOK, reply
		}
		return http.StatusNotFound, ""
	})
	song := func(name string, ms int, artist string) string {
		return `{"name":"` + name + `","duration":` + strconv.Itoa(ms) + `,"artists":[{"name":"` + artist + `"}]}`
	}
	cases := []struct {
		name    string
		songs   []string
		artists []string
		title   string
		artist  string
	}{
		{"同一首收在两张专辑里不算分不出", []string{song("烦", 282780, "方大同"), song("烦", 282780, "方大同"), song("歌手与模特儿", 221706, "方大同")},
			[]string{"Khalil Fong", "方大同"}, "烦", "方大同"},
		{"歌手对不上(翻唱)不给", []string{song("烦", 282780, "别的歌手")}, []string{"Khalil Fong", "方大同"}, "", ""},
		{"时长差出容差不给", []string{song("烦 (Live)", 290000, "方大同")}, []string{"方大同"}, "", ""},
		{"两首不同的歌一样近不猜", []string{song("烦", 282780, "方大同"), song("黑夜", 282900, "方大同")}, []string{"方大同"}, "", ""},
		{"歌手对得上的排到第六才对上时长,不认", []string{song("一", 100000, "方大同"), song("二", 110000, "方大同"), song("三", 120000, "方大同"),
			song("四", 130000, "方大同"), song("五", 140000, "方大同"), song("烦", 282780, "方大同")}, []string{"方大同"}, "", ""},
	}
	for _, c := range cases {
		reply = `{"code":200,"result":{"songs":[` + strings.Join(c.songs, ",") + `]}}`
		title, artist, _, ok := retryTitleFromLyricSearchDetailed(context.Background(), c.artists, samples, 282.78, false)
		if title != c.title || artist != c.artist || ok != (c.title != "") {
			t.Errorf("%s: title=%q artist=%q ok=%v", c.name, title, artist, ok)
		}
	}
	if _, _, _, ok := retryTitleFromLyricSearchDetailed(context.Background(), []string{"方大同"}, nil, 282.78, false); ok {
		t.Error("没有歌词样本就不搜")
	}
}

// Half-Step Down 的整秒曲长离《差半步》更近,按歌词搜才认得出《低半度》。正文用合成样本。
func TestTitleReverseLyricSearch(t *testing.T) {
	savedAliases, savedAlbum, savedSearch := titleReverseAliases, titleReverseAlbumSearch, titleReverseArtistSearch
	t.Cleanup(func() {
		titleReverseAliases, titleReverseAlbumSearch, titleReverseArtistSearch = savedAliases, savedAlbum, savedSearch
	})
	titleReverseAliases = func(context.Context, string) []string { return []string{"卫兰"} }
	const sample = "[00:05.00]藍色鉛筆 畫下方格\n[00:10.00]末行"
	const hit = `{"name":"低半度","artists":[{"name":"卫兰"}],"duration":252653,"lyrics":{"txt":"蓝色铅笔\n画下方格"}}`
	const fuzzy = `{"name":"另一首","artists":[{"name":"卫兰"}],"duration":252000,"lyrics":{"txt":"蓝色铅笔盒"}}`
	for _, c := range []struct {
		name, guess, songs, want, method string
		album, noSample                  bool
		queries                          int
	}{
		{"歌词比纯时长可靠", "差半步", hit, "低半度", lyricQueryReasonTitleLyrics, false, false, 1},
		{"逐条核对歌词", "差半步", fuzzy + "," + hit, "低半度", lyricQueryReasonTitleLyrics, false, false, 1},
		{"歌词相同但歌手不同", "差半步", strings.ReplaceAll(hit, "卫兰", "其他歌手"), "差半步", lyricQueryReasonTitleSearch, false, false, 1},
		{"另一版曲长对不上", "差半步", strings.ReplaceAll(hit, "252653", "261000"), "差半步", lyricQueryReasonTitleSearch, false, false, 1},
		{"整句命中但曲名有歧义", "差半步", hit + "," + strings.ReplaceAll(hit, "低半度", "另一首"), "差半步", lyricQueryReasonTitleSearch, false, false, 1},
		{"模糊结果不推翻原候选", "差半步", fuzzy, "差半步", lyricQueryReasonTitleSearch, false, false, 1},
		{"歌词搜不到保留原候选", "差半步", "", "差半步", lyricQueryReasonTitleSearch, false, false, 1},
		{"没有正文不多查", "差半步", hit, "差半步", lyricQueryReasonTitleSearch, false, true, 0},
		{"同文字不多查", "Half Step Down", hit, "Half Step Down", lyricQueryReasonTitleSearch, false, false, 0},
		{"专辑有标题佐证不多查", "差半步", hit, "专辑曲名", lyricQueryReasonTitleAlbum, true, false, 0},
		{"其余途径落空也按歌词搜", "", hit, "低半度", lyricQueryReasonTitleLyrics, false, false, 1},
	} {
		t.Run(c.name, func(t *testing.T) {
			titleReverseAlbumSearch = func(context.Context, string, string, string, float64) (string, float64, bool, bool) {
				return "专辑曲名", 1, c.album, c.album
			}
			titleReverseArtistSearch = func(context.Context, string, string, float64) (string, float64, bool) {
				return c.guess, 0.516, c.guess != ""
			}
			f := withNeteaseFake(t, func(target string) (int, string) {
				if target != neSearchGet {
					return http.StatusNotFound, ""
				}
				return http.StatusOK, `{"code":200,"result":{"songs":[` + c.songs + `]}}`
			})
			samples := []string{sample}
			if c.noSample {
				samples = nil
			}
			got, method, artist := titleReverseLookup(context.Background(), "Janice Vidal", "Half-Step Down", "", 252, samples, "", true)
			if got != c.want || method != c.method || method == lyricQueryReasonTitleLyrics && artist != "卫兰" {
				t.Errorf("反查得到 %q (%s, %s),要 %q (%s)", got, method, artist, c.want, c.method)
			}
			if n := f.count(neSearchGet); n != c.queries {
				t.Errorf("按歌词查了 %d 次,要 %d 次", n, c.queries)
			}
			if c.queries > 0 && f.last(f.types, neSearchGet) != "1006" {
				t.Error("反查应该使用网易云的歌词搜索")
			}
		})
	}
}
