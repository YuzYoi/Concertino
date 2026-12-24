import ConcertinoCore
import SwiftUI

/// Kept with the draft, separately for each conversation. A submitted turn
/// gets a value copy so a retry can't pick up a later edit.
struct ReplySelection: Equatable {
    var model: ReplyCatalog.Model?
    var effort: String?
    var mode: ReplyOptions.Mode?
    var speed: ReplyOptions.Speed?

    var options: ReplyOptions { .init(model: model?.id, effort: effort, mode: mode, speed: speed) }

    mutating func choose(_ next: ReplyCatalog.Model?, preferring inherited: String? = nil) {
        model = next
        if let speed, next?.speeds.contains(speed) != true { self.speed = nil }
        if let effort, next?.efforts.contains(effort) == true { return }
        if let inherited, next?.requiredEffort != nil, next?.efforts.contains(inherited) == true {
            effort = inherited
        } else {
            effort = next?.requiredEffort
        }
    }

    mutating func chooseEffort(_ level: String, for agent: Agent, using model: ReplyCatalog.Model?) {
        guard let model, model.efforts.contains(level) else { return }
        // Antigravity requires an explicit pair. Codex can inherit the model.
        if agent == .antigravity { choose(model) }
        effort = level
    }
}

/// A compact description of what will be used. Recorded values stay separate
/// from the draft, so viewing a conversation never pins a model or an effort.
struct ReplySummary {
    let inheritedTitle: String?
    let inheritedEffort: String?
    let inheritedMode: ReplyOptions.Mode?
    let inheritedSpeed: ReplyOptions.Speed?
    let effectiveModel: ReplyCatalog.Model?
    let model: String?
    let effort: String?
    let mode: ReplyOptions.Mode?
    let speed: ReplyOptions.Speed?

    init(session: Session, recorded: RecordedReplySettings?, catalog: ReplyCatalog?, selection: ReplySelection) {
        let indexed = session.recordedReply
        let id = catalog?.currentModel ?? indexed.model ?? recorded?.model
        var matching = catalog?.models.first { $0.id == id }
        // Some Desktop generations use a different ID from the local model
        // list (e.g. gemini-4-helium / gemini-helium). A unique native label
        // can offer choices, but must never silently become an override.
        if matching == nil, session.agent == .antigravity, recorded?.model == id,
           let title = recorded?.title, let matches = catalog?.models.filter({ $0.title == title }), matches.count == 1 {
            matching = matches.first
        }
        let title = matching?.title ?? (recorded?.model == id ? recorded?.title : nil) ?? id
        inheritedTitle = title.map(Self.displayName)
        let recordedEffort = catalog?.currentEffort
            ?? (indexed.model == id ? indexed.effort : nil)
            ?? (recorded?.model == id ? recorded?.effort : nil)
        inheritedMode = catalog?.currentMode ?? indexed.mode ?? recorded?.mode
        if let chosen = selection.model {
            effectiveModel = catalog?.models.first { $0.id == chosen.id }
            inheritedEffort = chosen.id == (matching?.id ?? id) ? recordedEffort.flatMap { chosen.efforts.contains($0) ? $0 : nil } : nil
        } else {
            effectiveModel = matching
            inheritedEffort = recordedEffort
        }
        model = selection.model.map { Self.displayName($0.title) } ?? inheritedTitle
        effort = selection.effort ?? inheritedEffort
        mode = selection.mode ?? inheritedMode
        let threadSpeed = catalog?.currentSpeed ?? (indexed.model == id ? indexed.speed : nil)
            ?? (recorded?.model == id ? recorded?.speed : nil)
        let tier = threadSpeed ?? catalog?.projectSpeed
        if let offered = effectiveModel?.speeds, !offered.isEmpty {
            inheritedSpeed = [tier, effectiveModel?.defaultSpeed, .standard].compactMap { $0 }.first(where: offered.contains)
        } else {
            inheritedSpeed = selection.model == nil ? tier : nil
        }
        speed = selection.speed ?? inheritedSpeed
    }

    static func displayName(_ name: String) -> String {
        guard name.lowercased().hasPrefix("gpt-"), !name.contains(" ") else { return name }
        let parts = name.dropFirst(4).split(separator: "-")
        guard let version = parts.first, version.first?.isNumber == true else { return name }
        return (["GPT-" + version] + parts.dropFirst().map { $0 == $0.lowercased() ? $0.capitalized : String($0) })
            .joined(separator: " ")
    }
}

