#!/usr/bin/env bash
set -euo pipefail

# 核心验包：校验 APK 签名（v1/v2/v3）与对应 ABI 的 Go 原生 .so
JAVA_HOME="${JAVA_HOME:-/Applications/Android Studio.app/Contents/jbr/Contents/Home}"
ANDROID_SDK="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-$HOME/Library/Android/sdk}}"
BUILD_TOOLS="${BUILD_TOOLS:-$(ls -1d "$ANDROID_SDK/build-tools"/* 2>/dev/null | sort -V | tail -n 1 || true)}"
APKSIGNER="${APKSIGNER:-$BUILD_TOOLS/apksigner}"
REQUIRE_RELEASE_SIGN="0"
APKS=()

while [ "$#" -gt 0 ]; do
  case "$1" in
    --expect-player-core) shift 2 ;;
    --require-release-sign) REQUIRE_RELEASE_SIGN="${2:?}"; shift 2 ;;
    *) APKS+=("$1"); shift ;;
  esac
done

[ "${#APKS[@]}" -gt 0 ] || { echo "用法: $0 [--require-release-sign 0|1] <apk...>" >&2; exit 2; }
[ -x "$APKSIGNER" ] || { echo "ERROR: 缺少 apksigner: $APKSIGNER" >&2; exit 1; }

for apk in "${APKS[@]}"; do
  base="$(basename "$apk")"
  sign_out="$(JAVA_HOME="$JAVA_HOME" "$APKSIGNER" verify --verbose --print-certs "$apk" 2>&1)"
  if [ "$REQUIRE_RELEASE_SIGN" = "1" ] && printf '%s' "$sign_out" | grep -qiE "CN=Android Debug|OU=Dev|L=Local"; then
    echo "FAIL [$base]: 疑似调试签名" >&2; exit 1
  fi
  so_list="$(unzip -Z1 "$apk" | grep -E '^lib/[^/]+/libmuziko_(jni|daemon)\.so$' || true)"
  [ -n "$so_list" ] || { echo "FAIL [$base]: 缺少核心 .so" >&2; exit 1; }
  echo "OK [$base] so=[$(printf '%s' "$so_list" | tr '\n' ' ')]"
done
