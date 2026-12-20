package api

import (
	"bytes"
	"compress/gzip"
	"context"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"

	"muziko/config"
	"muziko/internal/update"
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

	// 2. 单令牌 --token secret123（admin）
	srvTok := newTestHandler(t)
	srvTok.cfg.Token = "secret123"
	h := srvTok

	req := httptest.NewRequest(http.MethodGet, "/", nil)
	req.Header.Set("Accept", "text/html")
	rec = httptest.NewRecorder()
	h.ServeHTTP(rec, req)
	if rec.Code != http.StatusUnauthorized || rec.Header().Get("WWW-Authenticate") != "" || !strings.Contains(rec.Body.String(), "请输入访问令牌") {
		t.Fatalf("未认证 HTML 访问 / 应返回 401 令牌输入页，实际 %d %q", rec.Code, rec.Header().Get("Content-Type"))
	}
	rec = httptest.NewRecorder()
	h.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/rpc/health", nil))
	if rec.Code != http.StatusUnauthorized || rec.Header().Get("WWW-Authenticate") != "" {
		t.Fatalf("未认证访问 /rpc/health 应返回 401 JSON，实际 %d %q", rec.Code, rec.Header().Get("WWW-Authenticate"))
	}

	if web.Enabled {
		for _, p := range []string{"/sw.js", "/apple-touch-icon.png", "/icon-512.png"} {
			rec = httptest.NewRecorder()
			h.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, p, nil))
			if rec.Code != http.StatusOK {
				t.Fatalf("PWA 静态资源 %s 应返回 200，实际 %d", p, rec.Code)
			}
		}
		rec = httptest.NewRecorder()
		h.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/manifest.webmanifest", nil))
		if rec.Code != http.StatusUnauthorized {
			t.Fatalf("未带令牌访问 /manifest.webmanifest 应返回 401，实际 %d", rec.Code)
		}
		rec = httptest.NewRecorder()
		h.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/secret123/manifest.webmanifest", nil))
		if rec.Code != http.StatusOK || !strings.Contains(rec.Body.String(), `"/secret123"`) {
			t.Fatalf("带令牌访问 manifest 应返回含前缀的 200，实际 %d %s", rec.Code, rec.Body.String())
		}
		rec = httptest.NewRecorder()
		h.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/secret123", nil))
		if rec.Code != http.StatusOK || len(rec.Result().Cookies()) != 0 || !strings.Contains(rec.Body.String(), "<html") {
			t.Fatalf("/secret123 应直接返回 200 页面且无 Cookie，实际 %d cookies=%d", rec.Code, len(rec.Result().Cookies()))
		}
	}

	rec = httptest.NewRecorder()
	h.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/secret123/rpc/health", nil))
	if rec.Code != http.StatusOK || !strings.Contains(rec.Body.String(), `"health":`) || strings.Contains(rec.Body.String(), `"readOnly":true`) {
		t.Fatalf("/secret123/rpc/health 响应异常: %d %s", rec.Code, rec.Body.String())
	}

	// 3. 多令牌模式：第 1 个为 admin，其余为只读成员
	srvMulti := newTestHandler(t)
	srvMulti.cfg.Token = "adminTok,guestTok"
	hm := srvMulti
	for _, p := range []string{"/", "/wrongTok", "/wrongTok/rpc/health"} {
		rec = httptest.NewRecorder()
		hm.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, p, nil))
		if rec.Code != http.StatusUnauthorized {
			t.Fatalf("访问 %s 应返回 401，实际 %d", p, rec.Code)
		}
	}
	rec = httptest.NewRecorder()
	hm.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/guestTok/rpc/health", nil))
	if rec.Code != http.StatusOK || !strings.Contains(rec.Body.String(), `"readOnly":true`) {
		t.Fatalf("/guestTok/rpc/health 应返回 readOnly=true，实际 %d %s", rec.Code, rec.Body.String())
	}
	rec = httptest.NewRecorder()
	hm.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/adminTok/rpc/health", nil))
	if rec.Code != http.StatusOK || strings.Contains(rec.Body.String(), `"readOnly":true`) {
		t.Fatalf("/adminTok/rpc/health 不应带 readOnly，实际 %d %s", rec.Code, rec.Body.String())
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

	rec := httptest.NewRecorder()
	h.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/rpc/vip", nil))
	if rec.Code != http.StatusOK || !strings.Contains(rec.Body.String(), `"loggedIn":false`) || !strings.Contains(rec.Body.String(), `"tokenState":"none"`) {
		t.Fatalf("初始 /rpc/vip 应返回未登录且 tokenState=none，实际 %d %s", rec.Code, rec.Body.String())
	}

	body := `{"platform":"alpha","cookie":"SID=demo_tok_val","nickname":"测试账号"}`
	req := httptest.NewRequest(http.MethodPost, "/rpc/vip_save", strings.NewReader(body))
	req.Header.Set("Content-Type", "application/json")
	rec = httptest.NewRecorder()
	h.ServeHTTP(rec, req)
	if rec.Code != http.StatusOK || !strings.Contains(rec.Body.String(), `"loggedIn":true`) || !strings.Contains(rec.Body.String(), `"tokenState":"untested"`) {
		t.Fatalf("POST /rpc/vip_save 响应异常: %d %s", rec.Code, rec.Body.String())
	}

	p, ok := srv.svc.Providers.Get("alpha")
	if !ok {
		t.Fatalf("未找到已注册的测试音源 alpha")
	}
	p.RecordTokenResult(true, "")
	rec = httptest.NewRecorder()
	h.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/rpc/vip", nil))
	if rec.Code != http.StatusOK || !strings.Contains(rec.Body.String(), `"tokenState":"valid"`) {
		t.Fatalf("取链成功后应返回 tokenState=valid，实际 %d %s", rec.Code, rec.Body.String())
	}

	p.RecordTokenResult(false, "试听拦截")
	rec = httptest.NewRecorder()
	h.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/rpc/vip", nil))
	if rec.Code != http.StatusOK || !strings.Contains(rec.Body.String(), `"tokenState":"invalid"`) || !strings.Contains(rec.Body.String(), "试听拦截") {
		t.Fatalf("取链失败后应返回 tokenState=invalid，实际 %d %s", rec.Code, rec.Body.String())
	}

	rec = httptest.NewRecorder()
	h.ServeHTTP(rec, httptest.NewRequest(http.MethodPost, "/rpc/vip_delete", strings.NewReader(`{"platform":"alpha"}`)))
	if rec.Code != http.StatusOK || !strings.Contains(rec.Body.String(), `"loggedIn":false`) || !strings.Contains(rec.Body.String(), `"tokenState":"none"`) {
		t.Fatalf("POST /rpc/vip_delete 应返回未登录且 tokenState=none，实际 %d %s", rec.Code, rec.Body.String())
	}
}

