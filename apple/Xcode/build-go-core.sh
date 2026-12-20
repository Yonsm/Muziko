#!/usr/bin/env bash
set -euo pipefail

# Xcode 构建阶段：按当前平台与架构编译进程内 Go 核心至 ${TARGET_TEMP_DIR}/libmuziko.a
export PATH="/opt/homebrew/bin:/usr/local/go/bin:/usr/local/bin:$PATH"
command -v go >/dev/null 2>&1 || { echo "error: 未找到 go，请确保其位于 /opt/homebrew/bin 或 /usr/local/go/bin" >&2; exit 1; }

ROOT_DIR="$(cd "${SRCROOT}/.." && pwd)"
SERVER_DIR="${ROOT_DIR}/server"
OUT_LIB="${TARGET_TEMP_DIR}/libmuziko.a"
STAMP_FILE="${OUT_LIB}.stamp"
mkdir -p "${TARGET_TEMP_DIR}"
[ -n "${GOCACHE:-}" ] || { export GOCACHE="${PROJECT_TEMP_DIR:-${TARGET_TEMP_DIR}}/go-build-cache"; mkdir -p "${GOCACHE}"; }

APP_VERSION="${MARKETING_VERSION:-1.0.0}"
[ -f "${ROOT_DIR}/version.sh" ] && APP_VERSION="$(bash "${ROOT_DIR}/version.sh" "${MUZIKO_VERSION:-}" 2>/dev/null || echo "${APP_VERSION}")"

PLATFORM="${PLATFORM_NAME:-macosx}"
case "${PLATFORM}" in
  macosx)          GOOS_VAL="darwin"; MIN_FLAG="-mmacosx-version-min=${MACOSX_DEPLOYMENT_TARGET:-14.0}" ;;
  iphoneos)        GOOS_VAL="ios";    MIN_FLAG="-miphoneos-version-min=${IPHONEOS_DEPLOYMENT_TARGET:-16.0}" ;;
  iphonesimulator) GOOS_VAL="ios";    MIN_FLAG="-mios-simulator-version-min=${IPHONEOS_DEPLOYMENT_TARGET:-16.0}" ;;
  *) echo "error: 不支持的平台: ${PLATFORM}" >&2; exit 1 ;;
esac

# 按当前平台通过统一纯矢量脚本生成系统级自适应 AppIcon（Assets.car + 兜底 .icns/PNG，不污染仓库工作区）
ICON_GEN="${SRCROOT}/Xcode/gen-appicon.sh"
RES_DIR="${TARGET_BUILD_DIR:+${TARGET_BUILD_DIR}/${UNLOCALIZED_RESOURCES_FOLDER_PATH:-}}"
if [ -n "${RES_DIR}" ] && [ -f "${ICON_GEN}" ]; then
  mkdir -p "${RES_DIR}"
  case "${PLATFORM}" in
    macosx)
      if [ ! -f "${RES_DIR}/AppIcon.icns" ] || [ ! -f "${RES_DIR}/Assets.car" ] || [ "${ICON_GEN}" -nt "${RES_DIR}/AppIcon.icns" ]; then
        bash "${ICON_GEN}" macos "${RES_DIR}" "${MACOSX_DEPLOYMENT_TARGET:-14.0}"
      fi ;;
    iphoneos|iphonesimulator)
      if [ ! -f "${RES_DIR}/AppIcon60x60@3x.png" ] || [ ! -f "${RES_DIR}/Assets.car" ] || [ "${ICON_GEN}" -nt "${RES_DIR}/AppIcon60x60@3x.png" ]; then
        bash "${ICON_GEN}" ios "${RES_DIR}" "${IPHONEOS_DEPLOYMENT_TARGET:-16.0}"
      fi ;;
  esac
fi

# 增量跳过：配置与 SDK 未变且 server 下无更新的 Go/Web 源文件/依赖清单时直接复用现有静态库
STAMP="${PLATFORM}|${SDKROOT}|${ARCHS:-arm64}|${MIN_FLAG}|${APP_VERSION}"
if [ -f "${OUT_LIB}" ] && [ -f "${STAMP_FILE}" ] && [ -f "${SERVER_DIR}/web/index.htm.gz" ] && [ -f "${SERVER_DIR}/web/index_meta_gen.go" ] && [ "$(cat "${STAMP_FILE}")" = "${STAMP}" ] \
   && [ -z "$(find "${SERVER_DIR}" \( -name '*.go' -o -name 'go.mod' -o -name 'go.sum' -o -name 'sources.json' -o -path "${SERVER_DIR}/web/src/*" -o -path "${SERVER_DIR}/web/sw.js" -o -path "${SERVER_DIR}/web/manifest.webmanifest" -o -path "${SERVER_DIR}/web/icon*" \) -newer "${OUT_LIB}" -print -quit)" ]; then
  exit 0
fi

(cd "${SERVER_DIR}" && go generate ./web)

CLANG_BIN="$(xcrun --find clang)"
BUILD_TIME="$(date '+%Y-%m-%d %H:%M:%S')"
ARCH_LIST=(${ARCHS:-arm64})

build_arch() {
  local arch="$1" dest="$2" go_arch="$1"
  [ "${arch}" = "x86_64" ] && go_arch="amd64"
  rm -f "${dest}"
  (cd "${SERVER_DIR}" && CGO_ENABLED=1 GOOS="${GOOS_VAL}" GOARCH="${go_arch}" \
    CC="${CLANG_BIN} -isysroot ${SDKROOT} -arch ${arch} ${MIN_FLAG}" \
    go build -buildvcs=false -tags no_svr -trimpath -buildmode=c-archive \
    -ldflags="-s -w -buildid= -X 'muziko/config.Version=${APP_VERSION}' -X 'muziko/config.BuildTime=${BUILD_TIME}'" \
    -o "${dest}" ./cmd/muziko-capi)
}

if [ "${#ARCH_LIST[@]}" -eq 1 ]; then
  build_arch "${ARCH_LIST[0]}" "${OUT_LIB}"
else
  SLICES=()
  for arch in "${ARCH_LIST[@]}"; do
    slice="${TARGET_TEMP_DIR}/libmuziko-${arch}.a"
    build_arch "${arch}" "${slice}"
    SLICES+=("${slice}")
  done
  lipo -create "${SLICES[@]}" -output "${OUT_LIB}"
fi
printf '%s' "${STAMP}" > "${STAMP_FILE}"
