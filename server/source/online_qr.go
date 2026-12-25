package source

import (
	"context"
	"crypto/md5"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/http/cookiejar"
	"net/url"
	"sort"
	"strings"
	"sync"
	"time"

	"muziko/netx"
)

// QRStartResult 描述一次声明式扫码会话的创建结果。
type QRStartResult struct {
	ID        string `json:"id"`
	Image     string `json:"image"`
	URL       string `json:"url,omitempty"`
	ExpiresIn int    `json:"expiresIn"`
}

// QRPollResult 描述一次扫码轮询的状态结果（Cookie 仅供服务端收口，不下发前端）。
type QRPollResult struct {
	Status  string `json:"status"`
	Message string `json:"message,omitempty"`
	Cookie  string `json:"-"`
}

type qrSession struct {
	mu        sync.Mutex
	id        string
	platform  string
	jar       *cookiejar.Jar
	cli       *http.Client
	vars      map[string]any
	cookies   map[string]string
	expiresAt time.Time
}

const maxQRSessions = 32

var (
	qrMu       sync.Mutex
	qrSessions = map[string]*qrSession{}
)

// cleanupQRSessionsLocked 清理已过期会话；makeRoom 为真时再按最早期满淘汰，仅用于新建会话。
// 轮询路径只清理过期项，避免读取会话前把正在轮询的那一条淘汰掉。
func cleanupQRSessionsLocked(now time.Time, makeRoom bool) {
	for id, s := range qrSessions {
		if now.After(s.expiresAt) {
			delete(qrSessions, id)
		}
	}
	for makeRoom && len(qrSessions) >= maxQRSessions {
		var oldestID string
		var oldest time.Time
		for id, s := range qrSessions {
			if oldestID == "" || s.expiresAt.Before(oldest) {
				oldestID, oldest = id, s.expiresAt
			}
		}
		delete(qrSessions, oldestID)
	}
}

// SupportsQR 返回指定音源是否配置了声明式扫码登录。
func (r *OnlineRegistry) SupportsQR(platform string) bool {
	p, ok := r.Get(platform)
	return ok && p.CanLogin() && p.src.Login.QR != nil &&
		p.src.Login.QR.Create.URL != "" &&
		p.src.Login.QR.Poll.URL != ""
}

// StartQRLogin 为指定在线音源创建扫码登录会话并返回二维码 PNG（data URI）。
func (r *OnlineRegistry) StartQRLogin(ctx context.Context, platform string) (*QRStartResult, error) {
	p, ok := r.Get(platform)
	if !ok || !p.CanLogin() || p.src.Login.QR == nil {
		return nil, errors.New("该音源暂不支持扫码登录")
	}
	qr := p.src.Login.QR
	jar, _ := cookiejar.New(nil)
	sess := &qrSession{
		id:        randomUUID(),
		platform:  p.src.ID(),
		jar:       jar,
		vars:      p.qrInitVars(),
		cookies:   map[string]string{},
		expiresAt: time.Now().Add(5 * time.Minute),
	}
	sess.cli = &http.Client{
		Transport: newSafeClient().Transport,
		Timeout:   10 * time.Second,
		Jar:       jar,
		CheckRedirect: func(req *http.Request, via []*http.Request) error {
			if err := netx.ValidateProxyURL(req.Context(), req.URL); err != nil {
				return err
			}
			if req.Response != nil {
				recordQRCookies(sess, req.Response.Cookies())
			}
			if len(via) >= 10 {
				return errors.New("too many redirects")
			}
			return nil
		},
	}

	step := qr.Create
	hdrs := mergeHeaders(sess.vars, p.rootHeaders, p.src.Headers, step.Headers)
	data, rawBytes, err := qrDoRequest(ctx, sess, step.Method, step.URL, step.Query, step.Body, hdrs, step.Raw, step.Sign)
	if err != nil {
		return nil, err
	}
	if len(step.OK) > 0 && !EvalOK(data, step.OK) {
		return nil, errors.New("获取二维码失败")
	}
	saveQRVars(sess.vars, step.Save, data)

	qrURL := strings.TrimSpace(ExpandTemplate(qr.QRURL, sess.vars, data))
	if qrURL == "" {
		qrURL, _ = sess.vars["qrUrl"].(string)
		qrURL = strings.TrimSpace(qrURL)
	}

	// 上游可能直接给出二维码图片（data URI），此时无需再编码，也不能把它当文本编码。
	image, imageURL := "", qrURL
	if mime, raw, ok := decodeImageDataURI(qrURL); ok {
		image, imageURL = "data:"+mime+";base64,"+base64.StdEncoding.EncodeToString(raw), ""
	} else if qrURL != "" {
		pngBytes, err := EncodeQRPNG(qrURL, 6)
		if err != nil {
			return nil, err
		}
		image = "data:image/png;base64," + base64.StdEncoding.EncodeToString(pngBytes)
	} else if len(rawBytes) > 8 && string(rawBytes[:4]) == "\x89PNG" {
		image = "data:image/png;base64," + base64.StdEncoding.EncodeToString(rawBytes)
	} else {
		return nil, errors.New("未返回有效二维码内容")
	}

	qrMu.Lock()
	cleanupQRSessionsLocked(time.Now(), true)
	qrSessions[sess.id] = sess
	qrMu.Unlock()

	return &QRStartResult{
		ID:        sess.id,
		Image:     image,
		URL:       imageURL,
		ExpiresIn: 180,
	}, nil
}

