package source

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"maps"
	"math/rand/v2"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"time"
)

var (
	exportSearchDelayMin   = 150 * time.Millisecond
	exportSearchDelayMax   = 300 * time.Millisecond
	exportSearchBurstEvery = 25
	exportSearchBurstPause = 1200 * time.Millisecond
	exportWriteDelayMin    = 1000 * time.Millisecond
	exportWriteDelayMax    = 1600 * time.Millisecond
	exportRetryBaseDelay   = 2500 * time.Millisecond
	exportChunkSize        = 20
)

func sleepJitter(ctx context.Context, minD, maxD time.Duration) error {
	if minD <= 0 && maxD <= 0 {
		return ctx.Err()
	}
	d := minD
	if maxD > minD {
		d += time.Duration(rand.Int64N(int64(maxD - minD)))
	}
	if d <= 0 {
		return ctx.Err()
	}
	t := time.NewTimer(d)
	defer t.Stop()
	select {
	case <-ctx.Done():
		return ctx.Err()
	case <-t.C:
		return nil
	}
}

func isRiskOrRateLimitErr(err error) bool {
	if err == nil {
		return false
	}
	s := strings.ToLower(err.Error())
	for _, kw := range []string{
		"状态码 403", "状态码 405", "状态码 412", "状态码 429", "状态码 460",
		"code=403", "code=405", "code=429", "code=460", "code=-460",
		"cheating", "频繁", "风控", "too many", "rate limit", "操作过快", "风险",
	} {
		if strings.Contains(s, kw) {
			return true
		}
	}
	return false
}

func isTransientExportErr(err error) bool {
	if err == nil {
		return false
	}
	if isRiskOrRateLimitErr(err) {
		return true
	}
	s := strings.ToLower(err.Error())
	for _, kw := range []string{
		"状态码 500", "状态码 502", "状态码 503", "状态码 504",
		"timeout", "timed out", "eof", "connection reset",
	} {
		if strings.Contains(s, kw) {
			return true
		}
	}
	return false
}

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

func (p *OnlineProvider) ensureUserProfile(ctx context.Context) (string, string) {
	uid, nick := p.UserID(), p.UserNickname()
	if uid != "" && nick != "" {
		return uid, nick
	}
	if p.HasCookie() && p.src.Ops.Profile != nil {
		if _, err := p.Profile(ctx); err == nil {
			return p.UserID(), p.UserNickname()
		}
	}
	return uid, nick
}

