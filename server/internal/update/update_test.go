package update

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"net/http/httptest"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

func TestSemVerAndDevSuppression(t *testing.T) {
	for _, tc := range []struct{ a, b string; want int }{
		{"1.0.0", "1.0.0", 0}, {"1.2.3", "1.2.3+build.99", 0}, {"0.10.0", "0.9.0", 1}, {"1.0.0", "0.99.99", 1},
		{"1.2.10", "1.2.9", 1}, {"1.0.0", "1.0.0-rc.1", 1}, {"1.0.0-rc.1", "1.0.0", -1}, {"1.0.0-beta.2", "1.0.0-beta.1", 1},
		{"1.0.0-alpha", "1.0.0-1", 1}, {"1.0.0-alpha.1", "1.0.0-alpha", 1}, {"0.9.0.5", "0.9.0", 1}, {"0.9.0.0", "0.9.0", 0},
		{"0.9.0.1", "0.9.0.2-rc.1", -1}, {"0.9.0.1-rc.2", "0.9.0.2-rc.1", -1}, {"0.9.0.1-rc.1", "0.9.0.0", 1}, {"0.9.0.2-beta.1", "0.9.0.1-beta.2", 1},
		{"bad", "1.0.0", -1}, {"1.0.0", "bad", 1}, {"bad", "bad", 0},
	} {
		if got := CompareSemVer(tc.a, tc.b); got != tc.want { t.Fatalf("CompareSemVer(%q,%q)=%d want %d", tc.a, tc.b, got, tc.want) }
	}
	for _, tc := range []struct{ cur, latest string; want bool }{
		{"0.8.1", "0.9.0", true}, {"0.8.1", "0.10.0", true}, {"0.9.0-rc.1", "0.9.0", true}, {"0.9.0", "0.9.0", false},
		{"0.9.0", "0.9.0-rc.1", false}, {"0.9.0.5", "0.9.0", false}, {"0.9.0.5", "0.9.1", true}, {"", "1.0.0", false},
		{"dev", "1.0.0", false}, {"snapshot", "1.0.0", false}, {"0.0.0", "1.0.0", false},
		{"0.9.0-dev", "1.0.0", false}, {"0.9.0-snapshot", "1.0.0", false}, {"0.9.0", "0.0.0", false}, {"0.9.0", "dev", false},
	} {
		if got := IsNewerVersion(tc.cur, tc.latest); got != tc.want { t.Fatalf("IsNewerVersion(%q,%q)=%v want %v", tc.cur, tc.latest, got, tc.want) }
	}
	for _, tc := range []struct{ raw string; want bool }{
		{`{"force":true}`, true}, {`{"force":"1"}`, true}, {`{"force":"yes"}`, true}, {`{"force":1}`, true}, {`{"force":0}`, false}, {`{"force":null}`, false},
	} {
		var r Request
		if err := json.Unmarshal([]byte(tc.raw), &r); err != nil || r.Force != tc.want { t.Fatalf("Unmarshal(%s)=%v err=%v", tc.raw, r.Force, err) }
	}
}