func TestUserDataEndpoints(t *testing.T) {
	srv := newTestHandler(t)
	h := srv

	rec := httptest.NewRecorder()
	h.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/rpc/userdata_get", nil))
	if rec.Code != http.StatusOK || !strings.Contains(rec.Body.String(), `"empty":true`) {
		t.Fatalf("初始 GET /rpc/userdata_get 异常: %d %s", rec.Code, rec.Body.String())
	}

	payload := `{"theme":"dark","playlists":[{"id":"fav","name":"我的收藏","items":[]}]}`
	rec = httptest.NewRecorder()
	h.ServeHTTP(rec, httptest.NewRequest(http.MethodPost, "/rpc/userdata_put", strings.NewReader(payload)))
	if rec.Code != http.StatusOK {
		t.Fatalf("默认用户 POST /rpc/userdata_put 应成功，实际 %d %s", rec.Code, rec.Body.String())
	}
	rec = httptest.NewRecorder()
	h.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/rpc/userdata_get", nil))
	if rec.Code != http.StatusOK || !strings.Contains(rec.Body.String(), `"theme":"dark"`) {
		t.Fatalf("GET /rpc/userdata_get 应原样返回保存的数据，实际 %d %s", rec.Code, rec.Body.String())
	}

	srv.cfg.Token = "rootTok,guestTok"
	rec = httptest.NewRecorder()
	h.ServeHTTP(rec, httptest.NewRequest(http.MethodPost, "/guestTok/rpc/userdata_put", strings.NewReader(`{"theme":"guest_only"}`)))
	if rec.Code != http.StatusOK {
		t.Fatalf("guestTok POST userdata_put 应成功，实际 %d %s", rec.Code, rec.Body.String())
	}
	rec = httptest.NewRecorder()
	h.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/guestTok/rpc/userdata_get", nil))
	if rec.Code != http.StatusOK || !strings.Contains(rec.Body.String(), "guest_only") {
		t.Fatalf("guestTok GET userdata_get 应读到 guestTok.muziko.json，实际 %d %s", rec.Code, rec.Body.String())
	}
	rec = httptest.NewRecorder()
	h.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/rootTok/rpc/userdata_get", nil))
	if rec.Code != http.StatusOK || !strings.Contains(rec.Body.String(), `"theme":"dark"`) || strings.Contains(rec.Body.String(), "guest_only") {
		t.Fatalf("主令牌应仍读到 muziko.json，实际 %d %s", rec.Code, rec.Body.String())
	}
}

