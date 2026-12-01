//go:build !no_web

package web

import (
	"bytes"
	"compress/gzip"
	"crypto/sha256"
	_ "embed"
	"encoding/hex"
	"net/http"
	"strconv"
	"strings"
)

// IndexHTML 是浏览器收到的内嵌页面原文；HTTP 层提供预压缩 gzip。
//
//go:embed index.htm
var IndexHTML []byte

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
	gz           []byte
	etag         string
	contentType  string
	cacheControl string
}

var assets map[string]*staticAsset

func init() {
	assets = map[string]*staticAsset{
		"/":                     newStaticAsset(IndexHTML, "text/html; charset=utf-8", "no-cache", true),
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
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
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
		if inm := r.Header.Get("If-None-Match"); inm != "" && strings.Contains(inm, a.etag) {
			w.WriteHeader(http.StatusNotModified)
			return
		}
		body := a.raw
		if a.gz != nil && strings.Contains(r.Header.Get("Accept-Encoding"), "gzip") {
			w.Header().Set("Content-Encoding", "gzip")
			body = a.gz
		}
		w.Header().Set("Content-Length", strconv.Itoa(len(body)))
		w.WriteHeader(http.StatusOK)
		if r.Method != http.MethodHead {
			_, _ = w.Write(body)
		}
	})
}

// ServeManifest 返回 PWA 清单；当携带路径令牌前缀（如 "/secret"）时，动态替换 id/start_url/shortcuts，
// 确保 iOS/Android 添加到主屏幕后直接从 /<token> 启动而非跳回根路径。
func ServeManifest(w http.ResponseWriter, r *http.Request, prefix string) {
	if prefix == "" {
		Handler().ServeHTTP(w, r)
		return
	}
	raw := string(ManifestJSON)
	raw = strings.Replace(raw, `"id": "/"`, `"id": "`+prefix+`"`, 1)
	raw = strings.Replace(raw, `"start_url": "/"`, `"start_url": "`+prefix+`"`, 1)
	raw = strings.ReplaceAll(raw, `"url": "/?`, `"url": "`+prefix+`?`)
	w.Header().Set("Content-Type", "application/manifest+json; charset=utf-8")
	w.Header().Set("Cache-Control", "no-store")
	w.Header().Set("Referrer-Policy", "no-referrer")
	w.Header().Set("Content-Length", strconv.Itoa(len(raw)))
	w.WriteHeader(http.StatusOK)
	if r.Method != http.MethodHead {
		_, _ = w.Write([]byte(raw))
	}
}
