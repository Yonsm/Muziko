# 插件与扩展指南

> 本文概述 Muziko 的四层插件与扩展机制，重点说明进程外 HTTP 扩展协议（`sign` / `remote`）、编译期 HTTP 路由插件（`registerRoutePlugin`）以及模块裁剪组合。声明式 `sources.json` 的完整字段与模板规范见 [音源配置](./SOURCE.md)。  
> 配套文档：[产品定位](./PRODUCT.md) · [系统架构](./ARCHITECT.md) · [数据规范](./CONTRACT.md) · [设计规范](./DESIGN.md) · [音源配置](./SOURCE.md) · [安全说明](./SECURITY.md)

## 一、扩展体系总览

Muziko 主干代码不包含任何具体音乐/电台/播客平台的硬编码分支，而是按「零编译配置 → 进程外伴随服务 → 编译期路由插件 → 模块裁剪」四层提供扩展能力：

| 层次 | 机制 | 需要重编译 | 适用场景 |
| --- | --- | :---: | --- |
| **1. 声明式音源** | `sources.json` + 通用执行引擎（`server/source/`） | 否 | 增删在线音乐、播客、电台源，配置多步取链、音质回退与声明式扫码登录 |
| **2. 进程外 HTTP 扩展** | 外部签名钩子 `sign` / 远程音源适配器 `remote` | 否 | 对接需复杂加密签名、反爬计算或私有协议的第三方服务（逃生通道） |
| **3. HTTP 路由插件** | `server/api/` 单文件 `registerRoutePlugin` + `!no_<name>` | 是 | 为第三方硬件或兼容协议挂载独立 HTTP 端点（如内置 `api/r1.go`） |
| **4. 编译期模块裁剪** | Go `-tags` 反向标签（`no_sources` / `no_store` / `no_svr` / `no_web` / `no_r1` / `no_tls`） | 是 | 按 CLI 服务、Daemon、原生 App FFI、老旧设备或极简本地服务按需裁剪体积与能力 |

## 二、声明式音源扩展（`sources.json`）

绝大多数在线音乐、播客与电台接入均无需编写 Go 代码，直接通过声明式 `sources.json` 完成：