// decodeImageDataURI 解析上游直出的 data:image/xxx;base64, 二维码图片，仅接受 PNG/JPEG/GIF。
func decodeImageDataURI(raw string) (mime string, data []byte, ok bool) {
	head, b64, found := strings.Cut(raw, ",")
	if !found || !strings.HasPrefix(head, "data:image/") || !strings.HasSuffix(head, ";base64") {
		return "", nil, false
	}
	sub := strings.TrimSuffix(head[len("data:image/"):], ";base64")
	switch sub {
	case "png", "jpeg", "jpg", "gif":
	default:
		return "", nil, false
	}
	decoded, err := base64.StdEncoding.DecodeString(b64)
	if err != nil || len(decoded) == 0 {
		return "", nil, false
	}
	return "image/" + sub, decoded, true
}

// PollQRLogin 轮询指定扫码会话的状态；登录确认后返回提取好的平台 Cookie。
func (r *OnlineRegistry) PollQRLogin(ctx context.Context, platform, sessionID string) (*QRPollResult, error) {
	p, ok := r.Get(platform)
	if !ok || !p.CanLogin() || p.src.Login.QR == nil {
		return nil, errors.New("该音源暂不支持扫码登录")
	}
	qrMu.Lock()
	cleanupQRSessionsLocked(time.Now(), false)
	sess := qrSessions[sessionID]
	qrMu.Unlock()
	if sess == nil || sess.platform != p.src.ID() {
		return &QRPollResult{Status: "expired", Message: "二维码已过期，请刷新"}, nil
	}

	sess.mu.Lock()
	defer sess.mu.Unlock()
	sess.vars["ts"] = fmt.Sprint(time.Now().UnixMilli())
	poll := p.src.Login.QR.Poll
	hdrs := mergeHeaders(sess.vars, p.rootHeaders, p.src.Headers, poll.Headers)
	data, _, err := qrDoRequest(ctx, sess, poll.Method, poll.URL, poll.Query, poll.Body, hdrs, false, poll.Sign)
	if err != nil {
		return nil, err
	}

	statusVal := QueryPath(data, poll.Status)
	msg := ""
	if strings.TrimSpace(poll.Message) != "" {
		msg = EvalField(poll.Message, sess.vars, data)
	}

	dropSession := func() {
		qrMu.Lock()
		delete(qrSessions, sess.id)
		qrMu.Unlock()
	}

	switch {
	case matchAnyValue(statusVal, poll.OK):
		dropSession()
		saveQRVars(sess.vars, poll.Save, data)
		var afterErr error
		for _, step := range poll.After {
			sh := mergeHeaders(sess.vars, p.rootHeaders, p.src.Headers, step.Headers)
			sd, _, sErr := qrDoRequest(ctx, sess, step.Method, step.URL, step.Query, step.Body, sh, step.Raw, step.Sign)
			if sErr != nil {
				afterErr = sErr
				break
			}
			saveQRVars(sess.vars, step.Save, sd)
		}
		var extra []string
		if spec := strings.TrimSpace(poll.Cookie); spec != "" {
			var bc string
			if strings.ContainsAny(spec, "{|") {
				bc = EvalField(spec, sess.vars, data)
			} else if s := strings.TrimSpace(valStr(QueryPath(data, spec))); s != "" {
				bc = s
			} else if v, ok := sess.vars[spec]; ok {
				bc = strings.TrimSpace(valStr(v))
			}
			if decoded, err := url.QueryUnescape(bc); err == nil {
				bc = decoded
			}
			if bc = strings.TrimSpace(bc); bc != "" {
				extra = append(extra, bc)
			}
		}
		for k, rule := range poll.CookieMap {
			if v := strings.TrimSpace(EvalField(rule, sess.vars, data)); v != "" {
				extra = append(extra, k+"="+v)
			}
		}
		cookie := collectSessionCookie(p, sess, strings.Join(extra, "; "))
		if cookie == "" {
			reason := "已确认登录但未获取到有效凭据，请切换其他登录方式"
			if afterErr != nil {
				reason = fmt.Sprintf("登录后换取凭据失败（%v），请切换其他登录方式", afterErr)
			}
			return &QRPollResult{Status: "failed", Message: reason}, nil
		}
		return &QRPollResult{Status: "ok", Message: msg, Cookie: cookie}, nil
	case matchAnyValue(statusVal, poll.Failed):
		dropSession()
		if msg == "" {
			msg = "平台触发风控限制，请切换其他登录方式"
		} else {
			msg += "，请切换其他登录方式"
		}
		return &QRPollResult{Status: "failed", Message: msg}, nil
	case matchAnyValue(statusVal, poll.Scanned):
		return &QRPollResult{Status: "scanned", Message: msg}, nil
	case matchAnyValue(statusVal, poll.Expired):
		dropSession()
		return &QRPollResult{Status: "expired", Message: msg}, nil
	default:
		return &QRPollResult{Status: "wait", Message: msg}, nil
	}
}

