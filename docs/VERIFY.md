# 发布前验证规范

> 本文约定 Muziko 的核心回归用例矩阵、全端全自动 AI 巡检案例（视觉 / 点击 / 四大对话框 / Android TV）、六端自动化驱动拓扑与发布前验证 SOP，实现确定性门禁（硬门禁）与全自动 AI 巡检（软门禁）的职责解耦。  
> 配套文档：[产品与设计原则](./PRODUCT.md) · [架构总览](./ARCHITECT.md) · [数据与接口规范](./CONTRACT.md) · [设计规范](./DESIGN.md) · [音源配置](./SOURCE.md) · [插件与扩展](./PLUGIN.md) · [安全说明](./SECURITY.md)

## 一、验证分层、触发节奏与边界

| 阶段 | 触发时机 | 执行方式 | 产出 |
| --- | --- | --- | --- |
| **日常提交** | 每次功能/修复 commit 前 | `bash verify.sh`（默认 `server` + `hygiene`） | 退出码（`0` 放行） |
| **大跨端收口（可选）** | 修改 `server/` 核心 RPC / C-ABI 或 UI 交互并同步六端合入前 | 新开独立干净会话执行本 SOP | 对话内放行报告（不入库） |
| **发版封板（必跑）** | 代码 commit 与 `CHANGELOG.md` 收齐，**拆回 6 分支 / 执行 `version.sh` / 触发 `release.yml` 之前** | 新开独立干净会话，发送「按 `docs/VERIFY.md` 做发布前验证」 | 对话内放行报告（不入库） |

- **测试隔离**：所有自动化单测与全端 AI 巡检均使用临时隔离数据目录（`$TMP_DIR`）与本地测试音频 Fixture，与用户真实数据及线上音源网络隔离；真实线上音源连通性、物理扬声器输出与系统物理媒体键归入最终抽查清单。
- **零重依赖**：不引入 Playwright / Appium / `node_modules`，保持 `server/web/` 零构建依赖；全端自动化统一基于系统原生 CLI（浏览器 Headless、`osascript`/`screencapture`、`xcrun simctl`、`adb`/`uiautomator`、VMware `vmrun`）+ AI 多模态截屏巡检。
- **分支边界**：`verify.sh` 归属 `meta` 分支（与 `build.sh` 并列），`.github/workflows/check.yml` 归属 `server` 分支；`check.yml` 保持在单分支 `server` 下独立可运行，不强依赖 `verify.sh`。

## 二、P0 / P1 核心功能与契约用例矩阵（26 项）

验证层级：**自动**（`verify.sh` / `go test`）、**AI 巡检**（源码审计 + 全端自动运行/截屏）、**人工**（真机/物理硬件抽查）。

### 1. 本地曲库与基础播放

| 编号 | 级别 | 用例与不变量 | 层级 | 现有单测锚点 |
| --- | --- | --- | --- | --- |
| V01 | P0 | 本地曲库异步扫描；刻意支持目录与文件软链接；严格拦截 `..` 路径穿越 | 自动 + AI 巡检 | `library/library_test.go`, `api/api_test.go` |
| V02 | P0 | `/lib/<rel>` 音频流支持 `Range` 断点续传；同目录 `.lrc` 歌词与 `/pic?file=` 内嵌封面提取 | 自动 + AI 巡检 | `library/library_test.go`, `api/api_test.go` |
| V03 | P0 | 基础播控链路（起播/暂停/切歌/拖拽/音量/倍速 `speed_idx`/循环 `list/single/shuffle/order`） | AI 巡检 + 人工 | — |
| V04 | P1 | 手动重扫（`rescan`）、目录筛选、排序（`title/artist` 正反序）与曲库文件删除（`library_delete`） | 自动 + AI 巡检 | `library/library_test.go`, `api/api_test.go` |

### 2. 动态音源与在线检索播放

