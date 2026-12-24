"""Run the actual pre-push hook against isolated commits, without building Swift."""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[2]
ALPHA = "refs/heads/alpha"


class PrePushTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory(prefix="concertino hook ")
        self.addCleanup(temp.cleanup)
        self.repo = Path(temp.name)
        self.env = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
        self.env.update(GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_NOSYSTEM="1", TMPDIR=temp.name)
        self.git("init", "-q")
        for path in ("README.md", "README.zh-CN.md", "README.ja.md", "docs/index.html", "docs/releases.js",
                     "Sources/Concertino/Probe/AppUpdates.py", "Resources/Info.plist",
                     "Tests/ProbeTests/test_app_updates.py"):
            (self.repo / path).parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(ROOT / path, self.repo / path)
        (self.repo / "Makefile").write_text("ci:\n\t@echo FULL-CI\n")
        self.base = self.commit()

    def git(self, *args):
        return subprocess.check_output(["git", *args], cwd=self.repo, env=self.env, text=True).strip()

    def commit(self):
        self.git("add", "-A")
        self.git("-c", "user.name=Test", "-c", "user.email=test@example.invalid", "commit", "-qm", "fixture")
        return self.git("rev-parse", "HEAD")

    def push(self, commit, base=None):
        result = subprocess.run(["bash", ROOT / ".githooks/pre-push"], cwd=self.repo, env=self.env,
                                input=f"{ALPHA} {commit} {ALPHA} {base or self.base}\n",
                                capture_output=True, text=True)
        self.assertFalse(list(self.repo.glob("concertino-ci.*")))
        return result

    def test_readmes_and_nested_site_files_use_only_the_committed_download_links(self):
        for name in ("README.md", "README.zh-CN.md", "README.ja.md", "docs/assets/a b/图.png"):
            path = self.repo / name
            path.parent.mkdir(parents=True, exist_ok=True)
            with path.open("a") as f:
                f.write("\n")
            revision = self.commit()
            result = self.push(revision)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertNotIn("FULL-CI", result.stdout)
        (self.repo / "docs/index.html").write_text("broken link")
        self.assertEqual(self.push(revision).returncode, 0)
        broken = self.commit()
        self.git("restore", "--source", self.base, "docs/index.html")
        self.assertNotEqual(self.push(broken).returncode, 0)

    def test_switching_one_localized_download_ahead_of_publication_blocks_push(self):
        readme = self.repo / "README.ja.md"
        readme.write_text(readme.read_text().replace("/releases/download/", "/releases/download/next/", 1))
        result = self.push(self.commit())
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("README.ja.md", result.stderr)

    def test_earlier_code_change_and_move_into_docs_still_run_full_ci(self):
        source = self.repo / "Sources/Concertino/Feature.swift"
        source.write_text("struct Feature {}")
        changed = self.commit()
        (self.repo / "docs/site.css").write_text("body {}")
        self.assert_full_ci(self.push(self.commit()))
        source.rename(self.repo / "docs/Feature.swift")
        self.assert_full_ci(self.push(self.commit(), changed))

    def test_only_root_readmes_qualify_and_full_ci_failure_blocks_the_push(self):
        (self.repo / "Sources/README.md").write_text("nested")
        self.assert_full_ci(self.push(self.commit()))
        (self.repo / "Makefile").write_text("ci:\n\t@false\n")
        broken = self.commit()
        self.git("restore", "--source", self.base, "Makefile")
        self.assertNotEqual(self.push(broken).returncode, 0)

    def test_new_missing_or_divergent_remote_requires_full_ci(self):
        (self.repo / "docs/site.css").write_text("body {}")
        tip = self.commit()
        for base in ("0" * len(tip), "1" * len(tip)):
            self.assert_full_ci(self.push(tip, base))
        self.assert_full_ci(self.push(self.base, tip))

    def assert_full_ci(self, result):
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("FULL-CI", result.stdout)
