package update

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

func TestSemVerComparisonAndDevSuppression(t *testing.T) {
	cmpCases := []struct {
		a, b string
		want int
	}{
		{"v1.0.0", "1.0.0", 0},
		{"V1.2.3", "1.2.3+build.99", 0},
		{"0.10.0", "0.9.0", 1},
		{"1.0.0", "0.99.99", 1},
		{"1.2.10", "1.2.9", 1},
		{"1.0.0", "1.0.0-rc.1", 1},
		{"1.0.0-rc.1", "1.0.0", -1},
		{"1.0.0-beta.2", "1.0.0-beta.1", 1},
		{"1.0.0-alpha", "1.0.0-1", 1},
		{"1.0.0-alpha.1", "1.0.0-alpha", 1},
		{"0.9.0.5", "0.9.0", 1},
		{"0.9.0.0", "0.9.0", 0},
	}
	for _, tc := range cmpCases {
		if got := CompareSemVer(tc.a, tc.b); got != tc.want {
			t.Fatalf("CompareSemVer(%q, %q) = %d, want %d", tc.a, tc.b, got, tc.want)
		}
	}

	newerCases := []struct {
		cur, latest string
		want        bool
	}{
		{"0.8.1", "0.9.0", true},
		{"v0.8.1", "v0.10.0", true},
		{"0.9.0-rc.1", "0.9.0", true},
		{"0.9.0", "0.9.0", false},
		{"0.9.0", "0.9.0-rc.1", false},
		{"0.9.0.5", "0.9.0", false},
		{"0.9.0.5", "0.9.1", true},
		// 开发版/占位版不触发误报
		{"", "1.0.0", false},
		{"dev", "1.0.0", false},
		{"snapshot", "1.0.0", false},
		{"0.0.0", "1.0.0", false},
		{"v0.0.0", "1.0.0", false},
		{"0.9.0-dev", "1.0.0", false},
		{"0.9.0-snapshot", "1.0.0", false},
		{"0.9.0", "0.0.0", false},
		{"0.9.0", "dev", false},
	}
	for _, tc := range newerCases {
		if got := IsNewerVersion(tc.cur, tc.latest); got != tc.want {
			t.Fatalf("IsNewerVersion(%q, %q) = %v, want %v", tc.cur, tc.latest, got, tc.want)
		}
	}
}

func TestLatestJSONParsingAndEnvOverride(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/latest.json" {
			if got := r.Header.Get("User-Agent"); got != "Muziko/0.0.0" {
				t.Fatalf("unexpected User-Agent: %q", got)
			}
			w.Header().Set("Content-Type", "application/json")
			_, _ = w.Write([]byte(`{
				"version": "v1.2.0",
				"publishedAt": "2026-12-15T08:00:00Z",
				"releaseNotes": "新增检查更新功能",
				"releaseUrl": "https://github.com/Yonsm/Muziko/releases/tag/1.2.0",
				"assets": [
					{
						"name": "muziko-macos-arm64.zip",
						"downloadUrl": "/downloads/muziko-macos-arm64.zip",
						"size": 123456,
						"sha256": "SHA256:ABCDEF123456"
					}
				]
			}`))
			return
		}
		http.NotFound(w, r)
	}))
	defer srv.Close()

	t.Setenv(EnvUpdateURL, srv.URL+"/latest.json")
	chk := NewChecker(CheckerConfig{
		GitHubAPIURL:  srv.URL + "/gh-unused",
		ServerVersion: func() string { return "0.0.0" }, // 开发版不误报
	})

	res, err := chk.Check(context.Background(), Request{
		Platform:      "macos",
		Arch:          "arm64",
		ClientVersion: "1.1.0",
	})
	if err != nil {
		t.Fatalf("Check failed: %v", err)
	}
	if !res.HasUpdate || res.CurrentVersion != "1.1.0" {
		t.Fatalf("expected client update 1.1.0 -> 1.2.0, got %+v", res)
	}
	if res.ServerHasUpdate || res.ServerCurrentVersion != "0.0.0" {
		t.Fatalf("dev server 0.0.0 must not trigger serverHasUpdate, got %+v", res)
	}
	if res.LatestVersion != "1.2.0" || res.ReleaseNotes != "新增检查更新功能" || res.ReleaseURL == "" {
		t.Fatalf("unexpected release metadata: %+v", res)
	}
	if res.DownloadURL != srv.URL+"/downloads/muziko-macos-arm64.zip" || res.AssetName != "muziko-macos-arm64.zip" || res.AssetSize != 123456 || res.SHA256 != "abcdef123456" {
		t.Fatalf("unexpected matched asset: %+v", res)
	}

	// 开发版客户端也不误报，但仍返回最新元数据
	devRes, err := chk.Check(context.Background(), Request{
		Platform:      "macos",
		Arch:          "arm64",
		ClientVersion: "dev",
	})
	if err != nil {
		t.Fatalf("Check dev client failed: %v", err)
	}
	if devRes.HasUpdate || devRes.LatestVersion != "1.2.0" || devRes.ReleaseNotes != "新增检查更新功能" || devRes.ReleaseURL == "" {
		t.Fatalf("dev client check mismatch: %+v", devRes)
	}
}

