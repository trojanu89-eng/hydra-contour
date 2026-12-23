#!/usr/bin/env python3
"""Hydra Mesh: secure multi-head control plane over the Syncthing (TLS) oc-config mesh.

- Jobs and results are encrypted with AES-256-CBC (OpenSSL CLI) using a per-mesh key file.
- Every job/result is HMAC-SHA256 signed.
- Works on Windows, Linux and Termux (stdlib only + openssl CLI).
"""
import argparse, base64, hashlib, hmac, json, os, platform, re, secrets, shutil, socket, ssl, subprocess, sys, tempfile, threading, time, urllib.parse
from datetime import datetime, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

DEFAULT_NODES = {
    "hydra-vps": {"role": "egress/control/api", "host": "192.177.26.105", "dhcp": "10.66.66.1",
                  "transports": ["SSH key", "VLESS+REALITY/XHTTP", "AmneziaWG 51820", "Syncthing TLS", "Tailscale 100.105.136.104"],
                  "capabilities": ["api", "vault", "exec", "guard", "models", "storage", "failover"]},
    "desktop-abnti97": {"role": "workstation/automation", "host": "192.168.1.170",
                        "transports": ["Syncthing TLS", "VLESS/XHTTP local proxy", "AdminWorker queue"],
                        "capabilities": ["ocr", "tts", "stt", "desktop", "admin", "exec", "guard", "models"]},
    "oneplus-13t": {"role": "mobile/termux/failover", "host": "192.168.1.50", "ssh": ["oneplus", "oneplus-tunnel"],
                    "transports": ["SSH key", "reverse SSH 22022 via hydra", "Syncthing TLS", "Xray echelons"],
                    "capabilities": ["exec", "guard", "termux", "proxy-failover"]},
    "be3600-router": {"role": "network-edge", "host": "192.168.2.1", "awg": "10.66.66.2",
                      "transports": ["AmneziaWG UDP 51820 -> hydra"], "capabilities": ["gateway", "dhcp", "2.4AP"]},
}

def default_root():
    home = os.path.expanduser("~")
    return os.path.join(home, ".config", "opencode", "hydra-mesh")

def default_key_file():
    env = os.environ.get("HYDRA_MESH_KEY_FILE")
    if env:
        return os.path.abspath(os.path.expanduser(env))
    if os.name == "nt":
        base = os.environ.get("LOCALAPPDATA") or os.path.expanduser("~")
        return os.path.join(base, "hydra-contour", "secrets", "mesh.key")
    return "/etc/hydra-mesh/mesh.key"

def openssl_bin():
    for p in (os.environ.get("HYDRA_OPENSSL"), shutil.which("openssl"), "/usr/bin/openssl",
              "/data/data/com.termux/files/usr/bin/openssl", r"C:\Program Files\Git\usr\bin\openssl.exe"):
        if p and os.path.exists(p):
            return p
    raise RuntimeError("openssl not found")

