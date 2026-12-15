# Muziko Windows

通用功能与数据说明见 [根目录 README](../README.md)。

C++20 + Win32 + Direct2D + DirectWrite + DirectComposition + Media Foundation + 纯 COM SMTC，程序集标识为 `me.muziko.windows`，零第三方依赖，静态链接 Go 核心（`libmuziko.a`，`-tags no_svr`）与 MinGW 运行库，真正单 `.exe` 免安装分发（仅依赖 Windows 系统自带 DLL）。

- **平台范围**：Windows 10（1809+）/ Windows 11 x64（`amd64`）；ARM64 暂未验证。
- **平台交互**：支持系统托盘、SMTC 锁屏与媒体键、曲目/播客右键菜单与详情反查；支持统一 8 组快捷键、`Ctrl+F` 搜索与 `Ctrl+R/F5` 定向刷新。

## 便携运行与数据路径

直接运行单个 `muziko-desktop.exe`（无需附带 `muziko.dll` 或 VC++ 运行库）。默认数据目录为 `%APPDATA%\Muziko\`（设备本地配置存 `muziko.cfg`），可通过 `-data` 覆盖为便携目录：

```powershell
muziko-desktop.exe -data D:\MuzikoData
```

## 构建与校验（x64）

全链路使用 MinGW-w64（UCRT64）或 `llvm-mingw`，无需 MSVC，支持在 Windows（MSYS2 UCRT64）或 macOS / Linux 上直接交叉编译，通过统一脚本一键产出单文件与便携压缩包（与 CI 共用，支持 `MUZIKO_VERSION` 覆写）：

```sh
bash windows/build.sh
```

也可分步编译：

```sh
# 1. 编译 Go 静态核心 libmuziko.a（需 Go 1.24+ 与 MinGW-w64 / llvm-mingw）
mkdir -p windows/lib
(cd server && CGO_ENABLED=1 GOOS=windows GOARCH=amd64 CC=x86_64-w64-mingw32-gcc \
  go build -trimpath -tags no_svr -ldflags="-s -w" -buildmode=c-archive \
  -o ../windows/lib/libmuziko.a ./cmd/muziko-capi)
mv -f windows/lib/libmuziko.h windows/lib/muziko.h

# 2. 编译单文件 GUI（CMake 3.20+ + Ninja + MinGW-w64 / llvm-mingw）
cmake -S windows -B windows/build -G Ninja -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_SYSTEM_NAME=Windows \
  -DCMAKE_C_COMPILER=x86_64-w64-mingw32-gcc \
  -DCMAKE_CXX_COMPILER=x86_64-w64-mingw32-g++ \
  -DCMAKE_RC_COMPILER=x86_64-w64-mingw32-windres
cmake --build windows/build --parallel
```

校验 PE 架构与动态依赖（应仅包含 Windows 系统 DLL，不含 `muziko.dll`、`libstdc++`、`libgcc`、`libwinpthread`）：

```sh
llvm-objdump -f windows/build/muziko-desktop.exe
llvm-objdump -p windows/build/muziko-desktop.exe | grep -i "DLL Name"
```

- CI：[`.github/workflows/build-windows.yml`](../.github/workflows/build-windows.yml)
