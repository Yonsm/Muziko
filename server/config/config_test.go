package config

import (
	"os"
	"path/filepath"
	"testing"
)

type testEnv struct {
	cwd     string
	bin     string
	home    string
	cfgBase string
}

func setupPathEnv(t *testing.T) testEnv {
	t.Helper()
	root := t.TempDir()
	// 解析符号链接（macOS /var -> /private/var），保证 os.Getwd 与 TempDir 一致。
	if real, err := filepath.EvalSymlinks(root); err == nil {
		root = real
	}
	env := testEnv{
		cwd:  filepath.Join(root, "cwd"),
		bin:  filepath.Join(root, "bin"),
		home: filepath.Join(root, "home"),
	}
	for _, d := range []string{env.cwd, env.bin, env.home} {
		if err := os.MkdirAll(d, 0o755); err != nil {
			t.Fatal(err)
		}
	}
	t.Setenv("HOME", env.home)
	t.Setenv("XDG_CONFIG_HOME", filepath.Join(env.home, ".config"))
	t.Setenv("APPDATA", filepath.Join(env.home, "AppData", "Roaming"))
	cfgBase, err := os.UserConfigDir()
	if err != nil {
		t.Fatalf("os.UserConfigDir() failed: %v", err)
	}
	env.cfgBase = cfgBase

	oldWD, err := os.Getwd()
	if err != nil {
		t.Fatal(err)
	}
	if err := os.Chdir(env.cwd); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = os.Chdir(oldWD) })

	oldExe := exeDirFunc
	exeDirFunc = func() string { return env.bin }
	t.Cleanup(func() { exeDirFunc = oldExe })
	return env
}

func mustMkdir(t *testing.T, p string) {
	t.Helper()
	if err := os.MkdirAll(p, 0o755); err != nil {
		t.Fatal(err)
	}
}

func mustTouch(t *testing.T, p string) {
	t.Helper()
	mustMkdir(t, filepath.Dir(p))
	if err := os.WriteFile(p, []byte("x"), 0o600); err != nil {
		t.Fatal(err)
	}
}

func TestNormalizeDataDirPriority(t *testing.T) {
	env := setupPathEnv(t)

	// 1) 均不存在时回退 <UserConfigDir>/Muziko/muziko.json
	cfg := Config{}
	if err := cfg.Normalize(); err != nil {
		t.Fatal(err)
	}
	wantCfg := filepath.Join(env.cfgBase, "Muziko", "muziko.json")
	if cfg.DataFile != wantCfg || cfg.DataSource != "默认" {
		t.Fatalf("fallback DataFile = (%q, %q), want (%q, 默认)", cfg.DataFile, cfg.DataSource, wantCfg)
	}

	// 2) ./muziko.json 与 <bin>/Muziko 均不参与数据目录自动查找；命中 <UserConfigDir>/Muziko
	mustTouch(t, filepath.Join(env.cwd, "muziko.json"))
	mustMkdir(t, filepath.Join(env.bin, "Muziko"))
	mustMkdir(t, filepath.Join(env.cfgBase, "Muziko"))
	cfg = Config{}
	if err := cfg.Normalize(); err != nil {
		t.Fatal(err)
	}
	if cfg.DataFile != wantCfg || cfg.DataSource != "配置目录" {
		t.Fatalf("cfg DataFile = (%q, %q), want (%q, 配置目录)", cfg.DataFile, cfg.DataSource, wantCfg)
	}

	// 3) <bin>/muziko.json 优先于 <UserConfigDir>/Muziko
	mustTouch(t, filepath.Join(env.bin, "muziko.json"))
	cfg = Config{}
	if err := cfg.Normalize(); err != nil {
		t.Fatal(err)
	}
	wantBin := filepath.Join(env.bin, "muziko.json")
	if cfg.DataFile != wantBin || cfg.DataSource != "程序目录" {
		t.Fatalf("bin DataFile = (%q, %q), want (%q, 程序目录)", cfg.DataFile, cfg.DataSource, wantBin)
	}

	// 4) 显式 -data 最高优先级，且相对路径归一化为绝对路径
	cfg, err := Parse([]string{"-data", "rel/custom"})
	if err != nil {
		t.Fatal(err)
	}
	wantExplicit := filepath.Join(env.cwd, "rel", "custom", "muziko.json")
	if cfg.DataFile != wantExplicit || cfg.DataSource != "参数" {
		t.Fatalf("explicit DataFile = (%q, %q), want (%q, 参数)", cfg.DataFile, cfg.DataSource, wantExplicit)
	}
}

