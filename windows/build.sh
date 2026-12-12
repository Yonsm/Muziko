#!/usr/bin/env bash
set -euo pipefail

# Muziko Windows 统一构建脚本（本地与 CI 共用，需在 Windows Git Bash / MSYS2 环境下运行）

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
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

echo "=== [Windows 1/3] 编译 Go C-ABI 动态库 (muziko.dll, v${VERSION}) ==="
mkdir -p "$ROOT_DIR/windows/lib"
(cd "$ROOT_DIR/server" && go generate ./web)
(cd "$ROOT_DIR/server" && CGO_ENABLED=1 GOOS=windows GOARCH=amd64 CC="${CC:-gcc}" \
  go build -trimpath -tags no_svr \
  -ldflags="-s -w -buildid= -X 'muziko/config.Version=${VERSION}' -X 'muziko/config.BuildTime=${BUILD_TIME}'" \
  -buildmode=c-shared -o ../windows/lib/muziko.dll ./cmd/muziko-capi)

echo "=== [Windows 2/3] 编译 Win32 + Direct2D GUI (CMake + MSVC x64) ==="
cmake -S "$ROOT_DIR/windows" -B "$ROOT_DIR/windows/build" -G "${CMAKE_GENERATOR:-Visual Studio 17 2022}" -A x64 "-DMUZIKO_VERSION=${VERSION}"
cmake --build "$ROOT_DIR/windows/build" --config Release --parallel

echo "=== [Windows 3/3] 打包便携压缩包与校验和 ==="
STAGE="$DIST_DIR/muziko-windows-amd64"
rm -rf "$STAGE"
mkdir -p "$STAGE"
cp "$ROOT_DIR/windows/build/Release/muziko-desktop.exe" "$STAGE/"
cp "$ROOT_DIR/windows/lib/muziko.dll" "$STAGE/"
cp "$ROOT_DIR/windows/README.md" "$STAGE/README.txt"

(cd "$STAGE" && sha256sum muziko-desktop.exe muziko.dll > SHA256SUMS.txt)

ZIP_NAME="muziko-windows-amd64-${VERSION}.zip"
ZIP_PATH="$DIST_DIR/$ZIP_NAME"
rm -f "$ZIP_PATH"
if command -v zip >/dev/null 2>&1; then
  (cd "$STAGE" && zip -qr "$ZIP_PATH" .)
else
  WIN_STAGE="$STAGE"; WIN_ZIP="$ZIP_PATH"
  if command -v cygpath >/dev/null 2>&1; then
    WIN_STAGE="$(cygpath -w "$STAGE")"; WIN_ZIP="$(cygpath -w "$ZIP_PATH")"
  fi
  powershell.exe -NoProfile -Command "Compress-Archive -Path '$WIN_STAGE/*' -DestinationPath '$WIN_ZIP'"
fi
(cd "$DIST_DIR" && sha256sum "$ZIP_NAME" >> "$STAGE/SHA256SUMS.txt")
ls -lh "$ZIP_PATH"
