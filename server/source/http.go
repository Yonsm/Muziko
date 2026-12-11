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
	if spec != nil && strings.TrimSpace(spec.Salt) != "" {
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
	if spec, _ := ctx.Value(paramSignCtxKey{}).(*SignSpec); spec != nil && spec.Salt != "" {
		q := u.Query()
		param := spec.Param
		if param == "" {
			param = "signature"
		}
		q.Del(param)
		q.Set(param, paramSignBody(q, bodyBytes, spec.Salt))
		u.RawQuery = q.Encode()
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
		return nil, strings.TrimSpace(string(rawBytes)), nil
	}
	var parsed any
	if err := json.Unmarshal(bytes.TrimSpace(rawBytes), &parsed); err != nil {
		return nil, string(rawBytes), fmt.Errorf("解析 JSON 响应失败: %w", err)
	}
	return parsed, string(rawBytes), nil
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
