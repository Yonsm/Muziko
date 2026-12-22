package service

import (
	"bytes"
	"cmp"
	"context"
	"crypto/rand"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"html"
	"io"
	"net"
	"net/http"
	"net/url"
	"os"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"

	"muziko/config"
	"muziko/netx"
	"muziko/source"
)

// ---- 统一数据迁移（用户数据 / 平台账号 / 动态音源：天书 + 局域网双向扫码） ----

const transferTTL = 5 * time.Minute

// TransferExportResult 描述统一导出的明文 JSON、天书文本与建议文件名。
type TransferExportResult struct {
	Kind     string `json:"kind"`
	JSON     string `json:"json"`
	Tianshu  string `json:"tianshu"`
	Filename string `json:"filename"`
	Empty    bool   `json:"empty"`
}

// TransferImportResult 描述统一导入后的刷新结果。
type TransferImportResult struct {
	OK     bool           `json:"ok"`
	Kind   string         `json:"kind"`
	JSON   string         `json:"json,omitempty"`
	Health *Health        `json:"health,omitempty"`
	Vips   []VIPStatus    `json:"vips,omitempty"`
	Root   map[string]any `json:"root,omitempty"`
	Count  int            `json:"count,omitempty"`
}

// TransferStartResult 描述双向二维码迁移会话的访问链接与二维码 PNG。
type TransferStartResult struct {
	ID        string `json:"id"`
	URL       string `json:"url"`
	LocalURL  string `json:"localUrl"`
	QRPng     string `json:"qrPng,omitempty"`
	ExpiresIn int    `json:"expiresIn"`
	HasLan    bool   `json:"hasLan"`
}

// TransferPollResult 描述二维码迁移会话的轮询状态。
type TransferPollResult struct {
	Status   string      `json:"status"`
	Kind     string      `json:"kind,omitempty"`
	Received bool        `json:"received"`
	Error    string      `json:"error,omitempty"`
	JSON     string      `json:"json,omitempty"`
	Health   *Health     `json:"health,omitempty"`
	Vips     []VIPStatus `json:"vips,omitempty"`
}

type transferSession struct {
	id         string
	kind       string
	lang       string
	dataFile   string
	readOnly   bool
	expiresAt  time.Time
	timer      *time.Timer
	srv        *http.Server
	received   bool
	recvKind   string
	recvErr    string
	recvJSON   string
	recvHealth *Health
	recvVips   []VIPStatus
}

type transferManager struct {
	mu       sync.Mutex
	sessions map[string]*transferSession
}

type transferSpec struct {
	filename  string
	adminOnly bool
}

var transferSpecs = map[string]transferSpec{
	"user":    {filename: "muziko.json"},
	"vip":     {filename: "muziko.vip", adminOnly: true},
	"sources": {filename: "muziko.src", adminOnly: true},
}

func checkTransferAccess(kind string, readOnly bool) (string, error) {
	k := strings.ToLower(strings.TrimSpace(kind))
	spec, ok := transferSpecs[k]
	if !ok {
		return "", errors.New("不支持的迁移类型")
	}
	if spec.adminOnly && readOnly {
		return "", ErrForbidden
	}
	return k, nil
}

func parseVIPPayload(raw []byte) (map[string]VIP, error) {
	var direct map[string]VIP
	if err := json.Unmarshal(bytes.TrimSpace(raw), &direct); err != nil || len(direct) == 0 {
		return nil, errors.New("平台账号数据格式无效")
	}
	valid := make(map[string]VIP, len(direct))
	for k, v := range direct {
		if strings.TrimSpace(v.Cookie) != "" {
			valid[k] = v
		}
	}
	if len(valid) == 0 {
		return nil, errors.New("未包含有效的平台账号凭据")
	}
	return valid, nil
}

func detectTransferKind(raw []byte) string {
	var obj map[string]json.RawMessage
	if len(raw) == 0 || raw[0] != '{' || json.Unmarshal(raw, &obj) != nil || obj == nil {
		return ""
	}
	if len(obj) == 0 {
		return "sources"
	}
	for _, k := range []string{"online", "radio", "podcast", "include", "import", "library", "headers"} {
		if _, ok := obj[k]; ok {
			return "sources"
		}
	}
	if _, err := parseVIPPayload(raw); err == nil {
		return "vip"
	}
	return "user"
}

