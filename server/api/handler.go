package api

import (
	"cmp"
	"compress/gzip"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"

	"muziko/config"
	"muziko/internal/update"
	"muziko/netx"
	"muziko/service"
	"muziko/web"
)

type routePlugin struct {
	name     string
	register func(*Handler)
	section  func(*Handler) service.PluginSection
}

var routePlugins []routePlugin

// registerRoutePlugin 注册可选的 HTTP 路由插件（由各插件文件在 init 中按 -tags no_* 决定是否编入）。
func registerRoutePlugin(name string, register func(*Handler), section func(*Handler) service.PluginSection) {
	routePlugins = append(routePlugins, routePlugin{name: name, register: register, section: section})
}

// RoutePluginNames 返回已编入的 HTTP 路由插件名称列表。
func RoutePluginNames() []string {
	out := make([]string, 0, len(routePlugins))
	for _, p := range routePlugins {
		out = append(out, p.name)
	}
	return out
}

func isRoutePluginEnabled(name string, cfg config.Config) bool {
	switch name {
	case "r1":
		return cfg.EnableR1
	case "mcp":
		return cfg.EnableMCP || strings.TrimSpace(os.Getenv("MCP_ENDPOINT")) != ""
	default:
		return true
	}
}

// EnabledRoutePluginNames 返回当前配置下实际启用的 HTTP 路由插件名称列表。
func EnabledRoutePluginNames(cfg config.Config) []string {
	out := make([]string, 0, len(routePlugins))
	for _, p := range routePlugins {
		if isRoutePluginEnabled(p.name, cfg) {
			out = append(out, p.name)
		}
	}
	return out
}

func (s *Handler) pluginSections() []service.PluginSection {
	out := make([]service.PluginSection, 0, len(routePlugins))
	for _, p := range routePlugins {
		if !isRoutePluginEnabled(p.name, s.cfg) || p.section == nil {
			continue
		}
		if sec := p.section(s); len(sec.Endpoints) > 0 {
			out = append(out, sec)
		}
	}
	return out
}

// Handler 封装 Muziko 的 HTTP 路由、路径令牌鉴权与核心端点（实现 http.Handler）。
type Handler struct {
	cfg        config.Config
	svc        *service.Service
	startedAt  time.Time
	mux        *http.ServeMux
	ctx        context.Context
	cancel     context.CancelFunc
	authMu     sync.RWMutex
	authRaw    string
	authTokens []string
}

// NewHandler 创建 HTTP API 处理器实例，业务能力来自与 App 直调共享的服务门面。
func NewHandler(cfg config.Config, svc *service.Service) *Handler {
	ctx, cancel := context.WithCancel(context.Background())
	s := &Handler{
		cfg:       cfg,
		svc:       svc,
		startedAt: time.Now().UTC(),
		mux:       http.NewServeMux(),
		ctx:       ctx,
		cancel:    cancel,
	}
	s.registerRoutes()
	return s
}

// Close 释放处理器关联的后台任务（如 MCP 出站桥接）。
func (s *Handler) Close() {
	if s != nil && s.cancel != nil {
		s.cancel()
	}
}

// ServeHTTP 执行日志记录、安全响应头、路径前缀 /<token> 鉴权并分发至内部路由。
func (s *Handler) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	start := time.Now()
	rw := &statusRecorder{
		ResponseWriter: w,
		status:         http.StatusOK,
		acceptGzip:     r.Method != http.MethodHead && strings.Contains(r.Header.Get("Accept-Encoding"), "gzip"),
	}
	rw.Header().Set("X-Content-Type-Options", "nosniff")
	rw.Header().Set("Referrer-Policy", "no-referrer")
	defer func() { s.logRequest(r, rw.status, time.Since(start)) }()

	if tokens := s.tokens(); len(tokens) > 0 && !isPublicStaticAsset(r.URL.Path) {
		tok, admin, rest, ok := matchPathToken(r.URL.Path, tokens)
		if !ok {
			if r.Method == http.MethodGet && strings.Contains(r.Header.Get("Accept"), "text/html") {
				writeTokenGateHTML(rw, r.Header.Get("Accept-Language"), r.URL.Path != "/" && r.URL.Path != "/index.htm")
				return
			}
			writeJSONError(rw, http.StatusUnauthorized, "需要访问令牌")
			return
		}
		u := *r.URL
		u.Path, u.RawPath = rest, ""
		r = r.WithContext(context.WithValue(r.Context(), authCtxKey{}, authState{token: tok, isAdmin: admin}))
		r.URL = &u
	}

	s.mux.ServeHTTP(rw, r)
}

