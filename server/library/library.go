package library

import (
	"cmp"
	"context"
	"encoding/json"
	"errors"
	"io/fs"
	"maps"
	"os"
	"path"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"sync"
	"time"
)

var unsafeNameChars = regexp.MustCompile(`[\\/:*?"<>|\x00-\x1f]`)

// SafeNameSegment 清洗文件名段中的非法字符并限制长度，供下载落盘与曲库查重共用。
func SafeNameSegment(s string) string {
	s = unsafeNameChars.ReplaceAllString(s, " ")
	s = strings.Join(strings.Fields(s), " ")
	s = strings.Trim(s, ". ")
	if runes := []rune(s); len(runes) > 80 {
		s = strings.TrimSpace(string(runes[:80]))
	}
	return s
}

// 支持的音频文件扩展名集合。
var supportedExts = map[string]bool{
	".mp3":  true,
	".flac": true,
	".m4a":  true,
	".aac":  true,
	".ogg":  true,
	".opus": true,
	".wav":  true,
	".ape":  true,
}

// Track 表示本地曲库中的单条曲目元数据。
type Track struct {
	Key      string `json:"key,omitempty"`
	Title    string `json:"title"`
	Artist   string `json:"artist"`
	Album    string `json:"album"`
	File     string `json:"file"` // 相对音乐根目录的 POSIX 路径（不含 m/）
	Size     int64  `json:"size,omitempty"`
	ModTime  int64  `json:"mtime,omitempty"`
	HasCover bool   `json:"hasCover,omitempty"`
	Pic      string `json:"pic,omitempty"`   // 播放命中跨源封面后的持久化外链
	PicAt    int64  `json:"picAt,omitempty"` // 外链封面写入时间戳（Unix 秒）
}

const picCacheTTL = 30 * 24 * 3600

// CachedPic 返回未过期的外链封面 URL；自带内嵌封面或已过期时返回空。
func (t Track) CachedPic(now int64) string {
	if t.HasCover || t.Pic == "" || (t.PicAt > 0 && now-t.PicAt >= picCacheTTL) {
		return ""
	}
	return t.Pic
}

type diskCache struct {
	Root   string  `json:"root"`
	Tracks []Track `json:"tracks"`
}

// Library 维护本地曲库的内存索引。
type Library struct {
	root        string
	maxItems    int
	cachePath   string
	cacheLoaded bool
	cacheMu     sync.Mutex
	cacheDirty  bool
	cacheTimer  *time.Timer

	ctx       context.Context
	cancel    context.CancelFunc
	active    *scanRun
	mu        sync.RWMutex
	tracks    []Track
	dirs      func() ([]string, map[string]int)
	findIdx   func() map[string]string
	updatedAt time.Time
	scanned   bool
	lastErr   error
}

// SetCachePath 配置索引持久化缓存文件；若匹配当前目录则立即载入快照供冷启动首屏使用。
func (s *Library) SetCachePath(p string) {
	if p == "" {
		return
	}
	s.mu.Lock()
	s.cachePath = p
	s.mu.Unlock()
	raw, err := os.ReadFile(p)
	if err != nil {
		return
	}
	var c diskCache
	if json.Unmarshal(raw, &c) != nil || c.Root != s.root || len(c.Tracks) == 0 {
		return
	}
	slices.SortFunc(c.Tracks, cmpTrack)
	if len(c.Tracks) > s.maxItems {
		c.Tracks = c.Tracks[:s.maxItems]
	}
	s.mu.Lock()
	if len(s.tracks) == 0 {
		s.setTracks(c.Tracks)
		s.cacheLoaded = true
	}
	s.mu.Unlock()
}

func (s *Library) scheduleSaveCache() {
	s.cacheMu.Lock()
	s.cacheDirty = true
	if s.cacheTimer == nil {
		s.cacheTimer = time.AfterFunc(3*time.Second, func() { s.flushCache(false) })
	}
	s.cacheMu.Unlock()
}

