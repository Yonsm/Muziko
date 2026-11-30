#!/usr/bin/env bash
set -euo pipefail

# Muziko Server 统一构建脚本（本地与 CI 共用）：
#   bash server/build.sh [build|cross|all]

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SERVER_DIR="$ROOT_DIR/server"
DIST_DIR="${DIST_DIR:-$ROOT_DIR/dist}"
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

case "${1:-cross}" in
  build)
    echo "=== [Server] 编译服务端二进制 ==="
    make -C "$SERVER_DIR" vet build
    mkdir -p "$DIST_DIR"
    cp -f "$SERVER_DIR/muziko" "$DIST_DIR/muziko"
    ;;
  cross|all)
    echo "=== [Server] 校验、测试并交叉编译全平台二进制 ==="
    make -C "$SERVER_DIR" DIST="$DIST_DIR" vet test cross
    ls -lh "$DIST_DIR"/muziko-*
    ;;
  -h|--help)
    sed -n '4,5p' "${BASH_SOURCE[0]}" | sed 's/^# \?//'
    ;;
  *)
    echo "Usage: $0 [build|cross|all]" >&2
    exit 2
    ;;
esac
