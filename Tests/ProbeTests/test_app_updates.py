import importlib.util
import io
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import tempfile
import unittest
from unittest.mock import patch
from urllib.error import HTTPError

path = Path(__file__).resolve().parents[2] / "Sources/Concertino/Probe/AppUpdates.py"
spec = importlib.util.spec_from_file_location("app_updates", path)
updates = importlib.util.module_from_spec(spec)
spec.loader.exec_module(updates)
SHA = "a" * 40
OLD = "b" * 40
LOCAL = ((0, 1, 0), 99)
RELEASE = dict(tag_name="0.1.0", draft=False, prerelease=False)


def package(build="100", base="0.1.0", identifier=updates.APP_ID):
    return plistlib.dumps(dict(CFBundleIdentifier=identifier, CFBundleShortVersionString=base, CFBundleVersion=build))


class AppUpdatesTests(unittest.TestCase):
    def test_download_links_match_the_release_image(self):
        root = Path(__file__).resolve().parents[2]
        info = plistlib.loads((root / "Resources/Info.plist").read_bytes())
        # During alpha development the site still distributes the newest public
        # release. The mocked GitHub response in the updater tests can be older.
        history = (root / "docs/releases.js").read_text(encoding="utf-8")
        versions = re.findall(r"""^\s*version:\s*['"](\d+\.\d+\.\d+)['"]""", history, re.M)
        self.assertTrue(versions, "Missing public release in the website's release history")
        self.assertEqual(versions, sorted(set(versions), key=lambda v: tuple(map(int, v.split("."))), reverse=True))
        # Merging the app precedes publishing its DMG. Only the first entry
        # may be pending, and it must match the stable source being shipped.
        dated = re.findall(r"""^\s*version:\s*['"](\d+\.\d+\.\d+)['"],\s*date:\s*(null|['"]\d{4}-\d{2}-\d{2}['"])""",
                           history, re.M)
        self.assertEqual([v for v, _ in dated], versions)
        self.assertTrue(all(date != "null" for _, date in dated[1:]))
        if "ConcertinoPrerelease" not in info:
            self.assertEqual(versions[0], info["CFBundleShortVersionString"])
        published = [v for v, date in dated if date != "null"]
        self.assertTrue(published, "Keep an available public download until its replacement is live")
        version = published[0]
        asset = f"https://github.com/{updates.REPO}/releases/download/{version}/Concertino-{version}-arm64.dmg"
        # Both Mac buttons and the manual download in the FAQ.
        site = (root / "docs/index.html").read_text(encoding="utf-8")
        self.assertEqual(site.count(f'href="{asset}"'), 3, f"Check site downloads for {asset}")
        self.assertEqual(site.count("/releases/download/"), 3)
        for page in ("README.md", "README.zh-CN.md", "README.ja.md"):
            with self.subTest(page=page):
                readme = (root / page).read_text(encoding="utf-8")
                self.assertIn(f'href="{asset}"', readme)  # Header
                self.assertIn(f']({asset})', readme)  # Quick start
                self.assertEqual(readme.count("/releases/download/"), 2)

    def test_development_bundle_is_never_a_published_target(self):
        info = plistlib.loads(package(base="0.2.0"))
        info["ConcertinoPrerelease"] = "alpha.1"
        data = plistlib.dumps(info)
        self.assertEqual(updates.version(data), ((0, 2, 0), 100))
        with self.assertRaises(updates.UpdateError):
            updates.version(data, published=True)

    def test_install_rechecks_the_public_repository_without_credentials(self):
        with patch.object(updates, "build_opener") as opener, patch.object(updates, "run") as run:
            url = "https://api.github.com/repos/YuzYoi/Concertino/commits/0.1.0"
            response = opener.return_value.open.return_value.__enter__.return_value
            response.status = 200
            response.geturl.return_value = url
            response.read.return_value = SHA.encode()
            self.assertEqual(updates.api("commits/0.1.0", "application/vnd.github.sha"), SHA.encode())
            request = opener.return_value.open.call_args.args[0]
            self.assertEqual(request.full_url, url)
            self.assertEqual(request.get_header("Accept"), "application/vnd.github.sha")
            self.assertIsNone(request.get_header("Authorization"))
            self.assertIsNone(request.get_header("Cookie"))
            self.assertIsInstance(opener.call_args.args[1], updates.NoRedirects)
            response.read.assert_called_once_with(1_048_577)
            response.read.return_value = b"x" * 1_048_577
            with self.assertRaisesRegex(updates.UpdateError, "failed"):
                updates.api("commits/0.1.0")
            response.read.return_value = SHA.encode()
            response.geturl.return_value = "https://example.invalid/"
            with self.assertRaisesRegex(updates.UpdateError, "failed"):
                updates.api("commits/0.1.0")
            run.assert_not_called()

    def test_http_errors_never_request_a_login(self):
        for code, remaining, reason in [(403, "0", "rateLimited"), (429, "3", "rateLimited"),
                                        (403, "1", "failed"), (401, "1", "failed"), (302, "1", "failed")]:
            with self.subTest(code=code, remaining=remaining), patch.object(updates, "build_opener") as opener:
                opener.return_value.open.side_effect = HTTPError(
                    "https://api.github.com/", code, "", {"X-RateLimit-Remaining": remaining}, io.BytesIO())
                with self.assertRaisesRegex(updates.UpdateError, reason):
                    updates.api("releases/latest")
                opener.return_value.open.assert_called_once()

    def test_only_latest_release_can_be_installed_and_is_pinned_to_a_commit(self):
        for name in ("0.1.0", "v0.1.0"):
            with patch.object(updates, "api", side_effect=[
                     json.dumps(dict(RELEASE, tag_name=name)), SHA.encode(), package()]) as api:
                ref, commit, data = updates.target(LOCAL)
                self.assertEqual((ref, commit, data), ("refs/tags/" + name, SHA, package()))
                self.assertEqual([call.args for call in api.call_args_list], [
                    ("releases/latest",), ("commits/" + name, "application/vnd.github.sha"),
                    ("contents/Resources/Info.plist?ref=" + SHA, "application/vnd.github.raw+json")
                ])

    def test_release_rejects_downgrades_reused_builds_drafts_and_mismatches(self):
        for name, data in [("0.1.0", package("9")), ("0.1.0", package("99")),
                           ("0.0.9", package(base="0.0.9")), ("0.2.0", package("99", "0.2.0"))]:
            with patch.object(updates, "api", side_effect=[json.dumps(dict(RELEASE, tag_name=name)), SHA.encode(), data]):
                with self.assertRaisesRegex(updates.UpdateError, "changed"):
                    updates.target(LOCAL)
        for change in [dict(tag_name="0.1.1"), dict(tag_name="alpha"), dict(tag_name="0.1.0-beta"),
                       dict(prerelease=True), dict(draft=True)]:
            with patch.object(updates, "api", side_effect=[json.dumps(dict(RELEASE, **change)), SHA.encode(), package()]):
                with self.assertRaisesRegex(updates.UpdateError, "failed"):
                    updates.target(LOCAL)

    def test_invalid_metadata_never_installs(self):
        for raw in [package("099"), package("0"), package(-1), package("12.3"),
                    package(base="0.1"), package(identifier="other")]:
            with self.assertRaises(updates.UpdateError):
                updates.version(raw)
        for ref in (b"HEAD", b"-" * 40, b"x" * 40):
            with patch.object(updates, "api", side_effect=[json.dumps(RELEASE), ref]):
                with self.assertRaises(updates.UpdateError):
                    updates.target(LOCAL)

    def test_legacy_actions_and_moved_ref_cannot_start_installation(self):
        with patch.object(updates, "install") as install, patch.object(Path, "read_bytes", return_value=package("99")), \
             patch.object(updates, "target", return_value=("refs/tags/0.1.0", SHA, package())) as target:
            for arguments in [["check", "beta"], ["install", "beta", SHA, "100"], ["install", "alpha", "100"]]:
                with patch("sys.argv", ["app", *arguments]):
                    with self.assertRaisesRegex(updates.UpdateError, "stopped"):
                        updates.main()
            target.assert_not_called()
            with patch("sys.argv", ["app", "install", OLD, "100"]):
                with self.assertRaisesRegex(updates.UpdateError, "changed"):
                    updates.main()
            install.assert_not_called()
            with patch("sys.argv", ["app", "install", SHA, "100"]):
                updates.main()
            self.assertEqual(install.call_args.args[1:], (100, "refs/tags/0.1.0", SHA, package()))
            self.assertFalse(install.call_args.kwargs["reconnect"])
            with patch("sys.argv", ["app", "install", SHA, "100", "--reconnect"]):
                updates.main()
            self.assertTrue(install.call_args.kwargs["reconnect"])

    def test_isolated_git_fetch_checks_commit_before_checkout(self):
        with tempfile.TemporaryDirectory() as tmp, \
             patch.object(updates, "run", side_effect=[b"", b"", OLD.encode()]) as run:
            with self.assertRaisesRegex(updates.UpdateError, "changed"):
                updates.checkout(Path(tmp), "refs/tags/0.1.0", SHA, package())
            self.assertEqual(run.call_count, 3)
            self.assertIn("https://github.com/YuzYoi/Concertino.git", run.call_args_list[1].args[0])
            for call in run.call_args_list:
                self.assertEqual(call.kwargs["cwd"], Path(tmp))
                self.assertNotIn("checkout", call.args[0])
                self.assertEqual([a for a in call.args[0] if a.startswith("credential.helper")], ["credential.helper="])
                self.assertIn("http.followRedirects=false", call.args[0])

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
                        updates.install(app, os.getppid(), "refs/tags/0.1.0", SHA, package())
                    handoff.assert_not_called()

    def test_only_explicit_install_with_verified_package_launches_relay(self):
        with tempfile.TemporaryDirectory() as tmp:
            app = Path(tmp) / "build/Concertino.app"
            (Path(tmp) / ".git").mkdir()
            with patch.object(updates, "identity", return_value="A" * 40), patch.object(updates, "checkout"), \
                 patch.object(updates, "run") as build, patch.object(updates, "verify_package") as verify, \
                 patch.object(subprocess, "Popen") as handoff:
                handoff.return_value.__enter__.return_value.wait.return_value = 0
                updates.install(app, os.getppid(), "refs/tags/0.1.0", SHA, package())
                self.assertEqual(build.call_args.args[0], ["/usr/bin/make", "prepare-local"])
                self.assertEqual(build.call_args.kwargs["env"]["CONCERTINO_SIGNED_APP"], str(app))
                verify.assert_called_once()
                self.assertEqual(handoff.call_args.args[0][1:], ["--install-from-menu", str(os.getppid()), str(app)])
                self.assertTrue(handoff.call_args.kwargs["start_new_session"])
                updates.install(app, os.getppid(), "refs/tags/0.1.0", SHA, package(), reconnect=True)
                self.assertEqual(handoff.call_args.args[0][-1], "--reconnect")

    def test_no_token_prompt_or_remote_proxy_inheritance(self):
        with patch.dict(os.environ, {"GITHUB_TOKEN": "placeholder", "GH_TOKEN": "placeholder", "GIT_ASKPASS": "other"}), \
             patch.object(updates, "getproxies", return_value={"https": "http://remote.invalid:123"}):
            env = updates.environment()
            self.assertTrue({"GH_TOKEN", "GITHUB_TOKEN", "GIT_ASKPASS", "HTTPS_PROXY"}.isdisjoint(env))
            self.assertEqual(env["GIT_TERMINAL_PROMPT"], "0")
        with patch.object(updates, "getproxies", return_value={"https": "http://127.0.0.1:32000"}):
            self.assertEqual(updates.environment()["HTTPS_PROXY"], "http://127.0.0.1:32000")
