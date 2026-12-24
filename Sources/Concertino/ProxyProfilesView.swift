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

    var body: some View {
        let showsRefreshColumn = proxy.library.profiles.contains { $0.subscription != nil }
        VStack(spacing: 14) {
            if proxy.library.profiles.isEmpty && !proxy.damaged {
                SectionCard {
                    HStack(alignment: .firstTextBaseline, spacing: 9) {
                        Image(systemName: "tray.and.arrow.down").foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 6) {
                            Text(lang.text("Use + to add a subscription or import a YAML file."))
                            Text(lang.text("Proxy profiles require Mihomo. Concertino asks before downloading it."))
                                .font(.callout).foregroundStyle(.secondary)
                        }
                        .fixedSize(horizontal: false, vertical: true)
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
                                actions(profile, showsRefreshColumn: showsRefreshColumn)
                                timestamp(profile)
                            }.frame(width: 182, alignment: .trailing)
                        }
                    } else {
                        VStack(alignment: .leading, spacing: 14) {
                            HStack {
                                identity(profile)
                                Spacer(minLength: 6)
                                actions(profile, showsRefreshColumn: showsRefreshColumn)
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
                    Text(lang.text("%@ rules", lang.number(profile.ruleCount)))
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
        let phase = proxy.usagePhase(for: profile.id)
        return Group {
            switch phase {
            case .loading:
                HStack(spacing: 5) {
                    ProgressView().controlSize(.mini)
                    Text(lang.text("Checking…"))
                }
            case .failed, .unavailable:
                Text(lang.text(phase.label))
            case .idle, .updated:
                Text(verbatim: profile.updateLabel(in: lang, now: .now))
            }
        }
        .font(.callout).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.88)
        .help(profile.updateDetails(in: lang))
    }

    private func actions(_ profile: ProxyProfile, showsRefreshColumn: Bool) -> some View {
        let current = proxy.library.currentID == profile.id
        return HStack(spacing: 10) {
            // Keep the status on the button's centerline, including in mixed YAML/subscription lists.
            Group {
                if current {
                    Text(lang.text("Selected")).foregroundStyle(.secondary)
                } else {
                    Button(lang.text("Select")) { proxy.use(profile.id) }
                        .buttonStyle(InlineActionStyle(appearance: .tinted, inset: 12))
                }
            }
            .frame(width: 68, height: DesignTokens.iconButtonSize)
            if profile.subscription != nil {
                HeaderIconButton { proxy.refresh(profile.id) } label: { Image(systemName: "arrow.clockwise") }
                    .accessibilityLabel(lang.text("Update subscription")).help(lang.text("Update subscription"))
                    .disabled(proxy.refreshingUsage != nil)
            } else if showsRefreshColumn {
                Spacer().frame(width: DesignTokens.iconButtonSize)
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

extension ProxyProfile {
    // A balance check must not advance the scheduled subscription update.
    func updateLabel(in lang: AppLanguage, now: Date) -> String {
        if let usageRefreshedAt, quotaUpdated == nil {
            return lang.text("Usage updated %@", lang.compactDateOrTime(usageRefreshedAt, relativeTo: now))
        }
        return lang.text("Updated %@", lang.timestamp(updated))
    }

    func updateDetails(in lang: AppLanguage) -> String {
        let profile = lang.text("Profile updated %@", lang.timestamp(updated))
        guard let reported = quotaUpdated ?? usageRefreshedAt else { return profile }
        return lang.text("Usage updated %@", lang.timestamp(reported)) + "\n" + profile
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
    var valueFont: Font?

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
                    Text(verbatim: left).font(valueFont ?? .body.weight(.medium))
                }
                if !compact || left == nil {
                    if let detail { Text(verbatim: detail).foregroundStyle(.secondary) }
                    if let expiry, !compact || detail == nil { Text(verbatim: expiry).foregroundStyle(.secondary) }
                }
                if let reported, !compact { Text(verbatim: reported).foregroundStyle(.secondary) }
            }
            .lineLimit(1).minimumScaleFactor(0.86)
        }
        .font(valueFont ?? .callout).monospacedDigit()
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
            TextField(lang.text("Name"), text: $name).textFieldStyle(FormFieldStyle())
            if profile == nil || profile?.subscription != nil {
                SecureField(lang.text(profile == nil ? "HTTPS subscription address" : "Leave blank to keep the saved address"),
                            text: $address)
                    .textFieldStyle(FormFieldStyle())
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
                                              width: SettingsMenuLabel.columnWidth, height: 30)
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

/// Keep a copy-on-write snapshot of just the two rule lists. A subscription
/// refresh can replace the rules without changing the profile identifier.
struct ProxyRuleQuery: Equatable, Sendable {
    let filter: String
    private let profileID: UUID
    private let list: ProxyRuleList

    init(_ profile: ProxyProfile, filter: String) {
        self.filter = filter
        profileID = profile.id
        list = profile.ruleList
    }

    var count: Int { list.count }
    var localCount: Int { list.localCount }
    subscript(index: Int) -> String { list[index] }

    // An unfiltered page needs only its visible range, even with 100,000 rules.
    func filteredIndices() async -> [Int]? {
        guard !filter.isEmpty, !Task.isCancelled else { return nil }
        let worker = Task.detached(priority: .userInitiated) { () -> [Int]? in
            var matches: [Int] = []
            for index in 0..<count {
                if index.isMultiple(of: 64), Task.isCancelled { return nil }
                if self[index].localizedCaseInsensitiveContains(filter) { matches.append(index) }
            }
            return matches
        }
        return await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
    }
}

struct ProxyRulesView: View {
    @Environment(\.appLanguage) private var lang
    let proxy: NetworkProxy
    @ViewState private var filter = ""
    @ViewState private var editing: ProxyProfile?
    @ViewState private var adding: ProxyProfile?
    @ViewState private var selected: Int?
    @ViewState private var deleting: PendingRemoval?
    @ViewState private var count = 60
    @ViewState private var result: (query: ProxyRuleQuery, indices: [Int])?
    @FocusState private var focused: Bool

    var body: some View {
        if let profile = proxy.current {
            let query = ProxyRuleQuery(profile, filter: filter)
            let matches = result?.query == query ? result?.indices : nil
            let total = filter.isEmpty ? query.count : matches?.count
            SectionCard {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text(verbatim: profile.name).font(AppTypography.sectionTitle).lineLimit(1)
                            .truncationMode(.middle).help(profile.name)
                        if let total {
                            Text(lang.text("%@ rules", lang.number(total))).foregroundStyle(.secondary).fixedSize()
                        } else {
                            ProgressView().controlSize(.small)
                        }
                        Spacer(minLength: 4)
                        ruleActions(profile, query: query)
                    }
                    LibrarySearchField(label: "Filter rules by domain, type or policy",
                                       prompt: "Filter rules by domain, type or policy", text: $filter, focused: $focused)
                    let visible = matches.map { Array($0.prefix(count)) } ?? Array(0..<min(count, total ?? 0))
                    if total == 0 {
                        Text(lang.text("No matching results")).foregroundStyle(.secondary).padding(.vertical, 12)
                    }
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(visible, id: \.self) { index in
                            HStack(alignment: .firstTextBaseline, spacing: 12) {
                                Text(verbatim: "\(index + 1)").frame(width: query.count >= 100_000 ? 48 : 38, alignment: .trailing)
                                    .foregroundStyle(index < profile.overrides.count ? Color.accentColor : .secondary)
                                if index < profile.overrides.count {
                                    Text(lang.text("Priority")).font(.caption.weight(.medium)).foregroundStyle(Color.accentColor)
                                } else if index < query.localCount {
                                    Text(lang.text("Local")).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                                }
                                Text(verbatim: query[index]).textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .font(.system(.callout, design: .monospaced)).padding(.vertical, 7)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 4)
                            .contentShape(Rectangle())
                            .background(RoundedRectangle(cornerRadius: 7).fill(selected == index ? Surface.selection : .clear))
                            .onTapGesture { selected = selected == index ? nil : index }
                            .accessibilityAddTraits(selected == index ? .isSelected : [])
                            .accessibilityAction { selected = index }
                            .contextMenu {
                                Button(lang.text("Remove rule"), role: .destructive) {
                                    deleting = PendingRemoval(profile: profile, index: index)
                                }.disabled(query.count < 2 || proxy.locked)
                            }
                            .overlay(alignment: .bottom) { if index != visible.last { Hairline() } }
                        }
                    }
                    if let total, total > count {
                        Button(lang.text("Show more")) { count += 100 }.buttonStyle(.plain).foregroundStyle(Color.accentColor)
                    }
                }
            }
            .onChange(of: query) { _, _ in count = 60; selected = nil }
            .task(id: query) {
                guard result?.query != query else { return }
                result = nil
                guard let indices = await query.filteredIndices(), !Task.isCancelled else { return }
                result = (query, indices)
            }
            .sheet(item: $editing) { RuleEditor(proxy: proxy, profile: $0) }
            .sheet(item: $adding) { AddProxyRule(proxy: proxy, profile: $0) }
            .confirmationDialog(lang.text("Remove rule"), isPresented: Binding(
                get: { deleting != nil }, set: { if !$0 { deleting = nil } }
            ), presenting: deleting) { item in
                Button(lang.text("Remove rule"), role: .destructive) {
                    proxy.editRules(.remove(item.index), in: item.profile)
                }
                Button(lang.text("Cancel"), role: .cancel) {}
            } message: { item in
                let list = item.profile.ruleList
                let note = item.index < list.localCount ? "Remove this local rule?" :
                    "Remove this rule locally? You can restore it after a subscription update."
                Text(lang.text(note) + "\n" + list[item.index])
            }
        } else if !proxy.damaged {
            SectionCard { Text(lang.text("Choose a profile first.")).foregroundStyle(.secondary) }
        }
    }

    private struct PendingRemoval {
        let profile: ProxyProfile
        let index: Int
    }

    private func ruleActions(_ profile: ProxyProfile, query: ProxyRuleQuery) -> some View {
        HStack(spacing: 1) {
            HeaderIconButton { adding = profile } label: { Image(systemName: "plus") }
                .accessibilityLabel(lang.text("Add rule")).help(lang.text("Add rule"))
            HeaderIconButton {
                if let selected, (0..<query.count).contains(selected) {
                    deleting = PendingRemoval(profile: profile, index: selected)
                }
            } label: { Image(systemName: "minus") }
            .disabled(selected == nil || query.count < 2)
            .accessibilityLabel(lang.text("Remove rule"))
            .help(lang.text(selected == nil ? "Select a rule to remove it." : "Remove rule"))
            Hairline(axis: .vertical).frame(height: 13).padding(.horizontal, 3)
            HeaderIconMenu(style: DetailIconStyle()) {
                Button(lang.text("Edit priority rules")) { editing = profile }
                if let removed = profile.removedRules, !removed.isEmpty {
                    Menu(lang.text("Restore rules")) {
                        ForEach(removed, id: \.self) { item in
                            Button(item.text) { proxy.editRules(.restore(item), in: profile) }
                        }
                    }
                }
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 14, weight: .medium))
            }
            .accessibilityLabel(lang.text("More options")).help(lang.text("More options"))
        }
        .padding(.horizontal, 3).background(Surface.rule, in: Capsule()).disabled(proxy.locked)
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
                TextEditor(text: $text).focusEffectDisabled().compactScroller().font(.system(.body, design: .monospaced)).frame(height: 190)
                    .border(Surface.rule.opacity(0.5))
                if failed { Text(lang.text(proxy.failure?.message ?? "Check the profile, group names and rules.")).foregroundStyle(.red) }
                HStack {
                    Spacer()
                    Button(lang.text("Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                    Button(lang.text("Save")) {
                        let rules = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
                            .filter { !$0.isEmpty }
                        guard let work = proxy.editRules(.priority(rules), in: profile) else { return }
                        Task {
                            await work.value
                            failed = proxy.failure != nil || proxy.current?.overrides != rules
                            if !failed { dismiss() }
                        }
                    }.keyboardShortcut(.defaultAction)
                }.disabled(proxy.locked)
            }.padding(22).frame(width: 510)
        }
    }
}

