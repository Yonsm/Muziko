#!/usr/bin/env bash
set -euo pipefail

# 用法: bash server/deploy.sh root@host 密码 [音乐目录]
# 自动探测 CPU 架构与目标系统（systemd / OpenWrt / miwifi），生成启动文件并重启。
# miwifi 文件放 /data/other/：优先追加到 /data/root/other.sh；没有则创建
# /data/other/muziko.sh，并通过 firewall.muziko 的 UCI include 加载。

[ $# -ge 2 ] || { echo "用法: $0 root@host 密码 [音乐目录]"; exit 1; }
HOST="$1"
TOKEN="$2"
MUSIC_ARG="${3:-}"

[[ "$TOKEN" =~ ^[A-Za-z0-9._,:+-]+$ ]] || { echo "密码只支持字母、数字及 . _ - : , +（多用户用冒号与逗号分隔）"; exit 1; }
[ -z "$MUSIC_ARG" ] || [[ "$MUSIC_ARG" =~ ^[A-Za-z0-9/._-]+$ ]] || { echo "音乐目录只支持字母、数字、/、点、下划线、横线"; exit 1; }

cd "$(dirname "$0")"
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
