#!/usr/bin/env bash
set -euo pipefail

# Muziko Apple 权威可复现发布构建入口（macOS / iOS）：
# - 通过 xcrun 与当前选定的 Xcode / DEVELOPER_DIR 动态发现工具链与 SDK，零硬编码开发者路径
# - 统一部署版本（macOS 14.0 / iOS 16.0）、版本号（源自 Git Tag）与权限元数据
# - Go c-archive 产物写入临时构建目录，不污染仓库跟踪文件

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SERVER_DIR="$ROOT_DIR/server"
APPLE_DIR="$ROOT_DIR/apple"
DIST_DIR="${DIST_DIR:-$ROOT_DIR/dist}"

export PATH="/opt/homebrew/bin:/usr/local/go/bin:/usr/local/bin:$PATH"

# 加载本地 .env（仅填充未在环境中设置的变量，避免覆盖 CI Secrets）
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

APP_VERSION="$(bash "$ROOT_DIR/version.sh" "${MUZIKO_VERSION:-}")"
APP_BUILD="$(bash "$ROOT_DIR/version.sh" --code "$APP_VERSION")"
MACOS_MIN="${MACOS_MIN:-14.0}"
IOS_MIN="${IOS_MIN:-16.0}"
MACOS_ARCH="${MACOS_ARCH:-arm64}"
CODESIGN_IDENTITY="${CODESIGN_IDENTITY:-}"

ACTIVE_DEV_DIR="${DEVELOPER_DIR:-$(xcode-select -p 2>/dev/null || true)}"
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

# 发现 swiftc（优先 xcrun，回退 PATH）
resolve_swiftc() {
  local found=""
  if found="$(xcrun --find swiftc 2>/dev/null)" && [ -x "$found" ]; then
    echo "$found"
    return 0
  fi
  if command -v swiftc >/dev/null 2>&1; then
    command -v swiftc
    return 0
  fi
  echo "ERROR: 未找到可用的 swiftc，请安装 Xcode 或 Command Line Tools" >&2
  return 1
}

# 发现平台 SDK：优先 xcrun；若当前仅为 CLT 或 Xcode 协议未确认，可在 XCODE_DEVELOPER_DIR 中读取平台 SDK
resolve_sdk() {
  local sdk_name="$1"
  local platform_dir_name="$2"
  local sdk_dir_name="$3"

  local path=""
  if path="$(xcrun --show-sdk-path --sdk "$sdk_name" 2>/dev/null)" && [ -d "$path" ]; then
    echo "$path"
    return 0
  fi

  local candidate_devs=()
  [ -n "${XCODE_DEVELOPER_DIR:-}" ] && candidate_devs+=("$XCODE_DEVELOPER_DIR")
  [ -n "$ACTIVE_DEV_DIR" ] && candidate_devs+=("$ACTIVE_DEV_DIR")
  candidate_devs+=("/Applications/Xcode.app/Contents/Developer")

  local dev
  for dev in "${candidate_devs[@]}"; do
    local p="$dev/Platforms/${platform_dir_name}.platform/Developer/SDKs/${sdk_dir_name}.sdk"
    if [ -d "$p" ]; then
      echo "$p"
      return 0
    fi
  done
  return 1
}

resolve_sdk_version() {
  local sdk_path="$1"
  local sdk_name="${2:-}"
  local ver=""
  if [ -f "$sdk_path/SDKSettings.plist" ]; then
    ver="$(/usr/libexec/PlistBuddy -c 'Print :Version' "$sdk_path/SDKSettings.plist" 2>/dev/null || true)"
  fi
  if [ -z "$ver" ] && [ -n "$sdk_name" ]; then
    ver="$(xcrun --show-sdk-version --sdk "$sdk_name" 2>/dev/null || true)"
  fi
  echo "$ver"
}

