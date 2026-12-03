import json
import runpy
import tempfile
import unittest
import uuid
from pathlib import Path
from unittest.mock import patch


bridge = runpy.run_path(str(Path(__file__).resolve().parents[2] / "Sources/Concertino/Probe/DesktopSidecar.py"))


class ProjectRecoveryTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.home = Path(temp.name)
        self.folder = self.home / "My project"
        self.folder.mkdir()
        self.projects = self.home / ".gemini/config/projects"
        self.projects.mkdir(parents=True)
        self.owner = str(uuid.uuid4())
        self.name = "concertino-" + self.owner
        self.target = self.projects / (self.owner + ".json")

    def add_copy(self, folder):
        copy = str(uuid.uuid4())
        doc = {"id": copy, "sidecar": {"sidecarId": self.name}, "permissionGrants": {"unrelated": True},
               "projectResources": {"resources": [{"gitFolder": {"folderUri": folder.as_uri(), "defaultBranch": "main"}}]}}
        (self.projects / (copy + ".json")).write_text(json.dumps(doc))

    def test_connect_restores_and_retries_with_original_project_id(self):
        self.add_copy(self.folder)

        def desktop_binds_worker(_):
            doc = json.loads(self.target.read_bytes())
            doc["sidecar"] = {"sidecarId": self.name}
            self.target.write_text(json.dumps(doc))

        install = bridge["install"]
        with patch.object(Path, "home", return_value=self.home), patch.object(bridge["time"], "sleep", desktop_binds_worker), \
                patch.dict(install.__globals__, worker_ready=lambda *args: True):
            install(self.owner, self.folder, restore=True)
            first = self.target.read_bytes()
            install(self.owner, self.folder, restore=True)
        self.assertEqual(first, self.target.read_bytes())
        doc = json.loads(first)
        self.assertEqual((doc["id"], doc["name"]), (self.owner, self.folder.name))
        self.assertEqual(doc["projectResources"]["resources"], [{"gitFolder": {"folderUri": self.folder.resolve().as_uri(), "defaultBranch": "main"}}])
        self.assertNotIn("permissionGrants", doc)
        config = json.loads((self.projects.parent / "config.json").read_bytes())
        self.assertEqual(config["sidecars"][self.name], {"projectId": self.owner, "enabled": True})

    def test_cannot_restore_an_ambiguous_or_reassigned_project(self):
        self.add_copy(self.folder)
        self.add_copy(self.home)
        with self.assertRaises(ValueError):
            bridge["restore_project"](self.target, self.owner, self.folder)
        self.assertFalse(self.target.exists())
        self.target.write_text('{"id": "already here"}')
        with self.assertRaises((FileExistsError, ValueError)):
            bridge["restore_project"](self.target, self.owner, self.folder)
        self.assertEqual(self.target.read_text(), '{"id": "already here"}')
