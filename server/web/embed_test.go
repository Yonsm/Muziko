//go:build !no_web

package web

import (
	"bytes"
	"compress/gzip"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
)

func decompressIndexHTML(t *testing.T) string {
	t.Helper()
	gr, err := gzip.NewReader(bytes.NewReader(IndexHTMLGzip))
	if err != nil {
		t.Fatalf("gzip.NewReader: %v", err)
	}
	defer gr.Close()

	raw, err := io.ReadAll(gr)
	if err != nil {
		t.Fatalf("read gzipped html: %v", err)
	}
	if len(raw) != indexRawLen {
		t.Fatalf("raw length mismatch: got %d, want %d", len(raw), indexRawLen)
	}
	return string(raw)
}

func TestIndexHTMLAssembly(t *testing.T) {
	html := decompressIndexHTML(t)
	lower := strings.ToLower(html)

	if strings.Contains(html, "@MUZIKO_CSS") || strings.Contains(html, "@MUZIKO_JS") {
		t.Fatal("assembled HTML still contains unresolved placeholders")
	}
	if !strings.HasPrefix(strings.TrimSpace(lower), "<!doctype html>") {
		t.Fatal("assembled HTML missing doctype")
	}
	if !strings.HasSuffix(strings.TrimSpace(lower), "</html>") {
		t.Fatal("assembled HTML missing closing </html>")
	}
	if !strings.Contains(html, "'use strict'") {
		t.Fatal("assembled HTML missing strict mode")
	}
	if got := strings.Count(lower, "<style>"); got != 1 || strings.Count(lower, "</style>") != 1 {
		t.Fatalf("unexpected <style> pair count: open=%d close=%d", got, strings.Count(lower, "</style>"))
	}
	if open, close := strings.Count(lower, "<script>"), strings.Count(lower, "</script>"); open != close || open < 1 {
		t.Fatalf("mismatched <script> tags: open=%d close=%d", open, close)
	}
}

// TestIndexHTMLFreshness 校验 src/ 下骨架与所有分片内容均已最新拼入 index.htm.gz，
// 防止新增分片漏登记或改完源码忘跑 go generate。
func TestIndexHTMLFreshness(t *testing.T) {
	html := decompressIndexHTML(t)

	shellBytes, err := os.ReadFile("src/shell.htm")
	if err != nil {
		t.Fatalf("read src/shell.htm: %v", err)
	}
	shellStr := strings.ReplaceAll(string(shellBytes), "\r\n", "\n")
	for _, seg := range strings.Split(strings.ReplaceAll(shellStr, "/* @MUZIKO_CSS */\n", "/* @MUZIKO_JS */\n"), "/* @MUZIKO_JS */\n") {
		if !strings.Contains(html, seg) {
			t.Fatal("src/shell.htm 内容与 index.htm.gz 不一致，请运行 go generate ./web")
		}
	}

	for _, dir := range []struct {
		path string
		ext  string
	}{
		{"src/css", ".css"},
		{"src/js", ".js"},
	} {
		entries, err := os.ReadDir(dir.path)
		if err != nil {
			t.Fatalf("read %s: %v", dir.path, err)
		}
		for _, e := range entries {
			if e.IsDir() || filepath.Ext(e.Name()) != dir.ext {
				continue
			}
			fullPath := filepath.Join(dir.path, e.Name())
			data, err := os.ReadFile(fullPath)
			if err != nil {
				t.Fatalf("read %s: %v", fullPath, err)
			}
			marker := "/* === " + filepath.ToSlash(strings.TrimPrefix(fullPath, "src/")) + " === */"
			if !strings.Contains(html, marker) {
				t.Fatalf("%s 未出现在 index.htm.gz 中（漏登记或未重新运行 go generate）", fullPath)
			}
			norm := strings.ReplaceAll(string(data), "\r\n", "\n")
			if !strings.Contains(html, norm) {
				t.Fatalf("%s 内容与 index.htm.gz 不一致，请运行 go generate ./web", fullPath)
			}
		}
	}
}