// ExportTransfer 统一导出用户数据、平台账号或动态音源的明文 JSON 与天书文本。
func (s *Service) ExportTransfer(ctx context.Context, kind, rawOverride, dataFile, lang string, readOnly bool) (TransferExportResult, error) {
	kind, err := checkTransferAccess(kind, readOnly)
	if err != nil {
		return TransferExportResult{}, err
	}
	res := TransferExportResult{Kind: kind, Filename: transferSpecs[kind].filename}
	var rawJSON string
	switch kind {
	case "user":
		if strings.TrimSpace(strings.TrimPrefix(rawOverride, "\ufeff")) != "" {
			trimmed := bytes.TrimSpace(config.StripUTF8BOM([]byte(rawOverride)))
			if len(trimmed) == 0 || trimmed[0] != '{' || !json.Valid(trimmed) {
				return TransferExportResult{}, ErrInvalidInput
			}
			rawJSON = string(trimmed)
		} else if dataFile != "" {
			b, err := config.ReadFileUTF8(dataFile)
			if err != nil && !errors.Is(err, os.ErrNotExist) {
				return TransferExportResult{}, err
			}
			rawJSON = string(bytes.TrimSpace(b))
		} else if rawJSON, err = s.UserStore.Export(); err != nil {
			return TransferExportResult{}, err
		}
	case "vip":
		s.vipMu.Lock()
		vips := make(map[string]VIP, len(s.vipMeta))
		for k, v := range s.vipMeta {
			if k != "" && v.Cookie != "" {
				vips[k] = v
			}
		}
		s.vipMu.Unlock()
		if len(vips) > 0 {
			b, err := json.MarshalIndent(vips, "", "  ")
			if err != nil {
				return TransferExportResult{}, err
			}
			rawJSON = string(b)
		}
	case "sources":
		sr, err := s.ManageSources(ctx, source.ManageRequest{Lang: lang})
		if err != nil {
			return TransferExportResult{}, err
		}
		rawJSON, res.Tianshu = strings.TrimSpace(sr.JSON), sr.Tianshu
	}
	if rawJSON == "" || rawJSON == "{}" {
		res.JSON = "{}"
		res.Empty = true
		return res, nil
	}
	res.JSON = rawJSON
	if res.Tianshu == "" {
		res.Tianshu, err = source.EncodeCompressedSources([]byte(rawJSON))
	}
	return res, err
}

func readBounded(r io.Reader, max int64) ([]byte, error) {
	b, err := io.ReadAll(io.LimitReader(r, max+1))
	if err != nil {
		return nil, err
	}
	if int64(len(b)) > max {
		return nil, fmt.Errorf("内容过大（超过 %d 字节）", max)
	}
	return b, nil
}

func checkTransferHost(host string) error {
	if h, _, _ := strings.Cut(strings.TrimSpace(host), "%"); h != "" {
		if ip := net.ParseIP(h); ip != nil && !ip.IsLoopback() && netx.IsBlockedProxyIP(ip) {
			return fmt.Errorf("%w: 不允许访问元数据或未指定地址", netx.ErrRestrictedURL)
		}
	}
	return nil
}

func newTransferHTTPClient() *http.Client {
	cli := netx.SafeHTTPClient(15*time.Second, 4, 15*time.Second)
	if tr, ok := cli.Transport.(*http.Transport); ok {
		tr.DialContext = (&net.Dialer{
			Timeout:   5 * time.Second,
			KeepAlive: 30 * time.Second,
			Control: func(_, address string, _ syscall.RawConn) error {
				if host, _, err := net.SplitHostPort(address); err == nil {
					return checkTransferHost(host)
				}
				return nil
			},
		}).DialContext
	}
	cli.CheckRedirect = func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }
	return cli
}

