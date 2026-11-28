# Muziko Linux

通用功能与数据说明见 [根目录 README](../README.md)。

Vala + GTK4（≥4.10）+ GStreamer 1.0（`playbin` + `scaletempo`），通过 `vapi/muziko.vapi` 进程内调用 `libmuziko.so`（`-tags no_svr`），集成 D-Bus MPRIS2（`org.mpris.MediaPlayer2.muziko`）与 XDG Desktop Portal 文件选择，支持命令行直接打开本地音频文件。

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
linux/scripts/build-core.sh

# 编译客户端（Meson Release 默认开启 -Os / LTO / strip）
cd linux
meson setup builddir -Dbuildtype=release -Dbuild_time="$(date '+%Y-%m-%d %H:%M:%S')"
meson compile -C builddir
./builddir/muziko-desktop
```

打包 `.deb` 或 AppImage（产物在 `dist/`）：

```sh
./linux/scripts/build-deb.sh
./linux/scripts/build-appimage.sh
```

## 数据路径

- 数据目录：`$XDG_CONFIG_HOME/Muziko/`（默认 `~/.config/Muziko/`），设备本地配置存同目录 `config.json`。
- CI：[`.github/workflows/build-linux.yml`](../.github/workflows/build-linux.yml)
