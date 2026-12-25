//go:build !no_store

// Package store 提供全端统一的 muziko.json 用户数据存储与契约维护。
package store

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"maps"
	"math"
	"net/url"
	"os"
	"path/filepath"
	"slices"
	"sort"
	"strings"
	"sync"
	"time"
)

const (
	MaxPlaylists, MaxPlaylistItems, MaxHistory = 50, 500, 100
	MaxProgress, MaxQueue, MaxSearchHistory    = 200, 500, 8
	debounceDelay                              = 300 * time.Millisecond
	lazyDebounceDelay                          = 20 * time.Second
)

var builtinPlaylists = [][2]string{{"fav", "音乐收藏"}, {"podcast", "播客收藏"}, {"radio", "电台收藏"}}

func isBuiltin(id string) bool { return id == "fav" || id == "podcast" || id == "radio" }

func isVolatileKey(k string) bool { return k == "volume" || k == "tab" || k == "mine_tab" }

type Track map[string]any

type Playlist struct {
	ID        string  `json:"id"`
	Name      string  `json:"name"`
	UpdatedAt int64   `json:"updatedAt"`
	Items     []Track `json:"items"`
}

type ProgressEntry struct {
	Position  float64 `json:"position"`
	Duration  float64 `json:"duration"`
	Played    bool    `json:"played,omitempty"`
	UpdatedAt int64   `json:"updatedAt"`
}

type QueueData struct {
	Queue []Track `json:"queue"`
	Index int     `json:"index"`
	Time  float64 `json:"time"`
}

// Store 管理扁平 muziko.json 的常驻强类型内存镜像、业务契约与原子落盘（保留未知顶层键）。
type Store struct {
	path       string
	mu         sync.Mutex
	diskMu     sync.Mutex
	playlists  []Playlist
	history    []Track
	progress   map[string]ProgressEntry
	queue      *QueueData
	extra      map[string]json.RawMessage
	loaded     bool
	dirty      bool
	urgent     bool
	gen        uint64
	writtenGen uint64
	timer      *time.Timer
	plSeq      int64
}

func New(path string) *Store { return &Store{path: path} }

func (s *Store) Get() map[string]any {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.loadLocked()
	return s.snapshotMapLocked()
}

func (s *Store) Counts() (fav, pl, hist int) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.loadLocked()
	for _, p := range s.playlists {
		if p.ID == "fav" { fav = len(p.Items) } else if !isBuiltin(p.ID) { pl++ }
	}
	return fav, pl, len(s.history)
}

