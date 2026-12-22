package source

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

func TestBuiltinSourcesParse(t *testing.T) {
	if len(BuiltinSourcesJSON) == 0 {
		t.Skip("当前使用 -tags no_sources 构建，内置音源为空")
	}
	cfg, err := Parse(BuiltinSourcesJSON)
	if err != nil {
		t.Fatalf("解析内置 sources.json 失败: %v", err)
	}
	wantOnline := []string{"AUDI", "JAME", "HEAR", "CCMX"}
	gotOnline := make([]string, len(cfg.Online))
	for i, s := range cfg.Online {
		gotOnline[i] = s.ID()
	}
	if !slices.Equal(gotOnline, wantOnline) || len(cfg.Radio) == 0 || len(cfg.Podcast) == 0 {
		t.Fatalf("期望内置配置包含 %v 及 podcast/radio，实际 online=%v radio=%d podcast=%d",
			wantOnline, gotOnline, len(cfg.Radio), len(cfg.Podcast))
	}
	if !slices.Equal(cfg.TabOrder(), []string{"library", "online", "podcast", "radio"}) {
		t.Fatalf("期望内置页签顺序 [library online podcast radio]，实际 %v", cfg.TabOrder())
	}
	var castFound bool
	for _, p := range cfg.Podcast {
		if p.ID() == "CAST" {
			castFound = true
			if len(p.Regions) != 13 {
				t.Fatalf("期望 CAST 配置 13 个静态地区，实际 %d", len(p.Regions))
			}
		}
	}
	if !castFound {
		t.Fatalf("内置配置缺少 CAST 播客源")
	}
}

func TestParseOrderAndValidation(t *testing.T) {
	raw := []byte(`{
		"podcast": [{"en": "PICK", "name": "精选"}],
		"radio": [{"en": "SOMA", "name": "索玛"}],
		"online": [{"en": "NTES", "name": "网易"}]
	}`)
	cfg, err := Parse(raw)
	if err != nil {
		t.Fatalf("Parse 失败: %v", err)
	}
	if !slices.Equal(cfg.TabOrder(), []string{"podcast", "radio", "online"}) {
		t.Fatalf("期望顶层键顺序 [podcast radio online]，实际 %v", cfg.TabOrder())
	}

	// 大小写不敏感重复 en 应报错
	dup := []byte(`{"online": [{"en": "NTES"}, {"en": "ntes"}]}`)
	if _, err := Parse(dup); err == nil {
		t.Fatalf("重复的在线音源 en 应返回错误")
	}
	// 非对象 JSON 应报错
	if _, err := Parse([]byte(`[]`)); err == nil {
		t.Fatalf("非 JSON 对象应返回错误")
	}
}

func TestTemplateAndPathEval(t *testing.T) {
	vars := map[string]any{
		"q":      "周杰伦",
		"cookie": "MUSIC_U=abc123; __csrf=xyz",
	}
	data := map[string]any{
		"code": 200,
		"song": map[string]any{
			"name":     "  晴天  ",
			"duration": float64(269000),
			"artists": []any{
				map[string]any{"name": "周杰伦"},
				map[string]any{"name": "方文山"},
			},
		},
	}

	if !EvalOK(data, map[string]any{"code": float64(200)}) {
		t.Fatalf("EvalOK 应匹配 code=200")
	}
	if got := EvalField("song.name|text", vars, data); got != "晴天" {
		t.Fatalf("EvalField(song.name|text) = %q，期望 晴天", got)
	}
	if got := EvalField("song.artists[*].name", vars, data); got != "周杰伦、方文山" {
		t.Fatalf("EvalField(artists[*].name) = %q，期望 周杰伦、方文山", got)
	}
	if got := EvalField("song.duration|ms", vars, data); got != "04:29" {
		t.Fatalf("EvalField(duration|ms) = %q，期望 04:29", got)
	}
	if got := ExpandTemplate("u={cookie:MUSIC_U}&q={q|url}", vars, data); got != "u=abc123&q=%E5%91%A8%E6%9D%B0%E4%BC%A6" {
		t.Fatalf("ExpandTemplate 结果不符: %q", got)
	}
	qtArr := map[string]any{"Data": []any{map[string]any{"id": 1}}}
	if arr, ok := QueryPath(qtArr, "Data.items || Data").([]any); !ok || len(arr) != 1 {
		t.Fatalf("QueryPath(|| 回退数组) 失败: %#v", QueryPath(qtArr, "Data.items || Data"))
	}
	qtEmpty := map[string]any{"Data": map[string]any{"items": []any{}}, "Fallback": []any{"ok"}}
	if arr, ok := QueryPath(qtEmpty, "Data.items || Fallback").([]any); !ok || len(arr) != 1 {
		t.Fatalf("QueryPath(|| 跳过空数组) 失败: %#v", QueryPath(qtEmpty, "Data.items || Fallback"))
	}
}

func TestNormalizeCookieKeys(t *testing.T) {
	keys := []string{"MUSIC_U", "__csrf"}

	// 从浏览器 Copy as cURL 中提取关键 Cookie
	curl := `curl 'https://music.163.com/' -H 'Cookie: foo=1; MUSIC_U=tok_val_1; __csrf=csrf_2; bar=3'`
	if got := NormalizeCookieKeys(keys, curl); got != "MUSIC_U=tok_val_1; __csrf=csrf_2" {
		t.Fatalf("cURL Cookie 规范化失败: %q", got)
	}

	// 纯值自动补齐首个必需键
	if got := NormalizeCookieKeys(keys, "raw_token_only"); got != "MUSIC_U=raw_token_only" {
		t.Fatalf("纯值 Cookie 补齐失败: %q", got)
	}

	// 酷狗复合 Cookie 自动拆解 userid 与 token 并保留完整 KuGoo
	kgKeys := []string{"userid", "token", "KuGoo"}
	kgRaw := "KuGoo=KugooID=123456&RegState=1&t=tok_abc999; foo=bar"
	if got := NormalizeCookieKeys(kgKeys, kgRaw); got != "userid=123456; token=tok_abc999; KuGoo=KugooID=123456&RegState=1&t=tok_abc999" {
		t.Fatalf("酷狗复合 Cookie 拆解失败: %q", got)
	}

	// 不含必需键的无关键值对或含空白的随意文本应直接判空拒绝
	if got := NormalizeCookieKeys(keys, "foo=bar; baz=1"); got != "" {
		t.Fatalf("不含必需键的 Cookie 应被拒绝，实际 %q", got)
	}
	if got := NormalizeCookieKeys(keys, "hello world"); got != "" {
		t.Fatalf("含空白的随意文本应被拒绝，实际 %q", got)
	}
}

func TestApplyHotReloadAndIsolation(t *testing.T) {
	cfg1, err := Parse([]byte(`{
		"radio": [{"en": "PICK", "name": "精选", "groups": [{"name": "音乐", "items": [{"name": "TestFM", "url": "https://example.invalid/stream.mp3"}]}]}],
		"online": [{"en": "ALPHA", "name": "甲源", "login": {"url": "https://example.invalid/login", "keys": ["SID"]}, "play": {"Referer": "https://example.invalid/"}, "ops": {}}]
	}`))
	if err != nil {
		t.Fatalf("Parse cfg1 失败: %v", err)
	}

	reg := NewOnlineRegistry()
	rad := NewRadioService()
	pod := NewPodcastService()
	Apply(cfg1, reg, rad, pod, map[string]string{"ALPHA": "raw_sid_val"})

	if !slices.Equal(reg.TabOrder(), []string{"radio", "online"}) {
		t.Fatalf("TabOrder 不符: %v", reg.TabOrder())
	}
	if !reg.CanLogin("ALPHA") || !reg.HasVIPCookie("ALPHA") {
		t.Fatalf("ALPHA 应已启用登录并注入规范化 Cookie")
	}
	if p, ok := reg.Get("ALPHA"); !ok || p.getCookie() != "SID=raw_sid_val" || !p.Meta("zh").Proxy {
		t.Fatalf("期望启动时规范化 Cookie 且带 play 头的源 Meta.Proxy=true，实际 cookie=%q proxy=%v", p.getCookie(), p.Meta("zh").Proxy)
	}
	if hdrs := reg.PlaybackHeaders("ALPHA", "https://cdn.example.invalid/1.mp3"); hdrs["Referer"] != "https://example.invalid/" {
		t.Fatalf("PlaybackHeaders 未命中: %v", hdrs)
	}
	if len(rad.Stations("")) != 1 || !slices.Equal(rad.Order(), []string{"PICK"}) {
		t.Fatalf("电台装配异常: stations=%d order=%v", len(rad.Stations("")), rad.Order())
	}

	// 第二个独立实例不应受前一个实例影响
	reg2 := NewOnlineRegistry()
	if len(reg2.Names()) != 0 || reg2.CanLogin("ALPHA") {
		t.Fatalf("不同 OnlineRegistry 实例之间不应共享状态")
	}

	// 热重载替换配置
	cfg2, _ := Parse([]byte(`{"online": [{"en": "BETA", "name": "乙源", "ops": {}}]}`))
	Apply(cfg2, reg, rad, pod, nil)
	if !slices.Equal(reg.Names(), []string{"BETA"}) || len(rad.Stations("")) != 0 {
		t.Fatalf("热重载后应原子替换为 BETA 并清空旧电台，实际 online=%v radios=%d", reg.Names(), len(rad.Stations("")))
	}
}

func TestDefaultsAndQualityAliases(t *testing.T) {
	if normalizeQualityKey("flac") != "lossless" || normalizeQualityKey("high") != "320k" || normalizeQualityKey("standard") != "128k" {
		t.Fatalf("音质别名归一化结果异常")
	}

	p := NewOnlineProvider(OnlineSource{
		En:    "DEMO",
		Name:  "演示",
		Login: &LoginSpec{URL: "https://www.example.invalid/", Keys: []string{"SID", "EXTRA"}},
	}, nil, "")
	m := p.Meta("zh")
	if m.Proxy {
		t.Fatalf("未配置 play 头时 Meta.Proxy 应为 false")
	}
	if !slices.Equal(m.LoginNeed, []string{"SID"}) {
		t.Fatalf("login.need 应默认取 keys[0]，实际 %v", m.LoginNeed)
	}
	if m.ManualHint == "" {
		t.Fatalf("login.hint 缺省时应自动生成提示文案")
	}

	stations := buildFeaturedStations(RadioSource{
		En: "PICK",
		Groups: []FeaturedGroup{{
			Name:  "音乐",
			Items: []FeaturedItem{{Name: "AAC FM", URL: "https://example.invalid/live/stream.aac"}},
		}},
	})
	if len(stations) != 1 || stations[0].Codec != "AAC" {
		t.Fatalf("精选电台应自动从 URL 推断 AAC 编码，实际 %+v", stations)
	}
}

func TestIncludeMergeAndRawSave(t *testing.T) {
	dir := t.TempDir()
	if err := os.WriteFile(filepath.Join(dir, "extra.json"), []byte(`{
		"headers": {"X-Extra": "1", "X-Shared": "base"},
		"online": [{"en": "DEMO", "name": "旧名"}, {"en": "KEEP", "name": "保留"}]
	}`), 0o600); err != nil {
		t.Fatal(err)
	}

	input := `{
		"include": ["./extra.json"],
		"headers": {"X-Shared": "override"},
		"radio": [{"en": "MYFM", "name": "自建电台"}],
		"online": [{"en": "DEMO", "name": "新名"}, {"en": "ADD1", "name": "新增"}]
	}`
	raw, cfg, err := FetchFromInput(context.Background(), dir, input)
	if err != nil {
		t.Fatalf("FetchFromInput 失败: %v", err)
	}
	if !strings.Contains(string(raw), `"include"`) {
		t.Fatalf("粘贴后应保留原始 include 不展开落盘，实际: %s", string(raw))
	}
	if cfg.Headers["X-Extra"] != "1" || cfg.Headers["X-Shared"] != "override" {
		t.Fatalf("headers 合并异常: %+v", cfg.Headers)
	}
	if len(cfg.Online) != 3 || cfg.Online[0].ID() != "DEMO" || cfg.Online[0].Name != "新名" || cfg.Online[1].ID() != "KEEP" || cfg.Online[2].ID() != "ADD1" {
		t.Fatalf("online 无占位时应原地替换既有源并追加新源，实际: %+v", cfg.Online)
	}
	if !slices.Equal(cfg.TabOrder(), []string{"radio", "online"}) {
		t.Fatalf("顶层键顺序应以当前文件优先，实际 %v", cfg.TabOrder())
	}

	// 混合 include（保留引用）+ import（落盘前展开）
	if err := os.WriteFile(filepath.Join(dir, "static.json"), []byte(`{
		"podcast": [{"en": "MYPD", "name": "静态播客"}]
	}`), 0o600); err != nil {
		t.Fatal(err)
	}
	mixed := `{
		"include": ["./extra.json"],
		"import": ["./static.json"],
		"online": [{"en": "SELF", "name": "自身"}]
	}`
	mixedRaw, mixedCfg, err := FetchFromInput(context.Background(), dir, mixed)
	if err != nil {
		t.Fatalf("混合 include+import 失败: %v", err)
	}
	sRaw := string(mixedRaw)
	if !strings.Contains(sRaw, `"include"`) || strings.Contains(sRaw, `"import"`) || !strings.Contains(sRaw, `"MYPD"`) {
		t.Fatalf("落盘内容应保留 include、清空 import 并已展开 MYPD，实际: %s", sRaw)
	}
	if len(mixedCfg.Online) != 3 || len(mixedCfg.Podcast) != 1 || mixedCfg.Podcast[0].ID() != "MYPD" {
		t.Fatalf("混合生效结果异常: online=%d podcast=%d", len(mixedCfg.Online), len(mixedCfg.Podcast))
	}
}

