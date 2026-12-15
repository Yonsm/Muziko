//go:build !no_web

//go:generate go run gen.go

package web

import (
	"bytes"
	"compress/gzip"
	"crypto/sha256"
	_ "embed"
	"encoding/hex"
	"io"
	"net/http"
	"strconv"
	"strings"
)

// IndexHTMLGzip 是编译期拼装并预压缩（BestCompression）后的内嵌页面。
// 仅嵌入压缩包以降低常驻内存与二进制体积；不支持 gzip 的极少数客户端按需流式解压。
//
//go:embed index.htm.gz
var IndexHTMLGzip []byte

//go:embed manifest.webmanifest
var ManifestJSON []byte

//go:embed sw.js
var ServiceWorkerJS []byte

//go:embed icon.svg
var IconSVG []byte

//go:embed icon-180.png
var Icon180PNG []byte

//go:embed icon-512.png
var Icon512PNG []byte

type staticAsset struct {
	raw          []byte
	rawLen       int
	gz           []byte
	etag         string
	contentType  string
	cacheControl string
}

var assets map[string]*staticAsset

func init() {
	assets = map[string]*staticAsset{
		"/": {
			rawLen:       indexRawLen,
			gz:           IndexHTMLGzip,
			etag:         indexETag,
			contentType:  "text/html; charset=utf-8",
			cacheControl: "no-cache",
		},
		"/manifest.webmanifest": newStaticAsset(ManifestJSON, "application/manifest+json; charset=utf-8", "no-cache", true),
		"/sw.js":                newStaticAsset(ServiceWorkerJS, "application/javascript; charset=utf-8", "no-cache", true),
		"/icon.svg":             newStaticAsset(IconSVG, "image/svg+xml; charset=utf-8", "public, max-age=86400", true),
		"/icon-180.png":         newStaticAsset(Icon180PNG, "image/png", "public, max-age=86400", false),
		"/icon-512.png":         newStaticAsset(Icon512PNG, "image/png", "public, max-age=86400", false),
	}
	assets["/index.htm"] = assets["/"]
	assets["/apple-touch-icon.png"] = assets["/icon-180.png"]
}

func newStaticAsset(raw []byte, contentType, cacheControl string, compress bool) *staticAsset {
	sum := sha256.Sum256(raw)
	etag := `W/"` + hex.EncodeToString(sum[:8]) + `"`
	var gzBytes []byte
	if compress && len(raw) > 256 {
		var buf bytes.Buffer
		if gw, err := gzip.NewWriterLevel(&buf, gzip.BestCompression); err == nil {
			_, _ = gw.Write(raw)
			_ = gw.Close()
			if buf.Len() < len(raw) {
				gzBytes = buf.Bytes()
			}
		}
	}
	return &staticAsset{
		raw:          raw,
		rawLen:       len(raw),
		gz:           gzBytes,
		etag:         etag,
		contentType:  contentType,
		cacheControl: cacheControl,
	}
}

// Enabled 表示当前二进制已编入内嵌 Web 页面。
const Enabled = true

// Handler 返回提供内嵌 PWA 网页播放器的 HTTP 处理器（支持预压缩 gzip 与 ETag 304）。
func Handler() http.Handler {
	return http.HandlerFunc(serveStatic)
}

