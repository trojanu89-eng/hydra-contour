#!/bin/bash
# Authorized onboarding of a NEW server as a Hydra Mesh head.
# Usage: hydra_provision_node.sh --name newhead --ssh root@IP [--port 22] [--role fallback]
# Copies encrypted mesh files over SSH (already encrypted), installs mesh agent timer + guard + API-less head.
set -euo pipefail
NAME=""; TARGET=""; PORT=22; ROLE="fallback"; MESH_DIR="/root/.config/opencode/hydra-mesh"; SRC_DIR=""
while [ $# -gt 0 ]; do
  case "$1" in
    --name) NAME="$2"; shift 2;;
    --ssh) TARGET="$2"; shift 2;;
    --port) PORT="$2"; shift 2;;
    --role) ROLE="$2"; shift 2;;
    --mesh-dir) MESH_DIR="$2"; shift 2;;
    --src) SRC_DIR="$2"; shift 2;;
    *) echo "unknown arg $1" >&2; exit 2;;
  esac
done
[ -n "$NAME" ] && [ -n "$TARGET" ] || { echo "usage: $0 --name NAME --ssh root@IP [--port 22] [--role ROLE]"; exit 2; }
SRC_DIR="${SRC_DIR:-/root/.config/opencode/hydra-mesh}"
SSH="ssh -p $PORT -o BatchMode=yes -o ConnectTimeout=10"
SCP="scp -P $PORT -o BatchMode=yes -O"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
MESH_PY="${SCRIPT_DIR}/hydra_mesh.py"
[ -f "$MESH_PY" ] || { echo "hydra_mesh.py not found next to script"; exit 1; }
echo "[provision] creating dirs on $TARGET..."
$SSH "$TARGET" "mkdir -p /opt/hydra-mesh $MESH_DIR/inbox $MESH_DIR/outbox; chmod 700 $MESH_DIR; chmod 600 $MESH_DIR/* 2>/dev/null || true"
echo "[provision] copying mesh agent and encrypted state (mesh.key/vault.enc stay encrypted in transit via SSH)..."
$SCP "$MESH_PY" "$TARGET:/opt/hydra-mesh/hydra_mesh.py"
for f in mesh.key nodes.json models.json vault.enc; do
  [ -f "$SRC_DIR/$f" ] && $SCP "$SRC_DIR/$f" "$TARGET:$MESH_DIR/$f"
done
$SSH "$TARGET" "chmod 755 /opt/hydra-mesh/hydra_mesh.py; chmod 600 $MESH_DIR/* 2>/dev/null || true
cat > /etc/systemd/system/hydra-mesh-agent.service <<EOF
[Unit]
Description=Hydra Mesh head agent ($NAME)
After=network-online.target
[Service]
Type=oneshot
ExecStart=/usr/bin/python3 /opt/hydra-mesh/hydra_mesh.py --root $MESH_DIR agent --once --head $NAME
EOF
cat > /etc/systemd/system/hydra-mesh-agent.timer <<EOF
[Unit]
Description=Run Hydra Mesh agent every 20 seconds
[Timer]
OnCalendar=*:*:00/20
AccuracySec=3s
Persistent=true
Unit=hydra-mesh-agent.service
[Install]
WantedBy=timers.target
EOF
systemctl daemon-reload; systemctl enable --now hydra-mesh-agent.timer >/dev/null 2>&1; systemctl start hydra-mesh-agent.service || true"
# Register head locally if python3 available
if [ -f "$SRC_DIR/nodes.json" ]; then
python3 - "$SRC_DIR/nodes.json" "$NAME" "$TARGET" "$ROLE" <<'PY'
import json,sys
p,name,target,role=sys.argv[1:5]
d=json.load(open(p))
d.setdefault("nodes",{})[name]={"role":role,"host":target,"transports":["SSH key","Syncthing TLS","Hydra Mesh"],"capabilities":["exec","guard"]}
json.dump(d,open(p,"w"),ensure_ascii=False,indent=2)
print("registered",name)
PY
fi
echo "[provision] done: head '$NAME' on $TARGET. Verify: python3 hydra_mesh.py send $NAME ping --wait 60"
