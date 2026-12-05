import importlib.util
from pathlib import Path
import unittest


path = Path(__file__).resolve().parents[2] / "Scripts/ConfigureSessionHooks.py"
spec = importlib.util.spec_from_file_location("concertino_configure_hooks", path)
hooks = importlib.util.module_from_spec(spec)
spec.loader.exec_module(hooks)
app = Path("/tmp/With Space/Concertino.app/Contents/MacOS/Concertino")


class ConfigureHooksTests(unittest.TestCase):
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
