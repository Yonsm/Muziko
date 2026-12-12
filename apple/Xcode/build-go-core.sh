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

APP_VERSION="${MARKETING_VERSION:-0.5.0}"
[ -f "${ROOT_DIR}/version.sh" ] && APP_VERSION="$(bash "${ROOT_DIR}/version.sh" "${MUZIKO_VERSION:-}" 2>/dev/null || echo "${APP_VERSION}")"

PLATFORM="${PLATFORM_NAME:-macosx}"
case "${PLATFORM}" in
  macosx)           GOOS_VAL="darwin"; MIN_FLAG="-mmacosx-version-min=${MACOSX_DEPLOYMENT_TARGET:-14.0}" ;;
  iphoneos)         GOOS_VAL="ios";    MIN_FLAG="-miphoneos-version-min=${IPHONEOS_DEPLOYMENT_TARGET:-16.0}" ;;
  iphonesimulator)  GOOS_VAL="ios";    MIN_FLAG="-mios-simulator-version-min=${IPHONEOS_DEPLOYMENT_TARGET:-16.0}" ;;
  appletvos)        GOOS_VAL="ios";    MIN_FLAG="-mtvos-version-min=${TVOS_DEPLOYMENT_TARGET:-16.0}" ;;
  appletvsimulator) GOOS_VAL="ios";    MIN_FLAG="-mtvos-simulator-version-min=${TVOS_DEPLOYMENT_TARGET:-16.0}" ;;
  *) echo "error: 不支持的平台: ${PLATFORM}" >&2; exit 1 ;;
esac

# 按当前平台将仓库现有 icon-512.png 写入 Xcode 产物资源目录（不污染仓库工作区）
ICON_SRC="${ROOT_DIR}/server/web/icon-512.png"
RES_DIR="${TARGET_BUILD_DIR:+${TARGET_BUILD_DIR}/${UNLOCALIZED_RESOURCES_FOLDER_PATH:-}}"
if [ -n "${RES_DIR}" ] && [ -f "${ICON_SRC}" ]; then
  mkdir -p "${RES_DIR}"
  case "${PLATFORM}" in
    macosx)
      if [ ! -f "${RES_DIR}/AppIcon.icns" ] || [ "${ICON_SRC}" -nt "${RES_DIR}/AppIcon.icns" ]; then
        sips -s format icns "${ICON_SRC}" --out "${RES_DIR}/AppIcon.icns" >/dev/null
      fi ;;
    iphoneos|iphonesimulator)
      if [ ! -f "${RES_DIR}/AppIcon60x60@3x.png" ] || [ "${ICON_SRC}" -nt "${RES_DIR}/AppIcon60x60@3x.png" ]; then
        sips -s format png -z 120 120 "${ICON_SRC}" --out "${RES_DIR}/AppIcon60x60@2x.png" >/dev/null
        sips -s format png -z 180 180 "${ICON_SRC}" --out "${RES_DIR}/AppIcon60x60@3x.png" >/dev/null
        sips -s format png -z 152 152 "${ICON_SRC}" --out "${RES_DIR}/AppIcon76x76@2x~ipad.png" >/dev/null
        sips -s format png -z 167 167 "${ICON_SRC}" --out "${RES_DIR}/AppIcon83.5x83.5@2x~ipad.png" >/dev/null
      fi ;;
    appletvos|appletvsimulator)
      if [ ! -f "${RES_DIR}/Assets.car" ] || [ "${ICON_SRC}" -nt "${RES_DIR}/Assets.car" ]; then
        XC="${TARGET_TEMP_DIR}/Assets.xcassets"
        ST="${XC}/App Icon.brandassets/App Icon.imagestack"
        META='{"info":{"author":"xcode","version":1}}'
        rm -rf "${XC}" && mkdir -p "${ST}/Back.imagestacklayer/Content.imageset" "${ST}/Front.imagestacklayer/Content.imageset"
        printf '%s\n' "${META}" > "${XC}/Contents.json"
        printf '{"assets":[{"filename":"App Icon.imagestack","idiom":"tv","role":"primary-app-icon","size":"400x240"}],"info":{"author":"xcode","version":1}}\n' > "${XC}/App Icon.brandassets/Contents.json"
        printf '{"info":{"author":"xcode","version":1},"layers":[{"filename":"Front.imagestacklayer"},{"filename":"Back.imagestacklayer"}]}\n' > "${ST}/Contents.json"
        for layer in Back Front; do
          printf '%s\n' "${META}" > "${ST}/${layer}.imagestacklayer/Contents.json"
          sips -s format png -z 240 240 --padToHeightWidth 240 400 --padColor FFFFFF "${ICON_SRC}" --out "${ST}/${layer}.imagestacklayer/Content.imageset/img-1x.png" >/dev/null
          sips -s format png -z 480 480 --padToHeightWidth 480 800 --padColor FFFFFF "${ICON_SRC}" --out "${ST}/${layer}.imagestacklayer/Content.imageset/img-2x.png" >/dev/null
          printf '{"images":[{"filename":"img-1x.png","idiom":"tv","scale":"1x"},{"filename":"img-2x.png","idiom":"tv","scale":"2x"}],"info":{"author":"xcode","version":1}}\n' > "${ST}/${layer}.imagestacklayer/Content.imageset/Contents.json"
        done
        xcrun actool --compile "${RES_DIR}" --platform appletvos --target-device tv --minimum-deployment-target "${TVOS_DEPLOYMENT_TARGET:-16.0}" \
          --app-icon "App Icon" --output-partial-info-plist "${TARGET_TEMP_DIR}/icon-info.plist" "${XC}" >/dev/null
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
