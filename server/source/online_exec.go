package source

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"net/url"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"sync"
	"time"

	"muziko/netx"
)

type cachedMatch struct {
	rid string
	exp time.Time
}

// OnlineProvider 基于 sources.json 规则实现在线音乐源的全部可选接口。
type OnlineProvider struct {
	src           OnlineSource
	rootHeaders   map[string]string
	cli           *http.Client
	canPageSearch bool
	urlNeedsState bool

	mu            sync.RWMutex
	cookie        string
	userID        string
	userNickname  string
	tokenState    string
	tokenReason   string
	checkedAt     int64
	metaMap       map[string]Track
	stateMap      map[string]map[string]any
	picMap        map[string]string
	matchCache    map[string]cachedMatch
	exportProg    ExportProgress
	exportSem     chan struct{}
	initMu        sync.Mutex
	initVars      map[string]any
	initExp       time.Time
	initFailUntil time.Time
}

// NewOnlineProvider 根据配置创建一个动态在线音乐源实例。
func NewOnlineProvider(src OnlineSource, rootHeaders map[string]string, cookie string) *OnlineProvider {
	p := &OnlineProvider{
		src:           src,
		rootHeaders:   rootHeaders,
		cli:           newSafeClient(),
		canPageSearch: detectSearchPagination(src),
		urlNeedsState: detectURLNeedsState(src),
		metaMap:       make(map[string]Track),
		stateMap:      make(map[string]map[string]any),
		picMap:        make(map[string]string),
		matchCache:    make(map[string]cachedMatch),
		exportSem:     make(chan struct{}, 1),
		initVars:      make(map[string]any),
	}
	p.SetCookie(cookie)
	return p
}

// SetHTTPClient 替换底层 HTTP 客户端（供测试注入离线 RoundTripper）。
func (p *OnlineProvider) SetHTTPClient(c *http.Client) {
	if c != nil {
		p.cli = c
	}
}

func (p *OnlineProvider) Name() string { return p.src.ID() }

func (p *OnlineProvider) CanLogin() bool {
	return p.src.Login != nil && (p.src.Login.URL != "" || len(p.src.Login.Keys) > 0)
}

func (p *OnlineProvider) CookieKeys() []string {
	if p.src.Login == nil {
		return nil
	}
	return p.src.Login.Keys
}

func (p *OnlineProvider) CookieNeed() []string {
	if p.src.Login == nil {
		return nil
	}
	if len(p.src.Login.Need) > 0 {
		return p.src.Login.Need
	}
	if len(p.src.Login.Keys) > 0 {
		return p.src.Login.Keys[:1]
	}
	return nil
}

func (p *OnlineProvider) BoardPagination() bool {
	return p.src.Ops.Boards != nil && p.src.Ops.Boards.Page
}

func (p *OnlineProvider) SearchPagination() bool { return p.canPageSearch }

func detectSearchPagination(src OnlineSource) bool {
	if src.Remote != "" {
		return true
	}
	op := src.Ops.Search
	if op == nil {
		return false
	}
	hasPageVar := func(s string) bool { return strings.Contains(s, "{offset") || strings.Contains(s, "{page") }
	if hasPageVar(op.URL) {
		return true
	}
	for _, v := range op.Query {
		if hasPageVar(v) {
			return true
		}
	}
	if op.Body != nil {
		if b, err := json.Marshal(op.Body); err == nil && hasPageVar(string(b)) {
			return true
		}
	}
	return false
}

func detectURLNeedsState(src OnlineSource) bool {
	if src.Ops.URL == nil || src.Ops.Search == nil || len(src.Ops.Search.State) == 0 {
		return false
	}
	raw, err := json.Marshal(src.Ops.URL)
	if err != nil {
		return true
	}
	s := string(raw)
	for k := range src.Ops.Search.State {
		if k != "" && (templateUsesVar(s, k) || opPicksVar(src.Ops.URL, k)) {
			return true
		}
	}
	return false
}

func templateUsesVar(s, key string) bool {
	for off := 0; off < len(s); {
		i := strings.Index(s[off:], key)
		if i < 0 {
			return false
		}
		pos := off + i
		end := pos + len(key)
		if pos > 0 && (s[pos-1] == '{' || s[pos-1] == '|') &&
			end < len(s) && (s[end] == '}' || s[end] == '|' || s[end] == ':') {
			return true
		}
		off = pos + 1
	}
	return false
}

func opPicksVar(op *OpSpec, key string) bool {
	uses := func(rule string) bool {
		rule = strings.TrimSpace(rule)
		if rule == "" || strings.Contains(rule, "{") {
			return false
		}
		for _, alt := range strings.Split(splitPipes(rule)[0], "||") {
			if strings.TrimSpace(alt) == key {
				return true
			}
		}
		return false
	}
	if uses(op.Pick) {
		return true
	}
	for _, st := range op.Steps {
		if uses(st.Pick) {
			return true
		}
	}
	for _, fb := range op.Fallback {
		if uses(fb.Pick) {
			return true
		}
	}
	return false
}

func (p *OnlineProvider) PlaybackHeaders(source, targetURL string) map[string]string {
	if len(p.src.Play) == 0 {
		return nil
	}
	if source == p.src.ID() {
		return p.src.Play
	}
	for _, h := range p.src.Hosts {
		if h != "" && strings.Contains(targetURL, h) {
			return p.src.Play
		}
	}
	return nil
}

