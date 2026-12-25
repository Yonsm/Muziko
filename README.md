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
  · <a href="#多端应用">多端应用</a>
  · <a href="#核心特性">核心特性</a>
  · <a href="#快速上手">快速上手</a>
  · <a href="#远程服务">远程服务</a>
  · <a href="#数据迁移">数据迁移</a>
  · <a href="#源码构建">源码构建</a>
  · <a href="#相关文档">相关文档</a>
  · <a href="https://github.com/Yonsm/Muziko/issues">问题反馈</a>
</p>

Muziko · 众乐乐（世界语 *muziko*「音乐」，世界大同，音律相融；独乐乐，不如众乐乐）是一款**全平台原生个人音乐播放器**，支持本地曲库、在线音乐、播客与网络电台，提供统一、轻快的原生体验。

**下载即用，无需搭建服务器**：macOS、iOS、Windows、Linux、Android（含 TV）客户端均内置同一套纯 Go 核心，安装打开就能直接听本地与在线音乐。仅当你希望用浏览器访问（Web PWA）或在 NAS、路由器、旧手机上集中托管曲库供多设备共享时，才需要按需选用自托管服务端。

## 多端应用

各平台均采用系统原生框架构建，零 Electron、零外部数据库，**只需下载你所用设备对应的单个安装包即可独立运行**：

| 平台 | 形态与技术栈 | 发行产物 | 平台文档 |
| --- | --- | --- | --- |
| **Apple**（macOS 14+ / iOS 16+ / iPadOS 16+） | Swift 6 + SwiftUI + AVFoundation，零第三方依赖 | `muziko-macos-*.zip`、`muziko-ios-*.ipa` | [apple/README.md](apple/README.md) |
| **Windows**（Win10 1809+ / Win11，x64 & ARM64） | C++20 + Win32 + Direct2D + Media Foundation + SMTC，单文件免安装 | `muziko-windows-{amd64,arm64}.exe` | [windows/README.md](windows/README.md) |
| **Linux**（x64） | Vala + GTK4 + GStreamer + MPRIS2，静态链接单二进制 | `muziko-linux-amd64.{deb,AppImage}` | [linux/README.md](linux/README.md) |
| **Android**（手机 / 平板 / Android TV） | 纯 Kotlin 原生播放器，支持手机触控与 TV 遥控焦点导航 | `muziko-android-*.apk` | [android/README.md](android/README.md) |

> **如果你还需要网页版（Web PWA）或家庭共享曲库（可选）**：
> - **独立服务端（Server）**：纯 Go 单二进制（`muziko-server-*`，支持 Linux / OpenWrt / NAS / macOS / Windows），内置 Web PWA、路径令牌鉴权及 R1 / MCP 插件，详见 [server/README.md](server/README.md)。
> - **Android 守护端（众乐源 / Muzikon）**：在旧手机或电视盒子上运行同一套 HTTP 服务与 Web PWA（`muziko-server-android-*.apk`），详见 [android/README.md](android/README.md)。

## 核心特性

- **全端原生、轻量开箱即用**：各端直接采用平台原生框架（SwiftUI / Win32 Direct2D / GTK4 / Kotlin），静态链接或内嵌同一套 Go 核心，无需额外运行环境或后端服务。
- **本地曲库**：支持 `mp3/flac/m4a/aac/ogg/opus/wav/ape` 与软链接，纯 Go 读取内嵌标签、封面及同目录 `.lrc` 歌词，支持按目录筛选、手动重扫、下载去重入库与曲库管理。
- **动态音源引擎（`sources.json`）**：在线音乐、播客与网络电台统一由声明式配置驱动，支持节点级开关、顶层键排位、草稿预览与排序删除、一键重置、`include`/`import` 组合继承，以及在「曲库」或「我的」搜索框粘贴配置链接、JSON 或天书（裸 Base16384 压缩串）实时热重载。
- **在线音乐、歌单、播客与电台**：支持官方榜单、在线/云端歌单浏览与跨平台单向推送（自定义歌单、曲库目录/全库及源歌单直推）、多源聚合搜索与跨源并发兜底、扫码 / WebView / Cookie 会员授权与声明式凭据自动续期、播客单集与频道离线下载，以及粘贴 RSS / 音频流 / 清单链接解析收藏与断点续播。
- **直连优先 + 自动代理 + 弱网续播**：音频与封面默认直连 CDN，直连失败自动回退流式代理，配合音质逐级降档、断网恢复自动续播与播放失败自动切歌，保证复杂网络下的稳定起播。
- **统一设计语言与全端交互**：三系六态主题（绯红：瓷白 / 暗夜、翠微：翠微 / 森夜、曜金：素笺 / 曜石，均支持自动跟随系统外观）、中英双语、统一底部悬浮 Dock 与沉浸三栏播放页；跨端保持一致的列表连播、搜索单曲插播、播客智能续播、中英文拼音升降序排序、顶栏三横菜单与行尾 `…` 菜单。

## 快速上手

