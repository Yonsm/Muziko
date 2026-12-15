# 插件与扩展指南

> 本文说明 Muziko 的四层扩展方式：声明式音源配置、进程外 HTTP 扩展（`sign` / `remote`）、编译期 HTTP 路由插件（`registerRoutePlugin`）以及编译期模块裁剪（`-tags`）。`sources.json` 完整语法见 [音源配置](./SOURCE.md)。  
> 配套文档：[产品定位](./PRODUCT.md) · [系统架构](./ARCHITECT.md) · [数据规范](./CONTRACT.md) · [设计规范](./DESIGN.md) · [音源配置](./SOURCE.md) · [安全说明](./SECURITY.md)

## 一、四层扩展方式

Muziko 主干代码里不写死任何具体音乐/电台/播客平台，按改动成本从低到高分四层扩展：

| 层次 | 机制 | 需要重编译 | 适用场景 |
| --- | --- | :---: | --- |
| **1. 声明式音源** | `sources.json` + 通用执行引擎（`server/source/`） | 否 | 增删在线音乐、播客、电台源，配置多步取链、音质回退与扫码登录 |
| **2. 进程外 HTTP 扩展** | 外部签名钩子 `sign` / 远程音源适配器 `remote` | 否 | 对接需要私有加密、反爬签名或非标协议的上游服务 |
| **3. HTTP 路由插件** | `server/api/` 单文件 `registerRoutePlugin` + `!no_<name>` | 是 | 给第三方硬件或协议挂独立 HTTP 端点（内置 `api/r1.go`、`api/mcp.go`，运行期用 `-r1` / `-mcp` 按需开启） |
| **4. 编译期模块裁剪** | Go `-tags` 反向标签（`no_sources` / `no_store` / `no_svr` / `no_web` / `no_r1` / `no_mcp` / `no_tls`） | 是 | 按 CLI、Daemon、原生 App FFI、老旧设备或极简服务按需减体积 |

## 二、声明式音源扩展（`sources.json`）

绝大多数在线音乐、播客和电台接入都不用写 Go 代码，改一份 `sources.json` 就行：