func TestLatestJSONMapAssetsAndGitHubFallback(t *testing.T) {
	var latestHits, ghHits atomic.Int32
	var latestMode atomic.Int32 // 0=ok(map), 1=500, 2=bad-json, 3=timeout

	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/latest.json":
			latestHits.Add(1)
			switch latestMode.Load() {
			case 0:
				_, _ = w.Write([]byte(`{
					"tag_name": "1.3.0",
					"body": "map assets",
					"assets": {
						"muziko-linux-amd64.deb": {
							"url": "https://cdn.example.com/muziko-linux-amd64.deb",
							"assetSize": 4200,
							"sha256": "deadbeef"
						}
					}
				}`))
			case 1:
				w.WriteHeader(http.StatusInternalServerError)
			case 2:
				_, _ = w.Write([]byte(`<html>not json</html>`))
			case 3:
				time.Sleep(150 * time.Millisecond)
				_, _ = w.Write([]byte(`{}`))
			}
		case "/repos/Yonsm/Muziko/releases/latest":
			ghHits.Add(1)
			if ua := r.Header.Get("User-Agent"); ua != "Muziko/0.9.0" {
				t.Fatalf("GitHub API missing expected User-Agent, got %q", ua)
			}
			if acc := r.Header.Get("Accept"); acc != "application/vnd.github+json" {
				t.Fatalf("GitHub API missing expected Accept, got %q", acc)
			}
			_, _ = w.Write([]byte(`{
				"tag_name": "v1.4.0",
				"published_at": "2026-12-15T10:00:00Z",
				"body": "GitHub fallback notes",
				"html_url": "https://github.com/Yonsm/Muziko/releases/tag/v1.4.0",
				"assets": [
					{"name": "SHA256SUMS.txt", "size": 256, "browser_download_url": "https://github.com/Yonsm/Muziko/releases/download/v1.4.0/SHA256SUMS.txt"},
					{"name": "muziko-windows-amd64.exe", "size": 987654, "browser_download_url": "https://github.com/Yonsm/Muziko/releases/download/v1.4.0/muziko-windows-amd64.exe", "digest": "sha256:cafe1234"}
				]
			}`))
		default:
			http.NotFound(w, r)
		}
	}))
	defer srv.Close()

	chk := NewChecker(CheckerConfig{
		LatestJSONURL: srv.URL + "/latest.json",
		GitHubAPIURL:  srv.URL + "/repos/Yonsm/Muziko/releases/latest",
		LatestTimeout: 50 * time.Millisecond,
		GitHubTimeout: 2 * time.Second,
		ServerVersion: func() string { return "v0.9.0" },
	})

	// 1. latest.json map 格式正常解析
	res0, err := chk.Check(context.Background(), Request{Platform: "linux", Arch: "x86_64", PackageType: "deb", Force: true})
	if err != nil || res0.LatestVersion != "1.3.0" || res0.AssetName != "muziko-linux-amd64.deb" || res0.SHA256 != "deadbeef" {
		t.Fatalf("map assets check failed: res=%+v err=%v", res0, err)
	}
	if ghHits.Load() != 0 {
		t.Fatalf("GitHub fallback should not run when latest.json succeeds")
	}

	// 2. latest.json HTTP 500 -> 自动回退 GitHub Releases API
	latestMode.Store(1)
	res1, err := chk.Check(context.Background(), Request{Platform: "windows", Arch: "x86_64", Force: true})
	if err != nil || res1.LatestVersion != "1.4.0" || res1.AssetName != "muziko-windows-amd64.exe" || res1.SHA256 != "cafe1234" || !res1.ServerHasUpdate {
		t.Fatalf("HTTP 500 fallback failed: res=%+v err=%v", res1, err)
	}

	// 3. latest.json 非法 JSON -> 自动回退 GitHub Releases API
	latestMode.Store(2)
	res2, err := chk.Check(context.Background(), Request{Platform: "windows", Arch: "amd64", Force: true})
	if err != nil || res2.LatestVersion != "1.4.0" {
		t.Fatalf("bad JSON fallback failed: res=%+v err=%v", res2, err)
	}

	// 4. latest.json 超时 -> 自动回退 GitHub Releases API
	latestMode.Store(3)
	res3, err := chk.Check(context.Background(), Request{Platform: "windows", Arch: "amd64", Force: true})
	if err != nil || res3.LatestVersion != "1.4.0" {
		t.Fatalf("timeout fallback failed: res=%+v err=%v", res3, err)
	}
	if ghHits.Load() != 3 || latestHits.Load() != 4 {
		t.Fatalf("unexpected hit counts: latest=%d gh=%d", latestHits.Load(), ghHits.Load())
	}
}

