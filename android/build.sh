#!/usr/bin/env bash
set -euo pipefail

# Muziko Android 统一构建与真机安装脚本（本地与 CI 共用）：
#   bash android/build.sh              # 编译 JNI + Release APK + 校验，输出至 dist/
#   bash android/build.sh jni          # 仅编译 Go JNI 动态库 (.so)
#   bash android/build.sh install [serial...] # 编译并安装到已连接的 Android 真机

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SERVER_DIR="$ROOT_DIR/server"
ANDROID_DIR="$ROOT_DIR/android"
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

APP_VERSION="$(bash "$ROOT_DIR/version.sh" "${MUZIKO_VERSION:-}")"
LDFLAGS="-s -w -buildid= -X 'muziko/config.Version=${APP_VERSION}' -X 'muziko/config.BuildTime=$(date '+%Y-%m-%d %H:%M:%S')'"
ABIS=("arm64-v8a" "armeabi-v7a")

first_dir() { for d in "$@"; do [ -n "$d" ] && [ -d "$d" ] && { echo "$d"; return 0; }; done; return 1; }
first_bin() { for b in "$@"; do [ -n "$b" ] && [ -x "$b" ] && { echo "$b"; return 0; }; done; return 1; }

resolve_sdk() {
  first_dir "${ANDROID_HOME:-}" "${ANDROID_SDK_ROOT:-}" "$HOME/Library/Android/sdk" "$HOME/Downloads/Android/sdk" "$HOME/Android/Sdk" "/usr/local/share/android-sdk" \
    || { echo "ERROR: 未找到 Android SDK，请设置 ANDROID_HOME" >&2; return 1; }
}

resolve_ndk() {
  local sdk="$1"
  local cand
  cand="$(first_dir "${ANDROID_NDK_LATEST_HOME:-}" "${ANDROID_NDK_HOME:-}" || ls -1d "$sdk/ndk"/* 2>/dev/null | sort -V | tail -n 1 || true)"
  [ -n "$cand" ] && [ -d "$cand/toolchains/llvm/prebuilt" ] && { echo "$cand"; return 0; }
  echo "ERROR: 未找到可用 Android NDK" >&2; return 1
}

resolve_jdk() {
  local c
  for c in "${JAVA_HOME:-}" \
    "$HOME/Applications/Android Studio.app/Contents/jbr/Contents/Home" \
    "/Applications/Android Studio.app/Contents/jbr/Contents/Home" \
    "$HOME/Library/Java/JavaVirtualMachines"/*/Contents/Home \
    "/Library/Java/JavaVirtualMachines"/*/Contents/Home; do
    [ -n "$c" ] && [ -x "$c/bin/java" ] && "$c/bin/java" -version 2>&1 | head -n 1 | grep -qE '"(1\.)?(1[7-9]|[2-9][0-9])(\.|")' && { echo "$c"; return 0; }
  done
  echo "ERROR: 未找到 JDK 17+" >&2; return 1
}

# AGP 9.x 需要 Gradle 9.x。
gradle_is_9() {
  local b="$1"
  [ -n "$b" ] && [ -x "$b" ] || return 1
  "$b" --version 2>/dev/null | sed -n 's/^Gradle \([0-9]*\)\..*/\1/p' | head -n 1 | grep -qx 9
}

resolve_gradle() {
  local c gradle_home="${GRADLE_USER_HOME:-$HOME/.gradle}"
  for c in "${GRADLE_BIN:-}" "$(command -v gradle 2>/dev/null || true)" \
    $(ls -1d "$gradle_home"/wrapper/dists/gradle-9.*/*/gradle-9.*/bin/gradle 2>/dev/null | sort -Vr || true); do
    [ -n "$c" ] || continue
    if gradle_is_9 "$c"; then echo "$c"; return 0; fi
    echo "WARN: 跳过非 Gradle 9.x：$c" >&2
  done
  echo "ERROR: 未找到 Gradle 9.x（请安装 gradle 9 或设置 GRADLE_BIN）" >&2
  return 1
}

