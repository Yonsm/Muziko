package source

import (
	"bytes"
	"context"
	"encoding/json"
	"encoding/xml"
	"errors"
	"fmt"
	"html"
	"io"
	"net/http"
	"net/url"
	"slices"
	"strconv"
	"strings"
	"sync"
	"time"

	"muziko/netx"
)

const (
	podcastHTTPTimeout     = 30 * time.Second
	podcastCacheTTL        = 30 * time.Minute
	podcastMaxEpisodes     = 30
	podcastMaxCacheEntries = 64
)

// PodcastSpec 描述一个动态播客子源。
type PodcastSpec struct {
	ID        string
	Name      string
	Order     int
	HasRegion bool
	Regions   []string
	Boards    func(s *PodcastService, ctx context.Context, country, genre string, limit int) ([]Feed, []FeedBoard, error)
	Discover  func(s *PodcastService, ctx context.Context, country, keyword string, limit int) ([]Feed, error)
}

// ErrRestrictedURL 表示目标播客地址不符合协议校验规则（仅允许非空主机的 http/https 地址）。
var ErrRestrictedURL = netx.ErrRestrictedURL

// Feed 描述一个公开播客 RSS 订阅源。
type Feed struct {
	ID         string `json:"id"`
	Name       string `json:"name"`
	Category   string `json:"category"`
	CategoryEn string `json:"-"`
	URL        string `json:"url"`
	Pic        string `json:"pic,omitempty"`
	Source     string `json:"source,omitempty"`
}

// Episode 表示播客中的单期音频节目。
type Episode struct {
	Key      string `json:"key,omitempty"`
	Title    string `json:"title"`
	Artist   string `json:"artist"`
	Duration string `json:"duration"`
	PubDate  string `json:"pubDate,omitempty"`
	AudioURL string `json:"audioUrl"`
	Pic      string `json:"pic,omitempty"`
}

// PodcastService 管理播客 RSS 清单并提供流式 XML 解析与轻量内存缓存。
type PodcastService struct {
	client *http.Client

	mu      sync.RWMutex
	sources []PodcastSpec
	feeds   []Feed
	epCache *TTLCache[[]Episode]
}

// NewPodcastService 创建播客服务。
func NewPodcastService() *PodcastService {
	return &PodcastService{
		client:  netx.SafeProxyHTTPClient(podcastHTTPTimeout, 8, podcastHTTPTimeout),
		epCache: NewTTLCache[[]Episode](podcastMaxCacheEntries),
	}
}

// SetSources 原子替换当前已启用的播客子源列表。
func (s *PodcastService) SetSources(specs []PodcastSpec) {
	s.mu.Lock()
	s.sources = slices.Clone(specs)
	s.mu.Unlock()
}

// Sources 返回当前已启用的播客子源副本。
func (s *PodcastService) Sources() []PodcastSpec {
	s.mu.RLock()
	defer s.mu.RUnlock()
	return slices.Clone(s.sources)
}

// Order 返回当前已启用的播客子源 ID 顺序。
func (s *PodcastService) Order() []string {
	s.mu.RLock()
	defer s.mu.RUnlock()
	out := make([]string, len(s.sources))
	for i, src := range s.sources {
		out[i] = src.ID
	}
	return out
}

// HasRemote 判断是否存在具备榜单或搜索能力的远程播客子源。
func (s *PodcastService) HasRemote() bool {
	s.mu.RLock()
	defer s.mu.RUnlock()
	for _, src := range s.sources {
		if src.Boards != nil || src.Discover != nil {
			return true
		}
	}
	return false
}

// Feeds 按语言返回当前可用的播客频道列表。
func (s *PodcastService) Feeds(lang string) []Feed {
	s.mu.RLock()
	out := slices.Clone(s.feeds)
	s.mu.RUnlock()
	if isEnLang(lang) {
		for i := range out {
			if out[i].CategoryEn != "" {
				out[i].Category = out[i].CategoryEn
			}
		}
	}
	return out
}

// Count 返回当前加载的播客频道数量（不拷贝切片）。
func (s *PodcastService) Count() int {
	if s == nil {
		return 0
	}
	s.mu.RLock()
	defer s.mu.RUnlock()
	return len(s.feeds)
}