type roundTripFunc func(*http.Request) (*http.Response, error)

func (f roundTripFunc) RoundTrip(r *http.Request) (*http.Response, error) { return f(r) }

func TestExternalSignerHook(t *testing.T) {
	orig := signerHTTPClient
	var gotStub string
	signerHTTPClient = &http.Client{
		Transport: roundTripFunc(func(r *http.Request) (*http.Response, error) {
			var req struct {
				URL     string            `json:"url"`
				Method  string            `json:"method"`
				Body    string            `json:"body"`
				Headers map[string]string `json:"headers"`
			}
			if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
				return nil, err
			}
			gotStub = req.Headers["X-Ss-Stub"]
			body := `{"ok":true,"headers":{"X-Helios":"h1","X-Medusa":"m1","Host":"signed.example.invalid"},"query":{"w_rid":"sig99"},"body":"signed-body"}`
			if strings.Contains(req.URL, "fail=1") {
				body = `{"ok":false,"error":"signer rejected"}`
			}
			return &http.Response{
				StatusCode: http.StatusOK,
				Body:       io.NopCloser(strings.NewReader(body)),
				Header:     make(http.Header),
			}, nil
		}),
	}
	defer func() { signerHTTPClient = orig }()

	req, _ := http.NewRequest(http.MethodPost, "https://api.example.invalid/search?q=test", strings.NewReader("hello"))
	req.Header.Set("Cookie", "sessionid=abc")
	if err := signRequest(context.Background(), "http://signer.local/sign", req, []byte("hello")); err != nil {
		t.Fatalf("signRequest 失败: %v", err)
	}
	if gotStub != "5D41402ABC4B2A76B9719D911017C592" {
		t.Fatalf("X-SS-STUB MD5 不符: %q", gotStub)
	}
	if req.Header.Get("X-Helios") != "h1" || req.Header.Get("X-Medusa") != "m1" {
		t.Fatalf("签名头未注入: %+v", req.Header)
	}
	if req.URL.Query().Get("w_rid") != "sig99" {
		t.Fatalf("签名 query 未注入: %s", req.URL.String())
	}
	body, _ := io.ReadAll(req.Body)
	if string(body) != "signed-body" {
		t.Fatalf("签名 body 未替换: %q", string(body))
	}
	if req.GetBody == nil {
		t.Fatal("签名替换 body 后未同步更新 req.GetBody")
	}
	if rc, err := req.GetBody(); err != nil {
		t.Fatalf("req.GetBody 失败: %v", err)
	} else {
		retryBody, _ := io.ReadAll(rc)
		rc.Close()
		if string(retryBody) != "signed-body" {
			t.Fatalf("req.GetBody 内容不符: %q", string(retryBody))
		}
	}
	if req.Host != "signed.example.invalid" {
		t.Fatalf("签名 Host 头未写入 req.Host: %q", req.Host)
	}

	// 签名失败必须阻断，返回错误
	failReq, _ := http.NewRequest(http.MethodGet, "https://api.example.invalid/search?fail=1", nil)
	if err := signRequest(context.Background(), "http://signer.local/sign", failReq, nil); err == nil || !strings.Contains(err.Error(), "signer rejected") {
		t.Fatalf("签名失败应阻断并返回错误，实际: %v", err)
	}
}

func TestImportPreservesTopLevelOrder(t *testing.T) {
	dir := t.TempDir()
	_ = os.WriteFile(filepath.Join(dir, "base.json"), []byte(`{"radio":[{"en":"r1","name":"R1"}],"online":[{"en":"o1","name":"O1"}],"podcast":[{"en":"p1","name":"P1"}]}`), 0o600)
	raw, _, err := FetchFromInput(context.Background(), dir, `{"import":["base.json"]}`)
	if err != nil {
		t.Fatalf("FetchFromInput: %v", err)
	}
	reparsed, err := Parse(raw)
	if err != nil || !slices.Equal(reparsed.TabOrder(), []string{"radio", "online", "podcast"}) {
		t.Fatalf("tabOrder=%v err=%v", reparsed.TabOrder(), err)
	}
}

func TestEnsureInitDedupAndBackoff(t *testing.T) {
	var hits, failHits atomic.Int32
	mk := func(url string, code int, body string, cnt *atomic.Int32) *OnlineProvider {
		p := NewOnlineProvider(OnlineSource{En: "t", Name: "T", Init: &InitSpec{URL: url, Save: map[string]string{"tok": "token"}, TTL: 60}}, nil, "")
		p.cli = &http.Client{Transport: roundTripFunc(func(*http.Request) (*http.Response, error) {
			cnt.Add(1)
			time.Sleep(20 * time.Millisecond)
			return &http.Response{StatusCode: code, Body: io.NopCloser(strings.NewReader(body)), Header: make(http.Header)}, nil
		})}
		return p
	}
	p := mk("https://init.example.invalid/ok", 200, `{"token":"ok"}`, &hits)
	var wg sync.WaitGroup
	for range 6 {
		wg.Add(1)
		go func() { defer wg.Done(); p.ensureInit(context.Background()) }()
	}
	wg.Wait()
	if hits.Load() != 1 {
		t.Fatalf("并发 ensureInit 应合并为 1 次，实际 %d", hits.Load())
	}
	pFail := mk("https://init.example.invalid/fail", 500, `{}`, &failHits)
	pFail.ensureInit(context.Background())
	pFail.ensureInit(context.Background())
	if failHits.Load() != 1 {
		t.Fatalf("失败退避应拦截重复请求，实际 %d", failHits.Load())
	}
}

func TestResolveTierAndLockedPlayable(t *testing.T) {
	tiers := map[string]string{"1": "VIP", "4": "!付费专辑"}
	if tag := resolveTier("1", tiers); tag != "VIP" {
		t.Fatalf("普通 VIP 等级解析异常: tag=%q", tag)
	}
	if tag := resolveTier("4", tiers); tag != "付费专辑" {
		t.Fatalf("锁定等级解析异常: tag=%q", tag)
	}
	src := OnlineSource{
		En: "t", Name: "T",
		Login: &LoginSpec{Keys: []string{"tok"}},
	}
	src.Ops.Search = &OpSpec{Tiers: tiers}
	p := NewOnlineProvider(src, nil, "tok=abc")
	if !p.ResolveVIPPlayable(Track{VIPTag: "VIP"}) {
		t.Fatalf("已登录时普通 VIP 曲目应可播放")
	}
	if p.ResolveVIPPlayable(Track{VIPTag: "付费专辑"}) {
		t.Fatalf("配置标记为 ! 的曲目应不可播放")
	}
}

func TestBase16384AndCompressedSources(t *testing.T) {
	// 1. 覆盖全部 0..6 余数长度与空输入
	for n := 0; n <= 35; n++ {
		src := make([]byte, n)
		for i := range src {
			src[i] = byte((i*37 + 13) & 0xff)
		}
		enc := EncodeBase16384(src)
		if n == 0 {
			if enc != "" {
				t.Fatalf("空切片编码应为空，实际 %q", enc)
			}
			continue
		}
		dec, err := DecodeBase16384(enc)
		if err != nil || string(dec) != string(src) {
			t.Fatalf("len=%d 往返失败: err=%v got=%x want=%x", n, err, dec, src)
		}
	}

	// 2. 合法裸 Base16384 压缩串 + FetchFromInput 往返（含内置全量配置）
	sample := []byte(`{"radio":[{"en":"pick","name":"精选"}],"online":[{"en":"demo","name":"演示"}]}`)
	encoded, err := EncodeCompressedSources(sample)
	if err != nil {
		t.Fatalf("EncodeCompressedSources 失败: %v", err)
	}
	if LooksLikeSources(encoded) {
		t.Fatalf("LooksLikeSources 仅识别显式 URL/JSON，不应匹配裸 Base16384: %q", encoded)
	}
	decRaw, err := DecodeCompressedSources(encoded)
	if err != nil || string(decRaw) != string(sample) {
		t.Fatalf("DecodeCompressedSources 往返失败: err=%v got=%s", err, decRaw)
	}
	raw, cfg, err := FetchFromInput(context.Background(), t.TempDir(), encoded)
	if err != nil || !slices.ContainsFunc(cfg.Online, func(s OnlineSource) bool { return s.ID() == "demo" }) || len(raw) == 0 {
		t.Fatalf("FetchFromInput 解码裸 Base16384 失败: err=%v cfg=%+v", err, cfg)
	}
	if len(BuiltinSourcesJSON) > 0 {
		fullEnc, err := EncodeCompressedSources(BuiltinSourcesJSON)
		if err != nil {
			t.Fatalf("压缩内置 sources.json 失败: %v", err)
		}
		_, fullCfg, err := FetchFromInput(context.Background(), t.TempDir(), fullEnc)
		if err != nil || len(fullCfg.Podcast) == 0 || len(fullCfg.Radio) == 0 {
			t.Fatalf("解码内置压缩配置失败: err=%v", err)
		}
	}

	// 3. LooksLikeSources 与快速拒绝边界
	if LooksLikeSources("这是一首非常非常长的普通中文歌名但是绝对不是音源配置") || LooksLikeSources(strings.Repeat("一", 48)) {
		t.Fatalf("普通文本不应命中 LooksLikeSources")
	}
	if !LooksLikeSources("https://example.invalid/sources.json") || !LooksLikeSources(`{"online":[]}`) {
		t.Fatalf("URL 与 JSON 对象应命中 LooksLikeSources")
	}
	for _, bad := range []string{"晴天", "周杰伦 晴天", "一路向北", strings.Repeat("一", 16)} {
		if _, err := DecodeCompressedSources(bad); err == nil {
			t.Fatalf("普通搜索词或损坏串 %q 不应解码成功", bad)
		}
	}

	// 4. Zip 炸弹保护：解压超过 1MB 必须拒绝
	bomb, err := EncodeCompressedSources([]byte(`{"pad":"` + strings.Repeat("A", (1<<20)+64) + `"}`))
	if err != nil {
		t.Fatalf("构造超大测试载荷失败: %v", err)
	}
	if _, err := DecodeCompressedSources(bomb); err == nil || !strings.Contains(err.Error(), "1MB") {
		t.Fatalf("超过 1MB 的压缩载荷应被拒绝，实际 err=%v", err)
	}
}

