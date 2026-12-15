// Package update 提供双源容错的 Muziko 全端版本检查、SemVer 比对、产物匹配与内存缓存能力。
package update

import (
	"bytes"
	"cmp"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"runtime"
	"strconv"
	"strings"
	"sync"
	"time"

	"muziko/config"
	"muziko/netx"
)

const (
	// EnvUpdateURL 指定覆盖默认静态 latest.json 地址的环境变量名。
	EnvUpdateURL = "MUZIKO_UPDATE_URL"

	// DefaultCacheTTL 为上游版本信息的默认内存缓存时长。
	DefaultCacheTTL = 6 * time.Hour

	// LatestJSONTimeout 与 GitHubAPITimeout 分别约束静态清单与 GitHub Releases API 的单次请求超时。
	LatestJSONTimeout = 6 * time.Second
	GitHubAPITimeout  = 8 * time.Second

	maxResponseBytes = 2 << 20
)

// DefaultLatestJSONURL 与 DefaultGitHubLatestAPI 基于代码仓库地址派生默认双源端点。
var (
	DefaultLatestJSONURL   = config.RepoURL + "/releases/latest/download/latest.json"
	DefaultGitHubLatestAPI = "https://api.github.com/repos/" + config.RepoSlug + "/releases/latest"
)

// ErrRateLimited 表示上游版本接口返回限流响应（HTTP 403/429）。
var ErrRateLimited = errors.New("版本检查请求过于频繁，请稍后重试")

// FlexBool 支持 JSON 中的布尔值、字符串（"1"/"true"）或数字（1/0）。
type FlexBool bool

func (b *FlexBool) UnmarshalJSON(data []byte) error {
	trimmed := bytes.TrimSpace(data)
	if len(trimmed) == 0 || bytes.Equal(trimmed, []byte("null")) {
		*b = false
		return nil
	}
	var vb bool
	if err := json.Unmarshal(trimmed, &vb); err == nil {
		*b = FlexBool(vb)
		return nil
	}
	var vs string
	if err := json.Unmarshal(trimmed, &vs); err == nil {
		*b = FlexBool(ParseBoolParam(vs))
		return nil
	}
	var vn float64
	if err := json.Unmarshal(trimmed, &vn); err == nil {
		*b = FlexBool(vn != 0)
		return nil
	}
	return fmt.Errorf("invalid bool value: %s", string(trimmed))
}

// ParseBoolParam 解析 URL 查询参数或文本开关（"1"/"true"/"yes"/"on"）。
func ParseBoolParam(raw string) bool {
	switch strings.ToLower(strings.TrimSpace(raw)) {
	case "1", "true", "yes", "on":
		return true
	default:
		return false
	}
}

// Request 描述单次检查更新请求的客户端目标环境与刷新选项。
type Request struct {
	Platform      string `json:"platform"`
	Arch          string `json:"arch"`
	PackageType   string `json:"packageType"`
	ClientVersion string `json:"clientVersion"`
	Force         bool   `json:"force"`
}

// Result 描述统一返回给 HTTP 与 C-ABI 客户端的版本检查结果契约。
type Result struct {
	CurrentVersion       string `json:"currentVersion"`
	HasUpdate            bool   `json:"hasUpdate"`
	ServerCurrentVersion string `json:"serverCurrentVersion"`
	ServerHasUpdate      bool   `json:"serverHasUpdate"`
	LatestVersion        string `json:"latestVersion"`
	PublishedAt          string `json:"publishedAt"`
	ReleaseNotes         string `json:"releaseNotes"`
	ReleaseURL           string `json:"releaseUrl"`
	DownloadURL          string `json:"downloadUrl"`
	AssetName            string `json:"assetName"`
	AssetSize            int64  `json:"assetSize"`
	SHA256               string `json:"sha256"`
	CheckedAt            string `json:"checkedAt"`
}

// Asset 描述单个发行版构建产物的元数据。
type Asset struct {
	Name        string
	DownloadURL string
	Size        int64
	SHA256      string
	Platform    string
	Arch        string
	PackageType string
}

// ReleaseInfo 描述一次上游检查获得的完整发行版摘要与产物清单。
type ReleaseInfo struct {
	Version      string
	PublishedAt  string
	ReleaseNotes string
	ReleaseURL   string
	Assets       []Asset
	CheckedAt    string
}

