import importlib.util
import os
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch


path = Path(__file__).resolve().parents[2] / "Scripts/ConfigureSessionHooks.py"
spec = importlib.util.spec_from_file_location("concertino_configure_hooks", path)
hooks = importlib.util.module_from_spec(spec)
spec.loader.exec_module(hooks)
app = Path("/tmp/With Space/Concertino.app/Contents/MacOS/Concertino")


class ConfigureHooksTests(unittest.TestCase):
    def test_hook_update_retires_only_the_obsolete_link_and_never_reinstalls_it(self):
        with TemporaryDirectory() as tmp:
            home = Path(tmp).resolve()
            bundle = home / "Test 用户/Concertino.app"
            executable = bundle / "Contents/MacOS/Concertino"
            executable.parent.mkdir(parents=True)
            executable.touch(mode=0o700)
            target = home / ".agents/skills/concertino"
            target.parent.mkdir(parents=True)
            target.symlink_to(bundle / "Contents/Resources/EnsembleApp/concertino")
            with patch.dict(os.environ, HOME=str(home), CODEX_HOME=""), patch("builtins.print"), \
                    patch("sys.argv", ["configure", str(bundle)]):
                hooks.main()
                hooks.main()
                self.assertFalse(os.path.lexists(target))
                codex, antigravity = home / ".codex/hooks.json", home / ".gemini/config/hooks.json"
                self.assertEqual(codex.read_text().count("--session-hook codex"), 1)
                self.assertEqual(antigravity.read_text().count("--session-hook antigravity"), 1)
                with patch("sys.argv", ["configure", str(bundle), "--remove"]):
                    hooks.main()
                for config in (codex, antigravity):
                    self.assertNotIn("--session-hook", config.read_text())

    def test_retirement_preserves_user_content_other_links_and_live_bundles(self):
        with TemporaryDirectory() as tmp:
            home = Path(tmp)
            bundle = home / "Concertino.app"
            source = bundle / "Contents/Resources/EnsembleApp/concertino"
            target = home / ".agents/skills/concertino"
            target.mkdir(parents=True)
            (target / "SKILL.md").write_text("personal")
            hooks.retire_bundled_link(bundle, home)
            other = target.rename(home / "personal")
            self.assertEqual((other / "SKILL.md").read_text(), "personal")
            for destination in (other, home / "missing"):
                target.symlink_to(destination)
                hooks.retire_bundled_link(bundle, home)
                self.assertEqual(os.readlink(target), str(destination))
                target.unlink()
            target.symlink_to(source)
            source.mkdir(parents=True)
            hooks.retire_bundled_link(bundle, home)
            self.assertTrue(target.is_symlink())
            source.rmdir()
            moved = target.parent.rename(home / "shared")
            target.parent.symlink_to(moved)
            hooks.retire_bundled_link(bundle, home)
            self.assertTrue(target.is_symlink())

    def test_codex_home_matches_the_app_and_mcp(self):
        home = Path("/tmp/Fixture 用户")
        for override, expected in [("", home / ".codex"), ("~/Local data", home / "Local data"),
                                   ("/private/tmp/Custom", Path("/private/tmp/Custom"))]:
            with self.subTest(override=override), patch.dict(os.environ, HOME=str(home), CODEX_HOME=override), \
                    patch("sys.argv", ["configure", "/tmp/Concertino.app", "--remove"]), \
                    patch.object(hooks, "retire_bundled_link"), \
                    patch("builtins.print"), patch.object(hooks, "update") as update:
                hooks.main()
                self.assertEqual(update.call_args_list[0].args[0], expected / "hooks.json")
                self.assertEqual(update.call_args_list[1].args[0], home / ".gemini/config/hooks.json")

    def test_null_optional_groups_can_be_installed_and_removed(self):
        for value in ({"hooks": None}, {"hooks": {"UserPromptSubmit": None}}):
            hooks.configure(value, "codex", app, False)
            entries = value["hooks"]["UserPromptSubmit"]
            self.assertEqual(len(entries), 1)
            self.assertTrue(hooks.owned(entries[0]["hooks"][0], "codex"))
            hooks.configure(value, "codex", app, True)
            self.assertEqual(value, {"hooks": {}})

    def test_malformed_unowned_handlers_survive_install_and_remove(self):
        unowned = [{"statusMessage": hooks.CODEX_LABEL, "command": None},
                   {"statusMessage": hooks.CODEX_LABEL, "command": "'unterminated"}, None]
        source = {"hooks": {"UserPromptSubmit": [{"hooks": unowned}, {"hooks": None}]}}
        hooks.configure(source, "codex", app, False)
        self.assertEqual(len(source["hooks"]["UserPromptSubmit"]), 3)
        hooks.configure(source, "codex", app, True)
        self.assertEqual(source["hooks"]["UserPromptSubmit"], [{"hooks": unowned}, {"hooks": None}])

    def test_malformed_named_antigravity_hook_is_reported_as_conflict(self):
        value = {hooks.NAME: {"PreInvocation": [{"command": None}]}}
        with self.assertRaisesRegex(ValueError, "Another Antigravity hook"):
            hooks.configure(value, "antigravity", app, False)
        self.assertEqual(value[hooks.NAME]["PreInvocation"], [{"command": None}])
