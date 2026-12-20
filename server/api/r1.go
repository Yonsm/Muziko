//go:build !no_r1

package api

import (
	"cmp"
	"context"
	"fmt"
	"math/rand/v2"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"sync"
	"time"

	"muziko/library"
	"muziko/netx"
	"muziko/service"
	"muziko/source"
)

func init() {
	registerRoutePlugin("r1", func(s *Handler) {
		s.mux.HandleFunc("GET /index.json", s.handleIndexJSON)
		s.mux.HandleFunc("GET /online.json", s.handleOnlineJSON)
		s.mux.HandleFunc("GET /api/lyric", s.handleR1Lyric)
		if s.svc.Providers != nil {
			s.mux.HandleFunc("GET /r/ping", s.handleRPing)
			s.mux.HandleFunc("GET /r/", s.handleR1Redirect)
			s.mux.HandleFunc("GET /api/search", s.handleR1Search)
			s.mux.HandleFunc("GET /api/url", s.handleR1URL)
		}
	}, func(s *Handler) service.PluginSection {
		eps := []service.PluginEndpoint{
			{Name: "曲库电台索引", NameEn: "Library Index", Path: "/index.json"},
			{Name: "在线随机曲池", NameEn: "Online Random", Path: "/online.json"},
		}
		if s.svc.Providers != nil {
			eps = append(eps,
				service.PluginEndpoint{Name: "惰性播放探针", NameEn: "Stream Probe", Path: "/r/ping"},
				service.PluginEndpoint{Name: "在线聚合搜歌", NameEn: "Online Search", Path: "/api/search?q=%E6%99%B4%E5%A4%A9&limit=10"},
				service.PluginEndpoint{Name: "在线歌词查询", NameEn: "Online Lyrics", Path: "/api/lyric?q=%E6%99%B4%E5%A4%A9"},
				service.PluginEndpoint{Name: "在线直链解析", NameEn: "Resolve Track", Path: "/api/url?source={src}&rid={rid}"},
				service.PluginEndpoint{Name: "惰性播放代理", NameEn: "Stream Proxy", Path: "/r/{src}/{rid}"},
			)
		} else {
			eps = append(eps, service.PluginEndpoint{Name: "在线歌词查询", NameEn: "Online Lyrics", Path: "/api/lyric?q=%E6%99%B4%E5%A4%A9"})
		}
		return service.PluginSection{Title: "斐讯音箱", TitleEn: "Phicomm R1", Endpoints: eps}
	})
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

type indexRadioItem struct {
	Key  string `json:"key"`
	Src  string `json:"src"`
	Name string `json:"name"`
	URL  string `json:"url"`
}

type indexResponse struct {
	Base        string           `json:"base"`
	Source      string           `json:"source"`
	UpdatedAt   string           `json:"updatedAt"`
	OnlineFrom  int              `json:"onlineFrom"`
	LocalCount  int              `json:"localCount"`
	OnlineCount int              `json:"onlineCount"`
	RadioCount  int              `json:"radioCount"`
	Off         bool             `json:"off,omitempty"`
	Tracks      []indexTrackItem `json:"tracks"`
	Radios      []indexRadioItem `json:"radios"`
}

type r1SearchItem struct {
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

func allowGetOrHead(w http.ResponseWriter, r *http.Request) bool {
	if r.Method == http.MethodHead {
		w.Header().Set("Content-Type", "application/json; charset=utf-8")
		w.WriteHeader(http.StatusOK)
		return false
	}
	return true
}

// handleRPing 供 R1 客户端探测服务端是否支持 /r/<source>/<rid> 惰性播放地址。
func (s *Handler) handleRPing(w http.ResponseWriter, r *http.Request) {
	if !allowGetOrHead(w, r) {
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"ok": true, "lazy": true, "v": 1})
}

// handleR1Redirect 默认走同源音频流代理：R1（Android 5.1）播放器不消费 302 + text/html 中转页，
// 隐式代理保持 fresh=false，首段复用直链缓存并保留 proxyAudioStream 的 502 重解析兜底。
func (s *Handler) handleR1Redirect(w http.ResponseWriter, r *http.Request) {
	s.handleNetOnline(w, r, strings.TrimPrefix(r.URL.Path, "/r/"), true)
}

func (s *Handler) handleR1Search(w http.ResponseWriter, r *http.Request) {
	q := cmp.Or(r.URL.Query().Get("q"), r.URL.Query().Get("k"))
	if q == "" {
		writeJSONError(w, http.StatusBadRequest, "缺少搜索关键词参数 q")
		return
	}
	src := r.URL.Query().Get("source")
	if strings.EqualFold(src, "all") {
		src = ""
	}
	limit := 20
	if rawLimit := cmp.Or(r.URL.Query().Get("limit"), r.URL.Query().Get("n")); rawLimit != "" {
		if n, err := strconv.Atoi(rawLimit); err == nil && n > 0 {
			limit = n
		}
	}
	tracks, errs, incomplete := s.svc.Search(r.Context(), src, q, limit)
	list := make([]r1SearchItem, 0, len(tracks))
	for _, t := range tracks {
		list = append(list, r1SearchItem{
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

func (s *Handler) handleR1URL(w http.ResponseWriter, r *http.Request) {
	src := r.URL.Query().Get("source")
	rid := r.URL.Query().Get("rid")
	quality := cmp.Or(r.URL.Query().Get("quality"), r.URL.Query().Get("q"))
	title := r.URL.Query().Get("title")
	artist := r.URL.Query().Get("artist")
	if src == "" || rid == "" {
		writeJSONError(w, http.StatusBadRequest, "缺少 source 或 rid 参数")
		return
	}
	directURL, err := s.resolveURL(r, src, rid, quality, title, artist, false)
	if err != nil {
		writeJSONError(w, onlineErrStatus(err), err.Error())
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"source": src, "rid": rid, "url": directURL})
}

func (s *Handler) handleR1Lyric(w http.ResponseWriter, r *http.Request) {
	src := r.URL.Query().Get("source")
	rid := r.URL.Query().Get("rid")
	q := r.URL.Query().Get("q")
	localFile := r.URL.Query().Get("file")
	if src == "" && q == "" && localFile == "" {
		writeJSONError(w, http.StatusBadRequest, "缺少 source/rid、q 或 file 参数")
		return
	}
	lines, isLocal, err := s.svc.LyricLines(r.Context(), src, rid, q, localFile)
	if err != nil || len(lines) == 0 {
		writeJSON(w, http.StatusOK, map[string]any{"source": src, "rid": rid, "lines": []service.LyricLine{}})
		return
	}
	if isLocal {
		writeJSON(w, http.StatusOK, map[string]any{"source": "library", "rid": localFile, "lines": lines})
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"source": src, "rid": rid, "lines": lines})
}

// handleOnlineJSON 返回 R1「随机播放在线音乐」所需的在线曲库池（惰性 /r/<source>/<rid> 地址）。
func (s *Handler) handleOnlineJSON(w http.ResponseWriter, r *http.Request) {
	if !allowGetOrHead(w, r) {
		return
	}
	n := 100
	if v, err := strconv.Atoi(r.URL.Query().Get("n")); err == nil {
		n = min(max(v, 1), 300)
	}

	resp := indexResponse{
		Source:    "muziko",
		UpdatedAt: time.Now().UTC().Format(time.RFC3339),
		Tracks:    []indexTrackItem{},
		Radios:    []indexRadioItem{},
	}
	boards := s.svc.Boards("")
	if s.svc.Providers == nil || len(boards) == 0 {
		resp.Off = true
		writeJSON(w, http.StatusOK, resp)
		return
	}

	baseURL := requestBaseURL(r)
	seen := make(map[string]struct{}, n)
	tracks := make([]indexTrackItem, 0, n)
	appendTracks := func(list []source.Track) {
		for _, t := range list {
			if len(tracks) >= n {
				return
			}
			if t.Source == "" || t.RID == "" || (t.VIPTag != "" && !s.svc.ResolveVIPPlayable(t)) {
				continue
			}
			key := t.Source + ":" + t.RID
			if _, dup := seen[key]; dup {
				continue
			}
			seen[key] = struct{}{}
			f := "r/" + url.PathEscape(t.Source) + "/" + url.PathEscape(t.RID)
			tracks = append(tracks, indexTrackItem{
				Src:    "online",
				Title:  t.Title,
				Artist: t.Artist,
				Album:  t.Album,
				Pic:    t.Pic,
				File:   f,
				URL:    baseURL + "/" + f + "?title=" + url.QueryEscape(t.Title) + "&artist=" + url.QueryEscape(t.Artist),
			})
		}
	}
	start := 0
	if r.URL.Query().Get("fresh") == "1" && len(boards) > 1 {
		start = rand.IntN(len(boards))
	}
	ctx, cancel := context.WithTimeout(r.Context(), 4500*time.Millisecond)
	defer cancel()
	fetchConcurrent := func(from, count int) {
		if count <= 0 {
			return
		}
		lists := make([][]source.Track, count)
		var wg sync.WaitGroup
		for i := 0; i < count; i++ {
			bid := boards[(start+from+i)%len(boards)].ID
			wg.Add(1)
			go func(idx int, id string) {
				defer wg.Done()
				if _, list, err := s.svc.BoardTracks(ctx, id, 100, 0, ""); err == nil {
					lists[idx] = list
				}
			}(i, bid)
		}
		wg.Wait()
		for _, list := range lists {
			appendTracks(list)
		}
	}
	if n <= 50 {
		firstCtx, firstCancel := context.WithTimeout(ctx, 2500*time.Millisecond)
		if _, list, err := s.svc.BoardTracks(firstCtx, boards[start].ID, 100, 0, ""); err == nil {
			appendTracks(list)
		}
		firstCancel()
		if len(tracks) < n && len(boards) > 1 {
			fetchConcurrent(1, min(len(boards)-1, 2))
		}
	} else {
		fetchConcurrent(0, min(len(boards), 2))
	}
	if len(tracks) > 1 {
		rand.Shuffle(len(tracks), func(i, j int) { tracks[i], tracks[j] = tracks[j], tracks[i] })
	}

	resp.OnlineCount = len(tracks)
	resp.Tracks = tracks
	writeJSON(w, http.StatusOK, resp)
}

// handleIndexJSON 返回严格符合 R1 兼容契约的 /index.json。
func (s *Handler) handleIndexJSON(w http.ResponseWriter, r *http.Request) {
	if !allowGetOrHead(w, r) {
		return
	}

	baseURL := requestBaseURL(r)
	var localTracks []library.Track
	updatedAt := s.startedAt
	if s.svc.Library != nil && !s.svc.LibraryDisabled() {
		localTracks = s.svc.Library.Tracks()
		updatedAt = s.svc.Library.UpdatedAt()
	}
	tracks := make([]indexTrackItem, 0, len(localTracks))
	for _, t := range localTracks {
		tracks = append(tracks, indexTrackItem{
			Src:    "local",
			Title:  t.Title,
			Artist: t.Artist,
			Album:  t.Album,
			File:   "lib/" + t.File,
			URL:    baseURL + "/lib/" + escapePathSegments(t.File),
		})
	}

	radios := []indexRadioItem{}
	if s.svc.Radios != nil {
		stations := s.svc.Radios.Stations("")
		radios = make([]indexRadioItem, 0, len(stations))
		for _, st := range stations {
			encoded := netx.EncodeStreamURL(st.URL)
			radios = append(radios, indexRadioItem{
				Key:  "radio:" + encoded,
				Src:  "radio",
				Name: st.Name,
				URL:  baseURL + "/net/" + encoded,
			})
		}
	}

	writeJSON(w, http.StatusOK, indexResponse{
		Source:     "muziko",
		UpdatedAt:  updatedAt.Format(time.RFC3339),
		OnlineFrom: len(tracks),
		LocalCount: len(tracks),
		RadioCount: len(radios),
		Tracks:     tracks,
		Radios:     radios,
	})
}