// CheckerConfig 配置 Checker 的上游地址、超时、缓存时长与运行环境（用于测试注入）。
type CheckerConfig struct {
	LatestJSONURL string
	GitHubAPIURL  string
	LatestTimeout time.Duration
	GitHubTimeout time.Duration
	CacheTTL      time.Duration
	HTTPClient    *http.Client
	Now           func() time.Time
	ServerVersion func() string
	HostOS        string
	HostArch      string
}

// Checker 实现双源容错、6 小时内存缓存与并发安全的全端更新检查器。
type Checker struct {
	cfg CheckerConfig

	latestClient *http.Client
	githubClient *http.Client

	fetchMu  sync.Mutex
	mu       sync.RWMutex
	cached   *ReleaseInfo
	cachedAt time.Time
}

// NewChecker 创建版本检查器实例。
func NewChecker(cfg CheckerConfig) *Checker {
	if cfg.LatestTimeout <= 0 {
		cfg.LatestTimeout = LatestJSONTimeout
	}
	if cfg.GitHubTimeout <= 0 {
		cfg.GitHubTimeout = GitHubAPITimeout
	}
	if cfg.CacheTTL <= 0 {
		cfg.CacheTTL = DefaultCacheTTL
	}
	if cfg.Now == nil {
		cfg.Now = func() time.Time { return time.Now().UTC() }
	}
	if cfg.ServerVersion == nil {
		cfg.ServerVersion = func() string { return config.Version }
	}
	if cfg.HostOS == "" {
		cfg.HostOS = runtime.GOOS
	}
	if cfg.HostArch == "" {
		cfg.HostArch = runtime.GOARCH
	}

	latestCli := cfg.HTTPClient
	githubCli := cfg.HTTPClient
	if latestCli == nil {
		latestCli = netx.SafeHTTPClient(cfg.LatestTimeout, 4, cfg.LatestTimeout)
	}
	if githubCli == nil {
		githubCli = netx.SafeHTTPClient(cfg.GitHubTimeout, 4, cfg.GitHubTimeout)
	}

	return &Checker{
		cfg:          cfg,
		latestClient: latestCli,
		githubClient: githubCli,
	}
}

// Check 执行或读取缓存的版本检查，并针对请求参数计算客户端/服务端更新状态与匹配产物。
func (c *Checker) Check(ctx context.Context, req Request) (Result, error) {
	if ctx == nil {
		ctx = context.Background()
	}
	rel, err := c.getRelease(ctx, req.Force)
	if err != nil {
		return Result{}, err
	}

	serverVer := stripLeadingV(c.cfg.ServerVersion())
	clientVer := stripLeadingV(req.ClientVersion)
	if clientVer == "" {
		clientVer = serverVer
	}

	res := Result{
		CurrentVersion:       clientVer,
		HasUpdate:            IsNewerVersion(clientVer, rel.Version),
		ServerCurrentVersion: serverVer,
		ServerHasUpdate:      IsNewerVersion(serverVer, rel.Version),
		LatestVersion:        rel.Version,
		PublishedAt:          rel.PublishedAt,
		ReleaseNotes:         rel.ReleaseNotes,
		ReleaseURL:           rel.ReleaseURL,
		CheckedAt:            rel.CheckedAt,
	}

	if asset, ok := MatchAssetWithHost(rel.Assets, req.Platform, req.Arch, req.PackageType, c.cfg.HostOS, c.cfg.HostArch); ok {
		res.DownloadURL = asset.DownloadURL
		res.AssetName = asset.Name
		res.AssetSize = asset.Size
		res.SHA256 = asset.SHA256
	}
	return res, nil
}

func (c *Checker) getRelease(ctx context.Context, force bool) (ReleaseInfo, error) {
	now := c.cfg.Now()
	if !force {
		c.mu.RLock()
		if c.cached != nil && now.Sub(c.cachedAt) < c.cfg.CacheTTL {
			rel := *c.cached
			c.mu.RUnlock()
			return rel, nil
		}
		c.mu.RUnlock()
	}

	c.fetchMu.Lock()
	defer c.fetchMu.Unlock()

	now = c.cfg.Now()
	if !force {
		c.mu.RLock()
		if c.cached != nil && now.Sub(c.cachedAt) < c.cfg.CacheTTL {
			rel := *c.cached
			c.mu.RUnlock()
			return rel, nil
		}
		c.mu.RUnlock()
	}

	rel, err := c.fetchDualSource(ctx)
	if err != nil {
		return ReleaseInfo{}, err
	}
	rel.CheckedAt = c.cfg.Now().UTC().Format(time.RFC3339)

	c.mu.Lock()
	cp := rel
	c.cached = &cp
	c.cachedAt = c.cfg.Now()
	c.mu.Unlock()
	return rel, nil
}

