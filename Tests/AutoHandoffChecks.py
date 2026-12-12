"""Drive both MCP directions in a disposable home with local, deterministic desktops."""
import json
import os
import plistlib
import select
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
    owner, peer, group = uid(), uid(), uid()
    rollouts = home / ".codex/sessions"
    rollouts.mkdir(parents=True)
    record = {"type": "session_meta", "payload": {"id": owner, "cwd": str(project)}}
    (rollouts / ("rollout-" + owner + ".jsonl")).write_text(json.dumps(record) + "\n")
    config = home / ".gemini/config"
    (config / "projects").mkdir(parents=True)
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
        path = str(project)
        if path.startswith(("/private/var/", "/private/tmp/")):
            path = path[len("/private"):]
        preferences = {path: {"project": group, "generation": uid()}} if on else {}
        subprocess.run(["/usr/bin/defaults", "write", domain, "autoHandoffs.v1", "-data",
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

        def call(args, tool="propose_review"):
            write(method="tools/call", id=5, params={"name": tool, "arguments": args})
            return read()

        def event():
            if forward:
                return {"session_id": caller, "cwd": str(project), "hook_event_name": "UserPromptSubmit", "turn_id": uid()}
            return {"conversationId": caller, "workspacePaths": [str(project)], "lastUserInput": uid(),
                    "hookEventName": "PreInvocation", "invocationNum": 0, "initialNumSteps": 1}

        def proposal():
            task = event()
            context = hook(agent, task)
            if forward:
                text = context["hookSpecificOutput"]["additionalContext"]
            else:
                text = context["injectSteps"][0]["systemMessage"]["systemMessage"]
                assert not hook(agent, dict(task, invocationNum=1, initialNumSteps=6)), "repeated proposal"
            assert "Auto is on" in text and "propose_review" in text, text
            return {"caller_context": text.split("caller_context ")[1].split()[0].rstrip("."),
                    "prompt": "Check the changed retry path", "request_id": text.split("with request_id ")[1].split(",")[0]}

        def sends():
            if forward:
                launch = home / "desktop-launches"
                return launch.read_text().count("new-conversation") if launch.exists() else 0
            state = home / "codex-test-state"
            return len(json.loads(state.read_text())["turns"]) if state.exists() else 0

        try:
            write(id=1, method="initialize", params={"protocolVersion": "2025-11-25", "clientInfo": {"name": agent},
                                                    "capabilities": {"elicitation": {"form": {}}}})
            assert "result" in read()
            write(method="notifications/initialized")
            write(method="tools/list", id=2)
            assert "propose_review" in [t["name"] for t in read()["result"]["tools"]]
            assert "propose_review" not in str(hook(agent, event()))
            enable(True)
            args = proposal()
            incoming = event()
            incoming["prompt" if forward else "lastUserInput"] = "Independent review · Do not delegate."
            assert "propose_review" not in str(hook(agent, incoming))
            assert call(args)["result"]["isError"], "an incoming review revived the previous proposal"
            other = event()
            other.update({"cwd": str(home)} if forward else {"workspacePaths": [str(project), str(home)]})
            assert "propose_review" not in str(hook(agent, other))
            args = proposal()
            assert call(dict(args, request_id=uid()))["result"]["isError"]
            assert call(dict(args, caller_context=caller + "." + uid()))["result"]["isError"]
            assert call(dict(args, approved=True))["error"]["code"] == -32602
            for action in ["decline", "cancel", "skip", "revoke", "supersede", "parent", "approve"]:
                args = proposal()
                form = call(args)
                assert form.get("method") == "elicitation/create", form
                message = form["params"]["message"]
                assert agent.capitalize() + " → " + target in message and args["prompt"] in message
                assert args["caller_context"] not in message and not (requests / args["request_id"] / "input").exists()
                assert not sends()
                write(id=6, method="ping")
                assert read()["id"] == 6, "a pending review blocked other MCP requests"
                if action == "revoke":
                    enable(False)
                    enable(True)
                elif action == "supersede":
                    proposal()
                choice = "Skip" if action == "skip" else "Approve once"
                if action == "parent":
                    write(method="notifications/cancelled", params={"requestId": 5})
                # A late approval cannot undo cancellation of the parent call.
                write(id=form["id"], result={"action": action if action in ("cancel", "decline") else "accept",
                                             "content": {"decision": choice}})
                result = read()["result"]
                if action == "approve":
                    break
                assert result["isError"] and call(args)["result"]["isError"] and not sends(), result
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
        exercise("codex", owner, "Antigravity")
        exercise("antigravity", peer, "Codex")
    finally:
        worker.terminate()
        worker.wait(timeout=5)


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as folder:
        check(Path(sys.argv[1]).resolve(), Path(folder).resolve())
