#!/bin/bash
# HydraGuard for VPS (hydra): detects and heals internet access and secure contour services.
set -u
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
LOG=/var/log/hydra-guard.log
STATE=/var/lib/hydra-guard.state
mkdir -p "$(dirname "$STATE")" 2>/dev/null || true

log() {
  if [ -f "$LOG" ] && [ "$(stat -c%s "$LOG" 2>/dev/null || echo 0)" -gt 524288 ]; then
    mv -f "$LOG" "$LOG.1" 2>/dev/null || true
  fi
  printf '[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >>"$LOG" 2>/dev/null || true
}

events=""
add_event() { events="${events}$1; "; }

# 1. Encrypted transport services
for svc in xray.service xray-extra.service xray-grp.service amneziawg-go@awg0.service tailscaled.service ssh.service; do
  if ! systemctl is-active --quiet "$svc" 2>/dev/null; then
    systemctl restart "$svc" >/dev/null 2>&1 || true
    sleep 1
    if systemctl is-active --quiet "$svc" 2>/dev/null; then
      add_event "restarted $svc"
    else
      add_event "CRITICAL $svc failed to start"
    fi
  fi
done

# 2. Syncthing process/unit (manual process during first boot is fine)
syn_ok=0
if pgrep -f 'syncthing serve' >/dev/null 2>&1; then
  syn_ok=1
else
  systemctl start syncthing.service >/dev/null 2>&1 || true
  sleep 2
  if pgrep -f 'syncthing serve' >/dev/null 2>&1; then
    syn_ok=1
    add_event "started syncthing.service"
  else
    add_event "CRITICAL syncthing not running"
  fi
fi

# 3. Inbound ports for REALITY/XHTTP
ports_ok=1
for port in 443 33236 8443; do
  if ! ss -lnt 2>/dev/null | grep -qE "[:.]${port}[[:space:]]"; then
    ports_ok=0
  fi
done
if [ "$ports_ok" -eq 0 ]; then
  systemctl restart xray.service >/dev/null 2>&1 || true
  sleep 2
  add_event "inbound port missing -> restarted xray.service"
  ports_ok=1
  for port in 443 33236 8443; do
    if ! ss -lnt 2>/dev/null | grep -qE "[:.]${port}[[:space:]]"; then ports_ok=0; fi
  done
fi

# 4. AmneziaWG tunnel interface
awg_ok=0
if ip link show awg0 >/dev/null 2>&1; then
  awg_ok=1
else
  systemctl restart 'amneziawg-go@awg0.service' >/dev/null 2>&1 || true
  sleep 2
  if ip link show awg0 >/dev/null 2>&1; then
    awg_ok=1
    add_event "restarted amneziawg-go@awg0 (awg0 restored)"
  else
    add_event "CRITICAL awg0 missing"
  fi
fi

# 4b. Reverse SSH tunnel port 22022: kill stale sshd tunnel session if handshake does not answer
if ss -lnt 2>/dev/null | grep -q ':22022 '; then
  banner=$(timeout 4 bash -c 'exec 3<>/dev/tcp/127.0.0.1/22022; head -c 4 <&3' 2>/dev/null || true)
  if [[ "$banner" != SSH-* ]]; then
    tpid=$(ss -lntp 2>/dev/null | grep ':22022 ' | sed -n 's/.*pid=\([0-9][0-9]*\).*/\1/p' | head -1)
    if [ -n "${tpid:-}" ]; then
      tcmd=$(ps -p "$tpid" -o cmd= 2>/dev/null || true)
      case "$tcmd" in
        *"sshd: tunnel"*) kill "$tpid" 2>/dev/null || true; add_event "killed stale tunnel sshd pid=$tpid" ;;
      esac
    fi
  fi
fi

# 5. VPS outbound internet check
net_ok=0
trace=$(curl -sS -m 8 https://1.1.1.1/cdn-cgi/trace 2>/dev/null || true)
if printf '%s' "$trace" | grep -q '^ip='; then
  net_ok=1
  ip=$(printf '%s' "$trace" | awk -F= '/^ip=/{print $2; exit}')
  if [ "$ip" != "192.177.26.105" ]; then add_event "WARN egress ip=$ip"; fi
else
  add_event "CRITICAL hydra outbound internet check failed"
fi

# 6. Tailscale peer state (informational; heal daemon only)
ts_ok=0
if tailscale status >/dev/null 2>&1; then ts_ok=1; fi

# 7. Disk space
disk=$(df -P / | awk 'NR==2{print $5}' | tr -d '%')
disk_warn=0
if [ "${disk:-0}" -ge 97 ]; then
  disk_warn=1; add_event "WARN disk usage ${disk}%"
  journalctl --vacuum-size=200M >/dev/null 2>&1 || true
  apt-get clean >/dev/null 2>&1 || true
  disk=$(df -P / | awk 'NR==2{print $5}' | tr -d '%')
  add_event "auto-clean logs/apt cache (disk now ${disk}%)"
fi

summary="syncthing=$syn_ok ports=$ports_ok awg=$awg_ok net=$net_ok tailscale=$ts_ok disk=${disk}%"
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
