package main

import (
	"context"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"muziko"
	"muziko/service"
	"muziko/store"
)

func TestPatchJSONObject(t *testing.T) {
	for _, in := range [][]byte{nil, []byte(""), []byte("null"), []byte(`{"a":1}`)} {
		out := patchJSONObject(in, func(m map[string]any) {
			m["ok"] = true
		})
		var got map[string]any
		if err := json.Unmarshal(out, &got); err != nil || got["ok"] != true {
			t.Fatalf("patchJSONObject(%q) failed: out=%q err=%v", string(in), string(out), err)
		}
	}
	bad := []byte("{invalid")
	if got := patchJSONObject(bad, func(m map[string]any) { m["ok"] = true }); string(got) != string(bad) {
		t.Fatalf("expected invalid JSON to return raw untouched, got %q", string(got))
	}
}

func newTestCAPIHandle(t *testing.T, dataFile string) *serviceHandle {
	t.Helper()
	cfg := muziko.Config{NoLibrary: true, DataFile: dataFile}
	if err := cfg.Normalize(); err != nil {
		t.Fatalf("Normalize: %v", err)
	}
	svc, cleanup, err := muziko.OpenService(cfg)
	if err != nil {
		t.Fatalf("OpenService: %v", err)
	}
	ctx, cancel := context.WithCancel(context.Background())
	t.Cleanup(func() {
		cancel()
		svc.CloseTransfers()
		cleanup()
	})
	return &serviceHandle{
		svc:         svc,
		cleanup:     cleanup,
		started:     time.Now(),
		closeCtx:    ctx,
		closeCancel: cancel,
	}
}

func TestInvokeServiceRemoteNullParseOnlySync(t *testing.T) {
	var lastImportBody string
	remoteSrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		op := strings.TrimPrefix(r.URL.Path, "/rpc/")
		b, _ := io.ReadAll(r.Body)
		w.Header().Set("Content-Type", "application/json")
		switch op {
		case "about":
			if !strings.Contains(string(b), `"fav":`) {
				t.Fatalf("about should include fav count, got %s", string(b))
			}
			_, _ = w.Write(b)
		case "transfer_import":
			lastImportBody = string(b)
			_, _ = w.Write([]byte(`{"ok":true,"kind":"user","json":"{\"theme\":\"dark\"}"}`))
		default:
			_, _ = w.Write([]byte(`{}`))
		}
	}))
	defer remoteSrv.Close()

	dir := t.TempDir()
	h := newTestCAPIHandle(t, filepath.Join(dir, "muziko.json"))
	h.setRemote(service.RemoteConfig{BaseURL: remoteSrv.URL})

	// 1. JSON null for about and transfer_import must not panic
	if _, err := invokeService(h, "about", []byte("null")); err != nil {
		t.Fatalf("about with null failed: %v", err)
	}
	if _, err := invokeService(h, "transfer_import", []byte("null")); err != nil {
		t.Fatalf("transfer_import with null failed: %v", err)
	}

	// 2. callerParseOnly=true must NOT write to local UserStore
	h2 := newTestCAPIHandle(t, filepath.Join(t.TempDir(), "muziko.json"))
	h2.setRemote(service.RemoteConfig{BaseURL: remoteSrv.URL})
	if _, err := invokeService(h2, "transfer_import", []byte(`{"text":"dummy","parseOnly":true}`)); err != nil {
		t.Fatalf("transfer_import parseOnly=true failed: %v", err)
	}
	if !strings.Contains(lastImportBody, `"parseOnly":true`) {
		t.Fatalf("expected parseOnly=true forwarded, got %s", lastImportBody)
	}
	exported, _ := h2.svc.UserStore.Export()
	if strings.Contains(exported, `"theme":"dark"`) {
		t.Fatalf("parseOnly=true should not persist into local UserStore: %s", exported)
	}

	// 3. callerParseOnly=false must return local UserStore.Import errors instead of swallowing them
	h2.svc.UserStore = store.New(t.TempDir()) // directory path forces flush error on Import
	if _, err := invokeService(h2, "transfer_import", []byte(`{"text":"dummy"}`)); err == nil {
		t.Fatalf("expected error when local UserStore.Import fails, got nil")
	}
}