// ImportTransfer 统一解析并导入用户数据、平台账号或动态音源（支持 JSON、天书、URL、muziko:// 与自动识别类型）。
func (s *Service) ImportTransfer(ctx context.Context, kind, text, dataFile, lang string, readOnly, parseOnly bool) (TransferImportResult, error) {
	trimmed := strings.TrimSpace(strings.TrimPrefix(text, "\ufeff"))
	if strings.HasPrefix(strings.ToLower(trimmed), "muziko://") {
		u, err := url.Parse(trimmed)
		if err != nil || !strings.EqualFold(u.Host, "transfer") {
			return TransferImportResult{}, ErrInvalidInput
		}
		kind = cmp.Or(u.Query().Get("kind"), kind, "user")
		trimmed = strings.TrimSpace(u.Query().Get("url"))
	}
	if trimmed == "" {
		return TransferImportResult{}, errors.New("内容不能为空")
	}
	var err error
	low := strings.ToLower(trimmed)
	if strings.HasPrefix(low, "http://") || strings.HasPrefix(low, "https://") {
		u, parseErr := url.Parse(trimmed)
		if parseErr != nil {
			return TransferImportResult{}, ErrInvalidInput
		}
		tok, okPrefix := strings.CutPrefix(u.Path, "/t/")
		tokBytes, hexErr := hex.DecodeString(tok)
		isTransferURL := okPrefix && hexErr == nil && len(tokBytes) == 16
		if kind == "" {
			kind = strings.TrimSpace(u.Query().Get("kind"))
			if kind == "" && !isTransferURL {
				kind = "sources"
			}
		}
		if kind != "" {
			if kind, err = checkTransferAccess(kind, readOnly); err != nil {
				return TransferImportResult{}, err
			}
		}
		if kind != "sources" || isTransferURL {
			if !isTransferURL {
				return TransferImportResult{}, ErrInvalidInput
			}
			if err := checkTransferHost(u.Hostname()); err != nil {
				return TransferImportResult{}, err
			}
			req, err := http.NewRequestWithContext(ctx, http.MethodGet, trimmed, nil)
			if err != nil {
				return TransferImportResult{}, err
			}
			cli := newTransferHTTPClient()
			resp, err := cli.Do(req)
			if err != nil {
				return TransferImportResult{}, fmt.Errorf("拉取迁移数据失败: %w", err)
			}
			defer resp.Body.Close()
			if resp.StatusCode != http.StatusOK {
				return TransferImportResult{}, fmt.Errorf("迁移链接不可用（HTTP %d）", resp.StatusCode)
			}
			htmlHint := func() error {
				return errors.New(trLang(lang, "请使用下载链接或天书", "Please use a download link or Tianshu"))
			}
			if strings.Contains(strings.ToLower(resp.Header.Get("Content-Type")), "text/html") {
				return TransferImportResult{}, htmlHint()
			}
			body, err := readBounded(resp.Body, 8<<20)
			if err != nil {
				return TransferImportResult{}, err
			}
			if trimmed = strings.TrimSpace(strings.TrimPrefix(string(body), "\ufeff")); trimmed == "" {
				return TransferImportResult{}, errors.New("迁移内容为空")
			}
			if lb := strings.ToLower(trimmed); strings.HasPrefix(lb, "<html") || strings.HasPrefix(lb, "<!doctype") {
				return TransferImportResult{}, htmlHint()
			}
		}
	}
	var raw []byte
	if kind != "sources" {
		raw = []byte(trimmed)
		if raw[0] != '{' {
			raw, err = source.DecodeCompressedSources(trimmed)
			if err != nil {
				return TransferImportResult{}, ErrInvalidInput
			}
		}
		raw = bytes.TrimSpace(config.StripUTF8BOM(raw))
		if kind == "" {
			kind = detectTransferKind(raw)
		}
	}
	if kind, err = checkTransferAccess(kind, readOnly); err != nil {
		return TransferImportResult{}, err
	}
	switch kind {
	case "sources":
		h, err := s.ReloadSources(ctx, cmp.Or(string(raw), trimmed), lang)
		if err != nil {
			return TransferImportResult{}, err
		}
		return TransferImportResult{OK: true, Kind: kind, Health: &h}, nil
	case "vip":
		vips, err := parseVIPPayload(raw)
		if err != nil {
			return TransferImportResult{}, err
		}
		if err := s.ImportVIPs(vips); err != nil {
			return TransferImportResult{}, err
		}
		return TransferImportResult{OK: true, Kind: kind, Vips: s.VIPList(), Count: len(vips)}, nil
	case "user":
		var incoming map[string]json.RawMessage
		if len(raw) == 0 || raw[0] != '{' || json.Unmarshal(raw, &incoming) != nil || len(incoming) == 0 {
			return TransferImportResult{}, ErrInvalidInput
		}
		if parseOnly {
			return TransferImportResult{OK: true, Kind: kind, JSON: string(raw)}, nil
		}
		if dataFile != "" {
			if err := config.WriteFileAtomic(dataFile, raw, 0o600); err != nil {
				return TransferImportResult{}, err
			}
			return TransferImportResult{OK: true, Kind: kind, JSON: string(raw)}, nil
		}
		out, err := s.UserStore.Import(string(raw))
		if err != nil {
			return TransferImportResult{}, err
		}
		root, _ := out["root"].(map[string]any)
		return TransferImportResult{OK: true, Kind: kind, JSON: string(raw), Root: root}, nil
	}
	return TransferImportResult{}, ErrInvalidInput
}

