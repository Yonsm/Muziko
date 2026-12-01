# Muziko Apple

通用功能与数据说明见 [根目录 README](../README.md)。

纯 SwiftUI + AVFoundation + MediaPlayer，零第三方依赖（支持扫码登录，iOS 另支持 `WKWebView` 可选会员网页授权），静态链接 Go C-ABI（`-tags no_svr -buildmode=c-archive`）：

- **macOS 14.0+**：单窗口隐藏标题栏原生界面、中英双语（跟随系统语言，支持 `MUZIKO_LANG=en|zh`）、播放中关闭窗口后台驻留（点击 Dock 唤回，未播放时关闭即退出）及统一 8 组快捷键与菜单栏快捷键（`⌘,`、`⌘↑/↓`、`⌘F`、`⌘R`）
- **iOS / iPadOS 16.0+**：后台音频播放、从「文件」导入本地音频（`iOSAudioImportService`）
- **tvOS 16.0+**：焦点导航与 Siri Remote 遥控切歌

## 构建

通过 `apple/build.sh` 构建，自动经 `xcrun` 查找 Xcode / SDK，产物输出至 `dist/`：

```sh
bash apple/build.sh macos
bash apple/build.sh ios
bash apple/build.sh tvos
bash apple/build.sh all

# 指定签名证书（未传时 macOS 为 ad-hoc，iOS/tvOS 产出 *-unsigned.ipa）
CODESIGN_IDENTITY="Apple Development: ..." bash apple/build.sh ios
```

可选环境变量：`XCODE_DEVELOPER_DIR`、`SWIFT_PLUGIN_PATH`（仅装 Command Line Tools 编译 macOS 时，可指向含 `libSwiftUIMacros.dylib` 的目录）、`MACOS_ARCH`（默认 `arm64`）。

## 数据路径

- 数据目录：`~/Library/Application Support/Muziko/`，设备本地配置存 `UserDefaults`。
- 工程清单：统一三端 Xcode 工程 `Muziko.xcodeproj` 与 SwiftPM 清单 `Package.swift`。
- CI：[`.github/workflows/build-apple.yml`](../.github/workflows/build-apple.yml)