func TestAppendMergeAndStubReorder(t *testing.T) {
	dir := t.TempDir()
	baseOnline := len(defaultBuiltinConfig().Online)
	// 1. 首次贴无 include 的单源片段：默认叠加内置音源，保持页签顺序，且用 {"en":"PICK"} 占位插队
	raw1, cfg1, err := FetchFromInput(context.Background(), dir, `{"radio":[{"en":"PICK"},{"en":"CUSTOM","name":"自建"}]}`)
	if err != nil {
		t.Fatalf("首次追加失败: %v", err)
	}
	if err := Save(dir, raw1); err != nil {
		t.Fatalf("Save 失败: %v", err)
	}
	if len(cfg1.Radio) < 3 || cfg1.Radio[0].ID() != "PICK" || len(cfg1.Radio[0].Groups) == 0 || cfg1.Radio[1].ID() != "CUSTOM" {
		t.Fatalf("期望 PICK 占位复用内置完整配置且 CUSTOM 插在第二位，实际: %+v", cfg1.Radio)
	}
	if !slices.Equal(cfg1.TabOrder(), []string{"library", "online", "podcast", "radio"}) {
		t.Fatalf("期望保持默认页签顺序 [library online podcast radio]，实际: %v", cfg1.TabOrder())
	}

	// 2. 通过 move 调整顶层页签顺序（radio 上移到 podcast 之前），不丢既有音源
	_, rawOrd, cfgOrd, _, _, err := Manage(context.Background(), dir, ManageRequest{Move: "radio:up", Lang: "zh"})
	if err != nil {
		t.Fatalf("调整页签顺序失败: %v", err)
	}
	if err := Save(dir, rawOrd); err != nil {
		t.Fatalf("Save order 失败: %v", err)
	}
	if !slices.Equal(cfgOrd.TabOrder(), []string{"library", "online", "radio", "podcast"}) || len(cfgOrd.Radio) < 3 || cfgOrd.Radio[1].ID() != "CUSTOM" {
		t.Fatalf("上移 radio 应保留既有音源并调整顺序，实际 order=%v radio=%d", cfgOrd.TabOrder(), len(cfgOrd.Radio))
	}

	// 3. 再次贴双类（online + radio）增量天书：应保持用户既定顶层顺序，不将 online/radio 顶到 library 之前
	raw2, cfg2, err := FetchFromInput(context.Background(), dir, `{"online":[{"en":"ADD1","name":"源一"}],"radio":[{"en":"RAD2","name":"台二"}]}`)
	if err != nil {
		t.Fatalf("二次追加失败: %v", err)
	}
	if err := Save(dir, raw2); err != nil {
		t.Fatalf("Save2 失败: %v", err)
	}
	if len(cfg2.Online) != baseOnline+1 || cfg2.Online[baseOnline].ID() != "ADD1" || len(cfg2.Radio) < 4 || cfg2.Radio[1].ID() != "CUSTOM" {
		t.Fatalf("二次追加应保留既有 CUSTOM 并并入 ADD1，实际 online=%d radio=%d", len(cfg2.Online), len(cfg2.Radio))
	}
	if !slices.Equal(cfg2.TabOrder(), []string{"library", "online", "radio", "podcast"}) {
		t.Fatalf("双类增量追加应保持既有页签顺序，实际: %v", cfg2.TabOrder())
	}

	// 3b. 追加第二个在线源 ADD2，再单独更新 ADD2：应原地替换并保持顺序
	raw2b, cfg2b, err := FetchFromInput(context.Background(), dir, `{"online":[{"en":"ADD2","name":"源二"}]}`)
	if err != nil {
		t.Fatalf("追加 ADD2 失败: %v", err)
	}
	if err := Save(dir, raw2b); err != nil {
		t.Fatalf("Save2b 失败: %v", err)
	}
	if len(cfg2b.Online) != baseOnline+2 || cfg2b.Online[baseOnline].ID() != "ADD1" || cfg2b.Online[baseOnline+1].ID() != "ADD2" {
		t.Fatalf("追加 ADD2 应排在末尾 [ADD1 ADD2]，实际: %+v", cfg2b.Online)
	}
	raw2c, cfg2c, err := FetchFromInput(context.Background(), dir, `{"online":[{"en":"ADD2","name":"源二改"}]}`)
	if err != nil {
		t.Fatalf("原地更新 ADD2 失败: %v", err)
	}
	if err := Save(dir, raw2c); err != nil {
		t.Fatalf("Save2c 失败: %v", err)
	}
	if len(cfg2c.Online) != baseOnline+2 || cfg2c.Online[baseOnline+1].ID() != "ADD2" || cfg2c.Online[baseOnline+1].Name != "源二改" {
		t.Fatalf("更新已有源 ADD2 应原地替换保持顺序，实际: %+v", cfg2c.Online)
	}

	// 3c. 从无 online 的配置 [library podcast radio] 追加 online+radio：online 应插在 library 之后
	dirNoOnline := t.TempDir()
	if err := Save(dirNoOnline, []byte(`{"library":true,"podcast":[{"en":"PICK","name":"精选"}],"radio":[{"en":"PICK","name":"精选"}]}`)); err != nil {
		t.Fatal(err)
	}
	_, cfgIns, err := FetchFromInput(context.Background(), dirNoOnline, `{"online":[{"en":"NTES","name":"网易"}],"radio":[{"en":"QTFM","name":"蜻蜓"}]}`)
	if err != nil || !slices.Equal(cfgIns.TabOrder(), []string{"library", "online", "podcast", "radio"}) {
		t.Fatalf("增量追加 online+radio 应保持 library 在首位且 online 紧随其后，实际 %v err=%v", cfgIns.TabOrder(), err)
	}

	// 4. 贴 {} 彻底清空
	raw3, cfg3, err := FetchFromInput(context.Background(), dir, `{}`)
	if err != nil || string(raw3) != "{}" || len(cfg3.Online) != 0 || len(cfg3.Radio) != 0 || len(cfg3.Podcast) != 0 {
		t.Fatalf("空对象应清空全部动态音源，实际 raw=%s cfg=%+v", raw3, cfg3)
	}
}

func TestOnlineProviderPicRaw(t *testing.T) {
	var hits atomic.Int32
	src := OnlineSource{En: "kw", Name: "酷我"}
	src.Ops.Pic = &OpSpec{URL: "https://pic.example.invalid/pic?rid={rid}", Raw: true}
	p := NewOnlineProvider(src, nil, "")
	p.cli = &http.Client{Transport: roundTripFunc(func(*http.Request) (*http.Response, error) {
		hits.Add(1)
		return &http.Response{
			StatusCode: http.StatusOK,
			Body:       io.NopCloser(strings.NewReader("  https://img.example.invalid/cover.jpg \n")),
			Header:     make(http.Header),
		}, nil
	})}
	got, err := p.Pic(context.Background(), "123")
	if err != nil || got != "https://img.example.invalid/cover.jpg" {
		t.Fatalf("raw 封面解析失败: got=%q err=%v", got, err)
	}
	if got2, err2 := p.Pic(context.Background(), "123"); err2 != nil || got2 != got || hits.Load() != 1 {
		t.Fatalf("封面应命中内存缓存: got=%q err=%v hits=%d", got2, err2, hits.Load())
	}
}

func TestSourceInheritanceDefaults(t *testing.T) {
	src := OnlineSource{
		En:   "demo",
		Name: "示例",
		OK:   map[string]any{"code": 200},
	}
	src.Ops.Search = &OpSpec{
		Map:   map[string]string{"title": "s_title", "rid": "s_rid", "artist": "s_artist"},
		State: map[string]string{"cid": "s_cid"},
		Tiers: map[string]string{"1": "VIP"},
	}
	src.Ops.Boards = &BoardSpec{
		Map: map[string]string{"title": "b_title", "rid": "b_rid"},
	}
	src.Ops.Playlists = &PlaylistSpec{
		Map: map[string]string{"id": "pid", "name": "pname"},
		List: &OpSpec{
			URL:  "https://pl.example.invalid/list",
			List: "items",
		},
		Detail: &OpSpec{
			URL:  "https://pl.example.invalid/detail",
			Body: "id={id}",
			List: "tracks",
			Map:  map[string]string{"pl_name": "name"},
		},
	}
	p := NewOnlineProvider(src, nil, "")
	var gotCT string
	p.cli = &http.Client{Transport: roundTripFunc(func(req *http.Request) (*http.Response, error) {
		gotCT = req.Header.Get("Content-Type")
		body := `{"code":200,"items":[{"pid":"10","pname":"热歌单"}]}`
		if strings.Contains(req.URL.Path, "detail") {
			body = `{"code":200,"name":"热歌单","tracks":[{"b_title":"晴天","b_rid":"9","s_artist":"周杰伦","s_cid":"c9"}]}`
		}
		return &http.Response{
			StatusCode: http.StatusOK,
			Body:       io.NopCloser(strings.NewReader(body)),
			Header:     make(http.Header),
		}, nil
	})}

	pls, _, err := p.Playlists(context.Background(), 10, 0)
	if err != nil || len(pls) != 1 || pls[0].ID != "10" || pls[0].Name != "热歌单" {
		t.Fatalf("playlists.map 与默认 ok 继承失败: pls=%+v err=%v", pls, err)
	}
	summary, tracks, _, _, err := p.PlaylistDetail(context.Background(), "10", 10, 0)
	if err != nil || summary.Name != "热歌单" || len(tracks) != 1 || tracks[0].Title != "晴天" || tracks[0].RID != "9" || tracks[0].Artist != "周杰伦" {
		t.Fatalf("playlists.detail 曲目映射三级继承失败: summary=%+v tracks=%+v err=%v", summary, tracks, err)
	}
	if gotCT != "application/x-www-form-urlencoded" {
		t.Fatalf("字符串 body 应自动补齐表单 Content-Type，实际 %q", gotCT)
	}
	if p.resolveOK(nil, true) != nil {
		t.Fatalf("raw 请求不应继承默认 ok")
	}
}

