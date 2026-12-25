import SwiftUI
import ServiceManagement
import ConcertinoCore

/// This consent applies to one download only. It is never a request for
/// administrator access, a change to routing or permission to install TUN.
@MainActor enum MihomoDownload {
    static func alert(in lang: AppLanguage) -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = lang.text("Download Mihomo %@?", MihomoFiles.version)
        alert.informativeText = lang.text("Concertino needs Mihomo for proxy profiles. It will download the official release from MetaCubeX on GitHub and check the SHA-256 hashes of both the archive and the executable. The download does not enable the system proxy or TUN.")
        alert.addButton(withTitle: lang.text("Download and verify"))
        alert.addButton(withTitle: lang.text("Cancel")).keyEquivalent = "\u{1b}"
        return alert
    }

    static func progress(_ phase: NetworkProxy.CorePhase, in lang: AppLanguage,
                         cancel: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(lang.text(phase.rawValue)).font(.callout).foregroundStyle(.secondary)
            if phase == .downloading {
                Button(lang.text("Cancel"), action: cancel)
                    .buttonStyle(InlineActionStyle(appearance: .tinted, inset: 10, minimumHeight: 25))
            }
        }
    }
}

/// One draft per visit to Settings → Network. Opening it never registers a service.
@MainActor @Observable final class ProxySettingsDraft {
    enum Startup: String, CaseIterable {
        case manual = "On demand"
        case core = "Start core only"
        case resume = "Resume proxy on this network"
    }

    struct SystemItems {
        var read: (ProxyBackground.Item) -> SMAppService.Status = { $0.status }
        var write: (ProxyBackground.Item, Bool) async throws -> Void = { item, enabled in
            try await Task.detached {
                try item.set(enabled)
                if item == .proxy, enabled, item.status == .enabled, !ProxyBackground.connect(.install) {
                    throw ProxyFailure.authorization
                }
            }.value
        }
        var tunnel: () -> TunnelService.State = TunnelService.state
        var verifyTunnel: () async -> Bool = { await Task.detached { TunnelService.ping() }.value }
        var changeTunnel: (Bool) async throws -> Void = { try await TunnelService.set($0, repair: true) }
    }

    let proxy: NetworkProxy
    private let items: SystemItems
    private(set) var loginStatus: SMAppService.Status
    private(set) var serviceStatus: SMAppService.Status
    private(set) var tunnelStatus: TunnelService.State
    private(set) var tunnelVerified = false
    private var verification: UUID?
    private(set) var saving = false
    private(set) var error: String?
    private(set) var saveTask: Task<Bool, Never>?
    var port: String
    var additional: String
    var startup: Startup
    var login: Bool
    var background: Bool {
        didSet {
            if !background && startup == .resume { startup = .core }
        }
    }

    private struct Options: Equatable {
        let port: Int
        let additional: Int?
        let startup: Startup
        let service: String?

        init(_ library: ProxyLibrary) {
            port = library.port
            additional = library.additionalPort
            service = library.resumeService
            startup = !library.startOnLaunch ? .manual : (service == nil ? .core : .resume)
        }
    }
    private var original: Options

    init(proxy: NetworkProxy, items: SystemItems = SystemItems()) {
        self.proxy = proxy
        self.items = items
        let initial = Options(proxy.library)
        original = initial
        port = String(initial.port)
        additional = initial.additional.map(String.init) ?? ""
        startup = initial.startup
        let atLogin = items.read(.login), service = items.read(.proxy)
        loginStatus = atLogin
        serviceStatus = service
        tunnelStatus = items.tunnel()
        login = Self.selected(atLogin)
        background = Self.selected(service)
    }

    private static func selected(_ status: SMAppService.Status) -> Bool {
        status == .enabled || status == .requiresApproval
    }

    var canResume: Bool {
        background && (original.startup == .resume || proxy.systemMatches)
    }

    var needsApproval: Bool {
        (login && loginStatus == .requiresApproval) || (background && serviceStatus == .requiresApproval) ||
            tunnelStatus == .disabled
    }

