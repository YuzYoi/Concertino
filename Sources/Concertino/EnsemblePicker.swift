import ConcertinoCore
import SwiftUI

private struct ChoiceRow<Icon: View>: View {
    let title: String
    var detail: String?
    var wraps = false
    var checked = false
    let action: () -> Void
    @ViewBuilder let icon: () -> Icon

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                icon().frame(width: 17)
                Text(verbatim: title).lineLimit(wraps ? 2 : 1).multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 2)
                if let detail { Text(verbatim: detail).font(.callout).foregroundStyle(.secondary).fixedSize() }
                Image(systemName: "checkmark").font(.callout).opacity(checked ? 1 : 0)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 9).padding(.vertical, wraps ? 6 : 0).frame(minHeight: 30)
        }
        .buttonStyle(DetailRowStyle())
        .accessibilityAddTraits(checked ? .isSelected : [])
    }
}

struct DesignerPicker: View {
    @Environment(\.appLanguage) private var lang
    @ObservedObject var coordinator: EnsembleStore
    let agent: Agent
    let automatic: Agent
    @ViewState private var showing = false

    var body: some View {
        Button { showing.toggle() } label: {
            EnsembleMenuLabel(title: agent.name, agent: agent)
        }
        .buttonStyle(InlineActionStyle(inset: 4, minimumHeight: 26, presented: showing))
        .accessibilityLabel(EnsembleRole.designer.rawValue).accessibilityValue(agent.name)
        .help(lang.text("The Designer receives your request and coordinates the work."))
        .popover(isPresented: $showing, arrowEdge: .bottom) {
            DesignerChoices(coordinator: coordinator, automatic: automatic) { showing = false }
        }
        .onChange(of: coordinator.path) { showing = false }
    }
}

struct DesignerChoices: View {
    @Environment(\.appLanguage) private var lang
    @ObservedObject var coordinator: EnsembleStore
    let automatic: Agent
    let dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: EnsembleRole.designer.rawValue).font(.caption).foregroundStyle(.secondary)
                .padding(.horizontal, 9).padding(.top, 4)
            ChoiceRow(title: lang.text("Automatic"), detail: automatic.name, checked: coordinator.chosenDesigner == nil) {
                dismiss()
                if coordinator.chosenDesigner != nil { coordinator.chooseDesigner(nil) }
            } icon: { Image(systemName: "wand.and.stars").foregroundStyle(.secondary) }
            Divider()
            VStack(spacing: 0) {
                ForEach(Agent.allCases, id: \.self) { option in
                    ChoiceRow(title: option.name, checked: coordinator.chosenDesigner == option) {
                        dismiss()
                        if option != coordinator.chosenDesigner { coordinator.chooseDesigner(option) }
                    } icon: { AgentIcon(agent: option, size: .inline) }
                }
            }
        }
        .frame(width: 236).padding(6)
    }
}

struct DesignerConversationPicker: View {
    @Environment(\.appLanguage) private var lang
    @ObservedObject var coordinator: EnsembleStore
    let agent: Agent
    let title: String
    let sessions: [Session]
    @ViewState private var showing = false

    var body: some View {
        Button { showing.toggle() } label: { EnsembleMenuLabel(title: title) }
            .buttonStyle(InlineActionStyle(inset: 4, minimumHeight: 26, presented: showing))
            .accessibilityLabel(lang.text("Session")).accessibilityValue(title)
            .help(title)
            .popover(isPresented: $showing, arrowEdge: .bottom) {
                DesignerConversationChoices(coordinator: coordinator, agent: agent, sessions: sessions) { showing = false }
            }
            .onChange(of: agent) { showing = false }
            .onChange(of: coordinator.path) { showing = false }
    }
}

struct DesignerConversationChoices: View {
    @Environment(\.appLanguage) private var lang
    @ObservedObject var coordinator: EnsembleStore
    let agent: Agent
    let sessions: [Session]
    let dismiss: () -> Void
    @ViewState private var search = ""

    var body: some View {
        let matches = search.isEmpty ? sessions : sessions.filter {
            $0.displayTitle(in: lang).localizedCaseInsensitiveContains(search)
        }
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                AgentIcon(agent: agent, size: .inline)
                Text(verbatim: agent.name)
            }
            .font(.callout).foregroundStyle(.secondary).padding(.horizontal, 9).padding(.top, 4)
            ChoiceRow(title: lang.text("New conversation"), checked: coordinator.selectedSession == nil) {
                dismiss()
                if coordinator.selectedSession != nil { coordinator.chooseDesigner(agent) }
            } icon: { Image(systemName: "plus").foregroundStyle(.secondary) }
            if !sessions.isEmpty {
                Divider()
                if sessions.count > 8 {
                    TextField(lang.text("Search titles"), text: $search).textFieldStyle(FormFieldStyle())
                        .padding(.horizontal, 6)
                }
                ViewThatFits(in: .vertical) {
                    if matches.count <= 8 { options(matches).fixedSize(horizontal: false, vertical: true) }
                    ScrollView { options(matches) }.frame(height: 240)
                }.frame(maxHeight: 240, alignment: .top)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(width: 314).padding(6)
    }

    private func options(_ matches: [Session]) -> some View {
        LazyVStack(spacing: 0) {
            if matches.isEmpty {
                Text(lang.text("No matching sessions")).foregroundStyle(.secondary).frame(height: 30)
            }
            ForEach(matches) { session in
                let title = session.displayTitle(in: lang)
                ChoiceRow(title: title, wraps: true, checked: coordinator.selectedSession == session.id) {
                    dismiss()
                    coordinator.chooseDesigner(agent, session: session)
                } icon: { Image(systemName: "bubble.left").foregroundStyle(.secondary) }
                .help(title)
            }
        }
    }
}