func TestCacheTTLForceAndConcurrency(t *testing.T) {
	var upstreamHits atomic.Int32
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		n := upstreamHits.Add(1)
		_ = json.NewEncoder(w).Encode(map[string]any{
			"version": fmt.Sprintf("1.0.%d", n),
			"assets": []map[string]any{
				{"name": "muziko-linux-amd64.AppImage", "url": "https://example.com/a.AppImage", "size": 100},
				{"name": "muziko-linux-amd64.deb", "url": "https://example.com/a.deb", "size": 200},
			},
		})
	}))
	defer srv.Close()

	now := time.Date(2026, 12, 15, 10, 0, 0, 0, time.UTC)
	var nowMu sync.Mutex
	chk := NewChecker(CheckerConfig{
		LatestJSONURL: srv.URL,
		GitHubAPIURL:  srv.URL + "/unused",
		CacheTTL:      6 * time.Hour,
		ServerVersion: func() string { return "1.0.0" },
		Now: func() time.Time {
			nowMu.Lock()
			defer nowMu.Unlock()
			return now
		},
	})

	// 并发冷启动仅触发一次上游拉取
	var wg sync.WaitGroup
	for i := 0; i < 12; i++ {
		wg.Add(1)
		go func(i int) {
			defer wg.Done()
			pkg := "appimage"
			if i%2 == 1 {
				pkg = "deb"
			}
			res, err := chk.Check(context.Background(), Request{Platform: "linux", Arch: "amd64", PackageType: pkg})
			if err != nil {
				t.Errorf("concurrent Check(%d): %v", i, err)
				return
			}
			if res.LatestVersion != "1.0.1" {
				t.Errorf("unexpected version %q", res.LatestVersion)
			}
		}(i)
	}
	wg.Wait()
	if upstreamHits.Load() != 1 {
		t.Fatalf("expected 1 upstream fetch on cold concurrent burst, got %d", upstreamHits.Load())
	}

	// 5h59m 内仍命中缓存
	nowMu.Lock()
	now = now.Add(5*time.Hour + 59*time.Minute)
	nowMu.Unlock()
	if res, err := chk.Check(context.Background(), Request{Platform: "linux", Arch: "amd64"}); err != nil || res.LatestVersion != "1.0.1" {
		t.Fatalf("expected cached 1.0.1, got %+v err=%v", res, err)
	}
	if upstreamHits.Load() != 1 {
		t.Fatalf("expected cache hit within 6h, got hits=%d", upstreamHits.Load())
	}

	// force=true 绕过缓存
	if res, err := chk.Check(context.Background(), Request{Platform: "linux", Arch: "amd64", Force: true}); err != nil || res.LatestVersion != "1.0.2" {
		t.Fatalf("expected force refresh 1.0.2, got %+v err=%v", res, err)
	}
	if upstreamHits.Load() != 2 {
		t.Fatalf("expected hits=2 after force, got %d", upstreamHits.Load())
	}

	// 超过 6h 缓存过期自动刷新
	nowMu.Lock()
	now = now.Add(6*time.Hour + time.Second)
	nowMu.Unlock()
	if res, err := chk.Check(context.Background(), Request{Platform: "linux", Arch: "amd64"}); err != nil || res.LatestVersion != "1.0.3" {
		t.Fatalf("expected expired cache refresh 1.0.3, got %+v err=%v", res, err)
	}
	if upstreamHits.Load() != 3 {
		t.Fatalf("expected hits=3 after TTL expiry, got %d", upstreamHits.Load())
	}
}