// HasTransferSession 报告给定会话 ID 是否位于本机服务实例（用于远程模式下正确路由本地用户数据轮询/停止）。
func (s *Service) HasTransferSession(id string) bool {
	if id == "" {
		return false
	}
	s.transfer.mu.Lock()
	defer s.transfer.mu.Unlock()
	sess := s.transfer.sessions[id]
	return sess != nil && time.Now().Before(sess.expiresAt)
}

// CloseTransfers 停止全部活动迁移会话与临时监听端口。
func (s *Service) CloseTransfers() {
	s.transfer.mu.Lock()
	defer s.transfer.mu.Unlock()
	for id, sess := range s.transfer.sessions {
		s.closeSessionLocked(sess)
		delete(s.transfer.sessions, id)
	}
}

func (s *Service) closeSessionLocked(sess *transferSession) {
	if sess == nil {
		return
	}
	if sess.timer != nil {
		sess.timer.Stop()
		sess.timer = nil
	}
	if sess.srv != nil {
		srv := sess.srv
		sess.srv = nil
		go func() { _ = srv.Close() }()
	}
	sess.recvJSON, sess.recvHealth, sess.recvVips = "", nil, nil
}

// PollTransfer 查询二维码迁移会话是否已收到对端提交的数据（读后消费，会话保持存活以便续传）。
func (s *Service) PollTransfer(id string, readOnly bool) (TransferPollResult, error) {
	if id == "" {
		return TransferPollResult{Status: "expired"}, nil
	}
	s.transfer.mu.Lock()
	defer s.transfer.mu.Unlock()
	sess := s.transfer.sessions[id]
	if sess == nil || time.Now().After(sess.expiresAt) {
		return TransferPollResult{Status: "expired"}, nil
	}
	if _, err := checkTransferAccess(sess.kind, readOnly); err != nil {
		return TransferPollResult{}, err
	}
	if sess.received {
		rk := sess.recvKind
		if rk == "" {
			rk = sess.kind
		}
		res := TransferPollResult{
			Status:   "received",
			Kind:     rk,
			Received: true,
			Error:    sess.recvErr,
			JSON:     sess.recvJSON,
			Health:   sess.recvHealth,
			Vips:     sess.recvVips,
		}
		sess.received = false
		sess.recvKind, sess.recvErr, sess.recvJSON = "", "", ""
		sess.recvHealth, sess.recvVips = nil, nil
		return res, nil
	}
	return TransferPollResult{Status: "waiting", Kind: sess.kind}, nil
}

func writeTransferJSON(w http.ResponseWriter, status int, v any) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(v)
}

func isUsableLANIPv4(ip net.IP) bool {
	ip4 := ip.To4()
	return ip4 != nil && ip4.IsGlobalUnicast() && !(ip4[0] == 198 && (ip4[1] == 18 || ip4[1] == 19))
}

func isVirtualIfaceName(name string) bool {
	l := strings.ToLower(name)
	for _, p := range []string{"utun", "tun", "tap", "docker", "bridge", "veth", "awdl", "llw", "anpi", "vmnet", "vboxnet", "tailscale", "wg", "lo"} {
		if strings.HasPrefix(l, p) {
			return true
		}
	}
	return false
}

