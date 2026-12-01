#!/usr/bin/env python3
"""Install or run the project-scoped background bridge for Antigravity Desktop."""
import argparse
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import time
import uuid


def atomic(path, data):
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as tmp:
        try:
            tmp.write(data)
            tmp.flush()
            os.fsync(tmp.fileno())
            os.replace(tmp.name, path)
        finally:
            Path(tmp.name).unlink(missing_ok=True)


def save(path, value):
    atomic(path, (json.dumps(value, ensure_ascii=False, indent=2) + "\n").encode())


def install(project):
    config = Path.home() / ".gemini/config"
    project_file = config / "projects" / (project + ".json")
    selected = json.loads(project_file.read_bytes())
    name = "concertino-" + project
    if selected.get("id") != project or selected.get("sidecar", {}).get("sidecarId") not in (None, name):
        raise ValueError("Choose an existing desktop project without another sidecar.")
    folder = config / "sidecars" / name
    folder.mkdir(mode=0o700, parents=True, exist_ok=True)
    code = Path(__file__).read_bytes()
    revision = hashlib.sha256(code).hexdigest()
    manifest = {"display_name": "Concertino", "description": "Receive explicit Codex turns for this project.",
                "command": "/usr/bin/python3", "args": ["bridge.py", "serve", project], "restart_policy": "on-failure"}
    manifest_file = folder / "sidecar.json"
    if manifest_file.exists():
        existing = json.loads(manifest_file.read_bytes())
        if set(existing.pop("env", {})) - {"CONCERTINO_SIDECAR_REVISION"} or existing != manifest:
            raise ValueError("A different sidecar already uses this name.")
    manifest["env"] = {"CONCERTINO_SIDECAR_REVISION": revision}
    atomic(folder / "bridge.py", code)
    save(manifest_file, manifest)
    configure_project(config, name, project)
    # On initial discovery the app can create a sidecar-owned project and
    # reassign the preference. Bind the original project once it is registered.
    ready = config.parent / "antigravity/sidecar_data" / name / "data/concertino-turns/ready.json"
    for _ in range(30):
        configure_project(config, name, project)
        registration = json.loads(project_file.read_bytes())
        if registration.get("sidecar", {}).get("sidecarId") == name and ready.exists():
            observed = json.loads(ready.read_bytes())
            if observed.get("project") == project and observed.get("revision") == revision:
                print("Enabled", name)
                return
        time.sleep(0.5)
    raise SystemExit("Configuration saved. Start Antigravity Desktop and rerun this installer to verify the project.")


def configure_project(config, name, project):
    path = config / "config.json"
    with (config / ".concertino-sidecars.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        original = path.read_bytes() if path.exists() else b"{}"
        settings = json.loads(original)
        entry = settings.setdefault("sidecars", {}).setdefault(name, {})
        if entry.get("projectId", project) != project:
            current = str(uuid.UUID(entry["projectId"]))
            generated = json.loads((config / "projects" / (current + ".json")).read_bytes())
            if generated.get("sidecar", {}).get("sidecarId") != name:
                raise ValueError("Sidecar already belongs to another project.")
        if entry.get("enabled") is not True or entry.get("projectId") != project:
            entry.update(enabled=True, projectId=project)
            if path.exists() and path.read_bytes() != original:
                raise RuntimeError("Antigravity settings changed; retry installation.")
            save(path, settings)


def serve(project):
    data = Path(os.environ["ANTIGRAVITY_EXECUTABLE_DATA_DIR"])
    queue = data / "concertino-turns"
    queue.mkdir(mode=0o700, exist_ok=True)
    api = shutil.which("agentapi")
    if not api:
        raise RuntimeError("Antigravity Desktop did not supply agentapi.")
    with (queue / "worker.lock").open("a") as worker:
        fcntl.flock(worker, fcntl.LOCK_EX | fcntl.LOCK_NB)
        save(queue / "ready.json", {"project": project, "revision": os.environ.get("CONCERTINO_SIDECAR_REVISION"), "pid": os.getpid(), "modelSelection": True})
        for claimed in queue.glob("*.claimed"):
            receipt = claimed.with_suffix(".result")
            if receipt.exists():
                continue
            try:
                response = json.loads(claimed.with_suffix(".output").read_bytes())["response"]
                if not (response.get("newConversation") or response.get("sendMessage")):
                    raise ValueError("Missing acknowledgement")
                save(receipt, {"exitCode": 0})
            except (OSError, ValueError, KeyError):
                save(receipt, {"error": "Desktop stopped while delivering the turn. Delivery is uncertain. Inspect " + str(claimed) + " before sending again."})
        while True:
            for ticket in sorted(queue.glob("*.request")):
                key = ticket.stem
                if not re.fullmatch(r"[a-f0-9-]{36}_[a-f0-9-]{36}", key):
                    continue
                claimed = ticket.with_suffix(".claimed")
                if claimed.exists() or ticket.with_suffix(".result").exists():
                    continue
                # A crash after dispatch cannot safely be retried. Keep the claim and
                # the original command output for recovery under the same request ID.
                ticket.rename(claimed)
                try:
                    item = json.loads(claimed.read_bytes())
                    if item["project"] != project:
                        raise ValueError("Project mismatch.")
                    target = item.get("target")
                    model = item.get("model")
                    if target:
                        if model:
                            raise ValueError("Desktop send-message cannot switch models.")
                        args = ["send-message", str(uuid.UUID(target)), item["prompt"]]
                    else:
                        args = ["new-conversation"]
                        if model:
                            # The desktop client can silently fall back when an ID is unknown.
                            # Validate the public variant against the signed-in model catalog first.
                            agy = shutil.which("agy") or str(Path.home() / ".local/bin/agy")
                            listing = subprocess.run([agy, "models"], stdin=subprocess.DEVNULL, capture_output=True,
                                                     text=True, timeout=30, check=True)
                            catalog = dict(line.split("\t", 1) for line in listing.stdout.splitlines() if "\t" in line)
                            if model not in catalog:
                                raise ValueError("Model variant unavailable: " + model + ". Available: " + ", ".join(catalog))
                            args.append("--model=" + model)
                        args.extend(["--", item["prompt"]])
                    with ticket.with_suffix(".output").open("xb") as output:
                        result = subprocess.run([api, *args], stdin=subprocess.DEVNULL,
                                                stdout=output, stderr=subprocess.STDOUT, check=False)
                    save(ticket.with_suffix(".result"), {"exitCode": result.returncode})
                    claimed.unlink()
                except Exception as exc:
                    save(ticket.with_suffix(".result"), {"error": str(exc)})
            time.sleep(1)


if __name__ == "__main__":
    os.umask(0o077)
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=("install", "serve"))
    parser.add_argument("project", type=lambda x: str(uuid.UUID(x)))
    args = parser.parse_args()
    (install if args.action == "install" else serve)(args.project)
