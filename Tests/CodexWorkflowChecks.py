"""Exercise the Antigravity-to-Codex MCP path inside WorkflowChecks' private fixture."""
import json
import os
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
            result = {"config": {"model": setting.read_text() if setting.exists() else None}}
        elif method == "model/list":
            with (home / "catalog-calls").open("a") as log:
                log.write("model/list\n")
            if not params.get("cursor"):
                result = {"data": [{"model": "project-model", "isDefault": False,
                                    "supportedReasoningEfforts": [{"reasoningEffort": "high"}]}], "nextCursor": "next"}
            else:
                result = {"data": [{"model": "fixture-model", "isDefault": True, "supportedReasoningEfforts": [
                    {"reasoningEffort": e} for e in ("low", "medium")]}]}
        elif method == "thread/start":
            (home / "thread-start-attempted").touch()
            if (home / "drop-create-reply").exists():
                (home / "drop-create-reply").unlink()
                return
            assert state is None and Path(params["cwd"]).samefile(project) and params["projectId"] == "codex-project", (state, params, project)
            assert params.get("model") == "fixture-model"
            state = {"id": str(uuid.uuid4()), "cwd": str(project), "projectId": "codex-project", "turns": []}
            record("session_meta", {"id": state["id"], "cwd": str(project)})
            persist()
            result = {"thread": state, "model": "fixture-model"}
        else:
            assert params["threadId"] == state["id"]
            if method in ("thread/read", "thread/resume"):
                result = {"thread": dict(state, turns=state["turns"] if params.get("includeTurns") else []),
                          "model": "fixture-model"}
            elif method == "thread/turns/list":
                turns = [dict(turn, items=[]) for turn in reversed(state["turns"])]
                result = {"data": turns[:params.get("limit", 50)]}
            elif method == "thread/items/list":
                turn = next(t for t in state["turns"] if t["id"] == params["turnId"])
                items = turn["items"][::-1] if params.get("sortDirection") == "desc" else turn["items"]
                result = {"data": [{"turnId": turn["id"], "item": item} for item in items]}
            elif method == "turn/start":
                prompt = params["input"][0]["text"]
                if prompt == "Request test approval":
                    send({"id": "user-decision", "method": "item/commandExecution/requestApproval", "params": {}})
                    # A headless Concertino worker cannot authorize this action.
                    decision = json.loads(sys.stdin.readline())
                    assert "error" in decision and "result" not in decision
                    return
                if not state["turns"]:
                    state["marker"] = prompt.split()[-1]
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
                state.setdefault("efforts", []).append(params["effort"])
                persist()
                result = {"turn": {"id": turn["id"], "status": "inProgress", "items": []}}
                event = {"method": "turn/completed", "params": {"threadId": state["id"], "turn": dict(turn, items=[])}}
                # The host may disconnect, or the worker may lose the send acknowledgement.
                if (home / "lose-ack").exists():
                    (home / "lose-ack").unlink()
                    return
                if len(state["turns"]) == 1:
                    time.sleep(0.35)
                    send(event)
                    event = None
            else:
                raise ValueError(method)
        send({"id": frame["id"], "result": result})
        if event:
            send(event)


def check_reverse(exe, env, home, project, source_uri):
    binary = home / "Applications/Codex.app/Contents/Resources/codex"
    binary.parent.mkdir(parents=True)
    binary.write_text("#!" + sys.executable + "\n" + Path(__file__).read_text())
    binary.chmod(0o700)
    source_id = source_uri.split("/")[-1]
    hook = subprocess.run([exe, "--session-hook", "antigravity"], input=json.dumps({"conversationId": source_id}),
                          text=True, capture_output=True, env=env, check=True)
    message = json.loads(hook.stdout)["injectSteps"][0]["systemMessage"]["systemMessage"]
    context = message.split("caller_context ")[1].split()[0].rstrip(".")

    def request(method, params, host="antigravity"):
        frame = {"jsonrpc": "2.0", "id": 1, "method": method, "params": params}
        p = subprocess.run([exe, "--mcp", host], input=json.dumps(frame) + "\n", text=True,
                           capture_output=True, env=env, cwd=project, timeout=15, check=True)
        return json.loads(p.stdout)

    def call(tool, args, expected_error=False):
        reply = request("tools/call", {"name": tool, "arguments": args})["result"]
        diag = home / "fake-codex-error"
        assert bool(reply.get("isError")) == expected_error, (reply, diag.read_text() if diag.exists() else "")
        payload = reply["content"][0]["text"]
        return payload if expected_error else json.loads(payload)

    create, resume = "create_codex_session", "continue_codex_session"
    for host, reverse in (("antigravity", True), ("codex", False)):
        names = {t["name"] for t in request("tools/list", {}, host)["result"]["tools"]}
        assert (create in names) == (resume in names) == reverse
        assert ("create_antigravity_session" in names) != reverse

    marker = "CX-" + uuid.uuid4().hex[:8]
    args = {"request_id": str(uuid.uuid4()), "caller_context": context, "model": "fixture-model",
            "effort": "low", "prompt": "Remember " + marker, "wait_seconds": 5}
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
    call(create, dict(implicit, prompt="an incompatible retry"), expected_error=True)
    for source, target in ((uri, source_uri), (source_uri, uri)):
        assert target in [p["uri"] for p in call("linked_sessions", {"uri": source})]
    follow = dict(args, request_id=str(uuid.uuid4()), uri=uri, effort="medium", prompt="Recall the marker.")
    call(resume, dict(follow, uri="concertino://session/codex/" + str(uuid.uuid4())), expected_error=True)
    (home / "reject-turn").touch()
    assert "Server overloaded" in call(resume, follow, expected_error=True)
    assert len(json.loads((home / "codex-test-state").read_text())["turns"]) == 1
    (home / "lose-ack").touch()
    call(resume, follow, expected_error=True)
    second = call(resume, follow)
    assert second["uri"] == uri and second["status"] == "completed" and second["reply_offset"] > first["reply_offset"]
    for turn, idx in [(first, 1), (second, 3)]:
        page = call("read_session", {"uri": uri, "offset": turn["reply_offset"], "limit": turn["reply_length"]})
        assert [(m["message_index"], m["role"], m["text"]) for m in page["messages"]] == [(idx, "assistant", marker)]
    assert call(resume, follow) == second
    state = json.loads((home / "codex-test-state").read_text())
    assert state["efforts"] == ["low", "medium"] and len(state["turns"]) == 2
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
    assert len(json.loads(state_file.read_text())["turns"]) == 2
    print("Reverse project chat, caller binding, model/effort, lost acknowledgement, exact reply offsets and pairing passed.")


if __name__ == "__main__":
    try:
        fake_app_server()
    except Exception:
        (Path(os.environ["CFFIXED_USER_HOME"]) / "fake-codex-error").write_text(traceback.format_exc())
        raise
