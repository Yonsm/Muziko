package source

import (
	"bytes"
	"context"
	"crypto/md5"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"sync"
	"time"

	"muziko/netx"
)

const (
	defaultHTTPTimeout = 10 * time.Second
	maxRespBytes       = 4 << 20
)

type (
	signerCtxKey    struct{}
	paramSignCtxKey struct{}
)

func withSigner(ctx context.Context, signURL string) context.Context {
	if signURL = strings.TrimSpace(signURL); signURL != "" {
		return context.WithValue(ctx, signerCtxKey{}, signURL)
	}
	return ctx
}

func withParamSign(ctx context.Context, spec *SignSpec) context.Context {
	if spec != nil && (strings.TrimSpace(spec.Salt) != "" || strings.TrimSpace(spec.Type) != "") {
		return context.WithValue(ctx, paramSignCtxKey{}, spec)
	}
	return ctx
}

var signerHTTPClient = &http.Client{Timeout: 5 * time.Second}

var (
	sharedClientOnce sync.Once
	sharedClientInst *http.Client
)

func newSafeClient() *http.Client {
	sharedClientOnce.Do(func() {
		sharedClientInst = netx.SafeProxyHTTPClient(defaultHTTPTimeout, 32, 30*time.Second)
	})
	return sharedClientInst
}

func mergeHeaders(vars map[string]any, levels ...map[string]string) http.Header {
	h := make(http.Header)
	for _, lvl := range levels {
		for k, v := range lvl {
			if strings.TrimSpace(k) == "" {
				continue
			}
			exp := strings.TrimSpace(ExpandTemplate(v, vars, nil))
			if exp != "" {
				h.Set(k, exp)
			}
		}
	}
	return h
}

func baseVars(cookie string) map[string]any {
	now := time.Now()
	return map[string]any{
		"ts":     strconv.FormatInt(now.UnixMilli(), 10),
		"tsSec":  strconv.FormatInt(now.Unix(), 10),
		"uuid":   randomUUID(),
		"cookie": cookie,
	}
}

func doRequest(ctx context.Context, cli *http.Client, method, rawURL string, query map[string]string, bodyTmpl any, headers http.Header, cookie string, injectCookie, rawResp bool, vars map[string]any) (any, string, error) {
	uStr := ExpandTemplate(rawURL, vars, nil)
	if strings.TrimSpace(uStr) == "" {
		return nil, "", errors.New("请求地址为空")
	}
	u, err := url.Parse(uStr)
	if err != nil {
		return nil, "", err
	}
	if len(query) > 0 {
		q := u.Query()
		for k, v := range query {
			val := ExpandTemplate(v, vars, nil)
			if strings.TrimSpace(val) == "" {
				continue // 空参数自动省略
			}
			q.Set(k, val)
		}
		u.RawQuery = q.Encode()
	}

	if method == "" {
		if bodyTmpl != nil {
			method = http.MethodPost
		} else {
			method = http.MethodGet
		}
	}
	method = strings.ToUpper(method)

	var bodyBytes []byte
	var bodyReader io.Reader
	if bodyTmpl != nil {
		switch b := bodyTmpl.(type) {
		case string:
			bodyBytes = []byte(ExpandTemplate(b, vars, nil))
			if headers.Get("Content-Type") == "" {
				headers.Set("Content-Type", "application/x-www-form-urlencoded")
			}
		default:
			expanded := ExpandBody(b, vars)
			rawBody, err := json.Marshal(expanded)
			if err != nil {
				return nil, "", err
			}
			bodyBytes = rawBody
			if headers.Get("Content-Type") == "" {
				headers.Set("Content-Type", "application/json; charset=utf-8")
			}
		}
		bodyReader = bytes.NewReader(bodyBytes)
	}
	if spec, _ := ctx.Value(paramSignCtxKey{}).(*SignSpec); spec != nil {
		switch {
		case strings.EqualFold(strings.TrimSpace(spec.Type), "wbi"):
			if err := signWBIURL(ctx, cli, u); err != nil {
				return nil, "", err
			}
		case spec.Salt != "":
			q := u.Query()
			param := spec.Param
			if param == "" {
				param = "signature"
			}
			q.Del(param)
			q.Set(param, paramSignBody(q, bodyBytes, spec.Salt))
			u.RawQuery = q.Encode()
		}
	}

	req, err := http.NewRequestWithContext(ctx, method, u.String(), bodyReader)
	if err != nil {
		return nil, "", err
	}
	for k, vals := range headers {
		for _, v := range vals {
			req.Header.Set(k, v)
		}
	}
	if req.Header.Get("User-Agent") == "" {
		req.Header.Set("User-Agent", defaultBrowserUA)
	}
	if injectCookie && cookie != "" && req.Header.Get("Cookie") == "" {
		req.Header.Set("Cookie", cookie)
	}
	if signURL, _ := ctx.Value(signerCtxKey{}).(string); signURL != "" {
		if err := signRequest(ctx, signURL, req, bodyBytes); err != nil {
			return nil, "", err
		}
	}

	resp, err := cli.Do(req)
	if err != nil {
		return nil, "", err
	}
	defer resp.Body.Close()

	rawBytes, err := io.ReadAll(io.LimitReader(resp.Body, maxRespBytes+1))
	if err != nil {
		return nil, "", err
	}
	if len(rawBytes) > maxRespBytes {
		return nil, "", errors.New("响应体超过大小限制")
	}
	if resp.StatusCode >= 400 {
		var errObj any
		if json.Unmarshal(rawBytes, &errObj) == nil {
			if msg := strings.TrimSpace(EvalField("message || msg", vars, errObj)); msg != "" {
				return nil, "", fmt.Errorf("上游返回状态码 %d（%s）", resp.StatusCode, msg)
			}
		}
		return nil, "", fmt.Errorf("上游返回状态码 %d", resp.StatusCode)
	}
	if rawResp {
		saveSetCookies(vars, resp.Cookies())
		return nil, strings.TrimSpace(string(rawBytes)), nil
	}
	var parsed any
	if err := json.Unmarshal(bytes.TrimSpace(rawBytes), &parsed); err != nil {
		return nil, string(rawBytes), fmt.Errorf("解析 JSON 响应失败: %w", err)
	}
	saveSetCookies(vars, resp.Cookies())
	return parsed, string(rawBytes), nil
}

