package source

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func jsonResp(status int, body string) *http.Response {
	return &http.Response{
		StatusCode: status,
		Header:     http.Header{"Content-Type": []string{"application/json"}},
		Body:       io.NopCloser(strings.NewReader(body)),
	}
}

func TestDeclarativeRefreshCookie(t *testing.T) {
	cfgJSON := `{
		"online": [{
			"en": "MOCK",
			"name": "Mock",
			"ok": {"code": 0},
			"login": {
				"url": "https://example.test/",
				"keys": ["uin", "qm_keyst", "qqmusic_key", "refresh_key"],
				"need": ["uin", "qm_keyst|qqmusic_key"],
				"refresh": {
					"url": "https://example.test/refresh",
					"cookie": true,
					"ttl": 7200,
					"body": {
						"req": {
							"param": {
								"refresh_key": "{cookie:refresh_key}",
								"musickey": "{cookie:qm_keyst || cookie:qqmusic_key}",
								"musicid": "{cookie:uin|digits|or:0|int}"
							}
						}
					},
					"map": {
						"qm_keyst": "req.data.musickey",
						"qqmusic_key": "req.data.musickey",
						"refresh_key": "req.data.refresh_key"
					}
				}
			}
		}]
	}`
	cfg, err := Parse([]byte(cfgJSON))
	if err != nil {
		t.Fatalf("Parse failed: %v", err)
	}
	p := NewOnlineProvider(cfg.Online[0], nil, "uin=10086; qm_keyst=OLD_KEY; qqmusic_key=OLD_KEY; refresh_key=OLD_RK")
	if !p.HasRefresh() {
		t.Fatal("expected HasRefresh() == true")
	}
	if got := p.RefreshInterval(); got != 2*time.Hour {
		t.Fatalf("RefreshInterval = %v, want 2h", got)
	}

	var hits int
	var gotBody map[string]any
	respBody := `{"code":0,"req":{"data":{"musickey":"NEW_KEY","refresh_key":"NEW_RK"}}}`
	p.SetHTTPClient(&http.Client{Transport: roundTripFunc(func(r *http.Request) (*http.Response, error) {
		hits++
		raw, _ := io.ReadAll(r.Body)
		_ = json.Unmarshal(raw, &gotBody)
		return jsonResp(http.StatusOK, respBody), nil
	})})

	// 1. 正常续期：更新 musickey 与 refresh_key，保留 uin
	merged, err := p.RefreshCookie(context.Background())
	if err != nil {
		t.Fatalf("RefreshCookie failed: %v", err)
	}
	if hits != 1 {
		t.Fatalf("hits = %d, want 1", hits)
	}
	param := QueryPath(gotBody, "req.param").(map[string]any)
	if param["refresh_key"] != "OLD_RK" || param["musickey"] != "OLD_KEY" || param["musicid"] != float64(10086) {
		t.Fatalf("unexpected request param: %#v", param)
	}
	want := "uin=10086; qm_keyst=NEW_KEY; qqmusic_key=NEW_KEY; refresh_key=NEW_RK"
	if merged != want {
		t.Fatalf("merged = %q, want %q", merged, want)
	}

	// 2. 上游仅轮换 musickey、未返回新 refresh_key 时保留旧 refresh_key
	respBody = `{"code":0,"req":{"data":{"musickey":"NEW_KEY_2","refresh_key":""}}}`
	merged, err = p.RefreshCookie(context.Background())
	if err != nil {
		t.Fatalf("RefreshCookie (keep refresh_key) failed: %v", err)
	}
	if !strings.Contains(merged, "qm_keyst=NEW_KEY_2") || !strings.Contains(merged, "refresh_key=OLD_RK") {
		t.Fatalf("expected old refresh_key preserved, got %q", merged)
	}

	// 3. 老用户 Cookie 缺少 refresh_key 时静默跳过，不发网络请求
	hits = 0
	p.SetCookie("uin=10086; qm_keyst=OLD_KEY; qqmusic_key=OLD_KEY")
	merged, err = p.RefreshCookie(context.Background())
	if err != nil || merged != "" || hits != 0 {
		t.Fatalf("expected skip when refresh_key missing: merged=%q err=%v hits=%d", merged, err, hits)
	}

	// 4. 上游返回错误码时返回 ErrVIPRequired
	p.SetCookie("uin=10086; qm_keyst=OLD_KEY; qqmusic_key=OLD_KEY; refresh_key=BAD_RK")
	respBody = `{"code":1000}`
	if _, err := p.RefreshCookie(context.Background()); !errors.Is(err, ErrVIPRequired) {
		t.Fatalf("expected ErrVIPRequired, got %v", err)
	}

	// 5. 上游返回含分号或控制字符的脏值时拒绝写入
	respBody = `{"code":0,"req":{"data":{"musickey":"BAD;injected=1","refresh_key":"RK\r\nX"}}}`
	if _, err := p.RefreshCookie(context.Background()); !errors.Is(err, ErrVIPRequired) {
		t.Fatalf("expected ErrVIPRequired for dirty cookie values, got %v", err)
	}

	// 6. 无空格备选语法 {cookie:a||cookie:b} 不强制要求 a 存在
	altOp := &OpSpec{Body: map[string]any{"k": "{cookie:a||cookie:b}"}}
	if !canRefreshCookie(altOp, "b=1") {
		t.Fatal("expected canRefreshCookie == true for {cookie:a||cookie:b} when b is present")
	}
}

