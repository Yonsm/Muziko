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
	Include  []string          `json:"include,omitempty"`
	Import   []string          `json:"import,omitempty"`
	Headers  map[string]string `json:"headers,omitempty"`
	Library  *bool             `json:"library,omitempty"`
	Online   []OnlineSource    `json:"online,omitempty"`
	Podcast  []PodcastSource   `json:"podcast,omitempty"`
	Radio     []RadioSource     `json:"radio,omitempty"`
	tabOrder  []string
	focusHint string
}

var defaultTabOrder = []string{"library", "online", "podcast", "radio"}

func isTabKey(k string) bool {
	return k == "library" || k == "online" || k == "podcast" || k == "radio"
}

func boolPtr(v bool) *bool { return &v }

func (c *Config) hasTab(k string) bool {
	switch k {
	case "library":
		return c.Library != nil
	case "online":
		return len(c.Online) > 0
	case "podcast":
		return len(c.Podcast) > 0
	case "radio":
		return len(c.Radio) > 0
	}
	return false
}

// TabOrder 返回按 JSON 顶层键顺序排列的有效一级页签列表。
func (c *Config) TabOrder() []string {
	if c == nil {
		return nil
	}
	out := make([]string, 0, 4)
	seen := make(map[string]bool, 4)
	for _, k := range append(slices.Clone(c.tabOrder), defaultTabOrder...) {
		if isTabKey(k) && c.hasTab(k) && !seen[k] {
			seen[k] = true
			out = append(out, k)
		}
	}
	return out
}

// LibraryDisabled 报告曲库是否被显式禁用（省略 library 字段时默认开启）。
func (c *Config) LibraryDisabled() bool {
	return c != nil && c.Library != nil && !*c.Library
}

// MarshalJSON 按 tabOrder 保持顶层页签键顺序输出 JSON。
func (c Config) MarshalJSON() ([]byte, error) {
	var buf bytes.Buffer
	buf.WriteByte('{')
	first := true
	writeField := func(k string, v any) error {
		var vb bytes.Buffer
		enc := json.NewEncoder(&vb)
		enc.SetEscapeHTML(false)
		if err := enc.Encode(v); err != nil {
			return err
		}
		if !first {
			buf.WriteByte(',')
		}
		first = false
		buf.WriteByte('"')
		buf.WriteString(k)
		buf.WriteString(`":`)
		buf.Write(bytes.TrimRight(vb.Bytes(), "\n"))
		return nil
	}
	if len(c.Include) > 0 {
		if err := writeField("include", c.Include); err != nil { return nil, err }
	}
	if len(c.Import) > 0 {
		if err := writeField("import", c.Import); err != nil { return nil, err }
	}
	if len(c.Headers) > 0 {
		if err := writeField("headers", c.Headers); err != nil { return nil, err }
	}
	for _, k := range c.TabOrder() {
		var err error
		switch k {
		case "library":
			err = writeField("library", *c.Library)
		case "online":
			err = writeField("online", c.Online)
		case "podcast":
			err = writeField("podcast", c.Podcast)
		case "radio":
			err = writeField("radio", c.Radio)
		}
		if err != nil { return nil, err }
	}
	buf.WriteByte('}')
	return buf.Bytes(), nil
}

func marshalConfig(cfg *Config, indent bool) ([]byte, error) {
	var buf bytes.Buffer
	enc := json.NewEncoder(&buf)
	enc.SetEscapeHTML(false)
	if indent {
		enc.SetIndent("", "  ")
	}
	if err := enc.Encode(cfg); err != nil {
		return nil, err
	}
	return bytes.TrimRight(buf.Bytes(), "\n"), nil
}

// SignSpec 描述内置请求签名（如酷狗 MD5 参数签名与 B 站 WBI 签名）。
type SignSpec struct {
	Type  string `json:"type,omitempty"`
	Salt  string `json:"salt,omitempty"`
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
	Disabled  bool         `json:"disabled,omitempty"`
	URL       string       `json:"url"`
	MobileURL string       `json:"mobileUrl,omitempty"`
	Keys      []string     `json:"keys,omitempty"`
	Need      []string     `json:"need,omitempty"`
	Hint      string       `json:"hint,omitempty"`
	QR        *QRLoginSpec `json:"qr,omitempty"`
	Refresh   *OpSpec      `json:"refresh,omitempty"`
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
	Disabled  bool                `json:"disabled,omitempty"`
	URL       string              `json:"url,omitempty"`
	Method    string              `json:"method,omitempty"`
	Headers   map[string]string   `json:"headers,omitempty"`
	Query     map[string]string   `json:"query,omitempty"`
	Body      any                 `json:"body,omitempty"`
	Cookie    bool                `json:"cookie,omitempty"`
	Raw       bool                `json:"raw,omitempty"`
	Sign      *SignSpec           `json:"sign,omitempty"`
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
	Save      map[string]string   `json:"save,omitempty"`
	Item      any                 `json:"item,omitempty"`
	Batch     int                 `json:"batch,omitempty"`
	Need      []string            `json:"need,omitempty"`
	TTL       int                 `json:"ttl,omitempty"`
}

// PlaylistResolveSpec 描述歌单分享链接、短链或复制文案的解析规则。
type PlaylistResolveSpec struct {
	ShortHosts []string `json:"shortHosts,omitempty"`
	Pattern    string   `json:"pattern,omitempty"`
}

