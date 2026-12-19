import importlib.util
import json
import os
from pathlib import Path
import plistlib
import subprocess
import tempfile
import unittest
from unittest.mock import patch

path = Path(__file__).resolve().parents[2] / "Sources/Concertino/Probe/AppUpdates.py"
spec = importlib.util.spec_from_file_location("app_updates", path)
updates = importlib.util.module_from_spec(spec)
spec.loader.exec_module(updates)
SHA = "a" * 40
OLD = "b" * 40
LOCAL = ((0, 1, 0), 99)


def package(build="100", base="0.1.0", identifier=updates.APP_ID):
    return plistlib.dumps(dict(CFBundleIdentifier=identifier, CFBundleShortVersionString=base, CFBundleVersion=build))


class AppUpdatesTests(unittest.TestCase):
    def test_beta_pins_version_to_branch_commit_and_compares_numbers(self):
        for number, status in [("9", "ahead"), ("99", "current"), ("100", "available")]:
            with self.subTest(build=number), patch.object(updates, "api", side_effect=[SHA.encode(), package(number)]) as api:
                result, ref, _ = updates.target("beta", LOCAL)
                self.assertEqual(ref, "refs/heads/alpha")
                self.assertEqual(result, dict(status=status, version="0.1.0-alpha." + number, commit=SHA))
                self.assertEqual(api.call_args_list[0].args[0], "commits/alpha")
                self.assertEqual(api.call_args_list[1].args[0], "contents/Resources/Info.plist?ref=" + SHA)

    def test_stable_uses_latest_published_tag_not_main_and_rejects_downgrades(self):
        release = dict(tag_name="0.1.0", draft=False, prerelease=False)
        for build, expected in [("51", "ahead"), ("100", "available")]:
            with patch.object(updates, "api", side_effect=[json.dumps(release), SHA.encode(), package(build)]) as api:
                result, ref, _ = updates.target("stable", LOCAL)
                self.assertEqual(result["status"], expected)
                self.assertEqual(ref, "refs/tags/0.1.0")
                self.assertEqual(api.call_args_list[0].args[0], "releases/latest")
                self.assertEqual(api.call_args_list[1].args[0], "commits/0.1.0")
        for change in [dict(tag_name="0.1.1"), dict(tag_name="0.1.0-beta"), dict(prerelease=True), dict(draft=True)]:
            with patch.object(updates, "api", side_effect=[json.dumps(dict(release, **change)), SHA.encode(), package()]):
                with self.assertRaises(updates.UpdateError):
                    updates.target("stable", LOCAL)

    def test_invalid_metadata_never_reports_current(self):
        for raw in [package("099"), package("0"), package(-1), package("12.3"),
                    package(base="0.1"), package(identifier="other")]:
            with self.assertRaises(updates.UpdateError):
                updates.version(raw)
        for ref in (b"HEAD", b"-" * 40, b"x" * 40):
            with patch.object(updates, "api", return_value=ref):
                with self.assertRaises(updates.UpdateError):
                    updates.target("beta", LOCAL)

    def test_check_and_moved_ref_cannot_start_installation(self):
        with patch.object(updates, "install") as install, patch.object(Path, "read_bytes", return_value=package("99")), \
             patch.object(updates, "target", return_value=(dict(status="available", commit=SHA), "refs/heads/alpha", package())):
            with patch("sys.argv", ["app", "check", "beta"]):
                self.assertEqual(updates.main()["commit"], SHA)
            with patch("sys.argv", ["app", "install", "beta", OLD, "100"]):
                with self.assertRaisesRegex(updates.UpdateError, "changed"):
                    updates.main()
            install.assert_not_called()

    def test_isolated_git_fetch_checks_commit_before_checkout(self):
        with tempfile.TemporaryDirectory() as tmp, patch.object(updates, "GH", "/opt/homebrew/bin/gh"), \
             patch.object(updates, "run", side_effect=[b"", b"", OLD.encode()]) as run:
            with self.assertRaisesRegex(updates.UpdateError, "changed"):
                updates.checkout(Path(tmp), "refs/heads/alpha", SHA, package())
            self.assertEqual(run.call_count, 3)
            for call in run.call_args_list:
                self.assertEqual(call.kwargs["cwd"], Path(tmp))
                self.assertNotIn("checkout", call.args[0])

    def test_signing_and_build_errors_leave_the_running_app_alone(self):
        with tempfile.TemporaryDirectory() as tmp:
            app = Path(tmp) / "build/Concertino.app"
            (Path(tmp) / ".git").mkdir()
            for phase in ("identity", "checkout", "run", "verify_package"):
                with self.subTest(phase=phase), patch.object(updates, "identity", return_value="A" * 40), \
                     patch.object(updates, "checkout"), patch.object(updates, "run"), \
                     patch.object(updates, "verify_package"), patch.object(subprocess, "Popen") as handoff:
                    getattr(updates, phase).side_effect = OSError()
                    with self.assertRaises(updates.UpdateError):
                        updates.install(app, os.getppid(), "refs/heads/alpha", SHA, package())
                    handoff.assert_not_called()

    def test_only_explicit_install_with_verified_package_launches_relay(self):
        with tempfile.TemporaryDirectory() as tmp:
            app = Path(tmp) / "build/Concertino.app"
            (Path(tmp) / ".git").mkdir()
            with patch.object(updates, "identity", return_value="A" * 40), patch.object(updates, "checkout"), \
                 patch.object(updates, "run") as build, patch.object(updates, "verify_package") as verify, \
                 patch.object(subprocess, "Popen") as handoff:
                handoff.return_value.__enter__.return_value.wait.return_value = 0
                updates.install(app, os.getppid(), "refs/heads/alpha", SHA, package())
                self.assertEqual(build.call_args.args[0], ["/usr/bin/make", "prepare-local"])
                self.assertEqual(build.call_args.kwargs["env"]["CONCERTINO_SIGNED_APP"], str(app))
                verify.assert_called_once()
                self.assertEqual(handoff.call_args.args[0][1:], ["--install-from-menu", str(os.getppid()), str(app)])
                self.assertTrue(handoff.call_args.kwargs["start_new_session"])

    def test_no_token_prompt_or_remote_proxy_inheritance(self):
        with patch.dict(os.environ, {"GITHUB_TOKEN": "placeholder", "GIT_ASKPASS": "other"}), \
             patch.object(updates, "getproxies", return_value={"https": "http://remote.invalid:123"}):
            env = updates.environment()
            self.assertTrue({"GITHUB_TOKEN", "GIT_ASKPASS", "HTTPS_PROXY"}.isdisjoint(env))
            self.assertEqual(env["GH_PROMPT_DISABLED"], "1")
            self.assertEqual(env["GIT_TERMINAL_PROMPT"], "0")
        with patch.object(updates, "getproxies", return_value={"https": "http://127.0.0.1:32000"}):
            self.assertEqual(updates.environment()["HTTPS_PROXY"], "http://127.0.0.1:32000")
