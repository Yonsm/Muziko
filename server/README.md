# Muziko Server & Core

全平台概览与多端通用特性见 [根目录 README](../README.md)。

纯 Go 零外部依赖核心模块，同时承担两项职责：

1. **独立 HTTP(S) 服务（`cmd/muziko`）**：单二进制静态编译（`CGO_ENABLED=0`），内置响应式单页 Web PWA、本地曲库扫描、动态音源引擎、流式代理、无状态路径令牌鉴权及可选 R1 / MCP 协议插件；启动时按系统内存与 CPU 自动选择常规或低内存档位（Linux ≤768 MB 或单核自动降档）。
2. **全端共享内核（`cmd/muziko-capi`）**：以 C-ABI / JNI 导出进程内共享内核（`-tags no_svr` 供 Apple / Android / Linux / Windows 播放器直调；`-tags no_store` 供 Android `app-daemon` 众乐源内嵌 HTTP 守护）。

## 目录结构

- `cmd/muziko/`：独立 HTTP(S) 服务 CLI 入口（`!no_svr`）
- `cmd/muziko-capi/`：C-ABI / JNI FFI 导出层（`main.go` 进程内直调、`httpd.go` 内嵌 HTTP 守护）
- `muziko.go / server.go`：对外稳定 Go API（`OpenService` / `New` / `Start` / `Stop` / `Addr` / `Tracks`）
- `api/`、`config/`、`internal/update/`、`library/`、`netx/`、`service/`、`source/`、`store/`、`web/`：扁平化的服务端与核心功能包

## 快速开始

