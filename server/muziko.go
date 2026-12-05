package muziko

import (
	"context"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strconv"
	"time"

	"muziko/config"
	"muziko/library"
	"muziko/service"
	"muziko/source"
)

// Config 为 Muziko 服务的运行配置，对外暴露供 CLI 及其他宿主复用。
type Config = config.Config

// coreDeps 聚合服务运行所需的核心组件（HTTP 与 App 内嵌直调共用）。
type coreDeps struct {
	cfg       Config
	lib       *library.Library
	providers *source.OnlineRegistry
	radios    *source.RadioService
	podcasts  *source.PodcastService
}

func buildCore(cfg Config) (*coreDeps, error) {
	var lib *library.Library
	if cfg.LibraryEnabled() {
		if _, err := os.Stat(cfg.MusicDir); errors.Is(err, os.ErrNotExist) {
			if err := os.MkdirAll(cfg.MusicDir, 0o755); err != nil {
				fmt.Fprintf(os.Stdout, "%s [WARN] 创建曲库目录失败: %v\n", time.Now().Format("01-02 15:04:05"), err)
			} else {
				fmt.Fprintf(os.Stdout, "%s [INFO] 曲库目录不存在，已创建: %s\n", time.Now().Format("01-02 15:04:05"), cfg.MusicDir)
			}
		}
		lib = library.New(cfg.MusicDir, cfg.IndexMax)
	}

	dataDir := ""
	if cfg.DataFile != "" {
		dataDir = filepath.Dir(cfg.DataFile)
		migrateLegacyDataFiles(dataDir)
	}
	if lib != nil && dataDir != "" {
		lib.SetCachePath(filepath.Join(dataDir, "muziko.cache"))
	}

	radios := source.NewRadioService()
	podcasts := source.NewPodcastService()
	reg := source.NewOnlineRegistry()
	reg.SetMaxConcurrency(cfg.MaxProvider)

	initVIPs := service.LoadVIPs(cfg.DataFile)
	cookies := make(map[string]string, len(initVIPs))
	for k, v := range initVIPs {
		cookies[k] = v.Cookie
	}

	srcCfg, err := source.Load(dataDir)
	if err != nil {
		fmt.Fprintf(os.Stdout, "%s [WARN] 动态音源加载失败，已回退内置配置: %v\n", time.Now().Format("01-02 15:04:05"), err)
	}
	source.Apply(srcCfg, reg, radios, podcasts, cookies)
	for k, v := range initVIPs {
		if v.UserID > 0 {
			reg.SetVIPUserID(k, strconv.FormatInt(v.UserID, 10))
		}
	}

	return &coreDeps{cfg: cfg, lib: lib, providers: reg, radios: radios, podcasts: podcasts}, nil
}

// OpenService 创建不带 HTTP 的服务实例，供原生 App 进程内直调。
// 返回的 cleanup 用于停止曲库扫描并释放资源。
func OpenService(cfg Config) (*service.Service, func(), error) {
	if err := cfg.Normalize(); err != nil {
		return nil, nil, err
	}
	d, err := buildCore(cfg)
	if err != nil {
		return nil, nil, err
	}
	svc := service.New(d.cfg, d.lib, d.providers, d.radios, d.podcasts)
	if d.lib != nil && !cfg.SkipAutoScan {
		d.lib.ScanAsync(nil)
	}
	cleanup := func() {
		svc.StopPrefetch()
		if svc.UserStore != nil {
			_ = svc.UserStore.Close()
		}
		if d.lib == nil {
			return
		}
		ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
		defer cancel()
		_ = d.lib.Stop(ctx)
	}
	return svc, cleanup, nil
}

// migrateLegacyDataFiles 将旧版数据文件名就地迁至新名（兼容已发布的 CLI / Android 升级；后续版本可整体删除）。
func migrateLegacyDataFiles(dataDir string) {
	for _, pair := range [][2]string{
		{"sources.json", "muziko.src"},
		{"library.cache", "muziko.cache"},
	} {
		newPath := filepath.Join(dataDir, pair[1])
		if _, err := os.Stat(newPath); errors.Is(err, os.ErrNotExist) {
			_ = os.Rename(filepath.Join(dataDir, pair[0]), newPath)
		}
	}
}
