# 系统架构总览

> 本文概述 Muziko Matrix 的 App 矩阵、全景技术架构（各原生 App、Android Daemon、CLI Server、Web PWA 与兼容终端的关系）、Go 内核可插拔插件架构、核心数据流、资源与安全约束及分支发布策略。  
> 配套文档：[产品与设计原则](./PRODUCT.md) · [数据与接口规范](./CONTRACT.md) · [设计规范](./DESIGN.md) · [音源配置](./SOURCE.md) · [插件与扩展](./PLUGIN.md) · [安全说明](./SECURITY.md)

## 一、App 矩阵与总体设计思路

### 1. Muziko App 矩阵

| 形态 / 端 | 工程目录 | 技术栈与音频引擎 | Go 内核接入与编译标签 | 对外提供 HTTP/Web | 连接远程 Server | 目标平台与产物 |
| --- | --- | --- | --- | :---: | :---: | --- |
| **CLI Server** | `server/cmd/muziko` | 纯 Go 静态单二进制（`CGO_ENABLED=0`） | 直调 `muziko`（`-tags no_store`） | 是（HTTP(S) + Web PWA + 可选 R1/MCP） | — | Linux / macOS / Windows / NAS / 路由器 |
| **Android Daemon（众乐源 / Muzikon）** | `android/app-daemon` | Android 保活壳（`MuzikoService` + 开机自启） | JNI `libmuziko_daemon.so`（`-tags no_store`） | 是（HTTP(S) + Web PWA + 可选 R1/MCP） | — | Android 5.0+（旧机 / 电视盒子作家庭服务） |
| **Web PWA** | `server/web` | 零框架单页 HTML/CSS/JS + SW + 按需 `hls.js` | 内嵌于 Server / Daemon（`!no_web`） | 否（消费方） | 直连宿主 Server | 桌面 / 移动浏览器 & PWA |
| **Apple App** | `apple/` | SwiftUI + `AVPlayer` + `MediaPlayer` | 静态库 `libmuziko.a`（`-tags no_svr`） | 否 | 支持（`set_remote`） | macOS 14+ / iOS 16+ / iPadOS 16+ |
| **Android Player** | `android/app-player` | 纯 Kotlin + `MediaPlayer` + `MediaSession` | JNI `libmuziko_jni.so`（`-tags no_svr`） | 否 | 支持（`set_remote`） | Android 5.0+（手机 / 平板 / Android TV） |
| **Linux App** | `linux/` | GTK4 + Vala + GStreamer + MPRIS2 | 静态库 `libmuziko.a`（`-tags no_svr`） | 否 | 支持（`set_remote`） | Linux 桌面（`.deb` / AppImage） |
| **Windows App** | `windows/` | Win32 + Direct2D + Media Foundation + SMTC | 静态库 `libmuziko.a`（`-tags no_svr`） | 否 | 支持（`set_remote`） | Windows x64 / ARM64（单文件 `.exe`） |
| **兼容终端** | 外部客户端 | HTTP / MCP 客户端（如 R1 智能音箱） | 消费 R1 / MCP 插件（`-r1` / `-mcp`） | 否 | 连接 Server / Daemon | 第三方硬件 / AI 工具 / 脚本 |

- **单核双入口**：全部服务端与原生 App 共享同一套传输无关的 **Core Service**（`service`）。服务端（CLI Server 与 Android Daemon）以 `-tags no_store` 编译，对外暴露 HTTP(S) API 与 Web PWA；四端原生 App 以 `-tags no_svr` 编译，仅保留进程内 FFI/JNI 调用能力、不启监听端口，同时可通过 `muziko-capi` 透明切换连接任意远程 Server。

### 2. 总体设计思路