// SetFeeds 原子替换当前精选播客列表并清空动态缓存。
func (s *PodcastService) SetFeeds(feeds []Feed) {
	s.mu.Lock()
	s.feeds = slices.Clone(feeds)
	s.mu.Unlock()
	s.epCache.Clear()
}

// Episodes 流式拉取并解析指定频道的最新节目列表（带 30 分钟内存缓存）。
func (s *PodcastService) Episodes(ctx context.Context, feedID string) (Feed, []Episode, error) {
	var target Feed
	found := false
	s.mu.RLock()
	for _, f := range s.feeds {
		if f.ID == feedID {
			target = f
			found = true
			break
		}
	}
	if !found && feedID == "" && len(s.feeds) > 0 {
		target = s.feeds[0]
		found = true
	}
	s.mu.RUnlock()

	if !found {
		return Feed{}, nil, errors.New("未找到指定的播客频道")
	}
	if cached, ok := s.epCache.Get(target.ID); ok {
		return target, slices.Clone(cached), nil
	}

	reqCtx, cancel := context.WithTimeout(ctx, podcastHTTPTimeout)
	defer cancel()

	req, err := http.NewRequestWithContext(reqCtx, http.MethodGet, target.URL, nil)
	if err != nil {
		return target, nil, err
	}
	req.Header.Set("User-Agent", "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36")

	resp, err := s.client.Do(req)
	if err != nil {
		return target, nil, fmt.Errorf("拉取播客 RSS 失败: %w", err)
	}
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusOK {
		return target, nil, fmt.Errorf("播客 RSS 返回状态码 %d", resp.StatusCode)
	}

	return s.readEpisodes(reqCtx, resp.Body, target, target.ID)
}

