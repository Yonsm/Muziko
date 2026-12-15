// Package netx 为无 /etc/resolv.conf 或无标准 Linux CA 路径的环境（如 Android）
// 提供零依赖的 DNS 解析器与系统证书目录自动初始化。
package netx

import (
	"context"
	"encoding/base64"
	"errors"
	"fmt"
	"io"
	"mime"
	"net"
	"net/http"
	"net/netip"
	"net/url"
	"os"
	"runtime"
	"strings"
	"sync"
	"syscall"
	"time"
)

var streamCopyBufPool = sync.Pool{New: func() any { b := make([]byte, 8192); return &b }}

// ErrRestrictedURL 表示目标地址协议或目标主机受限。
var ErrRestrictedURL = errors.New("拒绝访问受限地址")

var cloudMetadataIP = net.IPv4(169, 254, 169, 254)

// IsBlockedProxyIP 判断目标 IP 是否属于代理最小禁止集合（回环、未指定/0.0.0.0/8、链路本地、组播与云元数据 169.254.169.254）。
// 局域网私有地址与 VPN 网段有意放行，便于家庭/内网自托管流转发。
func IsBlockedProxyIP(ip net.IP) bool {
	if ip == nil {
		return false
	}
	if ip.IsLoopback() || ip.IsUnspecified() || ip.IsLinkLocalUnicast() || ip.IsLinkLocalMulticast() || ip.IsMulticast() || ip.Equal(cloudMetadataIP) {
		return true
	}
	ip4 := ip.To4()
	return ip4 != nil && ip4[0] == 0
}

func parseHostIP(host string) net.IP {
	if addr, err := netip.ParseAddr(host); err == nil {
		return net.IP(addr.Unmap().AsSlice())
	}
	return nil
}

// ValidateProxyURL 校验媒体代理目标仅使用 http/https，且不指向本机回环或云元数据地址。
func ValidateProxyURL(ctx context.Context, u *url.URL) error {
	if err := ValidatePublicURL(ctx, u); err != nil {
		return err
	}
	host := strings.ToLower(strings.TrimSuffix(u.Hostname(), "."))
	if host == "localhost" || strings.HasSuffix(host, ".localhost") {
		return fmt.Errorf("%w: 不允许代理本机地址", ErrRestrictedURL)
	}
	if IsBlockedProxyIP(parseHostIP(host)) {
		return fmt.Errorf("%w: 不允许代理回环或元数据地址", ErrRestrictedURL)
	}
	return nil
}

// SafeProxyHTTPClient 构造用于远端音频/电台/播客流代理的 HTTP 客户端：
// 借助标准库 net.Dialer.Control 在 connect() 前校验最终解析 IP，兼顾 Happy Eyeballs 与防 DNS Rebinding。
func SafeProxyHTTPClient(headerTimeout time.Duration, maxIdle int, clientTimeout time.Duration) *http.Client {
	cli := SafeHTTPClient(headerTimeout, maxIdle, clientTimeout)
	tr := cli.Transport.(*http.Transport)
	tr.DialContext = (&net.Dialer{
		Timeout:   min(headerTimeout, 5*time.Second),
		KeepAlive: 30 * time.Second,
		Control: func(_, address string, _ syscall.RawConn) error {
			if host, _, err := net.SplitHostPort(address); err == nil && IsBlockedProxyIP(parseHostIP(host)) {
				return fmt.Errorf("%w: 不允许访问回环或元数据地址", ErrRestrictedURL)
			}
			return nil
		},
	}).DialContext
	cli.CheckRedirect = func(req *http.Request, via []*http.Request) error {
		if len(via) >= 10 {
			return errors.New("重定向次数过多")
		}
		return ValidateProxyURL(req.Context(), req.URL)
	}
	return cli
}

// EncodeStreamURL 将远端音频/电台/播客地址编码为无填充 URL-safe Base64。
func EncodeStreamURL(rawURL string) string {
	return base64.RawURLEncoding.EncodeToString([]byte(rawURL))
}

// DecodeStreamURL 解码无填充 URL-safe Base64 远端地址。
func DecodeStreamURL(encoded string) (string, error) {
	b, err := base64.RawURLEncoding.DecodeString(encoded)
	if err != nil {
		return "", err
	}
	return string(b), nil
}