build_jni() {
  local ndk prebuilt abi goarch goarm clang
  ndk="$(resolve_ndk "$1")"
  prebuilt="$(ls -1d "$ndk/toolchains/llvm/prebuilt"/* 2>/dev/null | head -n 1 || true)"
  echo "=== [Android JNI] 版本: $APP_VERSION | NDK: $ndk ==="
  (cd "$SERVER_DIR" && go generate ./web)
  rm -rf "$ANDROID_DIR/core/src/main/jniLibs" "$ANDROID_DIR/app-daemon/src/main/jniLibs" "$ANDROID_DIR/app-player/src/main/jniLibs"

  for abi in "${ABIS[@]}"; do
    mkdir -p "$ANDROID_DIR/app-daemon/src/main/jniLibs/${abi}" "$ANDROID_DIR/app-player/src/main/jniLibs/${abi}"
    if [ "$abi" = "arm64-v8a" ]; then goarch="arm64"; goarm=""; clang="${prebuilt}/bin/aarch64-linux-android21-clang"
    else goarch="arm"; goarm="7"; clang="${prebuilt}/bin/armv7a-linux-androideabi21-clang"; fi
    [ -x "$clang" ] || { echo "ERROR: 缺少 NDK clang: $clang" >&2; return 1; }

    echo "=== 编译 JNI (${abi}) ==="
    (cd "$SERVER_DIR" && CGO_ENABLED=1 GOOS=android GOARCH="$goarch" GOARM="$goarm" CC="$clang" \
      go build -tags no_store -trimpath -buildmode=c-shared -ldflags="$LDFLAGS" \
      -o "../android/app-daemon/src/main/jniLibs/${abi}/libmuziko_daemon.so" ./cmd/muziko-capi) &
    local p1=$!
    (cd "$SERVER_DIR" && CGO_ENABLED=1 GOOS=android GOARCH="$goarch" GOARM="$goarm" CC="$clang" \
      go build -tags no_svr -trimpath -buildmode=c-shared -ldflags="$LDFLAGS" \
      -o "../android/app-player/src/main/jniLibs/${abi}/libmuziko_jni.so" ./cmd/muziko-capi) &
    local p2=$!
    wait "$p1"
    wait "$p2"

    rm -f "$ANDROID_DIR/app-daemon/src/main/jniLibs/${abi}"/*.h "$ANDROID_DIR/app-player/src/main/jniLibs/${abi}"/*.h
    [ -x "${prebuilt}/bin/llvm-strip" ] && "${prebuilt}/bin/llvm-strip" --strip-unneeded \
      "$ANDROID_DIR/app-daemon/src/main/jniLibs/${abi}/libmuziko_daemon.so" \
      "$ANDROID_DIR/app-player/src/main/jniLibs/${abi}/libmuziko_jni.so"
  done
}

build_apks() {
  local sdk="$1" gradle_bin
  export JAVA_HOME="$(resolve_jdk)" ANDROID_HOME="$sdk" ANDROID_SDK_ROOT="$sdk"
  gradle_bin="$(resolve_gradle)"

  if [ -n "${MUZIKO_KEYSTORE_FILE:-}" ] && [ -f "${MUZIKO_KEYSTORE_FILE}" ]; then
    export REQUIRE_RELEASE_SIGN="${REQUIRE_RELEASE_SIGN:-1}"
    echo "=== [Android Gradle] 正式签名: $MUZIKO_KEYSTORE_FILE ==="
  else
    [ "${REQUIRE_RELEASE_SIGN:-0}" = "1" ] && { echo "ERROR: REQUIRE_RELEASE_SIGN=1 但未提供有效 MUZIKO_KEYSTORE_FILE" >&2; return 1; }
    export REQUIRE_RELEASE_SIGN="0"
    echo "=== [Android Gradle] 未配置正式签名证书，使用调试签名 ==="
  fi

  local flags=()
  [ "${CI:-}" = "true" ] && flags+=("--no-daemon")
  echo "=== [Android Gradle] JDK: $JAVA_HOME | Gradle: $gradle_bin ==="
  (cd "$ANDROID_DIR" && "$gradle_bin" "-PmuzikoVersion=$APP_VERSION" :app-daemon:assembleRelease :app-player:assembleRelease ${flags[@]+"${flags[@]}"})

  mkdir -p "$DIST_DIR"
  for abi in "${ABIS[@]}"; do
    cp "$ANDROID_DIR/app-daemon/build/outputs/apk/release/app-daemon-${abi}-release.apk" "$DIST_DIR/muziko-server-android-${abi}.apk"
    cp "$ANDROID_DIR/app-player/build/outputs/apk/release/app-player-${abi}-release.apk" "$DIST_DIR/muziko-android-${abi}.apk"
  done

  bash "$ANDROID_DIR/verify-apks.sh" --expect-player-core "${PLAYER_CORE_MODE:-jni}" --require-release-sign "$REQUIRE_RELEASE_SIGN" \
    "$DIST_DIR"/muziko-android-*.apk "$DIST_DIR"/muziko-server-android-*.apk
  ls -lh "$DIST_DIR"/muziko-android-*.apk "$DIST_DIR"/muziko-server-android-*.apk
}

install_apks() {
  local sdk="$1"; shift
  local adb_bin
  adb_bin="$(first_bin "${ADB:-}" "$(command -v adb 2>/dev/null || true)" "$sdk/platform-tools/adb" || { echo "ERROR: 未找到 adb" >&2; return 1; })"

  local devs=("$@")
  if [ "${#devs[@]}" -eq 0 ]; then
    while IFS= read -r line; do [ -n "$line" ] && devs+=("$line"); done <<EOF
$("$adb_bin" devices | awk 'NF>=2 && $NF=="device" {name=$0; sub(/[ \t]+device.*$/,"",name); if (name !~ /^emulator-/ && name !~ /^List of/) print name}')
EOF
  fi
  [ "${#devs[@]}" -gt 0 ] || { echo "ERROR: 未找到已连接的 Android 真机" >&2; return 1; }

  # 斐讯 R1 等定制 adbd 会拒绝 pm 子进程，adb install 会卡死在 waiting for device；
  # 探测到该情况时改为 push + app_process 直调 Pm，行为与原厂 pm install 一致。
  install_one() {
    local dev="$1" apk="$2" remote probe
    probe="$("$adb_bin" -s "$dev" shell pm list packages me.muziko 2>&1)"
    if [[ "$probe" == *"error: closed"* ]]; then
      remote="/data/local/tmp/$(basename "$apk")"
      "$adb_bin" -s "$dev" push "$apk" "$remote" >/dev/null 2>&1 || return 1
      probe="$("$adb_bin" -s "$dev" shell \
        "CLASSPATH=/system/framework/pm.jar app_process /system/bin com.android.commands.pm.Pm install -r $remote" 2>&1)"
      [[ "$probe" == *"Success"* ]]
      return
    fi
    "$adb_bin" -s "$dev" install -r "$apk" >/dev/null 2>&1 \
      || "$adb_bin" -s "$dev" install -r -d "$apk" >/dev/null 2>&1
  }

  local dev abi app apk total=0
  local -a ok_devs=() bad_devs=()
  for dev in "${devs[@]}"; do
    total=$((total + 1))
    abi="$("$adb_bin" -s "$dev" shell getprop ro.product.cpu.abi | tr -d '\r')"
    echo "=== 安装到 $dev (ABI=$abi) ==="
    local dev_ok=1
    for app in android server-android; do
      apk="$DIST_DIR/muziko-${app}-${abi}.apk"
      [ -f "$apk" ] || { echo "WARN: 缺少 $apk" >&2; dev_ok=0; continue; }
      install_one "$dev" "$apk" || { echo "WARN: 安装 $(basename "$apk") 失败" >&2; dev_ok=0; }
    done
    # 安装后回读设备上的实际版本与更新时间，避免静默失败被忽略
    local line ver
    line="$("$adb_bin" -s "$dev" shell "dumpsys package me.muziko.android" 2>/dev/null | tr -d '\r')"
    ver="$(printf '%s\n' "$line" | sed -n 's/^ *versionName=\(.*\)$/\1/p' | head -n 1)"
    if [ "$ver" = "$APP_VERSION" ]; then
      echo "    android=$ver ✓"
      [ "$dev_ok" = 1 ] && ok_devs+=("$dev") || bad_devs+=("$dev")
    else
      echo "    android=${ver:-未安装} ✗（期望 ${APP_VERSION}）" >&2
      bad_devs+=("$dev")
      dev_ok=0
    fi
  done
  echo "=== 安装汇总: ${#ok_devs[@]}/$total 成功 ==="
  [ "${#bad_devs[@]}" -eq 0 ] || { echo "WARN: 以下设备未完成安装：" >&2; printf '  - %s\n' "${bad_devs[@]}" >&2; }
}

case "${1:-all}" in
  jni) build_jni "$(resolve_sdk)" ;;
  all|build) SDK="$(resolve_sdk)"; build_jni "$SDK"; build_apks "$SDK" ;;
  install) shift; SDK="$(resolve_sdk)"; build_jni "$SDK"; build_apks "$SDK"; install_apks "$SDK" "$@" ;;
  -h|--help) sed -n '4,7p' "${BASH_SOURCE[0]}" | sed 's/^# \?//' ;;
  *) echo "Usage: $0 [all|jni|install [serial...]]" >&2; exit 2 ;;
esac
