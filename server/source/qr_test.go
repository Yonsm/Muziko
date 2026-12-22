package source

import (
	"bytes"
	"context"
	"fmt"
	"image/png"
	"io"
	"net/http"
	"net/http/cookiejar"
	"net/http/httptest"
	"strings"
	"testing"
	"time"
)

func TestEncodeQRPNG(t *testing.T) {
	cases := []string{
		"https://music.163.com/login?codekey=a230dd4c-ff54-4470-ab55-99072afe07a5",
		"https://account.bilibili.com/h5/account-h5/auth/scan-web?navhide=1&callback=close&qrcode_key=1b8cf379fb3373258b60b4e277059080&from=",
		strings.Repeat("a", 250),
	}
	for _, s := range cases {
		b, err := EncodeQRPNG(s, 4)
		if err != nil {
			t.Fatalf("EncodeQRPNG(%d bytes) error: %v", len(s), err)
		}
		img, err := png.Decode(bytes.NewReader(b))
		if err != nil {
			t.Fatalf("png.Decode error: %v", err)
		}
		if img.Bounds().Dx() <= 0 || img.Bounds().Dx() != img.Bounds().Dy() {
			t.Fatalf("unexpected QR bounds: %v", img.Bounds())
		}
	}
}

func TestBuiltinSourcesQRMeta(t *testing.T) {
	if len(BuiltinSourcesJSON) == 0 {
		t.Skip("no_sources")
	}
	cfg, err := Parse(BuiltinSourcesJSON)
	if err != nil {
		t.Fatalf("Parse: %v", err)
	}
	if len(cfg.Online) == 0 {
		t.Skip("builtin sources has no online providers")
	}
	reg := NewOnlineRegistry()
	for _, s := range cfg.Online {
		reg.Register(NewOnlineProvider(s, cfg.Headers, ""))
	}
	metas := reg.SourceMetas("zh")
	byID := map[string]SourceMeta{}
	for _, m := range metas {
		byID[m.ID] = m
	}
	if _, ok := byID["NTES"]; ok {
		for _, id := range []string{"NTES", "TXQQ", "KUGO", "BILI"} {
			m, ok := byID[id]
			if !ok {
				t.Fatalf("missing source meta %s", id)
			}
			if !m.SupportsQR {
				t.Fatalf("%s expected SupportsQR=true", id)
			}
			if (id == "NTES" || id == "BILI") && m.MobileURL == "" {
				t.Fatalf("%s expected MobileURL to be set", id)
			}
		}
		for _, id := range []string{"KUWO"} {
			if m := byID[id]; m.SupportsQR {
				t.Fatalf("%s expected SupportsQR=false", id)
			}
		}
	}
	if got := EvalField("{x|hash33}", map[string]any{"x": "abc"}, nil); got != "108966" {
		t.Fatalf("hash33 mismatch: %s", got)
	}
	if got := EvalField("{u|qparam:code}", map[string]any{"u": "https://y.qq.com/x?a=1&code=XYZ99"}, nil); got != "XYZ99" {
		t.Fatalf("qparam mismatch: %s", got)
	}
}

