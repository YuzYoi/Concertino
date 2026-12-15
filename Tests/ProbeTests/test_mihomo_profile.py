import json
from pathlib import Path
import subprocess
import tempfile
import unittest


SCRIPT = Path(__file__).resolve().parents[2] / "Sources/Concertino/Probe/mihomo_profile.rb"


class MihomoProfileTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.file = self.root / "input.yaml"

    def parse(self, active=False, invalid=False):
        proc = subprocess.run(
            ["/usr/bin/ruby", "--disable-gems", str(SCRIPT),
             "verge" if active else "file", str(self.root if active else self.file)],
            capture_output=True, timeout=8,
        )
        self.assertEqual(proc.stderr, b"")
        if invalid:
            self.assertNotEqual(proc.returncode, 0)
            self.assertEqual(proc.stdout, b"")
            return
        self.assertEqual(proc.returncode, 0)
        return json.loads(proc.stdout)

    def test_typed_scalars_and_ordered_rules(self):
        self.file.write_text("""dns:
  listen: :1053
  enable: true
proxies: [{name: Off, type: http, server: example.org, port: 10001, password: '123'}]
rules:
- DOMAIN,example.org,DIRECT
- MATCH,Off
""")
        body = self.parse()["profile"]
        self.assertEqual(body["dns"], {"listen": ":1053", "enable": True})
        self.assertEqual(body["proxies"][0]["name"], "Off")
        self.assertEqual(body["proxies"][0]["password"], "123")
        self.assertEqual(body["proxies"][0]["port"], 10001)
        self.assertEqual(body["rules"], ["DOMAIN,example.org,DIRECT", "MATCH,Off"])

    def test_rejects_ambiguous_and_executable_inputs_without_diagnostics(self):
        for payload in ["secret: !ruby/object:ERB {}", "secret: [*ref]",
                        "a: alias\na: duplicate", "one: 1\n---\ntwo: 2",
                        "a: &a [*a]", "<<: {a: 1}", "a: " + "[" * 55 + "]" * 55]:
            self.file.write_text(payload)
            self.parse(invalid=True)
        link = self.root / "link.yaml"
        self.file.write_text("single: true")
        link.symlink_to(self.file)
        self.file = link
        self.parse(invalid=True)

    def test_uses_effective_profile_and_only_active_metadata(self):
        directory = self.root / "profiles"
        directory.mkdir()
        (directory / "saved.yaml").write_text("proxy-groups: [{name: Default}]")
        (self.root / "clash-verge.yaml").write_text("rules: ['DOMAIN,example.org,DIRECT','MATCH,Default']")
        index = {"current": "a", "items": [
            {"uid": "other", "type": "remote", "url": "https://example.org/other"},
            {"uid": "a", "type": "remote", "name": "Test", "file": "saved.yaml",
             "url": "https://example.org/feed", "ignored": "test",
             "option": {"allow_auto_update": True, "update_interval": 60}},
        ]}
        file = self.root / "profiles.yaml"
        file.write_text(json.dumps(index))
        result = self.parse(active=True)
        self.assertEqual(result["metadata"], {"name": "Test", "url": "https://example.org/feed",
                                               "baseGroups": ["Default"], "interval": 60})
        self.assertEqual(result["profile"]["rules"], ["DOMAIN,example.org,DIRECT", "MATCH,Default"])
        index["items"][1].update(type="local", file="../clash-verge.yaml")
        file.write_text(json.dumps(index))
        self.parse(active=True, invalid=True)
        index["items"][1]["file"] = "saved.yaml"
        file.write_text(json.dumps(index))
        self.assertNotIn("url", self.parse(active=True)["metadata"])
