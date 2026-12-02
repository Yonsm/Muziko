# Muziko Windows

通用功能与数据说明见 [根目录 README](../README.md)。

C++20 + Win32 + Direct2D + DirectWrite + DirectComposition + Media Foundation + SMTC，程序集标识为 `me.muziko.windows`，零第三方依赖，进程内调用 `muziko.dll`（`-tags no_svr`），免安装便携分发。

- **平台范围**：Windows 10（1809+）/ Windows 11 x64（`amd64`）；ARM64 暂未验证。
- **平台交互**：支持系统托盘、SMTC 锁屏与媒体键、曲目/播客右键菜单与详情反查；支持统一 8 组快捷键、`Ctrl+F` 搜索与 `Ctrl+R/F5` 定向刷新。

## 便携运行与数据路径

将 `muziko-desktop.exe` 与 `muziko.dll` 放在同目录直接运行。默认数据目录为 `%APPDATA%\Muziko\`（设备本地配置存 `muziko.cfg`），可通过 `-data` 覆盖为便携目录：

```powershell
muziko-desktop.exe -data D:\MuzikoData
```

## 构建与校验（x64）

推荐在 Git Bash / MSYS2 中通过统一脚本一键构建并打包便携压缩包（与 CI 共用，支持 `MUZIKO_VERSION` 覆写）：

```sh
bash windows/build.sh
```

也可在 PowerShell 中分步编译：

```powershell
# 1. 编译 muziko.dll（需 Go 1.24+ 与 MinGW-w64 gcc）
New-Item -ItemType Directory -Force -Path windows/lib | Out-Null
$env:CGO_ENABLED="1"; $env:GOOS="windows"; $env:GOARCH="amd64"; $env:CC="gcc"
Push-Location server
go build -trimpath -tags no_svr -ldflags="-s -w" -buildmode=c-shared `
  -o ../windows/lib/muziko.dll ./cmd/muziko-capi
Pop-Location

# 2. 编译 GUI（CMake 3.20+ + MSVC x64，也支持 MinGW）
cmake -S windows -B windows/build -G "Visual Studio 17 2022" -A x64
cmake --build windows/build --config Release --parallel
```

校验 PE 架构与导出符号：

```cmd
dumpbin /headers windows\build\Release\muziko-desktop.exe | findstr /C:"machine (x64)"
dumpbin /headers windows\lib\muziko.dll | findstr /C:"machine (x64)"
dumpbin /exports windows\lib\muziko.dll | findstr /C:"MuzikoOpenService" /C:"MuzikoCloseService" /C:"MuzikoInvoke" /C:"MuzikoReadLibraryPic" /C:"MuzikoFreeString"
```

- CI：[`.github/workflows/build-windows.yml`](../.github/workflows/build-windows.yml)