func TestExportPlaylistAntiRiskAndDedup(t *testing.T) {
	origSearchMin, origSearchMax := exportSearchDelayMin, exportSearchDelayMax
	origBurstPause := exportSearchBurstPause
	origWriteMin, origWriteMax := exportWriteDelayMin, exportWriteDelayMax
	origRetry := exportRetryBaseDelay
	origChunk := exportChunkSize
	exportSearchDelayMin, exportSearchDelayMax = 0, 0
	exportSearchBurstPause = 0
	exportWriteDelayMin, exportWriteDelayMax = 0, 0
	exportRetryBaseDelay = 0
	exportChunkSize = 2
	t.Cleanup(func() {
		exportSearchDelayMin, exportSearchDelayMax = origSearchMin, origSearchMax
		exportSearchBurstPause = origBurstPause
		exportWriteDelayMin, exportWriteDelayMax = origWriteMin, origWriteMax
		exportRetryBaseDelay = origRetry
		exportChunkSize = origChunk
	})

	src := OnlineSource{
		En:   "MockNetease",
		Name: "网易",
		OK:   map[string]any{"code": 200},
		Login: &LoginSpec{
			Keys: []string{"MUSIC_U"},
		},
	}
	src.Ops.Profile = &OpSpec{
		URL:    "https://mock.invalid/profile",
		Cookie: true,
		Map:    map[string]string{"uid": "uid", "name": "nickname"},
	}
	src.Ops.Search = &OpSpec{
		URL:   "https://mock.invalid/search",
		Query: map[string]string{"q": "{q}"},
		List:  "songs",
		Map:   map[string]string{"rid": "id", "title": "name", "artist": "artist"},
	}
	src.Ops.Playlists = &PlaylistSpec{
		Map: map[string]string{"id": "id", "name": "name", "creator": "creator"},
		User: &OpSpec{
			URL:    "https://mock.invalid/user/playlists",
			Cookie: true,
			List:   "playlists",
		},
		Detail: &OpSpec{
			Steps: []StepSpec{
				{
					URL:     "https://mock.invalid/playlist/detail",
					Query:   map[string]string{"id": "{id}"},
					List:    "trackIds",
					JoinIDs: "id",
					Slice:   true,
				},
				{
					URL:   "https://mock.invalid/song/detail",
					Query: map[string]string{"ids": "{ids}"},
					List:  "songs",
				},
			},
		},
		Create: &OpSpec{
			URL:    "https://mock.invalid/playlist/create",
			Method: http.MethodPost,
			Cookie: true,
			Pick:   "id",
		},
		Add: &OpSpec{
			URL:    "https://mock.invalid/playlist/add",
			Method: http.MethodPost,
			Query:  map[string]string{"pid": "{pid}", "rids": "{rids}"},
			Cookie: true,
		},
	}

	var searchCalls, songDetailCalls, addCalls int
	var addedPIDs []string
	var addedChunks []string
	failFirstAdd := true
	failSecondChunkAlways := false

	// 构造 120 首已有曲目（超过单页 100 上限），验证两步歌单全量去重且不触发第二步 song/detail
	var existIDs []string
	for i := 1; i <= 120; i++ {
		existIDs = append(existIDs, fmt.Sprintf(`{"id":"%d"}`, i))
	}
	existTrackIDsJSON := `{"code":200,"trackIds":[` + strings.Join(existIDs, ",") + `]}`

	p := NewOnlineProvider(src, nil, "MUSIC_U=tok")
	p.cli = &http.Client{Transport: roundTripFunc(func(req *http.Request) (*http.Response, error) {
		resp := func(status int, body string) (*http.Response, error) {
			return &http.Response{StatusCode: status, Body: io.NopCloser(strings.NewReader(body)), Header: make(http.Header)}, nil
		}
		switch req.URL.Path {
		case "/profile":
			return resp(200, `{"code":200,"uid":"u1","nickname":"我本人"}`)
		case "/user/playlists":
			// 同名歌单中第一个是别人创建的收藏歌单，第二个才是本人自建
			return resp(200, `{"code":200,"playlists":[{"id":"other_pl","name":"我的曲库","creator":"路人甲"},{"id":"my_pl","name":"我的曲库","creator":"我本人"}]}`)
		case "/playlist/detail":
			return resp(200, existTrackIDsJSON)
		case "/song/detail":
			songDetailCalls++
			ids := strings.Split(req.URL.Query().Get("ids"), ",")
			var songs []string
			for _, id := range ids {
				if id == "120" {
					songs = append(songs, `{"id":"120","name":"晴天","artist":"周杰伦"}`)
				} else if id != "" {
					songs = append(songs, fmt.Sprintf(`{"id":"%s","name":"Old-%s","artist":"A"}`, id, id))
				}
			}
			return resp(200, `{"code":200,"songs":[`+strings.Join(songs, ",")+`]}`)
		case "/search":
			searchCalls++
			q := req.URL.Query().Get("q")
			switch {
			case strings.Contains(q, "晴天"):
				return resp(200, `{"code":200,"songs":[{"id":"999","name":"晴天","artist":"周杰伦"}]}`)
			case strings.Contains(q, "七里香"):
				return resp(200, `{"code":200,"songs":[{"id":"201","name":"七里香","artist":"周杰伦"}]}`)
			case strings.Contains(q, "稻香"):
				return resp(200, `{"code":200,"songs":[{"id":"202","name":"稻香","artist":"周杰伦"}]}`)
			case strings.Contains(q, "夜曲"):
				return resp(200, `{"code":200,"songs":[{"id":"203","name":"夜曲","artist":"周杰伦"}]}`)
			default:
				return resp(200, `{"code":200,"songs":[]}`)
			}
		case "/playlist/add":
			addCalls++
			pid := req.URL.Query().Get("pid")
			rids := req.URL.Query().Get("rids")
			if failFirstAdd {
				failFirstAdd = false
				return resp(403, `{"code":403,"message":"Cheating"}`)
			}
			if failSecondChunkAlways && strings.Contains(rids, "203") {
				return resp(403, `{"code":403,"message":"频繁"}`)
			}
			addedPIDs = append(addedPIDs, pid)
			addedChunks = append(addedChunks, rids)
			return resp(200, `{"code":200}`)
		default:
			return resp(404, `{"code":404}`)
		}
	})}

	inputs := []ExportTrackInput{
		{Title: "晴天", Artist: "周杰伦"},  // 已在 120 首旧曲中（哪怕搜索会返回不同 ID 999），应在搜索前按歌名+歌手直接跳过
		{Title: "七里香", Artist: "周杰伦"}, // 新曲 201
		{Title: "稻香", Artist: "周杰伦"},  // 新曲 202
		{Title: "七里香", Artist: "周杰伦"}, // 重复输入，应只搜索 1 次
		{Title: "夜曲", Artist: "周杰伦"},  // 新曲 203（第二批）
	}

	// 场景 1：跳过他人同名歌单 + 全量 120 首按歌名/ID去重 + 首批 403 自动退避重试成功
	res, err := p.ExportPlaylist(context.Background(), "我的曲库", inputs)
	if err != nil {
		t.Fatalf("ExportPlaylist 失败: %v", err)
	}
	if res.PlaylistID != "my_pl" || res.Synced != 3 || res.Remaining != 0 {
		t.Fatalf("期望命中本人自建歌单 my_pl 并同步 3 首，实际: %+v", res)
	}
	if songDetailCalls != 2 {
		t.Fatalf("120 首两步歌单应分页拉取 2 次 song/detail 以获取歌名去重，实际调用 %d 次", songDetailCalls)
	}
	if searchCalls != 3 {
		t.Fatalf("已有曲目应在搜索前直接跳过，仅搜索 3 首新曲，实际搜索 %d 次", searchCalls)
	}
	if len(addedPIDs) != 2 || addedPIDs[0] != "my_pl" || addedChunks[0] != "201,202" || addedChunks[1] != "203" {
		t.Fatalf("分批写入不符合预期: pids=%v chunks=%v", addedPIDs, addedChunks)
	}

	// 场景 2：再次推送相同曲目，应 100% 命中匹配缓存（0 次搜索），且第二批持续 403 时保留第一批已同步进度
	searchCalls = 0
	failSecondChunkAlways = true
	res2, err := p.ExportPlaylist(context.Background(), "我的曲库", inputs)
	if err != nil {
		t.Fatalf("部分成功场景不应返回致命错误: %v", err)
	}
	if searchCalls != 0 {
		t.Fatalf("二次导出应命中匹配缓存，实际搜索 %d 次", searchCalls)
	}
	if res2.Synced != 2 || res2.Remaining != 1 {
		t.Fatalf("期望保留部分成功进度 Synced=2 Remaining=1，实际: %+v", res2)
	}

	// 场景 3：搜索连续 3 次 403 风控应立即熔断，不再继续打完剩余曲目
	var riskSearchCalls int
	pRisk := NewOnlineProvider(src, nil, "MUSIC_U=tok")
	pRisk.cli = &http.Client{Transport: roundTripFunc(func(req *http.Request) (*http.Response, error) {
		if req.URL.Path == "/profile" || req.URL.Path == "/user/playlists" {
			return &http.Response{StatusCode: 200, Body: io.NopCloser(strings.NewReader(`{"code":200,"playlists":[]}`)), Header: make(http.Header)}, nil
		}
		riskSearchCalls++
		return &http.Response{StatusCode: 403, Body: io.NopCloser(strings.NewReader(`{"code":403,"message":"Cheating"}`)), Header: make(http.Header)}, nil
	})}
	many := make([]ExportTrackInput, 10)
	for i := range many {
		many[i] = ExportTrackInput{Title: fmt.Sprintf("Song-%d", i), Artist: "Artist"}
	}
	_, err = pRisk.ExportPlaylist(context.Background(), "风控测试", many)
	if err == nil || !strings.Contains(err.Error(), "风控") {
		t.Fatalf("连续 403 应触发风控熔断错误，实际: %v", err)
	}
	// 每首重试 1 次（共 2 次），连续 3 首 = 6 次后立即熔断，远小于 10*2=20
	if riskSearchCalls != 6 {
		t.Fatalf("期望在 3 首连续风控（6 次请求）后熔断，实际请求 %d 次", riskSearchCalls)
	}
}

func TestSourcesManage(t *testing.T) {
	ctx, dir := context.Background(), t.TempDir()
	saved0, raw0, _, rows, _, err := Manage(ctx, dir, ManageRequest{Lang: "zh"})
	if err != nil || len(rows) < 4 || rows[0].ID != "library" || rows[0].Label != "曲库" || !rows[0].On || rows[1].ID != "online" || rows[1].Label != "发现" {
		t.Fatalf("默认行树异常: %+v err=%v", rows, err)
	}
	if !EqualsBuiltin(saved0) {
		t.Fatalf("默认配置应与 Builtin 一致")
	}
	// 1. 节点级禁用 radio:SOMA（草稿模式）
	_, b1, resolved1, _, _, err := Manage(ctx, dir, ManageRequest{Raw: string(raw0), Toggle: "radio:SOMA", Preview: true, Lang: "zh"})
	if err != nil {
		t.Fatalf("toggle radio:SOMA 失败: %v", err)
	}
	for _, r := range ApplyDisabled(resolved1).Radio {
		if r.ID() == "SOMA" { t.Fatalf("禁用 radio:SOMA 后不应出现在生效电台列表中") }
	}
	// 2. 二级音源上移 radio:LIVE
	saved2, _, _, _, _, err := Manage(ctx, dir, ManageRequest{Raw: string(b1), Move: "radio:LIVE:up", Preview: true, Lang: "zh"})
	if err != nil || len(saved2.Radio) < 3 || saved2.Radio[1].ID() != "LIVE" {
		t.Fatalf("上移 radio:LIVE 失败: err=%v radio=%+v", err, saved2.Radio)
	}
	// 3. 删除一级页签 podcast（连带删除全部子源）
	saved3, _, _, _, _, err := Manage(ctx, dir, ManageRequest{Raw: string(b1), Del: "podcast", Preview: true, Lang: "zh"})
	if err != nil || len(saved3.Podcast) != 0 || slices.Contains(saved3.TabOrder(), "podcast") {
		t.Fatalf("删除一级页签 podcast 失败: err=%v tabOrder=%v", err, saved3.TabOrder())
	}
	// 4. 恢复默认草稿
	savedDef, _, _, _, _, err := Manage(ctx, dir, ManageRequest{Default: true, Preview: true, Lang: "zh"})
	if err != nil || !EqualsBuiltin(savedDef) {
		t.Fatalf("Default 草稿应与内置完全一致: err=%v", err)
	}
	// 5. 标准能力 include:["builtin"]：在 Manage 中自动展平
	if err := Save(dir, []byte(`{"include":["builtin"],"online":[{"en":"DEMO","name":"示例"}]}`)); err != nil { t.Fatal(err) }
	savedInc, _, _, _, _, err := Manage(ctx, dir, ManageRequest{Lang: "zh"})
	if err != nil || slices.Contains(savedInc.Include, "builtin") || len(savedInc.Podcast) == 0 || !slices.ContainsFunc(savedInc.Online, func(s OnlineSource) bool { return s.ID() == "DEMO" }) {
		t.Fatalf("标准能力 include:builtin 展平失败: err=%v inc=%v pod=%d on=%d", err, savedInc.Include, len(savedInc.Podcast), len(savedInc.Online))
	}
	// 6. 单条 item-level include
	if err := os.WriteFile(filepath.Join(dir, "ext.json"), []byte(`{"online":[{"en":"EXT1","name":"外源"}]}`), 0o600); err != nil { t.Fatal(err) }
	_, _, resExt, _, _, err := Manage(ctx, dir, ManageRequest{Raw: `{"library":true,"online":[{"en":"EXT1","include":"./ext.json"}]}`, Lang: "zh"})
	if err != nil || len(resExt.Online) != 1 || resExt.Online[0].Name != "外源" {
		t.Fatalf("单条 include 展开失败: err=%v online=%+v", err, resExt.Online)
	}
	// 7. 脱敏天书导出
	ts := ExportTianshu(&Config{Library: boolPtr(true), Headers: map[string]string{"Cookie": "secret=1"}})
	if dec, err := DecodeCompressedSources(ts); err != nil || strings.Contains(string(dec), "secret=1") {
		t.Fatalf("导出天书应剥离 Cookie 头，实际: %s err=%v", string(dec), err)
	}
	// 8. 节点级禁用 playlists.push 与三级删除
	sample := `{"library":true,"online":[{"en":"DEMO","name":"示例","ops":{"boards":{"static":["1:榜"]},"playlists":{"list":{"url":"https://a.invalid"},"create":{"disabled":true,"url":"https://a.invalid/c"},"add":{"disabled":true,"url":"https://a.invalid/a"}}}}]}`
	_, _, res3, r3, _, err := Manage(ctx, dir, ManageRequest{Raw: sample, Preview: true, Lang: "en"})
	if err != nil || len(r3) < 2 || r3[0].Label != "Library" || r3[1].Label != "Discover" {
		t.Fatalf("Manage raw 失败: %+v err=%v", r3, err)
	}
	eff3 := ApplyDisabled(res3)
	if len(eff3.Online) != 1 || eff3.Online[0].Ops.Playlists == nil || eff3.Online[0].Ops.Playlists.Create != nil || eff3.Online[0].Ops.Playlists.List == nil {
		t.Fatalf("禁用 playlists.push 应仅置空 create/add 保留 list，实际: %+v", eff3.Online[0].Ops.Playlists)
	}
	savedDelSub, _, _, _, _, err := Manage(ctx, dir, ManageRequest{Raw: sample, Del: "online:DEMO.boards", Preview: true, Lang: "zh"})
	if err != nil || savedDelSub.Online[0].Ops.Boards != nil {
		t.Fatalf("删除三级能力 boards 失败: err=%v", err)
	}
	lblCfg := &Config{Online: []OnlineSource{
		{En: "WY", Name: "网易", Ops: struct {
			Search    *OpSpec       `json:"search,omitempty"`
			URL       *OpSpec       `json:"url,omitempty"`
			Lyric     *OpSpec       `json:"lyric,omitempty"`
			Pic       *OpSpec       `json:"pic,omitempty"`
			Profile   *OpSpec       `json:"profile,omitempty"`
			Boards    *BoardSpec    `json:"boards,omitempty"`
			Playlists *PlaylistSpec `json:"playlists,omitempty"`
		}{Playlists: &PlaylistSpec{Name: "网易云歌单", List: &OpSpec{URL: "https://a.invalid"}, User: &OpSpec{URL: "https://a.invalid/u"}}}},
		{En: "BL", Name: "哔哩", Ops: struct {
			Search    *OpSpec       `json:"search,omitempty"`
			URL       *OpSpec       `json:"url,omitempty"`
			Lyric     *OpSpec       `json:"lyric,omitempty"`
			Pic       *OpSpec       `json:"pic,omitempty"`
			Profile   *OpSpec       `json:"profile,omitempty"`
			Boards    *BoardSpec    `json:"boards,omitempty"`
			Playlists *PlaylistSpec `json:"playlists,omitempty"`
		}{Playlists: &PlaylistSpec{Mine: "哔哩收藏", User: &OpSpec{URL: "https://b.invalid/u"}}}},
	}}
	byID := map[string]string{}
	for _, r := range InspectFlat(lblCfg, "zh") { byID[r.ID] = r.Label }
	if byID["online:WY.playlists"] != "    └ 网易云歌单" || byID["online:WY.playlists.user"] != "      └ 我的-网易歌单" || byID["online:BL.playlists.user"] != "      └ 我的-哔哩收藏" {
		t.Fatalf("歌单开关标签未与 UI 对齐: %+v", byID)
	}
	anonCfg, err := Parse([]byte(`{"online":[{"en":"A","name":"甲"},{"include":"./ext.json"},{"en":"B","name":"乙"}]}`))
	if err != nil {
		t.Fatalf("解析含匿名 include 配置失败: %v", err)
	}
	applyMove(anonCfg, "online:B:up")
	if anonCfg.Online[0].ID() != "B" || anonCfg.Online[2].ID() != "A" {
		t.Fatalf("排序应跳过匿名 include 项，实际 %+v", anonCfg.Online)
	}
}

