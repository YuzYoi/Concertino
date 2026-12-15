import SwiftUI
import UniformTypeIdentifiers

struct AddProfileMenu: View {
    @Environment(\.appLanguage) private var lang
    let proxy: NetworkProxy
    @ViewState private var add = false
    @ViewState private var file = false
    @ViewState private var verge = false

    var body: some View {
        HeaderIconMenu {
            Button(lang.text("Add subscription")) { add = true }
            Button(lang.text("Import YAML file")) { file = true }
            Button(lang.text("Import active Clash Verge profile")) { verge = true }
        } label: { Image(systemName: "plus") }
        .help(lang.text("Add profile")).accessibilityLabel(lang.text("Add profile"))
        .disabled(proxy.locked)
        .sheet(isPresented: $add) { ProfileEditor(proxy: proxy) }
        .fileImporter(isPresented: $file, allowedContentTypes: [.yaml, .json]) { result in
            if let path = try? result.get() {
                proxy.add(.file(path, path.deletingPathExtension().lastPathComponent))
            }
        }
        .confirmationDialog(lang.text("Import active Clash Verge profile?"), isPresented: $verge,
                            titleVisibility: .visible) {
            Button(lang.text("Import")) { proxy.add(.verge) }
            Button(lang.text("Cancel"), role: .cancel) {}
        } message: {
            Text(lang.text("Copy the active nodes, rules and subscription to this Mac. Clash Verge stays in control."))
        }
    }
}

struct ProxyProfilesView: View {
    @Environment(\.appLanguage) private var lang
    let proxy: NetworkProxy
    @ViewState private var editing: ProxyProfile?
    @ViewState private var removing: ProxyProfile?

    var body: some View {
        VStack(spacing: 14) {
            if proxy.library.profiles.isEmpty {
                SectionCard {
                    Label(lang.text("Use + to add a subscription, a YAML file or the active Clash Verge profile."),
                          systemImage: "tray.and.arrow.down").foregroundStyle(.secondary)
                }
            }
            ForEach(proxy.library.profiles) { profile in
                SectionCard {
                    VStack(alignment: .leading, spacing: 10) {
                        header(profile)
                        HStack(spacing: 10) {
                            Text(lang.text("%@ nodes", lang.number(profile.nodes.count)))
                            Text(lang.text("%@ rules", lang.number(profile.effectiveRules.count)))
                            Spacer()
                            Text(lang.text("Updated %@", lang.timestamp(profile.updated)))
                        }
                        .font(.callout).foregroundStyle(.secondary).lineLimit(1)
                        if let quota = profile.quota { usage(quota) }
                    }
                }
            }
        }
        .sheet(item: $editing) { ProfileEditor(proxy: proxy, profile: $0) }
        .confirmationDialog(lang.text("Remove the local copy of this profile?"), isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }
        ), titleVisibility: .visible, presenting: removing) { profile in
            Button(lang.text("Remove"), role: .destructive) { proxy.remove(profile.id) }
            Button(lang.text("Cancel"), role: .cancel) {}
        } message: { profile in Text(verbatim: profile.name) }
    }

    private func header(_ profile: ProxyProfile) -> some View {
        let current = proxy.library.currentID == profile.id
        return HStack(spacing: 10) {
            Image(systemName: current ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(current ? Color.accentColor : .secondary)
            Text(verbatim: profile.name).font(.headline).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 0)
            if current {
                Text(lang.text("Selected")).foregroundStyle(.secondary).font(.callout)
            } else {
                Button(lang.text("Select")) { proxy.use(profile.id) }
                    .buttonStyle(InlineActionStyle(appearance: .tinted, inset: 12)).fixedSize()
            }
            if profile.subscription != nil {
                HeaderIconButton { proxy.refresh(profile.id) } label: { Image(systemName: "arrow.clockwise") }
                    .accessibilityLabel(lang.text("Update subscription")).help(lang.text("Update subscription"))
            }
            HeaderIconMenu {
                Button(lang.text("Edit")) { editing = profile }
                Button(lang.text("Remove"), role: .destructive) { removing = profile }
                    .disabled(current && proxy.running)
            } label: { Image(systemName: "ellipsis") }
            .accessibilityLabel(lang.text("Profile options"))
        }.disabled(proxy.locked)
    }

    @ViewBuilder private func usage(_ quota: ProxyQuota) -> some View {
        let used = Double(quota.download ?? 0) + Double(quota.upload ?? 0)
        let total = Double(quota.total ?? 0)
        if total > 0 {
            ProgressView(value: min(1, max(0, used / total))).progressViewStyle(.linear)
        }
        HStack {
            if total > 0 {
                Text(verbatim: bytes(used) + " / " + bytes(total))
            }
            Spacer()
            if let expiry = quota.expire, expiry > 0 {
                Text(lang.text("Expires %@", lang.timestamp(Date(timeIntervalSince1970: Double(expiry)))))
            }
        }.font(.caption).monospacedDigit().foregroundStyle(.secondary)
    }

    private func bytes(_ amount: Double) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(min(max(0, amount), 9e18)), countStyle: .binary)
    }
}

private struct ProfileEditor: View {
    @Environment(\.appLanguage) private var lang
    @Environment(\.dismiss) private var dismiss
    let proxy: NetworkProxy
    let profile: ProxyProfile?
    @ViewState private var name: String
    @ViewState private var address = ""
    @ViewState private var interval: Int
    @ViewState private var keepRules: Bool