private struct AddProxyRule: View {
    @Environment(\.appLanguage) private var lang
    @Environment(\.dismiss) private var dismiss
    let proxy: NetworkProxy
    let profile: ProxyProfile
    @ViewState private var type = "DOMAIN-SUFFIX"
    @ViewState private var value = ""
    @ViewState private var policy = "DIRECT"
    @ViewState private var priority = false
    @ViewState private var failed = false
    @FocusState private var focused: Bool
    private let options = ["DOMAIN-SUFFIX", "DOMAIN", "DOMAIN-KEYWORD", "IP-CIDR", "IP-CIDR6", "PROCESS-NAME", "PROCESS-PATH", "GEOIP", "GEOSITE"]

    private var policies: [String] {
        var seen = Set<String>()
        return (["DIRECT", "REJECT"] + profile.groups.map(\.name) + profile.nodes)
            .filter { !$0.contains(",") && seen.insert($0).inserted }
    }

    private var rule: String? {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(","), !text.contains(where: \.isNewline),
              !(type.hasPrefix("DOMAIN") && (text.contains("://") || text.contains(where: \.isWhitespace))) else { return nil }
        return [type, text, policy].joined(separator: ",")
    }

    private var hint: String {
        switch type {
        case "IP-CIDR": "192.0.2.0/24"
        case "IP-CIDR6": "2001:db8::/32"
        case "PROCESS-NAME": "Safari"
        case "PROCESS-PATH": "/Applications/Safari.app/Contents/MacOS/Safari"
        case "GEOIP": "JP"
        case "GEOSITE": "github"
        case "DOMAIN-KEYWORD": "example"
        default: "example.org"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(lang.text("Add rule")).font(AppTypography.dialogTitle)
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 10) {
                GridRow {
                    Text(lang.text("Rule type"))
                    Picker("", selection: $type) {
                        ForEach(options, id: \.self) { Text(verbatim: $0).tag($0) }
                    }.labelsHidden().accessibilityLabel(lang.text("Rule type"))
                }
                GridRow {
                    Text(lang.text("Match value"))
                    TextField(hint, text: $value).textFieldStyle(.plain)
                        .accessibilityLabel(lang.text("Match value")).focused($focused)
                        .padding(.horizontal, 10).frame(height: 28)
                        .background(Surface.rule, in: RoundedRectangle(cornerRadius: 7))
                }
                GridRow {
                    Text(lang.text("Policy"))
                    Picker("", selection: $policy) {
                        ForEach(policies, id: \.self) { Text(verbatim: $0).tag($0) }
                    }.labelsHidden().accessibilityLabel(lang.text("Policy")).lineLimit(1)
                }
                GridRow {
                    Text(lang.text("Position"))
                    Picker("", selection: $priority) {
                        Text(lang.text("Before profile rules")).tag(false)
                        Text(lang.text("Priority")).tag(true)
                    }.labelsHidden().accessibilityLabel(lang.text("Position"))
                }
            }
            Text(verbatim: rule ?? [type, hint, policy].joined(separator: ","))
                .font(.system(.callout, design: .monospaced)).foregroundStyle(.secondary)
                .lineLimit(2).truncationMode(.middle).textSelection(.enabled)
            if failed {
                Text(lang.text(proxy.failure?.message ?? "Check the profile, group names and rules."))
                    .foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button(lang.text("Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(lang.text("Add rule")) {
                    guard let rule, let work = proxy.editRules(.add(rule, priority: priority), in: profile) else { return }
                    Task {
                        await work.value
                        failed = proxy.failure != nil || proxy.current?.ruleCount != profile.ruleCount + 1
                        if !failed { dismiss() }
                    }
                }.keyboardShortcut(.defaultAction).disabled(rule == nil)
            }
        }
        .disabled(proxy.locked)
        .padding(22).frame(width: 458)
        .onAppear { focused = true }
    }
}