- **热重载**：在任意端「曲库」或「我的」搜索框粘贴 `http(s)://` 配置地址、JSON 或裸 Base16384 天书，本地搜索零结果时自动校验落盘并生效；多令牌模式仅主权限（第 1 个令牌）可改。
- **组合继承与排位**：顶层和子源级均支持 `include` / `import` 复用 `"builtin"`、本地或远程分片；页签顺序直接由顶层 JSON 键顺序决定，节点级 `"disabled": true` 可无损停用单个源或子能力。
- **详细语法**：见 [音源配置](./SOURCE.md)；第三方配置的信任边界见 [安全说明](./SECURITY.md#1-动态音源配置muziko-src--sourcesjson信任边界)。

## 三、进程外 HTTP 扩展协议

遇到私有加密或动态签名、光靠 `sources.json` 表达式搞不定时，可以把签名或适配逻辑放到独立进程，通过下面两套 HTTP 协议接入，主程序依然保持干净。

### 3.1 外部签名服务（`sign`）

在 `online[]` 单源里配上 `"sign": "http://localhost:9000/sign"` 后，每次发上游请求前引擎会先向该地址 `POST`（超时 5 秒，**刻意放行本机回环**方便接本地签名进程）：

1. 上游请求带请求体且未设 `X-SS-STUB` 时，自动算请求体大写 MD5 写入 `X-SS-STUB`；
2. `POST` 提交 JSON：`url`、`method`、`body`、`headers`（含已注入的平台凭据）与 `ts_ms`（毫秒时间戳）；
3. 签名服务需返回 HTTP 2xx 与 JSON（上限 1 MB）：

```json
{
  "ok": true,
  "error": "",
  "url": "https://api.your-host.invalid/signed",
  "query": { "sig": "abc" },
  "body": "{\"signed\":true}",
  "headers": { "X-Sign": "xyz" }
}
```

- **回写规则**：`url` 非空时覆盖请求地址并更新 `req.Host`；`query` 非空时合并覆盖查询参数；`body` 字段只要存在（哪怕是 `""`）就覆盖请求体；`headers` 逐项覆盖（`Host` 头同步更新 `req.Host`）。
- **失败策略**：HTTP `>= 400`、超时、解析失败或 `ok != true` 直接阻断该次上游请求，不降级明文发包。
- **安全提醒**：请求里的 `headers` 带了平台会员 Cookie，而且签名响应能改写最终请求目标，只对接本机或你自己维护的签名服务（详见 [安全说明](./SECURITY.md)）。

### 3.2 远程音源适配器（`remote`）

在 `online[]` 单源里配上 `"remote": "https://adapter.your-host.invalid"` 后，该源的搜索与取链跳过 `ops.search` / `ops.url`，直接按约定调远程服务（走安全代理校验，拦本机回环与云元数据，超时 10 秒，响应上限 4 MB，继承顶层和单源 `headers`）：

- **搜索**：`GET <remote>/search?q=<关键词>&limit=<1-30>&source=<en>`
  - 返回 `{"list": [Track...]}` 或直接返回 `[Track...]`；
  - 每条 `Track` 支持 `title`、`artist`、`album`、`duration`、`rid`、`pic`、`vipTag`；引擎自动把 `source` 回填为当前音源 `en` 并缓存元数据供取链用。
- **取链**：`GET <remote>/url?source=<en>&rid=<rid>&quality=<quality>&title=<title>&artist=<artist>`（`quality`/`title`/`artist` 非空时附加）
  - 返回 `{"url": "https://..."}`（须为合法 `http://` 或 `https://` 地址）。

## 四、HTTP 路由插件（`registerRoutePlugin`）

给第三方硬件或外部协议加独立 HTTP 端点（例如内置的 [R1](https://github.com/shj4588/Phicomm_R1_XiaoZhi_Client) 音箱插件 `server/api/r1.go`、MCP 协议插件 `server/api/mcp.go`），在 `server/api/` 下放一个自注册文件即可，不用改核心路由表：

1. 文件顶部写 `//go:build !no_<name>`，默认编入且支持 `-tags no_<name>` 剔除；
2. 在 `init()` 中调用 `registerRoutePlugin("<name>", func(s *Handler) { ... })` 向 `s.mux` 注册路由；
3. 运行期按启动开关（如 `-r1` / `-mcp`）启用；`api.RoutePluginNames()` 返回已编入的插件名单，启用后的插件接口分组会随 `/rpc/health` 的 `plugins` 字段下发到设置页展示。

```go
//go:build !no_myext

package api

import "net/http"

func init() {
	registerRoutePlugin("myext", func(s *Handler) {
		s.mux.HandleFunc("GET /myext/ping", func(w http.ResponseWriter, r *http.Request) {
			writeJSON(w, http.StatusOK, map[string]any{"ok": true})
		})
	})
}
```

## 五、编译期模块裁剪（`-tags`）

默认编入内置 `sources.json` 和全部核心模块，7 个正交反向标签可按需组合：

| 构建标签 | 剔除内容 | 说明 |
| --- | --- | --- |
| `no_sources` | 内置 `sources.json` | 编出无内置源版本，运行期仍可通过 `<dataDir>/muziko.src` 或热重载加载音源 |
| `no_store` | 进程内 `server/store` | 服务端不需要内嵌客户端本地存储，CLI 与 Android Daemon 默认启用 |
| `no_svr` | HTTP 服务层（含 `web`、`r1`、`mcp`） | 只留业务内核与 FFI/JNI 接口，四端原生播放器默认启用 |
| `no_web` | 内嵌 Web PWA（`server/web`） | 只要纯 API / 媒体服务时使用 |
| `no_r1` | R1 兼容路由插件（`server/api/r1.go`） | 不需要 `/index.json`、`/online.json`、`/r/ping` 时剔除 |
| `no_mcp` | MCP 协议服务插件（`server/api/mcp.go`） | 不需要 MCP 协议服务时剔除 |
| `no_tls` | 上游 HTTPS 证书严格校验 | 用于根证书过期的老旧 32 位 Android TV 或可控内网自签证书环境 |

常用组合：

```sh
# 无内置音源、无 R1/MCP 的独立 CLI 服务
(cd server && go generate ./web && go build -tags "no_store,no_sources,no_r1,no_mcp" -o muziko ./cmd/muziko)

# 纯 API 服务端（不含内嵌 Web、R1、MCP）
(cd server && go build -tags "no_store,no_web,no_r1,no_mcp" -o muziko ./cmd/muziko)
```

- **宿主集成边界**：外部 Go 工程引 `server` 模块的 `OpenService` / `New` / `Start` / `Stop`；原生客户端通过 `server/cmd/muziko-capi`（`-tags no_svr`）直调进程内内核，或通过 `/rpc/{op}` 远程复用同一套契约（见 [系统架构](./ARCHITECT.md) 与 [数据规范](./CONTRACT.md)）。
