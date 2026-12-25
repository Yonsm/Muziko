package source

import (
	"context"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"regexp"
	"sort"
	"strings"
	"sync"
	"time"

	"muziko/netx"
)

var probeHTTPClient = netx.SafeHTTPClient(4*time.Second, 32, 4*time.Second)

const (
	defaultPerSourceTimeout = 5 * time.Second
	defaultSearchTimeout    = 6 * time.Second
)

var (
	// ErrNoURL 表示该源暂不支持取链或未能获取到可用播放地址。
	ErrNoURL = errors.New("未获取到播放直链")
	// ErrRateLimited 表示上游平台触发限流，正处于冷却期。
	ErrRateLimited = errors.New("平台限流冷却中，请稍后再试")
	// ErrNotFound 表示未找到指定的音乐源或曲目。
	ErrNotFound = errors.New("未找到指定的音乐源")
	// ErrVIPRequired 表示该曲目为 VIP 专享，需开通或配置对应平台 VIP 账号。
	ErrVIPRequired = errors.New("该曲目为 VIP 专享，需开通或配置对应平台 VIP 账号")
	// ErrPayAlbumRequired 表示该曲目为数字专辑或付费专辑，无法直接免费播放。
	ErrPayAlbumRequired = errors.New("该曲目为付费专辑，当前暂无法播放")
	// ErrNoCopyright 表示该曲目因版权限制无法播放或已下架。
	ErrNoCopyright = errors.New("该曲目因版权限制暂无法播放")
)

// Track 表示在线音乐搜索或歌单摘要返回的统一条目元数据。
type Track struct {
	Kind        string `json:"kind,omitempty"` // ""(=online) | "playlist"
	Title       string `json:"title"`
	Artist      string `json:"artist"`
	Album       string `json:"album"`
	Duration    string `json:"duration"`
	Source      string `json:"source"`
	RID         string `json:"rid"`
	Pic         string `json:"pic,omitempty"`
	VIPTag      string `json:"vipTag,omitempty"`
	VIPPlayable bool   `json:"vipPlayable,omitempty"`
}

// BoardInfo 描述一个官方榜单或虚拟歌单入口的元信息。
type BoardInfo struct {
	ID     string `json:"id"`
	Name   string `json:"name"`
	Source string `json:"source"`
	BangID int    `json:"bangId"`
	Kind   string `json:"kind,omitempty"`
}

// PlaylistSummary 表示在线歌单的统一摘要元数据。
type PlaylistSummary struct {
	ID      string `json:"id"`
	Source  string `json:"source"`
	Name    string `json:"name"`
	Pic     string `json:"pic,omitempty"`
	Creator string `json:"creator,omitempty"`
	Count   int    `json:"count,omitempty"`
	Desc    string `json:"desc,omitempty"`
	DirID   string `json:"dirId,omitempty"`
}

// AsTrack 将歌单摘要编码为统一的 Track（kind="playlist"），供五端复用同一套列表模型。
func (p PlaylistSummary) AsTrack(lang string) Track {
	sub := p.Creator
	if p.Count > 0 {
		cnt := fmt.Sprintf("%d 首", p.Count)
		if isEnLang(lang) {
			cnt = fmt.Sprintf("%d tracks", p.Count)
		}
		if sub != "" {
			sub += " · " + cnt
		} else {
			sub = cnt
		}
	}
	return Track{Kind: "playlist", Source: p.Source, RID: p.ID, Title: p.Name, Artist: sub, Album: p.Desc, Pic: p.Pic}
}

// ExportTrackInput 表示导出歌单时的单条曲目输入。
type ExportTrackInput struct {
	Source string `json:"source,omitempty"`
	RID    string `json:"rid,omitempty"`
	Title  string `json:"title"`
	Artist string `json:"artist,omitempty"`
}

// ExportPlaylistResult 表示单向推送本地歌单到在线平台的结果。
type ExportPlaylistResult struct {
	PlaylistID    string   `json:"playlistId"`
	Name          string   `json:"name"`
	Created       bool     `json:"created"`
	Synced        int      `json:"synced"`
	Skipped       int      `json:"skipped"`
	SkippedTitles []string `json:"skippedTitles,omitempty"`
	Remaining     int      `json:"remaining,omitempty"`
	Message       string   `json:"message,omitempty"`
}

// ExportProgress 描述单向推送歌单/曲库时的实时进度快照。
type ExportProgress struct {
	Active  bool   `json:"active"`
	Source  string `json:"source,omitempty"`
	Name    string `json:"name,omitempty"`
	Phase   string `json:"phase,omitempty"` // matching | checking | creating | writing
	Done    int    `json:"done"`
	Total   int    `json:"total"`
	Message string `json:"message,omitempty"`
}

