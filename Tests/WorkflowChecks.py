#!/usr/bin/env python3
"""Exercise disconnect/retry against a packaged MCP server and an isolated stand-in CLI."""
import json
import os
import plistlib
import shutil
import sqlite3
import subprocess
import sys
import tempfile
import time
import uuid
from pathlib import Path


def fake_agy():
    home = Path(os.environ["CFFIXED_USER_HOME"])
    conversation = os.environ["FIXTURE_CONVERSATION"]
    assert "--print-timeout" not in sys.argv
    assert sys.argv[sys.argv.index("--project") + 1] == "fixture-project"
    assert "CODEX_THREAD_ID" not in os.environ
    with (home / "launches").open("a") as launches:
        launches.write("one turn\n")
    print(json.dumps({"event": "init", "conversation_id": conversation, "init": {"cwd": os.getcwd()}}), flush=True)
    for _ in range(300):
        if (home / "finish").exists():
            break
        time.sleep(0.1)
    else:
        raise RuntimeError("The test did not release the CLI")
    print(json.dumps({"event": "result", "result": {"conversation_id": conversation, "status": "SUCCESS"}}), flush=True)


def check(bundle, home):
    # Use a unique bundle ID so the fixture cannot write the user's session-pair preferences.
    contents = home / "Fixture.app/Contents"
    (contents / "MacOS").mkdir(parents=True)
    exe = contents / "MacOS/Concertino"
    shutil.copy2(bundle / "Contents/MacOS/Concertino", exe)
    domain = "io.github.idealstarry.concertino.check." + uuid.uuid4().hex
    (contents / "Info.plist").write_bytes(plistlib.dumps({"CFBundleIdentifier": domain, "CFBundleExecutable": "Concertino"}))
    project = home / "project"
    project.mkdir()
    owner, target = str(uuid.uuid4()), str(uuid.uuid4())
    env = dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home), CODEX_HOME=str(home / ".codex"),
               CODEX_THREAD_ID=owner, FIXTURE_CONVERSATION=target)
    cli = home / ".local/bin/agy"
    cli.parent.mkdir(parents=True)
    cli.write_text("#!" + sys.executable + "\n" + Path(__file__).read_text())
    cli.chmod(0o700)
    rollouts = home / ".codex/sessions"
    rollouts.mkdir(parents=True)
    record = {"type": "session_meta", "payload": {"id": owner, "cwd": str(project)}}
    (rollouts / ("rollout-" + owner + ".jsonl")).write_text(json.dumps(record) + "\n")
    config = home / ".gemini/config/projects"
    config.mkdir(parents=True)
    (config / "fixture.json").write_text(json.dumps({"id": "fixture-project", "projectResources": {
        "resources": [{"folderUri": project.as_uri()}]}}))
    root = home / ".gemini/antigravity-cli"
    root.mkdir()
    with sqlite3.connect(root / "conversation_summaries.db") as db:
        db.execute("CREATE TABLE conversation_summaries (conversation_id, title, workspace_uris, last_modified_time, project_id)")
        db.execute("INSERT INTO conversation_summaries VALUES (?, 'fixture', '[]', datetime('now'), 'fixture-project')", (target,))

    def rpc(name, arguments, environment=env):
        frame = {"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {"name": name, "arguments": arguments}}
        result = subprocess.run([exe, "--mcp"], input=json.dumps(frame) + "\n", text=True, capture_output=True,
                                cwd=project, env=environment, check=True, timeout=20)
        return json.loads(result.stdout)["result"]

    args = {"request_id": str(uuid.uuid4()), "prompt": "fixture", "wait_seconds": 0}
    create = "create_antigravity_session"
    result = rpc(create, args)
    assert not result.get("isError"), result
    assert json.loads(result["content"][0]["text"])["status"] == "running"
    for _ in range(100):
        if (home / "launches").exists():
            break
        time.sleep(0.05)
    uri = "concertino://session/antigravity/" + target
    pending = json.loads(rpc(create, dict(args, wait_seconds=1))["content"][0]["text"])
    assert pending["status"] == "running" and pending["uri"] == uri, pending
    assert rpc(create, dict(args, prompt="another turn"))["isError"]
    # A different MCP process, without a per-thread environment, resolves the actual hook identity.
    hook = subprocess.run([exe, "--session-hook", "codex"], input=json.dumps({"session_id": owner, "hook_event_name": "UserPromptSubmit"}),
                          text=True, capture_output=True, env=env, check=True)
    context = json.loads(hook.stdout)["hookSpecificOutput"]["additionalContext"].split("caller_context ")[1].split()[0].rstrip(".")
    shared = dict(env)
    del shared["CODEX_THREAD_ID"]
    assert rpc(create, args, shared)["isError"]
    assert rpc(create, dict(args, caller_context=context), dict(env, CODEX_THREAD_ID=str(uuid.uuid4())))["isError"]
    (home / "finish").touch()
    completed = rpc(create, dict(args, wait_seconds=10, caller_context=context), shared)
    assert not completed.get("isError"), completed
    assert json.loads(completed["content"][0]["text"])["uri"] == uri
    assert json.loads(completed["content"][0]["text"])["status"] == "completed"
    assert (home / "launches").read_text().splitlines() == ["one turn"]
    owner_uri = "concertino://session/codex/" + owner
    partners = rpc("linked_sessions", {"uri": owner_uri})
    assert json.loads(partners["content"][0]["text"])[0]["uri"] == uri


if __name__ == "__main__":
    if Path(sys.argv[0]).name == "agy":
        fake_agy()
    else:
        with tempfile.TemporaryDirectory() as folder:
            check(Path(sys.argv[1]).resolve(), Path(folder).resolve())
        print("Workflow disconnect, replay, and caller binding checks passed.")