func TestDeclarativeRefreshMultiStepAndDisabled(t *testing.T) {
	cfgJSON := `{
		"online": [{
			"en": "MULTI",
			"name": "Multi",
			"login": {
				"url": "https://example.test/",
				"keys": ["token", "rt"],
				"need": ["token"],
				"refresh": {
					"steps": [
						{"url": "https://example.test/step1?rt={cookie:rt}", "save": {"ticket": "ticket"}},
						{"url": "https://example.test/step2?t={ticket}"}
					],
					"map": {"token": "access_token"}
				}
			}
		}]
	}`
	cfg, err := Parse([]byte(cfgJSON))
	if err != nil {
		t.Fatalf("Parse failed: %v", err)
	}
	p := NewOnlineProvider(cfg.Online[0], nil, "token=OLD; rt=R1")
	p.SetHTTPClient(&http.Client{Transport: roundTripFunc(func(r *http.Request) (*http.Response, error) {
		if strings.Contains(r.URL.Path, "step1") {
			return jsonResp(http.StatusOK, `{"ticket":"TK99"}`), nil
		}
		if r.URL.Query().Get("t") != "TK99" {
			t.Fatalf("step2 missing ticket: %s", r.URL.RawQuery)
		}
		return jsonResp(http.StatusOK, `{"access_token":"NEW_TOK"}`), nil
	})})
	merged, err := p.RefreshCookie(context.Background())
	if err != nil {
		t.Fatalf("multi-step RefreshCookie failed: %v", err)
	}
	if merged != "token=NEW_TOK; rt=R1" {
		t.Fatalf("merged = %q, want %q", merged, "token=NEW_TOK; rt=R1")
	}

	// disabled=true 时 HasRefresh 返回 false
	cfg.Online[0].Login.Refresh.Disabled = true
	p2 := NewOnlineProvider(cfg.Online[0], nil, "token=OLD; rt=R1")
	if p2.HasRefresh() {
		t.Fatal("expected HasRefresh() == false when disabled")
	}
}

