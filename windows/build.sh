#!/usr/bin/env bash
set -euo pipefail

# Muziko Windows 统一构建脚本（本地 Windows MSYS2 / macOS & Linux 交叉编译与 CI 共用）
# 产出单文件可执行程序 muziko-desktop.exe（静态链接 Go c-archive 核心与 MinGW 运行库，零外部 DLL）。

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

# 自动识别本机 MSYS2/MinGW 与交叉编译工具链
HOST_OS="$(uname -s)"
IS_WIN_HOST=0
case "$HOST_OS" in
  MINGW*|MSYS*|CYGWIN*) IS_WIN_HOST=1 ;;
esac

if [ "$IS_WIN_HOST" -eq 1 ]; then
  CC_BIN="${CC:-gcc}"
  CXX_BIN="${CXX:-g++}"
  RC_BIN="${RC:-windres}"
else
  CC_BIN="${CC:-x86_64-w64-mingw32-gcc}"
  CXX_BIN="${CXX:-x86_64-w64-mingw32-g++}"
  RC_BIN="${RC:-x86_64-w64-mingw32-windres}"
fi

VERSION="$(bash "$ROOT_DIR/version.sh" "${MUZIKO_VERSION:-}")"
BUILD_TIME="$(date '+%Y-%m-%d %H:%M:%S')"

echo "=== [Windows 1/3] 编译 Go C-ABI 静态库 (libmuziko.a, v${VERSION}) ==="
mkdir -p "$ROOT_DIR/windows/lib"
rm -f "$ROOT_DIR/windows/lib/muziko.dll" "$ROOT_DIR/windows/lib/libmuziko.a" \
      "$ROOT_DIR/windows/lib/libmuziko.h" "$ROOT_DIR/windows/lib/muziko.h"
(cd "$ROOT_DIR/server" && go generate ./web)
(cd "$ROOT_DIR/server" && CGO_ENABLED=1 GOOS=windows GOARCH=amd64 CC="$CC_BIN" \
  go build -trimpath -tags no_svr \
  -ldflags="-s -w -buildid= -X 'muziko/config.Version=${VERSION}' -X 'muziko/config.BuildTime=${BUILD_TIME}'" \
  -buildmode=c-archive -o ../windows/lib/libmuziko.a ./cmd/muziko-capi)
mv -f "$ROOT_DIR/windows/lib/libmuziko.h" "$ROOT_DIR/windows/lib/muziko.h"

echo "=== [Windows 2/3] 编译 Win32 + Direct2D 单文件 GUI (CMake + MinGW x64) ==="
GENERATOR="${CMAKE_GENERATOR:-}"
if [ -z "$GENERATOR" ]; then
  if command -v ninja >/dev/null 2>&1; then
    GENERATOR="Ninja"
  else
    GENERATOR="MinGW Makefiles"
  fi
fi

CMAKE_ARGS=(
  -S "$ROOT_DIR/windows"
  -B "$ROOT_DIR/windows/build"
  -G "$GENERATOR"
  -DCMAKE_BUILD_TYPE=Release
  "-DCMAKE_CXX_COMPILER=${CXX_BIN}"
  "-DCMAKE_RC_COMPILER=${RC_BIN}"
  "-DMUZIKO_VERSION=${VERSION}"
)
if [ "$IS_WIN_HOST" -eq 0 ]; then
  CMAKE_ARGS+=(-DCMAKE_SYSTEM_NAME=Windows)
fi

# 若先前用不同生成器（如 VS）或编译器配置过，清理缓存避免冲突
CACHE_FILE="$ROOT_DIR/windows/build/CMakeCache.txt"
if [ -f "$CACHE_FILE" ]; then
  if ! grep -Fq "CMAKE_GENERATOR:INTERNAL=${GENERATOR}" "$CACHE_FILE" || \
     ! grep -E '^CMAKE_CXX_COMPILER:(STRING|FILEPATH)=' "$CACHE_FILE" | grep -Fq "${CXX_BIN}"; then
    rm -rf "$ROOT_DIR/windows/build"
  fi
fi

cmake "${CMAKE_ARGS[@]}"
cmake --build "$ROOT_DIR/windows/build" --parallel

EXE_PATH="$ROOT_DIR/windows/build/muziko-desktop.exe"
if [ ! -f "$EXE_PATH" ]; then
  EXE_PATH="$ROOT_DIR/windows/build/Release/muziko-desktop.exe"
fi

echo "=== [Windows 3/3] 打包单二进制产物与校验和 ==="
STAGE="$DIST_DIR/muziko-windows-amd64"
rm -rf "$STAGE"
mkdir -p "$STAGE"
cp "$EXE_PATH" "$STAGE/muziko-desktop.exe"
cp "$EXE_PATH" "$DIST_DIR/muziko-windows-amd64.exe"
cp "$ROOT_DIR/windows/README.md" "$STAGE/README.txt"

SHA_CMD="sha256sum"
if ! command -v sha256sum >/dev/null 2>&1; then
  SHA_CMD="shasum -a 256"
fi
(cd "$STAGE" && $SHA_CMD muziko-desktop.exe > SHA256SUMS.txt)

ZIP_NAME="muziko-windows-amd64.zip"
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
(cd "$DIST_DIR" && $SHA_CMD "$ZIP_NAME" >> "$STAGE/SHA256SUMS.txt")
ls -lh "$DIST_DIR/muziko-windows-amd64.exe" "$ZIP_PATH"
