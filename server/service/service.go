// Package service 提供与传输无关的音乐服务门面：HTTP、R1 契约与 App 内嵌直调共用同一套缓存与解析逻辑。
package service

import (
	"bytes"
	"cmp"
	"context"
	"crypto/rand"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"html"
	"io"
	"net"
	"net/http"
	"net/url"
	"os"
	"path"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"time"

	"muziko/config"
	"muziko/library"
	"muziko/netx"
	"muziko/source"
	"muziko/store"
)

// ErrInvalidInput 表示请求参数无效。
var ErrInvalidInput = errors.New("无效的用户数据")

// VIP 描述单个在线音乐平台的会员凭据（统一持久化于单例文件 muziko.vip）。
type VIP struct {
	Platform  string `json:"platform"`
	Cookie    string `json:"cookie"`
	UserID    int64  `json:"userId,omitempty"`
	Nickname  string `json:"nickname,omitempty"`
	Avatar    string `json:"avatar,omitempty"`
	VIPType   int    `json:"vipType,omitempty"`
	VIPLabel  string `json:"vipLabel,omitempty"`
	UpdatedAt int64  `json:"updatedAt"`
}

// VIPStatus 是基于在线源实时状态与 muziko.vip 元数据生成的视图（只读模式由调用方置空 Cookie）。
type VIPStatus struct {
	Platform    string `json:"platform"`
	LoggedIn    bool   `json:"loggedIn"`
	Cookie      string `json:"cookie,omitempty"`
	Nickname    string `json:"nickname,omitempty"`
	Avatar      string `json:"avatar,omitempty"`
	VIPLabel    string `json:"vipLabel,omitempty"`
	TokenState  string `json:"tokenState,omitempty"`
	TokenSource string `json:"tokenSource,omitempty"`
	TokenReason string `json:"tokenReason,omitempty"`
	CheckedAt   int64  `json:"checkedAt,omitempty"`
}

// Service 聚合曲库、在线源、电台与播客能力。
type Service struct {
	Cfg       config.Config
	Library   *library.Library
	UserStore *store.Store
	Providers *source.OnlineRegistry
	Radios    *source.RadioService
	Podcasts  *source.PodcastService
	Cache     *ByteLRU

	downloads      chan struct{}
	reloadMu       sync.Mutex
	vipMu          sync.Mutex
	vipMeta        map[string]VIP
	vipProbing     map[string]chan struct{}
	vipProbeFail   map[string]time.Time
	prefetchMu     sync.Mutex
	prefetchTimer  *time.Timer
	prefetchCancel context.CancelFunc
	transfer       transferManager
}

// SchedulePrefetch 延时 5 秒预热下一首在线曲目直链缓存，快速切歌自动取消旧任务。
func (s *Service) SchedulePrefetch(req PlayRequest) {
	if strings.ToLower(req.Kind) != "online" || req.Source == "" || req.RID == "" {
		return
	}
	s.prefetchMu.Lock()
	if s.prefetchTimer != nil {
		s.prefetchTimer.Stop()
	}
	if s.prefetchCancel != nil {
		s.prefetchCancel()
	}
	pctx, pcancel := context.WithCancel(context.Background())
	s.prefetchCancel = pcancel
	s.prefetchTimer = time.AfterFunc(5*time.Second, func() {
		defer pcancel()
		ctx, cancel := context.WithTimeout(pctx, 10*time.Second)
		defer cancel()
		_, _ = s.ResolvePlay(ctx, req)
	})
	s.prefetchMu.Unlock()
}

// StopPrefetch 取消待执行及在途的预取任务，供切歌或服务关闭时清理。
func (s *Service) StopPrefetch() {
	s.prefetchMu.Lock()
	if s.prefetchTimer != nil {
		s.prefetchTimer.Stop()
		s.prefetchTimer = nil
	}
	if s.prefetchCancel != nil {
		s.prefetchCancel()
		s.prefetchCancel = nil
	}
	s.prefetchMu.Unlock()
}

// New 创建服务门面。
func New(cfg config.Config, lib *library.Library, providers *source.OnlineRegistry, radios *source.RadioService, podcasts *source.PodcastService) *Service {
	// 限制同时写盘的任务，不与在线取链或搜索共享名额。
	budget := 2
	if cfg.MaxClients > 0 {
		budget = min(budget, max(1, cfg.MaxClients-1))
	}
	s := &Service{
		Cfg: cfg, Library: lib, UserStore: store.New(cfg.DataFile),
		Providers: providers, Radios: radios, Podcasts: podcasts,
		Cache: NewByteLRU(int64(cfg.CacheMB) << 20), downloads: make(chan struct{}, budget),
		vipMeta:    LoadVIPs(cfg.DataFile),
		vipProbing: make(map[string]chan struct{}),
	}
	s.VerifyUntestedVIPsAsync()
	return s
}

func formatUptime(d time.Duration) string {
	s := max(0, int(d.Seconds()))
	days, h, m, sec := s/86400, (s%86400)/3600, (s%3600)/60, s%60
	if days > 0 {
		return fmt.Sprintf("%dd %02d:%02d:%02d", days, h, m, sec)
	}
	return fmt.Sprintf("%02d:%02d:%02d", h, m, sec)
}

// AboutRows 返回设置页「应用信息」已格式化的键值行（[label, value] 或 [label, value, url]）。
func (s *Service) AboutRows(startedAt time.Time, lang string, fav, pl, hist *int) [][]string {
	t := func(zh, en string) string { return trLang(lang, zh, en) }
	var libCount, podCount, radioCount int
	if s.Library != nil { libCount, _, _ = s.Library.Status() }
	if s.Podcasts != nil { podCount = len(s.Podcasts.Feeds()) }
	if s.Radios != nil { radioCount = len(s.Radios.Stations()) }
	var favN, plN, histN int
	if fav != nil && pl != nil && hist != nil {
		favN, plN, histN = *fav, *pl, *hist
	} else if s.UserStore != nil {
		favN, plN, histN = s.UserStore.Counts()
	}
	var up time.Duration
	if !startedAt.IsZero() { up = time.Since(startedAt) }
	bt := config.BuildTime
	if bt == "" || bt == "dev" { bt = "—" }
	return [][]string{
		{t("程序版本", "Version"), cmp.Or(config.Version, "—")},
		{t("构建时间", "Build Time"), bt},
		{t("产品主页", "Homepage"), "muziko.me", "https://muziko.me"},
		{t("代码仓库", "Code"), "github.com/Yonsm/Muziko", "https://github.com/Yonsm/Muziko"},
		{t("运行时长", "Uptime"), formatUptime(up)},
		{t("曲库 / 播客 / 电台", "Lib / Pod / Radio"), fmt.Sprintf("%d / %d / %d", libCount, podCount, radioCount)},
		{t("收藏 / 歌单 / 历史", "Fav / List / Hist"), fmt.Sprintf("%d / %d / %d", favN, plN, histN)},
	}
}

// Health 描述服务运行状态与客户端能力清单。
type Health struct {
	LibraryScanning bool                `json:"libraryScanning"`
	LibraryStatus   string              `json:"libraryStatus"`
	OnlineSources   []string            `json:"onlineSources"`
	PodcastSources  []string            `json:"podcastSources,omitempty"`
	RadioSources    []string            `json:"radioSources,omitempty"`
	SourceMeta      []source.SourceMeta `json:"sourceMeta,omitempty"`
	Sources         []string            `json:"sources"`
	Vips            []VIPStatus         `json:"vips,omitempty"`
}

// Health 汇总运行状态，lang 决定下发元数据的语言（"zh" / "en"）。
func (s *Service) Health(lang string) Health {
	lang = NormalizeLang(lang)
	var h Health
	h.LibraryStatus = "disabled"
	if s.Library != nil {
		count, scanning, err := s.Library.Status()
		h.LibraryScanning = scanning
		switch {
		case scanning:
			h.LibraryStatus = "scanning"
		case err != nil:
			h.LibraryStatus = "error"
		case count > 0:
			h.LibraryStatus = "ready"
		default:
			h.LibraryStatus = "empty"
		}
	}
	if s.Podcasts != nil {
		h.PodcastSources = s.Podcasts.Order()
	}
	if s.Radios != nil {
		h.RadioSources = s.Radios.Order()
	}
	if s.Providers != nil {
		h.OnlineSources = s.Providers.Names()
		h.SourceMeta = s.Providers.SourceMetas(lang)
		h.Vips = s.VIPList()
		for i := range h.Vips {
			h.Vips[i].Cookie = ""
		}
	} else {
		h.OnlineSources = []string{}
		h.SourceMeta = []source.SourceMeta{}
	}
	isEn := lang == "en"
	if s.Radios != nil {
		for _, rs := range s.Radios.Sources() {
			name := rs.Name
			if isEn && rs.NameEn != "" {
				name = rs.NameEn
			}
			h.SourceMeta = append(h.SourceMeta, source.SourceMeta{
				ID:        rs.ID,
				Kind:      "radio",
				Name:      name,
				Short:     name,
				Region:    rs.HasRegion,
				Regions:   rs.Regions,
				Remote:    rs.Boards != nil || rs.Discover != nil,
				LoginMode: "none",
			})
		}
	}
	if s.Podcasts != nil {
		for _, ps := range s.Podcasts.Sources() {
			name := ps.Name
			if isEn && ps.NameEn != "" {
				name = ps.NameEn
			}
			h.SourceMeta = append(h.SourceMeta, source.SourceMeta{
				ID:        ps.ID,
				Kind:      "podcast",
				Name:      name,
				Short:     name,
				Region:    ps.HasRegion,
				Regions:   ps.Regions,
				Remote:    ps.Boards != nil || ps.Discover != nil,
				LoginMode: "none",
			})
		}
	}
	enabled := map[string]bool{
		"online":  len(h.OnlineSources) > 0,
		"podcast": s.Podcasts != nil && (len(s.Podcasts.Feeds()) > 0 || s.Podcasts.HasRemote()),
		"radio":   s.Radios != nil && (len(s.Radios.Stations()) > 0 || s.Radios.HasRemote()),
	}
	var order []string
	if s.Providers != nil {
		order = s.Providers.TabOrder()
	}
	if len(order) == 0 {
		order = []string{"online", "podcast", "radio"}
	}
	h.Sources = make([]string, 0, 1+len(order))
	h.Sources = append(h.Sources, "library")
	seen := map[string]bool{"library": true}
	for _, name := range order {
		if enabled[name] && !seen[name] {
			seen[name] = true
			h.Sources = append(h.Sources, name)
		}
	}
	for _, name := range []string{"online", "podcast", "radio"} {
		if enabled[name] && !seen[name] {
			seen[name] = true
			h.Sources = append(h.Sources, name)
		}
	}
	return h
}

