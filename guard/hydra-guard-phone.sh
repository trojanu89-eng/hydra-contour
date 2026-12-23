#!/data/data/com.termux/files/usr/bin/bash
# HydraGuard for OnePlus Termux: keeps Termux SSH, reverse tunnel, local encrypted proxy,
# Syncthing and Tailscale daemon alive. Never touches the active Android VPN (Incy).
set -u
export PREFIX=/data/data/com.termux/files/usr
export HOME=/data/data/com.termux/files/home
export PATH=$PREFIX/bin:$HOME/bin:$PATH
LOG="$HOME/hydra-guard.log"
STATE="$HOME/.hydra-guard.state"

log() {
  if [ -f "$LOG" ] && [ "$(stat -c%s "$LOG" 2>/dev/null || echo 0)" -gt 524288 ]; then
    mv -f "$LOG" "$LOG.1" 2>/dev/null || true
  fi
  printf '[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >>"$LOG" 2>/dev/null || true
}

events=""
add_event() { events="${events}$1; "; }

# Keep CPU awake so network services are not suspended
termux-wake-lock >/dev/null 2>&1 || true

# 1. Termux sshd
sshd_running() { pgrep -f '/data/data/com.termux/files/usr/bin/sshd' >/dev/null 2>&1 || ss -lnt 2>/dev/null | grep -q ':8022 '; }
sshd_ok=0
if sshd_running; then
  sshd_ok=1
else
  "$PREFIX/bin/sshd" >/dev/null 2>&1 || true
  sleep 1
  sshd_running && sshd_ok=1 && add_event "started termux sshd" || add_event "CRITICAL sshd not running"
fi

# 2. Reverse tunnel 22022 -> hydra (idempotent existing helper)
tunnel_ok=0
if pgrep -f 'ssh .*22022|ssh.*-R.*22022' >/dev/null 2>&1; then
  tunnel_ok=1
fi
if [ "$tunnel_ok" -eq 0 ]; then
  if [ -x "$HOME/bin/tunnel-start" ]; then
    bash "$HOME/bin/tunnel-start" 22022 >/dev/null 2>&1 || true
    sleep 1
  fi
  if pgrep -f 'ssh .*22022|ssh.*-R.*22022' >/dev/null 2>&1; then
    tunnel_ok=1
    add_event "started/restarted reverse tunnel 22022"
  else
    add_event "WARN reverse tunnel 22022 not detected"
  fi
fi

