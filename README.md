<p align="center">
  <a href="https://muziko.me"><img src="server/web/icon.svg" width="96" height="96" alt="Muziko 众乐乐"></a>
</p>

<h1 align="center">Muziko · 众乐乐</h1>

<p align="center">独乐乐 · 不如众乐(yuè)乐(lè)</p>

<p align="center">
  <a href="https://github.com/Yonsm/Muziko/releases/latest"><img src="https://img.shields.io/github/v/release/Yonsm/Muziko?label=Release&amp;color=e11d48" alt="最新版本"></a>
  <a href="https://github.com/Yonsm/Muziko/actions/workflows/check.yml"><img src="https://img.shields.io/github/actions/workflow/status/Yonsm/Muziko/check.yml?branch=main&amp;label=CI" alt="CI 状态"></a>
  <a href="#多端应用"><img src="https://img.shields.io/badge/Go-1.24%2B-00add8" alt="Go 1.24+"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-blue" alt="MIT 许可证"></a>
</p>

<p align="center">
  <a href="https://muziko.me">产品主页</a>
  · <a href="https://github.com/Yonsm/Muziko/releases/latest">版本下载</a>
  · <a href="#快速开始">快速开始</a>
  · <a href="#启动参数">启动参数</a>
  · <a href="#访问鉴权">访问鉴权</a>
  · <a href="#多端应用">多端应用</a>
  · <a href="#远程服务">远程服务</a>
  · <a href="#相关文档">相关文档</a>
  · <a href="https://github.com/Yonsm/Muziko/issues">问题反馈</a>
</p>

Muziko（源自世界语 *muziko*「音乐」，寄托「世界大同，音律相融」的愿景与初心；中文名「众乐乐」化用自《孟子·梁惠王下》「独乐(yuè)乐(lè)，不如众乐(yuè)乐(lè)」）是纯 Go 编写的自托管个人音乐服务，内嵌单页 Web PWA；同时通过 `server/cmd/muziko-capi` 向 Apple、Android、Linux、Windows 原生客户端提供进程内共享内核，并支持原生客户端随时切换连接远程 Muziko Server（CLI 服务或 Android Daemon）。

## 重要声明

Muziko 不提供、不托管、不分发任何音视频内容：在线地址由各平台在运行时返回，内置清单仅为公开流与 RSS 的可选入口。账号与会员权益由用户自行提供，无会员则无法播放会员内容，本项目不含任何绕过付费的实现。详见[免责声明](DISCLAIMER.md)。

## 特性