| 编号 | 级别 | 用例与不变量 | 层级 | 现有单测锚点 |
| --- | --- | --- | --- | --- |
| V05 | P0 | `sources.json` 顶层键顺序经 `/rpc/health` 下发并驱动全端页签排位与显隐；节点级 `disabled` 生效 | 自动 + AI 巡检 | `source/source_test.go`, `api/api_test.go` |
| V06 | P0 | 单源/全源聚合搜索（`offset` 分页、`hasMore`、跳过 `solo:true`、去重与可播优先）、榜单与歌单（上限 500） | 自动 | `source/source_test.go`, `source/board_l10n_test.go`, `service/playlist_test.go` |
| V07 | P0 | 直链默认直连，跨源自动兜底，失败或开代理回退 `/net/...?proxy=1`；`url` 预取下一首（`next`） | 自动 + 人工 | `source/source_test.go`, `source/wbi_test.go` |
| V08 | P1 | 音源热重载（URL / JSON / Base16384 天书与草稿预览、`include`/`import` 合并）；`-tags no_sources` 裁剪安全 | 自动 + AI 巡检 | `source/source_test.go`, `service/transfer_test.go` |

### 3. 播客与电台

| 编号 | 级别 | 用例与不变量 | 层级 | 现有单测锚点 |
| --- | --- | --- | --- | --- |
| V09 | P0 | 播客频道与分集浏览、断点续播（`progress` 秒级记录）、播完置 `played: true` 且 `position: 0`、未听筛选 | 自动 + AI 巡检 | `source/source_test.go`, `store/store_test.go` |
| V10 | P0 | 电台直播流播放（Web 非 Safari 按需加载 `hls.js`、原生端原生解码与代理流播放稳定） | AI 巡检 + 人工 | — |
| V11 | P1 | 粘贴 RSS / 音频流 / 清单链接直藏；`*_source` / `*_country` 地区与来源偏好持久化 | 自动 + AI 巡检 | `source/source_test.go`, `store/store_test.go` |

### 4. 在线曲目下载入库

| 编号 | 级别 | 用例与不变量 | 层级 | 现有单测锚点 |
| --- | --- | --- | --- | --- |
| V12 | P0 | 前 16 字节音频魔数判扩展名、`<歌手> - <歌名>` 非法字符清理与 UTF-8 ≤200B 截断、原子落盘并增量更新 `muziko.cache` | 自动 | `service/format_test.go`, `api/api_test.go` |
| V13 | P1 | 并发配额 `min(2, clients-1)`（满载 `503`）、`download_check` 去重（上限 500）与已存在 `409`、原生端 `cancel_downloads` | 自动 + AI 巡检 | `api/api_test.go`, `cmd/muziko-capi/main_test.go` |

### 5. 个人数据、迁移与三类存储解耦

| 编号 | 级别 | 用例与不变量 | 层级 | 现有单测锚点 |
| --- | --- | --- | --- | --- |
| V14 | P0 | `muziko.json` 扁平格式读写、未知键原样保留、临时文件 + `fsync` + 原子替换、冷热防抖与 `store_flush` | 自动 | `store/store_test.go` |
| V15 | P0 | 统一 `playlists` 模型（内置 `fav/podcast/radio` + 自定义歌单）；`toggle_fav` 分流正确；`move_playlist` 越界钳位且拒绝内置 ID | 自动 + AI 巡检 | `store/store_test.go`, `service/playlist_test.go` |
| V16 | P0 | `muziko.json` / `muziko.vip`（`0600`） / `muziko.src`（`0600`）严格解耦，互不混写；导出不泄露 Cookie 与内网主机地址 | 自动 + AI 巡检 | `store/store_test.go`, `service/transfer_test.go` |
| V17 | P1 | 三类数据独立迁移（天书/JSON、`/t/{token}` 5 分钟读后消费、`muziko://` 深链、零结果搜索框直粘导入） | 自动 + AI 巡检 | `service/transfer_test.go`, `api/api_test.go` |