func (c *Checker) latestJSONURL() string {
	if u := strings.TrimSpace(c.cfg.LatestJSONURL); u != "" {
		return u
	}
	if u := strings.TrimSpace(os.Getenv(EnvUpdateURL)); u != "" {
		return u
	}
	return DefaultLatestJSONURL
}

func (c *Checker) githubAPIURL() string {
	if u := strings.TrimSpace(c.cfg.GitHubAPIURL); u != "" {
		return u
	}
	return DefaultGitHubLatestAPI
}

func (c *Checker) userAgent() string {
	ver := stripLeadingV(c.cfg.ServerVersion())
	if ver == "" {
		ver = "dev"
	}
	return "Muziko/" + ver
}

func (c *Checker) fetchDualSource(ctx context.Context) (ReleaseInfo, error) {
	latestURL := c.latestJSONURL()
	rel, latestErr := c.fetchLatestJSON(ctx, latestURL)
	if latestErr == nil {
		return rel, nil
	}
	if errors.Is(ctx.Err(), context.Canceled) {
		return ReleaseInfo{}, ctx.Err()
	}

	ghRel, ghErr := c.fetchGitHubLatest(ctx, c.githubAPIURL())
	if ghErr == nil {
		return ghRel, nil
	}
	return ReleaseInfo{}, ghErr
}

func (c *Checker) fetchLatestJSON(ctx context.Context, rawURL string) (ReleaseInfo, error) {
	u, err := url.Parse(rawURL)
	if err != nil || netx.ValidatePublicURL(ctx, u) != nil {
		return ReleaseInfo{}, fmt.Errorf("无效的更新清单地址: %s", rawURL)
	}
	reqCtx, cancel := context.WithTimeout(ctx, c.cfg.LatestTimeout)
	defer cancel()

	req, err := http.NewRequestWithContext(reqCtx, http.MethodGet, rawURL, nil)
	if err != nil {
		return ReleaseInfo{}, err
	}
	req.Header.Set("User-Agent", c.userAgent())
	req.Header.Set("Accept", "application/json")

	resp, err := c.latestClient.Do(req)
	if err != nil {
		return ReleaseInfo{}, err
	}
	defer resp.Body.Close()

	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		return ReleaseInfo{}, fmt.Errorf("latest.json HTTP %d", resp.StatusCode)
	}
	body, err := io.ReadAll(io.LimitReader(resp.Body, maxResponseBytes))
	if err != nil {
		return ReleaseInfo{}, err
	}
	return parseLatestJSON(body, rawURL)
}

func (c *Checker) fetchGitHubLatest(ctx context.Context, rawURL string) (ReleaseInfo, error) {
	u, err := url.Parse(rawURL)
	if err != nil || netx.ValidatePublicURL(ctx, u) != nil {
		return ReleaseInfo{}, fmt.Errorf("无效的 GitHub Releases 地址: %s", rawURL)
	}
	reqCtx, cancel := context.WithTimeout(ctx, c.cfg.GitHubTimeout)
	defer cancel()

	req, err := http.NewRequestWithContext(reqCtx, http.MethodGet, rawURL, nil)
	if err != nil {
		return ReleaseInfo{}, err
	}
	req.Header.Set("User-Agent", c.userAgent())
	req.Header.Set("Accept", "application/vnd.github+json")

	resp, err := c.githubClient.Do(req)
	if err != nil {
		return ReleaseInfo{}, err
	}
	defer resp.Body.Close()

	if resp.StatusCode == http.StatusForbidden || resp.StatusCode == http.StatusTooManyRequests {
		return ReleaseInfo{}, fmt.Errorf("%w (HTTP %d)", ErrRateLimited, resp.StatusCode)
	}
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		return ReleaseInfo{}, fmt.Errorf("GitHub Releases API 返回 HTTP %d", resp.StatusCode)
	}
	body, err := io.ReadAll(io.LimitReader(resp.Body, maxResponseBytes))
	if err != nil {
		return ReleaseInfo{}, err
	}
	return parseGitHubRelease(body)
}

