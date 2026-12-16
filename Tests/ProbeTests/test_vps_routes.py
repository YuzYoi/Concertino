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

    def test_dns_failure_does_not_claim_ssh_and_recovers_without_a_profile_edit(self):
        self.profile.write_text("proxies: [{name: Named, type: vless, server: fixture.invalid, port: 443}]")
        self.assertNotEqual(self.routes("192.0.2.10", {"fixture.invalid": []}).returncode, 0)
        recovered = self.routes("192.0.2.10", {"fixture.invalid": ["192.0.2.10"]})
        self.assertEqual(json.loads(recovered.stdout)[0]["name"], "Named")
        unrelated = self.routes("192.0.2.10", {"fixture.invalid": ["192.0.2.11"]})
        self.assertEqual(json.loads(unrelated.stdout), [])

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

    def test_probe_uses_the_active_tun_egress_without_overriding_other_routes(self):
        (self.root / "provider.yaml").write_text("""
proxies:
  - {name: Provider, type: anytls, server: 192.0.2.10, port: 9443}
""")
        self.profile.write_text("""
interface-name: en5
external-controller-unix: /fixture/controller
proxies:
  - {name: Auto, type: vless, server: 192.0.2.10, port: 443}
  - {name: Pinned, type: vless, server: 192.0.2.10, port: 443, interface-name: en2}
proxy-providers:
  local: {type: file, path: provider.yaml, override: {interface-name: en3}}
""")
        code = """
            require ARGV.shift
            nodes = VPSRoutes.matched_nodes(ARGV.shift, '192.0.2.10')
            module VPSRoutes
              def self.live_routing(controller)
                raise 'Wrong controller' unless controller == '/fixture/controller'
                $live
              end
              def self.route_interface(address, ipv6)
                raise 'Unexpected address family' if ipv6
                $routes.fetch(address)
              end
              def self.measure_batch(nodes, _core, _download, _upload, interface)
                nodes.map { |node| node[:metadata].merge('interface' => interface) }
              end
            end
            def run(nodes, live, routes)
              $live, $routes = live, routes
              VPSRoutes.measure(nodes, '', '', '').to_h { |r| [r['name'], r['unavailable'] || r['interface']] }
            end
            tun = {'enable' => true, 'auto-detect-interface' => true, 'device' => 'utun6'}
            auto = {'interface-name' => '', 'tun' => tun}
            captured = {'192.0.2.10' => 'utun6', 'default' => 'en7'}
            puts JSON.generate([
              run(nodes, auto, captured),
              run(nodes, auto, {'192.0.2.10' => 'utun3'}),
              run(nodes, auto, captured.merge('default' => 'utun6')),
              run(nodes, auto.merge('interface-name' => 'en8'), {}),
              run(nodes, auto.merge('tun' => tun.merge('enable' => false)), {}),
              run(nodes, auto.merge('tun' => tun.merge('auto-detect-interface' => false)), {}),
              run(nodes, {}, {})
            ])
        """
        result = subprocess.run(["/usr/bin/ruby", "-e", code, str(SCRIPT), str(self.profile)],
                                capture_output=True, text=True, timeout=8)
        self.assertEqual(result.returncode, 0, result.stderr)
        auto, separate_vpn, no_exit, manual, off, no_detection, offline = json.loads(result.stdout)
        self.assertEqual(auto, {"Auto": "en7", "Pinned": None, "Provider": None})
        self.assertEqual(no_exit, dict(auto, Auto=True))
        self.assertEqual(separate_vpn, dict.fromkeys(auto))
        self.assertEqual(off, separate_vpn)
        self.assertEqual(no_detection, separate_vpn)
        self.assertEqual(manual, dict.fromkeys(auto, "en8"))
        self.assertEqual(offline, dict.fromkeys(auto, "en5"))

    def test_never_falls_back_to_an_unrelated_controller(self):
        code = """
            require ARGV.shift
            service = "/var/run/clash-verge-service/users/#{Process.uid}/verge-mihomo.sock"
            File.define_singleton_method(:socket?) { |path| path == service }
            Open3.define_singleton_method(:capture2) do |*args, **_options|
              raise 'Expected a read of the live service' unless args.last == 'http://localhost/configs' &&
                args.each_cons(2).include?(['--unix-socket', service])
              [JSON.generate('tun' => {'enable' => true, 'device' => 'utun6'}), Struct.new(:success?).new(true)]
            end
            puts JSON.generate([VPSRoutes.live_routing('/no-longer-active/other.sock'),
                                VPSRoutes.live_routing(nil), VPSRoutes.live_routing(service)])
        """
        result = subprocess.run(["/usr/bin/ruby", "-e", code, str(SCRIPT)], capture_output=True, text=True, timeout=8)
        self.assertEqual(result.returncode, 0, result.stderr)
        stale, missing, explicit = json.loads(result.stdout)
        self.assertEqual([stale, missing], [{}, {}])
        self.assertEqual(explicit["tun"]["device"], "utun6")

    def test_dual_stack_egress_respects_both_routes_to_a_named_server(self):
        code = """
            require ARGV.shift
            module VPSRoutes
              def self.resolve(_server); ['192.0.2.1', '2001:db8::1']; end
              def self.route_interface(ip, ipv6)
                raise 'Wrong address family' unless ip.include?(':') == ipv6
                ipv6 ? 'utun6' : 'en1'
              end
            end
            puts JSON.generate(['en1', 'en2', nil].map do |v6|
              VPSRoutes.tun_egress('fixture.invalid', 'utun6', {true => v6})
            end)
        """
        result = subprocess.run(["/usr/bin/ruby", "-e", code, str(SCRIPT)], capture_output=True, text=True, timeout=8)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(json.loads(result.stdout), ["en1", "unavailable", "unavailable"])

    def test_address_family_constraints_apply_per_node_and_provider(self):
        (self.root / "provider.yaml").write_text("""
proxies:
  - {name: Override, type: anytls, server: dual.invalid, port: 9443, ip-version: ipv4}
""")
        self.profile.write_text("""
proxies:
  - {name: IPv4, type: vless, server: dual.invalid, port: 443, ip-version: ipv4}
  - {name: Prefer, type: vless, server: dual.invalid, port: 443, ip-version: ipv4-prefer}
proxy-providers:
  local: {type: file, path: provider.yaml, override: {ip-version: ipv6}}
""")
        code = """
            require ARGV.shift
            module VPSRoutes
              def self.live_routing(_controller)
                {'tun' => {'enable' => true, 'auto-detect-interface' => true, 'device' => 'utun6'}}
              end
              def self.resolve(_host); ['192.0.2.1', '2001:db8::1']; end
              def self.route_interface(ip, ipv6)
                return ipv6 ? 'en2' : 'en1' if ip == 'default'
                'utun6'
              end
              def self.measure_batch(nodes, _core, _download, _upload, interface)
                nodes.map { |node| node[:metadata].merge('interface' => interface) }
              end
            end
            nodes = VPSRoutes.matched_nodes(ARGV.shift, 'dual.invalid')
            readings = VPSRoutes.measure(nodes, '', '', '')
            puts JSON.generate(readings.to_h { |r| [r['name'], r['unavailable'] || r['interface']] })
        """
        result = subprocess.run(["/usr/bin/ruby", "-e", code, str(SCRIPT), str(self.profile)],
                                capture_output=True, text=True, timeout=8)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(json.loads(result.stdout), {"IPv4": "en1", "Override": "en2", "Prefer": True})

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
              def self.spawn(*args, **options)
                config = JSON.parse(File.read(args.last))
                raise 'Missing outbound interface' unless config['interface-name'] == 'en7'
                54321
              end
              def self.kill(*); end
              def self.wait(*); end
            end
            module VPSRoutes
              def self.live_routing(_controller); {}; end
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
              {metadata: {'name' => name, 'port' => 443, 'kind' => 'VLESS'}, source: source, routing: {interface: 'en7'}}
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