- **运行期热重载**：在任意端「曲库」搜索框输入 `http(s)://` 配置地址、原始 JSON 或裸 Base16384 天书即可经 `POST /rpc/library`（C-ABI `library`）原子校验落盘并即时生效；多令牌模式下仅主权限（第 1 个令牌）可修改。
- **组合继承与页签控制**：通过 `include`（动态引用）/ `import`（静态并入）复用 `"builtin"`、本地与远程分片，通过 `order` 控制全端中间页签顺序。
- **完整规范**：文件结构、模板表达式与管道、扫码登录 `login.qr`、天书编解码与校验见 [音源配置](./SOURCE.md)；导入第三方配置的信任边界见 [安全说明](./SECURITY.md#1-动态音源配置sourcesjson信任边界)。

## 三、进程外 HTTP 扩展协议

当上游平台依赖私有算法、非标加密或动态签名，无法仅靠 `sources.json` 表达式描述时，可通过以下两套标准 HTTP 协议把复杂度隔离在独立伴随进程中，主程序继续保持零硬编码。

### 3.1 外部签名服务（`sign`）

在 `online[]` 单源配置 `"sign": "http://localhost:9000/sign"` 后，引擎在每次发出上游请求前会先向该地址发起 `POST`（超时 5 秒，**刻意放行本机回环地址**以方便对接本机签名进程）：

1. 若上游请求含请求体且未设 `X-SS-STUB`，引擎自动计算请求体大写 MD5 写入 `X-SS-STUB`；
2. 向 `sign` 地址提交 JSON，包含 `url`、`method`、`body`、`headers`（含已注入的平台凭据）与 `ts_ms`（毫秒时间戳）；
3. 签名服务需返回 HTTP 2xx 与 JSON（响应体上限 1 MB）：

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

- **回写规则**：`url` 非空时覆盖请求地址并同步更新 `req.Host`；`query` 非空时合并覆盖查询参数；`body` 字段存在时（即使为空字符串 `""`）覆盖请求体；`headers` 逐项覆盖（`Host` 头同步更新 `req.Host`）。
- **失败策略**：HTTP `>= 400`、超时、解析失败或 `ok != true` 均直接阻断该次上游请求，不降级明文发包。
- **安全提醒**：请求中的 `headers` 包含当前平台的会员 Cookie，且签名服务可改写最终请求目标，切勿指向不可信的第三方签名地址（详见 [安全说明](./SECURITY.md#1-动态音源配置sourcesjson信任边界)）。

### 3.2 远程音源适配器（`remote`）

在 `online[]` 单源配置 `"remote": "https://adapter.your-host.invalid"` 后，该源的搜索与取链绕过 `ops.search` / `ops.url`，直接按约定协议调用远程适配服务（经 `SafeProxyHTTPClient` 校验，拦截本机回环与云元数据，超时 10 秒，响应上限 4 MB，继承顶层与单源 `headers`）：

- **搜索接口**：`GET <remote>/search?q=<关键词>&limit=<1-30>&source=<en>`
  - 返回 `{"list": [Track...]}` 或直接返回顶层 `[Track...]`；
  - 每条 `Track` 支持字段：`title`、`artist`、`album`、`duration`、`rid`、`pic`、`vipTag`；引擎会将 `source` 统一回填为当前音源 `en` 并缓存元数据供取链复用。
- **取链接口**：`GET <remote>/url?source=<en>&rid=<rid>&quality=<quality>&title=<title>&artist=<artist>`（`quality`、`title`、`artist` 非空时附加）
  - 返回 `{"url": "https://..."}`（必须为合法 `http://` 或 `https://` 地址）。

## 四、HTTP 路由插件（`registerRoutePlugin`）

若需为第三方硬件或自定义兼容协议新增独立 HTTP 端点（例如内置的 [R1](https://github.com/shj4588/Phicomm_R1_XiaoZhi_Client) 音箱兼容层 `server/api/r1.go`），可在 `server/api/` 下新增单文件自注册插件，无需改动核心路由表：

1. 文件顶部声明 `//go:build !no_<name>`，使插件默认编入且支持 `-tags no_<name>` 一键剔除；
2. 在 `init()` 中调用 `registerRoutePlugin("<name>", func(s *Handler) { ... })` 向 `s.mux` 注册路由；
3. 已编入的插件名称会自动由 `api.RoutePluginNames()` 暴露、在服务启动日志打印，并追加到 `/rpc/health` 的 `sources` 数组中。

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

默认编入内置 `sources.json` 与全部核心模块，6 个正交反向构建标签可按需组合裁剪：

| 构建标签 | 剔除内容 | 说明 |
| --- | --- | --- |
| `no_sources` | 内置 `sources.json` | 产出纯净无内置源版本，运行期仍可通过 `<dataDir>/sources.json` 或热重载加载音源 |
| `no_store` | 进程内 `server/store` | 服务端模式无需内嵌客户端本地存储，CLI 与 Android Daemon 默认启用 |
| `no_svr` | HTTP 服务层（含 `web` 与 `r1`） | 仅保留业务内核与 FFI/JNI 接口，四端原生播放器默认启用 |
| `no_web` | 内嵌 Web PWA（`server/web`） | 仅提供纯 API / 媒体服务时使用 |
| `no_r1` | R1 兼容路由插件（`server/api/r1.go`） | 无需 `/index.json`、`/online.json`、`/r/ping` 时剔除 |
| `no_tls` | 上游 HTTPS 证书严格校验 | 用于根证书过期的老旧 32 位 Android TV 或可控内网自签证书环境 |

典型组合示例：

```sh
# 纯净无内置音源、无 R1 的独立 CLI 服务
(cd server && go build -tags "no_store,no_sources,no_r1" -o muziko ./cmd/muziko)

# 纯 API 服务端（不含内嵌 Web 与 R1）
(cd server && go build -tags "no_store,no_web,no_r1" -o muziko ./cmd/muziko)
```

- **宿主集成边界**：外部 Go 工程可引入 `server` 模块的 `OpenService` / `New` / `Start` / `Stop`；跨语言原生客户端统一通过 `server/cmd/muziko-capi`（`-tags no_svr`）直调进程内内核，或通过 `/rpc/{op}` 远程复用同一套业务契约（详见 [系统架构](./ARCHITECT.md) 与 [数据规范](./CONTRACT.md)）。