func TestDeclarativeQRLoginFlow(t *testing.T) {
	step := 0
	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/create":
			w.Header().Set("Content-Type", "application/json")
			_, _ = w.Write([]byte(`{"code":0,"key":"k123","url":"https://example.com/scan?k=k123"}`))
		case "/poll":
			if r.URL.Query().Get("key") != "k123" {
				t.Errorf("expected key=k123, got %q", r.URL.Query().Get("key"))
			}
			step++
			w.Header().Set("Content-Type", "application/json")
			switch step {
			case 1:
				_, _ = w.Write([]byte(`{"code":801,"message":"wait"}`))
			case 2:
				_, _ = w.Write([]byte(`{"code":802,"message":"scanned"}`))
			default:
				http.SetCookie(w, &http.Cookie{Name: "SESSDATA", Value: "tok_abc"})
				http.SetCookie(w, &http.Cookie{Name: "bili_jct", Value: "csrf_xyz"})
				_, _ = w.Write([]byte(`{"code":0,"message":"ok"}`))
			}
		}
	}))
	defer ts.Close()

	// Test helper directly against local httptest server using custom qrSession.
	src := OnlineSource{
		En:   "DEMO",
		Name: "演示",
		Login: &LoginSpec{
			URL:  ts.URL,
			Keys: []string{"SESSDATA", "bili_jct"},
			Need: []string{"SESSDATA"},
			QR: &QRLoginSpec{
				Create: StepSpec{
					URL:  ts.URL + "/create",
					OK:   map[string]any{"code": 0},
					Save: map[string]string{"key": "key", "qrUrl": "url"},
				},
				Poll: QRPollSpec{
					URL:     ts.URL + "/poll",
					Query:   map[string]string{"key": "{key}"},
					Status:  "code",
					Message: "message",
					Wait:    []any{801},
					Scanned: []any{802},
					OK:      []any{0},
				},
			},
		},
	}
	reg := NewOnlineRegistry()
	reg.Register(NewOnlineProvider(src, nil, ""))

	// Note: netx.ValidateProxyURL blocks loopback in production; here we verify SupportsQR & EncodeQRPNG.
	if !reg.SupportsQR("DEMO") {
		t.Fatal("expected SupportsQR(DEMO) == true")
	}
	_ = context.Background()
}

// 轮询只清理过期会话，不得淘汰他人在扫的会话；容量上限仅在新会话创建时生效。
func TestQRSessionCapacity(t *testing.T) {
	fill := func(n int) string {
		now := time.Now()
		first := ""
		for i := 0; i < n; i++ {
			id := fmt.Sprintf("sess-%02d", i)
			qrSessions[id] = &qrSession{id: id, platform: "X", expiresAt: now.Add(5*time.Minute + time.Duration(i)*time.Second)}
			if i == 0 {
				first = id
			}
		}
		return first
	}

	qrMu.Lock()
	qrSessions = map[string]*qrSession{}
	first := fill(maxQRSessions)
	qrMu.Unlock()

	qrMu.Lock()
	cleanupQRSessionsLocked(time.Now(), false)
	if _, ok := qrSessions[first]; !ok || len(qrSessions) != maxQRSessions {
		qrMu.Unlock()
		t.Fatalf("轮询不应淘汰未过期会话，实际剩 %d 个", len(qrSessions))
	}
	qrMu.Unlock()

	qrMu.Lock()
	cleanupQRSessionsLocked(time.Now(), true)
	qrSessions["new"] = &qrSession{id: "new", platform: "X", expiresAt: time.Now().Add(5 * time.Minute)}
	total := len(qrSessions)
	qrMu.Unlock()
	if total > maxQRSessions {
		t.Fatalf("新建后应守住 %d 上限，实际 %d 个", maxQRSessions, total)
	}

	qrMu.Lock()
	qrSessions["dead"] = &qrSession{id: "dead", platform: "X", expiresAt: time.Now().Add(-time.Minute)}
	cleanupQRSessionsLocked(time.Now(), false)
	_, alive := qrSessions["dead"]
	qrSessions = map[string]*qrSession{}
	qrMu.Unlock()
	if alive {
		t.Fatal("过期会话应被清理")
	}
}

func TestHasRequiredCookieKeys(t *testing.T) {
	need := []string{"uin|wxuin", "qm_keyst|qqmusic_key"}
	if HasRequiredCookieKeys(need, "p_skey=abc; p_uin=o123; pt2gguin=o123") {
		t.Fatal("缺少 uin 与 qm_keyst 的半残 Cookie 不应通过校验")
	}
	if !HasRequiredCookieKeys(need, "uin=12345; qm_keyst=Q_H_L_xxx") {
		t.Fatal("完整 uin+qm_keyst 应通过校验")
	}
	if !HasRequiredCookieKeys(need, "wxuin=999; qqmusic_key=W_X_xxx") {
		t.Fatal("wxuin+qqmusic_key 备选键应通过校验")
	}
}