// OnlineRegistry 管理已注册的在线音乐源，支持服务级共享并发预算、超时降级搜索与跨源自动兜底。
type OnlineRegistry struct {
	mu               sync.RWMutex
	order            []string
	providers        map[string]*OnlineProvider
	tabOrder         []string
	libraryDisabled  bool
	sem              chan struct{}
	perSourceTimeout time.Duration
	searchTimeout    time.Duration
}

// NewOnlineRegistry 创建空的音乐源注册表。
func NewOnlineRegistry() *OnlineRegistry {
	return &OnlineRegistry{
		providers:        make(map[string]*OnlineProvider),
		sem:              make(chan struct{}, 4),
		perSourceTimeout: defaultPerSourceTimeout,
		searchTimeout:    defaultSearchTimeout,
	}
}

// SetTabOrder 记录当前配置声明的动态页签顺序（order 字段）及是否禁用本地曲库。
func (r *OnlineRegistry) SetTabOrder(order []string, libraryDisabled bool) {
	r.mu.Lock()
	r.tabOrder = append([]string(nil), order...)
	r.libraryDisabled = libraryDisabled
	r.mu.Unlock()
}

// LibraryDisabled 返回当前配置是否禁用了本地曲库。
func (r *OnlineRegistry) LibraryDisabled() bool {
	r.mu.RLock()
	defer r.mu.RUnlock()
	return r.libraryDisabled
}

// TabOrder 返回当前配置声明的动态页签顺序副本。
func (r *OnlineRegistry) TabOrder() []string {
	r.mu.RLock()
	defer r.mu.RUnlock()
	return append([]string(nil), r.tabOrder...)
}

// SetMaxConcurrency 设置服务级共享上游并发上限（适配 R1/路由器低内存场景）。
func (r *OnlineRegistry) SetMaxConcurrency(n int) {
	if n <= 0 {
		n = 4
	}
	r.mu.Lock()
	r.sem = make(chan struct{}, n)
	r.mu.Unlock()
}

func (r *OnlineRegistry) acquire(ctx context.Context) (chan struct{}, error) {
	r.mu.RLock()
	sem := r.sem
	r.mu.RUnlock()
	select {
	case sem <- struct{}{}:
		return sem, nil
	case <-ctx.Done():
		return nil, ctx.Err()
	}
}

// SetSearchTimeouts 设置单源超时与多源聚合总截止时间。
func (r *OnlineRegistry) SetSearchTimeouts(perSource, total time.Duration) {
	r.mu.Lock()
	if perSource > 0 {
		r.perSourceTimeout = perSource
	}
	if total > 0 {
		r.searchTimeout = total
	}
	r.mu.Unlock()
}

// Register 注册一个在线音乐源。
func (r *OnlineRegistry) Register(p *OnlineProvider) {
	if p == nil {
		return
	}
	r.mu.Lock()
	defer r.mu.Unlock()
	name := p.Name()
	if _, exists := r.providers[name]; !exists {
		r.order = append(r.order, name)
	}
	r.providers[name] = p
}

// ReplaceAll 原子替换全部在线音乐源实例（供动态音源热重载使用）。
func (r *OnlineRegistry) ReplaceAll(providers []*OnlineProvider) {
	r.mu.Lock()
	defer r.mu.Unlock()
	r.order = make([]string, 0, len(providers))
	r.providers = make(map[string]*OnlineProvider, len(providers))
	for _, p := range providers {
		if p == nil {
			continue
		}
		name := p.Name()
		if _, exists := r.providers[name]; !exists {
			r.order = append(r.order, name)
		}
		r.providers[name] = p
	}
}

// Get 按名称获取音乐源。
func (r *OnlineRegistry) Get(name string) (*OnlineProvider, bool) {
	r.mu.RLock()
	defer r.mu.RUnlock()
	p, ok := r.providers[name]
	return p, ok
}

// Names 返回按注册顺序排列的音乐源名称列表。
func (r *OnlineRegistry) Names() []string {
	r.mu.RLock()
	defer r.mu.RUnlock()
	out := make([]string, len(r.order))
	copy(out, r.order)
	return out
}

// Search 在指定源或全部已注册源中并发执行搜索，单源失败不阻断其他源。
func (r *OnlineRegistry) Search(ctx context.Context, source, q string, limit int) ([]Track, map[string]string) {
	tracks, errs, _ := r.SearchDetailed(ctx, source, q, limit)
	return tracks, errs
}

// SearchDetailed 在服务级共享并发预算与总截止时间下执行搜索，超时时立即返回已有结果及未完成音源列表。
func (r *OnlineRegistry) SearchDetailed(ctx context.Context, source, q string, limit int) ([]Track, map[string]string, []string) {
	tracks, errs, incomplete, _ := r.SearchDetailedPage(ctx, source, q, limit, 0)
	strErrs := make(map[string]string, len(errs))
	for k, v := range errs {
		if v != nil {
			strErrs[k] = v.Error()
		}
	}
	return tracks, strErrs, incomplete
}

