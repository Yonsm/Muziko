package source

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"maps"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"time"

	"muziko/config"
	"muziko/netx"
)

// Config 描述统一的动态音源配置（sources.json）。
type Config struct {
	Include []string          `json:"include,omitempty"`
	Import  []string          `json:"import,omitempty"`
	Order   []string          `json:"order,omitempty"`
	Headers map[string]string `json:"headers,omitempty"`
	Online  []OnlineSource    `json:"online,omitempty"`
	Radio   []RadioSource     `json:"radio,omitempty"`
	Podcast []PodcastSource   `json:"podcast,omitempty"`
}

// SignSpec 描述按参数名排序拼接后再 MD5 的请求签名（酷狗等 Web 接口的 signature 规则）。
type SignSpec struct {
	Salt  string `json:"salt"`
	Param string `json:"param,omitempty"`
}

// QRPollSpec 描述二维码登录轮询步骤与状态码映射。
type QRPollSpec struct {
	URL       string            `json:"url"`
	Method    string            `json:"method,omitempty"`
	Headers   map[string]string `json:"headers,omitempty"`
	Query     map[string]string `json:"query,omitempty"`
	Body      any               `json:"body,omitempty"`
	Sign      *SignSpec         `json:"sign,omitempty"`
	Status    string            `json:"status"`
	Message   string            `json:"message,omitempty"`
	Cookie    string            `json:"cookie,omitempty"`
	Save      map[string]string `json:"save,omitempty"`
	After     []StepSpec        `json:"after,omitempty"`
	CookieMap map[string]string `json:"cookieMap,omitempty"`
	Wait      []any             `json:"wait,omitempty"`
	Scanned   []any             `json:"scanned,omitempty"`
	Expired   []any             `json:"expired,omitempty"`
	Failed    []any             `json:"failed,omitempty"`
	OK        []any             `json:"ok,omitempty"`
}

// QRLoginSpec 描述在线音源的声明式扫码登录流程（create → poll → CookieJar 收口）。
type QRLoginSpec struct {
	Create StepSpec   `json:"create"`
	QRURL  string     `json:"qrUrl,omitempty"`
	Poll   QRPollSpec `json:"poll"`
}

// LoginSpec 描述在线音源的账号授权、WebView Cookie 拦截与扫码登录配置。
type LoginSpec struct {
	URL       string       `json:"url"`
	MobileURL string       `json:"mobileUrl,omitempty"`
	Keys      []string     `json:"keys,omitempty"`
	Need      []string     `json:"need,omitempty"`
	Hint      string       `json:"hint,omitempty"`
	QR        *QRLoginSpec `json:"qr,omitempty"`
}

// InitSpec 描述音源初始化请求（如获取匿名指纹 buvid3）。
type InitSpec struct {
	URL     string            `json:"url"`
	Method  string            `json:"method,omitempty"`
	Headers map[string]string `json:"headers,omitempty"`
	Query   map[string]string `json:"query,omitempty"`
	OK      map[string]any    `json:"ok,omitempty"`
	Save    map[string]string `json:"save,omitempty"`
	TTL     int               `json:"ttl,omitempty"`
}

// StepSpec 描述多步请求中的单个步骤。
type StepSpec struct {
	URL        string            `json:"url"`
	Method     string            `json:"method,omitempty"`
	Headers    map[string]string `json:"headers,omitempty"`
	Query      map[string]string `json:"query,omitempty"`
	Body       any               `json:"body,omitempty"`
	Cookie     bool              `json:"cookie,omitempty"`
	Raw        bool              `json:"raw,omitempty"`
	Sign       *SignSpec         `json:"sign,omitempty"`
	OK         map[string]any    `json:"ok,omitempty"`
	Save       map[string]string `json:"save,omitempty"`
	Pick       string            `json:"pick,omitempty"`
	List       string            `json:"list,omitempty"`
	Slice      bool              `json:"slice,omitempty"`
	JoinIDs    string            `json:"joinIds,omitempty"`
	JoinFormat string            `json:"joinFormat,omitempty"`
	Map        map[string]string `json:"map,omitempty"`
}