### 6. 鉴权、安全底线与兼容插件

| 编号 | 级别 | 用例与不变量 | 层级 | 现有单测锚点 |
| --- | --- | --- | --- | --- |
| V18 | P0 | `-token` 路径鉴权（`/<token>/...`）：主权限可写，只读成员按 `<token>.muziko.json` 隔离且对 `vip`/`src`/`library_delete`/`download_check` 返回 `403` | 自动 | `api/api_test.go` |
| V19 | P0 | 远端代理仅放行 `http/https` 与媒体流、校验重定向、拦回环/云元数据、加 `nosniff`；RPC 写操作禁止 `GET` | 自动 | `netx/netx_test.go`, `api/api_test.go` |
| V20 | P1 | 动态 `/manifest.webmanifest`（带路径令牌重写 `id`/`start_url`/`shortcuts`）、`web/sw.js` 白名单与内嵌 `index.htm.gz` 严格模式 | 自动 + AI 巡检 | `web/embed_test.go`, `verify.sh` |
| V21 | P1 | `-r1`（`/index.json` 本地在前与 `onlineFrom`）及 `-mcp` 插件行为；`-tags no_web/no_r1/no_mcp/no_svr/no_store/no_sources` 裁剪可编过 | 自动 | `api/api_test.go`, `api/mcp_test.go`, `verify.sh` |

### 7. 契约、更新与多端原生适配

| 编号 | 级别 | 用例与不变量 | 层级 | 现有单测锚点 |
| --- | --- | --- | --- | --- |
| V22 | P0 | 原生端 C-ABI（`MuzikoInvoke`）与 HTTP `/rpc/{op}` 字段名、错误码及语义完全对齐，无静默漂移 | 自动 + AI 巡检 | `cmd/muziko-capi/main_test.go`, `service/remote_test.go` |
| V23 | P0 | 全端交互一致（Web / Android / Apple / Linux / Windows 入口位置、菜单结构、文案术语与功能完整度对齐） | AI 巡检 | — |
| V24 | P1 | 会员授权（扫码/WebView/Cookie）与 `login.refresh` 单飞自动续期增量原子写回 `muziko.vip` | 自动 + AI 巡检 | `source/qr_test.go`, `source/refresh_test.go`, `service/vip_refresh_test.go` |
| V25 | P1 | 全端检查更新（`/api/update`）与 Go 统一无状态下载校验（`download_update`）：`latest.json` + GitHub Releases 双源容错、产物精确匹配与原地更新（Android `.apk` / macOS `.zip` / Linux `AppImage` / Windows 单 `.exe`） | 自动 + AI 巡检 | `internal/update/update_test.go` |
| V26 | P1 | 系统媒体控制（锁屏/媒体键/MPRIS2/SMTC）、Android TV 遥控器全路径、远程 Server 与内置核心切换（`muziko.remote` 清理与离线降级） | AI 巡检 + 人工 | `service/remote_test.go` |

## 三、全端全自动 AI 巡检细则（视觉 · 点击 · 对话框 · TV，18 项）

以下案例按 `<last_tag>..HEAD` Diff 命中范围**自动触发**（发版封板时全量巡检），由 AI 结合「源码核对 + 自动操作截屏多模态看图」完成，严格对齐 [docs/DESIGN.md](./DESIGN.md)。

### 1. 视觉、主题与响应式布局（U01–U05）

