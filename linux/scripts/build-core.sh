#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
OUT_DIR="${ROOT_DIR}/linux/lib"
OUT_FILE="${OUT_DIR}/libmuziko.so"
VERSION="$(bash "${ROOT_DIR}/version.sh" "${1:-}")"
BUILD_TIME="$(date '+%Y-%m-%d %H:%M:%S')"
LDFLAGS="-s -w -buildid= -X 'muziko/config.Version=${VERSION}' -X 'muziko/config.BuildTime=${BUILD_TIME}' -extldflags '-Wl,-soname,libmuziko.so'"

mkdir -p "${OUT_DIR}"
echo "==> 编译进程内 Go 服务库: ${OUT_FILE}"
cd "${ROOT_DIR}/server"
CGO_ENABLED=1 go build \
  -tags no_svr \
  -trimpath \
  -buildmode=c-shared \
  -ldflags="${LDFLAGS}" \
  -o "${OUT_FILE}" \
  ./cmd/muziko-capi

echo "==> 已生成: ${OUT_FILE}"