func matchAnyValue(actual any, list []any) bool {
	for _, want := range list {
		if valuesEqual(actual, want) {
			return true
		}
	}
	return false
}

func recordQRCookies(sess *qrSession, cookies []*http.Cookie) {
	now := time.Now()
	for _, c := range cookies {
		if c.Name == "" || c.Value == "" || c.MaxAge < 0 || (!c.Expires.IsZero() && c.Expires.Before(now)) {
			continue
		}
		sess.cookies[c.Name] = c.Value
		sess.vars[c.Name] = c.Value
	}
}

func collectSessionCookie(p *OnlineProvider, sess *qrSession, bodyCookie string) string {
	var parts []string
	for _, rawURL := range []string{p.src.Login.URL, p.src.Login.QR.Create.URL, p.src.Login.QR.Poll.URL} {
		if u, err := url.Parse(rawURL); err == nil && u.Host != "" {
			for _, c := range sess.jar.Cookies(u) {
				if c.Name != "" && c.Value != "" {
					parts = append(parts, c.Name+"="+c.Value)
				}
			}
		}
	}
	for k, v := range sess.cookies {
		parts = append(parts, k+"="+v)
	}
	if bodyCookie = strings.TrimSpace(bodyCookie); bodyCookie != "" {
		parts = append(parts, bodyCookie)
	}
	norm := NormalizeCookieKeys(p.CookieKeys(), strings.Join(parts, "; "))
	if !HasRequiredCookieKeys(p.CookieNeed(), norm) {
		return ""
	}
	return norm
}

// qrInitVars 为全新扫码登录会话构造初始变量，仅保留基础变量与音源 initVars，不继承旧 Cookie / UID。
func (p *OnlineProvider) qrInitVars() map[string]any {
	vars := baseVars("")
	delete(vars, "cookie")
	p.mu.RLock()
	for k, v := range p.initVars {
		vars[k] = v
	}
	p.mu.RUnlock()
	return vars
}

func saveQRVars(vars map[string]any, rules map[string]string, data any) {
	for k, rule := range rules {
		if v := EvalField(rule, vars, data); v != "" {
			vars[k] = v
		}
	}
}