func TestNormalizeMusicAndSSLPriority(t *testing.T) {
	env := setupPathEnv(t)

	// 兜底：无 Music 时回退 ~/Music，无 SSL 时为空
	cfg := Config{}
	if err := cfg.Normalize(); err != nil {
		t.Fatal(err)
	}
	if want := filepath.Join(env.home, "Music"); cfg.MusicDir != want || cfg.MusicSource != "默认" {
		t.Fatalf("default MusicDir = (%q, %q), want (%q, 默认)", cfg.MusicDir, cfg.MusicSource, want)
	}
	if cfg.SSLCert != "" || cfg.SSLKey != "" {
		t.Fatalf("expected empty SSL, got (%q, %q)", cfg.SSLCert, cfg.SSLKey)
	}

	// 用户目录命中 ~/Music 与 ~/ssl.{crt,key}
	mustMkdir(t, filepath.Join(env.home, "Music"))
	mustTouch(t, filepath.Join(env.home, "ssl.crt"))
	mustTouch(t, filepath.Join(env.home, "ssl.key"))
	cfg = Config{}
	_ = cfg.Normalize()
	if cfg.MusicSource != "用户目录" || cfg.SSLCert != filepath.Join(env.home, "ssl.crt") || cfg.SSLKey != filepath.Join(env.home, "ssl.key") {
		t.Fatalf("home lookup failed: music=(%q,%q) ssl=(%q,%q)", cfg.MusicDir, cfg.MusicSource, cfg.SSLCert, cfg.SSLKey)
	}

	// 数据目录优先于用户目录
	dataDir := filepath.Join(env.cfgBase, "Muziko")
	mustMkdir(t, filepath.Join(dataDir, "Music"))
	mustTouch(t, filepath.Join(dataDir, "ssl.crt"))
	mustTouch(t, filepath.Join(dataDir, "ssl.key"))
	cfg = Config{}
	_ = cfg.Normalize()
	if cfg.MusicDir != filepath.Join(dataDir, "Music") || cfg.MusicSource != "数据目录" {
		t.Fatalf("dataDir music = (%q, %q), want 数据目录", cfg.MusicDir, cfg.MusicSource)
	}
	if cfg.SSLCert != filepath.Join(dataDir, "ssl.crt") || cfg.SSLKey != filepath.Join(dataDir, "ssl.key") {
		t.Fatalf("dataDir ssl = (%q, %q)", cfg.SSLCert, cfg.SSLKey)
	}

	// ./ 不参与 Music 与 SSL 自动查找
	mustMkdir(t, filepath.Join(env.cwd, "Music"))
	mustTouch(t, filepath.Join(env.cwd, "ssl.crt"))
	mustTouch(t, filepath.Join(env.cwd, "ssl.key"))
	cfg = Config{}
	_ = cfg.Normalize()
	if cfg.MusicDir != filepath.Join(dataDir, "Music") || cfg.MusicSource != "数据目录" {
		t.Fatalf("cwd should be ignored for music, got (%q, %q)", cfg.MusicDir, cfg.MusicSource)
	}
	if cfg.SSLCert != filepath.Join(dataDir, "ssl.crt") || cfg.SSLKey != filepath.Join(dataDir, "ssl.key") {
		t.Fatalf("cwd should be ignored for ssl, got (%q, %q)", cfg.SSLCert, cfg.SSLKey)
	}

	// 单文件 PEM：<bin> 仅有 ssl.crt 时回退自身（不与下级目录 ssl.key 错配）
	mustTouch(t, filepath.Join(env.bin, "ssl.crt"))
	cfg = Config{}
	_ = cfg.Normalize()
	if cfg.SSLCert != filepath.Join(env.bin, "ssl.crt") || cfg.SSLKey != filepath.Join(env.bin, "ssl.crt") {
		t.Fatalf("single-file PEM in bin should pair with self, got (%q, %q)", cfg.SSLCert, cfg.SSLKey)
	}

	// <bin> 优先于 <dataDir>
	mustMkdir(t, filepath.Join(env.bin, "Music"))
	mustTouch(t, filepath.Join(env.bin, "ssl.key"))
	cfg = Config{}
	_ = cfg.Normalize()
	if cfg.MusicDir != filepath.Join(env.bin, "Music") || cfg.MusicSource != "程序目录" {
		t.Fatalf("bin music = (%q, %q)", cfg.MusicDir, cfg.MusicSource)
	}
	if cfg.SSLCert != filepath.Join(env.bin, "ssl.crt") || cfg.SSLKey != filepath.Join(env.bin, "ssl.key") {
		t.Fatalf("bin ssl = (%q, %q)", cfg.SSLCert, cfg.SSLKey)
	}

	// 显式 -data 目录优先于 <bin>
	explicitDataDir := filepath.Join(t.TempDir(), "srvdata")
	mustMkdir(t, filepath.Join(explicitDataDir, "Music"))
	mustTouch(t, filepath.Join(explicitDataDir, "ssl.crt"))
	mustTouch(t, filepath.Join(explicitDataDir, "ssl.key"))
	cfg, err := Parse([]string{"-data", explicitDataDir})
	if err != nil {
		t.Fatal(err)
	}
	if cfg.MusicDir != filepath.Join(explicitDataDir, "Music") || cfg.MusicSource != "数据目录" {
		t.Fatalf("explicit -data music = (%q, %q)", cfg.MusicDir, cfg.MusicSource)
	}
	if cfg.SSLCert != filepath.Join(explicitDataDir, "ssl.crt") || cfg.SSLKey != filepath.Join(explicitDataDir, "ssl.key") {
		t.Fatalf("explicit -data ssl = (%q, %q)", cfg.SSLCert, cfg.SSLKey)
	}
}

