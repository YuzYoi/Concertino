#!/usr/bin/python3
"""Install the Chrome reader, or print its most recent successful reading."""
import argparse
from datetime import datetime
import json
import math
import os
from pathlib import Path
import shutil
import struct
import sys
import tempfile


ORIGIN = "chrome-extension://nipklhlbmiapichgcemdilkmbjjhcefd/"
HOST = "org.concertino.gemini_usage"
SUPPORT = Path.home() / "Library/Application Support"
APP_DIR = SUPPORT / "Concertino"
SNAPSHOT = APP_DIR / "gemini-app-usage.json"


def write_json(path, data):
    path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile("w", dir=path.parent, delete=False) as f:
        try:
            json.dump(data, f, ensure_ascii=False, indent=2, allow_nan=False)
            f.write("\n")
            f.close()
            os.replace(f.name, path)
        finally:
            Path(f.name).unlink(missing_ok=True)


def install():
    source = Path(__file__).resolve().parent
    target = APP_DIR / "GeminiUsage"
    extension = target / "extension"
    extension.mkdir(parents=True, exist_ok=True)
    for name in ("manifest.json", "worker.js", "usage-page.js", "read-usage.js", "reader.html", "background-read.js"):
        shutil.copy2(source / name, extension / name)
    script = target / "usage.py"
    shutil.copy2(source / "usage.py", script)
    script.chmod(0o700)
    manifest = SUPPORT / "Google/Chrome/NativeMessagingHosts" / (HOST + ".json")
    write_json(manifest, {
        "name": HOST, "description": "Save Gemini subscription usage for Concertino",
        "path": str(script), "type": "stdio", "allowed_origins": [ORIGIN],
    })
    print(extension)


def validate(data):
    if not isinstance(data, dict) or data.get("source") != "Gemini Apps":
        raise ValueError("Invalid source")
    observed = data["observedAt"]
    if not isinstance(observed, str) or not observed.endswith("Z"):
        raise ValueError("Invalid timestamp")
    datetime.fromisoformat(observed[:-1] + "+00:00")
    zone = data["timeZone"]
    if not isinstance(zone, str) or not zone or len(zone) > 100:
        raise ValueError("Invalid timezone")
    result = {"source": "Gemini Apps", "observedAt": observed, "timeZone": zone}
    for key in ("current", "weekly"):
        item = data[key]
        used = item["usedPercent"]
        reset = item["resetLabel"]
        if type(used) not in (int, float) or not math.isfinite(used) or not 0 <= used <= 100:
            raise ValueError("Invalid percentage")
        if not isinstance(reset, str) or not reset.strip() or len(reset) > 100:
            raise ValueError("Invalid reset label")
        result[key] = {"usedPercent": used, "remainingPercent": 100 - used, "resetLabel": reset}
    return result


def receive():
    ok = False
    try:
        stream = sys.stdin.buffer
        (size,) = struct.unpack("=I", stream.read(4))
        if not 0 < size <= 4096:
            raise ValueError("Invalid message size")
        raw = stream.read(size)
        if len(raw) != size:
            raise ValueError("Truncated message")
        write_json(SNAPSHOT, validate(json.loads(raw)))
        ok = True
    except (ValueError, TypeError, KeyError, OSError, struct.error):
        pass
    response = json.dumps({"ok": ok}).encode()
    sys.stdout.buffer.write(struct.pack("=I", len(response)) + response)
    sys.stdout.buffer.flush()


if __name__ == "__main__":
    if sys.argv[1:2] == [ORIGIN]:
        receive()
    else:
        parser = argparse.ArgumentParser(description=__doc__)
        parser.add_argument("command", choices=["install", "latest"])
        if parser.parse_args().command == "install":
            install()
        elif SNAPSHOT.is_file():
            print(SNAPSHOT.read_text(), end="")
        else:
            sys.exit("No Gemini usage reading yet. Click the Concertino extension in Chrome.")