- **单二进制服务**：`CGO_ENABLED=0` 静态编译，启动按内存和 CPU 自动适配常规 / 低内存档位（Linux ≤768 MB 或单核自动降档）。
- **内置核心 + 远程服务双模**：四端原生 App 默认通过进程内 FFI/JNI 运行内置核心（零端口、离线可用），也支持在「关于 → 核心服务」一键切换连接远程 Server，共享远端曲库、会员与下载能力，并可直达远程 Web 页面。
- **本地曲库**：支持 `mp3/flac/m4a/aac/ogg/opus/wav/ape` 与软链接，纯 Go 读取内嵌标签、封面及同目录 `.lrc` 歌词，支持手动重扫、下载去重入库与曲库文件删除（修改曲库仅主用户 `/` 可用）。
- **动态音源引擎（`sources.json`）**：在线音乐、电台与播客统一由声明式 `sources.json` 驱动（支持 `-tags no_sources` 剔除内置源），默认按 `library → online → podcast → radio` 排列并由顶层 JSON 键顺序决定页签顺序；支持节点级 `disabled` 开关、草稿预览与排序删除、一键默认重置、直编与天书脱敏导出、`include`/`import` 组合继承，并可在「曲库」或「我的」搜索框粘贴配置链接、JSON 或天书（裸 Base16384 压缩串）实时热重载。
- **在线音乐、歌单、播客与电台**：支持官方榜单、声明式在线/云端歌单浏览与跨平台单向推送（自定义歌单、曲库目录/全库及源歌单直推）、聚合搜索、跨源兜底、扫码 / WebView / Cookie 会员授权、播客单集与频道离线下载，以及粘贴 RSS / 音频流 / 清单链接解析收藏与断点续播。
- **三类统一数据迁移**：用户数据（`muziko.json`）、平台账号（`muziko.vip`）与动态音源（`muziko.src`）彻底解耦独立收口，统一支持天书/JSON、局域网三合一双向扫码页（`/t/{token}`）、原生端 `muziko://` 一键拉起自动导入，以及在「曲库」或「我的」搜索框直接粘贴三类数据或链接导入。
- **直连优先 + 自动代理**：音频和封面默认客户端直连，失败自动回退服务端流式转发。
- **Web PWA 与协议插件**：双色系自动外观 + 5 套主题（瓷白 / 暗夜 / 翠微 / 森夜 / 素笺）、中英双语、离线外壳与键盘快捷键（`Space`、`←/→`、`Shift+←/→`、`Ctrl/⌘+↑/↓`、`M`、`L/Q`、`F`、`/`、`Esc`）；内置按需启用的 [R1](https://github.com/shj4588/Phicomm_R1_XiaoZhi_Client) 音箱兼容插件（`-r1`）与 MCP 协议插件（`-mcp`）。
- **全端检查更新**：服务端提供 `GET /api/update` 与 C-ABI `check_update`（`latest.json` 与 GitHub Releases 双源容错，按平台/架构/包形态匹配产物）；Web、Android（含 TV）、Apple、Linux、Windows 均有静默红点提示与更新弹窗，Android 支持 APK 校验安装，Windows 支持单文件 `.exe` 经 SHA-256 校验原地替换。
- **多端统一交互**：
  - **点击曲目行**：榜单、曲库、歌单、收藏、历史与播客单集直接替换队列从第 N 首连播；在线搜索结果单曲插播（保原队列，插到下一位立即播放）；电台仅播放当前单台；点击正在播放的行进入播放页，暂停态直接恢复播放。
  - **顶栏三横菜单与行尾 `…`**：顶栏与队列收口为三横（`☰`）菜单（刷新列表、播客/电台随机播放、中英文拼音升降序），内容行统一行尾 `…` 更多菜单与双层叠卡样式。
  - **播客频道 `▶`**：进入频道并优先从上次播放且未听完的单集续播，否则播放最新未听一集。
  - **底部播放条**：按钮顺序固定为 `歌词 | 队列 | ⏮ | ▶ | ⏭ | ♡ | 循环 | 倍速 | 定时 | 静音 | 音量`（仅桌面端显示静音与音量），按可用宽度依次收起 `音量 → 定时 → 倍速 → 循环 → 收藏 → 歌词`，保底保留 `队列 + 3 键主播控`；空队列时点击 `▶` 自动播放当前页内容（电台播首台，播客频道页进入首频道续播），仅列表为空时置灰禁用。

## 快速开始

在 **[最新版下载页](https://github.com/Yonsm/Muziko/releases/latest)** 的 **Assets** 中可直接下载各端安装包或服务端单二进制（附 `SHA256SUMS.txt` 校验），服务端二进制包括：

- Linux：`muziko-server-linux-amd64`、`muziko-server-linux-arm64`、`muziko-server-linux-armv7`、`muziko-server-linux-mipsle`（OpenWrt / 小米路由器等软浮点 MIPS）
- macOS / Windows：`muziko-server-macos-arm64`、`muziko-server-macos-amd64`、`muziko-server-windows-amd64.exe`、`muziko-server-windows-arm64.exe`

或从源码编译运行（多端统一构建入口为根目录 `bash build.sh`）：

```sh
make -C server build
./server/muziko -music /path/to/Music

# 启用路径令牌鉴权（单令牌 / 多令牌，第 1 个为主权限 admin，其余为只读成员）
./server/muziko -music /path/to/Music -token mySecret
./server/muziko -music /path/to/Music -token adminSecret,friend1Secret,friend2Secret

# 交叉编译多架构（dist/）
make -C server cross
```

默认监听 `:8100`。若当前目录、家目录或程序目录存在 `ssl.crt` 与 `ssl.key`（或通过 `-crt`/`-key` 指定），自动以 HTTPS 启动。未配置 `-token` 且监听非本机回环地址时，启动日志会打印安全提醒。

## 启动参数

支持单横线或双横线参数，`./muziko -h` 查看当前版本与默认值：

| 参数 | 默认值 | 说明 |
| --- | --- | --- |
| `-bind` | `:8100` | 监听地址或纯端口（如 `8888` 自动补为 `:8888`），支持 IPv4/IPv6 |
| `-crt` / `-key` | 自动查找 | HTTPS 证书与私钥（`ssl.crt` / `ssl.key`） |
| `-token` | 空 | 路径令牌鉴权：`adminTok[,tok2,tok3]`（第 1 个为主权限，其余只读，全端走 `/<token>/...`） |
| `-data` | `<配置目录>/Muziko` | 数据目录 |
| `-music` | 自动查找 | 本地曲库目录（未找到则创建 `~/Music`） |
| `-cache` | `16`（低内存 `6`） | 内存 LRU 上限（MB） |
| `-clients` | `8`（低内存 `4`） | 并发配额基数（当前用于约束下载并发上限 `min(2, clients-1)`） |
| `-index` | `20000`（低内存 `10000`） | 本地曲库最大索引数 |
| `-workers` | `4`（低内存 `2`） | 在线音源并发上限 |
| `-r1` | 关闭 | 启用斐讯 R1 音箱兼容路由插件 |
| `-mcp` | 关闭 | 启用 MCP 协议服务插件（设置 `MCP_ENDPOINT` 环境变量时自动启用） |
| `--encode` | — | 将 `sources.json` 文件或 JSON 字符串编码为裸 Base16384 天书并退出 |
| `--decode` | — | 将裸 Base16384 天书解码并格式化输出 JSON 后退出 |

### 编译裁剪（`-tags`）

默认编入内置 `sources.json` 与全部核心模块，可通过反向标签按需剔除：

- `no_sources`：剔除内置默认 `sources.json`（仅保留本地曲库与热重载能力，运行期仍可通过 `<dataDir>/muziko.src` 或粘贴链接加载音源）
- `no_store`：剔除进程内用户存储 `store`（CLI 与 `app-daemon` 默认启用）
- `no_svr`：剔除 HTTP 服务，自动排除依赖它的 `web`、`r1` 与 `mcp`（四端原生 App 默认启用）
- `no_web` / `no_r1` / `no_mcp`：分别剔除内嵌 Web PWA、R1 兼容接口或 MCP 协议插件
- `no_tls`：默认忽略上游 HTTPS 证书校验（用于根证书过期的老旧 32 位 Android TV 等环境）

```sh
(cd server && go generate ./web && go build -tags "no_store,no_sources,no_r1" -o muziko ./cmd/muziko)
```

## 目录数据

- **查找顺序**：`-music` / `-crt` / `-key` 按「参数 → 当前目录 → 家目录 → 程序目录」查找；数据目录按「`-data` → 系统配置目录 `Muziko/` → 程序目录 → 当前目录」解析。
- **`muziko.json`**：全端通用的扁平个人数据（歌单、收藏、历史、队列、进度、偏好）；多令牌模式下非主令牌存为 `<token>.muziko.json`。Web 端默认存 `localStorage`，可在设置中通过 `/rpc/userdata_get` 与 `/rpc/userdata_put` 同步或导入导出。
- **`muziko.cfg`**（原生端可选）：各端设备本地配置（本地曲库目录、窗口尺寸、菜单栏图标等，不同步；Android 使用系统 `SharedPreferences`）。
- **`muziko.vip`**：与 `muziko.json` 同目录（`0600`），由 Go 内核单独存放平台会员凭据，不随个人数据导出。
- **`muziko.remote`**（原生端可选）：记录远程服务连接地址（`0600`），切换回内置核心时自动清除。
- **`muziko.src`**（可选）：放在配置目录中（`0600`），覆盖或通过 `include`/`import` 组合内置、本地与远程在线音乐、电台和播客配置；支持在「曲库」或「我的」搜索框粘贴 `http(s)://` 链接、JSON 或天书实时热更新（未声明 `include`/`import` 时默认追加合并）。
- **`muziko.cache`**（自动生成）：本地曲库增量索引缓存，可随时删除重建。

## 访问鉴权与接口

配置 `-token` 后启用纯无状态**路径前缀鉴权**（彻底摆脱 HTTP Basic Auth 在 iOS PWA 中的兼容问题，无登录页、无 Cookie、无 302）：

- **配置语法**：`-token adminTok,friend1Tok,friend2Tok`（逗号分隔，禁止含 `/` 或 `.`）。
  - **全端统一前缀**：开启 `-token` 时，所有请求均以 `/<token>` 开头（Web / iOS PWA 直接访问 `https://host/<token>`，服务端动态生成对应 `start_url` 的 `manifest.webmanifest`；R1 音箱填 `http://host:8100/<token>/index.json`）；未携带有效令牌直接返回 `401`。
  - **权限边界**：**第 1 个令牌为 admin（主权限）**，可管理共享会员凭据（`muziko.vip`）、热更新音源配置及修改本地曲库（重扫、下载、删除），个人数据读写 `muziko.json`；**其余令牌为只读成员**，共享已解锁的播放能力，写操作返回 `403`，个人数据按 `<token>.muziko.json` 隔离。
- **核心端点**（剥离 `/<token>` 前缀后核心单层端点 + 更新接口 + 静态外壳）：
  - `GET/POST /rpc/{op}`：Web 与原生远程核心共用的统一控制/数据口；
  - `GET /api/update`：全端统一检查更新接口（`latest.json` + GitHub Releases 双源容错与产物匹配）；
  - `GET/POST /t/{token}`：局域网双向数据迁移临时页（5 分钟有效，不暴露永久令牌）；
  - `GET /pic?file=<rel>`：本地音频内嵌封面图；
  - `GET /lib/<rel>`：本地曲库音频流（支持 Range）；
  - `GET /net/<...>`：远程流代理（单段为电台/播客流，两段 `/net/<src>/<rid>` 为在线曲目直链/代理）；
  - 可选协议插件：R1 音箱兼容路由（`api/r1.go`，`-r1` 开启、`-tags no_r1` 剔除）与 MCP 协议服务（`api/mcp.go`，`-mcp` 或 `MCP_ENDPOINT` 开启、`-tags no_mcp` 剔除）。
- **公网提醒**：所有响应附带 `Referrer-Policy: no-referrer` 防止令牌外泄；远端流代理校验 `http/https` 协议、拦截本机回环与云元数据。对外网暴露时请务必配置 `-token` 与 HTTPS。

## 部署

内置脚本支持自动探测 `systemd` / `OpenWrt` / `miwifi`，也支持经 ADB 部署 Android 与 R1 守护服务：

```sh
bash server/deploy.sh root@host 密码 [音乐目录]
```

## 多端应用

各原生播放器均通过 `server/cmd/muziko-capi`（`-tags no_svr`）进程内调用 Go 内核，同时支持切换连接远程 Server；Android 另提供独立 `app-daemon` 在手机/盒子端运行完整 HTTP 服务。平台说明见各自子目录：

| 平台 | 状态 | 形态与技术栈 | 核心运行模式 | 文档 |
| --- | --- | --- | --- | --- |
| Server | 已验收 | 纯 Go 静态单二进制（CLI + 内嵌 Web PWA） | 独立 HTTP(S) 服务端（`-tags no_store`） | [server/README.md](server/README.md) |
| Android | 已验收 | `app-daemon`（众乐源 / Muzikon 内嵌服务）+ `app-player`（纯 Kotlin，含 TV） | Daemon 提供 HTTP 服务；Player 内置 JNI + 可连远程 Server | [android/README.md](android/README.md) |
| Apple | 已验收 | macOS 14+ / iOS 16+ / iPadOS 16+（Swift 6 + SwiftUI） | 内置 FFI 核心 + 可连远程 Server | [apple/README.md](apple/README.md) |
| Linux | 已验收 | GTK4 + Vala + GStreamer + MPRIS2（`.deb` / AppImage） | 内置 C-ABI 核心 + 可连远程 Server | [linux/README.md](linux/README.md) |
| Windows | 已验收 | Win32 + Direct2D + Media Foundation + SMTC（x64 / ARM64 便携版，全面对齐 macOS 交互/主题并支持单文件原地更新） | 内置 C-ABI 核心 + 可连远程 Server | [windows/README.md](windows/README.md) |

## 远程服务

Apple、Android（`app-player`）、Linux、Windows 四端原生 App 默认运行**内置核心**（无需启动服务端），也支持随时切换连接到任意远程 Muziko Server（包括电脑/NAS/路由器上的 CLI Server，或旧手机/盒子上运行的 Android `app-daemon`）：

1. **切换入口**：打开应用内 **「关于 / 应用信息」→「核心服务」→ 点击「切换」**。
2. **输入地址**（支持 `[http://]host:port[/<token>]` 格式，省略协议默认补全 `http://`，留空确定即切回内置核心）：
   - 无鉴权：`http://host:8100`（可省略协议写成 `host:8100`）
   - 令牌鉴权：`http://host:8100/<token>`
3. **运行机制与体验**：
   - **透明转发**：原生 App 自身不开启监听端口，由 Go CAPI 统一将业务请求通过 `GET/POST /rpc/{op}` 与 `GET /pic` 转发至远端 Server，自动共享远端曲库、已登录会员与下载入库能力（权限遵循远端主/只读令牌边界）。
   - **状态与直达**：远程模式下「应用信息」展示当前连接模式、远端运行时长与可点击的 **「远程网页 ↗」** 链接（自动携带对应账号路径）；同时隐藏本机曲库目录切换入口，避免误操作。
   - **持久化与离线容错**：连接地址以 `0600` 权限保存在本地配置目录 `muziko.remote`，重启自动恢复；远端离线或慢连时提供超时降级、重试与一键切回内置核心。收藏、歌单、历史与播放进度保留在本机，切回内置核心不丢失。

## 第三方组件

| 组件 | 用途 | 许可证 |
| --- | --- | --- |
| [hls.js](https://github.com/video-dev/hls.js) | Web 端 HLS 播放（运行时按需加载） | Apache-2.0 |

客户端使用各平台系统框架（GTK4 / GStreamer / SwiftUI / Win32 / Android Framework），随系统分发，不随本项目再分发。

## 相关文档

- [产品定位](docs/PRODUCT.md)：产品定位、设计原则与核心能力边界
- [系统架构](docs/ARCHITECT.md)：单核多端架构、分支拓扑与发布策略
- [数据规范](docs/CONTRACT.md)：`muziko.json` 数据模型与 HTTP / C-ABI 接口契约
- [设计规范](docs/DESIGN.md)：主题体系、全端 24×24 图标规范、按钮组件与交互约定
- [音源配置](docs/SOURCE.md)：声明式 `sources.json` 语法、热重载与天书编解码
- [插件扩展](docs/PLUGIN.md)：外部签名/远程适配、HTTP 路由插件与编译期裁剪
- [安全说明](docs/SECURITY.md)：音源信任边界、公网部署与软链接注意事项
- [更新日志](CHANGELOG.md)：各模块核心变更记录

## 许可证

[MIT](LICENSE) © 2026 Yonsm，使用前请阅读[免责声明](DISCLAIMER.md)。