resolve_plugin_dir() {
  local sdk_path="$1"
  if [ -n "${SWIFT_PLUGIN_PATH:-}" ] && [ -d "$SWIFT_PLUGIN_PATH" ] && ls "$SWIFT_PLUGIN_PATH"/*SwiftUIMacros* >/dev/null 2>&1; then
    echo "$SWIFT_PLUGIN_PATH"
    return 0
  fi
  local platform_root
  platform_root="$(cd "$sdk_path/../.." && pwd)"
  local p="$platform_root/usr/lib/swift/host/plugins"
  if [ -d "$p" ] && ls "$p"/*SwiftUIMacros* >/dev/null 2>&1; then
    echo "$p"
    return 0
  fi
  # CLT 场景下 macOS SDK 位于 CommandLineTools/SDKs，不含 SwiftUIMacros，自动从选定 Xcode 定位宏插件目录
  local dev
  for dev in "${XCODE_DEVELOPER_DIR:-}" "$ACTIVE_DEV_DIR" /Applications/Xcode.app/Contents/Developer; do
    [ -z "$dev" ] && continue
    local cand="$dev/Platforms/MacOSX.platform/Developer/usr/lib/swift/host/plugins"
    if [ -d "$cand" ] && ls "$cand"/*SwiftUIMacros* >/dev/null 2>&1; then
      echo "$cand"
      return 0
    fi
  done
  echo ""
}

resolve_swift_lib_dir() {
  local sdk_path="$1"
  local lib_subdir="$2"
  local dev_root
  dev_root="$(cd "$sdk_path/../../../.." && pwd)"
  local p="$dev_root/Toolchains/XcodeDefault.xctoolchain/usr/lib/swift/$lib_subdir"
  if [ -d "$p" ]; then
    echo "$p"
    return 0
  fi
  echo ""
}

SWIFTC="$(resolve_swiftc)"
WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/muziko-apple.XXXXXXXX")"
trap 'rm -rf "${WORK_DIR:?}"' EXIT
mkdir -p "$DIST_DIR"

CORE_SRCS=("$APPLE_DIR"/Sources/MuzikoCore/*.swift)
APP_SRCS=("$APPLE_DIR"/Sources/MuzikoApp/*.swift)
BUILD_SUMMARY=()

# 校验 Bundle 本地化与 Info.plist 元数据一致性（防呆拦截 plist/.lproj 漂移）
verify_bundle_l10n() {
  local plist_path="$1"
  local res_dir="$2"
  local label="$3"

  plutil -lint -s "$plist_path"
  local dev_region has_loc_name
  dev_region="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleDevelopmentRegion' "$plist_path" 2>/dev/null || true)"
  if [ "$dev_region" != "en" ]; then
    echo "ERROR: ${label} CFBundleDevelopmentRegion 必须为 en（实际: ${dev_region:-<empty>}）" >&2
    return 1
  fi
  has_loc_name="$(/usr/libexec/PlistBuddy -c 'Print :LSHasLocalizedDisplayName' "$plist_path" 2>/dev/null || true)"
  if [ "$has_loc_name" != "true" ]; then
    echo "ERROR: ${label} LSHasLocalizedDisplayName 必须为 true（实际: ${has_loc_name:-<empty>}）" >&2
    return 1
  fi
  local key val
  for key in CFBundleDisplayName CFBundleName; do
    val="$(/usr/libexec/PlistBuddy -c "Print :$key" "$plist_path" 2>/dev/null || true)"
    if [ -z "${val//[[:space:]]/}" ]; then
      echo "ERROR: ${label} Info.plist 缺少非空 $key" >&2
      return 1
    fi
  done
  local is_ios=0
  if [ "$(/usr/libexec/PlistBuddy -c 'Print :LSRequiresIPhoneOS' "$plist_path" 2>/dev/null || true)" = "true" ]; then
    is_ios=1
    local local_net_desc
    local_net_desc="$(/usr/libexec/PlistBuddy -c 'Print :NSLocalNetworkUsageDescription' "$plist_path" 2>/dev/null || true)"
    if [ -z "${local_net_desc//[[:space:]]/}" ]; then
      echo "ERROR: ${label} 缺少 NSLocalNetworkUsageDescription" >&2
      return 1
    fi
  fi

  local plist_locs lproj_locs
  plist_locs="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleLocalizations' "$plist_path" 2>/dev/null | awk '!/^(Array \{|\})/{gsub(/^[ \t]+|[ \t]+$/, ""); if (length) print}' | sort)"
  lproj_locs="$(find "$res_dir" -maxdepth 1 -type d -name '*.lproj' -exec basename {} .lproj \; | sort)"
  if [ -z "$plist_locs" ] || [ "$plist_locs" != "$lproj_locs" ]; then
    echo "ERROR: ${label} CFBundleLocalizations(${plist_locs//$'\n'/,}) 与 .lproj 目录(${lproj_locs//$'\n'/,}) 不一致" >&2
    return 1
  fi

  local lproj_dir loc f
  for lproj_dir in "$res_dir"/*.lproj; do
    [ -d "$lproj_dir" ] || continue
    loc="$(basename "$lproj_dir" .lproj)"
    f="$lproj_dir/InfoPlist.strings"
    [ -f "$f" ] || { echo "ERROR: ${label} 缺少 $f" >&2; return 1; }
    plutil -lint -s "$f"
    # 开发默认语言（en）直接复用 Info.plist 默认值，不重复写英文键
    if [ "$loc" = "$dev_region" ]; then
      continue
    fi
    for key in CFBundleDisplayName CFBundleName; do
      val="$(/usr/libexec/PlistBuddy -c "Print :$key" "$f" 2>/dev/null || true)"
      if [ -z "${val//[[:space:]]/}" ]; then
        echo "ERROR: ${label} $f 缺少非空 $key" >&2
        return 1
      fi
    done
    if [ "$is_ios" = "1" ]; then
      val="$(/usr/libexec/PlistBuddy -c 'Print :NSLocalNetworkUsageDescription' "$f" 2>/dev/null || true)"
      if [ -z "${val//[[:space:]]/}" ]; then
        echo "ERROR: ${label} $f 缺少非空 NSLocalNetworkUsageDescription" >&2
        return 1
      fi
    fi
  done
}

build_macos() {
  local mac_sdk="${MACOS_SDK:-}"
  if [ -z "$mac_sdk" ]; then
    mac_sdk="$(resolve_sdk macosx MacOSX MacOSX)" || {
      echo "ERROR: 未找到 macOS SDK（请检查 xcode-select / DEVELOPER_DIR）" >&2
      return 1
    }
  fi
  local mac_plugin
  mac_plugin="$(resolve_plugin_dir "$mac_sdk")"
  if [ -z "$mac_plugin" ] && [ -z "${MACOS_SDK:-}" ]; then
    local sdk_dir
    sdk_dir="$(dirname "$mac_sdk")"
    local cand
    for cand in "$sdk_dir"/MacOSX26*.sdk "$sdk_dir"/MacOSX15*.sdk; do
      if [ -d "$cand" ]; then
        mac_sdk="$cand"
        break
      fi
    done
  fi
  local plugin_args=()
  [ -n "$mac_plugin" ] && plugin_args=(-plugin-path "$mac_plugin")
  local mac_sdk_ver
  mac_sdk_ver="$(resolve_sdk_version "$mac_sdk" macosx)"
  local mac_pv_args=()
  [ -n "$mac_sdk_ver" ] && mac_pv_args=(-Xlinker -platform_version -Xlinker macos -Xlinker "$MACOS_MIN" -Xlinker "$mac_sdk_ver")

  local go_arch="$MACOS_ARCH"
  local swift_arch="$MACOS_ARCH"
  case "$MACOS_ARCH" in
    x86_64|amd64) go_arch="amd64"; swift_arch="x86_64" ;;
    arm64) go_arch="arm64"; swift_arch="arm64" ;;
  esac

  echo "=== [macOS 1/3] 编译进程内 Go 核心 (-tags no_svr, arch=$swift_arch, min=$MACOS_MIN) ==="
  local out="$WORK_DIR/macos"
  local vendor="$WORK_DIR/vendor/macos"
  local stage_app="$WORK_DIR/Muziko.app"
  mkdir -p "$out" "$vendor" "$stage_app/Contents/MacOS" "$stage_app/Contents/Resources"

  local build_time
  build_time="$(date '+%Y-%m-%d %H:%M:%S')"
  (cd "$SERVER_DIR" && go generate ./web)
  (cd "$SERVER_DIR" && CGO_ENABLED=1 GOOS=darwin GOARCH="$go_arch" \
    CC="clang -isysroot $mac_sdk -arch $swift_arch -mmacosx-version-min=$MACOS_MIN" \
    go build -tags no_svr -trimpath -buildmode=c-archive \
    -ldflags="-s -w -buildid= -X 'muziko/config.Version=$APP_VERSION' -X 'muziko/config.BuildTime=$build_time'" \
    -o "$vendor/libmuziko.a" ./cmd/muziko-capi)

  echo "=== [macOS 2/3] 编译链接单二进制 Muziko (SDK: $mac_sdk) ==="
  "$SWIFTC" -swift-version 6 -O -whole-module-optimization -sdk "$mac_sdk" -target "${swift_arch}-apple-macosx${MACOS_MIN}" \
    ${plugin_args[@]+"${plugin_args[@]}"} \
    -emit-module -emit-module-path "$out/MuzikoCore.swiftmodule" \
    -emit-library -static -module-name MuzikoCore \
    -o "$out/libMuzikoCore.a" \
    "${CORE_SRCS[@]}"

  "$SWIFTC" -swift-version 6 -O -whole-module-optimization -Xlinker -dead_strip \
    ${mac_pv_args[@]+"${mac_pv_args[@]}"} \
    -sdk "$mac_sdk" -target "${swift_arch}-apple-macosx${MACOS_MIN}" \
    ${plugin_args[@]+"${plugin_args[@]}"} \
    -I "$out" "$out/libMuzikoCore.a" "$vendor/libmuziko.a" \
    -framework Security -framework CoreFoundation -framework AVFoundation -framework MediaPlayer -framework AppKit \
    -o "$stage_app/Contents/MacOS/Muziko" \
    "${APP_SRCS[@]}"
  strip -x "$stage_app/Contents/MacOS/Muziko"
  chmod +x "$stage_app/Contents/MacOS/Muziko"

  echo "=== [macOS 3/3] 生成系统级自适应纯矢量图标、写入元数据并签名 Muziko.app ==="
  MACOS_SDK="$mac_sdk" bash "$APPLE_DIR/Xcode/gen-appicon.sh" macos "$stage_app/Contents/Resources" "$MACOS_MIN"
  local mac_icon_name_entry=""
  [ -f "$stage_app/Contents/Resources/Assets.car" ] && mac_icon_name_entry=$'\n  <key>CFBundleIconName</key><string>AppIcon</string>'

  printf 'APPL????' > "$stage_app/Contents/PkgInfo"
  cat > "$stage_app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleLocalizations</key>
  <array><string>en</string><string>zh-Hans</string></array>
  <key>CFBundleDisplayName</key><string>Muziko</string>
  <key>LSHasLocalizedDisplayName</key><true/>
  <key>CFBundleExecutable</key><string>Muziko</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>${mac_icon_name_entry}
  <key>CFBundleIdentifier</key><string>me.muziko.macos</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundleName</key><string>Muziko</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${APP_VERSION#[vV]}</string>
  <key>CFBundleVersion</key><string>${APP_BUILD}</string>
  <key>MuzikoBuildTime</key><string>${build_time}</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.music</string>
  <key>LSMinimumSystemVersion</key><string>${MACOS_MIN}</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>CFBundleURLTypes</key><array><dict><key>CFBundleURLSchemes</key><array><string>muziko</string></array></dict></array>
  <key>NSAppTransportSecurity</key>
  <dict><key>NSAllowsArbitraryLoads</key><true/></dict>
</dict>
</plist>
PLIST
  for lproj in en.lproj zh-Hans.lproj; do
    [ -d "$APPLE_DIR/Xcode/$lproj" ] && cp -R "$APPLE_DIR/Xcode/$lproj" "$stage_app/Contents/Resources/"
  done
  verify_bundle_l10n "$stage_app/Contents/Info.plist" "$stage_app/Contents/Resources" "macOS"

  # 校验 Mach-O 架构与最低 macOS 版本
  local macho_bin="$stage_app/Contents/MacOS/Muziko"
  local macho_arch
  macho_arch="$(lipo -info "$macho_bin" 2>/dev/null || true)"
  if [[ "$macho_arch" != *"$swift_arch"* ]]; then
    echo "ERROR: macOS Mach-O 架构校验失败（期望 ${swift_arch}，实际: ${macho_arch}）" >&2
    return 1
  fi
  local macho_minos macho_sdk
  macho_minos="$(otool -l "$macho_bin" 2>/dev/null | awk '/LC_BUILD_VERSION/{f=1} f && /minos/{v=$2; f=0} END{print v}')"
  if [ -n "$macho_minos" ] && [ "$macho_minos" != "$MACOS_MIN" ]; then
    echo "ERROR: macOS Mach-O minos 校验失败（期望 ${MACOS_MIN}，实际: ${macho_minos}）" >&2
    return 1
  fi
  macho_sdk="$(otool -l "$macho_bin" 2>/dev/null | awk '/LC_BUILD_VERSION/{f=1} f && /sdk/{v=$2; f=0} END{print v}')"
  if [ -n "$mac_sdk_ver" ] && [ -n "$macho_sdk" ] && [ "$macho_sdk" != "$mac_sdk_ver" ]; then
    echo "ERROR: macOS Mach-O sdk 校验失败（期望 ${mac_sdk_ver}，实际: ${macho_sdk}）" >&2
    return 1
  fi

  local sign_id="${CODESIGN_IDENTITY:--}"
  local sign_label="ad-hoc(仅本机自测)"
  local notary_label="not-run(未提供 Developer ID 证书)"
  local notary_profile="${MACOS_NOTARY_PROFILE:-}"
  local register_ls="${MACOS_REGISTER_LS:-auto}"

  xattr -cr "$stage_app" 2>/dev/null || true
  if [ "$sign_id" != "-" ]; then
    sign_label="signed($sign_id)"
    codesign --force --options runtime --timestamp --sign "$sign_id" "$stage_app"
    notary_label="not-run(未提供 MACOS_NOTARY_PROFILE)"
  else
    codesign --force --sign "-" "$stage_app"
  fi
  codesign --verify --strict --verbose=2 "$stage_app"

  local final_app="$DIST_DIR/Muziko.app"
  rm -rf "$final_app" "$DIST_DIR/Muziko-macOS.app"
  mv "$stage_app" "$final_app"
  xattr -cr "$final_app" 2>/dev/null || true
  touch "$final_app"

  if [ "$sign_id" != "-" ] && [ -n "$notary_profile" ]; then
    local notary_zip="$WORK_DIR/Muziko-notary.zip"
    ditto -c -k --keepParent "$final_app" "$notary_zip"
    xcrun notarytool submit "$notary_zip" --keychain-profile "$notary_profile" --wait
    xcrun stapler staple "$final_app"
    xcrun stapler validate "$final_app"
    notary_label="notarized+stapled($notary_profile)"
  fi

  local ls_label="skipped"
  local resolved_dist
  resolved_dist="$(cd "$DIST_DIR" && pwd -P)"
  if [ "$register_ls" = "auto" ]; then
    case "$resolved_dist" in
      /tmp/*|/private/tmp/*|/var/folders/*|/private/var/folders/*)
        register_ls="0"
        ls_label="skipped(temp DIST_DIR)"
        ;;
      *)
        register_ls="1"
        ;;
    esac
  fi
  if [ "$register_ls" = "1" ] && [ -x "$LSREGISTER" ]; then
    "$LSREGISTER" -f "$final_app" >/dev/null 2>&1 || true
    ls_label="registered"
  fi

  local mac_zip="$DIST_DIR/muziko-macos-${MACOS_ARCH}.zip"
  rm -f "$mac_zip"
  ditto -c -k --keepParent "$final_app" "$mac_zip"

  local sz zip_sz
  sz="$(ls -lh "$final_app/Contents/MacOS/Muziko" | awk '{print $5}')"
  zip_sz="$(ls -lh "$mac_zip" | awk '{print $5}')"
  echo "=== [macOS 校验] arch=$MACOS_ARCH | min=$MACOS_MIN | ls=$ls_label | sign=$sign_label | notary=$notary_label ==="
  BUILD_SUMMARY+=("macOS | arch=$MACOS_ARCH | min=$MACOS_MIN | bin=$sz | zip=$zip_sz | ls=$ls_label | sign=$sign_label | notary=$notary_label | artifact=$mac_zip")
}

build_ios() {
  local ios_sdk
  ios_sdk="$(resolve_sdk iphoneos iPhoneOS iPhoneOS)" || {
    echo "ERROR: 未找到 iPhoneOS SDK（请使用完整 Xcode 或设置 XCODE_DEVELOPER_DIR）" >&2
    return 1
  }
  local ios_plugin
  ios_plugin="$(resolve_plugin_dir "$ios_sdk")"
  local ios_swift_lib
  ios_swift_lib="$(resolve_swift_lib_dir "$ios_sdk" iphoneos)"
  local plugin_args=()
  [ -n "$ios_plugin" ] && plugin_args=(-plugin-path "$ios_plugin")
  local lib_args=()
  [ -n "$ios_swift_lib" ] && lib_args=(-L "$ios_swift_lib")
  local ios_sdk_ver
  ios_sdk_ver="$(resolve_sdk_version "$ios_sdk" iphoneos)"
  local ios_pv_args=()
  [ -n "$ios_sdk_ver" ] && ios_pv_args=(-Xlinker -platform_version -Xlinker ios -Xlinker "$IOS_MIN" -Xlinker "$ios_sdk_ver")

  echo "=== [iOS 1/2] 编译进程内 Go 核心 (-tags no_svr, arm64, min=$IOS_MIN) ==="
  local vendor="$WORK_DIR/vendor/ios"
  mkdir -p "$vendor"
  local build_time
  build_time="$(date '+%Y-%m-%d %H:%M:%S')"
  (cd "$SERVER_DIR" && go generate ./web)
  (cd "$SERVER_DIR" && CGO_ENABLED=1 GOOS=ios GOARCH=arm64 \
    CC="clang -isysroot $ios_sdk -arch arm64 -miphoneos-version-min=$IOS_MIN" \
    go build -tags no_svr -trimpath -buildmode=c-archive \
    -ldflags="-s -w -buildid= -X 'muziko/config.Version=$APP_VERSION' -X 'muziko/config.BuildTime=$build_time'" \
    -o "$vendor/libmuziko.a" ./cmd/muziko-capi)

  echo "=== [iOS 2/2] 编译链接 Muziko-iOS.app & .ipa (SDK: $ios_sdk) ==="
  local out="$WORK_DIR/ios"
  local stage_app="$WORK_DIR/Muziko-iOS.app"
  mkdir -p "$out" "$stage_app"
  "$SWIFTC" -swift-version 6 -O -whole-module-optimization -sdk "$ios_sdk" -target "arm64-apple-ios${IOS_MIN}" \
    ${plugin_args[@]+"${plugin_args[@]}"} \
    ${lib_args[@]+"${lib_args[@]}"} \
    -emit-module -emit-module-path "$out/MuzikoCore.swiftmodule" \
    -emit-library -static -module-name MuzikoCore \
    -o "$out/libMuzikoCore.a" \
    "${CORE_SRCS[@]}"

  "$SWIFTC" -swift-version 6 -O -whole-module-optimization -Xlinker -dead_strip \
    ${ios_pv_args[@]+"${ios_pv_args[@]}"} \
    -sdk "$ios_sdk" -target "arm64-apple-ios${IOS_MIN}" \
    ${plugin_args[@]+"${plugin_args[@]}"} \
    -I "$out" -L "$out" ${lib_args[@]+"${lib_args[@]}"} \
    "$out/libMuzikoCore.a" "$vendor/libmuziko.a" \
    -framework Security -framework CoreFoundation -framework AVFoundation -framework MediaPlayer -framework UIKit \
    -o "$stage_app/Muziko" \
    "${APP_SRCS[@]}"
  strip -x "$stage_app/Muziko"

  bash "$APPLE_DIR/Xcode/gen-appicon.sh" ios "$stage_app" "$IOS_MIN"
  local ios_icon_name_entry=""
  [ -f "$stage_app/Assets.car" ] && ios_icon_name_entry=$'\n      <key>CFBundleIconName</key><string>AppIcon</string>'
  local ios_bundle_id="${IOS_BUNDLE_ID:-me.muziko.ios}"
  local ios_export_mode="${IOS_EXPORT_MODE:-auto}"
  local ios_profile="${IOS_PROVISIONING_PROFILE:-}"
  local ios_entitlements="${IOS_ENTITLEMENTS:-}"
  local ios_expected_team="${IOS_TEAM_ID:-}"

  cat > "$stage_app/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleLocalizations</key>
  <array><string>en</string><string>zh-Hans</string></array>
  <key>CFBundleDisplayName</key><string>Muziko</string>
  <key>LSHasLocalizedDisplayName</key><true/>
  <key>CFBundleExecutable</key><string>Muziko</string>
  <key>CFBundleIcons</key>
  <dict>
    <key>CFBundlePrimaryIcon</key>
    <dict>${ios_icon_name_entry}
      <key>CFBundleIconFiles</key>
      <array><string>AppIcon60x60</string></array>
    </dict>
  </dict>
  <key>CFBundleIcons~ipad</key>
  <dict>
    <key>CFBundlePrimaryIcon</key>
    <dict>${ios_icon_name_entry}
      <key>CFBundleIconFiles</key>
      <array><string>AppIcon76x76</string><string>AppIcon83.5x83.5</string></array>
    </dict>
  </dict>
  <key>CFBundleIdentifier</key><string>${ios_bundle_id}</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundleName</key><string>Muziko</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${APP_VERSION#[vV]}</string>
  <key>CFBundleVersion</key><string>${APP_BUILD}</string>
  <key>MuzikoBuildTime</key><string>${build_time}</string>
  <key>LSRequiresIPhoneOS</key><true/>
  <key>MinimumOSVersion</key><string>${IOS_MIN}</string>
  <key>UIDeviceFamily</key><array><integer>1</integer><integer>2</integer></array>
  <key>UILaunchScreen</key><dict/>
  <key>UISupportedInterfaceOrientations</key>
  <array>
    <string>UIInterfaceOrientationPortrait</string>
    <string>UIInterfaceOrientationLandscapeLeft</string>
    <string>UIInterfaceOrientationLandscapeRight</string>
  </array>
  <key>UISupportedInterfaceOrientations~ipad</key>
  <array>
    <string>UIInterfaceOrientationPortrait</string>
    <string>UIInterfaceOrientationPortraitUpsideDown</string>
    <string>UIInterfaceOrientationLandscapeLeft</string>
    <string>UIInterfaceOrientationLandscapeRight</string>
  </array>
  <key>UIBackgroundModes</key><array><string>audio</string></array>
  <key>UIFileSharingEnabled</key><true/>
  <key>LSSupportsOpeningDocumentsInPlace</key><true/>
  <key>CFBundleDocumentTypes</key>
  <array>
    <dict>
      <key>CFBundleTypeName</key><string>Audio</string>
      <key>LSHandlerRank</key><string>Alternate</string>
      <key>LSItemContentTypes</key>
      <array>
        <string>public.audio</string>
      </array>
    </dict>
  </array>
  <key>CFBundleURLTypes</key><array><dict><key>CFBundleURLSchemes</key><array><string>muziko</string></array></dict></array>
  <key>NSAppTransportSecurity</key>
  <dict><key>NSAllowsArbitraryLoads</key><true/></dict>
  <key>NSLocalNetworkUsageDescription</key><string>Muziko uses the local network to discover and connect to Muziko servers and transfer media across your devices.</string>
</dict>
</plist>
PLIST
  for lproj in en.lproj zh-Hans.lproj; do
    [ -d "$APPLE_DIR/Xcode/$lproj" ] && cp -R "$APPLE_DIR/Xcode/$lproj" "$stage_app/"
  done
  verify_bundle_l10n "$stage_app/Info.plist" "$stage_app" "iOS"

  # 校验 Mach-O 架构与最低系统版本（iOS arm64 / minos）
  local macho_bin="$stage_app/Muziko"
  local macho_arch
  macho_arch="$(lipo -info "$macho_bin" 2>/dev/null || true)"
  if [[ "$macho_arch" != *"arm64"* ]]; then
    echo "ERROR: iOS Mach-O 架构校验失败（期望 arm64，实际: ${macho_arch}）" >&2
    return 1
  fi
  local macho_minos macho_sdk
  macho_minos="$(otool -l "$macho_bin" 2>/dev/null | awk '/LC_BUILD_VERSION/{f=1} f && /minos/{v=$2; f=0} END{print v}')"
  if [ -n "$macho_minos" ] && [ "$macho_minos" != "$IOS_MIN" ]; then
    echo "ERROR: iOS Mach-O minos 校验失败（期望 ${IOS_MIN}，实际: ${macho_minos}）" >&2
    return 1
  fi
  macho_sdk="$(otool -l "$macho_bin" 2>/dev/null | awk '/LC_BUILD_VERSION/{f=1} f && /sdk/{v=$2; f=0} END{print v}')"
  if [ -n "$ios_sdk_ver" ] && [ -n "$macho_sdk" ] && [ "$macho_sdk" != "$ios_sdk_ver" ]; then
    echo "ERROR: iOS Mach-O sdk 校验失败（期望 ${ios_sdk_ver}，实际: ${macho_sdk}）" >&2
    return 1
  fi

  # 明确区分未签分析用 IPA、设备安装 IPA 与分发 IPA
  if [ "$ios_export_mode" = "auto" ]; then
    if [ -n "$CODESIGN_IDENTITY" ] && [ -n "$ios_profile" ]; then
      if [[ "$CODESIGN_IDENTITY" == *"Distribution"* ]]; then
        ios_export_mode="distribution"
      else
        ios_export_mode="device"
      fi
    else
      ios_export_mode="unsigned"
    fi
  fi

  local sign_label="unsigned-analysis(不可真机安装/不可上架)"
  local ipa_name="muziko-ios-unsigned.ipa"
  local verified_team="none"
  local verified_profile="none"

  case "$ios_export_mode" in
    unsigned)
      if [ -n "$CODESIGN_IDENTITY" ] && [ -z "$ios_profile" ]; then
        echo "WARN: 已指定 CODESIGN_IDENTITY 但缺少 IOS_PROVISIONING_PROFILE，按未签分析产物输出（不宣称可真机安装）" >&2
      fi
      ;;
    device|distribution)
      if [ -z "$CODESIGN_IDENTITY" ] || [ -z "$ios_profile" ] || [ ! -f "$ios_profile" ]; then
        echo "ERROR: IOS_EXPORT_MODE=$ios_export_mode 需要同时提供有效的 CODESIGN_IDENTITY 与 IOS_PROVISIONING_PROFILE" >&2
        return 1
      fi
      local decoded_profile="$WORK_DIR/ios-profile.plist"
      local derived_entitlements="$WORK_DIR/ios-entitlements.plist"
      security cms -D -i "$ios_profile" > "$decoded_profile"
      local profile_team
      profile_team="$(/usr/libexec/PlistBuddy -c 'Print :TeamIdentifier:0' "$decoded_profile" 2>/dev/null || true)"
      local profile_app_id
      profile_app_id="$(/usr/libexec/PlistBuddy -c 'Print :Entitlements:application-identifier' "$decoded_profile" 2>/dev/null || true)"
      local profile_get_task_allow
      profile_get_task_allow="$(/usr/libexec/PlistBuddy -c 'Print :Entitlements:get-task-allow' "$decoded_profile" 2>/dev/null || echo "")"

      if [ -z "$profile_team" ] || [ -z "$profile_app_id" ]; then
        echo "ERROR: Provisioning Profile 缺少 TeamIdentifier 或 application-identifier" >&2
        return 1
      fi
      if [ -n "$ios_expected_team" ] && [ "$profile_team" != "$ios_expected_team" ]; then
        echo "ERROR: Team ID 不匹配（期望 ${ios_expected_team}，profile 为 ${profile_team}）" >&2
        return 1
      fi
      local expected_app_id="${profile_team}.${ios_bundle_id}"
      local wildcard_app_id="${profile_team}.*"
      if [ "$profile_app_id" != "$expected_app_id" ] && [ "$profile_app_id" != "$wildcard_app_id" ]; then
        echo "ERROR: Bundle ID 与 Profile 不匹配（应用为 ${expected_app_id}，profile 为 ${profile_app_id}）" >&2
        return 1
      fi
      if [ "$ios_export_mode" = "distribution" ] && [ "$profile_get_task_allow" = "true" ]; then
        echo "ERROR: 分发模式禁止使用 get-task-allow=true 的开发描述文件" >&2
        return 1
      fi

      cp "$ios_profile" "$stage_app/embedded.mobileprovision"
      if [ -n "$ios_entitlements" ] && [ -f "$ios_entitlements" ]; then
        cp "$ios_entitlements" "$derived_entitlements"
      else
        plutil -extract Entitlements xml1 -o "$derived_entitlements" "$decoded_profile"
      fi

      xattr -cr "$stage_app" 2>/dev/null || true
      codesign --force --sign "$CODESIGN_IDENTITY" --entitlements "$derived_entitlements" "$stage_app"
      codesign --verify --strict --verbose=2 "$stage_app"
      local signed_team
      signed_team="$(codesign -dv "$stage_app" 2>&1 | awk -F= '/^TeamIdentifier=/{v=$2} END{print v}')"
      if [ -n "$signed_team" ] && [ "$signed_team" != "$profile_team" ]; then
        echo "ERROR: 签名证书 TeamIdentifier($signed_team) 与 Profile TeamIdentifier($profile_team) 不一致" >&2
        return 1
      fi
      verified_team="$profile_team"
      verified_profile="$(basename "$ios_profile")"
      if [ "$ios_export_mode" = "distribution" ]; then
        sign_label="distribution(team=$verified_team)"
        ipa_name="muziko-ios-distribution.ipa"
      else
        sign_label="device-install(team=$verified_team)"
        ipa_name="muziko-ios-device.ipa"
      fi
      ;;
    *)
      echo "ERROR: 无效的 IOS_EXPORT_MODE=${ios_export_mode}（仅支持 auto|unsigned|device|distribution）" >&2
      return 1
      ;;
  esac

  local payload="$WORK_DIR/Payload"
  rm -rf "$payload" "$DIST_DIR/Muziko-iOS.app"
  mkdir -p "$payload"
  mv "$stage_app" "$payload/Muziko.app"
  rm -f "$DIST_DIR/$ipa_name"
  (cd "$WORK_DIR" && zip -qr "$DIST_DIR/$ipa_name" Payload)
  local sz
  sz="$(ls -lh "$DIST_DIR/$ipa_name" | awk '{print $5}')"
  echo "=== [iOS 校验] mode=$ios_export_mode | bundle=$ios_bundle_id | team=$verified_team | profile=$verified_profile | min=$IOS_MIN | arch=arm64 ==="
  BUILD_SUMMARY+=("iOS/iPadOS | mode=$ios_export_mode | arch=arm64 | min=$IOS_MIN | ipa=$sz | sign=$sign_label | artifact=$DIST_DIR/$ipa_name")

  [ "${CI:-}" = "true" ] || [ "${APPLE_NO_INSTALL:-0}" = "1" ] && return 0

  # 1. 自动安装到已连接的 iOS 真机（仅 device 签名模式）
  if [ "$ios_export_mode" = "device" ] && xcrun devicectl list devices --json-output "$WORK_DIR/ios-devices.json" >/dev/null 2>&1; then
    local dev_line dev_id dev_name
    while IFS=$'\t' read -r dev_id dev_name; do
      [ -z "$dev_id" ] && continue
      echo "=== [iOS 真机安装] ${dev_name} (${dev_id}) ==="
      xcrun devicectl device install app --device "$dev_id" "$payload/Muziko.app" || echo "WARN: 真机安装失败: ${dev_name}" >&2
    done < <(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); [print(x.get("identifier","") + "\t" + x.get("deviceProperties",{}).get("name","iOS")) for x in d.get("result",{}).get("devices",[]) if x.get("hardwareProperties",{}).get("platform")=="iOS" and x.get("hardwareProperties",{}).get("reality")=="physical" and x.get("connectionProperties",{}).get("tunnelState")=="connected"]' "$WORK_DIR/ios-devices.json" 2>/dev/null || true)
  fi

  # 2. 自动编译并安装到所有已开机的 iOS 模拟器（无开机模拟器时跳过，零额外耗时）
  local sim_list=""
  if command -v xcrun >/dev/null 2>&1; then
    sim_list="$(xcrun simctl list devices booted -j 2>/dev/null | python3 -c 'import json,sys; d=json.load(sys.stdin); [print(x["udid"] + "\t" + x["name"]) for v in d.get("devices",{}).values() for x in v if x.get("state")=="Booted"]' 2>/dev/null || true)"
  fi
  if [ -n "$sim_list" ]; then
    local sim_sdk sim_arch go_arch sim_vendor sim_out sim_app
    sim_sdk="$(resolve_sdk iphonesimulator iPhoneSimulator iPhoneSimulator)" || { echo "WARN: 未找到 iPhoneSimulator SDK，跳过模拟器安装" >&2; return 0; }
    sim_arch="$(uname -m)"
    go_arch="$( [ "$sim_arch" = "arm64" ] && echo arm64 || echo amd64 )"
    sim_vendor="$WORK_DIR/vendor/ios-sim"; sim_out="$WORK_DIR/ios-sim"; sim_app="$WORK_DIR/Muziko-iOS-Sim.app"
    mkdir -p "$sim_vendor" "$sim_out" "$sim_app"
    echo "=== [iOS 模拟器] 编译并安装到已开机模拟器 (arch=${sim_arch}, min=${IOS_MIN}) ==="
    (cd "$SERVER_DIR" && CGO_ENABLED=1 GOOS=ios GOARCH="$go_arch" \
      CC="clang -isysroot $sim_sdk -arch $sim_arch -mios-simulator-version-min=$IOS_MIN" \
      go build -tags no_svr -trimpath -buildmode=c-archive \
      -ldflags="-s -w -buildid= -X 'muziko/config.Version=$APP_VERSION' -X 'muziko/config.BuildTime=$build_time'" \
      -o "$sim_vendor/libmuziko.a" ./cmd/muziko-capi)
    local sim_swift_lib sim_sdk_ver
    sim_swift_lib="$(resolve_swift_lib_dir "$sim_sdk" iphonesimulator)"
    sim_sdk_ver="$(resolve_sdk_version "$sim_sdk" iphonesimulator)"
    local sim_lib_args=()
    [ -n "$sim_swift_lib" ] && sim_lib_args=(-L "$sim_swift_lib")
    local sim_pv_args=()
    [ -n "$sim_sdk_ver" ] && sim_pv_args=(-Xlinker -platform_version -Xlinker ios-simulator -Xlinker "$IOS_MIN" -Xlinker "$sim_sdk_ver")
    "$SWIFTC" -swift-version 6 -O -whole-module-optimization -sdk "$sim_sdk" -target "${sim_arch}-apple-ios${IOS_MIN}-simulator" \
      ${plugin_args[@]+"${plugin_args[@]}"} ${sim_lib_args[@]+"${sim_lib_args[@]}"} \
      -emit-module -emit-module-path "$sim_out/MuzikoCore.swiftmodule" \
      -emit-library -static -module-name MuzikoCore -o "$sim_out/libMuzikoCore.a" "${CORE_SRCS[@]}"
    "$SWIFTC" -swift-version 6 -O -whole-module-optimization -Xlinker -dead_strip \
      ${sim_pv_args[@]+"${sim_pv_args[@]}"} \
      -sdk "$sim_sdk" -target "${sim_arch}-apple-ios${IOS_MIN}-simulator" \
      ${plugin_args[@]+"${plugin_args[@]}"} -I "$sim_out" -L "$sim_out" ${sim_lib_args[@]+"${sim_lib_args[@]}"} \
      "$sim_out/libMuzikoCore.a" "$sim_vendor/libmuziko.a" \
      -framework Security -framework CoreFoundation -framework AVFoundation -framework MediaPlayer -framework UIKit \
      -o "$sim_app/Muziko" "${APP_SRCS[@]}"
    for f in Info.plist Assets.car en.lproj zh-Hans.lproj; do
      [ -e "$payload/Muziko.app/$f" ] && cp -R "$payload/Muziko.app/$f" "$sim_app/"
    done
    for f in "$payload/Muziko.app"/AppIcon*.png; do
      [ -e "$f" ] && cp -R "$f" "$sim_app/"
    done
    codesign --force --sign - "$sim_app" >/dev/null 2>&1
    local sim_id sim_name
    while IFS=$'\t' read -r sim_id sim_name; do
      [ -z "$sim_id" ] && continue
      echo "=== [iOS 模拟器安装] ${sim_name} (${sim_id}) ==="
      xcrun simctl install "$sim_id" "$sim_app" || echo "WARN: 模拟器安装失败: ${sim_name}" >&2
    done <<< "$sim_list"
  fi
}

case "${1:-all}" in
  macos) build_macos ;;
  ios) build_ios ;;
  all) build_macos; build_ios ;;
  *) echo "Usage: [CODESIGN_IDENTITY=...] [XCODE_DEVELOPER_DIR=...] $0 [all|macos|ios]" >&2; exit 2 ;;
esac

echo "=== Apple 发布构建汇总 ==="
for line in "${BUILD_SUMMARY[@]}"; do
  echo "  $line"
done