// ResolveVIPPlayable 结合当前登录态判断单条在线曲目是否可完整播放。
func (s *Service) ResolveVIPPlayable(t source.Track) bool {
	if t.VIPTag == "" {
		return true
	}
	if s.Providers != nil {
		if p, ok := s.Providers.Get(t.Source); ok {
			return p.ResolveVIPPlayable(t)
		}
	}
	return t.VIPPlayable
}

// FillOnlineTracks 为在线曲目列表统一补齐封面缩略图与实时 VIP 可播状态。
func (s *Service) FillOnlineTracks(tracks []source.Track) {
	FillOnlineThumbs(tracks)
	var lastSrc string
	var lastProv *source.OnlineProvider
	for i := range tracks {
		if tracks[i].VIPTag == "" {
			tracks[i].VIPPlayable = true
			continue
		}
		if s.Providers != nil {
			if tracks[i].Source != lastSrc {
				lastSrc = tracks[i].Source
				lastProv, _ = s.Providers.Get(lastSrc)
			}
			if lastProv != nil {
				tracks[i].VIPPlayable = lastProv.ResolveVIPPlayable(tracks[i])
			}
		}
	}
}

// Search 带缓存的聚合搜索（全源搜索自动去重并按可播优先排序）。
func (s *Service) Search(ctx context.Context, src, q string, limit int) ([]source.Track, map[string]string, []string) {
	if s.Providers == nil {
		return []source.Track{}, map[string]string{}, nil
	}
	if limit <= 0 {
		limit = 20
	}
	limit = min(limit, 50)
	key := fmt.Sprintf("search:%s:%d:%s", src, limit, strings.ToLower(q))
	if tracks, ok := cacheGetJSON[[]source.Track](s.Cache, key); ok && tracks != nil {
		s.Providers.FillCachedPics(tracks)
		return tracks, map[string]string{}, []string{}
	}
	fetchLimit := limit
	if src == "" {
		fetchLimit = min(limit*2, 50)
	}
	tracks, errs, incomplete := s.Providers.SearchDetailed(ctx, src, q, fetchLimit)
	s.FillOnlineTracks(tracks)
	if src == "" && len(tracks) > 1 {
		tracks = RankAndDedupOnline(tracks, limit)
	}
	if len(tracks) > 0 && len(errs) == 0 && len(incomplete) == 0 {
		cacheSetJSON(s.Cache, key, tracks, 5*time.Minute)
	}
	return tracks, errs, incomplete
}

// URL 带缓存的取链。
func (s *Service) URL(ctx context.Context, source, rid, quality, title, artist string) (string, error) {
	return s.resolveURL(ctx, source, rid, quality, title, artist, false)
}

// URLFresh 跳过缓存重新取链，用于播放失败后的兜底重试。
func (s *Service) URLFresh(ctx context.Context, source, rid, quality, title, artist string) (string, error) {
	return s.resolveURL(ctx, source, rid, quality, title, artist, true)
}

func (s *Service) resolveURL(ctx context.Context, src, rid, quality, title, artist string, fresh bool) (string, error) {
	if s.Providers == nil {
		return "", source.ErrNotFound
	}
	key := fmt.Sprintf("url:%s:%s:%s", src, rid, quality)
	if !fresh && s.Cache != nil {
		if b, ok := s.Cache.Get(key); ok && len(b) > 0 {
			return string(b), nil
		}
	}
	u, err := s.Providers.URLWithMeta(ctx, src, rid, quality, title, artist)
	if err != nil {
		return "", err
	}
	if s.Cache != nil {
		s.Cache.Set(key, []byte(u), 15*time.Minute)
	}
	return u, nil
}

// PlayRequest 描述任意类型曲目（library / online / podcast / radio）的统一播放解析入参。
type PlayRequest struct {
	Kind      string `json:"kind"`
	Source    string `json:"source"`
	RID       string `json:"rid"`
	Quality   string `json:"quality"`
	Title     string `json:"title"`
	Artist    string `json:"artist"`
	URL       string `json:"url"`
	DirectURL string `json:"directUrl"`
	File      string `json:"file"`
	Fresh     bool   `json:"fresh"`
	Proxy     bool   `json:"proxy,omitempty"`
}

// PlayResult 返回客户端可直接交给播放器加载的最终播放地址与所需 HTTP 请求头。
type PlayResult struct {
	URL     string            `json:"url"`
	Headers map[string]string `json:"headers,omitempty"`
}

// ResolvePlay 统一解析本地曲库、在线曲目、播客与电台的最终可播 URI 及所需请求头。
func (s *Service) ResolvePlay(ctx context.Context, req PlayRequest) (PlayResult, error) {
	switch strings.ToLower(req.Kind) {
	case "library":
		raw := cmp.Or(req.File, req.RID, req.URL)
		if raw == "" {
			return PlayResult{}, errors.New("缺少本地音频路径")
		}
		if strings.HasPrefix(raw, "file://") || strings.HasPrefix(raw, "http://") || strings.HasPrefix(raw, "https://") {
			return PlayResult{URL: raw}, nil
		}
		raw = strings.TrimPrefix(raw, "/lib/")
		if unescaped, err := url.PathUnescape(raw); err == nil {
			raw = unescaped
		}
		p := filepath.FromSlash(raw)
		if !filepath.IsAbs(p) {
			var ok bool
			if p, _, ok = s.resolveLibraryPath(raw); !ok {
				return PlayResult{}, errors.New("本地音频路径无效")
			}
		}
		info, err := os.Stat(p)
		if err != nil || info.IsDir() {
			return PlayResult{}, errors.New("本地音频文件不存在或不可读")
		}
		return PlayResult{URL: filePathToURI(p)}, nil
	case "radio", "podcast":
		u := cmp.Or(req.DirectURL, req.URL)
		if u == "" {
			return PlayResult{}, errors.New("缺少可播放地址")
		}
		return PlayResult{URL: u, Headers: s.PlaybackHeaders(req.Source, u)}, nil
	default:
		if req.Source == "" || req.RID == "" {
			return PlayResult{}, errors.New("缺少曲目来源信息")
		}
		var (
			u   string
			err error
		)
		if req.Fresh {
			u, err = s.URLFresh(ctx, req.Source, req.RID, req.Quality, req.Title, req.Artist)
		} else {
			u, err = s.URL(ctx, req.Source, req.RID, req.Quality, req.Title, req.Artist)
		}
		if err != nil {
			return PlayResult{}, err
		}
		return PlayResult{URL: u, Headers: s.PlaybackHeaders(req.Source, u)}, nil
	}
}

func filePathToURI(p string) string {
	slash := filepath.ToSlash(p)
	if !strings.HasPrefix(slash, "/") {
		slash = "/" + slash
	}
	parts := strings.Split(slash, "/")
	for i, seg := range parts {
		if i == 1 && len(seg) == 2 && seg[1] == ':' {
			continue
		}
		parts[i] = url.PathEscape(seg)
	}
	return "file://" + strings.Join(parts, "/")
}

// PlaybackHeaders 返回客户端直连播放音频直链所需的 HTTP 请求头（由音源配置 play/hosts 声明）。
func (s *Service) PlaybackHeaders(src, targetURL string) map[string]string {
	if s == nil || s.Providers == nil {
		return nil
	}
	return s.Providers.PlaybackHeaders(src, targetURL)
}

// BoardHasMore 根据音源分页能力与本页返回条数判断是否还有下一页。
func (s *Service) BoardHasMore(board source.BoardInfo, count, limit int) bool {
	if limit <= 0 || count < limit || s == nil || s.Providers == nil {
		return false
	}
	return s.Providers.BoardPagination(board.Source)
}

// Lyric 获取歌词：优先本地同名 .lrc，其次在线源与跨源匹配。
func (s *Service) Lyric(ctx context.Context, src, rid, q, file string) (string, bool, error) {
	if file != "" && s.Library != nil {
		if lrc := s.readLocalSidecarLRC(file); lrc != "" {
			return lrc, true, nil
		}
	}
	if s.Providers == nil {
		return "", false, source.ErrNotFound
	}
	key := fmt.Sprintf("lyric:%s:%s:%s", src, rid, strings.ToLower(q))
	if s.Cache != nil {
		if b, ok := s.Cache.Get(key); ok {
			return string(b), false, nil
		}
	}
	var lrc string
	var err error
	if src != "" && rid != "" {
		lrc, err = s.Providers.Lyric(ctx, src, rid)
	}
	if (err != nil || lrc == "") && q != "" {
		lrc, err = s.Providers.LyricByQuery(ctx, q)
	}
	if err != nil || lrc == "" {
		return "", false, err
	}
	if s.Cache != nil {
		s.Cache.Set(key, []byte(lrc), 6*time.Hour)
	}
	return lrc, false, nil
}

// resolveLibraryPath 将曲库相对路径解析为根目录内的绝对路径与规范化 POSIX 相对路径。
func (s *Service) resolveLibraryPath(rawRel string) (absFull, relSlash string, ok bool) {
	if s.Library == nil || s.Library.Root() == "" {
		return "", "", false
	}
	relSlash = strings.TrimPrefix(path.Clean("/"+rawRel), "/")
	if relSlash == "" || relSlash == "." {
		return "", "", false
	}
	root := s.Library.Root()
	absRoot, err1 := filepath.Abs(root)
	absFull, err2 := filepath.Abs(filepath.Join(root, filepath.FromSlash(relSlash)))
	if err1 != nil || err2 != nil {
		return "", "", false
	}
	rel, err := filepath.Rel(absRoot, absFull)
	if err != nil || rel == "." || rel == ".." || strings.HasPrefix(rel, ".."+string(filepath.Separator)) || filepath.IsAbs(rel) {
		return "", "", false
	}
	return absFull, relSlash, true
}

// ResolveLibraryFile 校验曲库相对路径、音频扩展名与软链接目标，返回可直接打开的真实文件路径。
func (s *Service) ResolveLibraryFile(rawRel string) (string, error) {
	absFull, _, ok := s.resolveLibraryPath(rawRel)
	if !ok {
		return "", ErrForbidden
	}
	if !library.IsSupportedExt(absFull) {
		return "", ErrInvalidInput
	}
	realFull, err := filepath.EvalSymlinks(absFull)
	if err != nil {
		return "", err
	}
	if !library.IsSupportedExt(realFull) {
		return "", ErrInvalidInput
	}
	return realFull, nil
}

