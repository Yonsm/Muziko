package api

import (
	"errors"
	"fmt"
	"hash/fnv"
	"net/http"
	"net/url"
	"os"
	"strconv"
	"strings"
	"time"

	"muziko/netx"
	"muziko/service"
	"muziko/source"
)

var audioProxyClient = netx.SafeProxyHTTPClient(12*time.Second, 64, 0)

func onlineErrStatus(err error) int {
	switch {
	case errors.Is(err, source.ErrVIPRequired), errors.Is(err, source.ErrPayAlbumRequired), errors.Is(err, source.ErrNoCopyright):
		return http.StatusForbidden
	case errors.Is(err, source.ErrNotFound):
		return http.StatusNotFound
	case errors.Is(err, source.ErrRateLimited):
		return http.StatusTooManyRequests
	default:
		return http.StatusBadGateway
	}
}

// handlePic 返回本地音频的内嵌封面图片字节（GET /pic?file=<rel>）。
func (s *Handler) handlePic(w http.ResponseWriter, r *http.Request) {
	mime, img, err := s.svc.LocalPic(r.URL.Query().Get("file"))
	if err != nil {
		http.NotFound(w, r)
		return
	}
	h := fnv.New64a()
	_, _ = h.Write(img)
	etag := fmt.Sprintf(`"%x-%d"`, h.Sum64(), len(img))
	w.Header().Set("ETag", etag)
	w.Header().Set("Cache-Control", "public, max-age=86400")
	if strings.Contains(r.Header.Get("If-None-Match"), etag) {
		w.WriteHeader(http.StatusNotModified)
		return
	}
	w.Header().Set("Content-Type", mime)
	w.Header().Set("Content-Length", strconv.Itoa(len(img)))
	w.WriteHeader(http.StatusOK)
	if r.Method != http.MethodHead {
		_, _ = w.Write(img)
	}
}

