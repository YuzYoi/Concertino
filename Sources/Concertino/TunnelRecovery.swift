import AppKit
import ServiceManagement

/// The warning and the menu use the same actions. Only an explicit attempt
/// to turn on TUN can present a dialog, never a status refresh or a retry.
enum TunnelRecovery: Equatable {
    case repair, approval

    init?(_ failure: ProxyFailure?) {
        switch failure {
        case .tunnelService, .tunnelSetup: self = .repair
        case .tunnelApproval: self = .approval
        default: return nil
        }
    }

    var actionTitle: String { self == .repair ? "Repair" : "Open System Settings" }

    @MainActor func alert(in lang: AppLanguage) -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = lang.text(self == .repair ? "Repair the TUN service?" : "Allow the TUN service")
        alert.informativeText = lang.text(self == .repair
            ? "Concertino couldn’t connect to the TUN service. Approve the repair in macOS, then turn on TUN when you’re ready. Your system proxy won’t change."
            : ProxyFailure.tunnelApproval.message)
        alert.addButton(withTitle: lang.text(actionTitle))
        alert.addButton(withTitle: lang.text("Cancel")).keyEquivalent = "\u{1b}"
        return alert
    }

    @MainActor @discardableResult
    func apply(to proxy: NetworkProxy) -> Task<Void, Never>? {
        guard self == TunnelRecovery(proxy.failure), !proxy.locked, !proxy.tunEnabled else { return nil }
        switch self {
        case .repair: return proxy.repairTunnelService()
        case .approval:
            SMAppService.openSystemSettingsLoginItems()
            return nil
        }
    }

    @MainActor @discardableResult
    static func enable(_ proxy: NetworkProxy, in lang: AppLanguage,
                       confirm: @escaping @MainActor (NSAlert) -> Bool = { alert in
                           NSApp.activate()
                           return alert.runModal() == .alertFirstButtonReturn
                       }) -> Task<Void, Never>? {
        guard !proxy.locked, !proxy.tunEnabled, let attempt = proxy.tunnel(true) else { return nil }
        return Task {
            await attempt.value
            guard !Task.isCancelled, !proxy.locked, !proxy.tunEnabled,
                  let action = TunnelRecovery(proxy.failure), confirm(action.alert(in: lang)) else { return }
            await action.apply(to: proxy)?.value
        }
    }
}
