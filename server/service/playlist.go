package service

import (
	"context"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"path"
	"regexp"
	"strings"
	"time"

	"muziko/netx"
	"muziko/source"
)

const (
	maxPlaylistDetailItems = 500
	maxPlaylistDetailPages = 10
)

var (
	playlistURLRe      = regexp.MustCompile(`https?://[^\s<>'"\)\]]+`)
	playlistRedirectCl = netx.SafeProxyHTTPClient(8*time.Second, 8, 4*time.Second)
)

func clampPage(limit, offset, defLimit int) (int, int) {
	if limit <= 0 {
		limit = defLimit
	}
	return min(limit, 100), max(offset, 0)
}

// Playlists 拉取歌单广场、搜索歌单或已登录用户的个人歌单（带缓存）。
func (s *Service) Playlists(ctx context.Context, src, q string, mine bool, limit, offset int) ([]source.PlaylistSummary, bool, error) {
	if s.Providers == nil {
		return []source.PlaylistSummary{}, false, nil
	}
	limit, offset = clampPage(limit, offset, 30)
	type plListCache struct {
		List    []source.PlaylistSummary `json:"list"`
		HasMore bool                     `json:"hasMore"`
	}
	qNorm := strings.ToLower(strings.TrimSpace(q))
	scope, ttl := "pub", 15*time.Minute
	if mine {
		scope, ttl = "mine", 5*time.Minute
	} else if qNorm != "" {
		scope, ttl = "search", 5*time.Minute
	}
	key := fmt.Sprintf("pl:%s:%s:%s:%d:%d", scope, src, qNorm, limit, offset)
	if c, ok := cacheGetJSON[plListCache](s.Cache, key); ok && c.List != nil {
		return c.List, c.HasMore, nil
	}
	list, hasMore, err := s.Providers.Playlists(ctx, src, q, mine, limit, offset)
	if err != nil {
		return nil, false, err
	}
	if list == nil {
		list = []source.PlaylistSummary{}
	}
	if len(list) > 0 {
		cacheSetJSON(s.Cache, key, plListCache{List: list, HasMore: hasMore}, ttl)
	}
	return list, hasMore, nil
}

// PlaylistDetail 拉取在线歌单详情与分页曲目（带 15 分钟缓存并自动补齐封面与 VIP 可播态）。
func (s *Service) PlaylistDetail(ctx context.Context, src, id string, limit, offset int) (source.PlaylistSummary, []source.Track, int, bool, error) {
	if s.Providers == nil || strings.TrimSpace(src) == "" || strings.TrimSpace(id) == "" {
		return source.PlaylistSummary{}, nil, 0, false, source.ErrNotFound
	}
	limit, offset = clampPage(limit, offset, 50)
	type detailCache struct {
		Playlist source.PlaylistSummary `json:"playlist"`
		Tracks   []source.Track         `json:"tracks"`
		Total    int                    `json:"total"`
		HasMore  bool                   `json:"hasMore"`
	}
	key := fmt.Sprintf("pldetail:%s:%s:%d:%d", src, id, limit, offset)
	if c, ok := cacheGetJSON[detailCache](s.Cache, key); ok && c.Tracks != nil {
		s.Providers.FillCachedPics(c.Tracks)
		s.FillOnlineTracks(c.Tracks)
		return c.Playlist, c.Tracks, c.Total, c.HasMore, nil
	}
	pl, tracks, total, hasMore, err := s.Providers.PlaylistDetail(ctx, src, id, limit, offset)
	if err != nil {
		return source.PlaylistSummary{}, nil, 0, false, err
	}
	if tracks == nil {
		tracks = []source.Track{}
	}
	s.FillOnlineTracks(tracks)
	if len(tracks) > 0 {
		cacheSetJSON(s.Cache, key, detailCache{Playlist: pl, Tracks: tracks, Total: total, HasMore: hasMore}, 15*time.Minute)
	}
	return pl, tracks, total, hasMore, nil
}

