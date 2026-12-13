package source

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"slices"
	"strings"
	"sync"
	"time"

	"muziko/netx"
)

const (
	radioHeaderTimeout    = 30 * time.Second
	radioRequestTimeout   = 8 * time.Second
	radioBrowserUA        = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36"
	radioPlaylistMaxBytes = 64 << 10
)

// RadioSpec 描述一个动态电台子源。
type RadioSpec struct {
	ID        string
	Name      string
	NameEn    string
	Order     int
	HasRegion bool
	Regions   []string
	Boards    func(s *RadioService, ctx context.Context, country, tag string, limit int) ([]Station, []FeedBoard, []Country, error)
	Discover  func(s *RadioService, ctx context.Context, country, keyword string, limit int) ([]Station, error)
}

// Station 表示单个网络电台条目。
type Station struct {
	Key      string `json:"key,omitempty"`
	Name     string `json:"name"`
	URL      string `json:"url"`
	Category string `json:"category,omitempty"`
	Pic      string `json:"pic,omitempty"`
	Codec    string `json:"codec,omitempty"`
	Bitrate  int    `json:"bitrate,omitempty"`
	Country  string `json:"country,omitempty"`
	Source   string `json:"source,omitempty"`
	Tags     string `json:"tags,omitempty"`
}

// Board 描述电台榜单分类。
type FeedBoard struct {
	ID   string `json:"id"`
	Name string `json:"name"`
}

// Country 描述全球电台动态地区条目。
type Country struct {
	Code  string `json:"code"`
	Name  string `json:"name"`
	Count int    `json:"count"`
}

// ErrInvalidBoard 表示请求的电台榜单分类不受支持。
var ErrInvalidBoard = errors.New("不支持的电台榜单分类")

// Boards 返回默认兜底分类。
func DefaultFeedBoards() []FeedBoard {
	return []FeedBoard{{ID: "", Name: "全部"}}
}

// RadioService 管理电台清单、榜单发现与音频流代理。
type RadioService struct {
	client *http.Client

	mu       sync.RWMutex
	sources  []RadioSpec
	stations []Station
}

// NewRadioService 创建电台服务实例。
func NewRadioService() *RadioService {
	return &RadioService{
		client: netx.SafeProxyHTTPClient(radioHeaderTimeout, 16, 0),
	}
}

// SetSources 原子替换当前已启用的电台子源列表。
func (s *RadioService) SetSources(specs []RadioSpec) {
	s.mu.Lock()
	s.sources = slices.Clone(specs)
	s.mu.Unlock()
}

// Sources 返回当前已启用的电台子源副本。
func (s *RadioService) Sources() []RadioSpec {
	s.mu.RLock()
	defer s.mu.RUnlock()
	return slices.Clone(s.sources)
}

// Order 返回当前已启用的电台子源 ID 顺序。
func (s *RadioService) Order() []string {
	s.mu.RLock()
	defer s.mu.RUnlock()
	out := make([]string, len(s.sources))
	for i, src := range s.sources {
		out[i] = src.ID
	}
	return out
}

// HasRemote 判断是否存在具备榜单或搜索能力的远程电台子源。
func (s *RadioService) HasRemote() bool {
	s.mu.RLock()
	defer s.mu.RUnlock()
	for _, src := range s.sources {
		if src.Boards != nil || src.Discover != nil {
			return true
		}
	}
	return false
}

func (s *RadioService) sourceByID(id string) (RadioSpec, bool) {
	s.mu.RLock()
	defer s.mu.RUnlock()
	for _, src := range s.sources {
		if src.ID == id {
			return src, true
		}
	}
	return RadioSpec{}, false
}

// Stations 返回当前加载的电台列表副本。
func (s *RadioService) Stations() []Station {
	s.mu.RLock()
	defer s.mu.RUnlock()
	return slices.Clone(s.stations)
}

// SetStations 原子替换当前精选电台列表并清空动态缓存。
func (s *RadioService) SetStations(stations []Station) {
	s.mu.Lock()
	s.stations = slices.Clone(stations)
	s.mu.Unlock()
}

func (s *RadioService) getJSON(ctx context.Context, rawURL string, maxBytes int64, dst any) error {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, rawURL, nil)
	if err != nil {
		return err
	}
	req.Header.Set("User-Agent", "Muziko/0.3")
	resp, err := s.client.Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return fmt.Errorf("返回状态码 %d", resp.StatusCode)
	}
	b, err := io.ReadAll(io.LimitReader(resp.Body, maxBytes+1))
	if err != nil {
		return err
	}
	if int64(len(b)) > maxBytes {
		return errors.New("响应过大")
	}
	return json.Unmarshal(b, dst)
}

