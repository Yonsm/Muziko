# Muziko Windows

通用功能与数据说明见 [根目录 README](../README.md)。

C++20 + Win32 + Direct2D + DirectWrite + DirectComposition + Media Foundation + 纯 COM SMTC，程序集标识为 `me.muziko.windows`，零第三方依赖，静态链接 Go 核心（`libmuziko.a`，`-tags no_svr`）与 MinGW 运行库，真正单 `.exe` 免安装分发（仅依赖 Windows 系统自带 DLL）。

- **平台范围**：Windows 10（1809+）/ Windows 11 x64（`amd64`）与 ARM64（`arm64`）。
- **平台交互**：全量深浅色主题化弹窗与 D2D 主题浮层菜单（支持 `WM_SETTINGCHANGE` 系统深浅色实时跟随）；页内常驻搜索栏（含历史浮层、本地过滤与天书直导）、自动无限滚动与音频文件/文件夹拖拽播放；沉浸播放页工具卡与队列拖拽排序/定位当前/播客未听筛选；播放内核支持断网防抖恢复、下一首预取、缓冲卡顿续期与磁盘封面缓存（240 项 LRU / 768px 高清档位）；支持系统托盘与智能关闭策略、SMTC 本地封面/进度时间轴/系统 Seek 回调，以及全套快捷键（`Space`、`←/→`、`Shift+←/→`、`Ctrl+Alt+←/→`、`Ctrl+↑/↓`、`M`/`Ctrl+Shift+M`、`F`/`Ctrl+D`、`L`/`Ctrl+L`、`Q`/`Ctrl+U`、`/`/`Ctrl+F`、`Ctrl+R`/`F5`、`Ctrl+1~5`、`Ctrl+,`、`Ctrl+I`、`Ctrl+Shift+D`、`Ctrl+Alt+D`、`Ctrl+W`、`Ctrl+Q`、`Esc`）。

## 运行与数据路径

- **标准运行**：直接运行单个 `muziko-desktop.exe`（无需附带 `muziko.dll` 或 VC++ 运行库），默认将数据与封面磁盘缓存存放在 `%APPDATA%\Muziko\`（含 `muziko.json`、`muziko.cfg`、`muziko.vip`、`muziko.src`、`muziko.cache`、`muziko.remote` 与 `muziko.cover\`）；默认曲库按 `<exeDir>\Music` → `<dataDir>\Music` → `%USERPROFILE%\Music` 查找。
- **绿色 / 便携模式**：只需在 `muziko-desktop.exe` 同目录放入一个 `muziko.json`（新建空文件或拷入已有备份均可），即可开启全绿色模式——全部数据、设备配置与封面缓存均留在程序目录，不写 `%APPDATA%` 或 `%LOCALAPPDATA%`；同目录放 `Music\` 即可自动识别为便携曲库（未手动切换曲库时不会在 `muziko.cfg` 写死绝对路径，拷入 U 盘或更换盘符均可直接使用）。
- **彻底清理（零系统痕迹）**：在「偏好设置 → 用户数据 → 清除 → 彻底清理」中会按白名单删除上述 `muziko.*` 与 `muziko.cover\`（保留 `Music\` 及同目录其他文件，非便携目录清空后一并移除空目录），同时删除 `HKCU\Software\Classes\muziko` 协议注册表项并退出，不留系统痕迹。

## 构建与校验（x64 / ARM64）

全链路使用 MinGW-w64（UCRT64）或 `llvm-mingw`，无需 MSVC，支持在 Windows（MSYS2 UCRT64）或 macOS / Linux 上直接交叉编译，通过统一脚本一键产出单文件 `muziko-windows-<arch>.exe`（与 CI 共用，支持 `MUZIKO_VERSION` 覆写）：

```sh
bash windows/build.sh [amd64|arm64|all]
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