// detectLANIPv4 探测本机真实局域网 IPv4（过滤 VPN/代理虚拟网卡，优先物理网卡）。
func detectLANIPv4() string {
	ifaces, err := net.Interfaces()
	if err != nil {
		return ""
	}
	fallback := ""
	for _, iface := range ifaces {
		if iface.Flags&net.FlagUp == 0 || iface.Flags&net.FlagLoopback != 0 || isVirtualIfaceName(iface.Name) {
			continue
		}
		addrs, err := iface.Addrs()
		if err != nil {
			continue
		}
		for _, a := range addrs {
			var ip net.IP
			switch v := a.(type) {
			case *net.IPNet:
				ip = v.IP
			case *net.IPAddr:
				ip = v.IP
			}
			if !isUsableLANIPv4(ip) {
				continue
			}
			s := ip.To4().String()
			l := strings.ToLower(iface.Name)
			if l == "en0" || l == "en1" || strings.HasPrefix(l, "wlan") || strings.HasPrefix(l, "eth") || strings.HasPrefix(l, "wi-fi") {
				return s
			}
			if fallback == "" {
				fallback = s
			}
		}
	}
	return fallback
}

// ServeTransferHTTP 处理双向迁移临时页面（GET 聚合页/下载、POST 导入），不暴露永久令牌。
func (s *Service) ServeTransferHTTP(w http.ResponseWriter, r *http.Request, token string) {
	s.transfer.mu.Lock()
	sess := s.transfer.sessions[token]
	if sess == nil || time.Now().After(sess.expiresAt) {
		s.transfer.mu.Unlock()
		w.Header().Set("Content-Type", "text/html; charset=utf-8")
		w.WriteHeader(http.StatusGone)
		_, _ = w.Write([]byte(`<!doctype html><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><body style="font:15px system-ui;display:grid;place-items:center;min-height:100vh;margin:0;background:#111;color:#eee"><p>迁移链接已失效，请在设备上重新生成二维码。</p></body>`))
		return
	}
	kind, lang, dataFile, readOnly := sess.kind, sess.lang, sess.dataFile, sess.readOnly
	s.transfer.mu.Unlock()

	w.Header().Set("Cache-Control", "no-store")
	w.Header().Set("X-Content-Type-Options", "nosniff")
	targetKind := kind
	if qk := r.URL.Query().Get("kind"); qk != "" {
		var err error
		if targetKind, err = checkTransferAccess(qk, readOnly); err != nil {
			writeTransferJSON(w, http.StatusForbidden, map[string]any{"error": err.Error()})
			return
		}
	}

	switch r.Method {
	case http.MethodGet:
		if r.URL.Query().Get("dl") == "1" {
			exp, err := s.ExportTransfer(r.Context(), targetKind, "", dataFile, lang, readOnly)
			if err != nil {
				http.Error(w, err.Error(), http.StatusInternalServerError)
				return
			}
			w.Header().Set("Content-Type", "application/json; charset=utf-8")
			w.Header().Set("Content-Disposition", fmt.Sprintf(`attachment; filename=%q`, exp.Filename))
			_, _ = w.Write([]byte(exp.JSON))
			return
		}
		kinds := []string{"sources", "vip", "user"}
		if readOnly {
			kinds = []string{"user"}
		}
		items := make(map[string]map[string]any, len(kinds))
		for _, k := range kinds {
			if exp, err := s.ExportTransfer(r.Context(), k, "", dataFile, lang, readOnly); err == nil {
				items[k] = map[string]any{"f": exp.Filename, "t": exp.Tianshu, "e": exp.Empty}
			}
		}
		w.Header().Set("Content-Type", "text/html; charset=utf-8")
		_, _ = w.Write([]byte(renderTransferHTML(token, targetKind, kinds, items, lang)))
	case http.MethodPost:
		body, err := readBounded(r.Body, 8<<20)
		if err != nil {
			writeTransferJSON(w, http.StatusBadRequest, map[string]any{"error": err.Error()})
			return
		}
		res, err := s.ImportTransfer(r.Context(), targetKind, string(body), dataFile, lang, readOnly, false)
		if err != nil {
			writeTransferJSON(w, http.StatusBadRequest, map[string]any{"error": err.Error()})
			return
		}
		s.transfer.mu.Lock()
		cur := s.transfer.sessions[token]
		if cur == nil || !time.Now().Before(cur.expiresAt) {
			s.transfer.mu.Unlock()
			writeTransferJSON(w, http.StatusGone, map[string]any{"error": trLang(lang, "迁移链接已失效，请重新生成二维码", "Transfer link expired, please generate a new QR code")})
			return
		}
		cur.received = true
		cur.recvKind = res.Kind
		cur.recvJSON = res.JSON
		cur.recvHealth = res.Health
		cur.recvVips = res.Vips
		s.transfer.mu.Unlock()
		writeTransferJSON(w, http.StatusOK, map[string]any{"ok": true})
	default:
		w.Header().Set("Allow", "GET, POST")
		http.Error(w, "Method Not Allowed", http.StatusMethodNotAllowed)
	}
}