func (p *OnlineProvider) Meta(lang string) SourceMeta {
	id := p.src.ID()
	name := p.src.Name
	if name == "" {
		name = strings.ToUpper(id)
	}
	en := isEnLang(lang)
	short := name
	if en {
		short = p.src.En
		if short == "" {
			short = strings.ToUpper(id)
		}
		name = short
	}
	m := SourceMeta{
		ID:                id,
		Name:              name,
		Short:             short,
		LoginMode:         "none",
		HasPlaylists:      p.HasPlaylists(),
		HasUserPlaylists:  p.HasUserPlaylists(),
		CanExportPlaylist: p.CanExportPlaylist(),
		Proxy:             len(p.src.Play) > 0,
	}
	if m.HasUserPlaylists {
		if en {
			m.PlaylistName = short
		} else {
			m.PlaylistName = p.src.Ops.Playlists.mineLabel(short)
		}
	}
	if p.CanLogin() {
		m.LoginMode = "cookie"
		m.LoginURL = p.src.Login.URL
		m.MobileURL = p.src.Login.MobileURL
		m.SupportsQR = p.src.Login.QR != nil && p.src.Login.QR.Create.URL != "" && p.src.Login.QR.Poll.URL != ""
		m.LoginKeys = p.src.Login.Keys
		m.LoginNeed = p.CookieNeed()
		m.ManualHint = p.src.Login.Hint
		if m.ManualHint == "" && len(m.LoginNeed) > 0 {
			host := p.src.Login.URL
			if u, err := url.Parse(host); err == nil && u.Hostname() != "" {
				host = strings.TrimPrefix(u.Hostname(), "www.")
			}
			needLabels := make([]string, len(m.LoginNeed))
			for i, n := range m.LoginNeed {
				needLabels[i] = strings.ReplaceAll(n, "|", "/")
			}
			if en {
				m.ManualHint = fmt.Sprintf("Log in to %s in your browser, then copy %s from Cookies (or the full Cookie / Copy as cURL).", host, strings.Join(needLabels, " & "))
			} else {
				m.ManualHint = fmt.Sprintf("浏览器登录 %s 后，复制 Cookie 中的 %s（或整段 Cookie / Copy as cURL）", host, strings.Join(needLabels, " 与 "))
			}
		}
	}
	return m
}

func (p *OnlineProvider) SetCookie(cookie string) {
	norm := NormalizeCookieKeys(p.CookieKeys(), cookie)
	if norm != "" && !HasRequiredCookieKeys(p.CookieNeed(), norm) {
		norm = ""
	}
	p.mu.Lock()
	p.cookie = norm
	if norm != "" {
		p.tokenState = "untested"
	} else {
		p.tokenState = "none"
		p.userID = ""
		p.userNickname = ""
	}
	p.tokenReason = ""
	p.checkedAt = 0
	p.mu.Unlock()
}

func (p *OnlineProvider) SetUserID(uid string) {
	p.mu.Lock()
	p.userID = strings.TrimSpace(uid)
	p.mu.Unlock()
}

func (p *OnlineProvider) UserID() string {
	p.mu.RLock()
	defer p.mu.RUnlock()
	return p.userID
}

func (p *OnlineProvider) SetUserProfile(uid, nickname string) {
	p.mu.Lock()
	if uid = strings.TrimSpace(uid); uid != "" {
		p.userID = uid
	}
	if nickname = strings.TrimSpace(nickname); nickname != "" {
		p.userNickname = nickname
	}
	p.mu.Unlock()
}

func (p *OnlineProvider) UserNickname() string {
	p.mu.RLock()
	defer p.mu.RUnlock()
	return p.userNickname
}

func (p *OnlineProvider) setExportProgress(prog ExportProgress) {
	p.mu.Lock()
	p.exportProg = prog
	p.mu.Unlock()
}

func (p *OnlineProvider) ExportProgress() ExportProgress {
	p.mu.RLock()
	defer p.mu.RUnlock()
	return p.exportProg
}

func (p *OnlineProvider) lookupMatchCache(key string) (string, bool) {
	p.mu.RLock()
	ent, ok := p.matchCache[key]
	p.mu.RUnlock()
	if !ok || time.Now().After(ent.exp) {
		return "", false
	}
	return ent.rid, true
}

func (p *OnlineProvider) rememberMatchCache(key, rid string) {
	now := time.Now()
	p.mu.Lock()
	if p.matchCache == nil {
		p.matchCache = make(map[string]cachedMatch)
	}
	if len(p.matchCache) >= 2000 {
		for k, v := range p.matchCache {
			if now.After(v.exp) {
				delete(p.matchCache, k)
			}
		}
		if len(p.matchCache) >= 2000 {
			p.matchCache = make(map[string]cachedMatch)
		}
	}
	p.matchCache[key] = cachedMatch{rid: rid, exp: now.Add(30 * time.Minute)}
	p.mu.Unlock()
}

func (p *OnlineProvider) HasPlaylists() bool {
	return p.src.Ops.Playlists != nil && (p.src.Ops.Playlists.List != nil || p.src.Ops.Playlists.Search != nil)
}

func (p *OnlineProvider) HasUserPlaylists() bool {
	return p.src.Ops.Playlists != nil && p.src.Ops.Playlists.User != nil
}

func (p *OnlineProvider) CanExportPlaylist() bool {
	pl := p.src.Ops.Playlists
	return pl != nil && !pl.ReadOnly && pl.Create != nil && pl.Add != nil
}

func (p *OnlineProvider) HasCookie() bool {
	p.mu.RLock()
	defer p.mu.RUnlock()
	return p.cookie != ""
}

func (p *OnlineProvider) HasProfile() bool {
	return p.src.Ops.Profile != nil
}

func (p *OnlineProvider) getCookie() string {
	p.mu.RLock()
	defer p.mu.RUnlock()
	return p.cookie
}

func (p *OnlineProvider) VIPStatus() VIPStatus {
	p.mu.RLock()
	defer p.mu.RUnlock()
	return VIPStatus{
		State:     p.tokenState,
		Reason:    p.tokenReason,
		CheckedAt: p.checkedAt,
	}
}

