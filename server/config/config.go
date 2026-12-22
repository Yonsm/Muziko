package config

import (
	"bufio"
	"bytes"
	"cmp"
	"flag"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"runtime"
	"strconv"
	"strings"
)

// Version 与 BuildTime 由构建脚本通过 -ldflags -X 注入。
var (
	Version   = "0.0.0"
	BuildTime = "dev"
)

// 产品主页与代码仓库常量（供应用信息与检查更新复用）。
const (
	HomepageURL = "https://muziko.me"
	RepoSlug    = "Yonsm/Muziko"
	RepoURL     = "https://github.com/" + RepoSlug
)

// Config 保存 Muziko 服务的全部运行配置（模块与音源由编译期 -tags no_* 裁剪决定）。
type Config struct {
	Profile      string
	Bind         string
	MusicDir     string
	MusicSource  string
	DataSource   string
	SSLCert      string
	SSLKey       string
	DataFile     string
	CacheMB      int
	Token        string
	MaxClients   int
	MaxProvider  int
	IndexMax     int
	EnableR1     bool
	EnableMCP    bool
	NoLibrary    bool
	SkipAutoScan bool
	resolved     bool
}

// LibraryEnabled 返回本地曲库是否未在当前实例中禁用。
func (c Config) LibraryEnabled() bool { return !c.NoLibrary }

// Default 返回默认配置（按当前机器内存/CPU 自动选择常规或低内存默认值）。
func Default() Config {
	cfg := Config{
		Profile:     "standard",
		Bind:        ":8100",
		CacheMB:     16,
		MaxClients:  8,
		MaxProvider: 4,
		IndexMax:    20000,
	}
	if isLowMemHost() {
		cfg.Profile = "lowmem"
		cfg.CacheMB = 6
		cfg.MaxClients = 4
		cfg.MaxProvider = 2
		cfg.IndexMax = 10000
	}
	return cfg
}

// Parse 解析命令行参数并返回归一化后的配置。
func Parse(args []string) (Config, error) {
	cfg := Default()
	def := cfg
	prog := "muziko"
	if len(os.Args) > 0 && os.Args[0] != "" {
		prog = os.Args[0]
	}

	var dataDir string
	fs := flag.NewFlagSet(prog, flag.ContinueOnError)
	fs.Usage = func() { writeUsage(fs.Output(), prog, def) }
	fs.StringVar(&cfg.Bind, "bind", cfg.Bind, "")
	fs.StringVar(&cfg.SSLCert, "crt", cfg.SSLCert, "")
	fs.StringVar(&cfg.SSLKey, "key", cfg.SSLKey, "")
	fs.StringVar(&cfg.Token, "token", cfg.Token, "")
	fs.StringVar(&dataDir, "data", "", "")
	fs.StringVar(&cfg.MusicDir, "music", cfg.MusicDir, "")
	fs.IntVar(&cfg.CacheMB, "cache", cfg.CacheMB, "")
	fs.IntVar(&cfg.MaxClients, "clients", cfg.MaxClients, "")
	fs.IntVar(&cfg.IndexMax, "index", cfg.IndexMax, "")
	fs.IntVar(&cfg.MaxProvider, "workers", cfg.MaxProvider, "")
	fs.BoolVar(&cfg.EnableR1, "r1", cfg.EnableR1, "")
	fs.BoolVar(&cfg.EnableMCP, "mcp", cfg.EnableMCP, "")

	if err := fs.Parse(args); err != nil {
		return Config{}, err
	}
	if dataDir != "" {
		cfg.DataFile = filepath.Join(expandHome(dataDir), "muziko.json")
	}
	if err := cfg.Normalize(); err != nil {
		return Config{}, err
	}
	return cfg, nil
}