func (s *Library) flushCache(force bool) {
	s.cacheMu.Lock()
	defer s.cacheMu.Unlock()
	if s.cacheTimer != nil {
		s.cacheTimer.Stop()
		s.cacheTimer = nil
	}
	if !force && !s.cacheDirty {
		return
	}
	s.cacheDirty = false
	s.mu.RLock()
	p, tracks := s.cachePath, s.tracks
	s.mu.RUnlock()
	if p == "" {
		return
	}
	b, err := json.Marshal(diskCache{Root: s.root, Tracks: tracks})
	if err != nil {
		return
	}
	_ = os.MkdirAll(filepath.Dir(p), 0o755)
	tmp := p + ".tmp"
	if os.WriteFile(tmp, b, 0o644) == nil {
		_ = os.Rename(tmp, p)
	}
}

// New 创建本地曲库索引实例。
func New(root string, maxItems int) *Library {
	if maxItems <= 0 {
		maxItems = 20000
	}
	absRoot := root
	if abs, err := filepath.Abs(root); err == nil {
		absRoot = abs
	}
	ctx, cancel := context.WithCancel(context.Background())
	return &Library{
		ctx: ctx, cancel: cancel,
		root:     absRoot,
		maxItems: maxItems,
	}
}

// Root 返回本地曲库的绝对根目录路径。
func (s *Library) Root() string {
	return s.root
}

// IsSupportedExt 判断文件名或路径是否为受支持的音频格式扩展名。
func IsSupportedExt(name string) bool {
	return supportedExts[strings.ToLower(filepath.Ext(name))]
}

type scanRun struct {
	done      chan struct{}
	count     int
	err       error
	published []Track
	deleted   map[string]struct{}
}

// Scan 等待当前重扫完成；并发调用共享一次目录遍历。
func (s *Library) Scan() (int, error) { return s.ScanContext(context.Background()) }

// ScanContext 允许调用方取消等待，不影响其他请求共享的重扫。
func (s *Library) ScanContext(ctx context.Context) (int, error) {
	if err := ctx.Err(); err != nil {
		return 0, err
	}
	run, _ := s.startScan(nil)
	if run == nil {
		return 0, context.Canceled
	}
	select {
	case <-ctx.Done():
		return 0, ctx.Err()
	case <-run.done:
		return run.count, run.err
	}
}

// ScanAsync 若已有扫描或已停服则返回 false，不另起任务。
func (s *Library) ScanAsync(onDone func(int, error)) bool {
	_, started := s.startScan(onDone)
	return started
}

func (s *Library) startScan(onDone func(int, error)) (*scanRun, bool) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.ctx.Err() != nil {
		return nil, false
	}
	if s.active != nil {
		return s.active, false
	}
	run := &scanRun{done: make(chan struct{})}
	s.active = run
	go func() {
		list, changed, err := s.scan()
		s.mu.Lock()
		if s.ctx.Err() != nil {
			err = s.ctx.Err()
		}
		needSave := false
		if err == nil {
			if len(run.deleted) > 0 {
				changed = true
				kept := list[:0]
				for _, t := range list {
					if _, removed := run.deleted[t.File]; !removed {
						kept = append(kept, t)
					}
				}
				list = kept
			}
			if len(run.published) > 0 {
				changed = true
			}
			s.setTracks(mergePublished(list, run.published, s.maxItems))
			s.scanned = true
			needSave = changed || !s.cacheLoaded
			s.cacheLoaded = true
		}
		s.lastErr = err
		run.count, run.err = len(s.tracks), err
		s.active = nil
		close(run.done)
		s.mu.Unlock()
		if needSave {
			s.flushCache(true)
		}
		if onDone != nil {
			onDone(run.count, err)
		}
	}()
	return run, true
}

// Stop 取消并等待后台扫描，停止后不再接受新的扫描任务。
func (s *Library) Stop(ctx context.Context) error {
	s.mu.Lock()
	s.cancel()
	run := s.active
	s.mu.Unlock()
	if run != nil {
		select {
		case <-run.done:
		case <-ctx.Done():
			return ctx.Err()
		}
	}
	s.flushCache(false)
	return nil
}

