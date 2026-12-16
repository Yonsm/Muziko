#!/usr/bin/env bash
set -euo pipefail

# Muziko Windows 统一构建脚本（本地 Windows MSYS2 / macOS & Linux 交叉编译与 CI 共用）
# 用法:
#   bash windows/build.sh [amd64|arm64|all]   (也可通过 WIN_ARCH=arm64 指定，默认 amd64)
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

HOST_OS="$(uname -s)"
IS_WIN_HOST=0
case "$HOST_OS" in
  MINGW*|MSYS*|CYGWIN*) IS_WIN_HOST=1 ;;
esac

DEFAULT_ARCH="amd64"
if [ "$IS_WIN_HOST" -eq 1 ]; then
  case "$(uname -m)" in
    arm64|aarch64|ARM64) DEFAULT_ARCH="arm64" ;;
  esac
fi

REQ_ARCH="${1:-${WIN_ARCH:-$DEFAULT_ARCH}}"
case "$REQ_ARCH" in
  amd64|x64|x86_64) ARCHES=("amd64") ;;
  arm64|aarch64) ARCHES=("arm64") ;;
  all) ARCHES=("amd64" "arm64") ;;
  *) echo "ERROR: 未知 Windows 架构: $REQ_ARCH (支持 amd64 | arm64 | all)" >&2; exit 2 ;;
esac

VERSION="$(bash "$ROOT_DIR/version.sh" "${MUZIKO_VERSION:-}")"
BUILD_TIME="$(date '+%Y-%m-%d %H:%M:%S')"

GENERATOR="${CMAKE_GENERATOR:-}"
if [ -z "$GENERATOR" ]; then
  if command -v ninja >/dev/null 2>&1; then
    GENERATOR="Ninja"
  else
    GENERATOR="MinGW Makefiles"
  fi
fi

SHA_CMD="sha256sum"
if ! command -v sha256sum >/dev/null 2>&1; then
  SHA_CMD="shasum -a 256"
fi

(cd "$ROOT_DIR/server" && go generate ./web)

for ARCH in "${ARCHES[@]}"; do
  if [ "$ARCH" = "arm64" ]; then
    GO_ARCH="arm64"
    TRIPLET="aarch64-w64-mingw32"
    CMAKE_PROC="ARM64"
    ARCH_TAG="arm64"
  else
    GO_ARCH="amd64"
    TRIPLET="x86_64-w64-mingw32"
    CMAKE_PROC="AMD64"
    ARCH_TAG="x64"
  fi

  if [ "$IS_WIN_HOST" -eq 1 ]; then
    CC_BIN="${CC:-gcc}"
    CXX_BIN="${CXX:-g++}"
    RC_BIN="${RC:-windres}"
  else
    CC_BIN="${CC:-${TRIPLET}-gcc}"
    CXX_BIN="${CXX:-${TRIPLET}-g++}"
    RC_BIN="${RC:-${TRIPLET}-windres}"
  fi

  if ! command -v "$CXX_BIN" >/dev/null 2>&1; then
    echo "ERROR: 未找到 ${ARCH} 交叉编译器 '${CXX_BIN}'。请安装包含 ${TRIPLET} 的 llvm-mingw 工具链（或将 TOOLCHAIN/bin 加入 PATH）。" >&2
    exit 1
  fi

  LIB_DIR="$ROOT_DIR/windows/lib/$ARCH"
  BUILD_DIR="${WIN_BUILD_DIR:-$ROOT_DIR/windows/build}/$ARCH"

  echo "=== [Windows/$ARCH 1/3] 编译 Go C-ABI 静态库 (libmuziko.a, v${VERSION}) ==="
  mkdir -p "$LIB_DIR"
  rm -f "$LIB_DIR/muziko.dll" "$LIB_DIR/libmuziko.a" "$LIB_DIR/libmuziko.h" "$LIB_DIR/muziko.h"
  (cd "$ROOT_DIR/server" && CGO_ENABLED=1 GOOS=windows GOARCH="$GO_ARCH" CC="$CC_BIN" \
    go build -trimpath -tags no_svr \
    -ldflags="-s -w -buildid= -X 'muziko/config.Version=${VERSION}' -X 'muziko/config.BuildTime=${BUILD_TIME}'" \
    -buildmode=c-archive -o "$LIB_DIR/libmuziko.a" ./cmd/muziko-capi)
  mv -f "$LIB_DIR/libmuziko.h" "$LIB_DIR/muziko.h"

  echo "=== [Windows/$ARCH 2/3] 编译 Win32 + Direct2D 单文件 GUI (CMake + MinGW ${ARCH_TAG}) ==="
  CMAKE_ARGS=(
    -S "$ROOT_DIR/windows"
    -B "$BUILD_DIR"
    -G "$GENERATOR"
    -DCMAKE_BUILD_TYPE=Release
    "-DCMAKE_CXX_COMPILER=${CXX_BIN}"
    "-DCMAKE_RC_COMPILER=${RC_BIN}"
    "-DMUZIKO_VERSION=${VERSION}"
    "-DMUZIKO_LIB_DIR=${LIB_DIR}"
  )
  if [ "$IS_WIN_HOST" -eq 0 ]; then
    CMAKE_ARGS+=(-DCMAKE_SYSTEM_NAME=Windows "-DCMAKE_SYSTEM_PROCESSOR=${CMAKE_PROC}")
  fi

  CACHE_FILE="$BUILD_DIR/CMakeCache.txt"
  if [ -f "$CACHE_FILE" ]; then
    if ! grep -Fq "CMAKE_GENERATOR:INTERNAL=${GENERATOR}" "$CACHE_FILE" || \
       ! grep -E '^CMAKE_CXX_COMPILER:(STRING|FILEPATH)=' "$CACHE_FILE" | grep -Fq "${CXX_BIN}"; then
      rm -rf "$BUILD_DIR"
    fi
  fi

  cmake "${CMAKE_ARGS[@]}"
  cmake --build "$BUILD_DIR" --parallel

  EXE_PATH="$BUILD_DIR/muziko-desktop.exe"
  if [ ! -f "$EXE_PATH" ]; then
    EXE_PATH="$BUILD_DIR/Release/muziko-desktop.exe"
  fi

  echo "=== [Windows/$ARCH 3/3] 打包单二进制产物与校验和 ==="
  STAGE="$DIST_DIR/muziko-windows-$ARCH"
  rm -rf "$STAGE"
  mkdir -p "$STAGE"
  cp "$EXE_PATH" "$STAGE/muziko-desktop.exe"
  cp "$EXE_PATH" "$DIST_DIR/muziko-windows-$ARCH.exe"
  cp "$ROOT_DIR/windows/README.md" "$STAGE/README.txt"

  (cd "$STAGE" && $SHA_CMD muziko-desktop.exe > SHA256SUMS.txt)

  ZIP_NAME="muziko-windows-$ARCH.zip"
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
  ls -lh "$DIST_DIR/muziko-windows-$ARCH.exe" "$ZIP_PATH"
done
