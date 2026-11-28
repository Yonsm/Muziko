package service

import (
	"cmp"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"time"

	"muziko/config"
	"muziko/library"
	"muziko/source"
)

// ErrForbidden 表示当前子用户无权执行该操作。
var ErrForbidden = errors.New("仅主用户支持此操作")

// InvokeOptions 控制 Service.Invoke 在本机 FFI 与远程 HTTP 两种传输下的差异行为。
type InvokeOptions struct {
	StartedAt      time.Time
	BaseURL        string
	User           string
	TokenProtected bool
	ReadOnlyUser   bool
	WrapProxyURL   func(PlayResult) string
	RemoteMedia    func(relSlash string) PlayResult
	RemoteProxy    func(req PlayRequest, res PlayResult) string
}

func decodeInvokeArgs[T any](raw []byte) (T, error) {
	var a T
	if len(raw) == 0 {
		return a, nil
	}
	return a, json.Unmarshal(raw, &a)
}

// Invoke 统一分发客户端操作（本机 FFI 与远程 POST /api/invoke 共用）。
func (s *Service) Invoke(ctx context.Context, op string, raw []byte, opts InvokeOptions) ([]byte, error) {
	if opts.RemoteMedia != nil && strings.HasPrefix(op, "store_") {
		return nil, fmt.Errorf("远程模式不支持 %s", op)
	}
	switch op {
	case "health":
		a, _ := decodeInvokeArgs[struct {
			Lang string `json:"lang"`
		}](raw)
		root := ""
		if opts.RemoteMedia == nil && s.Library != nil {
			root = s.Library.Root()
		}
		resp := map[string]any{
			"health": s.Health(config.Version, config.BuildTime, opts.StartedAt, a.Lang),
			"root":   root,
		}
		if opts.BaseURL != "" {
			resp["baseUrl"] = opts.BaseURL
		}
		if opts.User != "" {
			resp["user"] = opts.User
		}
		if opts.TokenProtected {
			resp["tokenProtected"] = true
		}
		return json.Marshal(resp)

	case "search":
		a, err := decodeInvokeArgs[struct {
			Source, Q string
			Limit     int
		}](raw)
		if err != nil {
			return nil, err
		}
		tracks, errs, incomplete := s.Search(ctx, a.Source, a.Q, a.Limit)
		if errs == nil {
			errs = map[string]string{}
		}
		if incomplete == nil {
			incomplete = []string{}
		}
		return json.Marshal(map[string]any{"tracks": tracks, "errors": errs, "incomplete": incomplete})

	case "url":
		a, err := decodeInvokeArgs[struct {
			PlayRequest
			ProxyHeaders bool `json:"proxyHeaders"`
		}](raw)
		if err != nil {
			return nil, err
		}
		var res PlayResult
		kind := strings.ToLower(a.Kind)
		if opts.RemoteMedia != nil && kind == "library" {
			res, err = s.resolveRemoteLibraryPlay(a.PlayRequest, opts.RemoteMedia)
		} else {
			res, err = s.ResolvePlay(ctx, a.PlayRequest)
		}
		if err != nil {
			return nil, err
		}
		if a.Proxy && kind != "library" && opts.RemoteProxy != nil {
			if proxied := opts.RemoteProxy(a.PlayRequest, res); proxied != "" {
				res.URL = proxied
				res.Headers = nil
			}
		} else if opts.WrapProxyURL != nil &&
			((a.Proxy && kind != "library") || (a.ProxyHeaders && len(res.Headers) > 0)) &&
			(strings.HasPrefix(res.URL, "http://") || strings.HasPrefix(res.URL, "https://")) {
			res.URL = opts.WrapProxyURL(res)
			res.Headers = nil
		}
		return json.Marshal(res)

	case "lyric":
		a, err := decodeInvokeArgs[struct{ Source, RID, Q, File string }](raw)
		if err != nil {
			return nil, err
		}
		lines, local, err := s.LyricLines(ctx, a.Source, a.RID, a.Q, a.File)
		if err != nil {
			return nil, err
		}
		return json.Marshal(map[string]any{"lines": lines, "local": local})

	case "pic":
		a, err := decodeInvokeArgs[struct{ Source, RID, Q string }](raw)
		if err != nil {
			return nil, err
		}
		pic, err := s.Pic(ctx, a.Source, a.RID, a.Q)
		if err != nil {
			return nil, err
		}
		return json.Marshal(map[string]string{"pic": pic})

	case "boards":
		a, _ := decodeInvokeArgs[struct {
			Source string
			First  bool
			Limit  int
		}](raw)
		boards, firstBoard, tracks, hasMore := s.BoardsWithFirst(ctx, a.Source, a.First, a.Limit)
		resp := map[string]any{"boards": boards}
		if firstBoard != nil {
			resp["board"] = *firstBoard
			resp["tracks"] = tracks
			resp["hasMore"] = hasMore
		}
		return json.Marshal(resp)

	case "board":
		a, err := decodeInvokeArgs[struct {
			ID            string
			Limit, Offset int
		}](raw)
		if err != nil {
			return nil, err
		}
		info, tracks, err := s.BoardTracks(ctx, a.ID, a.Limit, a.Offset)
		if err != nil {
			return nil, err
		}
		return json.Marshal(map[string]any{"board": info, "tracks": tracks, "hasMore": s.BoardHasMore(info, len(tracks), a.Limit)})

	case "library":
		a, err := decodeInvokeArgs[struct {
			Q, Dir, Lang  string
			Offset, Limit int
			Dirs          bool
		}](raw)
		if err != nil {
			return nil, err
		}
		reloadSources := func(payload string) ([]byte, error) {
			if opts.ReadOnlyUser {
				return nil, ErrForbidden
			}
			h, err := s.ReloadSources(ctx, payload, a.Lang, opts.StartedAt)
			if err != nil {
				return nil, err
			}
			return json.Marshal(map[string]any{"health": h})
		}
		if a.Offset == 0 && source.LooksLikeSources(a.Q) {
			return reloadSources(a.Q)
		}
		tracks, total, updated, scanning, dirs, dirCounts := s.Local(a.Offset, a.Limit, strings.ToLower(a.Q), strings.Trim(a.Dir, "/"), a.Dirs)
		if a.Offset == 0 && total == 0 && a.Q != "" {
			if raw, err := source.DecodeCompressedSources(a.Q); err == nil {
				return reloadSources(string(raw))
			}
		}
		type invokeLocalTrack struct {
			library.Track
			Pic string `json:"pic,omitempty"`
		}
		items := make([]invokeLocalTrack, len(tracks))
		for i, t := range tracks {
			items[i].Track = t
			if t.HasCover {
				items[i].Pic = "/api/library/pic?file=" + url.QueryEscape(t.File)
			}
		}
		root := ""
		if opts.RemoteMedia == nil && s.Library != nil {
			root = s.Library.Root()
		}
		return json.Marshal(map[string]any{
			"tracks":    items,
			"total":     total,
			"revision":  updated.Unix(),
			"scanning":  scanning,
			"dirs":      dirs,
			"dirCounts": dirCounts,
			"root":      root,
		})

	case "vip":
		return json.Marshal(map[string]any{"vips": s.VIPList()})

	case "vip_save":
		if opts.ReadOnlyUser {
			return nil, ErrForbidden
		}
		a, err := decodeInvokeArgs[struct{ Platform, Cookie, Nickname string }](raw)
		if err != nil {
			return nil, err
		}
		if _, err := s.SaveVIP(ctx, a.Platform, a.Cookie, a.Nickname); err != nil {
			return nil, err
		}
		return json.Marshal(map[string]any{"vip": s.VIPStatusOf(a.Platform), "vips": s.VIPList()})

	case "vip_delete":
		if opts.ReadOnlyUser {
			return nil, ErrForbidden
		}
		a, err := decodeInvokeArgs[struct{ Platform string }](raw)
		if err != nil {
			return nil, err
		}
		if err := s.DeleteVIP(a.Platform); err != nil {
			return nil, err
		}
		return json.Marshal(map[string]any{"vips": s.VIPList()})

	case "vip_qr_start":
		if opts.ReadOnlyUser {
			return nil, ErrForbidden
		}
		a, err := decodeInvokeArgs[struct{ Platform string }](raw)
		if err != nil {
			return nil, err
		}
		res, err := s.StartVIPQR(ctx, a.Platform)
		if err != nil {
			return nil, err
		}
		return json.Marshal(res)

	case "vip_qr_poll":
		if opts.ReadOnlyUser {
			return nil, ErrForbidden
		}
		a, err := decodeInvokeArgs[struct{ Platform, ID string }](raw)
		if err != nil {
			return nil, err
		}
		res, err := s.PollVIPQR(ctx, a.Platform, a.ID)
		if err != nil {
			return nil, err
		}
		out := map[string]any{"status": res.Status, "message": res.Message}
		if res.Status == "ok" {
			out["vip"] = s.VIPStatusOf(a.Platform)
			out["vips"] = s.VIPList()
		}
		return json.Marshal(out)

	case "download":
		if opts.ReadOnlyUser {
			return nil, ErrForbidden
		}
		a, err := decodeInvokeArgs[DownloadRequest](raw)
		if err != nil {
			return nil, err
		}
		res, err := s.Download(ctx, a)
		if err != nil {
			return nil, err
		}
		return json.Marshal(res)

	case "rescan":
		if opts.ReadOnlyUser {
			return nil, ErrForbidden
		}
		return json.Marshal(map[string]bool{"started": s.Rescan()})

	case "library_delete":
		if opts.ReadOnlyUser {
			return nil, ErrForbidden
		}
		a, err := decodeInvokeArgs[struct{ File string }](raw)
		if err != nil {
			return nil, err
		}
		if err := s.DeleteLocalTrack(a.File); err != nil {
			return nil, err
		}
		return json.Marshal(map[string]bool{"ok": true})

	case "radios":
		a, _ := decodeInvokeArgs[struct {
			Lang string `json:"lang"`
		}](raw)
		return json.Marshal(map[string]any{"list": LocalizeRadioStations(s.Stations(), a.Lang)})

	case "podcasts":
		if s.Podcasts == nil {
			return json.Marshal(map[string]any{"list": []any{}})
		}
		return json.Marshal(map[string]any{"list": s.Feeds()})

	case "radios_boards":
		a, err := decodeInvokeArgs[struct {
			ID, Country, Lang string
			Limit             int
		}](raw)
		if err != nil {
			return nil, err
		}
		stations, boards, countries, err := s.RadioBoards(ctx, a.Country, a.ID, a.Limit)
		if err != nil {
			return nil, err
		}
		return json.Marshal(map[string]any{"list": LocalizeRadioStations(stations, a.Lang), "boards": boards, "countries": countries, "country": a.Country})

	case "podcasts_boards":
		a, err := decodeInvokeArgs[struct {
			Genre, Country string
			Limit          int
		}](raw)
		if err != nil {
			return nil, err
		}
		feeds, boards, err := s.PodcastBoards(ctx, a.Country, a.Genre, a.Limit)
		if err != nil {
			return nil, err
		}
		return json.Marshal(map[string]any{"list": feeds, "boards": boards, "country": a.Country})

	case "podcast":
		a, err := decodeInvokeArgs[struct{ ID, URL, Name string }](raw)
		if err != nil {
			return nil, err
		}
		feedID := a.ID
		if a.URL != "" && a.Name != "" {
			feedID = a.Name
		}
		feed, episodes, err := s.PodcastEpisodes(ctx, feedID, a.URL)
		if err != nil {
			return nil, err
		}
		return json.Marshal(map[string]any{"feed": feed, "episodes": episodes})

	case "podcast_resolve":
		a, err := decodeInvokeArgs[struct {
			Input, Country string
			Limit          int
		}](raw)
		if err != nil {
			return nil, err
		}
		res, err := s.ResolvePodcastInput(ctx, a.Input, a.Country, a.Limit)
		if err != nil {
			return nil, err
		}
		return json.Marshal(res)

	case "radio_resolve":
		a, err := decodeInvokeArgs[struct {
			Input, Country, Lang string
			Limit                int
		}](raw)
		if err != nil {
			return nil, err
		}
		res, err := s.ResolveRadioInput(ctx, a.Input, a.Country, a.Limit)
		if err != nil {
			return nil, err
		}
		res.List = LocalizeRadioStations(res.List, a.Lang)
		return json.Marshal(res)

	case "store_get":
		return json.Marshal(s.UserStore.Get())

	case "store_set":
		a, err := decodeInvokeArgs[map[string]any](raw)
		if err != nil {
			return nil, err
		}
		if err := s.UserStore.Set(a); err != nil {
			return nil, err
		}
		return json.Marshal(map[string]bool{"ok": true})

	case "store_mutate":
		a, err := decodeInvokeArgs[map[string]any](raw)
		if err != nil {
			return nil, err
		}
		act, _ := a["action"].(string)
		out, err := s.UserStore.Mutate(act, a)
		if err != nil {
			return nil, err
		}
		return json.Marshal(out)

	case "store_export":
		data, err := s.UserStore.Export()
		if err != nil {
			return nil, err
		}
		return json.Marshal(map[string]string{"json": data})

	case "store_import":
		a, err := decodeInvokeArgs[struct {
			JSON string `json:"json"`
		}](raw)
		if err != nil {
			return nil, err
		}
		src := cmp.Or(a.JSON, string(raw))
		out, err := s.UserStore.Import(src)
		if err != nil {
			return nil, err
		}
		return json.Marshal(out)

	case "store_flush":
		if err := s.UserStore.Flush(); err != nil {
			return nil, err
		}
		return json.Marshal(map[string]bool{"ok": true})
	}
	return nil, fmt.Errorf("unknown op: %s", op)
}

func (s *Service) resolveRemoteLibraryPlay(req PlayRequest, remoteMedia func(relSlash string) PlayResult) (PlayResult, error) {
	raw := cmp.Or(req.File, req.RID, req.URL)
	if raw == "" {
		return PlayResult{}, errors.New("缺少本地音频路径")
	}
	if strings.HasPrefix(raw, "http://") || strings.HasPrefix(raw, "https://") {
		return PlayResult{URL: raw}, nil
	}
	raw = strings.TrimPrefix(raw, "/m/")
	if idx := strings.IndexAny(raw, "?#"); idx >= 0 {
		raw = raw[:idx]
	}
	if unescaped, err := url.PathUnescape(raw); err == nil {
		raw = unescaped
	}
	absFull, relSlash, ok := s.resolveLibraryPath(raw)
	if !ok {
		return PlayResult{}, errors.New("本地音频路径无效")
	}
	info, err := os.Stat(filepath.Clean(absFull))
	if err != nil || info.IsDir() {
		return PlayResult{}, errors.New("本地音频文件不存在或不可读")
	}
	return remoteMedia(relSlash), nil
}