func serveStatic(w http.ResponseWriter, r *http.Request) {
	if r.URL.Path == "/manifest.webmanifest" {
		ServeManifest(w, r, "")
		return
	}
	a, ok := assets[r.URL.Path]
	if !ok {
		http.NotFound(w, r)
		return
	}
	w.Header().Set("Content-Type", a.contentType)
	w.Header().Set("Cache-Control", a.cacheControl)
	w.Header().Set("ETag", a.etag)
	w.Header().Set("Referrer-Policy", "no-referrer")
	w.Header().Set("X-Frame-Options", "DENY")
	w.Header().Set("Content-Security-Policy", "frame-ancestors 'none'")
	if a.gz != nil {
		w.Header().Add("Vary", "Accept-Encoding")
	}
	if etagMatch(r.Header.Get("If-None-Match"), a.etag) {
		w.WriteHeader(http.StatusNotModified)
		return
	}
	if a.gz != nil && strings.Contains(r.Header.Get("Accept-Encoding"), "gzip") {
		w.Header().Set("Content-Encoding", "gzip")
		w.Header().Set("Content-Length", strconv.Itoa(len(a.gz)))
		w.WriteHeader(http.StatusOK)
		if r.Method != http.MethodHead {
			_, _ = w.Write(a.gz)
		}
		return
	}
	w.Header().Set("Content-Length", strconv.Itoa(a.rawLen))
	w.WriteHeader(http.StatusOK)
	if r.Method == http.MethodHead {
		return
	}
	if a.raw != nil {
		_, _ = w.Write(a.raw)
		return
	}
	if gr, err := gzip.NewReader(bytes.NewReader(a.gz)); err == nil {
		_, _ = io.Copy(w, gr)
		_ = gr.Close()
	}
}

func etagMatch(inm, etag string) bool {
	if inm == "" || etag == "" {
		return false
	}
	want := strings.TrimPrefix(etag, "W/")
	for _, tag := range strings.Split(inm, ",") {
		t := strings.TrimSpace(tag)
		if t == "*" || strings.TrimPrefix(t, "W/") == want {
			return true
		}
	}
	return false
}

func isZhManifestRequest(r *http.Request) bool {
	raw := strings.TrimSpace(r.URL.Query().Get("lang"))
	if raw == "" {
		raw = r.Header.Get("Accept-Language")
	}
	first := strings.ToLower(strings.TrimSpace(strings.Split(strings.Split(raw, ",")[0], ";")[0]))
	return first == "" || first == "zh" || strings.HasPrefix(first, "zh-") || strings.HasPrefix(first, "zh_")
}

var manifestEnReplacer = strings.NewReplacer(
	`"name": "众乐乐"`, `"name": "Muziko"`,
	`"short_name": "众乐乐"`, `"short_name": "Muziko"`,
	`"description": "独乐乐 · 不如众乐乐"`, `"description": "One World · One Rhythm"`,
	`"lang": "zh-CN"`, `"lang": "en"`,
	`"name": "发现", "short_name": "发现"`, `"name": "Discover", "short_name": "Discover"`,
	`"name": "曲库", "short_name": "曲库"`, `"name": "Library", "short_name": "Library"`,
	`"name": "电台", "short_name": "电台"`, `"name": "Radio", "short_name": "Radio"`,
)

// ServeManifest 返回 PWA 清单；支持按 ?lang= 或 Accept-Language 切换中英文，
// 并在携带路径令牌前缀（如 "/secret"）时动态替换 id/start_url/shortcuts，
// 确保 iOS/Android 添加到主屏幕后直接从 /<token> 启动而非跳回根路径。
func ServeManifest(w http.ResponseWriter, r *http.Request, prefix string) {
	raw := string(ManifestJSON)
	if !isZhManifestRequest(r) {
		raw = manifestEnReplacer.Replace(raw)
	}
	cacheControl := "no-cache"
	if prefix != "" {
		cacheControl = "no-store"
		raw = strings.Replace(raw, `"id": "/"`, `"id": "`+prefix+`"`, 1)
		raw = strings.Replace(raw, `"start_url": "/"`, `"start_url": "`+prefix+`"`, 1)
		raw = strings.ReplaceAll(raw, `"url": "/?`, `"url": "`+prefix+`?`)
	}
	w.Header().Set("Content-Type", "application/manifest+json; charset=utf-8")
	w.Header().Set("Cache-Control", cacheControl)
	w.Header().Set("Vary", "Accept-Language")
	w.Header().Set("Referrer-Policy", "no-referrer")
	w.Header().Set("X-Frame-Options", "DENY")
	w.Header().Set("Content-Security-Policy", "frame-ancestors 'none'")
	w.Header().Set("Content-Length", strconv.Itoa(len(raw)))
	w.WriteHeader(http.StatusOK)
	if r.Method != http.MethodHead {
		_, _ = w.Write([]byte(raw))
	}
}