type rawLatestAsset struct {
	Name               string `json:"name"`
	URL                string `json:"url"`
	DownloadURL        string `json:"downloadUrl"`
	DownloadURLSnake   string `json:"download_url"`
	BrowserDownloadURL string `json:"browser_download_url"`
	Size               int64  `json:"size"`
	AssetSize          int64  `json:"assetSize"`
	SHA256             string `json:"sha256"`
	Digest             string `json:"digest"`
	Platform           string `json:"platform"`
	Arch               string `json:"arch"`
	PackageType        string `json:"packageType"`
	PackageTypeSnake   string `json:"package_type"`
}

func (a rawLatestAsset) toAsset(baseURL string, fallbackName string) Asset {
	name := strings.TrimSpace(cmp.Or(a.Name, fallbackName))
	dl := strings.TrimSpace(cmp.Or(a.DownloadURL, a.DownloadURLSnake, a.URL, a.BrowserDownloadURL))
	dl = resolveMaybeRelativeURL(baseURL, dl)
	size := a.Size
	if size <= 0 {
		size = a.AssetSize
	}
	sha := normalizeSHA256(cmp.Or(a.SHA256, a.Digest))
	return Asset{
		Name:        name,
		DownloadURL: dl,
		Size:        max(0, size),
		SHA256:      sha,
		Platform:    strings.TrimSpace(a.Platform),
		Arch:        strings.TrimSpace(a.Arch),
		PackageType: strings.TrimSpace(cmp.Or(a.PackageType, a.PackageTypeSnake)),
	}
}

func parseLatestJSON(data []byte, sourceURL string) (ReleaseInfo, error) {
	trimmed := bytes.TrimSpace(data)
	if len(trimmed) == 0 || trimmed[0] != '{' {
		return ReleaseInfo{}, errors.New("latest.json 格式无效")
	}
	var doc struct {
		Version           string          `json:"version"`
		LatestVersion     string          `json:"latestVersion"`
		TagName           string          `json:"tag_name"`
		Tag               string          `json:"tag"`
		PublishedAt       string          `json:"publishedAt"`
		PublishedAtSnake  string          `json:"published_at"`
		ReleaseNotes      string          `json:"releaseNotes"`
		ReleaseNotesSnake string          `json:"release_notes"`
		Notes             string          `json:"notes"`
		Body              string          `json:"body"`
		ReleaseURL        string          `json:"releaseUrl"`
		ReleaseURLSnake   string          `json:"release_url"`
		HTMLURL           string          `json:"html_url"`
		URL               string          `json:"url"`
		Assets            json.RawMessage `json:"assets"`
	}
	if err := json.Unmarshal(trimmed, &doc); err != nil {
		return ReleaseInfo{}, err
	}

	rawVer := strings.TrimSpace(cmp.Or(doc.Version, doc.LatestVersion, doc.TagName, doc.Tag))
	ver := stripLeadingV(rawVer)
	if ver == "" {
		return ReleaseInfo{}, errors.New("latest.json 缺少版本号")
	}

	relURL := strings.TrimSpace(cmp.Or(doc.ReleaseURL, doc.ReleaseURLSnake, doc.HTMLURL, doc.URL))
	if relURL != "" {
		relURL = resolveMaybeRelativeURL(sourceURL, relURL)
	} else {
		relURL = config.RepoURL + "/releases/tag/" + url.PathEscape(rawVer)
	}

	var assets []Asset
	assetsTrimmed := bytes.TrimSpace(doc.Assets)
	if len(assetsTrimmed) > 0 && !bytes.Equal(assetsTrimmed, []byte("null")) {
		switch assetsTrimmed[0] {
		case '[':
			var list []rawLatestAsset
			if err := json.Unmarshal(assetsTrimmed, &list); err != nil {
				return ReleaseInfo{}, err
			}
			assets = make([]Asset, 0, len(list))
			for _, item := range list {
				assets = append(assets, item.toAsset(sourceURL, ""))
			}
		case '{':
			var m map[string]rawLatestAsset
			if err := json.Unmarshal(assetsTrimmed, &m); err != nil {
				return ReleaseInfo{}, err
			}
			assets = make([]Asset, 0, len(m))
			for k, item := range m {
				assets = append(assets, item.toAsset(sourceURL, k))
			}
		default:
			return ReleaseInfo{}, errors.New("latest.json assets 字段格式无效")
		}
	}

	return ReleaseInfo{
		Version:      ver,
		PublishedAt:  strings.TrimSpace(cmp.Or(doc.PublishedAt, doc.PublishedAtSnake)),
		ReleaseNotes: strings.TrimSpace(cmp.Or(doc.ReleaseNotes, doc.ReleaseNotesSnake, doc.Notes, doc.Body)),
		ReleaseURL:   relURL,
		Assets:       assets,
	}, nil
}

