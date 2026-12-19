package service

import (
	"context"
	"io"
	"net/http"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"muziko/config"
	"muziko/source"
)

type roundTripFunc func(*http.Request) (*http.Response, error)

func (f roundTripFunc) RoundTrip(r *http.Request) (*http.Response, error) { return f(r) }

func jsonHTTPResp(body string) *http.Response {
	return &http.Response{
		StatusCode: http.StatusOK,
		Header:     http.Header{"Content-Type": []string{"application/json"}},
		Body:       io.NopCloser(strings.NewReader(body)),
	}
}

func newTestRefreshService(t *testing.T, rt http.RoundTripper) *Service {
	t.Helper()
	cfgJSON := `{
		"online": [{
			"en": "TXQQ",
			"name": "腾讯",
			"ok": {"code": 0},
			"login": {
				"url": "https://example.test/",
				"keys": ["uin", "qm_keyst", "qqmusic_key", "refresh_key"],
				"need": ["uin", "qm_keyst|qqmusic_key"],
				"refresh": {
					"url": "https://example.test/refresh",
					"cookie": true,
					"body": {"rk": "{cookie:refresh_key}"},
					"map": {
						"qm_keyst": "musickey",
						"qqmusic_key": "musickey",
						"refresh_key": "refresh_key"
					}
				}
			},
			"ops": {
				"profile": {
					"url": "https://example.test/profile",
					"cookie": true,
					"map": {"name": "nick", "uid": "uid"}
				}
			}
		}]
	}`
	scfg, err := source.Parse([]byte(cfgJSON))
	if err != nil {
		t.Fatalf("Parse failed: %v", err)
	}
	reg := source.NewOnlineRegistry()
	p := source.NewOnlineProvider(scfg.Online[0], nil, "")
	p.SetHTTPClient(&http.Client{Transport: rt})
	reg.Register(p)

	return &Service{
		Cfg:       config.Config{DataFile: filepath.Join(t.TempDir(), "muziko.json")},
		Providers: reg,
		vipMeta:   make(map[string]VIP),
	}
}

func TestVerifyVIPsAutoRefreshAndPersist(t *testing.T) {
	var refreshCalls, profileCalls atomic.Int32
	s := newTestRefreshService(t, roundTripFunc(func(r *http.Request) (*http.Response, error) {
		switch r.URL.Path {
		case "/refresh":
			refreshCalls.Add(1)
			return jsonHTTPResp(`{"code":0,"musickey":"NEW_MK","refresh_key":"NEW_RK"}`), nil
		case "/profile":
			profileCalls.Add(1)
			if !strings.Contains(r.Header.Get("Cookie"), "qm_keyst=NEW_MK") {
				return jsonHTTPResp(`{"code":1000}`), nil
			}
			return jsonHTTPResp(`{"code":0,"nick":"续期用户","uid":"1001"}`), nil
		default:
			return jsonHTTPResp(`{"code":404}`), nil
		}
	}))

	oldCookie := "uin=1001; qm_keyst=OLD_MK; qqmusic_key=OLD_MK; refresh_key=OLD_RK"
	s.Providers.SetVIPCookie("TXQQ", oldCookie)
	s.vipMeta["TXQQ"] = VIP{
		Platform:  "TXQQ",
		Cookie:    oldCookie,
		UpdatedAt: time.Now().Add(-13 * time.Hour).Unix(),
	}

	s.VerifyVIPs(context.Background(), 0, "TXQQ")

	if refreshCalls.Load() != 1 || profileCalls.Load() != 1 {
		t.Fatalf("calls refresh=%d profile=%d, want 1/1", refreshCalls.Load(), profileCalls.Load())
	}
	st := s.VIPStatusOf("TXQQ")
	if st.TokenState != "valid" || st.Nickname != "续期用户" {
		t.Fatalf("unexpected VIPStatus: %+v", st)
	}
	if !strings.Contains(st.Cookie, "qm_keyst=NEW_MK") || !strings.Contains(st.Cookie, "refresh_key=NEW_RK") {
		t.Fatalf("cookie not updated: %q", st.Cookie)
	}
	loaded := LoadVIPs(s.Cfg.DataFile)
	if !strings.Contains(loaded["TXQQ"].Cookie, "qm_keyst=NEW_MK") {
		t.Fatalf("refreshed cookie not persisted: %+v", loaded["TXQQ"])
	}
}