// readLocalSidecarLRC 读取本地音频同目录同名 .lrc。
func (s *Service) readLocalSidecarLRC(rawRel string) string {
	absAudio, _, ok := s.resolveLibraryPath(rawRel)
	if !ok {
		return ""
	}
	lrcPath := strings.TrimSuffix(absAudio, filepath.Ext(absAudio)) + ".lrc"
	info, err := os.Stat(lrcPath)
	if err != nil || info.IsDir() || info.Size() > 1<<20 {
		return ""
	}
	b, err := os.ReadFile(lrcPath)
	if err != nil {
		return ""
	}
	return strings.TrimPrefix(string(b), "\ufeff")
}

// Pic 获取封面：优先元数据，其次源接口与跨源匹配。
func (s *Service) Pic(ctx context.Context, src, rid, q string) (string, error) {
	if s.Providers == nil {
		return "", source.ErrNotFound
	}
	key := fmt.Sprintf("pic:%s:%s:%s", src, rid, strings.ToLower(q))
	if s.Cache != nil {
		if b, ok := s.Cache.Get(key); ok {
			if len(b) == 0 {
				return "", source.ErrNotFound
			}
			return string(b), nil
		}
	}
	var pic string
	var err error
	if src != "" && rid != "" {
		pic, err = s.Providers.Pic(ctx, src, rid)
	}
	if (err != nil || pic == "") && q != "" {
		pic, err = s.Providers.PicByQuery(ctx, q)
	}
	if err != nil || pic == "" {
		if s.Cache != nil && ctx.Err() == nil && (err == nil || errors.Is(err, source.ErrNotFound)) {
			s.Cache.Set(key, nil, 24*time.Hour)
		}
		return "", err
	}
	if src != "" && rid != "" {
		if p, ok := s.Providers.Get(src); ok {
			p.RememberPic(rid, pic)
		}
	} else if q != "" && s.Library != nil {
		s.Library.RememberPic(q, pic)
	}
	if s.Cache != nil {
		s.Cache.Set(key, []byte(pic), time.Hour)
	}
	return pic, nil
}

// Boards 返回全部官方榜单。
func (s *Service) Boards() []source.BoardInfo {
	if s.Providers == nil {
		return nil
	}
	return s.Providers.Boards()
}

// BoardTracks 拉取指定榜单曲目（带缓存）。
func (s *Service) BoardTracks(ctx context.Context, boardID string, limit, offset int) (source.BoardInfo, []source.Track, error) {
	if s.Providers == nil {
		return source.BoardInfo{}, nil, source.ErrNotFound
	}
	type boardCache struct {
		Board  source.BoardInfo `json:"board"`
		Tracks []source.Track   `json:"tracks"`
	}
	key := fmt.Sprintf("board:%s:%d:%d", boardID, limit, offset)
	if cached, ok := cacheGetJSON[boardCache](s.Cache, key); ok && cached.Tracks != nil {
		s.Providers.FillCachedPics(cached.Tracks)
		return cached.Board, cached.Tracks, nil
	}
	board, tracks, err := s.Providers.BoardTracks(ctx, boardID, limit, offset)
	if err != nil {
		return board, nil, err
	}
	s.FillOnlineTracks(tracks)
	if len(tracks) > 0 {
		cacheSetJSON(s.Cache, key, boardCache{Board: board, Tracks: tracks}, 30*time.Minute)
	}
	return board, tracks, nil
}

// BoardsWithFirst 返回按音源过滤后的榜单列表，并在 first=true 时附带首榜曲目。
func (s *Service) BoardsWithFirst(ctx context.Context, src string, first bool, limit int) ([]source.BoardInfo, *source.BoardInfo, []source.Track, bool) {
	boards := s.Boards()
	if src != "" {
		filtered := make([]source.BoardInfo, 0, len(boards))
		for _, b := range boards {
			if b.Source == src {
				filtered = append(filtered, b)
			}
		}
		boards = filtered
	}
	if !first || len(boards) == 0 {
		return boards, nil, nil, false
	}
	if limit <= 0 || limit > 100 {
		limit = 30
	}
	firstID := ""
	for _, b := range boards {
		if b.Kind != "playlists" {
			firstID = b.ID
			break
		}
	}
	if firstID == "" {
		return boards, nil, nil, false
	}
	if info, tracks, err := s.BoardTracks(ctx, firstID, limit, 0); err == nil {
		return boards, &info, tracks, s.BoardHasMore(info, len(tracks), limit)
	}
	return boards, nil, nil, false
}

// LyricLines 统一查询并解析结构化歌词行（保证永不返回 nil 切片）。
func (s *Service) LyricLines(ctx context.Context, source, rid, q, file string) ([]LyricLine, bool, error) {
	lrc, local, err := s.Lyric(ctx, source, rid, q, file)
	if err != nil {
		return []LyricLine{}, false, err
	}
	lines := ParseLRC(lrc)
	if lines == nil {
		lines = []LyricLine{}
	}
	return lines, local, nil
}

// NormalizeLocalPicFile 将相对封面地址（/pic?file=...）还原为本地曲库相对路径。
func NormalizeLocalPicFile(raw string) string {
	if strings.HasPrefix(raw, "/") {
		if u, err := url.Parse(raw); err == nil {
			if f := u.Query().Get("file"); f != "" {
				return f
			}
		}
	}
	return raw
}

// LocalPic 提取本地音频的内嵌封面；返回 MIME 与原始字节。
func (s *Service) LocalPic(rawRel string) (string, []byte, error) {
	absFull, relSlash, ok := s.resolveLibraryPath(NormalizeLocalPicFile(rawRel))
	if !ok || !library.IsSupportedExt(relSlash) {
		return "", nil, ErrLocalPicNotFound
	}
	realFull, err := filepath.EvalSymlinks(absFull)
	if err != nil {
		return "", nil, ErrLocalPicNotFound
	}
	key := "localpic:" + relSlash
	if s.Cache != nil {
		if cached, ok := s.Cache.Get(key); ok && len(cached) > 0 {
			if sep := strings.IndexByte(string(cached[:min(64, len(cached))]), '\n'); sep > 0 {
				return string(cached[:sep]), cached[sep+1:], nil
			}
		}
	}
	img, mime, ok := library.ExtractCover(realFull)
	if !ok || len(img) == 0 {
		return "", nil, ErrLocalPicNotFound
	}
	if s.Cache != nil && len(img) <= 512<<10 {
		buf := make([]byte, 0, len(mime)+1+len(img))
		buf = append(buf, mime...)
		buf = append(buf, '\n')
		buf = append(buf, img...)
		s.Cache.Set(key, buf, 2*time.Hour)
	}
	return mime, img, nil
}

// ErrLocalPicNotFound 表示本地曲目没有可用内嵌封面。
var ErrLocalPicNotFound = errors.New("本地封面不存在")

// Local 查询本地曲库分页；直调客户端可能没有在服务启动时扫描。
func (s *Service) Local(offset, limit int, q, dirFilter string, withDirs bool) ([]library.Track, int, time.Time, bool, []string, map[string]int) {
	if s.Library == nil {
		return nil, 0, time.Time{}, false, nil, nil
	}
	if limit > 500 {
		limit = 500
	}
	if !s.Library.Scanned() {
		s.Library.ScanAsync(nil)
	}
	return s.LocalPage(offset, limit, q, dirFilter, withDirs)
}

// LocalPage 查询当前曲库快照，不触发扫描。调用方按各自契约处理参数。
func (s *Service) LocalPage(offset, limit int, q, dirFilter string, withDirs bool) ([]library.Track, int, time.Time, bool, []string, map[string]int) {
	if s.Library == nil {
		return nil, 0, time.Time{}, false, nil, nil
	}
	var match func(library.Track) bool
	if q != "" || dirFilter != "" {
		dirPrefix := dirFilter + "/"
		match = func(t library.Track) bool {
			if dirFilter != "" {
				dir := path.Dir(t.File)
				if dirFilter == "." {
					if dir != "." {
						return false
					}
				} else if dir != dirFilter && !strings.HasPrefix(dir, dirPrefix) {
					return false
				}
			}
			if q == "" {
				return true
			}
			return strings.Contains(strings.ToLower(t.Title+" "+t.Artist+" "+t.Album+" "+t.File), q)
		}
	}
	return s.Library.PageStatus(offset, limit, match, withDirs)
}

// Rescan 触发曲库异步重扫。
func (s *Service) Rescan() bool {
	if s.Library == nil {
		return false
	}
	return s.Library.ScanAsync(nil)
}

// DeleteLocalTrack 删除本地曲库音频文件并清理空父目录。
func (s *Service) DeleteLocalTrack(file string) error {
	if s.Library == nil {
		return ErrLibraryDisabled
	}
	return s.Library.DeleteTrack(file)
}

// Stations 返回精选电台列表。
func (s *Service) Stations() []source.Station {
	if s.Radios == nil {
		return nil
	}
	list := s.Radios.Stations()
	FillRadioMeta(list, "", "")
	return list
}

func normFeedScope(country, fallback string) string {
	s := strings.ToLower(country)
	if s == "" || s == "global" {
		return fallback
	}
	return s
}

// RadioBoards 拉取电台榜单并统一补齐来源与地区元数据（带 15 分钟缓存）。
func (s *Service) RadioBoards(ctx context.Context, country, boardID string, limit int) ([]source.Station, []source.FeedBoard, []source.Country, error) {
	if s.Radios == nil {
		return nil, nil, nil, errors.New("电台功能已关闭")
	}
	type radioBoardCache struct {
		Stations  []source.Station   `json:"stations"`
		Boards    []source.FeedBoard `json:"boards"`
		Countries []source.Country   `json:"countries"`
	}
	normTag := strings.ToLower(boardID)
	if normTag == "hot" {
		normTag = ""
	}
	normLim := limit
	if normLim <= 0 || normLim > 60 {
		normLim = 30
	}
	key := fmt.Sprintf("radioboard:%s:%s:%d", normFeedScope(country, ""), normTag, normLim)
	if cached, ok := cacheGetJSON[radioBoardCache](s.Cache, key); ok && len(cached.Stations) > 0 {
		return cached.Stations, cached.Boards, cached.Countries, nil
	}
	stations, boards, countries, err := s.Radios.BoardsByCountry(ctx, country, boardID, limit)
	if err != nil {
		return nil, nil, nil, err
	}
	fallbackCountry := ""
	if len(country) == 2 {
		fallbackCountry = strings.ToUpper(country)
	}
	FillRadioMeta(stations, "", fallbackCountry)
	if len(stations) > 0 {
		cacheSetJSON(s.Cache, key, radioBoardCache{Stations: stations, Boards: boards, Countries: countries}, 15*time.Minute)
	}
	return stations, boards, countries, nil
}