func parseGitHubRelease(data []byte) (ReleaseInfo, error) {
	var gh struct {
		TagName     string `json:"tag_name"`
		Name        string `json:"name"`
		Draft       bool   `json:"draft"`
		PublishedAt string `json:"published_at"`
		Body        string `json:"body"`
		HTMLURL     string `json:"html_url"`
		Assets      []struct {
			Name               string `json:"name"`
			Size               int64  `json:"size"`
			BrowserDownloadURL string `json:"browser_download_url"`
			Digest             string `json:"digest"`
		} `json:"assets"`
	}
	if err := json.Unmarshal(data, &gh); err != nil {
		return ReleaseInfo{}, err
	}
	if gh.Draft {
		return ReleaseInfo{}, errors.New("GitHub Release 为草稿状态")
	}
	rawVer := strings.TrimSpace(cmp.Or(gh.TagName, gh.Name))
	ver := stripLeadingV(rawVer)
	if ver == "" {
		return ReleaseInfo{}, errors.New("GitHub Release 缺少版本号")
	}
	relURL := strings.TrimSpace(gh.HTMLURL)
	if relURL == "" {
		relURL = config.RepoURL + "/releases/tag/" + url.PathEscape(rawVer)
	}
	assets := make([]Asset, 0, len(gh.Assets))
	for _, a := range gh.Assets {
		assets = append(assets, Asset{
			Name:        strings.TrimSpace(a.Name),
			DownloadURL: strings.TrimSpace(a.BrowserDownloadURL),
			Size:        max(0, a.Size),
			SHA256:      normalizeSHA256(a.Digest),
		})
	}
	return ReleaseInfo{
		Version:      ver,
		PublishedAt:  strings.TrimSpace(gh.PublishedAt),
		ReleaseNotes: strings.TrimSpace(gh.Body),
		ReleaseURL:   relURL,
		Assets:       assets,
	}, nil
}

func normalizeSHA256(raw string) string {
	s := strings.TrimSpace(raw)
	if s == "" {
		return ""
	}
	if strings.HasPrefix(strings.ToLower(s), "sha256:") {
		s = s[len("sha256:"):]
	}
	return strings.TrimSpace(strings.ToLower(s))
}

func resolveMaybeRelativeURL(baseURL, target string) string {
	if target == "" || strings.Contains(target, "://") {
		return target
	}
	base, err := url.Parse(baseURL)
	if err != nil {
		return target
	}
	ref, err := url.Parse(target)
	if err != nil {
		return target
	}
	return base.ResolveReference(ref).String()
}

// ---- SemVer 解析与比较 ----

func stripLeadingV(v string) string {
	v = strings.TrimSpace(v)
	v = strings.TrimPrefix(v, "v")
	v = strings.TrimPrefix(v, "V")
	return strings.TrimSpace(v)
}

type semVer struct {
	major   int
	minor   int
	patch   int
	extra   int
	pre     []string
	hasPre  bool
	isZero  bool
	isValid bool
}

func parseSemVer(raw string) semVer {
	s := stripLeadingV(raw)
	if s == "" {
		return semVer{}
	}
	// 忽略 SemVer 构建元数据（+...）
	if idx := strings.IndexByte(s, '+'); idx >= 0 {
		s = s[:idx]
	}
	var preStr string
	if idx := strings.IndexByte(s, '-'); idx >= 0 {
		preStr = s[idx+1:]
		s = s[:idx]
		if preStr == "" {
			return semVer{}
		}
	}
	parts := strings.Split(s, ".")
	if len(parts) < 2 || len(parts) > 4 {
		return semVer{}
	}
	nums := make([]int, 4)
	for i, p := range parts {
		if p == "" {
			return semVer{}
		}
		n, err := strconv.Atoi(p)
		if err != nil || n < 0 {
			return semVer{}
		}
		nums[i] = n
	}
	var pre []string
	hasPre := preStr != ""
	if hasPre {
		pre = strings.Split(preStr, ".")
		for _, id := range pre {
			if id == "" {
				return semVer{}
			}
		}
	}
	return semVer{
		major:   nums[0],
		minor:   nums[1],
		patch:   nums[2],
		extra:   nums[3],
		pre:     pre,
		hasPre:  hasPre,
		isZero:  nums[0] == 0 && nums[1] == 0 && nums[2] == 0 && nums[3] == 0,
		isValid: true,
	}
}

