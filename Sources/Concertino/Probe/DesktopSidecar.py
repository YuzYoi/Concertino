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
from urllib.parse import unquote, urlsplit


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


def worker_ready(queue, project, revision):
    try:
        with (queue / "worker.lock").open("r") as lock:
            try:
                fcntl.flock(lock, fcntl.LOCK_SH | fcntl.LOCK_NB)
            except BlockingIOError:
                ready = json.loads((queue / "ready.json").read_bytes())
                if not isinstance(ready, dict):
                    return False
                pid = ready.get("pid")
                if not isinstance(pid, int) or pid <= 0 or str(pid) != lock.read().strip():
                    return False
                os.kill(pid, 0)
                return ready.get("project") == project and ready.get("revision") == revision
    except (OSError, ValueError):
        pass
    return False


def project_folders(selected):
    for resource in project_resources(selected):
        uri = resource.get("folderUri") or (resource.get("gitFolder") or {}).get("folderUri")
        if not isinstance(uri, str) or not uri:
            continue
        parts = urlsplit(uri)
        if parts.scheme == "file" and parts.netloc in ("", "localhost"):
            yield Path(unquote(parts.path)).resolve()
        elif Path(uri).is_absolute():
            yield Path(uri).resolve()


def project_resources(project):
    resources = (project.get("projectResources") or {}).get("resources") or []
    return (resource for resource in resources if isinstance(resource, dict))


def restore_project(project_file, project, folder_path):
    folder = Path(folder_path).resolve(strict=True)
    if not folder.is_dir():
        raise ValueError("The project folder is no longer available.")
    name = "concertino-" + project
    copy = None
    for file in project_file.parent.glob("*.json"):
        record = json.loads(file.read_bytes())
        same_owner = (record.get("sidecar") or {}).get("sidecarId") == name
        if not same_owner and folder not in project_folders(record):
            continue
        if (copy is not None or not same_owner or file == project_file
                or file.stem != record.get("id") or set(project_folders(record)) != {folder}):
            raise ValueError("The Antigravity project has changed.")
        copy = record
    if copy is None:
        raise ValueError("The Antigravity project has changed.")

    # Restore only the selected folder, retaining the project ID used by desktop conversations.
    # The automation copy may carry its own tools, permissions and additional resource types.
    resource = {"folderUri": folder.as_uri()}
    for item in project_resources(copy):
        git = item.get("gitFolder")
        if git and folder in project_folders({"projectResources": {"resources": [item]}}):
            resource = {"gitFolder": {"folderUri": folder.as_uri()}}
            if git.get("defaultBranch"):
                resource["gitFolder"]["defaultBranch"] = git["defaultBranch"]
            break
    restored = {"id": project, "name": folder.name, "projectResources": {"resources": [resource]}}
    # Publish a complete file without replacing a registration created concurrently by Desktop.
    with tempfile.NamedTemporaryFile(dir=project_file.parent) as tmp:
        tmp.write(json.dumps(restored, ensure_ascii=False).encode())
        tmp.flush()
        os.fsync(tmp.fileno())
        os.link(tmp.name, project_file)


def install(project, folder_path=None, restore=False):
    config = Path.home() / ".gemini/config"
    project_file = config / "projects" / (project + ".json")
    if restore and not project_file.exists():
        if not folder_path:
            raise ValueError("The project folder is required for recovery.")
        restore_project(project_file, project, folder_path)
    selected = json.loads(project_file.read_bytes())
    name = "concertino-" + project
    if selected.get("id") != project or (selected.get("sidecar") or {}).get("sidecarId") not in (None, name):
        raise ValueError("Choose an existing desktop project without another sidecar.")
    if folder_path is not None and Path(folder_path).resolve() not in project_folders(selected):
        raise ValueError("The Antigravity project folder changed. Reopen the project and retry.")
    folder = config / "sidecars" / name
    folder.mkdir(mode=0o700, parents=True, exist_ok=True)
    code = Path(__file__).read_bytes()
    revision = hashlib.sha256(code).hexdigest()
    manifest = {"display_name": "Concertino", "description": "Receive explicit Codex turns for this project.",
                "command": "/usr/bin/python3", "args": ["bridge.py", "serve", project], "restart_policy": "on-failure"}
    manifest_file = folder / "sidecar.json"
    original_manifest = json.loads(manifest_file.read_bytes()) if manifest_file.exists() else None
    if original_manifest is not None:
        existing = dict(original_manifest)
        if set(existing.pop("env", None) or {}) - {"CONCERTINO_SIDECAR_REVISION"} or existing != manifest:
            raise ValueError("A different sidecar already uses this name.")
    manifest["env"] = {"CONCERTINO_SIDECAR_REVISION": revision}
    bridge = folder / "bridge.py"
    if not bridge.exists() or bridge.read_bytes() != code:
        atomic(bridge, code)
    if manifest != original_manifest:
        save(manifest_file, manifest)
    configure_project(config, name, project)
    # On initial discovery the app can create a sidecar-owned project and
    # reassign the preference. Bind the original project once it is registered.
    queue = config.parent / "antigravity/sidecar_data" / name / "data/concertino-turns"
    for _ in range(50):
        configure_project(config, name, project)
        registration = json.loads(project_file.read_bytes())
        if registration.get("sidecar", {}).get("sidecarId") == name and worker_ready(queue, project, revision):
            print("Enabled", name)
            return
        time.sleep(0.15)
    print("Configuration saved. Waiting for Antigravity Desktop.")
    raise SystemExit(2)