# 3. Encrypted local proxy (existing vpn-ensure / echelons)
proxy_ok=0
code=$(curl -s -m 8 --noproxy '*' --socks5-hostname 127.0.0.1:11091 -o /dev/null -w '%{http_code}' https://1.1.1.1/cdn-cgi/trace 2>/dev/null || true)
if [ "$code" = "200" ]; then proxy_ok=1; fi

# 4. Syncthing inside a PERSISTENT proot session (proot --kill-on-exit kills children
#    when a short-lived proot exits, so keep a holder tmux session alive).
if ! tmux has-session -t hydra-mesh-st 2>/dev/null; then
  tmux new-session -d -s hydra-mesh-st "proot-distro login ubuntu -- bash -lc '/root/bin/syncthing-ensure.sh >/dev/null 2>&1; while true; do sleep 120; /root/bin/syncthing-ensure.sh >/dev/null 2>&1; done'" >/dev/null 2>&1 || true
  add_event "started persistent syncthing proot session"
  sleep 6
fi
syn_ok=0
if pgrep -f 'syncthing serve' >/dev/null 2>&1; then syn_ok=1; fi

if [ "$proxy_ok" -eq 0 ] || [ "$syn_ok" -eq 0 ]; then
  timeout 40 proot-distro login ubuntu -- bash -lc '/root/bin/vpn-ensure.sh >/dev/null 2>&1 || true' >/dev/null 2>&1 || true
  add_event "healed proot vpn (proxy_ok=$proxy_ok syn_ok=$syn_ok)"
  code=$(curl -s -m 8 --noproxy '*' --socks5-hostname 127.0.0.1:11091 -o /dev/null -w '%{http_code}' https://1.1.1.1/cdn-cgi/trace 2>/dev/null || true)
  [ "$code" = "200" ] && proxy_ok=1
  pgrep -f 'syncthing serve' >/dev/null 2>&1 && syn_ok=1
fi
if [ "$proxy_ok" -eq 0 ]; then add_event "CRITICAL local proxy 11091 unavailable"; fi
if [ "$syn_ok" -eq 0 ]; then add_event "CRITICAL syncthing unavailable"; fi

# 5. Tailscale daemon host side (state may be logged out; keep daemon alive only)
ts_ok=0
if [ -x "$HOME/bin/tailscale-ensure" ]; then
  bash "$HOME/bin/tailscale-ensure" >/dev/null 2>&1 || true
fi
for d in /proc/[0-9]*; do
  [ -r "$d/cmdline" ] || continue
  if tr '\0' ' ' <"$d/cmdline" 2>/dev/null | grep -q 'tailscaled --tun=userspace-networking'; then ts_ok=1; break; fi
done

# 6. Overall phone internet through current encrypted VPN/local proxy
inet_ok=0
if curl -s -m 6 https://1.1.1.1/cdn-cgi/trace 2>/dev/null | grep -q '^ip='; then inet_ok=1; fi
if [ "$inet_ok" -eq 0 ]; then
  add_event "WARN phone internet check failed -> switching encrypted echelons"
  timeout 45 proot-distro login ubuntu -- bash -lc '/root/bin/proxy-ens.sh >/dev/null 2>&1 || true; /root/bin/vpn-ensure.sh >/dev/null 2>&1 || true' >/dev/null 2>&1 || true
  if curl -s -m 6 https://1.1.1.1/cdn-cgi/trace 2>/dev/null | grep -q '^ip='; then inet_ok=1; add_event "phone internet recovered via echelons"; fi
fi

# 7. Disk space safety: keep free space above Syncthing minimum (1%)
avail_kb=$(df -P /data 2>/dev/null | awk 'NR==2{print $4}')
if [ "${avail_kb:-999999999}" -lt 1800000 ]; then
  R=/data/data/com.termux/files/usr/var/lib/proot-distro/installed-rootfs/ubuntu
  find "$R/tmp" -mindepth 1 -maxdepth 1 -exec rm -rf {} + 2>/dev/null || true
  find "$R/root/.cache" -mindepth 1 -maxdepth 1 -exec rm -rf {} + 2>/dev/null || true
  rm -rf "$R/root/.npm/_cacache" "$HOME/.cache" "$HOME/.npm/_cacache" 2>/dev/null || true
  add_event "auto-clean temp/cache (free_kb=$(df -P /data 2>/dev/null | awk 'NR==2{print $4}'))"
fi

# 6b. Hydra Mesh head agent (run inside proot so synced folder writes succeed)
if [ -f "$HOME/bin/hydra_mesh.py" ]; then
  timeout 25 proot-distro login ubuntu -- python3 /data/data/com.termux/files/home/bin/hydra_mesh.py --root /root/.config/opencode/hydra-mesh agent --once --head oneplus-13t >/dev/null 2>&1 || add_event "WARN mesh agent failed"
fi

summary="sshd=$sshd_ok proxy=$proxy_ok syncthing=$syn_ok tailscale_daemon=$ts_ok tunnel=$tunnel_ok inet=$inet_ok"
prev=""
[ -f "$STATE" ] && prev=$(cat "$STATE" 2>/dev/null || true)
if [ "$summary" != "$prev" ] || [ -n "$events" ]; then
  printf '%s\n' "$summary" >"$STATE" 2>/dev/null || true
  [ -n "$events" ] && log "$events"
  log "STATE $summary"
fi
last=0
[ -f "$LOG" ] && last=$(stat -c %Y "$LOG" 2>/dev/null || echo 0)
now=$(date +%s)
if [ $((now - last)) -ge 3600 ]; then log "HEARTBEAT $summary"; fi
exit 0