func TestCentralizedNosniffAndJSONGzip(t *testing.T) {
	srv := newTestHandler(t)
	h := srv

	bigPayload := map[string]any{"theme": "obsidian", "pad": strings.Repeat("muziko-", 120)}
	rawBody, _ := json.Marshal(bigPayload)
	putRec := httptest.NewRecorder()
	h.ServeHTTP(putRec, httptest.NewRequest(http.MethodPost, "/rpc/userdata_put", bytes.NewReader(rawBody)))
	if putRec.Code != http.StatusOK {
		t.Fatalf("POST /rpc/userdata_put 返回 %d: %s", putRec.Code, putRec.Body.String())
	}

	req := httptest.NewRequest(http.MethodGet, "/rpc/userdata_get", nil)
	req.Header.Set("Accept-Encoding", "gzip")
	rec := httptest.NewRecorder()
	h.ServeHTTP(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("GET /rpc/userdata_get 返回 %d", rec.Code)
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
	var obj struct {
		Data map[string]any `json:"data"`
	}
	if err := json.Unmarshal(raw, &obj); err != nil || obj.Data["theme"] != "obsidian" {
		t.Fatalf("解压后 JSON 异常: err=%v body=%s", err, string(raw))
	}

	smallReq := httptest.NewRequest(http.MethodPost, "/rpc/unknown_op", strings.NewReader(`{}`))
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
			h.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/net/"+netx.EncodeStreamURL(blocked), nil))
			if rec.Code != http.StatusForbidden {
				t.Fatalf("受限目标 %s 应返回 403，实际 %d", blocked, rec.Code)
			}
			if rec.Header().Get("X-Content-Type-Options") != "nosniff" {
				t.Fatalf("错误响应也应带 nosniff")
			}
			body, _ := json.Marshal(map[string]string{"input": blocked})
			rRec := httptest.NewRecorder()
			h.ServeHTTP(rRec, httptest.NewRequest(http.MethodPost, "/rpc/radio_resolve", bytes.NewReader(body)))
			if rRec.Code != http.StatusBadRequest && rRec.Code != http.StatusForbidden {
				t.Fatalf("电台解析受限目标 %s 应被拦截，实际 %d %s", blocked, rRec.Code, rRec.Body.String())
			}
		}
		if srv.svc.Podcasts != nil {
			body, _ := json.Marshal(map[string]string{"url": blocked})
			pRec := httptest.NewRecorder()
			h.ServeHTTP(pRec, httptest.NewRequest(http.MethodPost, "/rpc/podcast", bytes.NewReader(body)))
			if pRec.Code != http.StatusBadRequest && pRec.Code != http.StatusForbidden {
				t.Fatalf("播客解析受限目标 %s 应被拦截，实际 %d %s", blocked, pRec.Code, pRec.Body.String())
			}
		}
	}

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

	cases := map[string]string{
		"/pic?file=Artist+-+Song%2B1.mp3": "Artist - Song+1.mp3",
		"/pic?file=Sub%2FTrack+01.m4a":    "Sub/Track 01.m4a",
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
		Token:      "rootpass,apass,bpass",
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
	baseNames := srv.svc.Providers.Names()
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

	for _, body := range []string{
		`{"platform":"alpha","cookie":"SID=root_a"}`,
		`{"platform":"beta","cookie":"UID=123; TOK=root_b"}`,
	} {
		rec := httptest.NewRecorder()
		h.ServeHTTP(rec, httptest.NewRequest(http.MethodPost, "/rootpass/rpc/vip_save", strings.NewReader(body)))
		if rec.Code != http.StatusOK {
			t.Fatalf("root 保存失败: %d %s", rec.Code, rec.Body.String())
		}
	}

	for _, tc := range []struct {
		op   string
		body string
	}{
		{"vip_save", `{"platform":"beta","cookie":"UID=123; TOK=alice_b"}`},
		{"vip_delete", `{"platform":"alpha"}`},
		{"rescan", `{"async":true}`},
		{"download", `{"source":"alpha","rid":"1"}`},
		{"library", `{"q":"{}"}`},
	} {
		rec := httptest.NewRecorder()
		h.ServeHTTP(rec, httptest.NewRequest(http.MethodPost, "/apass/rpc/"+tc.op, strings.NewReader(tc.body)))
		if rec.Code != http.StatusForbidden {
			t.Fatalf("只读令牌 POST /rpc/%s 应返回 403，实际: %d %s", tc.op, rec.Code, rec.Body.String())
		}
	}

	rec := httptest.NewRecorder()
	h.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/rootpass/rpc/rescan", nil))
	if rec.Code != http.StatusMethodNotAllowed {
		t.Fatalf("GET /rpc/rescan 应返回 405，实际: %d %s", rec.Code, rec.Body.String())
	}

	vipPath := service.VIPFilePath(srv.cfg.DataFile)
	loaded := service.LoadVIPs(srv.cfg.DataFile)
	if loaded["alpha"].Cookie == "" || loaded["beta"].Cookie == "" {
		t.Fatalf("muziko.vip 应同时包含 alpha 与 beta，实际: %+v", loaded)
	}
	if _, err := os.Stat(srv.cfg.DataFile); !os.IsNotExist(err) {
		t.Fatalf("保存会员不应创建或修改 muziko.json")
	}

	rec = httptest.NewRecorder()
	h.ServeHTTP(rec, httptest.NewRequest(http.MethodHead, "/bpass/rpc/vip", nil))
	if rec.Code != http.StatusOK {
		t.Fatalf("bpass HEAD /rpc/vip 应返回 200，实际: %d", rec.Code)
	}
	rec = httptest.NewRecorder()
	h.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/bpass/rpc/vip", nil))
	if rec.Code != http.StatusOK {
		t.Fatalf("bpass GET /rpc/vip 失败: %d", rec.Code)
	}
	if strings.Contains(rec.Body.String(), "root_a") || strings.Contains(rec.Body.String(), "root_b") {
		t.Fatalf("只读用户 GET /rpc/vip 不得暴露原始 Cookie")
	}
	rootVipRec := httptest.NewRecorder()
	h.ServeHTTP(rootVipRec, httptest.NewRequest(http.MethodGet, "/rootpass/rpc/vip", nil))
	if rootVipRec.Code != http.StatusOK || !strings.Contains(rootVipRec.Body.String(), `"cookie":"SID=root_a"`) {
		t.Fatalf("主用户 GET /rpc/vip 应返回 cookie，实际: %d %s", rootVipRec.Code, rootVipRec.Body.String())
	}
	var listResp struct {
		Vips []service.VIPStatus `json:"vips"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &listResp); err != nil {
		t.Fatalf("解析 /rpc/vip 失败: %v", err)
	}
	logged := map[string]bool{}
	for _, item := range listResp.Vips {
		logged[item.Platform] = item.LoggedIn
	}
	if !logged["alpha"] || !logged["beta"] {
		t.Fatalf("期望 alpha 与 beta 均为已登录，实际: %+v", logged)
	}

	rec = httptest.NewRecorder()
	h.ServeHTTP(rec, httptest.NewRequest(http.MethodPost, "/rootpass/rpc/vip_delete", strings.NewReader(`{"platform":"alpha"}`)))
	if srv.svc.Providers.HasVIPCookie("alpha") {
		t.Fatalf("主令牌 vip_delete 应清除 alpha")
	}
	if _, exists := service.LoadVIPs(srv.cfg.DataFile)["alpha"]; exists {
		t.Fatalf("主令牌 vip_delete 后 muziko.vip 不应再包含 alpha (%s)", vipPath)
	}

	rec = httptest.NewRecorder()
	h.ServeHTTP(rec, httptest.NewRequest(http.MethodPost, "/rootpass/rpc/library", strings.NewReader(`{"q":"{\"radio\":[{\"en\":\"demo\",\"name\":\"演示\"}],\"online\":[{\"en\":\"TestSrc\",\"name\":\"测试\"}]}"}`)))
	if rec.Code != http.StatusOK {
		t.Fatalf("主令牌 POST /rpc/library 热重载失败: %d %s", rec.Code, rec.Body.String())
	}
	var reloadResp struct {
		Transfer *service.TransferImportResult `json:"transfer"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &reloadResp); err != nil || reloadResp.Transfer == nil || reloadResp.Transfer.Kind != "sources" || reloadResp.Transfer.Health == nil {
		t.Fatalf("热重载响应应返回 transfer(sources)，实际: %s", rec.Body.String())
	}
	want := append(slices.Clone(baseNames), "TestSrc")
	if names := srv.svc.Providers.Names(); !slices.Equal(names, want) {
		t.Fatalf("热重载默认合并后期望 online=%v，实际: %v", want, names)
	}
	enc, err := source.EncodeCompressedSources([]byte(`{"online":[{"en":"B16Src","name":"压缩源"}]}`))
	if err != nil {
		t.Fatalf("压缩音源失败: %v", err)
	}
	b16Body, _ := json.Marshal(map[string]any{"q": enc})
	rec = httptest.NewRecorder()
	h.ServeHTTP(rec, httptest.NewRequest(http.MethodPost, "/rootpass/rpc/library", bytes.NewReader(b16Body)))
	if rec.Code != http.StatusOK {
		t.Fatalf("主令牌 POST /rpc/library Base16384 热重载失败: %d %s", rec.Code, rec.Body.String())
	}
	want = append(slices.Clone(baseNames), "TestSrc", "B16Src")
	if names := srv.svc.Providers.Names(); !slices.Equal(names, want) {
		t.Fatalf("Base16384 默认追加合并后期望 online=%v，实际: %v", want, names)
	}
	rec = httptest.NewRecorder()
	h.ServeHTTP(rec, httptest.NewRequest(http.MethodPost, "/rootpass/rpc/library", strings.NewReader(`{"q":"晴天","limit":20}`)))
	if rec.Code != http.StatusOK || strings.Contains(rec.Body.String(), `"health"`) {
		t.Fatalf("常规 POST /rpc/library 响应异常: %d %s", rec.Code, rec.Body.String())
	}
}