    init(proxy: NetworkProxy, profile: ProxyProfile? = nil) {
        self.proxy = proxy
        self.profile = profile
        _name = ViewState(initialValue: profile?.name ?? "")
        _interval = ViewState(initialValue: profile?.interval ?? 0)
        _keepRules = ViewState(initialValue: profile?.keepRules ?? false)
    }

    private var url: URL? {
        if address.isEmpty { return profile?.subscription }
        return try? ProxyProfile.subscriptionURL(address)
    }
    private var label: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(lang.text(profile == nil ? "Add subscription" : "Edit profile")).font(AppTypography.dialogTitle)
            TextField(lang.text("Name"), text: $name).textFieldStyle(.roundedBorder)
            if profile == nil || profile?.subscription != nil {
                SecureField(lang.text(profile == nil ? "HTTPS subscription address" : "Leave blank to keep the saved address"),
                            text: $address)
                    .textFieldStyle(.roundedBorder)
                if profile != nil {
                    Picker(lang.text("Update while running"), selection: $interval) {
                        Text(lang.text("Manually")).tag(0)
                        ForEach(Set([60, 360, 1440, interval]).sorted().filter { $0 > 0 }, id: \.self) { n in
                            Text(lang.duration(Double(n) * 60)).tag(n)
                        }
                    }
                    Toggle(lang.text("Keep current rules on update"), isOn: $keepRules)
                }
            }
            HStack {
                Spacer()
                Button(lang.text("Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(lang.text(profile == nil ? "Add subscription" : "Save")) {
                    if let profile {
                        proxy.edit(profile.id, name: label, subscription: url, interval: interval > 0 ? interval : nil, keepRules: keepRules)
                    } else if let url { proxy.add(.remote(url, label)) }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(proxy.locked || label.isEmpty || label.contains("://") || label.count > 100 ||
                          (url == nil && (profile == nil || profile?.subscription != nil)))
            }
        }
        .padding(22).frame(width: 420)
    }
}

struct ProxyRulesView: View {
    @Environment(\.appLanguage) private var lang
    let proxy: NetworkProxy
    @ViewState private var filter = ""
    @ViewState private var editing: ProxyProfile?
    @ViewState private var count = 60

    var body: some View {
        if let profile = proxy.current {
            let rules = profile.effectiveRules
            let indices = rules.indices.filter { filter.isEmpty || rules[$0].localizedCaseInsensitiveContains(filter) }
            SectionCard {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text(verbatim: profile.name).font(.headline).lineLimit(1)
                        Text(lang.text("%@ rules", lang.number(indices.count))).foregroundStyle(.secondary)
                        Spacer(minLength: 4)
                        Button(lang.text("Edit priority rules")) { editing = profile }
                            .buttonStyle(InlineActionStyle(appearance: .tinted, inset: 12)).disabled(proxy.locked)
                    }
                    TextField(lang.text("Filter rules by domain, type or policy"), text: $filter)
                        .textFieldStyle(.roundedBorder)
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(indices.prefix(count), id: \.self) { index in
                            HStack(alignment: .firstTextBaseline, spacing: 12) {
                                Text(verbatim: "\(index + 1)").frame(width: 38, alignment: .trailing)
                                    .foregroundStyle(index < profile.overrides.count ? Color.accentColor : .secondary)
                                Text(verbatim: rules[index]).textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .font(.system(.callout, design: .monospaced)).padding(.vertical, 7)
                            Hairline()
                        }
                    }
                    if indices.count > count {
                        Button(lang.text("Show more")) { count += 100 }.buttonStyle(.plain).foregroundStyle(Color.accentColor)
                    }
                }
            }
            .onChange(of: filter) { _, _ in count = 60 }
            .sheet(item: $editing) { RuleEditor(proxy: proxy, profile: $0) }
        } else {
            SectionCard { Text(lang.text("Choose a profile first.")).foregroundStyle(.secondary) }
        }
    }

    private struct RuleEditor: View {
        @Environment(\.appLanguage) private var lang
        @Environment(\.dismiss) private var dismiss
        let proxy: NetworkProxy
        let profile: ProxyProfile
        @ViewState private var text: String
        @ViewState private var failed = false

        init(proxy: NetworkProxy, profile: ProxyProfile) {
            self.proxy = proxy
            self.profile = profile
            _text = ViewState(initialValue: profile.overrides.joined(separator: "\n"))
        }

        var body: some View {
            VStack(alignment: .leading, spacing: 12) {
                Text(lang.text("Edit priority rules")).font(AppTypography.dialogTitle)
                Text(lang.text("One Mihomo rule per line. These rules run first and survive subscription updates."))
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Text("DOMAIN-SUFFIX,example.org,DIRECT").font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                TextEditor(text: $text).font(.system(.body, design: .monospaced)).frame(height: 190)
                    .border(Surface.rule.opacity(0.5))
                if failed { Text(lang.text(proxy.failure?.message ?? "Check the profile, group names and rules.")).foregroundStyle(.red) }
                HStack {
                    Spacer()
                    Button(lang.text("Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                    Button(lang.text("Save")) {
                        let rules = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
                            .filter { !$0.isEmpty }
                        guard let work = proxy.change(overrides: rules, profileID: profile.id) else { return }
                        Task {
                            await work.value
                            failed = proxy.failure != nil
                            if !failed { dismiss() }
                        }
                    }.keyboardShortcut(.defaultAction)
                }.disabled(proxy.locked)
            }.padding(22).frame(width: 510)
        }
    }
}