// Feeds 返回精选播客频道列表。
func (s *Service) Feeds() []source.Feed {
	if s.Podcasts == nil {
		return nil
	}
	list := s.Podcasts.Feeds()
	FillPodcastFeeds(list, "")
	return list
}

// PodcastBoards 拉取播客榜单并统一补齐来源元数据（带 30 分钟缓存）。
func (s *Service) PodcastBoards(ctx context.Context, country, genre string, limit int) ([]source.Feed, []source.FeedBoard, error) {
	if s.Podcasts == nil {
		return nil, nil, errors.New("播客功能已关闭")
	}
	type podcastBoardCache struct {
		Feeds  []source.Feed      `json:"feeds"`
		Boards []source.FeedBoard `json:"boards"`
	}
	normLim := limit
	if normLim <= 0 || normLim > 50 {
		normLim = 20
	}
	key := fmt.Sprintf("podboard:%s:%s:%d", normFeedScope(country, "cn"), strings.ToLower(genre), normLim)
	if cached, ok := cacheGetJSON[podcastBoardCache](s.Cache, key); ok && len(cached.Feeds) > 0 {
		return cached.Feeds, cached.Boards, nil
	}
	feeds, boards, err := s.Podcasts.BoardsByCountry(ctx, country, genre, limit)
	if err != nil {
		return nil, nil, err
	}
	FillPodcastFeeds(feeds, "")
	if len(feeds) > 0 {
		cacheSetJSON(s.Cache, key, podcastBoardCache{Feeds: feeds, Boards: boards}, 30*time.Minute)
	}
	return feeds, boards, nil
}

// PodcastEpisodes 拉取频道单集。
func (s *Service) PodcastEpisodes(ctx context.Context, feedID, feedURL string) (source.Feed, []source.Episode, error) {
	if s.Podcasts == nil {
		return source.Feed{}, nil, errors.New("播客功能已关闭")
	}
	var (
		feed     source.Feed
		episodes []source.Episode
		err      error
	)
	if feedURL != "" {
		feed, episodes, err = s.Podcasts.EpisodesByURL(ctx, feedID, feedURL)
	} else {
		feed, episodes, err = s.Podcasts.Episodes(ctx, feedID)
	}
	if err == nil {
		FillPodcastEpisodes(episodes)
	}
	return feed, episodes, err
}

// PodcastResolveResult 表示统一播客搜索/粘贴 URL/JSON 清单解析结果。
type PodcastResolveResult struct {
	Mode     string           `json:"mode"` // "search" | "list" | "single"
	List     []source.Feed    `json:"list,omitempty"`
	Feed     *source.Feed     `json:"feed,omitempty"`
	Episodes []source.Episode `json:"episodes,omitempty"`
}

// ResolvePodcastInput 统一处理播客输入框的关键词搜索、RSS 单源或 .json 清单导入。
func (s *Service) ResolvePodcastInput(ctx context.Context, input, country string, limit int) (PodcastResolveResult, error) {
	if s.Podcasts == nil {
		return PodcastResolveResult{}, errors.New("播客功能已关闭")
	}
	if p, ok := ParsePastedURL(input); ok {
		if p.IsJSON {
			feeds, err := s.Podcasts.FetchFeeds(ctx, p.URL)
			if err != nil {
				return PodcastResolveResult{}, err
			}
			FillPodcastFeeds(feeds, "my")
			return PodcastResolveResult{Mode: "list", List: feeds}, nil
		}
		name := p.Name
		if name == "" {
			name = FallbackURLTitle(p.URL, "自定义播客")
		}
		feed, episodes, err := s.PodcastEpisodes(ctx, name, p.URL)
		if err != nil {
			return PodcastResolveResult{}, err
		}
		if len(episodes) == 0 {
			return PodcastResolveResult{}, errors.New("该地址没有可播放的单集")
		}
		feed.ID = "sub"
		feed.Source = "my"
		if feed.Pic == "" && len(episodes) > 0 {
			feed.Pic = episodes[0].Pic
		}
		return PodcastResolveResult{Mode: "single", Feed: &feed, Episodes: episodes}, nil
	}
	if limit <= 0 || limit > 25 {
		limit = 15
	}
	key := fmt.Sprintf("podsearch:%s:%d:%s", normFeedScope(country, "cn"), limit, strings.ToLower(input))
	if cached, ok := cacheGetJSON[[]source.Feed](s.Cache, key); ok && len(cached) > 0 {
		return PodcastResolveResult{Mode: "search", List: cached}, nil
	}
	feeds, err := s.Podcasts.DiscoverByCountry(ctx, country, input, limit)
	if err != nil {
		return PodcastResolveResult{}, err
	}
	FillPodcastFeeds(feeds, "")
	if len(feeds) > 0 {
		cacheSetJSON(s.Cache, key, feeds, 5*time.Minute)
	}
	return PodcastResolveResult{Mode: "search", List: feeds}, nil
}

// RadioResolveResult 表示统一电台搜索/粘贴流地址/JSON 清单解析结果。
type RadioResolveResult struct {
	Mode        string           `json:"mode"` // "search" | "list" | "single"
	List        []source.Station `json:"list,omitempty"`
	ContentType string           `json:"contentType,omitempty"`
}

// ResolveRadioInput 统一处理电台输入框的关键词搜索、直播流检测或 .json 清单导入。
func (s *Service) ResolveRadioInput(ctx context.Context, input, country string, limit int) (RadioResolveResult, error) {
	if s.Radios == nil {
		return RadioResolveResult{}, errors.New("电台功能已关闭")
	}
	if p, ok := ParsePastedURL(input); ok {
		if p.IsJSON {
			stations, err := s.Radios.FetchStations(ctx, p.URL)
			if err != nil {
				return RadioResolveResult{}, err
			}
			FillRadioMeta(stations, "my", "")
			return RadioResolveResult{Mode: "list", List: stations}, nil
		}
		resolved, err := s.Radios.ResolveStreamURL(ctx, p.URL)
		if errors.Is(err, netx.ErrRestrictedURL) {
			return RadioResolveResult{}, err
		}
		if err != nil || resolved == "" {
			return RadioResolveResult{}, errors.New("该地址无法作为音频流播放")
		}
		name := p.Name
		if name == "" {
			name = FallbackURLTitle(p.URL, "自定义电台")
		}
		st := source.Station{
			Key:    "radio:" + netx.EncodeStreamURL(resolved),
			Name:   name,
			URL:    resolved,
			Source: "my",
		}
		stations := []source.Station{st}
		FillRadioMeta(stations, "my", "")
		return RadioResolveResult{Mode: "single", List: stations}, nil
	}
	if limit <= 0 || limit > 40 {
		limit = 25
	}
	key := fmt.Sprintf("radiosearch:%s:%d:%s", normFeedScope(country, ""), limit, strings.ToLower(input))
	if cached, ok := cacheGetJSON[[]source.Station](s.Cache, key); ok && len(cached) > 0 {
		return RadioResolveResult{Mode: "search", List: cached}, nil
	}
	stations, err := s.Radios.DiscoverByCountry(ctx, country, input, limit)
	if err != nil {
		return RadioResolveResult{}, err
	}
	FillRadioMeta(stations, "", country)
	if len(stations) > 0 {
		cacheSetJSON(s.Cache, key, stations, 5*time.Minute)
	}
	return RadioResolveResult{Mode: "search", List: stations}, nil
}

// VIPStatusOf 返回单个在线源当前的实时会员状态（合并 muziko.vip 中的脱敏元数据）。
func (s *Service) VIPStatusOf(platform string) VIPStatus {
	if s.Providers == nil {
		return VIPStatus{Platform: platform, TokenState: "none"}
	}
	loggedIn := s.Providers.HasVIPCookie(platform)
	st := VIPStatus{Platform: platform, LoggedIn: loggedIn, TokenState: "none"}
	if loggedIn {
		st.TokenSource = "saved"
		st.TokenState = "untested"
		s.vipMu.Lock()
		if meta, ok := s.vipMeta[platform]; ok {
			st.Cookie = meta.Cookie
			st.Nickname = meta.Nickname
			st.Avatar = meta.Avatar
			st.VIPLabel = meta.VIPLabel
		}
		s.vipMu.Unlock()
		if ps, ok := s.Providers.VIPStatus(platform); ok && ps.State != "" {
			st.TokenState = ps.State
			st.TokenReason = ps.Reason
			st.CheckedAt = ps.CheckedAt
		}
	}
	return st
}

// VIPList 返回支持会话 Cookie 的音源实时会员状态。
func (s *Service) VIPList() []VIPStatus {
	if s.Providers == nil {
		return []VIPStatus{}
	}
	platforms := s.Providers.VIPCapabilities()
	out := make([]VIPStatus, 0, len(platforms))
	for _, p := range platforms {
		out = append(out, s.VIPStatusOf(p))
	}
	return out
}

// VerifyUntestedVIPs 仅探活仍处于 untested 状态且支持 ops.profile 的已登录平台。
func (s *Service) VerifyUntestedVIPs(ctx context.Context, platforms ...string) {
	s.VerifyVIPs(ctx, 0, platforms...)
}

