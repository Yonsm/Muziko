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
	"muziko/config"
	"muziko/internal/update"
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

func TestInvokeServiceCheckUpdateLocalAndRemote(t *testing.T) {
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`{
			"version": "2.1.0",
			"releaseNotes": "C-ABI update test",
			"releaseUrl": "https://github.com/Yonsm/Muziko/releases/tag/2.1.0",
			"assets": [
				{"name": "muziko-macos-arm64.zip", "url": "https://dl.example/muziko-macos-arm64.zip", "size": 4096}
			]
		}`))
	}))
	defer upstream.Close()

	// 1. 本地模式 C-ABI check_update
	h := newTestCAPIHandle(t, filepath.Join(t.TempDir(), "muziko.json"))
	h.svc.Updater = update.NewChecker(update.CheckerConfig{
		LatestJSONURL: upstream.URL,
		GitHubAPIURL:  upstream.URL + "/unused",
		ServerVersion: func() string { return "1.0.0" },
	})
	out, err := invokeService(h, "check_update", []byte(`{"platform":"macos","arch":"arm64","clientVersion":"1.2.0","force":true}`))
	if err != nil {
		t.Fatalf("local check_update failed: %v", err)
	}
	var res update.Result
	if err := json.Unmarshal(out, &res); err != nil {
		t.Fatalf("unmarshal local check_update: %v", err)
	}
	if !res.HasUpdate || res.CurrentVersion != "1.2.0" || res.LatestVersion != "2.1.0" || res.AssetName != "muziko-macos-arm64.zip" {
		t.Fatalf("unexpected local check_update result: %+v", res)
	}

	// 2. 远程模式透传（自动补齐 clientVersion 并保留远程 serverCurrentVersion/serverHasUpdate）
	prevVer := config.Version
	config.Version = "1.5.0"
	defer func() { config.Version = prevVer }()

	var seenBody string
	remoteSrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		b, _ := io.ReadAll(r.Body)
		seenBody = string(b)
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`{"currentVersion":"1.5.0","hasUpdate":true,"serverCurrentVersion":"2.1.0","serverHasUpdate":false,"latestVersion":"2.1.0","publishedAt":"","releaseNotes":"","releaseUrl":"","downloadUrl":"","assetName":"","assetSize":0,"sha256":"","checkedAt":"2026-12-15T00:00:00Z"}`))
	}))
	defer remoteSrv.Close()

	h.setRemote(service.RemoteConfig{BaseURL: remoteSrv.URL})
	remoteOut, err := invokeService(h, "check_update", []byte(`{"platform":"macos","arch":"arm64"}`))
	if err != nil {
		t.Fatalf("remote check_update failed: %v", err)
	}
	if !strings.Contains(seenBody, `"clientVersion":"1.5.0"`) {
		t.Fatalf("expected remote check_update to inject config.Version as clientVersion, got %s", seenBody)
	}
	var remoteRes update.Result
	if err := json.Unmarshal(remoteOut, &remoteRes); err != nil {
		t.Fatalf("unmarshal remote check_update: %v", err)
	}
	if !remoteRes.HasUpdate || remoteRes.ServerCurrentVersion != "2.1.0" || remoteRes.ServerHasUpdate {
		t.Fatalf("unexpected remote check_update result: %+v", remoteRes)
	}

	// 3. 远程服务器为旧版本（不支持 check_update）时自动回退本机检查
	oldRemote := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusBadRequest)
		_, _ = w.Write([]byte(`{"error":"unknown op: check_update"}`))
	}))
	defer oldRemote.Close()
	h.setRemote(service.RemoteConfig{BaseURL: oldRemote.URL})
	fallbackOut, err := invokeService(h, "check_update", []byte(`{"platform":"macos","arch":"arm64","clientVersion":"1.2.0"}`))
	if err != nil {
		t.Fatalf("old remote fallback check_update failed: %v", err)
	}
	var fallbackRes update.Result
	if err := json.Unmarshal(fallbackOut, &fallbackRes); err != nil {
		t.Fatalf("unmarshal fallback check_update: %v", err)
	}
	if !fallbackRes.HasUpdate || fallbackRes.ServerCurrentVersion != "" || fallbackRes.ServerHasUpdate {
		t.Fatalf("expected local fallback with cleared server fields, got %+v", fallbackRes)
	}
}