| 编号 | 级别 | AI 巡检要点（源码 + 截屏多模态核验） |
| --- | --- | --- |
| U01 | P0 | **三系六态主题与双组圆点选择器**：切换 `porcelain` / `obsidian` / `paper` / `gold` / `mint` / `forest` 及 `auto` / `gold-auto` / `mint-auto`；三系均支持浅/深/自动，浅/暗色无硬编码色值漏网、对比度清晰 |
| U02 | P0 | **三档响应式断点与 Dock 溢出**：`>=1120` 宽屏（Tab `66px`）、`720..1120` 紧凑宽屏（Tab `58px` 单行微缩无折行）、`<720` 窄屏（Dock 上下双条、单列列表）；按钮按 `音量 → 定时 → 倍速 → 循环 → 收藏 → 歌词` 有序收起，无同时在 Dock 与播放页消失的断层 |
| U03 | P0 | **播放页三档自适应与歌词排版**：`>=1000` 三栏（封面｜歌词｜队列）、`>=720` 双栏、`<720` 单栏；空队列可进入播放页且空文案垂直居中；歌词当前/非当前 `21/19` 与 `1.0/0.7/0.4` 透明度梯度；电台直播下进度条切 `LIVE` 徽标且倍速键置灰不抖动 |
| U04 | P1 | **空态、图标与更新红点**：主列表空态单行顶对齐卡片；24×24 图标清晰对齐无裁切；有可用更新时左上角品牌标右上角显示 `danger` 红点；长歌名/歌手正确省略无撑破容器 |
| U05 | P1 | **弹窗几何与自动聚焦**：桌面/宽屏「平台账号」「数据迁移」定高 `500×500` 切页不跳动，二维码完整无裁切；编辑框初始为空自动聚焦规则符合桌面（为空即聚）vs 移动/TV（无列表才聚，防软键盘遮挡） |

### 2. 点击与高频交互（C01–C05）

| 编号 | 级别 | AI 巡检要点（自动点击/键鼠驱动 + 状态核验） |
| --- | --- | --- |
| C01 | P0 | **列表行与更多菜单**：单击起播正常；行内 `…` 按钮（桌面悬停显、触控常显）及右键/长按弹出菜单项全端一致，点击各项均触发对应动作 |
| C02 | P0 | **播控、进度与队列**：上/下一首、播放/暂停、进度条点击/拖拽寻址、队列增删/清空/定位当前/重排，倍速/循环/定时/音量改动后重启仍持久化 |
| C03 | P1 | **搜索、筛选与防重入**：搜索提交/清空/历史回填、目录筛选、曲库与歌单排序（`title/artist` 正反序）；下载与重扫在途态按钮禁用/防连点且支持取消 |
| C04 | P1 | **桌面快捷键与键盘导航**：`Space` / 方向键 / 媒体键生效；仅键盘导航激活时显示 `:focus-visible` 描边，鼠标/触控点击不残留焦点框 |
| C05 | P1 | **深链与零结果直粘**：`muziko://` 深链唤起并导入生效；曲库/我的搜索框零结果粘贴 URL / JSON / 天书触发 `ImportTransfer` 并刷新视图 |

### 3. 四大核心对话框（D01–D04）

| 编号 | 级别 | AI 巡检要点（打开弹窗 → 交互流转 → 截屏与落盘核验） |
| --- | --- | --- |
| D01 | P0 | **动态音源对话框**：打开草稿预览、调整顶层键顺序并保存后实时重排全端 Tab、切换节点 `disabled` 开关、URL/JSON/天书热重载、恢复内置默认源；只读成员呈禁用态或 `403` 提示 |
| D02 | P0 | **平台账号（VIP）对话框**：一级扁平平台分段切换、扫码状态展示与过期刷新、WebView/Cookie 提交保存、退出登录清理 `muziko.vip`、`login.refresh` 续期状态反馈；只读成员回退只读视图 |
| D03 | P0 | **数据迁移对话框**：`user` / `vip` / `sources` 三类独立切换且导出物互不混写；JSON 与 Base16384 天书往返导入还原；局域网 `/t/{token}` 二维码生成、读后消费及连续传输 |
| D04 | P0 | **设置 / 关于 / 核心服务 / 检查更新对话框**：设置页行序对齐（`界面主题 → 播放音质 → 动态音源 → 平台账号 → 用户数据 → 核心服务 → 服务代理 → 检查更新`）；切换远程 Server 写入 `muziko.remote`、远端离线降级提示与一键切回内置核心；检查更新弹窗展示版本号与更新日志 |