// PlaylistDetailAll 自动按每页 100 首翻页拉取在线歌单曲目并按 RID 去重，上限与本地歌单（500 首）对齐。
func (s *Service) PlaylistDetailAll(ctx context.Context, src, id string, limit int) (source.PlaylistSummary, []source.Track, int, bool, error) {
	maxItems := min(max(limit, 1), maxPlaylistDetailItems)
	if maxItems <= 100 {
		return s.PlaylistDetail(ctx, src, id, maxItems, 0)
	}
	var (
		pl      source.PlaylistSummary
		all     []source.Track
		total   int
		hasMore bool
	)
	seen := make(map[string]struct{}, maxItems)
loop:
	for offset, pages := 0, 0; len(all) < maxItems && pages < maxPlaylistDetailPages; pages++ {
		pagePl, tracks, pageTotal, pageMore, err := s.PlaylistDetail(ctx, src, id, 100, offset)
		if err != nil {
			if len(all) > 0 && !errors.Is(err, context.Canceled) {
				hasMore = true
				break
			}
			return source.PlaylistSummary{}, nil, 0, false, err
		}
		if pl.ID == "" && pl.Name == "" {
			pl = pagePl
		} else if pl.Name == "" {
			pl.Name = pagePl.Name
		}
		total = max(total, pageTotal)
		added := 0
		for i, t := range tracks {
			if key := strings.ToLower(strings.TrimSpace(t.RID)); key != "" {
				if _, dup := seen[key]; dup {
					continue
				}
				seen[key] = struct{}{}
			}
			all = append(all, t)
			added++
			if len(all) >= maxItems {
				hasMore = pageMore || i+1 < len(tracks) || total > len(all)
				break loop
			}
		}
		if !pageMore || len(tracks) == 0 {
			break
		}
		if added == 0 {
			// {page} 分页源若上一页因过滤返回不足 100 首，非百对齐 offset 会重拉旧页；对齐到下一页再试一次。
			if offset%100 != 0 {
				offset = (offset/100 + 1) * 100
			} else {
				break
			}
		} else {
			offset += len(tracks)
		}
		if pages+1 >= maxPlaylistDetailPages {
			hasMore = true
			break
		}
	}
	total = max(total, len(all))
	if pl.Count < total {
		pl.Count = total
	}
	if all == nil {
		all = []source.Track{}
	}
	return pl, all, total, hasMore, nil
}

// ResolvePlaylistInput 从分享链接、短链或复制文案中提取歌单 URL 并匹配到对应音源与歌单 ID。
func (s *Service) ResolvePlaylistInput(ctx context.Context, input string) (string, string, error) {
	if s.Providers == nil {
		return "", "", source.ErrNotFound
	}
	raw := strings.TrimSpace(input)
	if raw == "" {
		return "", "", errors.New("请输入有效的歌单链接")
	}
	uStr := playlistURLRe.FindString(raw)
	if uStr == "" {
		uStr = raw
	}
	uStr = strings.TrimRight(uStr, ".,;!?，。；！？）】》")
	if src, id, ok := s.Providers.ResolvePlaylistURL(uStr); ok {
		return src, id, nil
	}
	parsed, err := url.Parse(uStr)
	if err != nil || (parsed.Scheme != "http" && parsed.Scheme != "https") || parsed.Host == "" || !s.Providers.IsPlaylistShortHost(parsed.Hostname()) {
		return "", "", errors.New("未识别到支持的歌单分享链接")
	}
	if err := netx.ValidateProxyURL(ctx, parsed); err != nil {
		return "", "", err
	}
	reqCtx, cancel := context.WithTimeout(ctx, 8*time.Second)
	defer cancel()
	req, err := http.NewRequestWithContext(reqCtx, http.MethodGet, parsed.String(), nil)
	if err != nil {
		return "", "", err
	}
	req.Header.Set("User-Agent", "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36")
	resp, err := playlistRedirectCl.Do(req)
	if err != nil {
		return "", "", fmt.Errorf("展开歌单短链失败: %w", err)
	}
	defer resp.Body.Close()
	_, _ = io.Copy(io.Discard, io.LimitReader(resp.Body, 4096))
	if resp.Request != nil && resp.Request.URL != nil {
		if src, id, ok := s.Providers.ResolvePlaylistURL(resp.Request.URL.String()); ok {
			return src, id, nil
		}
	}
	return "", "", errors.New("未识别到支持的歌单链接")
}

func (s *Service) sourceLabel(id, lang string) string {
	if s.Providers != nil {
		for _, m := range s.Providers.SourceMetas(lang) {
			if m.ID == id {
				if m.Short != "" {
					return m.Short
				}
				if m.Name != "" {
					return m.Name
				}
			}
		}
	}
	return strings.ToUpper(id)
}

func isEnLang(lang string) bool {
	return strings.HasPrefix(strings.ToLower(strings.TrimSpace(lang)), "en")
}

func trLang(lang, zh, en string) string {
	if isEnLang(lang) {
		return en
	}
	return zh
}