func TestR1Routes(t *testing.T) {
	t.Setenv("MCP_ENDPOINT", "")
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
	// 默认未启用 -r1 时不应挂载 R1 插件
	defSrv := newTestHandler(t)
	if exts := EnabledRoutePluginNames(defSrv.cfg); len(exts) != 0 {
		t.Fatalf("默认配置不应启用任何扩展插件，实际 %v", exts)
	}
	// 显式启用 EnableR1 后应正常响应全部 R1 路由
	cfg := defSrv.cfg
	cfg.EnableR1 = true
	srv := NewHandler(cfg, defSrv.svc)
	for _, p := range []string{"/index.json", "/online.json", "/r/ping"} {
		rec := httptest.NewRecorder()
		srv.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, p, nil))
		if rec.Code != http.StatusOK {
			t.Fatalf("GET %s 应返回 200，实际 %d: %s", p, rec.Code, rec.Body.String())
		}
	}

	// /r/<src>/<rid> 默认走同源音频流代理，/net/<src>/<rid> 保持直连优先 302
	mockCfg, err := source.Parse([]byte(`{"online":[{"en":"alpha","name":"甲源","ops":{"url":{"pick":"https://example.invalid/tracks/{rid}.mp3"}}}]}`))
	if err != nil {
		t.Fatalf("解析测试音源失败: %v", err)
	}
	source.Apply(mockCfg, srv.svc.Providers, srv.svc.Radios, srv.svc.Podcasts, nil)
	origClient := audioProxyClient
	audioProxyClient = &http.Client{Transport: roundTripFunc(func(req *http.Request) (*http.Response, error) {
		hdr := make(http.Header)
		hdr.Set("Content-Type", "audio/mpeg")
		hdr.Set("Content-Length", "7")
		body := io.NopCloser(strings.NewReader("ID3demo"))
		if req.Method == http.MethodHead {
			body = http.NoBody
		}
		return &http.Response{StatusCode: http.StatusOK, Header: hdr, Body: body}, nil
	})}
	t.Cleanup(func() { audioProxyClient = origClient })

	rGet := httptest.NewRecorder()
	srv.ServeHTTP(rGet, httptest.NewRequest(http.MethodGet, "/r/alpha/1", nil))
	if rGet.Code != http.StatusOK || rGet.Header().Get("Content-Type") != "audio/mpeg" || rGet.Body.String() != "ID3demo" {
		t.Fatalf("GET /r/alpha/1 应默认走同源代理返回 audio/mpeg，实际 %d ct=%q body=%q", rGet.Code, rGet.Header().Get("Content-Type"), rGet.Body.String())
	}

	rHead := httptest.NewRecorder()
	srv.ServeHTTP(rHead, httptest.NewRequest(http.MethodHead, "/r/alpha/1", nil))
	if rHead.Code != http.StatusOK || rHead.Header().Get("Content-Type") != "audio/mpeg" || rHead.Body.Len() != 0 {
		t.Fatalf("HEAD /r/alpha/1 应返回 200 audio/mpeg 且无响应体，实际 %d ct=%q len=%d", rHead.Code, rHead.Header().Get("Content-Type"), rHead.Body.Len())
	}

	netGet := httptest.NewRecorder()
	srv.ServeHTTP(netGet, httptest.NewRequest(http.MethodGet, "/net/alpha/1", nil))
	if netGet.Code != http.StatusFound || netGet.Header().Get("Location") != "https://example.invalid/tracks/1.mp3" {
		t.Fatalf("GET /net/alpha/1 应保持 302 直连，实际 %d loc=%q", netGet.Code, netGet.Header().Get("Location"))
	}

	rNoProxy := httptest.NewRecorder()
	srv.ServeHTTP(rNoProxy, httptest.NewRequest(http.MethodGet, "/r/alpha/1?proxy=0", nil))
	if rNoProxy.Code != http.StatusFound || rNoProxy.Header().Get("Location") != "https://example.invalid/tracks/1.mp3" {
		t.Fatalf("GET /r/alpha/1?proxy=0 应退回 302 直连，实际 %d loc=%q", rNoProxy.Code, rNoProxy.Header().Get("Location"))
	}

	// 上游拒绝 HEAD 时应自动回退 GET Range: bytes=0-0，并将 206 Content-Range 归一为 200 + 完整 Content-Length
	audioProxyClient = &http.Client{Transport: roundTripFunc(func(req *http.Request) (*http.Response, error) {
		if req.Method == http.MethodHead {
			return &http.Response{StatusCode: http.StatusForbidden, Header: make(http.Header), Body: http.NoBody}, nil
		}
		if req.Method == http.MethodGet && req.Header.Get("Range") == "bytes=0-0" {
			hdr := make(http.Header)
			hdr.Set("Content-Type", "audio/mpeg")
			hdr.Set("Content-Range", "bytes 0-0/12345")
			hdr.Set("Content-Length", "1")
			return &http.Response{StatusCode: http.StatusPartialContent, Header: hdr, Body: io.NopCloser(strings.NewReader("I"))}, nil
		}
		return &http.Response{StatusCode: http.StatusBadRequest, Header: make(http.Header), Body: http.NoBody}, nil
	})}
	rHeadFallback := httptest.NewRecorder()
	srv.ServeHTTP(rHeadFallback, httptest.NewRequest(http.MethodHead, "/r/alpha/1", nil))
	if rHeadFallback.Code != http.StatusOK || rHeadFallback.Header().Get("Content-Type") != "audio/mpeg" || rHeadFallback.Header().Get("Content-Length") != "12345" || rHeadFallback.Header().Get("Content-Range") != "" || rHeadFallback.Body.Len() != 0 {
		t.Fatalf("HEAD /r/alpha/1 遇 403 回退异常: %d ct=%q cl=%q cr=%q len=%d", rHeadFallback.Code, rHeadFallback.Header().Get("Content-Type"), rHeadFallback.Header().Get("Content-Length"), rHeadFallback.Header().Get("Content-Range"), rHeadFallback.Body.Len())
	}
}

