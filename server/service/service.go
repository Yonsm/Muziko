// Package service 提供与传输无关的音乐服务门面：HTTP、R1 契约与 App 内嵌直调共用同一套缓存与解析逻辑。
package service

import (
	"cmp"
	"context"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"sync"
	"time"

	"muziko/config"
	"muziko/internal/update"
	"muziko/library"
	"muziko/source"
	"muziko/store"
)

// ErrInvalidInput 表示请求参数无效。
var ErrInvalidInput = errors.New("无效的用户数据")

// Service 聚合曲库、在线源、电台与播客能力。
type Service struct {
	Cfg       config.Config
	Library   *library.Library
	UserStore *store.Store
	Providers *source.OnlineRegistry
	Radios    *source.RadioService
	Podcasts  *source.PodcastService
	Cache     *ByteLRU
	Updater   *update.Checker

	downloads      chan struct{}
	reloadMu       sync.Mutex
	updaterMu      sync.Mutex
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
func New(cfg config.Config, lib *library.Library, providers *source.OnlineRegistry, radios *source.RadioService, podcasts *source.PodcastService, initVIPs ...map[string]VIP) *Service {
	// 限制同时写盘的任务，不与在线取链或搜索共享名额。
	budget := 2
	if cfg.MaxClients > 0 {
		budget = min(budget, max(1, cfg.MaxClients-1))
	}
	var vips map[string]VIP
	if len(initVIPs) > 0 && initVIPs[0] != nil {
		vips = initVIPs[0]
	} else {
		vips = LoadVIPs(cfg.DataFile)
	}
	s := &Service{
		Cfg: cfg, Library: lib, UserStore: store.New(cfg.DataFile),
		Providers: providers, Radios: radios, Podcasts: podcasts,
		Cache: NewByteLRU(int64(cfg.CacheMB) << 20), downloads: make(chan struct{}, budget),
		Updater:    update.NewChecker(update.CheckerConfig{}),
		vipMeta:    vips,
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
	if s.Podcasts != nil { podCount = s.Podcasts.Count() }
	if s.Radios != nil { radioCount = s.Radios.Count() }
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
		{t("产品主页", "Homepage"), strings.TrimPrefix(config.HomepageURL, "https://"), config.HomepageURL},
		{t("代码仓库", "Code"), "github.com/" + config.RepoSlug, config.RepoURL},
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
	Message         string              `json:"message,omitempty"`
	Focus           string              `json:"focus,omitempty"`
}

// LibraryDisabled 返回动态音源配置是否禁用了本地曲库。
func (s *Service) LibraryDisabled() bool {
	return s.Providers != nil && s.Providers.LibraryDisabled()
}

// Health 汇总运行状态，lang 决定下发元数据的语言（"zh" / "en"）。
func (s *Service) Health(lang string) Health {
	lang = NormalizeLang(lang)
	var h Health
	h.LibraryStatus = "disabled"
	libOff := s.LibraryDisabled()
	if s.Library != nil && !libOff {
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
	addFeedMeta := func(id, name, kind string, hasRegion bool, regions []string, remote bool) {
		if isEn && id != "" {
			name = id
		}
		h.SourceMeta = append(h.SourceMeta, source.SourceMeta{
			ID:        id,
			Kind:      kind,
			Name:      name,
			Short:     name,
			Region:    hasRegion,
			Regions:   regions,
			Remote:    remote,
			LoginMode: "none",
		})
	}
	if s.Radios != nil {
		for _, rs := range s.Radios.Sources() {
			addFeedMeta(rs.ID, rs.Name, "radio", rs.HasRegion, rs.Regions, rs.Boards != nil || rs.Discover != nil)
		}
	}
	if s.Podcasts != nil {
		for _, ps := range s.Podcasts.Sources() {
			addFeedMeta(ps.ID, ps.Name, "podcast", ps.HasRegion, ps.Regions, ps.Boards != nil || ps.Discover != nil)
		}
	}
	enabled := map[string]bool{
		"library": !libOff,
		"online":  len(h.OnlineSources) > 0,
		"podcast": s.Podcasts != nil && (s.Podcasts.Count() > 0 || s.Podcasts.HasRemote()),
		"radio":   s.Radios != nil && (s.Radios.Count() > 0 || s.Radios.HasRemote()),
	}
	var order []string
	if s.Providers != nil {
		order = s.Providers.TabOrder()
	}
	defaults := []string{"library", "online", "podcast", "radio"}
	if len(order) == 0 {
		order = defaults
	} else if enabled["library"] && !slices.Contains(order, "library") {
		order = append([]string{"library"}, order...)
	}
	h.Sources = make([]string, 0, len(defaults))
	seen := make(map[string]bool, len(defaults))
	for _, name := range append(order, defaults...) {
		if enabled[name] && !seen[name] {
			seen[name] = true
			h.Sources = append(h.Sources, name)
		}
	}
	return h
}

func (s *Service) saveApplySourcesLocked(dataDir string, raw []byte, beforeCfg, savedCfg, resolved *source.Config, lang string) (Health, error) {
	if dataDir != "" {
		if source.EqualsBuiltin(savedCfg) {
			_ = os.Remove(source.SourcesFilePath(dataDir))
		} else if err := source.Save(dataDir, raw); err != nil {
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
	source.Apply(resolved, s.Providers, s.Radios, s.Podcasts, cookies)
	if s.Providers != nil {
		for k, uid := range uids { s.Providers.SetVIPUserID(k, uid) }
	}
	if s.Cache != nil { s.Cache.DeletePrefix("") }
	s.VerifyUntestedVIPsAsync()
	h := s.Health(lang)
	h.Message = trLang(lang, "音源配置已更新", "Sources updated")
	if source.EqualsBuiltin(savedCfg) {
		h.Message = trLang(lang, "已恢复默认音源", "Default sources restored")
	}
	h.Focus = source.FirstChangedSource(beforeCfg, resolved)
	return h, nil
}

// ReloadSources 从粘贴的 URL、JSON 或天书覆盖/合并保存 muziko.src 并热重载全部动态音源。
func (s *Service) ReloadSources(ctx context.Context, input, lang string) (Health, error) {
	s.reloadMu.Lock()
	defer s.reloadMu.Unlock()
	dataDir := ""
	if s.Cfg.DataFile != "" { dataDir = filepath.Dir(s.Cfg.DataFile) }
	beforeCfg, _ := source.Load(dataDir)
	raw, srcCfg, err := source.FetchFromInput(ctx, dataDir, input)
	if err != nil { return Health{}, err }
	savedCfg, _ := source.Parse(raw)
	return s.saveApplySourcesLocked(dataDir, raw, beforeCfg, savedCfg, srcCfg, lang)
}

// SourcesResult 描述动态音源管理 RPC（sources）的统一返回结构。
type SourcesResult struct {
	Rows    []source.SourceRow `json:"rows"`
	JSON    string             `json:"json"`
	Tianshu string             `json:"tianshu"`
	Health  *Health            `json:"health,omitempty"`
}

// ManageSources 统一处理动态音源读取、草稿预览与保存生效。
func (s *Service) ManageSources(ctx context.Context, req source.ManageRequest) (SourcesResult, error) {
	s.reloadMu.Lock()
	defer s.reloadMu.Unlock()
	dataDir := ""
	if s.Cfg.DataFile != "" { dataDir = filepath.Dir(s.Cfg.DataFile) }
	beforeCfg, _ := source.Load(dataDir)
	savedCfg, rawBytes, resolved, rows, tianshu, err := source.Manage(ctx, dataDir, req)
	if err != nil { return SourcesResult{}, err }
	res := SourcesResult{Rows: rows, JSON: string(rawBytes), Tianshu: tianshu}
	if !req.Preview && (req.Raw != "" || req.Toggle != "" || req.Del != "" || req.Move != "" || req.Default) {
		h, err := s.saveApplySourcesLocked(dataDir, rawBytes, beforeCfg, savedCfg, resolved, req.Lang)
		if err != nil { return SourcesResult{}, err }
		res.Health = &h
	}
	return res, nil
}

// CheckUpdate 检查全端版本更新（优先读取 6 小时内存缓存，force=true 时强刷上游）。
func (s *Service) CheckUpdate(ctx context.Context, req update.Request) (update.Result, error) {
	s.updaterMu.Lock()
	u := s.Updater
	if u == nil {
		u = update.NewChecker(update.CheckerConfig{})
		s.Updater = u
	}
	s.updaterMu.Unlock()
	return u.Check(ctx, req)
}

