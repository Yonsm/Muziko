package api

import (
	"cmp"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"time"

	"muziko/netx"
	"muziko/service"
	"muziko/source"
)

type searchTrackItem struct {
	Title       string `json:"title"`
	Artist      string `json:"artist"`
	Album       string `json:"album"`
	Duration    string `json:"duration"`
	Source      string `json:"source"`
	RID         string `json:"rid"`
	Pic         string `json:"pic,omitempty"`
	VIPTag      string `json:"vipTag,omitempty"`
	VIPPlayable bool   `json:"vipPlayable,omitempty"`
	URL         string `json:"url"`
}

func (s *Handler) handleSearch(w http.ResponseWriter, r *http.Request) {
	q := cmp.Or(r.URL.Query().Get("q"), r.URL.Query().Get("k"))
	if q == "" {
		writeJSONError(w, http.StatusBadRequest, "缺少搜索关键词参数 q")
		return
	}
	source := r.URL.Query().Get("source")
	if strings.EqualFold(source, "all") {
		source = ""
	}
	limit := 20
	rawLimit := cmp.Or(r.URL.Query().Get("limit"), r.URL.Query().Get("n"))
	if rawLimit != "" {
		if n, err := strconv.Atoi(rawLimit); err == nil && n > 0 {
			limit = n
		}
	}

	tracks, errs, incomplete := s.svc.Search(r.Context(), source, q, limit)
	list := s.boardTrackItems(tracks)
	if incomplete == nil {
		incomplete = []string{}
	}

	writeJSON(w, http.StatusOK, map[string]any{
		"total":             len(list),
		"list":              list,
		"errors":            errs,
		"incompleteSources": incomplete,
	})
}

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

func (s *Handler) handleURL(w http.ResponseWriter, r *http.Request) {
	source := r.URL.Query().Get("source")
	rid := r.URL.Query().Get("rid")
	quality := cmp.Or(r.URL.Query().Get("quality"), r.URL.Query().Get("q"))
	title := r.URL.Query().Get("title")
	artist := r.URL.Query().Get("artist")
	if source == "" || rid == "" {
		writeJSONError(w, http.StatusBadRequest, "缺少 source 或 rid 参数")
		return
	}

	directURL, err := s.resolveURL(r, source, rid, quality, title, artist, false)
	if err != nil {
		writeJSONError(w, onlineErrStatus(err), err.Error())
		return
	}

	writeJSON(w, http.StatusOK, map[string]any{
		"source": source,
		"rid":    rid,
		"url":    directURL,
	})
}

func (s *Handler) handleLyric(w http.ResponseWriter, r *http.Request) {
	source := r.URL.Query().Get("source")
	rid := r.URL.Query().Get("rid")
	q := r.URL.Query().Get("q")
	localFile := r.URL.Query().Get("file")
	if source == "" && q == "" && localFile == "" {
		writeJSONError(w, http.StatusBadRequest, "缺少 source/rid、q 或 file 参数")
		return
	}
	lines, isLocal, err := s.svc.LyricLines(r.Context(), source, rid, q, localFile)
	if err != nil || len(lines) == 0 {
		writeJSON(w, http.StatusOK, map[string]any{"source": source, "rid": rid, "lines": []service.LyricLine{}})
		return
	}
	if isLocal {
		writeJSON(w, http.StatusOK, map[string]any{"source": "library", "rid": localFile, "lines": lines})
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"source": source, "rid": rid, "lines": lines})
}

func (s *Handler) handlePic(w http.ResponseWriter, r *http.Request) {
	source := r.URL.Query().Get("source")
	rid := r.URL.Query().Get("rid")
	q := r.URL.Query().Get("q")
	if (source == "" || rid == "") && q == "" {
		writeJSONError(w, http.StatusBadRequest, "缺少 source/rid 或 q 参数")
		return
	}
	pic, err := s.svc.Pic(r.Context(), source, rid, q)
	if err != nil || pic == "" {
		writeJSON(w, http.StatusOK, map[string]any{"source": source, "rid": rid, "pic": ""})
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"source": source, "rid": rid, "pic": pic})
}

