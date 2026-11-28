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
	"path"
	"strings"
	"sync"
	"time"

	"muziko/config"
	"muziko/netx"
	"muziko/service"
	"muziko/source"
	"muziko/web"
)

type routePlugin struct {
	name     string
	register func(*Handler)
}

var routePlugins []routePlugin

// registerRoutePlugin 注册可选的 HTTP 路由插件（由各插件文件在 init 中按 -tags no_* 决定是否编入）。
func registerRoutePlugin(name string, register func(*Handler)) {
	routePlugins = append(routePlugins, routePlugin{name: name, register: register})
}

// RoutePluginNames 返回已编入的 HTTP 路由插件名称列表。
func RoutePluginNames() []string {
	out := make([]string, 0, len(routePlugins))
	for _, p := range routePlugins {
		out = append(out, p.name)
	}
	return out
}

// Handler 封装 Muziko 的 HTTP 路由、无状态鉴权与通用接口（实现 http.Handler）。
type Handler struct {
	cfg       config.Config
	svc       *service.Service
	startedAt time.Time
	mux       *http.ServeMux
	authMu    sync.RWMutex
	authRaw   string
	authUsers map[string]string
}

// NewHandler 创建 HTTP API 处理器实例，业务能力来自与 App 直调共享的服务门面。
func NewHandler(cfg config.Config, svc *service.Service) *Handler {
	s := &Handler{
		cfg:       cfg,
		svc:       svc,
		startedAt: time.Now().UTC(),
		mux:       http.NewServeMux(),
	}
	s.registerRoutes()
	return s
}

// ServeHTTP 执行日志记录、安全响应头、无状态鉴权并分发至内部路由。
func (s *Handler) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	start := time.Now()
	rw := &statusRecorder{
		ResponseWriter: w,
		status:         http.StatusOK,
		acceptGzip:     r.Method != http.MethodHead && strings.Contains(r.Header.Get("Accept-Encoding"), "gzip"),
	}
	rw.Header().Set("X-Content-Type-Options", "nosniff")
	defer func() { s.logRequest(r, rw.status, time.Since(start)) }()

	// 若配置了 -token，无状态鉴权：页面用 /<user>?<pass>（或 /?<pass>），API/媒体用 HTTP Basic 或 ?auth=。
	if users := s.users(); len(users) > 0 && !isPublicPWAAsset(r.URL.Path) {
		pageUser, isPage := matchUserPage(r.URL.Path, users)
		authedUser, authed := s.checkAuth(r, users, pageUser, isPage)
		_, _, hasBasic := r.BasicAuth()
		if !authed || (isPage && pageUser != "" && authedUser != pageUser) || (r.URL.Path == "/_" && authedUser != "") {
			if strings.HasPrefix(r.URL.Path, "/api/") {
				writeJSONError(rw, http.StatusUnauthorized, "需要登录认证")
			} else {
				rw.Header().Set("WWW-Authenticate", `Basic realm="Muziko"`)
				http.Error(rw, "Unauthorized", http.StatusUnauthorized)
			}
			return
		}
		if r.URL.Path == "/_" || (isPage && hasBasic && pageUser == "" && authedUser != "") {
			target := "/" + authedUser
			if r.URL.RawQuery != "" {
				target += "?" + r.URL.RawQuery
			}
			http.Redirect(rw, r, target, http.StatusFound)
			return
		}
		if isPage && pageUser != "" {
			r = r.Clone(r.Context())
			r.URL.Path = "/"
		}
		r = r.WithContext(context.WithValue(r.Context(), authUserCtxKey{}, authedUser))
	}

	s.mux.ServeHTTP(rw, r)
}