func loadSourceMDOnline(t *testing.T, en string) (OnlineSource, map[string]string) {
	t.Helper()
	md, err := os.ReadFile(filepath.Join("..", "..", "docs", "SOURCE.md"))
	if err != nil {
		t.Fatalf("read docs/SOURCE.md failed: %v", err)
	}
	const marker = "```text\n"
	content := string(md)
	start := strings.Index(content, marker)
	if start < 0 {
		t.Fatal("tianshu block not found in docs/SOURCE.md")
	}
	start += len(marker)
	end := strings.Index(content[start:], "\n```")
	if end < 0 {
		t.Fatal("tianshu block closing fence not found in docs/SOURCE.md")
	}
	raw, err := DecodeCompressedSources(strings.TrimSpace(content[start : start+end]))
	if err != nil {
		t.Fatalf("DecodeCompressedSources failed: %v", err)
	}
	cfg, err := Parse(raw)
	if err != nil {
		t.Fatalf("Parse docs/SOURCE.md tianshu failed: %v", err)
	}
	for _, s := range cfg.Online {
		if s.En == en {
			return s, cfg.Headers
		}
	}
	t.Fatalf("%s not found in docs/SOURCE.md tianshu", en)
	return OnlineSource{}, nil
}

func TestSourceMDTXQQRefreshAndProfileConfig(t *testing.T) {
	tx, headers := loadSourceMDOnline(t, "TXQQ")
	p := NewOnlineProvider(tx, headers, "uin=123456; qm_keyst=K1; qqmusic_key=K1")
	if !p.HasRefresh() || !p.HasProfile() {
		t.Fatalf("TXQQ expected HasRefresh=%v HasProfile=%v", p.HasRefresh(), p.HasProfile())
	}
	if p.RefreshInterval() != defaultRefreshInterval {
		t.Fatalf("TXQQ RefreshInterval = %v, want %v", p.RefreshInterval(), defaultRefreshInterval)
	}
	p.SetHTTPClient(&http.Client{Transport: roundTripFunc(func(r *http.Request) (*http.Response, error) {
		if strings.Contains(r.URL.Path, "musicu.fcg") {
			return jsonResp(http.StatusOK, `{"code":0,"req":{"code":0,"data":{"musickey":"K2","refresh_key":"","musickeyCreateTime":1797693346}}}`), nil
		}
		if strings.Contains(r.URL.Path, "fcg_get_profile_homepage.fcg") {
			return jsonResp(http.StatusOK, `{"code":0,"data":{"creator":{"nick":"测试用户","headpic":"https://example.test/a.jpg","uin":"123456"}}}`), nil
		}
		return jsonResp(http.StatusNotFound, `{}`), nil
	})})

	merged, err := p.RefreshCookie(context.Background())
	if err != nil {
		t.Fatalf("TXQQ RefreshCookie failed: %v", err)
	}
	if !strings.Contains(merged, "qm_keyst=K2") || !strings.Contains(merged, "qqmusic_key=K2") || !strings.Contains(merged, "psrf_musickey_createtime=1797693346") {
		t.Fatalf("unexpected TXQQ merged cookie: %q", merged)
	}
	info, err := p.ProfileWithCookie(context.Background(), merged)
	if err != nil {
		t.Fatalf("TXQQ ProfileWithCookie failed: %v", err)
	}
	if info.Nickname != "测试用户" || info.UserID != "123456" {
		t.Fatalf("unexpected TXQQ profile: %+v", info)
	}
}