func TestMatchAssetAllPlatformsAndArches(t *testing.T) {
	assets := []Asset{
		{Name: "SHA256SUMS.txt", DownloadURL: "https://dl/SHA256SUMS.txt", Size: 512},
		{Name: "muziko-server-linux-armv7", DownloadURL: "https://dl/muziko-server-linux-armv7", Size: 1001},
		{Name: "muziko-server-linux-arm64", DownloadURL: "https://dl/muziko-server-linux-arm64", Size: 1002},
		{Name: "muziko-server-linux-amd64", DownloadURL: "https://dl/muziko-server-linux-amd64", Size: 1003},
		{Name: "muziko-server-linux-mipsle", DownloadURL: "https://dl/muziko-server-linux-mipsle", Size: 1004},
		{Name: "muziko-server-macos-arm64", DownloadURL: "https://dl/muziko-server-macos-arm64", Size: 1005},
		{Name: "muziko-server-macos-amd64", DownloadURL: "https://dl/muziko-server-macos-amd64", Size: 1006},
		{Name: "muziko-server-windows-amd64.exe", DownloadURL: "https://dl/muziko-server-windows-amd64.exe", Size: 1007},
		{Name: "muziko-server-android-arm64-v8a.apk", DownloadURL: "https://dl/muziko-server-android-arm64-v8a.apk", Size: 1008},
		{Name: "muziko-android-arm64-v8a.apk", DownloadURL: "https://dl/muziko-android-arm64-v8a.apk", Size: 2001},
		{Name: "muziko-android-armeabi-v7a.apk", DownloadURL: "https://dl/muziko-android-armeabi-v7a.apk", Size: 2002},
		{Name: "muziko-macos-arm64.zip", DownloadURL: "https://dl/muziko-macos-arm64.zip", Size: 3001},
		{Name: "muziko-macos-universal.dmg", DownloadURL: "https://dl/muziko-macos-universal.dmg", Size: 3002},
		{Name: "muziko-ios-unsigned.ipa", DownloadURL: "https://dl/muziko-ios-unsigned.ipa", Size: 4001},
		{Name: "muziko-ios-distribution.ipa", DownloadURL: "https://dl/muziko-ios-distribution.ipa", Size: 4002},
		{Name: "muziko-linux-amd64.deb", DownloadURL: "https://dl/muziko-linux-amd64.deb", Size: 5001},
		{Name: "muziko-linux-amd64.AppImage", DownloadURL: "https://dl/muziko-linux-amd64.AppImage", Size: 5002},
		{Name: "muziko-windows-amd64.exe", DownloadURL: "https://dl/muziko-windows-amd64.exe", Size: 6001},
		{Name: "muziko-windows-amd64.zip", DownloadURL: "https://dl/muziko-windows-amd64.zip", Size: 6002},
	}

	cases := []struct {
		platform string
		arch     string
		pkg      string
		hostOS   string
		hostArch string
		wantName string
		wantOK   bool
	}{
		{"windows", "x86_64", "", "linux", "amd64", "muziko-windows-amd64.exe", true},
		{"windows", "amd64", "zip", "linux", "amd64", "muziko-windows-amd64.zip", true},
		{"windows", "arm64", "", "linux", "amd64", "", false},
		{"macos", "arm64", "", "darwin", "arm64", "muziko-macos-arm64.zip", true},
		{"macos", "arm64", "dmg", "darwin", "arm64", "muziko-macos-universal.dmg", true},
		{"macos", "x86_64", "", "darwin", "amd64", "muziko-macos-universal.dmg", true},
		{"macos", "universal", "", "darwin", "arm64", "muziko-macos-universal.dmg", true},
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
	}

	for _, tc := range cases {
		got, ok := MatchAssetWithHost(assets, tc.platform, tc.arch, tc.pkg, tc.hostOS, tc.hostArch)
		if ok != tc.wantOK || got.Name != tc.wantName {
			t.Fatalf("MatchAsset(%q, %q, %q, host=%s/%s) = (%q, %v), want (%q, %v)",
				tc.platform, tc.arch, tc.pkg, tc.hostOS, tc.hostArch, got.Name, ok, tc.wantName, tc.wantOK)
		}
	}
}
