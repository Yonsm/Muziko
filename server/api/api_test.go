package api

import (
	"bytes"
	"compress/gzip"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"muziko/config"
	"muziko/library"
	"muziko/netx"
	"muziko/service"
	"muziko/source"
	"muziko/web"
)

func newTestHandler(t *testing.T) *Handler {
	t.Helper()
	tmpDir := t.TempDir()
	cfg := config.Config{
		Profile:    "standard",
		CacheMB:    8,
		DataFile:   filepath.Join(tmpDir, "muziko.json"),
		MaxClients: 16,
	}
	store := library.New(tmpDir, 1000)
	_, _ = store.Scan()

	reg := source.NewOnlineRegistry()
	rad := source.NewRadioService()
	pod := source.NewPodcastService()
	svc := service.New(cfg, store, reg, rad, pod)
	return NewHandler(cfg, svc)
}

func TestTokenAuthAndMultiUser(t *testing.T) {
	// 1. 默认无 --token 可自由访问
	srvNoTok := newTestHandler(t)
	rec := httptest.NewRecorder()
	srvNoTok.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/", nil))
	wantRootCode := http.StatusOK
	if !web.Enabled {
		wantRootCode = http.StatusNotFound
	}
	if rec.Code != wantRootCode {
		t.Fatalf("无认证模式访问 / 返回 %d，期望 %d", rec.Code, wantRootCode)
	}

	// 2. 兼容单口令 --token secret123（等价于 :secret123）
	srvTok := newTestHandler(t)
	srvTok.cfg.Token = "secret123"
	h := srvTok

	// 未带密码访问 / 返回 401 并带 Basic 挑战头；/api/health 返回 401 且不带挑战头
	rec = httptest.NewRecorder()
	h.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/", nil))
	if rec.Code != http.StatusUnauthorized || !strings.HasPrefix(rec.Header().Get("WWW-Authenticate"), "Basic ") {
		t.Fatalf("未认证访问 / 应返回 401 并带 Basic 挑战头，实际 %d %q", rec.Code, rec.Header().Get("WWW-Authenticate"))
	}
	rec = httptest.NewRecorder()
	h.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/api/health", nil))
	if rec.Code != http.StatusUnauthorized || rec.Header().Get("WWW-Authenticate") != "" {
		t.Fatalf("未认证访问 /api/health 应返回 401 且不含 WWW-Authenticate，实际 %d %q", rec.Code, rec.Header().Get("WWW-Authenticate"))
	}

	// PWA 资源免认证放行（仅启用内嵌 Web 时返回 200）
	if web.Enabled {
		for _, p := range []string{"/manifest.webmanifest", "/apple-touch-icon.png", "/icon-512.png"} {
			rec = httptest.NewRecorder()
			h.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, p, nil))
			if rec.Code != http.StatusOK {
				t.Fatalf("PWA 资源 %s 应返回 200，实际 %d", p, rec.Code)
			}
		}

		// /?secret123 直接返回 200 页面（无 Cookie、无重定向）
		rec = httptest.NewRecorder()
		h.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/?secret123", nil))
		if rec.Code != http.StatusOK || len(rec.Result().Cookies()) != 0 || !strings.Contains(rec.Body.String(), "<html") {
			t.Fatalf("/?secret123 应直接返回 200 页面且无 Cookie，实际 %d cookies=%d", rec.Code, len(rec.Result().Cookies()))
		}
	}

	// ?auth=secret123 与 HTTP Basic (:secret123) 均可通过
	rec = httptest.NewRecorder()
	h.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/api/health?auth=secret123", nil))
	if rec.Code != http.StatusOK || !strings.Contains(rec.Body.String(), `"user":""`) {
		t.Fatalf("/api/health?auth=secret123 应返回 200，实际 %d %s", rec.Code, rec.Body.String())
	}

	req := httptest.NewRequest(http.MethodGet, "/api/health", nil)
	req.SetBasicAuth("", "secret123")
	rec = httptest.NewRecorder()
	h.ServeHTTP(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("HTTP Basic 默认用户应返回 200，实际 %d", rec.Code)
	}

	// 3. 多用户模式：--token alice:abc,bob:xyz
	srvMulti := newTestHandler(t)
	srvMulti.cfg.Token = "alice:abc,bob:xyz"
	hm := srvMulti

	// 未带密码、密码错误或密码不在首段均返回 401
	for _, p := range []string{"/", "/alice", "/alice?wrong", "/alice?tab=online&abc"} {
		rec = httptest.NewRecorder()
		hm.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, p, nil))
		if rec.Code != http.StatusUnauthorized {
			t.Fatalf("访问 %s 应返回 401，实际 %d", p, rec.Code)
		}
	}

	// /alice?abc 与 /alice?abc&tab=online 直接返回 200 页面（无 Cookie、无重定向）
	if web.Enabled {
		for _, p := range []string{"/alice?abc", "/alice?abc&tab=online&lang=en"} {
			rec = httptest.NewRecorder()
			hm.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, p, nil))
			if rec.Code != http.StatusOK || len(rec.Result().Cookies()) != 0 || !strings.Contains(rec.Body.String(), "<html") {
				t.Fatalf("%s 应直接返回 200 页面，实际 %d", p, rec.Code)
			}
		}
	}

	// ?auth=alice:abc 返回 user=alice
	rec = httptest.NewRecorder()
	hm.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/api/health?auth=alice:abc", nil))
	if rec.Code != http.StatusOK || !strings.Contains(rec.Body.String(), `"user":"alice"`) {
		t.Fatalf("?auth=alice:abc 应返回 user=alice，实际 %d %s", rec.Code, rec.Body.String())
	}

	// HTTP Basic (bob:xyz) 认证通过
	req = httptest.NewRequest(http.MethodGet, "/api/health", nil)
	req.SetBasicAuth("bob", "xyz")
	rec = httptest.NewRecorder()
	hm.ServeHTTP(rec, req)
	if rec.Code != http.StatusOK || !strings.Contains(rec.Body.String(), `"user":"bob"`) {
		t.Fatalf("HTTP Basic bob 应返回 user=bob，实际 %d %s", rec.Code, rec.Body.String())
	}

	// HTTP Basic (bob:xyz) 访问 / 自动重定向到 /bob
	req = httptest.NewRequest(http.MethodGet, "/", nil)
	req.SetBasicAuth("bob", "xyz")
	rec = httptest.NewRecorder()
	hm.ServeHTTP(rec, req)
	if rec.Code != http.StatusFound || rec.Header().Get("Location") != "/bob" {
		t.Fatalf("HTTP Basic bob 访问 / 应重定向到 /bob，实际 %d %q", rec.Code, rec.Header().Get("Location"))
	}

	// HTTP Basic (bob:xyz) 访问 /bob 返回 200 页面
	if web.Enabled {
		req = httptest.NewRequest(http.MethodGet, "/bob", nil)
		req.SetBasicAuth("bob", "xyz")
		rec = httptest.NewRecorder()
		hm.ServeHTTP(rec, req)
		if rec.Code != http.StatusOK || !strings.Contains(rec.Body.String(), "<html") {
			t.Fatalf("HTTP Basic bob 访问 /bob 应返回 200 页面，实际 %d", rec.Code)
		}
	}

	// 跨用户访问 /bob 返回 401 触发 Basic 重新鉴权切换用户
	srvMulti.cfg.Token = ":rootpass,alice:abc,bob:xyz"
	for _, cred := range [][2]string{{"alice", "abc"}, {"", "rootpass"}} {
		req = httptest.NewRequest(http.MethodGet, "/bob", nil)
		req.SetBasicAuth(cred[0], cred[1])
		rec = httptest.NewRecorder()
		hm.ServeHTTP(rec, req)
		if rec.Code != http.StatusUnauthorized || !strings.HasPrefix(rec.Header().Get("WWW-Authenticate"), "Basic ") {
			t.Fatalf("HTTP Basic %q 访问 /bob 应返回 401 触发重新鉴权，实际 %d", cred[0], rec.Code)
		}
	}

	// 访问 /_：命名用户返回 401 触发切回默认用户，空用户名认证后自动重定向到 /
	req = httptest.NewRequest(http.MethodGet, "/_", nil)
	req.SetBasicAuth("bob", "xyz")
	rec = httptest.NewRecorder()
	hm.ServeHTTP(rec, req)
	if rec.Code != http.StatusUnauthorized || !strings.HasPrefix(rec.Header().Get("WWW-Authenticate"), "Basic ") {
		t.Fatalf("HTTP Basic bob 访问 /_ 应返回 401 触发重新鉴权，实际 %d", rec.Code)
	}
	req = httptest.NewRequest(http.MethodGet, "/_", nil)
	req.SetBasicAuth("", "rootpass")
	rec = httptest.NewRecorder()
	hm.ServeHTTP(rec, req)
	if rec.Code != http.StatusFound || rec.Header().Get("Location") != "/" {
		t.Fatalf("HTTP Basic 空用户名访问 /_ 应重定向到 /，实际 %d %q", rec.Code, rec.Header().Get("Location"))
	}
}