func TestVIPTokenStateTrialAndStepsCookie(t *testing.T) {
	// 1. VIP 曲目返回试听片段时应标 invalid，返回完整直链时标 valid
	src := OnlineSource{
		En:    "MOCK",
		Name:  "测试",
		Login: &LoginSpec{Keys: []string{"SID"}},
	}
	src.Ops.Search = &OpSpec{Tiers: map[string]string{"1": "VIP"}}
	src.Ops.URL = &OpSpec{
		URL:    "https://mock.invalid/url?id={rid}",
		Cookie: true,
		Pick:   "url",
		Trial:  "trial",
	}
	p := NewOnlineProvider(src, nil, "SID=ok")
	p.rememberTrack("v1", Track{RID: "v1", Title: "VIP曲", VIPTag: "VIP"}, nil)
	trialMode := true
	p.cli = &http.Client{Transport: roundTripFunc(func(*http.Request) (*http.Response, error) {
		body := `{"url":"https://cdn.invalid/full.mp3"}`
		if trialMode {
			body = `{"url":"https://cdn.invalid/trial.mp3","trial":{"start":0,"end":30}}`
		}
		return &http.Response{StatusCode: http.StatusOK, Body: io.NopCloser(strings.NewReader(body)), Header: make(http.Header)}, nil
	})}
	if _, err := p.URL(context.Background(), "v1", ""); err != nil {
		t.Fatalf("URL(trial) 失败: %v", err)
	}
	if st := p.VIPStatus(); st.State != "invalid" {
		t.Fatalf("VIP 曲目仅返回试听时应将 tokenState 标为 invalid，实际 %+v", st)
	}
	trialMode = false
	if _, err := p.URL(context.Background(), "v1", ""); err != nil {
		t.Fatalf("URL(full) 失败: %v", err)
	}
	if st := p.VIPStatus(); st.State != "valid" {
		t.Fatalf("VIP 曲目拿到完整直链后应将 tokenState 标为 valid，实际 %+v", st)
	}

	// 2. steps 中通过 headers 显式传递 {cookie}（如哔哩）应正确识别 usedCookie=true
	stepSrc := OnlineSource{
		En:    "BTEST",
		Name:  "步测",
		Login: &LoginSpec{Keys: []string{"SESSDATA"}},
	}
	stepSrc.Ops.Search = &OpSpec{Tiers: map[string]string{"1": "VIP"}}
	stepSrc.Ops.URL = &OpSpec{
		Steps: []StepSpec{
			{URL: "https://mock.invalid/step1?id={rid}", Save: map[string]string{"cid": "cid"}},
			{URL: "https://mock.invalid/step2?cid={cid}", Headers: map[string]string{"Cookie": "{cookie}; extra=1"}, Pick: "url"},
		},
	}
	ps := NewOnlineProvider(stepSrc, nil, "SESSDATA=s1")
	ps.rememberTrack("b1", Track{RID: "b1", Title: "大会员", VIPTag: "VIP"}, nil)
	ps.cli = &http.Client{Transport: roundTripFunc(func(req *http.Request) (*http.Response, error) {
		body := `{"cid":"99"}`
		if strings.Contains(req.URL.Path, "step2") {
			body = `{"url":"https://cdn.invalid/bili.m4a"}`
		}
		return &http.Response{StatusCode: http.StatusOK, Body: io.NopCloser(strings.NewReader(body)), Header: make(http.Header)}, nil
	})}
	if _, err := ps.URL(context.Background(), "b1", ""); err != nil {
		t.Fatalf("steps URL 失败: %v", err)
	}
	if st := ps.VIPStatus(); st.State != "valid" {
		t.Fatalf("steps 通过 headers 传 {cookie} 播通 VIP 后应标为 valid，实际 %+v", st)
	}
}

func TestCrossSourceUsesSelfWhenLoggedIn(t *testing.T) {
	// cross: true 的音源：未登录时优先跨源；已登录时先走本源并触发被动验证，本源失败再跨源兜底。
	originSrc := OnlineSource{
		En:    "CROSS",
		Name:  "跨源测",
		Cross: true,
		Login: &LoginSpec{Keys: []string{"SID"}},
	}
	originSrc.Ops.Search = &OpSpec{Tiers: map[string]string{"1": "VIP"}}
	originSrc.Ops.URL = &OpSpec{URL: "https://origin.invalid/url?id={rid}", Cookie: true, Pick: "url"}

	altSrc := OnlineSource{En: "ALT", Name: "备源"}
	altSrc.Ops.Search = &OpSpec{
		URL:  "https://alt.invalid/search?q={q}",
		List: "list",
		Map:  map[string]string{"rid": "id", "title": "title", "artist": "artist"},
	}
	altSrc.Ops.URL = &OpSpec{URL: "https://alt.invalid/url?id={rid}", Pick: "url"}

	originFail := false
	origin := NewOnlineProvider(originSrc, nil, "")
	origin.rememberTrack("v1", Track{RID: "v1", Title: "晴天", Artist: "周杰伦", VIPTag: "VIP"}, nil)
	origin.cli = &http.Client{Transport: roundTripFunc(func(req *http.Request) (*http.Response, error) {
		body := `{"url":"https://origin-cdn.invalid/v1.mp3"}`
		if originFail {
			body = `{"url":""}`
		}
		return &http.Response{StatusCode: http.StatusOK, Body: io.NopCloser(strings.NewReader(body)), Header: make(http.Header)}, nil
	})}
	alt := NewOnlineProvider(altSrc, nil, "")
	alt.cli = &http.Client{Transport: roundTripFunc(func(req *http.Request) (*http.Response, error) {
		body := `{"url":"https://alt-cdn.invalid/a1.mp3"}`
		if strings.Contains(req.URL.Path, "search") {
			body = `{"list":[{"id":"a1","title":"晴天","artist":"周杰伦"}]}`
		}
		return &http.Response{StatusCode: http.StatusOK, Body: io.NopCloser(strings.NewReader(body)), Header: make(http.Header)}, nil
	})}

	reg := NewOnlineRegistry()
	reg.Register(origin)
	reg.Register(alt)
	ctx := context.Background()

	// 1. 未登录：cross=true 优先走跨源
	if u, err := reg.URLWithMeta(ctx, "CROSS", "v1", "", "晴天", "周杰伦"); err != nil || !strings.Contains(u, "alt-cdn.invalid") {
		t.Fatalf("未登录时 cross 源应优先跨源，实际 u=%q err=%v", u, err)
	}

	// 2. 已登录：优先走本源并触发被动验证为 valid
	origin.SetCookie("SID=ok")
	if u, err := reg.URLWithMeta(ctx, "CROSS", "v1", "", "晴天", "周杰伦"); err != nil || !strings.Contains(u, "origin-cdn.invalid") {
		t.Fatalf("已登录时 cross 源应优先走本源，实际 u=%q err=%v", u, err)
	}
	if st := origin.VIPStatus(); st.State != "valid" {
		t.Fatalf("已登录走本源播通 VIP 后应标为 valid，实际 %+v", st)
	}

	// 3. 已登录但本源取链失败：仍应跨源兜底
	originFail = true
	if u, err := reg.URLWithMeta(ctx, "CROSS", "v1", "", "晴天", "周杰伦"); err != nil || !strings.Contains(u, "alt-cdn.invalid") {
		t.Fatalf("已登录但本源失败时应跨源兜底，实际 u=%q err=%v", u, err)
	}

	// 4. 已登录但令牌已标为 invalid：应跳过本源直接优先跨源
	originFail = false
	origin.RecordTokenResult(false, "expired")
	if u, err := reg.URLWithMeta(ctx, "CROSS", "v1", "", "晴天", "周杰伦"); err != nil || !strings.Contains(u, "alt-cdn.invalid") {
		t.Fatalf("令牌已失效时 cross 源应直接优先跨源，实际 u=%q err=%v", u, err)
	}

	// 5. 匿名 fallback（未声明 fb.Cookie）返回直链时不应将未测 Cookie 误标为 valid
	fbSrc := OnlineSource{En: "FB", Name: "兜底测", Login: &LoginSpec{Keys: []string{"SID"}}}
	fbSrc.Ops.Search = &OpSpec{Tiers: map[string]string{"1": "VIP"}}
	fbSrc.Ops.URL = &OpSpec{
		URL: "https://fb.invalid/main?id={rid}", Cookie: true, Pick: "url",
		Fallback: []StepSpec{{URL: "https://fb.invalid/anon?id={rid}", Raw: true}},
	}
	fb := NewOnlineProvider(fbSrc, nil, "SID=ok")
	fb.rememberTrack("v1", Track{RID: "v1", Title: "VIP曲", VIPTag: "VIP"}, nil)
	fb.cli = &http.Client{Transport: roundTripFunc(func(req *http.Request) (*http.Response, error) {
		if strings.Contains(req.URL.Path, "main") {
			return &http.Response{StatusCode: http.StatusOK, Body: io.NopCloser(strings.NewReader(`{"url":""}`)), Header: make(http.Header)}, nil
		}
		return &http.Response{StatusCode: http.StatusOK, Body: io.NopCloser(strings.NewReader("https://anon-cdn.invalid/trial.mp3")), Header: make(http.Header)}, nil
	})}
	if u, err := fb.URL(ctx, "v1", ""); err != nil || !strings.Contains(u, "anon-cdn.invalid") {
		t.Fatalf("匿名 fallback 取链失败: u=%q err=%v", u, err)
	}
	if st := fb.VIPStatus(); st.State != "untested" {
		t.Fatalf("匿名 fallback 不应误标 tokenState=valid，实际 %+v", st)
	}
}

