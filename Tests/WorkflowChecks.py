#!/usr/bin/env python3
"""Exercise disconnect/retry against a packaged MCP server and an isolated stand-in CLI."""
import base64
import json
import fcntl
import select
import hashlib
import os
import plistlib
import shutil
import sqlite3
import subprocess
import sys
import tempfile
import time
import uuid
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path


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


def append_cli_message(path, text, user):
    path.parent.mkdir(exist_ok=True)
    step = field(19, field(3, field(1, text))) if user else field(20, field(1, text))
    with sqlite3.connect(path) as db:
        db.execute("CREATE TABLE IF NOT EXISTS steps (idx INTEGER PRIMARY KEY, step_payload BLOB)")
        db.execute("INSERT INTO steps(step_payload) VALUES (?)", (bytes(step),))


def hold_sender(home):
    for _ in range(600):
        if (home / "release-senders").exists():
            return
        time.sleep(0.05)
    raise RuntimeError("Test sender still waiting for release")


def fake_agy():
    home = Path(os.environ["CFFIXED_USER_HOME"])
    if sys.argv[1:] == ["models"]:
        with (home / "catalog-queries").open("a") as log:
            log.write("models\n")
        failure = home / "catalog-offline"
        if failure.exists():
            failure.unlink()
            raise SystemExit(7)
        print("gemini-4-neon-high\tGemini 4 Neon (High)")
        return
    conversation = os.environ["FIXTURE_CONVERSATION"]
    if os.environ.get("FIXTURE_DIRECT_CLI"):
        assert "--conversation" in sys.argv
        if sys.argv[-1] == "CLI plan":
            assert sys.argv[sys.argv.index("--model") + 1] == "gemini-4-neon"
            assert sys.argv[sys.argv.index("--effort") + 1] == "high"
            assert sys.argv[sys.argv.index("--mode") + 1] == "plan"
        else:
            assert "--model" not in sys.argv and "--effort" not in sys.argv and "--mode" not in sys.argv
    else:
        assert sys.argv[sys.argv.index("--model") + 1] == "gemini-4-neon"
        assert sys.argv[sys.argv.index("--effort") + 1] == "high"
    assert "--print-timeout" not in sys.argv
    if "--conversation" in sys.argv:
        assert sys.argv[sys.argv.index("--conversation") + 1] == conversation
    else:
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
    answer = "second answer" if "--conversation" in sys.argv else "first answer"
    if sys.argv[-1] in ("CLI reply missing from mirror", "CLI plan"):
        path = home / ".gemini/antigravity-cli/conversations" / (conversation + ".db")
        answer = "Confirmed response in native CLI history"
        append_cli_message(path, sys.argv[-1], user=True)
        append_cli_message(path, answer, user=False)
    if sys.argv[-1] == "CLI exits before final result":
        path = home / ".gemini/antigravity-cli/conversations" / (conversation + ".db")
        append_cli_message(path, sys.argv[-1], user=True)
        sys.exit(1)
    print(json.dumps({"event": "result", "result": {"conversation_id": conversation, "status": "SUCCESS", "finished_reason": None, "response": answer}}), flush=True)
    if sys.argv[-1] == "Hold CLI after result":
        path = home / ".gemini/antigravity-cli/conversations" / (conversation + ".db")
        append_cli_message(path, sys.argv[-1], user=True)
        append_cli_message(path, answer, user=False)
        hold_sender(home)


def fake_agentapi():
    if sys.argv[1:] == ["--help"]:
        print("send-message [--as-user [--model=<id>]] <recipient> <content>")
        return
    home = Path(os.environ["CFFIXED_USER_HOME"])
    target = os.environ["FIXTURE_DESKTOP_ID"]
    project = os.environ["FIXTURE_PROJECT_ID"]
    root = home / ".gemini/antigravity"
    action = sys.argv[1]
    if action == "new-conversation":
        target = os.environ.get("FIXTURE_NEW_DESKTOP_ID", target)
        assert sys.argv[2] == ("--" if os.environ.get("FIXTURE_AUTO_REVIEW") else "--model=gemini-4-neon-high")
    elif sys.argv[-1] == "Desktop model":
        assert sys.argv[2:-2] == ["--as-user", "--model=gemini-4-neon-high"]
    else:
        assert len(sys.argv) == 4
    argument, prompt = sys.argv[-2:]
    with (home / "desktop-launches").open("a") as out:
        out.write(action + "\n")

    if action == "new-conversation":
        assert argument == "--"
        with sqlite3.connect(root / "conversation_summaries.db") as db:
            columns = {row[1] for row in db.execute("PRAGMA table_info(conversation_summaries)")}
            origin, value = ("source", "desktop") if "source" in columns else ("app_data_dir", "antigravity")
            db.execute("INSERT INTO conversation_summaries (conversation_id,title,workspace_uris,last_modified_time,project_id,"
                       f"parent_conversation_id,status,not_fully_idle,{origin}) "
                       "VALUES (?, 'native', '[]', datetime('now'), ?, '', 'CASCADE_RUN_STATUS_IDLE', 0, ?)", (target, project, value))
        turn = field(19, field(3, field(1, prompt)))
        receipt = {"newConversation": {"conversationId": target, "prompt": prompt}}
    else:
        assert action == "send-message" and argument == target
        envelope = field(2, target) + field(3, "system") + field(4, prompt) + field(12, field(2, field(1, "concertino-" + project)))
        turn = field(19, field(3, field(1, prompt))) if "--as-user" in sys.argv else field(114, field(4, envelope))
        receipt = {"sendMessage": {"recipientId": target, "content": prompt}}
    with sqlite3.connect(root / "conversations" / (target + ".db")) as db:
        db.execute("CREATE TABLE IF NOT EXISTS steps (idx INTEGER PRIMARY KEY, step_payload BLOB, metadata BLOB)")
        db.execute("CREATE TABLE IF NOT EXISTS gen_metadata (idx INTEGER PRIMARY KEY, data BLOB)")
        req = str(uuid.uuid4())
        label = "Gemini 4 Neon (High)" if "fallback" not in prompt else "Gemini 4 Carbon (Low)"
        if (home / "manual-model").exists():
            label = (home / "manual-model").read_text()
        raw = field(1, field(4, field(11, req)) + field(19, "provider-variant") + field(21, label))
        db.execute("INSERT INTO gen_metadata(data) VALUES (?)", (bytes(raw),))
        if prompt == "Follow after desktop is idle":
            # An earlier native reply can arrive late in the transcript after the idle flag.
            db.execute("INSERT INTO steps(step_payload) VALUES (?)", (bytes(field(19, field(3, field(1, prompt)))),))
            db.execute("INSERT INTO steps(step_payload) VALUES (?)", (bytes(field(20, field(1, "earlier reply"))),))
        db.execute("INSERT INTO steps(step_payload) VALUES (?)", (bytes(turn),))
        answer = "🎵" * 16500 if prompt == "Long reply" else "answer"
        if prompt == "Exit before acknowledgement":
            answer = "Native reply from the sender that exited early"
        if prompt == "Cancel before first token":
            # Native steps persist the Cortex step type and status apart from their payload.
            columns = {row[1] for row in db.execute("PRAGMA table_info(steps)")}
            for column in ("step_type", "status"):
                if column not in columns:
                    db.execute(f"ALTER TABLE steps ADD COLUMN {column} INTEGER DEFAULT 0")
            db.execute("INSERT INTO steps(step_type, status, step_payload) VALUES (15, 6, NULL)")
        elif prompt == "Wait for native termination evidence":
            # An unrelated canceled tool and another user's canceled turn do not end this delivery.
            db.execute("INSERT INTO steps(step_type, status) VALUES (21, 6)")
            db.execute("INSERT INTO steps(step_payload) VALUES (?)", (bytes(field(19, field(1, "Unrelated native turn"))),))
            db.execute("INSERT INTO steps(step_type, status) VALUES (15, 6)")
        elif prompt not in {"Stall before acknowledgement", "Origin changes before acknowledgement"}:
            db.execute("INSERT INTO steps(step_payload, metadata) VALUES (?,?)", (bytes(field(20, field(1, answer))), bytes(field(9, field(11, req)))))
    if prompt in {"disconnect test", "Wait to rebind"}:
        with sqlite3.connect(root / "conversation_summaries.db") as db:
            db.execute("UPDATE conversation_summaries SET status='CASCADE_RUN_STATUS_RUNNING' WHERE conversation_id=?", (target,))
    if prompt == "Wait for a slow desktop reply":
        with sqlite3.connect(root / "conversation_summaries.db") as db:
            db.execute("UPDATE conversation_summaries SET status='CASCADE_RUN_STATUS_RUNNING', not_fully_idle=1 WHERE conversation_id=?", (target,))
    if prompt == "Stall before acknowledgement":
        hold_sender(home)
    if prompt in {"Exit before acknowledgement", "Origin changes before acknowledgement"}:
        sys.exit(1)
    print(json.dumps({"response": receipt}), flush=True)
    if prompt == "Hold desktop sender":
        hold_sender(home)


