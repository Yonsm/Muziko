# 数据与接口规范

> 本文约定各端的数据存储格式、CLI 参数、编译开关、安全下载与核心 HTTP / [R1](https://github.com/shj4588/Phicomm_R1_XiaoZhi_Client) 兼容契约。  
> 配套文档：[产品与设计原则](./PRODUCT.md) · [架构总览](./ARCHITECT.md) · [设计规范](./DESIGN.md) · [音源配置](./SOURCE.md) · [插件与扩展](./PLUGIN.md) · [安全说明](./SECURITY.md)

## 一、数据存储与目录规范

### 1. 数据分类

| 类别 | 位置 | 内容 | 跨端互通 |
| --- | --- | --- | --- |
| **用户存储（`user_store`）** | `<UserConfigDir>/Muziko/muziko.json`（只读成员为 `<token>.muziko.json`） | 歌单与收藏、历史、队列、进度、搜索历史、偏好（不含平台 Cookie）；Go 核心由 `server/store` 维护 | 全端统一扁平 JSON |
| **会员存储（`vip_store`）** | `<UserConfigDir>/Muziko/muziko.vip`（`0600`） | 各平台会员 Cookie 与昵称/VIP 标识，由 Go 核心独占读写并热刷新在线源，支持 `login.refresh` 声明式单飞自动续期并增量原子写回 | 主权限管理、全员共享；不写入 `muziko.json`，独立迁移（只读成员返回 `403`） |
| **音源配置** | `<UserConfigDir>/Muziko/muziko.src`（`0600`，可选） | 覆盖或通过 `include`/`import` 组合内置、本地与远程音源规则，以顶层 JSON 键顺序控制全端页签排位与显隐；支持运行期热重载 | 服务端 / 内置核心生效 |
| **设备配置（`config_store`）** | `<UserConfigDir>/Muziko/muziko.cfg`（Android 存 `SharedPreferences`） | 本地曲库目录、窗口尺寸、托盘/菜单栏行为等 | 不同步 |
| **远程地址（`muziko.remote`）** | `<UserConfigDir>/Muziko/muziko.remote`（`0600`，原生端可选） | 记录远程 Server 地址，切回内置核心时自动清除 | 不同步 |
| **运行缓存** | 内存 LRU（`-cache`）与 `<dataDir>/muziko.cache`；封面磁盘缓存（Windows `<dataDir>/muziko.cover/`、macOS `~/Library/Caches/<bundleId>/`、Linux `~/.cache/muziko/`） | 搜索、榜单、直链、歌词、封面与曲库增量索引快照 | 内存重启清空；磁盘缓存可随时删除重建 |

### 2. 跨平台基目录

| 平台 | 用户数据目录 |
| --- | --- |
| macOS | `~/Library/Application Support/Muziko/` |
| Linux | `$XDG_CONFIG_HOME/Muziko/` 或 `~/.config/Muziko/` |
| Windows | `%AppData%\Muziko\` |
| Android | `context.filesDir/Muziko/` |
| 路由器 / NAS | 无用户目录时回退 `<bin>/` |

CLI 与 Windows 桌面端支持便携探测：程序目录存在 `muziko.json` 时直接以 `<bin>/` 为数据目录，否则回退上表系统配置目录；`Music/` 与 `ssl.crt` 在 CLI 按显式参数 →（显式 `-data` 目录）→ `<bin>/` → `<dataDir>/` → 用户目录查找，`Music/` 在 Windows 按 `<exeDir>\Music` → `<dataDir>\Music` → 系统音乐目录查找；macOS / Linux 桌面与移动端直接使用系统配置目录与系统音乐目录。

Web 端数据存在浏览器 `localStorage`，可通过 `/rpc/userdata_get` 和 `/rpc/userdata_put` 与服务端 `muziko.json` 手动同步，或直接导入导出同格式 JSON 文件。同浏览器内多令牌共用同一份 `localStorage`。

### 3. `muziko.json` 扁平格式

没有外层版本号或包装对象，所有键都在顶层；各端写入时**必须原样保留未知键**，并采用临时文件 + `fsync` + 原子替换落盘。

| 键 | 类型 | 说明 |
| --- | --- | --- |
| `theme` / `tab` / `mine_tab` / `sort` | string | 主题（`auto/porcelain/obsidian/gold-auto/paper/gold/mint-auto/mint/forest`）、当前页签、「我的」子页与曲库/歌单排序偏好（`""/title/title_desc/artist/artist_desc`） |
| `volume` / `play_mode` / `speed_idx` / `quality` / `proxy` | mixed | 音量（`0–1`）、循环模式（`list/single/shuffle/order`）、倍速索引（`0–3`）、音质（`128k/320k/lossless`）、全局服务代理开关（`"1"`） |
| `playlists` | object[] | **统一收藏与歌单**：内置 `id` 为 `fav`（音乐收藏）、`podcast`（播客频道与分集收藏）、`radio`（电台收藏）及自定义歌单；每项 `{id, name, updatedAt, items}` |
| `history` | Track[] | 最近播放（上限 100） |
| `progress` | object | `{key: {position, duration, played?, updatedAt}}`，单位秒（上限 200；播客播完置 `played: true` 且 `position: 0`，续播读取时归零） |
| `queue` | object | `{queue: Track[], index, time}`（上限 500） |
| `search_hist` / `podcast_hist` / `radio_hist` | string[] | 各模块搜索历史 |
| `online_source` / `podcast_source` / `podcast_country` / `radio_source` / `radio_country` | string | 各模块记忆的来源与地区偏好 |

**通用约束**：

- `Track` 核心字段为 `key`、`kind`（`library/online/podcast/radio`）、`title`、`url`，其余元数据按需填写并省略空值。
- 同源地址存相对路径（`/lib/...`、`/net/...`），本地曲库封面统一用 `/pic?file=<urlencoded>`，避免导出文件带出内网主机地址。
- 本地曲库校验相对路径禁止 `..` 穿越，但**刻意支持目录与文件软链接**（扫描、播放、封面提取与删除均按软链接语义处理），方便 NAS / 桌面跨盘挂载。
- `muziko.json`、`muziko.vip`、`muziko.src` 三份文件完全解耦；数据迁移按用户数据（`user`）、平台账号（`vip`）与动态音源（`sources`）三类独立执行，统一支持天书/JSON、局域网双向扫码页（`/t/{token}`，读后消费可连续传输）、原生端 `muziko://` 一键导入及曲库/我的搜索框零结果直粘导入。多令牌模式下，仅主权限（第 1 个 `-token`）可管理与迁移 `muziko.vip`/`muziko.src` 及修改本地曲库（只读成员返回 `403`），只读成员数据按 `<token>.muziko.json` 隔离。

### 4. 数据清理与零残留边界

Muziko 坚持不留系统痕迹：所有数据、配置、缓存与协议注册均集中收口；执行桌面端「彻底清理」后会清空全部应用产物并直接退出，**不留系统残留，且绝不触碰用户本地曲库文件**。

| 平台 | 清空数据（重置个人数据，不删文件） | 彻底清理（清除全部应用数据与系统痕迹并退出） |
| --- | --- | --- |
| **Windows** | 重置 `muziko.json` 为初始空状态 | 白名单删除数据目录下 `muziko.json`、`*.muziko.json`、`muziko.json.corrupt.*`、`muziko.cfg`、`muziko.vip`、`muziko.src`、`muziko.cache`、`muziko.remote`、`muziko.cover/`（保留 `Music/` 与同目录其他文件；非便携目录为空时移除空目录），并删除注册表 `HKCU\Software\Classes\muziko` |
| **macOS** | 同上（重置 `muziko.json`） | 删除 `~/Library/Application Support/Muziko/`、清除 `UserDefaults`（`~/Library/Preferences/<bundleId>.plist`）并删除 `~/Library/Caches/<bundleId>/` |
| **Linux** | 同上（重置 `muziko.json`） | 删除 `~/.config/Muziko/`（或 `$XDG_CONFIG_HOME/Muziko/`）与 `~/.cache/muziko/` |
| **iOS / Android** | 同上（重置 `muziko.json`） | 由系统卸载或系统应用信息页清理沙盒 |
| **Web** | 清除浏览器 `localStorage` 用户数据键 | 清除站点数据即可（不删服务端文件） |

## 二、命令行参数与模块开关

| 参数 | 默认 | 说明 |
| --- | --- | --- |
| `-bind` | `:8100` | 监听地址或纯端口（默认双栈；纯端口如 `8888` 自动补 `:8888`） |
| `-music` | 自动查找 | 本地曲库目录（显式参数 > 显式 `-data` > 程序目录 > 数据目录 > 用户目录 查找 `Music`，缺失回退 `~/Music`） |
| `-crt` / `-key` | 自动查找 | HTTPS 证书与私钥（同 `-music` 顺序查找 `ssl.crt`；仅传其一时自动配对同目录同名/默认文件或作单文件 PEM） |
| `-token` | 空 | 路径令牌鉴权：`admin_token[,token2,token3]`（第 1 个为主权限，其余只读，全端走 `/<token>/...`） |
| `-data` | 自动查找 | 数据目录（`-data` > 程序目录存在 `muziko.json` 时直接用程序目录 > `<配置目录>/Muziko`，缺失回退 `<配置目录>/Muziko`） |
| `-clients` / `-workers` | `8` / `4` | 并发配额基数（约束下载并发 `min(2, clients-1)`）与在线源并发上限（低内存默认 `4` / `2`） |
| `-cache` / `-index` | `16` / `20000` | 内存 LRU 上限（MB）与本地曲库索引上限（低内存默认 `6` / `10000`） |
| `-r1` / `-mcp` | 关闭 | 按需启用斐讯 R1 兼容路由插件或 MCP 协议插件（设 `MCP_ENDPOINT` 时自动开启 MCP） |
| `--encode` / `--decode` | — | 将 `sources.json` 编解码为裸 Base16384 天书并退出 |

### 编译期模块裁剪（`-tags`）

- 默认编入内置 `sources.json` 与全部核心模块，可用反向标签按需剔除：
  - `no_sources`：剔除内置默认 `sources.json`（保留本地曲库与热重载能力）
  - `no_store`：剔除进程内 `server/store`（CLI 与 Android Daemon 默认启用）
  - `no_svr`：剔除 HTTP 服务，连带排除 `web`、`r1`、`mcp`（四端原生 App 默认启用）
  - `no_web` / `no_r1` / `no_mcp`：分别剔除内嵌 Web PWA、R1 兼容插件或 MCP 插件
  - `no_tls`：忽略上游 HTTPS 证书校验（用于根证书过期的老旧 32 位 Android TV 等环境）
- 曲库、在线、电台、播客模块的显隐与顺序由当前生效的 `sources.json` 顶层 JSON 键顺序（默认 `library → online → podcast → radio`）决定，通过 `/rpc/health` 的有序 `sources` 数组下发给全端。
- 原生 App 内嵌 C-ABI（`MuzikoInvoke`）通过 `store_get` / `store_set` / `store_mutate` / `store_export` / `store_import` / `store_flush` 读写 `muziko.json`（保留未知键、冷热分级防抖与无变更去重异步落盘，导入/清空/退出同步落盘）；其中 `store_mutate` 支持 `toggle_fav`（音乐写 `fav`、播客单集写 `podcast`、电台走频道收藏）与 `move_playlist`（仅排自定义歌单，越界钳位且拒绝内置 ID）。

## 三、在线曲目下载入库规则

- **前置条件**：`library` 与在线模块均启用，且下载并发未满（上限 `min(2, max(1, MaxClients-1))`，满载返回 `503`）；批量下载前可用 `download_check`（单次上限 500 条，只读成员返回 `403`）按内存索引跳过已存在曲目。
- **格式校验**：单次超时 5 分钟、上限 300 MB；校验 `Content-Length` 与非空；落盘前优先按前 16 字节音频魔数判扩展名，未命中再回退 Content-Type 与 URL 后缀。
- **落盘入库**：平铺写入 `<Music>/<歌手> - <歌名>.<扩展名>`（无歌手用 `<歌名>.<扩展名>`，清理非法字符并按 UTF-8 截断至 ≤ 200B），支持软链接曲库目录，先写临时文件确认无覆盖后原子重命名、回填修改时间并增量入库写回 `muziko.cache`，目标已存在返回 `409`。
- **平台支持**：全平台统一支持下载入库，原生端可通过 C-API `cancel_downloads` 实时取消在途下载。

## 四、R1 兼容契约与核心端点

启用 `-r1` 后，Muziko 保持对 [R1](https://github.com/shj4588/Phicomm_R1_XiaoZhi_Client) 客户端（`PlayerBridge.loadIndex`）的零改动兼容，R1 端将 `http://<host>:8100/index.json`（配置了 `-token` 时加 `/<token>` 前缀）填入音乐源即可。

### `/index.json` 响应约定

```json
{
  "base": "",
  "source": "muziko",
  "updatedAt": "2026-11-23T08:00:00Z",
  "onlineFrom": 1188,
  "localCount": 1188,
  "onlineCount": 0,
  "radioCount": 95,
  "tracks": [
    { "src": "local", "title": "晴天", "artist": "周杰伦", "album": "", "file": "周杰伦/晴天.mp3", "url": "http://host:8100/lib/..." }
  ],
  "radios": [
    { "key": "radio:<b64>", "src": "radio", "name": "Hit FM", "url": "http://host:8100/net/<b64>" }
  ]
}
```

- `tracks` 中本地曲目在前、`onlineFrom` 标出本地曲目数；单源需控制在 4 MB / 10 秒内。

### 核心 HTTP 端点（启用 `-token` 时统一前缀 `/<token>`）

| 端点 | 用途 |
| --- | --- |
| `GET/POST /rpc/{op}` | 与本机 C-ABI 一致的统一业务 RPC（写操作仅允许 `POST`）：`health`、`about`、`check_update`、`library`（含零结果后置迁移导入）、`library_delete`、`rescan`、`search`（支持 `offset` 分页与 `hasMore`）、`boards`、`board`、`playlists`、`playlist`（`offset=0 && limit>100` 自动翻页至 500 首上限）、`playlist_export*`、`url`（支持 `next` 延时 5 秒预取下一首）、`lyric`、`pic`、`download`、`download_check`、`radios*`、`podcasts*`、`podcast`、`sources`、`vip*`、`transfer_*`、`userdata_get`、`userdata_put`（本机 C-ABI 另有 `cancel_downloads`） |
| `GET /api/update` | 全端统一检查更新接口（`latest.json` + GitHub Releases 双源容错，按平台/架构/包形态匹配目标产物并返回版本号、更新日志与校验信息） |
| `GET/POST /t/{token}` | 局域网三合一双向数据迁移临时页面（5 分钟有效，读后消费支持连续传输，不暴露永久令牌） |
| `GET /pic?file=<rel>` | 本地曲库内嵌封面字节提取 |
| `GET /lib/<rel>` | 本地曲库音频文件流（支持 `Range` 断点续传） |
| `GET /net/<b64>` / `GET /net/<source>/<rid>` | 电台/播客流代理与在线音乐直链 302 或 `?proxy=1` 同源流式代理 |
| `GET /manifest.webmanifest` | 动态 PWA 清单（携带路径令牌时自动重写 `id`/`start_url`/`shortcuts`） |
| `GET /index.json` / `/online.json` / `/r/*` / `/api/search\|url\|lyric` | R1 音箱兼容插件（`api/r1.go`，运行期 `-r1` 开启，`-tags no_r1` 剔除） |
| MCP 端点 | MCP 协议服务插件（`api/mcp.go`，运行期 `-mcp` 或 `MCP_ENDPOINT` 开启，`-tags no_mcp` 剔除） |
