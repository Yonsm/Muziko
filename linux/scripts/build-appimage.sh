#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
LINUX_DIR="${ROOT_DIR}/linux"
VERSION="$(bash "${ROOT_DIR}/version.sh" "${1:-}")"
ARCH="$(uname -m)"
APPDIR="${ROOT_DIR}/dist/AppDir"
OUT_APPIMAGE="${ROOT_DIR}/dist/Muziko-${VERSION}-${ARCH}.AppImage"
BUILD_TIME="$(date '+%Y-%m-%d %H:%M:%S')"

if [ "${SKIP_BUILD:-0}" != "1" ]; then
  "${LINUX_DIR}/scripts/build-core.sh" "${VERSION}"

  echo "==> 使用 Meson + Vala 编译 GTK4 原生客户端..."
  cd "${LINUX_DIR}"
  meson setup builddir --wipe -Dbuildtype=release -Dbuild_time="${BUILD_TIME}" 2>/dev/null || \
    meson setup builddir -Dbuildtype=release -Dbuild_time="${BUILD_TIME}"
  meson compile -C builddir
fi

rm -rf "${APPDIR}"
mkdir -p \
  "${APPDIR}/usr/bin" \
  "${APPDIR}/usr/lib" \
  "${APPDIR}/usr/share/applications" \
  "${APPDIR}/usr/share/icons/hicolor/scalable/apps"

install -m 0755 "${LINUX_DIR}/builddir/muziko-desktop" "${APPDIR}/usr/bin/muziko-desktop"
install -m 0755 "${LINUX_DIR}/lib/libmuziko.so" "${APPDIR}/usr/lib/libmuziko.so"
install -m 0644 "${LINUX_DIR}/data/io.github.yonsm.Muziko.desktop" "${APPDIR}/usr/share/applications/io.github.yonsm.Muziko.desktop"
install -m 0644 "${LINUX_DIR}/data/io.github.yonsm.Muziko.desktop" "${APPDIR}/io.github.yonsm.Muziko.desktop"
install -m 0644 "${LINUX_DIR}/data/icons/hicolor/scalable/apps/io.github.yonsm.Muziko.svg" \
  "${APPDIR}/usr/share/icons/hicolor/scalable/apps/io.github.yonsm.Muziko.svg"
install -m 0644 "${LINUX_DIR}/data/icons/hicolor/scalable/apps/io.github.yonsm.Muziko.svg" \
  "${APPDIR}/io.github.yonsm.Muziko.svg"
if [ -f "${ROOT_DIR}/server/web/icon-512.png" ]; then
  install -m 0644 "${ROOT_DIR}/server/web/icon-512.png" "${APPDIR}/io.github.yonsm.Muziko.png"
  cp "${APPDIR}/io.github.yonsm.Muziko.png" "${APPDIR}/.DirIcon"
fi

cat > "${APPDIR}/AppRun" <<'EOF'
#!/usr/bin/env bash
HERE="$(dirname "$(readlink -f "${0}")")"
export LD_LIBRARY_PATH="${HERE}/usr/lib:${LD_LIBRARY_PATH:-}"
export XDG_DATA_DIRS="${HERE}/usr/share:${XDG_DATA_DIRS:-/usr/local/share:/usr/share}"
exec "${HERE}/usr/bin/muziko-desktop" "$@"
EOF
chmod +x "${APPDIR}/AppRun"

mkdir -p "${ROOT_DIR}/dist"
APPIMAGETOOL_BIN="${APPIMAGETOOL:-appimagetool}"
if command -v "${APPIMAGETOOL_BIN}" >/dev/null 2>&1; then
  ARCH="${ARCH}" APPIMAGE_EXTRACT_AND_RUN=1 "${APPIMAGETOOL_BIN}" "${APPDIR}" "${OUT_APPIMAGE}"
  echo "==> 已生成 AppImage: ${OUT_APPIMAGE}"
else
  echo "==> 已生成 AppDir 目录: ${APPDIR}（安装 appimagetool 后可直接打包为 AppImage）"
fi