def check_mcp_connections(exe, env, directory):
    processes = []
    images = subprocess.check_output(["dwarfdump", "--uuid", exe], text=True).splitlines()
    image_id = next(line.split()[1] for line in images if "(" + os.uname().machine + ")" in line)
    # This is the public Concertino compatibility identifier, independent of a
    # particular Mach-O. Update the contract assertion for a breaking MCP change.
    protocol_version = b"concertino-mcp-protocol-2026-12-24-v4"
    protocol_id = str(uuid.UUID(bytes=hashlib.sha256(protocol_version).digest()[:16], version=5)).upper()

    def canonical_path(binary):
        path = str(binary.resolve())
        # Foundation shortens /private/var and /private/tmp when resolving an app URL.
        return path[len("/private"):] if path.startswith(("/private/var/", "/private/tmp/")) else path

    def start(tag=None, binary=exe):
        args = [binary, "--mcp"] + ([tag] if tag else [])
        child = subprocess.Popen(args, stdin=subprocess.PIPE, stdout=subprocess.PIPE, env=env, text=True)
        processes.append(child)
        return child

    def send(child, method, request_id=None, params=None):
        frame = {"jsonrpc": "2.0", "method": method}
        if request_id is not None:
            frame["id"] = request_id
        if params is not None:
            frame["params"] = params
        child.stdin.write(json.dumps(frame) + "\n")
        child.stdin.flush()
        if request_id is not None:
            assert select.select([child.stdout], [], [], 5)[0], "MCP reply timed out"
            return json.loads(child.stdout.readline())["result"]

    def initialized(child, name, ui=False):
        caps = {"extensions": {"io.modelcontextprotocol/ui": {"mimeTypes": ["text/html;profile=mcp-app"]}}} if ui else {}
        hello = send(child, "initialize", 1, {"protocolVersion": "2025-11-25", "capabilities": caps,
                                               "clientInfo": {"name": name, "version": "1"}})
        assert "resources" in hello["capabilities"]

    def check_ensemble(child):
        tools = {t["name"]: t for t in send(child, "tools/list", 10)["tools"]}
        start = tools["start_ensemble"]
        status = tools["ensemble_progress"]
        assert start["_meta"]["ui"]["visibility"] == ["model"]
        assert set(start["inputSchema"]["required"]) == {"goal", "plan", "request_id", "caller_context"}
        assert tools["advance_ensemble"]["_meta"]["ui"]["visibility"] == ["model"]
        assert set(tools["advance_ensemble"]["inputSchema"]["required"]) == {"action", "handle", "caller_context"}
        assert status["annotations"]["readOnlyHint"] and "app" in status["_meta"]["ui"]["visibility"]
        assert status["inputSchema"]["required"] == ["handle"]
        uri = start["_meta"]["ui"]["resourceUri"]
        assert uri.startswith("ui://concertino/") and uri == start["_meta"]["ui/resourceUri"]
        listed = send(child, "resources/list", 11)["resources"]
        assert [r["uri"] for r in listed] == [uri]
        html, = send(child, "resources/read", 12, {"uri": uri})["contents"]
        assert html["mimeType"] == "text/html;profile=mcp-app"
        assert html["_meta"]["ui"]["csp"] == {"resourceDomains": [], "connectDomains": []}
        page = html["text"]
        assert "ScoreMark.swift" in page and "<!-- Concertino.svg -->" not in page
        glyph = (exe.parent.parent / "Resources/MenuRefresh.png").read_bytes()
        mask = base64.b64encode(glyph).decode("ascii")
        assert "/* RefreshGlyph */" not in page and f"mask:url(data:image/png;base64,{mask})" in page
        assert send(child, "resources/read", 13, {"uri": uri})["contents"] == [html]
        assert "current.cards" in page and "textContent" in page and "advance_ensemble" not in page
        assert all(k in page for k in ['id="refresh-label"', 't("refreshLabel")', "prefers-reduced-motion",
                                       'byId("refresh").hidden = terminal', "visibilitychange"])
        assert all(k in page for k in ["ui/initialize", "ui/notifications/tool-result", "ensemble_progress", "ui/resource-teardown"])
        assert all(k not in page for k in ["start_ensemble", "caller_context", "fetch(", "localStorage"])
        for method, args in [("ensemble_progress", {"handle": "invalid"}),
                             ("start_ensemble", {"caller_context": "invalid", "request_id": str(uuid.uuid4()), "goal": "bad"}),
                             ("ensemble_progress", {"handle": "invalid", "goal": "bad"})]:
            denied = send(child, "tools/call", 13, {"name": method, "arguments": args})
            assert denied.get("isError") and "structuredContent" not in denied


    def finish(child):
        send(child, "notifications/initialized")
        send(child, "ping", 2)  # Ordered barrier after the notification.

    def live(host, binary=exe):
        installation = hashlib.sha256(canonical_path(binary).encode()).hexdigest()
        host_directory = directory / "v2" / installation / host
        leases = set()
        for marker in host_directory.glob(protocol_id + ".*"):
            with marker.open("rb") as file:
                try:
                    fcntl.flock(file, fcntl.LOCK_SH | fcntl.LOCK_NB)
                except BlockingIOError:
                    leases.add(marker.name)
        return leases

    # Keep a legacy shared-lock transport alive throughout the test. Its
    # opaque path-and-build key cannot identify this installation's version.
    path = canonical_path(exe)
    legacy_key = hashlib.sha256((path + "\n" + image_id).encode()).hexdigest()
    legacy = directory / legacy_key / "codex"
    legacy.parent.mkdir(parents=True)
    old_transport = legacy.open("wb")
    try:
        fcntl.flock(old_transport, fcntl.LOCK_SH)
        first = start()
        initialized(first, "codex-mcp-client")
        assert not live("codex"), "initialize alone must not be green"
        # Complete the handshake after the file on disk has been replaced.
        # The live transport still advertises its loaded protocol version.
        original = exe.with_suffix(".original")
        replacement = exe.with_suffix(".replacement")
        shutil.copy2(exe, original)
        shutil.copyfile("/usr/bin/true", replacement)
        replacement.replace(exe)
        finish(first)
        assert len(live("codex")) == 1 and not live("antigravity")
        # Reinstalling the exact same build must still recognize existing transports.
        original.replace(exe)
        second = start("codex")
        initialized(second, "stdio", ui=True)
        send(second, "tools/list", 3)  # Some clients proceed directly to tool discovery.
        check_ensemble(second)
        assert len(live("codex")) == 2
        # A second installation of the identical executable shares the support
        # directory but can neither claim nor invalidate this app's transports.
        copy = exe.parents[2].with_name("Second.app")
        shutil.copytree(exe.parents[2], copy)
        copied_exe = copy / "Contents/MacOS/Concertino"
        other = start("codex", binary=copied_exe)
        initialized(other, "stdio")
        finish(other)
        assert len(live("codex", copied_exe)) == 1 and len(live("codex")) == 2
        ag = start("antigravity")
        finish(ag)
        assert not live("antigravity"), "an unsolicited notification must not be green"
        send(ag, "tools/list", 3)
        assert not live("antigravity"), "discovery before initialize must not be green"
        initialized(ag, "stdio")
        finish(ag)
        assert live("antigravity")
        check_ensemble(ag)
        tools = {t["name"] for t in send(ag, "tools/list", 3)["tools"]}
        assert "read_session" in tools and "propose_review" not in tools
        denied = send(ag, "tools/call", 4, {"name": "propose_review", "arguments": {}})
        assert denied["isError"] and "Nothing was sent" in denied["content"][0]["text"]
        first.stdin.close()
        first.wait(timeout=5)
        assert len(live("codex")) == 1, "another Codex transport is still active"
        second.kill()
        second.wait(timeout=5)
        assert not live("codex") and live("antigravity") and live("codex", copied_exe)
        ag.stdin.close()
        ag.wait(timeout=5)
        assert not live("antigravity")
        unknown = start()
        initialized(unknown, "unknown-client")
        finish(unknown)
        assert not live("codex") and not live("antigravity")
    finally:
        old_transport.close()
        for child in processes:
            if child.poll() is None:
                child.kill()
                child.wait(timeout=5)
            child.stdin.close()
            child.stdout.close()


