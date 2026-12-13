import SwiftUI

enum ProductInfo: String, CaseIterable {
    case updates = "Check for Updates"
    case changes = "What’s New"
    case licenses = "Open Source Licenses"
    case settings = "Settings"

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
        case .updates: 266
        case .changes: 468
        case .settings: 476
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
                            Text(lang.text(page.rawValue)).font(AppTypography.dialogTitle)
                                .accessibilityAddTraits(.isHeader)
                            Spacer()
                            closeButton
                        }
                    }
                    ProductInfoView(page: page, hasServers: hasServers)
                        .id(page == .updates ? store.updateRequest : 0)
                        .id(page)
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
        case .updates, .changes: nil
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
    private let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    private let build = (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String).flatMap(Int.init)

    var body: some View {
        switch page {
        case .settings: SettingsView(hasServers: hasServers)
        case .licenses: LicenseReader()
        case .changes:
            VStack(alignment: .leading, spacing: 14) {
                versionLabel
                Hairline()
                change("Overview", "Choose which cards to show and view 30 days of estimated API costs.")
                change("Time", "Compare foreground time across apps over 5 hours, 7 days or 30 days.")
                change("Remaining quota", "Forecasts can start earlier when there’s enough recent usage.")
                change("Network", "View VPN status separately and compare download and upload speeds by route.")
            }
            .fixedSize(horizontal: false, vertical: true)
        case .updates: UpdateDialog(version: version, build: build)
        }
    }

    @ViewBuilder private var versionLabel: some View {
        if let version, let build {
            Text(lang.text("Version %@ (Build %@)", version, String(build))).foregroundStyle(.secondary)
        }
    }

    private func change(_ title: String, _ description: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(lang.text(title)).font(AppTypography.sectionTitle)
            Text(lang.text(description)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct UpdateDialog: View {
    @Environment(\.appLanguage) private var lang
    @Environment(\.openURL) private var openURL
    @EnvironmentObject private var store: AppStore
    let version: String?
    let build: Int?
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
            guard let version, let build else { result = .failed; return }
            let status = await ReleaseCheck.check(version: version, build: build)
            if !Task.isCancelled { result = status }
        }
    }

    private var title: String {
        switch result {
        case .none: "Checking…"
        case .available: "Update available"
        case .current: "You’re up to date!"
        case .noPublicRelease: "No public release found"
        case .unknownBuild, .rateLimited, .failed: "Couldn’t check for updates"
        }
    }

    private var detail: String {
        switch result {
        case .available(let version, let build):
            let label = build.map { lang.text("Version %@ (Build %@)", version, String($0)) } ?? version
            return "Concertino " + label
        case .unknownBuild: return lang.text("The release has no build number.")
        case .rateLimited: return lang.text("GitHub rate limit reached. Try again later.")
        case .failed: return lang.text("Try again in a moment.")
        case .none, .current, .noPublicRelease:
            guard let version, let build else { return "" }
            return lang.text(result == .current ? "Concertino %@ (Build %@) is up to date."
                             : "This Mac is running Concertino %@ (Build %@).", version, String(build))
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
    case notice = "Concertino", gpl = "GPLv3", toml = "tomlc17", font = "Bravura"

    func text(in bundle: Bundle = .main) -> String? {
        let path = switch self {
        case .notice: "NOTICE.txt"
        case .gpl: "LICENSE.txt"
        case .toml: "tomlc17-LICENSE.txt"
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
            ScrollView {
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