func TestNormalizeSingleSidedSSL(t *testing.T) {
	setupPathEnv(t)
	dir := t.TempDir()

	// 1) 单文件 fullchain.pem：无同目录私钥时回退自身
	fullchain := filepath.Join(dir, "fullchain.pem")
	mustTouch(t, fullchain)
	cfg, err := Parse([]string{"-crt", fullchain})
	if err != nil {
		t.Fatal(err)
	}
	if cfg.SSLCert != fullchain || cfg.SSLKey != fullchain {
		t.Fatalf("fullchain single-file = (%q, %q), want self", cfg.SSLCert, cfg.SSLKey)
	}

	// 2) 同名配对：site.crt 自动匹配 site.key，反向 site.key 匹配 site.crt
	siteCrt, siteKey := filepath.Join(dir, "site.crt"), filepath.Join(dir, "site.key")
	mustTouch(t, siteCrt)
	mustTouch(t, siteKey)
	cfg, _ = Parse([]string{"-crt", siteCrt})
	if cfg.SSLCert != siteCrt || cfg.SSLKey != siteKey {
		t.Fatalf("crt->key pair = (%q, %q)", cfg.SSLCert, cfg.SSLKey)
	}
	cfg, _ = Parse([]string{"-key", siteKey})
	if cfg.SSLCert != siteCrt || cfg.SSLKey != siteKey {
		t.Fatalf("key->crt pair = (%q, %q)", cfg.SSLCert, cfg.SSLKey)
	}

	// 3) 同目录回退 ssl.key：custom.pem 匹配同目录 ssl.key
	otherDir := t.TempDir()
	customPem, fallbackKey := filepath.Join(otherDir, "custom.pem"), filepath.Join(otherDir, "ssl.key")
	mustTouch(t, customPem)
	mustTouch(t, fallbackKey)
	cfg, _ = Parse([]string{"-crt", customPem})
	if cfg.SSLCert != customPem || cfg.SSLKey != fallbackKey {
		t.Fatalf("fallback ssl.key pair = (%q, %q)", cfg.SSLCert, cfg.SSLKey)
	}
}