extension ReplyOptions.Speed {
    var name: String {
        switch self {
        case .standard: "Standard"
        case .fast: "Fast"
        case .ultrafast: "Ultrafast"
        }
    }

    var symbol: String? {
        switch self {
        case .standard: nil
        case .fast: "bolt.fill"
        case .ultrafast: "bolt.horizontal.fill"
        }
    }
}

extension ReplyCatalog.DesktopIssue {
    static func status(for session: Session, connection: DesktopProjectConnection?) -> Self? {
        guard session.isAntigravityDesktop, let id = session.projectID, let connection else { return nil }
        switch connection {
        case .connected(id): return nil
        case .available(id), .recoverable(id): return .notConnected
        case .update(id): return .needsUpdate
        case .offline(id): return .offline
        default: return .wrongProject
        }
    }

    var action: String? {
        switch self {
        case .notConnected: "Connect"
        case .wrongProject: nil
        case .offline: "Reconnect"
        case .needsUpdate: "Update"
        }
    }
}

/// Keep the saved color intact whenever it can be read on the editor surface.
/// Only the effort label needs a contrast floor. Outgoing messages use the
/// original color mixed with the conversation background.
struct EffortTint: ShapeStyle {
    let color: Color

    func resolve(in environment: EnvironmentValues) -> Color {
        let rgb = color.resolve(in: environment)
        let light = environment.colorScheme == .light
        let highContrast = environment.colorSchemeContrast == .increased
        let limit: Float = light ? (highContrast ? 0.08 : 0.24) : (highContrast ? 0.57 : 0.24)
        let luminance = rgb.chartLuminance
        guard light ? luminance > limit : luminance < limit else { return color }
        let endpoint: Float = light ? 0 : 1
        let mix = (limit - luminance) / (endpoint - luminance)
        func adjust(_ value: Float) -> Double { Double(value + (endpoint - value) * mix) }
        return Color(.sRGBLinear, red: adjust(rgb.linearRed), green: adjust(rgb.linearGreen), blue: adjust(rgb.linearBlue))
    }
}

/// Keep the model on the editor's own surface. Only the disclosure arrow
/// changes on hover and while the picker is open.
struct ModelChoiceLabel<Content: View>: View {
    let presented: Bool
    var compact = true
    @ViewBuilder let content: Content
    @ViewState private var hovered = false

    var body: some View {
        HStack(spacing: 5) {
            content
            Image(systemName: "chevron.down")
                .font(.system(size: 9, weight: .medium))
                .foregroundStyle(hovered || presented ? Color.primary : Color.secondary)
                .frame(width: 10).accessibilityHidden(true)
        }
        .font(compact ? .callout : .body)
        .lineLimit(1)
        .padding(.horizontal, compact ? 6 : 4)
        .frame(minHeight: compact ? 25 : 26)
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
    }
}

struct ReplyControls: View {
    @Environment(\.appLanguage) private var lang
    @EnvironmentObject private var store: AppStore
    let session: Session
    let recorded: RecordedReplySettings?
    let project: String?
    let issue: ReplyCatalog.DesktopIssue?
    @Binding var showing: Bool
    @Binding var selection: ReplySelection
    @ViewState private var failure: ReplyCatalog.DesktopIssue?
    @ViewState private var catalog: ReplyCatalog?
    @ViewState private var fetched: ContinuousClock.Instant?
    @ViewState private var request = 0
    @ViewState private var loading = false

    private var summary: ReplySummary {
        ReplySummary(session: session, recorded: recorded, catalog: catalog, selection: selection)
    }