func TestDualSourceParsingAndFallback(t *testing.T) {
	var latestHits, ghHits, mode atomic.Int32 // 0=array, 1=map, 2=500, 3=bad-json, 4=timeout, 5=gh-429, 6=gh-draft
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/latest.json":
			latestHits.Add(1)
			switch mode.Load() {
			case 0: _, _ = w.Write([]byte(`{"version":"1.2.0","publishedAt":"2026-12-15T08:00:00Z","releaseNotes":"新增检查更新","releaseUrl":"https://github.com/Yonsm/Muziko/releases/tag/1.2.0","assets":[{"name":"muziko-macos-arm64.zip","downloadUrl":"/downloads/muziko-macos-arm64.zip","size":123456,"sha256":"SHA256:ABCDEF123456"}]}`))
			case 1: _, _ = w.Write([]byte(`{"tag_name":"1.3.0","body":"map assets","assets":{"muziko-linux-amd64.deb":{"url":"https://cdn.example.com/muziko-linux-amd64.deb","assetSize":4200,"sha256":"deadbeef"}}}`))
			case 2, 5, 6: w.WriteHeader(http.StatusInternalServerError)
			case 3: _, _ = w.Write([]byte(`<html>not json</html>`))
			case 4: time.Sleep(120 * time.Millisecond)
			}
		case "/gh":
			ghHits.Add(1)
			if r.Header.Get("Accept") != "application/vnd.github+json" { t.Errorf("bad Accept: %q", r.Header.Get("Accept")) }
			switch mode.Load() {
			case 5: w.WriteHeader(http.StatusTooManyRequests)
			case 6: _, _ = w.Write([]byte(`{"tag_name":"1.5.0","draft":true}`))
			default: _, _ = w.Write([]byte(`{"tag_name":"1.4.0","name":"1.4.0 (1.4.0.7)","published_at":"2026-12-15T10:00:00Z","body":"GH notes","html_url":"https://github.com/Yonsm/Muziko/releases/tag/1.4.0","assets":[{"name":"SHA256SUMS.txt","size":256,"browser_download_url":"https://dl/SHA256SUMS.txt"},{"name":"muziko-windows-amd64.exe","size":987654,"browser_download_url":"https://dl/muziko-windows-amd64.exe","digest":"sha256:cafe1234"}]}`))
			}
		}
	}))
	defer srv.Close()

	t.Setenv(EnvUpdateURL, srv.URL+"/latest.json")
	chk := NewChecker(CheckerConfig{GitHubAPIURL: srv.URL + "/gh", LatestTimeout: 50 * time.Millisecond, GitHubTimeout: time.Second, ServerVersion: func() string { return "0.0.0" }})
	res, err := chk.Check(context.Background(), Request{Platform: "macos", Arch: "arm64", ClientVersion: "1.1.0"})
	if err != nil || !res.HasUpdate || res.ServerHasUpdate || res.LatestVersion != "1.2.0" || res.DownloadURL != srv.URL+"/downloads/muziko-macos-arm64.zip" || res.SHA256 != "abcdef123456" {
		t.Fatalf("env latest.json failed: %+v err=%v", res, err)
	}
	if devRes, err := chk.Check(context.Background(), Request{Platform: "macos", Arch: "arm64", ClientVersion: "dev"}); err != nil || devRes.HasUpdate || devRes.LatestVersion != "1.2.0" {
		t.Fatalf("dev client failed: %+v err=%v", devRes, err)
	}
	chk.cfg.ServerVersion = func() string { return "0.9.0" }
	for _, tc := range []struct{ m int32; req Request; ver, name string; wantErr error }{
		{1, Request{Platform: "linux", Arch: "x86_64", PackageType: "deb", Force: true}, "1.3.0", "muziko-linux-amd64.deb", nil},
		{2, Request{Platform: "windows", Arch: "x86_64", Force: true}, "1.4.0.7", "muziko-windows-amd64.exe", nil},
		{3, Request{Platform: "windows", Arch: "amd64", Force: true}, "1.4.0.7", "muziko-windows-amd64.exe", nil},
		{4, Request{Platform: "windows", Arch: "amd64", Force: true}, "1.4.0.7", "muziko-windows-amd64.exe", nil},
		{5, Request{Platform: "windows", Arch: "amd64", Force: true}, "", "", ErrRateLimited},
		{6, Request{Platform: "windows", Arch: "amd64", Force: true}, "", "", errors.New("draft")},
	} {
		mode.Store(tc.m)
		r, err := chk.Check(context.Background(), tc.req)
		if tc.wantErr != nil {
			if err == nil || (errors.Is(tc.wantErr, ErrRateLimited) && !errors.Is(err, ErrRateLimited)) { t.Fatalf("mode %d: err=%v want %v", tc.m, err, tc.wantErr) }
			continue
		}
		if err != nil || r.LatestVersion != tc.ver || r.AssetName != tc.name || !r.ServerHasUpdate { t.Fatalf("mode %d: %+v err=%v", tc.m, r, err) }
	}
	if latestHits.Load() != 7 || ghHits.Load() != 5 { t.Fatalf("hits latest=%d gh=%d", latestHits.Load(), ghHits.Load()) }
}