// SearchDetailedPage 在服务级共享并发预算与总截止时间下执行分页搜索，返回结果、原始错误、未完成音源及是否还有下一页。
func (r *OnlineRegistry) SearchDetailedPage(ctx context.Context, source, q string, limit, offset int) ([]Track, map[string]error, []string, bool) {
	if limit <= 0 {
		limit = 30
	}
	if limit > 50 {
		limit = 50
	}
	if offset < 0 {
		offset = 0
	}

	r.mu.RLock()
	var targets []*OnlineProvider
	if source != "" {
		if p, ok := r.providers[source]; ok {
			targets = append(targets, p)
		}
	} else {
		for _, name := range r.order {
			p := r.providers[name]
			if p.src.Solo && len(r.order) > 1 {
				continue
			}
			targets = append(targets, p)
		}
	}
	perTimeout := r.perSourceTimeout
	totalTimeout := r.searchTimeout
	r.mu.RUnlock()

	errs := make(map[string]error)
	if len(targets) == 0 {
		if source != "" {
			errs[source] = fmt.Errorf("未知音乐源: %s", source)
		}
		return []Track{}, errs, nil, false
	}

	if perTimeout <= 0 {
		perTimeout = defaultPerSourceTimeout
	}
	if totalTimeout <= 0 {
		totalTimeout = defaultSearchTimeout
	}

	searchCtx, cancel := context.WithTimeout(ctx, totalTimeout)
	defer cancel()

	perLimit := min(limit, 30)
	perOffset := offset
	capTotal := limit
	if len(targets) > 1 {
		perLimit = min(max((limit+len(targets)-1)/len(targets), 1), 15)
		perOffset = (offset / limit) * perLimit
		capTotal = max(limit, perLimit*len(targets))
	}

	type result struct {
		idx    int
		name   string
		tracks []Track
		err    error
	}
	ch := make(chan result, len(targets))
	for i, p := range targets {
		go func(idx int, prov *OnlineProvider) {
			name := prov.Name()
			sem, err := r.acquire(searchCtx)
			if err != nil {
				ch <- result{idx: idx, name: name, err: err}
				return
			}
			defer func() { <-sem }()
			pCtx, pCancel := context.WithTimeout(searchCtx, perTimeout)
			defer pCancel()
			// 即使源忽略取消也按时结束等待，但直到上游实际返回才归还名额。
			stop := context.AfterFunc(pCtx, func() { ch <- result{idx: idx, name: name, err: pCtx.Err()} })
			tr, err := prov.SearchPage(pCtx, q, perLimit, perOffset)
			if stop() {
				if pCtx.Err() != nil {
					err = pCtx.Err()
					tr = nil
				}
				ch <- result{idx: idx, name: name, tracks: tr, err: err}
			}
		}(i, p)
	}

	results := make([]result, len(targets))
collect:
	for range targets {
		var res result
		select {
		case res = <-ch:
		case <-searchCtx.Done():
			// 截止与快源提交结果可能同时就绪，保留通道内已完成的结果。
			select {
			case res = <-ch:
			default:
				break collect
			}
		}
		results[res.idx] = res
	}

	var incomplete []string
	hasMore := false
	moreThreshold := max(perLimit*2/3, 1)
	for i, p := range targets {
		if results[i].name == "" {
			name := p.Name()
			incomplete = append(incomplete, name)
			errs[name] = context.DeadlineExceeded
			continue
		}
		res := results[i]
		if res.err != nil {
			errs[res.name] = res.err
			if errors.Is(res.err, context.DeadlineExceeded) || errors.Is(res.err, context.Canceled) {
				incomplete = append(incomplete, res.name)
			}
		} else if p.SearchPagination() && len(res.tracks) >= moreThreshold {
			hasMore = true
		}
	}

	// 交错合并已完成音源结果，避免单个源霸占前排。
	all := make([]Track, 0, capTotal)
	for pos := 0; len(all) < capTotal; pos++ {
		progressed := false
		for _, res := range results {
			if pos < len(res.tracks) {
				all = append(all, res.tracks[pos])
				progressed = true
				if len(all) >= capTotal {
					break
				}
			}
		}
		if !progressed {
			break
		}
	}
	return all, errs, incomplete, hasMore
}

// URL 调用指定源获取播放直链；失败时依次尝试外部音源与跨源自动兜底。
func (r *OnlineRegistry) URL(ctx context.Context, source, rid, quality string) (string, error) {
	return r.URLWithMeta(ctx, source, rid, quality, "", "")
}

