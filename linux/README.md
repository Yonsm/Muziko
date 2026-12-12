# Muziko Linux

通用功能与数据说明见 [根目录 README](../README.md)。

Vala + GTK4（≥4.10）+ GStreamer 1.0（`playbin` + `scaletempo`），应用 ID 为 `me.muziko.linux`，通过 `vapi/muziko.vapi` 进程内调用 `libmuziko.so`（`-tags no_svr`），集成 D-Bus MPRIS2（`org.mpris.MediaPlayer2.muziko`）、`GLib.NetworkMonitor` 弱网恢复续播与 XDG Desktop Portal 文件选择，支持命令行直接打开本地音频文件、右键上下文菜单与 `Ctrl+R/F5` 定向刷新。

## 构建依赖（Ubuntu 24.04 / Debian）

```sh
sudo apt-get update
sudo apt-get install -y \
  golang-go build-essential pkg-config meson ninja-build valac \
  libgtk-4-dev libjson-glib-dev libsoup-3.0-dev \
  libgstreamer1.0-dev libgstreamer-plugins-base1.0-dev libcairo2-dev \
  gstreamer1.0-plugins-good gstreamer1.0-plugins-bad \
  gstreamer1.0-plugins-ugly gstreamer1.0-libav xdg-desktop-portal
```

## 编译与打包

```sh
# 编译 Go 共享库（linux/lib/libmuziko.so）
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