func TestHandlerGzipPlainHeadAnd304(t *testing.T) {
	h := Handler()

	// 1. gzip 客户端直接拿到预压缩包
	req := httptest.NewRequest(http.MethodGet, "/", nil)
	req.Header.Set("Accept-Encoding", "gzip, deflate")
	rec := httptest.NewRecorder()
	h.ServeHTTP(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("gzip GET status = %d, want 200", rec.Code)
	}
	if rec.Header().Get("Content-Encoding") != "gzip" {
		t.Fatalf("expected Content-Encoding: gzip, got %q", rec.Header().Get("Content-Encoding"))
	}
	if rec.Header().Get("ETag") != indexETag {
		t.Fatalf("ETag = %q, want %q", rec.Header().Get("ETag"), indexETag)
	}
	if !bytes.Equal(rec.Body.Bytes(), IndexHTMLGzip) {
		t.Fatal("gzip response body does not match IndexHTMLGzip")
	}

	// 2. ETag 命中返回 304（含强 ETag 与多值列表兼容）
	for _, inm := range []string{indexETag, strings.TrimPrefix(indexETag, "W/"), `"other", ` + strings.TrimPrefix(indexETag, "W/"), "*"} {
		req304 := httptest.NewRequest(http.MethodGet, "/index.htm", nil)
		req304.Header.Set("If-None-Match", inm)
		rec304 := httptest.NewRecorder()
		h.ServeHTTP(rec304, req304)
		if rec304.Code != http.StatusNotModified {
			t.Fatalf("If-None-Match=%q status = %d, want 304", inm, rec304.Code)
		}
	}

	// 3. 不支持 gzip 的客户端按需流式解压
	reqPlain := httptest.NewRequest(http.MethodGet, "/", nil)
	recPlain := httptest.NewRecorder()
	h.ServeHTTP(recPlain, reqPlain)
	if recPlain.Code != http.StatusOK {
		t.Fatalf("plain GET status = %d, want 200", recPlain.Code)
	}
	if recPlain.Header().Get("Content-Encoding") != "" {
		t.Fatalf("unexpected Content-Encoding: %q", recPlain.Header().Get("Content-Encoding"))
	}
	if recPlain.Header().Get("Content-Length") != strconv.Itoa(indexRawLen) {
		t.Fatalf("plain Content-Length = %q, want %d", recPlain.Header().Get("Content-Length"), indexRawLen)
	}
	if recPlain.Body.Len() != indexRawLen {
		t.Fatalf("plain body len = %d, want %d", recPlain.Body.Len(), indexRawLen)
	}

	// 4. HEAD 返回长度且空响应体
	reqHead := httptest.NewRequest(http.MethodHead, "/", nil)
	recHead := httptest.NewRecorder()
	h.ServeHTTP(recHead, reqHead)
	if recHead.Code != http.StatusOK || recHead.Body.Len() != 0 {
		t.Fatalf("HEAD status=%d bodyLen=%d", recHead.Code, recHead.Body.Len())
	}
	if recHead.Header().Get("Content-Length") != strconv.Itoa(indexRawLen) {
		t.Fatalf("HEAD Content-Length = %q, want %d", recHead.Header().Get("Content-Length"), indexRawLen)
	}
}

