package source

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"maps"
	"regexp"
	"strconv"
	"strings"
	"sync"
)

var playlistReCache sync.Map // pattern -> *regexp.Regexp

func compilePlaylistPattern(pat string) *regexp.Regexp {
	if v, ok := playlistReCache.Load(pat); ok {
		re, _ := v.(*regexp.Regexp)
		return re
	}
	re, err := regexp.Compile(pat)
	if err != nil {
		return nil
	}
	playlistReCache.Store(pat, re)
	return re
}

func (p *OnlineProvider) ensureUserID(ctx context.Context) string {
	if uid := p.UserID(); uid != "" {
		return uid
	}
	if p.HasCookie() && p.src.Ops.Profile != nil {
		if info, err := p.Profile(ctx); err == nil && info.UserID != "" {
			p.SetUserID(info.UserID)
			return info.UserID
		}
	}
	return ""
}

func (p *OnlineProvider) makePageVars(limit, offset, defLimit int) (map[string]any, int, int) {
	if limit <= 0 {
		limit = defLimit
	}
	limit, offset = min(limit, 100), max(offset, 0)
	vars := p.makeVars("")
	vars["limit"], vars["offset"] = strconv.Itoa(limit), strconv.Itoa(offset)
	vars["page"], vars["page0"] = strconv.Itoa(offset/limit+1), strconv.Itoa(offset/limit)
	return vars, limit, offset
}

func (p *OnlineProvider) resolveOK(opOK map[string]any, raw bool) map[string]any {
	if raw {
		return nil
	}
	if len(opOK) > 0 {
		return opOK
	}
	return p.src.OK
}

func mergeStringMaps(layers ...map[string]string) map[string]string {
	var out map[string]string
	for _, m := range layers {
		if len(m) == 0 {
			continue
		}
		if out == nil {
			out = make(map[string]string, len(m))
		}
		maps.Copy(out, m)
	}
	return out
}

func (p *OnlineProvider) doPlaylistReq(ctx context.Context, method, rawURL string, query map[string]string, body any, headers map[string]string, needCookie, raw bool, okSpec map[string]any, vars map[string]any, errAction string) (any, error) {
	hdrs := mergeHeaders(vars, p.rootHeaders, p.src.Headers, headers)
	data, _, err := doWithHosts(withSigner(ctx, p.src.Sign), p.cli, p.src.Hosts, method, rawURL, query, body, hdrs, p.getCookie(), needCookie, raw, vars)
	if err != nil {
		return nil, err
	}
	if !EvalOK(data, p.resolveOK(okSpec, raw)) {
		msg, code := strings.TrimSpace(EvalField("message || msg", vars, data)), strings.TrimSpace(EvalField("code", vars, data))
		detail := msg
		if code != "" {
			if detail != "" {
				detail = fmt.Sprintf("code=%s %s", code, detail)
			} else {
				detail = "code=" + code
			}
		}
		if detail != "" {
			return nil, fmt.Errorf("%s %s失败（%s）", p.src.Name, errAction, detail)
		}
		return nil, fmt.Errorf("%s %s失败", p.src.Name, errAction)
	}
	return data, nil
}

func (p *OnlineProvider) mapPlaylists(data any, listPath string, fieldMap map[string]string, vars map[string]any, limit int) []PlaylistSummary {
	items, ok := QueryPath(data, listPath).([]any)
	if !ok || len(items) == 0 {
		return []PlaylistSummary{}
	}
	out := make([]PlaylistSummary, 0, min(len(items), limit))
	seen := make(map[string]bool, len(items))
	srcID := p.src.ID()
	for _, item := range items {
		id := strings.TrimSpace(EvalField(fieldMap["id"], vars, item))
		name := strings.TrimSpace(EvalField(fieldMap["name"], vars, item))
		if id == "" || name == "" || seen[id] {
			continue
		}
		seen[id] = true
		pic := EvalField(fieldMap["pic"], vars, item)
		if !isHTTPURL(pic) {
			pic = ""
		}
		cnt, _ := strconv.Atoi(strings.TrimSpace(EvalField(fieldMap["count"], vars, item)))
		out = append(out, PlaylistSummary{
			ID: id, Source: srcID, Name: name, Pic: pic, Count: cnt,
			Creator: strings.TrimSpace(EvalField(fieldMap["creator"], vars, item)),
			Desc:    strings.TrimSpace(EvalField(fieldMap["desc"], vars, item)),
		})
		if limit > 0 && len(out) >= limit {
			break
		}
	}
	return out
}