func TestTianshuSlimDefaultsAndCodec(t *testing.T) {
	// 1. BoardItem 支持紧凑 "id:name" / "id:name:en" 串与传统对象双格式解析，并按边界安全导出
	var items []BoardItem
	if err := json.Unmarshal([]byte(`["3778678:热歌榜",{"id":"26","name":"热歌"},"lofi:轻音律动:Lo-Fi",{"id":"1","name":"A:B"},{"id":"x:y","name":"含冒号ID"},{"id":"2","name":"流行","en":"Pop: Hits"}]`), &items); err != nil {
		t.Fatalf("BoardItem 双格式解析失败: %v", err)
	}
	if len(items) != 6 ||
		items[0] != (BoardItem{ID: "3778678", Name: "热歌榜"}) ||
		items[1] != (BoardItem{ID: "26", Name: "热歌"}) ||
		items[2] != (BoardItem{ID: "lofi", Name: "轻音律动", En: "Lo-Fi"}) ||
		items[3] != (BoardItem{ID: "1", Name: "A:B"}) ||
		items[4] != (BoardItem{ID: "x:y", Name: "含冒号ID"}) ||
		items[5] != (BoardItem{ID: "2", Name: "流行", En: "Pop: Hits"}) {
		t.Fatalf("BoardItem 解析结果不符: %+v", items)
	}
	marshaled, err := json.Marshal(items)
	if err != nil || string(marshaled) != `["3778678:热歌榜","26:热歌","lofi:轻音律动:Lo-Fi",{"id":"1","name":"A:B"},{"id":"x:y","name":"含冒号ID"},{"id":"2","name":"流行","en":"Pop: Hits"}]` {
		t.Fatalf("BoardItem 序列化不符: got=%s err=%v", marshaled, err)
	}

	// 2. CookieNeed 缺省回退 login.keys[:1]，profile/user 歌单默认透传 Cookie，boards.map 按键继承 search.map
	src := OnlineSource{
		En:    "DEMO",
		Name:  "演示",
		Login: &LoginSpec{URL: "https://example.invalid/", Keys: []string{"SID", "EXTRA"}},
	}
	src.Ops.Search = &OpSpec{
		Map:   map[string]string{"rid": "id", "title": "name", "artist": "ar"},
		State: map[string]string{"cid": "cid"},
	}
	src.Ops.Boards = &BoardSpec{
		Static: []BoardItem{{ID: "1", Name: "热榜"}},
		URL:    "https://example.invalid/board?id={bid}",
		List:   "items",
		Map:    map[string]string{"title": "bname"},
	}
	src.Ops.Profile = &OpSpec{
		URL: "https://example.invalid/profile",
		Map: map[string]string{"uid": "uid", "name": "nick"},
	}
	src.Ops.Playlists = &PlaylistSpec{
		Map:  map[string]string{"id": "id", "name": "name"},
		User: &OpSpec{URL: "https://example.invalid/user/pl", List: "list"},
	}
	p := NewOnlineProvider(src, nil, "SID=abc")
	if !slices.Equal(p.CookieNeed(), []string{"SID"}) || !p.HasCookie() {
		t.Fatalf("CookieNeed 应默认取 keys[:1]，实际 need=%v hasCookie=%v", p.CookieNeed(), p.HasCookie())
	}
	var gotProfileCookie, gotUserPLCookie string
	p.cli = &http.Client{Transport: roundTripFunc(func(req *http.Request) (*http.Response, error) {
		body := `{}`
		switch req.URL.Path {
		case "/profile":
			gotProfileCookie = req.Header.Get("Cookie")
			body = `{"uid":"u1","nick":"测试用户"}`
		case "/user/pl":
			gotUserPLCookie = req.Header.Get("Cookie")
			body = `{"list":[{"id":"p1","name":"我的歌单"}]}`
		case "/board":
			body = `{"items":[{"id":"r1","bname":"晴天","ar":"周杰伦","cid":"c1"}]}`
		}
		return &http.Response{StatusCode: http.StatusOK, Body: io.NopCloser(strings.NewReader(body)), Header: make(http.Header)}, nil
	})}
	if info, err := p.Profile(context.Background()); err != nil || info.UserID != "u1" || gotProfileCookie != "SID=abc" {
		t.Fatalf("Profile 默认透传 Cookie 失败: info=%+v cookie=%q err=%v", info, gotProfileCookie, err)
	}
	if pls, _, err := p.UserPlaylists(context.Background(), 10, 0); err != nil || len(pls) != 1 || gotUserPLCookie != "SID=abc" {
		t.Fatalf("UserPlaylists 默认透传 Cookie 失败: pls=%+v cookie=%q err=%v", pls, gotUserPLCookie, err)
	}
	if tracks, err := p.BoardTracks(context.Background(), 1, 10, 0); err != nil || len(tracks) != 1 || tracks[0].RID != "r1" || tracks[0].Title != "晴天" || tracks[0].Artist != "周杰伦" || p.lookupState("r1")["cid"] != "c1" {
		t.Fatalf("BoardTracks 按键继承 search.map/state 失败: tracks=%+v st=%+v err=%v", tracks, p.lookupState("r1"), err)
	}

	// 3. ExportTianshu 不应对 & 做 HTML 转义（\u0026）
	ts := ExportTianshu(&Config{
		Online: []OnlineSource{{
			En: "DEMO", Name: "演示",
			Ops: struct {
				Search    *OpSpec       `json:"search,omitempty"`
				URL       *OpSpec       `json:"url,omitempty"`
				Lyric     *OpSpec       `json:"lyric,omitempty"`
				Pic       *OpSpec       `json:"pic,omitempty"`
				Profile   *OpSpec       `json:"profile,omitempty"`
				Boards    *BoardSpec    `json:"boards,omitempty"`
				Playlists *PlaylistSpec `json:"playlists,omitempty"`
			}{Search: &OpSpec{URL: "https://example.invalid/s?a=1&b=2"}},
		}},
	})
	dec, err := DecodeCompressedSources(ts)
	if err != nil || strings.Contains(string(dec), `\u0026`) || !strings.Contains(string(dec), "a=1&b=2") {
		t.Fatalf("ExportTianshu 不应将 & 转义为 \\u0026: dec=%s err=%v", dec, err)
	}

	// 4. 格式化 JSON（含换行缩进）压缩往返
	pretty := []byte("{\n\t\"online\": [\n\t\t{\"en\": \"DEMO\", \"ops\": {\"search\": {\"url\": \"https://example.invalid/api/s?a=1&b=2\"}}}\n\t]\n}")
	encPretty, err := EncodeCompressedSources(pretty)
	if err != nil {
		t.Fatalf("EncodeCompressedSources(pretty) 失败: %v", err)
	}
	decPretty, err := DecodeCompressedSources(encPretty)
	if err != nil || string(decPretty) != string(pretty) {
		t.Fatalf("格式化 JSON 往返失败: err=%v got=%q", err, decPretty)
	}
}

func TestSearchPagination(t *testing.T) {
	mkSrc := func(en string) OnlineSource {
		s := OnlineSource{En: en, Name: en}
		s.Ops.Search = &OpSpec{
			URL:  "https://search.example.invalid/" + en + "?limit={limit}&offset={offset}&page={page}&page0={page0}",
			List: "list",
			Map:  map[string]string{"rid": "id", "title": "title"},
		}
		return s
	}
	var gotQueries []string
	var mu sync.Mutex
	mkProv := func(en string, page1Count, page2Count int) *OnlineProvider {
		p := NewOnlineProvider(mkSrc(en), nil, "")
		p.cli = &http.Client{Transport: roundTripFunc(func(req *http.Request) (*http.Response, error) {
			mu.Lock()
			gotQueries = append(gotQueries, en+":"+req.URL.RawQuery)
			mu.Unlock()
			n := page1Count
			if req.URL.Query().Get("page") == "2" {
				n = page2Count
			}
			var items []string
			for i := 0; i < n; i++ {
				items = append(items, fmt.Sprintf(`{"id":"%s-%s-%d","title":"Song %d"}`, en, req.URL.Query().Get("page"), i, i))
			}
			body := `{"list":[` + strings.Join(items, ",") + `]}`
			return &http.Response{StatusCode: http.StatusOK, Body: io.NopCloser(strings.NewReader(body)), Header: make(http.Header)}, nil
		})}
		return p
	}

	reg := NewOnlineRegistry()
	reg.Register(mkProv("A", 30, 5))
	reg.Register(mkProv("B", 15, 15))
	ctx := context.Background()

	// 1. 单源分页：第 1 页满 30 条 hasMore=true，第 2 页仅 5 条 hasMore=false
	tr1, _, _, more1 := reg.SearchDetailedPage(ctx, "A", "test", 30, 0)
	if len(tr1) != 30 || !more1 {
		t.Fatalf("单源第 1 页期望 30 条且 hasMore=true，实际 len=%d hasMore=%v", len(tr1), more1)
	}
	tr2, _, _, more2 := reg.SearchDetailedPage(ctx, "A", "test", 30, 30)
	if len(tr2) != 5 || more2 {
		t.Fatalf("单源第 2 页期望 5 条且 hasMore=false，实际 len=%d hasMore=%v", len(tr2), more2)
	}

	// 2. 聚合分页：offset=30, limit=30 时每源应推进到 page=2, page0=1, offset=15
	gotQueries = nil
	trAll, _, _, moreAll := reg.SearchDetailedPage(ctx, "", "test", 30, 30)
	if len(trAll) != 20 || !moreAll {
		t.Fatalf("聚合第 2 页期望 20 条(A=5+B=15)且 hasMore=true，实际 len=%d hasMore=%v", len(trAll), moreAll)
	}
	for _, q := range gotQueries {
		if !strings.Contains(q, "limit=15&offset=15&page=2&page0=1") {
			t.Fatalf("聚合第 2 页上游分页参数异常: %s", q)
		}
	}

	// 3. 未声明分页变量的旧配置源：第 1 页返回 hasMore=false，第 2 页不发起重复请求
	staticSrc := OnlineSource{En: "OLD", Name: "OLD"}
	staticSrc.Ops.Search = &OpSpec{
		URL:  "https://search.example.invalid/OLD?page=1&limit={limit}",
		List: "list",
		Map:  map[string]string{"rid": "id", "title": "title"},
	}
	var oldHits atomic.Int32
	oldProv := NewOnlineProvider(staticSrc, nil, "")
	oldProv.cli = &http.Client{Transport: roundTripFunc(func(req *http.Request) (*http.Response, error) {
		oldHits.Add(1)
		return &http.Response{StatusCode: http.StatusOK, Body: io.NopCloser(strings.NewReader(`{"list":[{"id":"1","title":"A"}]}`)), Header: make(http.Header)}, nil
	})}
	regOld := NewOnlineRegistry()
	regOld.Register(oldProv)
	if _, _, _, moreOld := regOld.SearchDetailedPage(ctx, "OLD", "test", 1, 0); moreOld {
		t.Fatalf("无分页占位符的旧源不应返回 hasMore=true")
	}
	if trOld2, _, _, _ := regOld.SearchDetailedPage(ctx, "OLD", "test", 1, 1); len(trOld2) != 0 || oldHits.Load() != 1 {
		t.Fatalf("无分页占位符的旧源 offset>0 应直接返回空且不再请求上游，实际 len=%d hits=%d", len(trOld2), oldHits.Load())
	}
}

func TestWBISignSearchAndBoard(t *testing.T) {
	resetWBI := func() {
		wbiCache.mu.Lock()
		wbiCache.key, wbiCache.exp, wbiCache.failUntil = "", time.Time{}, time.Time{}
		wbiCache.mu.Unlock()
	}
	resetWBI()
	t.Cleanup(resetWBI)

	imgKey := "7cd084941338484aae1ad9425b84077c"
	subKey := "4932caff0ff746eab6f01bf08b70ac45"
	if got := wbiMixinKey("https://wbi.example.invalid/"+imgKey+".png", "https://wbi.example.invalid/"+subKey+".png"); got != "ea1db124af3c7062474693fa704f4ff8" {
		t.Fatalf("wbiMixinKey 算法结果不符: got=%q", got)
	}

	src := OnlineSource{En: "BILI", Name: "哔哩", OK: map[string]any{"code": 0}}
	src.Ops.Search = &OpSpec{
		URL:   "https://api.bilibili.com/x/web-interface/search/type?search_type=video&tids=3&page={page}&page_size={limit}",
		Query: map[string]string{"keyword": "{q}"},
		Sign:  &SignSpec{Type: "wbi"},
		List:  "data.result",
		Map:   map[string]string{"rid": "bvid", "title": "title"},
	}
	src.Ops.Boards = &BoardSpec{
		Static: []BoardItem{{ID: "3", Name: "哔哩音乐榜"}},
		URL:    "https://api.bilibili.com/x/web-interface/search/type?search_type=video&order=click&page=1&page_size={limit}",
		Query:  map[string]string{"keyword": "音乐", "tids": "{bid}"},
		Sign:   &SignSpec{Type: "wbi"},
		List:   "data.result",
	}

	var navHits atomic.Int32
	var gotPaths, gotQueries []string
	p := NewOnlineProvider(src, nil, "")
	p.cli = &http.Client{Transport: roundTripFunc(func(req *http.Request) (*http.Response, error) {
		if req.URL.Path == "/x/web-interface/nav" {
			navHits.Add(1)
			body := fmt.Sprintf(`{"code":-101,"data":{"wbi_img":{"img_url":"https://wbi.example.invalid/%s.png","sub_url":"https://wbi.example.invalid/%s.png"}}}`, imgKey, subKey)
			return &http.Response{StatusCode: http.StatusOK, Body: io.NopCloser(strings.NewReader(body)), Header: make(http.Header)}, nil
		}
		gotPaths = append(gotPaths, req.URL.Path)
		gotQueries = append(gotQueries, req.URL.RawQuery)
		return &http.Response{StatusCode: http.StatusOK, Body: io.NopCloser(strings.NewReader(`{"code":0,"data":{"result":[{"bvid":"BV1xx","title":"晴天"}]}}`)), Header: make(http.Header)}, nil
	})}

	ctx := context.Background()
	if trs, err := p.SearchPage(ctx, "周杰伦!(测试)", 30, 0); err != nil || len(trs) != 1 || trs[0].RID != "BV1xx" {
		t.Fatalf("WBI 搜索失败: trs=%+v err=%v", trs, err)
	}
	if trs, err := p.BoardTracks(ctx, 3, 30, 0); err != nil || len(trs) != 1 || trs[0].RID != "BV1xx" {
		t.Fatalf("WBI 榜单失败: trs=%+v err=%v", trs, err)
	}
	if navHits.Load() != 1 {
		t.Fatalf("WBI 密钥应命中缓存仅请求 1 次 nav，实际 %d 次", navHits.Load())
	}
	if len(gotPaths) != 2 || gotPaths[0] != "/x/web-interface/wbi/search/type" || gotPaths[1] != "/x/web-interface/wbi/search/type" {
		t.Fatalf("WBI 签名应自动升级路径至 /wbi/search/type，实际 %v", gotPaths)
	}
	for i, rawQ := range gotQueries {
		if !strings.Contains(rawQ, "wts=") || !strings.Contains(rawQ, "&w_rid=") {
			t.Fatalf("第 %d 次请求缺少 wts/w_rid: %s", i, rawQ)
		}
		if i == 0 && (strings.Contains(rawQ, "!") || strings.Contains(rawQ, "(") || strings.Contains(rawQ, ")")) {
			t.Fatalf("WBI 应过滤参数值中的 !'()* 字符，实际 %s", rawQ)
		}
	}
}