### 4. Android TV 专项（T01–T04，全程遥控器 D-pad 自动化）

| 编号 | 级别 | AI 巡检要点（TV 模拟器 `adb keyevent` + `uiautomator dump` + 截屏核验） |
| --- | --- | --- |
| T01 | P0 | **D-pad 四向闭环**：用 `KEYCODE_DPAD_UP/DOWN/LEFT/RIGHT/CENTER` 遍历「顶栏 Tab ↔ 内容列表 ↔ 悬浮 Dock ↔ 播放页 ↔ 弹窗」，每步 `uiautomator dump` 核验 `focused="true"` 连续移动，无焦点丢失与死循环陷阱 |
| T02 | P0 | **TV 焦点视觉与弹窗规范**：截屏核验 `3dp` 强调色焦点框清晰可见；弹窗带卡片描边（非全屏纯底）；打开弹窗不主动拉起软键盘；仅 `isTv` 允许方向键滚动更新日志文本区 |
| T03 | P0 | **遥控器退栈、队列重排与媒体键**：`KEYCODE_BACK` 按「弹窗 → 播放页 → 搜索/子页 → 退出确认」逐层退栈；队列支持确认抓手后方向键上下移动重排；`KEYCODE_MEDIA_PLAY_PAUSE` 直控播控 |
| T04 | P1 | **无触屏全入口可达与老旧兼容**：纯遥控器可完整触达音源、账号、迁移、收藏、下载、排序与核心服务切换；`-tags no_tls` 与低内存档位在 TV 模拟器下无崩溃 |

## 四、全端自动化运行与多模态视觉巡检拓扑

巡检统一在**宿主机（macOS）**编排，所有私有模拟器名称、VMware `.vmx` 路径与客机凭据均从本地 `.env` 读取（模板见 `.env.example`，**严禁入库**），全过程使用临时隔离数据目录并在结束后清理。

| 目标端 | 运行载体 | 全自动驱动与截屏链路（零重依赖） |
| --- | --- | --- |
| **`server` + `web`** | 本机宿主机 | 启动临时 `muziko -bind 127.0.0.1:<port> -data "$TMP_DIR/data" -music "$TMP_DIR/music"`；用本机 Chrome/Edge Headless（`--headless=new --window-size=1440,900|960,720|390,844 --screenshot`）或 Safari `osascript` 驱动切换主题、点击弹窗并截屏 |
| **`macOS`** | 本机宿主机 | `DIST_DIR="$TMP_DIR/dist" bash apple/build.sh macos`；以隔离 `HOME="$TMP_DIR/home"` 启动 `Muziko.app`，通过 `osascript`（System Events 调窗/快捷键/菜单点击）+ `screencapture -l <winID>` 抓图巡检 |
| **`iOS` / `iPadOS`** | 本机 Xcode Simulator | `xcrun simctl boot "$VERIFY_IOS_UDID"` → `install` → `launch`；用 `simctl ui booted appearance light|dark` 切主题、`simctl openurl` 测 `muziko://` 深链、`simctl io booted screenshot` 抓图巡检 |
| **`Android`（手机/平板）** | 本机 Android Emulator | `emulator -avd "$VERIFY_ANDROID_AVD"` + `adb wait-for-device` → `adb install -r` → `adb shell am start`；用 `uiautomator dump` 定位控件 + `adb shell input tap/swipe/text` 驱动交互 + `adb exec-out screencap -p` 抓图 |
| **`Android TV`** | 本机 Android TV Emulator | `emulator -avd "$VERIFY_TV_AVD"` → 安装启动；全程用 `adb shell input keyevent 19|20|21|22|23|4|85` 模拟遥控器 + `uiautomator dump` 校验 `focused="true"` + `screencap -p` 抓图核验 T01–T04 |
| **`Windows`** | VMware Fusion VM | `vmrun -T fusion start "$VERIFY_VM_WIN_VMX"` → `copyFileFromHostToGuest` 推送 `muziko-windows-amd64.exe` 与测试音频 → `runProgramInGuest`（PowerShell + UIAutomation 调窗/点击/弹窗）→ `captureScreen` 抓图 → 清理/回滚快照 |
| **`Linux`** | VMware Fusion VM | `vmrun -T fusion start "$VERIFY_VM_LINUX_VMX"` → `copyFileFromHostToGuest` 推送 `.deb`/二进制 → `runProgramInGuest`（`DISPLAY=:0` 启动 + `xdotool` 驱动 + `gdbus` 验 MPRIS2）→ `captureScreen` 抓图 → 清理/回滚快照 |