func (p *OnlineProvider) execPlaylistList(ctx context.Context, op *OpSpec, vars map[string]any, limit int) ([]PlaylistSummary, bool, error) {
	if op == nil {
		return []PlaylistSummary{}, false, nil
	}
	p.ensureInit(ctx)
	data, err := p.doPlaylistReq(ctx, op.Method, op.URL, op.Query, op.Body, op.Headers, op.Cookie, op.Raw, op.OK, vars, "歌单列表")
	if err != nil {
		p.setLastError(err.Error())
		return nil, false, err
	}
	var baseMap map[string]string
	if p.src.Ops.Playlists != nil {
		baseMap = p.src.Ops.Playlists.Map
	}
	list := p.mapPlaylists(data, op.List, mergeStringMaps(baseMap, op.Map), vars, limit)
	p.setLastError("")
	return list, len(list) >= limit, nil
}

// Playlists 拉取歌单广场列表。
func (p *OnlineProvider) Playlists(ctx context.Context, limit, offset int) ([]PlaylistSummary, bool, error) {
	if p.src.Ops.Playlists == nil || p.src.Ops.Playlists.List == nil {
		return []PlaylistSummary{}, false, nil
	}
	vars, lim, _ := p.makePageVars(limit, offset, 30)
	return p.execPlaylistList(ctx, p.src.Ops.Playlists.List, vars, lim)
}

// SearchPlaylists 按关键词搜索在线歌单。
func (p *OnlineProvider) SearchPlaylists(ctx context.Context, q string, limit, offset int) ([]PlaylistSummary, bool, error) {
	q = strings.TrimSpace(q)
	if p.src.Ops.Playlists == nil || p.src.Ops.Playlists.Search == nil || q == "" {
		return []PlaylistSummary{}, false, nil
	}
	vars, lim, _ := p.makePageVars(limit, offset, 30)
	vars["q"] = q
	return p.execPlaylistList(ctx, p.src.Ops.Playlists.Search, vars, lim)
}

// UserPlaylists 拉取当前已登录账号的云端歌单。
func (p *OnlineProvider) UserPlaylists(ctx context.Context, limit, offset int) ([]PlaylistSummary, bool, error) {
	if p.src.Ops.Playlists == nil || p.src.Ops.Playlists.User == nil {
		return []PlaylistSummary{}, false, nil
	}
	if !p.HasCookie() {
		return nil, false, ErrVIPRequired
	}
	vars, lim, _ := p.makePageVars(limit, offset, 50)
	if uid := p.ensureUserID(ctx); uid != "" {
		vars["uid"] = uid
	}
	return p.execPlaylistList(ctx, p.src.Ops.Playlists.User, vars, lim)
}

func (p *OnlineProvider) resolveTrackMappings(fieldMap, stateMap, tiers map[string]string) (map[string]string, map[string]string, map[string]string) {
	var sMap, sState, sTiers, bMap, bState, bTiers map[string]string
	if p.src.Ops.Search != nil {
		sMap, sState, sTiers = p.src.Ops.Search.Map, p.src.Ops.Search.State, p.src.Ops.Search.Tiers
	}
	if p.src.Ops.Boards != nil {
		bMap, bState, bTiers = p.src.Ops.Boards.Map, p.src.Ops.Boards.State, p.src.Ops.Boards.Tiers
	}
	return mergeStringMaps(sMap, bMap, fieldMap), mergeStringMaps(sState, bState, stateMap), mergeStringMaps(sTiers, bTiers, tiers)
}