class Mesh:
    def __init__(self, root=None, create=True, key_file=None):
        self.root = os.path.abspath(root or default_root())
        self.inbox = os.path.join(self.root, "inbox")
        self.outbox = os.path.join(self.root, "outbox")
        self.keyfile = os.path.abspath(os.path.expanduser(key_file or default_key_file()))
        self.nodesfile = os.path.join(self.root, "nodes.json")
        self.vaultfile = os.path.join(self.root, "vault.enc")
        old_key = os.path.join(self.root, "mesh.key")
        if create:
            for d in (self.root, self.inbox, self.outbox, os.path.dirname(self.keyfile)):
                os.makedirs(d, exist_ok=True)
            if not os.path.exists(self.keyfile):
                if os.path.exists(old_key):
                    shutil.copyfile(old_key, self.keyfile)
                else:
                    self._write_atomic(self.keyfile, secrets.token_hex(32) + "\n")
                try: os.chmod(self.keyfile, 0o600)
                except Exception: pass
            if not os.path.exists(self.nodesfile):
                self._write_atomic(self.nodesfile, json.dumps({"updated": self.now(), "nodes": DEFAULT_NODES}, ensure_ascii=False, indent=2))
        if not os.path.exists(self.keyfile) and os.path.exists(old_key):
            self.keyfile = old_key
        self.keyhex = ""
        if os.path.exists(self.keyfile):
            self.keyhex = open(self.keyfile, "r", encoding="utf-8").read().strip()
        self.key = bytes.fromhex(self.keyhex) if self.keyhex else b""

    @staticmethod
    def now():
        return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")

    def _write_atomic(self, path, text):
        tmp = path + ".tmp-" + secrets.token_hex(4)
        with open(tmp, "w", encoding="utf-8", newline="\n") as f:
            f.write(text)
        os.replace(tmp, path)

    def sign(self, data):
        return hmac.new(self.key, data.encode("utf-8"), hashlib.sha256).hexdigest()

    def verify(self, data, sig):
        return hmac.compare_digest(self.sign(data), sig or "")

    def enc(self, plaintext):
        r = subprocess.run([openssl_bin(), "enc", "-aes-256-cbc", "-pbkdf2", "-salt", "-base64", "-A",
                            "-pass", "file:" + self.keyfile], input=plaintext.encode("utf-8"),
                           stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=30)
        if r.returncode != 0:
            raise RuntimeError("openssl enc failed: " + r.stderr.decode("utf-8", "replace")[:200])
        return r.stdout.decode("ascii").strip()

    def dec(self, ciphertext):
        r = subprocess.run([openssl_bin(), "enc", "-d", "-aes-256-cbc", "-pbkdf2", "-base64", "-A",
                            "-pass", "file:" + self.keyfile], input=ciphertext.encode("ascii"),
                           stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=30)
        if r.returncode != 0:
            raise RuntimeError("openssl dec failed")
        return r.stdout.decode("utf-8")

    def token(self):
        return hmac.new(self.key, b"hydra-api-token", hashlib.sha256).hexdigest()

    def nodes(self):
        try:
            return json.load(open(self.nodesfile, "r", encoding="utf-8")).get("nodes", {})
        except Exception:
            return DEFAULT_NODES

    def heartbeat(self, head, extra=None):
        data = {"head": head, "time": self.now(), "hostname": socket.gethostname(),
                "platform": platform.platform(), "pid": os.getpid()}
        if extra: data.update(extra)
        self._write_atomic(os.path.join(self.outbox, "heartbeat-%s.json" % head), json.dumps(data, ensure_ascii=False, indent=2))

    def read_heartbeats(self):
        out = {}
        for fn in os.listdir(self.outbox):
            if fn.startswith("heartbeat-") and fn.endswith(".json"):
                try:
                    d = json.load(open(os.path.join(self.outbox, fn), "r", encoding="utf-8"))
                    out[d.get("head", fn[10:-5])] = d
                except Exception:
                    pass
        return out

    def submit(self, target, action, payload, wait=30):
        jid = datetime.now().strftime("%Y%m%d-%H%M%S-") + secrets.token_hex(4)
        created = self.now()
        exp = int(time.time()) + 300
        penc = self.enc(json.dumps(payload, ensure_ascii=False))
        body = "%s|%s|%s|%s|%s|%d" % (jid, target, action, penc, created, exp)
        job = {"id": jid, "target": target, "action": action, "payload_enc": penc,
               "created": created, "exp": exp, "sig": self.sign(body), "from": socket.gethostname()}
        self._write_atomic(os.path.join(self.inbox, jid + ".job"), json.dumps(job, ensure_ascii=False, indent=2))
        if wait and wait > 0:
            return self.wait_result(jid, wait)
        return {"id": jid, "status": "pending"}

    def wait_result(self, jid, wait=30):
        deadline = time.time() + wait
        rpath = os.path.join(self.outbox, jid + ".result")
        while time.time() < deadline:
            if os.path.exists(rpath):
                try:
                    r = json.load(open(rpath, "r", encoding="utf-8"))
                    body = "%s|%s|%s|%s|%s" % (r.get("id"), r.get("target"), r.get("action"), r.get("result_enc"), r.get("finished"))
                    if not self.verify(body, r.get("sig")):
                        return {"id": jid, "status": "error", "error": "bad signature"}
                    res = json.loads(self.dec(r["result_enc"]))
                    return {"id": jid, "target": r.get("target"), "action": r.get("action"),
                            "finished": r.get("finished"), "status": "done", "result": res}
                except Exception as e:
                    return {"id": jid, "status": "error", "error": str(e)}
            time.sleep(0.4)
        return {"id": jid, "status": "timeout"}

    def _run(self, cmd, timeout=30, shell=None):
        try:
            if shell is None:
                shell = (os.name == "nt")
            p = subprocess.run(cmd, shell=shell, stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=timeout)
            out = p.stdout.decode("utf-8", "replace")
            err = p.stderr.decode("utf-8", "replace")
            return {"returncode": p.returncode, "stdout": out[-20000:], "stderr": err[-8000:]}
        except subprocess.TimeoutExpired:
            return {"returncode": -1, "stdout": "", "stderr": "timeout after %ss" % timeout}
        except Exception as e:
            return {"returncode": -1, "stdout": "", "stderr": str(e)}

    def _guard_summary(self):
        paths = []
        if os.name == "nt":
            paths = [os.path.join(os.environ.get("LOCALAPPDATA", ""), "hydra-contour", "logs", "desktop-guard.log")]
        else:
            home = os.path.expanduser("~")
            paths = ["/var/log/hydra-guard.log", os.path.join(home, "hydra-guard.log")]
        out = {}
        for p in paths:
            if os.path.exists(p):
                try:
                    lines = open(p, "r", encoding="utf-8", errors="replace").read().splitlines()
                    out[p] = lines[-3:]
                except Exception:
                    pass
        return out

    def execute_action(self, head, action, payload):
        act = (action or "").lower()
        if act in ("ping", "hello"):
            return {"pong": True, "head": head, "time": self.now()}
        if act == "status":
            res = {"head": head, "hostname": socket.gethostname(), "platform": platform.platform(),
                   "time": self.now(), "python": sys.version.split()[0], "guard": self._guard_summary()}
            if os.name == "nt":
                r = self._run(["powershell.exe", "-NoProfile", "-NonInteractive", "-Command",
                               "$p=Get-ItemProperty 'HKCU:\\Software\\Microsoft\\Windows\\CurrentVersion\\Internet Settings'; "
                               "\"proxyEnable=$($p.ProxyEnable);proxyServer=$($p.ProxyServer)\"; "
                               "(Get-Process HydraContour,xray,syncthing -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Name | Sort-Object -Unique) -join ','"], 15, shell=False)
                res["local"] = r
                t = self._run(["curl.exe", "-sS", "-m", "8", "-x", "http://127.0.0.1:20809", "https://1.1.1.1/cdn-cgi/trace"], 12, shell=False)
                res["contour_trace"] = [l for l in t.get("stdout", "").splitlines() if l.startswith(("ip=", "loc=", "colo="))]
            else:
                r = self._run(["bash", "-lc", "systemctl is-active xray xray-extra xray-grp amneziawg-go@awg0 tailscaled ssh syncthing 2>/dev/null | tr '\\n' ' '; echo; df -h / | tail -1; pgrep -af 'syncthing serve|syncthing --' | head -2"], 15)
                res["local"] = r
                s = self._run(["bash", "-lc", "curl -sS -m 8 https://1.1.1.1/cdn-cgi/trace 2>/dev/null | grep -E '^(ip|loc|colo)='"], 12)
                res["contour_trace"] = s.get("stdout", "").strip().splitlines()
            return res
        if act == "exec":
            cmd = payload.get("cmd") or payload.get("command") or ""
            if not cmd:
                return {"error": "empty cmd"}
            timeout = int(payload.get("timeout", 30))
            timeout = max(1, min(timeout, 120))
            if os.name == "nt":
                return self._run(["powershell.exe", "-NoProfile", "-NonInteractive", "-Command", cmd], timeout, shell=False)
            return self._run(["bash", "-lc", cmd], timeout)
        if act == "guard":
            if os.name == "nt":
                script = os.path.join(os.environ.get("LOCALAPPDATA", ""), "hydra-contour", "bin", "desktop-guard.ps1")
                return self._run(["powershell.exe", "-NoProfile", "-WindowStyle", "Hidden", "-ExecutionPolicy", "Bypass", "-File", script], 90, shell=False)
            home = os.path.expanduser("~")
            for cand in ("/opt/hydra-guard/hydra-guard.sh", os.path.join(home, "bin", "hydra-guard-phone.sh")):
                if os.path.exists(cand):
                    return self._run(["bash", cand], 90)
            return {"error": "guard script not found"}
        if act in ("ocr", "see"):
            if os.name != "nt":
                return {"error": "ocr action implemented on Windows desktop head"}
            script = os.path.join(os.path.expanduser("~"), ".local", "bin", "hydra-see.ps1")
            args = ["powershell.exe", "-NoProfile", "-WindowStyle", "Hidden", "-ExecutionPolicy", "Bypass", "-File", script]
            if payload.get("find"):
                args += ["-Find", payload["find"]]
                if payload.get("click"): args += ["-Click"]
            return self._run(args, 40, shell=False)
        if act == "say":
            if os.name != "nt":
                return {"error": "say action implemented on Windows desktop head"}
            script = os.path.join(os.path.expanduser("~"), ".local", "bin", "hydra-say.ps1")
            return self._run(["powershell.exe", "-NoProfile", "-WindowStyle", "Hidden", "-ExecutionPolicy", "Bypass", "-File", script, str(payload.get("text", ""))], 20, shell=False)
        if act == "vault":
            op = payload.get("op", "list")
            if op == "list": return {"keys": self.vault_list()}
            if op == "get": return {"key": payload.get("key"), "value": self.vault_get(payload.get("key", ""))}
            if op == "set":
                self.vault_set(payload.get("key", ""), payload.get("value", ""))
                return {"ok": True}
            return {"error": "unknown vault op"}
        return {"error": "unknown action: " + act}

    def agent_once(self, head, timeout=60):
        self.heartbeat(head)
        jobs = sorted(f for f in os.listdir(self.inbox) if f.endswith(".job"))
        processed = 0
        for fn in jobs:
            path = os.path.join(self.inbox, fn)
            try:
                job = json.load(open(path, "r", encoding="utf-8"))
                jid = job.get("id", "")
                if not re.match(r"^[0-9]{8}-[0-9]{6}-[0-9a-f]{8}$", str(jid)):
                    try: os.remove(path)
                    except Exception: pass
                    continue
            except Exception:
                continue
            target = job.get("target", "")
            if target not in (head, "*", "all"):
                continue
            body = "%s|%s|%s|%s|%s" % (job.get("id"), job.get("target"), job.get("action"), job.get("payload_enc"), job.get("created"))
            if job.get("exp") is not None:
                try:
                    if int(job["exp"]) < time.time():
                        try: os.remove(path)
                        except Exception: pass
                        continue
                except Exception:
                    continue
                body = body + "|" + str(job.get("exp"))
            if not self.verify(body, job.get("sig")):
                # signed by another mesh key: leave for owner if target wildcard, else drop
                if target == head:
                    try: os.remove(path)
                    except Exception: pass
                continue
            try:
                payload = json.loads(self.dec(job.get("payload_enc", "")))
            except Exception:
                payload = {}
            try:
                result = self.execute_action(head, job.get("action", ""), payload)
            except Exception as e:
                result = {"error": str(e)}
            finished = self.now()
            renc = self.enc(json.dumps(result, ensure_ascii=False))
            rbody = "%s|%s|%s|%s|%s" % (job.get("id"), job.get("target"), job.get("action"), renc, finished)
            res = {"id": job.get("id"), "target": head, "action": job.get("action"),
                   "result_enc": renc, "finished": finished, "sig": self.sign(rbody)}
            self._write_atomic(os.path.join(self.outbox, str(job.get("id")) + ".result"), json.dumps(res, ensure_ascii=False))
            try: os.remove(path)
            except Exception: pass
            processed += 1
        return processed

    # Vault (encrypted with AES-256-CBC + HMAC-SHA256 encrypt-then-MAC)
    def _vault_load(self):
        if not os.path.exists(self.vaultfile):
            return {}
        try:
            raw = open(self.vaultfile, "r", encoding="utf-8").read().strip()
            obj = json.loads(raw)
            if isinstance(obj, dict) and obj.get("v") == 2 and "ct" in obj and "mac" in obj:
                expect = hmac.new(self.key, str(obj["ct"]).encode("utf-8"), hashlib.sha256).hexdigest()
                if not hmac.compare_digest(expect, str(obj["mac"])):
                    return {}
                return json.loads(self.dec(obj["ct"]))
            return json.loads(self.dec(raw))
        except Exception:
            return {}
    def _vault_save(self, data):
        ct = self.enc(json.dumps(data, ensure_ascii=False))
        mac = hmac.new(self.key, ct.encode("utf-8"), hashlib.sha256).hexdigest()
        self._write_atomic(self.vaultfile, json.dumps({"v": 2, "ct": ct, "mac": mac}))
    def vault_set(self, key, value):
        d = self._vault_load(); d[key] = value; self._vault_save(d)
    def vault_get(self, key):
        return self._vault_load().get(key)
    def vault_list(self):
        return sorted(self._vault_load().keys())
    def vault_import_opencode(self, path):
        d = self._vault_load()
        try:
            oc = json.load(open(path, "r", encoding="utf-8"))
        except Exception as e:
            return {"error": str(e)}
        n = 0
        for name, prov in (oc.get("provider") or {}).items():
            opts = prov.get("options") or {}
            for fld in ("apiKey", "api_key", "token"):
                if opts.get(fld):
                    d["opencode.%s.%s" % (name, fld)] = str(opts[fld]); n += 1
        self._vault_save(d)
        return {"imported": n, "vault_keys": len(d)}