func TestVerifyVIPsEarlyInvalidRecovery(t *testing.T) {
	var refreshCalls, profileCalls atomic.Int32
	s := newTestRefreshService(t, roundTripFunc(func(r *http.Request) (*http.Response, error) {
		switch r.URL.Path {
		case "/refresh":
			refreshCalls.Add(1)
			return jsonHTTPResp(`{"code":0,"musickey":"RECOVERED_MK","refresh_key":"RK2"}`), nil
		case "/profile":
			profileCalls.Add(1)
			if strings.Contains(r.Header.Get("Cookie"), "qm_keyst=EXPIRED_MK") {
				return jsonHTTPResp(`{"code":1000}`), nil
			}
			return jsonHTTPResp(`{"code":0,"nick":"提前恢复","uid":"1002"}`), nil
		default:
			return jsonHTTPResp(`{"code":404}`), nil
		}
	}))

	oldCookie := "uin=1002; qm_keyst=EXPIRED_MK; qqmusic_key=EXPIRED_MK; refresh_key=RK1"
	s.Providers.SetVIPCookie("TXQQ", oldCookie)
	s.vipMeta["TXQQ"] = VIP{
		Platform:  "TXQQ",
		Cookie:    oldCookie,
		UpdatedAt: time.Now().Add(-1 * time.Hour).Unix(), // 未满 12h，但上游已提前失效
	}

	s.VerifyVIPs(context.Background(), 0, "TXQQ")

	if refreshCalls.Load() != 1 || profileCalls.Load() != 2 {
		t.Fatalf("calls refresh=%d profile=%d, want 1/2", refreshCalls.Load(), profileCalls.Load())
	}
	st := s.VIPStatusOf("TXQQ")
	if st.TokenState != "valid" || !strings.Contains(st.Cookie, "qm_keyst=RECOVERED_MK") {
		t.Fatalf("expected early recovery to valid, got %+v", st)
	}
}

func TestVerifyVIPsSkipsUnrefreshableOldCookie(t *testing.T) {
	var refreshCalls, profileCalls atomic.Int32
	s := newTestRefreshService(t, roundTripFunc(func(r *http.Request) (*http.Response, error) {
		switch r.URL.Path {
		case "/refresh":
			refreshCalls.Add(1)
		case "/profile":
			profileCalls.Add(1)
		}
		return jsonHTTPResp(`{"code":0,"nick":"老用户","uid":"1003"}`), nil
	}))

	oldCookie := "uin=1003; qm_keyst=OLD_MK; qqmusic_key=OLD_MK" // 缺少 refresh_key
	s.Providers.SetVIPCookie("TXQQ", oldCookie)
	s.Providers.RecordVIPResult("TXQQ", true, "")
	s.vipMeta["TXQQ"] = VIP{
		Platform:  "TXQQ",
		Cookie:    oldCookie,
		UpdatedAt: time.Now().Add(-13 * time.Hour).Unix(),
	}

	if s.Providers.CanRefreshVIP("TXQQ") {
		t.Fatal("expected CanRefreshVIP == false when refresh_key is missing")
	}
	s.VerifyVIPs(context.Background(), 0, "TXQQ")
	s.maybeRefreshVIPAsync("TXQQ")
	time.Sleep(20 * time.Millisecond)

	if refreshCalls.Load() != 0 || profileCalls.Load() != 0 {
		t.Fatalf("expected no upstream calls for unrefreshable old cookie, got refresh=%d profile=%d", refreshCalls.Load(), profileCalls.Load())
	}
}