// URLWithMeta 调用指定源获取播放直链，支持传入歌名与歌手以在原源失败时实现精准跨源自动兜底。
func (r *OnlineRegistry) URLWithMeta(ctx context.Context, source, rid, quality string, hintTitle, hintArtist string) (string, error) {
	p, ok := r.Get(source)
	if !ok {
		return "", fmt.Errorf("%w: %s", ErrNotFound, source)
	}

	finalize := func(u string) (string, error) {
		u = preferHTTPS(u)
		hosts := r.matchCDNHosts(u)
		if len(hosts) == 0 {
			return u, nil
		}
		hdrs := r.PlaybackHeaders(source, u)
		if probeAudioURL(ctx, u, hdrs) {
			return u, nil
		}
		// 个别 CDN 节点对当前网络返回 403 时，尝试同签名备用节点。
		if alt := tryAltCDNHost(ctx, u, hosts, hdrs); alt != "" {
			return alt, nil
		}
		// 换节点仍不可播时，尝试其他来源的直链。
		if fb := r.crossFallbackWithMeta(ctx, source, rid, p, hintTitle, hintArtist); fb != "" {
			return r.fixCDNHost(ctx, fb), nil
		}
		return u, nil
	}

	// 部分音源未登录或令牌已失效时优先跨源拿完整曲；已登录且令牌有效/未测时先走本源，失败再跨源兜底。
	preferCross := p.src.Cross && (!p.HasCookie() || p.VIPStatus().State == "invalid")
	if preferCross {
		if u := r.crossFallbackWithMeta(ctx, source, rid, p, hintTitle, hintArtist); u != "" {
			return finalize(u)
		}
	}

	sem, semErr := r.acquire(ctx)
	if semErr != nil {
		return "", semErr
	}
	u, err := p.URLWithHint(ctx, rid, quality, hintTitle, hintArtist)
	<-sem
	if err == nil && isHTTPURL(u) {
		return finalize(u)
	}

	// 原源失败（VIP、限流或无链）时，尝试其他已注册的跨源匹配器兜底。
	if !preferCross {
		if fallbackURL := r.crossFallbackWithMeta(ctx, source, rid, p, hintTitle, hintArtist); fallbackURL != "" {
			return finalize(fallbackURL)
		}
	}
	if err == nil {
		err = ErrNoURL
	}
	return "", err
}

// preferHTTPS 把明文直链升级为 https：各平台 CDN 均支持，可避免浏览器混合内容拦截，
// 从而不需要服务端代理转发音频。
func preferHTTPS(raw string) string {
	if strings.HasPrefix(raw, "http://") {
		return "https://" + strings.TrimPrefix(raw, "http://")
	}
	return raw
}

func (r *OnlineRegistry) crossFallbackWithMeta(ctx context.Context, source, rid string, origin *OnlineProvider, hintTitle, hintArtist string) string {
	title, artist := hintTitle, hintArtist

	if title == "" {
		if meta, found := origin.LookupMeta(rid); found && meta.Title != "" {
			title = meta.Title
			if artist == "" {
				artist = meta.Artist
			}
		}
	}

	if title == "" {
		return ""
	}

	r.mu.RLock()
	candidates := make([]*OnlineProvider, 0, len(r.order))
	for _, name := range r.order {
		if name == source {
			continue
		}
		if cand, exists := r.providers[name]; exists && !cand.src.Solo &&
			(cand.src.Remote != "" || (cand.src.Ops.Search != nil && cand.src.Ops.URL != nil)) {
			candidates = append(candidates, cand)
		}
	}
	perTimeout := r.perSourceTimeout
	r.mu.RUnlock()
	if len(candidates) == 0 {
		return ""
	}
	if perTimeout <= 0 {
		perTimeout = defaultPerSourceTimeout
	}

	targetArtist := artist
	// UP 主名称等非规范歌手字段跨源匹配常规曲库时置空可提高命中率。
	if origin.src.Loose {
		targetArtist = ""
	}

	fbCtx, fbCancel := context.WithTimeout(ctx, 8*time.Second)
	defer fbCancel()

	resCh := make(chan string, 1)
	var wg sync.WaitGroup
	for _, cand := range candidates {
		wg.Add(1)
		go func(c *OnlineProvider) {
			defer wg.Done()
			sem, semErr := r.acquire(fbCtx)
			if semErr != nil {
				return
			}
			defer func() { <-sem }()
			pCtx, pCancel := context.WithTimeout(fbCtx, perTimeout)
			defer pCancel()
			if u, err := c.MatchURL(pCtx, title, targetArtist); err == nil && isHTTPURL(u) {
				select {
				case resCh <- u:
				default:
				}
			}
		}(cand)
	}
	go func() {
		wg.Wait()
		close(resCh)
	}()

	select {
	case u, ok := <-resCh:
		if ok {
			return u
		}
	case <-fbCtx.Done():
	}
	return ""
}

