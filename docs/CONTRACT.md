# 数据与接口规范

> 本文约定 Muziko 各端的数据存储格式、CLI 参数、模块开关、安全下载与 [R1](https://github.com/shj4588/Phicomm_R1_XiaoZhi_Client) 兼容契约。  
> 配套文档：[产品与设计原则](./PRODUCT.md) · [架构总览](./ARCHITECT.md) · [设计规范](./DESIGN.md) · [音源配置](./SOURCE.md) · [插件与扩展](./PLUGIN.md) · [安全说明](./SECURITY.md)

## 一、数据存储与目录规范

### 1. 数据分类

| 类别 | 位置 | 内容 | 跨端互通 |
| --- | --- | --- | --- |
| **用户存储（`user_store`）** | `<UserConfigDir>/Muziko/muziko.json`（只读成员为 `<token>.muziko.json`） | 歌单与收藏、历史、队列、进度、搜索历史、偏好（不含平台 Cookie）；Go 核心由 `server/store` 维护 | 全端统一扁平 JSON |
| **会员存储（`vip_store`）** | `<UserConfigDir>/Muziko/muziko.vip`（`0600`） | 各平台会员 Cookie 与昵称/VIP 标识，由 Go 核心独占读写并热刷新在线源 | 服务端主权限管理、全员共享；不写入磁盘 `muziko.json`，与用户数据分离独立迁移（仅主权限可用，只读成员返回 `403`） |
| **音源配置** | `<UserConfigDir>/Muziko/muziko.src`（`0600`，可选） | 覆盖或通过 `include`/`import` 组合内置、本地与远程音源规则，可选 `order` 控制全端页签顺序；支持运行期热重载 | 服务端 / 内置核心生效 |
| **设备配置（`config_store`）** | `<UserConfigDir>/Muziko/muziko.cfg`（Android 使用 `SharedPreferences`） | 本地曲库目录、窗口尺寸、托盘/菜单栏行为等 | 不同步 |
| **运行缓存** | 服务端内存 LRU（`--cache`）与 `<dataDir>/muziko.cache`；客户端内存封面缓存 | 搜索、榜单、直链、歌词、封面与曲库增量索引快照 | 内存重启清空；`muziko.cache` 可随时删除重建 |

### 2. 跨平台基目录

| 平台 | 用户数据目录 |
| --- | --- |
| macOS | `~/Library/Application Support/Muziko/` |
| Linux | `$XDG_CONFIG_HOME/Muziko/` 或 `~/.config/Muziko/` |
| Windows | `%AppData%\Muziko\`（便携模式支持 `-data`） |
| Android | `context.filesDir/Muziko/` |
| 路由器 / NAS | 无用户目录时回退程序所在目录 |

Web 端数据存于浏览器 `localStorage`，支持通过 `/rpc/userdata_get` 与 `/rpc/userdata_put` 与服务端 `muziko.json` 手动同步/恢复，或直接导入导出同格式 JSON 文件。同浏览器内多令牌有意共用同一份 `localStorage`（简化实现，并可在切换令牌时便捷同步本地数据）。

### 3. `muziko.json` 扁平格式

无外层版本/包装字段，所有键位于顶层对象；各端写入时**必须原样保留未知键**，并采用临时文件 + `fsync` + 原子替换落盘。

| 键 | 类型 | 说明 |
| --- | --- | --- |
| `theme` / `tab` / `mine_tab` / `sort` | string | 主题（`auto/porcelain/obsidian/mint-auto/mint/forest/paper`）、当前页签、「我的」子页与曲库/歌单排序偏好（`""/title/title_desc/artist/artist_desc`） |
| `volume` / `play_mode` / `speed_idx` / `quality` / `proxy` | mixed | 音量（`0–1`）、循环模式（`list/single/shuffle/order`）、倍速索引（`0–3`）、音质（`128k/320k/lossless`）、全局服务代理开关（`"1"`） |
| `playlists` | object[] | **统一收藏与歌单**：内置 `id` 为 `fav`（音乐收藏）、`podcast`（播客频道与分集收藏）、`radio`（电台收藏），以及自定义歌单；每项 `{id, name, updatedAt, items}` |
| `history` | Track[] | 最近播放（上限 100） |
| `progress` | object | `{key: {position, duration, played?, updatedAt}}`，单位秒（上限 200；播客播完置 `played: true` 且 `position: 0`，续播读取时归零） |
| `queue` | object | `{queue: Track[], index, time}`（上限 500） |
| `search_hist` / `podcast_hist` / `radio_hist` | string[] | 各模块搜索历史 |
| `online_source` / `podcast_source` / `podcast_country` / `radio_source` / `radio_country` | string | 各模块记忆的来源与地区偏好 |

**通用约束**：

- `Track` 核心字段为 `key`、`kind`（`library/online/podcast/radio`）、`title`、`url`，其余元数据按需填写并省略空值。
- 同源地址存相对路径（`/lib/...`、`/net/...`），本地曲库封面统一使用 `/pic?file=<urlencoded>`，避免导出文件泄露内网主机地址。
- 本地曲库校验相对路径禁止 `..` 穿越，但**刻意支持目录与文件软链接**（扫描、播放、封面提取与删除均按软链接语义处理），方便 NAS / 桌面跨目录挂载曲库。
- 平台会员凭据独立保存在同目录 `muziko.vip`（`0600`），与 `muziko.json`、`muziko.src` 三份文件彻底解耦、互不混写；数据迁移按用户数据（`user`）、平台账号（`vip`）与动态音源（`sources`）三类独立执行，统一支持天书/JSON 文本、局域网三合一双向扫码页（`/t/{token}`，读后消费支持连续传输）、原生端 `muziko://` 一键拉起自动导入，以及经 `POST /rpc/library` 搜索框直粘统一收口导入。多令牌模式下，仅主权限（第 1 个 `-token`）可管理与迁移 `muziko.vip`、热更新与迁移 `muziko.src`（经 `POST /rpc/library`、`POST /rpc/sources` 或 `transfer_*`）及修改本地曲库（重扫、下载、删除，只读成员返回 `403`），只读成员共享已解锁播放能力，个人数据按 `<token>.muziko.json` 隔离。
- 原生客户端远程服务连接地址单独保存在同目录 `muziko.remote`（`0600`），经 `/rpc/{op}` 透明转发业务调用。

## 二、命令行参数与模块开关

| 参数 | 默认 | 说明 |
| --- | --- | --- |
| `-bind` | `:8100` | 监听地址或纯端口（默认 IPv4/IPv6 双栈；不含 `:` 如 `8888` 自动补为 `:8888`） |
| `-music` | 自动查找 | 本地曲库目录（参数 > 当前目录 > 家目录 > 程序目录，缺失回退 `~/Music`） |
| `-crt` / `-key` | 自动查找 | HTTPS 证书与私钥（查找顺序同上，文件名 `ssl.crt` / `ssl.key`） |
| `-token` | 空 | 路径令牌鉴权：`admin_token[,token2,token3]`（第 1 个为主权限，其余为只读成员，请求统一走 `/<token>/...`） |
| `-data` | `<配置目录>/Muziko` | 数据目录 |
| `-clients` / `-workers` | `8` / `4` | 并发配额基数（当前约束下载并发 `min(2, clients-1)`）与在线源并发上限（低内存设备默认 `4` / `2`） |
| `-cache` / `-index` | `16` / `20000` | 内存 LRU 上限（MB）与本地曲库索引上限（低内存设备默认 `6` / `10000`） |

### 编译期模块裁剪（`-tags`）

- 默认编入内置 `sources.json` 与全部核心模块；支持反向标签按需排除：
  - `no_sources`：剔除内置默认 `sources.json`（仅保留本地曲库与热重载能力，运行期仍可通过 `<dataDir>/muziko.src` 或 `POST /rpc/library` 热重载配置）
  - `no_store`：剔除进程内统一用户存储 `server/store`（适用于 CLI / Android Daemon）
  - `no_svr`：剔除 HTTP 服务，自动排除依赖它的 `web` 与 `r1`（适用于四端原生 App）
  - `no_web` / `no_r1`：分别剔除内嵌 Web PWA 或 R1 兼容端点
  - `no_tls`：默认忽略上游 HTTPS 证书校验（用于根证书过期的老旧 32 位 Android TV 等环境）
- 在线、电台、播客模块的显隐与顺序由当前生效的 `sources.json`（默认 `online → podcast → radio`，可通过 `order` 自定义）决定，并通过 `/rpc/health` 的有序 `sources` 数组实时下发给全端。
- 原生 App 内嵌 C-ABI（`MuzikoInvoke`）通过 `store_get` / `store_set` / `store_mutate` / `store_export` / `store_import` / `store_flush` 统一读写 `muziko.json`（保留未知顶层键、冷热分级防抖与无变更去重异步原子落盘、导入/清空/退出同步落盘）；其中 `store_mutate` 支持 `toggle_fav`（音乐写入 `fav`、播客单集写入 `podcast`，电台统一走频道收藏）、`move_playlist`（仅调整自定义歌单顺序、越界自动钳位且拒绝内置 ID）等原子变更。

## 三、在线曲目下载入库规则

- **前置条件**：`library` 与在线模块均启用，且下载并发未满（上限 `min(2, max(1, MaxClients-1))`，满载返回 `503`）；批量下载前可通过 `download_check`（单次上限 500 条，只读成员返回 `403`）按内存索引 O(1) 跳过已存在曲目。
- **格式校验**：单次超时 5 分钟、上限 300 MB；校验 `Content-Length` 与非空；落盘前优先按前 16 字节音频魔数识别扩展名，未命中时回退响应 Content-Type 与 URL 后缀。
- **落盘入库**：平铺写入 `<Music>/<歌手> - <歌名>.<扩展名>`（无歌手时为 `<歌名>.<扩展名>`，清理非法字符并按 UTF-8 字节数截断至 ≤ 200B），支持软链接曲库目录，先写临时文件，校验非覆盖后原子重命名、回填修改时间并增量入库与防抖写回 `muziko.cache`，目标已存在返回 `409`。
- **平台支持**：全平台（macOS / Linux / BSD / Windows / Android / iOS）统一支持下载入库，原生端支持经 C-API `cancel_downloads` 实时取消在途下载。

## 四、R1 兼容契约与核心端点

Muziko 保持对 [R1](https://github.com/shj4588/Phicomm_R1_XiaoZhi_Client) 客户端（`PlayerBridge.loadIndex`）的零改动兼容，R1 端将 `http://<host>:8100/index.json` 填入音乐源即可接入。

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

- `tracks` 中本地段在前、`onlineFrom` 显式标出本地曲目数；单源需控制在 4 MB / 10 秒内。

### 核心 HTTP 端点（全员启用 `-token` 时统一前缀 `/<token>`）

| 端点 | 用途 |
| --- | --- |
| `GET/POST /rpc/{op}` | 与本机 C-ABI 一致的统一业务 RPC（写操作仅允许 `POST`）：`health`、`about`、`library`（含曲库搜索框直粘三类天书/JSON/URL/`muziko://` 统一迁移）、`library_delete`、`rescan`、`search`（支持 `offset` 分页与 `hasMore`）、`boards`、`board`、`playlists`、`playlist`（`offset=0 && limit>100` 自动翻页至 500 首上限）、`playlist_export*`、`url`（支持可选 `next` 延时 5 秒预取下一首直链）、`lyric`、`pic`、`download`、`download_check`、`radios*`、`podcasts*`、`podcast`、`sources`、`vip*`、`transfer_*`、`userdata_get`、`userdata_put`（本机 C-ABI 另提供 `cancel_downloads`） |
| `GET/POST /t/{token}` | 局域网三合一双向数据迁移临时页面（5 分钟有效，读后消费支持连续传输，不暴露永久令牌） |
| `GET /pic?file=<rel>` | 本地曲库内嵌封面字节提取 |
| `GET /lib/<rel>` | 本地曲库音频文件流（支持 `Range` 断点续传） |
| `GET /net/<b64>` / `GET /net/<source>/<rid>` | 电台/播客流代理与在线音乐直链 302 或 `?proxy=1` 同源流式代理 |
| `GET /manifest.webmanifest` | 动态 PWA 清单（携带路径令牌时自动重写 `id`/`start_url`/`shortcuts`） |
| `GET /index.json` / `/online.json` / `/r/*` / `/api/search\|url\|lyric` | R1 音箱兼容路由插件（隔离在 `r1.go`，`-tags no_r1` 可完整剔除） |