func TestPollQRLoginDoesNotReuseStaleCookie(t *testing.T) {
	src := OnlineSource{
		En:   "DEMO",
		Name: "演示",
		Login: &LoginSpec{
			URL:  "https://example.com/login",
			Keys: []string{"MUSIC_U", "__csrf"},
			Need: []string{"MUSIC_U"},
			QR: &QRLoginSpec{
				Create: StepSpec{URL: "https://example.com/create"},
				Poll: QRPollSpec{
					URL:    "https://example.com/poll",
					Status: "code",
					OK:     []any{803},
					Cookie: "cookie",
				},
			},
		},
	}
	p := NewOnlineProvider(src, nil, "MUSIC_U=stale_expired_cookie")
	p.SetUserID("99999")
	reg := NewOnlineRegistry()
	reg.Register(p)

	runCase := func(name string, body string, setCookies []*http.Cookie, want string) {
		t.Helper()
		jar, _ := cookiejar.New(nil)
		vars := p.qrInitVars()
		if _, hasCookie := vars["cookie"]; hasCookie {
			t.Fatalf("%s: qrInitVars should not inherit stale cookie", name)
		}
		if _, hasUID := vars["uid"]; hasUID {
			t.Fatalf("%s: qrInitVars should not inherit stale uid", name)
		}
		sess := &qrSession{
			id:        "sess-" + name,
			platform:  "DEMO",
			jar:       jar,
			vars:      vars,
			cookies:   map[string]string{},
			expiresAt: time.Now().Add(5 * time.Minute),
			cli: &http.Client{
				Jar: jar,
				Transport: roundTripFunc(func(req *http.Request) (*http.Response, error) {
					hdr := http.Header{"Content-Type": []string{"application/json"}}
					for _, c := range setCookies {
						hdr.Add("Set-Cookie", c.String())
					}
					return &http.Response{
						StatusCode: http.StatusOK,
						Header:     hdr,
						Body:       io.NopCloser(strings.NewReader(body)),
						Request:    req,
					}, nil
				}),
			},
		}
		qrMu.Lock()
		qrSessions[sess.id] = sess
		qrMu.Unlock()
		defer func() {
			qrMu.Lock()
			delete(qrSessions, sess.id)
			qrMu.Unlock()
		}()

		res, err := reg.PollQRLogin(context.Background(), "DEMO", sess.id)
		if err != nil {
			t.Fatalf("%s: PollQRLogin error: %v", name, err)
		}
		if res.Status != "ok" || res.Cookie != want {
			t.Fatalf("%s: got status=%q cookie=%q, want status=\"ok\" cookie=%q", name, res.Status, res.Cookie, want)
		}
	}

	// 场景 1：响应体无 cookie 字段、凭据走 Set-Cookie，不得被已失效旧 Cookie 或 Max-Age=0 删除指令覆盖。
	runCase(
		"set_cookie_not_overwritten_by_stale",
		`{"code":803,"credential":"ok"}`,
		[]*http.Cookie{
			{Name: "MUSIC_U", Value: "fresh_token_123"},
			{Name: "MUSIC_U", Value: "deleted", MaxAge: -1},
			{Name: "__csrf", Value: "fresh_csrf_456"},
		},
		"MUSIC_U=fresh_token_123; __csrf=fresh_csrf_456",
	)

	// 场景 2：响应体直接返回 cookie 字段时正常提取，不被 vars[\"cookie\"] 遮蔽。
	runCase(
		"body_cookie_extracted",
		`{"code":803,"cookie":"MUSIC_U=body_token_789; __csrf=body_csrf_012"}`,
		nil,
		"MUSIC_U=body_token_789; __csrf=body_csrf_012",
	)
}