- **如非必须，全端统一**：Web / Apple / Android / Linux / Windows 五端在业务行为、交互规则、响应式断点、布局几何与设计 Token 上默认严格一致，禁止因单端习惯或语种差异随意分叉；仅在受操作系统机制或设备形态硬约束（如系统音量/输出路由、TV 方向键焦点、iOS/macOS 26+ 原生 Liquid Glass）时保留最小差异，并显式登记于 [设计规范](./DESIGN.md)。
- **单核多端，零重复业务**：曲库扫描、在线音源调度、播客/电台解析、下载入库、会员凭据与内存缓存全部收口在 `service`，各端只做 UI 与原生音频播放，保证行为一致。
- **内置核心 + 远程服务双模**：原生 App 默认通过 FFI/JNI 运行进程内核心（零端口、离线可用）；在「关于 → 核心服务」输入远程地址（支持 `http(s)://host:port[/<token>]`）即可将所有业务调用转发至远程 `/rpc/{op}`，并在配置目录以 `0600` 权限持久化 `muziko.remote`，留空即切回内置核心。
- **单二进制，自适应资源**：CLI Server 采用 `CGO_ENABLED=0` 静态编译，零外部数据库与运行时依赖；启动时按内存与 CPU 自动选择常规或低内存默认上限，兼顾桌面/NAS 与低配路由器。
- **元数据走内核，媒体流默认直连**：榜单、搜索、解析与缓存统一留在 Go 内核（免 CORS、共享缓存、多镜像容错）；音频与封面默认客户端直连 CDN，仅在直连失败自动回退或需要代理头/远端曲库时经服务端流式转发。
- **无状态路径令牌鉴权 + 扁平数据收口**：无 Session/Cookie/Basic 弹窗，采用 `/<token>/...` 路径前缀鉴权（第 1 个为主权限，其余为只读成员）；个人数据统一存为扁平 JSON（`muziko.json` / `<token>.muziko.json`），平台会员凭据独立收口在同目录 `muziko.vip`（`0600`），由主权限统一管理、全员共享播放能力（只读成员修改会员或曲库均返回 `403`）。
- **极简前端**：Web 端为内嵌单页零构建产物，以 `720px` 为统一宽窄屏分界、流式 `clamp()` 边距与统一下拉浮层，兼顾桌面、平板与移动端；非原生支持 HLS 的浏览器仅在播放 `.m3u8` 电台时按需从 CDN（`cdn.jsdelivr.net`）动态加载 `hls.js`（刻意不内嵌打包以控制单二进制体积）。

### 3. 全景技术架构（App · Daemon · Server · Web 关系）

```mermaid
flowchart TB
  subgraph NATIVE_APPS["四端原生播放器（-tags no_svr · 零本地端口）"]
    direction LR
    A_APPLE["Apple App<br>macOS · iOS · iPadOS<br>SwiftUI + AVPlayer"]
    A_ANDROID["Android Player<br>Phone · Tablet · Android TV<br>Kotlin + MediaPlayer"]
    A_LINUX["Linux App<br>GTK4 + Vala + GStreamer"]
    A_WIN["Windows App<br>Win32 + D2D + Media Foundation"]
  end

  subgraph CAPI["进程内桥接层（server/cmd/muziko-capi）"]
    direction LR
    C_FFI["C-ABI / JNI 入口<br>MuzikoOpenService · Invoke · ReadPic"]
    C_SWITCH{"核心路由<br>muziko.remote"}
    C_LOCAL["内置核心实例<br>service + store<br>本地 muziko.json / 曲库"]
    C_REM["远程转发客户端<br>service/remote.go<br>/rpc/{op} · 离线降级"]
  end

  subgraph WEB_CLIENTS["浏览器与兼容终端"]
    direction LR
    C_WEB["Web PWA<br>web（零框架单页 + SW）"]
    C_R1["R1 音箱 / 第三方客户端<br>/index.json · /online.json"]
  end

  subgraph SERVERS["自托管服务端实例（-tags no_store · 对外 HTTP/HTTPS）"]
    direction LR
    S_CLI["CLI Server<br>cmd/muziko（Linux / macOS / Win / NAS / 路由器）"]
    S_DAEMON["Android Daemon<br>app-daemon + libmuziko_daemon.so<br>（旧机 / 电视盒子常驻服务）"]
  end

  subgraph HTTP_LAYER["服务端接入与内核（muziko + api + service）"]
    direction LR
    H_API["HTTP(S) 路由与鉴权<br>api（/&lt;token&gt; / /rpc / /pic / /lib / /net）"]
    H_WEB["内嵌静态资源<br>web（!no_web）"]
    H_R1["协议扩展插件<br>api/r1.go · api/mcp.go（!no_r1 / !no_mcp）"]
    H_CORE["Go 业务内核<br>service + source + library + config + netx"]
  end

  A_APPLE & A_ANDROID & A_LINUX & A_WIN --> C_FFI
  C_FFI --> C_SWITCH
  C_SWITCH -->|"默认：内置核心"| C_LOCAL
  C_SWITCH -->|"切换远程：HTTP(S) 转发"| C_REM

  C_REM -->|"/rpc/{op} & /pic"| H_API
  NATIVE_APPS -.->|"关于 → 远程网页 ↗"| H_WEB
  C_WEB --> H_WEB
  C_WEB --> H_API
  C_R1 --> H_R1

  S_CLI & S_DAEMON --- HTTP_LAYER
  H_API --> H_CORE
  H_R1 --> H_CORE
```