// AddPublishedTrack 将刚落盘的曲目写入快照，不触发全盘扫描。
func (s *Library) AddPublishedTrack(track Track) {
	s.mu.Lock()
	if s.ctx.Err() != nil {
		s.mu.Unlock()
		return
	}
	if run := s.active; run != nil {
		delete(run.deleted, track.File)
		run.published = mergePublished(run.published, []Track{track}, s.maxItems)
	}
	s.setTracks(mergePublished(s.tracks, []Track{track}, s.maxItems))
	s.mu.Unlock()
	s.scheduleSaveCache()
}

// RememberPic 将按需命中跨源封面的 URL 回填至匹配的本地无封面曲目并异步落盘。
// 仅对同时具备歌手与标题的曲目生效，避免纯文件名盲搜错配被固化。
func (s *Library) RememberPic(q, pic string) {
	norm := func(v string) string { return strings.ToLower(strings.Join(strings.Fields(v), " ")) }
	nq := norm(q)
	if nq == "" || pic == "" {
		return
	}
	now := time.Now().Unix()
	s.mu.RLock()
	tracks := s.tracks
	s.mu.RUnlock()
	var matched map[string]struct{}
	for _, t := range tracks {
		if t.HasCover || t.Artist == "" || t.Title == "" || (t.Pic == pic && t.PicAt > 0 && now-t.PicAt < picCacheTTL) {
			continue
		}
		if a, title := norm(t.Artist), norm(t.Title); a+" "+title == nq || title+" "+a == nq {
			if matched == nil {
				matched = make(map[string]struct{}, 1)
			}
			matched[t.File] = struct{}{}
		}
	}
	if len(matched) == 0 {
		return
	}
	s.mu.Lock()
	if s.ctx.Err() != nil {
		s.mu.Unlock()
		return
	}
	var next []Track
	for i, t := range s.tracks {
		if _, ok := matched[t.File]; !ok || t.HasCover {
			continue
		}
		if next == nil {
			next = append([]Track(nil), s.tracks...)
		}
		next[i].Pic, next[i].PicAt = pic, now
	}
	if next != nil {
		s.tracks = next // 仅更新封面外链，不失效 dirs/findIdx 派生索引
	}
	s.mu.Unlock()
	if next != nil {
		s.scheduleSaveCache()
	}
}

// setTracks 只在写锁下发布；派生目录索引绑定到同一份不可变曲目快照。
func (s *Library) setTracks(tracks []Track) {
	s.tracks = tracks
	s.dirs = directoryIndex(tracks)
	s.findIdx = trackFindIndex(tracks)
	s.updatedAt = time.Now().UTC()
}

func cmpTrack(a, b Track) int {
	return cmp.Or(cmp.Compare(b.ModTime, a.ModTime), cmp.Compare(a.File, b.File))
}

// 合并已落盘曲目并按修改时间降序（同时间按路径升序）重排，优先保留新落盘曲目。
func mergePublished(tracks, published []Track, limit int) []Track {
	if len(published) == 0 {
		return tracks
	}
	seen := make(map[string]struct{}, len(published))
	out := make([]Track, 0, min(limit, len(tracks)+len(published)))
	for i, list := range [2][]Track{published, tracks} {
		for _, t := range list {
			if len(out) >= limit {
				break
			}
			if _, dup := seen[t.File]; !dup {
				if i == 0 {
					seen[t.File] = struct{}{}
				}
				out = append(out, t)
			}
		}
	}
	slices.SortFunc(out, cmpTrack)
	return out
}