func (s *Handler) registerRoutes() {
	for _, p := range routePlugins {
		p.register(s)
	}
	s.mux.HandleFunc("GET /api/health", s.handleHealth)
	s.mux.HandleFunc("POST /api/library", s.handleLocal)
	if s.svc.Library != nil {
		s.mux.HandleFunc("DELETE /api/library", s.handleLocal)
		s.mux.HandleFunc("GET /api/library/pic", s.handleLocalPic)
		s.mux.HandleFunc("POST /api/rescan", s.handleRescan)
		s.mux.HandleFunc("POST /api/download", s.handleDownload)
		s.mux.HandleFunc("GET /m/", s.handleMedia)
	}
	if s.svc.Radios != nil {
		s.mux.HandleFunc("GET /api/radios", s.handleRadios)
		s.mux.HandleFunc("GET /api/radios/boards", s.handleRadioBoards)
		s.mux.HandleFunc("GET /api/radios/resolve", s.handleRadioResolve)
		s.mux.HandleFunc("GET /radio/{stream}", s.handleFeedStream)
	}
	if s.svc.Podcasts != nil {
		s.mux.HandleFunc("GET /api/podcasts", s.handlePodcasts)
		s.mux.HandleFunc("GET /api/podcasts/resolve", s.handlePodcastResolve)
		s.mux.HandleFunc("GET /api/podcasts/boards", s.handlePodcastBoards)
		s.mux.HandleFunc("GET /api/podcast", s.handlePodcastEpisodes)
		s.mux.HandleFunc("GET /podcast/{stream}", s.handleFeedStream)
	}
	s.mux.HandleFunc("GET /api/lyric", s.handleLyric)
	if s.svc.Providers != nil {
		s.mux.HandleFunc("GET /api/search", s.handleSearch)
		s.mux.HandleFunc("GET /api/url", s.handleURL)
		s.mux.HandleFunc("GET /api/pic", s.handlePic)
		s.mux.HandleFunc("GET /api/boards", s.handleBoards)
		s.mux.HandleFunc("GET /api/board", s.handleBoardTracks)
		s.mux.HandleFunc("GET /api/vip", s.handleVIPs)
		s.mux.HandleFunc("POST /api/vip/{platform}", s.handleVIPPlatform)
		s.mux.HandleFunc("DELETE /api/vip/{platform}", s.handleVIPPlatform)
		s.mux.HandleFunc("POST /api/vip/{platform}/qr", s.handleVIPQRStart)
		s.mux.HandleFunc("GET /api/vip/{platform}/qr/{id}", s.handleVIPQRPoll)
		s.mux.HandleFunc("GET /r/", s.handleRedirect)
	}
	s.mux.HandleFunc("GET /api/userdata", s.handleUserData)
	s.mux.HandleFunc("PUT /api/userdata", s.handleUserData)
	s.mux.HandleFunc("POST /api/userdata", s.handleUserData)
	s.mux.HandleFunc("POST /api/invoke", s.handleInvoke)

	s.mux.Handle("GET /", web.Handler())
}

