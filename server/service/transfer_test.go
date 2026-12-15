package service

import (
	"bytes"
	"context"
	"errors"
	"io"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"muziko/netx"
	"muziko/store"
)

func TestReadBounded(t *testing.T) {
	exact := bytes.Repeat([]byte("a"), 16)
	got, err := readBounded(bytes.NewReader(exact), 16)
	if err != nil || !bytes.Equal(got, exact) {
		t.Fatalf("exact size failed: err=%v len=%d", err, len(got))
	}
	over := bytes.Repeat([]byte("a"), 17)
	if _, err := readBounded(bytes.NewReader(over), 16); err == nil {
		t.Fatalf("expected size limit error for max+1 bytes")
	}
}

func TestImportTransferURLGuardsAndHTMLHint(t *testing.T) {
	s := &Service{UserStore: store.New(filepath.Join(t.TempDir(), "muziko.json"))}
	ctx := context.Background()
	tok := "0123456789abcdef0123456789abcdef"

	// 1. Block 169.254.169.254 and 0.0.0.0
	for _, blocked := range []string{
		"http://169.254.169.254/t/" + tok,
		"http://0.0.0.0:8100/t/" + tok,
		"http://[::ffff:169.254.169.254]/t/" + tok,
	} {
		if _, err := s.ImportTransfer(ctx, "", blocked, "", "zh", false, false); !errors.Is(err, netx.ErrRestrictedURL) {
			t.Fatalf("expected ErrRestrictedURL for %q, got %v", blocked, err)
		}
	}

	// 2. HTML Content-Type and <html/<!doctype body return clear hint
	htmlSrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/t/11111111111111111111111111111111":
			w.Header().Set("Content-Type", "text/html; charset=utf-8")
			_, _ = w.Write([]byte(`{"ok":true}`))
		case "/t/22222222222222222222222222222222":
			w.Header().Set("Content-Type", "text/plain")
			_, _ = w.Write([]byte(`<!doctype html><html></html>`))
		case "/t/33333333333333333333333333333333":
			w.Header().Set("Content-Type", "text/plain")
			_, _ = w.Write([]byte(`<html><body>hi</body></html>`))
		default:
			w.Header().Set("Content-Type", "application/json")
			_, _ = w.Write([]byte(`{"theme":"dark"}`))
		}
	}))
	defer htmlSrv.Close()

	for _, p := range []string{
		"/t/11111111111111111111111111111111",
		"/t/22222222222222222222222222222222",
		"/t/33333333333333333333333333333333",
	} {
		if _, err := s.ImportTransfer(ctx, "", htmlSrv.URL+p, "", "zh", false, false); err == nil || !strings.Contains(err.Error(), "请使用下载链接或天书") {
			t.Fatalf("expected zh HTML hint for %s, got %v", p, err)
		}
		if _, err := s.ImportTransfer(ctx, "", htmlSrv.URL+p, "", "en", false, false); err == nil || !strings.Contains(err.Error(), "Please use a download link or Tianshu") {
			t.Fatalf("expected en HTML hint for %s, got %v", p, err)
		}
	}

	// 3. Valid LAN/loopback transfer download URL succeeds
	res, err := s.ImportTransfer(ctx, "", htmlSrv.URL+"/t/"+tok, "", "zh", false, false)
	if err != nil || res.Kind != "user" {
		t.Fatalf("expected valid transfer URL to import, got res=%+v err=%v", res, err)
	}
}

func TestServeTransferHTTPPostChecksExpiryBeforeCommit(t *testing.T) {
	s := &Service{UserStore: store.New(filepath.Join(t.TempDir(), "muziko.json"))}
	token := "abcdef0123456789abcdef0123456789"
	sess := &transferSession{
		id:        token,
		kind:      "user",
		lang:      "zh",
		expiresAt: time.Now().Add(time.Minute),
	}
	s.transfer.sessions = map[string]*transferSession{token: sess}

	// Wrap body reader so session expires right as the body is read (after initial check, before commit).
	body := &expiringReader{
		data: []byte(`{"theme":"dark"}`),
		onRead: func() {
			s.transfer.mu.Lock()
			sess.expiresAt = time.Now().Add(-time.Second)
			s.transfer.mu.Unlock()
		},
	}
	rec := httptest.NewRecorder()
	s.ServeTransferHTTP(rec, httptest.NewRequest(http.MethodPost, "/t/"+token, body), token)
	if rec.Code != http.StatusGone {
		t.Fatalf("expected 410 Gone when session expires before commit, got %d (%s)", rec.Code, rec.Body.String())
	}
	if sess.received {
		t.Fatalf("expired session must not record received=true")
	}
}

type expiringReader struct {
	data   []byte
	off    int
	onRead func()
	fired  bool
}

func (r *expiringReader) Read(p []byte) (int, error) {
	if !r.fired && r.onRead != nil {
		r.fired = true
		r.onRead()
	}
	if r.off >= len(r.data) {
		return 0, io.EOF
	}
	n := copy(p, r.data[r.off:])
	r.off += n
	if r.off >= len(r.data) {
		return n, nil
	}
	return n, nil
}