// NewTrack 让扫描和下载使用相同的标签、文件名与目录解析规则。
func NewTrack(relSlash string, size int64, meta AudioMeta) Track {
	artist, title := parseFilename(path.Base(relSlash))
	dirArtist, dirAlbum := parseDirs(relSlash)
	return Track{
		Key:    "library:" + relSlash,
		Title:  cmp.Or(meta.Title, title),
		Artist: cmp.Or(meta.Artist, artist, dirArtist),
		Album:  cmp.Or(meta.Album, dirAlbum),
		File:   relSlash, Size: size, HasCover: meta.HasCover,
	}
}

func (s *Library) scan() ([]Track, bool, error) {
	info, err := os.Stat(s.root)
	if errors.Is(err, os.ErrNotExist) {
		return nil, s.Count() > 0, nil
	}
	if err != nil {
		return nil, false, err
	}
	if !info.IsDir() {
		return nil, false, errors.New("本地曲库路径不是目录")
	}
	s.mu.RLock()
	prev := make(map[string]Track, len(s.tracks))
	for _, t := range s.tracks {
		prev[t.File] = t
	}
	s.mu.RUnlock()

	var list []Track
	changed := false
	visited := make(map[string]bool)
	if realRoot, err := filepath.EvalSymlinks(s.root); err == nil {
		visited[realRoot] = true
	} else {
		visited[s.root] = true
	}

	var scanErr error
	var walkDir func(dir string)
	walkDir = func(dir string) {
		if len(list) >= s.maxItems || s.ctx.Err() != nil {
			return
		}
		entries, err := os.ReadDir(dir)
		if err != nil {
			if dir == s.root {
				scanErr = err
			}
			return
		}
		for _, d := range entries {
			if len(list) >= s.maxItems || s.ctx.Err() != nil {
				return
			}
			name := d.Name()
			if strings.HasPrefix(name, ".") {
				continue
			}
			p := filepath.Join(dir, name)
			isSymlink := d.Type()&fs.ModeSymlink != 0
			var fi fs.FileInfo
			if isSymlink {
				fi, err = os.Stat(p)
				if err != nil {
					continue
				}
			} else if d.IsDir() {
				if realSub, err := filepath.EvalSymlinks(p); err == nil {
					if visited[realSub] {
						continue
					}
					visited[realSub] = true
				}
				walkDir(p)
				continue
			}

			if isSymlink && fi.IsDir() {
				realSub, err := filepath.EvalSymlinks(p)
				if err != nil || visited[realSub] {
					continue
				}
				visited[realSub] = true
				walkDir(p)
				continue
			}

			if !IsSupportedExt(name) {
				continue
			}

			if !isSymlink && !d.Type().IsRegular() || isSymlink && !fi.Mode().IsRegular() {
				continue
			}
			rel, err := filepath.Rel(s.root, p)
			if err != nil {
				continue
			}
			relSlash := filepath.ToSlash(rel)
			var size, mtime int64
			if fi != nil {
				size, mtime = fi.Size(), fi.ModTime().UnixNano()
			} else if info, statErr := d.Info(); statErr == nil {
				size, mtime = info.Size(), info.ModTime().UnixNano()
			}
			if old, ok := prev[relSlash]; ok && old.Size == size && old.ModTime == mtime && mtime != 0 {
				list = append(list, old)
				continue
			}
			changed = true
			t := NewTrack(relSlash, size, ReadAudioMeta(p))
			t.ModTime = mtime
			list = append(list, t)
		}
	}
	walkDir(s.root)
	if err := s.ctx.Err(); err != nil {
		return nil, false, err
	}
	if scanErr != nil {
		return nil, false, scanErr
	}

	slices.SortFunc(list, cmpTrack)

	return list, changed || len(list) != len(prev), nil
}

// Status 返回同一时刻的快照数量、扫描状态和错误。
func (s *Library) Status() (count int, scanning bool, err error) {
	s.mu.RLock()
	defer s.mu.RUnlock()
	if err := s.ctx.Err(); err != nil {
		return len(s.tracks), s.active != nil, err
	}
	return len(s.tracks), s.active != nil, s.lastErr
}

// Scanning 返回当前是否正在后台或前台扫描曲库。
func (s *Library) Scanning() bool {
	s.mu.RLock()
	defer s.mu.RUnlock()
	return s.active != nil
}

