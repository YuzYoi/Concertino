import SwiftUI
import UniformTypeIdentifiers

struct AddProfileMenu: View {
    @Environment(\.appLanguage) private var lang
    let proxy: NetworkProxy
    @ViewState private var add = false
    @ViewState private var file = false

    var body: some View {
        HeaderIconMenu {
            Button(lang.text("Add subscription")) { add = true }
            Button(lang.text("Import YAML file")) { file = true }
        } label: { Image(systemName: "plus") }
        .help(lang.text("Add profile")).accessibilityLabel(lang.text("Add profile"))
        .disabled(proxy.locked)
        .sheet(isPresented: $add) { ProfileEditor(proxy: proxy) }
        .fileImporter(isPresented: $file, allowedContentTypes: [.yaml, .json]) { result in
            if let path = try? result.get() {
                proxy.add(.file(path, path.deletingPathExtension().lastPathComponent))
            }
        }
    }
}

struct ProxyProfilesView: View {
    @Environment(\.appLanguage) private var lang
    let proxy: NetworkProxy
    let availableWidth: CGFloat
    @ViewState private var editing: ProxyProfile?
    @ViewState private var removing: ProxyProfile?
    @ViewState private var verge = false

    var body: some View {
        VStack(spacing: 14) {
            if proxy.library.profiles.isEmpty {
                SectionCard {
                    VStack(alignment: .leading, spacing: 10) {
                        Label(lang.text("Use + to add a subscription or import a YAML file."),
                              systemImage: "tray.and.arrow.down").foregroundStyle(.secondary)
                        if MihomoFiles.canMigrate() {
                            Button(lang.text("Import active Clash Verge profile")) { verge = true }
                                .buttonStyle(TextActionStyle(color: .accentColor)).disabled(proxy.locked)
                        }
                    }
                }
            }
            ForEach(proxy.library.profiles) { profile in
                SectionCard {
                    if availableWidth >= DesignTokens.twoColumnBreakpoint {
                        HStack(spacing: 20) {
                            identity(profile).frame(maxWidth: .infinity, alignment: .leading)
                            usage(profile).frame(width: 226, alignment: .leading)
                            VStack(alignment: .trailing, spacing: 4) {
                                actions(profile)
                                timestamp(profile)
                            }.frame(width: 182, alignment: .trailing)
                        }
                    } else {
                        VStack(alignment: .leading, spacing: 14) {
                            HStack {
                                identity(profile)
                                Spacer(minLength: 6)
                                actions(profile)
                            }
                            HStack(alignment: .bottom) {
                                usage(profile)
                                Spacer(minLength: 6)
                                timestamp(profile)
                            }
                        }
                    }
                }
            }
        }
        .confirmationDialog(lang.text("Import active Clash Verge profile?"), isPresented: $verge,
                            titleVisibility: .visible) {
            Button(lang.text("Import")) { proxy.add(.verge) }
            Button(lang.text("Cancel"), role: .cancel) {}
        } message: {
            Text(lang.text("Copy the active nodes, rules and subscription to this Mac. Clash Verge stays in control."))
        }
        .sheet(item: $editing) { ProfileEditor(proxy: proxy, profile: $0) }
        .confirmationDialog(lang.text("Remove the local copy of this profile?"), isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }
        ), titleVisibility: .visible, presenting: removing) { profile in
            Button(lang.text("Remove"), role: .destructive) { proxy.remove(profile.id) }
            Button(lang.text("Cancel"), role: .cancel) {}
        } message: { profile in Text(verbatim: profile.name) }
    }

    private func identity(_ profile: ProxyProfile) -> some View {
        let current = proxy.library.currentID == profile.id
        return HStack(spacing: 10) {
            Image(systemName: current ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(current ? Color.accentColor : .secondary)
            VStack(alignment: .leading, spacing: 5) {
                Text(verbatim: profile.name).font(AppTypography.sectionTitle).lineLimit(1).truncationMode(.middle)
                    .help(profile.name)
                HStack(spacing: 9) {
                    Text(lang.text("%@ nodes", lang.number(profile.nodes.count)))
                    Text(lang.text("%@ rules", lang.number(profile.effectiveRules.count)))
                }.font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
        }
    }

    @ViewBuilder private func usage(_ profile: ProxyProfile) -> some View {
        if let quota = profile.quota, quota.reported {
            SubscriptionUsage(quota: quota, previous: profile.quotaUpdated)
        }
    }

    private func timestamp(_ profile: ProxyProfile) -> some View {
        Text(lang.text("Updated %@", lang.timestamp(profile.updated)))
            .font(.callout).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.88)
    }

    private func actions(_ profile: ProxyProfile) -> some View {
        let current = proxy.library.currentID == profile.id
        return HStack(spacing: 10) {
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

}

struct SubscriptionRing: View {
    let quota: ProxyQuota
    let previous: Date?
    let diameter: CGFloat

    var body: some View {
        if let left = quota.fractionLeft {
            QuotaRing(percent: left * 100,
                      tint: previous != nil ? Color.secondary : left < 0.1 ? AppPalette.amber : AppPalette.cobalt,
                      diameter: diameter, lineWidth: 4, muted: previous != nil)
        }
    }
}

struct SubscriptionUsage: View {
    @Environment(\.appLanguage) private var lang
    let quota: ProxyQuota
    var previous: Date?
    var compact = false

    private func bytes(_ value: Int64) -> String {
        value.formatted(.byteCount(style: .binary, spellsOutZero: false).locale(lang.locale))
    }

    private var detail: String? {
        if let used = quota.usedBytes, let total = quota.total, total > 0 {
            return lang.text("%@ of %@ used", bytes(used), bytes(total))
        }
        if let used = quota.usedBytes { return lang.text("%@ used", bytes(used)) }
        if let total = quota.total, total > 0 { return lang.text("%@ total", bytes(total)) }
        return nil
    }

    private var expiry: String? {
        guard let date = quota.expiration else { return nil }
        return lang.text(date < Date() ? "Expired %@" : "Expires %@",
                         date.formatted(.dateTime.year().month(.abbreviated).day().locale(lang.locale)))
    }

    var body: some View {
        let left = quota.remainingBytes.map { lang.text("%@ left", bytes($0)) }
        let reported = previous.map { lang.text("Last reported %@", lang.timestamp($0)) }
        let tooltip = [left, detail, expiry, reported].compactMap { $0 }.joined(separator: "\n")
        HStack(spacing: 12) {
            if !compact { SubscriptionRing(quota: quota, previous: previous, diameter: 42) }
            VStack(alignment: .leading, spacing: 4) {
                if let left {
                    Text(verbatim: left).font(.body.weight(.medium))
                }
                if !compact || left == nil {
                    if let detail { Text(verbatim: detail).foregroundStyle(.secondary) }
                    if let expiry, !compact || detail == nil { Text(verbatim: expiry).foregroundStyle(.secondary) }
                }
                if let reported, !compact { Text(verbatim: reported).foregroundStyle(.secondary) }
            }
            .lineLimit(1).minimumScaleFactor(0.86)
        }
        .font(.callout).monospacedDigit()
        .help(tooltip)
        .accessibilityElement(children: .combine)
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
                    HStack {
                        Text(lang.text("Update while running"))
                        Spacer()
                        Menu {
                            Picker(lang.text("Update while running"), selection: $interval) {
                                Text(lang.text("Manually")).tag(0)
                                ForEach(Set([60, 360, 1440, interval]).sorted().filter { $0 > 0 }, id: \.self) { n in
                                    Text(lang.duration(Double(n) * 60)).tag(n)
                                }
                            }.labelsHidden().pickerStyle(.inline)
                        } label: {
                            SettingsMenuLabel(title: interval == 0 ? lang.text("Manually") : lang.duration(Double(interval) * 60),
                                              width: SettingsMenuLabel.languageWidth, height: 30)
                        }
                        .menuStyle(.button).buttonStyle(InlineActionStyle(appearance: .tinted, inset: 0)).menuIndicator(.hidden)
                        .accessibilityLabel(lang.text("Update while running"))
                    }
                    Toggle(lang.text("Keep current rules on update"), isOn: $keepRules)
                        .toggleStyle(AppSwitchStyle(labeled: true))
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
    @FocusState private var focused: Bool

    var body: some View {
        if let profile = proxy.current {
            let rules = profile.effectiveRules
            let indices = rules.indices.filter { filter.isEmpty || rules[$0].localizedCaseInsensitiveContains(filter) }
            SectionCard {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text(verbatim: profile.name).font(AppTypography.sectionTitle).lineLimit(1)
                        Text(lang.text("%@ rules", lang.number(indices.count))).foregroundStyle(.secondary)
                        Spacer(minLength: 4)
                        Button(lang.text("Edit priority rules")) { editing = profile }
                            .buttonStyle(InlineActionStyle(appearance: .tinted, inset: 12)).disabled(proxy.locked)
                    }
                    LibrarySearchField(label: "Filter rules by domain, type or policy",
                                       prompt: "Filter rules by domain, type or policy", text: $filter, focused: $focused)
                    let visible = indices.prefix(count)
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(visible, id: \.self) { index in
                            HStack(alignment: .firstTextBaseline, spacing: 12) {
                                Text(verbatim: "\(index + 1)").frame(width: 38, alignment: .trailing)
                                    .foregroundStyle(index < profile.overrides.count ? Color.accentColor : .secondary)
                                if index < profile.overrides.count {
                                    Text(lang.text("Priority")).font(.caption.weight(.medium)).foregroundStyle(Color.accentColor)
                                }
                                Text(verbatim: rules[index]).textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .font(.system(.callout, design: .monospaced)).padding(.vertical, 7)
                            if index != visible.last { Hairline() }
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
                TextEditor(text: $text).compactScroller().font(.system(.body, design: .monospaced)).frame(height: 190)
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