func TestDeclarativeRefreshSetCookie(t *testing.T) {
	cfgJSON := `{
		"online": [{
			"en": "SCMOCK",
			"name": "SetCookieMock",
			"ok": {"code": 200},
			"login": {
				"url": "https://example.test/",
				"keys": ["MUSIC_U", "__csrf", "MUSIC_R_U"],
				"need": ["MUSIC_U"],
				"refresh": {
					"url": "https://example.test/api/login/token/refresh",
					"method": "POST",
					"cookie": true,
					"ttl": 86400,
					"need": ["MUSIC_U"],
					"map": {
						"MUSIC_U": "set_cookie:MUSIC_U",
						"__csrf": "set_cookie:__csrf",
						"MUSIC_R_U": "set_cookie:MUSIC_R_U"
					}
				}
			}
		}]
	}`
	cfg, err := Parse([]byte(cfgJSON))
	if err != nil {
		t.Fatalf("Parse failed: %v", err)
	}
	p := NewOnlineProvider(cfg.Online[0], nil, "MUSIC_U=OLD_U; __csrf=OLD_CSRF; MUSIC_R_U=OLD_RU")
	if !p.HasRefresh() || !p.CanRefresh() {
		t.Fatalf("expected HasRefresh && CanRefresh")
	}
	if got := p.RefreshInterval(); got != 24*time.Hour {
		t.Fatalf("RefreshInterval = %v, want 24h", got)
	}

	var respHdr http.Header
	respBody := `{"code":200,"bizCode":"200"}`
	p.SetHTTPClient(&http.Client{Transport: roundTripFunc(func(r *http.Request) (*http.Response, error) {
		if r.Method != http.MethodPost {
			t.Errorf("method = %s, want POST", r.Method)
		}
		if !strings.Contains(r.Header.Get("Cookie"), "MUSIC_U=OLD_U") {
			t.Errorf("missing Cookie header: %q", r.Header.Get("Cookie"))
		}
		h := http.Header{"Content-Type": []string{"application/json"}}
		for k, vals := range respHdr {
			h[k] = append([]string(nil), vals...)
		}
		return &http.Response{
			StatusCode: http.StatusOK,
			Header:     h,
			Body:       io.NopCloser(strings.NewReader(respBody)),
		}, nil
	})})

	// 1. 从 Set-Cookie 更新 MUSIC_U 与 __csrf，忽略 Max-Age=0/过期清理项，保留旧 MUSIC_R_U
	respHdr = http.Header{
		"Set-Cookie": []string{
			"MUSIC_U=NEW_U; Max-Age=15552000; Path=/",
			"__csrf=NEW_CSRF; Max-Age=1296010; Path=/",
			"MUSIC_R_U=deleted; Max-Age=0; Path=/",
		},
	}
	merged, err := p.RefreshCookie(context.Background())
	if err != nil {
		t.Fatalf("RefreshCookie failed: %v", err)
	}
	want := "MUSIC_U=NEW_U; __csrf=NEW_CSRF; MUSIC_R_U=OLD_RU"
	if merged != want {
		t.Fatalf("merged = %q, want %q", merged, want)
	}

	// 2. 响应无有效 Set-Cookie（含过期 Expires）时返回 ErrVIPRequired
	respHdr = http.Header{
		"Set-Cookie": []string{"MUSIC_U=expired; Expires=Thu, 01 Jan 1970 00:00:00 GMT; Path=/"},
	}
	if _, err := p.RefreshCookie(context.Background()); !errors.Is(err, ErrVIPRequired) {
		t.Fatalf("expected ErrVIPRequired when only expired Set-Cookie, got %v", err)
	}

	// 3. 上游返回 301 业务码时返回 ErrVIPRequired
	respBody = `{"code":301}`
	respHdr = http.Header{"Set-Cookie": []string{"MUSIC_U=SHOULD_NOT_APPLY; Path=/"}}
	if _, err := p.RefreshCookie(context.Background()); !errors.Is(err, ErrVIPRequired) {
		t.Fatalf("expected ErrVIPRequired on code 301, got %v", err)
	}

	// 4. 模板花括号写法 {set_cookie:...} 与裸前缀等价（且可避免旧版核心将其误作字面量写入）
	cfg.Online[0].Login.Refresh.Map = map[string]string{
		"MUSIC_U":   "{set_cookie:MUSIC_U}",
		"__csrf":    "{set_cookie:__csrf}",
		"MUSIC_R_U": "{set_cookie:MUSIC_R_U}",
	}
	pBrace := NewOnlineProvider(cfg.Online[0], nil, "MUSIC_U=OLD_U; __csrf=OLD_CSRF; MUSIC_R_U=OLD_RU")
	pBrace.SetHTTPClient(&http.Client{Transport: roundTripFunc(func(r *http.Request) (*http.Response, error) {
		return &http.Response{
			StatusCode: http.StatusOK,
			Header: http.Header{
				"Content-Type": []string{"application/json"},
				"Set-Cookie": []string{
					"MUSIC_U=BRACE_U; Max-Age=15552000; Path=/",
					"__csrf=BRACE_CSRF; Max-Age=1296010; Path=/",
				},
			},
			Body: io.NopCloser(strings.NewReader(`{"code":200}`)),
		}, nil
	})})
	merged, err = pBrace.RefreshCookie(context.Background())
	if err != nil {
		t.Fatalf("RefreshCookie ({set_cookie:...}) failed: %v", err)
	}
	if wantBrace := "MUSIC_U=BRACE_U; __csrf=BRACE_CSRF; MUSIC_R_U=OLD_RU"; merged != wantBrace {
		t.Fatalf("merged ({set_cookie:...}) = %q, want %q", merged, wantBrace)
	}
}