// IsAllowedMediaContentType 采用白名单校验流媒体响应 Content-Type，拒绝网页、JSON、纯文本等非媒体类型。
// 空类型或 application/octet-stream 放行以兼容部分未标注 MIME 的电台/音频 CDN。
func IsAllowedMediaContentType(ct string) bool {
	ct = strings.TrimSpace(ct)
	if ct == "" {
		return true
	}
	mediaType, _, err := mime.ParseMediaType(ct)
	if err != nil {
		return false
	}
	mediaType = strings.ToLower(mediaType)
	if strings.HasPrefix(mediaType, "audio/") || strings.HasPrefix(mediaType, "video/") {
		return true
	}
	switch mediaType {
	case "application/octet-stream",
		"application/ogg",
		"application/vnd.apple.mpegurl",
		"application/x-mpegurl",
		"application/mpegurl",
		"application/dash+xml",
		"binary/octet-stream":
		return true
	}
	return false
}

// NormalizeMediaContentType 结合直链后缀修正 CDN 常见的误标或 application/octet-stream，避免 nosniff 或原生播放器拒播。
func NormalizeMediaContentType(ct, targetURL string) string {
	lowerFull := strings.ToLower(targetURL)
	lowerURL := lowerFull
	if i := strings.IndexAny(lowerURL, "?#"); i >= 0 {
		lowerURL = lowerURL[:i]
	}
	switch {
	case strings.HasSuffix(lowerURL, ".m3u8"):
		return "application/vnd.apple.mpegurl"
	case strings.HasSuffix(lowerURL, ".flac"):
		return "audio/flac"
	case strings.HasSuffix(lowerURL, ".m4a"), strings.HasSuffix(lowerURL, ".m4s"):
		return "audio/mp4"
	case strings.HasSuffix(lowerURL, ".mp3"):
		return "audio/mpeg"
	case strings.HasSuffix(lowerURL, ".ogg"), strings.HasSuffix(lowerURL, ".oga"):
		return "audio/ogg"
	case strings.HasSuffix(lowerURL, ".aac"):
		return "audio/aac"
	}
	ct = strings.TrimSpace(ct)
	if ct == "" || strings.HasPrefix(strings.ToLower(ct), "application/octet-stream") || strings.HasPrefix(strings.ToLower(ct), "binary/octet-stream") {
		if strings.Contains(lowerFull, ".m3u8") {
			return "application/vnd.apple.mpegurl"
		}
		if strings.Contains(lowerFull, ".m4s") || strings.Contains(lowerFull, ".m4a") {
			return "audio/mp4"
		}
		if strings.Contains(lowerFull, ".flac") {
			return "audio/flac"
		}
		return "audio/mpeg"
	}
	return ct
}

// CopyMediaResponse 将上游流媒体响应头与响应体透传给客户端：
// 透传 Range/ICY 头，仅在明确 Content-Length 时补全 Accept-Ranges，
// 无 Content-Length 的直播流则按块 Flush 直推以降低起播延迟。
func CopyMediaResponse(w http.ResponseWriter, resp *http.Response, targetURL string, isHead bool) {
	for _, k := range []string{"Content-Length", "Content-Range", "Accept-Ranges", "Icy-Metaint", "Icy-Name", "Icy-Br"} {
		if v := resp.Header.Get(k); v != "" {
			w.Header().Set(k, v)
		}
	}
	hasLen := w.Header().Get("Content-Length") != ""
	if w.Header().Get("Accept-Ranges") == "" && hasLen {
		w.Header().Set("Accept-Ranges", "bytes")
	}
	w.Header().Set("Content-Type", NormalizeMediaContentType(resp.Header.Get("Content-Type"), targetURL))
	w.WriteHeader(resp.StatusCode)
	if isHead {
		return
	}
	if !hasLen {
		rc := http.NewResponseController(w)
		if rc.Flush() == nil {
			bp := streamCopyBufPool.Get().(*[]byte)
			defer streamCopyBufPool.Put(bp)
			buf := *bp
			for {
				n, rerr := resp.Body.Read(buf)
				if n > 0 {
					if _, werr := w.Write(buf[:n]); werr != nil {
						return
					}
					_ = rc.Flush()
				}
				if rerr != nil {
					return
				}
			}
		}
	}
	_, _ = io.Copy(w, resp.Body)
}

