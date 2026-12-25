//go:build !no_svr

package muziko

import (
	"context"
	"crypto/tls"
	"errors"
	"fmt"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"

	"muziko/api"
	"muziko/config"
	"muziko/service"
)

// Server 封装完整的 Muziko HTTP 媒体服务生命周期（CLI 与 FFI 守护进程共用）。
type Server struct {
	cfg     Config
	svc     *service.Service
	handler *api.Handler
	httpSrv *http.Server
	cancel  context.CancelFunc

	mu       sync.RWMutex
	listener net.Listener
	addr     string
}

// New 初始化本地曲库索引、电台列表与音乐源，但不立即开始监听端口。
func New(cfg Config) (*Server, error) {
	if err := cfg.Normalize(); err != nil {
		return nil, err
	}
	// 低内存设备按需启用（需引入 runtime/debug）：
	// if cfg.Profile == "lowmem" {
	// 	debug.SetGCPercent(30)
	// 	debug.SetMemoryLimit(int64(cfg.CacheMB+24) << 20)
	// }
	d, err := buildCore(cfg)
	if err != nil {
		return nil, err
	}
	svc := service.New(d.cfg, d.lib, d.providers, d.radios, d.podcasts, d.vips)
	ctx, cancel := context.WithCancel(context.Background())
	h := api.NewHandler(cfg, svc)
	httpSrv := &http.Server{
		BaseContext:       func(net.Listener) context.Context { return ctx },
		Handler:           h,
		ReadHeaderTimeout: 10 * time.Second,
		IdleTimeout:       120 * time.Second,
	}

	return &Server{
		cfg:     cfg,
		svc:     svc,
		handler: h,
		httpSrv: httpSrv,
		cancel:  cancel,
	}, nil
}

// Start 监听配置端口并在后台启动 HTTP 或 HTTPS（当找到 ssl.crt + ssl.key 时自动启用 TLS）服务。
func (s *Server) Start() error {
	if (s.cfg.SSLCert == "") != (s.cfg.SSLKey == "") {
		return errors.New("HTTPS 证书与私钥必须同时提供")
	}
	var tlsCfg *tls.Config
	scheme := "http"
	if s.cfg.SSLCert != "" && s.cfg.SSLKey != "" {
		cert, err := tls.LoadX509KeyPair(s.cfg.SSLCert, s.cfg.SSLKey)
		if err != nil {
			return fmt.Errorf("加载 HTTPS 证书失败 (%s / %s): %w", s.cfg.SSLCert, s.cfg.SSLKey, err)
		}
		tlsCfg = &tls.Config{
			MinVersion:   tls.VersionTLS12,
			Certificates: []tls.Certificate{cert},
		}
		scheme = "https"
	}

	rawLn, err := net.Listen("tcp", s.cfg.Bind)
	if err != nil {
		return fmt.Errorf("监听 %s 失败: %w", s.cfg.Bind, err)
	}
	ln := rawLn
	if tlsCfg != nil {
		ln = tls.NewListener(rawLn, tlsCfg)
	}

	s.mu.Lock()
	s.listener = ln
	s.addr = rawLn.Addr().String()
	s.mu.Unlock()

	musicInfo := "已关闭"
	if s.svc != nil && s.svc.Library != nil && !s.svc.LibraryDisabled() {
		s.svc.Library.ScanAsync(func(n int, err error) {
			if errors.Is(err, context.Canceled) {
				return
			}
			if err != nil {
				fmt.Fprintf(os.Stdout, "%s [WARN] 本地曲库扫描失败: %v\n", time.Now().Format("01-02 15:04:05"), err)
				return
			}
			fmt.Fprintf(os.Stdout, "%s [INFO] 本地曲库扫描完成 · 共 %d 首\n", time.Now().Format("01-02 15:04:05"), n)
		})
		musicInfo = fmt.Sprintf("%s（%s）", s.cfg.MusicDir, s.cfg.MusicSource)
	}
	fmt.Fprintf(os.Stdout, "%s [INFO] Muziko %s 已启动：%s://%s，模式 %s，缓存 %dMB，并发 %d/%d\n",
		time.Now().Format("01-02 15:04:05"), config.Version, scheme, s.addr, s.cfg.Profile, s.cfg.CacheMB, s.cfg.MaxClients, s.cfg.MaxProvider)
	fmt.Fprintf(os.Stdout, "%s [INFO] 模块：%s\n", time.Now().Format("01-02 15:04:05"), s.modulesSummary())
	sslInfo := "关闭"
	if tlsCfg != nil {
		sslInfo = s.cfg.SSLCert
	}
	fmt.Fprintf(os.Stdout, "%s [INFO] 资源：数据 %s（%s），曲库 %s，电台 %s，播客 %s，HTTPS %s\n",
		time.Now().Format("01-02 15:04:05"), filepath.Dir(s.cfg.DataFile), s.cfg.DataSource, musicInfo, s.radioSummary(), s.podcastSummary(), sslInfo)
	if s.cfg.Token == "" && !strings.HasPrefix(s.cfg.Bind, "127.0.0.1:") && !strings.HasPrefix(s.cfg.Bind, "localhost:") {
		fmt.Fprintf(os.Stdout, "%s [WARN] 未设 -token 且对非本机开放，同网络可访问曲库与会员凭据\n", time.Now().Format("01-02 15:04:05"))
	}

	go func() {
		if err := s.httpSrv.Serve(ln); err != nil && !errors.Is(err, http.ErrServerClosed) {
			fmt.Fprintf(os.Stdout, "%s [ERR ] HTTP 服务异常: %v\n", time.Now().Format("01-02 15:04:05"), err)
		}
	}()
	return nil
}

