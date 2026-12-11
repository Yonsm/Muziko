package source

import (
	"context"
	"errors"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

func resetWBICacheForTest() {
	wbiCache.mu.Lock()
	wbiCache.key = ""
	wbiCache.exp = time.Time{}
	wbiCache.failUntil = time.Time{}
	wbiCache.inflight = nil
	wbiCache.mu.Unlock()
}

func TestWBIMixinKeySingleflightAndCancelIsolation(t *testing.T) {
	resetWBICacheForTest()
	defer resetWBICacheForTest()

	var hits atomic.Int32
	gate := make(chan struct{})
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		hits.Add(1)
		<-gate
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`{"data":{"wbi_img":{"img_url":"https://i0.hdslb.com/bfs/wbi/7cd084941338484aae1ad9425b84077c.png","sub_url":"https://i0.hdslb.com/bfs/wbi/4932caff0ff746eab6f01bf08b70ac45.png"}}}`))
	}))
	defer srv.Close()

	origURL := wbiNavURL
	wbiNavURL = srv.URL
	defer func() { wbiNavURL = origURL }()

	cli := srv.Client()
	cancelCtx, cancel := context.WithCancel(context.Background())

	var wg sync.WaitGroup
	var key1, key2 string
	var errCancel, err1, err2 error

	wg.Add(3)
	go func() {
		defer wg.Done()
		_, errCancel = getWBIMixinKey(cancelCtx, cli)
	}()
	go func() {
		defer wg.Done()
		key1, err1 = getWBIMixinKey(context.Background(), cli)
	}()
	go func() {
		defer wg.Done()
		key2, err2 = getWBIMixinKey(context.Background(), cli)
	}()

	time.Sleep(40 * time.Millisecond)
	cancel()
	time.Sleep(20 * time.Millisecond)
	close(gate)
	wg.Wait()

	if !errors.Is(errCancel, context.Canceled) {
		t.Fatalf("expected context.Canceled for cancelled caller, got %v", errCancel)
	}
	if err1 != nil || err2 != nil {
		t.Fatalf("expected non-cancelled callers to succeed, got err1=%v err2=%v", err1, err2)
	}
	if key1 == "" || key1 != key2 {
		t.Fatalf("unexpected keys: key1=%q key2=%q", key1, key2)
	}
	if got := hits.Load(); got != 1 {
		t.Fatalf("expected singleflight 1 upstream hit, got %d", got)
	}
}

func TestWBIMixinKeyNetworkErrorNoCooldown(t *testing.T) {
	resetWBICacheForTest()
	defer resetWBICacheForTest()

	closedSrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {}))
	closedURL := closedSrv.URL
	closedSrv.Close()

	origURL := wbiNavURL
	wbiNavURL = closedURL
	defer func() { wbiNavURL = origURL }()

	_, err := getWBIMixinKey(context.Background(), &http.Client{Timeout: time.Second})
	var urlErr *url.Error
	if !errors.As(err, &urlErr) {
		t.Fatalf("expected wrapped *url.Error, got %v", err)
	}

	okSrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte(`{"data":{"wbi_img":{"img_url":"https://i0.hdslb.com/bfs/wbi/7cd084941338484aae1ad9425b84077c.png","sub_url":"https://i0.hdslb.com/bfs/wbi/4932caff0ff746eab6f01bf08b70ac45.png"}}}`))
	}))
	defer okSrv.Close()
	wbiNavURL = okSrv.URL

	key, err := getWBIMixinKey(context.Background(), okSrv.Client())
	if err != nil || key == "" {
		t.Fatalf("expected immediate retry after network error to succeed without cooldown, got key=%q err=%v", key, err)
	}
}

func TestWBIMixinKeyUpstreamErrorCooldown(t *testing.T) {
	resetWBICacheForTest()
	defer resetWBICacheForTest()

	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusInternalServerError)
	}))
	defer srv.Close()

	origURL := wbiNavURL
	wbiNavURL = srv.URL
	defer func() { wbiNavURL = origURL }()

	_, err1 := getWBIMixinKey(context.Background(), srv.Client())
	if err1 == nil || !strings.Contains(err1.Error(), "500") {
		t.Fatalf("expected 500 error, got %v", err1)
	}
	_, err2 := getWBIMixinKey(context.Background(), srv.Client())
	if err2 == nil || !strings.Contains(err2.Error(), "冷却中") {
		t.Fatalf("expected cooldown error on second call, got %v", err2)
	}
}
