"""Exercise the Antigravity-to-Codex MCP path inside WorkflowChecks' private fixture."""
import fcntl
import json
import os
import plistlib
import signal
import sqlite3
import subprocess
import sys
import time
import traceback
import uuid
from pathlib import Path


def fake_app_server():
    assert sys.argv[1:] == ["app-server"]
    assert "CODEX_THREAD_ID" not in os.environ
    project = Path.cwd().resolve()
    home = Path(os.environ["CFFIXED_USER_HOME"])
    assert project == home / "project" and Path(os.environ["CODEX_HOME"]) == home / ".codex"
    state_file = home / "codex-test-state"
    state = json.loads(state_file.read_text()) if state_file.exists() else None
    stalled = home / "stalled-turn"
    observer = stalled.exists()
    fault = home / "stall-after-send"
    slow_history_reads = 0
    slow_exit = False

    def persist():
        state_file.write_text(json.dumps(state))

    def send(obj):
        print(json.dumps(obj), flush=True)

    def record(kind, payload):
        rollout = home / ".codex/sessions" / ("rollout-" + state["id"] + ".jsonl")
        with rollout.open("a") as file:
            file.write(json.dumps({"type": kind, "payload": payload}) + "\n")

    for line in sys.stdin:
        frame = json.loads(line)
        method, params = frame["method"], frame.get("params", {})
        if observer:
            with (home / "observer-requests").open("a") as log:
                log.write(method + "\n")
        event = None
        if method in ("thread/start", "turn/start"):
            refusal = home / ("reject-" + method.split("/")[0])
            if refusal.exists():
                refusal.unlink()
                send({"id": frame["id"], "error": {"code": -32001, "message": "Server overloaded; retry later."}})
                continue
        if method == "initialized":
            continue
        if method == "initialize":
            result = {}
        elif method == "project/list":
            result = {"data": [{"id": "codex-project", "roots": [{"path": str(project)}]}]}
        elif method == "config/read":
            assert Path(params["cwd"]).samefile(project)
            setting = project / "fixture-model-setting"
            result = {"config": {"model": setting.read_text() if setting.exists() else None, "service_tier": "priority"}}
        elif method == "collaborationMode/list":
            result = {"data": [{"mode": value} for value in ("plan", "default", "unknown")]}
        elif method == "model/list":
            if state and state.get("modelProvider") and (home / "isolated-turn-fixture").exists():
                assert params.get("modelProvider") == state["modelProvider"]
            with (home / "catalog-calls").open("a") as log:
                log.write("model/list\n")
            if not params.get("cursor"):
                result = {"data": [{"model": "project-model", "isDefault": False,
                                    "serviceTiers": [{"id": "ultrafast"}, {"id": "priority"}, {"id": "unrecognized"}],
                                    "supportedReasoningEfforts": [{"reasoningEffort": "high"}]}], "nextCursor": "next"}
            else:
                result = {"data": [{"model": "fixture-model", "isDefault": True, "serviceTiers": [{"id": "priority"}],
                                    "additionalSpeedTiers": ["fast", "ultrafast"], "supportedReasoningEfforts": [
                    {"reasoningEffort": e} for e in ("low", "medium")]}]}
        elif method == "thread/start":
            (home / "thread-start-attempted").touch()
            if (home / "drop-create-reply").exists():
                (home / "drop-create-reply").unlink()
                return
            assert state is None and Path(params["cwd"]).samefile(project) and params["projectId"] == "codex-project", (state, params, project)
            assert params.get("model") == (None if os.environ.get("FIXTURE_AUTO_REVIEW") else "fixture-model")
            state = {"id": str(uuid.uuid4()), "cwd": str(project), "projectId": "codex-project", "turns": []}
            record("session_meta", {"id": state["id"], "cwd": str(project)})
            persist()
            result = {"thread": state, "model": "fixture-model"}
        else:
            assert params["threadId"] == state["id"]
            if method == "thread/resume" and (home / "active-writer").exists():
                send({"id": frame["id"], "error": {"code": -32600,
                      "message": "thread " + params["threadId"] + " already has an active writer"}})
                continue
            if method in ("thread/read", "thread/resume"):
                result = {"thread": dict(state, turns=state["turns"] if params.get("includeTurns") else []),
                          "model": params.get("model", "fixture-model"), "reasoningEffort": "medium"}
                if method == "thread/resume" and (home / "isolated-turn-fixture").exists():
                    assert "serviceTier" not in params and "serviceTierForTurn" not in params
                    with (home / "resume-options").open("a") as log:
                        log.write(json.dumps(params) + "\n")
                    if (home / "archive-on-resume").exists():
                        with sqlite3.connect(home / ".codex/state_1.sqlite") as db:
                            db.execute("UPDATE threads SET archived=1 WHERE id=?", (state["id"],))
            elif method == "thread/turns/list":
                if (home / "busy-on-history").exists():
                    (home / "busy-on-history").unlink()
                    send({"id": frame["id"], "error": {"code": -32001, "message": "History temporarily busy"}})
                    continue
                turns = list(reversed(state["turns"]))
                if params.get("itemsView") != "full":
                    turns = [dict(turn, items=[]) for turn in turns]
                if (home / "unconfirmed-interruption").exists():
                    # Keep the observer alive past the first poll, like a slow native shutdown.
                    signal.signal(signal.SIGTERM, signal.SIG_IGN)
                    slow_exit = True
                    turns[0] = dict(turns[0], status="interrupted")
                if observer and (home / "pending-interruption").exists():
                    # A separate native server labels an unfinished persisted turn "interrupted".
                    turns[0] = dict(turns[0], status="interrupted")
                    (home / "pending-interruption").unlink()
                if not observer and fault.exists() and fault.read_text() == "slow-owner" and turns[0]["status"] == "inProgress":
                    # A healthy owner can report progress before sending a completion notification.
                    slow_history_reads += 1
                    if slow_history_reads == 2:
                        active = state["turns"][-1]
                        active["status"] = "completed"
                        turns[0] = dict(turns[0], status="completed")
                        persist()
                        record("event_msg", {"type": "task_complete", "turn_id": active["id"]})
                        send({"id": None, "method": "turn/completed", "params": {"threadId": state["id"], "turn": dict(active, items=[])}})
                offset = int(params.get("cursor", 0))
                end = offset + params.get("limit", 50)
                result = {"data": turns[offset:end], "nextCursor": str(end) if end < len(turns) else None}
            elif method == "thread/items/list":
                if observer and fault.read_text() == "after-event":
                    send({"id": frame["id"], "error": {"code": -32601, "message": "thread/items/list is not supported yet"}})
                    continue
                turn = next(t for t in state["turns"] if t["id"] == params["turnId"])
                items = turn["items"][::-1] if params.get("sortDirection") == "desc" else turn["items"]
                result = {"data": [{"turnId": turn["id"], "item": item} for item in items]}
            elif method == "turn/start":
                if (home / "archive-on-resume").exists():
                    (home / "unexpected-turn-start").touch()
                prompt = params["input"][0]["text"]
                if prompt == "Request test approval":
                    send({"id": "user-decision", "method": "item/commandExecution/requestApproval", "params": {}})
                    # A headless Concertino worker cannot authorize this action.
                    decision = json.loads(sys.stdin.readline())
                    assert "error" in decision and "result" not in decision
                    return
                if not state["turns"]:
                    state["marker"] = prompt.splitlines()[0].split()[-1]
                else:
                    assert state["marker"] not in prompt
                answer = state["marker"]
                turn = {"id": str(uuid.uuid4()), "status": "completed", "items": [
                    {"type": "userMessage", "id": str(uuid.uuid4()), "clientId": params["clientUserMessageId"]},
                    {"type": "agentMessage", "phase": "final_answer", "id": str(uuid.uuid4()), "text": answer}]}
                record("event_msg", {"type": "task_started", "turn_id": turn["id"]})
                for role, body in [("user", prompt), ("assistant", answer)]:
                    record("response_item", {"type": "message", "role": role, "content": [{"type": "text", "text": body}]})
                state["turns"].append(turn)
                if (home / "isolated-turn-fixture").exists():
                    state.setdefault("replyOptions", []).append({
                        k: v for k, v in params.items() if k not in ("input", "clientUserMessageId", "threadId")
                    })
                elif os.environ.get("FIXTURE_AUTO_REVIEW"):
                    assert "effort" not in params
                else:
                    state.setdefault("efforts", []).append(params["effort"])
                persist()
                result = {"turn": {"id": turn["id"], "status": "inProgress", "items": []}}
                event = {"method": "turn/completed", "params": {"threadId": state["id"], "turn": dict(turn, items=[])}}
                if fault.exists():
                    mode = fault.read_text()
                    if mode == "without-event":
                        record("event_msg", {"type": "turn_aborted", "turn_id": str(uuid.uuid4()), "reason": "interrupted"})
                        (home / "pending-interruption").touch()
                    if mode == "confirmed-abort":
                        turn["status"] = "interrupted"
                        record("event_msg", {"type": "turn_aborted", "turn_id": turn["id"], "reason": "interrupted"})
                        persist()
                    elif mode != "slow-owner":
                        record("event_msg", {"type": "task_complete", "turn_id": turn["id"]})
                    stalled.write_text(turn["id"])
                    send({"id": frame["id"], "result": result})
                    if mode in ("stale-history", "slow-owner"):
                        # Only the submitting process keeps the stale view.
                        state["turns"][-1] = dict(turn, status="inProgress")
                        if mode == "slow-owner":
                            persist()
                        continue
                    if mode == "after-event":
                        send(event)
                    # Stay connected but never answer another RPC. A separate server
                    # can still read this turn from the persisted history.
                    for _ in sys.stdin:
                        pass
                    return
                if (home / "drop-completion").exists():
                    # Keep answering RPCs and leave the turn on disk. An unrelated event
                    # must not satisfy the wait for this request.
                    (home / "drop-completion").unlink()
                    (home / "busy-on-history").touch()
                    event = {"method": "turn/completed", "params": {
                        "threadId": state["id"], "turn": {"id": str(uuid.uuid4()), "status": "failed"}}}
                # The host may disconnect, or the worker may lose the send acknowledgement.
                if (home / "lose-ack").exists():
                    (home / "lose-ack").unlink()
                    return
                if len(state["turns"]) == 1:
                    hold = home / "hold-first-reply"
                    if hold.exists():
                        (home / "first-turn-sent").touch()
                        for _ in range(200):
                            if not hold.exists():
                                break
                            time.sleep(.05)
                        else:
                            raise AssertionError("Timed out waiting for unlink during the first turn")
                    time.sleep(0.35)
                    send(event)
                    event = None
            else:
                raise ValueError(method)
        send({"id": frame["id"], "result": result})
        if event:
            send(event)
    if slow_exit:
        time.sleep(0.45)