func TestMergeByIDCaseInsensitive(t *testing.T) {
	base := []OnlineSource{
		{En: "kuwo", Name: "酷我"},
		{En: "qq", Name: "QQ"},
	}
	overlay := []OnlineSource{
		{En: "KuWo", Name: "酷我覆盖"},
	}
	merged := mergeByID(base, overlay)
	if len(merged) != 2 {
		t.Fatalf("expected 2 merged sources without duplicate, got %d: %+v", len(merged), merged)
	}
	if merged[0].Name != "酷我覆盖" || merged[1].En != "qq" {
		t.Fatalf("unexpected merge order/result: %+v", merged)
	}

	// 占位符 {en, disabled:true} 应保留 disabled 状态并复原完整定义
	radBase := []RadioSource{
		{En: "PICK", Name: "精选", Base: "https://example.invalid/"},
		{En: "SOMA", Name: "索玛"},
	}
	radStub := []RadioSource{{En: "PICK", Disabled: true}}
	radMerged := mergeByID(radBase, radStub)
	if len(radMerged) != 2 || !radMerged[0].Disabled || radMerged[0].Base != "https://example.invalid/" {
		t.Fatalf("占位符应保留 disabled 且不丢失原配置，实际 %+v", radMerged)
	}

	// 通配符 {"en":"*","disabled":true} 应非破坏性禁用所有其余内置源，同时保留显式声明的新源
	wildMerged := mergeByID(base, []OnlineSource{{En: "*", Disabled: true}, {En: "NTES", Name: "网易"}})
	if len(wildMerged) != 3 || wildMerged[0].ID() != "NTES" || wildMerged[0].Disabled || !wildMerged[1].Disabled || !wildMerged[2].Disabled {
		t.Fatalf("通配符禁用结果异常: %+v", wildMerged)
	}

	// FirstChangedSource 应返回首个新增/修改的源，未变化时回退到 focusHint
	before := &Config{Online: base}
	afterAdd := &Config{Online: append(append([]OnlineSource(nil), base...), OnlineSource{En: "NTES", Name: "网易"})}
	if got := FirstChangedSource(before, afterAdd); got != "online:NTES" {
		t.Fatalf("新增源焦点不符: got=%q", got)
	}
	same := &Config{Online: base, focusHint: "online:qq"}
	if got := FirstChangedSource(before, same); got != "online:qq" {
		t.Fatalf("重复粘贴回退焦点不符: got=%q", got)
	}
}

func TestLibraryDefaultEnabled(t *testing.T) {
	emptyCfg, err := Parse([]byte(`{}`))
	if err != nil || emptyCfg.LibraryDisabled() {
		t.Fatalf("空配置 {} 应默认启用本地曲库: err=%v disabled=%v", err, emptyCfg.LibraryDisabled())
	}
	rows := InspectFlat(emptyCfg, "zh")
	if len(rows) != 1 || rows[0].ID != "library" || !rows[0].On {
		t.Fatalf("省略 library 字段时 InspectFlat 应显示曲库为开启，实际 %+v", rows)
	}

	omitCfg, err := Parse([]byte(`{"online":[{"en":"A","name":"甲"}]}`))
	if err != nil || omitCfg.LibraryDisabled() {
		t.Fatalf("省略 library 字段的配置应默认启用本地曲库: err=%v disabled=%v", err, omitCfg.LibraryDisabled())
	}
	applyMove(omitCfg, "library:down")
	if !slices.Equal(omitCfg.TabOrder(), []string{"online", "library"}) || omitCfg.LibraryDisabled() {
		t.Fatalf("缺省 library 下移应生效并保持开启，实际 order=%v disabled=%v", omitCfg.TabOrder(), omitCfg.LibraryDisabled())
	}
	applyMove(omitCfg, "library:up")
	if !slices.Equal(omitCfg.TabOrder(), []string{"library", "online"}) {
		t.Fatalf("library 上移应回到首位，实际 order=%v", omitCfg.TabOrder())
	}
	toggleCfg, err := Parse([]byte(`{"online":[{"en":"TEST","name":"测试"}]}`))
	if err != nil {
		t.Fatalf("解析缺省 library 配置失败: %v", err)
	}
	applyToggle(toggleCfg, "library")
	if !toggleCfg.LibraryDisabled() || !slices.Equal(toggleCfg.TabOrder(), []string{"library", "online"}) {
		t.Fatalf("对缺省 library 执行 toggle 应原地禁用曲库而不瞬移至末尾，实际 order=%v disabled=%v", toggleCfg.TabOrder(), toggleCfg.LibraryDisabled())
	}
	applyToggle(toggleCfg, "library")
	if toggleCfg.LibraryDisabled() {
		t.Fatalf("再次执行 toggle 应重新开启曲库")
	}
	applyDel(omitCfg, "library")
	if !omitCfg.LibraryDisabled() || !slices.Equal(omitCfg.TabOrder(), []string{"library", "online"}) {
		t.Fatalf("执行 del library 应原地禁用曲库而不瞬移至末尾，实际 order=%v disabled=%v", omitCfg.TabOrder(), omitCfg.LibraryDisabled())
	}

	falseCfg, err := Parse([]byte(`{"library":false}`))
	if err != nil || !falseCfg.LibraryDisabled() {
		t.Fatalf("显式 library:false 应禁用本地曲库: err=%v disabled=%v", err, falseCfg.LibraryDisabled())
	}
}

func TestMatchCDNHostsAndProbeHeaders(t *testing.T) {
	reg := NewOnlineRegistry()
	// 1. 单主机（仅用于 play 头匹配）不应触发 CDN 换节点探测
	reg.Register(NewOnlineProvider(OnlineSource{
		En:    "CCMX",
		Name:  "混音",
		Hosts: []string{"ccmixter.invalid"},
		Play:  map[string]string{"Referer": "https://ccmixter.invalid/"},
	}, nil, ""))
	if got := reg.matchCDNHosts("https://ccmixter.invalid/content/a.mp3"); len(got) != 0 {
		t.Fatalf("单主机 hosts 不应命中备用 CDN 切换，实际 %v", got)
	}
	if got := reg.matchCDNHosts("https://other.invalid/download/a.mp3"); len(got) != 0 {
		t.Fatalf("两段域名不应误匹配同 TLD 其他站点，实际 %v", got)
	}

	// 2. 两段域名在多主机列表下仅精确匹配自身及子域，不误匹配同 TLD 其他域名
	reg.Register(NewOnlineProvider(OnlineSource{
		En:    "DUAL",
		Name:  "双节点",
		Hosts: []string{"ccmixter.invalid", "cdn.ccmixter.invalid"},
	}, nil, ""))
	if got := reg.matchCDNHosts("https://other.invalid/a.mp3"); len(got) != 0 {
		t.Fatalf("两段域名多节点配置不应误匹配同 TLD 其他站点，实际 %v", got)
	}
	if got := reg.matchCDNHosts("https://media.ccmixter.invalid/a.mp3"); len(got) != 2 {
		t.Fatalf("子域名应命中两段域名多节点配置，实际 %v", got)
	}

	// 3. 三段以上 CDN 主机应匹配同后缀兄弟节点
	reg.Register(NewOnlineProvider(OnlineSource{
		En:    "NTES",
		Name:  "网易",
		Hosts: []string{"m701.music.example.invalid", "m801.music.example.invalid"},
	}, nil, ""))
	if got := reg.matchCDNHosts("https://m901.music.example.invalid/song.mp3"); len(got) != 2 {
		t.Fatalf("三段以上 CDN 域名应匹配兄弟节点，实际 %v", got)
	}

	// 4. probeAudioURL 应透传防盗链播放头
	origClient := probeHTTPClient
	var gotReferer, gotUA, gotRange string
	probeHTTPClient = &http.Client{Transport: roundTripFunc(func(req *http.Request) (*http.Response, error) {
		gotReferer = req.Header.Get("Referer")
		gotUA = req.Header.Get("User-Agent")
		gotRange = req.Header.Get("Range")
		return &http.Response{StatusCode: http.StatusPartialContent, Body: io.NopCloser(strings.NewReader("x")), Header: make(http.Header)}, nil
	})}
	defer func() { probeHTTPClient = origClient }()

	ok := probeAudioURL(context.Background(), "https://m701.music.example.invalid/song.mp3", map[string]string{
		"Referer":    "https://music.example.invalid/",
		"User-Agent": "CustomUA/1.0",
	})
	if !ok || gotReferer != "https://music.example.invalid/" || gotUA != "CustomUA/1.0" || gotRange != "bytes=0-0" {
		t.Fatalf("probeAudioURL 透传播放头异常: ok=%v referer=%q ua=%q range=%q", ok, gotReferer, gotUA, gotRange)
	}
}

func TestExportTianshuBuiltinFoldRoundTrip(t *testing.T) {
	if len(BuiltinSourcesJSON) == 0 {
		t.Skip("当前使用 -tags no_sources 构建，内置音源为空")
	}
	ctx, dir := context.Background(), t.TempDir()
	// 1. 默认配置折叠为极短天书并无损还原
	defTS := ExportTianshu(defaultBuiltinConfig())
	if len([]rune(defTS)) > 40 {
		t.Fatalf("默认配置天书过长: %d 字", len([]rune(defTS)))
	}
	if _, cfg, err := FetchFromInput(ctx, dir, defTS); err != nil || !EqualsBuiltin(cfg) {
		t.Fatalf("默认天书还原失败: err=%v equal=%v", err, EqualsBuiltin(cfg))
	}
	// 2. 禁用/重排/删除内置源 + 删除整类页签 + 调整顶层顺序 + 新增自定义源往返一致
	cfg := defaultBuiltinConfig()
	cfg.Radio[1].Disabled = true
	cfg.Radio = []RadioSource{cfg.Radio[2], cfg.Radio[1]} // 删 PICK，换序 LIVE/SOMA
	cfg.Podcast = nil                                     // 删除整类播客
	cfg.Online = append(cfg.Online, OnlineSource{En: "MY1", Name: "自建"})
	cfg.tabOrder = []string{"radio", "online", "library"}
	ts := ExportTianshu(cfg)
	if len([]rune(ts)) > 200 {
		t.Fatalf("折叠后天书仍过长: %d 字", len([]rune(ts)))
	}
	_, got, err := FetchFromInput(ctx, dir, ts)
	if err != nil {
		t.Fatalf("折叠天书导入失败: %v", err)
	}
	wantJSON, _ := marshalConfig(cfg, false)
	gotJSON, _ := marshalConfig(got, false)
	if string(gotJSON) != string(wantJSON) {
		t.Fatalf("折叠天书往返不一致:\ngot =%s\nwant=%s", gotJSON, wantJSON)
	}
	// 3. 全部内置子源均被修改且调换顺序（无普通 stub）仍应保持重排顺序
	cfg3 := defaultBuiltinConfig()
	cfg3.Podcast[0].Name += "改"
	cfg3.Podcast[1].Name += "改"
	cfg3.Podcast = []PodcastSource{cfg3.Podcast[1], cfg3.Podcast[0]}
	_, got3, err := FetchFromInput(ctx, dir, ExportTianshu(cfg3))
	if err != nil || len(got3.Podcast) != 2 || got3.Podcast[0].ID() != cfg3.Podcast[0].ID() {
		t.Fatalf("全改重排往返顺序丢失: err=%v got=%+v", err, got3)
	}
}