func writeUsage(w io.Writer, prog string, def Config) {
	fmt.Fprintf(w, `Muziko Media Server %s

Usage: %s [options]

  -bind <[host:]port>
    	监听地址和端口，支持 IPv4/IPv6 双栈；可纯端口。默认：8100
  -crt <path/to/ssl.crt>
    	HTTPS 证书路径。默认：同 -music 顺序查找 ssl.crt；仅传其一时自动配对同目录私钥或作单文件 PEM
  -key <path/to/ssl.key>
    	HTTPS 私钥路径。默认：由 -crt 自动配对；仅传其一时自动配对同目录证书或作单文件 PEM
  -token <admin_token[,token2,token3]>
    	路径访问令牌（第 1 个为主权限，其余为只读成员，请求统一走 /<token>/...）。默认：无认证

  -data <path/to/Muziko>
    	数据目录。默认：程序目录存在 muziko.json 时直接用程序目录，否则回退 <配置目录>/Muziko
  -music <path/to/Music>
    	本地曲库目录。默认：（显式 -data >）程序目录 > 数据目录 > 用户目录 查找 Music，缺失回退 ~/Music

  -cache <int>
    	内存 LRU 缓存上限 MB。默认：%d
  -clients <int>
    	并发配额基数（当前约束下载并发上限 min(2, clients-1)）。默认：%d
  -index <int>
    	本地索引最大曲目数。默认：%d
  -workers <int>
    	在线源并发请求上限。默认：%d

  -r1
    	启用斐讯 R1 音箱兼容路由插件。默认：关闭
  -mcp
    	启用 MCP 协议服务插件（设置 MCP_ENDPOINT 环境变量时自动启用）。默认：关闭

  -encode <file|json>
    	将 JSON 文件或字符串压缩编码为裸 Base16384 音源口令并退出
  -decode <code>
    	将裸 Base16384 音源口令解码为格式化 JSON 并退出

`, Version, prog, def.CacheMB, def.MaxClients, def.IndexMax, def.MaxProvider)
}

// Normalize 校验并补齐默认字段与路径展开，便于通过 Go API 直接构造 Config。
func (c *Config) Normalize() error {
	if c.resolved {
		return nil
	}
	def := Default()
	if c.Profile == "" {
		c.Profile = def.Profile
	}
	if c.Bind == "" {
		c.Bind = def.Bind
	} else if !strings.Contains(c.Bind, ":") {
		c.Bind = ":" + c.Bind
	}
	if c.CacheMB <= 0 {
		c.CacheMB = def.CacheMB
	}
	if c.MaxClients <= 0 {
		c.MaxClients = def.MaxClients
	}
	if c.MaxProvider <= 0 {
		c.MaxProvider = def.MaxProvider
	}
	if c.IndexMax <= 0 {
		c.IndexMax = def.IndexMax
	}

	home, _ := os.UserHomeDir()
	binDir := exeDirFunc()
	cfgDir, _ := os.UserConfigDir()

	// 数据目录查找顺序：显式 -data > <bin>/（存在 muziko.json）> <配置目录>/Muziko；无配置目录时回退 <bin>/ 或 ./。
	explicitData := c.DataFile != ""
	dataDir := cmp.Or(binDir, ".")
	c.DataSource = "默认"
	switch {
	case explicitData:
		c.DataFile = expandHome(c.DataFile)
		dataDir, c.DataSource = filepath.Dir(c.DataFile), "参数"
	case binDir != "" && hasEntry(filepath.Join(binDir, "muziko.json"), false):
		dataDir, c.DataSource = binDir, "程序目录"
	case cfgDir != "":
		dataDir = filepath.Join(cfgDir, "Muziko")
		if hasEntry(dataDir, true) {
			c.DataSource = "配置目录"
		}
	}
	if !explicitData {
		c.DataFile = filepath.Join(dataDir, "muziko.json")
	}

	// 资源查找顺序：显式参数 >（显式 -data 目录）> 程序目录 > 数据目录 > 用户目录。
	dirs := []searchDir{{binDir, "程序目录"}, {dataDir, "数据目录"}, {home, "用户目录"}}
	if explicitData {
		dirs[0], dirs[1] = dirs[1], dirs[0]
	}

	defaultMusic := filepath.Join(cmp.Or(home, "."), "Music")
	c.MusicDir, c.MusicSource = resolvePath(c.MusicDir, "Music", defaultMusic, true, dirs)
	c.SSLCert, c.SSLKey = expandHome(c.SSLCert), expandHome(c.SSLKey)
	if c.SSLCert == "" && c.SSLKey == "" {
		c.SSLCert, _ = resolvePath("", "ssl.crt", "", false, dirs)
	}
	if c.SSLCert != "" && c.SSLKey == "" {
		c.SSLKey = pairSSL(c.SSLCert, ".key", "ssl.key")
	} else if c.SSLKey != "" && c.SSLCert == "" {
		c.SSLCert = pairSSL(c.SSLKey, ".crt", "ssl.crt")
	}

	c.resolved = true
	return nil
}

// isLowMemHost 在 Linux 上检测物理内存 <= 768MB（如嵌入式设备/低配路由器）时自动启用低内存参数。
func isLowMemHost() bool {
	if runtime.GOOS == "linux" {
		if mb, ok := linuxMemTotalMB(); ok && mb <= 768 {
			return true
		}
	}
	return runtime.NumCPU() <= 1
}

