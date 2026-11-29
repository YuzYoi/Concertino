import importlib.util
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch


script = Path(__file__).resolve().parents[2] / "Sources/Concertino/Probe/vps_inbounds.py"
spec = importlib.util.spec_from_file_location("vps_inbounds", script)
probe = importlib.util.module_from_spec(spec)
spec.loader.exec_module(probe)


class InboundDiscoveryTests(unittest.TestCase):
    def test_mixed_files_preserve_configured_routes_and_listeners(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            fragments = root / "conf.d"
            fragments.mkdir()
            (root / "01-valid.json").write_text('{"inbounds":[{"protocol":"vless","port":443}]}')
            (root / "02-invalid.json").write_text("{")
            (fragments / "03-invalid.json").write_bytes(b"\xff")
            (fragments / "04-unreadable.json").touch()
            (fragments / "05-valid.json").write_text('{"inbounds":[{"type":"anytls","listen_port":7443}]}')
            read = Path.read_text

            def read_config(file, **kwargs):
                if file.name == "04-unreadable.json":
                    raise PermissionError(file)
                return read(file, **kwargs)

            listener = 'LISTEN 0 128 *:9443 *:* users:(("anytls-server",pid=1,fd=3))'
            with patch.object(Path, "read_text", read_config), patch.object(
                probe.subprocess, "run", return_value=subprocess.CompletedProcess([], 0, listener)
            ):
                self.assertEqual(probe.discover([root]), [
                    {"kind": "anytls", "port": 7443},
                    {"kind": "anytls", "port": 9443},
                    {"kind": "vless", "port": 443},
                ])

    def test_invalid_files_alone_do_not_count_as_an_inspected_config(self):
        with tempfile.TemporaryDirectory() as directory, patch.object(probe.subprocess, "run", side_effect=FileNotFoundError):
            root = Path(directory)
            config = root / "config.json"
            config.write_text('{"inbounds":null}')
            with self.assertRaises(ValueError):
                probe.discover([root])
            config.write_text('{"inbounds":[]}')
            self.assertEqual(probe.discover([root]), [])