func TestOnlineSourceIsStubAndDashRoundTrip(t *testing.T) {
	// 1. Solo / Cross / Loose / OK 覆盖项不得被误判为 stub
	if !(OnlineSource{En: "NTES"}).isStub() || !(OnlineSource{En: "NTES", Name: "NTES", Disabled: true}).isStub() {
		t.Fatalf("纯占位或仅禁用项应判定为 stub")
	}
	for _, tc := range []struct {
		name string
		src  OnlineSource
	}{
		{"solo", OnlineSource{En: "NTES", Solo: true}},
		{"cross", OnlineSource{En: "NTES", Cross: true}},
		{"loose", OnlineSource{En: "NTES", Loose: true}},
		{"ok", OnlineSource{En: "NTES", OK: map[string]any{"code": float64(200)}}},
	} {
		if tc.src.isStub() {
			t.Fatalf("%s 增量覆盖不应被判为 stub", tc.name)
		}
	}

	base := []OnlineSource{{En: "NTES", Name: "网易", Hosts: []string{"a.invalid"}}}
	merged := mergeByID(base, []OnlineSource{{En: "NTES", Solo: true, Cross: true, Loose: true, OK: map[string]any{"code": float64(0)}}})
	if len(merged) != 1 || !merged[0].Solo || !merged[0].Cross || !merged[0].Loose || len(merged[0].OK) == 0 {
		t.Fatalf("覆盖 Solo/Cross/Loose/OK 不应被 stub 逻辑静默丢弃: %+v", merged)
	}

	// 2. 含 {"en":"-"} 且无 import 的配置经 ExportTianshu -> FetchFromInput 二次往返不得出现重复 "-"
	if len(BuiltinSourcesJSON) == 0 {
		t.Skip("当前使用 -tags no_sources 构建，内置音源为空")
	}
	ctx, dir := context.Background(), t.TempDir()
	raw := []byte(`{"online":[{"en":"NTES","name":"网易改"},{"en":"-"}]}`)
	cfg, err := Parse(raw)
	if err != nil {
		t.Fatalf("Parse 含 - 配置失败: %v", err)
	}
	ts1 := ExportTianshu(cfg)
	_, got1, err := FetchFromInput(ctx, dir, ts1)
	if err != nil {
		t.Fatalf("含 {\"en\":\"-\"} 无 import 首次往返失败: %v", err)
	}
	ts2 := ExportTianshu(got1)
	if _, got2, err := FetchFromInput(ctx, dir, ts2); err != nil || len(got2.Online) != 1 || got2.Online[0].ID() != "NTES" {
		t.Fatalf("含 {\"en\":\"-\"} 二次往返异常: err=%v got=%+v", err, got2)
	}
}

func TestURLWithHintSkipsUnusedSearchState(t *testing.T) {
	// 1. ops.url 未引用 search.state（如 TXQQ 的 sid 仅用于歌单导出），不应触发多余搜索
	unusedSrc := OnlineSource{En: "TXMOCK", Name: "腾讯测"}
	unusedSrc.Ops.Search = &OpSpec{
		URL:   "https://tx.invalid/search?w={q}",
		List:  "list",
		Map:   map[string]string{"rid": "mid", "title": "name"},
		State: map[string]string{"sid": "songid"},
	}
	unusedSrc.Ops.URL = &OpSpec{
		URL:  "https://tx.invalid/url?mid={rid}",
		Pick: "url",
	}
	var unusedSearchHits atomic.Int32
	pUnused := NewOnlineProvider(unusedSrc, nil, "")
	pUnused.cli = &http.Client{Transport: roundTripFunc(func(req *http.Request) (*http.Response, error) {
		if strings.Contains(req.URL.Path, "search") {
			unusedSearchHits.Add(1)
			return &http.Response{StatusCode: http.StatusOK, Body: io.NopCloser(strings.NewReader(`{"list":[{"mid":"m1","name":"晴天","songid":"100"}]}`)), Header: make(http.Header)}, nil
		}
		return &http.Response{StatusCode: http.StatusOK, Body: io.NopCloser(strings.NewReader(`{"url":"https://cdn.invalid/m1.mp3"}`)), Header: make(http.Header)}, nil
	})}
	if u, err := pUnused.URLWithHint(context.Background(), "m1", "", "晴天", "周杰伦"); err != nil || u != "https://cdn.invalid/m1.mp3" {
		t.Fatalf("URLWithHint(unused state) 失败: u=%q err=%v", u, err)
	}
	if unusedSearchHits.Load() != 0 {
		t.Fatalf("ops.url 未引用 search.state 时不应触发预搜索，实际搜索 %d 次", unusedSearchHits.Load())
	}

	// 2. ops.url 引用了 search.state（如 KUGO/MIGU 的 cid），缺失时仍应触发搜索恢复
	usedSrc := OnlineSource{En: "MGMOCK", Name: "咪咕测"}
	usedSrc.Ops.Search = &OpSpec{
		URL:   "https://mg.invalid/search?w={q}",
		List:  "list",
		Map:   map[string]string{"rid": "id", "title": "name"},
		State: map[string]string{"cid": "contentId"},
	}
	usedSrc.Ops.URL = &OpSpec{
		URL:  "https://mg.invalid/url?cid={cid}",
		Pick: "url",
	}
	var usedSearchHits atomic.Int32
	pUsed := NewOnlineProvider(usedSrc, nil, "")
	pUsed.cli = &http.Client{Transport: roundTripFunc(func(req *http.Request) (*http.Response, error) {
		if strings.Contains(req.URL.Path, "search") {
			usedSearchHits.Add(1)
			return &http.Response{StatusCode: http.StatusOK, Body: io.NopCloser(strings.NewReader(`{"list":[{"id":"r1","name":"晴天","contentId":"c99"}]}`)), Header: make(http.Header)}, nil
		}
		if req.URL.Query().Get("cid") != "c99" {
			return &http.Response{StatusCode: http.StatusOK, Body: io.NopCloser(strings.NewReader(`{"url":""}`)), Header: make(http.Header)}, nil
		}
		return &http.Response{StatusCode: http.StatusOK, Body: io.NopCloser(strings.NewReader(`{"url":"https://cdn.invalid/c99.mp3"}`)), Header: make(http.Header)}, nil
	})}
	if u, err := pUsed.URLWithHint(context.Background(), "r1", "", "晴天", "周杰伦"); err != nil || u != "https://cdn.invalid/c99.mp3" {
		t.Fatalf("URLWithHint(used state) 失败: u=%q err=%v", u, err)
	}
	if usedSearchHits.Load() != 1 {
		t.Fatalf("ops.url 引用 search.state 且缺失时应触发 1 次搜索恢复，实际 %d 次", usedSearchHits.Load())
	}

	// 3. ops.url 通过裸 Pick 引用 search.state 变量时也应识别为需要状态
	pickSrc := OnlineSource{En: "PKMOCK", Name: "直链测"}
	pickSrc.Ops.Search = &OpSpec{
		URL:   "https://pk.invalid/search?w={q}",
		List:  "list",
		Map:   map[string]string{"rid": "id", "title": "name"},
		State: map[string]string{"direct": "url"},
	}
	pickSrc.Ops.URL = &OpSpec{Pick: "direct|https"}
	if !NewOnlineProvider(pickSrc, nil, "").urlNeedsState {
		t.Fatalf("ops.url 裸 Pick 引用 search.state 变量时应判定 urlNeedsState=true")
	}
}

func TestCrossFallbackConcurrentRaceAndMatchURL(t *testing.T) {
	originSrc := OnlineSource{En: "ORIG", Name: "原源"}
	originSrc.Ops.URL = &OpSpec{URL: "https://orig.invalid/url?id={rid}", Pick: "url"}
	origin := NewOnlineProvider(originSrc, nil, "")
	origin.cli = &http.Client{Transport: roundTripFunc(func(*http.Request) (*http.Response, error) {
		return &http.Response{StatusCode: http.StatusOK, Body: io.NopCloser(strings.NewReader(`{"url":""}`)), Header: make(http.Header)}, nil
	})}

	slowSrc := OnlineSource{En: "SLOW", Name: "慢源"}
	slowSrc.Ops.Search = &OpSpec{
		URL:  "https://slow.invalid/search?q={q}",
		List: "list",
		Map:  map[string]string{"rid": "id", "title": "title"},
	}
	slowSrc.Ops.URL = &OpSpec{URL: "https://slow.invalid/url?id={rid}", Pick: "url"}
	slow := NewOnlineProvider(slowSrc, nil, "")
	slow.cli = &http.Client{Transport: roundTripFunc(func(req *http.Request) (*http.Response, error) {
		select {
		case <-time.After(2 * time.Second):
			return &http.Response{StatusCode: http.StatusOK, Body: io.NopCloser(strings.NewReader(`{"list":[]}`)), Header: make(http.Header)}, nil
		case <-req.Context().Done():
			return nil, req.Context().Err()
		}
	})}

	fastSrc := OnlineSource{En: "FAST", Name: "快源"}
	fastSrc.Ops.Search = &OpSpec{
		URL:  "https://fast.invalid/search?q={q}",
		List: "list",
		Map:  map[string]string{"rid": "id", "title": "title", "artist": "artist"},
	}
	fastSrc.Ops.URL = &OpSpec{URL: "https://fast.invalid/url?id={rid}", Pick: "url"}
	var fastSearchHits atomic.Int32
	fast := NewOnlineProvider(fastSrc, nil, "")
	fast.cli = &http.Client{Transport: roundTripFunc(func(req *http.Request) (*http.Response, error) {
		if strings.Contains(req.URL.Path, "search") {
			fastSearchHits.Add(1)
			return &http.Response{StatusCode: http.StatusOK, Body: io.NopCloser(strings.NewReader(`{"list":[{"id":"f1","title":"晴天","artist":"周杰伦"}]}`)), Header: make(http.Header)}, nil
		}
		return &http.Response{StatusCode: http.StatusOK, Body: io.NopCloser(strings.NewReader(`{"url":"https://fast-cdn.invalid/f1.mp3"}`)), Header: make(http.Header)}, nil
	})}

	soloSrc := OnlineSource{En: "SOLO", Name: "独源", Solo: true}
	soloSrc.Ops.Search = &OpSpec{URL: "https://solo.invalid/search?q={q}", List: "list", Map: map[string]string{"rid": "id", "title": "title"}}
	soloSrc.Ops.URL = &OpSpec{URL: "https://solo.invalid/url?id={rid}", Pick: "url"}
	var soloHits atomic.Int32
	solo := NewOnlineProvider(soloSrc, nil, "")
	solo.cli = &http.Client{Transport: roundTripFunc(func(*http.Request) (*http.Response, error) {
		soloHits.Add(1)
		return &http.Response{StatusCode: http.StatusOK, Body: io.NopCloser(strings.NewReader(`{"list":[]}`)), Header: make(http.Header)}, nil
	})}

	reg := NewOnlineRegistry()
	reg.Register(slow) // 排在前面，若串行会阻塞 2 秒
	reg.Register(solo)
	reg.Register(origin)
	reg.Register(fast)

	start := time.Now()
	u, err := reg.URLWithMeta(context.Background(), "ORIG", "r1", "", "晴天", "周杰伦")
	elapsed := time.Since(start)
	if err != nil || u != "https://fast-cdn.invalid/f1.mp3" {
		t.Fatalf("跨源并发兜底失败: u=%q err=%v", u, err)
	}
	if elapsed > 500*time.Millisecond {
		t.Fatalf("快源应并发胜出而不被前置慢源阻塞，实际耗时 %v", elapsed)
	}
	if fastSearchHits.Load() != 1 {
		t.Fatalf("MatchURL 首轮命中后不应再发起纯歌名二次搜索，实际搜索 %d 次", fastSearchHits.Load())
	}
	if soloHits.Load() != 0 {
		t.Fatalf("跨源兜底不应触发 Solo 源，实际请求 %d 次", soloHits.Load())
	}

	// MatchURL 首轮（歌手+歌名）命中的曲目不可播时，仍应回退纯歌名搜索召回可播曲目
	var fbSearches atomic.Int32
	fbProv := NewOnlineProvider(fastSrc, nil, "")
	fbProv.cli = &http.Client{Transport: roundTripFunc(func(req *http.Request) (*http.Response, error) {
		if strings.Contains(req.URL.Path, "search") {
			fbSearches.Add(1)
			if strings.Contains(req.URL.Query().Get("q"), "周杰伦") {
				return &http.Response{StatusCode: http.StatusOK, Body: io.NopCloser(strings.NewReader(`{"list":[{"id":"bad1","title":"晴天","artist":"周杰伦"}]}`)), Header: make(http.Header)}, nil
			}
			return &http.Response{StatusCode: http.StatusOK, Body: io.NopCloser(strings.NewReader(`{"list":[{"id":"good2","title":"晴天","artist":"周杰伦"}]}`)), Header: make(http.Header)}, nil
		}
		if req.URL.Query().Get("id") == "good2" {
			return &http.Response{StatusCode: http.StatusOK, Body: io.NopCloser(strings.NewReader(`{"url":"https://fast-cdn.invalid/good2.mp3"}`)), Header: make(http.Header)}, nil
		}
		return &http.Response{StatusCode: http.StatusOK, Body: io.NopCloser(strings.NewReader(`{"url":""}`)), Header: make(http.Header)}, nil
	})}
	if u2, err := fbProv.MatchURL(context.Background(), "晴天", "周杰伦"); err != nil || u2 != "https://fast-cdn.invalid/good2.mp3" || fbSearches.Load() != 2 {
		t.Fatalf("MatchURL 首轮无有效链时应回退纯歌名搜索: u=%q err=%v searches=%d", u2, err, fbSearches.Load())
	}
}
