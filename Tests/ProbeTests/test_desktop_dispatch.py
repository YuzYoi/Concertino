import json
import os
import runpy
import signal
import subprocess
import sys
import tempfile
import time
import unittest
import uuid
from pathlib import Path


BRIDGE = Path(__file__).resolve().parents[2] / "Sources/Concertino/Probe/DesktopSidecar.py"
bridge = runpy.run_path(str(BRIDGE))
dispatch = bridge["dispatch"]


class DesktopDispatchTests(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.directory = Path(scratch.name)
        self.item = {"target": "00000000-0000-4000-8000-000000000001", "prompt": "Continue this turn"}

    def test_exit_without_receipt_preserves_uncertain_delivery(self):
        for exit_code in (0, 1, -signal.SIGTERM):
            with self.subTest(exit_code=exit_code):
                output = self.directory / str(exit_code)
                exit_command = ("import os, signal; os.kill(os.getpid(), signal.SIGTERM)"
                                if exit_code < 0 else f"import sys; sys.exit({exit_code})")
                result = dispatch(sys.executable, ["-c", exit_command], self.item, output, [], 5)
                self.assertEqual(result["exitCode"], exit_code)
                self.assertIs(result["deliveryUncertain"], True)
                self.assertNotIn("retryable", result)
                self.assertTrue(output.is_file())

    def test_receipt_takes_precedence_over_exit_code(self):
        output = self.directory / "received"
        receipt = {"response": {"sendMessage": {
            "recipientId": self.item["target"], "content": self.item["prompt"],
        }}}
        result = dispatch(sys.executable, ["-c", "import sys; print(sys.argv[1]); sys.exit(1)", json.dumps(receipt)],
                          self.item, output, [], 5)
        self.assertEqual(result, {"exitCode": 0, "acknowledgement": receipt})
        self.assertEqual(json.loads(output.read_bytes()), receipt)

    def test_nonmatching_receipt_does_not_confirm_delivery(self):
        output = self.directory / "mismatch"
        receipt = {"response": {"sendMessage": {
            "recipientId": self.item["target"], "content": "Another turn",
        }}}
        result = dispatch(sys.executable, ["-c", "import sys; print(sys.argv[1])", json.dumps(receipt)],
                          self.item, output, [], 5)
        self.assertIs(result["deliveryUncertain"], True)
        self.assertNotIn("acknowledgement", result)
        self.assertEqual(json.loads(output.read_bytes()), receipt)

    def test_launch_failure_is_safe_to_retry(self):
        output = self.directory / "absent"
        result = dispatch(str(self.directory / "no-agentapi"), [], self.item, output, [], 5)
        self.assertIs(result["retryable"], True)
        self.assertNotIn("deliveryUncertain", result)
        self.assertFalse(output.exists())

    def test_preflight_failure_releases_the_claim_and_startup_recovers_legacy_claims(self):
        queue = self.directory / "concertino-turns"
        queue.mkdir()
        fixture = self.directory / "agentapi"
        fixture.write_text(f"#!{sys.executable}\nimport json,sys\n"
                           "print(json.dumps({'response': {'sendMessage': {'recipientId': sys.argv[2], 'content': sys.argv[3]}}}))\n")
        fixture.chmod(0o700)

        def entry():
            return queue / f"{uuid.uuid4()}_{uuid.uuid4()}"

        abandoned, legacy, ambiguous, invalid, valid = (entry() for _ in range(5))
        abandoned.with_suffix(".claimed").write_text("{}")
        legacy.with_suffix(".claimed").write_text("{}")
        legacy.with_suffix(".result").write_text(json.dumps({"error": "Project mismatch."}))
        ambiguous.with_suffix(".claimed").write_text("{}")
        ambiguous.with_suffix(".output").touch()
        project = str(uuid.uuid4())
        invalid.with_suffix(".request").write_text(json.dumps(dict(self.item, project=None)))
        valid.with_suffix(".request").write_text(json.dumps(dict(self.item, project=project)))
        env = dict(os.environ, ANTIGRAVITY_EXECUTABLE_DATA_DIR=str(self.directory),
                   PATH=str(self.directory) + os.pathsep + os.environ["PATH"])
        worker = subprocess.Popen([sys.executable, "-B", BRIDGE, "serve", project], env=env)
        try:
            deadline = time.monotonic() + 5
            while not (queue / "ready.json").exists() and time.monotonic() < deadline:
                time.sleep(0.02)
            self.assertTrue((queue / "ready.json").is_file())
            self.assertTrue(json.loads(abandoned.with_suffix(".result").read_bytes())["retryable"])
            self.assertFalse(abandoned.with_suffix(".claimed").exists())
            self.assertFalse(legacy.with_suffix(".claimed").exists())
            self.assertTrue(json.loads(ambiguous.with_suffix(".result").read_bytes())["deliveryUncertain"])
            self.assertTrue(ambiguous.with_suffix(".claimed").exists())
            while not valid.with_suffix(".result").exists() and time.monotonic() < deadline:
                time.sleep(0.02)
            self.assertEqual(json.loads(valid.with_suffix(".result").read_bytes())["exitCode"], 0)
            while invalid.with_suffix(".claimed").exists() or not invalid.with_suffix(".result").exists():
                if time.monotonic() >= deadline:
                    self.fail("The invalid preflight retained its claim")
                time.sleep(0.02)
            self.assertEqual(json.loads(invalid.with_suffix(".result").read_bytes())["error"], "Project mismatch.")
            self.assertFalse(invalid.with_suffix(".output").exists())
        finally:
            worker.terminate()
            worker.wait(timeout=2)

    def test_null_optional_project_fields(self):
        folders = bridge["project_folders"]
        self.assertEqual(list(folders({"projectResources": None})), [])
        self.assertEqual(list(folders({"projectResources": {"resources": [None, {"gitFolder": None},
                                                                               {"folderUri": self.directory.as_uri()}]}})),
                         [self.directory.resolve()])
        config = self.directory / "config.json"
        project = str(uuid.uuid4())
        name = "concertino-" + project
        config.write_text(json.dumps({"sidecars": {name: {"projectId": None}, "other": {"enabled": True}}}))
        bridge["configure_project"](self.directory, name, project)
        self.assertEqual(json.loads(config.read_bytes())["sidecars"], {
            name: {"projectId": project, "enabled": True}, "other": {"enabled": True},
        })