func renderTransferHTML(token, initKind string, kinds []string, items map[string]map[string]any, lang string) string {
	tr := func(zh, en string) string { return trLang(lang, zh, en) }
	labels := map[string]string{"user": tr("用户数据", "User Data"), "vip": tr("平台账号", "Accounts"), "sources": tr("动态音源", "Sources")}
	var seg strings.Builder
	if len(kinds) > 1 {
		seg.WriteString(`<div class="seg">`)
		for _, k := range kinds {
			fmt.Fprintf(&seg, `<button type="button" data-k="%s" onclick="pick('%s')">%s</button>`, k, k, html.EscapeString(labels[k]))
		}
		seg.WriteString(`</div>`)
	}
	dataJSON, _ := json.Marshal(items)
	return fmt.Sprintf(`<!doctype html><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>%s · %s</title>`+
		`<style>:root{color-scheme:light dark;--bg:#f5f5f7;--card:#fff;--fg:#1d1d1f;--muted:#6e6e73;--bd:rgba(60,60,67,.18);--seg:rgba(120,120,128,.14);--ac:#fa233b}`+
		`@media(prefers-color-scheme:dark){:root{--bg:#0f0f11;--card:#1c1c1e;--fg:#f5f5f7;--muted:#98989d;--bd:rgba(255,255,255,.14);--seg:rgba(255,255,255,.1)}}`+
		`*{box-sizing:border-box}body{margin:0;padding:24px 16px;font:15px/1.5 system-ui,-apple-system,sans-serif;background:var(--bg);color:var(--fg);display:flex;justify-content:center}`+
		`.wrap{width:min(420px,100%%)}.hd{font-size:20px;font-weight:700;margin:0 0 2px}.sub{font-size:12.5px;color:var(--muted);margin:0 0 16px}`+
		`.seg{display:flex;gap:4px;padding:4px;border-radius:12px;background:var(--seg);margin-bottom:14px}`+
		`.seg button{flex:1;border:0;background:transparent;color:var(--muted);font:600 13.5px inherit;padding:8px 6px;border-radius:9px;cursor:pointer}`+
		`.seg button.on{background:var(--card);color:var(--fg);box-shadow:0 1px 3px rgba(0,0,0,.12)}`+
		`.card{background:var(--card);border:1px solid var(--bd);border-radius:16px;padding:16px;margin-bottom:12px}`+
		`.st{font-size:12.5px;font-weight:600;color:var(--muted);margin:0 0 12px}.row{display:flex;gap:8px}`+
		`.btn{display:block;flex:1;text-align:center;text-decoration:none;padding:11px 12px;border-radius:11px;border:0;background:var(--ac);color:#fff;font:600 14px inherit;cursor:pointer}`+
		`.btn.sec{background:transparent;color:var(--fg);border:1px solid var(--bd)}.mb{margin-bottom:8px}.muted{margin:0;font-size:13px;color:var(--muted)}`+
		`details>summary{list-style:none}details>summary::-webkit-details-marker{display:none}`+
		`textarea#in{width:100%%;min-height:104px;margin:10px 0 8px;padding:10px 12px;border-radius:11px;border:1px solid var(--bd);background:transparent;color:var(--fg);font:13px/1.45 ui-monospace,monospace;resize:vertical}`+
		`#msg{min-height:18px;font-size:13px;margin:10px 0 0;color:var(--muted)}#msg.ok{color:#30d158}#msg.err{color:var(--ac)}</style>`+
		`<div class="wrap"><h1 class="hd">%s · %s</h1><p class="sub">%s</p>%s`+
		`<div class="card"><div class="st">%s</div><div id="exp"><a id="app" class="btn mb">%s</a><div class="row"><button class="btn sec" type="button" onclick="copyTS()">%s</button><a id="dl" class="btn sec"></a></div></div><p id="emp" class="muted" hidden>%s</p><textarea id="ts" style="position:fixed;left:-9999px;top:0" readonly></textarea></div>`+
		`<div class="card"><div class="st">%s</div><label class="btn sec mb">%s<input id="fi" type="file" accept=".json,.vip,.src,.txt" hidden onchange="pickFile(this)"></label>`+
		`<details><summary class="btn sec">%s</summary><textarea id="in" placeholder="%s"></textarea><button class="btn" style="width:100%%" type="button" onclick="sendText()">%s</button></details><p id="msg"></p></div></div>`+
		`<script>const U='/t/%s',D=%s,M=document.getElementById('msg');let K=%q;`+
		`function say(t,c){M.textContent=t;M.className=c||''}`+
		`function pick(k){if(!D[k])return;K=k;say('');document.querySelectorAll('.seg button').forEach(b=>b.classList.toggle('on',b.dataset.k===k));const x=D[k],u=U+'?kind='+k+'&dl=1';document.getElementById('exp').hidden=!!x.e;document.getElementById('emp').hidden=!x.e;document.getElementById('ts').value=x.t||'';const dl=document.getElementById('dl');dl.href=u;dl.download=x.f;dl.textContent=%q+x.f;document.getElementById('app').href='muziko://transfer?url='+encodeURIComponent(location.origin+u)+'&kind='+k}`+
		`function copyTS(){const e=document.getElementById('ts');if(!e||!e.value)return;e.focus();e.select();e.setSelectionRange(0,e.value.length);try{if(!document.execCommand('copy'))throw 0;alert(%q)}catch(_){if(navigator.clipboard)navigator.clipboard.writeText(e.value).then(()=>alert(%q)).catch(()=>{})}}`+
		`async function submitRaw(v){v=(v||'').trim();if(!v){say(%q,'err');return}try{const r=await fetch(U+'?kind='+K,{method:'POST',headers:{'Content-Type':'text/plain;charset=utf-8'},body:v});const d=await r.json().catch(()=>({}));if(!r.ok)throw new Error(d.error||('HTTP '+r.status));document.getElementById('in').value='';say(%q,'ok')}catch(e){say(e.message||'Error','err')}}`+
		`function sendText(){submitRaw(document.getElementById('in').value)}`+
		`function pickFile(el){const f=el.files&&el.files[0];if(!f)return;const r=new FileReader();r.onload=()=>submitRaw(String(r.result||''));r.readAsText(f);el.value=''}pick(K);</script>`,
		html.EscapeString(tr("众乐乐", "Muziko")), html.EscapeString(tr("数据迁移", "Data Transfer")),
		html.EscapeString(tr("众乐乐", "Muziko")), html.EscapeString(tr("数据迁移", "Data Transfer")),
		html.EscapeString(tr("局域网直连 · 5 分钟有效", "Local network · Expires in 5 min")), seg.String(),
		html.EscapeString(tr("从源设备拿到本机", "Get from source device")),
		html.EscapeString(tr("在众乐乐中打开并导入", "Open in Muziko & Import")),
		html.EscapeString(tr("复制天书", "Copy Tianshu")),
		html.EscapeString(tr("源设备暂无可导出数据", "No data to export on source device")),
		html.EscapeString(tr("从本机发回源设备", "Send to source device")),
		html.EscapeString(tr("选择文件发送", "Choose File to Send")),
		html.EscapeString(tr("粘贴天书 / JSON", "Paste Tianshu / JSON")),
		html.EscapeString(tr("在此粘贴天书或 JSON", "Paste Tianshu or JSON here")),
		html.EscapeString(tr("发送到源设备", "Send to Source Device")),
		html.EscapeString(token), string(dataJSON), initKind,
		tr("下载 ", "Download "), tr("已复制天书", "Tianshu copied"), tr("已复制天书", "Tianshu copied"),
		tr("请先粘贴内容或选择文件", "Please paste or choose a file first"),
		tr("已发送到源设备，可继续切换传输其他项", "Sent to source device — you can continue transferring other items"))
}

