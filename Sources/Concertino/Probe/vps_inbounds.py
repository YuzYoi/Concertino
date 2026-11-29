"""Report only configured ingress protocols and ports on the SSH host."""
import json
import re
import subprocess
import sys
from pathlib import Path

CONFIG_ROOTS = ("/etc/sing-box", "/usr/local/etc/sing-box", "/etc/xray", "/usr/local/etc/xray")


def inbounds(config):
    if not isinstance(config, dict) or not isinstance(config.get("inbounds", []), list):
        raise ValueError("Invalid inbound configuration")
    for row in config.get("inbounds", []):
        if not isinstance(row, dict):
            continue
        protocol = row.get("type") or row.get("protocol")
        port = row.get("listen_port", row.get("port"))
        if protocol in ("anytls", "vless") and str(port).isascii() and str(port).isdigit():
            if 0 < int(port) <= 65535:
                yield protocol, int(port)


def discover(roots=CONFIG_ROOTS):
    routes = set()
    inspected = False
    for root in roots:
        for folder in (Path(root), Path(root, "conf.d")):
            for file in sorted(folder.glob("*.json")):
                try:
                    if not file.is_file() or file.stat().st_size > 4_000_000:
                        continue
                    entries = set(inbounds(json.loads(file.read_text(encoding="utf-8-sig"))))
                except (OSError, ValueError, RecursionError):
                    continue
                routes.update(entries)
                inspected = True

    # A standalone anytls-server declares its protocol through the listening process.
    try:
        listeners = subprocess.run(["ss", "-Hlntp"], capture_output=True, text=True, timeout=3)
    except (OSError, subprocess.TimeoutExpired):
        listeners = None
    if listeners and listeners.returncode == 0:
        for line in listeners.stdout.splitlines():
            fields = line.split(None, 5)
            if len(fields) == 6 and re.search(r'\("anytls-server",', fields[5]):
                port = fields[3].rsplit(":", 1)[-1]
                if port.isdigit() and 0 < int(port) <= 65535:
                    routes.add(("anytls", int(port)))
    if not inspected and not routes:
        raise ValueError("No supported configuration")
    return [{"kind": kind, "port": port} for kind, port in sorted(routes)]


if __name__ == "__main__":
    try:
        print(json.dumps(discover()))
    except (OSError, ValueError, TypeError, AttributeError):
        sys.exit(1)
