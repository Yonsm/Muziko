# Muziko Apple

通用功能与数据说明见 [根目录 README](../README.md)。

纯 Swift 6 + SwiftUI + AVFoundation + MediaPlayer，零第三方依赖（支持扫码登录，iOS 另支持 `WKWebView` 可选会员网页授权），静态链接 Go C-ABI（`-tags no_svr -buildmode=c-archive`），统一包名标识为 `me.muziko.apple.{macos,ios,tvos}`：

- **macOS 14.0+**：单窗口隐藏标题栏原生界面、中英双语（跟随系统语言，支持 `MUZIKO_LANG=en|zh`）、播放中关闭窗口后台驻留（点击 Dock 唤回，未播放时关闭即退出）、统一 8 组快捷键与菜单栏实时播控（`⌘,`、`⌘↑/↓`、`⌘F`、`⌘R`）
- **iOS / iPadOS 16.0+**：iOS 26 原生 `TabView` 与玻璃播放条、后台音频播放、从「文件」导入本地音频（`iOSAudioImportService`）与弱网恢复自动续播
- **tvOS 16.0+**：瓷白唱片分层视差图标、焦点导航与 Siri Remote 遥控切歌

## 安装与分发

GitHub Release 默认产出免 Apple 付费开发者账号的通用安装包，安装方式如下：

- **macOS（`Muziko-macOS-*.zip`，ad-hoc 签名）**：解压后将 `Muziko.app` 拖入「应用程序」。因未经过 Apple 付费公证，首次打开若系统提示「已损坏」或「无法验证开发者」，在终端执行一行命令清除下载隔离标记即可永久正常打开：
  ```sh
  xattr -cr /Applications/Muziko.app
  ```
- **iOS / tvOS（`Muziko-iOS-*.ipa` / `Muziko-tvOS-*.ipa`，未签名）**：可使用 AltStore、SideStore、Sideloadly、TrollStore 等工具自签安装，或使用免费 Apple ID 在 Xcode 中打开 `apple/Muziko.xcodeproj` 直接编译安装到真机。

## 构建

通过 `apple/build.sh` 构建（与 GitHub Actions `xcode-27` 共用），自动经 `xcrun` 查找 Xcode / SDK，产物输出至 `dist/`：

```sh
bash apple/build.sh macos
bash apple/build.sh ios
bash apple/build.sh tvos
bash apple/build.sh all

# 指定版本号或签名证书（未传时 macOS 为 ad-hoc，iOS/tvOS 产出 *-unsigned.ipa）
MUZIKO_VERSION=0.7.0 CODESIGN_IDENTITY="Apple Development: ..." bash apple/build.sh ios
```

可选环境变量：`MUZIKO_VERSION`、`XCODE_DEVELOPER_DIR`、`SWIFT_PLUGIN_PATH`（仅装 Command Line Tools 编译 macOS 时，可指向含 `libSwiftUIMacros.dylib` 的目录）、`MACOS_ARCH`（默认 `arm64`）、`CODESIGN_IDENTITY`、`MACOS_NOTARY_PROFILE`。

> **关于 macOS 公证（可选）**：发布到 GitHub Release 无需公证，`.env` 中留空或注释 `MACOS_NOTARY_PROFILE` 即可跳过。仅当持有付费 Apple Developer 账号的 `Developer ID Application` 证书并希望免 `xattr` 提示时，先在 [account.apple.com](https://account.apple.com)（登录与安全 → App 专用密码）生成专用密码，执行 `xcrun notarytool store-credentials "muziko-notary" --apple-id <邮箱> --team-id <TeamID> --password <App专用密码>` 存入钥匙串，再传入 `MACOS_NOTARY_PROFILE=muziko-notary`。

## 数据路径

- 数据目录：`~/Library/Application Support/Muziko/`，设备本地配置统一收口至同目录 `muziko.cfg`（按编码字节去重写盘，不再写入 `UserDefaults`）；网络封面缓存上限 `128MB`，列表封面降采样 `160px`、锁屏封面 `512px`。
- 工程清单：统一三端 Xcode 工程 `Muziko.xcodeproj` 与 SwiftPM 清单 `Package.swift`。
- CI：[`.github/workflows/build-apple.yml`](../.github/workflows/build-apple.yml)