func (s *Store) Set(kv map[string]any) error {
	if len(kv) == 0 {
		return nil
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	s.loadLocked()
	changed, urgent := false, false
	for k, v := range kv {
		if k == "" {
			continue
		}
		var ok bool
		if v == nil {
			ok = s.deleteFieldLocked(k)
		} else if b, err := json.Marshal(v); err == nil {
			ok = s.applyRawFieldLocked(k, b)
		}
		if ok {
			changed = true
			if !isVolatileKey(k) {
				urgent = true
			}
		}
	}
	if changed {
		s.scheduleFlushLocked(urgent)
	}
	return nil
}

func (s *Store) Mutate(action string, args map[string]any) (map[string]any, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.loadLocked()
	now := time.Now().Unix()

	var res map[string]any
	changed, urgent := true, true
	switch action {
	case "toggle_fav":
		item := cleanTrack(asTrack(args["item"]))
		if item == nil {
			return nil, errors.New("缺少曲目数据")
		}
		plID := asStr(args["playlistId"])
		if plID == "" {
			switch asStr(item["kind"]) {
			case "radio":
				return nil, errors.New("电台请使用频道收藏")
			case "podcast":
				plID = "podcast"
			default:
				plID = "fav"
			}
		}
		added := toggleTrack(s.playlists, plID, item, now, false)
		res = map[string]any{"added": added, "playlists": clonePlaylists(s.playlists)}

	case "record_hist":
		item := cleanTrack(asTrack(args["item"]))
		if item == nil {
			return nil, errors.New("缺少曲目数据")
		}
		urgent = false
		k, u := trackKeyURL(item)
		if len(s.history) > 0 && sameTrack(s.history[0], k, u) &&
			asStr(s.history[0]["pic"]) == asStr(item["pic"]) &&
			asStr(s.history[0]["title"]) == asStr(item["title"]) {
			changed = false
		} else {
			next := append(make([]Track, 0, min(len(s.history)+1, MaxHistory)), item)
			for _, it := range s.history {
				if !sameTrack(it, k, u) && len(next) < MaxHistory {
					next = append(next, it)
				}
			}
			s.history = next
		}
		res = map[string]any{"history": slices.Clone(s.history)}

	case "save_progress":
		key := trimStr(args["key"])
		if key == "" {
			return nil, errors.New("缺少进度键")
		}
		urgent = false
		pos, dur := cleanNonNeg(asFloat(args["position"])), cleanNonNeg(asFloat(args["duration"]))
		isPod := strings.HasPrefix(key, "podcast:")
		prev, existed := s.progress[key]
		if dur > 0 && (pos/dur >= 0.97 || dur-pos <= 3 || (!isPod && dur-pos <= 5)) {
			if isPod {
				if existed && prev.Played && prev.Position == 0 && math.Abs(prev.Duration-dur) < 1 {
					changed = false
				} else {
					s.progress[key] = ProgressEntry{Position: 0, Duration: dur, Played: true, UpdatedAt: now}
				}
			} else if existed {
				delete(s.progress, key)
			} else {
				changed = false
			}
		} else if existed && !prev.Played && math.Abs(prev.Position-pos) < 2 && math.Abs(prev.Duration-dur) < 1 {
			changed = false
		} else {
			s.progress[key] = ProgressEntry{Position: pos, Duration: dur, UpdatedAt: now}
		}
		if changed {
			s.progress = capProgress(s.progress)
		}
		res = map[string]any{"progress": maps.Clone(s.progress)}

	case "save_queue":
		urgent = false
		tracks, idx := truncateQueueCentered(cleanTracks(asTracks(args["queue"])), int(asFloat(args["index"])))
		q := QueueData{Queue: tracks, Index: idx, Time: cleanNonNeg(asFloat(args["time"]))}
		if s.queue != nil && sameQueue(*s.queue, q) {
			changed = false
		} else {
			s.queue = &q
		}
		res = map[string]any{"queue": q}

	case "create_playlist":
		name, id := trimStr(args["name"]), trimStr(args["id"])
		if name == "" {
			return nil, errors.New("歌单名称不能为空")
		}
		if hasPlaylistName(s.playlists, name, "") {
			return nil, errors.New("已存在同名歌单")
		}
		if id == "" || isBuiltin(id) {
			s.plSeq++
			id = fmt.Sprintf("pl_%d_%d", time.Now().UnixMilli(), s.plSeq)
		}
		pl := Playlist{ID: id, Name: name, UpdatedAt: now, Items: []Track{}}
		s.playlists = capPlaylists(append(s.playlists, pl))
		res = map[string]any{"playlist": pl, "playlists": clonePlaylists(s.playlists)}

	case "rename_playlist":
		id, name := trimStr(args["id"]), trimStr(args["name"])
		if id == "" || isBuiltin(id) || name == "" {
			return nil, errors.New("无法重命名该歌单")
		}
		if hasPlaylistName(s.playlists, name, id) {
			return nil, errors.New("已存在同名歌单")
		}
		changed = false
		if pl := findPlaylist(s.playlists, id); pl != nil && pl.Name != name {
			pl.Name, pl.UpdatedAt, changed = name, now, true
		}
		res = map[string]any{"playlists": clonePlaylists(s.playlists)}

	case "move_playlist":
		id := trimStr(args["id"])
		if id == "" || isBuiltin(id) {
			return nil, errors.New("无法移动该歌单")
		}
		var pos []int
		from := -1
		for i, p := range s.playlists {
			if !isBuiltin(p.ID) {
				if p.ID == id {
					from = len(pos)
				}
				pos = append(pos, i)
			}
		}
		changed = false
		if to := max(0, min(int(asFloat(args["index"])), len(pos)-1)); from >= 0 && len(pos) > 1 && to != from {
			moved := s.playlists[pos[from]]
			step := 1
			if to < from {
				step = -1
			}
			for k := from; k != to; k += step {
				s.playlists[pos[k]] = s.playlists[pos[k+step]]
			}
			s.playlists[pos[to]] = moved
			changed = true
		}
		res = map[string]any{"playlists": clonePlaylists(s.playlists)}

	case "delete_playlist":
		id := trimStr(args["id"])
		if id == "" || isBuiltin(id) {
			return nil, errors.New("内置歌单不可删除")
		}
		before := len(s.playlists)
		s.playlists = ensureBuiltins(slices.DeleteFunc(s.playlists, func(p Playlist) bool { return p.ID == id }))
		changed = len(s.playlists) != before
		res = map[string]any{"playlists": clonePlaylists(s.playlists)}

	case "add_to_playlist":
		id := trimStr(args["id"])
		if id == "" {
			return nil, errors.New("缺少歌单 ID")
		}
		incoming := cleanTracks(asTracks(args["items"]))
		if single := cleanTrack(asTrack(args["item"])); single != nil {
			incoming = append([]Track{single}, incoming...)
		}
		if len(incoming) == 0 {
			return nil, errors.New("缺少曲目数据")
		}
		added := false
		if pl := findPlaylist(s.playlists, id); pl != nil {
			for j := len(incoming) - 1; j >= 0; j-- {
				k, u := trackKeyURL(incoming[j])
				if !slices.ContainsFunc(pl.Items, func(e Track) bool { return sameTrack(e, k, u) }) {
					pl.Items = append([]Track{incoming[j]}, pl.Items...)
					added = true
				}
			}
			if added {
				pl.Items, pl.UpdatedAt = trimSlice(pl.Items, MaxPlaylistItems), now
			}
		}
		changed = added
		res = map[string]any{"added": added, "playlists": clonePlaylists(s.playlists)}

	case "remove_from_playlist":
		id, key, u := trimStr(args["id"]), trimStr(args["key"]), portableURL(asStr(args["url"]))
		if id == "" || (key == "" && u == "") {
			return nil, errors.New("缺少歌单或曲目标识")
		}
		removed := false
		if pl := findPlaylist(s.playlists, id); pl != nil {
			before := len(pl.Items)
			pl.Items = slices.DeleteFunc(pl.Items, func(it Track) bool { return sameTrack(it, key, u) })
			if removed = len(pl.Items) != before; removed {
				pl.UpdatedAt = now
			}
		}
		changed = removed
		res = map[string]any{"removed": removed, "playlists": clonePlaylists(s.playlists)}

	case "toggle_podcast_sub":
		item := asTrack(args["item"])
		if item == nil {
			item = Track(args)
		}
		u := portableURL(asStr(item["url"]))
		if u == "" {
			return nil, errors.New("缺少播客地址")
		}
		entry := Track{
			"key":   "podcast_feed:" + u,
			"kind":  "podcast_feed",
			"title": firstNonEmpty(asStr(item["title"]), asStr(item["name"]), u),
			"rid":   firstNonEmpty(asStr(item["rid"]), asStr(item["id"]), u),
			"url":   u,
		}
		if pic := portableURL(asStr(item["pic"])); pic != "" {
			entry["pic"] = pic
		}
		if cat := trimStr(item["category"]); cat != "" {
			entry["category"] = cat
		}
		sub := toggleTrack(s.playlists, "podcast", entry, now, true)
		res = map[string]any{"subscribed": sub, "playlists": clonePlaylists(s.playlists)}

	case "toggle_radio_sub":
		item := cleanTrack(asTrack(args["item"]))
		if item == nil {
			return nil, errors.New("缺少电台数据")
		}
		sub := toggleTrack(s.playlists, "radio", item, now, false)
		res = map[string]any{"subscribed": sub, "playlists": clonePlaylists(s.playlists)}

	case "record_search":
		key, q := firstNonEmpty(asStr(args["key"]), "search_hist"), trimStr(args["query"])
		var cur []string
		if raw, ok := s.extra[key]; ok {
			_ = json.Unmarshal(raw, &cur)
		}
		if q == "" {
			return map[string]any{"list": cur}, nil
		}
		next := []string{q}
		for _, v := range cur {
			if v != "" && v != q && len(next) < MaxSearchHistory {
				next = append(next, v)
			}
		}
		if slices.Equal(cur, next) {
			changed = false
		} else if b, err := json.Marshal(next); err == nil {
			s.extra[key] = b
		}
		res = map[string]any{"list": next}

	case "clear_search":
		k := firstNonEmpty(asStr(args["key"]), "search_hist")
		if _, ok := s.extra[k]; ok {
			delete(s.extra, k)
		} else {
			changed = false
		}
		res = map[string]any{"list": []string{}}

	case "clear_all":
		s.hydrateFromRawLocked(nil)
		s.dirty = true
		if err := s.flushLocked(); err != nil {
			return nil, err
		}
		return map[string]any{"ok": true, "root": s.snapshotMapLocked()}, nil

	default:
		return nil, fmt.Errorf("未知存储操作: %s", action)
	}

	if changed {
		s.scheduleFlushLocked(urgent)
	}
	return res, nil
}

func (s *Store) Export() (string, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.loadLocked()
	b, err := json.MarshalIndent(s.snapshotMapLocked(), "", "  ")
	return string(b), err
}

func (s *Store) Import(raw string) (map[string]any, error) {
	var incoming map[string]json.RawMessage
	if err := json.Unmarshal(bytes.TrimPrefix([]byte(raw), []byte{0xEF, 0xBB, 0xBF}), &incoming); err != nil || incoming == nil {
		return nil, errors.New("无效的 JSON 对象")
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	s.loadLocked()
	prevPls, prevHist, prevProg, prevQ, prevExtra, prevDirty := s.playlists, s.history, s.progress, s.queue, s.extra, s.dirty
	s.hydrateFromRawLocked(incoming)
	s.dirty = true
	if err := s.flushLocked(); err != nil {
		s.playlists, s.history, s.progress, s.queue, s.extra, s.dirty = prevPls, prevHist, prevProg, prevQ, prevExtra, prevDirty
		return nil, err
	}
	qLen := 0
	if s.queue != nil {
		qLen = len(s.queue.Queue)
	}
	return map[string]any{
		"ok": true, "root": s.snapshotMapLocked(),
		"stats": map[string]int{"playlists": len(s.playlists), "history": len(s.history), "progress": len(s.progress), "queue": qLen},
	}, nil
}

func (s *Store) Flush() error {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.loadLocked()
	return s.flushLocked()
}

func (s *Store) Close() error {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.flushLocked()
}

func (s *Store) loadLocked() {
	if s.loaded {
		return
	}
	s.loaded = true
	var obj map[string]json.RawMessage
	if s.path != "" {
		if b, err := os.ReadFile(s.path); err == nil {
			b = bytes.TrimPrefix(b, []byte{0xEF, 0xBB, 0xBF})
			if len(bytes.TrimSpace(b)) > 0 && json.Unmarshal(b, &obj) != nil {
				_ = os.Rename(s.path, fmt.Sprintf("%s.corrupt.%d.bak", s.path, time.Now().Unix()))
			}
		}
	}
	s.hydrateFromRawLocked(obj)
}

func (s *Store) hydrateFromRawLocked(obj map[string]json.RawMessage) {
	s.playlists, s.history, s.progress, s.queue, s.extra = ensureBuiltins(nil), nil, map[string]ProgressEntry{}, nil, map[string]json.RawMessage{}
	for k, v := range obj {
		s.applyRawFieldLocked(k, v)
	}
}

func (s *Store) applyRawFieldLocked(k string, v json.RawMessage) bool {
	switch k {
	case "":
		return false
	case "playlists":
		var pls []Playlist
		if json.Unmarshal(v, &pls) == nil {
			pls = ensureBuiltins(pls)
			for i := range pls {
				pls[i].Items = trimSlice(cleanTracks(pls[i].Items), MaxPlaylistItems)
			}
			s.playlists = capPlaylists(pls)
			return true
		}
	case "history":
		var hist []Track
		if json.Unmarshal(v, &hist) == nil {
			s.history = trimSlice(cleanTracks(hist), MaxHistory)
			return true
		}
	case "progress":
		var pm map[string]ProgressEntry
		if json.Unmarshal(v, &pm) == nil && pm != nil {
			s.progress = capProgress(pm)
			return true
		}
	case "queue":
		var q QueueData
		if json.Unmarshal(v, &q) == nil {
			q.Queue, q.Index = truncateQueueCentered(cleanTracks(q.Queue), q.Index)
			q.Time = cleanNonNeg(q.Time)
			if s.queue != nil && sameQueue(*s.queue, q) {
				return false
			}
			s.queue = &q
			return true
		}
	case "search_hist", "podcast_hist", "radio_hist":
		var list []string
		if json.Unmarshal(v, &list) == nil {
			if b, err := json.Marshal(trimSlice(list, MaxSearchHistory)); err == nil {
				if prev, ok := s.extra[k]; ok && bytes.Equal(prev, b) {
					return false
				}
				s.extra[k] = b
				return true
			}
		}
	case "ignoredUpdateVersion", "autoCheckUpdate":
		var b []byte
		if k == "ignoredUpdateVersion" {
			var ver string
			if json.Unmarshal(v, &ver) != nil {
				return false
			}
			b, _ = json.Marshal(strings.TrimSpace(ver))
		} else {
			var enabled bool
			if json.Unmarshal(v, &enabled) != nil {
				return false
			}
			b, _ = json.Marshal(enabled)
		}
		if prev, ok := s.extra[k]; ok && bytes.Equal(prev, b) {
			return false
		}
		s.extra[k] = b
		return true
	default:
		if prev, ok := s.extra[k]; ok && bytes.Equal(prev, v) {
			return false
		}
		s.extra[k] = v
		return true
	}
	return false
}

func (s *Store) deleteFieldLocked(k string) bool {
	switch k {
	case "playlists":
		s.playlists = ensureBuiltins(nil)
		return true
	case "history":
		if len(s.history) == 0 {
			return false
		}
		s.history = nil
		return true
	case "progress":
		if len(s.progress) == 0 {
			return false
		}
		s.progress = map[string]ProgressEntry{}
		return true
	case "queue":
		if s.queue == nil {
			return false
		}
		s.queue = nil
		return true
	default:
		if _, ok := s.extra[k]; !ok {
			return false
		}
		delete(s.extra, k)
		return true
	}
}

func (s *Store) snapshotMapLocked() map[string]any {
	out := make(map[string]any, len(s.extra)+4)
	for k, v := range s.extra {
		out[k] = v
	}
	out["playlists"] = clonePlaylists(s.playlists)
	if len(s.history) > 0 {
		out["history"] = slices.Clone(s.history)
	}
	if len(s.progress) > 0 {
		out["progress"] = maps.Clone(s.progress)
	}
	if s.queue != nil {
		out["queue"] = QueueData{Queue: slices.Clone(s.queue.Queue), Index: s.queue.Index, Time: s.queue.Time}
	}
	return out
}

func (s *Store) marshalLocked() ([]byte, error) {
	return json.Marshal(s.snapshotMapLocked())
}

func (s *Store) scheduleFlushLocked(urgent bool) {
	s.gen++
	s.dirty = true
	if urgent {
		s.urgent = true
	}
	if s.path == "" {
		return
	}
	if s.timer != nil {
		if !urgent {
			return
		}
		s.timer.Stop()
	}
	delay := lazyDebounceDelay
	if s.urgent {
		delay = debounceDelay
	}
	var self *time.Timer
	self = time.AfterFunc(delay, func() {
		s.mu.Lock()
		if s.timer != self {
			s.mu.Unlock()
			return
		}
		s.timer = nil
		if !s.dirty {
			s.mu.Unlock()
			return
		}
		gen, syncFile := s.gen, s.urgent
		data, err := s.marshalLocked()
		s.mu.Unlock()
		if err != nil {
			return
		}
		if err := s.writeVersioned(gen, data, syncFile); err == nil {
			s.mu.Lock()
			if s.gen == gen {
				s.dirty = false
				s.urgent = false
			}
			s.mu.Unlock()
		}
	})
	s.timer = self
}

func (s *Store) flushLocked() error {
	if s.timer != nil {
		s.timer.Stop()
		s.timer = nil
	}
	if !s.dirty {
		return nil
	}
	if s.path == "" {
		s.dirty = false
		s.urgent = false
		return nil
	}
	s.gen++
	gen := s.gen
	data, err := s.marshalLocked()
	if err != nil {
		return err
	}
	if err := s.writeVersioned(gen, data, true); err != nil {
		return err
	}
	s.dirty = false
	s.urgent = false
	return nil
}

func (s *Store) writeVersioned(gen uint64, data []byte, syncFile ...bool) error {
	s.diskMu.Lock()
	defer s.diskMu.Unlock()
	if gen <= s.writtenGen {
		return nil
	}
	doSync := len(syncFile) == 0 || syncFile[0]
	if err := s.writeAtomicLocked(data, doSync); err != nil {
		return err
	}
	s.writtenGen = gen
	return nil
}

func (s *Store) writeAtomicLocked(data []byte, syncFile bool) error {
	dir := filepath.Dir(s.path)
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return err
	}
	tmp, err := os.CreateTemp(dir, ".muziko-*.tmp")
	if err != nil {
		return err
	}
	tmpPath := tmp.Name()
	_ = tmp.Chmod(0o600)
	if _, err = tmp.Write(data); err == nil && syncFile {
		err = tmp.Sync()
	}
	if cerr := tmp.Close(); err == nil {
		err = cerr
	}
	if err == nil {
		err = os.Rename(tmpPath, s.path)
	}
	if err != nil {
		_ = os.Remove(tmpPath)
	}
	return err
}

func sameQueue(a, b QueueData) bool {
	if a.Index != b.Index || len(a.Queue) != len(b.Queue) || math.Abs(a.Time-b.Time) >= 2 {
		return false
	}
	for i := range a.Queue {
		ak, au := trackKeyURL(a.Queue[i])
		if !sameTrack(b.Queue[i], ak, au) || asStr(a.Queue[i]["pic"]) != asStr(b.Queue[i]["pic"]) {
			return false
		}
	}
	return true
}

func clonePlaylists(src []Playlist) []Playlist {
	out := slices.Clone(src)
	for i := range out {
		out[i].Items = slices.Clone(out[i].Items)
	}
	return out
}

func findPlaylist(pls []Playlist, id string) *Playlist {
	for i := range pls {
		if pls[i].ID == id {
			return &pls[i]
		}
	}
	return nil
}

func hasPlaylistName(pls []Playlist, name, excludeID string) bool {
	for _, p := range pls {
		if !isBuiltin(p.ID) && p.ID != excludeID && strings.EqualFold(strings.TrimSpace(p.Name), name) {
			return true
		}
	}
	return false
}

func ensureBuiltins(list []Playlist) []Playlist {
	out, seen := make([]Playlist, 0, max(len(list), len(builtinPlaylists))), make(map[string]bool, len(list))
	for _, pl := range list {
		if pl.ID == "" || pl.Name == "" || seen[pl.ID] {
			continue
		}
		seen[pl.ID] = true
		if pl.Items == nil {
			pl.Items = []Track{}
		}
		out = append(out, pl)
	}
	for _, b := range builtinPlaylists {
		if !seen[b[0]] {
			out = append(out, Playlist{ID: b[0], Name: b[1], Items: []Track{}})
		}
	}
	return capPlaylists(out)
}

func capPlaylists(list []Playlist) []Playlist {
	if len(list) <= MaxPlaylists {
		return list
	}
	var builtins, custom []Playlist
	for _, pl := range list {
		if isBuiltin(pl.ID) {
			builtins = append(builtins, pl)
		} else {
			custom = append(custom, pl)
		}
	}
	return append(builtins, trimSlice(custom, max(0, MaxPlaylists-len(builtins)))...)
}

func toggleTrack(pls []Playlist, plID string, item Track, now int64, byURLOnly bool) bool {
	pl := findPlaylist(pls, plID)
	if pl == nil {
		return false
	}
	k, u := trackKeyURL(item)
	before := len(pl.Items)
	pl.Items = slices.DeleteFunc(pl.Items, func(it Track) bool {
		if byURLOnly {
			return portableURL(asStr(it["url"])) == u
		}
		return sameTrack(it, k, u)
	})
	added := len(pl.Items) == before
	if added {
		pl.Items = trimSlice(append([]Track{item}, pl.Items...), MaxPlaylistItems)
	}
	pl.UpdatedAt = now
	return added
}

func truncateQueueCentered(tracks []Track, idx int) ([]Track, int) {
	if len(tracks) == 0 {
		return []Track{}, -1
	}
	if len(tracks) > MaxQueue {
		start := max(0, min(idx-MaxQueue/2, len(tracks)-MaxQueue))
		tracks, idx = tracks[start:start+MaxQueue], idx-start
	}
	return tracks, min(max(0, idx), len(tracks)-1)
}

func capProgress(pm map[string]ProgressEntry) map[string]ProgressEntry {
	if len(pm) <= MaxProgress {
		return pm
	}
	keys := make([]string, 0, len(pm))
	for k := range pm {
		keys = append(keys, k)
	}
	sort.Slice(keys, func(i, j int) bool { return pm[keys[i]].UpdatedAt > pm[keys[j]].UpdatedAt })
	out := make(map[string]ProgressEntry, MaxProgress)
	for _, k := range keys[:MaxProgress] {
		out[k] = pm[k]
	}
	return out
}

func cleanTrack(m Track) Track {
	if m == nil {
		return nil
	}
	cp := maps.Clone(m)
	for _, f := range []string{"url", "pic"} {
		if u := portableURL(asStr(cp[f])); u != "" {
			cp[f] = u
		}
	}
	if trimStr(cp["key"]) == "" {
		if u := asStr(cp["url"]); u != "" {
			cp["key"] = u
		} else {
			return nil
		}
	}
	return cp
}

func cleanTracks(list []Track) []Track {
	out := make([]Track, 0, len(list))
	for _, it := range list {
		if c := cleanTrack(it); c != nil {
			out = append(out, c)
		}
	}
	return out
}

func portableURL(raw string) string {
	if raw == "" || strings.HasPrefix(raw, "/") {
		return raw
	}
	u, err := url.Parse(raw)
	if err != nil || u.Scheme == "" || u.Host == "" {
		return raw
	}
	for _, p := range []string{"/lib/", "/net/", "/pic"} {
		if strings.HasPrefix(u.Path, p) {
			if u.RawQuery != "" {
				return u.Path + "?" + u.RawQuery
			}
			return u.Path
		}
	}
	return raw
}

func trimSlice[T any](s []T, n int) []T {
	if len(s) > n {
		return s[:n]
	}
	return s
}

func trackKeyURL(m Track) (string, string) { return trimStr(m["key"]), portableURL(asStr(m["url"])) }

func sameTrack(m Track, key, u string) bool {
	mk, mu := trackKeyURL(m)
	return (key != "" && mk == key) || (u != "" && mu == u)
}

func asTrack(v any) Track {
	switch m := v.(type) {
	case map[string]any:
		return Track(m)
	case Track:
		return m
	}
	return nil
}

func asTracks(v any) []Track {
	if s, ok := v.([]Track); ok {
		return s
	}
	arr, _ := v.([]any)
	out := make([]Track, 0, len(arr))
	for _, e := range arr {
		if t := asTrack(e); t != nil {
			out = append(out, t)
		}
	}
	return out
}

func asStr(v any) string   { s, _ := v.(string); return s }
func trimStr(v any) string { return strings.TrimSpace(asStr(v)) }

func asFloat(v any) float64 {
	switch n := v.(type) {
	case float64:
		return n
	case int:
		return float64(n)
	case int64:
		return float64(n)
	}
	return 0
}

func cleanNonNeg(v float64) float64 {
	if math.IsNaN(v) || math.IsInf(v, 0) || v < 0 {
		return 0
	}
	return v
}

func firstNonEmpty(vals ...string) string {
	for _, v := range vals {
		if v = strings.TrimSpace(v); v != "" {
			return v
		}
	}
	return ""
}
