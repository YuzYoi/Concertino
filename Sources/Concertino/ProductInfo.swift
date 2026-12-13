import SwiftUI

enum ProductInfo: String, CaseIterable {
    case updates = "Check for Updates"
    case changes = "What’s New"
    case licenses = "Open Source Licenses"
}

struct ProductInfoView: View {
    @Environment(\.appLanguage) private var lang
    let page: ProductInfo
    @ViewState private var result: ReleaseCheck?
    private let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    private let build = (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String).flatMap(Int.init)

    var body: some View {
        switch page {
        case .licenses: LicenseReader()
        case .changes:
            VStack(alignment: .leading, spacing: 16) {
                if let version, let build {
                    Text(lang.text("Version %@ (Build %@)", version, String(build)))
                        .font(.title3.weight(.semibold))
                    Hairline()
                }
                change("Overview", "Choose which cards to show and view 30 days of estimated API costs.")
                change("Time", "Compare foreground time across apps over 5 hours, 7 days or 30 days.")
                change("Remaining quota", "Forecasts can start earlier when there’s enough recent usage.")
                change("Network", "View VPN status separately and compare download and upload speeds by route.")
            }
            .padding(24).frame(width: 420, alignment: .leading)
        case .updates:
            VStack(spacing: 14) {
                if let result {
                    Text(verbatim: message(result)).font(.headline).multilineTextAlignment(.center)
                    if case .available = result {
                        Link(lang.text("View release"), destination: ReleaseCheck.page)
                            .buttonStyle(InlineActionStyle(appearance: .primary, inset: 16))
                    } else if result == .failed || result == .rateLimited {
                        Button(lang.text("Retry")) { self.result = nil }
                            .buttonStyle(InlineActionStyle(appearance: .tinted, inset: 16))
                    } else if let version, let build {
                        Text(lang.text("Version %@ (Build %@)", version, String(build))).foregroundStyle(.secondary)
                    }
                } else {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text(lang.text("Checking…"))
                    }
                }
            }
            .padding(22).frame(width: 340, height: 136)
            .task(id: result == nil) {
                guard result == nil else { return }
                guard let version, let build else { result = .failed; return }
                result = await ReleaseCheck.check(version: version, build: build)
            }
        }
    }

    private func change(_ title: String, _ description: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(lang.text(title)).font(.headline)
            Text(lang.text(description)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func message(_ status: ReleaseCheck) -> String {
        switch status {
        case .available(let version, let build):
            let label = build.map { lang.text("Version %@ (Build %@)", version, String($0)) } ?? version
            return lang.text("Update available · %@", label)
        case .current: return lang.text("No newer release available.")
        case .noPublicRelease: return lang.text("No public release found.")
        case .unknownBuild: return lang.text("The release has no build number.")
        case .rateLimited: return lang.text("GitHub rate limit reached. Try again later.")
        case .failed: return lang.text("Couldn’t check for updates. Try again.")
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
        VStack(spacing: 16) {
            SettingsModePicker(selection: $selected, modes: BundledLicense.allCases,
                               label: lang.text("Open Source Licenses"), symbol: nil, title: { $0.rawValue })
            ScrollView {
                Text(verbatim: selected.text() ?? lang.text("Unavailable"))
                    .font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.trailing, 16)
            }.id(selected)
        }
        .frame(width: 614, height: 410).padding(20)
    }
}