// VerifyVIPs 并发探活需校验的已登录平台（staleAfter > 0 时额外复检 invalid 与距上次校验超过该时长的平台；同平台单飞复用）。
func (s *Service) VerifyVIPs(ctx context.Context, staleAfter time.Duration, platforms ...string) {
	if s == nil || s.Providers == nil {
		return
	}
	if len(platforms) == 0 {
		platforms = s.Providers.VIPCapabilities()
	}
	var waitChs []chan struct{}
	type probeJob struct {
		plat       string
		origCookie string
		done       chan struct{}
	}
	var jobs []probeJob
	now := time.Now()
	s.vipMu.Lock()
	if s.vipProbing == nil {
		s.vipProbing = make(map[string]chan struct{})
	}
	for _, plat := range platforms {
		if plat == "" || !s.Providers.HasVIPCookie(plat) || !s.Providers.HasVIPProfile(plat) {
			continue
		}
		if ps, ok := s.Providers.VIPStatus(plat); ok {
			age := now.Sub(time.Unix(ps.CheckedAt, 0))
			need := ps.State == "untested" || (staleAfter > 0 && (ps.CheckedAt == 0 || age >= staleAfter || (ps.State == "invalid" && age >= 30*time.Second)))
			if !need {
				continue
			}
		}
		if ch, busy := s.vipProbing[plat]; busy {
			waitChs = append(waitChs, ch)
			continue
		}
		if failAt, ok := s.vipProbeFail[plat]; ok && now.Sub(failAt) < time.Minute {
			continue
		}
		ch := make(chan struct{})
		s.vipProbing[plat] = ch
		waitChs = append(waitChs, ch)
		jobs = append(jobs, probeJob{plat: plat, origCookie: s.vipMeta[plat].Cookie, done: ch})
	}
	s.vipMu.Unlock()
	for _, job := range jobs {
		go func(j probeJob) {
			defer func() {
				s.vipMu.Lock()
				delete(s.vipProbing, j.plat)
				s.vipMu.Unlock()
				close(j.done)
			}()
			pCtx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
			defer cancel()
			info, err := s.Providers.ProbeVIP(pCtx, j.plat)
			s.vipMu.Lock()
			if err != nil {
				if s.vipProbeFail == nil {
					s.vipProbeFail = make(map[string]time.Time)
				}
				s.vipProbeFail[j.plat] = time.Now()
				s.vipMu.Unlock()
				return
			}
			delete(s.vipProbeFail, j.plat)
			if meta, ok := s.vipMeta[j.plat]; ok && meta.Cookie == j.origCookie {
				changed := false
				setStr := func(dst *string, val string) {
					if val != "" && *dst != val {
						*dst, changed = val, true
					}
				}
				setStr(&meta.Nickname, info.Nickname)
				setStr(&meta.Avatar, info.Avatar)
				setStr(&meta.VIPLabel, info.VIPLabel)
				if info.VIPType != 0 && meta.VIPType != info.VIPType {
					meta.VIPType, changed = info.VIPType, true
				}
				if uid, parseErr := strconv.ParseInt(info.UserID, 10, 64); parseErr == nil && uid > 0 && meta.UserID != uid {
					meta.UserID, changed = uid, true
				}
				if changed {
					s.vipMeta[j.plat] = meta
					_ = saveVIPFile(s.Cfg.DataFile, s.vipMeta)
				}
			}
			s.vipMu.Unlock()
		}(job)
	}
	for _, ch := range waitChs {
		select {
		case <-ch:
		case <-ctx.Done():
			return
		}
	}
}

// VerifyUntestedVIPsAsync 在后台异步探活未验证的平台账号，不阻塞启动或热重载。
func (s *Service) VerifyUntestedVIPsAsync(platforms ...string) {
	if s == nil || s.Providers == nil {
		return
	}
	go func() {
		ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		defer cancel()
		s.VerifyUntestedVIPs(ctx, platforms...)
	}()
}

func (s *Service) invalidateVIPCache(platform string) {
	if s.Cache == nil {
		return
	}
	s.Cache.DeletePrefix("url:" + platform + ":")
	s.Cache.DeletePrefix("search:")
	s.Cache.DeletePrefix("board:")
	s.Cache.DeletePrefix("pl:")
	s.Cache.DeletePrefix("pldetail:" + platform + ":")
}

// SaveVIP 先探活校验再将规整后的 Cookie 热更新到在线源，并增量持久化到单例 muziko.vip。
func (s *Service) SaveVIP(ctx context.Context, platform, cookie, nickname string) (VIP, error) {
	if s.Providers == nil {
		return VIP{}, errors.New("在线音乐功能已关闭")
	}
	cookie = s.Providers.NormalizeCookie(platform, cookie)
	if platform == "" || cookie == "" {
		return VIP{}, errors.New("凭据格式无效，请粘贴对应平台的完整 Cookie 或 Copy as cURL")
	}
	pCtx, cancel := context.WithTimeout(ctx, 3*time.Second)
	defer cancel()
	info, verifyErr := s.Providers.VerifyVIPCookie(pCtx, platform, cookie)
	if errors.Is(verifyErr, source.ErrVIPRequired) {
		return VIP{}, errors.New("凭据无效或已过期，请重新获取后再试")
	}
	s.Providers.SetVIPCookie(platform, cookie)
	s.invalidateVIPCache(platform)
	vip := VIP{Platform: platform, Cookie: cookie, Nickname: nickname, UpdatedAt: time.Now().Unix()}
	if verifyErr == nil {
		if info.Nickname != "" {
			vip.Nickname = info.Nickname
		}
		vip.Avatar = info.Avatar
		vip.VIPLabel = info.VIPLabel
		vip.VIPType = info.VIPType
		if info.UserID != "" {
			s.Providers.SetVIPUserID(platform, info.UserID)
			if uid, err := strconv.ParseInt(info.UserID, 10, 64); err == nil {
				vip.UserID = uid
			}
		}
		s.Providers.RecordVIPResult(platform, true, "")
	}
	s.vipMu.Lock()
	if s.vipMeta == nil {
		s.vipMeta = make(map[string]VIP)
	}
	s.vipMeta[platform] = vip
	saveErr := saveVIPFile(s.Cfg.DataFile, s.vipMeta)
	s.vipMu.Unlock()
	return vip, saveErr
}

// DeleteVIP 清除在线源中的平台 Cookie 并同步更新 muziko.vip。
func (s *Service) DeleteVIP(platform string) error {
	if s.Providers != nil {
		s.Providers.SetVIPCookie(platform, "")
	}
	s.invalidateVIPCache(platform)
	var saveErr error
	s.vipMu.Lock()
	if _, ok := s.vipMeta[platform]; ok {
		delete(s.vipMeta, platform)
		saveErr = saveVIPFile(s.Cfg.DataFile, s.vipMeta)
	}
	s.vipMu.Unlock()
	return saveErr
}

// ImportVIPs 批量合并导入会员凭据，立即热更新在线源、清缓存并原子落盘 muziko.vip。
func (s *Service) ImportVIPs(vips map[string]VIP) error {
	if len(vips) == 0 {
		return nil
	}
	now := time.Now().Unix()
	var prepared []VIP
	for k, v := range vips {
		plat := cmp.Or(v.Platform, k)
		v.Cookie = strings.TrimSpace(v.Cookie)
		if plat == "" || v.Cookie == "" {
			continue
		}
		if s.Providers != nil {
			if v.Cookie = s.Providers.NormalizeCookie(plat, v.Cookie); v.Cookie == "" {
				continue
			}
			s.Providers.SetVIPCookie(plat, v.Cookie)
			if v.UserID > 0 {
				s.Providers.SetVIPUserID(plat, strconv.FormatInt(v.UserID, 10))
			}
		}
		v.Platform = plat
		if v.UpdatedAt == 0 {
			v.UpdatedAt = now
		}
		s.invalidateVIPCache(plat)
		prepared = append(prepared, v)
	}
	if len(prepared) == 0 {
		return nil
	}
	plats := make([]string, 0, len(prepared))
	s.vipMu.Lock()
	if s.vipMeta == nil {
		s.vipMeta = make(map[string]VIP)
	}
	for _, v := range prepared {
		s.vipMeta[v.Platform] = v
		delete(s.vipProbeFail, v.Platform)
		plats = append(plats, v.Platform)
	}
	err := saveVIPFile(s.Cfg.DataFile, s.vipMeta)
	s.vipMu.Unlock()
	s.VerifyUntestedVIPsAsync(plats...)
	return err
}

// StartVIPQR 为支持声明式扫码的在线源创建扫码会话并返回二维码 PNG。
func (s *Service) StartVIPQR(ctx context.Context, platform string) (*source.QRStartResult, error) {
	if s.Providers == nil {
		return nil, errors.New("在线音源未启用")
	}
	return s.Providers.StartQRLogin(ctx, platform)
}

// PollVIPQR 轮询扫码会话；若已确认登录，自动收口保存凭据并返回最新状态。
func (s *Service) PollVIPQR(ctx context.Context, platform, id string) (*source.QRPollResult, error) {
	if s.Providers == nil {
		return nil, errors.New("在线音源未启用")
	}
	res, err := s.Providers.PollQRLogin(ctx, platform, id)
	if err != nil {
		return nil, err
	}
	if res.Status == "ok" && res.Cookie != "" {
		if _, err := s.SaveVIP(ctx, platform, res.Cookie, ""); err != nil {
			return &source.QRPollResult{Status: "failed", Message: err.Error()}, nil
		}
	}
	return res, nil
}

func (s *Service) saveApplySourcesLocked(dataDir string, raw []byte, srcCfg *source.Config, lang string) (Health, error) {
	if dataDir != "" {
		if err := source.Save(dataDir, raw); err != nil {
			return Health{}, err
		}
	}
	s.vipMu.Lock()
	clear(s.vipProbeFail)
	cookies, uids := make(map[string]string, len(s.vipMeta)), make(map[string]string, len(s.vipMeta))
	for k, v := range s.vipMeta {
		cookies[k] = v.Cookie
		if v.UserID > 0 { uids[k] = strconv.FormatInt(v.UserID, 10) }
	}
	s.vipMu.Unlock()
	source.Apply(srcCfg, s.Providers, s.Radios, s.Podcasts, cookies)
	if s.Providers != nil {
		for k, uid := range uids { s.Providers.SetVIPUserID(k, uid) }
	}
	if s.Cache != nil { s.Cache.DeletePrefix("") }
	s.VerifyUntestedVIPsAsync()
	return s.Health(lang), nil
}

// ReloadSources 从粘贴的 URL、JSON 或天书覆盖/合并保存 muziko.src 并热重载全部动态音源。
func (s *Service) ReloadSources(ctx context.Context, input, lang string) (Health, error) {
	s.reloadMu.Lock()
	defer s.reloadMu.Unlock()
	dataDir := ""
	if s.Cfg.DataFile != "" { dataDir = filepath.Dir(s.Cfg.DataFile) }
	raw, srcCfg, err := source.FetchFromInput(ctx, dataDir, input)
	if err != nil { return Health{}, err }
	return s.saveApplySourcesLocked(dataDir, raw, srcCfg, lang)
}

// SourcesResult 描述动态音源管理 RPC（sources）的统一返回结构。
type SourcesResult struct {
	Rows    []source.SourceRow `json:"rows"`
	JSON    string             `json:"json"`
	Tianshu string             `json:"tianshu"`
	Health  *Health            `json:"health,omitempty"`
}

// ManageSources 统一处理动态音源读取、批量开关保存（off）与整份直编保存（raw）。
func (s *Service) ManageSources(ctx context.Context, off *string, rawInput, lang string) (SourcesResult, error) {
	s.reloadMu.Lock()
	defer s.reloadMu.Unlock()
	dataDir := ""
	if s.Cfg.DataFile != "" { dataDir = filepath.Dir(s.Cfg.DataFile) }
	rawBytes, resolved, rows, tianshu, err := source.Manage(ctx, dataDir, off, rawInput, lang)
	if err != nil { return SourcesResult{}, err }
	res := SourcesResult{Rows: rows, JSON: string(rawBytes), Tianshu: tianshu}
	if off != nil || rawInput != "" {
		h, err := s.saveApplySourcesLocked(dataDir, rawBytes, resolved, lang)
		if err != nil { return SourcesResult{}, err }
		res.Health = &h
	}
	return res, nil
}

