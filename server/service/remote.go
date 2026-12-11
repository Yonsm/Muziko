package service

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"time"

	"muziko/netx"
)

// RemoteConfig 描述客户端指向的远程 Muziko Server 连接信息。
// BaseURL 直接包含可选路径令牌（如 http://host:8100/<token>，无尾斜杠），同时作为接口与网页入口。
type RemoteConfig struct {
	BaseURL string
}

// ParseRemoteConfig 解析单个服务地址，支持 [http://]host:port[/<token>] 格式；缺省协议自动补全为 http://。
func ParseRemoteConfig(rawURL string) (RemoteConfig, error) {
	rawURL = strings.TrimSpace(rawURL)
	if rawURL == "" {
		return RemoteConfig{}, nil
	}
	if !strings.Contains(rawURL, "://") {
		rawURL = "http://" + rawURL
	}
	u, err := url.Parse(rawURL)
	if err != nil || (u.Scheme != "http" && u.Scheme != "https") || u.Host == "" {
		return RemoteConfig{}, errors.New("服务地址格式无效")
	}
	baseURL := u.Scheme + "://" + u.Host
	cleanPath := strings.Trim(u.Path, "/")
	if cleanPath != "" && cleanPath != "index.htm" {
		tok, _, _ := strings.Cut(cleanPath, "/")
		if tok != "" && !strings.Contains(tok, ".") {
			baseURL += "/" + url.PathEscape(tok)
		}
	}
	return RemoteConfig{BaseURL: baseURL}, nil
}

// LoadRemoteConfig 从设备本地文件恢复上次保存的远程连接（文件不存在或无效时返回空配置）。
func LoadRemoteConfig(path string) RemoteConfig {
	if path == "" {
		return RemoteConfig{}
	}
	b, err := os.ReadFile(path)
	if err != nil {
		return RemoteConfig{}
	}
	cfg, err := ParseRemoteConfig(string(b))
	if err != nil {
		return RemoteConfig{}
	}
	return cfg
}

// SaveRemoteConfig 将当前远程连接落盘到设备本地文件（空配置则删除文件）。
func SaveRemoteConfig(path string, cfg RemoteConfig) {
	if path == "" {
		return
	}
	if cfg.BaseURL == "" {
		_ = os.Remove(path)
		return
	}
	_ = os.MkdirAll(filepath.Dir(path), 0o755)
	_ = os.WriteFile(path, []byte(cfg.BaseURL+"\n"), 0o600)
}

// InjectRemoteHealth 在 health 响应的 health 对象中附带当前远程连接状态，供四端统一读取。
func InjectRemoteHealth(data []byte, cfg RemoteConfig) []byte {
	if cfg.BaseURL == "" || !bytes.Contains(data, []byte(`"health":`)) {
		return data
	}
	var root map[string]any
	if json.Unmarshal(data, &root) != nil {
		return data
	}
	h, ok := root["health"].(map[string]any)
	if !ok {
		if tr, ok2 := root["transfer"].(map[string]any); ok2 {
			h, ok = tr["health"].(map[string]any)
		}
	}
	if !ok {
		return data
	}
	h["remoteUrl"] = cfg.BaseURL
	if ro, _ := root["readOnly"].(bool); ro {
		h["readOnly"] = true
	}
	if patched, err := json.Marshal(root); err == nil {
		return patched
	}
	return data
}

// OfflineRemoteHealth 在远程 health 不可达时构造降级响应，保留远程地址与错误原因供各端展示重试/切回入口。
func OfflineRemoteHealth(cfg RemoteConfig, err error) []byte {
	type payload struct {
		Sources     []string `json:"sources"`
		RemoteURL   string   `json:"remoteUrl"`
		RemoteError string   `json:"remoteError"`
	}
	b, _ := json.Marshal(struct {
		Health payload `json:"health"`
	}{Health: payload{
		Sources:     []string{"library", "online", "podcast", "radio"},
		RemoteURL:   cfg.BaseURL,
		RemoteError: err.Error(),
	}})
	return b
}