func TestVIPTokenStateLifecycle(t *testing.T) {
	srv := newTestHandler(t)
	cfg, err := source.Parse([]byte(`{"online":[{"en":"alpha","name":"甲源","login":{"url":"https://example.invalid/login","keys":["SID"]},"ops":{}}]}`))
	if err != nil {
		t.Fatalf("解析测试音源失败: %v", err)
	}
	source.Apply(cfg, srv.svc.Providers, srv.svc.Radios, srv.svc.Podcasts, nil)
	h := srv

	// 1. 初始无令牌 -> tokenState = none
	rec := httptest.NewRecorder()
	h.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/api/vip", nil))
	if rec.Code != http.StatusOK || !strings.Contains(rec.Body.String(), `"loggedIn":false`) || !strings.Contains(rec.Body.String(), `"tokenState":"none"`) {
		t.Fatalf("初始 /api/vip 应返回未登录且 tokenState=none，实际 %d %s", rec.Code, rec.Body.String())
	}

	// 2. 配置令牌但尚未使用 -> tokenState = untested
	body := `{"cookie":"SID=demo_tok_val","nickname":"测试账号"}`
	req := httptest.NewRequest(http.MethodPost, "/api/vip/alpha", strings.NewReader(body))
	req.Header.Set("Content-Type", "application/json")
	rec = httptest.NewRecorder()
	h.ServeHTTP(rec, req)
	if rec.Code != http.StatusOK || !strings.Contains(rec.Body.String(), `"loggedIn":true`) || !strings.Contains(rec.Body.String(), `"tokenState":"untested"`) {
		t.Fatalf("POST /api/vip/alpha 响应异常: %d %s", rec.Code, rec.Body.String())
	}

	// 3. 模拟一次实际取链成功 -> tokenState = valid；失败 -> tokenState = invalid
	p, ok := srv.svc.Providers.Get("alpha")
	if !ok {
		t.Fatalf("未找到已注册的测试音源 alpha")
	}
	p.RecordTokenResult(true, "")
	rec = httptest.NewRecorder()
	h.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/api/vip", nil))
	if rec.Code != http.StatusOK || !strings.Contains(rec.Body.String(), `"tokenState":"valid"`) {
		t.Fatalf("取链成功后应返回 tokenState=valid，实际 %d %s", rec.Code, rec.Body.String())
	}

	p.RecordTokenResult(false, "试听拦截")
	rec = httptest.NewRecorder()
	h.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/api/vip", nil))
	if rec.Code != http.StatusOK || !strings.Contains(rec.Body.String(), `"tokenState":"invalid"`) || !strings.Contains(rec.Body.String(), "试听拦截") {
		t.Fatalf("取链失败后应返回 tokenState=invalid，实际 %d %s", rec.Code, rec.Body.String())
	}

	// 4. 退出后恢复 tokenState = none
	rec = httptest.NewRecorder()
	h.ServeHTTP(rec, httptest.NewRequest(http.MethodDelete, "/api/vip/alpha", nil))
	if rec.Code != http.StatusOK || !strings.Contains(rec.Body.String(), `"loggedIn":false`) || !strings.Contains(rec.Body.String(), `"tokenState":"none"`) {
		t.Fatalf("DELETE /api/vip/alpha 应返回未登录且 tokenState=none，实际 %d %s", rec.Code, rec.Body.String())
	}
}

