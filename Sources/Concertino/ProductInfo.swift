import SwiftUI

enum ProductInfo: String {
    case about = "About Concertino"
    case updates = "Check for Updates"
    case changes = "What’s New"
    case licenses = "Open Source Licenses"
    case settings = "Settings"
    case mihomo = "Mihomo settings"

    static let menuPages = pages(for: AppRelease.current)

    static func pages(for release: AppRelease?) -> [Self] {
        var pages: [Self] = [.about]
        if release?.canCheckForUpdates == true { pages.append(.updates) }
        return pages + [.changes, .licenses, .settings]
    }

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
        case .updates: 276
        case .changes: 468
        case .settings: 476
        case .mihomo: 438
        case .licenses: 648
        }
    }

    var body: some View {
        GeometryReader { bounds in
            let width = max(0, min(idealWidth, bounds.size.width - 48))
            let limit = max(0, bounds.size.height - (page == .settings ? 36 : 56))
            let shape = RoundedRectangle(cornerRadius: page == .updates ? 26 : 18, style: .continuous)
            ZStack {
                Color.black.opacity(scheme == .dark ? 0.40 : 0.17)
                    .onTapGesture(perform: store.closeProductPage)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 14) {
                    if page != .updates {
                        HStack {
                            Text(lang.text(page.panelTitle)).font(AppTypography.dialogTitle)
                                .accessibilityAddTraits(.isHeader)
                            Spacer()
                            closeButton
                        }
                    }
                    if page == .mihomo, let preferences = store.proxySettings {
                        ProxySettingsView(draft: preferences)
                            .frame(maxHeight: max(0, limit - 86))
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        ProductInfoView(page: page, hasServers: hasServers, notesHeight: max(0, limit - 86))
                            .id(page == .updates ? store.updateRequest : 0)
                            .id(page)
                    }
                }
                .padding(page == .updates ? 16 : 22)
                .frame(width: width, height: panelHeight(limit: limit), alignment: .topLeading)
                .background(Surface.paper, in: shape)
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
        case .settings: min(580, limit)
        case .about, .updates, .changes, .mihomo: nil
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
        case .mihomo: EmptyView()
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
                        Text(verbatim: lang.text(note.titleKey)).font(AppTypography.sectionTitle)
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
    @EnvironmentObject private var store: AppStore
    let version: String?
    @ViewState private var result: ReleaseCheck?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 10) {
                Image(nsImage: NSApp.applicationIconImage).resizable().interpolation(.high)
                    .frame(width: 64, height: 64).accessibilityHidden(true)
                    .padding(.bottom, 4)
                HStack(spacing: 8) {
                    if result == nil { ProgressView().controlSize(.small) }
                    Text(lang.text(title)).font(.headline).accessibilityAddTraits(.isHeader)
                }
                Text(verbatim: detail).lineSpacing(1)
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 6)

            VStack(spacing: 6) {
                Button(action: performAction) {
                    Text(lang.text(actionLabel))
                        .font(.body.weight(result == nil ? .regular : .medium))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(InlineActionStyle(appearance: result == nil ? .tinted : .primary, inset: 10))
                .accentColor(.blue)
                .keyboardShortcut(result == nil ? .cancelAction : .defaultAction)
                if offersAction {
                    Button(lang.text("Cancel"), action: store.closeProductPage)
                        .buttonStyle(InlineActionStyle()).keyboardShortcut(.cancelAction)
                }
            }
            .frame(maxWidth: .infinity)
        }
        .background {
            if result != nil && !offersAction {
                Button("", action: store.closeProductPage).keyboardShortcut(.cancelAction).hidden()
            }
        }
        .task(id: result == nil) {
            guard result == nil else { return }
            let status = await ReleaseCheck.checkApp()
            if !Task.isCancelled { result = status }
        }
    }

    private var title: String {
        switch result {
        case .none: "Checking…"
        case .available: "Update available"
        case .current: "You’re up to date!"
        case .noPublicRelease: "No public updates available"
        case .rateLimited, .failed: "Couldn’t check for updates"
        }
    }

    private var detail: String {
        switch result {
        case .available(let version): return "Concertino v\(version)"
        case .rateLimited: return lang.text("GitHub rate limit reached. Try again later.")
        case .failed: return lang.text("Try again in a moment.")
        case .none, .current, .noPublicRelease:
            return version.map { "Concertino v\($0)" } ?? ""
        }
    }

    private var offersAction: Bool {
        if case .available = result { return true }
        return result == .failed
    }

    private var actionLabel: String {
        switch result {
        case .none: "Cancel"
        case .available: "View release"
        case .failed: "Retry"
        default: "OK"
        }
    }

    private func performAction() {
        switch result {
        case .available:
            store.closeProductPage()
            openURL(ReleaseCheck.page)
        case .failed: result = nil
        default: store.closeProductPage()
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