type roundTripFunc func(*http.Request) (*http.Response, error)

func (f roundTripFunc) RoundTrip(req *http.Request) (*http.Response, error) { return f(req) }

func TestStoreExportImportVIP(t *testing.T) {
	mockCfg, err := source.Parse([]byte(`{"online":[{"en":"alpha","name":"甲源","login":{"url":"https://example.invalid/a","keys":["SID"]},"ops":{}}]}`))
	if err != nil {
		t.Fatalf("source.Parse: %v", err)
	}
	srv := newTestHandler(t)
	source.Apply(mockCfg, srv.svc.Providers, srv.svc.Radios, srv.svc.Podcasts, nil)
	ctx := context.Background()
	if _, err := srv.svc.SaveVIP(ctx, "alpha", "SID=exp_tok", "Tester"); err != nil {
		t.Fatalf("SaveVIP: %v", err)
	}
	// store_export 与 store_import 不再混入 vip 凭据（无论主权限还是只读）
	rawExp, err := srv.svc.Invoke(ctx, "store_export", nil, service.InvokeOptions{})
	if err != nil {
		t.Fatalf("store_export: %v", err)
	}
	if strings.Contains(string(rawExp), "exp_tok") {
		t.Fatalf("store_export 不应包含 vip 凭据: %s", string(rawExp))
	}
	// 主权限 transfer_export(vip) 应导出凭据天书，只读权限应被拒绝
	vipExpArg, _ := json.Marshal(map[string]string{"kind": "vip"})
	rawVipExp, err := srv.svc.Invoke(ctx, "transfer_export", vipExpArg, service.InvokeOptions{})
	if err != nil {
		t.Fatalf("transfer_export vip: %v", err)
	}
	var vipExpResp struct {
		JSON    string `json:"json"`
		Tianshu string `json:"tianshu"`
	}
	if err := json.Unmarshal(rawVipExp, &vipExpResp); err != nil || !strings.Contains(vipExpResp.JSON, "exp_tok") || strings.Contains(vipExpResp.JSON, `"vip"`) || vipExpResp.Tianshu == "" {
		t.Fatalf("主权限 transfer_export(vip) 应返回扁平凭据与天书，实际: %s", string(rawVipExp))
	}
	if _, err := srv.svc.Invoke(ctx, "transfer_export", vipExpArg, service.InvokeOptions{ReadOnly: true}); !errors.Is(err, service.ErrForbidden) {
		t.Fatalf("只读 transfer_export(vip) 应返回 ErrForbidden，实际: %v", err)
	}
	// 目标实例导入：只读拒绝 vip 导入但允许 user 导入；主权限导入 vip 热生效并落盘 muziko.vip
	dst := newTestHandler(t)
	source.Apply(mockCfg, dst.svc.Providers, dst.svc.Radios, dst.svc.Podcasts, nil)
	vipImpArg, _ := json.Marshal(map[string]string{"kind": "vip", "text": vipExpResp.Tianshu})
	if _, err := dst.svc.Invoke(ctx, "transfer_import", vipImpArg, service.InvokeOptions{ReadOnly: true}); !errors.Is(err, service.ErrForbidden) {
		t.Fatalf("只读 transfer_import(vip) 应返回 ErrForbidden，实际: %v", err)
	}
	if _, err := dst.svc.Invoke(ctx, "transfer_import", vipImpArg, service.InvokeOptions{}); err != nil {
		t.Fatalf("transfer_import vip: %v", err)
	}
	loaded := service.LoadVIPs(dst.cfg.DataFile)
	if loaded["alpha"].Cookie != "SID=exp_tok" || !dst.svc.Providers.HasVIPCookie("alpha") {
		t.Fatalf("transfer_import(vip) 后应热生效并落盘 muziko.vip，实际: %+v", loaded)
	}
	userExpArg, _ := json.Marshal(map[string]string{"kind": "user"})
	rawUserExp, err := srv.svc.Invoke(ctx, "transfer_export", userExpArg, service.InvokeOptions{ReadOnly: true})
	if err != nil {
		t.Fatalf("只读 transfer_export(user): %v", err)
	}
	var userExpResp struct{ JSON string `json:"json"` }
	_ = json.Unmarshal(rawUserExp, &userExpResp)
	userImpArg, _ := json.Marshal(map[string]string{"kind": "user", "text": userExpResp.JSON})
	if _, err := dst.svc.Invoke(ctx, "transfer_import", userImpArg, service.InvokeOptions{ReadOnly: true}); err != nil {
		t.Fatalf("只读 transfer_import(user): %v", err)
	}
	diskJSON, err := os.ReadFile(dst.cfg.DataFile)
	if err != nil || strings.Contains(string(diskJSON), "exp_tok") || strings.Contains(string(diskJSON), `"vip"`) {
		t.Fatalf("muziko.json 磁盘文件不应包含 vip 字段: %s", string(diskJSON))
	}

	// 只读用户不得通过空 ID 或会话 ID 轮询/终止管理员的 vip 迁移会话，亦不得读取 playlist_export_status
	if _, err := srv.svc.Invoke(ctx, "playlist_export_status", []byte(`{"source":"alpha"}`), service.InvokeOptions{ReadOnly: true}); !errors.Is(err, service.ErrForbidden) {
		t.Fatalf("只读 playlist_export_status 应返回 ErrForbidden，实际: %v", err)
	}
	startRaw, err := srv.svc.Invoke(ctx, "transfer_start", []byte(`{"kind":"vip"}`), service.InvokeOptions{TransferOrigin: "http://127.0.0.1:8100"})
	if err != nil {
		t.Fatalf("transfer_start vip: %v", err)
	}
	var startResp struct{ ID string `json:"id"` }
	if err := json.Unmarshal(startRaw, &startResp); err != nil || startResp.ID == "" {
		t.Fatalf("transfer_start 应返回会话 id: %s", string(startRaw))
	}
	defer srv.svc.CloseTransfers()
	emptyPollRaw, err := srv.svc.Invoke(ctx, "transfer_poll", []byte(`{}`), service.InvokeOptions{ReadOnly: true})
	if err != nil || !strings.Contains(string(emptyPollRaw), `"status":"expired"`) {
		t.Fatalf("空 id 轮询应返回 expired，实际: err=%v body=%s", err, string(emptyPollRaw))
	}
	idArg, _ := json.Marshal(map[string]string{"id": startResp.ID})
	if _, err := srv.svc.Invoke(ctx, "transfer_poll", idArg, service.InvokeOptions{ReadOnly: true}); !errors.Is(err, service.ErrForbidden) {
		t.Fatalf("只读 transfer_poll(vip) 应返回 ErrForbidden，实际: %v", err)
	}
	// 3 合 1 聚合落地页：GET 返回 3 项分段，连续 POST 不同 kind 读后消费且会话保活
	pageRec := httptest.NewRecorder()
	srv.svc.ServeTransferHTTP(pageRec, httptest.NewRequest(http.MethodGet, "/t/"+startResp.ID, nil), startResp.ID)
	if pageRec.Code != http.StatusOK || !strings.Contains(pageRec.Body.String(), `data-k="user"`) || !strings.Contains(pageRec.Body.String(), `data-k="vip"`) || !strings.Contains(pageRec.Body.String(), `data-k="sources"`) {
		t.Fatalf("3 合 1 落地页应包含三项切换按钮，code=%d", pageRec.Code)
	}
	postRec := httptest.NewRecorder()
	srv.svc.ServeTransferHTTP(postRec, httptest.NewRequest(http.MethodPost, "/t/"+startResp.ID+"?kind=user", strings.NewReader(`{"favorites":[]}`)), startResp.ID)
	if postRec.Code != http.StatusOK {
		t.Fatalf("POST ?kind=user 失败: %d %s", postRec.Code, postRec.Body.String())
	}
	poll1, err := srv.svc.PollTransfer(startResp.ID, false)
	if err != nil || !poll1.Received || poll1.Kind != "user" {
		t.Fatalf("首次轮询应返回 received(user)，实际: %+v err=%v", poll1, err)
	}
	poll2, err := srv.svc.PollTransfer(startResp.ID, false)
	if err != nil || poll2.Received || poll2.Status != "waiting" {
		t.Fatalf("读后消费后会话应保持 waiting，实际: %+v err=%v", poll2, err)
	}
	// 曲库搜索框直粘 VIP / 用户数据天书应走统一 transfer 返回
	libVipArg, _ := json.Marshal(map[string]string{"q": vipExpResp.Tianshu})
	libVipRaw, err := dst.svc.Invoke(ctx, "library", libVipArg, service.InvokeOptions{})
	if err != nil || !strings.Contains(string(libVipRaw), `"kind":"vip"`) || !strings.Contains(string(libVipRaw), `"vips":`) {
		t.Fatalf("曲库导入 VIP 天书应返回 transfer(vip)，实际: err=%v body=%s", err, string(libVipRaw))
	}
	userTS, _ := source.EncodeCompressedSources([]byte(`{"theme":"dark"}`))
	libUserArg, _ := json.Marshal(map[string]string{"q": userTS})
	libUserRaw, err := dst.svc.Invoke(ctx, "library", libUserArg, service.InvokeOptions{ReadOnly: true})
	if err != nil || !strings.Contains(string(libUserRaw), `"kind":"user"`) {
		t.Fatalf("曲库导入用户数据天书应返回 transfer(user)，实际: err=%v body=%s", err, string(libUserRaw))
	}
	// GET ?kind=vip&dl=1 应返回下载 JSON，且非法 muziko:// 链接被拦截
	dlRec := httptest.NewRecorder()
	srv.svc.ServeTransferHTTP(dlRec, httptest.NewRequest(http.MethodGet, "/t/"+startResp.ID+"?kind=vip&dl=1", nil), startResp.ID)
	if dlRec.Code != http.StatusOK || !strings.Contains(dlRec.Body.String(), "exp_tok") {
		t.Fatalf("GET ?kind=vip&dl=1 失败: %d %s", dlRec.Code, dlRec.Body.String())
	}
	if _, err := dst.svc.ImportTransfer(ctx, "", "muziko://other?url=x", "", "zh", false, false); !errors.Is(err, service.ErrInvalidInput) {
		t.Fatalf("非法 muziko:// host 应返回 ErrInvalidInput，实际: %v", err)
	}
	// 非 /t/<32位hex> 的 HTTP URL 应被拦截，多会话并发不互相顶掉
	origin := "http://127.0.0.1:8100"
	for _, p := range []string{"/secret.json", "/t/nothex"} {
		if _, err := dst.svc.ImportTransfer(ctx, "user", origin+p, "", "zh", false, false); !errors.Is(err, service.ErrInvalidInput) {
			t.Fatalf("非 /t/ 迁移路径 %s 应返回 ErrInvalidInput，实际: %v", p, err)
		}
	}
	startRaw2, err := srv.svc.Invoke(ctx, "transfer_start", []byte(`{"kind":"user"}`), service.InvokeOptions{TransferOrigin: origin})
	if err != nil {
		t.Fatalf("第二会话 transfer_start user: %v", err)
	}
	var startResp2 struct{ ID string `json:"id"` }
	if err := json.Unmarshal(startRaw2, &startResp2); err != nil || startResp2.ID == "" || startResp2.ID == startResp.ID {
		t.Fatalf("第二会话应返回独立 id: %s", string(startRaw2))
	}
	if p1, err := srv.svc.PollTransfer(startResp.ID, false); err != nil || p1.Status != "waiting" {
		t.Fatalf("启动第二会话后原会话应保持 waiting，实际: %+v err=%v", p1, err)
	}
}