在 **[最新版下载页](https://github.com/Yonsm/Muziko/releases/latest)** 可直接下载预编译单二进制（附 `latest.json` SHA-256 校验）：

- **Linux**：`muziko-server-linux-amd64`、`muziko-server-linux-arm64`、`muziko-server-linux-armv7`、`muziko-server-linux-mipsle`（OpenWrt / 小米路由器等软浮点 MIPS）
- **macOS**：`muziko-server-macos-arm64`、`muziko-server-macos-amd64`
- **Windows**：`muziko-server-windows-amd64.exe`、`muziko-server-windows-arm64.exe`

或从源码编译运行：

```sh
make -C server build
./server/muziko -music /path/to/Music

# 启用路径令牌鉴权（单令牌 / 多令牌，第 1 个为主权限 admin，其余为只读成员）
./server/muziko -music /path/to/Music -token mySecret
./server/muziko -music /path/to/Music -token adminSecret,friend1Secret,friend2Secret
```

默认监听 `:8100`。若程序目录、数据目录或用户目录存在 `ssl.crt`（自动配对同目录 `ssl.key` 或单文件组合 PEM，也可通过 `-crt`/`-key` 指定），自动以 HTTPS 启动。未配置 `-token` 且监听非本机回环地址时，启动日志会打印安全提醒。

## 启动参数

支持单横线或双横线参数，`./muziko -h` 可查看当前版本与默认值：

| 参数 | 默认值 | 说明 |
| --- | --- | --- |
| `-bind` | `:8100` | 监听地址或纯端口（如 `8888` 自动补为 `:8888`），支持 IPv4/IPv6 |
| `-crt` / `-key` | 自动查找 | HTTPS 证书与私钥（同 `-music` 顺序查找 `ssl.crt`；仅传其一时自动配对同目录同名/默认文件或作单文件 PEM） |
| `-token` | 空 | 路径令牌鉴权：`adminTok[,tok2,tok3]`（第 1 个为主权限，其余只读，全端走 `/<token>/...`） |
| `-data` | 自动查找 | 数据目录（程序目录存在 `muziko.json` 时直接用程序目录，否则回退 `<配置目录>/Muziko`） |
| `-music` | 自动查找 | 本地曲库目录（未找到则创建 `~/Music`） |
| `-cache` | `16`（低内存 `6`） | 内存 LRU 上限（MB） |
| `-clients` | `8`（低内存 `4`） | 并发配额基数（用于约束下载并发上限 `min(2, clients-1)`） |
| `-index` | `20000`（低内存 `10000`） | 本地曲库最大索引数 |
| `-workers` | `4`（低内存 `2`） | 在线音源并发上限 |
| `-r1` | 关闭 | 启用斐讯 [R1](https://github.com/shj4588/Phicomm_R1_XiaoZhi_Client) 音箱兼容路由插件 |
| `-mcp` | 关闭 | 启用 MCP 协议服务插件（设置 `MCP_ENDPOINT` 环境变量时自动启用） |
| `--encode` | — | 将 `sources.json` 文件或 JSON 字符串编码为裸 Base16384 天书并退出 |
| `--decode` | — | 将裸 Base16384 天书解码并格式化输出 JSON 后退出 |

## 访问鉴权与接口

配置 `-token` 后启用纯无状态**路径前缀鉴权**（无登录页、无 Cookie、无 302，彻底避免 HTTP Basic Auth 在 iOS PWA 中的兼容问题）：

- **配置语法**：`-token adminTok,friend1Tok,friend2Tok`（逗号分隔，禁止含 `/` 或 `.`）。
- **全端统一前缀**：开启 `-token` 时，所有请求均以 `/<token>` 开头（Web / iOS PWA 直接访问 `https://host/<token>`，服务端动态生成对应 `start_url` 的 `manifest.webmanifest`；R1 音箱填 `http://host:8100/<token>/index.json`）；未携带有效令牌直接返回 `401`。
- **权限边界**：**第 1 个令牌为 admin（主权限）**，可管理共享会员凭据（`muziko.vip`）、热更新音源配置及修改本地曲库（重扫、下载、删除），个人数据读写 `muziko.json`；**其余令牌为只读成员**，共享已解锁的播放能力，写操作返回 `403`，个人数据按 `<token>.muziko.json` 隔离。

核心 HTTP 端点（剥离 `/<token>` 前缀后）：

| 端点 | 说明 |
| --- | --- |
| `GET/POST /rpc/{op}` | Web PWA 与原生远程核心共用的统一业务/数据接口 |
| `GET /api/update` | 全端统一检查更新接口（`latest.json` + GitHub Releases 双源容错与产物匹配） |
| `GET/POST /t/{token}` | 局域网双向数据迁移临时页（5 分钟有效，不暴露永久令牌） |
| `GET /pic?file=<rel>` | 本地音频内嵌封面图（支持 `ETag` / `304` 协商缓存） |
| `GET /lib/<rel>` | 本地曲库音频流（支持 `Range` 断点续传） |
| `GET /net/<...>` | 远程流代理（单段为电台/播客流，两段 `/net/<src>/<rid>` 为在线曲目直链/代理） |
| 可选插件路由 | R1 音箱兼容路由（`api/r1.go`，`-r1` 开启）与 MCP 协议服务（`api/mcp.go`，`-mcp` 或 `MCP_ENDPOINT` 开启） |

> **公网安全提醒**：所有响应附带 `Referrer-Policy: no-referrer` 防止令牌外泄；远端流代理校验 `http/https` 协议、拦截本机回环与云元数据。对外网暴露时请务必配置 `-token` 与 HTTPS，详见 [安全说明](../docs/SECURITY.md)。

## 目录查找与数据文件

- **路径解析顺序**：数据目录按「`-data` → `<bin>/`（存在 `muziko.json`）→ `<系统配置目录>/Muziko`」查找（缺失时默认回退 `<系统配置目录>/Muziko`，无配置目录则回退 `<bin>/` 或 `./`）；`-music` 与 `ssl.crt` 按「显式参数 →（显式 `-data` 目录）→ 程序目录 → 数据目录 → 用户目录」查找（找到或仅传一侧 SSL 路径时自动配对同目录同名 `.key`/`.crt` 或 `ssl.key`/`ssl.crt`，缺失则作单文件组合 PEM）。
- **Web 个人数据同步**：Web PWA 默认将数据保存在浏览器 `localStorage`，可在设置中通过 `/rpc/userdata_get` 与 `/rpc/userdata_put` 与服务端 `muziko.json`（或 `<token>.muziko.json`）同步，或使用天书 / JSON 与局域网扫码导入导出。
- **`muziko.vip` / `muziko.src` / `muziko.cache`**：与 `muziko.json` 同目录（凭据与音源权限为 `0600`）；`muziko.cache` 为本地曲库增量索引缓存，可随时删除重建。

## 构建、裁剪与测试

版本号统一由根目录 [`version.sh`](../version.sh) 解析（显式传参 > HEAD 精确 Tag > 最近 `Tag.<提交数>` > 当天日期 `YYYY.MM.DD`）：

```sh
# 静态检查与竞态测试
make -C server vet
(cd server && go test -race ./...)

# 开发模式直接运行
make -C server run

# 编译当前平台单二进制（server/muziko，默认 -tags no_store）
make -C server build

# 交叉编译多架构（输出至 dist/，含 Linux / macOS / Windows amd64 & arm64）
make -C server cross
```

### 编译裁剪（`-tags`）

默认编入内置 `sources.json` 与全部核心模块，可通过反向标签按需剔除（未禁用 `no_web` 时需先执行 `go generate ./web` 预压缩内嵌 Web 资源）：

- `no_sources`：剔除内置默认 `sources.json`（保留本地曲库与运行期热重载能力）
- `no_store`：剔除进程内用户存储 `store`（CLI 与 Android `app-daemon` 默认启用）
- `no_svr`：剔除 HTTP 服务，自动排除依赖它的 `web`、`r1` 与 `mcp`（四端原生 App 默认启用）
- `no_web` / `no_r1` / `no_mcp`：分别剔除内嵌 Web PWA、R1 兼容接口或 MCP 协议插件
- `no_tls`：默认忽略上游 HTTPS 证书校验（用于根证书过期的老旧 32 位 Android TV 等环境）

```sh
(cd server && go generate ./web && go build -tags "no_store,no_sources,no_r1,no_mcp" -o muziko ./cmd/muziko)
```

## 一键部署

内置部署脚本会自动交叉编译并探测目标机 `systemd` / `OpenWrt` / `miwifi`，完成上传与守护服务配置，也支持经 ADB 一键部署 Android 与 R1 守护服务：

```sh
bash server/deploy.sh root@host 密码 [音乐目录]
```

## 相关文档与 CI

- 规范文档：[产品定位](../docs/PRODUCT.md) · [系统架构](../docs/ARCHITECT.md) · [数据与接口规范](../docs/CONTRACT.md) · [设计规范](../docs/DESIGN.md) · [音源配置](../docs/SOURCE.md) · [插件与扩展](../docs/PLUGIN.md) · [安全说明](../docs/SECURITY.md)
- CI：[`.github/workflows/build-server.yml`](../.github/workflows/build-server.yml) · [`.github/workflows/check.yml`](../.github/workflows/check.yml)