func (p *OnlineProvider) ensureUserID(ctx context.Context) string {
	if uid := p.UserID(); uid != "" {
		return uid
	}
	uid, _ := p.ensureUserProfile(ctx)
	return uid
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

func isAuthExpiredErr(code, msg string) bool {
	switch code {
	case "301", "-101", "401", "1000", "-1000", "20017", "20018":
		return true
	}
	low := strings.ToLower(msg)
	for _, kw := range []string{"未登录", "登录过期", "登录失效", "请登录", "token", "not login", "need login", "needlogin", "unauth"} {
		if strings.Contains(low, kw) {
			return true
		}
	}
	return false
}

func (p *OnlineProvider) doPlaylistReq(ctx context.Context, method, rawURL string, query map[string]string, body any, headers map[string]string, needCookie, raw bool, okSpec map[string]any, vars map[string]any, errAction string) (any, error) {
	cookie := p.getCookie()
	run := func(ck string) (any, error) {
		hdrs := mergeHeaders(vars, p.rootHeaders, p.src.Headers, headers)
		data, _, err := doWithHosts(withSigner(ctx, p.src.Sign), p.cli, p.src.Hosts, method, rawURL, query, body, hdrs, ck, needCookie, raw, vars)
		if err != nil {
			if needCookie && ck != "" && strings.Contains(err.Error(), "状态码 401") {
				p.RecordTokenResult(false, "登录态已失效（HTTP 401）")
				return nil, fmt.Errorf("%s 登录态已失效，请重新登录", p.src.Name)
			}
			return nil, err
		}
		if !EvalOK(data, p.resolveOK(okSpec, raw)) {
			pickRaw := func(paths ...string) string {
				for _, path := range paths {
					if v := QueryPath(data, path); v != nil {
						if s := strings.TrimSpace(valStr(v)); s != "" {
							return s
						}
					}
				}
				return ""
			}
			msg, code := pickRaw("message", "msg", "error", "errmsg"), pickRaw("code", "error_code", "errcode")
			detail := msg
			if code != "" {
				if detail != "" {
					detail = fmt.Sprintf("code=%s %s", code, detail)
				} else {
					detail = "code=" + code
				}
			}
			if needCookie && ck != "" && isAuthExpiredErr(code, msg) {
				p.RecordTokenResult(false, "登录态已失效（"+detail+"）")
				return nil, fmt.Errorf("%s 登录态已失效，请重新登录（%s）", p.src.Name, detail)
			}
			if detail != "" {
				return nil, fmt.Errorf("%s %s失败（%s）", p.src.Name, errAction, detail)
			}
			return nil, fmt.Errorf("%s %s失败", p.src.Name, errAction)
		}
		if needCookie && ck != "" {
			p.RecordTokenResult(true, "")
		}
		return data, nil
	}
	data, err := run(cookie)
	// 部分平台写接口校验 Cookie 中的客户端标识（如 os=pc），缺失时会直接返回 code=403 illegal request!；自动补齐后重试一次。
	if err != nil && needCookie && cookie != "" &&
		strings.Contains(strings.ToLower(err.Error()), "illegal request") &&
		!strings.Contains(strings.ToLower(cookie), "os=") &&
		!strings.Contains(strings.ToLower(headers["Cookie"]), "os=") {
		if d2, e2 := run(cookie + "; os=pc"); e2 == nil {
			return d2, nil
		}
	}
	return data, err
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
		if id == "" || id == "0" || name == "" || seen[id] {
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
			DirID:   strings.TrimSpace(EvalField(fieldMap["dirId"], vars, item)),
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
	var baseMap map[string]string
	if p.src.Ops.Playlists != nil {
		baseMap = p.src.Ops.Playlists.Map
	}
	if len(op.Steps) > 0 {
		out := make([]PlaylistSummary, 0, limit)
		seen := make(map[string]bool)
		var lastErr error
		okAny := false
		for _, st := range op.Steps {
			sign := st.Sign
			if sign == nil {
				sign = op.Sign
			}
			data, err := p.doPlaylistReq(withParamSign(ctx, sign), st.Method, st.URL, st.Query, st.Body, st.Headers, st.Cookie || op.Cookie, st.Raw, st.OK, vars, "歌单列表")
			if err != nil {
				lastErr = err
				continue
			}
			okAny = true
			for _, pl := range p.mapPlaylists(data, st.List, mergeStringMaps(baseMap, op.Map, st.Map), vars, limit) {
				if !seen[pl.ID] {
					seen[pl.ID] = true
					out = append(out, pl)
					if limit > 0 && len(out) >= limit {
						break
					}
				}
			}
			if limit > 0 && len(out) >= limit {
				break
			}
		}
		if !okAny && lastErr != nil {
			p.setLastError(lastErr.Error())
			return nil, false, lastErr
		}
		p.setLastError("")
		return out, len(out) >= limit, nil
	}
	data, err := p.doPlaylistReq(withParamSign(ctx, op.Sign), op.Method, op.URL, op.Query, op.Body, op.Headers, op.Cookie, op.Raw, op.OK, vars, "歌单列表")
	if err != nil {
		p.setLastError(err.Error())
		return nil, false, err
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

func (p *OnlineProvider) runDetailStep(ctx context.Context, op *OpSpec, st StepSpec, vars map[string]any) (any, error) {
	sign := st.Sign
	if sign == nil {
		sign = op.Sign
	}
	data, err := p.doPlaylistReq(withParamSign(ctx, sign), st.Method, st.URL, st.Query, st.Body, st.Headers, st.Cookie || op.Cookie, st.Raw, st.OK, vars, "歌单详情")
	if err != nil {
		return nil, err
	}
	for k, rule := range st.Save {
		if val := EvalField(rule, vars, data); val != "" {
			vars[k] = val
		}
	}
	return data, nil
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
			data, err := p.runDetailStep(ctx, op, st, vars)
			if err != nil {
				return PlaylistSummary{}, nil, 0, false, err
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
		data, err := p.doPlaylistReq(withParamSign(ctx, op.Sign), op.Method, op.URL, op.Query, op.Body, op.Headers, op.Cookie, op.Raw, op.OK, vars, "歌单详情")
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

// playlistExisting 获取目标歌单已有曲目 ID 及「歌名\x00歌手」/「歌名\x00」键用于去重。
func (p *OnlineProvider) playlistExisting(ctx context.Context, id string) (map[string]bool, error) {
	if p.src.Ops.Playlists == nil || p.src.Ops.Playlists.Detail == nil || id == "" {
		return nil, nil
	}
	exist := make(map[string]bool)
	for page := 0; page < 10; page++ {
		if page > 0 {
			if err := sleepJitter(ctx, exportSearchDelayMin, exportSearchDelayMax); err != nil {
				return nil, err
			}
		}
		var curTracks []Track
		var hasMore bool
		if err := p.retryExportOp(ctx, 1, func() error {
			var derr error
			_, curTracks, _, hasMore, derr = p.PlaylistDetail(ctx, id, 100, page*100)
			return derr
		}); err != nil {
			return nil, err
		}
		added := 0
		for _, ct := range curTracks {
			if k := strings.ToLower(ct.RID); k != "" && !exist[k] {
				exist[k] = true
				added++
			}
			if t := normStem(ct.Title); t != "" {
				exist[t+"\x00"+normCompact(ct.Artist)] = true
				exist["\x00"+t] = true
			}
		}
		if !hasMore || added == 0 {
			break
		}
	}
	return exist, nil
}

func (p *OnlineProvider) retryExportOp(ctx context.Context, maxRetries int, fn func() error) error {
	var err error
	for attempt := 0; attempt <= maxRetries; attempt++ {
		err = fn()
		if err == nil || !isTransientExportErr(err) || attempt == maxRetries {
			return err
		}
		backoff := exportRetryBaseDelay * time.Duration(1<<attempt)
		if serr := sleepJitter(ctx, backoff, backoff+backoff/2); serr != nil {
			return serr
		}
	}
	return err
}

// ExportPlaylist 将本地歌单单向同步到当前平台（串行节流、先核对去重、匹配缓存、防风控退避与熔断）。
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

	// 同源推送串行互斥，防止并发写操作叠加触发风控。
	if p.exportSem != nil {
		select {
		case p.exportSem <- struct{}{}:
			defer func() { <-p.exportSem }()
		case <-ctx.Done():
			return ExportPlaylistResult{}, ctx.Err()
		}
	}

	srcID := p.src.ID()
	setProg := func(phase string, done, total int) {
		p.setExportProgress(ExportProgress{Active: true, Source: srcID, Name: name, Phase: phase, Done: done, Total: total})
	}
	defer p.setExportProgress(ExportProgress{})

	var playlistID string
	var confirmedOwned, created bool
	extraVars := make(map[string]any)
	setProg("checking", 0, len(tracks))
	if p.HasUserPlaylists() {
		uid, nick := p.ensureUserProfile(ctx)
		var existing []PlaylistSummary
		if err := p.retryExportOp(ctx, 1, func() error {
			var uerr error
			existing, _, uerr = p.UserPlaylists(ctx, 100, 0)
			return uerr
		}); err != nil {
			return ExportPlaylistResult{}, err
		}
		var picked PlaylistSummary
		for _, pl := range existing {
			if !strings.EqualFold(strings.TrimSpace(pl.Name), name) {
				continue
			}
			if c := strings.TrimSpace(pl.Creator); c != "" && (nick != "" || uid != "") {
				if (nick != "" && strings.EqualFold(c, nick)) || (uid != "" && c == uid) {
					picked, confirmedOwned = pl, true
					break
				}
				continue
			}
			if picked.ID == "" {
				picked = pl
			}
		}
		if playlistID = picked.ID; picked.DirID != "" {
			extraVars["dirId"] = picked.DirID
		}
	}
	exist, err := p.playlistExisting(ctx, playlistID)
	if err != nil {
		return ExportPlaylistResult{}, err
	}

	matched := make([]string, len(tracks))
	type searchGroup struct {
		key     string
		title   string
		artist  string
		indices []int
	}
	var groups []*searchGroup
	groupByKey := make(map[string]*searchGroup)

	addOp := p.src.Ops.Playlists.Add
	needSID := p.src.Ops.Search != nil && p.src.Ops.Search.State["sid"] != "" && (addOp.Item != nil || addOp.Batch == 1)
	hasSID := func(rid string) bool {
		if !needSID || rid == "" {
			return true
		}
		st := p.lookupState(rid)
		return st != nil && strings.TrimSpace(fmt.Sprint(st["sid"])) != ""
	}
	for i, tr := range tracks {
		if t := normStem(tr.Title); t != "" && (exist[t+"\x00"+normCompact(tr.Artist)] || (strings.EqualFold(strings.TrimSpace(tr.Artist), name) && exist["\x00"+t])) {
			matched[i] = "\x00"
			continue
		}
		if strings.EqualFold(strings.TrimSpace(tr.Source), srcID) && strings.TrimSpace(tr.RID) != "" {
			rid := strings.TrimSpace(tr.RID)
			if exist[strings.ToLower(rid)] || hasSID(rid) || strings.TrimSpace(tr.Title) == "" {
				matched[i] = rid
				continue
			}
		}
		title, artist := strings.TrimSpace(tr.Title), strings.TrimSpace(tr.Artist)
		if title == "" {
			continue
		}
		key := strings.ToLower(artist) + "\x00" + strings.ToLower(title)
		if rid, ok := p.lookupMatchCache(key); ok && rid != "" && (exist[strings.ToLower(rid)] || hasSID(rid)) {
			matched[i] = rid
			continue
		}
		if g, ok := groupByKey[key]; ok {
			g.indices = append(g.indices, i)
		} else {
			g = &searchGroup{key: key, title: title, artist: artist, indices: []int{i}}
			groupByKey[key] = g
			groups = append(groups, g)
		}
	}

	didNetworkSearch := false
	pickBest := func(cands []Track, title, art string) string {
		seen := make(map[string]Track, len(cands))
		for _, c := range cands {
			if c.RID != "" {
				seen[c.RID] = c
			}
		}
		ranked := rankMatchedTracks(seen, title, art, 10, 2, 6)
		if len(ranked) == 0 || ranked[0].score >= 10 {
			return ""
		}
		for _, c := range ranked {
			if c.score < 10 && (exist[strings.ToLower(c.track.RID)] || exist[normStem(c.track.Title)+"\x00"+normCompact(c.track.Artist)]) {
				return "\x00"
			}
		}
		return ranked[0].track.RID
	}
	if len(groups) > 0 {
		consecutiveRisk := 0
		for n, g := range groups {
			if ctx.Err() != nil {
				return ExportPlaylistResult{}, ctx.Err()
			}
			setProg("matching", n+1, len(groups))
			if n > 0 {
				if err := sleepJitter(ctx, exportSearchDelayMin, exportSearchDelayMax); err != nil {
					return ExportPlaylistResult{}, err
				}
				if exportSearchBurstEvery > 0 && n%exportSearchBurstEvery == 0 {
					if err := sleepJitter(ctx, exportSearchBurstPause, exportSearchBurstPause+exportSearchBurstPause/2); err != nil {
						return ExportPlaylistResult{}, err
					}
				}
			}
			didNetworkSearch = true
			var list []Track
			if err := p.retryExportOp(ctx, 1, func() error {
				var serr error
				list, serr = p.Search(ctx, strings.TrimSpace(g.artist+" "+g.title), 8)
				return serr
			}); err != nil {
				if isRiskOrRateLimitErr(err) {
					if consecutiveRisk++; consecutiveRisk >= 3 {
						return ExportPlaylistResult{}, fmt.Errorf("%s 触发频率/风控限制，已暂停推送以保护账号，请稍后再试（已匹配曲目已缓存）", p.src.Name)
					}
				}
				continue
			}
			consecutiveRisk = 0
			bestRID := pickBest(list, g.title, g.artist)
			if bestRID == "" && strings.EqualFold(g.artist, name) {
				if serr := sleepJitter(ctx, exportSearchDelayMin, exportSearchDelayMax); serr != nil {
					return ExportPlaylistResult{}, serr
				}
				var fb []Track
				if ferr := p.retryExportOp(ctx, 1, func() error {
					var e error
					fb, e = p.Search(ctx, g.title, 8)
					return e
				}); ferr == nil {
					bestRID = pickBest(fb, g.title, "")
				} else if isRiskOrRateLimitErr(ferr) {
					if consecutiveRisk++; consecutiveRisk >= 3 {
						return ExportPlaylistResult{}, fmt.Errorf("%s 触发频率/风控限制，已暂停推送以保护账号，请稍后再试（已匹配曲目已缓存）", p.src.Name)
					}
				}
			}
			if bestRID != "" && bestRID != "\x00" {
				p.rememberMatchCache(g.key, bestRID)
			}
			for _, idx := range g.indices {
				matched[idx] = bestRID
			}
		}
	}

	rids := make([]string, 0, len(tracks))
	seenRID := make(map[string]bool, len(tracks))
	var skippedTitles []string
	var hasExisting bool
	for i, rid := range matched {
		if rid == "" {
			if t := strings.TrimSpace(tracks[i].Title); t != "" {
				skippedTitles = append(skippedTitles, t)
			}
		} else if rid == "\x00" || exist[strings.ToLower(rid)] {
			hasExisting = true
		} else if !seenRID[rid] {
			seenRID[rid] = true
			rids = append(rids, rid)
		}
	}
	if len(rids) == 0 {
		if !hasExisting {
			playlistID = ""
		}
		return ExportPlaylistResult{PlaylistID: playlistID, Name: name, Skipped: len(skippedTitles), SkippedTitles: skippedTitles}, nil
	}

	if didNetworkSearch {
		if err := sleepJitter(ctx, exportWriteDelayMin, exportWriteDelayMax); err != nil {
			return ExportPlaylistResult{}, err
		}
	}

	p.ensureInit(ctx)
	withWriteUA := func(h map[string]string) map[string]string {
		out := maps.Clone(h)
		if out == nil {
			out = make(map[string]string, 1)
		}
		if out["User-Agent"] == "" && p.src.Headers["User-Agent"] == "" && p.rootHeaders["User-Agent"] == "" {
			out["User-Agent"] = defaultBrowserUA
		}
		return out
	}
	createPlaylist := func() error {
		return p.retryExportOp(ctx, 2, func() error {
			op := p.src.Ops.Playlists.Create
			vars := p.makeVars("")
			vars["name"] = name
			data, err := p.doPlaylistReq(withParamSign(ctx, op.Sign), op.Method, op.URL, op.Query, op.Body, withWriteUA(op.Headers), op.Cookie, op.Raw, op.OK, vars, "创建歌单")
			if err != nil {
				return err
			}
			pid := strings.TrimSpace(EvalField(op.Pick, vars, data))
			if pid == "" {
				return fmt.Errorf("%s 创建歌单未返回歌单 ID", p.src.Name)
			}
			clear(extraVars)
			for k, rule := range op.Save {
				if val := strings.TrimSpace(EvalField(rule, vars, data)); val != "" {
					extraVars[k] = val
				}
			}
			playlistID, created, confirmedOwned = pid, true, true
			return nil
		})
	}
	if playlistID == "" {
		setProg("creating", 0, len(rids))
		if err := createPlaylist(); err != nil {
			if isRiskOrRateLimitErr(err) {
				return ExportPlaylistResult{}, fmt.Errorf("%s 创建歌单触发频率/风控限制，请稍后再试（%v）", p.src.Name, err)
			}
			return ExportPlaylistResult{}, err
		}
		if err := sleepJitter(ctx, exportWriteDelayMin, exportWriteDelayMax); err != nil {
			return ExportPlaylistResult{}, err
		}
	}

	addChunk := func(chunk []string) error {
		ridsJSON, _ := json.Marshal(chunk)
		vars := p.makeVars("")
		maps.Copy(vars, extraVars)
		vars["pid"], vars["rids"], vars["ridsJson"] = playlistID, strings.Join(chunk, ","), string(ridsJSON)
		if len(chunk) > 0 {
			vars["rid"] = chunk[0]
			if st := p.lookupState(chunk[0]); st != nil {
				maps.Copy(vars, st)
			}
		}
		if addOp.Item != nil {
			items := make([]any, 0, len(chunk))
			for _, id := range chunk {
				iv := maps.Clone(vars)
				iv["rid"] = id
				if meta, ok := p.LookupMeta(id); ok {
					iv["title"], iv["artist"] = meta.Title, meta.Artist
				}
				if st := p.lookupState(id); st != nil {
					maps.Copy(iv, st)
				}
				items = append(items, ExpandBody(addOp.Item, iv))
			}
			vars["items"] = items
		}
		_, err := p.doPlaylistReq(withParamSign(ctx, addOp.Sign), addOp.Method, addOp.URL, addOp.Query, addOp.Body, withWriteUA(addOp.Headers), addOp.Cookie, addOp.Raw, addOp.OK, vars, "写入歌单曲目")
		return err
	}

	chunkSize := max(exportChunkSize, 1)
	if addOp.Batch > 0 && addOp.Batch < chunkSize {
		chunkSize = addOp.Batch
	}
	synced := 0
	for start := 0; start < len(rids); start += chunkSize {
		setProg("writing", synced, len(rids))
		if start > 0 {
			if err := sleepJitter(ctx, exportWriteDelayMin, exportWriteDelayMax); err != nil {
				if synced > 0 {
					return ExportPlaylistResult{PlaylistID: playlistID, Name: name, Created: created, Synced: synced, Skipped: len(skippedTitles), SkippedTitles: skippedTitles, Remaining: len(rids) - synced}, nil
				}
				return ExportPlaylistResult{}, err
			}
		}
		chunk := rids[start:min(start+chunkSize, len(rids))]
		err := p.retryExportOp(ctx, 2, func() error { return addChunk(chunk) })
		if err != nil {
			// 若未确认是本人自建歌单且首批写入失败（如命中他人同名收藏歌单返回 403），冷却后回退新建自建歌单再写入
			if start == 0 && !created && !confirmedOwned {
				if sleepJitter(ctx, exportWriteDelayMin, exportWriteDelayMax) == nil && createPlaylist() == nil && sleepJitter(ctx, exportWriteDelayMin, exportWriteDelayMax) == nil {
					setProg("writing", 0, len(rids))
					if rerr := p.retryExportOp(ctx, 1, func() error { return addChunk(chunk) }); rerr == nil {
						synced += len(chunk)
						continue
					} else {
						err = rerr
					}
				}
			}
			// 已有批次成功写入时保留进度并返回剩余数，避免重推丢失上下文。
			if synced > 0 {
				return ExportPlaylistResult{
					PlaylistID:    playlistID,
					Name:          name,
					Created:       created,
					Synced:        synced,
					Skipped:       len(skippedTitles),
					SkippedTitles: skippedTitles,
					Remaining:     len(rids) - synced,
				}, nil
			}
			if isRiskOrRateLimitErr(err) {
				return ExportPlaylistResult{}, fmt.Errorf("%s 写入歌单触发频率/风控限制，请稍后再试（%v）", p.src.Name, err)
			}
			return ExportPlaylistResult{}, err
		}
		synced += len(chunk)
	}
	return ExportPlaylistResult{PlaylistID: playlistID, Name: name, Created: created, Synced: synced, Skipped: len(skippedTitles), SkippedTitles: skippedTitles}, nil
}
