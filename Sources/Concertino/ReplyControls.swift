import ConcertinoCore
import SwiftUI

/// Kept with the draft, separately for each conversation. A submitted turn
/// gets a value copy so a retry can't pick up a later edit.
struct ReplySelection: Equatable {
    var model: ReplyCatalog.Model?
    var effort: String?
    var mode: ReplyOptions.Mode?

    var options: ReplyOptions { .init(model: model?.id, effort: effort, mode: mode) }

    mutating func choose(_ next: ReplyCatalog.Model?) {
        model = next
        if let effort, next?.efforts.contains(effort) == true { return }
        effort = next?.requiredEffort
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
    let effectiveModel: ReplyCatalog.Model?
    let model: String?
    let effort: String?
    let mode: ReplyOptions.Mode?

    init(session: Session, recorded: RecordedReplySettings?, catalog: ReplyCatalog?, selection: ReplySelection) {
        let indexed = session.recordedReply
        let id = catalog?.currentModel ?? indexed.model ?? recorded?.model
        let matching = catalog?.models.first { $0.id == id }
        let title = matching?.title ?? (recorded?.model == id ? recorded?.title : nil) ?? id
        inheritedTitle = title.map(Self.displayName)
        let recordedEffort = catalog?.currentEffort
            ?? (indexed.model == id ? indexed.effort : nil)
            ?? (recorded?.model == id ? recorded?.effort : nil)
        inheritedMode = catalog?.currentMode ?? indexed.mode ?? recorded?.mode
        if let chosen = selection.model {
            effectiveModel = catalog?.models.first { $0.id == chosen.id }
            inheritedEffort = chosen.id == id ? recordedEffort.flatMap { chosen.efforts.contains($0) ? $0 : nil } : nil
        } else {
            effectiveModel = matching
            inheritedEffort = recordedEffort
        }
        model = selection.model.map { Self.displayName($0.title) } ?? inheritedTitle
        effort = selection.effort ?? inheritedEffort
        mode = selection.mode ?? inheritedMode
    }

    static func displayName(_ name: String) -> String {
        guard name.hasPrefix("gpt-"), !name.contains(" ") else { return name }
        let parts = name.dropFirst(4).split(separator: "-")
        guard let version = parts.first, version.first?.isNumber == true else { return name }
        return (["GPT-" + version] + parts.dropFirst().map { $0.capitalized }).joined(separator: " ")
    }
}

struct ReplyControls: View {
    @Environment(\.appLanguage) private var lang
    let session: Session
    let recorded: RecordedReplySettings?
    let tint: Color
    @Binding var selection: ReplySelection
    @ViewState private var showing = false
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
        let mode = current.mode.map(lang.replyMode)
        let showMode = current.mode == .plan || selection.mode != nil
        let details = [current.model, effort, mode, inherited ? fallback : nil].compactMap { $0 }.joined(separator: " · ")
        return Button {
            showing = true
            if fetched.map({ $0.duration(to: .now) >= .seconds(120) }) ?? true { reload() }
        } label: {
            HStack(spacing: 5) {
                if let model = current.model {
                    Text(verbatim: model).truncationMode(.middle)
                } else if effort == nil && !showMode {
                    Text(fallback).foregroundStyle(.secondary)
                }
                if let effort {
                    Text(verbatim: effort).foregroundStyle(tint).layoutPriority(1)
                }
                if showMode, let mode {
                    if current.model != nil || effort != nil { Text("·").foregroundStyle(.tertiary) }
                    Text(verbatim: mode).foregroundStyle(.secondary).layoutPriority(1)
                }
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .medium))
                    .foregroundStyle(.secondary).accessibilityHidden(true).fixedSize()
            }
            .font(.callout).lineLimit(1).frame(height: 25)
        }
        .buttonStyle(InlineActionStyle(appearance: .tinted, inset: 9, minimumHeight: 25, presented: showing))
        .accessibilityLabel(title).accessibilityValue(details)
        .help(title + "\n" + details)
        .popover(isPresented: $showing, arrowEdge: .bottom) { picker }
        .onChange(of: session.updated) { _, _ in
            fetched = nil
            if !showing { catalog = nil }
        }
        .onChange(of: showing) { _, open in
            if !open && fetched == nil { catalog = nil }
        }
        .task(id: request) {
            // Opening a transcript, typing and resizing must never launch a client.
            guard request > 0, loading else { return }
            let result = await Task.detached(priority: .userInitiated) { [session] in
                try? ReplyCatalog.read(for: session)
            }.value
            guard !Task.isCancelled else { return }
            catalog = result
            fetched = result == nil ? nil : .now
            loading = false
        }
    }

    private func reload() {
        guard !loading else { return }
        loading = true
        request += 1
    }

    private var picker: some View {
        ReplySettingsPanel(session: session, recorded: recorded, catalog: catalog, loading: loading,
                           selection: $selection, reload: reload)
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
            row("Model", current.model, locked: catalog?.models.isEmpty != false) {
                inherit(current.inheritedTitle, selected: selection.model == nil) { selection.choose(nil) }
                ForEach(catalog?.models ?? []) { model in
                    choice(ReplySummary.displayName(model.title), selected: model.id == selection.model?.id) {
                        selection.choose(model)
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
            if !session.isAntigravityDesktop && (!modes.isEmpty || current.mode != nil || catalog == nil) {
                row("Mode", current.mode.map(lang.replyMode), locked: modes.isEmpty) {
                    inherit(current.inheritedMode.map(lang.replyMode), selected: selection.mode == nil) { selection.mode = nil }
                    ForEach(modes, id: \.rawValue) { mode in
                        choice(lang.replyMode(mode), selected: selection.mode == mode) { selection.mode = mode }
                    }
                }
            }
            if catalog == nil && !loading {
                Text(lang.text(session.isAntigravityDesktop ? "Check the Antigravity connection for this folder." :
                               "Couldn’t load models from the original client."))
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true).padding(.top, 5)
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

private extension AppLanguage {
    func replyMode(_ mode: ReplyOptions.Mode) -> String {
        text(mode == .plan ? "Plan" : "Default")
    }

    func replyEffort(_ effort: String) -> String {
        let labels = ["none": "None", "minimal": "Minimal", "low": "Low", "medium": "Medium", "high": "High",
                      "xhigh": "Extra high", "max": "Max", "ultra": "Ultra", "persistent": "Persistent"]
        return labels[effort].map { text($0) } ?? effort
    }
}