// RecordTokenResult 记录一次取链观测到的会员令牌状态。
func (p *OnlineProvider) RecordTokenResult(ok bool, reason string) {
	p.mu.Lock()
	if ok {
		p.tokenState = "valid"
		p.tokenReason = ""
	} else {
		p.tokenState = "invalid"
		p.tokenReason = reason
	}
	p.checkedAt = time.Now().Unix()
	p.mu.Unlock()
}

func hasTierValue(tiers map[string]string, want string) bool {
	for _, v := range tiers {
		if v == want {
			return true
		}
	}
	return false
}

func (p *OnlineProvider) isLockedTier(tag string) bool {
	if tag == "" {
		return false
	}
	want := "!" + tag
	return (p.src.Ops.Search != nil && hasTierValue(p.src.Ops.Search.Tiers, want)) ||
		(p.src.Ops.Boards != nil && hasTierValue(p.src.Ops.Boards.Tiers, want))
}

func (p *OnlineProvider) ResolveVIPPlayable(t Track) bool {
	if t.VIPTag == "" {
		return true
	}
	if p.isLockedTier(t.VIPTag) {
		return false
	}
	if p.src.Login == nil {
		return true
	}
	p.mu.RLock()
	ok := p.cookie != "" && p.tokenState != "invalid"
	p.mu.RUnlock()
	return ok
}

func (p *OnlineProvider) LookupMeta(rid string) (Track, bool) {
	p.mu.RLock()
	defer p.mu.RUnlock()
	t, ok := p.metaMap[rid]
	return t, ok
}

func (p *OnlineProvider) rememberTrack(rid string, tr Track, st map[string]any) {
	if rid == "" {
		return
	}
	p.mu.Lock()
	defer p.mu.Unlock()
	if len(p.metaMap) >= 1500 {
		n := 0
		for k := range p.metaMap {
			delete(p.metaMap, k)
			delete(p.stateMap, k)
			if n++; n >= 750 {
				break
			}
		}
	}
	p.metaMap[rid] = tr
	if len(st) > 0 {
		p.stateMap[rid] = st
	}
}

func (p *OnlineProvider) lookupState(rid string) map[string]any {
	p.mu.RLock()
	defer p.mu.RUnlock()
	return p.stateMap[rid]
}

func (p *OnlineProvider) makeVars(rid string) map[string]any {
	vars := baseVars(p.getCookie())
	p.mu.RLock()
	if p.userID != "" {
		vars["uid"] = p.userID
	}
	for k, v := range p.initVars {
		vars[k] = v
	}
	if rid != "" {
		if st, ok := p.stateMap[rid]; ok {
			for k, v := range st {
				vars[k] = v
			}
		}
	}
	p.mu.RUnlock()
	if rid != "" {
		vars["rid"] = rid
	}
	return vars
}

func (p *OnlineProvider) initFresh() bool {
	now := time.Now()
	p.mu.RLock()
	ok := (len(p.initVars) > 0 && now.Before(p.initExp)) || now.Before(p.initFailUntil)
	p.mu.RUnlock()
	return ok
}

func (p *OnlineProvider) ensureInit(ctx context.Context) {
	initSpec := p.src.Init
	if initSpec == nil || initSpec.URL == "" || p.initFresh() {
		return
	}
	p.initMu.Lock()
	defer p.initMu.Unlock()
	if p.initFresh() {
		return
	}
	vars := baseVars(p.getCookie())
	hdrs := mergeHeaders(vars, p.rootHeaders, p.src.Headers, initSpec.Headers)
	data, _, err := doRequest(withSigner(ctx, p.src.Sign), p.cli, initSpec.Method, initSpec.URL, initSpec.Query, nil, hdrs, "", false, false, vars)
	saved := make(map[string]any, len(initSpec.Save))
	if err == nil && EvalOK(data, p.resolveOK(initSpec.OK, false)) {
		for k, path := range initSpec.Save {
			if val := EvalField(path, vars, data); val != "" {
				saved[k] = val
			}
		}
	}
	p.mu.Lock()
	if len(saved) == 0 {
		p.initFailUntil = time.Now().Add(10 * time.Second)
	} else {
		ttl := max(time.Duration(initSpec.TTL)*time.Second, 0)
		if ttl == 0 {
			ttl = time.Hour
		}
		p.initVars, p.initExp, p.initFailUntil = saved, time.Now().Add(ttl), time.Time{}
	}
	p.mu.Unlock()
}

func (p *OnlineProvider) Search(ctx context.Context, q string, limit int) ([]Track, error) {
	return p.SearchPage(ctx, q, limit, 0)
}

func (p *OnlineProvider) SearchPage(ctx context.Context, q string, limit, offset int) ([]Track, error) {
	if q == "" {
		return []Track{}, nil
	}
	if limit <= 0 {
		limit = 30
	}
	if limit > 30 {
		limit = 30
	}
	if offset < 0 {
		offset = 0
	}
	if offset > 0 && !p.SearchPagination() {
		return []Track{}, nil
	}
	if p.src.Remote != "" {
		return p.remoteSearch(ctx, q, limit, offset)
	}
	op := p.src.Ops.Search
	if op == nil {
		return []Track{}, nil
	}
	p.ensureInit(ctx)
	vars := p.makeVars("")
	vars["q"] = q
	vars["limit"] = strconv.Itoa(limit)
	vars["offset"] = strconv.Itoa(offset)
	vars["page"] = strconv.Itoa(offset/limit + 1)
	vars["page0"] = strconv.Itoa(offset / limit)
	hdrs := mergeHeaders(vars, p.rootHeaders, p.src.Headers, op.Headers)
	data, _, err := doWithHosts(withParamSign(withSigner(ctx, p.src.Sign), op.Sign), p.cli, p.src.Hosts, op.Method, op.URL, op.Query, op.Body, hdrs, p.getCookie(), op.Cookie, op.Raw, vars)
	if err != nil {
		return nil, err
	}
	if !EvalOK(data, p.resolveOK(op.OK, op.Raw)) {
		return nil, fmt.Errorf("%s 搜索返回异常", p.src.Name)
	}
	return p.mapTracks(data, op.List, op.Map, op.State, op.Tiers, vars, limit), nil
}

