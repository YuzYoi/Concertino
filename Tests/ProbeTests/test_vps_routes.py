import json
import subprocess
import tempfile
import unittest
from pathlib import Path


SCRIPT = Path(__file__).resolve().parents[2] / "Sources/Concertino/Probe/vps_routes.rb"


class VPSRouteDiscoveryTests(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.root = Path(scratch.name)
        self.profile = self.root / "clash.yaml"

    def routes(self, hosts, aliases=None):
        hosts = [hosts] if isinstance(hosts, str) else hosts
        if aliases is None:
            args = [str(SCRIPT), "list", str(self.profile), "-", "-", "-", *hosts]
        else:
            # Resolve only against test records. The real DNS or upstream
            # service is unnecessary for matching the named endpoint.
            load = """
                require ARGV.shift
                profile = ARGV.shift
                aliases = JSON.parse(ARGV.shift)
                resolver = -> (host) { aliases.fetch(host) }
                puts JSON.generate(VPSRoutes.routes(profile, ARGV, resolver: resolver))
            """
            args = ["-e", load, str(SCRIPT), str(self.profile), json.dumps(aliases), *hosts]
        return subprocess.run(["/usr/bin/ruby", *args], capture_output=True, text=True, timeout=8)

    def test_inline_nodes_are_independent_of_unrelated_yaml_aliases(self):
        self.profile.write_text("""
extensions: &extension {example: true}
unused: *extension
proxies:
  - {name: Inline, type: vless, server: 192.0.2.10, port: 443}
  - {name: Detoured, type: anytls, server: 192.0.2.10, port: 8443, dialer-proxy: Inline}
""")
        result = self.routes("192.0.2.10", aliases={})
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(json.loads(result.stdout), [{"name": "Inline", "kind": "VLESS", "port": 443}])

    def test_local_provider_routes_follow_provider_names_filters_and_dialer(self):
        (self.root / "provider.yaml").write_text("""
proxies:
  - {name: Keep secure, type: anytls, server: fixture.invalid, port: 9443, password: private-value}
  - {name: Keep filtered, type: vless, server: fixture.invalid, port: 443}
  - {name: Drop, type: anytls, server: fixture.invalid, port: 8443}
  - {name: Keep detoured, type: anytls, server: fixture.invalid, port: 443, dialer-proxy: other}
""")
        self.profile.write_text("""
proxy-providers:
  local:
    type: file
    path: provider.yaml
    filter: ^Keep
    exclude-filter: filtered
    override:
      additional-prefix: "Local "
  remote:
    type: http
    url: https://do-not-fetch.invalid/subscription
""")
        result = self.routes("fixture.invalid", aliases={})
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(json.loads(result.stdout), [{"name": "Local Keep secure", "kind": "AnyTLS", "port": 9443}])
        self.assertNotIn("private-value", result.stdout)

    def test_hostname_ip_equivalence_requires_an_unambiguous_answer(self):
        self.profile.write_text("""
proxies:
  - {name: Test VPS, type: anytls, server: fixture.invalid, port: 9443}
""")
        one = self.routes("192.0.2.10", {"fixture.invalid": ["192.0.2.10", "::ffff:192.0.2.10"]})
        self.assertEqual(one.returncode, 0, one.stderr)
        self.assertEqual(json.loads(one.stdout), [{"name": "Test VPS", "kind": "AnyTLS", "port": 9443}])

        many = self.routes("192.0.2.10", {"fixture.invalid": ["192.0.2.10", "192.0.2.11"]})
        self.assertNotEqual(many.returncode, 0, "A multi-address DNS response does not identify one VPS")

        with self.profile.open("a") as profile:
            profile.write("  - {name: Another, type: vless, server: other.invalid, port: 443}\n")
        ambiguous = self.routes("192.0.2.10", {"fixture.invalid": ["192.0.2.10"], "other.invalid": ["192.0.2.10"]})
        self.assertNotEqual(ambiguous.returncode, 0)

    def test_saved_hostname_matches_literal_proxy_address_without_mixing_address_families(self):
        self.profile.write_text("""
proxies:
  - {name: Test, type: vless, server: "2001:0db8:0:0::7", port: 443}
""")
        result = self.routes("fixture.invalid", {"fixture.invalid": ["2001:db8::7"]})
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(json.loads(result.stdout), [{"name": "Test", "kind": "VLESS", "port": 443}])

    def test_unreadable_provider_does_not_claim_an_ssh_fallback(self):
        self.profile.write_text("proxy-providers: {file: {type: file, path: missing.yaml}}")
        self.assertNotEqual(self.routes("192.0.2.10").returncode, 0)


if __name__ == "__main__":
    unittest.main()