func summaryFromVars(srcID, id string, vars map[string]any, fallbackTotal int) PlaylistSummary {
	strVar := func(k string) string { s, _ := vars[k].(string); return strings.TrimSpace(s) }
	cnt, _ := strconv.Atoi(strVar("pl_count"))
	if cnt == 0 && fallbackTotal > 0 {
		cnt = fallbackTotal
	}
	pic := strVar("pl_pic")
	if !isHTTPURL(pic) {
		pic = ""
	}
	return PlaylistSummary{ID: id, Source: srcID, Name: strVar("pl_name"), Pic: pic, Creator: strVar("pl_creator"), Count: cnt, Desc: strVar("pl_desc")}
}

// PlaylistDetail 获取在线歌单详情与分页曲目列表，支持单步与两步（如 trackIds 切片 + 批量详情）。
func (p *OnlineProvider) PlaylistDetail(ctx context.Context, id string, limit, offset int) (PlaylistSummary, []Track, int, bool, error) {
	id = strings.TrimSpace(id)
	if p.src.Ops.Playlists == nil || p.src.Ops.Playlists.Detail == nil || id == "" {
		return PlaylistSummary{}, nil, 0, false, ErrNotFound
	}
	op := p.src.Ops.Playlists.Detail
	p.ensureInit(ctx)
	vars, lim, off := p.makePageVars(limit, offset, 50)
	vars["id"], vars["pid"] = id, id
	itemVars := maps.Clone(vars)
	delete(itemVars, "id")

	srcID := p.src.ID()
	var tracks []Track
	var total int

	if len(op.Steps) > 0 {
		for _, st := range op.Steps {
			data, err := p.doPlaylistReq(ctx, st.Method, st.URL, st.Query, st.Body, st.Headers, st.Cookie || op.Cookie, st.Raw, st.OK, vars, "歌单详情")
			if err != nil {
				return PlaylistSummary{}, nil, 0, false, err
			}
			for k, rule := range st.Save {
				if val := EvalField(rule, vars, data); val != "" {
					vars[k] = val
				}
			}
			if st.JoinIDs != "" && st.List != "" {
				items, _ := QueryPath(data, st.List).([]any)
				total = len(items)
				if st.Slice {
					if off >= len(items) {
						items = nil
					} else {
						items = items[off:min(off+lim, len(items))]
					}
				}
				parts := make([]string, 0, len(items))
				for _, it := range items {
					if val := strings.TrimSpace(EvalField(st.JoinIDs, itemVars, it)); val != "" {
						if st.JoinFormat != "" {
							val = fmt.Sprintf(st.JoinFormat, val)
						}
						parts = append(parts, val)
					}
				}
				if len(parts) == 0 {
					return summaryFromVars(srcID, id, vars, total), []Track{}, total, false, nil
				}
				vars["ids"] = strings.Join(parts, ",")
				itemVars["ids"] = vars["ids"]
				continue
			}
			if st.List != "" {
				fMap := st.Map
				if len(fMap) == 0 {
					fMap = op.Map
				}
				fieldMap, stateMap, tiers := p.resolveTrackMappings(fMap, op.State, op.Tiers)
				tracks = p.mapTracks(data, st.List, fieldMap, stateMap, tiers, itemVars, lim)
			}
		}
	} else {
		data, err := p.doPlaylistReq(ctx, op.Method, op.URL, op.Query, op.Body, op.Headers, op.Cookie, op.Raw, op.OK, vars, "歌单详情")
		if err != nil {
			return PlaylistSummary{}, nil, 0, false, err
		}
		for _, k := range []string{"pl_name", "pl_pic", "pl_creator", "pl_count", "pl_desc"} {
			if rule := op.Map[k]; rule != "" {
				if val := EvalField(rule, vars, data); val != "" {
					vars[k] = val
				}
			}
		}
		fieldMap, stateMap, tiers := p.resolveTrackMappings(op.Map, op.State, op.Tiers)
		tracks = p.mapTracks(data, op.List, fieldMap, stateMap, tiers, itemVars, lim)
	}

	summary := summaryFromVars(srcID, id, vars, total)
	if total == 0 {
		total = max(summary.Count, off+len(tracks))
	}
	hasMore := (total > off+len(tracks)) || (summary.Count == 0 && len(tracks) >= lim)
	return summary, tracks, total, hasMore, nil
}