// matchCDNHosts 判断直链域名是否匹配任一已配置音源的备用 CDN 节点域，命中则返回其备用主机列表。
func (r *OnlineRegistry) matchCDNHosts(raw string) []string {
	u, err := url.Parse(raw)
	if err != nil || u.Host == "" {
		return nil
	}
	host := strings.ToLower(u.Hostname())
	r.mu.RLock()
	defer r.mu.RUnlock()
	for _, name := range r.order {
		p := r.providers[name]
		if p == nil || len(p.src.Hosts) < 2 {
			continue
		}
		for _, h := range p.src.Hosts {
			base := strings.ToLower(strings.TrimSpace(h))
			if base == "" {
				continue
			}
			if strings.Count(base, ".") >= 2 {
				if dot := strings.IndexByte(base, '.'); dot > 0 {
					suffix := base[dot:]
					if host == base || strings.HasSuffix(host, suffix) {
						return p.src.Hosts
					}
				}
			} else if host == base || strings.HasSuffix(host, "."+base) {
				return p.src.Hosts
			}
		}
	}
	return nil
}

// fixCDNHost 对声明了备用 CDN 节点的直链做可用性修正：换节点，失败则原样返回。
func (r *OnlineRegistry) fixCDNHost(ctx context.Context, raw string) string {
	hosts := r.matchCDNHosts(raw)
	if len(hosts) == 0 {
		return raw
	}
	hdrs := r.PlaybackHeaders("", raw)
	if probeAudioURL(ctx, raw, hdrs) {
		return raw
	}
	if alt := tryAltCDNHost(ctx, raw, hosts, hdrs); alt != "" {
		return alt
	}
	return raw
}

// tryAltCDNHost 在同签名直链上按配置顺序尝试可用的备用 CDN 节点。
func tryAltCDNHost(ctx context.Context, raw string, hosts []string, headers map[string]string) string {
	u, err := url.Parse(raw)
	if err != nil || u.Host == "" {
		return ""
	}
	for _, host := range hosts {
		alt := *u
		alt.Host = host
		candidate := alt.String()
		if probeAudioURL(ctx, candidate, headers) {
			return candidate
		}
	}
	return ""
}

// probeAudioURL 快速验证直链是否可播放（Range 0-0），透传音源声明的防盗链播放头。
func probeAudioURL(ctx context.Context, raw string, headers map[string]string) bool {
	if !isHTTPURL(raw) {
		return false
	}
	reqCtx, cancel := context.WithTimeout(ctx, 4*time.Second)
	defer cancel()
	req, err := http.NewRequestWithContext(reqCtx, http.MethodGet, raw, nil)
	if err != nil {
		return false
	}
	req.Header.Set("User-Agent", defaultBrowserUA)
	for k, v := range headers {
		if k != "" && v != "" {
			req.Header.Set(k, v)
		}
	}
	req.Header.Set("Range", "bytes=0-0")
	resp, err := probeHTTPClient.Do(req)
	if err != nil {
		return false
	}
	defer resp.Body.Close()
	_, _ = io.Copy(io.Discard, io.LimitReader(resp.Body, 64))
	return resp.StatusCode == http.StatusOK || resp.StatusCode == http.StatusPartialContent
}

// Lyric 获取指定曲目的歌词；若原源不支持，自动按曲目元数据跨源查找歌词。
func (r *OnlineRegistry) Lyric(ctx context.Context, source, rid string) (string, error) {
	if p, ok := r.Get(source); ok {
		if lrc, err := p.Lyric(ctx, rid); err == nil && lrc != "" {
			return lrc, nil
		}
		if meta, found := p.LookupMeta(rid); found && meta.Title != "" {
			q := meta.Title
			if !p.src.Loose && meta.Artist != "" {
				q = meta.Artist + " " + meta.Title
			}
			return r.LyricByQuery(ctx, q)
		}
	}
	return "", ErrNotFound
}

// LyricByQuery 按关键词（歌名/歌手）跨源查找 LRC 歌词，适用于本地曲库或无内置歌词的音源。
func (r *OnlineRegistry) LyricByQuery(ctx context.Context, q string) (string, error) {
	r.mu.RLock()
	var targets []*OnlineProvider
	for _, name := range r.order {
		if p, ok := r.providers[name]; ok {
			targets = append(targets, p)
		}
	}
	r.mu.RUnlock()

	for _, p := range targets {
		tracks, errs := r.Search(ctx, p.Name(), q, 3)
		if len(errs) != 0 || len(tracks) == 0 {
			continue
		}
		for _, tr := range tracks {
			if lrc, err := p.Lyric(ctx, tr.RID); err == nil && lrc != "" {
				return lrc, nil
			}
		}
	}
	return "", ErrNotFound
}