// VIPFilePath 返回与 DataFile 同目录的单例会员凭据文件路径（muziko.vip）。
func VIPFilePath(dataFile string) string {
	if dataFile == "" {
		return ""
	}
	return filepath.Join(filepath.Dir(dataFile), "muziko.vip")
}

// LoadVIPs 从 muziko.vip 读取全部已保存的平台会员凭据。
func LoadVIPs(dataFile string) map[string]VIP {
	out := make(map[string]VIP)
	p := VIPFilePath(dataFile)
	if p == "" {
		return out
	}
	raw, err := os.ReadFile(p)
	if err != nil || len(raw) == 0 {
		return out
	}
	var loaded map[string]VIP
	if json.Unmarshal(raw, &loaded) != nil {
		return out
	}
	for plat, vip := range loaded {
		cookie := vip.Cookie
		if plat == "" || cookie == "" {
			continue
		}
		vip.Platform = plat
		vip.Cookie = cookie
		out[plat] = vip
	}
	return out
}

func saveVIPFile(dataFile string, vips map[string]VIP) error {
	p := VIPFilePath(dataFile)
	if p == "" {
		return nil
	}
	if len(vips) == 0 {
		if err := os.Remove(p); err != nil && !errors.Is(err, os.ErrNotExist) {
			return err
		}
		return nil
	}
	raw, err := json.Marshal(vips)
	if err != nil {
		return err
	}
	return config.WriteFileAtomic(p, raw, 0o600)
}

// ---- 统一数据迁移（用户数据 / 平台账号 / 动态音源：天书 + 局域网双向扫码） ----

const transferTTL = 5 * time.Minute

// TransferExportResult 描述统一导出的明文 JSON、天书文本与建议文件名。
type TransferExportResult struct {
	Kind     string `json:"kind"`
	JSON     string `json:"json"`
	Tianshu  string `json:"tianshu"`
	Filename string `json:"filename"`
	Empty    bool   `json:"empty"`
}

// TransferImportResult 描述统一导入后的刷新结果。
type TransferImportResult struct {
	OK     bool           `json:"ok"`
	Kind   string         `json:"kind"`
	JSON   string         `json:"json,omitempty"`
	Health *Health        `json:"health,omitempty"`
	Vips   []VIPStatus    `json:"vips,omitempty"`
	Root   map[string]any `json:"root,omitempty"`
	Count  int            `json:"count,omitempty"`
}

// TransferStartResult 描述双向二维码迁移会话的访问链接与二维码 PNG。
type TransferStartResult struct {
	ID        string `json:"id"`
	URL       string `json:"url"`
	LocalURL  string `json:"localUrl"`
	QRPng     string `json:"qrPng,omitempty"`
	ExpiresIn int    `json:"expiresIn"`
	HasLan    bool   `json:"hasLan"`
}

// TransferPollResult 描述二维码迁移会话的轮询状态。
type TransferPollResult struct {
	Status   string      `json:"status"`
	Kind     string      `json:"kind,omitempty"`
	Received bool        `json:"received"`
	Error    string      `json:"error,omitempty"`
	JSON     string      `json:"json,omitempty"`
	Health   *Health     `json:"health,omitempty"`
	Vips     []VIPStatus `json:"vips,omitempty"`
}

type transferSession struct {
	id         string
	kind       string
	lang       string
	dataFile   string
	readOnly   bool
	expiresAt  time.Time
	timer      *time.Timer
	srv        *http.Server
	received   bool
	recvKind   string
	recvErr    string
	recvJSON   string
	recvHealth *Health
	recvVips   []VIPStatus
}

type transferManager struct {
	mu  sync.Mutex
	cur *transferSession
}

type transferSpec struct {
	filename  string
	adminOnly bool
}

var transferSpecs = map[string]transferSpec{
	"user":    {filename: "muziko.json"},
	"vip":     {filename: "muziko.vip", adminOnly: true},
	"sources": {filename: "muziko.src", adminOnly: true},
}

func checkTransferAccess(kind string, readOnly bool) (string, error) {
	k := strings.ToLower(strings.TrimSpace(kind))
	spec, ok := transferSpecs[k]
	if !ok {
		return "", errors.New("不支持的迁移类型")
	}
	if spec.adminOnly && readOnly {
		return "", ErrForbidden
	}
	return k, nil
}

func parseVIPPayload(raw []byte) (map[string]VIP, error) {
	var direct map[string]VIP
	if err := json.Unmarshal(bytes.TrimSpace(raw), &direct); err != nil || len(direct) == 0 {
		return nil, errors.New("平台账号数据格式无效")
	}
	valid := make(map[string]VIP, len(direct))
	for k, v := range direct {
		if strings.TrimSpace(v.Cookie) != "" {
			valid[k] = v
		}
	}
	if len(valid) == 0 {
		return nil, errors.New("未包含有效的平台账号凭据")
	}
	return valid, nil
}

func detectTransferKind(raw []byte) string {
	var obj map[string]json.RawMessage
	if len(raw) == 0 || raw[0] != '{' || json.Unmarshal(raw, &obj) != nil || obj == nil {
		return ""
	}
	if len(obj) == 0 {
		return "sources"
	}
	for _, k := range []string{"online", "radio", "podcast", "include", "import", "order", "disabled", "headers"} {
		if _, ok := obj[k]; ok {
			return "sources"
		}
	}
	if _, err := parseVIPPayload(raw); err == nil {
		return "vip"
	}
	return "user"
}

// ExportTransfer 统一导出用户数据、平台账号或动态音源的明文 JSON 与天书文本。
func (s *Service) ExportTransfer(ctx context.Context, kind, rawOverride, dataFile, lang string, readOnly bool) (TransferExportResult, error) {
	kind, err := checkTransferAccess(kind, readOnly)
	if err != nil {
		return TransferExportResult{}, err
	}
	res := TransferExportResult{Kind: kind, Filename: transferSpecs[kind].filename}
	var rawJSON string
	switch kind {
	case "user":
		if strings.TrimSpace(rawOverride) != "" {
			trimmed := bytes.TrimSpace([]byte(rawOverride))
			if len(trimmed) == 0 || trimmed[0] != '{' || !json.Valid(trimmed) {
				return TransferExportResult{}, ErrInvalidInput
			}
			rawJSON = string(trimmed)
		} else if dataFile != "" {
			b, err := os.ReadFile(dataFile)
			if err != nil && !errors.Is(err, os.ErrNotExist) {
				return TransferExportResult{}, err
			}
			rawJSON = string(bytes.TrimSpace(b))
		} else if rawJSON, err = s.UserStore.Export(); err != nil {
			return TransferExportResult{}, err
		}
	case "vip":
		s.vipMu.Lock()
		vips := make(map[string]VIP, len(s.vipMeta))
		for k, v := range s.vipMeta {
			if k != "" && v.Cookie != "" {
				vips[k] = v
			}
		}
		s.vipMu.Unlock()
		if len(vips) > 0 {
			b, err := json.MarshalIndent(vips, "", "  ")
			if err != nil {
				return TransferExportResult{}, err
			}
			rawJSON = string(b)
		}
	case "sources":
		sr, err := s.ManageSources(ctx, nil, "", lang)
		if err != nil {
			return TransferExportResult{}, err
		}
		rawJSON, res.Tianshu = strings.TrimSpace(sr.JSON), sr.Tianshu
	}
	if rawJSON == "" || rawJSON == "{}" {
		res.JSON = "{}"
		res.Empty = true
		return res, nil
	}
	res.JSON = rawJSON
	if res.Tianshu == "" {
		res.Tianshu, err = source.EncodeCompressedSources([]byte(rawJSON))
	}
	return res, err
}

// ImportTransfer 统一解析并导入用户数据、平台账号或动态音源（支持 JSON、天书、URL、muziko:// 与自动识别类型）。
func (s *Service) ImportTransfer(ctx context.Context, kind, text, dataFile, lang string, readOnly, parseOnly bool) (TransferImportResult, error) {
	trimmed := strings.TrimSpace(text)
	if strings.HasPrefix(strings.ToLower(trimmed), "muziko://") {
		u, err := url.Parse(trimmed)
		if err != nil || !strings.EqualFold(u.Host, "transfer") {
			return TransferImportResult{}, ErrInvalidInput
		}
		kind = cmp.Or(u.Query().Get("kind"), kind, "user")
		trimmed = strings.TrimSpace(u.Query().Get("url"))
	}
	if trimmed == "" {
		return TransferImportResult{}, errors.New("内容不能为空")
	}
	var err error
	low := strings.ToLower(trimmed)
	if strings.HasPrefix(low, "http://") || strings.HasPrefix(low, "https://") {
		if kind == "" {
			if u, parseErr := url.Parse(trimmed); parseErr == nil {
				kind = strings.TrimSpace(u.Query().Get("kind"))
			}
			if kind == "" && !strings.Contains(trimmed, "/t/") {
				kind = "sources"
			}
		}
		if kind != "" {
			if kind, err = checkTransferAccess(kind, readOnly); err != nil {
				return TransferImportResult{}, err
			}
		}
		if kind != "sources" || strings.Contains(trimmed, "/t/") {
			req, err := http.NewRequestWithContext(ctx, http.MethodGet, trimmed, nil)
			if err != nil {
				return TransferImportResult{}, err
			}
			resp, err := (&http.Client{Timeout: 15 * time.Second}).Do(req)
			if err != nil {
				return TransferImportResult{}, fmt.Errorf("拉取迁移数据失败: %w", err)
			}
			defer resp.Body.Close()
			if resp.StatusCode != http.StatusOK {
				return TransferImportResult{}, fmt.Errorf("迁移链接不可用（HTTP %d）", resp.StatusCode)
			}
			body, err := io.ReadAll(io.LimitReader(resp.Body, 8<<20))
			if err != nil {
				return TransferImportResult{}, err
			}
			if trimmed = strings.TrimSpace(string(body)); trimmed == "" {
				return TransferImportResult{}, errors.New("迁移内容为空")
			}
		}
	}
	var raw []byte
	if kind != "sources" {
		raw = []byte(trimmed)
		if raw[0] != '{' {
			raw, err = source.DecodeCompressedSources(trimmed)
			if err != nil {
				return TransferImportResult{}, ErrInvalidInput
			}
		}
		raw = bytes.TrimSpace(raw)
		if kind == "" {
			kind = detectTransferKind(raw)
		}
	}
	if kind, err = checkTransferAccess(kind, readOnly); err != nil {
		return TransferImportResult{}, err
	}
	switch kind {
	case "sources":
		h, err := s.ReloadSources(ctx, cmp.Or(string(raw), trimmed), lang)
		if err != nil {
			return TransferImportResult{}, err
		}
		return TransferImportResult{OK: true, Kind: kind, Health: &h}, nil
	case "vip":
		vips, err := parseVIPPayload(raw)
		if err != nil {
			return TransferImportResult{}, err
		}
		if err := s.ImportVIPs(vips); err != nil {
			return TransferImportResult{}, err
		}
		return TransferImportResult{OK: true, Kind: kind, Vips: s.VIPList(), Count: len(vips)}, nil
	case "user":
		var incoming map[string]json.RawMessage
		if len(raw) == 0 || raw[0] != '{' || json.Unmarshal(raw, &incoming) != nil || len(incoming) == 0 {
			return TransferImportResult{}, ErrInvalidInput
		}
		if parseOnly {
			return TransferImportResult{OK: true, Kind: kind, JSON: string(raw)}, nil
		}
		if dataFile != "" {
			if err := config.WriteFileAtomic(dataFile, raw, 0o600); err != nil {
				return TransferImportResult{}, err
			}
			return TransferImportResult{OK: true, Kind: kind, JSON: string(raw)}, nil
		}
		out, err := s.UserStore.Import(string(raw))
		if err != nil {
			return TransferImportResult{}, err
		}
		root, _ := out["root"].(map[string]any)
		return TransferImportResult{OK: true, Kind: kind, JSON: string(raw), Root: root}, nil
	}
	return TransferImportResult{}, ErrInvalidInput
}