// paramSign 按参数名升序拼成 k=v 串后取 MD5(salt+串+salt)，即酷狗 Web 接口的 signature 规则。
func paramSign(q url.Values, salt string) string {
	return paramSignBody(q, nil, salt)
}

// paramSignBody 按参数名升序拼成 k=v 串并附加请求体后取 MD5(salt+串+body+salt)。
func paramSignBody(q url.Values, body []byte, salt string) string {
	keys := make([]string, 0, len(q))
	for k := range q {
		keys = append(keys, k)
	}
	sort.Strings(keys)
	var b strings.Builder
	b.Grow(len(salt)*2 + len(keys)*24 + len(body))
	b.WriteString(salt)
	for _, k := range keys {
		b.WriteString(k)
		b.WriteByte('=')
		b.WriteString(q.Get(k))
	}
	if len(body) > 0 {
		b.Write(body)
	}
	b.WriteString(salt)
	sum := md5.Sum([]byte(b.String()))
	return hex.EncodeToString(sum[:])
}

func qrDoRequest(ctx context.Context, sess *qrSession, method, rawURL string, query map[string]string, bodyTmpl any, headers http.Header, noRedirect bool, sign *SignSpec) (any, []byte, error) {
	if method == "" {
		if bodyTmpl != nil {
			method = http.MethodPost
		} else {
			method = http.MethodGet
		}
	}
	u, err := url.Parse(ExpandTemplate(rawURL, sess.vars, nil))
	if err != nil {
		return nil, nil, err
	}
	if err := netx.ValidateProxyURL(ctx, u); err != nil {
		return nil, nil, err
	}
	for _, c := range sess.jar.Cookies(u) {
		if c.Name != "" && c.Value != "" {
			sess.vars[c.Name] = c.Value
		}
	}
	if len(query) > 0 || (sign != nil && sign.Salt != "") {
		q := u.Query()
		for k, v := range query {
			q.Set(k, ExpandTemplate(v, sess.vars, nil))
		}
		if sign != nil && sign.Salt != "" {
			param := sign.Param
			if param == "" {
				param = "signature"
			}
			q.Del(param)
			q.Set(param, paramSign(q, sign.Salt))
		}
		u.RawQuery = q.Encode()
	}

	var bodyReader io.Reader
	if bodyTmpl != nil {
		switch v := ExpandBody(bodyTmpl, sess.vars).(type) {
		case string:
			bodyReader = strings.NewReader(v)
			if headers.Get("Content-Type") == "" {
				headers.Set("Content-Type", "application/x-www-form-urlencoded")
			}
		default:
			if b, err := json.Marshal(v); err == nil {
				bodyReader = strings.NewReader(string(b))
				if headers.Get("Content-Type") == "" {
					headers.Set("Content-Type", "application/json")
				}
			}
		}
	}

	req, err := http.NewRequestWithContext(ctx, method, u.String(), bodyReader)
	if err != nil {
		return nil, nil, err
	}
	req.Header = headers.Clone()
	if req.Header.Get("User-Agent") == "" {
		req.Header.Set("User-Agent", defaultBrowserUA)
	}

	cli := sess.cli
	if noRedirect {
		cp := *sess.cli
		cp.CheckRedirect = func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }
		cli = &cp
	}
	resp, err := cli.Do(req)
	if err != nil {
		return nil, nil, err
	}
	defer resp.Body.Close()

	sess.vars["_location"] = resp.Header.Get("Location")
	recordQRCookies(sess, resp.Cookies())
	raw, err := io.ReadAll(io.LimitReader(resp.Body, 2<<20))
	if err != nil {
		return nil, nil, err
	}
	if resp.StatusCode >= 400 {
		return nil, raw, fmt.Errorf("HTTP %d", resp.StatusCode)
	}
	var parsed any
	if json.Unmarshal(raw, &parsed) != nil {
		if s := strings.TrimSpace(string(raw)); strings.HasPrefix(s, "ptuiCB(") {
			if end := strings.LastIndex(s, ")"); end > 7 {
				parts := strings.Split(s[7:end], ",")
				arr := make([]any, len(parts))
				for i, p := range parts {
					arr[i] = strings.Trim(strings.TrimSpace(p), "'\"")
				}
				parsed = arr
			}
		}
	}
	return parsed, raw, nil
}