## 二、动态音源引擎与可插拔架构（`source/` · `api/`）

全部在线音乐、电台与播客音源统一收口为**声明式 `sources.json` + 通用执行引擎**（`source/`），主干代码中不包含任何具体平台或音源的硬编码分支；HTTP 兼容协议端点通过 `api/handler.go` 的 `registerRoutePlugin` 实现单文件自注册。

```mermaid
flowchart TB
  subgraph CONFIG["动态配置源（支持运行期热重载）"]
    direction LR
    CFG_EMBED["内置 sources.json<br>!no_sources 编入 / no_sources 置空"]
    CFG_DISK["用户覆盖 &lt;dataDir&gt;/muziko.src<br>曲库搜索框粘贴 URL / JSON / 天书写入"]
  end

  subgraph ENGINE["声明式执行引擎（source/）"]
    direction LR
    E_PARSE["schema.go<br>Parse + 校验与合并"]
    E_TMPL["expr.go + http.go<br>模板管道 · 路径提取 · 共享 HTTP 连接池"]
    E_APPLY["apply.go<br>原子替换 online / radio / podcast 注册表"]
  end

  subgraph DISPATCH["统一门面与动态下发"]
    direction LR
    SVC["service<br>Invoke · Health · URL · Search · Download · VIP"]
    HEALTH["/rpc/health 有序下发<br>sources · sourceMeta · *Sources"]
  end

  CFG_EMBED & CFG_DISK --> E_PARSE --> E_APPLY
  E_TMPL --> E_APPLY
  E_APPLY --> SVC --> HEALTH
  HEALTH -.->|"驱动全端 Tab 顺序 / 显隐 / WebView 会员登录"| UI["Web PWA & 四端原生 App"]
```

### 1. 引擎机制与统一标识