// HasTransferSession 报告给定会话 ID 是否位于本机服务实例（用于远程模式下正确路由本地用户数据轮询/停止）。
func (s *Service) HasTransferSession(id string) bool {
	if id == "" {
		return false
	}
	s.transfer.mu.Lock()
	defer s.transfer.mu.Unlock()
	return s.transfer.cur != nil && s.transfer.cur.id == id
}

// CloseTransfers 停止全部活动迁移会话与临时监听端口。
func (s *Service) CloseTransfers() {
	s.transfer.mu.Lock()
	defer s.transfer.mu.Unlock()
	s.closeSessionLocked(s.transfer.cur)
	s.transfer.cur = nil
}

func (s *Service) closeSessionLocked(sess *transferSession) {
	if sess == nil {
		return
	}
	if sess.timer != nil {
		sess.timer.Stop()
		sess.timer = nil
	}
	if sess.srv != nil {
		srv := sess.srv
		sess.srv = nil
		go func() { _ = srv.Close() }()
	}
	sess.recvJSON, sess.recvHealth, sess.recvVips = "", nil, nil
}

// PollTransfer 查询二维码迁移会话是否已收到对端提交的数据（读后消费，会话保持存活以便续传）。
func (s *Service) PollTransfer(id string, readOnly bool) (TransferPollResult, error) {
	if id == "" {
		return TransferPollResult{Status: "expired"}, nil
	}
	s.transfer.mu.Lock()
	defer s.transfer.mu.Unlock()
	sess := s.transfer.cur
	if sess == nil || sess.id != id || time.Now().After(sess.expiresAt) {
		return TransferPollResult{Status: "expired"}, nil
	}
	if _, err := checkTransferAccess(sess.kind, readOnly); err != nil {
		return TransferPollResult{}, err
	}
	if sess.received {
		rk := sess.recvKind
		if rk == "" {
			rk = sess.kind
		}
		res := TransferPollResult{
			Status:   "received",
			Kind:     rk,
			Received: true,
			Error:    sess.recvErr,
			JSON:     sess.recvJSON,
			Health:   sess.recvHealth,
			Vips:     sess.recvVips,
		}
		sess.received = false
		sess.recvKind, sess.recvErr, sess.recvJSON = "", "", ""
		sess.recvHealth, sess.recvVips = nil, nil
		return res, nil
	}
	return TransferPollResult{Status: "waiting", Kind: sess.kind}, nil
}

func writeTransferJSON(w http.ResponseWriter, status int, v any) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(v)
}

func isUsableLANIPv4(ip net.IP) bool {
	ip4 := ip.To4()
	return ip4 != nil && ip4.IsGlobalUnicast() && !(ip4[0] == 198 && (ip4[1] == 18 || ip4[1] == 19))
}

func isVirtualIfaceName(name string) bool {
	l := strings.ToLower(name)
	for _, p := range []string{"utun", "tun", "tap", "docker", "bridge", "veth", "awdl", "llw", "anpi", "vmnet", "vboxnet", "tailscale", "wg", "lo"} {
		if strings.HasPrefix(l, p) {
			return true
		}
	}
	return false
}

// detectLANIPv4 探测本机真实局域网 IPv4（过滤 VPN/代理虚拟网卡，优先物理网卡）。
func detectLANIPv4() string {
	ifaces, err := net.Interfaces()
	if err != nil {
		return ""
	}
	fallback := ""
	for _, iface := range ifaces {
		if iface.Flags&net.FlagUp == 0 || iface.Flags&net.FlagLoopback != 0 || isVirtualIfaceName(iface.Name) {
			continue
		}
		addrs, err := iface.Addrs()
		if err != nil {
			continue
		}
		for _, a := range addrs {
			var ip net.IP
			switch v := a.(type) {
			case *net.IPNet:
				ip = v.IP
			case *net.IPAddr:
				ip = v.IP
			}
			if !isUsableLANIPv4(ip) {
				continue
			}
			s := ip.To4().String()
			l := strings.ToLower(iface.Name)
			if l == "en0" || l == "en1" || strings.HasPrefix(l, "wlan") || strings.HasPrefix(l, "eth") || strings.HasPrefix(l, "wi-fi") {
				return s
			}
			if fallback == "" {
				fallback = s
			}
		}
	}
	return fallback
}

// ServeTransferHTTP 处理双向迁移临时页面（GET 聚合页/下载、POST 导入），不暴露永久令牌。
func (s *Service) ServeTransferHTTP(w http.ResponseWriter, r *http.Request, token string) {
	s.transfer.mu.Lock()
	sess := s.transfer.cur
	if sess == nil || sess.id != token || time.Now().After(sess.expiresAt) {
		s.transfer.mu.Unlock()
		w.Header().Set("Content-Type", "text/html; charset=utf-8")
		w.WriteHeader(http.StatusGone)
		_, _ = w.Write([]byte(`<!doctype html><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><body style="font:15px system-ui;display:grid;place-items:center;min-height:100vh;margin:0;background:#111;color:#eee"><p>迁移链接已失效，请在设备上重新生成二维码。</p></body>`))
		return
	}
	kind, lang, dataFile, readOnly := sess.kind, sess.lang, sess.dataFile, sess.readOnly
	s.transfer.mu.Unlock()

	w.Header().Set("Cache-Control", "no-store")
	w.Header().Set("X-Content-Type-Options", "nosniff")
	targetKind := kind
	if qk := r.URL.Query().Get("kind"); qk != "" {
		var err error
		if targetKind, err = checkTransferAccess(qk, readOnly); err != nil {
			writeTransferJSON(w, http.StatusForbidden, map[string]any{"error": err.Error()})
			return
		}
	}

	switch r.Method {
	case http.MethodGet:
		if r.URL.Query().Get("dl") == "1" {
			exp, err := s.ExportTransfer(r.Context(), targetKind, "", dataFile, lang, readOnly)
			if err != nil {
				http.Error(w, err.Error(), http.StatusInternalServerError)
				return
			}
			w.Header().Set("Content-Type", "application/json; charset=utf-8")
			w.Header().Set("Content-Disposition", fmt.Sprintf(`attachment; filename=%q`, exp.Filename))
			_, _ = w.Write([]byte(exp.JSON))
			return
		}
		kinds := []string{"sources", "vip", "user"}
		if readOnly {
			kinds = []string{"user"}
		}
		items := make(map[string]map[string]any, len(kinds))
		for _, k := range kinds {
			if exp, err := s.ExportTransfer(r.Context(), k, "", dataFile, lang, readOnly); err == nil {
				items[k] = map[string]any{"f": exp.Filename, "t": exp.Tianshu, "e": exp.Empty}
			}
		}
		w.Header().Set("Content-Type", "text/html; charset=utf-8")
		_, _ = w.Write([]byte(renderTransferHTML(token, targetKind, kinds, items, lang)))
	case http.MethodPost:
		body, err := io.ReadAll(io.LimitReader(r.Body, 8<<20))
		if err != nil {
			writeTransferJSON(w, http.StatusBadRequest, map[string]any{"error": "读取内容失败"})
			return
		}
		res, err := s.ImportTransfer(r.Context(), targetKind, string(body), dataFile, lang, readOnly, false)
		if err != nil {
			writeTransferJSON(w, http.StatusBadRequest, map[string]any{"error": err.Error()})
			return
		}
		s.transfer.mu.Lock()
		if s.transfer.cur != nil && s.transfer.cur.id == token {
			s.transfer.cur.received = true
			s.transfer.cur.recvKind = res.Kind
			s.transfer.cur.recvJSON = res.JSON
			s.transfer.cur.recvHealth = res.Health
			s.transfer.cur.recvVips = res.Vips
		}
		s.transfer.mu.Unlock()
		writeTransferJSON(w, http.StatusOK, map[string]any{"ok": true})
	default:
		w.Header().Set("Allow", "GET, POST")
		http.Error(w, "Method Not Allowed", http.StatusMethodNotAllowed)
	}
}