func (p *OnlineProvider) mapTracks(data any, listPath string, fieldMap, stateMap, tiers map[string]string, vars map[string]any, limit int) []Track {
	rawList := QueryPath(data, listPath)
	items, ok := rawList.([]any)
	if !ok || len(items) == 0 {
		return []Track{}
	}
	out := make([]Track, 0, min(len(items), limit))
	seen := make(map[string]bool, len(items))
	for _, item := range items {
		rid := EvalField(fieldMap["rid"], vars, item)
		title := EvalField(fieldMap["title"], vars, item)
		if rid == "" || title == "" || seen[rid] {
			continue
		}
		seen[rid] = true
		tierRaw := EvalField(fieldMap["tier"], vars, item)
		vipTag := resolveTier(tierRaw, tiers)
		pic := EvalField(fieldMap["pic"], vars, item)
		if pic != "" && !strings.HasPrefix(pic, "http://") && !strings.HasPrefix(pic, "https://") {
			pic = ""
		}
		if pic == "" {
			if cached, ok := p.LookupPic(rid); ok {
				pic = cached
			}
		}
		tr := Track{
			Title:    title,
			Artist:   EvalField(fieldMap["artist"], vars, item),
			Album:    EvalField(fieldMap["album"], vars, item),
			Duration: EvalField(fieldMap["duration"], vars, item),
			Source:   p.src.ID(),
			RID:      rid,
			Pic:      pic,
			VIPTag:   vipTag,
		}
		tr.VIPPlayable = p.ResolveVIPPlayable(tr)
		var st map[string]any
		if len(stateMap) > 0 {
			st = make(map[string]any, len(stateMap))
			for k, rule := range stateMap {
				if v := EvalField(rule, vars, item); v != "" {
					st[k] = v
				}
			}
		}
		p.rememberTrack(rid, tr, st)
		out = append(out, tr)
		if limit > 0 && len(out) >= limit {
			break
		}
	}
	return out
}

func resolveTier(raw string, tiers map[string]string) string {
	if raw == "" || raw == "0" || len(tiers) == 0 {
		return ""
	}
	if tag, ok := tiers[raw]; ok {
		return strings.TrimPrefix(tag, "!")
	}
	if tag, ok := tiers["*"]; ok {
		return strings.TrimPrefix(tag, "!")
	}
	return ""
}

func (p *OnlineProvider) URL(ctx context.Context, rid string, quality string) (string, error) {
	return p.URLWithHint(ctx, rid, quality, "", "")
}

func (p *OnlineProvider) URLWithHint(ctx context.Context, rid, quality, title, artist string) (string, error) {
	if rid == "" {
		return "", ErrNoURL
	}
	if p.src.Remote != "" {
		return p.remoteURL(ctx, rid, quality, title, artist)
	}
	op := p.src.Ops.URL
	if op == nil {
		return "", ErrNoURL
	}
	// 仅当取链配置确实引用了搜索状态键且本地缺失时，才借助歌名重新搜索恢复。
	if p.urlNeedsState && len(p.lookupState(rid)) == 0 && title != "" {
		q := title
		if artist != "" {
			q = artist + " " + q
		}
		_, _ = p.Search(ctx, q, 10)
	}

	p.ensureInit(ctx)
	hasCookie := p.HasCookie()
	qKey := normalizeQualityKey(quality)
	qList := op.Qualities[qKey]
	if len(qList) == 0 {
		qList = op.Qualities[""]
	}
	if !hasCookie && len(op.Anon) > 0 {
		qList = op.Anon
	}
	if len(qList) == 0 {
		qList = []string{""}
	}

	meta, hasMeta := p.LookupMeta(rid)
	isLocked := hasMeta && p.isLockedTier(meta.VIPTag)
	isVIPTrack := hasMeta && meta.VIPTag != "" && !isLocked
	var lastErr error
	for _, qSpec := range qList {
		vars := p.makeVars(rid)
		applyQualitySpec(vars, qSpec)
		u, isTrial, usedCookie, err := p.execURLAttempt(ctx, op, vars)
		if err != nil {
			lastErr = err
			continue
		}
		if isHTTPURL(u) {
			if hasCookie && isVIPTrack && usedCookie {
				if isTrial {
					p.RecordTokenResult(false, "仅试听")
				} else {
					p.RecordTokenResult(true, "")
				}
			}
			return u, nil
		}
	}
	if lastErr != nil {
		return "", lastErr
	}
	return "", ErrNoURL
}

func usesCookieSpec(cookieFlag bool, headers map[string]string) bool {
	if cookieFlag {
		return true
	}
	for _, v := range headers {
		if strings.Contains(v, "{cookie") {
			return true
		}
	}
	return false
}

func isTrialHit(rule string, vars map[string]any, data any) bool {
	if rule = strings.TrimSpace(rule); rule == "" {
		return false
	}
	if strings.Contains(rule, "{") || strings.Contains(rule, "|") {
		return EvalField(rule, vars, data) != ""
	}
	switch x := QueryPath(data, rule).(type) {
	case nil:
		return false
	case bool:
		return x
	case float64:
		return x != 0
	case string:
		s := strings.TrimSpace(x)
		return s != "" && s != "0" && s != "false"
	case map[string]any:
		return len(x) > 0
	case []any:
		return len(x) > 0
	default:
		return true
	}
}

func normalizeQualityKey(raw string) string {
	switch k := strings.ToLower(raw); k {
	case "flac":
		return "lossless"
	case "high":
		return "320k"
	case "standard":
		return "128k"
	default:
		return k
	}
}

