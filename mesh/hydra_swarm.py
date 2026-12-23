#!/usr/bin/env python3
"""Hydra Swarm: multi-threaded probe/test/dispatch across all Hydra heads.

Uses only stdlib + existing hydra_mesh.py / ssh / curl. Never prints secrets.
Commands:
  probe           parallel health probe of API, hydra, desktop, phone, mesh heartbeats
  scenarios       full self-test suite; writes hydra-mesh/test-report.json
  dispatch        parallel Mesh action to targets: --targets all|head1,head2 --action status|ping|exec ...
  nodes           print mesh nodes status from HTTPS API
"""
import argparse, concurrent.futures, json, os, re, shutil, subprocess, sys, time, ssl, urllib.request, urllib.error
from datetime import datetime, timezone

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
if SCRIPT_DIR not in sys.path:
    sys.path.insert(0, SCRIPT_DIR)
try:
    from hydra_mesh import Mesh, default_root
except Exception:
    Mesh = None
    def default_root():
        return os.path.join(os.path.expanduser("~"), ".config", "opencode", "hydra-mesh")

API = os.environ.get("HYDRA_API", "https://192.177.26.105:18555")
def run(cmd, timeout=20):
    try:
        p = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=timeout, shell=False)
        return p.returncode, p.stdout.decode("utf-8", "replace").strip(), p.stderr.decode("utf-8", "replace").strip()
    except Exception as e:
        return -1, "", str(e)

def ssh(host, cmd, timeout=20):
    exe = "ssh.exe" if os.name == "nt" else "ssh"
    return run([exe, "-o", "BatchMode=yes", "-o", "ConnectTimeout=6", host, cmd], timeout)

def _api_ssl_context():
    ca = os.environ.get("HYDRA_API_CA") or os.path.join(default_root(), "api.crt")
    if os.path.exists(ca):
        ctx = ssl.create_default_context(cafile=ca)
        return ctx
    # Fallback only when pinned cert is not available
    return ssl._create_unverified_context()

def api_call(path, token=None, method="GET", body=None, timeout=15, skip_verify=True):
    url = API + path
    data = json.dumps(body).encode("utf-8") if body is not None else None
    req = urllib.request.Request(url, data=data, method=method)
    if token: req.add_header("Authorization", "Bearer " + token)
    if data is not None: req.add_header("Content-Type", "application/json")
    ctx = _api_ssl_context()
    try:
        with urllib.request.urlopen(req, timeout=timeout, context=ctx) as r:
            return r.status, r.read().decode("utf-8", "replace")
    except urllib.error.HTTPError as e:
        return e.code, e.read().decode("utf-8", "replace")
    except Exception as e:
        return -1, str(e)

def mesh_token():
    if Mesh is None: return ""
    try: return Mesh().token()
    except Exception: return ""

def curl_trace(proxy=None):
    exe = "curl.exe" if os.name == "nt" else "curl"
    cmd = [exe, "-sS", "-m", "8"]
    if proxy: cmd += ["-x", proxy]
    cmd += ["https://1.1.1.1/cdn-cgi/trace"]
    rc, out, err = run(cmd, 12)
    ip = ""
    m = re.search(r"(?m)^ip=(\S+)", out)
    if m: ip = m.group(1)
    return ip, rc, err

# ---------------- checks ----------------
def chk_healthz():
    rc, out = api_call("/healthz", timeout=8)
    return {"name": "api_healthz", "ok": rc == 200 and ('"ok"' in out), "detail": ("HTTP %s" % rc), "critical": True}

def chk_api_auth():
    rc1, _ = api_call("/v1/status", timeout=8)
    tok = mesh_token()
    rc2, out = api_call("/v1/status", token=tok, timeout=10)
    ok = (rc1 == 401) and (rc2 == 200)
    return {"name": "api_auth", "ok": ok, "detail": "no-token=%s token=%s" % (rc1, rc2), "critical": True}