func hasDevKeyword(raw string) bool {
	low := strings.ToLower(strings.TrimSpace(raw))
	if low == "" {
		return true
	}
	tokens := strings.FieldsFunc(low, func(r rune) bool {
		return r == '-' || r == '+' || r == '.' || r == '_' || r == ' '
	})
	for _, tok := range tokens {
		if tok == "dev" || tok == "snapshot" {
			return true
		}
	}
	return false
}

// IsDevVersion 判断版本字符串是否为开发版/占位版本（dev/snapshot/空串/0.0.0 或无法解析）。
func IsDevVersion(raw string) bool {
	if hasDevKeyword(raw) {
		return true
	}
	sv := parseSemVer(raw)
	return !sv.isValid || sv.isZero
}

// CompareSemVer 比较两个版本号（a > b 返回 1，a < b 返回 -1，相等返回 0）。
// 按 major.minor.patch 数值比对；正式版 > 预发布版；支持 version.sh 生成的 4 段构建号。
func CompareSemVer(aRaw, bRaw string) int {
	a, b := parseSemVer(aRaw), parseSemVer(bRaw)
	if !a.isValid && !b.isValid {
		return 0
	}
	if !a.isValid {
		return -1
	}
	if !b.isValid {
		return 1
	}
	if c := cmp.Compare(a.major, b.major); c != 0 {
		return c
	}
	if c := cmp.Compare(a.minor, b.minor); c != 0 {
		return c
	}
	if c := cmp.Compare(a.patch, b.patch); c != 0 {
		return c
	}
	if a.hasPre != b.hasPre {
		// 正式版（无预发布后缀）> 预发布版
		if !a.hasPre {
			return 1
		}
		return -1
	}
	if a.hasPre && b.hasPre {
		return comparePreRelease(a.pre, b.pre)
	}
	return cmp.Compare(a.extra, b.extra)
}

func comparePreRelease(a, b []string) int {
	n := min(len(a), len(b))
	for i := 0; i < n; i++ {
		ai, aErr := strconv.Atoi(a[i])
		bi, bErr := strconv.Atoi(b[i])
		aNum, bNum := aErr == nil, bErr == nil
		switch {
		case aNum && bNum:
			if c := cmp.Compare(ai, bi); c != 0 {
				return c
			}
		case aNum != bNum:
			// SemVer 2.0.0：纯数字标识符优先级低于非数字标识符
			if aNum {
				return -1
			}
			return 1
		default:
			if c := cmp.Compare(a[i], b[i]); c != 0 {
				return c
			}
		}
	}
	return cmp.Compare(len(a), len(b))
}

// IsNewerVersion 判断 latest 是否严格高于 current；开发版或无效版本恒返回 false。
func IsNewerVersion(current, latest string) bool {
	if IsDevVersion(current) || IsDevVersion(latest) {
		return false
	}
	return CompareSemVer(latest, current) > 0
}

// ---- 智能产物匹配 ----

// MatchAsset 按 platform/arch/packageType 匹配最佳发行版构建产物。
func MatchAsset(assets []Asset, platform, arch, packageType string) (Asset, bool) {
	return MatchAssetWithHost(assets, platform, arch, packageType, runtime.GOOS, runtime.GOARCH)
}