// handleInvoke 提供与本机 FFI 完全一致的 JSON 分发入口，供远程原生 App 复用。
func (s *Handler) handleInvoke(w http.ResponseWriter, r *http.Request) {
	r.Body = http.MaxBytesReader(w, r.Body, 1<<20)
	var req struct {
		Op   string          `json:"op"`
		Args json.RawMessage `json:"args"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeJSONError(w, http.StatusBadRequest, "请求体必须是合法 JSON")
		return
	}
	op := req.Op
	if op == "" {
		writeJSONError(w, http.StatusBadRequest, "缺少 op 参数")
		return
	}
	baseURL := requestBaseURL(r)
	user := authUser(r)
	authParam := requestAuthParam(r)
	opts := service.InvokeOptions{
		StartedAt:      s.startedAt,
		BaseURL:        baseURL,
		User:           user,
		TokenProtected: len(s.users()) > 0,
		ReadOnlyUser:   user != "",
		RemoteMedia: func(relSlash string) service.PlayResult {
			mediaURL := baseURL + "/m/" + escapePathSegments(relSlash)
			if authParam != "" {
				mediaURL += "?auth=" + url.QueryEscape(authParam)
			}
			return service.PlayResult{URL: mediaURL}
		},
		RemoteProxy: func(req service.PlayRequest, res service.PlayResult) string {
			kind := strings.ToLower(req.Kind)
			switch kind {
			case "radio", "podcast":
				raw := res.URL
				if !strings.HasPrefix(raw, "http://") && !strings.HasPrefix(raw, "https://") {
					return ""
				}
				u := baseURL + "/" + kind + "/" + netx.EncodeStreamURL(raw)
				if authParam != "" {
					u += "?auth=" + url.QueryEscape(authParam)
				}
				return u
			default:
				src, rid := req.Source, req.RID
				if src == "" || rid == "" {
					return ""
				}
				q := url.Values{}
				q.Set("proxy", "1")
				if req.Quality != "" {
					q.Set("quality", req.Quality)
				}
				if req.Title != "" {
					q.Set("title", req.Title)
				}
				if req.Artist != "" {
					q.Set("artist", req.Artist)
				}
				if authParam != "" {
					q.Set("auth", authParam)
				}
				return baseURL + "/r/" + url.PathEscape(src) + "/" + url.PathEscape(rid) + "?" + q.Encode()
			}
		},
	}
	out, err := s.svc.Invoke(r.Context(), op, req.Args, opts)
	if err != nil {
		status := http.StatusBadRequest
		if errors.Is(err, service.ErrForbidden) {
			status = http.StatusForbidden
		}
		writeJSONError(w, status, err.Error())
		return
	}
	writeRawJSON(w, http.StatusOK, out)
}

func requestAuthParam(r *http.Request) string {
	if u, p, ok := r.BasicAuth(); ok && p != "" {
		if u != "" {
			return u + ":" + p
		}
		return p
	}
	return r.URL.Query().Get("auth")
}

type indexTrackItem struct {
	Key    string `json:"key,omitempty"`
	Src    string `json:"src"`
	Title  string `json:"title"`
	Artist string `json:"artist"`
	Album  string `json:"album"`
	Dir    string `json:"dir,omitempty"`
	Pic    string `json:"pic,omitempty"`
	File   string `json:"file"`
	URL    string `json:"url"`
}

func requestLang(r *http.Request) string {
	return cmp.Or(r.URL.Query().Get("lang"), r.Header.Get("Accept-Language"))
}

// handleHealth 返回服务运行状态、已启用模块与在线音源元数据。
func (s *Handler) handleHealth(w http.ResponseWriter, r *http.Request) {
	h := s.svc.Health(config.Version, config.BuildTime, s.startedAt, requestLang(r))
	for _, p := range routePlugins {
		h.Sources = append(h.Sources, p.name)
	}
	writeJSON(w, http.StatusOK, struct {
		service.Health
		Service        string `json:"service"`
		TLS            bool   `json:"tls"`
		TokenProtected bool   `json:"tokenProtected"`
		User           string `json:"user"`
		BaseURL        string `json:"baseUrl"`
		OnlineCount    int    `json:"onlineCount"`
	}{
		Health:         h,
		Service:        "muziko",
		TLS:            r.TLS != nil || strings.EqualFold(r.Header.Get("X-Forwarded-Proto"), "https"),
		TokenProtected: len(s.users()) > 0,
		User:           authUser(r),
		BaseURL:        requestBaseURL(r),
		OnlineCount:    len(h.OnlineSources),
	})
}

func (s *Handler) handleLocal(w http.ResponseWriter, r *http.Request) {
	if r.Method == http.MethodDelete {
		if !requireMainUser(w, r, "仅主用户支持删除曲库文件") {
			return
		}
		if err := s.svc.DeleteLocalTrack(r.URL.Query().Get("file")); err != nil {
			writeJSONError(w, http.StatusBadRequest, err.Error())
			return
		}
		writeJSON(w, http.StatusOK, map[string]any{"ok": true})
		return
	}
	var req struct {
		Q      string `json:"q"`
		Dir    string `json:"dir"`
		Offset int    `json:"offset"`
		Limit  int    `json:"limit"`
		Dirs   bool   `json:"dirs"`
		Lang   string `json:"lang"`
	}
	if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, 1<<20)).Decode(&req); err != nil && !errors.Is(err, io.EOF) {
		writeJSONError(w, http.StatusBadRequest, "请求体必须是合法 JSON")
		return
	}
	if req.Offset < 0 || req.Limit < 0 || req.Limit > 500 {
		writeJSONError(w, http.StatusBadRequest, "分页参数无效：offset ≥ 0，limit 为 0–500")
		return
	}
	reloadSources := func(payload string) {
		if !requireMainUser(w, r, "仅主用户可更新音源配置") {
			return
		}
		h, err := s.svc.ReloadSources(r.Context(), payload, cmp.Or(req.Lang, requestLang(r)), s.startedAt)
		if err != nil {
			writeJSONError(w, http.StatusBadRequest, err.Error())
			return
		}
		for _, p := range routePlugins {
			h.Sources = append(h.Sources, p.name)
		}
		writeJSON(w, http.StatusOK, map[string]any{"health": h})
	}
	if req.Offset == 0 && source.LooksLikeSources(req.Q) {
		reloadSources(req.Q)
		return
	}
	q := strings.ToLower(req.Q)
	dirFilter := strings.Trim(req.Dir, "/")
	localTracks, total, updated, scanning, dirs, dirCounts := s.svc.LocalPage(req.Offset, req.Limit, q, dirFilter, req.Dirs)
	if req.Offset == 0 && total == 0 && req.Q != "" {
		if raw, err := source.DecodeCompressedSources(req.Q); err == nil {
			reloadSources(string(raw))
			return
		}
	}
	list := make([]indexTrackItem, 0, len(localTracks))
	for _, t := range localTracks {
		dir := path.Dir(t.File)
		if dir == "." {
			dir = ""
		}
		pic := ""
		if t.HasCover {
			pic = "/api/library/pic?file=" + url.QueryEscape(t.File)
		}
		list = append(list, indexTrackItem{
			Key:    "library:" + t.File,
			Src:    "library",
			Title:  t.Title,
			Artist: t.Artist,
			Album:  t.Album,
			Dir:    dir,
			Pic:    pic,
			File:   t.File,
			URL:    "/m/" + escapePathSegments(t.File),
		})
	}
	resp := map[string]any{
		"total": total, "list": list, "revision": updated.UTC().Format(time.RFC3339Nano), "scanning": scanning,
	}
	if dirs != nil {
		resp["dirs"] = dirs
		resp["dirCounts"] = dirCounts
	}
	writeJSON(w, http.StatusOK, resp)
}

// handleLocalPic 从本地音频文件内嵌标签（ID3v2 APIC / FLAC PICTURE / M4A covr）提取专辑封面并返回。
func (s *Handler) handleLocalPic(w http.ResponseWriter, r *http.Request) {
	mime, img, err := s.svc.LocalPic(r.URL.Query().Get("file"))
	if err != nil || len(img) == 0 {
		http.NotFound(w, r)
		return
	}
	w.Header().Set("Content-Type", mime)
	w.Header().Set("Cache-Control", "public, max-age=86400")
	w.WriteHeader(http.StatusOK)
	if r.Method != http.MethodHead {
		_, _ = w.Write(img)
	}
}

func (s *Handler) handleRescan(w http.ResponseWriter, r *http.Request) {
	if !requireMainUser(w, r, "仅主用户支持重扫曲库") {
		return
	}
	if r.URL.Query().Get("async") == "1" {
		started := s.svc.Rescan()
		count, scanning, err := s.svc.Library.Status()
		if err != nil && !scanning {
			writeJSONError(w, http.StatusServiceUnavailable, "重扫曲库失败: "+err.Error())
			return
		}
		status := "ok"
		if scanning {
			status = "scanning"
		}
		writeJSON(w, http.StatusOK, map[string]any{
			"status":       status,
			"started":      started,
			"scanning":     scanning,
			"libraryCount": count,
		})
		return
	}
	count, err := s.svc.Library.ScanContext(r.Context())
	if err != nil {
		writeJSONError(w, http.StatusInternalServerError, "重扫曲库失败: "+err.Error())
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{
		"status":       "ok",
		"libraryCount": count,
	})
}

func storageFailed(w http.ResponseWriter, err error) bool {
	if err == nil {
		return false
	}
	if errors.Is(err, service.ErrInvalidInput) {
		writeJSONError(w, http.StatusBadRequest, err.Error())
	} else {
		writeJSONError(w, http.StatusInternalServerError, "无法读写本地存储")
	}
	return true
}

func (s *Handler) handleMedia(w http.ResponseWriter, r *http.Request) {
	rawRel := strings.TrimPrefix(r.URL.Path, "/m/")
	if rawRel == "" {
		writeJSONError(w, http.StatusNotFound, "未指定音频路径")
		return
	}
	realFull, err := s.svc.ResolveLibraryFile(rawRel)
	if err != nil {
		switch {
		case errors.Is(err, os.ErrNotExist):
			writeJSONError(w, http.StatusNotFound, "音频文件不存在")
		case errors.Is(err, service.ErrInvalidInput):
			writeJSONError(w, http.StatusForbidden, "仅允许访问受支持的音频文件")
		default:
			writeJSONError(w, http.StatusForbidden, "非法音频路径")
		}
		return
	}

	f, err := os.Open(realFull)
	if err != nil {
		if errors.Is(err, os.ErrNotExist) {
			writeJSONError(w, http.StatusNotFound, "音频文件不存在")
			return
		}
		writeJSONError(w, http.StatusInternalServerError, "打开音频文件失败")
		return
	}
	defer f.Close()

	info, err := f.Stat()
	if err != nil || info.IsDir() {
		writeJSONError(w, http.StatusNotFound, "音频文件不存在")
		return
	}

	http.ServeContent(w, r, info.Name(), info.ModTime(), f)
}

func (s *Handler) logRequest(r *http.Request, status int, dur time.Duration) {
	fmt.Fprintf(os.Stdout, "%s [HTTP] %d %-4s %s (%dms)\n",
		time.Now().Format("01-02 15:04:05"), status, r.Method, r.URL.Path, dur.Milliseconds())
}

func requestBaseURL(r *http.Request) string {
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