func saveSetCookies(vars map[string]any, cookies []*http.Cookie) {
	if vars == nil || len(cookies) == 0 {
		return
	}
	now := time.Now()
	sc, _ := vars["_set_cookies"].(map[string]string)
	for _, c := range cookies {
		if c.Name == "" || c.Value == "" || c.MaxAge < 0 || (!c.Expires.IsZero() && c.Expires.Before(now)) {
			continue
		}
		if sc == nil {
			sc = make(map[string]string, len(cookies))
			vars["_set_cookies"] = sc
		}
		sc[strings.ToLower(c.Name)] = c.Value
	}
}

// doWithHosts 在配置了 hosts 镜像列表且 URL 含 {host} 时自动故障转移。
func doWithHosts(ctx context.Context, cli *http.Client, hosts []string, method, rawURL string, query map[string]string, bodyTmpl any, headers http.Header, cookie string, injectCookie, rawResp bool, vars map[string]any) (any, string, error) {
	if !strings.Contains(rawURL, "{host}") || len(hosts) == 0 {
		return doRequest(ctx, cli, method, rawURL, query, bodyTmpl, headers, cookie, injectCookie, rawResp, vars)
	}
	var lastErr error
	for _, h := range hosts {
		if ctx.Err() != nil {
			return nil, "", ctx.Err()
		}
		vars["host"] = strings.TrimRight(h, "/")
		data, raw, err := doRequest(ctx, cli, method, rawURL, query, bodyTmpl, headers, cookie, injectCookie, rawResp, vars)
		if err == nil {
			return data, raw, nil
		}
		lastErr = err
	}
	if lastErr == nil {
		lastErr = errors.New("所有镜像节点均不可用")
	}
	return nil, "", lastErr
}

const defaultBrowserUA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36"

func isHTTPURL(raw string) bool {
	u := strings.ToLower(strings.TrimSpace(raw))
	return strings.HasPrefix(u, "http://") || strings.HasPrefix(u, "https://")
}