- **幂等与容错原则**：若某端模拟器/虚拟机未在 `.env` 配置或未安装，AI 须在报告中显式标记该端运行时巡检为 `SKIP（未配置环境）` 并降级到源码审计 + 人工抽查清单，绝不伪造已运行结论。

## 五、六端源码审计导航与高发漂移点

| 端 | 核心桥接 / RPC | 存储与模型 | 播放与媒体控制 | UI 入口 / 弹窗 / 迁移 |
| --- | --- | --- | --- | --- |
| `server` | `server/api/`, `server/service/`, `server/cmd/muziko-capi/` | `server/store/`, `server/library/` | `server/source/`, `server/netx/` | `server/internal/update/` |
| `web` | `server/web/src/js/01-core.js` | `07-mine-queue.js`, `08-vip-data.js` | `02-playback.js`, `06-radio.js` | `shell.htm`, `09-init-modals.js`, `10-events.js` |
| `android` | `android/core/`, `android/app-daemon/` | `android/app-player/`（Store/Models） | `android/app-player/`（MediaPlayer/Session） | `android/app-player/`（含 TV D-pad 焦点） |
| `apple` | `apple/Sources/MuzikoCore/EmbeddedCore.swift`, `MuzikoClient.swift` | `Models.swift`, `UserStore.swift` | `PlaybackManager.swift` | `apple/Sources/MuzikoApp/` |
| `linux` | `linux/src/core/` | `linux/src/store/` | `linux/src/audio/`, `linux/src/desktop/`（MPRIS2） | `linux/src/ui/` |
| `windows` | `windows/src/core/` | `windows/src/store/` | `windows/src/audio/`（MF/SMTC） | `windows/src/ui/`, `windows/src/gfx/` |

**6 大跨端漂移高发区（变更触及时必审）**：
1. **RPC / C-ABI 契约**：`server/service` 新增/修改 op、参数或返回字段时，检查 `api/`、`muziko-capi/` 与五端调用方是否同步，且写操作禁止 `GET`。
2. **动态页签顺序**：五端均以 `/rpc/health` 有序 `sources` 数组渲染动态页签，且仅固定「我的」在末位。
3. **扁平 `muziko.json` 键名与未知键保留**：五端写入时不得丢弃其他端或新版本写入的未知顶层键。
4. **三类迁移入口**：用户数据、平台账号、动态音源彻底解耦，并在「数据迁移」弹窗与搜索框零结果直粘路径一致。
5. **检查更新与发布清单**：`CHANGELOG.md` 存在与目标 Tag 精确匹配的 `## <tag>` 段落（防止 `release.yml` 回退旧版本），且 `/api/update` 产物匹配规则覆盖最新包名。
6. **原生端打包元数据**：Apple `Info.plist` 与 `.lproj` 一致、Android `app-daemon`/`app-player` 编译无告警、Linux 静态链接不依赖外部 `libmuziko.so`。

## 六、发布前 AI 自动化验证 SOP

须在**独立干净会话**中严格按以下五步执行，禁止跳过命令或凭记忆口头放行：

