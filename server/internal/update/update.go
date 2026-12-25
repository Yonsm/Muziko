// Package update 提供双源容错的 Muziko 全端版本检查、SemVer 比对、产物匹配与内存缓存能力。
package update

import (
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
	"slices"
	"strconv"
	"strings"
	"sync"
	"time"

	"muziko/config"
	"muziko/netx"
)

const (
	EnvUpdateURL      = "MUZIKO_UPDATE_URL"
	DefaultCacheTTL   = 6 * time.Hour
	LatestJSONTimeout = 7 * time.Second
	GitHubAPITimeout  = 7 * time.Second
	maxResponseBytes  = 2 << 20
)

var (
	DefaultLatestJSONURL   = config.RepoURL + "/releases/latest/download/latest.json"
	DefaultGitHubLatestAPI = "https://api.github.com/repos/" + config.RepoSlug + "/releases/latest"
	DefaultGitHubProxy     = "https://gh-proxy.com/"
	ErrRateLimited         = errors.New("版本检查请求过于频繁，请稍后重试")

	platformAliases = map[string]string{
		"windows": "windows", "win": "windows", "win32": "windows", "win64": "windows",
		"macos": "macos", "darwin": "macos", "mac": "macos", "osx": "macos",
		"ios": "ios", "iphoneos": "ios", "ipados": "ios",
		"linux": "linux", "android": "android", "server": "server", "web": "web", "pwa": "web", "browser": "web",
	}
	archAliases = map[string]string{
		"amd64": "amd64", "x86_64": "amd64", "x64": "amd64", "win64": "amd64",
		"arm64": "arm64", "aarch64": "arm64", "arm64-v8a": "arm64",
		"armv7": "armv7", "arm": "armv7", "armeabi": "armv7", "armeabi-v7a": "armv7", "armhf": "armv7",
		"mipsle": "mipsle", "mipsel": "mipsle", "universal": "universal", "fat": "universal", "all": "universal",
	}
	pkgSuffixes     = []string{".appimage", ".deb", ".apk", ".dmg", ".exe", ".zip", ".ipa"}
	ignoredSuffixes = []string{".txt", ".sha256", ".sha256sum", ".sig", ".asc", ".json", ".md", ".yml", ".yaml"}
	pkgOSHint       = map[string]string{"exe": "windows", "dmg": "macos", "ipa": "ios", "apk": "android", "deb": "linux", "appimage": "linux"}
	noArchScore     = map[string]int{"universal": 40, "arm64": 20, "amd64": 15}
	iosBonus        = []struct{ k string; s int }{{"distribution", 15}, {"device", 10}, {"unsigned", 1}}
	pkgPrefs        = map[string]map[string]int{
		"windows": {"exe": 30}, "macos": {"zip": 30, "dmg": 20},
		"linux": {"appimage": 30, "deb": 25}, "android": {"apk": 30}, "ios": {"ipa": 30},
		"server": {"": 30, "exe": 10, "apk": 5},
	}
)

func ParseBoolParam(raw string) bool { return slices.Contains([]string{"1", "true", "yes", "on"}, strings.ToLower(strings.TrimSpace(raw))) }

type Request struct {
	Platform      string `json:"platform"`
	Arch          string `json:"arch"`
	PackageType   string `json:"packageType"`
	ClientVersion string `json:"clientVersion"`
	Force         bool   `json:"force"`
}

func (r *Request) UnmarshalJSON(data []byte) error {
	type alias Request
	var raw struct{ alias; Force any `json:"force"` }
	if err := json.Unmarshal(data, &raw); err != nil { return err }
	*r = Request(raw.alias)
	switch v := raw.Force.(type) {
	case bool: r.Force = v
	case string: r.Force = ParseBoolParam(v)
	case float64: r.Force = v != 0
	case nil:
	default: return fmt.Errorf("invalid force: %v", v)
	}
	return nil
}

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