func TestCacheTTLForceAndConcurrency(t *testing.T) {
	var hits atomic.Int32
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_ = json.NewEncoder(w).Encode(map[string]any{
			"version": fmt.Sprintf("1.0.%d", hits.Add(1)),
			"assets":  []map[string]any{{"name": "muziko-linux-amd64.AppImage", "url": "https://example.com/a.AppImage", "size": 100}},
		})
	}))
	defer srv.Close()

	now := time.Date(2026, 12, 15, 10, 0, 0, 0, time.UTC)
	var mu sync.Mutex
	chk := NewChecker(CheckerConfig{
		LatestJSONURL: srv.URL, GitHubAPIURL: srv.URL + "/unused", CacheTTL: 6 * time.Hour,
		ServerVersion: func() string { return "1.0.0" },
		Now:           func() time.Time { mu.Lock(); defer mu.Unlock(); return now },
	})
	var wg sync.WaitGroup
	for range 12 {
		wg.Add(1)
		go func() {
			defer wg.Done()
			if res, err := chk.Check(context.Background(), Request{Platform: "linux", Arch: "amd64"}); err != nil || res.LatestVersion != "1.0.1" { t.Errorf("concurrent: %+v %v", res, err) }
		}()
	}
	wg.Wait()
	if hits.Load() != 1 { t.Fatalf("cold burst hits=%d want 1", hits.Load()) }
	advance := func(d time.Duration) { mu.Lock(); now = now.Add(d); mu.Unlock() }
	for _, tc := range []struct{ dt time.Duration; force bool; ver string; wantHits int32 }{
		{5*time.Hour + 59*time.Minute, false, "1.0.1", 1},
		{0, true, "1.0.2", 2},
		{6*time.Hour + time.Second, false, "1.0.3", 3},
	} {
		if tc.dt > 0 { advance(tc.dt) }
		if res, err := chk.Check(context.Background(), Request{Platform: "linux", Arch: "amd64", Force: tc.force}); err != nil || res.LatestVersion != tc.ver || hits.Load() != tc.wantHits {
			t.Fatalf("cache step %+v: got %+v err=%v hits=%d", tc, res, err, hits.Load())
		}
	}
}

func TestStaleOnErrorFallback(t *testing.T) {
	var fail atomic.Bool
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if fail.Load() { w.WriteHeader(http.StatusTooManyRequests); return }
		_ = json.NewEncoder(w).Encode(map[string]any{"version": "1.0.1", "assets": []map[string]any{{"name": "muziko-linux-amd64.AppImage", "url": "https://example.com/a.AppImage"}}})
	}))
	defer srv.Close()
	now := time.Date(2026, 12, 15, 10, 0, 0, 0, time.UTC)
	var mu sync.Mutex
	chk := NewChecker(CheckerConfig{LatestJSONURL: srv.URL, GitHubAPIURL: srv.URL + "/gh", CacheTTL: time.Hour, Now: func() time.Time { mu.Lock(); defer mu.Unlock(); return now }})
	if res, err := chk.Check(context.Background(), Request{Platform: "linux", Arch: "amd64"}); err != nil || res.LatestVersion != "1.0.1" { t.Fatalf("initial check failed: %+v %v", res, err) }
	fail.Store(true)
	mu.Lock(); now = now.Add(2 * time.Hour); mu.Unlock()
	if res, err := chk.Check(context.Background(), Request{Platform: "linux", Arch: "amd64"}); err != nil || res.LatestVersion != "1.0.1" { t.Fatalf("stale-on-error failed: %+v %v", res, err) }
	if _, err := chk.Check(context.Background(), Request{Platform: "linux", Arch: "amd64", Force: true}); err == nil { t.Fatalf("expected force=true to surface error") }
}