// MatchAssetWithHost 允许显式传入宿主 OS/Arch，以便服务端自检或单元测试稳定匹配 server 产物。
func MatchAssetWithHost(assets []Asset, platform, arch, packageType, hostOS, hostArch string) (Asset, bool) {
	targetPlat, targetServerOS := normalizePlatform(platform)
	if targetPlat == "" || len(assets) == 0 {
		return Asset{}, false
	}
	targetArch := normalizeArch(arch)
	targetPkg := normalizePackageType(packageType)
	hostPlat, _ := normalizePlatform(hostOS)
	normHostArch := normalizeArch(hostArch)

	defaultServerOS := targetServerOS
	if defaultServerOS == "" {
		switch targetPkg {
		case "exe":
			defaultServerOS = "windows"
		case "apk":
			defaultServerOS = "android"
		default:
			if hostPlat == "windows" || hostPlat == "macos" || hostPlat == "linux" || hostPlat == "android" {
				defaultServerOS = hostPlat
			} else {
				defaultServerOS = "linux"
			}
		}
	}

	var (
		best      Asset
		bestScore = -1
	)
	for _, a := range assets {
		if a.Name == "" || a.DownloadURL == "" || isIgnoredAssetName(a.Name) {
			continue
		}
		aPlat, aOS, aArch, aPkg := classifyAsset(a)
		if aPlat != targetPlat {
			continue
		}
		if targetPkg != "" && aPkg != targetPkg {
			continue
		}
		if targetPlat == "server" && targetServerOS != "" && aOS != "" && aOS != targetServerOS {
			continue
		}

		score := 100
		if targetArch != "" {
			switch {
			case aArch == targetArch:
				score += 100
			case aArch == "universal":
				score += 60
			case targetArch == "universal" && aArch != "":
				score += 20
			case aArch == "" && (targetPlat == "ios" || targetPlat == "web"):
				score += 50
			default:
				continue
			}
		} else {
			switch {
			case aArch == "universal":
				score += 40
			case targetPlat == hostPlat && normHostArch != "" && aArch == normHostArch:
				score += 35
			case aArch == "arm64":
				score += 20
			case aArch == "amd64":
				score += 15
			case aArch != "":
				score += 10
			}
		}

		if targetPlat == "server" {
			switch {
			case aOS == defaultServerOS:
				score += 50
			case aOS == "linux":
				score += 25
			case aOS != "":
				score += 5
			}
		}

		score += packagePreferenceScore(targetPlat, aPkg, a.Name)
		if score > bestScore {
			bestScore = score
			best = a
		}
	}
	if bestScore < 0 {
		return Asset{}, false
	}
	return best, true
}

func isIgnoredAssetName(name string) bool {
	low := strings.ToLower(strings.TrimSpace(name))
	if low == "" || low == "sha256sums.txt" || low == "latest.json" {
		return true
	}
	for _, suffix := range []string{".txt", ".sha256", ".sha256sum", ".sig", ".asc", ".json", ".md", ".yml", ".yaml"} {
		if strings.HasSuffix(low, suffix) {
			return true
		}
	}
	return false
}

func normalizePlatform(raw string) (plat, serverOS string) {
	low := strings.ToLower(strings.TrimSpace(raw))
	switch low {
	case "windows", "win", "win32", "win64":
		return "windows", ""
	case "macos", "darwin", "mac", "osx":
		return "macos", ""
	case "ios", "iphoneos", "ipados":
		return "ios", ""
	case "linux":
		return "linux", ""
	case "android":
		return "android", ""
	case "web", "pwa", "browser":
		return "web", ""
	case "server":
		return "server", ""
	}
	if strings.HasPrefix(low, "server-") || strings.HasPrefix(low, "server_") {
		osPart := strings.TrimPrefix(strings.TrimPrefix(low, "server-"), "server_")
		p, _ := normalizePlatform(osPart)
		return "server", p
	}
	return "", ""
}

func normalizeArch(raw string) string {
	switch strings.ToLower(strings.TrimSpace(raw)) {
	case "amd64", "x86_64", "x64":
		return "amd64"
	case "arm64", "aarch64", "arm64-v8a":
		return "arm64"
	case "armv7", "arm", "armeabi-v7a", "armhf":
		return "armv7"
	case "mipsle", "mipsel":
		return "mipsle"
	case "universal", "fat", "all":
		return "universal"
	default:
		return ""
	}
}

func normalizePackageType(raw string) string {
	low := strings.TrimPrefix(strings.ToLower(strings.TrimSpace(raw)), ".")
	switch low {
	case "appimage":
		return "appimage"
	case "deb":
		return "deb"
	case "apk":
		return "apk"
	case "dmg":
		return "dmg"
	case "exe":
		return "exe"
	case "zip":
		return "zip"
	case "ipa":
		return "ipa"
	case "tar.gz", "tgz":
		return "tar.gz"
	case "msi":
		return "msi"
	case "pkg":
		return "pkg"
	default:
		return low
	}
}