    var editablePorts: Bool { !proxy.running && !proxy.ownsSystemProxy }
    var edited: Bool {
        port != String(original.port) || additional != (original.additional.map(String.init) ?? "") ||
            startup != original.startup || login != Self.selected(loginStatus) ||
            background != Self.selected(serviceStatus)
    }

    func refreshItems() {
        guard !saving else { return }
        // Respect changes made in System Settings without losing unsaved edits.
        let keepLogin = login != Self.selected(loginStatus)
        let keepBackground = background != Self.selected(serviceStatus)
        loginStatus = items.read(.login)
        serviceStatus = items.read(.proxy)
        refreshTunnel()
        if !keepLogin { login = Self.selected(loginStatus) }
        if !keepBackground, background != Self.selected(serviceStatus) { background = Self.selected(serviceStatus) }
    }

    func refreshTunnel() {
        let ticket = UUID()
        verification = ticket
        tunnelStatus = items.tunnel()
        tunnelVerified = false
        guard tunnelStatus == .installed else { return }
        Task {
            let connected = await items.verifyTunnel()
            guard verification == ticket, !saving else { return }
            if !connected { tunnelStatus = .update }
            if connected { proxy.clearTunnelServiceFailure() }
            tunnelVerified = connected
        }
    }

    /// Service installation and removal are explicit system actions. Closing
    /// the draft, changing startup options or opening it never invokes them.
    func changeTunnel(_ install: Bool) {
        guard !saving, !edited, !proxy.locked, !proxy.tunEnabled,
              install ? [.absent, .update].contains(tunnelStatus) : tunnelStatus.present else { return }
        verification = nil
        error = nil
        saving = true
        saveTask = Task {
            defer {
                saving = false
                saveTask = nil
                refreshTunnel()
            }
            do {
                try await items.changeTunnel(install)
                return true
            } catch {
                self.error = ((error as? ProxyFailure) ?? .tunnelSetup).message
                return false
            }
        }
    }

    func revert() {
        guard !saving else { return }
        original = Options(proxy.library)
        port = String(original.port)
        additional = original.additional.map(String.init) ?? ""
        loginStatus = items.read(.login)
        serviceStatus = items.read(.proxy)
        login = Self.selected(loginStatus)
        background = Self.selected(serviceStatus)
        startup = original.startup
        error = nil
    }

    private static func number(_ text: String) -> Int? {
        guard text.utf8.count <= 5, text.utf8.allSatisfy({ (48...57).contains($0) }),
              let value = Int(text), (1024...65535).contains(value) else { return nil }
        return value
    }

    /// Coalesce repeated close attempts. Leave the draft and the user's input
    /// visible if a concurrent menu action or a failed disk write prevented saving.
    func finish(_ completed: @escaping @MainActor () -> Void) {
        guard !saving else { return }
        guard edited else { return completed() }
        guard let primary = Self.number(port), additional.isEmpty || Self.number(additional) != nil,
              additional.isEmpty || primary != Self.number(additional) else {
            error = "Use different ports between 1024 and 65535."
            return
        }
        guard startup != .resume || original.startup == .resume || canResume else {
            error = "Enable the system proxy first. Turning it off also cancels automatic resumption."
            return
        }
        let extra = Self.number(additional)
        let portsChanged = primary != original.port || extra != original.additional
        guard !proxy.locked, original == Options(proxy.library), !portsChanged || editablePorts else {
            error = ProxyFailure.changed.message
            return
        }
        error = nil
        saving = true
        saveTask = Task {
            defer { saving = false; saveTask = nil }
            do {
                // Register before requesting auto-resume. Revoke only after
                // removing auto-resume successfully from the saved library.
                if background { try await commit(.proxy, enabled: true) }
                if portsChanged || startup != original.startup {
                    guard original == Options(proxy.library),
                          let work = proxy.configure(port: primary, additionalPort: extra,
                                                     startOnLaunch: startup != .manual, resume: startup == .resume)
                    else { throw ProxyFailure.changed }
                    await work.value
                    if let failure = proxy.failure { throw failure }
                    let saved = Options(proxy.library)
                    guard saved.port == primary, saved.additional == extra, saved.startup == startup
                    else { throw ProxyFailure.save }
                    original = saved
                }
                if !background { try await commit(.proxy, enabled: false) }
                try await commit(.login, enabled: login)
                completed()
                return true
            } catch let failure as ProxyFailure {
                error = failure.message
            } catch {
                self.error = "Check Concertino in Login Items & Extensions."
            }
            return false
        }
    }