func formatExportMsg(lang, label string, res source.ExportPlaylistResult, dirDone, dirTotal int) string {
	skip := ""
	if res.Skipped > 0 {
		names := res.SkippedTitles[:min(len(res.SkippedTitles), 3)]
		skip = trLang(lang, fmt.Sprintf("，未匹配 %d 首", res.Skipped), fmt.Sprintf(", %d unmatched", res.Skipped))
		if len(names) > 0 {
			skip += trLang(lang, "（"+strings.Join(names, "、")+"）", " ("+strings.Join(names, ", ")+")")
		}
	}
	if dirTotal == 0 && res.Synced == 0 {
		if res.PlaylistID != "" {
			return trLang(lang, fmt.Sprintf("%s歌单已是最新，无新增曲目%s", label, skip), fmt.Sprintf("%s playlist is up to date (0 new)%s", label, skip))
		}
		return trLang(lang, fmt.Sprintf("未在%s匹配到可推送曲目%s", label, skip), fmt.Sprintf("No matching tracks found on %s%s", label, skip))
	}
	scope := ""
	if dirTotal > 0 {
		if res.Remaining > 0 {
			scope = trLang(lang, fmt.Sprintf("（%d/%d 个目录）", dirDone, dirTotal), fmt.Sprintf(" (%d/%d folders)", dirDone, dirTotal))
		} else {
			scope = trLang(lang, fmt.Sprintf("（%d 个目录）", dirDone), fmt.Sprintf(" (%d folders)", dirDone))
		}
	}
	if res.Remaining > 0 {
		return trLang(lang,
			fmt.Sprintf("已推至%s%s：成功 %d 首，剩余 %d 首因平台限流暂停，请稍后重试%s", label, scope, res.Synced, res.Remaining, skip),
			fmt.Sprintf("Pushed to %s%s: %d synced, %d paused by rate limit — retry later%s", label, scope, res.Synced, res.Remaining, skip))
	}
	return trLang(lang, fmt.Sprintf("已推至%s%s：成功 %d 首%s", label, scope, res.Synced, skip), fmt.Sprintf("Pushed to %s%s: %d synced%s", label, scope, res.Synced, skip))
}

// ExportPlaylist 将本地歌单单向推送至目标在线平台，并清理该平台用户歌单缓存。
func (s *Service) ExportPlaylist(ctx context.Context, targetSource, name string, tracks []source.ExportTrackInput, lang string) (source.ExportPlaylistResult, error) {
	if s.Providers == nil {
		return source.ExportPlaylistResult{}, source.ErrNotFound
	}
	res, err := s.Providers.ExportPlaylist(ctx, targetSource, name, tracks)
	if err != nil {
		return source.ExportPlaylistResult{}, err
	}
	res.Message = formatExportMsg(lang, s.sourceLabel(targetSource, lang), res, 0, 0)
	if s.Cache != nil {
		s.Cache.DeletePrefix("pl:mine:" + targetSource + ":")
		if res.PlaylistID != "" {
			s.Cache.DeletePrefix("pldetail:" + targetSource + ":" + res.PlaylistID + ":")
		}
	}
	return res, nil
}

// ExportOnlinePlaylist 拉取在线歌单曲目并单向推送至目标在线平台。
func (s *Service) ExportOnlinePlaylist(ctx context.Context, targetSource, fromSource, fromID, name, lang string) (source.ExportPlaylistResult, error) {
	if strings.EqualFold(strings.TrimSpace(fromSource), strings.TrimSpace(targetSource)) {
		return source.ExportPlaylistResult{}, errors.New(trLang(lang, "来源与目标平台相同", "Source and target platform are identical"))
	}
	pl, tracks, _, truncated, err := s.PlaylistDetailAll(ctx, fromSource, fromID, maxPlaylistDetailItems)
	if err != nil {
		return source.ExportPlaylistResult{}, err
	}
	items := make([]source.ExportTrackInput, 0, len(tracks))
	for _, t := range tracks {
		if strings.TrimSpace(t.RID) == "" || t.Kind == "radio" || t.Kind == "podcast" {
			continue
		}
		items = append(items, source.ExportTrackInput{Source: t.Source, RID: t.RID, Title: t.Title, Artist: t.Artist})
	}
	if len(items) == 0 {
		return source.ExportPlaylistResult{}, errors.New(trLang(lang, "该歌单暂无曲目", "Playlist is empty"))
	}
	res, err := s.ExportPlaylist(ctx, targetSource, ifEmpty(strings.TrimSpace(name), ifEmpty(strings.TrimSpace(pl.Name), trLang(lang, "歌单", "Playlist"))), items, lang)
	if err == nil && truncated {
		res.Message += trLang(lang, fmt.Sprintf("（仅前 %d 首）", len(items)), fmt.Sprintf(" (first %d only)", len(items)))
	}
	return res, err
}

func isPodcastDir(dir string) bool {
	d := strings.ToLower(strings.Trim(strings.TrimSpace(dir), "/"))
	return d == "播客" || d == "podcasts" || strings.HasPrefix(d, "播客/") || strings.HasPrefix(d, "podcasts/")
}

