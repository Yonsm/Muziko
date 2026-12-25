#!/usr/bin/env bash
set -euo pipefail

# Muziko Linux 统一构建脚本（本地与 CI 共用）：
#   bash linux/build.sh [all|core|deb|appimage]

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LINUX_DIR="$ROOT_DIR/linux"
DIST_DIR="${DIST_DIR:-$ROOT_DIR/dist}"

if [ -f "$ROOT_DIR/.env" ]; then
  while IFS= read -r line || [ -n "$line" ]; do
    line="${line%$'\r'}"; line="${line#"${line%%[![:space:]]*}"}"
    [ -z "$line" ] || [[ "$line" == \#* ]] || [[ "$line" != *=* ]] && continue
    k="${line%%=*}"; v="${line#*=}"; k="${k%"${k##*[![:space:]]}"}"
    [[ "$v" =~ ^\".*\"$ || "$v" =~ ^\'.*\'$ ]] && v="${v:1:${#v}-2}"
    [[ "$v" == "~/"* ]] && v="$HOME/${v#~/}"
    [ -z "${!k+x}" ] && export "$k=$v"
  done < "$ROOT_DIR/.env"
fi

VERSION="$(bash "$ROOT_DIR/version.sh" "${MUZIKO_VERSION:-}")"
BUILD_TIME="$(date '+%Y-%m-%d %H:%M:%S')"

build_core() {
  local out_dir="$LINUX_DIR/lib"
  local out_file="$out_dir/libmuziko.a"
  local ldflags="-s -w -buildid= -X 'muziko/config.Version=${VERSION}' -X 'muziko/config.BuildTime=${BUILD_TIME}'"
  mkdir -p "$out_dir"
  rm -f "$out_dir/libmuziko.so"
  echo "==> 编译进程内 Go 静态库: $out_file"
  (cd "$ROOT_DIR/server" && go generate ./web)
  (cd "$ROOT_DIR/server" && CGO_ENABLED=1 go build -tags netcgo,no_svr -trimpath -buildmode=c-archive -ldflags="$ldflags" -o "$out_file" ./cmd/muziko-capi)
  echo "==> 已生成: $out_file"
}

build_gtk() {
  build_core
  echo "==> 使用 Meson + Vala 编译 GTK4 原生客户端 (v${VERSION})..."
  (cd "$LINUX_DIR" && \
    if [ -f builddir/build.ninja ]; then
      meson setup builddir --reconfigure -Dbuildtype=release -Dapp_version="$VERSION" -Dbuild_time="$BUILD_TIME"
    else
      meson setup builddir -Dbuildtype=release -Dapp_version="$VERSION" -Dbuild_time="$BUILD_TIME"
    fi && \
    meson compile -C builddir)
}

pack_deb() {
  [ "${SKIP_BUILD:-0}" = "1" ] || build_gtk
  local arch
  arch="$(dpkg --print-architecture 2>/dev/null || uname -m)"
  case "$arch" in x86_64) arch="amd64" ;; aarch64) arch="arm64" ;; esac

  local stage="$DIST_DIR/deb/muziko-linux-${arch}"
  local out="$DIST_DIR/muziko-linux-${arch}.deb"
  rm -rf "$stage"
  mkdir -p "$stage/DEBIAN" "$stage/usr/bin" \
    "$stage/usr/share/applications" "$stage/usr/share/icons/hicolor/scalable/apps"

  install -m 0755 "$LINUX_DIR/builddir/muziko-desktop" "$stage/usr/bin/muziko-desktop"
  install -m 0644 "$LINUX_DIR/data/me.muziko.linux.desktop" "$stage/usr/share/applications/me.muziko.linux.desktop"
  install -m 0644 "$LINUX_DIR/data/icons/hicolor/scalable/apps/me.muziko.linux.svg" \
    "$stage/usr/share/icons/hicolor/scalable/apps/me.muziko.linux.svg"

  cat > "$stage/DEBIAN/control" <<EOF
Package: muziko-desktop
Version: ${VERSION#[vV]}
Section: sound
Priority: optional
Architecture: ${arch}
Maintainer: Yonsm
Depends: libgtk-4-1 (>= 4.10), libcairo2, libgdk-pixbuf-2.0-0, librsvg2-common, libjson-glib-1.0-0, libsoup-3.0-0, libgstreamer1.0-0, libgstreamer-plugins-base1.0-0, gstreamer1.0-plugins-base, gstreamer1.0-plugins-good, gstreamer1.0-plugins-bad, gstreamer1.0-plugins-ugly, gstreamer1.0-libav, xdg-desktop-portal
Recommends: iso-codes
Description: Muziko (众乐乐) Linux native desktop client
 Native GTK4 + GStreamer desktop player with in-process Go backend.
EOF

  mkdir -p "$DIST_DIR"
  dpkg-deb --root-owner-group --build "$stage" "$out"
  echo "==> 已生成 .deb 安装包: $out"
}

pack_appimage() {
  [ "${SKIP_BUILD:-0}" = "1" ] || build_gtk
  local arch out_arch appdir out tool
  arch="$(uname -m)"
  out_arch="$arch"
  case "$arch" in x86_64) out_arch="amd64" ;; aarch64) out_arch="arm64" ;; esac
  appdir="$DIST_DIR/AppDir"
  out="$DIST_DIR/muziko-linux-${out_arch}.AppImage"

  rm -rf "$appdir"
  mkdir -p "$appdir/usr/bin" \
    "$appdir/usr/share/applications" "$appdir/usr/share/icons/hicolor/scalable/apps"

  install -m 0755 "$LINUX_DIR/builddir/muziko-desktop" "$appdir/usr/bin/muziko-desktop"
  install -m 0644 "$LINUX_DIR/data/me.muziko.linux.desktop" "$appdir/usr/share/applications/me.muziko.linux.desktop"
  install -m 0644 "$LINUX_DIR/data/me.muziko.linux.desktop" "$appdir/me.muziko.linux.desktop"
  install -m 0644 "$LINUX_DIR/data/icons/hicolor/scalable/apps/me.muziko.linux.svg" \
    "$appdir/usr/share/icons/hicolor/scalable/apps/me.muziko.linux.svg"
  install -m 0644 "$LINUX_DIR/data/icons/hicolor/scalable/apps/me.muziko.linux.svg" \
    "$appdir/me.muziko.linux.svg"
  if [ -f "$ROOT_DIR/server/web/icon-512.png" ]; then
    install -m 0644 "$ROOT_DIR/server/web/icon-512.png" "$appdir/me.muziko.linux.png"
    cp "$appdir/me.muziko.linux.png" "$appdir/.DirIcon"
  fi

  cat > "$appdir/AppRun" <<'EOF'
#!/usr/bin/env bash
HERE="$(dirname "$(readlink -f "${0}")")"
export XDG_DATA_DIRS="${HERE}/usr/share:${XDG_DATA_DIRS:-/usr/local/share:/usr/share}"
if command -v ldd >/dev/null 2>&1; then
  missing="$(ldd "${HERE}/usr/bin/muziko-desktop" 2>/dev/null | grep 'not found' || true)"
  if [ -n "$missing" ]; then
    printf 'Muziko AppImage 缺少系统运行时动态库：\n%s\n请安装 GTK4 (>= 4.10) / libsoup-3.0 / GStreamer 1.0 运行库，或使用 .deb 自动安装依赖（详见 linux/README.md）。\n' "$missing" >&2
    exit 1
  fi
fi
exec "${HERE}/usr/bin/muziko-desktop" "$@"
EOF
  chmod +x "$appdir/AppRun"

  mkdir -p "$DIST_DIR"
  tool="${APPIMAGETOOL:-appimagetool}"
  if command -v "$tool" >/dev/null 2>&1; then
    ARCH="$arch" APPIMAGE_EXTRACT_AND_RUN=1 "$tool" "$appdir" "$out"
    echo "==> 已生成 AppImage: $out"
  else
    echo "==> 已生成 AppDir 目录: $appdir（安装 appimagetool 后可直接打包为 AppImage）"
  fi
}

case "${1:-all}" in
  core) build_core ;;
  deb) pack_deb ;;
  appimage) pack_appimage ;;
  all)
    pack_deb
    if [ -n "${APPIMAGETOOL:-}" ] || command -v appimagetool >/dev/null 2>&1; then
      SKIP_BUILD=1 pack_appimage
    fi
    ;;
  -h|--help) sed -n '4,5p' "${BASH_SOURCE[0]}" | sed 's/^# \?//' ;;
  *) echo "Usage: $0 [all|core|deb|appimage]" >&2; exit 2 ;;
esac
