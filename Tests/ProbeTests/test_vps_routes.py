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

    def routes(self, host, aliases=None):
        if aliases is None:
            args = [str(SCRIPT), "list", str(self.profile), "-", "-", "-", host]
        else:
            # Resolve only against test records. The real DNS or upstream
            # service is unnecessary for matching the named endpoint.
            load = """
                require ARGV.shift
                profile = ARGV.shift
                aliases = JSON.parse(ARGV.shift)
                resolver = -> (host) {
                    values = aliases.fetch(host)
                    sleep 10 if values.nil?
                    values
                }
                puts JSON.generate(VPSRoutes.routes(profile, ARGV.fetch(0), resolver: resolver))
            """
            args = ["-e", load, str(SCRIPT), str(self.profile), json.dumps(aliases), host]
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

    def test_exact_and_unambiguous_alias_routes_are_both_retained(self):
        self.profile.write_text("""
proxies:
  - {name: Literal, type: vless, server: 192.0.2.10, port: 443}
  - {name: Named, type: anytls, server: fixture.invalid, port: 9443}
""")
        expected = {"Literal", "Named"}
        for host in ["fixture.invalid", "192.0.2.10"]:
            with self.subTest(host=host):
                result = self.routes(host, {"fixture.invalid": ["192.0.2.10"]})
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual({item["name"] for item in json.loads(result.stdout)}, expected)

    def test_exact_route_survives_ambiguous_or_slow_aliases(self):
        self.profile.write_text("""
proxies:
  - {name: Exact, type: vless, server: 192.0.2.10, port: 443}
  - {name: Alternative, type: anytls, server: first.invalid, port: 9443}
  - {name: Another, type: anytls, server: second.invalid, port: 8443}
""")
        for answers in [
            {"first.invalid": ["192.0.2.10"], "second.invalid": ["192.0.2.10"]},
            {"first.invalid": ["192.0.2.10"], "second.invalid": None},
        ]:
            with self.subTest(answers=answers):
                result = self.routes("192.0.2.10", answers)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(json.loads(result.stdout), [{"name": "Exact", "kind": "VLESS", "port": 443}])

    def test_unreadable_provider_does_not_claim_an_ssh_fallback(self):
        self.profile.write_text("proxy-providers: {file: {type: file, path: missing.yaml}}")
        self.assertNotEqual(self.routes("192.0.2.10").returncode, 0)

    def test_empty_and_null_optional_sections(self):
        for profile in ["", "# no routes\n", "proxies:\nproxy-providers: NULL\n", "proxies: ~\nproxy-providers: !!null null\n"]:
            with self.subTest(profile=profile):
                self.profile.write_text(profile)
                result = self.routes("192.0.2.10", aliases={})
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(json.loads(result.stdout), [])
        self.profile.write_text('proxies: "null"\n')
        self.assertNotEqual(self.routes("192.0.2.10", aliases={}).returncode, 0)

        (self.root / "provider.yaml").write_text("""
proxies:
  - {name: Included, type: anytls, server: 192.0.2.10, port: 9443, dialer-proxy: null}
  - {name: Excluded, type: vless, server: 192.0.2.10, port: 443}
""")
        self.profile.write_text("""
proxy-providers:
  ignored: null
  provider: {type: file, path: provider.yaml, override: null, exclude-type: VLESS}
""")
        result = self.routes("192.0.2.10", aliases={})
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(json.loads(result.stdout), [{"name": "Included", "kind": "AnyTLS", "port": 9443}])

    def test_dual_stack_dns_keeps_a_unique_answer_in_the_literal_family(self):
        self.profile.write_text("""
proxies:
  - {name: Dual, type: anytls, server: fixture.invalid, port: 9443}
""")
        for host in ["192.0.2.10", "2001:db8::2"]:
            with self.subTest(host=host):
                result = self.routes(host, {"fixture.invalid": ["192.0.2.10", "2001:db8::2"]})
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(json.loads(result.stdout), [{"name": "Dual", "kind": "AnyTLS", "port": 9443}])
        result = self.routes("192.0.2.10", {"fixture.invalid": ["192.0.2.10", "192.0.2.11", "2001:db8::2"]})
        self.assertNotEqual(result.returncode, 0)

    def test_route_filter_escapes_re2_punctuation_and_mihomo_separator(self):
        code = "require ARGV.shift; puts VPSRoutes.exact_name_filter(ARGV.fetch(0))"
        result = subprocess.run(["/usr/bin/ruby", "-e", code, str(SCRIPT), "VPS HK (A) `2`"],
                                capture_output=True, text=True, timeout=8)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.strip(), r"^VPS HK \(A\) \x602\x60$")

    def test_unavailable_route_does_not_discard_a_working_sibling(self):
        load = r"""
            require ARGV.fetch(0)
            module Kernel
              def sleep(_seconds); end
            end
            class TCPServer
              def self.new(_host, _port)
                @number = (@number || 35000) + 1
                Struct.new(:addr) do
                  def close; @closed = true; end
                  def closed?; @closed; end
                end.new([nil, @number])
              end
            end
            module Process
              def self.spawn(*); 54321; end
              def self.kill(*); end
              def self.wait(*); end
            end
            module Open3
              def self.capture2(*args, err: nil, stdin_data: nil)
                status = Struct.new(:success?, :exitstatus).new(true, 0)
                endpoint = args.last
                if endpoint.include?('/proxies/')
                  [JSON.generate('now' => endpoint.end_with?('-1') ? 'Working' : 'REJECT'), status]
                else
                  raise 'Attempted an unavailable route' unless args.include?('http://127.0.0.1:35002')
                  raise 'Credential must be on standard input' unless stdin_data =~ /\Aproxy-user = "probe:([0-9a-f]{48})"\n\z/
                  credential = Regexp.last_match(1)
                  if args.include?('--proxy-user') || args.any? { |arg| arg.include?(credential) }
                    raise 'Credential leaked into arguments'
                  end
                  raise 'Missing curl guard' unless args.each_cons(2).include?(['--config', '-']) && args.each_cons(2).include?(['--proto', '=https'])
                  ["200 #{VPSRoutes::BYTES} 0.1", status]
                end
              end
            end
            source = {data: "proxies: []\n", settings: {}}
            nodes = ['Unavailable', 'Working'].map do |name|
              {metadata: {'name' => name, 'port' => 443, 'kind' => 'VLESS'}, source: source}
            end
            flows = []
            result = VPSRoutes.measure(nodes, '/usr/bin/true', 'https://test.invalid/down', 'https://test.invalid/up') { |flow| flows << flow }
            puts JSON.generate([result, flows])
        """
        result = subprocess.run(["/usr/bin/ruby", "-e", load, str(SCRIPT)], capture_output=True, text=True, timeout=8)
        self.assertEqual(result.returncode, 0, result.stderr)
        (unavailable, working), flows = json.loads(result.stdout)
        self.assertTrue(unavailable["unavailable"])
        self.assertNotIn("attempts", unavailable)
        self.assertEqual(len(working["downloads"]), 4)
        self.assertEqual(len(working["uploads"]), 4)
        self.assertEqual([flow["route"] for flow in flows], ["Working"] * 8)


if __name__ == "__main__":
    unittest.main()