def configure_project(config, name, project):
    path = config / "config.json"
    with (config / ".concertino-sidecars.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        for attempt in range(4):
            original = path.read_bytes() if path.exists() else b"{}"
            settings = json.loads(original)
            if settings.get("sidecars") is None:
                settings["sidecars"] = {}
            sidecars = settings["sidecars"]
            if sidecars.get(name) is None:
                sidecars[name] = {}
            entry = sidecars[name]
            if entry.get("projectId") not in (None, project):
                current = str(uuid.UUID(entry["projectId"]))
                generated = json.loads((config / "projects" / (current + ".json")).read_bytes())
                if (generated.get("sidecar") or {}).get("sidecarId") != name:
                    raise ValueError("Sidecar already belongs to another project.")
            if entry.get("enabled") is not True or entry.get("projectId") != project:
                entry.update(enabled=True, projectId=project)
                if path.exists() and path.read_bytes() != original:
                    if attempt < 3:
                        time.sleep(0.05)
                        continue
                    raise RuntimeError("Antigravity settings changed; retry installation.")
                save(path, settings)
            return


def acknowledgement(output, item):
    try:
        envelope = json.loads(output.read_bytes())
        response = envelope["response"]
        target = item.get("target")
        if target:
            sent = response["sendMessage"]
            if uuid.UUID(sent["recipientId"]) != uuid.UUID(target) or sent["content"] not in (item["prompt"], "-- " + item["prompt"]):
                return None
        else:
            created = response["newConversation"]
            uuid.UUID(created["conversationId"])
            if created["prompt"] != item["prompt"]:
                return None
        return envelope
    except (OSError, ValueError, TypeError, KeyError, AttributeError):
        return None


def dispatch(api, args, item, output, finishing, acknowledgement_timeout):
    with output.open("xb") as stream:
        try:
            sender = subprocess.Popen([api, *args], stdin=subprocess.DEVNULL, stdout=stream, stderr=subprocess.STDOUT)
        except OSError as error:
            output.unlink()
            return {"retryable": True, "error": "Could not start agentapi: " + str(error)}
    deadline = time.monotonic() + acknowledgement_timeout
    size = 0
    while True:
        try:
            exit_code = sender.wait(timeout=max(0, min(0.5, deadline - time.monotonic())))
        except subprocess.TimeoutExpired:
            written = output.stat().st_size
            if written != size:
                size = written
                delivered = acknowledgement(output, item)
                if delivered is not None:
                    # The command has acknowledged dispatch. The Swift worker independently
                    # checks the idle conversation and transcript before publishing the reply.
                    finishing.append(sender)
                    return {"exitCode": 0, "acknowledgement": delivered}
            if time.monotonic() >= deadline:
                # Stop the hung sender so unrelated tickets can advance. A timeout is
                # not evidence that Antigravity failed to receive this message.
                sender.terminate()
                try:
                    sender.wait(timeout=1)
                except subprocess.TimeoutExpired:
                    sender.kill()
                    finishing.append(sender)
                delivered = acknowledgement(output, item)
                if delivered is not None:
                    return {"exitCode": 0, "acknowledgement": delivered}
                return {"deliveryUncertain": True, "error":
                        "Desktop did not acknowledge this turn in time. Delivery is uncertain. Check the original conversation before sending again."}
        else:
            # A launched sender can close after delivery but before returning a
            # receipt. A validated receipt is stronger evidence than its exit code.
            delivered = acknowledgement(output, item)
            if delivered is not None:
                return {"exitCode": 0, "acknowledgement": delivered}
            return {"exitCode": exit_code, "deliveryUncertain": True, "error":
                    "Desktop stopped before acknowledging this turn. Delivery is uncertain. Check the original conversation before sending again."}


def finish_claim(claimed, result):
    # Publish the receipt before removing the queue marker. Clients must never
    # see both missing while the handoff is being finalized.
    save(claimed.with_suffix(".result"), result)
    if not result.get("deliveryUncertain"):
        claimed.unlink(missing_ok=True)


def recover_claims(queue):
    for claimed in queue.glob("*.claimed"):
        receipt = claimed.with_suffix(".result")
        output = claimed.with_suffix(".output")
        if receipt.exists():
            if not output.exists():
                try:
                    previous = json.loads(receipt.read_bytes())
                    if previous.get("exitCode") is None and not previous.get("deliveryUncertain"):
                        claimed.unlink(missing_ok=True)
                except (OSError, ValueError, AttributeError):
                    pass
            continue
        # The exclusive output file is created before agentapi can be launched.
        # An interrupted preflight is safe to repeat; a partial output is not.
        if not output.exists():
            finish_claim(claimed, {"retryable": True, "error": "Desktop stopped before dispatch. Retry this same request."})
            continue
        try:
            item = json.loads(claimed.read_bytes())
            delivered = acknowledgement(output, item)
        except (OSError, ValueError, TypeError):
            delivered = None
        if delivered is not None:
            finish_claim(claimed, {"exitCode": 0, "acknowledgement": delivered})
        else:
            finish_claim(claimed, {"deliveryUncertain": True, "error":
                                   "Desktop stopped while delivering the turn. Delivery is uncertain. Inspect " + str(claimed) + " before sending again."})


def supports_reply_model(api):
    try:
        info = subprocess.run([api, "--help"], stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                              stderr=subprocess.STDOUT, text=True, timeout=3, check=True)
        return any(line.lstrip().startswith("send-message ") and "--as-user" in line and "--model" in line
                   for line in info.stdout.splitlines())
    except (OSError, subprocess.SubprocessError, UnicodeError):
        return False


def serve(project, acknowledgement_timeout=30):
    data = Path(os.environ["ANTIGRAVITY_EXECUTABLE_DATA_DIR"])
    queue = data / "concertino-turns"
    queue.mkdir(mode=0o700, exist_ok=True)
    api = shutil.which("agentapi")
    if not api:
        raise RuntimeError("Antigravity Desktop did not supply agentapi.")
    with (queue / "worker.lock").open("a") as worker:
        fcntl.flock(worker, fcntl.LOCK_EX | fcntl.LOCK_NB)
        ready = queue / "ready.json"
        ready.unlink(missing_ok=True)
        worker.truncate(0)
        worker.write(str(os.getpid()))
        worker.flush()
        recover_claims(queue)
        reply_models = supports_reply_model(api)
        save(ready, {"project": project, "revision": os.environ.get("CONCERTINO_SIDECAR_REVISION"),
                     "pid": os.getpid(), "modelSelection": True, "replyModelSelection": reply_models})
        finishing = []
        while True:
            finishing = [sender for sender in finishing if sender.poll() is None]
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
                    if target and not model:
                        args = ["send-message", str(uuid.UUID(target)), item["prompt"]]
                    else:
                        if target and (not reply_models or str(uuid.UUID(target)) != key.split("_", 1)[0]):
                            raise ValueError("Only an original-session reply can change the model.")
                        args = ["send-message", "--as-user"] if target else ["new-conversation"]
                        if model:
                            # The desktop client can silently fall back when an ID is unknown.
                            # Validate the public variant against the signed-in model catalog first.
                            agy = shutil.which("agy") or str(Path.home() / ".local/bin/agy")
                            try:
                                listing = subprocess.run([agy, "models"], stdin=subprocess.DEVNULL, capture_output=True,
                                                         text=True, timeout=30, check=True)
                                catalog = dict(line.split("\t", 1) for line in listing.stdout.splitlines() if "\t" in line)
                                if not catalog:
                                    raise ValueError("Empty model catalog")
                            except (OSError, subprocess.SubprocessError, ValueError):
                                # Nothing has reached agentapi. Only an explicit retry may requeue this ID.
                                finish_claim(claimed, {"retryable": True, "error": "Model catalog unavailable. Retry this same request."})
                                continue
                            if model not in catalog:
                                raise ValueError("Model variant unavailable: " + model + ". Available: " + ", ".join(catalog))
                            args.append("--model=" + model)
                        args.extend([str(uuid.UUID(target)) if target else "--", item["prompt"]])
                    result = dispatch(api, args, item, ticket.with_suffix(".output"), finishing, acknowledgement_timeout)
                except Exception as exc:
                    if ticket.with_suffix(".output").exists():
                        result = {"deliveryUncertain": True, "error": "Delivery is uncertain. " + str(exc)}
                    else:
                        result = {"error": str(exc)}
                finish_claim(claimed, result)
            time.sleep(0.08)


if __name__ == "__main__":
    os.umask(0o077)
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=("install", "serve"))
    parser.add_argument("project", type=lambda x: str(uuid.UUID(x)))
    parser.add_argument("--folder")
    parser.add_argument("--restore-project", action="store_true")
    args = parser.parse_args()
    if args.action == "install":
        try:
            install(args.project, args.folder, args.restore_project)
        except (OSError, ValueError, RuntimeError) as exc:
            parser.exit(1, str(exc) + "\n")
    else:
        serve(args.project)
