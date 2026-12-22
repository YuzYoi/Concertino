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
}

struct ReplyControls: View {
    private enum Field: String { case model = "Model", effort = "Reasoning effort", mode = "Mode" }
    @Environment(\.appLanguage) private var lang
    let session: Session
    @Binding var selection: ReplySelection
    @ViewState private var showing: Field?
    @ViewState private var catalog: ReplyCatalog?
    @ViewState private var fetched: ContinuousClock.Instant?
    @ViewState private var request = 0
    @ViewState private var loading = false

    private var effectiveModel: ReplyCatalog.Model? {
        catalog?.models.first { $0.id == (selection.model?.id ?? catalog?.currentModel) }
    }

    var body: some View {
        HStack(spacing: 0) {
            control(.model, value: selection.model?.title)
            if selection.model?.efforts.isEmpty != true || selection.effort != nil {
                control(.effort, value: selection.effort.map(effortName)).layoutPriority(1)
            }
            if !session.isAntigravityDesktop && (catalog?.modes.isEmpty != true || selection.mode != nil || showing == .mode) {
                control(.mode, value: selection.mode.map(modeName)).layoutPriority(1)
            }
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

    private func control(_ field: Field, value: String?) -> some View {
        let label = lang.text(field.rawValue)
        return Button {
            showing = field
            if fetched.map({ $0.duration(to: .now) >= .seconds(120) }) ?? true { reload() }
        } label: {
            HStack(spacing: 4) {
                Text(verbatim: value ?? label).lineLimit(1).truncationMode(.middle)
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .medium))
            }
            .font(.callout).foregroundStyle(value == nil ? Color.secondary : Color.primary)
            .padding(.horizontal, 7).frame(height: 25)
        }
        .buttonStyle(DetailRowStyle())
        .accessibilityLabel(label)
        .accessibilityValue(value ?? lang.text("Use session settings"))
        .help(value.map { label + " · " + $0 } ?? label)
        .popover(isPresented: Binding(get: { showing == field }, set: { if !$0 { showing = nil } }), arrowEdge: .bottom) {
            picker(field)
        }
    }

    private func picker(_ field: Field) -> some View {
        let needsModel = field == .effort && effectiveModel == nil
        return VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(lang.text(needsModel && catalog != nil ? "Choose a model first" : field.rawValue))
                    .font(.callout.weight(.medium)).foregroundStyle(.secondary)
                Spacer()
                if loading {
                    ProgressView().controlSize(.mini)
                } else {
                    Button(action: reload) { Image(systemName: "arrow.clockwise") }
                        .buttonStyle(.plain).help(lang.text("Refresh")).accessibilityLabel(lang.text("Refresh"))
                }
            }
            .padding(.horizontal, 9).frame(height: 26)
            if field != .effort || selection.model?.requiredEffort == nil {
                choice(lang.text("Use session settings"), selected: inherited(field), detail: inheritedValue(field)) {
                    switch field {
                    case .model: selection.choose(nil)
                    case .effort: selection.effort = nil
                    case .mode: selection.mode = nil
                    }
                    showing = nil
                }
            }
            if let catalog {
                Hairline().padding(.vertical, 2)
                if field == .model || needsModel {
                    ScrollView {
                        VStack(spacing: 1) {
                            ForEach(catalog.models) { model in
                                choice(model.title, selected: model.id == selection.model?.id) {
                                    selection.choose(model)
                                    if !needsModel || model.efforts.isEmpty { showing = nil }
                                }
                                .disabled(needsModel && model.efforts.isEmpty)
                                .help(model.id)
                            }
                        }
                    }
                    .frame(height: min(280, CGFloat(catalog.models.count) * 29))
                } else if field == .effort, let model = effectiveModel, !model.efforts.isEmpty {
                    ForEach(model.efforts, id: \.self) { effort in
                        choice(effortName(effort), selected: selection.effort == effort) {
                            selection.effort = effort
                            showing = nil
                        }
                    }
                } else if field == .mode, !catalog.modes.isEmpty {
                    ForEach(catalog.modes, id: \.rawValue) { mode in
                        choice(modeName(mode), selected: selection.mode == mode) {
                            selection.mode = mode
                            showing = nil
                        }
                    }
                } else {
                    notice("No other options for this session.")
                }
            } else if !loading {
                notice(session.isAntigravityDesktop ? "Check the Antigravity connection for this folder." :
                       "Couldn’t load models from the original client.")
            }
        }
        .padding(7).frame(width: 244)
    }

    private func notice(_ text: String) -> some View {
        Text(lang.text(text)).font(.callout).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true).padding(9)
    }

    private func choice(_ title: String, selected: Bool, detail: String? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(verbatim: title).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                if let detail { Text(verbatim: detail).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                if selected { Image(systemName: "checkmark").font(.caption.weight(.semibold)) }
            }
            .padding(.horizontal, 9).frame(height: 28)
        }
        .buttonStyle(DetailRowStyle()).accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func inherited(_ field: Field) -> Bool {
        switch field {
        case .model: selection.model == nil
        case .effort: selection.effort == nil
        case .mode: selection.mode == nil
        }
    }

    private func inheritedValue(_ field: Field) -> String? {
        switch field {
        case .model: catalog?.currentModel
        case .effort: selection.model == nil ? catalog?.currentEffort.map(effortName) : nil
        case .mode: nil
        }
    }

    private func modeName(_ mode: ReplyOptions.Mode) -> String {
        lang.text(mode == .plan ? "Plan" : "Default")
    }

    private func effortName(_ effort: String) -> String {
        let labels = ["none": "None", "minimal": "Minimal", "low": "Low", "medium": "Medium", "high": "High",
                      "xhigh": "Extra high", "max": "Max", "ultra": "Ultra", "persistent": "Persistent"]
        return labels[effort].map { lang.text($0) } ?? effort
    }
}