func applyQualitySpec(vars map[string]any, spec string) {
	if spec == "" {
		vars["qval"] = ""
		vars["qhash"] = vars["rid"]
		return
	}
	if br, hashTmpl, ok := strings.Cut(spec, ":"); ok {
		vars["qval"] = ExpandTemplate(br, vars, nil)
		h := ExpandTemplate(hashTmpl, vars, nil)
		if h == "" {
			h, _ = vars["rid"].(string)
		}
		vars["qhash"] = h
		return
	}
	vars["qval"] = ExpandTemplate(spec, vars, nil)
	vars["qhash"] = vars["rid"]
}

func (p *OnlineProvider) execURLAttempt(ctx context.Context, op *OpSpec, vars map[string]any) (string, bool, bool, error) {
	ctx = withSigner(ctx, p.src.Sign)
	if len(op.Steps) > 0 {
		u, err := p.execSteps(ctx, op.Steps, vars)
		usedCookie := false
		for _, st := range op.Steps {
			if usesCookieSpec(st.Cookie, st.Headers) {
				usedCookie = true
				break
			}
		}
		return u, false, usedCookie, err
	}
	if op.URL == "" && op.Pick != "" {
		if picked := EvalField(op.Pick, vars, nil); isHTTPURL(picked) {
			return picked, false, false, nil
		}
		return "", false, false, ErrNoURL
	}
	hdrs := mergeHeaders(vars, p.rootHeaders, p.src.Headers, op.Headers)
	data, raw, err := doWithHosts(ctx, p.cli, p.src.Hosts, op.Method, op.URL, op.Query, op.Body, hdrs, p.getCookie(), op.Cookie, op.Raw, vars)
	if err == nil && EvalOK(data, p.resolveOK(op.OK, op.Raw)) {
		picked := raw
		if !op.Raw {
			picked = EvalField(op.Pick, vars, data)
		}
		if isHTTPURL(picked) {
			isTrial := isTrialHit(op.Trial, vars, data)
			return picked, isTrial, usesCookieSpec(op.Cookie, op.Headers), nil
		}
	}
	for _, fb := range op.Fallback {
		fbHdrs := mergeHeaders(vars, p.rootHeaders, p.src.Headers, fb.Headers)
		useCookie := fb.Cookie || op.Cookie
		fbData, fbRaw, fbErr := doWithHosts(ctx, p.cli, p.src.Hosts, fb.Method, fb.URL, fb.Query, fb.Body, fbHdrs, p.getCookie(), useCookie, fb.Raw, vars)
		if fbErr != nil || !EvalOK(fbData, p.resolveOK(fb.OK, fb.Raw)) {
			continue
		}
		picked := fbRaw
		if !fb.Raw {
			picked = EvalField(fb.Pick, vars, fbData)
		}
		if isHTTPURL(picked) {
			return picked, false, usesCookieSpec(fb.Cookie, fb.Headers), nil
		}
	}
	if err != nil {
		return "", false, false, err
	}
	return "", false, false, ErrNoURL
}

func (p *OnlineProvider) execSteps(ctx context.Context, steps []StepSpec, vars map[string]any) (string, error) {
	ctx = withSigner(ctx, p.src.Sign)
	var picked string
	for _, st := range steps {
		hdrs := mergeHeaders(vars, p.rootHeaders, p.src.Headers, st.Headers)
		data, raw, err := doWithHosts(ctx, p.cli, p.src.Hosts, st.Method, st.URL, st.Query, st.Body, hdrs, p.getCookie(), st.Cookie, st.Raw, vars)
		if err != nil || !EvalOK(data, p.resolveOK(st.OK, st.Raw)) {
			if err != nil {
				return "", err
			}
			return "", ErrNoURL
		}
		for k, rule := range st.Save {
			if val := EvalField(rule, vars, data); val != "" {
				vars[k] = val
			}
		}
		if st.Raw {
			picked = raw
		} else if st.Pick != "" {
			picked = EvalField(st.Pick, vars, data)
		}
	}
	return picked, nil
}

func (p *OnlineProvider) MatchURL(ctx context.Context, title, artist string) (string, error) {
	if title == "" {
		return "", ErrNoURL
	}
	queries := []string{title}
	if artist != "" {
		queries = []string{artist + " " + title, title}
	}
	tried := make(map[string]bool)
	attempts := 0
	for _, q := range queries {
		if ctx.Err() != nil {
			return "", ctx.Err()
		}
		list, err := p.Search(ctx, q, 10)
		if err != nil || len(list) == 0 {
			continue
		}
		seen := make(map[string]Track, len(list))
		for _, it := range list {
			if it.RID != "" && !tried[it.RID] {
				seen[it.RID] = it
			}
		}
		for _, cand := range RankTracks(seen, title, artist) {
			if ctx.Err() != nil {
				return "", ctx.Err()
			}
			tried[cand.RID] = true
			attempts++
			if u, err := p.URL(ctx, cand.RID, ""); err == nil && isHTTPURL(u) {
				return u, nil
			}
			if attempts >= 4 {
				return "", ErrNoURL
			}
		}
	}
	return "", ErrNoURL
}

func (p *OnlineProvider) Lyric(ctx context.Context, rid string) (string, error) {
	op := p.src.Ops.Lyric
	if op == nil {
		return "", ErrNotFound
	}
	vars := p.makeVars(rid)
	if meta, ok := p.LookupMeta(rid); ok {
		vars["q"] = strings.TrimSpace(meta.Artist + " " + meta.Title)
	}
	if len(op.Steps) > 0 {
		lrc, err := p.execSteps(ctx, op.Steps, vars)
		if lrc = strings.TrimSpace(lrc); err != nil || lrc == "" {
			return "", ErrNotFound
		}
		return lrc, nil
	}
	hdrs := mergeHeaders(vars, p.rootHeaders, p.src.Headers, op.Headers)
	data, raw, err := doWithHosts(withSigner(ctx, p.src.Sign), p.cli, p.src.Hosts, op.Method, op.URL, op.Query, op.Body, hdrs, p.getCookie(), op.Cookie, op.Raw, vars)
	if err != nil || !EvalOK(data, p.resolveOK(op.OK, op.Raw)) {
		return "", ErrNotFound
	}
	lrc := raw
	if !op.Raw {
		lrc = EvalField(op.Pick, vars, data)
	}
	lrc = strings.TrimSpace(lrc)
	if lrc == "" {
		return "", ErrNotFound
	}
	return lrc, nil
}

