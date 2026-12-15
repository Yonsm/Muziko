package service

import (
	"bytes"
	"cmp"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net/url"
	"os"
	"path"
	"path/filepath"
	"slices"
	"strings"
	"time"

	"muziko/config"
	"muziko/internal/update"
	"muziko/library"
	"muziko/source"
)

// ErrForbidden 表示当前子用户无权执行该操作。
var ErrForbidden = errors.New("仅主用户支持此操作")

// PluginEndpoint 描述可选插件暴露的单条 HTTP 契约接口（供前端设置页动态渲染）。
type PluginEndpoint struct {
	Name   string `json:"name"`
	NameEn string `json:"nameEn"`
	Path   string `json:"path"`
	Method string `json:"method,omitempty"`
}

// PluginSection 描述可选插件在设置页中独立的接口区块。
type PluginSection struct {
	Title     string           `json:"title"`
	TitleEn   string           `json:"titleEn"`
	Endpoints []PluginEndpoint `json:"endpoints"`
}

// InvokeOptions 控制 Service.Invoke 在本机 FFI 与远程 HTTP 两种传输下的差异行为。
type InvokeOptions struct {
	StartedAt      time.Time
	TransferOrigin string
	DataFile       string
	ExtraSources   []string
	PluginSections []PluginSection
	ReadOnly       bool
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

// IsWriteOp 报告 RPC 操作是否具备服务端写入副作用（HTTP 层要求 POST，远程转发亦强制 POST）。
func IsWriteOp(op string) bool {
	switch op {
	case "vip_save", "vip_delete", "vip_qr_start", "vip_qr_poll", "download", "rescan", "library_delete", "userdata_put", "playlist_export", "sources", "transfer_import", "transfer_start":
		return true
	default:
		return false
	}
}

// Invoke 统一分发客户端操作（本机 FFI、Web 与远程 /rpc/{op} 共用），并对底层网络错误做统一双语归类。
func (s *Service) Invoke(ctx context.Context, op string, raw []byte, opts InvokeOptions) ([]byte, error) {
	out, err := s.invokeDispatch(ctx, op, raw, opts)
	if err != nil {
		return nil, FormatUserError(err, invokeLang(raw))
	}
	return out, nil
}

func (s *Service) invokeDispatch(ctx context.Context, op string, raw []byte, opts InvokeOptions) ([]byte, error) {
	if opts.RemoteMedia != nil && strings.HasPrefix(op, "store_") {
		return nil, fmt.Errorf("远程模式不支持 %s", op)
	}
	if opts.ReadOnly {
		switch op {
		case "playlist_export", "playlist_export_status", "sources", "vip_save", "vip_delete", "vip_qr_start", "vip_qr_poll", "download", "download_check", "rescan", "library_delete":
			return nil, ErrForbidden
		}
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
		h := s.Health(a.Lang)
		if len(opts.ExtraSources) > 0 {
			h.Sources = append(h.Sources, opts.ExtraSources...)
		}
		resp := map[string]any{
			"health": h,
			"root":   root,
		}
		if opts.ReadOnly {
			resp["readOnly"] = true
		}
		if len(opts.PluginSections) > 0 {
			resp["plugins"] = opts.PluginSections
		}
		return json.Marshal(resp)

	case "about":
		a, _ := decodeInvokeArgs[struct {
			Lang string `json:"lang"`
			Fav  *int   `json:"fav"`
			Pl   *int   `json:"pl"`
			Hist *int   `json:"hist"`
		}](raw)
		return json.Marshal(map[string]any{"rows": s.AboutRows(opts.StartedAt, a.Lang, a.Fav, a.Pl, a.Hist)})

	case "check_update":
		a, err := decodeInvokeArgs[struct {
			Platform      string          `json:"platform"`
			Arch          string          `json:"arch"`
			PackageType   string          `json:"packageType"`
			ClientVersion string          `json:"clientVersion"`
			Force         update.FlexBool `json:"force"`
		}](raw)
		if err != nil {
			return nil, err
		}
		res, err := s.CheckUpdate(ctx, update.Request{
			Platform:      a.Platform,
			Arch:          a.Arch,
			PackageType:   a.PackageType,
			ClientVersion: a.ClientVersion,
			Force:         bool(a.Force),
		})
		if err != nil {
			return nil, err
		}
		return json.Marshal(res)

	case "search":
		a, err := decodeInvokeArgs[struct {
			Source, Q, Lang string
			Limit, Offset   int
		}](raw)
		if err != nil {
			return nil, err
		}
		tracks, errs, incomplete, hasMore := s.SearchPage(ctx, a.Source, a.Q, a.Limit, a.Offset)
		lang := NormalizeLang(a.Lang)
		normErrs := make(map[string]string, len(errs))
		firstErrKey, firstErrMsg := "", ""
		for k, v := range errs {
			if v == nil {
				continue
			}
			msg := FormatUserError(v, lang).Error()
			normErrs[k] = msg
			if msg != "" && (firstErrMsg == "" || k < firstErrKey) {
				firstErrKey, firstErrMsg = k, msg
			}
		}
		if incomplete == nil {
			incomplete = []string{}
		}
		resp := map[string]any{"tracks": tracks, "errors": normErrs, "incomplete": incomplete, "hasMore": hasMore}
		if len(tracks) == 0 && firstErrMsg != "" {
			resp["error"] = firstErrMsg
		}
		return json.Marshal(resp)

	case "url":
		a, err := decodeInvokeArgs[struct {
			PlayRequest
			ProxyHeaders bool         `json:"proxyHeaders"`
			Next         *PlayRequest `json:"next,omitempty"`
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
		if a.Next != nil {
			s.SchedulePrefetch(*a.Next)
		} else {
			s.StopPrefetch()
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
			Lang   string
			First  bool
			Limit  int
		}](raw)
		boards, firstBoard, tracks, hasMore, firstErr := s.BoardsWithFirst(ctx, a.Source, a.First, a.Limit, a.Lang)
		resp := map[string]any{"boards": boards}
		if firstBoard != nil {
			resp["board"] = *firstBoard
			if firstErr == nil {
				resp["tracks"] = tracks
				resp["hasMore"] = hasMore
			}
		}
		if firstErr != nil {
			resp["firstError"] = FormatUserError(firstErr, NormalizeLang(a.Lang)).Error()
		}
		return json.Marshal(resp)

	case "board":
		a, err := decodeInvokeArgs[struct {
			ID, Q, Lang   string
			Limit, Offset int
		}](raw)
		if err != nil {
			return nil, err
		}
		if s.Providers != nil && a.ID != "" {
			if b, ok := s.Providers.FindBoard(a.ID, a.Lang); ok && b.Kind == "playlists" {
				list, hasMore, err := s.Playlists(ctx, b.Source, a.Q, false, a.Limit, a.Offset)
				if err != nil {
					return nil, err
				}
				return json.Marshal(map[string]any{"board": b, "tracks": playlistsAsTracks(list, a.Lang), "hasMore": hasMore})
			}
		}
		info, tracks, err := s.BoardTracks(ctx, a.ID, a.Limit, a.Offset, a.Lang)
		if err != nil {
			return nil, err
		}
		return json.Marshal(map[string]any{"board": info, "tracks": tracks, "hasMore": s.BoardHasMore(info, len(tracks), a.Limit)})

	case "playlists":
		a, err := decodeInvokeArgs[struct {
			Source, Q, Lang string
			Mine, Refresh   bool
			Limit, Offset   int
		}](raw)
		if err != nil {
			return nil, err
		}
		if a.Mine && opts.ReadOnly {
			return nil, ErrForbidden
		}
		if a.Refresh && a.Mine && s.Cache != nil {
			s.Cache.DeletePrefix("pl:mine:" + a.Source + ":")
		}
		list, hasMore, err := s.Playlists(ctx, a.Source, a.Q, a.Mine, a.Limit, a.Offset)
		if err != nil {
			return nil, err
		}
		return json.Marshal(map[string]any{"tracks": playlistsAsTracks(list, a.Lang), "hasMore": hasMore})

	case "playlist":
		a, err := decodeInvokeArgs[struct {
			Source, ID, Input, Lang string
			Limit, Offset           int
		}](raw)
		if err != nil {
			return nil, err
		}
		src, id := strings.TrimSpace(a.Source), strings.TrimSpace(a.ID)
		if strings.TrimSpace(a.Input) != "" {
			src, id, err = s.ResolvePlaylistInput(ctx, a.Input)
			if err != nil {
				return nil, err
			}
		}
		if src == "_libdir" && id != "" {
			dir := strings.Trim(id, "/")
			if dir == "*" {
				dir = ""
			}
			localTracks, _, _, _, _, _ := s.LocalPage(0, 0, "", dir, false)
			items := makeInvokeLocalTracks(localTracks)
			name := path.Base(id)
			if id == "*" {
				name = trLang(a.Lang, "全部", "All")
			}
			pl := source.PlaylistSummary{ID: id, Source: "_libdir", Name: name, Count: len(items)}.AsTrack(a.Lang)
			return json.Marshal(map[string]any{"playlist": pl, "tracks": items, "total": len(items), "hasMore": false})
		}
		var (
			pl      source.PlaylistSummary
			tracks  []source.Track
			total   int
			hasMore bool
		)
		if a.Offset == 0 && a.Limit > 100 {
			pl, tracks, total, hasMore, err = s.PlaylistDetailAll(ctx, src, id, a.Limit)
		} else {
			pl, tracks, total, hasMore, err = s.PlaylistDetail(ctx, src, id, a.Limit, a.Offset)
		}
		if err != nil {
			return nil, err
		}
		return json.Marshal(map[string]any{"playlist": pl.AsTrack(a.Lang), "tracks": tracks, "total": total, "hasMore": hasMore})

	case "playlist_export_status":
		a, err := decodeInvokeArgs[struct {
			Source string `json:"source"`
			Lang   string `json:"lang"`
		}](raw)
		if err != nil {
			return nil, err
		}
		return json.Marshal(s.ExportProgress(a.Source, a.Lang))

	case "playlist_export":
		a, err := decodeInvokeArgs[struct {
			Source     string                    `json:"source"`
			Name       string                    `json:"name"`
			Dir        string                    `json:"dir"`
			FromSource string                    `json:"fromSource"`
			FromID     string                    `json:"fromId"`
			Lang       string                    `json:"lang"`
			Tracks     []source.ExportTrackInput `json:"tracks"`
		}](raw)
		if err != nil {
			return nil, err
		}
		var res source.ExportPlaylistResult
		if strings.TrimSpace(a.Dir) != "" {
			res, err = s.ExportLibraryDir(ctx, a.Source, a.Dir, a.Lang)
		} else if strings.TrimSpace(a.FromSource) != "" && strings.TrimSpace(a.FromID) != "" {
			res, err = s.ExportOnlinePlaylist(ctx, a.Source, a.FromSource, a.FromID, a.Name, a.Lang)
		} else {
			res, err = s.ExportPlaylist(ctx, a.Source, a.Name, a.Tracks, a.Lang)
		}
		if err != nil {
			return nil, err
		}
		return json.Marshal(res)

	case "library":
		a, err := decodeInvokeArgs[struct {
			Q, Dir, Lang  string
			Offset, Limit int
			Dirs          bool
		}](raw)
		if err != nil {
			return nil, err
		}
		cleanDir := strings.Trim(a.Dir, "/")
		wantSub := a.Q == "" && cleanDir != "" && cleanDir != "."
		qOff, qLim := a.Offset, a.Limit
		if wantSub {
			qOff, qLim = 0, 0
		}
		tracks, total, updated, scanning, allDirs, dirCounts := s.Local(qOff, qLim, strings.ToLower(a.Q), cleanDir, a.Dirs || wantSub)
		if total == 0 && a.Q != "" && a.Offset == 0 {
			if payload, ok := probeTransferText(a.Q); ok {
				res, err := s.ImportTransfer(ctx, "", payload, opts.DataFile, a.Lang, opts.ReadOnly, opts.RemoteMedia != nil)
				if err != nil {
					return nil, err
				}
				return json.Marshal(map[string]any{"transfer": res})
			}
		}
		var items []invokeLocalTrack
		if wantSub {
			prefix := cleanDir + "/"
			var subItems []invokeLocalTrack
			for _, d := range allDirs {
				if strings.HasPrefix(d, prefix) && !strings.Contains(d[len(prefix):], "/") {
					pl := source.PlaylistSummary{ID: d, Source: "_libdir", Name: path.Base(d), Count: dirCounts[d]}.AsTrack(a.Lang)
					subItems = append(subItems, invokeLocalTrack{
						Track:  library.Track{Key: "pl:_libdir:" + d, Title: pl.Title, Artist: pl.Artist},
						Kind:   "playlist",
						Source: "_libdir",
						RID:    d,
					})
				}
			}
			var combined []invokeLocalTrack
			if len(subItems) > 0 {
				var direct []library.Track
				for _, t := range tracks {
					if path.Dir(t.File) == cleanDir {
						direct = append(direct, t)
					}
				}
				combined = append(subItems, makeInvokeLocalTracks(direct)...)
			} else {
				combined = makeInvokeLocalTracks(tracks)
			}
			total = len(combined)
			start := min(max(0, a.Offset), total)
			end := total
			if a.Limit > 0 && a.Limit < end-start {
				end = start + a.Limit
			}
			items = combined[start:end]
		} else {
			items = makeInvokeLocalTracks(tracks)
		}
		var topDirs []string
		var outCounts map[string]int
		if a.Dirs {
			topDirs = make([]string, 0, len(allDirs)+1)
			var builtinDirs []string
			outCounts = make(map[string]int, len(allDirs)+2)
			if c, ok := dirCounts[""]; ok {
				outCounts[""] = c
			}
			if c := dirCounts["."]; c > 0 {
				outCounts["."] = c
			}
			for _, d := range allDirs {
				if !strings.Contains(d, "/") {
					switch strings.ToLower(d) {
					case "歌单", "榜单", "播客", "playlists", "charts", "podcasts":
						builtinDirs = append(builtinDirs, d)
					default:
						topDirs = append(topDirs, d)
					}
					outCounts[d] = dirCounts[d]
				}
			}
			if outCounts["."] > 0 && len(topDirs)+len(builtinDirs) > 0 {
				topDirs = append(topDirs, ".")
			}
			topDirs = append(topDirs, builtinDirs...)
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
			"dirs":      topDirs,
			"dirCounts": outCounts,
			"root":      root,
		})

	case "sources":
		a, err := decodeInvokeArgs[source.ManageRequest](raw)
		if err != nil { return nil, err }
		res, err := s.ManageSources(ctx, a)
		if err != nil { return nil, err }
		return json.Marshal(res)

	case "vip":
		var active []string
		if s.Providers != nil {
			active = s.Providers.VIPCapabilities()
		}
		if !opts.ReadOnly {
			pCtx, cancel := context.WithTimeout(ctx, 2500*time.Millisecond)
			s.VerifyVIPs(pCtx, 10*time.Minute)
			cancel()
		}
		vips := s.VIPList()
		if opts.ReadOnly {
			for i := range vips {
				vips[i].Cookie = ""
			}
		}
		return json.Marshal(map[string]any{"vips": vips, "active": active})

	case "vip_save":
		a, err := decodeInvokeArgs[struct{ Platform, Cookie, Nickname string }](raw)
		if err != nil {
			return nil, err
		}
		if _, err := s.SaveVIP(ctx, a.Platform, a.Cookie, a.Nickname); err != nil {
			return nil, err
		}
		return json.Marshal(map[string]any{"vip": s.VIPStatusOf(a.Platform), "vips": s.VIPList()})

	case "vip_delete":
		a, err := decodeInvokeArgs[struct{ Platform string }](raw)
		if err != nil {
			return nil, err
		}
		if err := s.DeleteVIP(a.Platform); err != nil {
			return nil, err
		}
		return json.Marshal(map[string]any{"vips": s.VIPList()})

	case "vip_qr_start":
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
		a, err := decodeInvokeArgs[DownloadRequest](raw)
		if err != nil {
			return nil, err
		}
		res, err := s.Download(ctx, a)
		if err != nil {
			return nil, err
		}
		return json.Marshal(res)

	case "download_check":
		a, err := decodeInvokeArgs[struct {
			Items []DownloadRequest `json:"items"`
		}](raw)
		if err != nil {
			return nil, err
		}
		if len(a.Items) > 500 {
			a.Items = a.Items[:500]
		}
		return json.Marshal(map[string]any{"exists": s.CheckDownloaded(a.Items)})

	case "rescan":
		a, _ := decodeInvokeArgs[struct {
			Sync bool `json:"sync"`
		}](raw)
		if a.Sync && s.Library != nil {
			count, err := s.Library.ScanContext(ctx)
			if err != nil {
				return nil, err
			}
			return json.Marshal(map[string]any{"status": "ok", "started": true, "scanning": false, "libraryCount": count})
		}
		started := s.Rescan()
		var count int
		var scanning bool
		if s.Library != nil {
			count, scanning, _ = s.Library.Status()
		}
		status := "ok"
		if scanning {
			status = "scanning"
		}
		return json.Marshal(map[string]any{"status": status, "started": started, "scanning": scanning, "libraryCount": count})

	case "library_delete":
		a, err := decodeInvokeArgs[struct{ File string }](raw)
		if err != nil {
			return nil, err
		}
		if err := s.DeleteLocalTrack(a.File); err != nil {
			return nil, err
		}
		return json.Marshal(map[string]bool{"ok": true})

	case "userdata_get":
		if opts.DataFile == "" {
			return json.Marshal(map[string]any{"empty": true, "data": map[string]any{}})
		}
		b, err := os.ReadFile(opts.DataFile)
		if errors.Is(err, os.ErrNotExist) || len(bytes.TrimSpace(b)) == 0 {
			return json.Marshal(map[string]any{"empty": true, "data": map[string]any{}})
		}
		if err != nil {
			return nil, err
		}
		return json.Marshal(map[string]any{"empty": false, "data": json.RawMessage(bytes.TrimSpace(b))})

	case "userdata_put":
		if opts.DataFile == "" {
			return nil, ErrInvalidInput
		}
		trimmed := bytes.TrimSpace(raw)
		if len(trimmed) == 0 || trimmed[0] != '{' || !json.Valid(trimmed) {
			return nil, ErrInvalidInput
		}
		if err := config.WriteFileAtomic(opts.DataFile, trimmed, 0o600); err != nil {
			return nil, err
		}
		return json.Marshal(map[string]bool{"ok": true})

	case "radios":
		a, _ := decodeInvokeArgs[struct {
			Lang string `json:"lang"`
		}](raw)
		list := s.Stations(a.Lang)
		if list == nil {
			list = []source.Station{}
		}
		return json.Marshal(map[string]any{"list": list})

	case "podcasts":
		a, _ := decodeInvokeArgs[struct {
			Lang string `json:"lang"`
		}](raw)
		list := s.Feeds(a.Lang)
		if list == nil {
			list = []source.Feed{}
		}
		return json.Marshal(map[string]any{"list": list})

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
		return json.Marshal(map[string]any{"list": stations, "boards": localizeFeedBoards(boards, a.Lang), "countries": countries, "country": a.Country})

	case "podcasts_boards":
		a, err := decodeInvokeArgs[struct {
			Genre, Country, Lang string
			Limit                int
		}](raw)
		if err != nil {
			return nil, err
		}
		feeds, boards, err := s.PodcastBoards(ctx, a.Country, a.Genre, a.Limit)
		if err != nil {
			return nil, err
		}
		return json.Marshal(map[string]any{"list": feeds, "boards": localizeFeedBoards(boards, a.Lang), "country": a.Country})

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
			Input, Country string
			Limit          int
		}](raw)
		if err != nil {
			return nil, err
		}
		res, err := s.ResolveRadioInput(ctx, a.Input, a.Country, a.Limit)
		if err != nil {
			return nil, err
		}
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
		a, err := decodeInvokeArgs[struct{ JSON string }](raw)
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

	case "transfer_export":
		a, err := decodeInvokeArgs[struct {
			Kind string `json:"kind"`
			Raw  string `json:"raw"`
			Lang string `json:"lang"`
		}](raw)
		if err != nil {
			return nil, err
		}
		res, err := s.ExportTransfer(ctx, a.Kind, a.Raw, opts.DataFile, a.Lang, opts.ReadOnly)
		if err != nil {
			return nil, err
		}
		return json.Marshal(res)

	case "transfer_import":
		a, err := decodeInvokeArgs[struct {
			Kind      string `json:"kind"`
			Text      string `json:"text"`
			Lang      string `json:"lang"`
			ParseOnly bool   `json:"parseOnly"`
			Probe     bool   `json:"probe"`
		}](raw)
		if err != nil {
			return nil, err
		}
		if a.Probe {
			payload, ok := probeTransferText(a.Text)
			if !ok {
				return json.Marshal(map[string]any{"ignored": true})
			}
			a.Text = payload
		}
		res, err := s.ImportTransfer(ctx, a.Kind, a.Text, opts.DataFile, a.Lang, opts.ReadOnly, a.ParseOnly)
		if err != nil {
			return nil, err
		}
		return json.Marshal(res)

	case "transfer_start":
		a, err := decodeInvokeArgs[struct {
			Kind string `json:"kind"`
			Lang string `json:"lang"`
		}](raw)
		if err != nil {
			return nil, err
		}
		res, err := s.StartTransfer(a.Kind, opts.TransferOrigin, opts.DataFile, a.Lang, opts.ReadOnly)
		if err != nil {
			return nil, err
		}
		return json.Marshal(res)

	case "transfer_poll":
		a, err := decodeInvokeArgs[struct {
			ID string `json:"id"`
		}](raw)
		if err != nil {
			return nil, err
		}
		res, err := s.PollTransfer(a.ID, opts.ReadOnly)
		if err != nil {
			return nil, err
		}
		return json.Marshal(res)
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
	raw = strings.TrimPrefix(raw, "/lib/")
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

type invokeLocalTrack struct {
	library.Track
	Kind   string `json:"kind,omitempty"`
	Source string `json:"source,omitempty"`
	RID    string `json:"rid,omitempty"`
	Pic    string `json:"pic,omitempty"`
	PicAt  int64  `json:"-"`
}

func makeInvokeLocalTracks(tracks []library.Track) []invokeLocalTrack {
	items := make([]invokeLocalTrack, len(tracks))
	now := time.Now().Unix()
	for i, t := range tracks {
		items[i].Track = t
		if t.HasCover {
			items[i].Pic = "/pic?file=" + url.QueryEscape(t.File)
		} else {
			items[i].Pic = t.CachedPic(now)
		}
	}
	return items
}

func probeTransferText(text string) (string, bool) {
	t := strings.TrimSpace(text)
	if source.LooksLikeSources(t) || strings.HasPrefix(strings.ToLower(t), "muziko://") {
		return text, true
	}
	if raw, err := source.DecodeCompressedSources(text); err == nil {
		return string(raw), true
	}
	return "", false
}

func playlistsAsTracks(list []source.PlaylistSummary, lang string) []source.Track {
	items := make([]source.Track, len(list))
	for i, p := range list {
		items[i] = p.AsTrack(lang)
	}
	return items
}

func localizeFeedBoards(boards []source.FeedBoard, lang string) []source.FeedBoard {
	out := slices.Clone(boards)
	all := trLang(lang, "全部", "All")
	for i := range out {
		if out[i].ID == "" && out[i].Name == "" {
			out[i].Name = all
		}
	}
	return out
}