func (s *Handler) handleBoards(w http.ResponseWriter, r *http.Request) {
	src := r.URL.Query().Get("source")
	limit, _ := strconv.Atoi(r.URL.Query().Get("limit"))
	boards, firstBoard, tracks, hasMore := s.svc.BoardsWithFirst(r.Context(), src, r.URL.Query().Get("first") == "1", limit)
	resp := map[string]any{"total": len(boards), "list": boards}
	if firstBoard != nil {
		resp["board"] = *firstBoard
		resp["tracks"] = s.boardTrackItems(tracks)
		resp["hasMore"] = hasMore
	}
	writeJSON(w, http.StatusOK, resp)
}

// boardTrackItems 把 provider 曲目转换成对外的列表项（同源相对路径，省去重复主机前缀）。
func (s *Handler) boardTrackItems(tracks []source.Track) []searchTrackItem {
	list := make([]searchTrackItem, 0, len(tracks))
	for _, t := range tracks {
		list = append(list, searchTrackItem{
			Title:       t.Title,
			Artist:      t.Artist,
			Album:       t.Album,
			Duration:    t.Duration,
			Source:      t.Source,
			RID:         t.RID,
			Pic:         t.Pic,
			VIPTag:      t.VIPTag,
			VIPPlayable: t.VIPPlayable,
			URL:         fmt.Sprintf("/r/%s/%s", url.PathEscape(t.Source), url.PathEscape(t.RID)),
		})
	}
	return list
}

func (s *Handler) handleBoardTracks(w http.ResponseWriter, r *http.Request) {
	id := r.URL.Query().Get("id")
	limit := 30
	if rawLimit := r.URL.Query().Get("limit"); rawLimit != "" {
		if n, err := strconv.Atoi(rawLimit); err == nil && n > 0 {
			limit = min(n, 100)
		}
	}
	offset := 0
	if rawOffset := r.URL.Query().Get("offset"); rawOffset != "" {
		if n, err := strconv.Atoi(rawOffset); err == nil && n >= 0 && n <= 500 {
			offset = n
		}
	}
	board, tracks, err := s.svc.BoardTracks(r.Context(), id, limit, offset)
	if err != nil {
		writeJSONError(w, http.StatusBadGateway, err.Error())
		return
	}
	list := s.boardTrackItems(tracks)
	writeJSON(w, http.StatusOK, map[string]any{
		"board":   board,
		"total":   len(list),
		"list":    list,
		"hasMore": s.svc.BoardHasMore(board, len(list), limit),
	})
}

// handleDownload 将在线曲目取链后下载到本地曲库（仅主用户可用）。
func (s *Handler) handleDownload(w http.ResponseWriter, r *http.Request) {
	if !requireMainUser(w, r, "仅主用户支持下载曲目") {
		return
	}
	var req service.DownloadRequest
	if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, 4<<10)).Decode(&req); err != nil {
		writeJSONError(w, http.StatusBadRequest, "无效的下载请求")
		return
	}
	result, err := s.svc.Download(r.Context(), req)
	if err != nil {
		status := onlineErrStatus(err)
		switch {
		case errors.Is(err, service.ErrLibraryDisabled):
			status = http.StatusBadRequest
		case errors.Is(err, service.ErrOnlineDisabled):
			status = http.StatusNotFound
		case errors.Is(err, service.ErrDownloadConflict):
			status = http.StatusConflict
		case errors.Is(err, service.ErrDownloadBusy):
			status = http.StatusServiceUnavailable
		}
		writeJSONError(w, status, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, result)
}

