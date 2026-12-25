# Muziko Linux

通用功能与数据说明见 [根目录 README](../README.md)。

Vala + GTK4（≥4.10）+ GStreamer 1.0（`playbin` + `scaletempo`），应用 ID 为 `me.muziko.linux`，通过 `vapi/muziko.vapi` 静态链接进程内 Go 核心 `libmuziko.a`（`-tags no_svr`，单二进制分发），集成 D-Bus MPRIS2（`org.mpris.MediaPlayer2.muziko`）、`GLib.NetworkMonitor` 弱网恢复续播与 XDG Desktop Portal 文件选择，支持命令行直接打开本地音频文件、右键上下文菜单与 `Ctrl+R/F5` 定向刷新。

## 安装与运行

- **`.deb`**：通过 `sudo apt install ./muziko-linux-<arch>.deb` 安装，会自动通过 `apt` 安装所需系统依赖。
- **AppImage**：为保持轻量未内置 GTK4 / GStreamer 运行库，要求系统具备 **GTK4 ≥ 4.10**（如 Ubuntu 24.04+ / Debian 13+ / Fedora 39+ / Arch Linux）。若缺少动态库，启动时会输出缺失列表，可按发行版安装运行时依赖：

```sh
# Ubuntu / Debian
sudo apt-get install -y libgtk-4-1 libcairo2 libgdk-pixbuf-2.0-0 librsvg2-common libjson-glib-1.0-0 libsoup-3.0-0 libgstreamer1.0-0 libgstreamer-plugins-base1.0-0 gstreamer1.0-plugins-base gstreamer1.0-plugins-good gstreamer1.0-plugins-bad gstreamer1.0-plugins-ugly gstreamer1.0-libav xdg-desktop-portal

# Fedora
sudo dnf install -y gtk4 json-glib libsoup3 gstreamer1 gstreamer1-plugins-base gstreamer1-plugins-good gstreamer1-plugins-bad-free gstreamer1-plugins-ugly-free xdg-desktop-portal

# Arch Linux
sudo pacman -S --needed gtk4 json-glib libsoup3 gstreamer gst-plugins-base gst-plugins-good gst-plugins-bad gst-plugins-ugly gst-libav xdg-desktop-portal
```

## 构建依赖（Ubuntu 24.04 / Debian）

```sh
sudo apt-get update
sudo apt-get install -y \
  golang-go build-essential pkg-config meson ninja-build valac \
  libgtk-4-dev libjson-glib-dev libsoup-3.0-dev \
  libgstreamer1.0-dev libgstreamer-plugins-base1.0-dev libcairo2-dev \
  gstreamer1.0-plugins-good gstreamer1.0-plugins-bad \
  gstreamer1.0-plugins-ugly gstreamer1.0-libav xdg-desktop-portal iso-codes
```

## 编译与打包

```sh
# 编译 Go 静态库（linux/lib/libmuziko.a）
bash linux/build.sh core

# 编译客户端（Meson Release 默认开启 -Os / LTO / strip）
cd linux
meson setup builddir -Dbuildtype=release -Dbuild_time="$(date '+%Y-%m-%d %H:%M:%S')"
meson compile -C builddir
./builddir/muziko-desktop
```

打包 `.deb` 或 AppImage（产物在 `dist/`，支持 `MUZIKO_VERSION` 覆写版本号）：

```sh
bash linux/build.sh deb
bash linux/build.sh appimage
bash linux/build.sh all
```

## 数据路径

- 数据目录：`$XDG_CONFIG_HOME/Muziko/`（默认 `~/.config/Muziko/`），设备本地配置存同目录 `muziko.cfg`。
- CI：[`.github/workflows/build-linux.yml`](../.github/workflows/build-linux.yml)