type Asset struct { Name, DownloadURL, SHA256, Platform, Arch, PackageType string; Size int64 }
type ReleaseInfo struct { Version, PublishedAt, ReleaseNotes, ReleaseURL, CheckedAt string; Assets []Asset }
type CheckerConfig struct {
	LatestJSONURL, GitHubAPIURL, HostOS, HostArch string
	LatestTimeout, GitHubTimeout, CacheTTL        time.Duration
	HTTPClient                                    *http.Client
	Now                                           func() time.Time
	ServerVersion                                 func() string
}
type inflightFetch struct {
	done chan struct{}
	rel  ReleaseInfo
	err  error
}
type Checker struct {
	cfg                        CheckerConfig
	latestClient, githubClient *http.Client
	hostPlat, normHostArch     string
	fetchMu                    sync.Mutex
	inflight                   *inflightFetch
	mu                         sync.RWMutex
	cached                     *ReleaseInfo
	cachedAt                   time.Time
}
func NewChecker(cfg CheckerConfig) *Checker {
	cfg.LatestTimeout, cfg.GitHubTimeout, cfg.CacheTTL = cmp.Or(cfg.LatestTimeout, LatestJSONTimeout), cmp.Or(cfg.GitHubTimeout, GitHubAPITimeout), cmp.Or(cfg.CacheTTL, DefaultCacheTTL)
	cfg.HostOS, cfg.HostArch = cmp.Or(cfg.HostOS, runtime.GOOS), cmp.Or(cfg.HostArch, runtime.GOARCH)
	if cfg.Now == nil { cfg.Now = func() time.Time { return time.Now().UTC() } }
	if cfg.ServerVersion == nil { cfg.ServerVersion = func() string { return config.Version } }
	lc, gc := cfg.HTTPClient, cfg.HTTPClient
	if lc == nil { lc, gc = netx.SafeHTTPClient(cfg.LatestTimeout, 4, cfg.LatestTimeout), netx.SafeHTTPClient(cfg.GitHubTimeout, 4, cfg.GitHubTimeout) }
	hostPlat, _ := normalizePlatform(cfg.HostOS)
	normHostArch := archAliases[strings.ToLower(strings.TrimSpace(cfg.HostArch))]
	return &Checker{cfg: cfg, latestClient: lc, githubClient: gc, hostPlat: hostPlat, normHostArch: normHostArch}
}
func (c *Checker) Check(ctx context.Context, req Request) (Result, error) {
	if ctx == nil { ctx = context.Background() }
	rel, err := c.getRelease(ctx, req.Force)
	if err != nil { return Result{}, err }
	serverVer := strings.TrimSpace(c.cfg.ServerVersion())
	clientVer := cmp.Or(strings.TrimSpace(req.ClientVersion), serverVer)
	res := Result{
		CurrentVersion: clientVer, HasUpdate: IsNewerVersion(clientVer, rel.Version),
		ServerCurrentVersion: serverVer, ServerHasUpdate: IsNewerVersion(serverVer, rel.Version),
		LatestVersion: rel.Version, PublishedAt: rel.PublishedAt, ReleaseNotes: rel.ReleaseNotes, ReleaseURL: rel.ReleaseURL, CheckedAt: rel.CheckedAt,
	}
	if a, ok := matchAsset(rel.Assets, req.Platform, req.Arch, req.PackageType, c.hostPlat, c.normHostArch); ok {
		res.DownloadURL, res.AssetName, res.AssetSize, res.SHA256 = a.DownloadURL, a.Name, a.Size, a.SHA256
	}
	return res, nil
}
func (c *Checker) getRelease(ctx context.Context, force bool) (ReleaseInfo, error) {
	hit := func(allowStale bool) (ReleaseInfo, bool) {
		c.mu.RLock(); defer c.mu.RUnlock()
		if c.cached != nil && (allowStale || c.cfg.Now().Sub(c.cachedAt) < c.cfg.CacheTTL) { return *c.cached, true }
		return ReleaseInfo{}, false
	}
	if !force { if rel, ok := hit(false); ok { return rel, nil } }
	c.fetchMu.Lock()
	if !force { if rel, ok := hit(false); ok { c.fetchMu.Unlock(); return rel, nil } }
	call := c.inflight
	if call == nil {
		call = &inflightFetch{done: make(chan struct{})}
		c.inflight = call
		c.fetchMu.Unlock()
		go func() {
			defer close(call.done)
			fetchCtx := context.WithoutCancel(ctx)
			latestURL := cmp.Or(strings.TrimSpace(c.cfg.LatestJSONURL), strings.TrimSpace(os.Getenv(EnvUpdateURL)), DefaultLatestJSONURL)
			rel, err := c.fetchAndParse(fetchCtx, c.latestClient, c.cfg.LatestTimeout, latestURL, "application/json", false)
			if err != nil {
				if proxyURL := githubProxyURL(latestURL); proxyURL != "" {
					rel, err = c.fetchAndParse(fetchCtx, c.latestClient, c.cfg.LatestTimeout, proxyURL, "application/json", false)
				}
			}
			if err != nil {
				ghURL := cmp.Or(strings.TrimSpace(c.cfg.GitHubAPIURL), DefaultGitHubLatestAPI)
				rel, err = c.fetchAndParse(fetchCtx, c.githubClient, c.cfg.GitHubTimeout, ghURL, "application/vnd.github+json", true)
			}
			if err == nil {
				now := c.cfg.Now()
				rel.CheckedAt = now.UTC().Format(time.RFC3339)
				c.mu.Lock(); c.cached, c.cachedAt = &rel, now; c.mu.Unlock()
			}
			call.rel, call.err = rel, err
			c.fetchMu.Lock()
			if c.inflight == call { c.inflight = nil }
			c.fetchMu.Unlock()
		}()
	} else {
		c.fetchMu.Unlock()
	}
	select {
	case <-ctx.Done():
		return ReleaseInfo{}, ctx.Err()
	case <-call.done:
	}
	if call.err != nil {
		if !force { if stale, ok := hit(true); ok { return stale, nil } }
		return ReleaseInfo{}, call.err
	}
	return call.rel, nil
}
func (c *Checker) fetchAndParse(ctx context.Context, cli *http.Client, timeout time.Duration, rawURL, accept string, isGH bool) (ReleaseInfo, error) {
	if u, err := url.Parse(rawURL); err != nil || netx.ValidatePublicURL(ctx, u) != nil { return ReleaseInfo{}, fmt.Errorf("无效的更新地址: %s", rawURL) }
	reqCtx, cancel := context.WithTimeout(ctx, timeout); defer cancel()
	req, err := http.NewRequestWithContext(reqCtx, http.MethodGet, rawURL, nil)
	if err != nil { return ReleaseInfo{}, err }
	req.Header.Set("User-Agent", "Muziko/"+cmp.Or(strings.TrimSpace(c.cfg.ServerVersion()), "dev"))
	req.Header.Set("Accept", accept)
	resp, err := cli.Do(req)
	if err != nil { return ReleaseInfo{}, err }
	defer resp.Body.Close()
	if isGH && (resp.StatusCode == http.StatusForbidden || resp.StatusCode == http.StatusTooManyRequests) { return ReleaseInfo{}, fmt.Errorf("%w (HTTP %d)", ErrRateLimited, resp.StatusCode) }
	if resp.StatusCode < 200 || resp.StatusCode >= 300 { return ReleaseInfo{}, fmt.Errorf("HTTP %d", resp.StatusCode) }
	body, err := io.ReadAll(io.LimitReader(resp.Body, maxResponseBytes))
	if err != nil { return ReleaseInfo{}, err }
	if isGH { rawURL = "" }
	return parseRelease(body, rawURL, isGH)
}
func githubProxyURL(rawURL string) string {
	raw := strings.TrimSpace(rawURL)
	if len(raw) > 19 && strings.EqualFold(raw[:19], "https://github.com/") {
		return DefaultGitHubProxy + raw
	}
	return ""
}
func strOf(m map[string]any, keys ...string) string {
	for _, k := range keys { if s, ok := m[k].(string); ok && strings.TrimSpace(s) != "" { return strings.TrimSpace(s) } }
	return ""
}
func resolveURL(baseURL, target string) string {
	if baseURL != "" && target != "" && !strings.Contains(target, "://") {
		if base, err := url.Parse(baseURL); err == nil { if ref, err := url.Parse(target); err == nil { target = base.ResolveReference(ref).String() } }
	}
	if u, err := url.Parse(target); err != nil || (u.Scheme != "http" && u.Scheme != "https") || u.Host == "" { return "" }
	return target
}
func parseRelease(data []byte, sourceURL string, isGH bool) (ReleaseInfo, error) {
	var doc map[string]any
	if err := json.Unmarshal(data, &doc); err != nil || doc == nil { return ReleaseInfo{}, errors.New("更新元数据格式无效") }
	if isGH { if d, _ := doc["draft"].(bool); d { return ReleaseInfo{}, errors.New("GitHub Release 为草稿状态") } }
	rawVer, relURL := strOf(doc, "version", "latestVersion", "tag_name", "tag"), strOf(doc, "releaseUrl", "release_url", "html_url", "url")
	if isGH {
		tagVer, nameVer := strOf(doc, "tag_name"), strOf(doc, "name")
		rawVer, relURL = cmp.Or(tagVer, nameVer), strOf(doc, "html_url")
		if v4 := extractFourPartVer(nameVer); v4 != "" && countVerParts(tagVer) <= 3 {
			rawVer = v4
			if relURL == "" && tagVer != "" {
				relURL = config.RepoURL + "/releases/tag/" + url.PathEscape(tagVer)
			}
		}
	}
	ver := strings.TrimSpace(rawVer)
	if ver == "" { return ReleaseInfo{}, errors.New("缺少版本号") }
	relURL = cmp.Or(resolveURL(sourceURL, relURL), config.RepoURL+"/releases/tag/"+url.PathEscape(rawVer))
	var assets []Asset
	addAsset := func(el any, fallback string) {
		m, ok := el.(map[string]any)
		if !ok { return }
		size, _ := m["size"].(float64)
		if size <= 0 { size, _ = m["assetSize"].(float64) }
		assets = append(assets, Asset{
			Name: cmp.Or(strOf(m, "name"), fallback), Size: max(0, int64(size)),
			DownloadURL: resolveURL(sourceURL, strOf(m, "downloadUrl", "download_url", "url", "browser_download_url")),
			SHA256: strings.TrimSpace(strings.TrimPrefix(strings.ToLower(strOf(m, "sha256", "digest")), "sha256:")),
			Platform: strOf(m, "platform"), Arch: strOf(m, "arch"), PackageType: strOf(m, "packageType", "package_type"),
		})
	}
	switch raw := doc["assets"].(type) {
	case nil:
	case []any: for _, el := range raw { addAsset(el, "") }
	case map[string]any: for k, el := range raw { addAsset(el, k) }
	default: return ReleaseInfo{}, errors.New("assets 字段格式无效")
	}
	return ReleaseInfo{
		Version: ver, PublishedAt: strOf(doc, "publishedAt", "published_at"),
		ReleaseNotes: strOf(doc, "releaseNotes", "release_notes", "notes", "body"), ReleaseURL: relURL, Assets: assets,
	}, nil
}
func parseSemVer(raw string) (nums [4]int, pre []string, ok bool) {
	s, _, _ := strings.Cut(strings.TrimSpace(raw), "+")
	core, preStr, hasPre := strings.Cut(s, "-")
	parts := strings.Split(core, ".")
	if core == "" || (hasPre && preStr == "") || len(parts) < 2 || len(parts) > 4 { return nums, nil, false }
	for i, p := range parts {
		n, err := strconv.Atoi(p)
		if p == "" || err != nil || n < 0 { return nums, nil, false }
		nums[i] = n
	}
	if hasPre { if pre = strings.Split(preStr, "."); slices.Contains(pre, "") { return nums, nil, false } }
	return nums, pre, true
}
func IsDevVersion(raw string) bool {
	low := strings.ToLower(strings.TrimSpace(raw))
	if low == "" || slices.ContainsFunc(strings.FieldsFunc(low, func(r rune) bool { return strings.ContainsRune("-+._ ", r) }), func(t string) bool { return t == "dev" || t == "snapshot" }) { return true }
	nums, _, ok := parseSemVer(raw)
	return !ok || nums == [4]int{}
}
func countVerParts(raw string) int {
	core, _, _ := strings.Cut(strings.TrimSpace(raw), "+")
	core, _, _ = strings.Cut(core, "-")
	if core == "" { return 0 }
	return strings.Count(core, ".") + 1
}
func extractFourPartVer(raw string) string {
	for _, tok := range strings.FieldsFunc(raw, func(r rune) bool { return strings.ContainsRune(" \t\r\n()[]{},;:", r) }) {
		if _, _, ok := parseSemVer(tok); ok && countVerParts(tok) == 4 { return strings.TrimSpace(tok) }
	}
	return ""
}
func CompareSemVer(aRaw, bRaw string) int {
	an, ap, aOK := parseSemVer(aRaw)
	bn, bp, bOK := parseSemVer(bRaw)
	if aOK != bOK { if aOK { return 1 }; return -1 }
	if !aOK { return 0 }
	for i := range 4 { if c := cmp.Compare(an[i], bn[i]); c != 0 { return c } }
	if (len(ap) == 0) != (len(bp) == 0) { if len(ap) == 0 { return 1 }; return -1 }
	for i := range min(len(ap), len(bp)) {
		ai, ae := strconv.Atoi(ap[i]); bi, be := strconv.Atoi(bp[i])
		if ae == nil && be == nil { if c := cmp.Compare(ai, bi); c != 0 { return c } } else if (ae == nil) != (be == nil) { if ae == nil { return -1 }; return 1 } else if c := cmp.Compare(ap[i], bp[i]); c != 0 { return c }
	}
	return cmp.Compare(len(ap), len(bp))
}
func IsNewerVersion(current, latest string) bool { return !IsDevVersion(current) && !IsDevVersion(latest) && CompareSemVer(latest, current) > 0 }
func MatchAsset(assets []Asset, platform, arch, packageType string) (Asset, bool) { return MatchAssetWithHost(assets, platform, arch, packageType, runtime.GOOS, runtime.GOARCH) }
func MatchAssetWithHost(assets []Asset, platform, arch, packageType, hostOS, hostArch string) (Asset, bool) {
	hostPlat, _ := normalizePlatform(hostOS)
	normHostArch := archAliases[strings.ToLower(strings.TrimSpace(hostArch))]
	return matchAsset(assets, platform, arch, packageType, hostPlat, normHostArch)
}
func matchAsset(assets []Asset, platform, arch, packageType, hostPlat, normHostArch string) (Asset, bool) {
	targetPlat, targetServerOS := normalizePlatform(platform)
	if targetPlat == "" || len(assets) == 0 { return Asset{}, false }
	targetArch, targetPkg := archAliases[strings.ToLower(strings.TrimSpace(arch))], normalizePkg(packageType)
	defaultServerOS := cmp.Or(targetServerOS, pkgOSHint[targetPkg])
	if defaultServerOS == "" {
		defaultServerOS = "linux"
		if slices.Contains([]string{"windows", "macos", "linux", "android"}, hostPlat) { defaultServerOS = hostPlat }
	}
	best, bestScore := Asset{}, -1
	for _, a := range assets {
		low := strings.ToLower(strings.TrimSpace(a.Name))
		if low == "" || a.DownloadURL == "" || slices.ContainsFunc(ignoredSuffixes, func(s string) bool { return strings.HasSuffix(low, s) }) { continue }
		toks := strings.FieldsFunc(low, func(r rune) bool { return strings.ContainsRune("-_./", r) })
		aPlat, aOS, aArch, aPkg := classifyAsset(a, low, toks)
		if aPlat != targetPlat || (targetPlat == "server" && targetServerOS != "" && aOS != "" && aOS != targetServerOS) { continue }
		score := 100 + pkgPrefs[targetPlat][aPkg]
		if targetPkg != "" && aPkg == targetPkg { score += 80 }
		if targetArch != "" {
			if aArch == targetArch { score += 100 } else if aArch == "universal" { score += 60 } else if targetArch == "universal" && aArch != "" { score += 20 } else if aArch == "" && (targetPlat == "ios" || targetPlat == "web") { score += 50 } else { continue }
		} else if aArch == "universal" { score += 40 } else if targetPlat == hostPlat && normHostArch != "" && aArch == normHostArch { score += 35 } else if s := noArchScore[aArch]; s > 0 { score += s } else if aArch != "" { score += 10 }
		if targetPlat == "server" && aOS != "" {
			if aOS == defaultServerOS { score += 50 } else if aOS == "linux" { score += 25 } else { score += 5 }
		}
		if targetPlat == "ios" { for _, kv := range iosBonus { if slices.Contains(toks, kv.k) { score += kv.s; break } } }
		if score > bestScore { bestScore, best = score, a }
	}
	return best, bestScore >= 0
}
func normalizePlatform(raw string) (string, string) {
	low := strings.ToLower(strings.TrimSpace(raw))
	if p, ok := platformAliases[low]; ok { return p, "" }
	for _, pfx := range []string{"server-", "server_"} { if rest, ok := strings.CutPrefix(low, pfx); ok { return "server", platformAliases[rest] } }
	return "", ""
}
func normalizePkg(raw string) string { return strings.TrimPrefix(strings.ToLower(strings.TrimSpace(raw)), ".") }
func classifyAsset(a Asset, low string, toks []string) (plat, osHint, arch, pkg string) {
	if pkg = normalizePkg(a.PackageType); pkg == "" { for _, s := range pkgSuffixes { if strings.HasSuffix(low, s) { pkg = normalizePkg(s); break } } }
	arch = archAliases[strings.ToLower(strings.TrimSpace(a.Arch))]
	for _, tok := range toks {
		if arch == "" && tok != "arm" && tok != "all" { arch = archAliases[tok] }
		if osHint == "" { if p := platformAliases[tok]; p != "" && p != "server" && p != "web" { osHint = p } }
	}
	osHint = cmp.Or(osHint, pkgOSHint[pkg])
	if a.Platform != "" {
		var explicitOS string
		plat, explicitOS = normalizePlatform(a.Platform)
		osHint = cmp.Or(explicitOS, osHint)
	} else if slices.Contains(toks, "server") || slices.Contains(toks, "daemon") { plat = "server" } else if osHint != "" { plat = osHint } else if slices.Contains(toks, "web") { plat = "web" }
	return plat, osHint, arch, pkg
}