// LookupPic 优先从独立封面缓存查找，未命中时再回退查 metaMap 中的有效封面。
func (p *OnlineProvider) LookupPic(rid string) (string, bool) {
	if rid == "" {
		return "", false
	}
	p.mu.RLock()
	defer p.mu.RUnlock()
	if pic, ok := p.picMap[rid]; ok && isHTTPURL(pic) {
		return pic, true
	}
	if meta, ok := p.metaMap[rid]; ok && isHTTPURL(meta.Pic) {
		return meta.Pic, true
	}
	return "", false
}

// RememberPic 仅缓存 rid -> pic 映射，满容量时只清理 picMap，不污染或清空 metaMap/stateMap。
func (p *OnlineProvider) RememberPic(rid, pic string) {
	if rid == "" || !isHTTPURL(pic) {
		return
	}
	p.mu.Lock()
	if len(p.picMap) >= 1500 {
		p.picMap = make(map[string]string)
	}
	p.picMap[rid] = pic
	p.mu.Unlock()
}

func (p *OnlineProvider) Pic(ctx context.Context, rid string) (string, error) {
	if pic, ok := p.LookupPic(rid); ok {
		return pic, nil
	}
	op := p.src.Ops.Pic
	if op == nil {
		return "", ErrNotFound
	}
	vars := p.makeVars(rid)
	hdrs := mergeHeaders(vars, p.rootHeaders, p.src.Headers, op.Headers)
	data, raw, err := doWithHosts(withSigner(ctx, p.src.Sign), p.cli, p.src.Hosts, op.Method, op.URL, op.Query, op.Body, hdrs, p.getCookie(), op.Cookie, op.Raw, vars)
	if err != nil || !EvalOK(data, p.resolveOK(op.OK, op.Raw)) {
		return "", ErrNotFound
	}
	pic := raw
	if !op.Raw {
		pic = EvalField(op.Pick, vars, data)
	}
	if !isHTTPURL(pic) {
		return "", ErrNotFound
	}
	p.RememberPic(rid, pic)
	return pic, nil
}

func (p *OnlineProvider) Profile(ctx context.Context) (VIPInfo, error) {
	info, err := p.ProfileWithCookie(ctx, p.getCookie())
	if err == nil {
		p.SetUserProfile(info.UserID, info.Nickname)
		p.RecordTokenResult(true, "")
	} else if err == ErrVIPRequired && p.HasCookie() {
		p.RecordTokenResult(false, "")
	}
	return info, err
}

func (p *OnlineProvider) ProfileWithCookie(ctx context.Context, cookie string) (VIPInfo, error) {
	op := p.src.Ops.Profile
	if op == nil {
		return VIPInfo{}, ErrNotFound
	}
	if cookie == "" {
		return VIPInfo{}, ErrVIPRequired
	}
	p.ensureInit(ctx)
	vars := p.makeVars("")
	vars["cookie"] = cookie
	hdrs := mergeHeaders(vars, p.rootHeaders, p.src.Headers, op.Headers)
	data, _, err := doWithHosts(withParamSign(withSigner(ctx, p.src.Sign), op.Sign), p.cli, p.src.Hosts, op.Method, op.URL, op.Query, op.Body, hdrs, cookie, true, op.Raw, vars)
	if err != nil {
		return VIPInfo{}, err
	}
	if !EvalOK(data, p.resolveOK(op.OK, op.Raw)) {
		return VIPInfo{}, ErrVIPRequired
	}
	tierRaw := EvalField(op.Map["tier"], vars, data)
	vipType, _ := strconv.Atoi(tierRaw)
	info := VIPInfo{
		Nickname: EvalField(op.Map["name"], vars, data),
		Avatar:   EvalField(op.Map["avatar"], vars, data),
		UserID:   EvalField(op.Map["uid"], vars, data),
		VIPType:  vipType,
		VIPLabel: resolveTier(tierRaw, op.Tiers),
	}
	if info.Nickname == "" && info.UserID == "" && info.Avatar == "" && info.VIPLabel == "" && info.VIPType == 0 {
		return VIPInfo{}, ErrVIPRequired
	}
	return info, nil
}

const defaultRefreshInterval = 12 * time.Hour

var requiredCookieVarRe = regexp.MustCompile(`\{cookie:([A-Za-z0-9_.-]+)(?:\|([^}]*))?\}`)

func (p *OnlineProvider) refreshOp() *OpSpec {
	if p.src.Login == nil || p.src.Login.Refresh == nil || p.src.Login.Refresh.Disabled {
		return nil
	}
	return p.src.Login.Refresh
}

func (p *OnlineProvider) HasRefresh() bool {
	op := p.refreshOp()
	return op != nil && (op.URL != "" || len(op.Steps) > 0) && len(op.Map) > 0
}

func (p *OnlineProvider) CanRefresh() bool {
	return p.HasRefresh() && canRefreshCookie(p.refreshOp(), p.getCookie())
}

func (p *OnlineProvider) RefreshInterval() time.Duration {
	if op := p.refreshOp(); op != nil && op.TTL > 0 {
		return time.Duration(op.TTL) * time.Second
	}
	return defaultRefreshInterval
}

