//go:build !no_r1

package api

import (
	"context"
	"math/rand/v2"
	"net/http"
	"net/url"
	"strconv"
	"sync"
	"time"

	"muziko/library"
	"muziko/netx"
	"muziko/source"
)

func init() {
	registerRoutePlugin("r1", func(s *Handler) {
		s.mux.HandleFunc("GET /index.json", s.handleIndexJSON)
		s.mux.HandleFunc("GET /online.json", s.handleOnlineJSON)
		if s.svc.Providers != nil {
			s.mux.HandleFunc("GET /r/ping", s.handleRPing)
		}
	})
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
	boards := s.svc.Boards()
	if s.svc.Providers == nil || len(boards) == 0 {
		resp.Off = true
		writeJSON(w, http.StatusOK, resp)
		return
	}

	// 固定按 100 条/榜拉取（复用 30m 缓存，总超时 4.5s 防拖垮 R1 15s 超时），过滤未解锁 VIP 曲目。
	// n<=50 时优先查首榜（命中缓存可零延迟返回），不足或失败时再并发补拉后续 2 榜；n>50 直接并发拉 2 榜。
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
				if _, list, err := s.svc.BoardTracks(ctx, id, 100, 0); err == nil {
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
		if _, list, err := s.svc.BoardTracks(firstCtx, boards[start].ID, 100, 0); err == nil {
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
	if s.svc.Library != nil {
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
			File:   "m/" + t.File,
			URL:    baseURL + "/m/" + escapePathSegments(t.File),
		})
	}

	radios := []indexRadioItem{}
	if s.svc.Radios != nil {
		stations := s.svc.Radios.Stations()
		radios = make([]indexRadioItem, 0, len(stations))
		for _, st := range stations {
			encoded := netx.EncodeStreamURL(st.URL)
			radios = append(radios, indexRadioItem{
				Key:  "radio:" + encoded,
				Src:  "radio",
				Name: st.Name,
				URL:  baseURL + "/radio/" + encoded,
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