// EpisodesByURL 直接解析任意公开播客 RSS 地址（用于自主发现后的即时试听，带协议校验与缓存上限）。
func (s *PodcastService) EpisodesByURL(ctx context.Context, name, feedURL string) (Feed, []Episode, error) {
	feedURL = strings.TrimSpace(feedURL)
	parsedURL, err := url.Parse(feedURL)
	if err != nil {
		return Feed{}, nil, fmt.Errorf("%w: 无效的播客 RSS 地址", ErrRestrictedURL)
	}
	if err := netx.ValidateProxyURL(ctx, parsedURL); err != nil {
		return Feed{}, nil, err
	}
	if strings.TrimSpace(name) == "" {
		name = "发现播客"
	}
	target := Feed{ID: "my", Name: name, URL: feedURL}

	if cached, ok := s.epCache.Get(feedURL); ok {
		return target, slices.Clone(cached), nil
	}

	reqCtx, cancel := context.WithTimeout(ctx, podcastHTTPTimeout)
	defer cancel()
	req, err := http.NewRequestWithContext(reqCtx, http.MethodGet, feedURL, nil)
	if err != nil {
		return target, nil, err
	}
	req.Header.Set("User-Agent", "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36")
	resp, err := s.client.Do(req)
	if err != nil {
		return target, nil, fmt.Errorf("拉取播客 RSS 失败: %w", err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return target, nil, fmt.Errorf("播客 RSS 返回状态码 %d", resp.StatusCode)
	}
	return s.readEpisodes(reqCtx, resp.Body, target, feedURL)
}

func (s *PodcastService) readEpisodes(ctx context.Context, r io.Reader, target Feed, key string) (Feed, []Episode, error) {
	items, err := parseRSSStream(r, target.Name, podcastMaxEpisodes)
	if err != nil {
		if len(items) > 0 {
			return target, items, nil
		}
		return target, nil, fmt.Errorf("解析播客 RSS 失败: %w", err)
	}

	if ctx.Err() == nil {
		s.epCache.Set(key, slices.Clone(items), podcastCacheTTL)
	}
	return target, items, nil
}

// BoardsByCountry 按地区与分类委派给已注册的远程播客榜单源。
func (s *PodcastService) BoardsByCountry(ctx context.Context, country, genre string, limit int) ([]Feed, []FeedBoard, error) {
	for _, src := range s.Sources() {
		if src.Boards != nil {
			return src.Boards(s, ctx, country, genre, limit)
		}
	}
	return nil, nil, errors.New("未启用播客榜单源")
}

// DiscoverByCountry 通过已注册的播客发现源按地区与关键词发现播客。
func (s *PodcastService) DiscoverByCountry(ctx context.Context, country, keyword string, limit int) ([]Feed, error) {
	for _, src := range s.Sources() {
		if src.Discover != nil {
			return src.Discover(s, ctx, country, keyword, limit)
		}
	}
	return nil, errors.New("未启用播客发现源")
}

// FetchFeeds 拉取并解析远程 JSON 播客清单（支持数组或 {list/feeds:[...]}，带协议校验）。
func (s *PodcastService) FetchFeeds(ctx context.Context, listURL string) ([]Feed, error) {
	listURL = strings.TrimSpace(listURL)
	parsedURL, err := url.Parse(listURL)
	if err != nil {
		return nil, fmt.Errorf("%w: 无效的清单地址", ErrRestrictedURL)
	}
	if err := netx.ValidateProxyURL(ctx, parsedURL); err != nil {
		return nil, err
	}
	reqCtx, cancel := context.WithTimeout(ctx, podcastHTTPTimeout)
	defer cancel()
	var raw json.RawMessage
	if err := s.getJSON(reqCtx, listURL, 2<<20, &raw); err != nil {
		return nil, err
	}
	var list []Feed
	if raw = bytes.TrimSpace(raw); len(raw) > 0 && raw[0] == '[' {
		err = json.Unmarshal(raw, &list)
	} else {
		var wrap struct {
			List  []Feed `json:"list"`
			Feeds []Feed `json:"feeds"`
		}
		if err = json.Unmarshal(raw, &wrap); err == nil {
			if list = wrap.List; len(list) == 0 {
				list = wrap.Feeds
			}
		}
	}
	if err != nil {
		return nil, fmt.Errorf("解析播客清单失败: %w", err)
	}
	out, seen := make([]Feed, 0, len(list)), make(map[string]bool, len(list))
	for i, f := range list {
		u, name, id := strings.TrimSpace(f.URL), strings.TrimSpace(f.Name), strings.TrimSpace(f.ID)
		if !isHTTPURL(u) || seen[u] {
			continue
		}
		seen[u] = true
		if name == "" {
			name = u
		}
		if id == "" {
			id = fmt.Sprintf("imp-%d", i+1)
		}
		out = append(out, Feed{ID: id, Name: name, Category: strings.TrimSpace(f.Category), URL: u, Pic: strings.TrimSpace(f.Pic)})
	}
	if len(out) == 0 {
		return nil, errors.New("清单中没有有效的播客地址")
	}
	return out, nil
}

func (s *PodcastService) getJSON(ctx context.Context, rawURL string, maxBytes int64, dst any) error {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, rawURL, nil)
	if err != nil {
		return err
	}
	req.Header.Set("User-Agent", "Muziko/0.2")
	resp, err := s.client.Do(req)
	if err != nil {
		return fmt.Errorf("播客请求失败: %w", err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return fmt.Errorf("播客返回状态码 %d", resp.StatusCode)
	}
	body, err := io.ReadAll(io.LimitReader(resp.Body, maxBytes))
	if err != nil {
		return err
	}
	if err := json.Unmarshal(body, dst); err != nil {
		return fmt.Errorf("解析播客响应失败: %w", err)
	}
	return nil
}

type rssItem struct {
	Title    string `xml:"title"`
	PubDate  string `xml:"pubDate"`
	Duration string `xml:"duration"`
	Image    struct {
		Href string `xml:"href,attr"`
		URL  string `xml:"url"`
	} `xml:"image"`
	Enclosure struct {
		URL  string `xml:"url,attr"`
		Type string `xml:"type,attr"`
	} `xml:"enclosure"`
	Media struct {
		URL  string `xml:"url,attr"`
		Type string `xml:"type,attr"`
	} `xml:"content"`
	Thumbnail struct {
		URL string `xml:"url,attr"`
	} `xml:"thumbnail"`
}

type atomEntry struct {
	Title     string `xml:"title"`
	Published string `xml:"published"`
	Updated   string `xml:"updated"`
	Duration  string `xml:"duration"`
	Image     struct {
		Href string `xml:"href,attr"`
		URL  string `xml:"url"`
	} `xml:"image"`
	Links []struct {
		Href string `xml:"href,attr"`
		Rel  string `xml:"rel,attr"`
		Type string `xml:"type,attr"`
	} `xml:"link"`
	Thumbnail struct {
		URL string `xml:"url,attr"`
	} `xml:"thumbnail"`
}

func firstHTTP(candidates ...string) string {
	for _, c := range candidates {
		if u := strings.TrimSpace(c); isHTTPURL(u) {
			return u
		}
	}
	return ""
}

func isLikelyPlayableAudioURL(rawURL, mimeType string) bool {
	u := strings.ToLower(strings.TrimSpace(rawURL))
	if !strings.HasPrefix(u, "http://") && !strings.HasPrefix(u, "https://") {
		return false
	}
	if mime := strings.ToLower(strings.TrimSpace(mimeType)); mime != "" {
		if strings.HasPrefix(mime, "text/") || strings.HasPrefix(mime, "image/") {
			return false
		}
	}
	if idx := strings.IndexAny(u, "?#"); idx >= 0 {
		u = u[:idx]
	}
	for _, bad := range []string{".html", ".htm", ".jpg", ".jpeg", ".png", ".gif", ".webp", ".pdf"} {
		if strings.HasSuffix(u, bad) {
			return false
		}
	}
	return true
}

func normalizeDuration(raw string) string {
	raw = strings.TrimSpace(raw)
	if raw == "" {
		return ""
	}
	if sec, err := strconv.Atoi(raw); err == nil && sec > 0 {
		h := sec / 3600
		m := (sec % 3600) / 60
		s := sec % 60
		if h > 0 {
			return fmt.Sprintf("%d:%02d:%02d", h, m, s)
		}
		return fmt.Sprintf("%02d:%02d", m, s)
	}
	return raw
}

func parseRSSStream(r io.Reader, fallbackArtist string, maxItems int) ([]Episode, error) {
	dec := xml.NewDecoder(io.LimitReader(r, 8<<20))
	dec.Strict = false
	out := make([]Episode, 0, maxItems)
	seenURL := make(map[string]bool, maxItems)
	channelPic := ""

	appendEpisode := func(title, duration, pubDate, audioURL, mime, pic string) {
		title = strings.TrimSpace(html.UnescapeString(title))
		if title == "" || !isLikelyPlayableAudioURL(audioURL, mime) || seenURL[audioURL] {
			return
		}
		seenURL[audioURL] = true
		out = append(out, Episode{
			Title:    title,
			Artist:   fallbackArtist,
			Duration: normalizeDuration(duration),
			PubDate:  strings.TrimSpace(pubDate),
			AudioURL: audioURL,
			Pic:      pic,
		})
	}

	for len(out) < maxItems {
		tok, err := dec.Token()
		if err != nil {
			if errors.Is(err, io.EOF) {
				break
			}
			return out, err
		}
		se, ok := tok.(xml.StartElement)
		if !ok {
			continue
		}
		switch {
		case strings.EqualFold(se.Name.Local, "image"):
			var img struct {
				Href string `xml:"href,attr"`
				URL  string `xml:"url"`
			}
			if err := dec.DecodeElement(&img, &se); err != nil {
				return out, err
			}
			if channelPic == "" {
				channelPic = firstHTTP(img.Href, img.URL)
			}
		case strings.EqualFold(se.Name.Local, "item"):
			var it rssItem
			if err := dec.DecodeElement(&it, &se); err != nil {
				return out, err
			}
			audio, mime := it.Enclosure.URL, it.Enclosure.Type
			if strings.TrimSpace(audio) == "" {
				audio, mime = it.Media.URL, it.Media.Type
			}
			appendEpisode(it.Title, it.Duration, it.PubDate, audio, mime, firstHTTP(it.Image.Href, it.Image.URL, it.Thumbnail.URL, channelPic))
		case strings.EqualFold(se.Name.Local, "entry"):
			var e atomEntry
			if err := dec.DecodeElement(&e, &se); err != nil {
				return out, err
			}
			audio, mime := "", ""
			for _, l := range e.Links {
				if strings.EqualFold(strings.TrimSpace(l.Rel), "enclosure") && strings.TrimSpace(l.Href) != "" {
					audio, mime = l.Href, l.Type
					break
				}
			}
			pub := e.Published
			if strings.TrimSpace(pub) == "" {
				pub = e.Updated
			}
			appendEpisode(e.Title, e.Duration, pub, audio, mime, firstHTTP(e.Image.Href, e.Image.URL, e.Thumbnail.URL, channelPic))
		}
	}
	return out, nil
}
