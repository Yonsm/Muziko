#!/usr/bin/env bash
set -euo pipefail

# 用法:
#   SSH（Linux / OpenWrt / miwifi）: bash server/deploy.sh root@host 密码 [音乐目录]
#   ADB（Android / 斐讯 R1 音箱）  : bash server/deploy.sh adb[:序列号或IP[:端口]] [密码] [音乐目录]
# 自动探测 CPU 架构与目标系统（systemd / OpenWrt / miwifi / Android ADB），部署并启动服务。
# miwifi 文件放 /data/other/：优先追加到 /data/root/other.sh；没有则创建
# /data/other/muziko.sh，并通过 firewall.muziko 的 UCI include 加载。

[ $# -ge 1 ] || { echo "用法: $0 root@host 密码 [音乐目录] | $0 adb[:序列号或IP[:端口]] [密码] [音乐目录]"; exit 1; }
HOST="$1"
TOKEN="${2:-}"
MUSIC_ARG="${3:-}"

[ -z "$TOKEN" ] || [[ "$TOKEN" =~ ^[A-Za-z0-9._,:+-]+$ ]] || { echo "密码只支持字母、数字及 . _ - : , +（多用户用冒号与逗号分隔）"; exit 1; }
[ -z "$MUSIC_ARG" ] || [[ "$MUSIC_ARG" =~ ^[A-Za-z0-9/._-]+$ ]] || { echo "音乐目录只支持字母、数字、/、点、下划线、横线"; exit 1; }

cd "$(dirname "$0")"

if [ "$HOST" = "adb" ] || [[ "$HOST" == adb:* ]]; then
  ADB_BIN="${ADB:-$(command -v adb 2>/dev/null || true)}"
  [ -n "$ADB_BIN" ] || { echo "未找到 adb，请安装 Android platform-tools 或设置 ADB 环境变量"; exit 1; }

  DEV="${HOST#adb}"
  DEV="${DEV#:}"
  if [ -n "$DEV" ] && [[ "$DEV" =~ ^[0-9.]+(:[0-9]+)?$ ]]; then
    [[ "$DEV" == *:* ]] || DEV="${DEV}:5555"
    "$ADB_BIN" connect "$DEV" >/dev/null
  elif [ -z "$DEV" ]; then
    DEV="$("$ADB_BIN" devices | awk 'NF>=2 && $NF=="device" {print $1; exit}')"
  fi
  [ -n "$DEV" ] || { echo "未找到已连接的 ADB 设备，请传入 adb:<序列号或IP[:端口]>"; exit 1; }

  RAW_ABI="$("$ADB_BIN" -s "$DEV" shell getprop ro.product.cpu.abi | tr -d '\r')"
  case "$RAW_ABI" in
    arm64-v8a) ABI="arm64-v8a" ;;
    armeabi-v7a|armeabi) ABI="armeabi-v7a" ;;
    *) echo "不支持的 Android ABI: ${RAW_ABI:-未知}"; exit 1 ;;
  esac

  APK_NAME="muziko-server-android-${ABI}.apk"
  LOCAL_APK="../dist/${APK_NAME}"
  TMP_APK=""
  trap '[ -n "$TMP_APK" ] && rm -f "$TMP_APK"' EXIT

  if [ "${DEPLOY_DOWNLOAD:-0}" != "1" ] && [ -f "$LOCAL_APK" ]; then
    APK_PATH="$LOCAL_APK"
  else
    TMP_APK="$(mktemp "${TMPDIR:-/tmp}/${APK_NAME}.XXXXXX")"
    URL="https://github.com/Yonsm/Muziko/releases/latest/download/${APK_NAME}"
    echo "下载最新安装包: $URL"
    curl -fSL -o "$TMP_APK" "$URL"
    APK_PATH="$TMP_APK"
  fi

  REMOTE_APK="/data/local/tmp/${APK_NAME}"
  "$ADB_BIN" -s "$DEV" push "$APK_PATH" "$REMOTE_APK" >/dev/null

  # 斐讯 R1 等定制 adbd 可能拦截 /system/bin/pm，失败时回退 app_process 直调 Pm
  install_apk() {
    local flag="$1" out
    out="$("$ADB_BIN" -s "$DEV" shell /system/bin/pm install $flag "$REMOTE_APK" 2>&1 || true)"
    if [[ "$out" != *"Success"* ]]; then
      out="$("$ADB_BIN" -s "$DEV" shell "CLASSPATH=/system/framework/pm.jar app_process /system/bin com.android.commands.pm.Pm install $flag $REMOTE_APK" 2>&1 || true)"
    fi
    printf '%s\n' "$out"
  }
  OUT="$(install_apk "-r")"
  if [[ "$OUT" == *"INSTALL_FAILED_VERSION_DOWNGRADE"* ]]; then
    OUT="$(install_apk "-r -d")"
  fi
  "$ADB_BIN" -s "$DEV" shell rm -f "$REMOTE_APK" >/dev/null 2>&1 || true
  [[ "$OUT" == *"Success"* ]] || { echo "APK 安装失败: $OUT"; exit 1; }

  SDK="$("$ADB_BIN" -s "$DEV" shell getprop ro.build.version.sdk | tr -d '\r')"
  AM_CMD="startservice"
  [ "${SDK:-0}" -ge 26 ] 2>/dev/null && AM_CMD="start-foreground-service"

  EXTRAS=""
  [ -n "$TOKEN" ] && EXTRAS="$EXTRAS --es token '$TOKEN'"
  [ -n "$MUSIC_ARG" ] && EXTRAS="$EXTRAS --es musicDir '$MUSIC_ARG'"
  "$ADB_BIN" -s "$DEV" shell "/system/bin/am $AM_CMD -n me.muziko.daemon/me.muziko.core.MuzikoService$EXTRAS" >/dev/null

  echo "部署完成: adb:$DEV (android, $ABI) -> me.muziko.daemon${MUSIC_ARG:+, $MUSIC_ARG}"
  exit 0