// OpSpec 描述单个操作（search / url / lyric / pic / profile）。
type OpSpec struct {
	URL       string              `json:"url,omitempty"`
	Method    string              `json:"method,omitempty"`
	Headers   map[string]string   `json:"headers,omitempty"`
	Query     map[string]string   `json:"query,omitempty"`
	Body      any                 `json:"body,omitempty"`
	Cookie    bool                `json:"cookie,omitempty"`
	Raw       bool                `json:"raw,omitempty"`
	OK        map[string]any      `json:"ok,omitempty"`
	List      string              `json:"list,omitempty"`
	Map       map[string]string   `json:"map,omitempty"`
	State     map[string]string   `json:"state,omitempty"`
	Tiers     map[string]string   `json:"tiers,omitempty"`
	Pick      string              `json:"pick,omitempty"`
	Trial     string              `json:"trial,omitempty"`
	Qualities map[string][]string `json:"qualities,omitempty"`
	Anon      []string            `json:"anon,omitempty"`
	Steps     []StepSpec          `json:"steps,omitempty"`
	Fallback  []StepSpec          `json:"fallback,omitempty"`
}

// PlaylistResolveSpec 描述歌单分享链接、短链或复制文案的解析规则。
type PlaylistResolveSpec struct {
	ShortHosts []string `json:"shortHosts,omitempty"`
	Pattern    string   `json:"pattern,omitempty"`
}

// PlaylistSpec 描述在线音源的歌单广场、搜索、用户歌单、详情与克制写回规则。
type PlaylistSpec struct {
	Name     string               `json:"name,omitempty"`
	ReadOnly bool                 `json:"readonly,omitempty"`
	Map      map[string]string    `json:"map,omitempty"`
	List     *OpSpec              `json:"list,omitempty"`
	Search   *OpSpec              `json:"search,omitempty"`
	User     *OpSpec              `json:"user,omitempty"`
	Detail   *OpSpec              `json:"detail,omitempty"`
	Resolve  *PlaylistResolveSpec `json:"resolve,omitempty"`
	Create   *OpSpec              `json:"create,omitempty"`
	Add      *OpSpec              `json:"add,omitempty"`
}

// BoardItem 描述静态榜单条目。
type BoardItem struct {
	ID   string `json:"id"`
	Name string `json:"name"`
}

// BoardSpec 描述在线音源的榜单配置。
type BoardSpec struct {
	Static  []BoardItem       `json:"static,omitempty"`
	Page    bool              `json:"page,omitempty"`
	Slice   bool              `json:"slice,omitempty"`
	Search  bool              `json:"search,omitempty"`
	URL     string            `json:"url,omitempty"`
	Method  string            `json:"method,omitempty"`
	Headers map[string]string `json:"headers,omitempty"`
	Query   map[string]string `json:"query,omitempty"`
	Body    any               `json:"body,omitempty"`
	OK      map[string]any    `json:"ok,omitempty"`
	List    string            `json:"list,omitempty"`
	Map     map[string]string `json:"map,omitempty"`
	State   map[string]string `json:"state,omitempty"`
	Tiers   map[string]string `json:"tiers,omitempty"`
}

// OnlineSource 描述一个动态在线音乐源（en 小写即规范 ID）。
type OnlineSource struct {
	En      string            `json:"en"`
	Name    string            `json:"name"`
	Solo    bool              `json:"solo,omitempty"`
	Cross   bool              `json:"cross,omitempty"`
	Loose   bool              `json:"loose,omitempty"`
	Remote  string            `json:"remote,omitempty"`
	Sign    string            `json:"sign,omitempty"`
	Hosts   []string          `json:"hosts,omitempty"`
	Headers map[string]string `json:"headers,omitempty"`
	OK      map[string]any    `json:"ok,omitempty"`
	Play    map[string]string `json:"play,omitempty"`
	Login   *LoginSpec        `json:"login,omitempty"`
	Init    *InitSpec         `json:"init,omitempty"`
	Ops     struct {
		Search    *OpSpec       `json:"search,omitempty"`
		URL       *OpSpec       `json:"url,omitempty"`
		Lyric     *OpSpec       `json:"lyric,omitempty"`
		Pic       *OpSpec       `json:"pic,omitempty"`
		Profile   *OpSpec       `json:"profile,omitempty"`
		Boards    *BoardSpec    `json:"boards,omitempty"`
		Playlists *PlaylistSpec `json:"playlists,omitempty"`
	} `json:"ops"`
}

// ID 返回规范标识（直接使用 en）。
func (s OnlineSource) ID() string { return strings.TrimSpace(s.En) }
func (s OnlineSource) isStub() bool {
	return (s.Name == "" || s.Name == s.En) && s.Remote == "" && s.Sign == "" && len(s.Hosts) == 0 && len(s.Headers) == 0 && len(s.Play) == 0 && s.Login == nil && s.Init == nil && s.Ops == (OnlineSource{}).Ops
}