// Scanned 返回是否至少完成过一次成功扫描。
func (s *Library) Scanned() bool {
	s.mu.RLock()
	defer s.mu.RUnlock()
	return s.scanned
}

// LastError 返回最近一次扫描错误（成功时为 nil）。
func (s *Library) LastError() error {
	s.mu.RLock()
	defer s.mu.RUnlock()
	return s.lastErr
}

// Tracks 返回当前曲目列表的浅拷贝快照。
func (s *Library) Tracks() []Track {
	s.mu.RLock()
	defer s.mu.RUnlock()
	out := make([]Track, len(s.tracks))
	copy(out, s.tracks)
	return out
}

// Page 返回同一快照中匹配的总数与当前页。扫描只替换整张表，过滤时无需持锁。
func (s *Library) Page(offset, limit int, match func(Track) bool) ([]Track, int, time.Time) {
	page, total, updated, _, _, _ := s.PageStatus(offset, limit, match, false)
	return page, total, updated
}

// PageStatus 取页时一并读取扫描状态，以免首屏把旧空快照误认为扫描结果。
// 目录索引同时返回各级父目录及其累计曲目数，便于按大类浏览。
func (s *Library) PageStatus(offset, limit int, match func(Track) bool, withDirs bool) ([]Track, int, time.Time, bool, []string, map[string]int) {
	s.mu.RLock()
	tracks, loadDirs, updated, scanning := s.tracks, s.dirs, s.updatedAt, s.active != nil
	s.mu.RUnlock()
	var dirs []string
	var dirCounts map[string]int
	if withDirs {
		if loadDirs == nil {
			dirs, dirCounts = []string{}, map[string]int{}
		} else {
			cachedDirs, cachedCounts := loadDirs()
			dirs = append(make([]string, 0, len(cachedDirs)), cachedDirs...)
			dirCounts = maps.Clone(cachedCounts)
		}
	}
	offset = min(max(0, offset), len(tracks))
	if limit <= 0 {
		limit = len(tracks)
	}
	limit = min(limit, len(tracks)-offset)
	if match == nil {
		return tracks[offset : offset+limit : offset+limit], len(tracks), updated, scanning, dirs, dirCounts
	}
	var page []Track
	total := 0
	for _, t := range tracks {
		if match(t) {
			if total >= offset && len(page) < limit {
				page = append(page, t)
			}
			total++
		}
	}
	return page, total, updated, scanning, dirs, dirCounts
}

func directoryIndex(tracks []Track) func() ([]string, map[string]int) {
	return sync.OnceValues(func() ([]string, map[string]int) {
		counts := make(map[string]int)
		for _, t := range tracks {
			d := path.Dir(t.File)
			if d == "." {
				counts["."]++
			}
			for dir := d; dir != "."; dir = path.Dir(dir) {
				counts[dir]++
			}
		}
		dirs := make([]string, 0, len(counts))
		for dir := range counts {
			if dir != "." {
				dirs = append(dirs, dir)
			}
		}
		counts[""] = len(tracks)
		slices.Sort(dirs)
		return dirs, counts
	})
}

func normalizedTrackKey(title, artist string) string {
	return strings.ToLower(SafeNameSegment(title)) + "\x00" + strings.ToLower(SafeNameSegment(artist))
}

func trackFindIndex(tracks []Track) func() map[string]string {
	return sync.OnceValue(func() map[string]string {
		idx := make(map[string]string, len(tracks)*2)
		for _, t := range tracks {
			k1 := normalizedTrackKey(t.Title, t.Artist)
			if _, ok := idx[k1]; !ok {
				idx[k1] = t.File
			}
			dirArtist := ""
			if d := path.Dir(t.File); d != "." && d != "" {
				dirArtist = path.Base(d)
			}
			baseTitle := strings.TrimSuffix(path.Base(t.File), path.Ext(t.File))
			k2 := normalizedTrackKey(baseTitle, dirArtist)
			if _, ok := idx[k2]; !ok {
				idx[k2] = t.File
			}
		}
		return idx
	})
}