func renderTransferHTML(token, initKind string, kinds []string, items map[string]map[string]any, lang string) string {
	tr := func(zh, en string) string { return trLang(lang, zh, en) }
	labels := map[string]string{"user": tr("用户数据", "User Data"), "vip": tr("平台账号", "Accounts"), "sources": tr("动态音源", "Sources")}
	var seg strings.Builder
	if len(kinds) > 1 {
		seg.WriteString(`<div class="seg">`)
		for _, k := range kinds {
			fmt.Fprintf(&seg, `<button type="button" data-k="%s" onclick="pick('%s')">%s</button>`, k, k, html.EscapeString(labels[k]))
		}
		seg.WriteString(`</div>`)
	}
	dataJSON, _ := json.Marshal(items)
	return fmt.Sprintf(`<!doctype html><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>%s · %s</title>`+
		`<style>:root{color-scheme:light dark;--bg:#f5f5f7;--card:#fff;--fg:#1d1d1f;--muted:#6e6e73;--bd:rgba(60,60,67,.18);--seg:rgba(120,120,128,.14);--ac:#fa233b}`+
		`@media(prefers-color-scheme:dark){:root{--bg:#0f0f11;--card:#1c1c1e;--fg:#f5f5f7;--muted:#98989d;--bd:rgba(255,255,255,.14);--seg:rgba(255,255,255,.1)}}`+
		`*{box-sizing:border-box}body{margin:0;padding:24px 16px;font:15px/1.5 system-ui,-apple-system,sans-serif;background:var(--bg);color:var(--fg);display:flex;justify-content:center}`+
		`.wrap{width:min(420px,100%%)}.hd{font-size:20px;font-weight:700;margin:0 0 2px}.sub{font-size:12.5px;color:var(--muted);margin:0 0 16px}`+
		`.seg{display:flex;gap:4px;padding:4px;border-radius:12px;background:var(--seg);margin-bottom:14px}`+
		`.seg button{flex:1;border:0;background:transparent;color:var(--muted);font:600 13.5px inherit;padding:8px 6px;border-radius:9px;cursor:pointer}`+
		`.seg button.on{background:var(--card);color:var(--fg);box-shadow:0 1px 3px rgba(0,0,0,.12)}`+
		`.card{background:var(--card);border:1px solid var(--bd);border-radius:16px;padding:16px;margin-bottom:12px}`+
		`.st{font-size:12.5px;font-weight:600;color:var(--muted);margin:0 0 12px}.row{display:flex;gap:8px}`+
		`.btn{display:block;flex:1;text-align:center;text-decoration:none;padding:11px 12px;border-radius:11px;border:0;background:var(--ac);color:#fff;font:600 14px inherit;cursor:pointer}`+
		`.btn.sec{background:transparent;color:var(--fg);border:1px solid var(--bd)}.mb{margin-bottom:8px}.muted{margin:0;font-size:13px;color:var(--muted)}`+
		`details>summary{list-style:none}details>summary::-webkit-details-marker{display:none}`+
		`textarea#in{width:100%%;min-height:104px;margin:10px 0 8px;padding:10px 12px;border-radius:11px;border:1px solid var(--bd);background:transparent;color:var(--fg);font:13px/1.45 ui-monospace,monospace;resize:vertical}`+
		`#msg{min-height:18px;font-size:13px;margin:10px 0 0;color:var(--muted)}#msg.ok{color:#30d158}#msg.err{color:var(--ac)}</style>`+
		`<div class="wrap"><h1 class="hd">%s · %s</h1><p class="sub">%s</p>%s`+
		`<div class="card"><div class="st">%s</div><div id="exp"><a id="app" class="btn mb">%s</a><div class="row"><button class="btn sec" type="button" onclick="copyTS()">%s</button><a id="dl" class="btn sec"></a></div></div><p id="emp" class="muted" hidden>%s</p><textarea id="ts" style="position:fixed;left:-9999px;top:0" readonly></textarea></div>`+
		`<div class="card"><div class="st">%s</div><label class="btn sec mb">%s<input id="fi" type="file" accept=".json,.vip,.src,.txt" hidden onchange="pickFile(this)"></label>`+
		`<details><summary class="btn sec">%s</summary><textarea id="in" placeholder="%s"></textarea><button class="btn" style="width:100%%" type="button" onclick="sendText()">%s</button></details><p id="msg"></p></div></div>`+
		`<script>const U='/t/%s',D=%s,M=document.getElementById('msg');let K=%q;`+
		`function say(t,c){M.textContent=t;M.className=c||''}`+
		`function pick(k){if(!D[k])return;K=k;say('');document.querySelectorAll('.seg button').forEach(b=>b.classList.toggle('on',b.dataset.k===k));const x=D[k],u=U+'?kind='+k+'&dl=1';document.getElementById('exp').hidden=!!x.e;document.getElementById('emp').hidden=!x.e;document.getElementById('ts').value=x.t||'';const dl=document.getElementById('dl');dl.href=u;dl.download=x.f;dl.textContent=%q+x.f;document.getElementById('app').href='muziko://transfer?url='+encodeURIComponent(location.origin+u)+'&kind='+k}`+
		`function copyTS(){const e=document.getElementById('ts');if(!e||!e.value)return;e.focus();e.select();e.setSelectionRange(0,e.value.length);try{if(!document.execCommand('copy'))throw 0;alert(%q)}catch(_){if(navigator.clipboard)navigator.clipboard.writeText(e.value).then(()=>alert(%q)).catch(()=>{})}}`+
		`async function submitRaw(v){v=(v||'').trim();if(!v){say(%q,'err');return}try{const r=await fetch(U+'?kind='+K,{method:'POST',headers:{'Content-Type':'text/plain;charset=utf-8'},body:v});const d=await r.json().catch(()=>({}));if(!r.ok)throw new Error(d.error||('HTTP '+r.status));document.getElementById('in').value='';say(%q,'ok')}catch(e){say(e.message||'Error','err')}}`+
		`function sendText(){submitRaw(document.getElementById('in').value)}`+
		`function pickFile(el){const f=el.files&&el.files[0];if(!f)return;const r=new FileReader();r.onload=()=>submitRaw(String(r.result||''));r.readAsText(f);el.value=''}pick(K);</script>`,
		html.EscapeString(tr("众乐乐", "Muziko")), html.EscapeString(tr("数据迁移", "Data Transfer")),
		html.EscapeString(tr("众乐乐", "Muziko")), html.EscapeString(tr("数据迁移", "Data Transfer")),
		html.EscapeString(tr("局域网直连 · 5 分钟有效", "Local network · Expires in 5 min")), seg.String(),
		html.EscapeString(tr("从源设备拿到本机", "Get from source device")),
		html.EscapeString(tr("在众乐乐中打开并导入", "Open in Muziko & Import")),
		html.EscapeString(tr("复制天书", "Copy Tianshu")),
		html.EscapeString(tr("源设备暂无可导出数据", "No data to export on source device")),
		html.EscapeString(tr("从本机发回源设备", "Send to source device")),
		html.EscapeString(tr("选择文件发送", "Choose File to Send")),
		html.EscapeString(tr("粘贴天书 / JSON", "Paste Tianshu / JSON")),
		html.EscapeString(tr("在此粘贴天书或 JSON", "Paste Tianshu or JSON here")),
		html.EscapeString(tr("发送到源设备", "Send to Source Device")),
		html.EscapeString(token), string(dataJSON), initKind,
		tr("下载 ", "Download "), tr("已复制天书", "Tianshu copied"), tr("已复制天书", "Tianshu copied"),
		tr("请先粘贴内容或选择文件", "Please paste or choose a file first"),
		tr("已发送到源设备，可继续切换传输其他项", "Sent to source device — you can continue transferring other items"))
}

func (s *Service) startLocalTransferServer() (net.Listener, *http.Server, error) {
	var lc net.ListenConfig
	ln, err := lc.Listen(context.Background(), "tcp4", ":0")
	if err != nil {
		ln, err = lc.Listen(context.Background(), "tcp", ":0")
	}
	if err != nil {
		return nil, nil, err
	}
	srv := &http.Server{
		ReadHeaderTimeout: 10 * time.Second,
		IdleTimeout:       30 * time.Second,
		Handler: http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			if !strings.HasPrefix(r.URL.Path, "/t/") {
				http.NotFound(w, r)
				return
			}
			s.ServeTransferHTTP(w, r, strings.TrimPrefix(r.URL.Path, "/t/"))
		}),
	}
	go func() { _ = srv.Serve(ln) }()
	return ln, srv, nil
}

// StartTransfer 启动一个 5 分钟有效的双向局域网迁移会话，返回二维码与本机直开链接。
func (s *Service) StartTransfer(kind, origin, dataFile, lang string, readOnly bool) (TransferStartResult, error) {
	kind, err := checkTransferAccess(kind, readOnly)
	if err != nil {
		return TransferStartResult{}, err
	}
	var tokBytes [16]byte
	if _, err := rand.Read(tokBytes[:]); err != nil {
		return TransferStartResult{}, err
	}
	id := hex.EncodeToString(tokBytes[:])
	sess := &transferSession{
		id:        id,
		kind:      kind,
		lang:      NormalizeLang(lang),
		dataFile:  dataFile,
		readOnly:  readOnly,
		expiresAt: time.Now().Add(transferTTL),
	}
	var lanURL, localURL string
	if origin != "" {
		u, err := url.Parse(origin)
		if err != nil || u.Host == "" {
			return TransferStartResult{}, errors.New("无效的服务地址")
		}
		localURL = strings.TrimRight(origin, "/") + "/t/" + id
		hostname := strings.ToLower(u.Hostname())
		if hostname == "127.0.0.1" || hostname == "localhost" || hostname == "::1" {
			if ip := detectLANIPv4(); ip != "" {
				host := ip
				if port := u.Port(); port != "" {
					host = net.JoinHostPort(ip, port)
				}
				lanURL = (&url.URL{Scheme: u.Scheme, Host: host, Path: "/t/" + id}).String()
			}
		} else {
			lanURL = localURL
		}
	} else {
		ln, srv, err := s.startLocalTransferServer()
		if err != nil {
			return TransferStartResult{}, fmt.Errorf("无法启动本地迁移服务: %w", err)
		}
		port := strconv.Itoa(ln.Addr().(*net.TCPAddr).Port)
		localURL = (&url.URL{Scheme: "http", Host: net.JoinHostPort("127.0.0.1", port), Path: "/t/" + id}).String()
		if ip := detectLANIPv4(); ip != "" {
			lanURL = (&url.URL{Scheme: "http", Host: net.JoinHostPort(ip, port), Path: "/t/" + id}).String()
		}
		sess.srv = srv
	}
	sess.timer = time.AfterFunc(transferTTL, func() {
		s.transfer.mu.Lock()
		if s.transfer.cur != nil && s.transfer.cur.id == id {
			s.closeSessionLocked(s.transfer.cur)
		}
		s.transfer.mu.Unlock()
	})
	s.transfer.mu.Lock()
	s.closeSessionLocked(s.transfer.cur)
	s.transfer.cur = sess
	s.transfer.mu.Unlock()

	res := TransferStartResult{
		ID:        id,
		URL:       lanURL,
		LocalURL:  localURL,
		ExpiresIn: int(transferTTL.Seconds()),
		HasLan:    lanURL != "",
	}
	if lanURL != "" {
		if png, err := source.EncodeQRPNG(lanURL, 6); err == nil {
			res.QRPng = "data:image/png;base64," + base64.StdEncoding.EncodeToString(png)
		}
	}
	return res, nil
}
