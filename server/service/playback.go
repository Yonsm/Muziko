package service

import (
	"cmp"
	"context"
	"errors"
	"fmt"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"time"

	"muziko/source"
)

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

func (s *Service) hydrateCachedTracks(tracks []source.Track) {
	if s.Providers != nil {
		s.Providers.FillCachedPics(tracks)
	}
	s.FillOnlineTracks(tracks)
}

// Search 带缓存的聚合搜索（全源搜索自动去重并按可播优先排序）。
func (s *Service) Search(ctx context.Context, src, q string, limit int) ([]source.Track, map[string]string, []string) {
	tracks, errs, incomplete, _ := s.SearchPage(ctx, src, q, limit, 0)
	strErrs := make(map[string]string, len(errs))
	for k, v := range errs {
		if v != nil {
			strErrs[k] = v.Error()
		}
	}
	return tracks, strErrs, incomplete
}

// SearchPage 带缓存的分页聚合搜索，返回曲目、原始错误、未完成音源与是否还有下一页。
func (s *Service) SearchPage(ctx context.Context, src, q string, limit, offset int) ([]source.Track, map[string]error, []string, bool) {
	if s.Providers == nil {
		return []source.Track{}, map[string]error{}, nil, false
	}
	if limit <= 0 {
		limit = 30
	}
	limit = min(limit, 50)
	offset = max(offset, 0)
	type searchCache struct {
		Tracks  []source.Track `json:"tracks"`
		HasMore bool           `json:"hasMore"`
	}
	key := fmt.Sprintf("search:%s:%d:%d:%s", src, limit, offset, strings.ToLower(q))
	if cached, ok := cacheGetJSON[searchCache](s.Cache, key); ok && cached.Tracks != nil {
		s.hydrateCachedTracks(cached.Tracks)
		return cached.Tracks, map[string]error{}, []string{}, cached.HasMore
	}
	tracks, errs, incomplete, hasMore := s.Providers.SearchDetailedPage(ctx, src, q, limit, offset)
	s.FillOnlineTracks(tracks)
	if src == "" && len(tracks) > 1 {
		tracks = RankAndDedupOnline(tracks, limit)
	}
	if len(tracks) > 0 && len(errs) == 0 && len(incomplete) == 0 {
		cacheSetJSON(s.Cache, key, searchCache{Tracks: tracks, HasMore: hasMore}, 5*time.Minute)
	}
	return tracks, errs, incomplete, hasMore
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
	s.maybeRefreshVIPAsync(src)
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
		if strings.EqualFold(req.Kind, "radio") && s.Radios != nil {
			if resolved, err := s.Radios.ResolveStreamURL(ctx, u); err == nil && resolved != "" {
				u = resolved
			}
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

// Boards 按语言返回全部官方榜单。
func (s *Service) Boards(lang string) []source.BoardInfo {
	if s.Providers == nil {
		return nil
	}
	return s.Providers.Boards(lang)
}

// BoardTracks 拉取指定榜单曲目（带缓存）。
func (s *Service) BoardTracks(ctx context.Context, boardID string, limit, offset int, lang string) (source.BoardInfo, []source.Track, error) {
	if s.Providers == nil {
		return source.BoardInfo{}, nil, source.ErrNotFound
	}
	type boardCache struct {
		Board  source.BoardInfo `json:"board"`
		Tracks []source.Track   `json:"tracks"`
	}
	key := fmt.Sprintf("board:%s:%d:%d", boardID, limit, offset)
	if cached, ok := cacheGetJSON[boardCache](s.Cache, key); ok && cached.Tracks != nil {
		s.hydrateCachedTracks(cached.Tracks)
		if info, ok := s.Providers.FindBoard(cached.Board.ID, lang); ok {
			cached.Board.Name = info.Name
		}
		return cached.Board, cached.Tracks, nil
	}
	board, tracks, err := s.Providers.BoardTracks(ctx, boardID, limit, offset, lang)
	if err != nil {
		return board, nil, err
	}
	s.FillOnlineTracks(tracks)
	if len(tracks) > 0 {
		cacheSetJSON(s.Cache, key, boardCache{Board: board, Tracks: tracks}, 30*time.Minute)
	}
	return board, tracks, nil
}

// BoardsWithFirst 返回按音源过滤后的榜单列表，并在 first=true 时附带首榜曲目及首榜拉取错误。
func (s *Service) BoardsWithFirst(ctx context.Context, src string, first bool, limit int, lang string) ([]source.BoardInfo, *source.BoardInfo, []source.Track, bool, error) {
	boards := s.Boards(lang)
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
		return boards, nil, nil, false, nil
	}
	if limit <= 0 || limit > 100 {
		limit = 30
	}
	var firstBoard *source.BoardInfo
	for i := range boards {
		if boards[i].Kind != "playlists" {
			firstBoard = &boards[i]
			break
		}
	}
	if firstBoard == nil {
		return boards, nil, nil, false, nil
	}
	info, tracks, err := s.BoardTracks(ctx, firstBoard.ID, limit, 0, lang)
	if err != nil {
		if info.ID != "" {
			return boards, &info, nil, false, err
		}
		return boards, nil, nil, false, err
	}
	return boards, &info, tracks, s.BoardHasMore(info, len(tracks), limit), nil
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