// Pic 获取指定曲目的封面地址；若原源无封面，自动按曲目元数据跨源补全。
func (r *OnlineRegistry) Pic(ctx context.Context, source, rid string) (string, error) {
	if p, ok := r.Get(source); ok {
		if meta, found := p.LookupMeta(rid); found && isHTTPURL(meta.Pic) {
			return meta.Pic, nil
		}
		if pic, err := p.Pic(ctx, rid); err == nil && isHTTPURL(pic) {
			return pic, nil
		}
		if meta, found := p.LookupMeta(rid); found && meta.Title != "" {
			q := meta.Title
			if !p.src.Loose && meta.Artist != "" {
				q = meta.Artist + " " + meta.Title
			}
			return r.PicByQuery(ctx, q)
		}
	}
	return "", ErrNotFound
}

// PicByQuery 按关键词跨源查找专辑封面地址。
func (r *OnlineRegistry) PicByQuery(ctx context.Context, q string) (string, error) {
	r.mu.RLock()
	var targets []*OnlineProvider
	for _, name := range r.order {
		if p, ok := r.providers[name]; ok {
			targets = append(targets, p)
		}
	}
	r.mu.RUnlock()

	for _, p := range targets {
		tracks, errs := r.Search(ctx, p.Name(), q, 3)
		if len(errs) != 0 {
			continue
		}
		for _, tr := range tracks {
			if isHTTPURL(tr.Pic) {
				return tr.Pic, nil
			}
		}
	}
	return "", ErrNotFound
}

// FillCachedPics 仅对封面为空的曲目从内存封面缓存快速补齐封面。
func (r *OnlineRegistry) FillCachedPics(tracks []Track) {
	var lastSrc string
	var lastProv *OnlineProvider
	for i := range tracks {
		if tracks[i].Pic != "" || tracks[i].Source == "" || tracks[i].RID == "" {
			continue
		}
		if tracks[i].Source != lastSrc {
			lastSrc = tracks[i].Source
			lastProv, _ = r.Get(lastSrc)
		}
		if lastProv != nil {
			if pic, ok := lastProv.LookupPic(tracks[i].RID); ok {
				tracks[i].Pic = pic
			}
		}
	}
}

// Boards 按语言返回所有已注册榜单提供者的官方榜单列表。
func (r *OnlineRegistry) Boards(lang string) []BoardInfo {
	r.mu.RLock()
	defer r.mu.RUnlock()
	var out []BoardInfo
	for _, name := range r.order {
		out = append(out, r.providers[name].Boards(lang)...)
	}
	return out
}

// FindBoard 按榜单 ID 与语言单点查找榜单元数据。
func (r *OnlineRegistry) FindBoard(boardID, lang string) (BoardInfo, bool) {
	r.mu.RLock()
	defer r.mu.RUnlock()
	_, info, ok := r.findBoardLocked(boardID, lang, true)
	return info, ok
}

func (r *OnlineRegistry) findBoardLocked(boardID, lang string, allowPlaylists bool) (*OnlineProvider, BoardInfo, bool) {
	for _, name := range r.order {
		bp := r.providers[name]
		if info, ok := bp.FindBoard(boardID, lang); ok {
			if !allowPlaylists && info.Kind == "playlists" {
				continue
			}
			return bp, info, true
		}
	}
	return nil, BoardInfo{}, false
}

// BoardTracks 按榜单 ID 拉取曲目列表，并按请求语言填充榜单名称。
func (r *OnlineRegistry) BoardTracks(ctx context.Context, boardID string, limit int, offset int, lang string) (BoardInfo, []Track, error) {
	r.mu.RLock()
	targetBP, targetInfo, ok := r.findBoardLocked(boardID, lang, false)
	r.mu.RUnlock()

	if !ok {
		return BoardInfo{}, nil, ErrNotFound
	}
	sem, semErr := r.acquire(ctx)
	if semErr != nil {
		return BoardInfo{}, nil, semErr
	}
	defer func() { <-sem }()
	tracks, err := targetBP.BoardTracks(ctx, targetInfo.BangID, limit, offset)
	return targetInfo, tracks, err
}

// SetVIPUserID 同步指定在线音源的登录用户 ID（供用户歌单等接口使用）。
func (r *OnlineRegistry) SetVIPUserID(platform, uid string) {
	if p, ok := r.Get(platform); ok {
		p.SetUserID(uid)
	}
}

