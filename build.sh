#!/usr/bin/env bash
set -euo pipefail

# Muziko 全端统一本地构建入口：
#   bash build.sh                          # 自动构建当前系统支持的全部端（server + 其余端按字母序）
#   bash build.sh server android apple     # 指定构建目标（支持 --clean）
#   目标: all | server | server-cross | android | android-jni | android-install | apple | macos | ios | tvos | linux | windows

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DIST_DIR="${DIST_DIR:-$ROOT_DIR/dist}"
export DIST_DIR
export PATH="/opt/homebrew/bin:/usr/local/go/bin:/usr/local/bin:$PATH"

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
          ;;
        Linux)
          [ -d "$ROOT_DIR/android" ] && bash "$ROOT_DIR/android/build.sh" all
          [ -d "$ROOT_DIR/linux" ] && bash "$ROOT_DIR/linux/build.sh" all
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
    macos|ios|tvos) bash "$ROOT_DIR/apple/build.sh" "$t" ;;
    linux) bash "$ROOT_DIR/linux/build.sh" all ;;
    windows) bash "$ROOT_DIR/windows/build.sh" ;;
    *) echo "ERROR: 未知构建目标: $t" >&2; exit 2 ;;
  esac
done

echo "=== 完成: $DIST_DIR ==="
ls -lh "$DIST_DIR"