func classifyAsset(a Asset) (plat, osHint, arch, pkg string) {
	low := strings.ToLower(strings.TrimSpace(a.Name))
	pkg = normalizePackageType(a.PackageType)
	if pkg == "" {
		switch {
		case strings.HasSuffix(low, ".tar.gz"), strings.HasSuffix(low, ".tgz"):
			pkg = "tar.gz"
		case strings.HasSuffix(low, ".appimage"):
			pkg = "appimage"
		case strings.HasSuffix(low, ".deb"):
			pkg = "deb"
		case strings.HasSuffix(low, ".apk"):
			pkg = "apk"
		case strings.HasSuffix(low, ".dmg"):
			pkg = "dmg"
		case strings.HasSuffix(low, ".exe"):
			pkg = "exe"
		case strings.HasSuffix(low, ".zip"):
			pkg = "zip"
		case strings.HasSuffix(low, ".ipa"):
			pkg = "ipa"
		case strings.HasSuffix(low, ".msi"):
			pkg = "msi"
		case strings.HasSuffix(low, ".pkg"):
			pkg = "pkg"
		}
	}

	arch = normalizeArch(a.Arch)
	if arch == "" {
		switch {
		case containsToken(low, "universal"), containsToken(low, "fat"):
			arch = "universal"
		case strings.Contains(low, "arm64-v8a"), containsToken(low, "arm64"), containsToken(low, "aarch64"):
			arch = "arm64"
		case strings.Contains(low, "armeabi-v7a"), containsToken(low, "armv7"), containsToken(low, "armhf"):
			arch = "armv7"
		case containsToken(low, "amd64"), containsToken(low, "x86_64"), containsToken(low, "x64"), containsToken(low, "win64"):
			arch = "amd64"
		case containsToken(low, "mipsle"), containsToken(low, "mipsel"):
			arch = "mipsle"
		}
	}

	switch {
	case containsToken(low, "windows"), containsToken(low, "win"), pkg == "exe", pkg == "msi":
		osHint = "windows"
	case containsToken(low, "macos"), containsToken(low, "darwin"), containsToken(low, "osx"), pkg == "dmg", pkg == "pkg":
		osHint = "macos"
	case containsToken(low, "ios"), pkg == "ipa":
		osHint = "ios"
	case containsToken(low, "android"), pkg == "apk":
		osHint = "android"
	case containsToken(low, "linux"), pkg == "deb", pkg == "appimage":
		osHint = "linux"
	}

	if a.Platform != "" {
		var explicitOS string
		plat, explicitOS = normalizePlatform(a.Platform)
		if explicitOS != "" {
			osHint = explicitOS
		}
	} else {
		switch {
		case containsToken(low, "server"), containsToken(low, "daemon"):
			plat = "server"
		case osHint != "":
			plat = osHint
		case containsToken(low, "web"):
			plat = "web"
		}
	}
	return plat, osHint, arch, pkg
}

func containsToken(name, token string) bool {
	tokens := strings.FieldsFunc(name, func(r rune) bool {
		return r == '-' || r == '_' || r == '.' || r == '/'
	})
	for _, tok := range tokens {
		if tok == token {
			return true
		}
	}
	return false
}

func packagePreferenceScore(platform, pkg, name string) int {
	low := strings.ToLower(name)
	switch platform {
	case "windows":
		switch pkg {
		case "exe":
			return 30
		case "msi":
			return 25
		case "zip":
			return 10
		}
	case "macos":
		switch pkg {
		case "dmg":
			return 30
		case "zip":
			return 20
		case "pkg":
			return 10
		}
	case "linux":
		switch pkg {
		case "appimage":
			return 30
		case "deb":
			return 25
		case "tar.gz":
			return 10
		}
	case "android":
		if pkg == "apk" {
			return 30
		}
	case "ios":
		score := 0
		if pkg == "ipa" {
			score += 30
		}
		switch {
		case containsToken(low, "distribution"):
			score += 15
		case containsToken(low, "device"):
			score += 10
		case containsToken(low, "unsigned"):
			score += 1
		}
		return score
	case "server":
		switch pkg {
		case "":
			return 30
		case "tar.gz":
			return 20
		case "zip":
			return 15
		case "exe":
			return 10
		case "apk":
			return 5
		}
	}
	return 0
}