- **声明式配置与统一标识**：`sources.json` 顶层包含 `library` 开关及 `online`、`podcast`、`radio` 三个模块，每个音源直接使用 `en`（推荐 4 字母大写，如内置发现源 `AUDI` / `JAME` / `HEAR`、播客 `PICK` / `CAST`、电台 `PICK` / `SOMA` / `LIVE`）作为唯一标识、`name` 用于界面展示，并通过 `ops` / `steps` / `map` / `sign` 声明请求参数、多步编排、字段映射、外部签名、音质回退与 `login` Cookie 规则。
- **页签顺序驱动全端 Tab**：默认按 `library → online → podcast → radio` 排列，直接由顶层 JSON 键顺序决定页签排位并通过 `/rpc/health` 的有序 `sources` 数组下发；Web 与四端原生 App 仅固定「我的」末位，包含「曲库」在内的各动态模块均严格按 `sources` 顺序渲染与显隐。
- **运行期热重载与组合继承**：启动时优先加载 `<dataDir>/muziko.src`，不存在时回退内嵌 `sources.json`；支持顶层 `include`（原样落盘、启动动态展开）与 `import`（落盘前展开并入）组合内置、本地与远程分片。运行期在任意端「曲库」或「我的」搜索框输入 `http(s)://` / `muziko://` 链接、原始 JSON 或裸 Base16384（Raw Deflate + Base16384）压缩串并提交，在本地搜索零结果时自动触发 `ImportTransfer` 识别导入三类数据（正常搜索路径零额外开销），返回统一 `transfer` 结果刷新全端状态与缓存。
- **HTTP 协议扩展插件（`api/`）**：`handler.go` 暴露 `registerRoutePlugin(name, register)`，兼容协议端点（如 [R1](https://github.com/shj4588/Phicomm_R1_XiaoZhi_Client) 音箱 `api/r1.go` 与 MCP 协议插件 `api/mcp.go`，对应 `!no_r1` / `!no_mcp`）单文件自注册，运行期通过 `-r1` / `-mcp` 按需启用。

### 2. 如何增减音源与编译裁剪

- **零编译增减/定制音源**：直接编辑 `<dataDir>/muziko.src`（可通过 `include`/`import` 复用 `"builtin"` 或外部源）或在「曲库」或「我的」搜索框粘贴自定义配置 URL、JSON 或天书（Base16384），即可增删改音源或调整页签顺序，无需重新编译。
- **编译期裁剪**：保留 7 个正交构建标签——`no_sources`（剔除内置 `sources.json`）、`no_store`、`no_svr`、`no_web`、`no_r1`、`no_mcp`、`no_tls`（默认忽略上游 HTTPS 证书校验，用于老旧 32 位 Android TV 等根证书过期环境）（例如 `(cd server && go generate ./web && go build -tags "no_store,no_sources,no_r1,no_mcp" ./cmd/muziko)`；若同时传入 `no_web` 可省略 `go generate`）。音源配置语法详见 [音源配置](./SOURCE.md)，外部扩展与路由插件详见 [插件与扩展](./PLUGIN.md)。

## 三、目录与模块边界

```text
Muziko/
├── build.sh            # 全端统一本地构建入口（server / android / apple / linux / windows）
├── version.sh          # 全仓统一版本号脚本（Git Tag 单一来源）
├── server/             # 纯 Go 服务端与共享内核模块
│   ├── go.mod
│   ├── Makefile        # 本地构建、检查与交叉编译
│   ├── deploy.sh       # 一键部署脚本（systemd / OpenWrt / miwifi / Android ADB）
│   ├── cmd/
│   │   ├── muziko/     # 独立 HTTP(S) 服务 CLI 入口（!no_svr）
│   │   └── muziko-capi/# C-ABI / JNI FFI 导出层（main.go / httpd.go / jni_android*.go）
│   ├── muziko.go / server.go     # 对外稳定 Go API（OpenService / New / Start / Stop / Addr）
│   ├── api/            # HTTP 端点（/rpc / /t / /pic / /lib / /net）、路径令牌鉴权、协议插件（r1.go / mcp.go）
│   ├── config/         # 版本注入、CLI 参数、自动资源上限、默认目录发现、原子落盘
│   ├── library/        # 本地曲库内存索引（library.go）、音频标签与封面提取（tags.go）
│   ├── netx/           # SafeHTTPClient（http/https 协议与重定向校验、流媒体 MIME 纠偏、Android 证书兜底）
│   ├── service/        # 传输无关业务门面（invoke/remote/feeds/playback/playlist/library/format / ByteLRU / VIP）
│   ├── source/         # 统一音源引擎（schema/expr/http/apply/cache/online*/radio*/podcast* + sources.json）
│   ├── store/          # 跨端统一用户存储（muziko.json，!no_store）
│   └── web/            # 内嵌 Web PWA（src/ 分片经 go generate ./web 编译期预压缩为 index.htm.gz，含 sw.js / manifest / 图标，!no_web）
├── android/            # Android 工程（core + app-daemon + app-player）
├── apple/ linux/ windows/  # Apple / Linux / Windows 原生客户端工程
├── docs/               # 产品、架构、规范、音源、插件与安全文档
└── .github/workflows/  # GitHub Actions 在线构建与发布工作流
```

**边界约定**：外部调用方只依赖 `server/（package muziko）`、HTTP API 或 `server/cmd/muziko-capi`，不直接依赖 `server/` 内部实现；平台构建产物不提交进仓库。

## 四、核心数据流

### 1. 在线播放、搜索与下载链路

```mermaid
flowchart LR
  REQ["播放 / 下载请求"]
  URL["service.URL / URLFresh<br>内存 LRU 缓存 15m"]
  PROV["OnlineProvider 取链<br>失败 → 跨源 MatchURL 兜底"]
  HTTPS["preferHTTPS 升级<br>+ 上游 CDN 探测换节点"]
  PLAY["客户端直连播放<br>原生端附带 PlaybackHeaders"]
  PROXY["失败回退 /net/...?proxy=1<br>服务端 SafeHTTPClient 透传 Range"]
  DL["service.Download<br>SafeHTTPClient + PlaybackHeaders<br>魔数校验 → 原子发布 → 增量入库"]

  REQ --> URL --> PROV --> HTTPS
  HTTPS -->|"正常播放"| PLAY
  PLAY -.->|"直连失败 / 服务代理开"| PROXY
  HTTPS -->|"下载入库"| DL
```

- **搜索聚合**：`OnlineRegistry.SearchDetailedPage` 支持按 `offset` 分页查询（多源聚合按音源数对齐每源步长以减少跨页丢曲），在服务级共享并发预算与单源/总超时下并发执行，超时即返回已完成结果并标注 `incompleteSources`；聚合「全部」搜索自动跳过配置了 `solo: true` 的音源，按规范化「歌名 + 歌手」去重并将可播曲目排在未解锁 VIP 之前。
- **播放请求头**：`OnlineRegistry.PlaybackHeaders` 根据 `sources.json` 中的 `play` 与 `hosts` 自动下发防盗链头（如 `Referer` / `Origin`），同时服务于 HTTP 代理、下载入库与原生端直连播放。

### 2. 无状态路径令牌鉴权

```mermaid
flowchart LR
  IN["HTTP 请求"]
  PUB{"公开 PWA 图标 / sw.js?"}
  AUTH["剥离首段 /&lt;token&gt;<br>常量时间比对 -token 列表"]
  FAIL["浏览器 GET → 401 令牌输入页<br>接口请求 → 401 JSON"]
  OK["注入 authState（token / isAdmin）<br>路由至 /rpc / /pic / /lib / /net 与用户数据文件"]

  IN --> PUB
  PUB -->|"是"| OK
  PUB -->|"否"| AUTH
  AUTH -->|"未命中"| FAIL
  AUTH -->|"命中"| OK
```

- 第 1 个配置的令牌拥有主权限（可管理会员、热重载音源、修改曲库），其余令牌为只读成员（写操作返回 `403`，个人数据隔离至 `<token>.muziko.json`）。
- 动态 `manifest.webmanifest` 按 `/<token>` 重写 `id`/`start_url`/`shortcuts`，Service Worker（`web/sw.js`）采用白名单策略仅缓存页面导航与静态图标，所有后端端点直通网络。

## 五、资源预算与安全设计

| 档位 | 适用环境 | 内存 LRU | 并发配额基数 | 在线源并发 | 本地索引上限 |
| --- | --- | --- | --- | --- | --- |
| `standard` | 桌面 / NAS / 常规服务器 | 16 MB | 8 | 4 | 20,000 |
| `lowmem` | ≤768 MB 内存或单核设备（`auto` 自动触发） | 6 MB | 4 | 2 | 10,000 |

- **并发控制**：在线源并发受 `MaxProvider`（`-workers`）预算约束；下载任务独立限流 `min(2, max(1, MaxClients-1))`，HTTP 接入层本身不对普通请求或播放流做硬性并发拦截。
- **安全边界**：所有远端 HTTP 探测、下载与流代理统一使用 `netx.SafeHTTPClient` / `SafeProxyHTTPClient`（校验 `http/https` 协议与重定向目标，拦截本机回环 `127.0.0.0/8`、`::1`、`0.0.0.0/8`、`localhost` 与云元数据 `169.254.169.254`，刻意保留家庭局域网与 VPN 地址互通，公网部署仍建议启用 `-token`）；代理响应仅放行音频/媒体流（含 `octet-stream`）并由中心路由统一附加 `X-Content-Type-Options: nosniff` 与 `Referrer-Policy: no-referrer`；本地曲库路径拦截 `..` 穿越，同时**刻意支持曲库内软链接**（含扫描、播放、封面提取与删除软链接本身）以便跨盘挂载音乐目录。
- **远程服务模式**：四端原生 App 通过 C-ABI `set_remote` 将全部业务请求透明转发至远程 `/rpc/{op}`（写操作强制 `POST`），并在配置目录持久化 `muziko.remote`（`0600`）；切换远程时自动跳过本地初扫，远端离线时通过 `OfflineRemoteHealth` 返回降级健康状态（保留远端地址与错误原因供客户端展示重试或一键切回内置核心），切回内置核心时自动重扫。
- **构建产物**：`CGO_ENABLED=0` 静态编译，`-trimpath -ldflags="-s -w -buildid="`，单二进制约 9–10 MB（覆盖 Linux armv7/arm64/amd64/mipsle、macOS arm64/amd64、Windows amd64）。

## 六、CI/CD 与分支发布策略

### 1. GitHub Actions 工作流（`.github/workflows/`）

| 工作流 | 职责 |
| --- | --- |
| `check.yml` | `go generate ./web` 生成校验、Go 静态检查（`go vet`）、竞态测试（`go test -race`）、`sources.json` 与前端语法校验、Android Kotlin/Java 编译检查 |
| `build-server.yml` | 交叉编译多架构单二进制 Server |
| `build-android.yml` | 构建 `app-daemon` / `app-player` 分架构 APK（支持正式签名） |
| `build-apple.yml` | 构建 macOS / iOS 应用包 |
| `build-linux.yml` | 静态链接 `libmuziko.a` 编译 GTK4 原生客户端、执行无头冒烟测试并打包 `.deb` 与 `AppImage` |
| `build-windows.yml` | MinGW 静态链接 `libmuziko.a` 编译单文件 Win32/D2D 原生客户端（x64 / ARM64） |
| `release.yml` | 按 `main` 已合入平台触发构建（0.5.0 为服务端，0.6.0 扩展至 Android，0.7.0 扩展至 Apple，0.9.0 扩展至 Linux，1.0.0 扩展至 Windows 实现全平台正式发布）；传入 `release_tag` 时校验构建提交 SHA、生成 `latest.json` 并创建 GitHub Release |

### 2. 分支策略

```text
server  ← 基准分支（server/、LICENSE、DISCLAIMER.md、.gitignore、version.sh、check.yml 与 build-server.yml）
  ├── android  ← 基于 server，仅包含 android/ 与 build-android.yml
  ├── apple    ← 基于 server，仅包含 apple/ 与 build-apple.yml
  ├── linux    ← 基于 server，仅包含 linux/ 与 build-linux.yml
  ├── windows  ← 基于 server，仅包含 windows/ 与 build-windows.yml
  └── meta     ← 基于 server，仅包含 docs/、根 README.md、CHANGELOG.md、根目录辅助脚本与 release.yml（项目元信息与发布编排）

main    ← 稳定发布主线：0.5.0 指向 server + meta，0.6.0 合入 android，0.7.0 合入 apple，0.9.0 合入 linux，1.0.0 合入 windows 实现全平台正式发布，打无 v 标签（0.5.0 → … → 1.0.0）
dev     ← 日常全端集成开发分支：周期内在线性历史中按功能波次交织开发（允许随时 amend / rebase / 重写），封版时拆回 6 分支并重新五路章鱼合并作为下一周期基线
page    ← 独立产品主页分支（双语官网 / GitHub Pages）
```

- 五条派生分支与 `server` 文件边界严格互斥，单分支均可本地独立构建，且可直接五路无冲突章鱼合并生成 `dev` 基线。
- **周期内线性 + 封版时拆合**：一个版本周期内（如 `0.5.0 → 0.6.0`）全部日常开发集中在 `dev` 上以单目录提交线性推进，允许高频 `amend` 与历史整理；待阶段封版时，统一从 `dev` 拆回 6 条平台分支并基于最新 `server` 做一次新的五路章鱼合并，作为下一版本周期的 `dev` 基线。
- 版本号不在 `meta` 分支单独打标，统一在合入 `main` 后打不带 `v` 前缀的 Git Tag（如 `0.5.0`，由 `version.sh` 自动读取）。

### 3. 提交边界与分支重构规范

日常在 `dev` 开发后如需整理提交历史，或在封版阶段拆回 6 条平台分支并开启新周期基线，可直接将以下规范作为提示词交给 AI 编程助手执行：

```text
【Muziko 提交历史整理与周期封版拆合规范】

1. 硬性不变量：
   - 先在原 HEAD 创建只读备份分支（如 backup/<branch>-<N>-commits），绝不直接覆盖原历史。
   - 重写或拆合后，最终工作树与备份分支必须保持 0 字节差异（git diff <backup> <target> 为空）。
   - 每笔提交严格限定在单个模块边界内，禁止跨模块混改，且模块与 6 条平台分支归属明确对齐：
     · server 分支：server（server/ 不含 server/web/、LICENSE、DISCLAIMER.md、.gitignore、version.sh、.github/workflows/check.yml、build-server.yml）｜web（server/web/）
     · android 分支：android（android/、.github/workflows/build-android.yml）
     · apple 分支：apple（apple/、.github/workflows/build-apple.yml）
     · linux 分支：linux（linux/、.github/workflows/build-linux.yml）
     · windows 分支：windows（windows/、.github/workflows/build-windows.yml）
     · meta 分支：docs（根 README.md、CHANGELOG.md、docs/）｜meta（根目录辅助脚本如 build.sh/.env.example 与 .github/workflows/release.yml）
   - 仅执行“提交历史整理”时，只重写当前章鱼合并基线 <base> 之上的 dev 提交，绝不动 <base> 及以下历史，也不动 server/android/apple/linux/windows/meta/main/page 等基线分支。
   - 提交格式遵循项目规范（<类型>：<简短描述>，全角冒号），不附加 Co-Authored-By。

2. 操作一：周期内提交历史整理（dev 单目录 + 按功能波次线性交织）
   - 保留有意义的增量演进提交；按模块边界拆分跨目录提交；消除同一功能内的往返噪音（先加后删、重复微调、连续重命名）。
   - 按功能波次与依赖顺序交织排布各端单目录提交（同波次内按 server -> web -> android -> apple -> linux -> windows -> docs/meta），确保 git log 功能脉络清晰且任意中间节点跨端契约对齐。
   - 在临时分支 rewrite/<branch>-clean 基于当前章鱼基线 <base> 用路径级快照回放：先匹配 server/web/ 再匹配 server/；同模块快照严格按演进顺序递增；同步时对比 git ls-tree 与 git ls-files 差集，显式 git rm 已删或重命名文件，再 git checkout <commit> -- <paths>。
   - 为避免高频 amend/rebase 造成时间戳倒挂，回放时在尽量保留原始日期区间的前提下，保证整条线性链的提交时间戳（GIT_AUTHOR_DATE / GIT_COMMITTER_DATE）严格单调递增。
   - 校验单模块边界与 0 字节 diff 通过后，再原子更新 dev 并清理临时分支；不自动强推远端。

3. 操作二：封版拆合（线性 dev -> 6 平台分支 -> 新周期章鱼基线）
   - 拆回 6 分支：先确保 dev 已完成操作一整理；从 <base>..dev 按 6 条平台分支的文件归属过滤并无冲突重放提交——先将 server + web 提交重放推进 server 分支，再将 android / apple / linux / windows / meta 各自 rebase 到新 server 顶端并重放本周期提交（保留单调时间戳）。
   - 重建新周期基线：将更新后的 android + apple + linux + windows + meta 五路无冲突章鱼合并，校验合并结果与整理后的线性 dev 保持 0 字节差异，再将 dev 指向该章鱼合并提交作为下一版本周期基线（main 仍按各端验收进度从对应分支合入并打无 v 标签）。
   - 偶发反向归并（兜底）：若某平台分支在周期内产生了独立提交需合回线性 dev，采用 K 路分支队列拓扑保序归并（绝不打乱单分支内部父子顺序，按单调时间戳与 server -> web -> 各端 -> docs/meta 契约序交织重放），禁止全局裸时间戳排序。
```
