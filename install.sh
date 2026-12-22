#!/usr/bin/env bash
set -euo pipefail

UUID=""; PUB=""; SID=""; SNI="www.vk.ru"; ADDR="192.177.26.105"; PORT="8443"
NET="xhttp"; PATHX=""; MODE="auto"; FLOW=""; NOBOOT=0
while [ $# -gt 0 ]; do
  case "$1" in
    --uuid) UUID="$2"; shift 2;;
    --pubkey) PUB="$2"; shift 2;;
    --shortid) SID="$2"; shift 2;;
    --sni) SNI="$2"; shift 2;;
    --address) ADDR="$2"; shift 2;;
    --port) PORT="$2"; shift 2;;
    --network) NET="$2"; shift 2;;
    --path) PATHX="$2"; shift 2;;
    --mode) MODE="$2"; shift 2;;
    --flow) FLOW="$2"; shift 2;;
    --no-boot) NOBOOT=1; shift;;
    *) echo "Unknown arg: $1" >&2; exit 2;;
  esac
done
[ -n "$UUID" ] && [ -n "$PUB" ] && [ -n "$SID" ] || { echo "Usage: install.sh --uuid UUID --pubkey PUB --shortid SID [--sni www.vk.ru --port 8443 --network xhttp --path /xxx]"; exit 2; }
if [ "$NET" = "xhttp" ] && [ -z "$PATHX" ]; then echo "--path is required for xhttp" >&2; exit 2; fi

ROOT="$HOME/.local/hydra-contour"
BIN="$ROOT/xray"
mkdir -p "$BIN" "$ROOT/run" "$HOME/.local/bin"
[ -x "$BIN/xray" ] && XRAY_OK=1 || XRAY_OK=0
if [ "$XRAY_OK" -eq 0 ]; then
  ARCH="$(uname -m)"
  case "$ARCH" in
    x86_64|amd64) ASSET="Xray-linux-64.zip";;
    aarch64|arm64) ASSET="Xray-linux-arm64-v8a.zip";;
    armv7l|armv7) ASSET="Xray-linux-arm32-v7a.zip";;
    i386|i686) ASSET="Xray-linux-32.zip";;
    *) echo "Unsupported arch: $ARCH" >&2; exit 1;;
  esac
  URL="https://github.com/XTLS/Xray-core/releases/download/v26.3.27/$ASSET"
  echo "Downloading $ASSET ..."
  TMPZIP="${TMPDIR:-/tmp}/xray-$$.zip"
  if command -v curl >/dev/null 2>&1; then curl -fsSL -m 240 -o "$TMPZIP" "$URL"; else wget -q -O "$TMPZIP" "$URL"; fi
  if command -v unzip >/dev/null 2>&1; then unzip -oq "$TMPZIP" -d "$BIN"; else python3 -c "import zipfile,sys;zipfile.ZipFile(sys.argv[1]).extractall(sys.argv[2])" "$TMPZIP" "$BIN"; fi
  chmod +x "$BIN/xray"
  rm -f "$TMPZIP"
fi

cat > "$ROOT/run/config.json" <<EOF
{
  "log": {"loglevel": "warning"},
  "inbounds": [
    {"tag":"socks-in","listen":"127.0.0.1","port":20808,"protocol":"socks","settings":{"auth":"noauth","udp":true}},
    {"tag":"http-in","listen":"127.0.0.1","port":20809,"protocol":"http","settings":{}}
  ],
  "outbounds": [
    {"tag":"proxy","protocol":"vless",
     "settings":{"address":"$ADDR","port":$PORT,"id":"$UUID","encryption":"none"$([ -n "$FLOW" ] && echo ",\"flow\":\"$FLOW\"")},
     "streamSettings":{"network":"$NET","security":"reality",
       "realitySettings":{"serverName":"$SNI","fingerprint":"chrome","publicKey":"$PUB","shortId":"$SID","spiderX":"/"}
       $([ "$NET" = "xhttp" ] && echo ",\"xhttpSettings\":{\"path\":\"$PATHX\",\"mode\":\"$MODE\"}")}}
    ,
    {"tag":"direct","protocol":"freedom"},
    {"tag":"block","protocol":"blackhole"}
  ],
  "routing": {"domainStrategy":"AsIs","rules":[{"type":"field","ip":["127.0.0.0/8","10.0.0.0/8","172.16.0.0/12","192.168.0.0/16","169.254.0.0/16","::1/128","fc00::/7","fe80::/10"],"outboundTag":"direct"}]}
}
EOF
cat > "$HOME/.local/bin/hydra-contour-start" <<EOF
#!/usr/bin/env bash
pkill -f "hydra-contour/xray/xray" 2>/dev/null || true
nohup "$BIN/xray" run -c "$ROOT/run/config.json" >"$ROOT/run/xray.log" 2>&1 &
sleep 2
curl -sS -m 10 -x http://127.0.0.1:20809 https://1.1.1.1/cdn-cgi/trace | grep -E '^(ip|loc|colo)=' || echo "check $ROOT/run/xray.log"
EOF
cat > "$HOME/.local/bin/hydra-contour-stop" <<EOF
#!/usr/bin/env bash
pkill -f "hydra-contour/xray/xray" 2>/dev/null || true
EOF
chmod +x "$HOME/.local/bin/hydra-contour-start" "$HOME/.local/bin/hydra-contour-stop"

if [ -d "$HOME/.termux/boot" ] && [ "$NOBOOT" -eq 0 ]; then
  cat > "$HOME/.termux/boot/hydra-contour.sh" <<EOF
#!/data/data/com.termux/files/usr/bin/sh
termux-wake-lock 2>/dev/null || true
exec "$HOME/.local/bin/hydra-contour-start" >/dev/null 2>&1 &
EOF
  chmod +x "$HOME/.termux/boot/hydra-contour.sh"
  echo "Termux:Boot hook installed."
fi

if command -v systemctl >/dev/null 2>&1 && [ "$NOBOOT" -eq 0 ] && [ -d "$HOME/.config/systemd/user" ]; then
  cat > "$HOME/.config/systemd/user/hydra-contour.service" <<EOF
[Unit]
Description=Hydra Contour Xray client
After=network-online.target
[Service]
ExecStart=$BIN/xray run -c $ROOT/run/config.json
Restart=on-failure
[Install]
WantedBy=default.target
EOF
  systemctl --user daemon-reload 2>/dev/null || true
  systemctl --user enable --now hydra-contour.service 2>/dev/null || true
fi

"$HOME/.local/bin/hydra-contour-start"
echo "Installed in $ROOT. Proxies: HTTP 127.0.0.1:20809, SOCKS5 127.0.0.1:20808"