// handleLib 返回本地曲库音频文件流（GET /lib/<rel>，支持 Range 断点续传）。
func (s *Handler) handleLib(w http.ResponseWriter, r *http.Request) {
	rawRel := strings.TrimPrefix(r.URL.Path, "/lib/")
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

// handleNet 统一处理远程音频流：
// - /net/<stream>（单段）：电台与播客代理流
// - /net/<source>/<rid>（两段）：在线音乐直链 302 或 ?proxy=1 同源流式代理
func (s *Handler) handleNet(w http.ResponseWriter, r *http.Request) {
	rest := strings.TrimPrefix(r.URL.Path, "/net/")
	if rest == "" {
		writeJSONError(w, http.StatusBadRequest, "缺少网络流参数")
		return
	}
	if !strings.Contains(rest, "/") {
		if s.svc.Radios == nil {
			writeJSONError(w, http.StatusNotFound, "电台与播客代理未启用")
			return
		}
		status, err := s.svc.Radios.Proxy(w, r, rest)
		if err != nil {
			writeJSONError(w, status, err.Error())
		}
		return
	}
	s.handleNetOnline(w, r, rest, false)
}

func (s *Handler) handleNetOnline(w http.ResponseWriter, r *http.Request, rest string, defaultProxy bool) {
	if s.svc.Providers == nil {
		writeJSONError(w, http.StatusNotFound, "在线音源未启用")
		return
	}
	parts := strings.SplitN(rest, "/", 2)
	if len(parts) != 2 || parts[0] == "" || parts[1] == "" {
		writeJSONError(w, http.StatusBadRequest, "路径格式应为 /net/<source>/<rid>")
		return
	}
	src, rid := parts[0], parts[1]
	quality := r.URL.Query().Get("quality")
	title := r.URL.Query().Get("title")
	artist := r.URL.Query().Get("artist")

	// 显式 proxy=1 表示播放失败后的兜底重试；仅首段请求强制重解析，续传 Range 复用缓存避免触发上游限流或文件长度漂移。
	proxyParam := r.URL.Query().Get("proxy")
	proxyMode := proxyParam == "1"
	rng := r.Header.Get("Range")
	fresh := (proxyMode || r.URL.Query().Get("fresh") == "1") && (rng == "" || strings.HasPrefix(rng, "bytes=0-"))
	directURL, err := s.resolveURL(r, src, rid, quality, title, artist, fresh)
	if err != nil && fresh {
		directURL, err = s.resolveURL(r, src, rid, quality, title, artist, false)
	}
	if err != nil {
		writeJSONError(w, onlineErrStatus(err), err.Error())
		return
	}
	if proxyMode || ((defaultProxy || len(s.svc.PlaybackHeaders(src, directURL)) > 0) && proxyParam != "0") {
		s.proxyAudioStream(w, r, directURL, src, rid, quality, title, artist, fresh)
		return
	}
	w.Header().Set("Referrer-Policy", "no-referrer")
	http.Redirect(w, r, directURL, http.StatusFound)
}

func (s *Handler) openProxyStream(r *http.Request, targetURL, src string) (*http.Response, int, string) {
	if u, err := url.Parse(targetURL); err != nil || netx.ValidateProxyURL(r.Context(), u) != nil {
		return nil, http.StatusForbidden, "拒绝代理受限地址"
	}
	doReq := func(method, rng string) (*http.Response, error) {
		upReq, err := http.NewRequestWithContext(r.Context(), method, targetURL, nil)
		if err != nil {
			return nil, err
		}
		upReq.Header.Set("User-Agent", "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36")
		for k, v := range s.svc.PlaybackHeaders(src, targetURL) {
			upReq.Header.Set(k, v)
		}
		if rng != "" {
			upReq.Header.Set("Range", rng)
		}
		return audioProxyClient.Do(upReq)
	}
	resp, err := doReq(r.Method, r.Header.Get("Range"))
	if err == nil && r.Method == http.MethodHead && (resp.StatusCode == http.StatusForbidden || resp.StatusCode == http.StatusMethodNotAllowed || resp.StatusCode == http.StatusNotImplemented) {
		resp.Body.Close()
		resp, err = doReq(http.MethodGet, "bytes=0-0")
		if err == nil && resp.StatusCode == http.StatusPartialContent {
			resp.StatusCode = http.StatusOK
			cr := resp.Header.Get("Content-Range")
			resp.Header.Del("Content-Range")
			if _, total, ok := strings.Cut(cr, "/"); ok && total != "" && total != "*" {
				resp.Header.Set("Content-Length", total)
			} else {
				resp.Header.Del("Content-Length")
			}
		}
	}
	if err != nil {
		if errors.Is(err, netx.ErrRestrictedURL) {
			return nil, http.StatusForbidden, err.Error()
		}
		return nil, http.StatusBadGateway, "上游音频流请求失败: " + err.Error()
	}
	if resp.StatusCode >= 400 || !netx.IsAllowedMediaContentType(resp.Header.Get("Content-Type")) {
		code := resp.StatusCode
		resp.Body.Close()
		return nil, http.StatusBadGateway, fmt.Sprintf("上游音频流不可用(状态码 %d)", code)
	}
	return resp, 0, ""
}

func (s *Handler) proxyAudioStream(w http.ResponseWriter, r *http.Request, targetURL, src, rid, quality, title, artist string, fresh bool) {
	resp, status, errMsg := s.openProxyStream(r, targetURL, src)
	if resp == nil && !fresh && status == http.StatusBadGateway {
		if refreshed, err := s.resolveURL(r, src, rid, quality, title, artist, true); err == nil && refreshed != "" && refreshed != targetURL {
			targetURL = refreshed
			resp, status, errMsg = s.openProxyStream(r, targetURL, src)
		}
	}
	if resp == nil {
		writeJSONError(w, status, errMsg)
		return
	}
	defer resp.Body.Close()
	w.Header().Set("Cache-Control", "private, max-age=300")
	netx.CopyMediaResponse(w, resp, targetURL, r.Method == http.MethodHead)
}

func (s *Handler) resolveURL(r *http.Request, src, rid, quality, hintTitle, hintArtist string, fresh bool) (string, error) {
	if fresh {
		return s.svc.URLFresh(r.Context(), src, rid, quality, hintTitle, hintArtist)
	}
	return s.svc.URL(r.Context(), src, rid, quality, hintTitle, hintArtist)
}