func (r *OnlineRegistry) withProvider(ctx context.Context, src string, fn func(*OnlineProvider) error) error {
	p, ok := r.Get(src)
	if !ok {
		return ErrNotFound
	}
	sem, err := r.acquire(ctx)
	if err != nil {
		return err
	}
	defer func() { <-sem }()
	return fn(p)
}

// Playlists 拉取指定音源的歌单广场、搜索歌单或已登录用户的个人歌单。
func (r *OnlineRegistry) Playlists(ctx context.Context, source, q string, mine bool, limit, offset int) (out []PlaylistSummary, hasMore bool, err error) {
	if limit <= 0 {
		limit = 30
	}
	limit, offset, q = min(limit, 100), max(offset, 0), strings.TrimSpace(q)
	err = r.withProvider(ctx, source, func(p *OnlineProvider) error {
		var e error
		if mine {
			out, hasMore, e = p.UserPlaylists(ctx, limit, offset)
		} else if q != "" {
			out, hasMore, e = p.SearchPlaylists(ctx, q, limit, offset)
		} else {
			out, hasMore, e = p.Playlists(ctx, limit, offset)
		}
		return e
	})
	return
}

// PlaylistDetail 获取指定在线歌单的元信息与分页曲目列表。
func (r *OnlineRegistry) PlaylistDetail(ctx context.Context, source, id string, limit, offset int) (pl PlaylistSummary, tracks []Track, total int, hasMore bool, err error) {
	err = r.withProvider(ctx, source, func(p *OnlineProvider) error {
		var e error
		pl, tracks, total, hasMore, e = p.PlaylistDetail(ctx, id, limit, offset)
		return e
	})
	return
}

// ResolvePlaylistURL 按各在线源声明的 resolve.pattern 匹配歌单 URL。
func (r *OnlineRegistry) ResolvePlaylistURL(rawURL string) (string, string, bool) {
	r.mu.RLock()
	defer r.mu.RUnlock()
	for _, name := range r.order {
		if p := r.providers[name]; p != nil {
			if id, ok := p.MatchPlaylistURL(rawURL); ok {
				return p.Name(), id, true
			}
		}
	}
	return "", "", false
}

// IsPlaylistShortHost 判断主机名是否属于任一在线源声明的歌单短链域名。
func (r *OnlineRegistry) IsPlaylistShortHost(host string) bool {
	if host = strings.ToLower(strings.TrimSpace(host)); host == "" {
		return false
	}
	r.mu.RLock()
	defer r.mu.RUnlock()
	for _, name := range r.order {
		if p := r.providers[name]; p != nil && p.MatchPlaylistShortHost(host) {
			return true
		}
	}
	return false
}

// ExportPlaylist 将本地歌单曲目单向推送至指定在线平台（内部已有单源串行 exportSem，不长占全局 r.sem）。
func (r *OnlineRegistry) ExportPlaylist(ctx context.Context, targetSource, name string, tracks []ExportTrackInput) (ExportPlaylistResult, error) {
	p, ok := r.Get(targetSource)
	if !ok {
		return ExportPlaylistResult{}, ErrNotFound
	}
	return p.ExportPlaylist(ctx, name, tracks)
}

// ExportProgress 返回指定在线平台当前的歌单推送实时进度（非阻塞）。
func (r *OnlineRegistry) ExportProgress(targetSource string) ExportProgress {
	if p, ok := r.Get(targetSource); ok {
		return p.ExportProgress()
	}
	return ExportProgress{}
}

// VIPStatus 表示音源会员的对外状态（不含 Cookie）。
type VIPStatus struct {
	State     string `json:"tokenState,omitempty"`
	Reason    string `json:"tokenReason,omitempty"`
	CheckedAt int64  `json:"checkedAt,omitempty"`
}

var (
	verReInst    = regexp.MustCompile(`(?i)伴奏|纯音乐|instrumental|inst\.|无人声|karaoke|消音`)
	verRePreview = regexp.MustCompile(`(?i)片段|30秒|试听|铃声|preview`)
	verReCover   = regexp.MustCompile(`(?i)翻唱|cover|网友改编|粉丝合唱|改编版`)
	verReRemix   = regexp.MustCompile(`(?i)dj|remix|电音|合成|electro`)
	verReInstr   = regexp.MustCompile(`(?i)钢琴|吉他|小提琴|古筝|二胡|清唱|acapella|八音盒|口琴|翻弹`)
	verReLive    = regexp.MustCompile(`(?i)live|现场|演唱会|音乐会|巡演|音乐节|综艺|节目|歌手`)
	stemParenRe  = regexp.MustCompile(`[（(].*$`)
)