// BoardsByCountry 按来源标识或国家码委派给已注册的电台子源。
func (s *RadioService) BoardsByCountry(ctx context.Context, country, tag string, limit int) ([]Station, []FeedBoard, []Country, error) {
	raw := strings.TrimSpace(country)
	tag = strings.ToLower(strings.TrimSpace(tag))
	if tag == "hot" {
		tag = ""
	}
	if src, ok := s.sourceByID(raw); ok && src.Boards != nil {
		return src.Boards(s, ctx, raw, tag, limit)
	}
	cc := strings.ToLower(raw)
	if cc == "global" {
		cc = ""
	}
	if cc != "" && len(cc) != 2 {
		return nil, nil, nil, ErrInvalidBoard
	}
	for _, src := range s.Sources() {
		if src.HasRegion && src.Boards != nil {
			return src.Boards(s, ctx, cc, tag, limit)
		}
	}
	return nil, DefaultFeedBoards(), nil, ErrInvalidBoard
}

// DiscoverByCountry 委派给已注册的电台发现子源按地区与关键词搜索。
func (s *RadioService) DiscoverByCountry(ctx context.Context, country, keyword string, limit int) ([]Station, error) {
	for _, src := range s.Sources() {
		if src.Discover != nil {
			return src.Discover(s, ctx, country, keyword, limit)
		}
	}
	return nil, errors.New("未启用电台发现源")
}

// FetchStations 拉取并解析远程 JSON 电台清单（支持数组或 {list/stations/radios:[...]}，带协议校验）。
func (s *RadioService) FetchStations(ctx context.Context, listURL string) ([]Station, error) {
	listURL = strings.TrimSpace(listURL)
	target, err := url.Parse(listURL)
	if err != nil {
		return nil, errors.New("无效的电台清单地址")
	}
	if err := netx.ValidateProxyURL(ctx, target); err != nil {
		return nil, err
	}
	reqCtx, cancel := context.WithTimeout(ctx, radioRequestTimeout)
	defer cancel()
	var raw json.RawMessage
	if err := s.getJSON(reqCtx, target.String(), 2<<20, &raw); err != nil {
		return nil, fmt.Errorf("拉取电台清单失败: %w", err)
	}
	var list []Station
	if sRaw := strings.TrimSpace(string(raw)); strings.HasPrefix(sRaw, "[") {
		err = json.Unmarshal([]byte(sRaw), &list)
	} else {
		var wrap struct {
			List     []Station `json:"list"`
			Stations []Station `json:"stations"`
			Radios   []Station `json:"radios"`
		}
		if err = json.Unmarshal([]byte(sRaw), &wrap); err == nil {
			for _, cand := range [][]Station{wrap.List, wrap.Stations, wrap.Radios} {
				if len(cand) > 0 {
					list = cand
					break
				}
			}
		}
	}
	if err != nil {
		return nil, fmt.Errorf("解析电台清单失败: %w", err)
	}
	out, seen := make([]Station, 0, len(list)), make(map[string]bool, len(list))
	for _, st := range list {
		u := strings.TrimSpace(st.URL)
		if (!strings.HasPrefix(u, "http://") && !strings.HasPrefix(u, "https://")) || seen[u] {
			continue
		}
		seen[u] = true
		if st.Name = strings.TrimSpace(st.Name); st.Name == "" {
			st.Name = u
		}
		st.URL, st.Category, st.Pic, st.Source = u, strings.TrimSpace(st.Category), strings.TrimSpace(st.Pic), "my"
		if st.Codec == "" {
			st.Codec = inferCodec(u)
		}
		out = append(out, st)
	}
	if len(out) == 0 {
		return nil, errors.New("清单中没有有效的电台地址")
	}
	return out, nil
}

// ResolveStreamURL 解析自定义电台地址；若为 .pls/.m3u 播放列表，提取其中的首个音频流地址。
func (s *RadioService) ResolveStreamURL(ctx context.Context, rawURL string) (string, error) {
	rawURL = strings.TrimSpace(rawURL)
	target, err := url.Parse(rawURL)
	if err != nil {
		return "", errors.New("无效的电台地址")
	}
	if err := netx.ValidateProxyURL(ctx, target); err != nil {
		return "", err
	}
	lowerPath := strings.ToLower(target.Path)
	if !strings.HasSuffix(lowerPath, ".pls") && !strings.HasSuffix(lowerPath, ".m3u") {
		return rawURL, nil
	}
	reqCtx, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()
	req, err := http.NewRequestWithContext(reqCtx, http.MethodGet, target.String(), nil)
	if err != nil {
		return rawURL, nil
	}
	req.Header.Set("User-Agent", radioBrowserUA)
	resp, err := s.client.Do(req)
	if err != nil {
		return rawURL, nil
	}
	defer resp.Body.Close()
	if resp.StatusCode >= 400 {
		return rawURL, nil
	}
	body, err := io.ReadAll(io.LimitReader(resp.Body, radioPlaylistMaxBytes))
	if err != nil || strings.Contains(string(body), "#EXT-X-") {
		return rawURL, nil
	}
	if extracted := extractPlaylistStream(body); extracted != "" {
		if u, err := url.Parse(extracted); err == nil && netx.ValidateProxyURL(ctx, u) == nil {
			return extracted, nil
		}
	}
	return rawURL, nil
}