def print_json(obj):
    print(json.dumps(obj, ensure_ascii=False, indent=2))

# ---------------- HTTP API ----------------
def make_handler(mesh):
    expected = mesh.token()
    class H(BaseHTTPRequestHandler):
        def log_message(self, fmt, *args):
            sys.stderr.write("[api] " + (fmt % args) + "\n")
        def _auth(self):
            h = self.headers.get("Authorization", "")
            tok = h[7:].strip() if h.lower().startswith("bearer ") else self.headers.get("X-Hydra-Key", "")
            try:
                return hmac.compare_digest(tok.encode("utf-8"), expected.encode("utf-8"))
            except Exception:
                return False
        def _json(self, code, obj):
            b = json.dumps(obj, ensure_ascii=False).encode("utf-8")
            self.send_response(code)
            self.send_header("Content-Type", "application/json; charset=utf-8")
            self.send_header("Content-Length", str(len(b)))
            self.end_headers()
            self.wfile.write(b)
        def do_GET(self):
            u = urllib.parse.urlparse(self.path)
            # Public minimal liveness + dashboard (NO secrets / tokens / IPs).
            if u.path in ("/healthz", "/health"):
                return self._json(200, {"ok": True, "service": "hydra-mesh", "time": mesh.now()})
            if u.path in ("/", "/status", "/status.json"):
                hb = mesh.read_heartbeats(); nodes = mesh.nodes()
                now = datetime.now(timezone.utc)
                active = 0; total = 0
                for k, v in nodes.items():
                    if k == "be3600-router": continue
                    total += 1
                    h = hb.get(k); age = None
                    if h and h.get("time"):
                        try:
                            t = datetime.strptime(h["time"], "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=timezone.utc)
                            age = int((now - t).total_seconds())
                        except Exception: pass
                    if age is not None and age < 300: active += 1
                if u.path == "/status.json":
                    return self._json(200, {"ok": True, "service": "hydra-mesh", "time": mesh.now(), "active_heads": active, "total_heads": total})
                html = """<!doctype html><html><head><meta charset=utf-8><meta http-equiv=refresh content=30>
<title>Hydra Mesh Status</title><style>body{background:#0f1115;color:#e6e6e6;font-family:Segoe UI,Arial;padding:24px}
.big{font-size:42px;font-weight:700;color:%s;margin:14px 0}a{color:#7aa2f7}h1{font-size:22px}</style></head>
<body><h1>Hydra Mesh</h1><div class=big>%s</div><p>Active heads: %d / %d</p><p>Updated: %s UTC · auto-refresh 30 s</p>
<p>Detailed status requires Bearer token via API.</p></body></html>""" % ("#38d39f" if active == total and total > 0 else "#ffb454",
                                "ONLINE" if active > 0 else "OFFLINE", active, total, mesh.now())
                b = html.encode("utf-8")
                self.send_response(200); self.send_header("Content-Type", "text/html; charset=utf-8")
                self.send_header("Content-Length", str(len(b))); self.end_headers(); self.wfile.write(b); return
            if not self._auth(): return self._json(401, {"error": "unauthorized"})
            if u.path in ("/v1/status", "/health"):
                hb = mesh.read_heartbeats()
                nodes = mesh.nodes()
                return self._json(200, {"ok": True, "time": mesh.now(), "head": "hydra-vps",
                                        "nodes": {k: {"registry": v, "heartbeat": hb.get(k)} for k, v in nodes.items()}})
            if u.path == "/v1/nodes":
                hb = mesh.read_heartbeats(); nodes = mesh.nodes()
                return self._json(200, {"nodes": [{"name": k, "role": v.get("role"), "transports": v.get("transports"),
                                                   "capabilities": v.get("capabilities"), "heartbeat": hb.get(k)} for k, v in nodes.items()]})
            if u.path.startswith("/v1/job/"):
                jid = u.path.rsplit("/", 1)[-1]
                rpath = os.path.join(mesh.outbox, jid + ".result")
                if not os.path.exists(rpath):
                    return self._json(200, {"id": jid, "status": "pending"})
                return self._json(200, mesh.wait_result(jid, 1))
            return self._json(404, {"error": "not found"})
        def do_POST(self):
            if not self._auth(): return self._json(401, {"error": "unauthorized"})
            if urllib.parse.urlparse(self.path).path != "/v1/send":
                return self._json(404, {"error": "not found"})
            try:
                n = int(self.headers.get("Content-Length", "0"))
                if n < 0 or n > 65536:
                    return self._json(413, {"error": "body too large"})
                req = json.loads(self.rfile.read(n).decode("utf-8"))
            except Exception as e:
                return self._json(400, {"error": "bad json: " + str(e)})
            target = req.get("target"); action = req.get("action", "ping"); payload = req.get("payload") or {}
            if not target: return self._json(400, {"error": "target required"})
            try:
                wait = max(0, min(int(req.get("wait", 30)), 120))
            except Exception:
                wait = 30
            if target == "hydra-vps":
                try:
                    res = mesh.execute_action("hydra-vps", action, payload)
                    return self._json(200, {"id": "local", "target": "hydra-vps", "action": action, "status": "done", "result": res})
                except Exception as e:
                    return self._json(500, {"error": str(e)})
            res = mesh.submit(target, action, payload, wait=wait)
            return self._json(200, res)
    return H

def cmd_serve(args):
    mesh = Mesh(args.root)
    srv = ThreadingHTTPServer((args.host, args.port), make_handler(mesh))
    if args.cert and args.key:
        ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        try:
            ctx.minimum_version = ssl.TLSVersion.TLSv1_2
        except Exception:
            pass
        ctx.load_cert_chain(args.cert, args.key)
        srv.socket = ctx.wrap_socket(srv.socket, server_side=True)
    print("Hydra Mesh API listening on %s:%s tls=%s" % (args.host, args.port, bool(args.cert)), flush=True)
    srv.serve_forever()

def main():
    ap = argparse.ArgumentParser(prog="hydra_mesh")
    ap.add_argument("--root", default=None)
    sub = ap.add_subparsers(dest="cmd", required=True)
    sub.add_parser("init")
    sub.add_parser("token")
    sub.add_parser("nodes")
    p = sub.add_parser("send"); p.add_argument("target"); p.add_argument("action", nargs="?", default="ping")
    p.add_argument("--cmd", dest="command", default=""); p.add_argument("--payload-json", default=""); p.add_argument("--wait", type=int, default=75)
    p = sub.add_parser("agent"); p.add_argument("--head", required=True); p.add_argument("--once", action="store_true"); p.add_argument("--interval", type=int, default=15)
    p = sub.add_parser("serve"); p.add_argument("--host", default="127.0.0.1"); p.add_argument("--port", type=int, default=18555)
    p.add_argument("--cert", default=""); p.add_argument("--key", default="")
    p = sub.add_parser("vault-list"); p = sub.add_parser("vault-get"); p.add_argument("key")
    p = sub.add_parser("vault-set"); p.add_argument("key"); p.add_argument("value")
    p = sub.add_parser("vault-import-opencode"); p.add_argument("--path", default="")
    p = sub.add_parser("models")
    args = ap.parse_args()
    if args.cmd == "token":
        print(Mesh(args.root).token()); return
    if args.cmd == "serve":
        return cmd_serve(args)
    mesh = Mesh(args.root)
    if args.cmd == "init":
        mesh.heartbeat("init"); print_json({"root": mesh.root, "key": os.path.exists(mesh.keyfile), "nodes": list(mesh.nodes().keys())}); return
    if args.cmd == "nodes":
        hb = mesh.read_heartbeats(); out = []
        for k, v in mesh.nodes().items():
            h = hb.get(k); age = None
            if h and h.get("time"):
                try:
                    from datetime import datetime as _dt
                    t = _dt.strptime(h["time"], "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=timezone.utc)
                    age = int((datetime.now(timezone.utc) - t).total_seconds())
                except Exception: pass
            out.append({"name": k, "role": v.get("role"), "online": age is not None and age < 180, "heartbeat_age_s": age,
                        "capabilities": v.get("capabilities"), "transports": v.get("transports"), "heartbeat": h})
        print_json({"time": mesh.now(), "head": "hydra-vps", "nodes": out}); return
    if args.cmd == "send":
        payload = json.loads(args.payload_json) if args.payload_json else {}
        c = getattr(args, "command", "")
        if c:
            if args.action == "exec": payload["cmd"] = c
            elif args.action == "say": payload["text"] = c
            elif args.action in ("ocr", "see"): payload["find"] = c
            else: payload["value"] = c
        res = mesh.submit(args.target, args.action, payload, wait=args.wait)
        print_json(res)
        sys.exit(0 if res.get("status") in ("done", "pending") and (res.get("result", {}).get("returncode") in (None, 0)) else 1)
    if args.cmd == "agent":
        while True:
            try: mesh.agent_once(args.head)
            except Exception as e: sys.stderr.write("[agent] error: %s\n" % e)
            if args.once: break
            time.sleep(args.interval)
        return
    if args.cmd == "vault-list":
        print_json({"keys": mesh.vault_list()}); return
    if args.cmd == "vault-get":
        print_json({"key": args.key, "value": mesh.vault_get(args.key)}); return
    if args.cmd == "vault-set":
        mesh.vault_set(args.key, args.value); print_json({"ok": True}); return
    if args.cmd == "vault-import-opencode":
        path = args.path or os.path.join(os.path.dirname(mesh.root), "opencode.json")
        print_json(mesh.vault_import_opencode(path)); return
    if args.cmd == "models":
        path = os.path.join(mesh.root, "models.json")
        print(open(path, "r", encoding="utf-8").read() if os.path.exists(path) else json.dumps({"models": []}, indent=2)); return

if __name__ == "__main__":
    main()