func (s *Handler) registerRoutes() {
	for _, p := range routePlugins {
		if isRoutePluginEnabled(p.name, s.cfg) {
			p.register(s)
		}
	}
	s.mux.HandleFunc("GET /api/update", s.handleUpdate)
	s.mux.HandleFunc("GET /rpc/{op}", s.handleRPC)
	s.mux.HandleFunc("POST /rpc/{op}", s.handleRPC)
	s.mux.HandleFunc("GET /t/{token}", func(w http.ResponseWriter, r *http.Request) {
		s.svc.ServeTransferHTTP(w, r, r.PathValue("token"))
	})
	s.mux.HandleFunc("POST /t/{token}", func(w http.ResponseWriter, r *http.Request) {
		s.svc.ServeTransferHTTP(w, r, r.PathValue("token"))
	})
	if s.svc.Library != nil {
		s.mux.HandleFunc("GET /pic", s.handlePic)
		s.mux.HandleFunc("GET /lib/", s.handleLib)
	}
	if s.svc.Providers != nil || s.svc.Radios != nil || s.svc.Podcasts != nil {
		s.mux.HandleFunc("GET /net/", s.handleNet)
	}
	s.mux.HandleFunc("GET /manifest.webmanifest", s.handleManifest)
	s.mux.Handle("GET /", web.Handler())
}

func (s *Handler) handleManifest(w http.ResponseWriter, r *http.Request) {
	prefix := ""
	if tok := authToken(r); tok != "" {
		prefix = "/" + url.PathEscape(tok)
	}
	web.ServeManifest(w, r, prefix)
}

func (s *Handler) userDataFile(r *http.Request) string {
	if isAdmin(r) || s.cfg.DataFile == "" {
		return s.cfg.DataFile
	}
	tok := filepath.Base(authToken(r))
	if tok == "" || tok == "." || tok == "/" {
		return s.cfg.DataFile
	}
	return filepath.Join(filepath.Dir(s.cfg.DataFile), tok+".muziko.json")
}

// handleRPC 提供与本机 FFI 完全一致的统一分发入口（GET /rpc/{op} 与 POST /rpc/{op}）。
func (s *Handler) handleRPC(w http.ResponseWriter, r *http.Request) {
	op := r.PathValue("op")
	if op == "" {
		writeJSONError(w, http.StatusBadRequest, "缺少 op 参数")
		return
	}
	if r.Method != http.MethodPost && service.IsWriteOp(op) {
		w.Header().Set("Allow", http.MethodPost)
		writeJSONError(w, http.StatusMethodNotAllowed, "写操作仅支持 POST")
		return
	}
	var raw []byte
	if r.Method == http.MethodPost {
		var limit int64 = 1 << 20
		if op == "userdata_put" || op == "transfer_import" || op == "transfer_export" {
			limit = 8 << 20
		}
		var err error
		raw, err = io.ReadAll(http.MaxBytesReader(w, r.Body, limit))
		if err != nil {
			writeJSONError(w, http.StatusBadRequest, "读取请求体失败")
			return
		}
	}
	origin := requestOrigin(r)
	baseURL := origin
	if tok := authToken(r); tok != "" {
		baseURL += "/" + url.PathEscape(tok)
	}
	opts := service.InvokeOptions{
		StartedAt:      s.startedAt,
		TransferOrigin: origin,
		DataFile:       s.userDataFile(r),
		ReadOnly:       !isAdmin(r),
		RemoteMedia: func(relSlash string) service.PlayResult {
			return service.PlayResult{URL: baseURL + "/lib/" + escapePathSegments(relSlash)}
		},
		RemoteProxy: func(req service.PlayRequest, res service.PlayResult) string {
			kind := strings.ToLower(req.Kind)
			switch kind {
			case "radio", "podcast":
				raw := res.URL
				if !strings.HasPrefix(raw, "http://") && !strings.HasPrefix(raw, "https://") {
					return ""
				}
				return baseURL + "/net/" + netx.EncodeStreamURL(raw)
			default:
				src, rid := req.Source, req.RID
				if src == "" || rid == "" {
					return ""
				}
				q := url.Values{}
				if req.Proxy {
					q.Set("proxy", "1")
				}
				if req.Quality != "" {
					q.Set("quality", req.Quality)
				}
				if req.Title != "" {
					q.Set("title", req.Title)
				}
				if req.Artist != "" {
					q.Set("artist", req.Artist)
				}
				return baseURL + "/net/" + url.PathEscape(src) + "/" + url.PathEscape(rid) + "?" + q.Encode()
			}
		},
	}
	if op == "health" {
		opts.ExtraSources = EnabledRoutePluginNames(s.cfg)
		opts.PluginSections = s.pluginSections()
	}
	out, err := s.svc.Invoke(r.Context(), op, raw, opts)
	if err != nil {
		status := http.StatusBadRequest
		switch {
		case errors.Is(err, service.ErrForbidden):
			status = http.StatusForbidden
		case errors.Is(err, service.ErrDownloadBusy):
			status = http.StatusServiceUnavailable
		case errors.Is(err, update.ErrRateLimited):
			status = http.StatusTooManyRequests
		default:
			if st := onlineErrStatus(err); st != http.StatusBadGateway || op == "check_update" {
				status = st
			}
		}
		writeJSONError(w, status, err.Error())
		return
	}
	if op == "userdata_get" || op == "vip" || op == "transfer_export" || op == "transfer_start" || op == "transfer_poll" || op == "check_update" {
		w.Header().Set("Cache-Control", "no-store")
	}
	writeRawJSON(w, http.StatusOK, out)
}