    private func commit(_ item: ProxyBackground.Item, enabled: Bool) async throws {
        let old = item == .login ? loginStatus : serviceStatus
        guard Self.selected(old) != enabled else { return }
        do { try await items.write(item, enabled) }
        catch {
            refreshStatus(item)
            throw error
        }
        let current = refreshStatus(item)
        guard Self.selected(current) == enabled else { throw ProxyFailure.authorization }
        if current == .requiresApproval { throw ProxyFailure.authorization }
    }

    @discardableResult
    private func refreshStatus(_ item: ProxyBackground.Item) -> SMAppService.Status {
        let current = items.read(item)
        if item == .login { loginStatus = current } else { serviceStatus = current }
        return current
    }
}

private struct ProxyPortField: View {
    @Binding var text: String
    let placeholder: String
    let title: String
    @FocusState private var focused: Bool

    var body: some View {
        TextField(placeholder, text: $text)
            .textFieldStyle(.plain)
            .multilineTextAlignment(.center)
            .monospacedDigit()
            .focused($focused)
            .padding(.horizontal, 10)
            .frame(width: SettingsMenuLabel.columnWidth, height: SettingsMetrics.controlHeight)
            .background {
                FieldSurface().contentShape(Capsule()).onTapGesture { focused = true }
            }
            .accessibilityLabel(title)
    }
}

struct ProxySettingsView: View {
    @Environment(\.appLanguage) private var lang
    @EnvironmentObject private var store: AppStore
    @Bindable var draft: ProxySettingsDraft
    let metrics: SettingsMetrics
    @ViewState private var installed: MihomoFiles.Installed?
    @ViewState private var inspected = false
    @ViewState private var checking = false
    @ViewState private var check: MihomoCatalog?
    private struct CoreAction {
        let release: MihomoRelease?
        static let restart = Self(release: nil)
    }
    @ViewState private var confirm: CoreAction?
    private var proxy: NetworkProxy { draft.proxy }
    private var componentButton: InlineActionStyle {
        InlineActionStyle(appearance: .tinted, inset: 10, minimumHeight: SettingsMetrics.controlHeight,
                          minimumWidth: SettingsMenuLabel.columnWidth)
    }
    private var needsCore: Bool { inspected && installed == nil && !proxy.running }
    private var update: MihomoUpdate? {
        check.map { MihomoUpdate.resolve(installed: installed?.version, supported: $0.target.version, upstream: $0.upstream) }
    }
    private var target: MihomoRelease { check?.target ?? .bundled }
    private var canChangeCore: Bool {
        proxy.current != nil && !proxy.locked && !proxy.tunEnabled &&
            (!proxy.ownsSystemProxy || proxy.systemMatches) && !draft.edited && !draft.saving
    }

    private var confirmationTitle: String {
        if let release = confirm?.release {
            if proxy.failure == .coreInUse && proxy.pendingCoreUpdate == release {
                return lang.text("Update while the proxy is in use?")
            }
            return lang.text("Update to %@", release.version)
        }
        return lang.text("Restart Mihomo?")
    }