func TestUserDataEndpoints(t *testing.T) {
	srv := newTestHandler(t)
	h := srv

	// 1. 初始无文件 -> 返回 {} 且带 X-Muziko-Empty: 1
	rec := httptest.NewRecorder()
	h.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/api/userdata", nil))
	if rec.Code != http.StatusOK || rec.Header().Get("X-Muziko-Empty") != "1" || strings.TrimSpace(rec.Body.String()) != "{}" {
		t.Fatalf("初始 GET /api/userdata 异常: %d %q %s", rec.Code, rec.Header().Get("X-Muziko-Empty"), rec.Body.String())
	}

	// 2. 默认用户 PUT/GET 读写 muziko.json（不再混入 accounts，会员凭据独立收口于 muziko.vip）
	payload := `{"theme":"dark","playlists":[{"id":"fav","name":"我的收藏","items":[]}]}`
	req := httptest.NewRequest(http.MethodPut, "/api/userdata", strings.NewReader(payload))
	rec = httptest.NewRecorder()
	h.ServeHTTP(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("默认用户 PUT /api/userdata 应成功，实际 %d %s", rec.Code, rec.Body.String())
	}
	rec = httptest.NewRecorder()
	h.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/api/userdata", nil))
	if rec.Code != http.StatusOK || !strings.Contains(rec.Body.String(), `"theme":"dark"`) {
		t.Fatalf("GET /api/userdata 应原样返回保存的数据，实际 %d %s", rec.Code, rec.Body.String())
	}

	// 3. 多用户数据文件隔离（alice.muziko.json 与默认 muziko.json 互不影响）
	srv.cfg.Token = ":rootpass,alice:abc"
	req = httptest.NewRequest(http.MethodPut, "/api/userdata", strings.NewReader(`{"theme":"alice_only"}`))
	req.SetBasicAuth("alice", "abc")
	rec = httptest.NewRecorder()
	h.ServeHTTP(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("alice PUT /api/userdata 应成功，实际 %d", rec.Code)
	}

	req = httptest.NewRequest(http.MethodGet, "/api/userdata", nil)
	req.SetBasicAuth("alice", "abc")
	rec = httptest.NewRecorder()
	h.ServeHTTP(rec, req)
	if rec.Code != http.StatusOK || !strings.Contains(rec.Body.String(), "alice_only") {
		t.Fatalf("alice GET /api/userdata 应读到 alice.muziko.json，实际 %d %s", rec.Code, rec.Body.String())
	}

	req = httptest.NewRequest(http.MethodGet, "/api/userdata", nil)
	req.SetBasicAuth("", "rootpass")
	rec = httptest.NewRecorder()
	h.ServeHTTP(rec, req)
	if rec.Code != http.StatusOK || !strings.Contains(rec.Body.String(), `"theme":"dark"`) || strings.Contains(rec.Body.String(), "alice_only") {
		t.Fatalf("默认用户应仍读到 muziko.json，实际 %d %s", rec.Code, rec.Body.String())
	}
}