func TestServeManifestLocalization(t *testing.T) {
	type shortcut struct {
		Name      string `json:"name"`
		ShortName string `json:"short_name"`
		URL       string `json:"url"`
	}
	type manifestDoc struct {
		ID          string     `json:"id"`
		Name        string     `json:"name"`
		ShortName   string     `json:"short_name"`
		Description string     `json:"description"`
		Lang        string     `json:"lang"`
		StartURL    string     `json:"start_url"`
		Shortcuts   []shortcut `json:"shortcuts"`
	}

	parse := func(rec *httptest.ResponseRecorder) manifestDoc {
		t.Helper()
		if rec.Code != http.StatusOK {
			t.Fatalf("status = %d, want 200: %s", rec.Code, rec.Body.String())
		}
		if vary := rec.Header().Get("Vary"); !strings.Contains(vary, "Accept-Language") {
			t.Fatalf("Vary = %q, want Accept-Language", vary)
		}
		var doc manifestDoc
		if err := json.Unmarshal(rec.Body.Bytes(), &doc); err != nil {
			t.Fatalf("invalid manifest JSON: %v\n%s", err, rec.Body.String())
		}
		return doc
	}

	// 1. 默认中文
	rec := httptest.NewRecorder()
	ServeManifest(rec, httptest.NewRequest(http.MethodGet, "/manifest.webmanifest", nil), "")
	zh := parse(rec)
	if zh.Name != "众乐乐" || zh.ShortName != "众乐乐" || zh.Lang != "zh-CN" || zh.Description != "独乐乐 · 不如众乐乐" {
		t.Fatalf("unexpected zh manifest: %+v", zh)
	}
	if len(zh.Shortcuts) != 3 || zh.Shortcuts[0].Name != "发现" || zh.Shortcuts[1].Name != "曲库" || zh.Shortcuts[2].Name != "电台" {
		t.Fatalf("unexpected zh shortcuts: %+v", zh.Shortcuts)
	}

	// 2. Accept-Language 回退英文
	reqEnHeader := httptest.NewRequest(http.MethodGet, "/manifest.webmanifest", nil)
	reqEnHeader.Header.Set("Accept-Language", "en-US,en;q=0.9,zh-CN;q=0.8")
	rec = httptest.NewRecorder()
	ServeManifest(rec, reqEnHeader, "")
	en := parse(rec)
	if en.Name != "Muziko" || en.ShortName != "Muziko" || en.Lang != "en" || en.Description != "One World · One Rhythm" {
		t.Fatalf("unexpected en manifest: %+v", en)
	}
	if len(en.Shortcuts) != 3 || en.Shortcuts[0].Name != "Discover" || en.Shortcuts[1].Name != "Library" || en.Shortcuts[2].Name != "Radio" {
		t.Fatalf("unexpected en shortcuts: %+v", en.Shortcuts)
	}

	// 3. ?lang=en 优先于 Accept-Language: zh-CN，且兼容令牌前缀与 Handler() 直调
	reqOverrideEn := httptest.NewRequest(http.MethodGet, "/manifest.webmanifest?v=14&lang=en", nil)
	reqOverrideEn.Header.Set("Accept-Language", "zh-CN,zh;q=0.9")
	rec = httptest.NewRecorder()
	ServeManifest(rec, reqOverrideEn, "/tok123")
	tokEn := parse(rec)
	if tokEn.ID != "/tok123" || tokEn.StartURL != "/tok123" || tokEn.Name != "Muziko" || !strings.HasPrefix(tokEn.Shortcuts[0].URL, "/tok123?tab=") {
		t.Fatalf("unexpected prefixed en manifest: %+v", tokEn)
	}

	// 4. ?lang=zh-CN 优先于 Accept-Language: en-US
	reqOverrideZh := httptest.NewRequest(http.MethodGet, "/manifest.webmanifest?lang=zh-CN", nil)
	reqOverrideZh.Header.Set("Accept-Language", "en-US,en;q=0.9")
	rec = httptest.NewRecorder()
	Handler().ServeHTTP(rec, reqOverrideZh)
	overrideZh := parse(rec)
	if overrideZh.Name != "众乐乐" || overrideZh.Lang != "zh-CN" {
		t.Fatalf("unexpected handler ?lang=zh-CN manifest: %+v", overrideZh)
	}
}

func TestShellHeadFirstFrameSync(t *testing.T) {
	html := decompressIndexHTML(t)
	headEnd := strings.Index(html, "</head>")
	if headEnd < 0 {
		t.Fatal("missing </head> in assembled HTML")
	}
	head := html[:headEnd]
	for _, needle := range []string{
		`/^en\b/i`,
		`/^zh\b/i`,
		`document.title`,
		`apple-mobile-web-app-title`,
		`manifestLink`,
		`'/manifest.webmanifest?v=14&lang='`,
		`isZh ? 'zh' : 'en'`,
	} {
		if !strings.Contains(head, needle) {
			t.Fatalf("<head> missing first-frame sync token %q", needle)
		}
	}
	if strings.Index(head, `<title>众乐乐</title>`) > strings.Index(head, `document.title = brand`) {
		t.Fatal("<title> must appear before first-frame sync script in <head>")
	}
	if strings.Index(head, `name="apple-mobile-web-app-title"`) > strings.Index(head, `document.title = brand`) {
		t.Fatal("apple-mobile-web-app-title meta must appear before first-frame sync script in <head>")
	}
	coreBytes, err := os.ReadFile("src/js/01-core.js")
	if err != nil {
		t.Fatalf("read src/js/01-core.js: %v", err)
	}
	core := string(coreBytes)
	if !strings.Contains(core, `/^en\b/i`) || !strings.Contains(core, `/^zh\b/i`) {
		t.Fatal("01-core.js must use /^en\\b/i and /^zh\\b/i for ?lang= consistency")
	}
	sw := string(ServiceWorkerJS)
	if !strings.Contains(sw, `<html lang="zh-CN">`) || !strings.Contains(sw, `<html lang="en">`) || !strings.Contains(sw, "Retry") {
		t.Fatal("sw.js OFFLINE_HTML must localize both zh-CN and en")
	}
}