    var body: some View {
        // Settings owns the scroll view and keeps the tab bar visible.
        preferences
        .disabled(draft.saving)
        .onAppear { draft.refreshTunnel() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            draft.refreshItems()
        }
        .task(id: proxy.revision) {
            check = nil
            confirm = nil
            checking = false
            await refreshInstalledCore()
        }
        .task(id: checking) {
            guard checking else { return }
            let result = await MihomoCatalog.check()
            guard !Task.isCancelled else { return }
            await refreshInstalledCore()
            guard !Task.isCancelled else { return }
            check = result
            checking = false
        }
        .confirmationDialog(Text(confirmationTitle), isPresented: Binding(
            get: { confirm != nil }, set: { if !$0 { confirm = nil } }
        ), titleVisibility: .visible, presenting: confirm) { action in
            let reconnecting = action.release != nil && proxy.failure == .coreInUse && proxy.pendingCoreUpdate == action.release
            Button(lang.text(action.release != nil ? (reconnecting ? "Update and reconnect" : "Update and restart") : "Restart core")) {
                guard canChangeCore, proxy.running,
                      action.release == nil || (update == .upgrade && check?.target == action.release) || reconnecting
                else { return }
                store.closeProductPage()
                proxy.restart(update: action.release, allowReconnect: reconnecting)
            }
            Button(lang.text("Cancel"), role: .cancel) {}
        } message: { action in
            let reconnecting = action.release != nil && proxy.failure == .coreInUse && proxy.pendingCoreUpdate == action.release
            Text(lang.text(reconnecting
                ? "New connections stay online through a temporary proxy. Active chats and downloads may disconnect briefly."
                : action.release != nil
                ? "Concertino will test the new core before restarting. Connections may pause briefly. If verification fails, the current core will be restored."
                : "Connections may pause briefly. Your profile, mode and node selection will stay the same."))
        }
    }

