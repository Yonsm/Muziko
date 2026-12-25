#!/usr/bin/env bash
set -euo pipefail

# Muziko 全端统一本地构建入口：
#   bash build.sh                          # 自动构建当前系统支持的全部端（server + 其余端按字母序）
#   bash build.sh server android apple     # 指定构建目标（支持 --clean）
#   目标: all | server | server-cross | android | android-jni | android-install | apple | macos | ios | linux | windows

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DIST_DIR="${DIST_DIR:-$ROOT_DIR/dist}"
export DIST_DIR
export PATH="/opt/homebrew/bin:/usr/local/go/bin:/usr/local/bin:$PATH"
[ -d "$HOME/.local/opt/llvm-mingw/bin" ] && export PATH="$HOME/.local/opt/llvm-mingw/bin:$PATH"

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

build_windows_cross() {
  [ -d "$ROOT_DIR/windows" ] || return 0
  local has_amd64=0 has_arm64=0
  command -v x86_64-w64-mingw32-g++ >/dev/null 2>&1 && has_amd64=1
  command -v aarch64-w64-mingw32-g++ >/dev/null 2>&1 && has_arm64=1
  if [ "$has_amd64" -eq 0 ] && [ "$has_arm64" -eq 0 ]; then
    echo "==> 跳过 Windows 客户端交叉编译（未检测到 *-w64-mingw32-g++）"
    return 0
  fi
  local arch="${WIN_ARCH:-}"
  if [ -z "$arch" ]; then
    if [ "$has_amd64" -eq 1 ] && [ "$has_arm64" -eq 1 ]; then
      arch="all"
    elif [ "$has_amd64" -eq 1 ]; then
      arch="amd64"
    else
      arch="arm64"
    fi
  fi
  bash "$ROOT_DIR/windows/build.sh" "$arch"
}

TARGETS=()
for arg in "$@"; do
  case "$arg" in
    --clean) rm -rf "$DIST_DIR" ;;
    -h|--help) sed -n '4,7p' "${BASH_SOURCE[0]}" | sed 's/^# \?//'; exit 0 ;;
    *) TARGETS+=("$arg") ;;
  esac
done
mkdir -p "$DIST_DIR"
[ "${#TARGETS[@]}" -eq 0 ] && TARGETS=("all")

for t in "${TARGETS[@]}"; do
  case "$t" in
    all)
      bash "$ROOT_DIR/server/build.sh" cross
      case "$(uname -s)" in
        Darwin)
          [ -d "$ROOT_DIR/android" ] && bash "$ROOT_DIR/android/build.sh" all
          [ -d "$ROOT_DIR/apple" ] && bash "$ROOT_DIR/apple/build.sh" all
          build_windows_cross
          ;;
        Linux)
          [ -d "$ROOT_DIR/android" ] && bash "$ROOT_DIR/android/build.sh" all
          [ -d "$ROOT_DIR/linux" ] && bash "$ROOT_DIR/linux/build.sh" all
          build_windows_cross
          ;;
        MINGW*|MSYS*|CYGWIN*)
          [ -d "$ROOT_DIR/windows" ] && bash "$ROOT_DIR/windows/build.sh"
          ;;
      esac
      ;;
    server) bash "$ROOT_DIR/server/build.sh" build ;;
    server-cross) bash "$ROOT_DIR/server/build.sh" cross ;;
    android) bash "$ROOT_DIR/android/build.sh" all ;;
    android-jni) bash "$ROOT_DIR/android/build.sh" jni ;;
    android-install) bash "$ROOT_DIR/android/build.sh" install ;;
    apple) bash "$ROOT_DIR/apple/build.sh" all ;;
    macos|ios) bash "$ROOT_DIR/apple/build.sh" "$t" ;;
    linux) bash "$ROOT_DIR/linux/build.sh" all ;;
    windows)
      case "$(uname -s)" in
        MINGW*|MSYS*|CYGWIN*) bash "$ROOT_DIR/windows/build.sh" ;;
        *) build_windows_cross ;;
      esac
      ;;
    *) echo "ERROR: 未知构建目标: $t" >&2; exit 2 ;;
  esac
done

echo "=== 完成: $DIST_DIR ==="
ls -lh "$DIST_DIR"