func TestTokenGateHTMLLocalization(t *testing.T) {
	srv := newTestHandler(t)
	srv.cfg.Token = "secret123"

	// 1. 中文（含非法令牌提示）
	reqZh := httptest.NewRequest(http.MethodGet, "/wrong-token", nil)
	reqZh.Header.Set("Accept", "text/html")
	reqZh.Header.Set("Accept-Language", "zh-CN,zh;q=0.9")
	recZh := httptest.NewRecorder()
	srv.ServeHTTP(recZh, reqZh)
	bodyZh := recZh.Body.String()
	if recZh.Code != http.StatusUnauthorized ||
		!strings.Contains(bodyZh, `<html lang="zh-CN">`) ||
		!strings.Contains(bodyZh, `<title>众乐乐</title>`) ||
		!strings.Contains(bodyZh, "访问令牌无效，请重新输入") ||
		!strings.Contains(bodyZh, "请输入访问令牌") {
		t.Fatalf("中文令牌页响应异常: code=%d body=%s", recZh.Code, bodyZh)
	}

	// 2. 英文（含非法令牌提示与 Vary: Accept-Language）
	reqEn := httptest.NewRequest(http.MethodGet, "/wrong-token", nil)
	reqEn.Header.Set("Accept", "text/html")
	reqEn.Header.Set("Accept-Language", "en-US,en;q=0.9")
	recEn := httptest.NewRecorder()
	srv.ServeHTTP(recEn, reqEn)
	bodyEn := recEn.Body.String()
	if recEn.Code != http.StatusUnauthorized ||
		!strings.Contains(recEn.Header().Get("Vary"), "Accept-Language") ||
		!strings.Contains(bodyEn, `<html lang="en">`) ||
		!strings.Contains(bodyEn, `<title>Muziko</title>`) ||
		!strings.Contains(bodyEn, "Invalid access token, please try again") ||
		!strings.Contains(bodyEn, "Enter access token") ||
		!strings.Contains(bodyEn, ">Enter</button>") {
		t.Fatalf("英文令牌页响应异常: code=%d body=%s", recEn.Code, bodyEn)
	}

	// 3. writeTokenGateHTML 直调（valid root 访问不显示错误提示）
	recDirect := httptest.NewRecorder()
	writeTokenGateHTML(recDirect, "en", false)
	if recDirect.Code != http.StatusUnauthorized || strings.Contains(recDirect.Body.String(), "Invalid access token") || !strings.Contains(recDirect.Body.String(), `<html lang="en">`) {
		t.Fatalf("writeTokenGateHTML 英文无错误态响应异常: %s", recDirect.Body.String())
	}
}