    private var preferences: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let error = draft.error {
                HStack(spacing: 8) {
                    Text(lang.text(error)).font(.callout).foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button(lang.text("Revert changes"), action: draft.revert)
                        .buttonStyle(TextActionStyle()).fixedSize()
                }
                .padding(.bottom, 8)
            }
            Group {
                startup
                Toggle(lang.text("Open Concertino at login"), isOn: $draft.login)
                Toggle(lang.text("Background proxy service"), isOn: $draft.background)
                    .help(lang.text("Uses your account’s network permissions."))
                if draft.needsApproval && draft.tunnelStatus != .disabled { approvalLink }
            }
            .frame(minHeight: metrics.rowHeight)
            .toggleStyle(AppSwitchStyle(labeled: true))
            metrics.divider
            comparisonSite.frame(minHeight: metrics.rowHeight)
            ports
            metrics.divider
            updates
            tunnelService.frame(minHeight: metrics.rowHeight)
            if draft.tunnelStatus == .disabled { approvalLink }
        }
    }

    private var approvalLink: some View {
        Button(lang.text("Allow in Login Items & Extensions")) { SMAppService.openSystemSettingsLoginItems() }
            .buttonStyle(TextActionStyle(color: .accentColor))
            .frame(minHeight: metrics.rowHeight)
    }

    private var comparisonSite: some View {
        let title = lang.text("Node comparison site")
        let target = proxy.comparisonSite
        return HStack {
            Text(title)
            Spacer(minLength: 6)
            Menu {
                Picker(title, selection: Binding(get: { proxy.comparisonSite }, set: proxy.selectComparisonSite)) {
                    ForEach(RouteTarget.allCases, id: \.self) { site in Text(verbatim: site.rawValue).tag(site) }
                }.pickerStyle(.inline).labelsHidden()
            } label: {
                SettingsMenuLabel(title: target.rawValue, width: SettingsMenuLabel.columnWidth,
                                  height: SettingsMetrics.controlHeight)
            }
            .menuStyle(.button).buttonStyle(InlineActionStyle(appearance: .tinted, inset: 0)).menuIndicator(.hidden)
            .disabled(!proxy.canSelectComparisonSite)
            .accessibilityLabel(title).accessibilityValue(target.rawValue)
        }
        .help(lang.text(proxy.canSelectComparisonSite
            ? "Compare nodes on this site and a second reference site."
            : "Wait for the comparison to finish and turn off auto-switch to change sites."))
    }

    private var tunnelService: some View {
        HStack(spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(lang.text("TUN service"))
                if draft.tunnelVerified {
                    Text(lang.text("Ready")).foregroundStyle(.secondary)
                }
            }
            .font(.body)
            Spacer(minLength: 0)
            if draft.tunnelStatus == .absent || draft.tunnelStatus == .update {
                Button(lang.text(draft.tunnelStatus == .absent ? "Install" : "Repair")) { draft.changeTunnel(true) }
            }
            if draft.tunnelStatus.present {
                Button(lang.text("Remove")) { draft.changeTunnel(false) }
            }
        }
        .buttonStyle(componentButton)
        .disabled(proxy.tunEnabled || proxy.locked || draft.edited)
        .help(lang.text(proxy.tunEnabled ? "Turn off TUN before changing its service." :
            "Administrator approval lets you switch TUN manually. TUN stays off at launch."))
    }

    private var startup: some View {
        let title = lang.text("When Concertino opens")
        let value = lang.text(draft.startup.rawValue)
        let width = SettingsMenuLabel.controlWidth(fitting: [value], font: .preferredFont(forTextStyle: .body))
        return HStack {
            Text(title)
            Spacer(minLength: 6)
            Menu {
                Picker(title, selection: $draft.startup) {
                    ForEach(ProxySettingsDraft.Startup.allCases, id: \.self) { mode in
                        Text(lang.text(mode.rawValue)).tag(mode)
                            .disabled(mode == .resume && !draft.canResume)
                    }
                }.pickerStyle(.inline).labelsHidden()
            } label: {
                SettingsMenuLabel(title: value, width: max(width, SettingsMenuLabel.columnWidth),
                                  height: SettingsMetrics.controlHeight)
            }
            .menuStyle(.button).buttonStyle(InlineActionStyle(appearance: .tinted, inset: 0)).menuIndicator(.hidden)
            .accessibilityLabel(title).accessibilityValue(value)
            .help(lang.text("Enable the system proxy first. Turning it off also cancels automatic resumption."))
        }
    }

    @ViewBuilder
    private var ports: some View {
        HStack {
            Text(lang.text("HTTP and SOCKS port"))
            Spacer(minLength: 6)
            if draft.editablePorts {
                ProxyPortField(text: $draft.port, placeholder: "17897", title: lang.text("HTTP and SOCKS port"))
            } else {
                if proxy.running && !proxy.ownsSystemProxy && !proxy.tunEnabled {
                    Button(lang.text("Stop core")) {
                        guard !draft.edited else { return }
                        store.closeProductPage()
                        proxy.stop()
                    }
                    .buttonStyle(TextActionStyle())
                    .disabled(draft.edited || proxy.locked).help(lang.text("Stop Mihomo"))
                }
                HStack(spacing: 6) {
                    Text(verbatim: draft.port)
                    if let additional = proxy.listeningCompatibilityPort {
                        Text(verbatim: "·  \(additional)").help(lang.text("Additional local port"))
                    }
                }
                .monospacedDigit().foregroundStyle(.secondary)
                .frame(minWidth: SettingsMenuLabel.columnWidth)
            }
        }.frame(minHeight: metrics.rowHeight)
        if draft.editablePorts, proxy.library.additionalPort != nil {
            HStack {
                Text(lang.text("Additional local port"))
                Spacer()
                ProxyPortField(text: $draft.additional, placeholder: lang.text("None"),
                               title: lang.text("Additional local port"))
            }.frame(minHeight: metrics.rowHeight)
        } else if proxy.running, let extra = proxy.library.additionalPort, proxy.listeningCompatibilityPort == nil {
            Text(lang.text("Port %@ is in use.", String(extra))).font(.caption).foregroundStyle(.orange)
        }
    }

    private var releaseMessage: String? {
        switch update {
        case .current:
            return lang.text("Mihomo is up to date.")
        case .upstreamOnly(let version):
            return lang.text("No verified update for Mihomo v%@ is available yet.", version)
        case .upgrade:
            if proxy.tunEnabled { return lang.text("Turn off TUN before restarting Mihomo.") }
            return proxy.running ? nil : lang.text("Start Mihomo to update to %@.", target.version)
        case .newerInstalled:
            return lang.text("The installed core is newer than the latest verified update (%@).", target.version)
        case .unverified: return lang.text("No verified Mihomo core is installed.")
        case .rateLimited: return lang.text("GitHub rate limit reached. Try again later.")
        case .failed: return lang.text("Couldn’t check for updates")
        case nil: return nil
        }
    }

    private var updates: some View {
        VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) {
                    coreVersion.fixedSize()
                    Spacer(minLength: 5)
                    coreActions.fixedSize()
                }
                VStack(alignment: .leading, spacing: 6) {
                    coreVersion
                    coreActions
                }
            }
            .frame(minHeight: metrics.rowHeight)
            if needsCore, let failure = proxy.failure, failure == .binary || failure == .save {
                Text(lang.text(failure.message)).font(.callout).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            } else if proxy.failure == .coreInUse, proxy.pendingCoreUpdate != nil, proxy.running, !proxy.tunEnabled {
                Text(lang.text(ProxyFailure.coreInUse.message)).font(.callout).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let releaseMessage {
                Text(verbatim: releaseMessage).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if draft.edited, !draft.saving, draft.error == nil, proxy.current != nil || needsCore {
                Text(lang.text("Switch tabs or close Settings to save changes before managing Mihomo."))
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var coreVersion: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(verbatim: "Mihomo")
            if let version = installed?.version {
                Text(verbatim: version).foregroundStyle(.secondary)
                Image(systemName: "checkmark.seal").foregroundStyle(.secondary)
                    .help(lang.text("Verified")).accessibilityLabel(lang.text("Verified"))
            } else if needsCore {
                Text(lang.text("Optional download")).foregroundStyle(.secondary)
            }
        }
    }

    private var coreActions: some View {
        HStack(spacing: 6) {
            if let phase = proxy.corePhase {
                MihomoDownload.progress(phase, in: lang, cancel: proxy.cancelCoreDownload)
            } else if needsCore {
                Button(lang.text("Download")) { proxy.installCore() }
                    .accessibilityLabel(lang.text("Download Mihomo"))
                    .disabled(proxy.locked || draft.edited)
            } else if inspected {
                installedActions
            }
        }
        .buttonStyle(componentButton)
    }

    @ViewBuilder private var installedActions: some View {
        if proxy.current != nil {
            Button(lang.text(proxy.running ? "Restart core" : "Start core")) {
                guard canChangeCore else { return }
                if proxy.running {
                    confirm = .restart
                } else {
                    store.closeProductPage()
                    proxy.start()
                }
            }
            .disabled(!canChangeCore)
            .help(lang.text(proxy.tunEnabled ? "Turn off TUN before restarting Mihomo." :
                proxy.running ? "Restart core" : "Start Mihomo without changing system settings."))
        }
        if proxy.failure == .coreInUse, let pending = proxy.pendingCoreUpdate, proxy.running, !proxy.tunEnabled {
            Button(lang.text("Update and reconnect")) { confirm = CoreAction(release: pending) }
                .disabled(!canChangeCore)
        } else if update == .upgrade && proxy.running && !proxy.tunEnabled {
            Button(lang.text("Update to %@", target.version)) { confirm = CoreAction(release: target) }
                .disabled(!canChangeCore)
        } else {
            Button(lang.text(checking ? "Checking…" : "Check Now")) {
                check = nil
                checking = true
            }
            .help(lang.text("Check for Updates"))
            .accessibilityLabel(lang.text(checking ? "Checking…" : "Check for Updates"))
            .disabled(checking || proxy.locked)
        }
    }

    private func refreshInstalledCore() async {
        let file = proxy.files.binary
        let core = await Task.detached(priority: .utility) { MihomoFiles.installed(file) }.value
        if !Task.isCancelled { installed = core; inspected = true }
    }
}