// FeaturedGroup 描述精选电台或播客的分组，避免每条重复写分类或基础前缀。
type FeaturedGroup struct {
	Name    string         `json:"name"`
	Base    string         `json:"base,omitempty"`
	Country string         `json:"country,omitempty"`
	Src     string         `json:"src,omitempty"`
	Codec   string         `json:"codec,omitempty"`
	Br      int            `json:"br,omitempty"`
	Items   []FeaturedItem `json:"items"`
}

// FeaturedItem 描述分组内的单个电台或播客条目。
type FeaturedItem struct {
	ID      string `json:"id,omitempty"`
	Name    string `json:"name"`
	URL     string `json:"url"`
	Pic     string `json:"pic,omitempty"`
	Country string `json:"country,omitempty"`
	Src     string `json:"src,omitempty"`
	Codec   string `json:"codec,omitempty"`
	Br      int    `json:"br,omitempty"`
	Tags    string `json:"tags,omitempty"`
}

// FeedOpSpec 描述电台或播客子源的动态拉取规则。
type FeedOpSpec struct {
	URL        string            `json:"url,omitempty"`
	Headers    map[string]string `json:"headers,omitempty"`
	Query      map[string]string `json:"query,omitempty"`
	List       string            `json:"list,omitempty"`
	MapEntries string            `json:"mapEntries,omitempty"`
	Sort       string            `json:"sort,omitempty"`
	GroupBy    string            `json:"groupBy,omitempty"`
	Map        map[string]string `json:"map,omitempty"`
	Steps      []StepSpec        `json:"steps,omitempty"`
}

// RadioSource 描述一个动态电台子源（en 小写即规范 ID）。
type RadioSource struct {
	En        string          `json:"en"`
	Name      string          `json:"name"`
	Region    bool            `json:"region,omitempty"`
	Regions   []string        `json:"regions,omitempty"`
	Base      string          `json:"base,omitempty"`
	Hosts     []string        `json:"hosts,omitempty"`
	Groups    []FeaturedGroup `json:"groups,omitempty"`
	Group     *FeedOpSpec     `json:"group,omitempty"`
	Countries *FeedOpSpec     `json:"countries,omitempty"`
	Boards    *FeedOpSpec     `json:"boards,omitempty"`
	Search    *FeedOpSpec     `json:"search,omitempty"`
}

// ID 返回规范标识（直接使用 en）。
func (s RadioSource) ID() string { return strings.TrimSpace(s.En) }
func (s RadioSource) isStub() bool {
	return (s.Name == "" || s.Name == s.En) && !s.Region && len(s.Regions) == 0 && s.Base == "" && len(s.Hosts) == 0 && len(s.Groups) == 0 && s.Group == nil && s.Countries == nil && s.Boards == nil && s.Search == nil
}

// PodcastSource 描述一个动态播客子源（en 小写即规范 ID）。
type PodcastSource struct {
	En      string          `json:"en"`
	Name    string          `json:"name"`
	Region  bool            `json:"region,omitempty"`
	Regions []string        `json:"regions,omitempty"`
	Groups  []FeaturedGroup `json:"groups,omitempty"`
	Group   *FeedOpSpec     `json:"group,omitempty"`
	Boards  *FeedOpSpec     `json:"boards,omitempty"`
	Search  *FeedOpSpec     `json:"search,omitempty"`
}

// ID 返回规范标识（直接使用 en）。
func (s PodcastSource) ID() string { return strings.TrimSpace(s.En) }
func (s PodcastSource) isStub() bool {
	return (s.Name == "" || s.Name == s.En) && !s.Region && len(s.Regions) == 0 && len(s.Groups) == 0 && s.Group == nil && s.Boards == nil && s.Search == nil
}

// Parse 解析并校验 sources.json 字节流。
func Parse(raw []byte) (*Config, error) {
	trimmed := bytes.TrimSpace(raw)
	if len(trimmed) == 0 {
		return &Config{}, nil
	}
	if trimmed[0] != '{' {
		return nil, errors.New("音源配置必须是 JSON 对象")
	}
	var cfg Config
	if err := json.Unmarshal(trimmed, &cfg); err != nil {
		return nil, fmt.Errorf("解析音源配置失败: %w", err)
	}
	if err := validateSources(cfg.Online, "在线", func(i int) (*string, *string) { return &cfg.Online[i].En, &cfg.Online[i].Name }); err != nil {
		return nil, err
	}
	if err := validateSources(cfg.Radio, "电台", func(i int) (*string, *string) { return &cfg.Radio[i].En, &cfg.Radio[i].Name }); err != nil {
		return nil, err
	}
	if err := validateSources(cfg.Podcast, "播客", func(i int) (*string, *string) { return &cfg.Podcast[i].En, &cfg.Podcast[i].Name }); err != nil {
		return nil, err
	}
	return &cfg, nil
}

