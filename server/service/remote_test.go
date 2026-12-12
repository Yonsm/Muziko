package service

import (
	"context"
	"errors"
	"net"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

func TestFormatRemoteNetError(t *testing.T) {
	if got := formatRemoteNetError(context.Canceled, "zh"); !errors.Is(got, context.Canceled) {
		t.Fatalf("expected context.Canceled to pass through, got %v", got)
	}
	if got := formatRemoteNetError(context.DeadlineExceeded, "en"); !strings.Contains(got.Error(), "timed out") {
		t.Fatalf("expected English timeout message, got %q", got.Error())
	}
	if got := formatRemoteNetError(context.DeadlineExceeded, "zh"); !strings.Contains(got.Error(), "连接超时") {
		t.Fatalf("expected Chinese timeout message, got %q", got.Error())
	}
	dnsErr := &net.DNSError{Err: "no such host", Name: "bad.local"}
	if got := formatRemoteNetError(dnsErr, "en"); !strings.Contains(got.Error(), "resolve") {
		t.Fatalf("expected English DNS message, got %q", got.Error())
	}
	if got := formatRemoteNetError(errors.New("boom"), "en"); !strings.Contains(got.Error(), "Unable to reach remote server") {
		t.Fatalf("expected English fallback message, got %q", got.Error())
	}
}

func TestInvokeRemoteStatusLocalizationAndCancel(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/rpc/unauth":
			w.WriteHeader(http.StatusUnauthorized)
		case "/rpc/missing":
			w.WriteHeader(http.StatusNotFound)
		case "/rpc/fail_plain":
			w.WriteHeader(http.StatusInternalServerError)
		case "/rpc/fail_json":
			w.WriteHeader(http.StatusBadGateway)
			_, _ = w.Write([]byte(`{"error":"upstream custom error"}`))
		default:
			w.WriteHeader(http.StatusOK)
			_, _ = w.Write([]byte(`{"ok":true}`))
		}
	}))
	defer srv.Close()

	cfg := RemoteConfig{BaseURL: srv.URL}
	cli := srv.Client()

	cases := []struct {
		op   string
		raw  string
		want string
	}{
		{"unauth", `{"lang":"en"}`, "Authentication failed"},
		{"unauth", `{"lang":"zh"}`, "认证失败"},
		{"missing", `{"lang":"en"}`, "outdated"},
		{"missing", `{"lang":"zh"}`, "服务地址有误"},
		{"fail_plain", `{"lang":"en"}`, "Server error (500)"},
		{"fail_plain", `{"lang":"zh"}`, "服务异常（500）"},
		{"fail_json", `{"lang":"en"}`, "upstream custom error"},
	}
	for _, tc := range cases {
		_, err := InvokeRemote(context.Background(), cfg, cli, tc.op, []byte(tc.raw), nil)
		if err == nil || !strings.Contains(err.Error(), tc.want) {
			t.Fatalf("op=%s raw=%s: want substring %q, got %v", tc.op, tc.raw, tc.want, err)
		}
	}

	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	_, err := InvokeRemote(ctx, cfg, cli, "health", []byte(`{"lang":"en"}`), nil)
	if !errors.Is(err, context.Canceled) {
		t.Fatalf("expected context.Canceled on canceled request, got %v", err)
	}
}