// Init 在进程启动早期调用，确保纯 Go 二进制在 Android 等非标准 Linux 环境下
// 能够正常完成域名解析与 HTTPS 证书校验。
func Init() {
	initCertDir()
	initDNSResolver()
}

// ValidatePublicURL 校验目标 URL 仅使用 http/https 协议且主机非空。
func ValidatePublicURL(_ context.Context, u *url.URL) error {
	if u == nil {
		return fmt.Errorf("%w: 目标地址为空", ErrRestrictedURL)
	}
	if scheme := strings.ToLower(u.Scheme); scheme != "http" && scheme != "https" {
		return fmt.Errorf("%w: 仅允许 http 或 https 协议", ErrRestrictedURL)
	}
	if u.Hostname() == "" {
		return fmt.Errorf("%w: 主机地址为空", ErrRestrictedURL)
	}
	return nil
}

// SafeHTTPClient 构造带超时与 http/https 重定向协议校验的 HTTP 客户端。
func SafeHTTPClient(headerTimeout time.Duration, maxIdle int, clientTimeout time.Duration) *http.Client {
	tr := http.DefaultTransport.(*http.Transport).Clone()
	dt := min(headerTimeout, 5*time.Second)
	tr.DialContext = (&net.Dialer{Timeout: dt, KeepAlive: 30 * time.Second}).DialContext
	tr.TLSHandshakeTimeout = dt
	tr.ResponseHeaderTimeout = headerTimeout
	tr.IdleConnTimeout = 60 * time.Second
	if maxIdle > 0 {
		tr.MaxIdleConns = maxIdle
	}
	return &http.Client{
		Timeout:   clientTimeout,
		Transport: tr,
		CheckRedirect: func(req *http.Request, via []*http.Request) error {
			if len(via) >= 5 {
				return errors.New("重定向次数过多")
			}
			return ValidatePublicURL(req.Context(), req.URL)
		},
	}
}

func initCertDir() {
	if os.Getenv("SSL_CERT_DIR") != "" || os.Getenv("SSL_CERT_FILE") != "" {
		return
	}
	if runtime.GOOS != "linux" && runtime.GOOS != "android" {
		return
	}
	if _, err := os.Stat("/etc/ssl/certs/ca-certificates.crt"); err == nil {
		return
	}
	candidates := []string{
		"/apex/com.android.conscrypt/cacerts",
		"/system/etc/security/cacerts",
	}
	var existing []string
	for _, dir := range candidates {
		if st, err := os.Stat(dir); err == nil && st.IsDir() {
			existing = append(existing, dir)
		}
	}
	if len(existing) > 0 {
		_ = os.Setenv("SSL_CERT_DIR", strings.Join(existing, string(os.PathListSeparator)))
	}
}

func initDNSResolver() {
	if runtime.GOOS != "linux" && runtime.GOOS != "android" {
		return
	}
	if _, err := os.Stat("/etc/resolv.conf"); err == nil {
		return
	}

	servers := defaultFallbackDNS()
	net.DefaultResolver = &net.Resolver{
		PreferGo: true,
		Dial: func(ctx context.Context, network, _ string) (net.Conn, error) {
			var lastErr error
			dialer := &net.Dialer{Timeout: 2500 * time.Millisecond}
			for _, srv := range servers {
				if ctx.Err() != nil {
					return nil, ctx.Err()
				}
				conn, err := dialer.DialContext(ctx, network, srv)
				if err == nil {
					return conn, nil
				}
				lastErr = err
			}
			return nil, lastErr
		},
	}
}

func defaultFallbackDNS() []string {
	ips := []net.IP{
		net.IPv4(223, 5, 5, 5),
		net.IPv4(119, 29, 29, 29),
		net.IPv4(8, 8, 8, 8),
		net.IPv4(1, 1, 1, 1),
	}
	out := make([]string, 0, len(ips))
	for _, ip := range ips {
		out = append(out, net.JoinHostPort(ip.String(), "53"))
	}
	return out
}