func validateSources[T any](items []T, label string, fields func(int) (en, name *string)) error {
	seen := make(map[string]bool, len(items))
	for i := range items {
		en, name := fields(i)
		*en = strings.TrimSpace(*en)
		id := strings.ToLower(*en)
		if id == "" {
			return fmt.Errorf("第 %d 个%s音源缺少 en 字段", i+1, label)
		}
		if seen[id] {
			return fmt.Errorf("%s音源 en 重复: %s", label, *en)
		}
		seen[id] = true
		if *name == "" {
			*name = *en
		}
	}
	return nil
}

// SourcesFilePath 返回运行期覆盖文件路径（<dataDir>/muziko.src）。
func SourcesFilePath(dataDir string) string {
	dataDir = strings.TrimSpace(dataDir)
	if dataDir == "" {
		return ""
	}
	return filepath.Join(dataDir, "muziko.src")
}

// Load 优先加载 <dataDir>/muziko.src（并展开其中的 include/import），不存在时回退内置 sources.json。
func Load(dataDir string) (*Config, error) {
	if p := SourcesFilePath(dataDir); p != "" {
		if raw, err := os.ReadFile(p); err == nil {
			cfg, err := Parse(raw)
			if err == nil {
				ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
				defer cancel()
				base, _ := resolveRefs(ctx, append(slices.Clone(cfg.Include), cfg.Import...), dataDir, false, 0, map[string]bool{})
				return mergeConfig(base, cfg), nil
			}
			def, _ := Parse(BuiltinSourcesJSON)
			if def == nil {
				def = &Config{}
			}
			return def, err
		}
	}
	return Parse(BuiltinSourcesJSON)
}

func resolveRefs(ctx context.Context, refs []string, dataDir string, strict bool, depth int, visited map[string]bool) (*Config, error) {
	merged := &Config{}
	if depth >= 3 {
		return merged, nil
	}
	for _, ref := range refs {
		ref = strings.TrimSpace(ref)
		if ref == "" {
			continue
		}
		key := ref
		if ref != "builtin" && !isHTTPURL(ref) && !filepath.IsAbs(ref) && dataDir != "" {
			key = filepath.Clean(filepath.Join(dataDir, ref))
		}
		if visited[key] {
			continue
		}
		visited[key] = true
		var (
			subRaw []byte
			err    error
		)
		switch {
		case ref == "builtin":
			subRaw = BuiltinSourcesJSON
		case isHTTPURL(ref):
			subRaw, err = fetchURLBytes(ctx, ref)
		default:
			subRaw, err = os.ReadFile(key)
		}
		var subCfg *Config
		if err == nil {
			subCfg, err = Parse(subRaw)
		}
		if err != nil {
			if strict {
				return nil, fmt.Errorf("加载音源引用 %q 失败: %w", ref, err)
			}
			fmt.Fprintf(os.Stdout, "%s [WARN] 忽略音源引用 (%s): %v\n", time.Now().Format("01-02 15:04:05"), ref, err)
			continue
		}
		if subRefs := append(slices.Clone(subCfg.Include), subCfg.Import...); len(subRefs) > 0 {
			base, err := resolveRefs(ctx, subRefs, dataDir, strict, depth+1, visited)
			if err != nil {
				return nil, err
			}
			subCfg = mergeConfig(base, subCfg)
		}
		merged = mergeConfig(merged, subCfg)
	}
	return merged, nil
}

func mergeByID[T interface {
	ID() string
	isStub() bool
}](base, overlay []T) []T {
	if len(overlay) == 0 {
		return slices.Clone(base)
	}
	baseByID := make(map[string]T, len(base))
	for _, b := range base {
		baseByID[b.ID()] = b
	}
	seen := make(map[string]bool, len(overlay))
	out := make([]T, 0, len(base)+len(overlay))
	for _, item := range overlay {
		id := item.ID()
		seen[id] = true
		if item.isStub() {
			if b, ok := baseByID[id]; ok {
				out = append(out, b)
				continue
			}
		}
		out = append(out, item)
	}
	for _, b := range base {
		if !seen[b.ID()] {
			out = append(out, b)
		}
	}
	return out
}

func mergeConfig(base, overlay *Config) *Config {
	out := &Config{
		Order:   slices.Clone(base.Order),
		Online:  mergeByID(base.Online, overlay.Online),
		Radio:   mergeByID(base.Radio, overlay.Radio),
		Podcast: mergeByID(base.Podcast, overlay.Podcast),
	}
	if len(overlay.Order) > 0 {
		out.Order = slices.Clone(overlay.Order)
	}
	if len(base.Headers) > 0 || len(overlay.Headers) > 0 {
		out.Headers = make(map[string]string, len(base.Headers)+len(overlay.Headers))
		maps.Copy(out.Headers, base.Headers)
		maps.Copy(out.Headers, overlay.Headers)
	}
	return out
}