func formatRemoteNetError(err error, lang string) error {
	if errors.Is(err, context.Canceled) {
		return err
	}
	var netErr net.Error
	if errors.Is(err, context.DeadlineExceeded) || (errors.As(err, &netErr) && netErr.Timeout()) {
		return errors.New(trLang(lang, "连接超时，请检查地址或网络", "Connection timed out. Check the server address or network"))
	}
	var dnsErr *net.DNSError
	switch {
	case errors.As(err, &dnsErr):
		return errors.New(trLang(lang, "无法解析主机地址", "Unable to resolve server host"))
	case isConnRefused(err):
		return errors.New(trLang(lang, "连接被拒绝，服务未启动", "Connection refused; server is not running"))
	case isTLSError(err):
		return errors.New(trLang(lang, "HTTPS 证书校验失败", "HTTPS certificate verification failed"))
	case isOfflineErrno(err):
		return errors.New(trLang(lang, "网络不可达", "Network is unreachable"))
	default:
		return errors.New(trLang(lang, "无法连接远程服务", "Unable to reach remote server"))
	}
}

func doRemoteRequest(ctx context.Context, cfg RemoteConfig, cli *http.Client, method, endpoint string, body io.Reader, limit int64, lang string) (int, []byte, error) {
	if cli == nil {
		cli = netx.SafeHTTPClient(30*time.Second, 8, 0)
	}
	req, err := http.NewRequestWithContext(ctx, method, cfg.BaseURL+endpoint, body)
	if err != nil {
		return 0, nil, errors.New(trLang(lang, "服务地址格式无效", "Invalid server URL"))
	}
	if body != nil {
		req.Header.Set("Content-Type", "application/json")
	}
	resp, err := cli.Do(req)
	if err != nil {
		return 0, nil, formatRemoteNetError(err, lang)
	}
	defer resp.Body.Close()
	data, err := io.ReadAll(io.LimitReader(resp.Body, limit))
	return resp.StatusCode, data, err
}

// InvokeRemote 通过 GET/POST /rpc/{op} 向远程 Muziko Server 转发单次调用。
func InvokeRemote(ctx context.Context, cfg RemoteConfig, cli *http.Client, op string, raw []byte, wrapProxy func(PlayResult) string) ([]byte, error) {
	lang := invokeLang(raw)
	trimmed := bytes.TrimSpace(raw)
	method := http.MethodPost
	var body io.Reader
	if !IsWriteOp(op) && (len(trimmed) == 0 || bytes.Equal(trimmed, []byte("{}"))) {
		method = http.MethodGet
	} else if len(trimmed) > 0 {
		body = bytes.NewReader(trimmed)
	}
	code, data, err := doRemoteRequest(ctx, cfg, cli, method, "/rpc/"+url.PathEscape(op), body, 16<<20, lang)
	if err != nil {
		return nil, err
	}
	switch {
	case code == http.StatusUnauthorized:
		return nil, errors.New(trLang(lang, "认证失败，请检查访问令牌", "Authentication failed; check your access token"))
	case code == http.StatusNotFound:
		return nil, errors.New(trLang(lang, "服务地址有误或版本过旧", "Server URL is invalid or server version is outdated"))
	case code >= 400:
		var errBody struct {
			Error string `json:"error"`
		}
		if json.Unmarshal(data, &errBody) == nil && errBody.Error != "" {
			return nil, errors.New(errBody.Error)
		}
		return nil, fmt.Errorf(trLang(lang, "服务异常（%d）", "Server error (%d)"), code)
	}
	if op == "url" && wrapProxy != nil {
		var a struct {
			ProxyHeaders bool `json:"proxyHeaders"`
		}
		if json.Unmarshal(raw, &a) == nil && a.ProxyHeaders {
			var pr PlayResult
			if json.Unmarshal(data, &pr) == nil && len(pr.Headers) > 0 &&
				(strings.HasPrefix(pr.URL, "http://") || strings.HasPrefix(pr.URL, "https://")) {
				pr.URL = wrapProxy(pr)
				pr.Headers = nil
				if patched, err := json.Marshal(pr); err == nil {
					return patched, nil
				}
			}
		}
	}
	return data, nil
}

// ReadRemoteLibraryPic 从远程 Muziko Server 拉取曲库内嵌封面字节。
func ReadRemoteLibraryPic(parent context.Context, cfg RemoteConfig, cli *http.Client, relFile string) []byte {
	if parent == nil {
		parent = context.Background()
	}
	ctx, cancel := context.WithTimeout(parent, 15*time.Second)
	defer cancel()
	code, img, err := doRemoteRequest(ctx, cfg, cli, http.MethodGet, "/pic?file="+url.QueryEscape(relFile), nil, 8<<20, "")
	if err != nil || code != http.StatusOK || len(img) == 0 {
		return nil
	}
	return img
}
