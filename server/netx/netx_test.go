package netx

import (
	"context"
	"errors"
	"net"
	"net/http"
	"net/http/httptest"
	"net/url"
	"testing"
	"time"
)

func TestProxyIPAndURLValidation(t *testing.T) {
	blockedIPs := []string{"127.0.0.1", "::1", "0.0.0.0", "0.10.0.1", "::", "169.254.1.2", "169.254.169.254", "224.0.0.1"}
	for _, s := range blockedIPs {
		if !IsBlockedProxyIP(net.ParseIP(s)) {
			t.Fatalf("IsBlockedProxyIP(%s) = false, want true", s)
		}
	}
	allowedIPs := []string{"192.168.1.10", "10.0.0.8", "172.16.0.1", "100.64.0.5", "8.8.8.8"}
	for _, s := range allowedIPs {
		if IsBlockedProxyIP(net.ParseIP(s)) {
			t.Fatalf("IsBlockedProxyIP(%s) = true, want false", s)
		}
	}
	if IsBlockedProxyIP(nil) {
		t.Fatal("IsBlockedProxyIP(nil) = true, want false")
	}

	ctx := context.Background()
	if err := ValidateProxyURL(ctx, nil); !errors.Is(err, ErrRestrictedURL) {
		t.Fatalf("ValidateProxyURL(nil) err = %v, want ErrRestrictedURL", err)
	}
	badURLs := []string{
		"file:///etc/passwd",
		"ftp://example.com/a.mp3",
		"https:///missing-host.mp3",
		"http://localhost:8080/a.mp3",
		"http://sub.localhost./a.mp3",
		"http://127.0.0.1:8090/a.mp3",
		"http://[::1]:8090/a.mp3",
		"http://[::ffff:127.0.0.1]/a.mp3",
		"http://169.254.169.254/latest/meta-data/",
	}
	for _, raw := range badURLs {
		u, err := url.Parse(raw)
		if err != nil {
			t.Fatalf("url.Parse(%q): %v", raw, err)
		}
		if err := ValidateProxyURL(ctx, u); !errors.Is(err, ErrRestrictedURL) {
			t.Fatalf("ValidateProxyURL(%q) = %v, want ErrRestrictedURL", raw, err)
		}
	}
	goodURLs := []string{
		"http://192.168.1.20:8090/m/1",
		"https://cdn.example.com/track.flac?token=abc",
	}
	for _, raw := range goodURLs {
		u, _ := url.Parse(raw)
		if err := ValidateProxyURL(ctx, u); err != nil {
			t.Fatalf("ValidateProxyURL(%q) unexpected error: %v", raw, err)
		}
	}
}

func TestSafeProxyHTTPClientBlocksLoopbackAndRedirects(t *testing.T) {
	cli := SafeProxyHTTPClient(2*time.Second, 4, 3*time.Second)

	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusOK)
	}))
	defer srv.Close()
	if _, err := cli.Get(srv.URL); !errors.Is(err, ErrRestrictedURL) {
		t.Fatalf("SafeProxyHTTPClient dialed loopback server without ErrRestrictedURL: %v", err)
	}

	reqLoop, _ := http.NewRequest(http.MethodGet, "http://127.0.0.1/hop", nil)
	if err := cli.CheckRedirect(reqLoop, []*http.Request{{}}); !errors.Is(err, ErrRestrictedURL) {
		t.Fatalf("CheckRedirect(loopback) = %v, want ErrRestrictedURL", err)
	}
	reqFile, _ := http.NewRequest(http.MethodGet, "file:///etc/passwd", nil)
	if err := cli.CheckRedirect(reqFile, []*http.Request{{}}); !errors.Is(err, ErrRestrictedURL) {
		t.Fatalf("CheckRedirect(file) = %v, want ErrRestrictedURL", err)
	}
	reqOK, _ := http.NewRequest(http.MethodGet, "https://cdn.example.com/next", nil)
	if err := cli.CheckRedirect(reqOK, make([]*http.Request, 10)); err == nil {
		t.Fatal("CheckRedirect should reject >=10 hops")
	}
}

func TestStreamURLAndMediaContentType(t *testing.T) {
	orig := "https://cdn.example.com/a/b?k=1&v=2"
	got, err := DecodeStreamURL(EncodeStreamURL(orig))
	if err != nil || got != orig {
		t.Fatalf("DecodeStreamURL(EncodeStreamURL) = (%q, %v), want %q", got, err, orig)
	}
	if _, err := DecodeStreamURL("%%%"); err == nil {
		t.Fatal("DecodeStreamURL should fail on invalid base64")
	}

	for _, okCT := range []string{
		"", "audio/mpeg", `audio/mp4; codecs="mp4a.40.2"`, "video/mp2t",
		"application/octet-stream", "binary/octet-stream", "application/vnd.apple.mpegurl",
	} {
		if !IsAllowedMediaContentType(okCT) {
			t.Fatalf("IsAllowedMediaContentType(%q) = false, want true", okCT)
		}
	}
	for _, badCT := range []string{"text/html", "application/json; charset=utf-8", "text/plain", "bad/content/type"} {
		if IsAllowedMediaContentType(badCT) {
			t.Fatalf("IsAllowedMediaContentType(%q) = true, want false", badCT)
		}
	}

	cases := []struct {
		ct, url, want string
	}{
		{"audio/mpeg", "https://cdn.example.com/1.flac?auth=1", "audio/flac"},
		{"application/octet-stream", "https://cdn.example.com/seg.m4s?e=1", "audio/mp4"},
		{"binary/octet-stream", "https://cdn.example.com/a.m4a", "audio/mp4"},
		{"audio/wav", "https://cdn.example.com/live.m3u8#x", "application/vnd.apple.mpegurl"},
		{"application/octet-stream", "https://cdn.example.com/stream?fmt=.flac", "audio/flac"},
		{"", "https://cdn.example.com/stream", "audio/mpeg"},
		{"audio/wav", "https://cdn.example.com/stream", "audio/wav"},
	}
	for _, tc := range cases {
		if got := NormalizeMediaContentType(tc.ct, tc.url); got != tc.want {
			t.Fatalf("NormalizeMediaContentType(%q, %q) = %q, want %q", tc.ct, tc.url, got, tc.want)
		}
	}
}