// MatchPlaylistURL 判断 URL 是否命中当前音源声明的歌单分享正则，命中返回歌单 ID。
func (p *OnlineProvider) MatchPlaylistURL(rawURL string) (string, bool) {
	if p.src.Ops.Playlists == nil || p.src.Ops.Playlists.Resolve == nil {
		return "", false
	}
	pat := strings.TrimSpace(p.src.Ops.Playlists.Resolve.Pattern)
	if re := compilePlaylistPattern(pat); pat != "" && re != nil {
		if m := re.FindStringSubmatch(rawURL); len(m) >= 2 && strings.TrimSpace(m[1]) != "" {
			return strings.TrimSpace(m[1]), true
		}
	}
	return "", false
}

// MatchPlaylistShortHost 判断主机名是否命中当前音源声明的歌单短链域名。
func (p *OnlineProvider) MatchPlaylistShortHost(host string) bool {
	if p.src.Ops.Playlists == nil || p.src.Ops.Playlists.Resolve == nil {
		return false
	}
	host = strings.ToLower(strings.TrimSpace(host))
	for _, h := range p.src.Ops.Playlists.Resolve.ShortHosts {
		if h = strings.ToLower(strings.TrimSpace(h)); h != "" && (host == h || strings.HasSuffix(host, "."+h)) {
			return true
		}
	}
	return false
}

