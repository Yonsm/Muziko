//go:build !no_store

package store

import (
	"bytes"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
)

func TestStoreLoadUTF8BOM(t *testing.T) {
	dir := t.TempDir()
	p := filepath.Join(dir, "muziko.json")
	raw := append([]byte{0xEF, 0xBB, 0xBF}, []byte(`{"theme":"obsidian"}`)...)
	if err := os.WriteFile(p, raw, 0o600); err != nil {
		t.Fatalf("write bom json: %v", err)
	}
	st := New(p)
	if rawTheme, ok := st.Get()["theme"].(json.RawMessage); !ok || string(rawTheme) != `"obsidian"` {
		t.Fatalf("expected theme obsidian, got %#v", st.Get()["theme"])
	}
	if matches, _ := filepath.Glob(p + ".corrupt.*.bak"); len(matches) != 0 {
		t.Fatalf("unexpected corrupt backup: %v", matches)
	}
}

func TestStoreInvariants(t *testing.T) {
	dir := t.TempDir()
	st := New(filepath.Join(dir, "muziko.json"))

	// 1. 内置歌单满 50 保护
	for i := 0; i < 60; i++ {
		if _, err := st.Mutate("create_playlist", map[string]any{"name": fmt.Sprintf("歌单%d", i)}); err != nil {
			t.Fatalf("create_playlist %d: %v", i, err)
		}
	}
	pls := st.Get()["playlists"].([]Playlist)
	if len(pls) != MaxPlaylists {
		t.Fatalf("expected %d playlists, got %d", MaxPlaylists, len(pls))
	}
	for _, id := range []string{"fav", "podcast", "radio"} {
		if findPlaylist(pls, id) == nil {
			t.Fatalf("builtin playlist %s was evicted", id)
		}
	}

	// 2. 500 队列居中截断
	bigQueue := make([]any, 700)
	for i := range bigQueue {
		bigQueue[i] = map[string]any{"key": fmt.Sprintf("k%d", i), "title": fmt.Sprintf("T%d", i), "url": fmt.Sprintf("/m/%d.mp3", i)}
	}
	qRes, err := st.Mutate("save_queue", map[string]any{"queue": bigQueue, "index": 400, "time": 12.5})
	if err != nil {
		t.Fatalf("save_queue: %v", err)
	}
	q := qRes["queue"].(QueueData)
	if len(q.Queue) != MaxQueue || asStr(q.Queue[q.Index]["key"]) != "k400" {
		t.Fatalf("unexpected queue len=%d cur=%v", len(q.Queue), q.Queue[q.Index]["key"])
	}

	// 3. 历史 100 淘汰与去重
	for i := 0; i < 120; i++ {
		_, _ = st.Mutate("record_hist", map[string]any{
			"item": map[string]any{"key": fmt.Sprintf("h%d", i), "title": "song", "url": fmt.Sprintf("/m/h%d.mp3", i)},
		})
	}
	if got := len(st.Get()["history"].([]Track)); got != MaxHistory {
		t.Fatalf("expected %d history items, got %d", MaxHistory, got)
	}

	// 4. 进度 200 淘汰 + 播客已听标记保留（played=true 且 position=0）+ 普通曲目播完删除
	for i := 0; i < 210; i++ {
		_, _ = st.Mutate("save_progress", map[string]any{"key": fmt.Sprintf("track:%d", i), "position": 30.0, "duration": 200.0})
	}
	if got := len(st.Get()["progress"].(map[string]ProgressEntry)); got != MaxProgress {
		t.Fatalf("expected %d progress entries, got %d", MaxProgress, got)
	}
	_, _ = st.Mutate("save_progress", map[string]any{"key": "track:209", "position": 198.0, "duration": 200.0})
	if _, ok := st.Get()["progress"].(map[string]ProgressEntry)["track:209"]; ok {
		t.Fatalf("finished normal track progress should be deleted")
	}
	_, _ = st.Mutate("save_progress", map[string]any{"key": "podcast:ep1", "position": 99.0, "duration": 100.0})
	podEntry := st.Get()["progress"].(map[string]ProgressEntry)["podcast:ep1"]
	if !podEntry.Played || podEntry.Position != 0 || podEntry.Duration != 100.0 {
		t.Fatalf("finished podcast should keep played=true, position=0, duration=100, got %+v", podEntry)
	}

	// 5. Get() JSON 序列化闭环 + 未知顶层键保留 + 导入导出
	_ = st.Set(map[string]any{"custom_key": "keep_me"})
	wire, err := json.Marshal(st.Get())
	if err != nil {
		t.Fatalf("json.Marshal(Get()): %v", err)
	}
	var decoded map[string]any
	if err := json.Unmarshal(wire, &decoded); err != nil {
		t.Fatalf("json.Unmarshal(wire): %v", err)
	}
	if decoded["custom_key"] != "keep_me" {
		t.Fatalf("wire custom_key lost: %#v", decoded["custom_key"])
	}
	exported, err := st.Export()
	if err != nil {
		t.Fatalf("export: %v", err)
	}
	st2 := New(filepath.Join(dir, "imported.json"))
	if _, err := st2.Import(exported); err != nil {
		t.Fatalf("import: %v", err)
	}
	if _, err := st2.Import("{bad json"); err == nil {
		t.Fatalf("invalid JSON import must fail")
	}
	if st2.Get()["custom_key"] == nil {
		t.Fatalf("invalid import must preserve existing state")
	}

	// 6. 并发读写安全
	var wg sync.WaitGroup
	for i := 0; i < 16; i++ {
		wg.Add(1)
		go func(n int) {
			defer wg.Done()
			_ = st2.Set(map[string]any{"theme": "obsidian", "volume": float64(n) / 20.0})
			_, _ = st2.Mutate("record_search", map[string]any{"key": "search_hist", "query": fmt.Sprintf("q%d", n)})
			_, _ = json.Marshal(st2.Get())
		}(i)
	}
	wg.Wait()
	if err := st2.Close(); err != nil {
		t.Fatalf("close: %v", err)
	}
}