// PlaylistSpec 描述在线音源的歌单广场、搜索、用户歌单、详情与克制写回规则。
type PlaylistSpec struct {
	Disabled bool                 `json:"disabled,omitempty"`
	Name     string               `json:"name,omitempty"`
	Mine     string               `json:"mine,omitempty"`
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

func (p *PlaylistSpec) mineLabel(short string) string {
	if p != nil { if s := strings.TrimSpace(p.Mine); s != "" { return s } }
	return short + "歌单"
}

// BoardItem 描述静态榜单条目（支持 "id:name" / "id:name:en" 紧凑串与对象双格式）。
type BoardItem struct {
	ID   string `json:"id"`
	Name string `json:"name"`
	En   string `json:"en,omitempty"`
}

func (b *BoardItem) UnmarshalJSON(data []byte) error {
	var s string
	if json.Unmarshal(data, &s) == nil {
		id, rest, ok := strings.Cut(s, ":")
		if !ok {
			b.ID, b.Name, b.En = id, id, ""
			return nil
		}
		name, en, _ := strings.Cut(rest, ":")
		b.ID, b.Name, b.En = id, name, en
		return nil
	}
	*b = BoardItem{}
	type alias BoardItem
	return json.Unmarshal(data, (*alias)(b))
}

func (b BoardItem) MarshalJSON() ([]byte, error) {
	if b.ID != "" && b.Name != "" && !strings.Contains(b.ID, ":") && !strings.Contains(b.Name, ":") && !strings.Contains(b.En, ":") {
		if b.En != "" {
			return json.Marshal(b.ID + ":" + b.Name + ":" + b.En)
		}
		return json.Marshal(b.ID + ":" + b.Name)
	}
	type alias BoardItem
	return json.Marshal(alias(b))
}

// BoardSpec 描述在线音源的榜单配置。
type BoardSpec struct {
	Disabled bool              `json:"disabled,omitempty"`
	Static   []BoardItem       `json:"static,omitempty"`
	Page    bool              `json:"page,omitempty"`
	Slice   bool              `json:"slice,omitempty"`
	Search  bool              `json:"search,omitempty"`
	URL     string            `json:"url,omitempty"`
	Method  string            `json:"method,omitempty"`
	Headers map[string]string `json:"headers,omitempty"`
	Query   map[string]string `json:"query,omitempty"`
	Body    any               `json:"body,omitempty"`
	Sign    *SignSpec         `json:"sign,omitempty"`
	OK      map[string]any    `json:"ok,omitempty"`
	List    string            `json:"list,omitempty"`
	Map     map[string]string `json:"map,omitempty"`
	State   map[string]string `json:"state,omitempty"`
	Tiers   map[string]string `json:"tiers,omitempty"`
}

// OnlineSource 描述一个动态在线音乐源（en 小写即规范 ID）。
type OnlineSource struct {
	En       string            `json:"en,omitempty"`
	Name     string            `json:"name,omitempty"`
	Disabled bool              `json:"disabled,omitempty"`
	Include  string            `json:"include,omitempty"`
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
	return s.Include == "" && (s.Name == "" || s.Name == s.En) && !s.Solo && !s.Cross && !s.Loose && s.Remote == "" && s.Sign == "" && len(s.Hosts) == 0 && len(s.Headers) == 0 && len(s.OK) == 0 && len(s.Play) == 0 && s.Login == nil && s.Init == nil && s.Ops == (OnlineSource{}).Ops
}
func (s OnlineSource) applyStub(base OnlineSource) OnlineSource { if s.Disabled { base.Disabled = true }; return base }

// FeaturedGroup 描述精选电台或播客的分组，避免每条重复写分类或基础前缀。
type FeaturedGroup struct {
	Name    string         `json:"name"`
	En      string         `json:"en,omitempty"`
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
	Disabled   bool              `json:"disabled,omitempty"`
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
	En        string          `json:"en,omitempty"`
	Name      string          `json:"name,omitempty"`
	Disabled  bool            `json:"disabled,omitempty"`
	Include   string          `json:"include,omitempty"`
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
	return s.Include == "" && (s.Name == "" || s.Name == s.En) && !s.Region && len(s.Regions) == 0 && s.Base == "" && len(s.Hosts) == 0 && len(s.Groups) == 0 && s.Group == nil && s.Countries == nil && s.Boards == nil && s.Search == nil
}
func (s RadioSource) applyStub(base RadioSource) RadioSource { if s.Disabled { base.Disabled = true }; return base }

// PodcastSource 描述一个动态播客子源（en 小写即规范 ID）。
type PodcastSource struct {
	En       string          `json:"en,omitempty"`
	Name     string          `json:"name,omitempty"`
	Disabled bool            `json:"disabled,omitempty"`
	Include  string          `json:"include,omitempty"`
	Region   bool            `json:"region,omitempty"`
	Regions  []string        `json:"regions,omitempty"`
	Groups   []FeaturedGroup `json:"groups,omitempty"`
	Group    *FeedOpSpec     `json:"group,omitempty"`
	Boards   *FeedOpSpec     `json:"boards,omitempty"`
	Search   *FeedOpSpec     `json:"search,omitempty"`
}

// ID 返回规范标识（直接使用 en）。
func (s PodcastSource) ID() string { return strings.TrimSpace(s.En) }
func (s PodcastSource) isStub() bool {
	return s.Include == "" && (s.Name == "" || s.Name == s.En) && !s.Region && len(s.Regions) == 0 && len(s.Groups) == 0 && s.Group == nil && s.Boards == nil && s.Search == nil
}
func (s PodcastSource) applyStub(base PodcastSource) PodcastSource { if s.Disabled { base.Disabled = true }; return base }

// Parse 解析并校验 sources.json 字节流（同时记录顶层一级页签键顺序）。
func Parse(raw []byte) (*Config, error) {
	trimmed := bytes.TrimSpace(config.StripUTF8BOM(raw))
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
	dec := json.NewDecoder(bytes.NewReader(trimmed))
	if tok, err := dec.Token(); err == nil && tok == json.Delim('{') {
		for dec.More() {
			k, err := dec.Token()
			if err != nil {
				break
			}
			if ks, ok := k.(string); ok && isTabKey(ks) && !slices.Contains(cfg.tabOrder, ks) {
				cfg.tabOrder = append(cfg.tabOrder, ks)
			}
			var skip json.RawMessage
			if err := dec.Decode(&skip); err != nil {
				break
			}
		}
	}
	if err := validateSources(cfg.Online, "在线", func(i int) (*string, *string, string) { return &cfg.Online[i].En, &cfg.Online[i].Name, cfg.Online[i].Include }); err != nil {
		return nil, err
	}
	if err := validateSources(cfg.Radio, "电台", func(i int) (*string, *string, string) { return &cfg.Radio[i].En, &cfg.Radio[i].Name, cfg.Radio[i].Include }); err != nil {
		return nil, err
	}
	if err := validateSources(cfg.Podcast, "播客", func(i int) (*string, *string, string) { return &cfg.Podcast[i].En, &cfg.Podcast[i].Name, cfg.Podcast[i].Include }); err != nil {
		return nil, err
	}
	return &cfg, nil
}

func validateSources[T any](items []T, label string, fields func(int) (en, name *string, inc string)) error {
	seen := make(map[string]bool, len(items))
	for i := range items {
		en, name, inc := fields(i)
		*en = strings.TrimSpace(*en)
		id := strings.ToLower(*en)
		if id == "" {
			if strings.TrimSpace(inc) != "" {
				continue
			}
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

func defaultBuiltinConfig() *Config {
	if len(BuiltinSourcesJSON) == 0 {
		return &Config{Library: boolPtr(true)}
	}
	cfg, err := Parse(BuiltinSourcesJSON)
	if err != nil || cfg == nil {
		return &Config{Library: boolPtr(true)}
	}
	return cfg
}

// EqualsBuiltin 报告配置与内置默认音源是否完全一致（用于保存时自动清理冗余 muziko.src）。
func EqualsBuiltin(cfg *Config) bool {
	if cfg == nil {
		return false
	}
	a, err1 := marshalConfig(cfg, false)
	b, err2 := marshalConfig(defaultBuiltinConfig(), false)
	return err1 == nil && err2 == nil && bytes.Equal(a, b)
}

// Load 优先加载 <dataDir>/muziko.src（并展开其中的 include/import），不存在时回退内置 sources.json。
func Load(dataDir string) (*Config, error) {
	if p := SourcesFilePath(dataDir); p != "" {
		if raw, err := os.ReadFile(p); err == nil {
			cfg, err := Parse(raw)
			if err == nil {
				ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
				defer cancel()
				_, resolved, _, _ := resolveConfig(ctx, cfg, dataDir, false)
				if resolved != nil {
					return resolved, nil
				}
				return cfg, nil
			}
			return defaultBuiltinConfig(), err
		}
	}
	return defaultBuiltinConfig(), nil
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

func expandItemIncludes[T any](ctx context.Context, items []T, dataDir string, strict bool,
	getRef func(T) (id, name, inc string, dis bool),
	pick func(*Config) []T,
	applyMeta func(T, string, bool) T,
) ([]T, error) {
	if !slices.ContainsFunc(items, func(it T) bool { _, _, inc, _ := getRef(it); return strings.TrimSpace(inc) != "" }) {
		return items, nil
	}
	out := make([]T, 0, len(items))
	for _, it := range items {
		id, name, inc, dis := getRef(it)
		inc = strings.TrimSpace(inc)
		if inc == "" {
			out = append(out, it)
			continue
		}
		sub, err := resolveRefs(ctx, []string{inc}, dataDir, strict, 0, map[string]bool{})
		if err != nil {
			return nil, err
		}
		cands := pick(sub)
		if id == "" {
			for _, c := range cands {
				out = append(out, applyMeta(c, "", dis))
			}
			continue
		}
		for _, c := range cands {
			cid, _, _, _ := getRef(c)
			if strings.EqualFold(cid, id) {
				ovName := ""
				if name != "" && name != id {
					ovName = name
				}
				out = append(out, applyMeta(c, ovName, dis))
				break
			}
		}
	}
	return out, nil
}

func mergeByID[T interface {
	ID() string
	isStub() bool
	applyStub(T) T
}](base, overlay []T) []T {
	if len(overlay) == 0 {
		return slices.Clone(base)
	}
	normID := func(item T) string { return strings.ToLower(item.ID()) }
	if !slices.ContainsFunc(overlay, func(item T) bool { return item.isStub() }) {
		overByID := make(map[string]T, len(overlay))
		for _, item := range overlay {
			if id := normID(item); id != "" {
				overByID[id] = item
			}
		}
		used := make(map[string]bool, len(overlay))
		out := make([]T, 0, len(base)+len(overlay))
		for _, b := range base {
			id := normID(b)
			if item, ok := overByID[id]; ok {
				out = append(out, item)
				used[id] = true
			} else {
				out = append(out, b)
			}
		}
		for _, item := range overlay {
			if id := normID(item); id == "" || !used[id] {
				out = append(out, item)
			}
		}
		return out
	}
	baseByID := make(map[string]T, len(base))
	for _, b := range base {
		baseByID[normID(b)] = b
	}
	seen := make(map[string]bool, len(overlay))
	out := make([]T, 0, len(base)+len(overlay))
	var wildStub *T
	dropRest := false
	for _, item := range overlay {
		id := normID(item)
		if id == "-" && item.isStub() {
			dropRest = true
			continue
		}
		if id == "*" && item.isStub() {
			cp := item
			wildStub = &cp
			continue
		}
		seen[id] = true
		if item.isStub() {
			if b, ok := baseByID[id]; ok {
				out = append(out, item.applyStub(b))
			}
			continue
		}
		out = append(out, item)
	}
	if dropRest {
		return out
	}
	for _, b := range base {
		if !seen[normID(b)] {
			if wildStub != nil {
				b = (*wildStub).applyStub(b)
			}
			out = append(out, b)
		}
	}
	return out
}

func insertTabOrder(base, overlay []string) []string {
	out := make([]string, 0, 4)
	for _, k := range base {
		if isTabKey(k) && !slices.Contains(out, k) {
			out = append(out, k)
		}
	}
	for _, k := range overlay {
		if !isTabKey(k) || slices.Contains(out, k) {
			continue
		}
		pos := len(out)
		if defIdx := slices.Index(defaultTabOrder, k); defIdx >= 0 {
			inserted := false
			for i := defIdx - 1; i >= 0; i-- {
				if idx := slices.Index(out, defaultTabOrder[i]); idx >= 0 {
					pos = idx + 1
					inserted = true
					break
				}
			}
			if !inserted {
				for i := defIdx + 1; i < len(defaultTabOrder); i++ {
					if idx := slices.Index(out, defaultTabOrder[i]); idx >= 0 {
						pos = idx
						break
					}
				}
			}
		}
		out = slices.Insert(out, pos, k)
	}
	return out
}

func mergeTabOrder(base, overlay []string) []string {
	if len(base) == 0 || len(overlay) >= len(base) {
		out := make([]string, 0, 4)
		for _, k := range append(slices.Clone(overlay), base...) {
			if isTabKey(k) && !slices.Contains(out, k) {
				out = append(out, k)
			}
		}
		return out
	}
	return insertTabOrder(base, overlay)
}

func mergeConfig(base, overlay *Config) *Config {
	out := &Config{
		Library:  base.Library,
		Online:   mergeByID(base.Online, overlay.Online),
		Radio:    mergeByID(base.Radio, overlay.Radio),
		Podcast:  mergeByID(base.Podcast, overlay.Podcast),
		tabOrder: mergeTabOrder(base.tabOrder, overlay.tabOrder),
	}
	if overlay.Library != nil {
		out.Library = boolPtr(*overlay.Library)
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

func readSavedConfig(dataDir string) *Config {
	if p := SourcesFilePath(dataDir); p != "" {
		if b, err := os.ReadFile(p); err == nil {
			if cfg, err := Parse(b); err == nil {
				return cfg
			}
		}
	}
	return nil
}

func resolveConfig(ctx context.Context, cfg *Config, dataDir string, strict bool) (*Config, *Config, []byte, error) {
	visited := map[string]bool{}
	inc, err := resolveRefs(ctx, cfg.Include, dataDir, strict, 0, visited)
	if err != nil {
		return nil, nil, nil, err
	}
	imp, err := resolveRefs(ctx, cfg.Import, dataDir, strict, 0, visited)
	if err != nil {
		return nil, nil, nil, err
	}
	saved := cfg
	if len(cfg.Import) > 0 {
		saved = mergeConfig(imp, cfg)
		saved.Include = cfg.Include
	}
	resolved := mergeConfig(inc, saved)
	if resolved.Online, err = expandItemIncludes(ctx, resolved.Online, dataDir, strict,
		func(s OnlineSource) (string, string, string, bool) { return s.ID(), s.Name, s.Include, s.Disabled },
		func(c *Config) []OnlineSource { return c.Online },
		func(s OnlineSource, name string, dis bool) OnlineSource {
			if name != "" { s.Name = name }
			if dis { s.Disabled = true }
			return s
		}); err != nil {
		return nil, nil, nil, err
	}
	if resolved.Podcast, err = expandItemIncludes(ctx, resolved.Podcast, dataDir, strict,
		func(s PodcastSource) (string, string, string, bool) { return s.ID(), s.Name, s.Include, s.Disabled },
		func(c *Config) []PodcastSource { return c.Podcast },
		func(s PodcastSource, name string, dis bool) PodcastSource {
			if name != "" { s.Name = name }
			if dis { s.Disabled = true }
			return s
		}); err != nil {
		return nil, nil, nil, err
	}
	if resolved.Radio, err = expandItemIncludes(ctx, resolved.Radio, dataDir, strict,
		func(s RadioSource) (string, string, string, bool) { return s.ID(), s.Name, s.Include, s.Disabled },
		func(c *Config) []RadioSource { return c.Radio },
		func(s RadioSource, name string, dis bool) RadioSource {
			if name != "" { s.Name = name }
			if dis { s.Disabled = true }
			return s
		}); err != nil {
		return nil, nil, nil, err
	}
	raw, err := marshalConfig(saved, true)
	return saved, resolved, raw, err
}

// FetchFromInput 从 http(s):// URL、原始 JSON 或裸 Base16384 压缩串获取并校验音源配置。
// 其中 import 会在落盘前展开并入，include 则原样保留到落盘文件并在每次启动时动态展开。
func FetchFromInput(ctx context.Context, dataDir, input string) ([]byte, *Config, error) {
	input = strings.TrimSpace(strings.TrimPrefix(input, "\ufeff"))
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
	if cfg.isEmpty() {
		return []byte("{}"), &Config{}, nil
	}
	inputCfg := cfg
	if len(cfg.Include) == 0 && len(cfg.Import) == 0 {
		base := readSavedConfig(dataDir)
		if base == nil {
			base = defaultBuiltinConfig()
		}
		inc := base.Include
		order := insertTabOrder(base.TabOrder(), cfg.TabOrder())
		cfg = mergeConfig(base, cfg)
		cfg.tabOrder = order
		cfg.Include = inc
	}
	_, resolved, out, err := resolveConfig(ctx, cfg, dataDir, true)
	if err == nil && resolved != nil {
		resolved.focusHint = FirstEnabledSource(inputCfg, resolved)
	}
	return out, resolved, err
}

func firstChangedInSlice[T interface{ ID() string }](before, after []T, isDisabled func(T) bool) string {
	beforeMap := make(map[string]T, len(before))
	for _, b := range before {
		beforeMap[strings.ToLower(b.ID())] = b
	}
	for _, a := range after {
		if isDisabled(a) {
			continue
		}
		id := a.ID()
		b, ok := beforeMap[strings.ToLower(id)]
		if !ok || isDisabled(b) {
			return id
		}
		ba, _ := json.Marshal(a)
		bb, _ := json.Marshal(b)
		if !bytes.Equal(ba, bb) {
			return id
		}
	}
	return ""
}

// FirstChangedSource 对比变更前后已展开配置，返回首个新增或修改的启用音源（如 "online:NTES"、"library"）。
func FirstChangedSource(before, after *Config) string {
	if after == nil {
		return ""
	}
	if before == nil {
		before = &Config{}
	}
	for _, tab := range after.TabOrder() {
		switch tab {
		case "library":
			if !after.LibraryDisabled() && before.LibraryDisabled() {
				return "library"
			}
		case "online":
			if id := firstChangedInSlice(before.Online, after.Online, func(s OnlineSource) bool { return s.Disabled }); id != "" {
				return "online:" + id
			}
		case "podcast":
			if id := firstChangedInSlice(before.Podcast, after.Podcast, func(s PodcastSource) bool { return s.Disabled }); id != "" {
				return "podcast:" + id
			}
		case "radio":
			if id := firstChangedInSlice(before.Radio, after.Radio, func(s RadioSource) bool { return s.Disabled }); id != "" {
				return "radio:" + id
			}
		}
	}
	return after.focusHint
}

func firstEnabledInSlice[T interface{ ID() string }](input, after []T, isDisabled func(T) bool) string {
	for _, s := range input {
		if isDisabled(s) {
			continue
		}
		if idx := slices.IndexFunc(after, func(a T) bool { return !isDisabled(a) && strings.EqualFold(a.ID(), s.ID()) }); idx >= 0 {
			return after[idx].ID()
		}
	}
	return ""
}

// FirstEnabledSource 返回输入配置中首个在最终生效配置里处于启用状态的音源。
func FirstEnabledSource(input, after *Config) string {
	if input == nil || after == nil {
		return ""
	}
	for _, tab := range input.TabOrder() {
		switch tab {
		case "library":
			if !after.LibraryDisabled() {
				return "library"
			}
		case "online":
			if id := firstEnabledInSlice(input.Online, after.Online, func(s OnlineSource) bool { return s.Disabled }); id != "" {
				return "online:" + id
			}
		case "podcast":
			if id := firstEnabledInSlice(input.Podcast, after.Podcast, func(s PodcastSource) bool { return s.Disabled }); id != "" {
				return "podcast:" + id
			}
		case "radio":
			if id := firstEnabledInSlice(input.Radio, after.Radio, func(s RadioSource) bool { return s.Disabled }); id != "" {
				return "radio:" + id
			}
		}
	}
	return ""
}

// SourceRow 描述扁平音源开关列表中的单行（由 Go 按语言渲染层级缩进，供各端直接呈现）。
type SourceRow struct {
	ID    string `json:"id"`
	Label string `json:"label"`
	On    bool   `json:"on"`
}

func (c *Config) isEmpty() bool {
	return len(c.Include) == 0 && len(c.Import) == 0 && c.Library == nil &&
		len(c.Headers) == 0 && len(c.Online) == 0 && len(c.Podcast) == 0 && len(c.Radio) == 0
}

// ApplyDisabled 按节点级 disabled 字段非破坏性裁剪音源与高频子能力。
func ApplyDisabled(cfg *Config) *Config {
	if cfg == nil {
		return nil
	}
	out := *cfg
	out.Online, out.Podcast, out.Radio = nil, nil, nil
	for _, s := range cfg.Online {
		if s.Disabled {
			continue
		}
		if s.Ops.Boards != nil && s.Ops.Boards.Disabled {
			s.Ops.Boards = nil
		}
		if s.Login != nil && s.Login.Disabled {
			s.Login, s.Ops.Profile = nil, nil
		}
		if pl := s.Ops.Playlists; pl != nil {
			if pl.Disabled {
				s.Ops.Playlists = nil
			} else {
				cp := *pl
				if cp.User != nil && cp.User.Disabled {
					cp.User = nil
				}
				if (cp.Create != nil && cp.Create.Disabled) || (cp.Add != nil && cp.Add.Disabled) {
					cp.Create, cp.Add = nil, nil
				}
				s.Ops.Playlists = &cp
			}
		}
		out.Online = append(out.Online, s)
	}
	for _, s := range cfg.Podcast {
		if s.Disabled {
			continue
		}
		if s.Boards != nil && s.Boards.Disabled {
			s.Boards = nil
		}
		if s.Search != nil && s.Search.Disabled {
			s.Search = nil
		}
		out.Podcast = append(out.Podcast, s)
	}
	for _, s := range cfg.Radio {
		if s.Disabled {
			continue
		}
		if s.Boards != nil && s.Boards.Disabled {
			s.Boards = nil
		}
		if s.Search != nil && s.Search.Disabled {
			s.Search = nil
		}
		out.Radio = append(out.Radio, s)
	}
	return &out
}

// InspectFlat 按 JSON 顶层键与数组顺序生成三级所见即所得开关清单（一级页签 / 二级音源 / 三级能力）。
func InspectFlat(rawCfg *Config, lang string) []SourceRow {
	if rawCfg == nil {
		rawCfg = &Config{}
	}
	en := isEnLang(lang)
	tr := func(zh, e string) string {
		if en {
			return e
		}
		return zh
	}
	rows := make([]SourceRow, 0, 20)
	add := func(id, label string, on bool) bool {
		rows = append(rows, SourceRow{ID: id, Label: label, On: on})
		return on
	}
	srcLabel := func(id, name string) string {
		if en || name == "" {
			return id
		}
		return name
	}
	addFeed := func(mod, sid, name string, dis bool, boards, search *FeedOpSpec) {
		if sid == "" {
			return
		}
		id := mod + ":" + sid
		if add(id, "  └ "+srcLabel(sid, name), !dis) {
			if boards != nil {
				add(id+".boards", "    └ "+tr("榜单发现", "Charts"), !boards.Disabled)
			}
			if search != nil {
				add(id+".search", "    └ "+tr("关键词搜索", "Search"), !search.Disabled)
			}
		}
	}
	if rawCfg.Library == nil {
		add("library", tr("曲库", "Library"), true)
	}
	for _, tab := range rawCfg.TabOrder() {
		switch tab {
		case "library":
			add("library", tr("曲库", "Library"), *rawCfg.Library)
		case "online":
			tabOn := slices.ContainsFunc(rawCfg.Online, func(s OnlineSource) bool { return !s.Disabled })
			if !add("online", tr("发现", "Discover"), tabOn) {
				continue
			}
			for _, s := range rawCfg.Online {
				sid := s.ID()
				if sid == "" {
					continue
				}
				id := "online:" + sid
				if !add(id, "  └ "+srcLabel(sid, s.Name), !s.Disabled) {
					continue
				}
				if s.Ops.Boards != nil {
					add(id+".boards", "    └ "+tr("官方榜单", "Charts"), !s.Ops.Boards.Disabled)
				}
				if s.Login != nil {
					add(id+".login", "    └ "+tr("会员登录", "Member Login"), !s.Login.Disabled)
				}
				if pl := s.Ops.Playlists; pl != nil {
					sn := srcLabel(sid, s.Name)
					plLbl := strings.TrimSpace(pl.Name)
					if en || plLbl == "" {
						plLbl = tr("平台歌单", "Playlists")
					}
					if add(id+".playlists", "    └ "+plLbl, !pl.Disabled) {
						if pl.User != nil {
							add(id+".playlists.user", "      └ "+tr("我的-"+pl.mineLabel(sn), "Mine - "+sn), !pl.User.Disabled)
						}
						if pl.Create != nil || pl.Add != nil {
							pushOff := (pl.Create != nil && pl.Create.Disabled) || (pl.Add != nil && pl.Add.Disabled)
							add(id+".playlists.push", "      └ "+tr("推至"+sn, "Push to "+sn), !pushOff)
						}
					}
				}
			}
		case "podcast":
			if add("podcast", tr("播客", "Podcast"), slices.ContainsFunc(rawCfg.Podcast, func(s PodcastSource) bool { return !s.Disabled })) {
				for _, s := range rawCfg.Podcast {
					addFeed("podcast", s.ID(), s.Name, s.Disabled, s.Boards, s.Search)
				}
			}
		case "radio":
			if add("radio", tr("电台", "Radio"), slices.ContainsFunc(rawCfg.Radio, func(s RadioSource) bool { return !s.Disabled })) {
				for _, s := range rawCfg.Radio {
					addFeed("radio", s.ID(), s.Name, s.Disabled, s.Boards, s.Search)
				}
			}
		}
	}
	return rows
}

// ExportTianshu 将配置脱敏（移除手写 Cookie/Authorization 头）并编码为裸 Base16384 天书。
func ExportTianshu(rawCfg *Config) string {
	if rawCfg == nil {
		return ""
	}
	b, err := marshalConfig(rawCfg, false)
	if err != nil {
		return ""
	}
	clean, err := Parse(b)
	if err != nil {
		return ""
	}
	strip := func(h map[string]string) {
		for k := range h {
			if lk := strings.ToLower(k); lk == "cookie" || lk == "authorization" {
				delete(h, k)
			}
		}
	}
	strip(clean.Headers)
	for i := range clean.Online {
		strip(clean.Online[i].Headers)
		strip(clean.Online[i].Play)
	}
	if !clean.isEmpty() && len(clean.Include) == 0 && len(clean.Import) == 0 {
		if len(BuiltinSourcesJSON) == 0 {
			clean.Import = []string{""}
		} else {
			base := defaultBuiltinConfig()
			ba, _ := marshalConfig(clean, false)
			bb, _ := marshalConfig(base, false)
			if len(ba) > 0 && bytes.Equal(ba, bb) {
				clean = &Config{Import: []string{"builtin"}}
			} else {
				clean.Import = []string{"builtin"}
				clean.Online = foldBuiltin(clean.Online, base.Online, func(id string, d bool) OnlineSource { return OnlineSource{En: id, Disabled: d} }, func(s *OnlineSource) *bool { return &s.Disabled })
				clean.Podcast = foldBuiltin(clean.Podcast, base.Podcast, func(id string, d bool) PodcastSource { return PodcastSource{En: id, Disabled: d} }, func(s *PodcastSource) *bool { return &s.Disabled })
				clean.Radio = foldBuiltin(clean.Radio, base.Radio, func(id string, d bool) RadioSource { return RadioSource{En: id, Disabled: d} }, func(s *RadioSource) *bool { return &s.Disabled })
			}
		}
	}
	out, err := marshalConfig(clean, false)
	if err != nil {
		return ""
	}
	s, _ := EncodeCompressedSources(out)
	return s
}

func foldBuiltin[T interface{ ID() string }](cur, base []T, stub func(string, bool) T, dis func(*T) *bool) []T {
	byID := make(map[string]T, len(base))
	for _, b := range base {
		byID[strings.ToLower(b.ID())] = b
	}
	seen, out, hasStub := make(map[string]bool, len(cur)), make([]T, 0, len(cur)+1), false
	for _, it := range cur {
		id := strings.ToLower(it.ID())
		seen[id] = true
		if b, ok := byID[id]; ok {
			d, c := *dis(&it), it
			if !*dis(&b) || d {
				*dis(&c), *dis(&b) = false, false
				ja, _ := json.Marshal(c)
				jb, _ := json.Marshal(b)
				if bytes.Equal(ja, jb) {
					out = append(out, stub(it.ID(), d))
					hasStub = true
					continue
				}
			}
		}
		out = append(out, it)
	}
	if len(base) > 0 && !seen["-"] && (!hasStub || slices.ContainsFunc(base, func(b T) bool { return !seen[strings.ToLower(b.ID())] })) {
		return append(out, stub("-", false))
	}
	return out
}

// ManageRequest 描述统一音源管理 RPC 参数（支持纯内存预览、开关、删除、上下移、恢复默认与整份编辑）。
type ManageRequest struct {
	Raw     string `json:"raw,omitempty"`
	Toggle  string `json:"toggle,omitempty"`
	Del     string `json:"del,omitempty"`
	Move    string `json:"move,omitempty"`
	Default bool   `json:"default,omitempty"`
	Preview bool   `json:"preview,omitempty"`
	Lang    string `json:"lang,omitempty"`
}

func splitSourceID(id string) (mod, sid, sub string) {
	mod, rest, ok := strings.Cut(id, ":")
	if !ok {
		return id, "", ""
	}
	sid, sub, _ = strings.Cut(rest, ".")
	return mod, sid, sub
}

func applyToggle(cfg *Config, id string) {
	mod, sid, sub := splitSourceID(id)
	switch mod {
	case "library":
		if cfg.Library == nil {
			if !slices.Contains(cfg.tabOrder, "library") {
				cfg.tabOrder = append([]string{"library"}, cfg.tabOrder...)
			}
			cfg.Library = boolPtr(false)
		} else {
			*cfg.Library = !*cfg.Library
		}
	case "online":
		if sid == "" {
			anyOn := slices.ContainsFunc(cfg.Online, func(s OnlineSource) bool { return !s.Disabled })
			for i := range cfg.Online {
				cfg.Online[i].Disabled = anyOn
			}
			return
		}
		for i := range cfg.Online {
			if !strings.EqualFold(cfg.Online[i].ID(), sid) {
				continue
			}
			s := &cfg.Online[i]
			switch sub {
			case "":
				s.Disabled = !s.Disabled
			case "boards":
				if s.Ops.Boards != nil { s.Ops.Boards.Disabled = !s.Ops.Boards.Disabled }
			case "login":
				if s.Login != nil { s.Login.Disabled = !s.Login.Disabled }
			case "playlists":
				if s.Ops.Playlists != nil { s.Ops.Playlists.Disabled = !s.Ops.Playlists.Disabled }
			case "playlists.user":
				if s.Ops.Playlists != nil && s.Ops.Playlists.User != nil {
					s.Ops.Playlists.User.Disabled = !s.Ops.Playlists.User.Disabled
				}
			case "playlists.push":
				if pl := s.Ops.Playlists; pl != nil {
					wasOff := (pl.Create != nil && pl.Create.Disabled) || (pl.Add != nil && pl.Add.Disabled)
					if pl.Create != nil { pl.Create.Disabled = !wasOff }
					if pl.Add != nil { pl.Add.Disabled = !wasOff }
				}
			}
			return
		}
	case "podcast":
		toggleFeed(cfg.Podcast, sid, sub, func(i int) (string, *bool, *FeedOpSpec, *FeedOpSpec) {
			return cfg.Podcast[i].ID(), &cfg.Podcast[i].Disabled, cfg.Podcast[i].Boards, cfg.Podcast[i].Search
		})
	case "radio":
		toggleFeed(cfg.Radio, sid, sub, func(i int) (string, *bool, *FeedOpSpec, *FeedOpSpec) {
			return cfg.Radio[i].ID(), &cfg.Radio[i].Disabled, cfg.Radio[i].Boards, cfg.Radio[i].Search
		})
	}
}

func toggleFeed[T any](items []T, sid, sub string, fields func(int) (string, *bool, *FeedOpSpec, *FeedOpSpec)) {
	if sid == "" {
		anyOn := false
		for i := range items {
			if _, dis, _, _ := fields(i); !*dis { anyOn = true; break }
		}
		for i := range items {
			_, dis, _, _ := fields(i)
			*dis = anyOn
		}
		return
	}
	for i := range items {
		id, dis, boards, search := fields(i)
		if !strings.EqualFold(id, sid) {
			continue
		}
		switch sub {
		case "":
			*dis = !*dis
		case "boards":
			if boards != nil { boards.Disabled = !boards.Disabled }
		case "search":
			if search != nil { search.Disabled = !search.Disabled }
		}
		return
	}
}

func applyDel(cfg *Config, id string) {
	mod, sid, sub := splitSourceID(id)
	dropTab := func(k string) { cfg.tabOrder = slices.DeleteFunc(cfg.tabOrder, func(x string) bool { return x == k }) }
	switch mod {
	case "library":
		if cfg.Library == nil && !slices.Contains(cfg.tabOrder, "library") {
			cfg.tabOrder = append([]string{"library"}, cfg.tabOrder...)
		}
		cfg.Library = boolPtr(false)
	case "online":
		if sid == "" {
			cfg.Online = nil
			dropTab("online")
			return
		}
		if sub == "" {
			cfg.Online = slices.DeleteFunc(cfg.Online, func(s OnlineSource) bool { return strings.EqualFold(s.ID(), sid) })
			if len(cfg.Online) == 0 { dropTab("online") }
			return
		}
		for i := range cfg.Online {
			if !strings.EqualFold(cfg.Online[i].ID(), sid) {
				continue
			}
			s := &cfg.Online[i]
			switch sub {
			case "boards":
				s.Ops.Boards = nil
			case "login":
				s.Login, s.Ops.Profile = nil, nil
			case "playlists":
				s.Ops.Playlists = nil
			case "playlists.user":
				if s.Ops.Playlists != nil { s.Ops.Playlists.User = nil }
			case "playlists.push":
				if s.Ops.Playlists != nil { s.Ops.Playlists.Create, s.Ops.Playlists.Add = nil, nil }
			}
			return
		}
	case "podcast":
		delFeed(&cfg.Podcast, sid, sub, func() { dropTab("podcast") }, func(s *PodcastSource, sub string) {
			if sub == "boards" {
				s.Boards = nil
			} else if sub == "search" {
				s.Search = nil
			}
		})
	case "radio":
		delFeed(&cfg.Radio, sid, sub, func() { dropTab("radio") }, func(s *RadioSource, sub string) {
			if sub == "boards" {
				s.Boards = nil
			} else if sub == "search" {
				s.Search = nil
			}
		})
	}
}

func delFeed[T interface{ ID() string }](items *[]T, sid, sub string, drop func(), clearSub func(*T, string)) {
	if sid == "" {
		*items = nil
		drop()
		return
	}
	if sub == "" {
		*items = slices.DeleteFunc(*items, func(s T) bool { return strings.EqualFold(s.ID(), sid) })
		if len(*items) == 0 {
			drop()
		}
		return
	}
	for i := range *items {
		if !strings.EqualFold((*items)[i].ID(), sid) {
			continue
		}
		clearSub(&(*items)[i], sub)
		return
	}
}

func swapItem[T interface{ ID() string }](items []T, sid string, delta int) {
	for i := range items {
		if strings.EqualFold(items[i].ID(), sid) {
			for j := i + delta; j >= 0 && j < len(items); j += delta {
				if items[j].ID() != "" {
					items[i], items[j] = items[j], items[i]
					return
				}
			}
			return
		}
	}
}

func applyMove(cfg *Config, move string) {
	idx := strings.LastIndex(move, ":")
	if idx <= 0 {
		return
	}
	id, dir := move[:idx], move[idx+1:]
	delta := 0
	if dir == "up" {
		delta = -1
	} else if dir == "down" {
		delta = 1
	} else {
		return
	}
	mod, sid, sub := splitSourceID(id)
	if sub != "" {
		return
	}
	if sid == "" {
		order := cfg.TabOrder()
		if cfg.Library == nil {
			order = append([]string{"library"}, order...)
		}
		if i := slices.Index(order, mod); i >= 0 {
			if j := i + delta; j >= 0 && j < len(order) {
				order[i], order[j] = order[j], order[i]
				if cfg.Library == nil {
					cfg.Library = boolPtr(true)
				}
				cfg.tabOrder = order
			}
		}
		return
	}
	switch mod {
	case "online":
		swapItem(cfg.Online, sid, delta)
	case "podcast":
		swapItem(cfg.Podcast, sid, delta)
	case "radio":
		swapItem(cfg.Radio, sid, delta)
	}
}

func flattenBuiltinInclude(cfg *Config) *Config {
	if !slices.Contains(cfg.Include, "builtin") {
		return cfg
	}
	rest := slices.DeleteFunc(slices.Clone(cfg.Include), func(s string) bool { return s == "builtin" })
	merged := mergeConfig(defaultBuiltinConfig(), cfg)
	merged.Include = rest
	merged.Import = cfg.Import
	return merged
}

// Manage 统一处理读取、内存草稿变更（toggle / del / move / default / preview）与整份直编，返回配置对象、JSON、展开结果、开关行与脱敏天书。
func Manage(ctx context.Context, dataDir string, req ManageRequest) (*Config, []byte, *Config, []SourceRow, string, error) {
	var (
		rawCfg *Config
		err    error
	)
	switch {
	case req.Default:
		rawCfg = defaultBuiltinConfig()
	case strings.TrimSpace(strings.TrimPrefix(req.Raw, "\ufeff")) != "":
		trimmed := strings.TrimSpace(strings.TrimPrefix(req.Raw, "\ufeff"))
		if strings.HasPrefix(trimmed, "{") {
			rawCfg, err = Parse([]byte(trimmed))
		} else {
			var fetched []byte
			if fetched, _, err = FetchFromInput(ctx, dataDir, trimmed); err == nil {
				rawCfg, err = Parse(fetched)
			}
		}
	default:
		if rawCfg = readSavedConfig(dataDir); rawCfg == nil {
			rawCfg = defaultBuiltinConfig()
		}
	}
	if err != nil {
		return nil, nil, nil, nil, "", err
	}
	rawCfg = flattenBuiltinInclude(rawCfg)
	if req.Toggle != "" {
		applyToggle(rawCfg, req.Toggle)
	}
	if req.Del != "" {
		applyDel(rawCfg, req.Del)
	}
	if req.Move != "" {
		applyMove(rawCfg, req.Move)
	}
	saved, resolved, rawBytes, err := resolveConfig(ctx, rawCfg, dataDir, !req.Preview && strings.TrimSpace(req.Raw) != "")
	if err != nil {
		return nil, nil, nil, nil, "", err
	}
	return saved, rawBytes, resolved, InspectFlat(saved, req.Lang), ExportTianshu(saved), nil
}