func TestCentralizedNosniffAndJSONGzip(t *testing.T) {
	srv := newTestHandler(t)
	h := srv

	// 1. 大 JSON 响应（>=512B）：应启用 gzip 与中心化 nosniff
	bigPayload := map[string]any{"theme": "obsidian", "pad": strings.Repeat("muziko-", 120)}
	rawBody, _ := json.Marshal(bigPayload)
	putReq := httptest.NewRequest(http.MethodPut, "/api/userdata", bytes.NewReader(rawBody))
	putRec := httptest.NewRecorder()
	h.ServeHTTP(putRec, putReq)
	if putRec.Code != http.StatusOK {
		t.Fatalf("PUT /api/userdata 返回 %d: %s", putRec.Code, putRec.Body.String())
	}

	req := httptest.NewRequest(http.MethodGet, "/api/userdata", nil)
	req.Header.Set("Accept-Encoding", "gzip")
	rec := httptest.NewRecorder()
	h.ServeHTTP(rec, req)

	if rec.Code != http.StatusOK {
		t.Fatalf("GET /api/userdata 返回 %d", rec.Code)
	}
	if got := rec.Header().Get("X-Content-Type-Options"); got != "nosniff" {
		t.Fatalf("期望中心化响应头 X-Content-Type-Options=nosniff，实际 %q", got)
	}
	if got := rec.Header().Get("Content-Encoding"); got != "gzip" {
		t.Fatalf("大 JSON 带 Accept-Encoding: gzip 应返回 gzip，实际 %q", got)
	}
	gr, err := gzip.NewReader(rec.Body)
	if err != nil {
		t.Fatalf("解压 gzip 响应失败: %v", err)
	}
	defer gr.Close()
	raw, err := io.ReadAll(gr)
	if err != nil {
		t.Fatalf("读取 gzip 响应失败: %v", err)
	}
	var obj map[string]any
	if err := json.Unmarshal(raw, &obj); err != nil || obj["theme"] != "obsidian" {
		t.Fatalf("解压后 JSON 异常: err=%v body=%s", err, string(raw))
	}

	// 2. 极小 JSON 响应（<512B，如未带内容的 POST /api/invoke 错误 JSON）：跳过 gzip 但仍带 nosniff
	smallReq := httptest.NewRequest(http.MethodPost, "/api/invoke", strings.NewReader(`{}`))
	smallReq.Header.Set("Accept-Encoding", "gzip")
	smallRec := httptest.NewRecorder()
	h.ServeHTTP(smallRec, smallReq)
	if smallRec.Header().Get("X-Content-Type-Options") != "nosniff" {
		t.Fatalf("小 JSON 错误响应也应带 nosniff")
	}
	if smallRec.Header().Get("Content-Encoding") == "gzip" {
		t.Fatalf("小于 %dB 的 JSON 不应启用 gzip（实际 %dB）", gzipMinBytes, smallRec.Body.Len())
	}
}