func verPenalty(name string) int {
	p := 0
	if verReInst.MatchString(name) {
		p += 16
	}
	if verRePreview.MatchString(name) {
		p += 14
	}
	if verReCover.MatchString(name) {
		p += 11
	}
	if verReRemix.MatchString(name) {
		p += 9
	}
	if verReInstr.MatchString(name) {
		p += 7
	}
	if verReLive.MatchString(name) {
		p += 4
	}
	return p
}

func normStem(s string) string {
	s = strings.ToLower(strings.Join(strings.Fields(s), ""))
	return stemParenRe.ReplaceAllString(s, "")
}

func normCompact(s string) string {
	return strings.ToLower(strings.Join(strings.Fields(s), ""))
}

type scoredTrack struct {
	track Track
	score int
}

func rankMatchedTracks(seen map[string]Track, title, artist string, missTitle, partTitle, missArtist int) []scoredTrack {
	targetTitle := normStem(title)
	targetArtist := normCompact(artist)
	cands := make([]scoredTrack, 0, len(seen))
	for _, it := range seen {
		nt := normStem(it.Title)
		s := missTitle
		if nt == targetTitle {
			s = 0
		} else if strings.Contains(nt, targetTitle) || strings.Contains(targetTitle, nt) {
			s = partTitle
		}
		if targetArtist != "" {
			na, ntFull := normCompact(it.Artist), normCompact(it.Title)
			if !strings.Contains(na, targetArtist) && !strings.Contains(targetArtist, na) && !strings.Contains(ntFull, targetArtist) {
				s += missArtist
			}
		}
		s += verPenalty(it.Title + " " + it.Album)
		cands = append(cands, scoredTrack{track: it, score: s})
	}
	sort.Slice(cands, func(i, j int) bool {
		return cands[i].score < cands[j].score || (cands[i].score == cands[j].score && cands[i].track.RID < cands[j].track.RID)
	})
	return cands
}

// RankTracks 按歌名与歌手贴近度对候选曲目排序。
func RankTracks(seen map[string]Track, title, artist string) []Track {
	cands := rankMatchedTracks(seen, title, artist, 10, 2, 6)
	out := make([]Track, len(cands))
	for i, c := range cands {
		out[i] = c.track
	}
	return out
}

// SourceMeta 是暴露给 Web 与原生客户端的轻量音源元数据，随 /rpc/health 按请求语言返回。
type SourceMeta struct {
	ID                string   `json:"id"`
	Kind              string   `json:"kind,omitempty"`
	Name              string   `json:"name"`
	Short             string   `json:"short"`
	Region            bool     `json:"region,omitempty"`
	Regions           []string `json:"regions,omitempty"`
	Remote            bool     `json:"remote,omitempty"`
	LoginMode         string   `json:"loginMode,omitempty"`
	LoginURL          string   `json:"loginUrl,omitempty"`
	MobileURL         string   `json:"mobileUrl,omitempty"`
	SupportsQR        bool     `json:"supportsQr,omitempty"`
	LoginKeys         []string `json:"loginKeys,omitempty"`
	LoginNeed         []string `json:"loginNeed,omitempty"`
	ManualHint        string   `json:"manualHint,omitempty"`
	HasPlaylists      bool     `json:"hasPlaylists,omitempty"`
	HasUserPlaylists  bool     `json:"hasUserPlaylists,omitempty"`
	CanExportPlaylist bool     `json:"canExportPlaylist,omitempty"`
	Proxy             bool     `json:"proxy,omitempty"`
	PlaylistName      string   `json:"playlistName,omitempty"`
}

// BoardPagination 返回指定音源的官方榜单是否支持分页。
func (r *OnlineRegistry) BoardPagination(id string) bool {
	p, ok := r.Get(id)
	return ok && p.BoardPagination()
}

// SourceMetas 按注册顺序与语言返回全部在线音源的轻量元数据。
func (r *OnlineRegistry) SourceMetas(lang string) []SourceMeta {
	r.mu.RLock()
	defer r.mu.RUnlock()
	out := make([]SourceMeta, 0, len(r.order))
	for _, name := range r.order {
		if p, ok := r.providers[name]; ok {
			out = append(out, p.Meta(lang))
		}
	}
	return out
}

// PlaybackHeaders 根据音源与直链 URL 汇总客户端直连播放所需的 HTTP 请求头。
func (r *OnlineRegistry) PlaybackHeaders(source, targetURL string) map[string]string {
	r.mu.RLock()
	defer r.mu.RUnlock()
	if p, ok := r.providers[source]; ok {
		if h := p.PlaybackHeaders(source, targetURL); len(h) > 0 {
			return h
		}
	}
	for _, name := range r.order {
		if name == source {
			continue
		}
		if p, ok := r.providers[name]; ok {
			if h := p.PlaybackHeaders(source, targetURL); len(h) > 0 {
				return h
			}
		}
	}
	return nil
}
