package main

import (
	"os"
	"path/filepath"
	"testing"
	"time"
)

// withFeaturesFile 建一份临时 features.json 并把它登记给热读器,跑完还原包级状态
// (features / lyricSourcesPath 都是包级的,不还原会串到同一个包里的其它测试)。
func withFeaturesFile(t *testing.T, body string) string {
	t.Helper()
	path := filepath.Join(t.TempDir(), "lyrimuse-features.json")
	if err := os.WriteFile(path, []byte(body), 0o644); err != nil {
		t.Fatalf("写临时 features.json: %v", err)
	}
	startup := features()
	t.Cleanup(func() {
		setFeatures(startup)
		setLyricSourcesPath("")
	})
	setLyricSourcesPath(path)
	return path
}

// rewrite 覆盖同一个路径,并把 mtime 往前推一秒 —— 判据是 mtime 或大小任一变化,长度相同
// 又写得够快时两次 Stat 会拿到同一个 mtime,那不是被测逻辑的问题,是测试自己的时间分辨率。
func rewrite(t *testing.T, path, body string) {
	t.Helper()
	if err := os.WriteFile(path, []byte(body), 0o644); err != nil {
		t.Fatalf("重写 features.json: %v", err)
	}
	future := time.Now().Add(time.Second)
	if err := os.Chtimes(path, future, future); err != nil {
		t.Fatalf("推进 mtime: %v", err)
	}
}

// 「歌词来源」的勾选照常热读进来,但不再起作用(06-engine-integration.md):每一轮都问全部没下架的源。原来这里钉的是
// 「勾上 / 取消勾选不重启就生效」「读不到文件退回启动时那份」「只认 lyrics_sources、不按迁移标记补源」,三条都是关掉源那一套
// 的规矩,随设置一起退役;下面改钉「读得到、读不到、读坏了,结论都是全开」,以及测试用的进程内限定照旧能把一轮限到几个源上。
func TestLyricSourcesFileNoLongerGates(t *testing.T) {
	path := withFeaturesFile(t, `{"lyrics_sources":["netease","qq"]}`)
	if !lyricSourceEnabled("netease") || !lyricSourceEnabled("kugou") || !lyricSourceEnabled("applemusic") {
		t.Fatalf("没列出的源照样开着")
	}
	rewrite(t, path, `{"lyrics_sources":["netease","kugou"]}`)
	if !lyricSourceEnabled("qq") {
		t.Errorf("取消勾选也不关")
	}
	rewrite(t, path, `{这不是 json`)
	if !lyricSourceEnabled("qq") || !lyricSourceEnabled("kugou") {
		t.Errorf("文件坏了退回启动时那份,那一份也是全开")
	}
	if err := os.Remove(path); err != nil {
		t.Fatal(err)
	}
	if !lyricSourceEnabled("lrclib") {
		t.Errorf("文件不在也是全开")
	}
}

func TestLyricSourcesInProcessRestrictionForTests(t *testing.T) {
	startup := features()
	t.Cleanup(func() { setFeatures(startup); setLyricSourcesPath("") })
	setLyricSourcesPath("")
	featuresRef().LyricsSources = map[string]bool{"lrclib": true}
	if !lyricSourceEnabled("lrclib") || lyricSourceEnabled("kugou") {
		t.Errorf("没登记路径时用进程里那份(测试靠它把一轮限到假源上,不连真的歌词服务)")
	}
	if !lyricSourceEnabled(kkboxLocalLyricsSource) || !lyricSourceEnabled(importLyricsSource) {
		t.Errorf("播放器本地歌词、导入的歌词不是联网源,恒开")
	}
}
