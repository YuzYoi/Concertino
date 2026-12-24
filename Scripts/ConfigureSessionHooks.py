#!/usr/bin/env python3
"""Connect the installed Concertino executable to the two clients' session hooks."""
import argparse
from contextlib import contextmanager
import fcntl
import json
import os
from pathlib import Path
import shlex
import stat
import tempfile


NAME = "concertino-linked-sessions"
CODEX_LABEL = "Check Concertino session links"


def configure(document, agent, executable, remove):
    if not isinstance(document, dict):
        raise ValueError("The hook configuration must be a JSON object.")
    command = shlex.quote(str(executable)) + " --session-hook " + agent
    handler = {"type": "command", "command": command, "timeout": 5}
    if agent == "antigravity":
        existing = document.get(NAME)
        if existing is not None:
            entries = existing.get("PreInvocation") if isinstance(existing, dict) else None
            if not isinstance(entries, list) or len(entries) != 1 or not owned(entries[0], agent):
                raise ValueError("Another Antigravity hook uses the Concertino name.")
        if remove:
            document.pop(NAME, None)
        else:
            group = dict(existing or {})
            group["PreInvocation"] = [handler]
            document[NAME] = group
        return

    events = document.get("hooks")
    if events is None:
        if remove:
            return
        events = document["hooks"] = {}
    if not isinstance(events, dict):
        raise ValueError("Codex hooks must be a JSON object.")
    entries = events.get("UserPromptSubmit")
    if entries is None:
        if remove:
            return
        entries = []
    if not isinstance(entries, list):
        raise ValueError("Codex UserPromptSubmit hooks must be a JSON array.")
    groups = []
    for group in entries:
        handlers = group.get("hooks") if isinstance(group, dict) else None
        if not isinstance(handlers, list):
            groups.append(group)
            continue
        remaining = [item for item in handlers if not (
            isinstance(item, dict) and item.get("statusMessage") == CODEX_LABEL and owned(item, agent))]
        if remaining or not handlers:
            groups.append(dict(group, hooks=remaining))
    if not remove:
        groups.append({"hooks": [dict(handler, statusMessage=CODEX_LABEL)]})
    if groups:
        events["UserPromptSubmit"] = groups
    else:
        events.pop("UserPromptSubmit", None)


def owned(handler, agent):
    if not isinstance(handler, dict) or handler.get("type", "command") != "command":
        return False
    command = handler.get("command")
    if not isinstance(command, str):
        return False
    try:
        parts = shlex.split(command)
    except ValueError:
        return False
    return (len(parts) == 3
            and parts[0].endswith("/Concertino.app/Contents/MacOS/Concertino")
            and parts[1:] == ["--session-hook", agent])


def update(path, agent, executable, remove):
    if remove and not path.exists():
        return
    path.parent.mkdir(parents=True, exist_ok=True)
    with directory_lock(path.parent):
        target = path.resolve()
        original = target.read_bytes() if target.exists() else b""
        document = json.loads(original) if original.strip() else {}
        before = json.dumps(document, sort_keys=True)
        configure(document, agent, executable, remove)
        if json.dumps(document, sort_keys=True) == before:
            return
        with tempfile.NamedTemporaryFile(dir=target.parent, delete=False) as output:
            temporary = Path(output.name)
            try:
                if target.exists():
                    os.fchmod(output.fileno(), stat.S_IMODE(target.stat().st_mode))
                output.write((json.dumps(document, indent=2, ensure_ascii=False) + "\n").encode())
                output.flush()
                os.fsync(output.fileno())
                if (target.read_bytes() if target.exists() else b"") != original:
                    raise RuntimeError(f"{path} changed while editing. Retry the command.")
                os.replace(temporary, target)
            finally:
                temporary.unlink(missing_ok=True)


@contextmanager
def directory_lock(path):
    fd = os.open(path, os.O_RDONLY)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX)
        yield
    finally:
        os.close(fd)


def configure_skill(bundle, home, codex, remove):
    """Only manage our own link. A user-edited skill is never replaced."""
    source = bundle / "Contents/Resources/EnsembleApp/concertino"
    target = home / ".agents/skills/concertino"
    if target.is_symlink() and Path(os.readlink(target)) == source:
        if remove:
            target.unlink()
        return target
    if remove:
        return target
    if not all((source / file).is_file() for file in ("SKILL.md", "agents/openai.yaml")):
        raise ValueError("Choose a build that includes the Concertino skill and desktop metadata.")
    for existing in (target, codex / "skills/concertino", home / ".gemini/antigravity/skills/concertino"):
        if existing.exists() or existing.is_symlink():
            raise ValueError(f"A Concertino skill already exists at {existing}. It was left unchanged.")
    target.parent.mkdir(parents=True, exist_ok=True)
    target.symlink_to(source, target_is_directory=True)
    return target


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path, help="path to Concertino.app")
    parser.add_argument("--skill", action="store_true", help="link the bundled Concertino skill for both clients, leaving hooks unchanged")
    parser.add_argument("--remove", action="store_true", help="remove only Concertino hooks, or only the managed link with --skill")
    args = parser.parse_args()
    executable = args.app.resolve() / "Contents/MacOS/Concertino"
    if not args.remove and (args.app.name != "Concertino.app" or not os.access(executable, os.X_OK)):
        parser.error("Choose a built Concertino.app.")
    override = os.environ.get("CODEX_HOME") or "~/.codex"
    codex = Path(override).expanduser() if override.startswith("~/") else Path(override)
    if args.skill:
        try:
            target = configure_skill(args.app.resolve(), Path.home(), codex, args.remove)
        except (OSError, ValueError) as error:
            parser.exit(1, f"skill: {error}\n")
        print(f"skill: {target}")
        return
    for path, agent in [(codex / "hooks.json", "codex"), (Path.home() / ".gemini/config/hooks.json", "antigravity")]:
        try:
            update(path, agent, executable, args.remove)
        except (OSError, ValueError, RuntimeError) as error:
            parser.exit(1, f"{agent}: {error}\n")
        print(f"{agent}: {path}")


if __name__ == "__main__":
    main()