// ExportPlaylist 将本地歌单单向同步到当前平台（同名歌单追加，否则新建后分批写入）。
func (p *OnlineProvider) ExportPlaylist(ctx context.Context, name string, tracks []ExportTrackInput) (ExportPlaylistResult, error) {
	if !p.CanExportPlaylist() {
		return ExportPlaylistResult{}, ErrNotFound
	}
	if !p.HasCookie() {
		return ExportPlaylistResult{}, ErrVIPRequired
	}
	if name = strings.TrimSpace(name); name == "" {
		return ExportPlaylistResult{}, errors.New("歌单名称不能为空")
	}

	srcID := p.src.ID()
	matched := make([]string, len(tracks))
	var needSearch []int
	for i, tr := range tracks {
		if strings.EqualFold(strings.TrimSpace(tr.Source), srcID) && strings.TrimSpace(tr.RID) != "" {
			matched[i] = strings.TrimSpace(tr.RID)
		} else if strings.TrimSpace(tr.Title) != "" {
			needSearch = append(needSearch, i)
		}
	}
	if len(needSearch) > 0 {
		sem := make(chan struct{}, 4)
		var wg sync.WaitGroup
		for _, idx := range needSearch {
			if ctx.Err() != nil {
				break
			}
			wg.Add(1)
			sem <- struct{}{}
			go func(i int) {
				defer func() { <-sem; wg.Done() }()
				if ctx.Err() != nil {
					return
				}
				title, artist := strings.TrimSpace(tracks[i].Title), strings.TrimSpace(tracks[i].Artist)
				if list, err := p.Search(ctx, strings.TrimSpace(artist+" "+title), 8); err == nil && len(list) > 0 {
					seen := make(map[string]Track, len(list))
					for _, cand := range list {
						if cand.RID != "" {
							seen[cand.RID] = cand
						}
					}
					if ranked := rankMatchedTracks(seen, title, artist, 10, 2, 6); len(ranked) > 0 && ranked[0].score < 10 {
						matched[i] = ranked[0].track.RID
					}
				}
			}(idx)
		}
		wg.Wait()
		if ctx.Err() != nil {
			return ExportPlaylistResult{}, ctx.Err()
		}
	}

	rids := make([]string, 0, len(tracks))
	seenRID := make(map[string]bool, len(tracks))
	var skippedTitles []string
	for i, rid := range matched {
		if rid == "" {
			if t := strings.TrimSpace(tracks[i].Title); t != "" {
				skippedTitles = append(skippedTitles, t)
			}
		} else if !seenRID[rid] {
			seenRID[rid] = true
			rids = append(rids, rid)
		}
	}
	if len(rids) == 0 {
		return ExportPlaylistResult{Name: name, Skipped: len(skippedTitles), SkippedTitles: skippedTitles}, nil
	}

	var playlistID string
	var created bool
	if p.HasUserPlaylists() {
		if existing, _, err := p.UserPlaylists(ctx, 100, 0); err == nil {
			for _, pl := range existing {
				if strings.EqualFold(strings.TrimSpace(pl.Name), name) {
					playlistID = pl.ID
					break
				}
			}
		}
	}
	if playlistID != "" && p.src.Ops.Playlists.Detail != nil {
		if _, curTracks, _, _, err := p.PlaylistDetail(ctx, playlistID, 500, 0); err == nil && len(curTracks) > 0 {
			exist := make(map[string]bool, len(curTracks))
			for _, ct := range curTracks {
				if ct.RID != "" {
					exist[ct.RID] = true
				}
			}
			fresh := rids[:0]
			for _, id := range rids {
				if !exist[id] {
					fresh = append(fresh, id)
				}
			}
			if rids = fresh; len(rids) == 0 {
				return ExportPlaylistResult{PlaylistID: playlistID, Name: name, Skipped: len(skippedTitles), SkippedTitles: skippedTitles}, nil
			}
		}
	}

	p.ensureInit(ctx)
	withWriteUA := func(h map[string]string) map[string]string {
		out := make(map[string]string, len(h)+1)
		for k, v := range h {
			out[k] = v
		}
		if out["User-Agent"] == "" && p.src.Headers["User-Agent"] == "" && p.rootHeaders["User-Agent"] == "" {
			out["User-Agent"] = defaultBrowserUA
		}
		return out
	}
	createPlaylist := func() error {
		op := p.src.Ops.Playlists.Create
		vars := p.makeVars("")
		vars["name"] = name
		data, err := p.doPlaylistReq(ctx, op.Method, op.URL, op.Query, op.Body, withWriteUA(op.Headers), op.Cookie, op.Raw, op.OK, vars, "创建歌单")
		if err != nil {
			return err
		}
		if playlistID = strings.TrimSpace(EvalField(op.Pick, vars, data)); playlistID == "" {
			return fmt.Errorf("%s 创建歌单未返回歌单 ID", p.src.Name)
		}
		created = true
		return nil
	}
	if playlistID == "" {
		if err := createPlaylist(); err != nil {
			return ExportPlaylistResult{}, err
		}
	}

	addOp := p.src.Ops.Playlists.Add
	addChunk := func(chunk []string) error {
		ridsJSON, _ := json.Marshal(chunk)
		vars := p.makeVars("")
		vars["pid"], vars["rids"], vars["ridsJson"] = playlistID, strings.Join(chunk, ","), string(ridsJSON)
		_, err := p.doPlaylistReq(ctx, addOp.Method, addOp.URL, addOp.Query, addOp.Body, withWriteUA(addOp.Headers), addOp.Cookie, addOp.Raw, addOp.OK, vars, "写入歌单曲目")
		return err
	}
	for start := 0; start < len(rids); start += 50 {
		chunk := rids[start:min(start+50, len(rids))]
		if err := addChunk(chunk); err != nil {
			// 若复用同名歌单写入失败（如命中了别人创建的收藏歌单返回 403），自动回退新建自建歌单再写入
			if start == 0 && !created {
				if cerr := createPlaylist(); cerr == nil {
					if rerr := addChunk(chunk); rerr == nil {
						continue
					} else {
						err = rerr
					}
				}
			}
			return ExportPlaylistResult{}, err
		}
	}
	return ExportPlaylistResult{PlaylistID: playlistID, Name: name, Created: created, Synced: len(rids), Skipped: len(skippedTitles), SkippedTitles: skippedTitles}, nil
}
