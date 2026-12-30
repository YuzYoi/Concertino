import Foundation
import SystemConfiguration
import ConcertinoCore

/// VPN service state and system proxy configuration answer different questions.
/// In particular, neither a proxy nor an arbitrary utun interface proves a VPN is connected.
struct VPNStatus: Equatable, Sendable {
    let connected: [String]?
    let proxies: [String]?
    var localPort: Int?

    static func read(includingVPN: Bool = true) -> Self {
        let settings = SCDynamicStoreCopyProxies(nil) as? [String: Any]
        let port = SystemProxy.protocols.compactMap { kind -> Int? in
            guard (settings?[kind + "Enable"] as? NSNumber)?.boolValue == true,
                  settings?[kind + "Proxy"] as? String == "127.0.0.1" else { return nil }
            return settings?[kind + "Port"] as? Int
        }.first
        return Self(connected: includingVPN ? connectedServices() : nil, proxies: settings.map(proxyTypes), localPort: port)
    }

    static func proxyTypes(_ settings: [String: Any]) -> [String] {
        let flags = [(kSCPropNetProxiesHTTPEnable, "HTTP"), (kSCPropNetProxiesHTTPSEnable, "HTTPS"),
                     (kSCPropNetProxiesSOCKSEnable, "SOCKS"), (kSCPropNetProxiesProxyAutoConfigEnable, "PAC"),
                     (kSCPropNetProxiesProxyAutoDiscoveryEnable, "WPAD")]
        return flags.compactMap { key, name in (settings[key as String] as? NSNumber)?.boolValue == true ? name : nil }
    }

    private static func connectedServices() -> [String]? {
        guard let prefs = SCPreferencesCreate(nil, "Concertino" as CFString, nil),
              let services = SCNetworkServiceCopyAll(prefs) as? [SCNetworkService] else { return nil }
        return services.compactMap { service -> String? in
            guard SCNetworkServiceGetEnabled(service), let interface = SCNetworkServiceGetInterface(service),
                  let type = SCNetworkInterfaceGetInterfaceType(interface) as String? else { return nil }
            let child = SCNetworkInterfaceGetInterface(interface).flatMap(SCNetworkInterfaceGetInterfaceType) as String?
            guard type == "VPN" || type == "IPSec" || type == "L2TP" || (type == "PPP" && child == "L2TP"),
                  let id = SCNetworkServiceGetServiceID(service),
                  let connection = SCNetworkConnectionCreateWithServiceID(nil, id, nil, nil),
                  SCNetworkConnectionGetStatus(connection) == .connected else { return nil }
            return SCNetworkServiceGetName(service) as String? ?? "VPN"
        }.sorted()
    }

    func vpnLabel(in lang: AppLanguage) -> String {
        guard let connected else { return lang.text("Unavailable") }
        return connected.isEmpty ? lang.text("None reported") : connected.joined(separator: ", ")
    }

    func proxyLabel(in lang: AppLanguage) -> String {
        guard let proxies else { return lang.text("Unavailable") }
        return proxies.isEmpty ? lang.text("None reported") : proxies.joined(separator: " · ")
    }
}

extension VPNPreferences {
    func showsAppTraffic(hasProfile: Bool, managed: Bool) -> Bool {
        switch source {
        case .system: return false
        case .automatic: return managed || hasProfile
        case .mihomo: return true
        }
    }

    func trafficSocket(controller: String?, managed: Bool) -> String? {
        switch source {
        case .system: nil
        case .automatic: managed ? controller : nil
        case .mihomo: customPath
        }
    }

    func applications(sockets: VPSSocketSnapshot?, controller: String?, managed: Bool = false,
                      includeDetails: Bool = false, includeRuleMatches: Bool = false,
                      outbounds: MihomoController.Outbounds? = nil) async -> VPSApplicationSnapshot? {
        guard let path = trafficSocket(controller: controller, managed: managed) else { return nil }
        return await VPSDiagnostics.applicationConnections(sockets: sockets, controller: path,
            includeDetails: includeDetails, includeRuleMatches: includeRuleMatches, outbounds: outbounds)
    }
}