// signRequest 调用外部签名服务对已组装好的请求进行签名，支持回写 headers/query/url/body，失败即阻断。
func signRequest(ctx context.Context, signURL string, req *http.Request, bodyBytes []byte) error {
	if len(bodyBytes) > 0 && req.Header.Get("X-SS-STUB") == "" {
		sum := md5.Sum(bodyBytes)
		req.Header.Set("X-SS-STUB", strings.ToUpper(hex.EncodeToString(sum[:])))
	}
	flatHdrs := make(map[string]string, len(req.Header))
	for k, vals := range req.Header {
		if len(vals) > 0 {
			flatHdrs[k] = vals[0]
		}
	}
	payload, err := json.Marshal(map[string]any{
		"url":     req.URL.String(),
		"method":  req.Method,
		"body":    string(bodyBytes),
		"headers": flatHdrs,
		"ts_ms":   time.Now().UnixMilli(),
	})
	if err != nil {
		return err
	}
	signReq, err := http.NewRequestWithContext(ctx, http.MethodPost, signURL, bytes.NewReader(payload))
	if err != nil {
		return fmt.Errorf("构造签名请求失败: %w", err)
	}
	signReq.Header.Set("Content-Type", "application/json; charset=utf-8")
	resp, err := signerHTTPClient.Do(signReq)
	if err != nil {
		return fmt.Errorf("外部签名服务不可达: %w", err)
	}
	defer resp.Body.Close()
	raw, err := io.ReadAll(io.LimitReader(resp.Body, 1<<20))
	if err != nil {
		return fmt.Errorf("读取签名响应失败: %w", err)
	}
	if resp.StatusCode >= 400 {
		return fmt.Errorf("外部签名服务返回状态码 %d", resp.StatusCode)
	}
	var out struct {
		OK      bool              `json:"ok"`
		Error   string            `json:"error"`
		URL     string            `json:"url"`
		Body    *string           `json:"body"`
		Query   map[string]string `json:"query"`
		Headers map[string]string `json:"headers"`
	}
	if err := json.Unmarshal(raw, &out); err != nil {
		return fmt.Errorf("解析签名响应失败: %w", err)
	}
	if !out.OK {
		if out.Error != "" {
			return fmt.Errorf("外部签名失败: %s", out.Error)
		}
		return errors.New("外部签名服务返回 ok=false")
	}
	if out.URL != "" {
		u, err := url.Parse(out.URL)
		if err != nil {
			return fmt.Errorf("签名服务返回无效 URL: %w", err)
		}
		req.URL = u
		req.Host = u.Host
	}
	if len(out.Query) > 0 {
		q := req.URL.Query()
		for k, v := range out.Query {
			q.Set(k, v)
		}
		req.URL.RawQuery = q.Encode()
	}
	if out.Body != nil {
		b := []byte(*out.Body)
		req.Body = io.NopCloser(bytes.NewReader(b))
		req.ContentLength = int64(len(b))
		req.GetBody = func() (io.ReadCloser, error) {
			return io.NopCloser(bytes.NewReader(b)), nil
		}
	}
	for k, v := range out.Headers {
		if strings.EqualFold(k, "host") {
			req.Host = v
			continue
		}
		req.Header.Set(k, v)
	}
	return nil
}

var (
	wbiMixinTab = [64]int{
		46, 47, 18, 2, 53, 8, 23, 32, 15, 50, 10, 31, 58, 3, 45, 35,
		27, 43, 5, 49, 33, 9, 42, 19, 29, 28, 14, 39, 12, 38, 41, 13,
		37, 48, 7, 16, 24, 55, 40, 61, 26, 17, 0, 1, 60, 51, 30, 4,
		22, 25, 54, 21, 56, 59, 6, 63, 57, 62, 11, 36, 20, 34, 44, 52,
	}
	wbiNavURL = "https://api.bilibili.com/x/web-interface/nav"
	wbiCache  struct {
		mu        sync.Mutex
		key       string
		exp       time.Time
		failUntil time.Time
		inflight  *wbiFetch
	}
)

type wbiFetch struct {
	done chan struct{}
	key  string
	err  error
}

func wbiKeyStem(rawURL string) string {
	if i := strings.LastIndexByte(rawURL, '/'); i >= 0 {
		rawURL = rawURL[i+1:]
	}
	if i := strings.IndexByte(rawURL, '.'); i >= 0 {
		rawURL = rawURL[:i]
	}
	return rawURL
}

func wbiMixinKey(imgURL, subURL string) string {
	orig := wbiKeyStem(imgURL) + wbiKeyStem(subURL)
	if len(orig) < 64 {
		return ""
	}
	var out [32]byte
	for i := 0; i < 32; i++ {
		out[i] = orig[wbiMixinTab[i]]
	}
	return string(out[:])
}

// WBIError 表示 B 站 WBI 密钥获取阶段的上游异常或冷却错误，供上层按语言本地化展示。
type WBIError struct {
	Kind       string // "cooldown" | "status" | "parse" | "missing"
	StatusCode int
	Err        error
}