func (s *Handler) handleRedirect(w http.ResponseWriter, r *http.Request) {
	rest := strings.TrimPrefix(r.URL.Path, "/r/")
	parts := strings.SplitN(rest, "/", 2)
	if len(parts) != 2 || parts[0] == "" || parts[1] == "" {
		writeJSONError(w, http.StatusBadRequest, "路径格式应为 /r/<source>/<rid>")
		return
	}
	source, rid := parts[0], parts[1]
	quality := r.URL.Query().Get("quality")
	title := r.URL.Query().Get("title")
	artist := r.URL.Query().Get("artist")

	// 显式 proxy=1 表示播放失败后的兜底重试；仅首段请求强制重解析，续传 Range 复用缓存避免触发上游限流或文件长度漂移。
	proxyMode := r.URL.Query().Get("proxy") == "1"
	rng := r.Header.Get("Range")
	fresh := (proxyMode || r.URL.Query().Get("fresh") == "1") && (rng == "" || strings.HasPrefix(rng, "bytes=0-"))
	directURL, err := s.resolveURL(r, source, rid, quality, title, artist, fresh)
	if err != nil && fresh {
		// 强制重解析失败时退回缓存直链，避免兜底路径比正常路径更脆弱。
		directURL, err = s.resolveURL(r, source, rid, quality, title, artist, false)
	}
	if err != nil {
		writeJSONError(w, onlineErrStatus(err), err.Error())
		return
	}
	// 直链一律 302，由客户端直连 CDN。取链时已统一升级 https，无需为混合内容代理；
	// 仅在客户端显式传 ?proxy=1（播放失败兜底）时才走同源流式转发。
	if proxyMode {
		s.proxyAudioStream(w, r, directURL, source, rid, quality, title, artist, fresh)
		return
	}
	w.Header().Set("Referrer-Policy", "no-referrer")
	http.Redirect(w, r, directURL, http.StatusFound)
}

var audioProxyClient = netx.SafeProxyHTTPClient(12*time.Second, 64, 0)

func (s *Handler) openProxyStream(r *http.Request, targetURL, source string) (*http.Response, int, string) {
	if u, err := url.Parse(targetURL); err != nil || netx.ValidateProxyURL(r.Context(), u) != nil {
		return nil, http.StatusForbidden, "拒绝代理受限地址"
	}
	upReq, err := http.NewRequestWithContext(r.Context(), r.Method, targetURL, nil)
	if err != nil {
		return nil, http.StatusBadGateway, "构造上游音频请求失败"
	}
	upReq.Header.Set("User-Agent", "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15")
	for k, v := range s.svc.PlaybackHeaders(source, targetURL) {
		upReq.Header.Set(k, v)
	}
	if rng := r.Header.Get("Range"); rng != "" {
		upReq.Header.Set("Range", rng)
	}
	resp, err := audioProxyClient.Do(upReq)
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

func (s *Handler) proxyAudioStream(w http.ResponseWriter, r *http.Request, targetURL, source, rid, quality, title, artist string, fresh bool) {
	resp, status, errMsg := s.openProxyStream(r, targetURL, source)
	// 中途 Range 续传复用缓存直链若遇上游失效（如直链过期 403），透明刷新直链重试一次。
	if resp == nil && !fresh && status == http.StatusBadGateway {
		if refreshed, err := s.resolveURL(r, source, rid, quality, title, artist, true); err == nil && refreshed != "" && refreshed != targetURL {
			targetURL = refreshed
			resp, status, errMsg = s.openProxyStream(r, targetURL, source)
		}
	}
	if resp == nil {
		writeJSONError(w, status, errMsg)
		return
	}
	defer resp.Body.Close()
	w.Header().Set("Content-Type", netx.NormalizeMediaContentType(resp.Header.Get("Content-Type"), targetURL))
	if cl := resp.Header.Get("Content-Length"); cl != "" {
		w.Header().Set("Content-Length", cl)
	}
	if cr := resp.Header.Get("Content-Range"); cr != "" {
		w.Header().Set("Content-Range", cr)
	}
	if ar := resp.Header.Get("Accept-Ranges"); ar != "" {
		w.Header().Set("Accept-Ranges", ar)
	} else {
		w.Header().Set("Accept-Ranges", "bytes")
	}
	w.Header().Set("Cache-Control", "private, max-age=300")
	w.WriteHeader(resp.StatusCode)
	if r.Method != http.MethodHead {
		_, _ = io.Copy(w, resp.Body)
	}
}

func (s *Handler) resolveURL(r *http.Request, source, rid, quality, hintTitle, hintArtist string, fresh bool) (string, error) {
	if fresh {
		return s.svc.URLFresh(r.Context(), source, rid, quality, hintTitle, hintArtist)
	}
	return s.svc.URL(r.Context(), source, rid, quality, hintTitle, hintArtist)
}