func canRefreshCookie(op *OpSpec, cookie string) bool {
	if strings.TrimSpace(cookie) == "" {
		return false
	}
	if len(op.Need) > 0 {
		return HasRequiredCookieKeys(op.Need, cookie)
	}
	raw, err := json.Marshal(op)
	if err != nil {
		return true
	}
	pairs := parseCookiePairs(cookie)
	for _, m := range requiredCookieVarRe.FindAllSubmatch(raw, -1) {
		if len(m) >= 3 && (strings.Contains(string(m[2]), "or:") || strings.HasPrefix(string(m[2]), "|")) {
			continue
		}
		if pairs[strings.ToLower(string(m[1]))] == "" {
			return false
		}
	}
	return true
}

func isValidCookieValue(v string) bool {
	for i := 0; i < len(v); i++ {
		if v[i] == ';' || v[i] == '\r' || v[i] == '\n' || v[i] < 0x20 {
			return false
		}
	}
	return true
}

// RefreshCookie 按 login.refresh 声明式规则续期当前 Cookie，返回合并更新后的完整 Cookie（缺少必需刷新键跳过时返回空串）。
func (p *OnlineProvider) RefreshCookie(ctx context.Context) (string, error) {
	if !p.HasRefresh() {
		return "", ErrNotFound
	}
	op := p.refreshOp()
	cookie := p.getCookie()
	if !canRefreshCookie(op, cookie) {
		return "", nil
	}
	p.ensureInit(ctx)
	vars := p.makeVars("")
	vars["cookie"] = cookie
	var req StepSpec
	if len(op.Steps) > 0 {
		if len(op.Steps) > 1 {
			if _, err := p.execSteps(ctx, op.Steps[:len(op.Steps)-1], vars); err != nil {
				return "", err
			}
		}
		req = op.Steps[len(op.Steps)-1]
		req.Cookie = req.Cookie || op.Cookie
	} else {
		req = StepSpec{
			Method: op.Method, URL: op.URL, Query: op.Query, Body: op.Body,
			Headers: op.Headers, OK: op.OK, Sign: op.Sign, Cookie: op.Cookie, Raw: op.Raw,
		}
	}
	hdrs := mergeHeaders(vars, p.rootHeaders, p.src.Headers, req.Headers)
	data, _, err := doWithHosts(withParamSign(withSigner(ctx, p.src.Sign), req.Sign), p.cli, p.src.Hosts, req.Method, req.URL, req.Query, req.Body, hdrs, cookie, req.Cookie, req.Raw, vars)
	if err != nil {
		return "", err
	}
	if !EvalOK(data, p.resolveOK(req.OK, req.Raw)) {
		return "", ErrVIPRequired
	}
	pairs := parseCookiePairs(cookie)
	updated := 0
	for k, rule := range op.Map {
		if val := strings.TrimSpace(EvalField(rule, vars, data)); val != "" && isValidCookieValue(val) {
			pairs[strings.ToLower(k)] = val
			updated++
		}
	}
	if updated == 0 {
		return "", ErrVIPRequired
	}
	keys := p.CookieKeys()
	var out []string
	if len(keys) > 0 {
		out = make([]string, 0, len(keys))
		for _, k := range keys {
			if v := pairs[strings.ToLower(k)]; v != "" {
				out = append(out, k+"="+v)
			}
		}
	} else {
		out = make([]string, 0, len(pairs))
		for k, v := range pairs {
			if v != "" {
				out = append(out, k+"="+v)
			}
		}
		slices.Sort(out)
	}
	merged := strings.Join(out, "; ")
	if !HasRequiredCookieKeys(p.CookieNeed(), merged) {
		return "", ErrVIPRequired
	}
	return merged, nil
}

func isEnLang(lang string) bool {
	return strings.HasPrefix(strings.ToLower(strings.TrimSpace(lang)), "en")
}

func boardEnglishName(b BoardItem) string {
	if b.En != "" {
		return b.En
	}
	if id := strings.TrimSpace(b.ID); id != "" {
		if _, err := strconv.Atoi(id); err != nil {
			if id[0] >= 'a' && id[0] <= 'z' {
				return string(id[0]-'a'+'A') + id[1:]
			}
			return id
		}
	}
	return b.Name
}

func (p *OnlineProvider) staticBoardInfo(srcID string, idx int, b BoardItem, en bool) BoardInfo {
	bangID := idx + 1
	if n, err := strconv.Atoi(b.ID); err == nil && n > 0 {
		bangID = n
	}
	name := b.Name
	if en {
		name = boardEnglishName(b)
	}
	return BoardInfo{
		ID:     srcID + "-" + b.ID,
		Name:   name,
		Source: srcID,
		BangID: bangID,
	}
}

func (p *OnlineProvider) playlistsBoardInfo(srcID string, en bool) BoardInfo {
	label := strings.TrimSpace(p.src.Ops.Playlists.Name)
	if en {
		short := strings.TrimSpace(p.src.En)
		if short == "" {
			short = strings.ToUpper(srcID)
		}
		label = short + " Playlists"
	} else if label == "" {
		name := p.src.Name
		if name == "" {
			name = strings.ToUpper(srcID)
		}
		label = name + "歌单"
	}
	return BoardInfo{
		ID:     srcID + "-playlists",
		Name:   label,
		Source: srcID,
		Kind:   "playlists",
	}
}

func (p *OnlineProvider) Boards(lang string) []BoardInfo {
	op := p.src.Ops.Boards
	srcID := p.src.ID()
	en := isEnLang(lang)
	var out []BoardInfo
	if op != nil && len(op.Static) > 0 {
		out = make([]BoardInfo, 0, len(op.Static)+1)
		for i, b := range op.Static {
			out = append(out, p.staticBoardInfo(srcID, i, b, en))
		}
	}
	if p.HasPlaylists() {
		out = append(out, p.playlistsBoardInfo(srcID, en))
	}
	return out
}