func TestUpdateAPIAndRPCCheckUpdate(t *testing.T) {
	var upstreamHits int
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		upstreamHits++
		if r.URL.Path == "/missing" {
			http.NotFound(w, r)
			return
		}
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`{
			"tag_name": "2.0.0",
			"published_at": "2026-12-15T09:00:00Z",
			"body": "Major update",
			"html_url": "https://github.com/Yonsm/Muziko/releases/tag/2.0.0",
			"assets": [
				{"name": "muziko-linux-amd64.deb", "size": 5000, "browser_download_url": "https://dl.example/muziko-linux-amd64.deb"},
				{"name": "muziko-linux-amd64.AppImage", "size": 6000, "browser_download_url": "https://dl.example/muziko-linux-amd64.AppImage"}
			]
		}`))
	}))
	defer upstream.Close()

	h := newTestHandler(t)
	h.svc.Updater = update.NewChecker(update.CheckerConfig{
		LatestJSONURL: upstream.URL + "/missing",
		GitHubAPIURL:  upstream.URL + "/repos/Yonsm/Muziko/releases/latest",
		ServerVersion: func() string { return "1.5.0" },
	})

	// 1. GET /api/update 查询参数与 13 个契约字段验证
	rec := httptest.NewRecorder()
	h.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/api/update?platform=linux&arch=x86_64&packageType=deb&clientVersion=1.0.0&force=1", nil))
	if rec.Code != http.StatusOK {
		t.Fatalf("GET /api/update failed: %d %s", rec.Code, rec.Body.String())
	}
	var payload map[string]any
	if err := json.Unmarshal(rec.Body.Bytes(), &payload); err != nil {
		t.Fatalf("decode /api/update response: %v", err)
	}
	for _, key := range []string{
		"currentVersion", "hasUpdate", "serverCurrentVersion", "serverHasUpdate",
		"latestVersion", "publishedAt", "releaseNotes", "releaseUrl",
		"downloadUrl", "assetName", "assetSize", "sha256", "checkedAt",
	} {
		if _, ok := payload[key]; !ok {
			t.Fatalf("missing contract field %q in %s", key, rec.Body.String())
		}
	}
	if payload["currentVersion"] != "1.0.0" || payload["hasUpdate"] != true ||
		payload["serverCurrentVersion"] != "1.5.0" || payload["serverHasUpdate"] != true ||
		payload["latestVersion"] != "2.0.0" || payload["assetName"] != "muziko-linux-amd64.deb" {
		t.Fatalf("unexpected /api/update payload: %v", payload)
	}

	// 2. POST /rpc/check_update 复用缓存（未传 force=true）
	rpcReq := httptest.NewRequest(http.MethodPost, "/rpc/check_update", strings.NewReader(`{"platform":"linux","arch":"amd64","packageType":"appimage","clientVersion":"2.0.0"}`))
	rpcReq.Header.Set("Content-Type", "application/json")
	rpcRec := httptest.NewRecorder()
	h.ServeHTTP(rpcRec, rpcReq)
	if rpcRec.Code != http.StatusOK {
		t.Fatalf("POST /rpc/check_update failed: %d %s", rpcRec.Code, rpcRec.Body.String())
	}
	var rpcPayload map[string]any
	if err := json.Unmarshal(rpcRec.Body.Bytes(), &rpcPayload); err != nil {
		t.Fatalf("decode /rpc/check_update: %v", err)
	}
	if rpcPayload["hasUpdate"] != false || rpcPayload["serverHasUpdate"] != true || rpcPayload["assetName"] != "muziko-linux-amd64.AppImage" {
		t.Fatalf("unexpected /rpc/check_update payload: %v", rpcPayload)
	}
	if upstreamHits != 2 { // missing + github fallback only once
		t.Fatalf("expected cached check_update not to re-fetch upstream, hits=%d", upstreamHits)
	}

	// 3. 令牌鉴权保护 /<token>/api/update
	h.cfg.Token = "adminTok,guestTok"
	unauthRec := httptest.NewRecorder()
	h.ServeHTTP(unauthRec, httptest.NewRequest(http.MethodGet, "/api/update", nil))
	if unauthRec.Code != http.StatusUnauthorized {
		t.Fatalf("unauthenticated /api/update should return 401, got %d", unauthRec.Code)
	}
	guestRec := httptest.NewRecorder()
	h.ServeHTTP(guestRec, httptest.NewRequest(http.MethodGet, "/guestTok/api/update?platform=web", nil))
	if guestRec.Code != http.StatusOK {
		t.Fatalf("guest /guestTok/api/update should return 200, got %d %s", guestRec.Code, guestRec.Body.String())
	}
}