1. **识别变更范围与提交卫生**：定位 `LAST_TAG=$(git describe --tags --abbrev=0)`，核对 `git log --oneline "${LAST_TAG}..HEAD"` 与 `git diff --stat "${LAST_TAG}..HEAD"`，运行 `bash verify.sh commits "${LAST_TAG}"`。
2. **实跑确定性硬门禁**：运行 `bash verify.sh all`（封板同步运行 `bash verify.sh release [目标Tag]`），完整记录每项退出码；任一硬门禁失败即判 `BLOCK`。
3. **六端源码一致性与契约审计**：针对 `${LAST_TAG}..HEAD` 触及的变更点，对照第二节（V01–V26）与第五节高发漂移区逐端核对源码，标注 `一致 / 缺失 / 平台适配差异 / 未触及`。
4. **全端自动化运行与多模态视觉巡检**：按第四节拓扑，对触及端（封板时全 7 端）自动构建启动、驱动第三节命中的视觉/点击/四大对话框/TV 案例（U01–U05、C01–C05、D01–D04、T01–T04）并逐张查看截屏核验渲染与焦点状态，结束后清理临时目录/进程。
5. **输出动态 3 分钟人工抽查清单**：仅保留自动化无法替代的 3～5 项（如真实线上音源、物理音频输出/蓝牙耳机、系统物理媒体键，以及本机 `SKIP` 端的补充项）。

## 七、放行标准与固定报告格式

报告**仅在对话内输出，用完即走，不写入仓库**，固定 4 块：

- **`PASS`**：确定性门禁全绿，自动化巡检无 P0 视觉/点击/弹窗/TV 焦点/契约缺陷，无敏感信息入库，仅剩常规 3 分钟人工抽查。
- **`CONDITIONAL`**：确定性门禁全绿，存在可接受的 P1 轻微差异、部分端因环境未配置 `SKIP` 或需真机确认项（须列明放行前提）。
- **`BLOCK`**：任一确定性门禁失败、存在 P0 跨端漏同步/视觉遮挡崩溃/TV 焦点死锁/契约或安全底线回归、检出敏感状态入库，或封板时 `CHANGELOG.md` 缺失目标版本段。

```markdown
### 1. 放行结论
- **结论**：`PASS` / `CONDITIONAL` / `BLOCK`
- **基线范围**：`<last_tag>..HEAD`（共 N 笔提交）
- **触及模块**：`server`, `web`, ...
- **核心摘要**：<1～2 句说明关键变更、自动化巡检覆盖端及阻塞/放行前提>

### 2. 确定性门禁与全端自动巡检结果
| 检查项 / 端 | 执行方式 / 命中案例 | 结果 | 退出码 / 备注 |
| --- | --- | --- | --- |
| Go & Web 回归 | `bash verify.sh server` | PASS / FAIL | 0 |
| 卫生与提交规范 | `bash verify.sh hygiene commits` | PASS / FAIL | 0 |
| 发版预检（封板） | `bash verify.sh release <tag>` | PASS / FAIL | 0 |
| Web / macOS（本机） | U01–U05, C01–C05, D01–D04 | PASS / FAIL / SKIP | 截屏核验数 |
| iOS / Android / TV（模拟器） | U/C/D + T01–T04 | PASS / FAIL / SKIP | 截屏与焦点校验 |
| Windows / Linux（VMware） | U/C/D + MPRIS2/SMTC | PASS / FAIL / SKIP | 截屏核验数 |

### 3. 六端一致性与契约审计（`<last_tag>..HEAD`）
| 变更点 / 关联用例 | server | web | android(含TV) | apple | linux | windows | docs | 备注 |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| 例：新增 xxx 开关（V23/D01） | 一致 | 一致 | 一致 | 一致 | 缺失 | 一致 | 一致 | `linux/src/ui/...` 未同步 |

### 4. 3 分钟人工抽查清单（3～5 项）
1. **[模块 / 用例编号]**：<具体操作步骤> → 预期：<可观察结果>
2. ...
```