def check(bundle, home):
    # Use a unique bundle ID so the fixture cannot write the user's session-pair preferences.
    contents = home / "Fixture.app/Contents"
    (contents / "MacOS").mkdir(parents=True)
    exe = contents / "MacOS/Concertino"
    shutil.copy2(bundle / "Contents/MacOS/Concertino", exe)
    shutil.copytree(bundle / "Contents/Resources/EnsembleApp", contents / "Resources/EnsembleApp")
    shutil.copy2(bundle / "Contents/Resources/MenuRefresh.png", contents / "Resources/MenuRefresh.png")
    shutil.copytree(bundle / "Contents/Resources/Marks", contents / "Resources/Marks")
    domain = "io.github.idealstarry.concertino.check." + uuid.uuid4().hex
    (contents / "Info.plist").write_bytes(plistlib.dumps({"CFBundleIdentifier": domain, "CFBundleExecutable": "Concertino"}))
    project = home / "project"
    project.mkdir()
    owner, target = str(uuid.uuid4()), str(uuid.uuid4())
    env = dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home), CODEX_HOME=str(home / ".codex"),
               CODEX_THREAD_ID=owner, FIXTURE_CONVERSATION=target)
    check_mcp_connections(exe, env, home / "Library/Application Support" / domain / "MCPConnections")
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
        db.execute("CREATE TABLE conversation_summaries (conversation_id, title, workspace_uris, last_modified_time, project_id, app_data_dir)")

    def rpc(name, arguments, environment=env):
        frame = {"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {"name": name, "arguments": arguments}}
        result = subprocess.run([exe, "--mcp"], input=json.dumps(frame) + "\n", text=True, capture_output=True,
                                cwd=project, env=environment, check=True, timeout=20)
        return json.loads(result.stdout)["result"]

    args = {"surface": "cli", "model": "gemini-4-neon", "effort": "high", "request_id": str(uuid.uuid4()), "prompt": "fixture 👩🏽‍💻 e\u0301", "wait_seconds": 0}
    create = "create_antigravity_session"
    first = {"model": "gemini-4-neon", "effort": "high", "request_id": str(uuid.uuid4()), "prompt": "Discuss " + str(uuid.uuid4()), "wait_seconds": 10}
    for _ in range(5):
        offline = rpc(create, dict(first, wait_seconds=0))
        assert offline.get("isError") and "Connect exactly one" in offline["content"][0]["text"], offline
    assert not (home / "desktop-launches").exists()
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
    hook = subprocess.run([exe, "--session-hook", "codex"], input=json.dumps({"session_id": owner, "hook_event_name": "UserPromptSubmit", "agent_id": None}),
                          text=True, capture_output=True, env=env, check=True)
    guidance = json.loads(hook.stdout)["hookSpecificOutput"]["additionalContext"]
    assert "Only if the current user explicitly requests" in guidance and create in guidance
    assert "independent_review=true" in guidance and "reply_ref" in guidance
    context = guidance.split("caller_context ")[1].split()[0].rstrip(".")
    shared = dict(env)
    del shared["CODEX_THREAD_ID"]
    assert "record_work_summary" in guidance

    def record_summary(client, data, environment=env):
        frame = {"jsonrpc": "2.0", "id": 1, "method": "tools/call",
                 "params": {"name": "record_work_summary", "arguments": data}}
        reply = subprocess.run([exe, "--mcp"] + ([client] if client else []), input=json.dumps(frame) + "\n",
                               text=True, capture_output=True, env=environment, cwd=project, timeout=12, check=True)
        assert context not in reply.stdout and context not in reply.stderr
        return json.loads(reply.stdout)

    report = dict(caller_context=context, topic="Route selection",
                  summary="Added a second test site to verify route changes.", status="completed")
    assert "error" in record_summary(None, report)
    assert "error" in record_summary("codex", dict(report, uri=uri))
    assert "error" in record_summary("codex", dict(report, status="success"))
    assert record_summary("antigravity", report)["result"]["isError"]
    assert record_summary("codex", report, dict(env, CODEX_THREAD_ID=str(uuid.uuid4())))["result"]["isError"]
    for environment in (env, shared):
        response = record_summary("codex", report, environment)["result"]
        assert json.loads(response["content"][0]["text"]) == {"saved": True}
    work = home / "Library/Application Support" / domain / "WorkHistory" / "codex.json"
    records = json.loads(work.read_text())
    assert len(records) == 1 and records[0]["sessionID"] == "codex/" + owner
    assert set(records[0]) == {"sessionID", "summary", "status", "topic", "date"}
    assert context not in work.read_text()
    assert rpc(create, args, shared)["isError"]
    assert rpc(create, dict(args, caller_context=context), dict(env, CODEX_THREAD_ID=str(uuid.uuid4())))["isError"]
    (home / "finish").touch()
    # The CLI can return a new ID before its project index becomes readable.
    # Retrying that original creation must still establish the first link once.
    delayed = rpc(create, dict(args, wait_seconds=6))
    assert delayed.get("isError") and "has not indexed" in delayed["content"][0]["text"], delayed
    with sqlite3.connect(root / "conversation_summaries.db") as db:
        db.execute("INSERT INTO conversation_summaries VALUES (?, 'fixture', '[]', datetime('now'), 'fixture-project', 'antigravity-cli')", (target,))

    def status(name, arguments, expected, wait_seconds=5):
        reply = rpc(name, dict(arguments, wait_seconds=wait_seconds))
        assert not reply.get("isError"), reply
        actual = json.loads(reply["content"][0]["text"])
        assert actual["status"] == expected, actual
        if expected != "completed":
            assert "reply_offset" not in actual and "reply_length" not in actual, actual
        return actual

    def direct_reply(turn, message_index, expected):
        page = rpc("read_session", {"uri": turn["uri"], "offset": turn["reply_offset"], "limit": turn["reply_length"]})
        messages = json.loads(page["content"][0]["text"])["messages"]
        assert [(m["message_index"], m["role"], m["character_offset"], m["text"]) for m in messages] == [
            (message_index, "assistant", 0, expected)], messages

    body = root / "conversations" / (target + ".db")
    assert status(create, args, "syncing")["uri"] == uri
    owner_uri = "concertino://session/codex/" + owner

    def linked_to_caller(uri):
        partners = rpc("linked_sessions", {"uri": owner_uri})
        return uri in [p["uri"] for p in json.loads(partners["content"][0]["text"])]

    def set_fixture_link(uri, linked):
        # The fixture's private defaults domain is distinct from the installed application's.
        assert domain.startswith("io.github.idealstarry.concertino.check.")
        stored = plistlib.loads(subprocess.check_output(["/usr/bin/defaults", "export", domain, "-"], env=env))
        pairs = json.loads(stored["sessionPairs"])
        endpoints = sorted(["codex/" + owner, "antigravity/" + uri.rsplit("/", 1)[-1]])
        pair = dict(first=endpoints[0], second=endpoints[1])
        if linked:
            pairs.append(pair)
        else:
            pairs.remove(pair)
        subprocess.run(["/usr/bin/defaults", "write", domain, "sessionPairs", "-data",
                        json.dumps(pairs).encode().hex()], env=env, check=True)
        assert linked_to_caller(uri) == linked

    assert linked_to_caller(uri)
    set_fixture_link(uri, False)
    append_cli_message(body, args["prompt"], user=True)
    append_cli_message(body, "intermediate output", user=False)
    status(create, args, "syncing")
    assert not linked_to_caller(uri), "a polling worker restored a revoked link"
    # An in-flight CLI conversation from an earlier release has no initial-link
    # marker. A still-open older MCP transport clears syncing before the worker runs.
    jobs = home / "Library/Application Support" / domain / "AgentTurns/Requests" / owner
    original = jobs / args["request_id"]
    (original / "initial-link").unlink()
    (original / "syncing").unlink()
    status(create, args, "syncing")
    assert not linked_to_caller(uri), "an upgrade restored a revoked link while awaiting CLI history"
    append_cli_message(body, "first answer", user=False)
    completed = rpc(create, dict(args, wait_seconds=10, caller_context=context), shared)
    assert not completed.get("isError"), completed
    assert json.loads(completed["content"][0]["text"])["uri"] == uri
    assert json.loads(completed["content"][0]["text"])["status"] == "completed"
    first_cli_turn = json.loads(completed["content"][0]["text"])
    null_optionals = rpc(create, dict(args, project_path=None, caller_context=None), env)
    assert json.loads(null_optionals["content"][0]["text"]) == first_cli_turn
    direct_reply(first_cli_turn, 2, "first answer")
    assert (home / "launches").read_text().splitlines() == ["one turn"]
    assert not linked_to_caller(uri), "CLI transcript recovery undid a manual unlink"
    # A CLI run with a readable reply but no terminal event has no chat-level
    # sync file either. Recreate the state left after an older host removed its
    # cli-unconfirmed status, using the same input in a separate request directory.
    replay = dict(args, request_id=str(uuid.uuid4()))
    legacy_job = jobs / replay["request_id"]
    legacy_job.mkdir()
    for name in ("input", "surface", "dispatch-surface"):
        shutil.copy2(original / name, legacy_job / name)
    (legacy_job / "pending.ndjson").write_text(json.dumps({
        "event": "init", "conversation_id": target, "init": {"cwd": str(project)}}) + "\n")
    observed = status(create, replay, "delivery_unconfirmed")
    assert observed["reply_ref"] == first_cli_turn["reply_ref"]
    assert not linked_to_caller(uri), "an upgrade restored a revoked link without a terminal event"
    assert (home / "launches").read_text().splitlines() == ["one turn"]
    set_fixture_link(uri, True)
    # Repeat the same prompt: an old answer must never complete the new turn.
    follow = "continue_antigravity_session"
    cli_next = dict(args, uri=uri, request_id=str(uuid.uuid4()))
    del cli_next["surface"]
    invalid_review = rpc(create, dict(args, request_id=str(uuid.uuid4()), independent_review=True))
    assert invalid_review.get("isError") and "new desktop" in invalid_review["content"][0]["text"]
    # The requesting Antigravity thread holds a live review in the current Codex thread.
    # Even a plain follow-up must not start a cycle. Existing receipts remain readable.
    review_job = jobs.parents[2] / "CodexTurns/Requests" / target / str(uuid.uuid4())
    review_job.mkdir(parents=True)
    (review_job / "ticket.json").write_text(json.dumps({"prompt": "Inspect", "root": str(project), "independentReview": True}))
    (review_job / "progress.json").write_text(json.dumps({"thread": owner}))
    with (review_job / "worker.lock").open("wb") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        for method, inputs in [(follow, cli_next), (create, dict(first, request_id=str(uuid.uuid4()), independent_review=True))]:
            denied = rpc(method, inputs)
            assert denied.get("isError") and "Return this review" in denied["content"][0]["text"], denied
        assert status(create, args, "completed") == first_cli_turn
    status(follow, cli_next, "syncing")
    append_cli_message(body, cli_next["prompt"], user=True)
    status(follow, cli_next, "syncing")
    blocked = rpc(follow, dict(cli_next, wait_seconds=5, request_id=str(uuid.uuid4())))
    assert blocked.get("isError") and "prior CLI turn" in blocked["content"][0]["text"], blocked
    append_cli_message(body, "second answer", user=False)
    direct_reply(status(follow, cli_next, "completed"), 4, "second answer")
    direct_reply(status(create, args, "completed"), 2, "first answer")
    transcript = json.loads(rpc("read_session", {"uri": uri, "offset": None, "limit": None, "reply_ref": None})["content"][0]["text"])
    assert [m["text"] for m in transcript["messages"]] == [args["prompt"], "intermediate output", "first answer", args["prompt"], "second answer"]
    assert (home / "launches").read_text().splitlines() == ["one turn"] * 2

    desktop = home / ".gemini/antigravity"
    (desktop / "conversations").mkdir(parents=True)
    def check_chat_designer(client, session_id, local_role):
        # Real stdio server, hooks, receipts and history in an isolated home. No
        # window, new Designer session, or cross-client delivery is needed.
        task = "Describe this check."
        if client == "codex":
            hook = dict(session_id=session_id, hook_event_name="UserPromptSubmit", agent_id=None,
                        cwd=str(project), prompt="@concertino " + task, turn_id=str(uuid.uuid4()))
        else:
            hook = dict(conversationId=session_id, workspacePaths=[str(project)], lastUserInput="/concertino " + task,
                        initialNumSteps=1, invocationNum=0)
        result = subprocess.run([exe, "--session-hook", client], input=json.dumps(hook), text=True, capture_output=True,
                                cwd=project, env=shared, timeout=12, check=True)
        event = json.loads(result.stdout)
        msg = (event["hookSpecificOutput"]["additionalContext"] if client == "codex"
               else event["injectSteps"][0]["systemMessage"]["systemMessage"])
        assert "start_ensemble" in msg and "advance_ensemble" in msg and "propose_review" not in msg
        ctx = msg.split("caller_context ")[1].split()[0].rstrip(".")
        req = msg.split("request_id ")[1].split(",")[0]
        def call(tool, *, forms=False, **args):
            packet = dict(jsonrpc="2.0", id=1, method="tools/call", params=dict(name=tool, arguments=args))
            frames = [packet]
            if forms:
                frames.insert(0, dict(jsonrpc="2.0", id=0, method="initialize", params=dict(
                    protocolVersion="2025-11-25", capabilities={"elicitation": {"form": {}}},
                    clientInfo={"name": "codex-mcp-client", "version": "1"})))
            proc = subprocess.run([exe, "--mcp", client], input="".join(json.dumps(p) + "\n" for p in frames), text=True, capture_output=True,
                                  cwd=project, env=shared, timeout=12, check=True)
            replies = [json.loads(line) for line in proc.stdout.splitlines()]
            assert [reply.get("id") for reply in replies] == [p["id"] for p in frames]
            if forms:
                assert "result" in replies[0]
            response = replies[-1]
            assert ctx not in proc.stdout and ctx not in proc.stderr and not response.get("error"), response
            return response["result"]
        plan = f"- [{local_role}] Only this sentence"
        start = dict(caller_context=ctx, goal=task, plan=plan, request_id=req)
        assert call("start_ensemble", **dict(start, goal="Changed")).get("isError")
        result = call("start_ensemble", **start)
        assert "structuredContent" in result, result
        ticket = result["structuredContent"]
        assert ticket["flow"]["designer"] == client and ticket["flow"]["stage"] == "working", result
        assert ticket["cards"][local_role]["task"] == "Only this sentence"
        handle = ticket["handle"]
        assert call("start_ensemble", **start)["structuredContent"]["handle"] == handle
        act = dict(caller_context=ctx, handle=handle)
        assert call("advance_ensemble", action="finish", text="No", **act)["isError"]
        running = call("advance_ensemble", action="next", role=local_role, **act)["structuredContent"]
        assert running["flow"]["steps"][0]["state"] == "running"
        assert call("ensemble_progress", handle=handle)["structuredContent"]["flow"] == running["flow"]
        ready = call("advance_ensemble", action="report", role=local_role, text="Ready", **act)["structuredContent"]
        assert ready["flow"]["stage"] == "summarizing" and ready["cards"][local_role]["result"] == "Ready"
        closed = call("advance_ensemble", action="finish", text="All done", **act)["structuredContent"]
        assert closed["terminal"] and closed["summary"] == "All done"
        assert call("ensemble_progress", handle=handle)["structuredContent"] == closed
        assert "Only this sentence" not in json.dumps(call("ensemble_progress", handle=str(uuid.uuid4()) + handle[36:]))
        assert len(list((home / "Library/Application Support" / domain / "Ensemble/History").glob("*/runs.json"))) == 1
        # Both client hooks may query their own archive without opening a window.
        read = dict(action="history", project=str(project), caller_context=ctx)
        history = call("concertino_query", **read)
        assert history.get("structuredContent", {}).get("items", [{}])[0].get("result") == "All done", history
        assert "colors" in call("concertino_query", action="settings", caller_context=ctx)["structuredContent"]
        assert call("concertino_query", **dict(read, caller_context="bad"))["isError"]
        assert call("concertino_control", **read)["isError"]
        assert call("concertino_query", action="open", target="overview", caller_context=ctx)["isError"]
        assert call("concertino_control", action="network.system", value="off", caller_context=ctx)["isError"]
        def command(args, stdin=None, valid=True):
            proc = subprocess.run([exe, "--cli", *args], text=True, input=stdin, capture_output=True,
                                  cwd=project, env=shared, timeout=15)
            assert (proc.returncode == 0) == valid and ctx not in proc.stdout + proc.stderr, args
            return json.loads(proc.stdout if valid else proc.stderr)
        assert command(["history", "--project", str(project)])["items"] == history["structuredContent"]["items"]
        assert "colors" in command(["-"], '{"action":"settings"}\n')
        assert "error" in command(["projects", "--limit", "0"], valid=False)
        assert "error" in command(["network.system", "--value", "off", "--force", "yes"], valid=False)
        assert "error" in command(["status"], valid=False)
        if client == "codex":
            # A shared MCP connection can advertise forms even when the
            # current thread declines all of them. Exercise a stripped skill
            # mention, the direct user prompt and one local role only.
            def prompt(text):
                event = dict(hook, turn_id=str(uuid.uuid4()), permission_mode="bypassPermissions", prompt=text)
                output = subprocess.check_output([exe, "--session-hook", client], input=json.dumps(event),
                                                 text=True, cwd=project, env=shared, timeout=12)
                return json.loads(output)["hookSpecificOutput"]["additionalContext"]
            assert ctx in prompt(task)
            pending = call("start_ensemble", forms=True, **dict(start, request_id=str(uuid.uuid4())))["structuredContent"]
            assert pending["flow"]["stage"] == "confirming" and pending["confirmation"] == "reply"
            assert "confirmation" not in call("ensemble_progress", handle=pending["handle"])["structuredContent"]
            args = dict(caller_context=ctx, handle=pending["handle"])
            challenge = call("advance_ensemble", forms=True, action="next", role=local_role, **args)
            assert challenge["structuredContent"]["flow"] == pending["flow"]
            assert challenge["structuredContent"]["confirmation"] == "reply"
            text = challenge["content"][0]["text"]
            reply = next(line for line in text.splitlines() if line.startswith("Confirm and run "))
            assert reply not in json.dumps(challenge["structuredContent"]) and "Next action:" not in text
            answer = prompt(reply)
            assert "advance_ensemble" in answer and "start_ensemble" not in answer and reply not in answer
            running = call("advance_ensemble", forms=True, action="next", role=local_role, **args)["structuredContent"]
            assert running["flow"]["steps"][0]["state"] == "running"
            assert call("advance_ensemble", action="stop", **args)["structuredContent"]["terminal"]

    native_id, project_id = str(uuid.uuid4()), str(uuid.uuid4())
    name = "concertino-" + project_id
    (config / (project_id + ".json")).write_text(json.dumps({"id": project_id, "sidecar": {"sidecarId": name},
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
    bridge = bundle / "Contents/Resources/Probe/DesktopSidecar.py"
    runtime["CONCERTINO_SIDECAR_REVISION"] = hashlib.sha256(bridge.read_bytes()).hexdigest()
    installer = [sys.executable, bridge, "install", project_id, "--folder", str(project)]
    process = subprocess.Popen([sys.executable, bridge, "serve", project_id], env=runtime)
    try:
        for _ in range(100):
            if (data / "concertino-turns/ready.json").exists():
                break
            time.sleep(0.05)
        native_uri = "concertino://session/antigravity/" + native_id
        second = {"model": "gemini-4-neon-high", "request_id": str(uuid.uuid4()), "prompt": "What did we discuss?", "uri": native_uri, "wait_seconds": 10}
        online = subprocess.run(installer, env=runtime, capture_output=True, text=True, timeout=20)
        assert online.returncode == 0 and "Enabled" in online.stdout, online
        check_chat_designer("codex", owner, "Worker")
        # Recover an old catalog-only failure, then a new preflight failure, all under one ID.
        queue = data / "concertino-turns"
        old_ticket = queue / (owner + "_" + first["request_id"])
        old_ticket.with_suffix(".claimed").write_text("{}")
        old_ticket.with_suffix(".result").write_text(json.dumps({"error":
            "Command '[" + repr(str(cli)) + ", 'models']' returned non-zero exit status 7."}))
        (home / "catalog-offline").touch()
        failure = rpc(create, dict(first, wait_seconds=0))
        if not failure.get("isError"):
            assert json.loads(failure["content"][0]["text"])["status"] == "running"
            error = home / "Library/Application Support" / domain / "AgentTurns/Requests" / owner / first["request_id"] / "error"
            for _ in range(150):
                if error.exists():
                    break
                time.sleep(.05)
            assert error.exists(), "worker did not record its failure"
            failure = rpc(create, dict(first, wait_seconds=0))
        assert failure.get("isError") and "Retry this same request" in failure["content"][0]["text"], failure
        assert not (home / "desktop-launches").exists()
        for name, arguments in [(create, first), ("continue_antigravity_session", second)]:
            for _ in range(2):
                result = rpc(name, arguments)
                assert not result.get("isError"), result
                turn = json.loads(result["content"][0]["text"])
                assert (turn["uri"], turn["surface"], turn["project_id"], turn["status"]) == (native_uri, "desktop", project_id, "completed"), turn
                assert turn["observed_model"] == "Gemini 4 Neon (High)"
                direct_reply(turn, 1 if name == create else 3, "answer")
        from CodexWorkflowChecks import check_reverse
        check_reverse(exe, env, home, project, native_uri)
        assert rpc(create, dict(first, effort="low"))["isError"]
        assert (home / "catalog-queries").read_text().splitlines() == ["models"] * 2
        # Once dispatch has begun even a catalog-like error must never cause another send.
        guard_id = str(uuid.uuid4())
        guarded = queue / (owner + "_" + guard_id)
        guarded.with_suffix(".output").write_text("partial")
        guarded.with_suffix(".result").write_text(json.dumps({"error": "Delivery uncertain"}))
        guarded_failure = rpc(create, dict(first, request_id=guard_id))
        assert guarded_failure.get("isError") and "Delivery uncertain" in guarded_failure["content"][0]["text"]
        invalid = rpc(create, dict(first, effort="max", request_id=str(uuid.uuid4())))
        assert invalid["isError"] and "variant unavailable" in invalid["content"][0]["text"]
        transcript = json.loads(rpc("read_session", {"uri": native_uri})["content"][0]["text"])
        assert [m["text"] for m in transcript["messages"]] == [first["prompt"], "answer", second["prompt"], "answer"]
        assert (home / "desktop-launches").read_text().splitlines() == ["new-conversation", "send-message"]
        check_chat_designer("antigravity", native_id, "Composer")
        # A desktop index entry remains authoritative while the body is missing.
        native_body = desktop / "conversations" / (native_id + ".db")
        delayed = native_body.with_suffix(".delayed")
        native_body.rename(delayed)
        missing = dict(second, request_id=str(uuid.uuid4()), prompt="After sync")
        try:
            failed = rpc(follow, missing)
            assert failed.get("isError") and "desktop transcript" in failed["content"][0]["text"], failed
            assert rpc(follow, dict(missing, surface="cli")).get("isError")
            assert (home / "launches").read_text().splitlines() == ["one turn"] * 2
        finally:
            delayed.rename(native_body)
        # An older version may have pinned CLI before launching anything.
        support = home / "Library/Application Support" / domain / "AgentTurns/Requests" / owner
        (support / missing["request_id"] / "surface").write_text("cli")
        assert status(follow, missing, "completed")["surface"] == "desktop"
        assert (support / missing["request_id"] / "surface").read_text() == "desktop"

        uncertain = dict(missing, request_id=str(uuid.uuid4()))
        old_job = support / uncertain["request_id"]
        old_job.mkdir()
        (old_job / "surface").write_text("cli")
        (old_job / "pending.ndjson").touch()
        failed = rpc(follow, uncertain)
        assert failed.get("isError") and "earlier version" in failed["content"][0]["text"], failed
        assert (home / "launches").read_text().splitlines() == ["one turn"] * 2

        # Simulate selecting Medium in the native UI immediately before this message.
        (home / "manual-model").write_text("Gemini 4 Neon (Medium)")
        changed = dict(second, model="gemini-4-neon", effort="medium", prompt="After manual switch", request_id=str(uuid.uuid4()))
        assert status(follow, changed, "completed")["observed_model"] == "Gemini 4 Neon (Medium)"
        (home / "manual-model").unlink()
        fallback = rpc("continue_antigravity_session", dict(second, request_id=str(uuid.uuid4()), prompt="simulate fallback"))
        assert fallback["isError"] and "Gemini 4 Carbon (Low)" in fallback["content"][0]["text"]

        # Stop the sidecar after delivery but before the native session becomes idle.
        offline_turn = dict(second, prompt="disconnect test", request_id=str(uuid.uuid4()))
        status(follow, offline_turn, "running")
        queue = data / "concertino-turns"
        assert (queue / (owner + "_" + offline_turn["request_id"] + ".result")).exists()
        process.terminate()
        process.wait(timeout=5)
        stale = subprocess.run(installer, env=runtime, capture_output=True, text=True, timeout=20)
        assert stale.returncode == 2 and "Configuration saved" in stale.stdout and "Enabled" not in stale.stdout, stale
        before = (home / "desktop-launches").read_text()
        for attempt in [offline_turn, dict(second, request_id=str(uuid.uuid4()), prompt="While offline")]:
            result = rpc(follow, dict(attempt, wait_seconds=5))
            assert result.get("isError") and "offline" in result["content"][0]["text"], result
        process = subprocess.Popen([sys.executable, bridge, "serve", project_id], env=runtime)
        with sqlite3.connect(desktop / "conversation_summaries.db") as db:
            db.execute("UPDATE conversation_summaries SET status='CASCADE_RUN_STATUS_IDLE' WHERE conversation_id=?", (native_id,))
        status(follow, offline_turn, "completed")
        assert (home / "desktop-launches").read_text() == before

        # The CLI mirror explicitly describes a desktop chat, even before Desktop indexes it.
        desktop_index = desktop / "conversation_summaries.db"
        cli_index = root / "conversation_summaries.db"
        with sqlite3.connect(desktop_index) as db:
            db.execute("DELETE FROM conversation_summaries WHERE conversation_id=?", (native_id,))
            db.execute("ALTER TABLE conversation_summaries RENAME COLUMN source TO old_source")
            db.execute("ALTER TABLE conversation_summaries ADD COLUMN app_data_dir")
        with sqlite3.connect(cli_index) as db:
            db.execute("INSERT INTO conversation_summaries VALUES (?, 'native mirror', '[]', datetime('now'), ?, 'antigravity')", (native_id, project_id))
        recovered = dict(second, request_id=str(uuid.uuid4()), prompt="Read the final reply 👩🏽‍💻")
        wrong = rpc(follow, dict(recovered, surface="cli"))
        assert wrong.get("isError") and "desktop surface" in wrong["content"][0]["text"], wrong
        waiting = rpc(follow, recovered)
        assert waiting.get("isError") and "Retry this same request" in waiting["content"][0]["text"], waiting
        with sqlite3.connect(cli_index) as db:
            db.execute("UPDATE conversation_summaries SET app_data_dir=NULL WHERE conversation_id=?", (native_id,))
        unknown = rpc(follow, recovered)
        assert unknown.get("isError") and "origin has not synced" in unknown["content"][0]["text"], unknown
        assert (home / "desktop-launches").read_text() == before
        assert (home / "launches").read_text().splitlines() == ["one turn"] * 2

        # Once an older native schema supplies the data directory, the same request can safely resume.
        with sqlite3.connect(desktop_index) as db:
            db.execute("INSERT INTO conversation_summaries VALUES (?, 'native', '[]', datetime('now'), ?, '', '', 'CASCADE_RUN_STATUS_IDLE', 0, 'antigravity')", (native_id, project_id))
        with sqlite3.connect(cli_index) as db:
            db.execute("UPDATE conversation_summaries SET app_data_dir='antigravity-cli' WHERE conversation_id=?", (native_id,))
        conflict = rpc(follow, recovered)
        assert conflict.get("isError") and "origin has not synced" in conflict["content"][0]["text"], conflict
        assert (home / "desktop-launches").read_text() == before
        with sqlite3.connect(cli_index) as db:
            db.execute("UPDATE conversation_summaries SET app_data_dir='antigravity' WHERE conversation_id=?", (native_id,))
        for i in range(120):
            append_cli_message(native_body, f"Message {i} 👨‍👧 " + "字" * 120, user=i % 2 == 0)
        turn = status(follow, recovered, "completed")
        assert turn["surface"] == "desktop" and turn["reply_offset"] > 10000
        page = json.loads(rpc("read_session", {"uri": native_uri, "offset": turn["reply_offset"]})["content"][0]["text"])
        direct_reply(turn, page["total_messages"] - 1, "answer")
        direct_reply(status(create, first, "completed"), 1, "answer")
        assert (home / "desktop-launches").read_text() == before + "send-message\n"
        long_request = dict(second, request_id=str(uuid.uuid4()), prompt="Long reply")
        long_turn = status(follow, long_request, "completed")
        assert long_turn["reply_length"] == 16500
        def read_page(offset, limit):
            result = rpc("read_session", {"uri": native_uri, "offset": offset, "limit": limit})
            return json.loads(result["content"][0]["text"])
        head = read_page(long_turn["reply_offset"], 16000)
        tail = read_page(head["next_offset"], 500)
        assert head["messages"][0]["text"] + tail["messages"][0]["text"] == "🎵" * 16500
        assert tail["messages"][0]["character_offset"] == 16000

        # Receipts from earlier releases remain replayable without sending again.
        old_receipt = support / recovered["request_id"] / "receipt.json"
        legacy = json.loads(old_receipt.read_text())
        del legacy["replyOffset"], legacy["replyLength"], legacy["replyRef"]
        old_receipt.write_text(json.dumps(legacy))
        replay = status(follow, recovered, "completed")
        assert replay["uri"] == native_uri and "reply_offset" not in replay
        assert (home / "desktop-launches").read_text() == before + "send-message\n" * 2
        desktop_held = dict(second, request_id=str(uuid.uuid4()), prompt="Hold desktop sender")
        cli_held = dict(cli_next, request_id=str(uuid.uuid4()), prompt="Hold CLI after result")
        for request in (desktop_held, cli_held):
            delivered = status(follow, request, "completed")
            assert delivered["uri"] == request["uri"] and delivered == status(follow, request, "completed")
        queued = dict(second, request_id=str(uuid.uuid4()), prompt="Next queued turn")
        assert status(follow, queued, "completed")["uri"] == native_uri
        assert (home / "desktop-launches").read_text() == before + "send-message\n" * 4
        assert (home / "launches").read_text().splitlines() == ["one turn"] * 3

        def wait_for(condition, description, timeout=8):
            end = time.monotonic() + timeout
            while time.monotonic() < end:
                if condition():
                    return
                time.sleep(0.05)
            raise AssertionError(description)

        def restart_sidecar(project_id, overrides=None, acknowledgement_timeout=30):
            nonlocal process
            process.terminate()
            process.wait(timeout=5)
            sidecar_env = dict(runtime, **(overrides or {}))
            code = "import runpy, sys; runpy.run_path(sys.argv[1])['serve'](sys.argv[2], acknowledgement_timeout=float(sys.argv[3]))"
            process = subprocess.Popen([sys.executable, "-c", code, bridge, project_id, str(acknowledgement_timeout)], env=sidecar_env)
            worker_queue = Path(sidecar_env["ANTIGRAVITY_EXECUTABLE_DATA_DIR"]) / "concertino-turns"
            lock, ready = worker_queue / "worker.lock", worker_queue / "ready.json"
            wait_for(lambda: lock.exists() and lock.read_text() == str(process.pid)
                     and ready.exists() and json.loads(ready.read_text())["pid"] == process.pid,
                     "sidecar did not restart")

        with sqlite3.connect(desktop_index) as db:
            db.execute("UPDATE conversation_summaries SET status='CASCADE_RUN_STATUS_RUNNING' WHERE conversation_id=?", (native_id,))
        revoked = dict(second, request_id=str(uuid.uuid4()), prompt="Unlink while waiting")
        launches = (home / "desktop-launches").read_text()
        status(follow, revoked, "running", wait_seconds=1)
        set_fixture_link(native_uri, False)
        with sqlite3.connect(desktop_index) as db:
            db.execute("UPDATE conversation_summaries SET status='CASCADE_RUN_STATUS_IDLE' WHERE conversation_id=?", (native_id,))
        revoked_job = support / revoked["request_id"]
        wait_for(lambda: not (revoked_job / "ticket.json").exists(), "revoked worker did not exit")
        assert "no longer linked" in (revoked_job / "error").read_text()
        assert not any(queue.glob(owner + "_" + revoked["request_id"] + ".*"))
        assert (home / "desktop-launches").read_text() == launches
        assert rpc(follow, revoked).get("isError")
        set_fixture_link(native_uri, True)

        canceled_id = str(uuid.uuid4())
        restart_sidecar(project_id, {"FIXTURE_NEW_DESKTOP_ID": canceled_id})
        canceled = dict(first, request_id=str(uuid.uuid4()), prompt="Cancel before first token")
        end = status(create, canceled, "ended_without_reply")
        assert end["uri"] == "concertino://session/antigravity/" + canceled_id and linked_to_caller(end["uri"])
        assert status(create, canceled, "ended_without_reply") == end

        mismatch_id = str(uuid.uuid4())
        restart_sidecar(project_id, {"FIXTURE_NEW_DESKTOP_ID": mismatch_id})
        mismatch = dict(first, request_id=str(uuid.uuid4()), prompt="desktop fallback")
        mismatch_uri = "concertino://session/antigravity/" + mismatch_id
        assert rpc(create, mismatch).get("isError")
        assert linked_to_caller(mismatch_uri)
        set_fixture_link(mismatch_uri, False)
        assert rpc(create, mismatch).get("isError")
        assert not linked_to_caller(mismatch_uri), "retry after a model mismatch restored a revoked link"
        assert (home / "desktop-launches").read_text() == launches + "new-conversation\n" * 2
        restart_sidecar(project_id)
        print("Unlink during idle wait, CLI sync and model mismatch, and first-turn cancellation passed.")

        with sqlite3.connect(desktop_index) as db:
            db.execute("UPDATE conversation_summaries SET status='CASCADE_RUN_STATUS_RUNNING' WHERE conversation_id=?", (native_id,))
        busy = dict(second, request_id=str(uuid.uuid4()), prompt="Follow after desktop is idle", wait_seconds=1)
        launches = (home / "desktop-launches").read_text()
        status(follow, busy, "running")
        assert not (queue / (owner + "_" + busy["request_id"] + ".request")).exists()
        assert (home / "desktop-launches").read_text() == launches
        with sqlite3.connect(desktop_index) as db:
            db.execute("BEGIN EXCLUSIVE")
            db.execute("UPDATE conversation_summaries SET status='CASCADE_RUN_STATUS_IDLE' WHERE conversation_id=?", (native_id,))
            # Let a poll arrive while Desktop is writing the updated index.
            time.sleep(0.8)
        turn = status(follow, dict(busy, wait_seconds=8), "completed")
        page = read_page(turn["reply_offset"], 500)
        assert page["messages"][0]["text"] == "answer", page
        assert (home / "desktop-launches").read_text() == launches + "send-message\n"

        # A long native turn keeps running after the dispatch lock is released.
        slow = dict(second, request_id=str(uuid.uuid4()), prompt="Wait for a slow desktop reply")
        slow_job = support / slow["request_id"]
        status(follow, slow, "running", wait_seconds=17)
        def worker_released():
            with (slow_job / "worker.lock").open("rb") as lock:
                try:
                    fcntl.flock(lock, fcntl.LOCK_SH | fcntl.LOCK_NB)
                    return True
                except BlockingIOError:
                    return False
        wait_for(worker_released, "the observer kept the dispatch lock")
        assert (slow_job / "desktop-id").read_text() == native_id
        launches = (home / "desktop-launches").read_text()
        status(follow, slow, "running", wait_seconds=0)
        before_poll = time.monotonic()
        status(follow, slow, "running", wait_seconds=2)
        assert time.monotonic() - before_poll >= 1.8, "an active observer caused an immediate polling loop"
        with sqlite3.connect(desktop_index) as db:
            db.execute("UPDATE conversation_summaries SET status='CASCADE_RUN_STATUS_IDLE' WHERE conversation_id=?", (native_id,))
        wait_for(lambda: (slow_job / "syncing").read_bytes() == b"", "native status did not switch to syncing", timeout=16)
        status(follow, slow, "syncing", wait_seconds=0)
        dispatch = queue / (owner + "_" + slow["request_id"])
        dispatch.with_suffix(".result").unlink()
        dispatch.with_suffix(".output").unlink()
        blocked = rpc(follow, dict(second, request_id=str(uuid.uuid4()), prompt="Wait for the original turn", wait_seconds=5))
        assert blocked.get("isError") and "awaiting confirmation" in blocked["content"][0]["text"], blocked
        with sqlite3.connect(desktop_index) as db:
            saved_summary = db.execute("SELECT * FROM conversation_summaries WHERE conversation_id=?", (native_id,)).fetchone()
            db.execute("DELETE FROM conversation_summaries WHERE conversation_id=?", (native_id,))
        status(follow, slow, "syncing", wait_seconds=2)
        with sqlite3.connect(desktop_index) as db:
            db.execute("INSERT INTO conversation_summaries VALUES (" + ",".join("?" for _ in saved_summary) + ")", saved_summary)
            db.execute("UPDATE conversation_summaries SET not_fully_idle=0 WHERE conversation_id=?", (native_id,))
        # No caller polls after the reply becomes available.
        wait_for(lambda: (slow_job / "receipt.json").exists(), "the long desktop turn never published its receipt", timeout=18)
        reply = status(follow, slow, "completed")
        assert read_page(reply["reply_offset"], 500)["messages"][0]["text"] == "answer"
        wait_for(lambda: not (slow_job / "ticket.json").exists(), "the finished observer did not exit")
        # Reopen the same journal as a fresh worker with only the original ID and
        # cursor, as after a crash before the final reply was recorded.
        (slow_job / "receipt.json").unlink()
        (slow_job / "desktop-reply.json").unlink()
        assert status(follow, slow, "completed") == reply
        assert (home / "desktop-launches").read_text() == launches

        interrupted = dict(second, request_id=str(uuid.uuid4()), prompt="Cancel before first token")
        end = status(follow, interrupted, "ended_without_reply")
        assert end["uri"] == native_uri and "reply_ref" not in end
        assert status(follow, interrupted, "ended_without_reply") == end
        assert (home / "desktop-launches").read_text() == launches + "send-message\n"
        # Simulate a crash after the terminal receipt commit and before ownership cleanup.
        guard_file = support.parents[1] / "Locks" / ("chat-" + native_id) / "desktop-pending.json"
        guard_file.write_text(json.dumps(dict(project=project_id, owner=owner, request=interrupted["request_id"])))
        unproven = dict(second, request_id=str(uuid.uuid4()), prompt="Wait for native termination evidence")
        status(follow, unproven, "running", wait_seconds=1)
        unproven_job = support / unproven["request_id"]
        wait_for(lambda: (unproven_job / "desktop-id").exists(), "new turn remained blocked after confirmed cancellation")
        starts = (home / "desktop-launches").read_text()
        assert starts == launches + "send-message\n" * 2
        status(follow, unproven, "running", wait_seconds=1)
        assert not (unproven_job / "receipt.json").exists()
        # Data synced later inserts the ending immediately after our sidecar input.
        with sqlite3.connect(native_body) as db:
            idx = db.execute("SELECT MAX(idx) FROM steps").fetchone()[0]
            db.execute("UPDATE steps SET step_type=15, status=12 WHERE idx=?", (idx - 2,))
        assert status(follow, unproven, "ended_without_reply")["uri"] == native_uri
        assert (home / "desktop-launches").read_text() == starts

        replacement = str(uuid.uuid4())
        restart_sidecar(project_id, {"FIXTURE_NEW_DESKTOP_ID": replacement})
        pending = dict(first, request_id=str(uuid.uuid4()), prompt="Wait to rebind", wait_seconds=2)
        status(create, pending, "running")
        pending_job = support / pending["request_id"]
        wait_for(lambda: (pending_job / "desktop-id").exists(), "the old project did not acknowledge creation")
        assert (pending_job / "desktop-id").read_text() == replacement
        rebound_project, rebound_chat = str(uuid.uuid4()), str(uuid.uuid4())
        rebound_sidecar = "concertino-" + rebound_project
        rebound_data = desktop / "sidecar_data" / rebound_sidecar / "data"
        rebound_data.mkdir(parents=True)
        (config / (rebound_project + ".json")).write_text(json.dumps({"id": rebound_project, "sidecar": {"sidecarId": rebound_sidecar},
            "projectResources": {"resources": [{"folderUri": project.as_uri()}]}}))
        settings = config.parent / "config.json"
        original_settings = settings.read_bytes()
        settings.write_text(json.dumps({"sidecars": {rebound_sidecar: {"enabled": True, "projectId": rebound_project}}}))
        restart_sidecar(rebound_project, {"FIXTURE_NEW_DESKTOP_ID": rebound_chat, "FIXTURE_PROJECT_ID": rebound_project,
                                         "ANTIGRAVITY_EXECUTABLE_DATA_DIR": str(rebound_data)})
        wait_for(lambda: (pending_job / "error").exists(), "original worker did not stop")
        assert rpc(create, pending)["isError"]
        for legacy in [False, True]:
            if legacy:
                (pending_job / "desktop-project").unlink()
            blocked = rpc(create, pending)
            assert blocked["isError"] and "original Antigravity project" in blocked["content"][0]["text"], blocked
            assert replacement in blocked["content"][0]["text"], blocked
            assert not list((rebound_data / "concertino-turns").glob(owner + "_" + pending["request_id"] + ".*"))
        with sqlite3.connect(desktop_index) as db:
            assert db.execute("SELECT COUNT(*) FROM conversation_summaries WHERE conversation_id IN (?, ?)",
                              (replacement, rebound_chat)).fetchone()[0] == 1

        settings.write_bytes(original_settings)
        restart_sidecar(project_id, {"FIXTURE_NEW_DESKTOP_ID": str(uuid.uuid4())}, acknowledgement_timeout=6)
        hung = dict(second, request_id=str(uuid.uuid4()), prompt="Stall before acknowledgement", wait_seconds=0)
        # This fixture appends the native reply without model metadata after the sender exits.
        hung.pop("model")
        waiting = rpc(follow, hung)
        assert not waiting.get("isError") and json.loads(waiting["content"][0]["text"])["status"] == "running", waiting
        hung_dispatch = queue / (owner + "_" + hung["request_id"])
        wait_for(lambda: hung_dispatch.with_suffix(".output").exists(), "the never-acknowledged send did not start")
        other = dict(first, request_id=str(uuid.uuid4()), prompt="Independent new chat", wait_seconds=12, independent_review=True)
        assert rpc(create, dict(other, surface="cli"))["isError"]
        other_dispatch = queue / (owner + "_" + other["request_id"])
        with ThreadPoolExecutor(max_workers=1) as pool:
            next_chat = pool.submit(rpc, create, other)
            wait_for(lambda: other_dispatch.with_suffix(".request").exists(), "second chat was not queued")
            assert not hung_dispatch.with_suffix(".result").exists(), "test did not exercise a queued chat during the stall"
            response = next_chat.result()
        assert not response.get("isError"), response
        completed = json.loads(response["content"][0]["text"])
        assert completed["status"] == "completed" and completed["uri"] != native_uri, completed
        assert status(create, other, "completed") == completed
        assert rpc(create, dict(other, independent_review=False))["isError"]
        review = json.loads(rpc("read_session", {"uri": completed["uri"]})["content"][0]["text"])
        assert review["messages"][0]["text"].startswith("Independent review · Independent new chat")
        assert "delegate to any agent" in review["messages"][0]["text"]
        direct_reply(completed, 1, "answer")
        assert hung_dispatch.with_suffix(".claimed").exists() and hung_dispatch.with_suffix(".output").exists()
        assert json.loads(hung_dispatch.with_suffix(".result").read_text())["deliveryUncertain"] is True
        launches = (home / "desktop-launches").read_text()
        for _ in range(2):
            failed = rpc(follow, dict(hung, wait_seconds=4))
            assert failed["isError"] and "Delivery is uncertain" in failed["content"][0]["text"], failed
        after_hung = dict(second, request_id=str(uuid.uuid4()), prompt="Continue after recovered delivery", wait_seconds=5)
        still_pending = rpc(follow, after_hung)
        assert still_pending["isError"] and "awaiting confirmation" in still_pending["content"][0]["text"], still_pending
        assert (home / "desktop-launches").read_text() == launches

        # Desktop can finish the turn even after its sender exits without a receipt.
        recovered_text = "Reply delivered without an acknowledgement"
        append_cli_message(native_body, recovered_text, user=False)
        recovered_hung = status(follow, hung, "completed")
        assert read_page(recovered_hung["reply_offset"], 500)["messages"][0]["text"] == recovered_text
        assert status(follow, hung, "completed") == recovered_hung
        assert (home / "desktop-launches").read_text() == launches
        assert status(follow, after_hung, "completed")["uri"] == native_uri
        assert (home / "desktop-launches").read_text().splitlines() == launches.splitlines() + ["send-message"]
        launches = (home / "desktop-launches").read_text()

        fast = dict(second, request_id=str(uuid.uuid4()), prompt="Exit before acknowledgement")
        recovered_fast = status(follow, fast, "completed")
        assert read_page(recovered_fast["reply_offset"], 500)["messages"][0]["text"] == "Native reply from the sender that exited early"
        fast_dispatch = queue / (owner + "_" + fast["request_id"])
        outcome = json.loads(fast_dispatch.with_suffix(".result").read_text())
        assert outcome["exitCode"] == 1 and outcome["deliveryUncertain"] is True
        # Emulate an older sidecar's durable terminal record for this same dispatch.
        fast_job = support / fast["request_id"]
        (fast_job / "receipt.json").unlink()
        (fast_job / "desktop-reply.json").unlink()
        fast_dispatch.with_suffix(".result").write_text(json.dumps({"exitCode": 1}))
        fast_dispatch.with_suffix(".claimed").unlink()
        assert status(follow, fast, "completed") == recovered_fast
        assert (home / "desktop-launches").read_text() == launches + "send-message\n"

        # Desktop accepted this prompt before the sidecar lost its acknowledgement.
        # A temporary change in the conversation index must not reroute either a new
        # journal or a legacy request whose only delivery evidence is in the queue.
        migrating = dict(uri=native_uri, request_id=str(uuid.uuid4()), prompt="Origin changes before acknowledgement", wait_seconds=5)
        failed = rpc(follow, migrating)
        assert failed.get("isError") and "Delivery is uncertain" in failed["content"][0]["text"], failed
        migration_job = support / migrating["request_id"]
        dispatch_surface = migration_job / "dispatch-surface"
        assert dispatch_surface.read_text() == "desktop" and not (migration_job / "desktop-id").exists()
        old_cli_launches = (home / "launches").read_text()
        old_desktop_launches = (home / "desktop-launches").read_text()
        with sqlite3.connect(desktop_index) as db:
            native_summary = db.execute("SELECT * FROM conversation_summaries WHERE conversation_id=?", (native_id,)).fetchone()
            db.execute("DELETE FROM conversation_summaries WHERE conversation_id=?", (native_id,))
        with sqlite3.connect(cli_index) as db:
            db.execute("UPDATE conversation_summaries SET app_data_dir='antigravity-cli' WHERE conversation_id=?", (native_id,))
        for reason in ("already dispatched on another surface", "An earlier version attempted this request"):
            rejected = rpc(follow, migrating)
            assert rejected.get("isError") and reason in rejected["content"][0]["text"], rejected
            dispatch_surface.unlink(missing_ok=True)
        pending_cli = rpc(follow, dict(migrating, request_id=str(uuid.uuid4())))
        assert pending_cli.get("isError") and "earlier desktop turn" in pending_cli["content"][0]["text"], pending_cli
        assert (home / "launches").read_text() == old_cli_launches
        assert (home / "desktop-launches").read_text() == old_desktop_launches
        with sqlite3.connect(desktop_index) as db:
            db.execute("INSERT INTO conversation_summaries VALUES (" + ",".join("?" for _ in native_summary) + ")", native_summary)
        with sqlite3.connect(cli_index) as db:
            db.execute("UPDATE conversation_summaries SET app_data_dir='antigravity' WHERE conversation_id=?", (native_id,))
        migration_reply = "Original desktop reply after its index returned"
        append_cli_message(native_body, migration_reply, user=False)
        repaired = status(follow, migrating, "completed")
        response = rpc("read_session", {"uri":native_uri, "reply_ref":repaired["reply_ref"]})
        assert json.loads(response["content"][0]["text"])["messages"][0]["text"] == migration_reply
        assert (home / "desktop-launches").read_text() == old_desktop_launches
        assert (home / "launches").read_text() == old_cli_launches

        mirror = root / "conversations" / native_body.name
        shutil.copy2(native_body, mirror)
        earlier = "An earlier user turn synced after the reply. " * 4
        with sqlite3.connect(mirror) as db:
            db.execute("UPDATE steps SET idx = -idx")
            db.execute("UPDATE steps SET idx = 10 - idx")
            db.execute("INSERT INTO steps(idx, step_payload) VALUES (0, ?)", (bytes(field(19, field(3, field(1, earlier)))),))
        append_cli_message(mirror, "A newly synced assistant message", user=False)
        whole = read_page(0, 500)
        assert whole["messages"][0]["text"] == earlier
        # Use the reference from before sync. Both pages must stay within the one reply.
        def read_ref(offset, limit):
            response = rpc("read_session", {"uri": native_uri, "reply_ref": long_turn["reply_ref"], "offset": offset, "limit": limit})
            assert not response.get("isError"), response
            return json.loads(response["content"][0]["text"])
        head = read_ref(0, 16000)
        tail = read_ref(head["next_offset"], 1000)
        assert head["next_offset"] == 16000 and "next_offset" not in tail
        assert head["messages"][0]["text"] + tail["messages"][0]["text"] == "🎵" * 16500
        replay = status(follow, long_request, "completed")
        assert replay["reply_ref"] == long_turn["reply_ref"]
        assert replay["reply_offset"] == long_turn["reply_offset"] + len(earlier)
        old_long_receipt = support / long_request["request_id"] / "receipt.json"
        legacy = json.loads(old_long_receipt.read_text())
        del legacy["replyRef"]
        old_long_receipt.write_text(json.dumps(legacy))
        assert status(follow, long_request, "completed") == replay
        # A higher-ranked partial mirror can omit the confirmed reply entirely.
        with sqlite3.connect(mirror) as db:
            db.execute("DELETE FROM steps WHERE idx NOT IN (0, (SELECT MAX(idx) FROM steps))")
        assert read_page(0, 500)["messages"][0]["text"] == first["prompt"]
        assert read_ref(16000, 1000)["messages"][0]["text"] == "🎵" * 500
        fallback = status(follow, long_request, "completed")
        assert fallback["reply_ref"] == long_turn["reply_ref"] and fallback["reply_offset"] == long_turn["reply_offset"]
        assert (home / "desktop-launches").read_text() == old_desktop_launches

        # A mirror can be ranked ahead at send time, yet the next reply first lands in the native CLI body.
        cli_mirror = desktop / "conversations" / body.name
        shutil.copy2(body, cli_mirror)
        with sqlite3.connect(cli_mirror) as db:
            db.execute("UPDATE steps SET idx = -idx")
            db.execute("UPDATE steps SET idx = 100 - idx")
        append_cli_message(cli_mirror, "Unrelated mirror tail", user=False)
        distinct = dict(cli_next, request_id=str(uuid.uuid4()), prompt="CLI reply missing from mirror")
        delivered = status(follow, distinct, "completed")
        result = rpc("read_session", {"uri":uri, "reply_ref":delivered["reply_ref"]})
        assert json.loads(result["content"][0]["text"])["messages"][0]["text"] == "Confirmed response in native CLI history"
        assert status(follow, distinct, "completed") == delivered
        distinct_job = support / distinct["request_id"]
        (distinct_job / "receipt.json").unlink()
        with sqlite3.connect(cli_mirror) as db:
            (old_cursor,) = db.execute("SELECT MAX(idx) FROM steps").fetchone()
        (distinct_job / "cli-baseline.json").write_text(json.dumps(old_cursor))
        assert status(follow, distinct, "completed") == delivered

        no_final = dict(cli_next, request_id=str(uuid.uuid4()), prompt="CLI exits before final result")
        waiting = status(follow, no_final, "delivery_unconfirmed")
        assert waiting["uri"] == uri and "reply_ref" not in waiting
        zero_wait = rpc(follow, dict(no_final, wait_seconds=0))
        assert json.loads(zero_wait["content"][0]["text"]) == waiting, zero_wait
        with sqlite3.connect(cli_index) as db:
            db.execute("UPDATE conversation_summaries SET app_data_dir='antigravity', project_id=? WHERE conversation_id=?", (project_id, target))
        blocked_desktop = rpc(follow, dict(uri=uri, request_id=str(uuid.uuid4()), prompt="Wait for prior CLI", wait_seconds=5))
        assert blocked_desktop.get("isError") and "prior CLI turn" in blocked_desktop["content"][0]["text"], blocked_desktop
        with sqlite3.connect(cli_index) as db:
            db.execute("UPDATE conversation_summaries SET app_data_dir='antigravity-cli', project_id='fixture-project' WHERE conversation_id=?", (target,))
        assert (home / "desktop-launches").read_text() == old_desktop_launches
        observed_text = "Reply visible in history without a final CLI result"
        append_cli_message(body, observed_text, user=False)
        observed = status(follow, no_final, "delivery_unconfirmed")
        result = rpc("read_session", {"uri":uri, "reply_ref":observed["reply_ref"]})
        assert json.loads(result["content"][0]["text"])["messages"][0]["text"] == observed_text
        assert status(follow, no_final, "delivery_unconfirmed") == observed
        with (support / no_final["request_id"] / "pending.ndjson").open("a") as log:
            log.write(json.dumps({"event": "result", "result": {
                "conversation_id": target, "status": "SUCCESS", "response": observed_text}}) + "\n")
        confirmed = status(follow, no_final, "completed")
        assert confirmed["reply_ref"] == observed["reply_ref"]
        assert (home / "launches").read_text() == old_cli_launches + "one turn\n" * 2
        print("Busy-chat attribution, rebinding, missing acknowledgements, and stable reply reads after sync passed.")
    finally:
        (home / "release-senders").touch()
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
        print("Workflow origin, disconnect/replay, direct and paged replies, transcript sync, model selection and caller binding checks passed.")
