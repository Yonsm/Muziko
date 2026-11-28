# 更新日志

## 未发布

### 核心与服务端
- **纯 Go 单二进制服务**：零外部依赖静态编译（`CGO_ENABLED=0`），自适应常规 / 低内存资源档位，支持自动 HTTPS、无状态多用户 `-token` 鉴权与 [R1](https://github.com/shj4588/Phicomm_R1_XiaoZhi_Client) 兼容接口（`/index.json`、`/online.json`）。
- **声明式动态音源引擎（`sources.json`）**：统一驱动在线音乐、播客与电台，支持 `include`/`import` 组合继承、可选 `order` 页签排序、默认追加合并与空壳占位插队、外部签名钩子 `sign`、声明式扫码登录（纯 Go 二维码编码）与静态/动态地区列表下发；「曲库」统一 `POST /api/library` 自动识别 URL / JSON / 天书（裸 Base16384 压缩串）热重载，CLI 支持 `--encode`/`--decode` 编解码，支持 `-tags no_sources` / `no_store` / `no_svr` / `no_web` / `no_r1` 按需裁剪。
- **本地曲库与媒体链路**：支持常见有损/无损音频与软链接、内嵌标签/封面/同目录 `.lrc` 歌词、去重下载入库、直连优先 + 服务端自动代理续传与流媒体 MIME 纠偏。
- **跨端共享内核与远程双模**：通过 `server/cmd/muziko-capi` 向原生客户端提供进程内 FFI/JNI 调用，并支持一键切换连接远程 Muziko Server（`POST /api/invoke`）。

### 多端客户端
- **Web PWA**：零框架单页应用，跟随系统 + 5 套主题、中英双语、离线外壳、720px 响应式布局、搜索栏音源自适应收纳与完整键盘快捷键。
- **Apple（macOS / iOS / iPadOS / tvOS）**：纯 SwiftUI + `AVPlayer` + `MediaPlayer`，支持 macOS 窗口内自适应正在播放浮层、iOS 文件导入与 tvOS 遥控导航。
- **Android（`app-player` & `app-daemon`）**：纯 Kotlin 播放器（手机/平板/TV，含前台服务与 `MediaSession`）与独立 HTTP 守护服务。
- **Linux**：GTK4 + Vala + GStreamer + MPRIS2，支持窗口内自适应正在播放浮层、XDG Portal 与 `.deb` / AppImage 打包。
- **Windows**：Win32 + Direct2D + Media Foundation + SMTC，零第三方依赖便携分发。

### 文档与工程
- 完善 [README](README.md)、[产品定位](docs/PRODUCT.md)、[系统架构](docs/ARCHITECT.md)、[数据与接口规范](docs/CONTRACT.md)、[设计规范](docs/DESIGN.md)、[音源配置](docs/SOURCE.md)、[插件与扩展](docs/PLUGIN.md)、[安全说明](docs/SECURITY.md) 与 [免责声明](DISCLAIMER.md)。
- CI 覆盖 Go `vet` / `-race` 竞态测试、多标签编译、`sources.json` 与前端 JS 语法校验、Android Kotlin/Java 编译检查及全平台发布工作流。
