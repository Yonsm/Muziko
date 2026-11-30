package service

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"time"

	"muziko/netx"
)

// RemoteConfig 描述客户端指向的远程 Muziko Server 连接信息。
type RemoteConfig struct {
	BaseURL string // 如 http://host:8100（无尾斜杠）
	User    string // 可选多用户子账号名
	Pass    string // 可选访问密钥
	WebURL  string // 可直接在浏览器打开的 Web 地址（含账密路径/参数）
}

// ParseRemoteConfig 解析单个服务地址，兼容 [http://]host:port[/user?pass] 或 /?<pass> 格式；缺省协议自动补全为 http://。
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
		return RemoteConfig{}, errors.New("服务器地址无效，请输入合法的 HTTP/HTTPS 地址")
	}
	var user, pass string
	if u.User != nil {
		user = u.User.Username()
		pass, _ = u.User.Password()
	}
	if cleanPath := strings.Trim(u.Path, "/"); cleanPath != "" && cleanPath != "index.htm" && !strings.Contains(cleanPath, "/") && user == "" {
		user = cleanPath
	}
	if first, _, _ := strings.Cut(u.RawQuery, "&"); first != "" && !strings.Contains(first, "=") && pass == "" {
		if unescaped, err := url.QueryUnescape(first); err == nil {
			pass = unescaped
		} else {
			pass = first
		}
	}
	baseURL := u.Scheme + "://" + u.Host
	webURL := baseURL + "/"
	if pass != "" {
		if user != "" {
			webURL = baseURL + "/" + url.PathEscape(user) + "?" + url.QueryEscape(pass)
		} else {
			webURL = baseURL + "/?" + url.QueryEscape(pass)
		}
	} else if user != "" {
		webURL = baseURL + "/" + url.PathEscape(user)
	}
	return RemoteConfig{BaseURL: baseURL, User: user, Pass: pass, WebURL: webURL}, nil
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
	if cfg.WebURL == "" {
		_ = os.Remove(path)
		return
	}
	_ = os.MkdirAll(filepath.Dir(path), 0o755)
	_ = os.WriteFile(path, []byte(cfg.WebURL+"\n"), 0o600)
}

// InjectRemoteHealth 在 health 响应的 health 对象中附带当前远程连接状态，供四端统一读取。
func InjectRemoteHealth(data []byte, cfg RemoteConfig) []byte {
	if cfg.BaseURL == "" {
		return data
	}
	var root map[string]any
	if json.Unmarshal(data, &root) != nil {
		return data
	}
	h, ok := root["health"].(map[string]any)
	if !ok {
		return data
	}
	h["remoteUrl"] = cfg.BaseURL
	h["remoteWebUrl"] = cfg.WebURL
	if cfg.User != "" {
		h["remoteUser"] = cfg.User
	}
	if patched, err := json.Marshal(root); err == nil {
		return patched
	}
	return data
}

// OfflineRemoteHealth 在远程 health 不可达时构造降级响应，保留远程地址与错误原因供各端展示重试/切回入口。
func OfflineRemoteHealth(cfg RemoteConfig, err error) []byte {
	type payload struct {
		Sources      []string `json:"sources"`
		RemoteURL    string   `json:"remoteUrl"`
		RemoteWebURL string   `json:"remoteWebUrl"`
		RemoteUser   string   `json:"remoteUser,omitempty"`
		RemoteError  string   `json:"remoteError"`
	}
	b, _ := json.Marshal(struct {
		Health payload `json:"health"`
	}{Health: payload{
		Sources:      []string{"library", "online", "podcast", "radio"},
		RemoteURL:    cfg.BaseURL,
		RemoteWebURL: cfg.WebURL,
		RemoteUser:   cfg.User,
		RemoteError:  err.Error(),
	}})
	return b
}

func doRemoteRequest(ctx context.Context, cfg RemoteConfig, cli *http.Client, method, endpoint string, body io.Reader, limit int64) (int, []byte, error) {
	if cli == nil {
		cli = netx.SafeHTTPClient(30*time.Second, 8, 0)
	}
	req, err := http.NewRequestWithContext(ctx, method, cfg.BaseURL+endpoint, body)
	if err != nil {
		return 0, nil, err
	}
	if body != nil {
		req.Header.Set("Content-Type", "application/json")
	}
	if cfg.Pass != "" {
		cred := base64.StdEncoding.EncodeToString([]byte(cfg.User + ":" + cfg.Pass))
		req.Header.Set("Authorization", "Basic "+cred)
	}
	resp, err := cli.Do(req)
	if err != nil {
		return 0, nil, fmt.Errorf("无法连接远程服务: %w", err)
	}
	defer resp.Body.Close()
	data, err := io.ReadAll(io.LimitReader(resp.Body, limit))
	return resp.StatusCode, data, err
}

// InvokeRemote 通过 POST /api/invoke 向远程 Muziko Server 转发单次调用。
func InvokeRemote(ctx context.Context, cfg RemoteConfig, cli *http.Client, op string, raw []byte, wrapProxy func(PlayResult) string) ([]byte, error) {
	var argsRaw json.RawMessage
	if len(bytes.TrimSpace(raw)) > 0 {
		argsRaw = json.RawMessage(raw)
	}
	body, err := json.Marshal(struct {
		Op   string          `json:"op"`
		Args json.RawMessage `json:"args,omitempty"`
	}{Op: op, Args: argsRaw})
	if err != nil {
		return nil, err
	}
	code, data, err := doRemoteRequest(ctx, cfg, cli, http.MethodPost, "/api/invoke", bytes.NewReader(body), 16<<20)
	if err != nil {
		return nil, err
	}
	switch {
	case code == http.StatusUnauthorized:
		return nil, errors.New("远程服务认证失败，请检查地址中的访问密钥")
	case code == http.StatusNotFound:
		return nil, errors.New("远程服务版本过旧，请升级服务端")
	case code >= 400:
		var errBody struct {
			Error string `json:"error"`
		}
		if json.Unmarshal(data, &errBody) == nil && errBody.Error != "" {
			return nil, errors.New(errBody.Error)
		}
		return nil, fmt.Errorf("远程服务返回错误 (%d)", code)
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
func ReadRemoteLibraryPic(cfg RemoteConfig, cli *http.Client, relFile string) []byte {
	ctx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
	defer cancel()
	code, img, err := doRemoteRequest(ctx, cfg, cli, http.MethodGet, "/api/library/pic?file="+url.QueryEscape(relFile), nil, 8<<20)
	if err != nil || code != http.StatusOK || len(img) == 0 {
		return nil
	}
	return img
}