func TestProxyMinimalSSRFAndMediaWhitelist(t *testing.T) {
	srv := newTestHandler(t)
	h := srv

	// 1. 最小集合 SSRF 拦截：回环与云元数据返回 403；局域网/VPN 允许通过校验
	for _, blocked := range []string{
		"http://127.0.0.1:8100/api/health",
		"http://localhost:8100/api/health",
		"http://[::1]:8100/api/health",
		"http://[::1%25lo0]:8100/api/health",
		"http://169.254.169.254/latest/meta-data/",
	} {
		if srv.svc.Radios != nil {
			rec := httptest.NewRecorder()
			h.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/radio/"+netx.EncodeStreamURL(blocked), nil))
			if rec.Code != http.StatusForbidden {
				t.Fatalf("受限目标 %s 应返回 403，实际 %d", blocked, rec.Code)
			}
			if rec.Header().Get("X-Content-Type-Options") != "nosniff" {
				t.Fatalf("错误响应也应带 nosniff")
			}
			rRec := httptest.NewRecorder()
			h.ServeHTTP(rRec, httptest.NewRequest(http.MethodGet, "/api/radios/resolve?input="+url.QueryEscape(blocked), nil))
			if rRec.Code != http.StatusForbidden {
				t.Fatalf("电台解析受限目标 %s 应返回 403，实际 %d", blocked, rRec.Code)
			}
		}
		if srv.svc.Podcasts != nil {
			pRec := httptest.NewRecorder()
			h.ServeHTTP(pRec, httptest.NewRequest(http.MethodGet, "/api/podcast?url="+url.QueryEscape(blocked), nil))
			if pRec.Code != http.StatusForbidden {
				t.Fatalf("播客解析受限目标 %s 应返回 403，实际 %d", blocked, pRec.Code)
			}
		}
	}

	// 2. 媒体白名单：拒绝 JSON/纯文本/HTML，放行音频/视频/HLS/octet-stream
	for _, bad := range []string{"application/json", "text/plain; charset=utf-8", "text/html", "application/xml"} {
		if netx.IsAllowedMediaContentType(bad) {
			t.Fatalf("媒体白名单应拒绝 %q", bad)
		}
	}
	for _, ok := range []string{"audio/mpeg", "audio/flac", "video/mp4", "application/vnd.apple.mpegurl", "application/octet-stream", ""} {
		if !netx.IsAllowedMediaContentType(ok) {
			t.Fatalf("媒体白名单应放行 %q", ok)
		}
	}

	// 3. 跨端本地封面 URI 规范化（含 + 空格与回环前缀）
	cases := map[string]string{
		"/api/library/pic?file=Artist+-+Song%2B1.mp3":                   "Artist - Song+1.mp3",
		"http://127.0.0.1:8100/api/library/pic?file=Sub%2FTrack+01.m4a": "Sub/Track 01.m4a",
	}
	for in, want := range cases {
		if got := service.NormalizeLocalPicFile(in); got != want {
			t.Fatalf("NormalizeLocalPicFile(%q) = %q, want %q", in, got, want)
		}
	}
}