// Save 原子写入 <dataDir>/muziko.src。
func Save(dataDir string, raw []byte) error {
	p := SourcesFilePath(dataDir)
	if p == "" {
		return errors.New("未配置数据目录，无法保存音源")
	}
	return config.WriteFileAtomic(p, bytes.TrimSpace(raw), 0o600)
}

func fetchURLBytes(ctx context.Context, rawURL string) ([]byte, error) {
	u, err := url.Parse(rawURL)
	if err != nil || (u.Scheme != "http" && u.Scheme != "https") || u.Host == "" {
		return nil, errors.New("无效的音源地址或 JSON")
	}
	if err := netx.ValidateProxyURL(ctx, u); err != nil {
		return nil, err
	}
	cli := newSafeClient()
	reqCtx, cancel := context.WithTimeout(ctx, 12*time.Second)
	defer cancel()
	req, err := http.NewRequestWithContext(reqCtx, http.MethodGet, u.String(), nil)
	if err != nil {
		return nil, err
	}
	req.Header.Set("User-Agent", "Muziko/1.0")
	resp, err := cli.Do(req)
	if err != nil {
		return nil, fmt.Errorf("拉取音源失败: %w", err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("拉取音源返回状态码 %d", resp.StatusCode)
	}
	const maxSourceBytes = 4 << 20
	raw, err := io.ReadAll(io.LimitReader(resp.Body, maxSourceBytes+1))
	if err != nil {
		return nil, fmt.Errorf("读取音源失败: %w", err)
	}
	if len(raw) > maxSourceBytes {
		return nil, errors.New("音源配置过大（超过 4MB）")
	}
	return bytes.TrimSpace(raw), nil
}

// FetchFromInput 从 http(s):// URL、原始 JSON 或裸 Base16384 压缩串获取并校验音源配置。
// 其中 import 会在落盘前展开并入，include 则原样保留到落盘文件并在每次启动时动态展开。
func FetchFromInput(ctx context.Context, dataDir, input string) ([]byte, *Config, error) {
	if input == "" {
		return nil, nil, errors.New("音源内容为空")
	}
	var (
		raw []byte
		err error
	)
	switch {
	case isHTTPURL(input):
		raw, err = fetchURLBytes(ctx, input)
	case strings.HasPrefix(input, "{"):
		raw = []byte(input)
	default:
		raw, err = DecodeCompressedSources(input)
	}
	if err != nil {
		return nil, nil, err
	}
	cfg, err := Parse(raw)
	if err != nil {
		return nil, nil, err
	}
	isEmpty := len(cfg.Include) == 0 && len(cfg.Import) == 0 && len(cfg.Order) == 0 && len(cfg.Headers) == 0 && len(cfg.Online) == 0 && len(cfg.Podcast) == 0 && len(cfg.Radio) == 0
	if isEmpty {
		return []byte("{}"), &Config{}, nil
	}
	savedCfg := cfg
	if len(cfg.Include) == 0 && len(cfg.Import) == 0 {
		// 未声明 include/import 的非空配置默认追加合并至当前配置（首次无磁盘文件时叠加 builtin）。
		var cur *Config
		if p := SourcesFilePath(dataDir); p != "" {
			if b, readErr := os.ReadFile(p); readErr == nil {
				if parsed, parseErr := Parse(b); parseErr == nil {
					cur = parsed
				}
			}
		}
		if cur != nil {
			savedCfg = mergeConfig(cur, cfg)
			savedCfg.Include = cur.Include
		} else {
			savedCfg.Include = []string{"builtin"}
		}
		if b, err := json.MarshalIndent(savedCfg, "", "  "); err == nil {
			raw = b
		}
	}
	visited := map[string]bool{}
	inc, err := resolveRefs(ctx, savedCfg.Include, dataDir, true, 0, visited)
	if err != nil {
		return nil, nil, err
	}
	imported, err := resolveRefs(ctx, cfg.Import, dataDir, true, 0, visited)
	if err != nil {
		return nil, nil, err
	}
	if len(cfg.Import) > 0 {
		savedCfg = mergeConfig(imported, cfg)
		savedCfg.Include = cfg.Include
		if b, err := json.MarshalIndent(savedCfg, "", "  "); err == nil {
			raw = b
		}
	}
	resolved := mergeConfig(inc, savedCfg)
	return raw, resolved, nil
}