func linuxMemTotalMB() (int64, bool) {
	f, err := os.Open("/proc/meminfo")
	if err != nil {
		return 0, false
	}
	defer f.Close()

	sc := bufio.NewScanner(f)
	for sc.Scan() {
		line := sc.Text()
		if strings.HasPrefix(line, "MemTotal:") {
			fields := strings.Fields(line)
			if len(fields) >= 2 {
				kb, err := strconv.ParseInt(fields[1], 10, 64)
				if err == nil && kb > 0 {
					return kb / 1024, true
				}
			}
			break
		}
	}
	return 0, false
}

// exeDirFunc 可在单元测试中替换，默认返回当前可执行文件所在目录（相当于 dirname $0）。
var exeDirFunc = func() string {
	if exe, err := os.Executable(); err == nil && exe != "" {
		if real, err := filepath.EvalSymlinks(exe); err == nil {
			exe = real
		}
		return filepath.Dir(exe)
	}
	return ""
}

type searchDir struct {
	dir   string
	label string
}

func hasEntry(path string, isDir bool) bool {
	fi, err := os.Stat(path)
	return err == nil && fi.IsDir() == isDir
}

// resolvePath 按给定目录列表顺序查找同名文件或目录（自动去重），显式参数优先，均未命中时回退 fallback。
func resolvePath(explicit, name, fallback string, isDir bool, dirs []searchDir) (string, string) {
	if explicit != "" {
		return expandHome(explicit), "参数"
	}
	seen := make(map[string]bool, len(dirs))
	for _, d := range dirs {
		if d.dir == "" {
			continue
		}
		key := filepath.Clean(d.dir)
		if seen[key] {
			continue
		}
		seen[key] = true
		if p := filepath.Join(d.dir, name); hasEntry(p, isDir) {
			return p, d.label
		}
	}
	return expandHome(fallback), "默认"
}

// ParseTokens 解析 -token 参数为有序令牌列表：第 1 个为主权限（admin），其余为只读成员。
// 忽略空项、重复项及含 "/" 或 "." 的非法令牌（避免与路径段或静态资源后缀冲突）。
func ParseTokens(spec string) []string {
	var tokens []string
	seen := make(map[string]struct{})
	for _, entry := range strings.Split(spec, ",") {
		tok := strings.TrimSpace(entry)
		if tok == "" || strings.ContainsAny(tok, "/.") {
			continue
		}
		if _, dup := seen[tok]; dup {
			continue
		}
		seen[tok] = struct{}{}
		tokens = append(tokens, tok)
	}
	return tokens
}

func pairSSL(p, ext, fallback string) string {
	for _, cand := range []string{strings.TrimSuffix(p, filepath.Ext(p)) + ext, filepath.Join(filepath.Dir(p), fallback)} {
		if cand != p && hasEntry(cand, false) {
			return cand
		}
	}
	return p
}

func expandHome(p string) string {
	if p == "" {
		return p
	}
	if p == "~" || strings.HasPrefix(p, "~/") {
		if home, err := os.UserHomeDir(); err == nil && home != "" {
			p = filepath.Join(home, p[1:])
		}
	}
	if abs, err := filepath.Abs(p); err == nil {
		return abs
	}
	return p
}

// StripUTF8BOM 零拷贝剥离可选 UTF-8 BOM（无 BOM 时原切片返回）。
func StripUTF8BOM(b []byte) []byte { return bytes.TrimPrefix(b, []byte{0xEF, 0xBB, 0xBF}) }

// ReadFileUTF8 单次读取文本/JSON 文件并零拷贝剥离可选 UTF-8 BOM（写入始终保持无 BOM）。
func ReadFileUTF8(path string) ([]byte, error) {
	b, err := os.ReadFile(path)
	return StripUTF8BOM(b), err
}

// WriteFileAtomic 通过同目录临时文件 + Chmod + Sync + Rename 原子落盘，避免半写入损坏。
func WriteFileAtomic(path string, data []byte, perm os.FileMode) error {
	dir := filepath.Dir(path)
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return err
	}
	f, err := os.CreateTemp(dir, "."+filepath.Base(path)+".*.tmp")
	if err != nil {
		return err
	}
	defer os.Remove(f.Name())
	if err = f.Chmod(perm); err == nil {
		_, err = f.Write(data)
	}
	if err == nil {
		err = f.Sync()
	}
	if closeErr := f.Close(); err == nil {
		err = closeErr
	}
	if err != nil {
		return err
	}
	return os.Rename(f.Name(), path)
}