func TestStoreMutateActionsAndPersistence(t *testing.T) {
	path := filepath.Join(t.TempDir(), "muziko.json")
	st := New(path)

	// toggle_fav
	track := map[string]any{"key": "demo:1", "title": "Song", "url": "http://muziko.local:8100/lib/1.mp3"}
	r, err := st.Mutate("toggle_fav", map[string]any{"item": track})
	if err != nil || r["added"] != true {
		t.Fatalf("toggle_fav add: %v %#v", err, r)
	}
	fav := findPlaylist(st.Get()["playlists"].([]Playlist), "fav")
	if len(fav.Items) != 1 || asStr(fav.Items[0]["url"]) != "/lib/1.mp3" {
		t.Fatalf("portableURL normalization failed: %#v", fav.Items)
	}
	r, _ = st.Mutate("toggle_fav", map[string]any{"item": track})
	if r["added"] != false {
		t.Fatalf("toggle_fav remove failed")
	}

	// create / rename / add_to_playlist / remove_from_playlist / delete_playlist
	cr, err := st.Mutate("create_playlist", map[string]any{"id": "my_pl", "name": "旧名"})
	if err != nil || cr["playlist"].(Playlist).ID != "my_pl" {
		t.Fatalf("create_playlist: %v", err)
	}
	if _, err := st.Mutate("rename_playlist", map[string]any{"id": "my_pl", "name": "新名"}); err != nil {
		t.Fatalf("rename_playlist: %v", err)
	}
	if findPlaylist(st.Get()["playlists"].([]Playlist), "my_pl").Name != "新名" {
		t.Fatalf("rename did not apply")
	}
	if _, err := st.Mutate("rename_playlist", map[string]any{"id": "fav", "name": "禁改"}); err == nil {
		t.Fatalf("builtin rename must fail")
	}
	if ar, err := st.Mutate("add_to_playlist", map[string]any{"id": "my_pl", "item": track}); err != nil || ar["added"] != true {
		t.Fatalf("add_to_playlist: %v %#v", err, ar)
	}
	if rr, err := st.Mutate("remove_from_playlist", map[string]any{"id": "my_pl", "key": "demo:1"}); err != nil || rr["removed"] != true {
		t.Fatalf("remove_from_playlist: %v %#v", err, rr)
	}
	if _, err := st.Mutate("delete_playlist", map[string]any{"id": "fav"}); err == nil {
		t.Fatalf("builtin delete must fail")
	}
	if _, err := st.Mutate("delete_playlist", map[string]any{"id": "my_pl"}); err != nil {
		t.Fatalf("delete_playlist: %v", err)
	}
	if findPlaylist(st.Get()["playlists"].([]Playlist), "my_pl") != nil {
		t.Fatalf("deleted playlist still present")
	}

	// move_playlist：仅调整自定义歌单顺序、保持内置槽位不变、越界钳位、拒绝内置 ID
	for _, id := range []string{"p1", "p2", "p3"} {
		if _, err := st.Mutate("create_playlist", map[string]any{"id": id, "name": id}); err != nil {
			t.Fatalf("create %s: %v", id, err)
		}
	}
	if _, err := st.Mutate("move_playlist", map[string]any{"id": "fav", "index": 0}); err == nil {
		t.Fatalf("builtin move must fail")
	}
	customIDs := func() string {
		var out []string
		for _, p := range st.Get()["playlists"].([]Playlist) {
			if !isBuiltin(p.ID) {
				out = append(out, p.ID)
			}
		}
		return strings.Join(out, ",")
	}
	// 初始顺序为 p1,p2,p3
	_, _ = st.Mutate("move_playlist", map[string]any{"id": "p3", "index": 0})
	if got := customIDs(); got != "p3,p1,p2" {
		t.Fatalf("move to front failed: %s", got)
	}
	_, _ = st.Mutate("move_playlist", map[string]any{"id": "p3", "index": 99})
	if got := customIDs(); got != "p1,p2,p3" {
		t.Fatalf("move clamp right failed: %s", got)
	}
	_ = st.Flush()
	_, _ = st.Mutate("move_playlist", map[string]any{"id": "p3", "index": 2})
	if st.dirty {
		t.Fatalf("no-op move_playlist should not mark dirty")
	}
	for _, id := range []string{"p1", "p2", "p3"} {
		_, _ = st.Mutate("delete_playlist", map[string]any{"id": id})
	}

	// toggle_podcast_sub & toggle_radio_sub
	ps, err := st.Mutate("toggle_podcast_sub", map[string]any{"url": "https://pod.local/feed.xml", "title": "Tech Pod"})
	if err != nil || ps["subscribed"] != true {
		t.Fatalf("toggle_podcast_sub: %v %#v", err, ps)
	}
	rs, err := st.Mutate("toggle_radio_sub", map[string]any{"item": map[string]any{"key": "radio:1", "title": "FM", "url": "/radio/1"}})
	if err != nil || rs["subscribed"] != true {
		t.Fatalf("toggle_radio_sub: %v %#v", err, rs)
	}

	// record_search & clear_search
	for i := 0; i < 10; i++ {
		_, _ = st.Mutate("record_search", map[string]any{"key": "search_hist", "query": fmt.Sprintf("kw%d", i)})
	}
	sr, _ := st.Mutate("record_search", map[string]any{"key": "search_hist", "query": "kw9"})
	if list := sr["list"].([]string); len(list) != MaxSearchHistory || list[0] != "kw9" {
		t.Fatalf("unexpected search_hist: %#v", list)
	}
	if cr, err := st.Mutate("clear_search", map[string]any{"key": "search_hist"}); err != nil || len(cr["list"].([]string)) != 0 {
		t.Fatalf("clear_search failed: %v %#v", err, cr)
	}

	// Set(nil) 删除键 + Flush 落盘 + 重新加载验证
	_ = st.Set(map[string]any{"theme": "paper", "temp": "drop"})
	_ = st.Set(map[string]any{"temp": nil})
	if err := st.Flush(); err != nil {
		t.Fatalf("flush: %v", err)
	}
	reloaded := New(path)
	got := reloaded.Get()
	if _, hasTemp := got["temp"]; hasTemp {
		t.Fatalf("nil Set should delete key")
	}
	if len(findPlaylist(got["playlists"].([]Playlist), "podcast").Items) != 1 {
		t.Fatalf("podcast subscription lost after reload")
	}

	// clear_all & 未知操作
	if _, err := reloaded.Mutate("clear_all", nil); err != nil {
		t.Fatalf("clear_all: %v", err)
	}
	cleared := reloaded.Get()
	if len(findPlaylist(cleared["playlists"].([]Playlist), "podcast").Items) != 0 {
		t.Fatalf("clear_all did not reset playlists")
	}
	if _, ok := cleared["theme"]; ok {
		t.Fatalf("clear_all should also clear preference settings")
	}
	if _, err := reloaded.Mutate("unknown_action", nil); err == nil {
		t.Fatalf("unknown action must fail")
	}
}

