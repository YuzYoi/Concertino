"""Drive both MCP directions in a disposable home with local, deterministic desktops."""
import fcntl
import hashlib
import json
import os
import plistlib
import select
import shlex
import shutil
import sqlite3
import subprocess
import sys
import tempfile
import time
import uuid
from pathlib import Path


def uid():
    return str(uuid.uuid4())


def check(bundle, home):
    domain = "io.github.idealstarry.concertino.check." + uid()
    app = home / "Fixture.app/Contents"
    exe = app / "MacOS/Concertino"
    exe.parent.mkdir(parents=True)
    shutil.copy2(bundle / "Contents/MacOS/Concertino", exe)
    (app / "Info.plist").write_bytes(plistlib.dumps({"CFBundleIdentifier": domain, "CFBundleExecutable": "Concertino"}))
    project = home / "project"
    project.mkdir()
    other_root = home / "other-root"
    other_root.mkdir()
    owner, peer, group = uid(), uid(), uid()
    rollouts = home / ".codex/sessions"
    rollouts.mkdir(parents=True)
    record = {"type": "session_meta", "payload": {"id": owner, "cwd": str(project)}}
    (rollouts / ("rollout-" + owner + ".jsonl")).write_text(json.dumps(record) + "\n")
    config = home / ".gemini/config"
    (config / "projects").mkdir(parents=True)
    hook_file = config / "hooks.json"
    hook_file.write_text(json.dumps({"concertino-linked-sessions": {"PreInvocation": [
        {"type": "command", "command": shlex.quote(str(exe)) + " --session-hook antigravity"}]}}))
    ready = home / ".gemini/antigravity/sidecar_data" / ("concertino-" + group) / "data/concertino-turns/ready.json"
    name = "concertino-" + group
    (config / "projects" / (group + ".json")).write_text(json.dumps({
        "id": group, "sidecar": {"sidecarId": name}, "projectResources": {"resources": [{"folderUri": project.as_uri()}]}}))
    (config / "config.json").write_text(json.dumps({"sidecars": {name: {"enabled": True, "projectId": group}}}))
    desktop = home / ".gemini/antigravity"
    (desktop / "conversations").mkdir(parents=True)
    with sqlite3.connect(desktop / "conversation_summaries.db") as db:
        db.execute("CREATE TABLE conversation_summaries (conversation_id, title, workspace_uris, last_modified_time, project_id, parent_conversation_id, source, status, not_fully_idle)")
    data = desktop / "sidecar_data" / name / "data"
    data.mkdir(parents=True)
    api = home / "bin/agentapi"
    for binary, template in [(api, "WorkflowChecks.py"), (home / "Applications/Codex.app/Contents/Resources/codex", "CodexWorkflowChecks.py")]:
        binary.parent.mkdir(parents=True)
        binary.write_text("#!" + sys.executable + "\n" + Path(__file__).with_name(template).read_text())
        binary.chmod(0o700)
    env = dict(HOME=str(home), CFFIXED_USER_HOME=str(home), CODEX_HOME=str(home / ".codex"),
               PATH=str(api.parent) + ":/usr/bin:/bin", ANTIGRAVITY_EXECUTABLE_DATA_DIR=str(data),
               FIXTURE_DESKTOP_ID=peer, FIXTURE_PROJECT_ID=group, FIXTURE_AUTO_REVIEW="1")
    store = home / "Library/Application Support" / domain

    def enable(on):
        # Foundation normalizes the OS temporary directory to /var or /tmp.
        preferences = {}
        for directory in (project, other_root) if on else ():
            path = str(directory)
            if path.startswith(("/private/var/", "/private/tmp/")):
                path = path[len("/private"):]
            preferences[path] = {"project": group, "generation": uid()}
        subprocess.run(["/usr/bin/defaults", "write", domain, "autoHandoffs.v1", "-data",
                        json.dumps(preferences).encode().hex()], env=env, check=True)

    def sources(disabled):
        preferences = {"disabledAgents": disabled}
        subprocess.run(["/usr/bin/defaults", "write", domain, "workspace.v1", "-data",
                        json.dumps(preferences).encode().hex()], env=env, check=True)

    def hook(agent, event):
        result = subprocess.run([exe, "--session-hook", agent], input=json.dumps(event), cwd=project,
                                capture_output=True, text=True, env=env, timeout=6, check=True)
        return json.loads(result.stdout)

    def exercise(agent, caller, target):
        forward = agent == "codex"
        requests = store / ("AgentTurns" if forward else "CodexTurns") / "Requests" / caller
        server = subprocess.Popen([exe, "--mcp", agent], text=True, env=env, cwd=project,
                                  stdin=subprocess.PIPE, stdout=subprocess.PIPE)

        def write(**frame):
            server.stdin.write(json.dumps(dict(frame, jsonrpc="2.0")) + "\n")
            server.stdin.flush()

        def read():
            assert select.select([server.stdout], [], [], 15)[0], "MCP timeout"
            return json.loads(server.stdout.readline())

        def call(args, tool="propose_review", heartbeat=False):
            params = {"name": tool, "arguments": args}
            if heartbeat:
                params["_meta"] = {"progressToken": "auto-review"}
            write(method="tools/call", id=5, params=params)
            return read()

        def event():
            if forward:
                return {"session_id": caller, "cwd": str(project), "hook_event_name": "UserPromptSubmit", "turn_id": uid()}
            return {"conversationId": caller, "workspacePaths": [str(project)], "lastUserInput": uid(),
                    "hookEventName": "PreInvocation", "invocationNum": 0, "initialNumSteps": 1}

        def proposal(task=None):
            task = task or event()
            context = hook(agent, task)
            if forward:
                text = context["hookSpecificOutput"]["additionalContext"]
            else:
                text = context["injectSteps"][0]["systemMessage"]["systemMessage"]
                assert not hook(agent, dict(task, invocationNum=1, initialNumSteps=6)), "repeated proposal"
            assert "Auto is on" in text and "propose_review" in text, text
            assert "Only if propose_review is absent" in text and "Approve once or Skip" in text
            assert "decline, cancellation, timeout or error" in text and "Never bypass" in text
            assert ("native question picker" if forward else "ask_question") in text
            return {"caller_context": text.split("caller_context ")[1].split()[0].rstrip("."),
                    "prompt": "Check the changed retry path", "request_id": text.split("with request_id ")[1].split(",")[0]}

        def sends():
            if forward:
                launch = home / "desktop-launches"
                return launch.read_text().count("new-conversation") if launch.exists() else 0
            state = home / "codex-test-state"
            return len(json.loads(state.read_text())["turns"]) if state.exists() else 0

        try:
            write(id=1, method="initialize", params={"protocolVersion": "2026-01-01" if forward else "2025-11-25",
                                                    "clientInfo": {"name": agent}, "capabilities": {"elicitation": {"form": {}}}})
            assert read()["result"]["protocolVersion"] == "2025-11-25"
            write(method="notifications/initialized")
            write(method="tools/list", id=2)
            assert "propose_review" in [t["name"] for t in read()["result"]["tools"]]
            assert "propose_review" not in str(hook(agent, event()))
            enable(True)
            for unavailable in [ready, config / "projects" / (group + ".json"), hook_file]:
                args = proposal()
                hidden = unavailable.with_suffix(".hidden")
                unavailable.rename(hidden)
                try:
                    assert call(args)["result"]["isError"], "asked for approval with an unavailable project"
                    assert not (requests / args["request_id"] / "approval-requested").exists()
                    assert "Auto is on" not in str(hook(agent, event())), "offered an unavailable project"
                finally:
                    hidden.rename(unavailable)
            # A connected server with a pre-approval protocol must not be treated
            # as capable just because the current server also holds a lease.
            previous = hashlib.sha256(b"concertino-mcp-protocol-2026-12-10-v2").digest()
            version = str(uuid.UUID(bytes=previous[:16], version=5)).upper()
            leases, = (store / "MCPConnections/v2").glob("*/" + agent)
            args = proposal()
            with (leases / (version + "." + uid())).open("wb") as stale:
                fcntl.flock(stale, fcntl.LOCK_EX)
                assert call(args)["result"]["isError"]
                assert "Auto is on" not in str(hook(agent, event()))
            # Reusing the same folder for a different project cannot inherit the opt-in.
            alternate = uid()
            alternate_name = "concertino-" + alternate
            path = config / "projects" / (alternate + ".json")
            path.write_text((config / "projects" / (group + ".json")).read_text().replace(group, alternate))
            settings = config / "config.json"
            original = settings.read_bytes()
            try:
                args = proposal()
                ambiguous = json.loads(original)
                ambiguous["sidecars"][alternate_name] = {"enabled": True, "projectId": alternate}
                settings.write_text(json.dumps(ambiguous))
                assert call(args)["result"]["isError"]
                assert "Auto is on" not in str(hook(agent, event()))
                del ambiguous["sidecars"][name]
                settings.write_text(json.dumps(ambiguous))
                assert "Auto is on" not in str(hook(agent, event()))
            finally:
                settings.write_bytes(original)
                path.unlink()
            for disabled in ["codex", "antigravity"]:
                args = proposal()
                sources([disabled])
                assert call(args)["result"]["isError"], "asked for approval after disabling an agent"
                assert "Auto is on" not in str(hook(agent, event()))
                sources([])
                assert call(args)["result"]["isError"], "revived a proposal from a disabled source"
            args = proposal()
            incoming = event()
            incoming["prompt" if forward else "lastUserInput"] = "Independent review · Do not delegate."
            review = str(hook(agent, incoming))
            assert "Incoming read-only review" in review and "No edits" in review
            assert not any(word in review for word in ("propose_review", "caller_context", "create_codex_session",
                                                        "create_antigravity_session", "record_work_summary"))
            if not forward:
                for text in (None, "", "   ", incoming["lastUserInput"]):
                    again = dict(incoming, invocationNum=1, initialNumSteps=6, lastUserInput=text)
                    if text is None:
                        del again["lastUserInput"]
                    assert not hook(agent, again), "a repeated invocation replaced read-only guidance"
            assert call(args)["result"]["isError"], "an incoming review revived the previous proposal"
            other = event()
            other.update({"cwd": str(home)} if forward else {"workspacePaths": [str(project), str(home)]})
            assert "propose_review" not in str(hook(agent, other))
            args = proposal()
            assert call(dict(args, request_id=uid()))["result"]["isError"]
            assert call(dict(args, caller_context=caller + "." + uid()))["result"]["isError"]
            assert call(dict(args, approved=True))["error"]["code"] == -32602
            if not forward:
                # A continuation can have no text but a different, equally enabled workspace.
                definition = config / "projects" / (group + ".json")
                original = definition.read_bytes()
                extended = json.loads(original)
                extended["projectResources"]["resources"].append({"folderUri": other_root.as_uri()})
                try:
                    definition.write_text(json.dumps(extended))
                    assert "Auto is on" in str(hook(agent, dict(event(), workspacePaths=[str(other_root)])))
                    task = event()
                    pending = proposal(task)
                    moved = dict(task, invocationNum=2, initialNumSteps=7,
                                 workspacePaths=[str(other_root)], lastUserInput="")
                    assert "Auto is on" not in str(hook(agent, moved))
                finally:
                    definition.write_bytes(original)
                assert call(pending)["result"]["isError"] and not sends(), "revived the old workspace proposal"
            for action in ["decline", "cancel", "skip", "revoke", "supersede", "disabled", "offline", "parent", "approve"]:
                task = event()
                args = proposal(task)
                heartbeat = action == "decline" and forward
                form = call(args, heartbeat=heartbeat)
                assert form.get("method") == "elicitation/create", form
                message = form["params"]["message"]
                assert agent.capitalize() + " → " + target in message and args["prompt"] in message
                assert args["caller_context"] not in message and not (requests / args["request_id"] / "input").exists()
                assert not sends()
                write(id=6, method="ping")
                assert read()["id"] == 6, "a pending review blocked other MCP requests"
                if heartbeat:
                    notification = read()
                    assert notification["method"] == "notifications/progress"
                    assert notification["params"]["progressToken"] == "auto-review"
                    assert notification["params"]["progress"] > 0 and not sends()
                if action == "revoke":
                    enable(False)
                    enable(True)
                elif action == "supersede":
                    proposal()
                elif action == "disabled":
                    sources([agent])
                elif action == "offline":
                    ready.rename(ready.with_suffix(".offline"))
                choice = "Skip" if action == "skip" else "Approve once"
                if action == "parent":
                    write(method="notifications/cancelled", params={"requestId": 5})
                # A late approval cannot undo cancellation of the parent call.
                write(id=form["id"], result={"action": action if action in ("cancel", "decline") else "accept",
                                             "content": {"decision": choice}})
                result = read()["result"]
                if action == "disabled":
                    sources([])
                elif action == "offline":
                    ready.with_suffix(".offline").rename(ready)
                elif action == "approve":
                    break
                assert result["isError"] and call(args)["result"]["isError"] and not sends(), result
                if not forward and action in ("decline", "cancel", "skip"):
                    again = dict(task, invocationNum=2, initialNumSteps=7)
                    for text in (None, "", "   "):
                        partial = dict(again, lastUserInput=text)
                        if text is None:
                            del partial["lastUserInput"]
                        assert not hook(agent, partial) and not hook(agent, again), "reopened a closed proposal"
                    assert call(args)["result"]["isError"] and not sends()
                manual = "create_" + target.lower() + "_session"
                assert call(dict(args, independent_review=True), manual)["result"]["isError"]
                assert not (requests / args["request_id"] / "input").exists()
            for _ in range(4):
                diagnostic = home / "fake-codex-error"
                assert not result.get("isError"), (result, diagnostic.read_text() if diagnostic.exists() else "")
                receipt = json.loads(result["content"][0]["text"])
                if receipt["status"] == "completed":
                    break
                result = call(args)["result"]
            assert receipt["status"] == "completed" and receipt["uri"].startswith("concertino://session/" + target.lower())
            enable(False)
            assert json.loads(call(args)["result"]["content"][0]["text"]) == receipt
            assert call(dict(args, prompt="Different request"))["result"]["isError"]
            page = call({"uri": receipt["uri"], "reply_ref": receipt["reply_ref"]}, "read_session")
            assert json.loads(page["result"]["content"][0]["text"])["messages"][0]["text"] == ("answer" if forward else "path")
            assert sends() == 1
            job = requests / args["request_id"]
            assert all((job / name).exists() for name in ("independent-review", "approval-requested", "input", "receipt.json"))
            print(agent, "→", target, "originating form, cancel, revoke, replay, scoped reply and single dispatch passed")
        finally:
            server.stdin.close()
            server.wait(timeout=5)
            server.stdout.close()

    bridge = bundle / "Contents/Resources/Probe/DesktopSidecar.py"
    worker = subprocess.Popen([sys.executable, bridge, "serve", group], env=env, cwd=project)
    try:
        for _ in range(100):
            if (data / "concertino-turns/ready.json").exists():
                break
            time.sleep(0.05)
        assert worker.poll() is None
        # Mirror the connected Antigravity host during a Codex-initiated review.
        with subprocess.Popen([exe, "--mcp", "antigravity"], text=True, env=env, cwd=project,
                              stdin=subprocess.PIPE, stdout=subprocess.PIPE) as other:
            try:
                for method, params in [("initialize", {"protocolVersion": "2025-11-25",
                                                      "clientInfo": {"name": "antigravity"}}), ("tools/list", {})]:
                    other.stdin.write(json.dumps(dict(jsonrpc="2.0", method=method, id=1, params=params)) + "\n")
                    other.stdin.flush()
                    assert select.select([other.stdout], [], [], 5)[0]
                    assert "result" in json.loads(other.stdout.readline())
                exercise("codex", owner, "Antigravity")
            finally:
                other.stdin.close()
                other.wait(timeout=5)
        exercise("antigravity", peer, "Codex")
    finally:
        worker.terminate()
        worker.wait(timeout=5)


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as folder:
        check(Path(sys.argv[1]).resolve(), Path(folder).resolve())