func newVIPTestHandler(t *testing.T) *Handler {
	t.Helper()
	tmpDir := t.TempDir()
	cfg := config.Config{
		Profile:    "standard",
		CacheMB:    8,
		DataFile:   filepath.Join(tmpDir, "muziko.json"),
		Token:      ":rootpass,alice:apass,bob:bpass",
		MaxClients: 16,
	}
	store := library.New(tmpDir, 100)
	reg := source.NewOnlineRegistry()
	radios := source.NewRadioService()
	podcasts := source.NewPodcastService()
	srcCfg, err := source.Load("")
	if err != nil {
		t.Fatalf("source.Load failed: %v", err)
	}
	source.Apply(srcCfg, reg, radios, podcasts, nil)
	svc := service.New(cfg, store, reg, radios, podcasts)
	return NewHandler(cfg, svc)
}

func TestSingletonVIPFile(t *testing.T) {
	srv := newVIPTestHandler(t)
	h := srv
	mockCfg, err := source.Parse([]byte(`{
		"online": [
			{"en":"alpha","name":"甲源","login":{"url":"https://example.invalid/a","keys":["SID"]},"ops":{}},
			{"en":"beta","name":"乙源","login":{"url":"https://example.invalid/b","keys":["UID","TOK"]},"ops":{}}
		]
	}`))
	if err != nil {
		t.Fatalf("解析测试音源失败: %v", err)
	}
	source.Apply(mockCfg, srv.svc.Providers, srv.svc.Radios, srv.svc.Podcasts, nil)

	// 1. 主用户保存 alpha 与 beta → 写入单例 muziko.vip；命名用户写 VIP / 重扫 / 下载 / 覆盖音源均返回 403
	for _, tc := range []struct {
		plat string
		body string
	}{
		{"alpha", `{"cookie":"SID=root_a"}`},
		{"beta", `{"cookie":"UID=123; TOK=root_b"}`},
	} {
		req := httptest.NewRequest(http.MethodPost, "/api/vip/"+tc.plat, strings.NewReader(tc.body))
		req.SetBasicAuth("", "rootpass")
		rec := httptest.NewRecorder()
		h.ServeHTTP(rec, req)
		if rec.Code != http.StatusOK {
			t.Fatalf("root 保存 %s 失败: %d %s", tc.plat, rec.Code, rec.Body.String())
		}
	}

	for _, tc := range []struct {
		method string
		path   string
		body   string
	}{
		{http.MethodPost, "/api/vip/beta", `{"cookie":"UID=123; TOK=alice_b"}`},
		{http.MethodDelete, "/api/vip/alpha", ""},
		{http.MethodPost, "/api/rescan?async=1", ""},
		{http.MethodPost, "/api/download", `{"source":"alpha","rid":"1"}`},
		{http.MethodPost, "/api/library", `{"q":"{}"}`},
	} {
		req := httptest.NewRequest(tc.method, tc.path, strings.NewReader(tc.body))
		req.SetBasicAuth("alice", "apass")
		rec := httptest.NewRecorder()
		h.ServeHTTP(rec, req)
		if rec.Code != http.StatusForbidden {
			t.Fatalf("命名用户 %s %s 应返回 403，实际: %d %s", tc.method, tc.path, rec.Code, rec.Body.String())
		}
	}

	// 2. 验证 muziko.vip 包含 alpha 与 beta，且不污染任何 muziko.json
	vipPath := service.VIPFilePath(srv.cfg.DataFile)
	loaded := service.LoadVIPs(srv.cfg.DataFile)
	if loaded["alpha"].Cookie == "" || loaded["beta"].Cookie == "" {
		t.Fatalf("muziko.vip 应同时包含 alpha 与 beta，实际: %+v", loaded)
	}
	if _, err := os.Stat(srv.cfg.DataFile); !os.IsNotExist(err) {
		t.Fatalf("保存会员不应创建或修改 muziko.json")
	}

	// 3. GET / HEAD /api/vip 对所有用户返回脱敏视图（不含 Cookie），错方法返回 405
	req := httptest.NewRequest(http.MethodHead, "/api/vip", nil)
	req.SetBasicAuth("bob", "bpass")
	rec := httptest.NewRecorder()
	h.ServeHTTP(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("bob HEAD /api/vip 应返回 200，实际: %d", rec.Code)
	}
	req = httptest.NewRequest(http.MethodPost, "/api/health", nil)
	req.SetBasicAuth("bob", "bpass")
	rec = httptest.NewRecorder()
	h.ServeHTTP(rec, req)
	if rec.Code != http.StatusMethodNotAllowed {
		t.Fatalf("POST /api/health 应返回 405，实际: %d", rec.Code)
	}
	req = httptest.NewRequest(http.MethodGet, "/api/vip", nil)
	req.SetBasicAuth("bob", "bpass")
	rec = httptest.NewRecorder()
	h.ServeHTTP(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("bob GET /api/vip 失败: %d", rec.Code)
	}
	if strings.Contains(rec.Body.String(), "root_a") || strings.Contains(rec.Body.String(), "root_b") {
		t.Fatalf("GET /api/vip 不得暴露原始 Cookie")
	}
	var listResp struct {
		List []service.VIPStatus `json:"list"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &listResp); err != nil {
		t.Fatalf("解析 /api/vip 失败: %v", err)
	}
	logged := map[string]bool{}
	for _, item := range listResp.List {
		logged[item.Platform] = item.LoggedIn
	}
	if !logged["alpha"] || !logged["beta"] {
		t.Fatalf("期望 alpha 与 beta 均为已登录，实际: %+v", logged)
	}

	// 4. 主用户 DELETE 清除内存与 muziko.vip
	req = httptest.NewRequest(http.MethodDelete, "/api/vip/alpha", nil)
	req.SetBasicAuth("", "rootpass")
	rec = httptest.NewRecorder()
	h.ServeHTTP(rec, req)
	if srv.svc.Providers.HasVIPCookie("alpha") {
		t.Fatalf("主用户 DELETE 应清除 alpha")
	}
	if _, exists := service.LoadVIPs(srv.cfg.DataFile)["alpha"]; exists {
		t.Fatalf("主用户 DELETE 后 muziko.vip 不应再包含 alpha (%s)", vipPath)
	}

	// 5. 主用户 POST /api/library 覆盖热重载音源（JSON 与 Base16384）并校验仅返回 health 对象
	req = httptest.NewRequest(http.MethodPost, "/api/library", strings.NewReader(`{"q":"{\"radio\":[{\"en\":\"demo\",\"name\":\"演示\"}],\"online\":[{\"en\":\"TestSrc\",\"name\":\"测试\"}]}"}`))
	req.SetBasicAuth("", "rootpass")
	rec = httptest.NewRecorder()
	h.ServeHTTP(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("主用户 POST /api/library 热重载失败: %d %s", rec.Code, rec.Body.String())
	}
	var reloadResp map[string]any
	if err := json.Unmarshal(rec.Body.Bytes(), &reloadResp); err != nil || len(reloadResp) != 1 || reloadResp["health"] == nil {
		t.Fatalf("热重载响应应仅包含 health 对象，实际: %s", rec.Body.String())
	}
	if names := srv.svc.Providers.Names(); len(names) != 1 || names[0] != "TestSrc" {
		t.Fatalf("热重载后期望 online=[TestSrc]，实际: %v", names)
	}
	enc, err := source.EncodeCompressedSources([]byte(`{"online":[{"en":"B16Src","name":"压缩源"}]}`))
	if err != nil {
		t.Fatalf("压缩音源失败: %v", err)
	}
	b16Body, _ := json.Marshal(map[string]any{"q": enc})
	req = httptest.NewRequest(http.MethodPost, "/api/library", bytes.NewReader(b16Body))
	req.SetBasicAuth("", "rootpass")
	rec = httptest.NewRecorder()
	h.ServeHTTP(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("主用户 POST /api/library Base16384 热重载失败: %d %s", rec.Code, rec.Body.String())
	}
	if names := srv.svc.Providers.Names(); len(names) != 2 || names[0] != "B16Src" || names[1] != "TestSrc" {
		t.Fatalf("Base16384 默认追加合并后期望 online=[B16Src TestSrc]，实际: %v", names)
	}
	// 6. 常规 POST /api/library 检索返回曲库列表而不含 health
	req = httptest.NewRequest(http.MethodPost, "/api/library", strings.NewReader(`{"q":"晴天","limit":20}`))
	req.SetBasicAuth("", "rootpass")
	rec = httptest.NewRecorder()
	h.ServeHTTP(rec, req)
	if rec.Code != http.StatusOK || strings.Contains(rec.Body.String(), `"health"`) {
		t.Fatalf("常规 POST /api/library 响应异常: %d %s", rec.Code, rec.Body.String())
	}
}

func TestR1Routes(t *testing.T) {
	srv := newTestHandler(t)
	hasR1 := false
	for _, name := range RoutePluginNames() {
		if name == "r1" {
			hasR1 = true
			break
		}
	}
	if !hasR1 {
		t.Skip("r1 路由插件未编入")
	}
	for _, p := range []string{"/index.json", "/online.json", "/r/ping"} {
		rec := httptest.NewRecorder()
		srv.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, p, nil))
		if rec.Code != http.StatusOK {
			t.Fatalf("GET %s 应返回 200，实际 %d: %s", p, rec.Code, rec.Body.String())
		}
	}
}