func extractPlaylistStream(body []byte) string {
	sc := bufio.NewScanner(strings.NewReader(string(body)))
	for sc.Scan() {
		line := strings.TrimSpace(sc.Text())
		if line == "" || strings.HasPrefix(line, "#") || strings.HasPrefix(line, ";") {
			continue
		}
		if eq := strings.IndexByte(line, '='); eq > 0 && strings.HasPrefix(strings.ToLower(line[:eq]), "file") {
			cand := strings.TrimSpace(line[eq+1:])
			if strings.HasPrefix(cand, "http://") || strings.HasPrefix(cand, "https://") {
				return cand
			}
			continue
		}
		if strings.HasPrefix(line, "http://") || strings.HasPrefix(line, "https://") {
			return line
		}
	}
	return ""
}

func inferCodec(rawURL string) string {
	u := strings.ToLower(rawURL)
	switch {
	case strings.Contains(u, "mp3"):
		return "MP3"
	case strings.Contains(u, "aac"):
		return "AAC"
	case strings.Contains(u, "ogg") || strings.Contains(u, "opus"):
		return "OGG"
	default:
		return ""
	}
}

var (
	proxyClientOnce sync.Once
	proxyClientDef  *http.Client
)

func (s *RadioService) proxyClient() *http.Client {
	if s != nil && s.client != nil {
		return s.client
	}
	proxyClientOnce.Do(func() {
		proxyClientDef = netx.SafeProxyHTTPClient(radioHeaderTimeout, 16, 0)
	})
	return proxyClientDef
}

// Proxy 将 /radio/<b64url> 请求流式转发至目标电台并透传 Range 与 Content-Type。
// 允许在 nil 接收者上调用（如仅启用播客流代理时）。
func (s *RadioService) Proxy(w http.ResponseWriter, r *http.Request, encoded string) (int, error) {
	rawURL, err := netx.DecodeStreamURL(encoded)
	if err != nil {
		return http.StatusBadRequest, errors.New("无效的电台编码地址")
	}
	target, err := url.Parse(rawURL)
	if err != nil {
		return http.StatusBadRequest, errors.New("无效的电台目标 URL")
	}
	if err := netx.ValidateProxyURL(r.Context(), target); err != nil {
		return http.StatusForbidden, err
	}

	upReq, err := http.NewRequestWithContext(r.Context(), r.Method, target.String(), nil)
	if err != nil {
		return http.StatusBadRequest, err
	}
	upReq.Header.Set("User-Agent", radioBrowserUA)
	if rng := r.Header.Get("Range"); rng != "" {
		upReq.Header.Set("Range", rng)
	}
	if icy := r.Header.Get("Icy-MetaData"); icy != "" {
		upReq.Header.Set("Icy-MetaData", icy)
	}

	resp, err := s.proxyClient().Do(upReq)
	if err != nil {
		if errors.Is(err, netx.ErrRestrictedURL) {
			return http.StatusForbidden, err
		}
		return http.StatusBadGateway, fmt.Errorf("电台上游连接失败: %w", err)
	}
	defer resp.Body.Close()

	if resp.StatusCode >= 400 || !netx.IsAllowedMediaContentType(resp.Header.Get("Content-Type")) {
		return http.StatusBadGateway, fmt.Errorf("电台流暂不可用(状态码 %d)", resp.StatusCode)
	}
	for _, hdr := range []string{"Content-Length", "Content-Range", "Accept-Ranges"} {
		if v := resp.Header.Get(hdr); v != "" {
			w.Header().Set(hdr, v)
		}
	}
	if w.Header().Get("Accept-Ranges") == "" && w.Header().Get("Content-Length") != "" {
		w.Header().Set("Accept-Ranges", "bytes")
	}
	w.Header().Set("Content-Type", netx.NormalizeMediaContentType(resp.Header.Get("Content-Type"), target.String()))
	w.WriteHeader(resp.StatusCode)

	if r.Method != http.MethodHead {
		_, _ = io.Copy(w, resp.Body)
	}
	return resp.StatusCode, nil
}