func TestUpdatePreferenceFieldsPersistence(t *testing.T) {
	path := filepath.Join(t.TempDir(), "muziko.json")
	st := New(path)

	if err := st.Set(map[string]any{
		"ignoredUpdateVersion": " 1.2.3 ",
		"autoCheckUpdate":      true,
	}); err != nil {
		t.Fatalf("Set update prefs: %v", err)
	}
	// 非法类型不应写入覆盖合法配置
	if err := st.Set(map[string]any{
		"ignoredUpdateVersion": 123,
		"autoCheckUpdate":      "invalid",
	}); err != nil {
		t.Fatalf("Set invalid update prefs: %v", err)
	}
	if err := st.Flush(); err != nil {
		t.Fatalf("Flush: %v", err)
	}

	reloaded := New(path)
	got := reloaded.Get()
	rawVer, ok1 := got["ignoredUpdateVersion"].(json.RawMessage)
	rawAuto, ok2 := got["autoCheckUpdate"].(json.RawMessage)
	if !ok1 || string(rawVer) != `"1.2.3"` || !ok2 || string(rawAuto) != `true` {
		t.Fatalf("unexpected persisted update prefs: ignored=%#v auto=%#v", got["ignoredUpdateVersion"], got["autoCheckUpdate"])
	}

	if err := reloaded.Set(map[string]any{"autoCheckUpdate": false, "ignoredUpdateVersion": nil}); err != nil {
		t.Fatalf("update/delete prefs: %v", err)
	}
	if err := reloaded.Flush(); err != nil {
		t.Fatalf("Flush 2: %v", err)
	}
	reloaded2 := New(path)
	got2 := reloaded2.Get()
	if _, exists := got2["ignoredUpdateVersion"]; exists {
		t.Fatalf("ignoredUpdateVersion should be deleted on nil Set")
	}
	if rawAuto2, ok := got2["autoCheckUpdate"].(json.RawMessage); !ok || string(rawAuto2) != `false` {
		t.Fatalf("autoCheckUpdate should be false, got %#v", got2["autoCheckUpdate"])
	}
	_ = reloaded2.Close()
}