// ExportLibraryDir 将本地曲库指定目录（含 "*" 全部与 "." 根目录）按一/二级子目录复刻到目标平台歌单。
func (s *Service) ExportLibraryDir(ctx context.Context, targetSource, dir, lang string) (source.ExportPlaylistResult, error) {
	if s.Providers == nil || s.Library == nil {
		return source.ExportPlaylistResult{}, source.ErrNotFound
	}
	dir = strings.Trim(strings.TrimSpace(dir), "/")
	if dir == "" {
		dir = "."
	}
	if isPodcastDir(dir) {
		return source.ExportPlaylistResult{}, errors.New(trLang(lang, "播客目录不支持推送到音乐平台", "Podcast folders cannot be pushed to music platforms"))
	}
	allTracks, _, _, _, _, _ := s.LocalPage(0, 0, "", "", false)
	groups := make(map[string][]source.ExportTrackInput)
	var order []string
	prefix := dir + "/"
	for _, t := range allTracks {
		d := path.Dir(t.File)
		if isPodcastDir(d) || (dir != "*" && d != dir && (dir == "." || !strings.HasPrefix(d, prefix))) {
			continue
		}
		if p := strings.SplitN(d, "/", 3); len(p) == 3 {
			d = p[0] + "/" + p[1]
		}
		if _, ok := groups[d]; !ok {
			order = append(order, d)
		}
		groups[d] = append(groups[d], source.ExportTrackInput{Title: t.Title, Artist: t.Artist})
	}
	if len(order) == 0 {
		return source.ExportPlaylistResult{}, errors.New(trLang(lang, "该目录暂无曲目", "folder is empty"))
	}
	plName := func(k string) string {
		if k == "." {
			return trLang(lang, "曲库", "Library")
		}
		return path.Base(k)
	}
	if len(order) == 1 {
		return s.ExportPlaylist(ctx, targetSource, plName(order[0]), groups[order[0]], lang)
	}
	var total source.ExportPlaylistResult
	done, stopErr := 0, error(nil)
	for _, k := range order {
		r, err := s.ExportPlaylist(ctx, targetSource, plName(k), groups[k], lang)
		if err == nil {
			done++
			total.Synced, total.Skipped, total.Remaining = total.Synced+r.Synced, total.Skipped+r.Skipped, total.Remaining+r.Remaining
			for _, st := range r.SkippedTitles {
				if len(total.SkippedTitles) < 3 {
					total.SkippedTitles = append(total.SkippedTitles, st)
				}
			}
		} else if done == 0 {
			return source.ExportPlaylistResult{}, err
		} else {
			stopErr = err
		}
		if err != nil || r.Remaining > 0 {
			for _, rem := range order[done:] {
				total.Remaining += len(groups[rem])
			}
			break
		}
	}
	if stopErr != nil && !strings.Contains(stopErr.Error(), "风控") && !strings.Contains(stopErr.Error(), "频率") && !strings.Contains(stopErr.Error(), "限流") {
		total.Message = trLang(lang, fmt.Sprintf("已完成 %d/%d 个歌单，因错误中断：%s", done, len(order), stopErr.Error()), fmt.Sprintf("Completed %d/%d playlists, stopped: %s", done, len(order), stopErr.Error()))
		return total, nil
	}
	total.Message = formatExportMsg(lang, s.sourceLabel(targetSource, lang), total, done, len(order))
	return total, nil
}

// ExportProgress 返回指定在线平台当前的歌单推送实时进度与本地化文案（非阻塞）。
func (s *Service) ExportProgress(targetSource, lang string) source.ExportProgress {
	if s.Providers == nil {
		return source.ExportProgress{}
	}
	p := s.Providers.ExportProgress(targetSource)
	if !p.Active {
		return p
	}
	label, n := s.sourceLabel(targetSource, lang), ""
	if p.Name != "" {
		label += trLang(lang, "「"+p.Name+"」", " \""+p.Name+"\"")
	}
	if p.Total > 0 {
		n = fmt.Sprintf(" %d/%d", p.Done, p.Total)
	}
	var detail string
	switch p.Phase {
	case "matching":
		detail = trLang(lang, "匹配曲目"+ifEmpty(n, "中"), "Matching"+n)
	case "checking":
		detail = trLang(lang, "核对已有歌单", "Checking playlist")
	case "creating":
		detail = trLang(lang, "创建歌单", "Creating playlist")
	case "writing":
		detail = trLang(lang, "写入曲目"+ifEmpty(n, "中"), "Writing"+n)
	}
	if detail != "" {
		p.Message = trLang(lang, fmt.Sprintf("正在推至%s：%s…", label, detail), fmt.Sprintf("Pushing to %s: %s…", label, detail))
	} else {
		p.Message = trLang(lang, fmt.Sprintf("正在推至%s…", label), fmt.Sprintf("Pushing to %s…", label))
	}
	return p
}

func ifEmpty(s, fallback string) string {
	if s == "" {
		return fallback
	}
	return s
}