    var body: some View {
        let current = summary
        let inherited = selection == ReplySelection()
        let title = lang.text("Reply settings")
        let fallback = lang.text("Use session settings")
        let effort = current.effort.map(lang.replyEffort)
        let mode = session.isAntigravityCLI ? current.mode.map(lang.replyMode) : nil
        let details = [current.model, effort, current.speed?.name, mode, inherited ? fallback : nil]
            .compactMap { $0 }.joined(separator: " · ")
        return Button {
            showing = true
        } label: {
            ModelChoiceLabel(presented: showing) {
                if let symbol = current.speed?.symbol {
                    Image(systemName: symbol).font(.caption).fixedSize().accessibilityHidden(true)
                }
                if let model = current.model {
                    Text(verbatim: model).truncationMode(.middle)
                } else if effort == nil && mode == nil {
                    Text(fallback).foregroundStyle(.secondary)
                }
                if let effort {
                    Text(verbatim: effort)
                        .foregroundStyle(EffortTint(color: store.profileColor(for: session.agent)))
                        .layoutPriority(1)
                }
                if let mode {
                    if current.model != nil || effort != nil { Text("·").foregroundStyle(.tertiary) }
                    Text(verbatim: mode).foregroundStyle(.secondary).layoutPriority(1)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title).accessibilityValue(details)
        .help(title + "\n" + details)
        .popover(isPresented: $showing, arrowEdge: .bottom) { picker }
        .onChange(of: session.updated) { _, _ in
            fetched = nil
            if !showing { catalog = nil }
        }
        .onChange(of: showing) { _, open in
            if open {
                if fetched.map({ $0.duration(to: .now) >= .seconds(120) }) ?? true { reload() }
            } else if fetched == nil { catalog = nil }
        }
        .onChange(of: issue) { _, _ in
            catalog = nil
            fetched = nil
            failure = nil
            if showing { reload() }
        }
        .task(id: request) {
            // Opening a transcript, typing and resizing must never launch a client.
            guard request > 0, loading else { return }
            if session.isAntigravityDesktop { await store.refreshDesktopConnections() }
            guard !Task.isCancelled else { return }
            let result = await Task.detached(priority: .userInitiated) { [session, project] in
                Result { try ReplyCatalog.read(for: session, project: project) }
            }.value
            guard !Task.isCancelled else { return }
            switch result {
            case .success(let value):
                catalog = value
                fetched = .now
                failure = nil
            case .failure(let error):
                catalog = nil
                fetched = nil
                failure = error as? ReplyCatalog.DesktopIssue
            }
            loading = false
        }
    }

    private func reload() {
        guard !loading else { return }
        loading = true
        request += 1
    }

    private var picker: some View {
        let path = session.replyDirectory(in: project)
        let connecting = path.map { store.pendingConnections[$0] != nil } ?? false
        return ReplySettingsPanel(session: session, recorded: recorded, catalog: issue == nil ? catalog : nil,
                                  loading: loading || connecting, selection: $selection, reload: reload,
                                  issue: issue ?? failure, connect: issue?.action == nil ? nil : {
            guard let path, let id = session.projectID else { return }
            Task { await store.setDesktopConnection(true, path: path, id: id) }
        })
    }
}

struct ReplySettingsPanel: View {
    @Environment(\.appLanguage) private var lang
    let session: Session
    let recorded: RecordedReplySettings?
    let catalog: ReplyCatalog?
    let loading: Bool
    @Binding var selection: ReplySelection
    let reload: () -> Void
    var issue: ReplyCatalog.DesktopIssue?
    var connect: (() -> Void)?

    var body: some View {
        let current = ReplySummary(session: session, recorded: recorded, catalog: catalog, selection: selection)
        let choices = current.effectiveModel?.efforts ?? []
        let modes = catalog?.modes ?? []
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(lang.text("Reply settings")).font(.body.weight(.medium))
                Spacer()
                if selection != ReplySelection() {
                    Button(lang.text("Use session settings")) { selection = ReplySelection() }
                        .buttonStyle(TextActionStyle(color: .secondary))
                        .font(.callout).lineLimit(1).minimumScaleFactor(0.9)
                }
                if loading {
                    ProgressView().controlSize(.mini).frame(width: 24, height: 24)
                } else {
                    Button(action: reload) {
                        Image(systemName: "arrow.clockwise").frame(width: 24, height: 24)
                    }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                    .help(lang.text("Refresh")).accessibilityLabel(lang.text("Refresh"))
                }
            }
            .padding(.bottom, 4)
            if issue != nil, current.model != nil, selection.model == nil {
                Text(lang.text("Last reply")).font(.caption).foregroundStyle(.secondary)
            }
            row("Model", current.model, locked: catalog?.models.isEmpty != false) {
                inherit(current.inheritedTitle, selected: selection.model == nil) { selection.choose(nil) }
                ForEach(catalog?.models ?? []) { model in
                    choice(ReplySummary.displayName(model.title), selected: model.id == selection.model?.id) {
                        selection.choose(model, preferring: current.effectiveModel?.id == model.id ? current.effort : nil)
                    }
                }
            }
            if !choices.isEmpty || current.effort != nil || (current.effectiveModel == nil && session.agent == .codex) {
                let needsModel = catalog != nil && current.effectiveModel == nil
                let value = current.effort.map(lang.replyEffort) ?? (needsModel ? lang.text("Choose a model first") : nil)
                row("Reasoning effort", value, locked: choices.isEmpty) {
                    if selection.model?.requiredEffort == nil {
                        inherit(current.inheritedEffort.map(lang.replyEffort),
                                selected: selection.effort == nil) { selection.effort = nil }
                    }
                    ForEach(choices, id: \.self) { effort in
                        choice(lang.replyEffort(effort), selected: selection.effort == effort) {
                            selection.chooseEffort(effort, for: session.agent, using: current.effectiveModel)
                        }
                    }
                }
            }
            if session.agent == .codex {
                let speeds = current.effectiveModel?.speeds ?? []
                row("Reply speed", current.speed?.name, locked: speeds.isEmpty) {
                    inherit(current.inheritedSpeed?.name, selected: selection.speed == nil) { selection.speed = nil }
                    ForEach(speeds, id: \.rawValue) { speed in
                        choice(speed.name, selected: selection.speed == speed) { selection.speed = speed }
                    }
                }
            } else if session.isAntigravityCLI && (!modes.isEmpty || current.mode != nil || catalog == nil) {
                row("Mode", current.mode.map(lang.replyMode), locked: modes.isEmpty) {
                    inherit(current.inheritedMode.map(lang.replyMode), selected: selection.mode == nil) { selection.mode = nil }
                    ForEach(modes, id: \.rawValue) { mode in
                        choice(lang.replyMode(mode), selected: selection.mode == mode) { selection.mode = mode }
                    }
                }
            }
            if catalog == nil && (!loading || issue != nil) {
                HStack(spacing: 10) {
                    Text(lang.text(issue?.errorDescription ?? "Couldn’t load models from the original client."))
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let action = issue?.action, let connect {
                        Spacer(minLength: 0)
                        Button(lang.text(action), action: connect)
                            .buttonStyle(InlineActionStyle(appearance: .tinted, inset: 10, minimumHeight: 26))
                            .font(.callout).fixedSize().disabled(loading)
                            .help(lang.text("Connect this project and allow Antigravity to create, continue, read, and look up linked chats through Concertino."))
                    }
                }.padding(.top, 5)
            }
        }
        .padding(.vertical, 12).padding(.horizontal, 16).frame(width: 294)
    }