func (p *OnlineProvider) FindBoard(boardID, lang string) (BoardInfo, bool) {
	srcID := p.src.ID()
	en := isEnLang(lang)
	if boardID == "" {
		if op := p.src.Ops.Boards; op != nil && len(op.Static) > 0 {
			return p.staticBoardInfo(srcID, 0, op.Static[0], en), true
		}
		return BoardInfo{}, false
	}
	rest, ok := strings.CutPrefix(boardID, srcID+"-")
	if !ok {
		return BoardInfo{}, false
	}
	if op := p.src.Ops.Boards; op != nil {
		for i, b := range op.Static {
			if b.ID == rest {
				return p.staticBoardInfo(srcID, i, b, en), true
			}
		}
	}
	if rest == "playlists" && p.HasPlaylists() {
		return p.playlistsBoardInfo(srcID, en), true
	}
	return BoardInfo{}, false
}

func (p *OnlineProvider) BoardTracks(ctx context.Context, bangID int, limit int, offset int) ([]Track, error) {
	op := p.src.Ops.Boards
	if op == nil || bangID <= 0 {
		return nil, ErrNotFound
	}
	if limit <= 0 {
		limit = 30
	}
	if limit > 100 {
		limit = 100
	}
	if offset < 0 {
		offset = 0
	}
	bid := strconv.Itoa(bangID)
	for i, b := range op.Static {
		if n, err := strconv.Atoi(b.ID); err == nil && n == bangID {
			bid = b.ID
			break
		} else if i+1 == bangID {
			bid = b.ID
			break
		}
	}
	if op.Search {
		if offset > 0 {
			return []Track{}, nil
		}
		return p.Search(ctx, bid, limit)
	}
	p.ensureInit(ctx)
	vars := p.makeVars("")
	vars["bid"] = bid
	vars["limit"] = strconv.Itoa(limit)
	vars["offset"] = strconv.Itoa(offset)
	vars["page"] = strconv.Itoa(offset/limit + 1)
	vars["page0"] = strconv.Itoa(offset / limit)
	hdrs := mergeHeaders(vars, p.rootHeaders, p.src.Headers, op.Headers)
	data, _, err := doWithHosts(withParamSign(withSigner(ctx, p.src.Sign), op.Sign), p.cli, p.src.Hosts, op.Method, op.URL, op.Query, op.Body, hdrs, p.getCookie(), false, false, vars)
	if err != nil || !EvalOK(data, p.resolveOK(op.OK, false)) {
		if err != nil {
			return nil, err
		}
		return nil, fmt.Errorf("%s 榜单返回异常", p.src.Name)
	}
	fieldMap, stateMap, tiers := op.Map, op.State, op.Tiers
	if p.src.Ops.Search != nil {
		fieldMap = mergeStringMaps(p.src.Ops.Search.Map, fieldMap)
		if len(stateMap) == 0 {
			stateMap = p.src.Ops.Search.State
		}
		if len(tiers) == 0 {
			tiers = p.src.Ops.Search.Tiers
		}
	}
	if op.Slice {
		all := p.mapTracks(data, op.List, fieldMap, stateMap, tiers, vars, offset+limit)
		if offset >= len(all) {
			return []Track{}, nil
		}
		end := min(offset+limit, len(all))
		return all[offset:end], nil
	}
	return p.mapTracks(data, op.List, fieldMap, stateMap, tiers, vars, limit), nil
}

// remoteSearch 与 remoteURL 为复杂三方 HTTP 源（remote 字段）提供逃生通道。
func (p *OnlineProvider) remoteSearch(ctx context.Context, q string, limit, offset int) ([]Track, error) {
	u, err := url.Parse(strings.TrimRight(p.src.Remote, "/") + "/search")
	if err != nil || netx.ValidateProxyURL(ctx, u) != nil {
		return nil, ErrNotFound
	}
	params := u.Query()
	params.Set("q", q)
	params.Set("limit", strconv.Itoa(limit))
	if offset > 0 {
		params.Set("offset", strconv.Itoa(offset))
	}
	params.Set("source", p.src.ID())
	u.RawQuery = params.Encode()
	data, _, err := doRequest(ctx, p.cli, http.MethodGet, u.String(), nil, nil, mergeHeaders(nil, p.rootHeaders, p.src.Headers), "", false, false, nil)
	if err != nil {
		return nil, err
	}
	var list []Track
	raw, _ := json.Marshal(QueryPath(data, "list"))
	if len(raw) == 0 || string(raw) == "null" {
		raw, _ = json.Marshal(data)
	}
	_ = json.Unmarshal(raw, &list)
	for i := range list {
		list[i].Source = p.src.ID()
		p.rememberTrack(list[i].RID, list[i], nil)
	}
	return list, nil
}

func (p *OnlineProvider) remoteURL(ctx context.Context, rid, quality, title, artist string) (string, error) {
	u, err := url.Parse(strings.TrimRight(p.src.Remote, "/") + "/url")
	if err != nil || netx.ValidateProxyURL(ctx, u) != nil {
		return "", ErrNoURL
	}
	params := u.Query()
	params.Set("source", p.src.ID())
	params.Set("rid", rid)
	if quality != "" {
		params.Set("quality", quality)
	}
	if title != "" {
		params.Set("title", title)
	}
	if artist != "" {
		params.Set("artist", artist)
	}
	u.RawQuery = params.Encode()
	data, _, err := doRequest(ctx, p.cli, http.MethodGet, u.String(), nil, nil, mergeHeaders(nil, p.rootHeaders, p.src.Headers), "", false, false, nil)
	if err != nil {
		return "", err
	}
	if target := EvalField("url", nil, data); isHTTPURL(target) {
		return target, nil
	}
	return "", ErrNoURL
}