func TestVersionedFlushNeverOverwritesNewer(t *testing.T) {
	path := filepath.Join(t.TempDir(), "muziko.json")
	st := New(path)
	if err := st.Set(map[string]any{"theme": "v1"}); err != nil {
		t.Fatal(err)
	}
	if err := st.Set(map[string]any{"theme": "v2"}); err != nil {
		t.Fatal(err)
	}
	if err := st.Flush(); err != nil {
		t.Fatal(err)
	}
	// 模拟过期的防抖快照携带旧代际写入，必须被丢弃而不覆盖 v2。
	if err := st.writeVersioned(1, []byte(`{"theme":"stale_v1"}`)); err != nil {
		t.Fatal(err)
	}
	reloaded := New(path)
	if raw, ok := reloaded.Get()["theme"].(json.RawMessage); !ok || string(raw) != `"v2"` {
		t.Fatalf("旧代际写入不应覆盖最新状态，期望 \"v2\"，实际 %#v", reloaded.Get()["theme"])
	}
}

func TestStoreDiskWriteReduction(t *testing.T) {
	path := filepath.Join(t.TempDir(), "muziko.json")
	st := New(path)

	if err := st.Flush(); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(path); !os.IsNotExist(err) {
		t.Fatalf("空状态 Flush 不应写盘，stat err=%v", err)
	}

	_ = st.Set(map[string]any{"theme": "obsidian"})
	if err := st.Flush(); err != nil {
		t.Fatal(err)
	}
	genAfterFirst := st.writtenGen
	_ = st.Set(map[string]any{"theme": "obsidian"})
	if st.dirty {
		t.Fatalf("相同值 Set 不应标记 dirty")
	}
	if err := st.Flush(); err != nil {
		t.Fatal(err)
	}
	if st.writtenGen != genAfterFirst {
		t.Fatalf("无变更 Flush 不应增加 writtenGen")
	}

	rawDisk, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	if bytes.Contains(rawDisk, []byte("\n  ")) {
		t.Fatalf("磁盘持久化应为紧凑 JSON，实际含缩进")
	}
	exported, err := st.Export()
	if err != nil || !strings.Contains(exported, "\n  ") {
		t.Fatalf("Export 应保持缩进美化，err=%v", err)
	}

	_, _ = st.Mutate("save_progress", map[string]any{"key": "podcast:1", "position": 30.0, "duration": 600.0})
	if st.urgent {
		t.Fatalf("save_progress 不应标记 urgent")
	}
	if err := st.Flush(); err != nil {
		t.Fatal(err)
	}
	_, _ = st.Mutate("save_progress", map[string]any{"key": "podcast:1", "position": 31.2, "duration": 600.0})
	if st.dirty {
		t.Fatalf("进度位移 <2s 不应标记 dirty")
	}

	histItem := map[string]any{"key": "h:1", "title": "Song", "url": "/lib/1.mp3", "pic": "/pic?file=1.mp3"}
	_, _ = st.Mutate("record_hist", map[string]any{"item": histItem})
	if st.urgent {
		t.Fatalf("record_hist 不应标记 urgent")
	}
	if err := st.Flush(); err != nil {
		t.Fatal(err)
	}
	_, _ = st.Mutate("record_hist", map[string]any{"item": histItem})
	if st.dirty {
		t.Fatalf("队首相同曲目重复 record_hist 不应标记 dirty")
	}

	_, _ = st.Mutate("create_playlist", map[string]any{"id": "p1", "name": "原名"})
	_, _ = st.Mutate("record_search", map[string]any{"key": "search_hist", "query": "周杰伦"})
	if err := st.Flush(); err != nil {
		t.Fatal(err)
	}
	_, _ = st.Mutate("rename_playlist", map[string]any{"id": "p1", "name": "原名"})
	_, _ = st.Mutate("delete_playlist", map[string]any{"id": "missing_pl"})
	_, _ = st.Mutate("record_search", map[string]any{"key": "search_hist", "query": "周杰伦"})
	if st.dirty {
		t.Fatalf("同名重命名、删除不存在歌单或重复队首搜索不应标记 dirty")
	}
	_ = st.Close()
}

func TestPlaylistDuplicateName(t *testing.T) {
	st := New(filepath.Join(t.TempDir(), "muziko.json"))
	if _, err := st.Mutate("create_playlist", map[string]any{"id": "p1", "name": "MyList"}); err != nil {
		t.Fatalf("create p1: %v", err)
	}
	if _, err := st.Mutate("create_playlist", map[string]any{"name": "mylist"}); err == nil {
		t.Fatalf("同名（忽略大小写）创建歌单应报错")
	}
	if _, err := st.Mutate("create_playlist", map[string]any{"id": "p2", "name": "Other"}); err != nil {
		t.Fatalf("create p2: %v", err)
	}
	if _, err := st.Mutate("rename_playlist", map[string]any{"id": "p2", "name": "MyList"}); err == nil {
		t.Fatalf("重命名为已有歌单名应报错")
	}
	if _, err := st.Mutate("rename_playlist", map[string]any{"id": "p1", "name": "MyList"}); err != nil {
		t.Fatalf("重命名为自身原名不应报错: %v", err)
	}
	_ = st.Close()
}
