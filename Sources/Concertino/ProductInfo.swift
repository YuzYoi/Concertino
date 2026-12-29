import SwiftUI

enum ProductInfo: String {
    case about = "About Concertino"
    case updates = "Check for Updates"
    case changes = "What’s New"
    case licenses = "Open Source Licenses"
    case settings = "Settings"

    static let menuPages: [Self] = [.about, .updates, .changes, .licenses, .settings]

    var panelTitle: String { self == .about ? "About" : rawValue }

    @MainActor func menuItem(lang: AppLanguage, action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: lang.text(rawValue) + (self == .settings ? "…" : ""),
                              action: action, keyEquivalent: self == .settings ? "," : "")
        item.representedObject = self
        // AppKit can supply an automatic image for a recognized menu shortcut.
        #if compiler(>=6.4)
        if #available(macOS 27, *) { item.preferredImageVisibility = .hidden }
        #endif
        return item
    }
}

/// Host the panel inside the library so it follows moves, resizes and full screen.
struct ProductPanel: View {
    @Environment(\.appLanguage) private var lang
    @Environment(\.colorScheme) private var scheme
    @EnvironmentObject private var store: AppStore
    let page: ProductInfo
    let hasServers: Bool

    private var idealWidth: CGFloat {
        switch page {
        case .about: 334
        case .updates: 388
        case .changes: 468
        case .settings: SettingsView.idealWidth(for: lang)
        case .licenses: 648
        }
    }

    var body: some View {
        GeometryReader { bounds in
            let width = max(0, min(idealWidth, bounds.size.width - 48))
            let limit = max(0, bounds.size.height - (page == .settings ? 36 : 56))
            let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
            ZStack {
                Color.black.opacity(scheme == .dark ? 0.40 : 0.17)
                    .onTapGesture(perform: store.closeProductPage)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 14) {
                    if page != .settings {
                        HStack {
                            Text(lang.text(page.panelTitle)).font(AppTypography.dialogTitle)
                                .accessibilityAddTraits(.isHeader)
                            Spacer()
                            closeButton
                        }
                    }
                    ProductInfoView(page: page, hasServers: hasServers, notesHeight: max(0, limit - 86))
                        .id(page == .updates ? store.updateRequest : 0)
                        .id(page)
                }
                .padding(page == .settings ? 0 : 22)
                .frame(width: width, height: panelHeight(limit: limit), alignment: .topLeading)
                .overlay(alignment: .topTrailing) {
                    if page == .settings { closeButton.padding(16) }
                }
                .background(Surface.sheet, in: shape)
                .clipShape(shape)
                .contentShape(shape)
                .overlay { shape.strokeBorder(Surface.cardBorder, lineWidth: Hairline.thickness).allowsHitTesting(false) }
                .shadow(color: .black.opacity(scheme == .dark ? 0.32 : 0.14), radius: 20, y: 7)
                .accessibilityElement(children: .contain)
                .accessibilityAddTraits(.isModal)
            }
        }
        .clipped()
        .background {
            Button("", action: store.closeProductPage).keyboardShortcut("[", modifiers: .command).hidden()
        }
    }

    private func panelHeight(limit: CGFloat) -> CGFloat? {
        switch page {
        case .licenses: min(572, limit)
        case .settings: min(store.detectedAgents.count > 1 ? 688 : 626, limit)
        case .about, .updates, .changes: nil
        }
    }

    private var closeButton: some View {
        HeaderIconButton(action: store.closeProductPage) {
            Image(systemName: "xmark").font(.system(size: 12, weight: .medium))
        }
        .keyboardShortcut(.cancelAction)
        .help(lang.text("Close")).accessibilityLabel(lang.text("Close"))
    }
}

private struct ProductInfoView: View {
    @Environment(\.appLanguage) private var lang
    let page: ProductInfo
    let hasServers: Bool
    let notesHeight: CGFloat
    private let release = AppRelease.current

    var body: some View {
        switch page {
        case .about: AboutView(version: release?.label(in: lang))
        case .settings: SettingsView(hasServers: hasServers)
        case .licenses: LicenseReader()
        case .changes:
            VStack(alignment: .leading, spacing: 14) {
                if let release { Text(verbatim: release.label(in: lang)).foregroundStyle(.secondary) }
                ViewThatFits(in: .vertical) {
                    changes.fixedSize(horizontal: false, vertical: true)
                    DetailScrollView { changes.padding(.trailing, 12) }
                        .padding(.trailing, -12)
                }
            }
            .frame(maxHeight: notesHeight, alignment: .topLeading)
            .fixedSize(horizontal: false, vertical: true)
        case .updates: UpdateDialog(version: release?.version)
        }
    }