    private func row<Items: View>(_ key: String, _ value: String?, locked: Bool,
                                  @ViewBuilder items: @escaping () -> Items) -> some View {
        HStack(spacing: 8) {
            Text(lang.text(key)).foregroundStyle(.secondary).fixedSize()
            Spacer(minLength: 0)
            InlineValueMenu(title: lang.text(key), value: value ?? lang.text("Use session settings"),
                            locked: locked || loading, items: items)
        }
        .font(.callout).frame(height: 28)
    }

    @ViewBuilder private func inherit(_ detail: String?, selected: Bool, action: @escaping () -> Void) -> some View {
        let title = lang.text("Use session settings")
        choice(detail.map { title + " · " + $0 } ?? title, selected: selected, action: action)
        Divider()
    }

    private func choice(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            if selected { Label(title, systemImage: "checkmark") }
            else { Text(verbatim: title) }
        }.accessibilityAddTraits(selected ? .isSelected : [])
    }
}

extension AppLanguage {
    fileprivate func replyMode(_ mode: ReplyOptions.Mode) -> String {
        text(mode == .plan ? "Plan" : "Default")
    }

    func replyEffort(_ effort: String) -> String {
        let labels = ["none": "None", "minimal": "Minimal", "low": "Low", "medium": "Medium", "high": "High",
                      "xhigh": "Extra high", "max": "Max", "ultra": "Ultra", "persistent": "Persistent"]
        return labels[effort].map { text($0) } ?? effort
    }
}
