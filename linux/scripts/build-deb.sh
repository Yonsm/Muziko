#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
LINUX_DIR="${ROOT_DIR}/linux"
VERSION="$(bash "${ROOT_DIR}/version.sh" "${1:-}")"
ARCH="$(dpkg --print-architecture 2>/dev/null || uname -m)"
case "${ARCH}" in
  x86_64) ARCH="amd64" ;;
  aarch64) ARCH="arm64" ;;
esac

BUILD_TIME="$(date '+%Y-%m-%d %H:%M:%S')"
STAGE_DIR="${ROOT_DIR}/dist/deb/muziko-desktop_${VERSION}_${ARCH}"
OUT_DEB="${ROOT_DIR}/dist/muziko-desktop_${VERSION}_${ARCH}.deb"

"${LINUX_DIR}/scripts/build-core.sh" "${VERSION}"

echo "==> 使用 Meson + Vala 编译 GTK4 原生客户端..."
cd "${LINUX_DIR}"
meson setup builddir --wipe -Dbuildtype=release -Dbuild_time="${BUILD_TIME}" 2>/dev/null || \
  meson setup builddir -Dbuildtype=release -Dbuild_time="${BUILD_TIME}"
meson compile -C builddir

rm -rf "${STAGE_DIR}"
mkdir -p \
  "${STAGE_DIR}/DEBIAN" \
  "${STAGE_DIR}/usr/bin" \
  "${STAGE_DIR}/usr/lib/muziko" \
  "${STAGE_DIR}/usr/share/applications" \
  "${STAGE_DIR}/usr/share/icons/hicolor/scalable/apps"

install -m 0755 "${LINUX_DIR}/builddir/muziko-desktop" "${STAGE_DIR}/usr/bin/muziko-desktop"
install -m 0755 "${LINUX_DIR}/lib/libmuziko.so" "${STAGE_DIR}/usr/lib/muziko/libmuziko.so"
install -m 0644 "${LINUX_DIR}/data/io.github.yonsm.Muziko.desktop" "${STAGE_DIR}/usr/share/applications/io.github.yonsm.Muziko.desktop"
install -m 0644 "${LINUX_DIR}/data/icons/hicolor/scalable/apps/io.github.yonsm.Muziko.svg" \
  "${STAGE_DIR}/usr/share/icons/hicolor/scalable/apps/io.github.yonsm.Muziko.svg"

cat > "${STAGE_DIR}/DEBIAN/control" <<EOF
Package: muziko-desktop
Version: ${VERSION#[vV]}
Section: sound
Priority: optional
Architecture: ${ARCH}
Maintainer: Yonsm
Depends: libgtk-4-1 (>= 4.10), libcairo2, libgdk-pixbuf-2.0-0, libjson-glib-1.0-0, libsoup-3.0-0, libgstreamer1.0-0, libgstreamer-plugins-base1.0-0, gstreamer1.0-plugins-base, gstreamer1.0-plugins-good, gstreamer1.0-plugins-bad, gstreamer1.0-plugins-ugly, gstreamer1.0-libav, xdg-desktop-portal
Description: Muziko (众乐乐) Linux native desktop client
 Native GTK4 + GStreamer desktop player with in-process Go backend.
EOF

mkdir -p "${ROOT_DIR}/dist"
dpkg-deb --build "${STAGE_DIR}" "${OUT_DEB}"
echo "==> 已生成 .deb 安装包: ${OUT_DEB}"
