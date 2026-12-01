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
    if sys.argv[1:] == ["models"]:
        print("gemini-4-neon-high\tGemini 4 Neon (High)")
        return
    home = Path(os.environ["CFFIXED_USER_HOME"])
    conversation = os.environ["FIXTURE_CONVERSATION"]
    assert sys.argv[sys.argv.index("--model") + 1] == "gemini-4-neon"
    assert sys.argv[sys.argv.index("--effort") + 1] == "high"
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


def fake_agentapi():
    home = Path(os.environ["CFFIXED_USER_HOME"])
    target = os.environ["FIXTURE_DESKTOP_ID"]
    project = os.environ["FIXTURE_PROJECT_ID"]
    root = home / ".gemini/antigravity"
    action = sys.argv[1]
    if action == "new-conversation":
        assert sys.argv[2] == "--model=gemini-4-neon-high"
    else:
        assert len(sys.argv) == 4
    argument, prompt = sys.argv[-2:]
    with (home / "desktop-launches").open("a") as out:
        out.write(action + "\n")

    def field(tag, payload):
        def varint(n):
            result = bytearray()
            while n > 127:
                result.append((n & 127) | 128)
                n >>= 7
            return result + bytes([n])
        if isinstance(payload, str):
            payload = payload.encode()
        return varint(tag * 8 + 2) + varint(len(payload)) + payload

    if action == "new-conversation":
        assert argument == "--"
        with sqlite3.connect(root / "conversation_summaries.db") as db:
            db.execute("INSERT INTO conversation_summaries VALUES (?, 'native', '[]', datetime('now'), ?, '', 'desktop', 'CASCADE_RUN_STATUS_IDLE', 0)", (target, project))
        turn = field(19, field(3, field(1, prompt)))
        receipt = {"newConversation": {"conversationId": target, "prompt": prompt}}
    else:
        assert action == "send-message" and argument == target
        envelope = field(2, target) + field(3, "system") + field(4, prompt) + field(12, field(2, field(1, "concertino-" + project)))
        turn = field(114, field(4, envelope))
        receipt = {"sendMessage": {"recipientId": target, "content": prompt}}
    with sqlite3.connect(root / "conversations" / (target + ".db")) as db:
        db.execute("CREATE TABLE IF NOT EXISTS steps (idx INTEGER PRIMARY KEY, step_payload BLOB, metadata BLOB)")
        db.execute("CREATE TABLE IF NOT EXISTS gen_metadata (idx INTEGER PRIMARY KEY, data BLOB)")
        req = str(uuid.uuid4())
        label = "Gemini 4 Neon (High)" if "fallback" not in prompt else "Gemini 4 Carbon (Low)"
        raw = field(1, field(4, field(11, req)) + field(19, "provider-variant") + field(21, label))
        db.execute("INSERT INTO gen_metadata(data) VALUES (?)", (bytes(raw),))
        db.execute("INSERT INTO steps(step_payload) VALUES (?)", (bytes(turn),))
        db.execute("INSERT INTO steps(step_payload, metadata) VALUES (?,?)", (bytes(field(20, field(1, "answer"))), bytes(field(9, field(11, req)))))
    print(json.dumps({"response": receipt}))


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

    args = {"surface": "cli", "model": "gemini-4-neon", "effort": "high", "request_id": str(uuid.uuid4()), "prompt": "fixture", "wait_seconds": 0}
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

    desktop = home / ".gemini/antigravity"
    (desktop / "conversations").mkdir(parents=True)
    native_id, project_id = str(uuid.uuid4()), str(uuid.uuid4())
    name = "concertino-" + project_id
    (config / "native.json").write_text(json.dumps({"id": project_id, "sidecar": {"sidecarId": name},
        "projectResources": {"resources": [{"folderUri": project.as_uri()}]}}))
    (config.parent / "config.json").write_text(json.dumps({"sidecars": {name: {"enabled": True, "projectId": project_id}}}))
    with sqlite3.connect(desktop / "conversation_summaries.db") as db:
        db.execute("CREATE TABLE conversation_summaries (conversation_id, title, workspace_uris, last_modified_time, project_id, parent_conversation_id, source, status, not_fully_idle)")
    data = desktop / "sidecar_data" / name / "data"
    data.mkdir(parents=True)
    api = cli.with_name("agentapi")
    shutil.copy2(cli, api)
    runtime = dict(env, PATH=str(api.parent) + os.pathsep + env["PATH"], ANTIGRAVITY_EXECUTABLE_DATA_DIR=str(data),
                   FIXTURE_DESKTOP_ID=native_id, FIXTURE_PROJECT_ID=project_id)
    bridge = Path(__file__).resolve().parents[1] / "Scripts/DesktopSidecar.py"
    process = subprocess.Popen([sys.executable, bridge, "serve", project_id], env=runtime)
    try:
        for _ in range(100):
            if (data / "concertino-turns/ready.json").exists():
                break
            time.sleep(0.05)
        native_uri = "concertino://session/antigravity/" + native_id
        first = {"model": "gemini-4-neon", "effort": "high", "request_id": str(uuid.uuid4()), "prompt": "Discuss " + str(uuid.uuid4()), "wait_seconds": 10}
        second = {"model": "gemini-4-neon-high", "request_id": str(uuid.uuid4()), "prompt": "What did we discuss?", "uri": native_uri, "wait_seconds": 10}
        for name, arguments in [(create, first), ("continue_antigravity_session", second)]:
            for _ in range(2):
                result = rpc(name, arguments)
                assert not result.get("isError"), result
                turn = json.loads(result["content"][0]["text"])
                assert (turn["uri"], turn["surface"], turn["project_id"], turn["status"]) == (native_uri, "desktop", project_id, "completed"), turn
                assert turn["observed_model"] == "Gemini 4 Neon (High)"
        assert rpc(create, dict(first, effort="low"))["isError"]
        invalid = rpc(create, dict(first, effort="max", request_id=str(uuid.uuid4())))
        assert invalid["isError"] and "variant unavailable" in invalid["content"][0]["text"]
        wrong = rpc("continue_antigravity_session", dict(second, model="gemini-4-carbon", effort="low", request_id=str(uuid.uuid4())))
        assert wrong["isError"] and "Last reply" in wrong["content"][0]["text"]
        transcript = json.loads(rpc("read_session", {"uri": native_uri})["content"][0]["text"])
        assert [m["text"] for m in transcript["messages"]] == [first["prompt"], "answer", second["prompt"], "answer"]
        assert (home / "desktop-launches").read_text().splitlines() == ["new-conversation", "send-message"]
        fallback = rpc("continue_antigravity_session", dict(second, request_id=str(uuid.uuid4()), prompt="simulate fallback"))
        assert fallback["isError"] and "Gemini 4 Carbon (Low)" in fallback["content"][0]["text"]
    finally:
        process.terminate()
        process.wait(timeout=5)


if __name__ == "__main__":
    if Path(sys.argv[0]).name == "agy":
        fake_agy()
    elif Path(sys.argv[0]).name == "agentapi":
        fake_agentapi()
    else:
        with tempfile.TemporaryDirectory() as folder:
            check(Path(sys.argv[1]).resolve(), Path(folder).resolve())
        print("Workflow disconnect, replay, and caller binding checks passed.")