func (s *Service) startLocalTransferServer() (net.Listener, *http.Server, error) {
	var lc net.ListenConfig
	ln, err := lc.Listen(context.Background(), "tcp4", ":0")
	if err != nil {
		ln, err = lc.Listen(context.Background(), "tcp", ":0")
	}
	if err != nil {
		return nil, nil, err
	}
	srv := &http.Server{
		ReadHeaderTimeout: 10 * time.Second,
		IdleTimeout:       30 * time.Second,
		Handler: http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			if !strings.HasPrefix(r.URL.Path, "/t/") {
				http.NotFound(w, r)
				return
			}
			s.ServeTransferHTTP(w, r, strings.TrimPrefix(r.URL.Path, "/t/"))
		}),
	}
	go func() { _ = srv.Serve(ln) }()
	return ln, srv, nil
}

// StartTransfer 启动一个 5 分钟有效的双向局域网迁移会话，返回二维码与本机直开链接。
func (s *Service) StartTransfer(kind, origin, dataFile, lang string, readOnly bool) (TransferStartResult, error) {
	kind, err := checkTransferAccess(kind, readOnly)
	if err != nil {
		return TransferStartResult{}, err
	}
	var tokBytes [16]byte
	if _, err := rand.Read(tokBytes[:]); err != nil {
		return TransferStartResult{}, err
	}
	id := hex.EncodeToString(tokBytes[:])
	sess := &transferSession{
		id:        id,
		kind:      kind,
		lang:      NormalizeLang(lang),
		dataFile:  dataFile,
		readOnly:  readOnly,
		expiresAt: time.Now().Add(transferTTL),
	}
	var lanURL, localURL string
	if origin != "" {
		u, err := url.Parse(origin)
		if err != nil || u.Host == "" {
			return TransferStartResult{}, errors.New("无效的服务地址")
		}
		localURL = strings.TrimRight(origin, "/") + "/t/" + id
		hostname := strings.ToLower(u.Hostname())
		if hostname == "127.0.0.1" || hostname == "localhost" || hostname == "::1" {
			if ip := detectLANIPv4(); ip != "" {
				host := ip
				if port := u.Port(); port != "" {
					host = net.JoinHostPort(ip, port)
				}
				lanURL = (&url.URL{Scheme: u.Scheme, Host: host, Path: "/t/" + id}).String()
			}
		} else {
			lanURL = localURL
		}
	} else {
		ln, srv, err := s.startLocalTransferServer()
		if err != nil {
			return TransferStartResult{}, fmt.Errorf("无法启动本地迁移服务: %w", err)
		}
		port := strconv.Itoa(ln.Addr().(*net.TCPAddr).Port)
		localURL = (&url.URL{Scheme: "http", Host: net.JoinHostPort("127.0.0.1", port), Path: "/t/" + id}).String()
		if ip := detectLANIPv4(); ip != "" {
			lanURL = (&url.URL{Scheme: "http", Host: net.JoinHostPort(ip, port), Path: "/t/" + id}).String()
		}
		sess.srv = srv
	}
	sess.timer = time.AfterFunc(transferTTL, func() {
		s.transfer.mu.Lock()
		if cur := s.transfer.sessions[id]; cur == sess {
			s.closeSessionLocked(cur)
			delete(s.transfer.sessions, id)
		}
		s.transfer.mu.Unlock()
	})
	s.transfer.mu.Lock()
	if s.transfer.sessions == nil {
		s.transfer.sessions = make(map[string]*transferSession)
	}
	now := time.Now()
	var oldestID string
	var oldestAt time.Time
	for sid, cur := range s.transfer.sessions {
		if now.After(cur.expiresAt) || (sess.srv != nil && cur.srv != nil) {
			s.closeSessionLocked(cur)
			delete(s.transfer.sessions, sid)
		} else if oldestID == "" || cur.expiresAt.Before(oldestAt) {
			oldestID, oldestAt = sid, cur.expiresAt
		}
	}
	if len(s.transfer.sessions) >= 16 && oldestID != "" {
		s.closeSessionLocked(s.transfer.sessions[oldestID])
		delete(s.transfer.sessions, oldestID)
	}
	s.transfer.sessions[id] = sess
	s.transfer.mu.Unlock()

	res := TransferStartResult{
		ID:        id,
		URL:       lanURL,
		LocalURL:  localURL,
		ExpiresIn: int(transferTTL.Seconds()),
		HasLan:    lanURL != "",
	}
	if lanURL != "" {
		if png, err := source.EncodeQRPNG(lanURL, 6); err == nil {
			res.QRPng = "data:image/png;base64," + base64.StdEncoding.EncodeToString(png)
		}
	}
	return res, nil
}