def check_reverse(exe, env, home, project, source_uri):
    binary = home / "Applications/Codex.app/Contents/Resources/codex"
    binary.parent.mkdir(parents=True)
    binary.write_text("#!" + sys.executable + "\n" + Path(__file__).read_text())
    binary.chmod(0o700)
    source_id = source_uri.split("/")[-1]
    hook = subprocess.run([exe, "--session-hook", "antigravity"], input=json.dumps({"conversationId": source_id}),
                          text=True, capture_output=True, env=env, check=True)
    message = json.loads(hook.stdout)["injectSteps"][0]["systemMessage"]["systemMessage"]
    assert "Only if the current user explicitly requests" in message and "create_codex_session" in message
    assert "independent_review=true" in message and "reply_ref" in message
    context = message.split("caller_context ")[1].split()[0].rstrip(".")

    def request(method, params, host="antigravity"):
        frame = {"jsonrpc": "2.0", "id": 1, "method": method, "params": params}
        p = subprocess.run([exe, "--mcp", host], input=json.dumps(frame) + "\n", text=True,
                           capture_output=True, env=env, cwd=project, timeout=15, check=True)
        return json.loads(p.stdout)

    def call(tool, args, expected_error=False):
        frame = request("tools/call", {"name": tool, "arguments": args})
        assert "result" in frame, (tool, frame.get("error"))
        reply = frame["result"]
        diag = home / "fake-codex-error"
        assert bool(reply.get("isError")) == expected_error, (reply, diag.read_text() if diag.exists() else "")
        payload = reply["content"][0]["text"]
        return payload if expected_error else json.loads(payload)

    create, resume = "create_codex_session", "continue_codex_session"
    for host, reverse in (("antigravity", True), ("codex", False)):
        schemas = {t["name"]: t["inputSchema"] for t in request("tools/list", {}, host)["result"]["tools"]}
        names = set(schemas)
        for name, schema in schemas.items():
            assert ("independent_review" in schema["properties"]) == name.startswith("create_")
        assert (create in names) == (resume in names) == reverse
        assert ("create_antigravity_session" in names) != reverse
        assert set(schemas["record_work_summary"]["required"]) == {"caller_context", "topic", "summary", "status"}
    assert "record_work_summary" in message
    report = dict(caller_context=context, topic="Usage display", summary="Reviewed the quota forecast layout.", status="progress")
    assert call("record_work_summary", report) == {"saved": True}
    call("record_work_summary", dict(report, summary="Fixed /Users/demo/notes."), expected_error=True)

    marker = "CX-" + uuid.uuid4().hex[:8]
    args = {"request_id": str(uuid.uuid4()), "caller_context": context, "model": "fixture-model",
            "effort": "low", "prompt": "Remember " + marker, "wait_seconds": 5}
    # A summary may keep the old workspace URI even after Desktop removes the
    # original. The enabled preference and a sidecar copy cannot authorize a turn.
    summaries = home / ".gemini/antigravity/conversation_summaries.db"
    with sqlite3.connect(summaries) as db:
        owner, uris = db.execute("SELECT project_id, workspace_uris FROM conversation_summaries WHERE conversation_id=?",
                                 (source_id,)).fetchone()
        db.execute("UPDATE conversation_summaries SET workspace_uris=? WHERE conversation_id=?",
                   (json.dumps([project.as_uri()]), source_id))
    projects = home / ".gemini/config/projects"
    original = projects / (owner + ".json")
    saved = original.read_bytes()
    copy_id = str(uuid.uuid4())
    (projects / (copy_id + ".json")).write_text(json.dumps(dict(json.loads(saved), id=copy_id)))
    original.unlink()
    assert "Connect this Antigravity" in call(create, args, expected_error=True)
    assert not (home / "thread-start-attempted").exists()
    original.write_bytes(saved)
    with sqlite3.connect(summaries) as db:
        db.execute("UPDATE conversation_summaries SET workspace_uris=? WHERE conversation_id=?", (uris, source_id))
    for changed in ({"caller_context": source_id + "." + str(uuid.uuid4())}, {"project_path": str(home)},
                    {"model": "absent-model"}, {"effort": "unsupported"}):
        call(create, dict(args, request_id=str(uuid.uuid4()), **changed), expected_error=True)
    # A zero-wait client may have disconnected before the worker saw the error.
    bad = dict(args, model="absent-model", request_id=str(uuid.uuid4()), wait_seconds=0)
    call_frame = {"name": create, "arguments": bad}
    for _ in range(60):
        result = request("tools/call", call_frame)["result"]
        if result.get("isError"):
            break
        assert json.loads(result["content"][0]["text"])["status"] == "running"
        time.sleep(0.05)
    else:
        raise AssertionError("zero-wait polling never delivered the terminal failure")
    catalog = home / "catalog-calls"
    calls = catalog.read_bytes()
    for _ in range(4):
        assert "not available" in call(create, bad, expected_error=True)
    assert catalog.read_bytes() == calls

    implicit = {k: v for k, v in args.items() if k != "model"}
    assert "fixture-model" in call(create, dict(implicit, request_id=str(uuid.uuid4()), effort="high"), expected_error=True)
    setting = project / "fixture-model-setting"
    setting.write_text("project-model")
    assert "project-model" in call(create, dict(implicit, request_id=str(uuid.uuid4()), effort="low"), expected_error=True)
    setting.unlink()
    assert not (home / "thread-start-attempted").exists() and not (home / "codex-test-state").exists()
    # A dropped connection gives no evidence that a new chat was refused.
    uncertain = dict(implicit, request_id=str(uuid.uuid4()))
    (home / "drop-create-reply").touch()
    assert "Lost contact" in call(create, uncertain, expected_error=True)
    (home / "thread-start-attempted").unlink()
    assert "before its ID was recorded" in call(create, uncertain, expected_error=True)
    assert not (home / "thread-start-attempted").exists()

    # The server explicitly rejected this request before creating a thread.
    # The same request may be retried even if the server is busy more than once.
    implicit["independent_review"] = True
    for wrong in ("true", 1, None):
        invalid = request("tools/call", {"name": create, "arguments": dict(implicit, independent_review=wrong)})
        assert invalid["error"]["code"] == -32602
    for _ in range(2):
        (home / "reject-thread").touch()
        assert "Server overloaded" in call(create, implicit, expected_error=True)
        assert not (home / "thread-start-attempted").exists() and not (home / "codex-test-state").exists()
    assert call(create, dict(implicit, wait_seconds=0))["status"] == "running"
    first = call(create, implicit)
    assert first["status"] == "completed" and Path(first["project_path"]).samefile(project), first
    assert first["caller_uri"] == source_uri and first["project_id"] == "codex-project"
    uri = first["uri"]
    assert first == call(create, implicit)
    review_text = call("read_session", {"uri": uri})["messages"][0]["text"]
    assert review_text.startswith("Independent review · Remember " + marker) and "Do not edit" in review_text
    call(create, dict(implicit, independent_review=False), expected_error=True)
    call(create, dict(implicit, prompt="an incompatible retry"), expected_error=True)
    for source, target in ((uri, source_uri), (source_uri, uri)):
        assert target in [p["uri"] for p in call("linked_sessions", {"uri": source})]
    follow = dict(args, request_id=str(uuid.uuid4()), uri=uri, effort="medium", prompt="Recall the marker.")
    # A desktop review being observed after dispatch must also block recursion.
    domain = plistlib.loads((exe.parents[1] / "Info.plist").read_bytes())["CFBundleIdentifier"]
    assert domain.startswith("io.github.idealstarry.concertino.check.")
    review_job = home / "Library/Application Support" / domain / "AgentTurns/Requests" / uri.split("/")[-1] / str(uuid.uuid4())
    review_job.mkdir(parents=True)
    (review_job / "ticket.json").write_text(json.dumps({"prompt": "Inspect", "root": str(project), "surface": "desktop", "independentReview": True}))
    (review_job / "desktop-id").write_text(source_id)
    with (review_job / "observer.lock").open("wb") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        assert "Return this review" in call(resume, follow, expected_error=True)
        assert "Return this review" in call(create, dict(implicit, request_id=str(uuid.uuid4())), expected_error=True)
        assert call(create, implicit) == first
        assert call("read_session", {"uri": uri})["messages"][0]["text"] == review_text
    call(resume, dict(follow, uri="concertino://session/codex/" + str(uuid.uuid4())), expected_error=True)
    (home / "reject-turn").touch()
    assert "Server overloaded" in call(resume, follow, expected_error=True)
    assert len(json.loads((home / "codex-test-state").read_text())["turns"]) == 1
    (home / "lose-ack").touch()
    call(resume, follow, expected_error=True)
    interruption = home / "unconfirmed-interruption"
    interruption.touch()
    try:
        assert call(resume, follow)["status"] == "syncing"
    finally:
        interruption.unlink()
    second = call(resume, follow)
    assert second["uri"] == uri and second["status"] == "completed" and second["reply_offset"] > first["reply_offset"], second
    for turn, idx in [(first, 1), (second, 3)]:
        page = call("read_session", {"uri": uri, "offset": turn["reply_offset"], "limit": turn["reply_length"]})
        assert [(m["message_index"], m["role"], m["text"]) for m in page["messages"]] == [(idx, "assistant", marker)]
        reply_page = call("read_session", {"uri": uri, "reply_ref": turn["reply_ref"]})
        assert reply_page["messages"] == page["messages"] and "next_offset" not in reply_page
    assert call(resume, follow) == second
    state = json.loads((home / "codex-test-state").read_text())
    assert state["efforts"] == ["low", "medium"] and len(state["turns"]) == 2
    silent = dict(follow, request_id=str(uuid.uuid4()), prompt="Recall once more.", wait_seconds=3)
    (home / "drop-completion").touch()
    assert call(resume, dict(silent, wait_seconds=0))["status"] == "running"
    for _ in range(6):
        third = call(resume, silent)
        if third["status"] == "completed":
            break
    assert third["status"] == "completed" and third["uri"] == uri and third == call(resume, silent)
    assert third["reply_offset"] > second["reply_offset"]
    page = call("read_session", {"uri": uri, "offset": third["reply_offset"], "limit": third["reply_length"]})
    assert [m["text"] for m in page["messages"]] == [marker]
    state = json.loads((home / "codex-test-state").read_text())
    assert len(state["turns"]) == 3
    previous = third
    for count, mode in enumerate(("without-event", "after-event", "confirmed-abort", "stale-history", "slow-owner"), start=4):
        args = dict(follow, request_id=str(uuid.uuid4()), prompt="Check " + mode, wait_seconds=2)
        stalled = home / "stalled-turn"
        fault = home / "stall-after-send"
        trace = home / "observer-requests"
        fault.write_text(mode)
        try:
            assert call(resume, dict(args, wait_seconds=0))["status"] == "running"
            for _ in range(100):
                if stalled.exists():
                    break
                time.sleep(0.05)
            assert stalled.exists()
            messages = call("read_session", {"uri": uri})["messages"]
            assert [m["text"] for m in messages[-2:]] == [args["prompt"], marker]
            if mode == "confirmed-abort":
                # The terminal error remains replayable even after removing the simulated fault.
                for _ in range(12):
                    reply = request("tools/call", {"name": resume, "arguments": args})["result"]
                    if reply.get("isError"):
                        break
                assert reply.get("isError") and "interrupted" in reply["content"][0]["text"], reply
                assert "interrupted" in call(resume, args, expected_error=True)
                state = json.loads((home / "codex-test-state").read_text())
                assert len(state["turns"]) == count
                assert trace.read_text().splitlines() == ["initialize", "initialized", "thread/turns/list"]
                continue
            for _ in range(12):
                recovered = call(resume, args)
                if recovered["status"] == "completed":
                    break
            assert recovered["status"] == "completed", (mode, recovered)
            assert recovered["uri"] == uri and recovered["reply_offset"] > previous["reply_offset"]
            page = call("read_session", {"uri": uri, "offset": recovered["reply_offset"], "limit": recovered["reply_length"]})
            assert [(m["message_index"], m["text"]) for m in page["messages"]] == [(2 * count - 1, marker)]
            assert call(resume, args) == recovered
            state = json.loads((home / "codex-test-state").read_text())
            assert len(state["turns"]) == count and state["turns"][-1]["id"] == stalled.read_text()
            if mode == "without-event":
                reads = ["thread/turns/list", "thread/turns/list", "thread/items/list"]
            elif mode == "stale-history":
                reads = ["thread/turns/list", "thread/items/list"]
            elif mode == "slow-owner":
                assert not trace.exists(), "a healthy slow turn started a second app server"
                previous = recovered
                continue
            else:
                reads = ["thread/items/list", "thread/turns/list"]
            assert trace.read_text().splitlines() == ["initialize", "initialized"] + reads
            previous = recovered
        finally:
            fault.unlink(missing_ok=True)
            stalled.unlink(missing_ok=True)
            trace.unlink(missing_ok=True)
    config = home / ".gemini/config/config.json"
    original = config.read_bytes()
    try:
        config.write_text('{"sidecars":{}}')
        assert "Connect" in call(resume, dict(follow, request_id=str(uuid.uuid4())), expected_error=True)
    finally:
        config.write_bytes(original)
    state["projectId"] = "another-codex-project"
    state_file = home / "codex-test-state"
    state_file.write_text(json.dumps(state))
    assert "another project" in call(resume, dict(follow, request_id=str(uuid.uuid4())), expected_error=True)
    state["projectId"] = "codex-project"
    state_file.write_text(json.dumps(state))
    denied = call(resume, dict(follow, request_id=str(uuid.uuid4()), prompt="Request test approval"), expected_error=True)
    assert "user interaction" in denied and uri in denied, denied
    assert len(json.loads(state_file.read_text())["turns"]) == len(state["turns"])

    # Hold the first turn of a second new conversation after the early link is visible.
    state_file.unlink()
    hold = home / "hold-first-reply"
    hold.touch()
    new_request = dict(implicit, request_id=str(uuid.uuid4()))
    try:
        assert call(create, dict(new_request, wait_seconds=0))["status"] == "running"
        for _ in range(120):
            if (home / "first-turn-sent").exists():
                break
            time.sleep(.05)
        else:
            raise AssertionError("First Codex turn was never dispatched")
        new_thread = json.loads(state_file.read_text())["id"]
        new_uri = "concertino://session/codex/" + new_thread
        assert new_uri in [p["uri"] for p in call("linked_sessions", {"uri": source_uri})]
        # Write only the pair key of WorkflowChecks' unique fixture defaults domain.
        bundle_info = plistlib.loads((exe.parents[1] / "Info.plist").read_bytes())
        domain = bundle_info["CFBundleIdentifier"]
        assert domain.startswith("io.github.idealstarry.concertino.check.")
        stored = plistlib.loads(subprocess.check_output(["/usr/bin/defaults", "export", domain, "-"], env=env))
        pairs = json.loads(stored["sessionPairs"])
        remaining = [pair for pair in pairs if {pair["first"], pair["second"]} !=
                     {"antigravity/" + source_id, "codex/" + new_thread}]
        assert len(remaining) == len(pairs) - 1
        subprocess.run(["/usr/bin/defaults", "write", domain, "sessionPairs", "-data",
                        json.dumps(remaining).encode().hex()], env=env, check=True)
    finally:
        hold.unlink(missing_ok=True)
    finished = call(create, new_request)
    assert finished["status"] == "completed" and finished["uri"] == new_uri
    assert call(create, new_request) == finished
    assert new_uri not in [p["uri"] for p in call("linked_sessions", {"uri": source_uri})]
    call(resume, dict(follow, uri=new_uri, request_id=str(uuid.uuid4())), expected_error=True)
    assert len(json.loads(state_file.read_text())["turns"]) == 1
    print("User unlink during the first Codex turn persisted through completion and same-ID retry.")
    print("Recovered completed turns on a stalled open connection and reused its observer. A healthy slow turn stayed on its original server.")
    print("Reverse project chat, caller binding, model/effort, lost acknowledgement, exact reply offsets and pairing passed.")


if __name__ == "__main__":
    try:
        fake_app_server()
    except Exception:
        (Path(os.environ["CFFIXED_USER_HOME"]) / "fake-codex-error").write_text(traceback.format_exc())
        raise