前往 **[最新版下载页](https://github.com/Yonsm/Muziko/releases/latest)** 的 **Assets**，直接下载你当前设备的安装包即可（附 `latest.json` SHA-256 校验）：

- **macOS / iOS / iPadOS**：解压运行或自签安装，首次打开 `xattr` 解除隔离说明见 [apple/README.md](apple/README.md)。
- **Windows**：下载单文件 `muziko-windows-amd64.exe`（或 ARM64 版）双击即用，详见 [windows/README.md](windows/README.md)。
- **Linux**：安装 `.deb` 或直接运行 `.AppImage`，依赖说明见 [linux/README.md](linux/README.md)。
- **Android / Android TV**：按设备架构安装 `muziko-android-arm64-v8a.apk` 或 `armeabi-v7a.apk`，详见 [android/README.md](android/README.md)。

## 远程服务

> 大多数用户直接安装上面的客户端即可完整使用，**无需部署服务端**。以下仅适用于希望用 NAS / 路由器 / 服务器 / 旧手机集中存放曲库、在浏览器使用 Web PWA 或让家人共享会员的可选进阶场景。

1. **部署服务端**：在目标设备运行 `muziko-server-*`（启动参数、`-token` 鉴权、自动 HTTPS 与一键部署见 [server/README.md](server/README.md)），或在旧手机 / 盒子上安装 **众乐源**（`muziko-server-android-*.apk`）。
2. **浏览器直接访问**：打开 `http://host:8100`（开启鉴权为 `http://host:8100/<token>`）即可使用内嵌 Web PWA 并安装到主屏。
3. **原生客户端按需切换**：在任意桌面/移动 App 内打开 **「关于 / 应用信息」→「核心服务」→「切换」**，输入 `[http://]host:port[/<token>]` 即可透明共享远端曲库、会员与下载能力（留空确定随时切回内置核心）；连接地址保存在本地 `muziko.remote`（`0600`），本地收藏、歌单与播放进度不受影响。

## 数据迁移

全端将个人数据、平台凭据与动态音源彻底解耦，并统一支持 **天书 / JSON 导入导出**、**局域网三合一双向扫码（`/t/{token}`）**、原生端 **`muziko://` 一键拉起导入**，以及在「曲库」或「我的」搜索框直接粘贴数据或链接导入：

| 文件 | 作用 | 说明 |
| --- | --- | --- |
| `muziko.json` | 个人数据 | 全端通用的扁平 JSON（歌单、收藏、历史、队列、进度、偏好） |
| `muziko.vip` | 平台凭据 | `0600` 独立存放会员凭据，不随个人数据导出 |
| `muziko.src` | 动态音源 | `0600` 覆盖或组合内置、本地与远程在线音乐/播客/电台配置，支持热重载 |
| `muziko.cfg` | 设备配置 | 各端本地偏好（曲库目录、窗口尺寸、托盘/菜单栏等，不同步；Android 存 `SharedPreferences`） |
| `muziko.remote` | 远程地址 | `0600` 仅在连接自托管服务端时记录地址，切回内置核心自动清除 |
| `muziko.cache` | 曲库索引 | 自动生成的本地音频增量索引缓存，可随时删除重建 |

各平台具体数据目录路径见对应子目录 README；服务端目录查找优先级与多令牌成员隔离见 [server/README.md](server/README.md)。

## 源码构建

```text
Muziko/
├── server/     # 纯 Go 共享核心（C-ABI / JNI）、独立 HTTP(S) Server 与内嵌 Web PWA
├── apple/      # macOS / iOS / iPadOS 原生 SwiftUI 客户端
├── windows/    # Windows x64 / ARM64 原生 Win32 + Direct2D 客户端
├── linux/      # Linux GTK4 + Vala 原生客户端（.deb / AppImage）
├── android/    # Android 手机/平板/TV 播放器（app-player）与可选守护端（app-daemon）
├── docs/       # 产品、架构、数据契约、视觉设计、音源与安全规范文档
├── build.sh    # 全端统一本地构建入口
└── verify.sh   # 提交边界、卫生扫描与发版预检脚本
```

根目录 `build.sh` 提供统一本地构建入口（产物默认输出至 `dist/`，版本号由 `version.sh` 自动解析）：

```sh
# 构建当前系统支持的全部端
bash build.sh

# 按需指定目标（支持 macos | ios | apple | windows | linux | android | server | server-cross）
bash build.sh macos
bash build.sh windows
bash build.sh server
```

各平台详细编译环境、签名配置与校验流程请查阅对应子目录 README。

## 第三方组件

| 组件 | 用途 | 许可证 |
| --- | --- | --- |
| [hls.js](https://github.com/video-dev/hls.js) | Web 端 HLS 播放（运行时按需加载） | Apache-2.0 |

各原生客户端均使用系统自带框架（SwiftUI / Win32 / GTK4 / GStreamer / Android Framework），随系统分发，不随本项目再分发。

## 相关文档

- [产品定位](docs/PRODUCT.md)：产品定位、设计原则与核心能力边界
- [系统架构](docs/ARCHITECT.md)：单核多端架构、分支拓扑与发布策略
- [数据规范](docs/CONTRACT.md)：`muziko.json` 数据模型与 HTTP / C-ABI 接口契约
- [设计规范](docs/DESIGN.md)：主题体系、全端 24×24 图标规范、按钮组件与交互约定
- [音源配置](docs/SOURCE.md)：声明式 `sources.json` 语法、热重载与天书编解码
- [插件扩展](docs/PLUGIN.md)：外部签名/远程适配、HTTP 路由插件与编译期裁剪
- [安全说明](docs/SECURITY.md)：音源信任边界、公网部署与软链接注意事项
- [验收清单](docs/VERIFY.md)：全端功能与发布前人工/自动化核对清单
- [更新日志](CHANGELOG.md)：各版本全端变更记录

## 重要声明

Muziko 不提供、不托管、不分发任何音视频内容：在线地址由各平台在运行时返回，内置清单仅为公开流与 RSS 的可选入口。账号与会员权益由用户自行提供，无会员则无法播放会员内容，本项目不含任何绕过付费的实现。详见[免责声明](DISCLAIMER.md)。

## 许可证

[MIT](LICENSE) © 2026 Yonsm。
