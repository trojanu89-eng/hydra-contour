#!/usr/bin/env python3
"""Hydra Evolve: self-check + knowledge/evolution report across mesh heads (no external attacks)."""
import json, os, sys, time
from datetime import datetime, timezone

def main():
    root = sys.argv[1] if len(sys.argv) > 1 else os.path.expanduser("~/.config/opencode/hydra-mesh")
    nodes = json.load(open(os.path.join(root, "nodes.json"), encoding="utf-8")).get("nodes", {})
    hb = {}
    outdir = os.path.join(root, "outbox")
    if os.path.isdir(outdir):
        for fn in os.listdir(outdir):
            if fn.startswith("heartbeat-") and fn.endswith(".json"):
                try:
                    d = json.load(open(os.path.join(outdir, fn), encoding="utf-8")); hb[d.get("head", fn[10:-5])] = d
                except Exception: pass
    models_file = os.path.join(root, "models.json")
    models = []
    if os.path.exists(models_file):
        try: models = json.load(open(models_file, encoding="utf-8")).get("heads", [])
        except Exception: pass
    vault_ok = os.path.exists(os.path.join(root, "vault.enc"))
    key_ok = os.path.exists(os.path.join(root, "mesh.key"))
    report = {"time": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
              "heads": {}, "model_heads": len(models), "vault_ok": vault_ok, "mesh_key_ok": key_ok, "recommendations": []}
    for name, cfg in nodes.items():
        h = hb.get(name)
        age = None
        if h and h.get("time"):
            try:
                t = datetime.strptime(h["time"], "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=timezone.utc)
                age = int((datetime.now(timezone.utc) - t).total_seconds())
            except Exception: pass
        report["heads"][name] = {"online": age is not None and age < 240, "age_s": age, "role": cfg.get("role")}
        if age is None: report["recommendations"].append("head %s has no heartbeat: bring it online or provision a backup" % name)
    if len(models) < 3: report["recommendations"].append("add more independent free/local model heads")
    if not vault_ok: report["recommendations"].append("vault.enc missing: import API keys with vault-import-opencode")
    if not key_ok: report["recommendations"].append("mesh.key missing: run init and sync over SSH/Syncthing")
    if not report["recommendations"]: report["recommendations"].append("all heads healthy; test failover monthly with one head offline")
    rp = os.path.join(root, "evolution-report.json")
    tmp = rp + ".tmp"
    json.dump(report, open(tmp, "w", encoding="utf-8"), ensure_ascii=False, indent=2)
    os.replace(tmp, rp)
    kp = os.path.join(root, "knowledge.md")
    with open(kp, "a", encoding="utf-8") as f:
        online = [k for k, v in report["heads"].items() if v["online"]]
        f.write("- %s: online=%s; models=%d; vault=%s; rec=%s\n" % (report["time"], ",".join(online) or "none", len(models), vault_ok, "; ".join(report["recommendations"])))
    print(json.dumps(report, ensure_ascii=False, indent=2))

if __name__ == "__main__":
    main()