// handleUpdate 提供统一的 HTTP 检查更新端点（GET /api/update）。
func (s *Handler) handleUpdate(w http.ResponseWriter, r *http.Request) {
	q := r.URL.Query()
	res, err := s.svc.CheckUpdate(r.Context(), update.Request{
		Platform:      q.Get("platform"),
		Arch:          q.Get("arch"),
		PackageType:   q.Get("packageType"),
		ClientVersion: q.Get("clientVersion"),
		Force:         update.ParseBoolParam(q.Get("force")),
	})
	if err != nil {
		status := onlineErrStatus(err)
		if errors.Is(err, update.ErrRateLimited) {
			status = http.StatusTooManyRequests
		}
		lang := service.NormalizeLang(cmp.Or(q.Get("lang"), r.Header.Get("Accept-Language")))
		writeJSONError(w, status, service.FormatUserError(err, lang).Error())
		return
	}
	w.Header().Set("Cache-Control", "no-store")
	writeJSON(w, http.StatusOK, res)
}

func (s *Handler) logRequest(r *http.Request, status int, dur time.Duration) {
	fmt.Fprintf(os.Stdout, "%s [HTTP] %d %-4s %s (%dms)\n",
		time.Now().Format("01-02 15:04:05"), status, r.Method, r.URL.Path, dur.Milliseconds())
}

func requestOrigin(r *http.Request) string {
	scheme := "http"
	if r.TLS != nil {
		scheme = "https"
	}
	if proto := strings.ToLower(strings.TrimSpace(r.Header.Get("X-Forwarded-Proto"))); proto == "https" || proto == "http" {
		scheme = proto
	}
	host := r.Host
	if host == "" {
		host = "127.0.0.1:8100"
	}
	return scheme + "://" + host
}

func requestBaseURL(r *http.Request) string {
	base := requestOrigin(r)
	if tok := authToken(r); tok != "" {
		base += "/" + url.PathEscape(tok)
	}
	return base
}

func escapePathSegments(relSlash string) string {
	parts := strings.Split(relSlash, "/")
	for i, p := range parts {
		parts[i] = url.PathEscape(p)
	}
	return strings.Join(parts, "/")
}

const gzipMinBytes = 512

var gzipPool = sync.Pool{
	New: func() any {
		gw, _ := gzip.NewWriterLevel(io.Discard, gzip.DefaultCompression)
		return gw
	},
}

func writeRawJSON(w http.ResponseWriter, status int, raw []byte) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	if len(raw) >= gzipMinBytes {
		w.Header().Add("Vary", "Accept-Encoding")
		if sr, ok := w.(*statusRecorder); ok && sr.acceptGzip {
			w.Header().Set("Content-Encoding", "gzip")
			w.WriteHeader(status)
			gw := gzipPool.Get().(*gzip.Writer)
			gw.Reset(w)
			_, _ = gw.Write(raw)
			_ = gw.Close()
			gw.Reset(io.Discard)
			gzipPool.Put(gw)
			return
		}
	}
	w.WriteHeader(status)
	_, _ = w.Write(raw)
}

func writeJSON(w http.ResponseWriter, status int, v any) {
	raw, err := json.Marshal(v)
	if err != nil {
		writeJSONError(w, http.StatusInternalServerError, "序列化响应失败")
		return
	}
	writeRawJSON(w, status, raw)
}

func writeJSONError(w http.ResponseWriter, status int, msg string) {
	writeJSON(w, status, map[string]any{
		"error":  msg,
		"status": status,
	})
}

type statusRecorder struct {
	http.ResponseWriter
	status     int
	acceptGzip bool
}

func (r *statusRecorder) Unwrap() http.ResponseWriter {
	return r.ResponseWriter
}

func (r *statusRecorder) WriteHeader(code int) {
	r.status = code
	r.ResponseWriter.WriteHeader(code)
}