def chk_api_nodes():
    tok = mesh_token(); rc, out = api_call("/v1/status", token=tok, timeout=10)
    if rc != 200: return {"name": "mesh_nodes_online", "ok": False, "detail": "HTTP %s" % rc, "critical": True}
    try: d = json.loads(out)
    except Exception as e: return {"name": "mesh_nodes_online", "ok": False, "detail": "bad json", "critical": True}
    nodes = d.get("nodes", {})
    now = datetime.now(timezone.utc)
    online, offline = [], []
    for name, v in nodes.items():
        hb = v.get("heartbeat") or {}
        age = None
        try:
            t = datetime.strptime(hb["time"], "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=timezone.utc)
            age = int((now - t).total_seconds())
        except Exception: pass
        if age is not None and age < 240: online.append("%s(%ss)" % (name, age))
        elif name != "be3600-router": offline.append(name)
    return {"name": "mesh_nodes_online", "ok": len(offline) == 0, "detail": "online=" + ",".join(online) + ("; offline=" + ",".join(offline) if offline else ""), "critical": True}

def chk_desktop():
    exe = "curl.exe" if os.name == "nt" else "curl"
    ip, rc, err = curl_trace("http://127.0.0.1:20809" if os.name == "nt" else None)
    ok = ip == "192.177.26.105"
    extra = ""
    if os.name == "nt":
        r = run(["powershell.exe", "-NoProfile", "-NonInteractive", "-Command", "Get-Process HydraContour,xray,syncthing -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Name | Sort-Object -Unique; (Get-ScheduledTask -TaskPath '\\Hydra\\' -ErrorAction SilentlyContinue | Where-Object {$_.TaskName -in 'AdminWorker','DesktopGuard','MeshAgent'} | ForEach-Object { $_.TaskName + '=' + $_.State }) -join ','"], 15)
        extra = r[1].replace("\r\n", ",")
    return {"name": "desktop_contour", "ok": ok, "detail": "exit_ip=%s; %s" % (ip, extra), "critical": True}

def chk_hydra():
    cmd = "systemctl is-active xray xray-extra xray-grp amneziawg-go@awg0 tailscaled ssh; systemctl is-active hydra-mesh-api hydra-mesh-agent.timer hydra-guard.timer hydra-evolve.timer; ip -4 addr show awg0 | grep -q inet && echo awg0=up || echo awg0=down; df -P / | awk 'NR==2{print \"disk=\"$5}'; curl -sS -m 8 https://1.1.1.1/cdn-cgi/trace | grep -E '^(ip|loc)='"
    rc, out, err = ssh("hydra", cmd, 25)
    lines = [l.strip() for l in out.splitlines() if l.strip()]
    ok = ("ip=192.177.26.105" in out) and ("awg0=up" in out) and ("active" in out)
    bad = [l for l in lines if l and l not in ("active",) and not l.startswith(("ip=", "loc=", "awg0=up", "disk="))]
    return {"name": "hydra_services", "ok": ok and not bad, "detail": " | ".join(lines[:20]), "critical": True}

def chk_phone():
    cmd = "echo ssh=ok; tail -1 ~/hydra-guard.log 2>/dev/null; tmux ls 2>/dev/null | tr '\\n' ';'; echo; df -h /data | tail -1; echo proxy=$(curl -s -m 6 --noproxy '*' --socks5-hostname 127.0.0.1:11091 -o /dev/null -w '%{http_code}' https://1.1.1.1/cdn-cgi/trace 2>/dev/null); echo inet=$(curl -s -m 6 https://1.1.1.1/cdn-cgi/trace 2>/dev/null | grep -c '^ip=')"
    rc, out, err = ssh("oneplus", cmd, 30)
    ok = rc == 0 and "ssh=ok" in out and "proxy=200" in out and "inet=1" in out
    return {"name": "phone_termux", "ok": ok, "detail": out.replace("\n", " | ")[:400], "critical": True}

def chk_phone_tunnel():
    rc, out, err = ssh("hydra", "ss -lnt 2>/dev/null | grep -q ':22022 ' && echo tunnel=up || echo tunnel=down", 15)
    ok = "tunnel=up" in out
    return {"name": "phone_reverse_tunnel", "ok": ok, "detail": out.strip(), "critical": True}

def chk_models():
    path = os.path.join(default_root(), "..", "model-fallback.json")
    path = os.path.abspath(path)
    try:
        d = json.load(open(path, encoding="utf-8"))
        fb = d.get("agents", {}).get("*", {}).get("fallbackModels", [])
        free_first = len(fb) >= 3 and not any(x.startswith("opencode-go/") for x in fb)
        return {"name": "models_free_first", "ok": free_first, "detail": "%d fallbacks: %s" % (len(fb), " -> ".join(fb)), "critical": False}
    except Exception as e:
        return {"name": "models_free_first", "ok": False, "detail": str(e), "critical": False}

def chk_vault():
    try:
        m = Mesh()
        keys = m.vault_list()
        ok = os.path.exists(m.keyfile) and os.path.exists(m.vaultfile) and len(keys) > 0
        return {"name": "vault_encrypted", "ok": ok, "detail": "vault keys=%d, mesh_key=%s" % (len(keys), os.path.exists(m.keyfile)), "critical": True}
    except Exception as e:
        return {"name": "vault_encrypted", "ok": False, "detail": str(e), "critical": True}

CHECKS = {"api_healthz": chk_healthz, "api_auth": chk_api_auth, "api_nodes": chk_api_nodes,
          "desktop": chk_desktop, "hydra": chk_hydra, "phone": chk_phone,
          "tunnel": chk_phone_tunnel, "models": chk_models, "vault": chk_vault}

def parallel_checks(names=None, workers=8):
    names = names or list(CHECKS.keys())
    results = []
    with concurrent.futures.ThreadPoolExecutor(max_workers=workers) as ex:
        futs = {ex.submit(CHECKS[n]): n for n in names}
        for fut in concurrent.futures.as_completed(futs):
            n = futs[fut]
            try: r = fut.result()
            except Exception as e: r = {"name": n, "ok": False, "detail": str(e), "critical": True}
            results.append(r)
    order = {n: i for i, n in enumerate(names)}
    results.sort(key=lambda r: order.get(r["name"], 99))
    return results

def cmd_scenarios(args):
    t0 = time.time()
    res = parallel_checks()
    failed_crit = [r["name"] for r in res if not r["ok"] and r.get("critical")]
    failed_soft = [r["name"] for r in res if not r["ok"] and not r.get("critical")]
    report = {"time": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"), "duration_s": round(time.time() - t0, 2),
              "ok": len(failed_crit) == 0, "failed_critical": failed_crit, "failed_soft": failed_soft, "checks": res}
    try:
        root = default_root()
        os.makedirs(root, exist_ok=True)
        p = os.path.join(root, "test-report.json")
        tmp = p + ".tmp"
        json.dump(report, open(tmp, "w", encoding="utf-8"), ensure_ascii=False, indent=2)
        os.replace(tmp, p)
    except Exception: pass
    if args.json:
        print(json.dumps(report, ensure_ascii=False, indent=2))
    else:
        for r in res:
            print("[%s] %-22s %s" % ("PASS" if r["ok"] else ("FAIL" if r.get("critical") else "WARN"), r["name"], r["detail"][:220]))
        print("RESULT: %s in %.1fs (critical_failed=%s soft_failed=%s)" % ("PASS" if report["ok"] else "FAIL", time.time() - t0, len(failed_crit), len(failed_soft)))
    sys.exit(0 if report["ok"] else 1)

def cmd_dispatch(args):
    tok = mesh_token()
    targets = args.targets.split(",") if "," in args.targets else (list(Mesh().nodes().keys()) if args.targets in ("all", "*") else [args.targets])
    targets = [t for t in targets if t != "be3600-router"]
    if args.action == "exec":
        payload = {"cmd": args.cmd, "timeout": int(args.timeout)}
    elif args.action == "say":
        payload = {"text": args.cmd}
    elif args.action in ("ocr", "see"):
        payload = {"find": args.cmd}
    else:
        payload = {}
    def one(t):
        body = {"target": t, "action": args.action, "payload": payload, "wait": int(args.timeout)}
        rc, out = api_call("/v1/send", token=tok, method="POST", body=body, timeout=int(args.timeout) + 15)
        return t, rc, out
    with concurrent.futures.ThreadPoolExecutor(max_workers=min(8, len(targets) or 1)) as ex:
        results = list(ex.map(one, targets))
    for t, rc, out in results:
        print("== %s (HTTP %s) ==" % (t, rc))
        print(out[:1500])

def main():
    ap = argparse.ArgumentParser(prog="hydra_swarm")
    sub = ap.add_subparsers(dest="cmd", required=True)
    sub.add_parser("probe")
    p = sub.add_parser("scenarios"); p.add_argument("--json", action="store_true")
    p = sub.add_parser("dispatch"); p.add_argument("--targets", default="all"); p.add_argument("--action", default="status")
    p.add_argument("--cmd", default=""); p.add_argument("--timeout", default=60); p.add_argument("--parallel", type=int, default=8)
    args = ap.parse_args()
    if args.cmd in ("probe", "scenarios"):
        if args.cmd == "probe": args.json = False
        return cmd_scenarios(args)
    if args.cmd == "dispatch": return cmd_dispatch(args)

if __name__ == "__main__":
    main()