func (s *Server) modulesSummary() string {
	var parts []string
	if s.svc != nil && s.svc.Providers != nil {
		if names := s.svc.Providers.Names(); len(names) > 0 {
			parts = append(parts, "在线（"+strings.Join(names, " ")+"）")
		}
	}
	if s.svc != nil && s.svc.Library != nil {
		parts = append(parts, "曲库")
	}
	if s.svc != nil && s.svc.Podcasts != nil {
		if ids := s.svc.Podcasts.Order(); len(ids) > 0 {
			parts = append(parts, "播客（"+strings.Join(ids, " ")+"）")
		}
	}
	if s.svc != nil && s.svc.Radios != nil {
		if ids := s.svc.Radios.Order(); len(ids) > 0 {
			parts = append(parts, "电台（"+strings.Join(ids, " ")+"）")
		}
	}
	if exts := api.EnabledRoutePluginNames(s.cfg); len(exts) > 0 {
		parts = append(parts, "扩展（"+strings.Join(exts, " ")+"）")
	}
	if len(parts) == 0 {
		return "无"
	}
	return strings.Join(parts, "，")
}

func (s *Server) radioSummary() string {
	if s.svc == nil || s.svc.Radios == nil {
		return "已关闭"
	}
	return fmt.Sprintf("内置（%d 个）", s.svc.Radios.Count())
}

func (s *Server) podcastSummary() string {
	if s.svc == nil || s.svc.Podcasts == nil {
		return "已关闭"
	}
	return fmt.Sprintf("内置（%d 个）", s.svc.Podcasts.Count())
}

// Stop 优雅关闭 HTTP 服务（先停接新请求并排空在途写操作，再落盘关闭 UserStore 与曲库扫描）。
func (s *Server) Stop(ctx context.Context) error {
	s.cancel()
	if s.handler != nil {
		s.handler.Close()
	}
	var err, scanErr, storeErr error
	if s.httpSrv != nil {
		err = s.httpSrv.Shutdown(ctx)
	}
	if s.svc != nil {
		s.svc.CloseTransfers()
		s.svc.StopPrefetch()
	}
	if s.svc != nil && s.svc.UserStore != nil {
		storeErr = s.svc.UserStore.Close()
	}
	if s.svc != nil && s.svc.Library != nil {
		scanErr = s.svc.Library.Stop(ctx)
	}
	if s.httpSrv != nil {
		fmt.Fprintf(os.Stdout, "%s [INFO] Muziko 已停止\n", time.Now().Format("01-02 15:04:05"))
	}
	return errors.Join(err, scanErr, storeErr)
}

// Addr 返回实际监听地址（调用 Start 之后有效）。
func (s *Server) Addr() string {
	s.mu.RLock()
	defer s.mu.RUnlock()
	return s.addr
}

// Tracks 返回当前已索引的本地曲目数。
func (s *Server) Tracks() int {
	if s.svc == nil || s.svc.Library == nil {
		return 0
	}
	return s.svc.Library.Count()
}