// FindTrack 在内存曲库快照中 O(1) 查找同名曲目，不触发额外磁盘扫描。
func (s *Library) FindTrack(title, artist string) (string, bool) {
	if SafeNameSegment(title) == "" {
		return "", false
	}
	s.mu.RLock()
	loadIdx := s.findIdx
	s.mu.RUnlock()
	if loadIdx == nil {
		return "", false
	}
	f, ok := loadIdx()[normalizedTrackKey(title, artist)]
	return f, ok
}

// DeleteTrack 删除曲库音频本体、自动清理空父目录，并从内存索引中移除。
func (s *Library) DeleteTrack(relFile string) error {
	norm := strings.ReplaceAll(strings.TrimSpace(relFile), "\\", "/")
	rel := strings.TrimPrefix(path.Clean("/"+strings.TrimPrefix(norm, "m/")), "/")
	if rel == "" || rel == "." || strings.HasPrefix(rel, "..") || !IsSupportedExt(rel) {
		return os.ErrInvalid
	}
	root := filepath.Clean(s.root)
	full := filepath.Join(root, filepath.FromSlash(rel))
	if r, err := filepath.Rel(root, full); err != nil || r == "." || strings.HasPrefix(r, "..") {
		return os.ErrInvalid
	}
	if err := os.Remove(full); err != nil && !os.IsNotExist(err) {
		return err
	}
	for dir := filepath.Dir(full); dir != root && strings.HasPrefix(dir, root+string(filepath.Separator)); dir = filepath.Dir(dir) {
		if os.Remove(dir) != nil {
			break
		}
	}
	s.mu.Lock()
	if run := s.active; run != nil {
		if run.deleted == nil {
			run.deleted = map[string]struct{}{}
		}
		run.deleted[rel] = struct{}{}
		if len(run.published) > 0 {
			kept := run.published[:0]
			for _, t := range run.published {
				if t.File != rel {
					kept = append(kept, t)
				}
			}
			run.published = kept
		}
	}
	next := make([]Track, 0, len(s.tracks))
	for _, t := range s.tracks {
		if t.File != rel {
			next = append(next, t)
		}
	}
	s.setTracks(next)
	s.mu.Unlock()
	s.scheduleSaveCache()
	return nil
}

// Count 返回当前已索引的本地曲目总数。
func (s *Library) Count() int {
	s.mu.RLock()
	defer s.mu.RUnlock()
	return len(s.tracks)
}

// UpdatedAt 返回曲库快照最近一次更新时间（UTC）。
func (s *Library) UpdatedAt() time.Time {
	s.mu.RLock()
	defer s.mu.RUnlock()
	if s.updatedAt.IsZero() {
		return time.Now().UTC()
	}
	return s.updatedAt
}

// parseDirs 在标签与文件名都没有歌手时，按「歌手/专辑/曲目」的目录结构补齐：
// 一级目录视为歌手，末级目录视为专辑；单级目录只补歌手。
func parseDirs(relSlash string) (artist, album string) {
	parts := strings.Split(path.Dir(relSlash), "/")
	if parts[0] == "." || parts[0] == "" {
		return
	}
	artist = strings.TrimSpace(parts[0])
	if len(parts) > 1 {
		album = strings.TrimSpace(parts[len(parts)-1])
	}
	return
}

// parseFilename 按「歌手 - 歌名」解析文件名；没有分隔符时整段作为歌名。
func parseFilename(filename string) (artist, title string) {
	base := strings.TrimSuffix(filename, filepath.Ext(filename))
	base = strings.TrimSpace(base)
	if idx := strings.Index(base, " - "); idx > 0 {
		left := strings.TrimSpace(base[:idx])
		right := strings.TrimSpace(base[idx+3:])
		if left != "" && right != "" {
			return left, right
		}
	}
	return "", base
}