    private var changes: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let notes = release?.notes, !notes.isEmpty {
                ForEach(notes) { note in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: lang.text(note.titleKey)).font(.body.weight(.semibold))
                        Text(verbatim: lang.text(note.detailKey)).foregroundStyle(.secondary)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityElement(children: .combine)
                }
            } else {
                Text(lang.text("None")).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct UpdateDialog: View {
    @Environment(\.appLanguage) private var lang
    @Environment(\.openURL) private var openURL
    @Environment(NetworkProxy.self) private var network
    @EnvironmentObject private var store: AppStore
    let version: String?
    @ViewState private var check: AppUpdate?
    @ViewState private var confirmReconnect = false

    private var result: AppUpdate? { store.installation ?? check }
    private var busy: Bool { result == nil || result?.status == .preparing }
    private var offer: Bool { result?.status == .available }
    private var canInstall: Bool {
        offer && result?.commit != nil && (AppUpdate.supportsLocalInstall || PublicInstaller.supported)
    }
    private var blocked: String? {
        guard canInstall else { return nil }
        if network.tunEnabled { return "Turn off TUN before updating. Your system proxy can stay on." }
        if network.locked || network.preparingUpdate || network.refreshingUsage != nil {
            return "Wait for the network operation to finish."
        }
        if network.active && !(network.running && network.systemMatches && network.ownsSystemProxy &&
                               network.library.permitsUpdate(on: SystemProxy.primary()?.id)) {
            return "Start Mihomo automatically and use the current network’s system proxy, or stop the core before updating."
        }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage).resizable().interpolation(.high)
                    .frame(width: 44, height: 44).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Concertino").font(.body.weight(.medium))
                    if let version { Text(verbatim: lang.text("Version %@", version)).foregroundStyle(.secondary) }
                }
                Spacer(minLength: 4)
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    if busy { ProgressView().controlSize(.small) }
                    Text(verbatim: title).font(AppTypography.sectionTitle)
                }
                if let detail {
                    Text(lang.text(detail)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityElement(children: .combine)
            if !busy {
                HStack {
                    Spacer()
                    if let status = result?.status, [.failed, .rateLimited, .buildFailed, .signing].contains(status) {
                        Button(lang.text("View release")) { openURL(ReleaseCheck.page) }
                            .buttonStyle(InlineActionStyle(appearance: .tinted, inset: 12))
                    }
                    Button(lang.text(button), action: performAction)
                        .buttonStyle(InlineActionStyle(appearance: .primary, inset: 12))
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .alert(lang.text("Update while the proxy is in use?"), isPresented: $confirmReconnect) {
            Button(lang.text("Cancel"), role: .cancel) {}
            Button(lang.text("Update and reconnect")) {
                if let result, canInstall, blocked == nil { store.installUpdate(result, allowReconnect: true) }
            }
        } message: {
            Text(lang.text("Active chats and downloads may disconnect briefly. To keep them running, cancel and update when they finish."))
        }
        .task {
            guard store.installation == nil else { return }
            check = nil
            let value = await store.checkForUpdates()
            if !Task.isCancelled { check = value }
        }
    }

    private var title: String {
        switch result?.status {
        case nil: lang.text("Checking…")
        case .preparing: lang.text("Preparing update…")
        case .available where result?.version == version: lang.text("An update is available")
        case .available: lang.text("Version %@ is available", result?.version ?? "")
        case .current: lang.text("You’re up to date!")
        case .ahead: lang.text("You have a newer build than the latest release.")
        case .noPublicRelease: lang.text("No public updates available")
        case .changed, .signing, .buildFailed, .stopped: lang.text("Update paused")
        case .rateLimited, .failed: lang.text("Couldn’t check for updates")
        }
    }

    private var detail: String? {
        if let blocked { return blocked }
        switch result?.status {
        case .preparing: return "You can close this window. Concertino will restart after verification."
        case .available:
            if AppUpdate.supportsLocalInstall { return "Build this version locally and verify the proxy before restarting." }
            return canInstall ? "Concertino will download and verify the update before restarting."
                              : "Install the latest release in Applications."
        case .rateLimited: return "GitHub rate limit reached. Try again later."
        case .changed: return "The selected build changed. Check again before installing."
        case .signing: return "Check the Apple Development signing identity in Keychain Access."
        case .buildFailed: return "The new build could not be verified. The current version is still running."
        case .stopped: return "Check the active proxy and TUN settings before trying again."
        case .failed: return "Try again in a moment."
        default: return nil
        }
    }

    private var button: String {
        if offer && blocked == nil { return canInstall ? "Install and Restart" : "View release" }
        switch result?.status {
        case .failed, .changed, .stopped, .buildFailed, .signing: return "Retry"
        default: return "OK"
        }
    }

    private func performAction() {
        guard let result else { return }
        if offer && blocked == nil {
            if !canInstall { openURL(ReleaseCheck.page) }
            else if network.active { confirmReconnect = true }
            else { store.installUpdate(result) }
        } else if button == "Retry" {
            store.openProductPage(.updates)
        } else {
            store.closeProductPage()
        }
    }
}

enum BundledLicense: String, CaseIterable {
    case notice = "Concertino", gpl = "GPLv3", toml = "tomlc17", zstd = "Zstd", font = "Bravura"

    func text(in bundle: Bundle = .main) -> String? {
        let path = switch self {
        case .notice: "NOTICE.txt"
        case .gpl: "LICENSE.txt"
        case .toml: "tomlc17-LICENSE.txt"
        case .zstd: "zstd-LICENSE.txt"
        case .font: "Marks/Bravura/LICENSE.txt"
        }
        guard let url = bundle.resourceURL?.appendingPathComponent(path) else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }
}

private struct LicenseReader: View {
    @Environment(\.appLanguage) private var lang
    @ViewState private var selected = BundledLicense.notice

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SettingsModePicker(selection: $selected, modes: BundledLicense.allCases,
                               label: lang.text("Open Source Licenses"), symbol: nil, title: { $0.rawValue })
            DetailScrollView {
                LicenseText(license: selected, fallback: lang.text("Unavailable"))
                    .padding(.trailing, 18)
            }
            .id(selected)
            .padding(.trailing, -16)
        }
    }
}

private struct LicenseText: View {
    let license: BundledLicense
    let fallback: String
    @ViewState private var content: String?

    var body: some View {
        Text(verbatim: content ?? "")
            .font(.body).lineSpacing(3).textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .task { content = license.text() ?? fallback }
    }
}