func (e *WBIError) Error() string {
	switch e.Kind {
	case "cooldown":
		return "获取 WBI 密钥失败（冷却中）"
	case "status":
		return fmt.Sprintf("获取 WBI 密钥返回状态码 %d", e.StatusCode)
	case "parse":
		if e.Err != nil {
			return fmt.Sprintf("解析 WBI 密钥失败: %v", e.Err)
		}
		return "解析 WBI 密钥失败"
	default:
		return "WBI 密钥缺失"
	}
}

func (e *WBIError) Unwrap() error { return e.Err }

func fetchWBIMixinKey(ctx context.Context, cli *http.Client) (string, error, bool) {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, wbiNavURL, nil)
	if err != nil {
		return "", err, false
	}
	req.Header.Set("User-Agent", defaultBrowserUA)
	req.Header.Set("Referer", "https://www.bilibili.com/")
	resp, err := cli.Do(req)
	if err != nil {
		return "", fmt.Errorf("获取 WBI 密钥失败: %w", err), false
	}
	defer resp.Body.Close()
	if resp.StatusCode >= 400 {
		return "", &WBIError{Kind: "status", StatusCode: resp.StatusCode}, true
	}
	raw, err := io.ReadAll(io.LimitReader(resp.Body, 1<<20))
	if err != nil {
		return "", err, false
	}
	var nav struct {
		Data struct {
			WbiImg struct {
				ImgURL string `json:"img_url"`
				SubURL string `json:"sub_url"`
			} `json:"wbi_img"`
		} `json:"data"`
	}
	if err := json.Unmarshal(raw, &nav); err != nil {
		return "", &WBIError{Kind: "parse", Err: err}, true
	}
	key := wbiMixinKey(nav.Data.WbiImg.ImgURL, nav.Data.WbiImg.SubURL)
	if key == "" {
		return "", &WBIError{Kind: "missing"}, true
	}
	return key, nil, false
}

func getWBIMixinKey(ctx context.Context, cli *http.Client) (string, error) {
	if err := ctx.Err(); err != nil {
		return "", err
	}
	wbiCache.mu.Lock()
	now := time.Now()
	if wbiCache.key != "" && now.Before(wbiCache.exp) {
		key := wbiCache.key
		wbiCache.mu.Unlock()
		return key, nil
	}
	if now.Before(wbiCache.failUntil) {
		wbiCache.mu.Unlock()
		return "", &WBIError{Kind: "cooldown"}
	}
	if call := wbiCache.inflight; call != nil {
		wbiCache.mu.Unlock()
		select {
		case <-call.done:
			return call.key, call.err
		case <-ctx.Done():
			return "", ctx.Err()
		}
	}
	call := &wbiFetch{done: make(chan struct{})}
	wbiCache.inflight = call
	wbiCache.mu.Unlock()

	go func() {
		fetchCtx, cancel := context.WithTimeout(context.WithoutCancel(ctx), defaultHTTPTimeout)
		defer cancel()
		key, err, cooldown := fetchWBIMixinKey(fetchCtx, cli)
		wbiCache.mu.Lock()
		if err == nil {
			wbiCache.key = key
			wbiCache.exp = time.Now().Add(time.Hour)
			wbiCache.failUntil = time.Time{}
		} else if cooldown {
			wbiCache.failUntil = time.Now().Add(3 * time.Second)
		}
		if wbiCache.inflight == call {
			wbiCache.inflight = nil
		}
		wbiCache.mu.Unlock()
		call.key, call.err = key, err
		close(call.done)
	}()

	select {
	case <-call.done:
		return call.key, call.err
	case <-ctx.Done():
		return "", ctx.Err()
	}
}

func signWBIURL(ctx context.Context, cli *http.Client, u *url.URL) error {
	if strings.HasPrefix(u.Path, "/x/web-interface/search/") {
		u.Path = "/x/web-interface/wbi/search/" + strings.TrimPrefix(u.Path, "/x/web-interface/search/")
	}
	mixinKey, err := getWBIMixinKey(ctx, cli)
	if err != nil {
		return err
	}
	q := u.Query()
	q.Del("w_rid")
	q.Del("wts")
	clean := make(url.Values, len(q)+1)
	for k, vals := range q {
		for _, v := range vals {
			clean.Add(k, strings.Map(func(r rune) rune {
				if strings.ContainsRune("!'()*", r) {
					return -1
				}
				return r
			}, v))
		}
	}
	clean.Set("wts", strconv.FormatInt(time.Now().Unix(), 10))
	encoded := strings.ReplaceAll(clean.Encode(), "+", "%20")
	sum := md5.Sum([]byte(encoded + mixinKey))
	u.RawQuery = encoded + "&w_rid=" + hex.EncodeToString(sum[:])
	return nil
}