func TestSourceMDNTESRefreshAndQRConfig(t *testing.T) {
	ntes, headers := loadSourceMDOnline(t, "NTES")
	if ntes.Login == nil || ntes.Login.QR == nil {
		t.Fatal("NTES login/qr not found in docs/SOURCE.md tianshu")
	}
	if ntes.Login.QR.Create.Method != http.MethodPost || !strings.Contains(ntes.Login.QR.Create.URL, "interface.music.163.com") {
		t.Fatalf("unexpected NTES qr create: %+v", ntes.Login.QR.Create)
	}
	if ntes.Login.QR.Poll.Method != http.MethodPost || !strings.Contains(ntes.Login.QR.Poll.URL, "interface.music.163.com") {
		t.Fatalf("unexpected NTES qr poll: %+v", ntes.Login.QR.Poll)
	}
	if len(ntes.Login.QR.Poll.Failed) < 4 {
		t.Fatalf("expected expanded NTES qr failed codes, got %v", ntes.Login.QR.Poll.Failed)
	}

	p := NewOnlineProvider(ntes, headers, "MUSIC_U=OLD_U; __csrf=OLD_C")
	if !p.HasRefresh() || !p.CanRefresh() {
		t.Fatalf("NTES expected HasRefresh=%v CanRefresh=%v", p.HasRefresh(), p.CanRefresh())
	}
	if got := p.RefreshInterval(); got != 24*time.Hour {
		t.Fatalf("NTES RefreshInterval = %v, want 24h", got)
	}
	p.SetHTTPClient(&http.Client{Transport: roundTripFunc(func(r *http.Request) (*http.Response, error) {
		if !strings.Contains(r.URL.Path, "/api/login/token/refresh") {
			return jsonResp(http.StatusNotFound, `{}`), nil
		}
		gotCookie := r.Header.Get("Cookie")
		if !strings.Contains(gotCookie, "MUSIC_U=OLD_U") || !strings.Contains(gotCookie, "os=pc") || !strings.Contains(gotCookie, "appver=") {
			t.Errorf("NTES refresh Cookie 缺少客户端标识或凭据: %q", gotCookie)
		}
		return &http.Response{
			StatusCode: http.StatusOK,
			Header: http.Header{
				"Content-Type": []string{"application/json"},
				"Set-Cookie": []string{
					"MUSIC_U=NEW_U; Max-Age=15552000; Path=/",
					"__csrf=NEW_C; Max-Age=1296010; Path=/",
				},
			},
			Body: io.NopCloser(strings.NewReader(`{"code":200,"bizCode":"200"}`)),
		}, nil
	})})
	merged, err := p.RefreshCookie(context.Background())
	if err != nil {
		t.Fatalf("NTES RefreshCookie failed: %v", err)
	}
	if merged != "MUSIC_U=NEW_U; __csrf=NEW_C" {
		t.Fatalf("unexpected NTES merged cookie: %q", merged)
	}
}