func TestMatchAssetAllPlatformsAndArches(t *testing.T) {
	names := []string{
		"SHA256SUMS.txt", "muziko-server-linux-armv7", "muziko-server-linux-arm64", "muziko-server-linux-amd64",
		"muziko-server-linux-mipsle", "muziko-server-macos-arm64", "muziko-server-macos-amd64",
		"muziko-server-windows-amd64.exe", "muziko-server-android-arm64-v8a.apk", "muziko-android-arm64-v8a.apk",
		"muziko-android-armeabi-v7a.apk", "muziko-macos-arm64.zip", "muziko-macos-universal.dmg",
		"muziko-ios-unsigned.ipa", "muziko-ios-distribution.ipa", "muziko-linux-amd64.deb",
		"muziko-linux-amd64.AppImage", "muziko-windows-amd64.exe",
	}
	assets := make([]Asset, len(names))
	for i, n := range names { assets[i] = Asset{Name: n, DownloadURL: "https://dl/" + n, Size: int64(1000 + i)} }
	for _, tc := range []struct{ plat, arch, pkg, hostOS, hostArch, want string; ok bool }{
		{"windows", "x86_64", "", "linux", "amd64", "muziko-windows-amd64.exe", true},
		{"windows", "amd64", "exe", "linux", "amd64", "muziko-windows-amd64.exe", true},
		{"windows", "arm64", "", "linux", "amd64", "", false},
		{"macos", "arm64", "", "darwin", "arm64", "muziko-macos-arm64.zip", true},
		{"macos", "arm64", "dmg", "darwin", "arm64", "muziko-macos-universal.dmg", true},
		{"macos", "x86_64", "", "darwin", "amd64", "muziko-macos-universal.dmg", true},
		{"macos", "universal", "", "darwin", "arm64", "muziko-macos-universal.dmg", true},
		{"macos", "", "", "darwin", "arm64", "muziko-macos-arm64.zip", true},
		{"ios", "arm64", "", "darwin", "arm64", "muziko-ios-distribution.ipa", true},
		{"linux", "x86_64", "deb", "linux", "amd64", "muziko-linux-amd64.deb", true},
		{"linux", "amd64", "appimage", "linux", "amd64", "muziko-linux-amd64.AppImage", true},
		{"linux", "amd64", "", "linux", "amd64", "muziko-linux-amd64.AppImage", true},
		{"android", "aarch64", "apk", "linux", "amd64", "muziko-android-arm64-v8a.apk", true},
		{"android", "armv7", "", "linux", "amd64", "muziko-android-armeabi-v7a.apk", true},
		{"server", "amd64", "", "linux", "amd64", "muziko-server-linux-amd64", true},
		{"server", "arm64", "", "darwin", "arm64", "muziko-server-macos-arm64", true},
		{"server", "amd64", "exe", "linux", "amd64", "muziko-server-windows-amd64.exe", true},
		{"server", "arm64", "apk", "linux", "amd64", "muziko-server-android-arm64-v8a.apk", true},
		{"server-linux", "armv7", "", "darwin", "arm64", "muziko-server-linux-armv7", true},
		{"web", "", "", "linux", "amd64", "", false},
	} {
		got, ok := MatchAssetWithHost(assets, tc.plat, tc.arch, tc.pkg, tc.hostOS, tc.hostArch)
		if ok != tc.ok || got.Name != tc.want { t.Fatalf("MatchAsset(%q,%q,%q)=(%q,%v) want (%q,%v)", tc.plat, tc.arch, tc.pkg, got.Name, ok, tc.want, tc.ok) }
	}
	// 当 macOS 仅发布 zip 产物时，即便旧客户端传 packageType=dmg 也应优雅回退到 zip
	zipOnly := []Asset{{Name: "muziko-macos-arm64.zip", DownloadURL: "https://dl/muziko-macos-arm64.zip", Size: 2048}}
	if got, ok := MatchAssetWithHost(zipOnly, "macos", "arm64", "dmg", "darwin", "arm64"); !ok || got.Name != "muziko-macos-arm64.zip" {
		t.Fatalf("MatchAsset fallback dmg->zip = (%q,%v), want (muziko-macos-arm64.zip,true)", got.Name, ok)
	}
}