fi

[ -n "$TOKEN" ] || { echo "用法: $0 root@host 密码 [音乐目录]"; exit 1; }

make cross >/dev/null

ARCH=$(ssh "$HOST" 'uname -m')
case "$ARCH" in
  x86_64|amd64) BIN=../dist/muziko-server-linux-amd64 ;;
  aarch64|arm64) BIN=../dist/muziko-server-linux-arm64 ;;
  armv7l|armv7) BIN=../dist/muziko-server-linux-armv7 ;;
  mips|mipsel|mipsle) BIN=../dist/muziko-server-linux-mipsle ;;
  *) echo "不支持的架构: $ARCH"; exit 1 ;;
esac

SYS=$(ssh "$HOST" '
  if [ -d /run/systemd/system ] && command -v systemctl >/dev/null 2>&1; then echo systemd
  elif [ -f /etc/miwifi_version ]; then echo miwifi
  elif [ -f /etc/openwrt_release ]; then echo openwrt
  else echo unknown; fi')
[ "$SYS" != unknown ] || { echo "无法识别目标系统"; exit 1; }

MUSIC="$MUSIC_ARG"
if [ -z "$MUSIC" ]; then
  MUSIC=$(ssh "$HOST" 'for d in /mnt/music /mnt/usb-*/Music /mnt/sda*/Music /srv/music /music /root/Music; do [ -d "$d" ] && { echo "$d"; break; }; done; true')
fi
[ -n "$MUSIC" ] || { echo "未找到音乐目录，请传第三个参数"; exit 1; }

TMP=$(mktemp)
trap 'rm -f "$TMP"' EXIT
scp "$BIN" "$HOST:/tmp/muziko.new"

if [ "$SYS" = miwifi ]; then
  BIN_DST=/data/other/muziko
  LOG=/data/other/muziko.log
  ssh "$HOST" 'mkdir -p /data/other && chmod +x /tmp/muziko.new && mv -f /tmp/muziko.new /data/other/muziko'
  if ssh "$HOST" 'test -f /data/root/other.sh'; then
    ssh "$HOST" "
      sed -i '/^# muziko begin\$/,/^# muziko end\$/d' /data/root/other.sh
      printf '\n# muziko begin\nkillall muziko 2>/dev/null || true\n$BIN_DST --music \"$MUSIC\" --token \"$TOKEN\" >>$LOG 2>&1 &\n# muziko end\n' >> /data/root/other.sh
      uci -q delete firewall.muziku 2>/dev/null || true
      uci -q delete firewall.muziko 2>/dev/null || true
      uci commit firewall 2>/dev/null || true
      killall muziko 2>/dev/null || true
      nohup $BIN_DST --music \"$MUSIC\" --token \"$TOKEN\" </dev/null >>$LOG 2>&1 &
    "
  else
    cat > "$TMP" <<EOF
#!/bin/sh
killall muziko 2>/dev/null || true
nohup $BIN_DST --music "$MUSIC" --token "$TOKEN" </dev/null >>$LOG 2>&1 &
EOF
    scp "$TMP" "$HOST:/data/other/muziko.sh"
    ssh "$HOST" "
      chmod +x /data/other/muziko.sh
      uci -q delete firewall.muziku 2>/dev/null || true
      uci -q delete firewall.muziko 2>/dev/null || true
      uci set firewall.muziko=include
      uci set firewall.muziko.type='script'
      uci set firewall.muziko.path='/data/other/muziko.sh'
      uci set firewall.muziko.enabled='1'
      uci commit firewall
      /etc/init.d/firewall reload >/dev/null 2>&1 || true
      nohup /data/other/muziko.sh </dev/null >/dev/null 2>&1 &
    "
  fi
  echo "部署完成: $HOST (miwifi, $ARCH) -> $BIN_DST, $MUSIC"
  exit 0
fi

if [ "$SYS" = systemd ]; then
  BIN_DST=/usr/bin/muziko
  UNIT=/etc/systemd/system/muziko.service
  cat > "$TMP" <<EOF
[Unit]
Description=Muziko
After=network-online.target

[Service]
Type=simple
ExecStart=$BIN_DST --music "$MUSIC" --token "$TOKEN"
Restart=on-failure
RestartSec=3

[Install]
WantedBy=multi-user.target
EOF
else
  BIN_DST=/usr/bin/muziko
  UNIT=/etc/init.d/muziko
  cat > "$TMP" <<EOF
#!/bin/sh /etc/rc.common
START=95
STOP=10
USE_PROCD=1
start_service() {
	procd_open_instance
	procd_set_param command $BIN_DST --music "$MUSIC" --token "$TOKEN"
	procd_set_param respawn
	procd_set_param stdout 1
	procd_set_param stderr 1
	procd_close_instance
}
EOF
fi

scp "$TMP" "$HOST:$UNIT"
ssh "$HOST" "
  chmod +x /tmp/muziko.new
  mv -f /tmp/muziko.new $BIN_DST
  if [ '$SYS' = systemd ]; then
    systemctl daemon-reload && systemctl enable muziko && systemctl restart muziko
  else
    chmod +x $UNIT && $UNIT enable && $UNIT restart
  fi
"

echo "部署完成: $HOST ($SYS, $ARCH) -> $BIN_DST, $MUSIC"
