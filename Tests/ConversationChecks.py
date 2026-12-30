"""Send from the native reader to disposable local Codex and Antigravity fixtures."""
import fcntl
import hashlib
import json
import os
from pathlib import Path
import plistlib
import shutil
import sqlite3
import subprocess
import sys
import tempfile
import time
import uuid

from WorkflowChecks import append_cli_message


def check(binary, home):
    project = home / "project"
    project.mkdir()
    contents = home / "Fixture.app/Contents"
    exe = contents / "MacOS/Concertino"
    exe.parent.mkdir(parents=True)
    shutil.copy2(binary, exe)
    domain = "io.github.idealstarry.concertino.fixture." + uuid.uuid4().hex
    (contents / "Info.plist").write_bytes(plistlib.dumps({"CFBundleIdentifier": domain, "CFBundleExecutable": "Concertino"}))
    (home / "isolated-turn-fixture").touch()
    codex, desktop, cli, project_id, review_id = [str(uuid.uuid4()) for _ in range(5)]
    name = "concertino-" + project_id
    gemini = home / ".gemini"
    root = gemini / "antigravity"
    data = root / "sidecar_data" / name / "data"
    data.mkdir(parents=True)
    local = home / ".local/bin"
    server = home / "Applications/Codex.app/Contents/Resources/codex"
    for target, script in [(server, "CodexWorkflowChecks.py"), (local / "agy", "WorkflowChecks.py"),
                           (local / "agentapi", "WorkflowChecks.py")]:
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text("#!" + sys.executable + "\n" + Path(__file__).with_name(script).read_text())
        target.chmod(0o700)
    bridge = contents / "Resources/Probe/DesktopSidecar.py"
    bridge.parent.mkdir(parents=True)
    shutil.copy2("Sources/Concertino/Probe/DesktopSidecar.py", bridge)
    env = dict(HOME=str(home), CFFIXED_USER_HOME=str(home), CODEX_HOME=str(home / ".codex"),
               PATH=str(local) + os.pathsep + os.environ["PATH"], FIXTURE_CONVERSATION=cli,
               FIXTURE_DESKTOP_ID=desktop, FIXTURE_PROJECT_ID=project_id, FIXTURE_NEW_DESKTOP_ID=review_id,
               FIXTURE_AUTO_REVIEW="1", FIXTURE_DIRECT_CLI="1", ANTIGRAVITY_EXECUTABLE_DATA_DIR=str(data),
               CONCERTINO_SIDECAR_REVISION=hashlib.sha256(bridge.read_bytes()).hexdigest())

    def catalog(source, error=None):
        script = local / "agy"
        script.rename(local / "sender")
        try:
            shutil.copy2(binary, script)
            result = subprocess.run([exe, "--test-catalog", source], env=env, cwd=project,
                                    capture_output=True, text=True, timeout=25)
        finally:
            (local / "sender").replace(script)
        if error:
            assert result.returncode != 0 and error in result.stderr, (result, error)
            return
        assert result.returncode == 0, result
        return json.loads(result.stdout)

    def send(source, text, target="original", error=None, **options):
        settings = {"FIXTURE_REPLY_" + key.upper(): value for key, value in options.items()}
        result = subprocess.run([exe, "--test-conversation", source, target, text], env=dict(env, **settings),
                                cwd=project, capture_output=True, text=True, timeout=32)
        if error:
            assert result.returncode != 0 and error in result.stderr, (result, error)
            return
        expected = {"original": source, "review": "antigravity/" + review_id}.get(target, target)
        surface = "cli" if expected == "antigravity/" + cli else "desktop"
        assert result.returncode == 0 and result.stdout.strip() == f"{surface} concertino://session/{expected}", result

    source = "codex/" + codex
    log = home / ".codex/sessions" / ("rollout-" + codex + ".jsonl")
    log.parent.mkdir(parents=True)
    log.write_text(json.dumps({"type": "session_meta", "payload": {
        "id": codex, "cwd": str(project), "project_id": "codex-project"}}) + "\n")
    state = home / "codex-test-state"
    thread = dict(id=codex, cwd=str(project), projectId="codex-project", turns=[],
                  model="fixture-model", reasoningEffort="medium", modelProvider="native-test")
    state.write_text(json.dumps(dict(thread, turns=[{"id": str(uuid.uuid4()), "status": "inProgress"}])))
    send(source, "While busy", error="running turn")
    state.write_text(json.dumps(dict(thread, cwd=str(home))))
    send(source, "Wrong folder", error="another project or directory")
    state.write_text(json.dumps(thread))
    assert catalog(source) == {"current": "fixture-model", "effort": "medium", "modes": [], "speed": "priority",
                               "speeds": {"fixture-model": ["default", "priority"],
                                          "project-model": ["default", "priority", "ultrafast"]},
                               "models": {"project-model": ["high"], "fixture-model": ["low", "medium"]}}
    state.write_text(json.dumps(dict(thread, serviceTier="default")))
    assert catalog(source)["speed"] == "default"
    state.write_text(json.dumps(thread))
    assert not (home / "resume-options").exists() and json.loads(state.read_text()) == thread
    (home / "active-writer").touch()
    send(source, "This draft must not be sent", error="Codex is using this conversation")
    assert json.loads(state.read_text()) == thread and not (home / "thread-start-attempted").exists()
    (home / "active-writer").unlink()
    # The resume response still names the original project even though the
    # native index changed after the worker checked this conversation.
    index = home / ".codex/state_1.sqlite"
    with sqlite3.connect(index) as db:
        db.execute("CREATE TABLE threads (id, cwd, project_id, created_at, updated_at, rollout_path, source, archived)")
        db.execute("INSERT INTO threads VALUES (?, ?, 'codex-project', 1, 1, ?, 'desktop', 0)",
                   (codex, str(project), str(log)))
    (home / "archive-on-resume").touch()
    send(source, "Archived during resume", error="original Codex conversation or its directory changed")
    with sqlite3.connect(index) as db:
        assert db.execute("SELECT archived FROM threads").fetchone() == (1,)
    assert not (home / "unexpected-turn-start").exists() and json.loads(state.read_text()) == thread
    (home / "archive-on-resume").unlink()
    index.unlink()
    (home / "reject-turn").touch()
    send(source, "Retry overloaded")
    send(source, "Same thread")
    assert not (home / "thread-start-attempted").exists() and len(json.loads(state.read_text())["turns"]) == 2
    send(source, "Unsupported", model="project-model", effort="low", error="does not offer")
    send(source, "Unavailable", model="missing-model", error="not available")
    send(source, "Explicit plan", model="project-model", effort="high", mode="plan")
    send(source, "Inherited settings", mode="default")
    send(source, "Effort only", effort="low")
    send(source, "Model only", model="project-model")
    send(source, "Reset speed", speed="standard")
    send(source, "Faster reply", speed="fast", effort="low")
    send(source, "Unsupported speed", speed="ultrafast", error="selected speed")
    send(source, "Unsupported speed on selected model", model="fixture-model", speed="ultrafast", error="selected speed")
    send(source, "Fastest reply", model="project-model", speed="ultrafast")
    send(source, "Continue with session defaults")
    options = json.loads(state.read_text())["replyOptions"]
    assert options == [{}, {},
                       {"collaborationMode": {"mode": "plan", "settings": {"model": "project-model",
                         "reasoning_effort": "high", "developer_instructions": None}}},
                       {"collaborationMode": {"mode": "default", "settings": {"model": "fixture-model",
                         "reasoning_effort": "medium", "developer_instructions": None}}},
                       {"effort": "low"}, {"model": "project-model"},
                       {"serviceTierForTurn": "default"}, {"serviceTierForTurn": "priority", "effort": "low"},
                       {"serviceTierForTurn": "ultrafast", "model": "project-model"}, {}], options
    assert not (home / "thread-start-attempted").exists()

    projects = gemini / "config/projects"
    projects.mkdir(parents=True)
    folders = {"resources": [{"folderUri": project.as_uri()}]}
    (projects / "fixture.json").write_text(json.dumps({"id": "fixture-project", "projectResources": folders}))
    cli_root = gemini / "antigravity-cli"
    (cli_root / "conversations").mkdir(parents=True)
    with sqlite3.connect(cli_root / "conversation_summaries.db") as db:
        db.execute("CREATE TABLE conversation_summaries (conversation_id, title, workspace_uris, last_modified_time, project_id, app_data_dir)")
        db.execute("INSERT INTO conversation_summaries VALUES (?, 'local', '[]', datetime('now'), 'fixture-project', 'antigravity-cli')", (cli,))
    append_cli_message(cli_root / "conversations" / (cli + ".db"), "Before", user=True)
    (home / "finish").touch()
    assert catalog("antigravity/" + cli) == {"current": "", "effort": "", "modes": ["plan"],
                                             "models": {"gemini-4-neon": ["high"]}}
    assert not (home / "launches").exists()
    send("antigravity/" + cli, "No Codex tier", speed="fast", error="unavailable in this session")
    send("antigravity/" + cli, "CLI reply missing from mirror")
    send("antigravity/" + cli, "CLI plan", model="gemini-4-neon", effort="high", mode="plan")
    assert (home / "launches").read_text().splitlines() == ["one turn"] * 2

    (projects / (project_id + ".json")).write_text(json.dumps({
        "id": project_id, "sidecar": {"sidecarId": name}, "projectResources": folders}))
    (projects.parent / "config.json").write_text(json.dumps({"sidecars": {name: {"enabled": True, "projectId": project_id}}}))
    (root / "conversations").mkdir(exist_ok=True)
    with sqlite3.connect(root / "conversation_summaries.db") as db:
        db.execute("CREATE TABLE conversation_summaries (conversation_id, title, workspace_uris, last_modified_time, project_id, parent_conversation_id, source, status, not_fully_idle)")
        db.execute("INSERT INTO conversation_summaries VALUES (?, 'desktop', '[]', datetime('now'), ?, '', 'desktop', 'CASCADE_RUN_STATUS_IDLE', 0)",
                   (desktop, project_id))
    with sqlite3.connect(root / "conversations" / (desktop + ".db")) as db:
        db.execute("CREATE TABLE steps (idx INTEGER PRIMARY KEY, step_payload BLOB, metadata BLOB)")
    peer = "antigravity/" + desktop
    config = projects.parent / "config.json"
    enabled = config.read_bytes()
    config.write_text("{}")
    catalog(peer, error="notConnected")
    config.write_bytes(enabled)
    catalog(peer, error="offline")
    process = subprocess.Popen([sys.executable, bridge, "serve", project_id], env=env)
    try:
        for _ in range(100):
            if (data / "concertino-turns/ready.json").exists():
                break
            time.sleep(0.05)
        subprocess.run([sys.executable, bridge, "install", project_id, "--folder", str(project)],
                       env=env, capture_output=True, text=True, timeout=20, check=True)
        ready = data / "concertino-turns/ready.json"
        saved = ready.read_bytes()
        ready.write_text(json.dumps(dict(json.loads(saved), replyModelSelection=False)))
        catalog(peer, error="needsUpdate")
        ready.write_bytes(saved)
        assert catalog(peer) == {"current": "", "effort": "", "modes": [], "models": {"gemini-4-neon": ["high"]}}
        assert not (home / "desktop-launches").exists()
        send(source, "Missing pair", peer, error="session link has changed")
        send(source, "No inherited settings", peer, model="fixture-model", error="only to the original")
        send(peer, "No desktop plan", mode="plan", error="unavailable in this session")
        # Pause the first delivery at the same lock used when unlinking a
        # chat. Its worker has already seen an idle desktop conversation.
        support = home / "Library/Application Support" / domain
        dispatch = os.open(support, os.O_RDONLY)
        try:
            fcntl.flock(dispatch, fcntl.LOCK_EX)
            waiting = subprocess.Popen([exe, "--test-conversation", peer, "original", "Archived before dispatch"],
                                       env=env, cwd=project, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
            jobs = support / "AgentTurns/Replies" / desktop
            for _ in range(200):
                if any(jobs.glob("*/dispatch-surface")):
                    break
                time.sleep(0.05)
            else:
                raise AssertionError("Desktop worker did not reach the dispatch lock")
            with sqlite3.connect(root / "conversation_summaries.db") as db:
                db.execute("ALTER TABLE conversation_summaries ADD COLUMN archived DEFAULT 0")
                db.execute("UPDATE conversation_summaries SET archived=1 WHERE conversation_id=?", (desktop,))
        finally:
            os.close(dispatch)
        _, message = waiting.communicate(timeout=32)
        assert not (home / "desktop-launches").exists() and not list((data / "concertino-turns").glob(desktop + "_*"))
        assert waiting.returncode != 0 and "original Antigravity conversation" in message, message
        with sqlite3.connect(root / "conversation_summaries.db") as db:
            db.execute("UPDATE conversation_summaries SET archived=0 WHERE conversation_id=?", (desktop,))
        send(peer, "Continue on Desktop")
        send(peer, "Desktop model", model="gemini-4-neon", effort="high")
        send(source, "Check local changes", "review")
        send("antigravity/" + review_id, "Send back to existing chat", source)
        assert (home / "desktop-launches").read_text().splitlines() == ["send-message", "send-message", "new-conversation"]
        assert len(json.loads(state.read_text())["turns"]) == len(options) + 1
        assert not list(home.rglob("ticket.json"))
    finally:
        process.terminate()
        process.wait(timeout=10)

    # While the confirmation sheet is open, Desktop can try to take the
    # conversation. The native run must use its existing writer for all roles.
    saved = json.loads(state.read_text())
    state.write_text(json.dumps(dict(saved, status={"type": "idle"})))
    resumes = home / "resume-options"
    before = len(resumes.read_text().splitlines())
    result = subprocess.run([exe, "--test-ensemble-writer", source], env=env, cwd=project,
                            text=True, capture_output=True, timeout=25)
    assert result.returncode == 0, result
    # One resume for the complete run, one for the plan with an expired lease.
    assert len(resumes.read_text().splitlines()) == before + 2
    assert len(json.loads(state.read_text())["turns"]) == len(saved["turns"]) + 4
    assert not (home / "thread-start-attempted").exists() and not list(home.rglob("ticket.json"))
    print("Ensemble retained its Codex writer until completion and respected a new writer after idle expiry.")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as folder:
        check(Path(sys.argv[1]).resolve(), Path(folder).resolve())
    print("Original conversation, client identity, busy rejection, same-ID retry, review and linked handoff checks passed.")
