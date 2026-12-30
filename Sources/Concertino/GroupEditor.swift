import SwiftUI
import ConcertinoCore

enum GroupEditor: Identifiable {
    case create(String?), settings(UUID), join(UUID, String?), edit(UUID, UUID), topic(UUID)
    var roomID: UUID? {
        switch self {
        case .create: nil
        case .settings(let id), .join(let id, _), .edit(let id, _), .topic(let id): id
        }
    }
    var seed: String? {
        switch self {
        case .create(let id), .join(_, let id): id
        default: nil
        }
    }
    var id: String {
        // The identity is used only for SwiftUI presentation.
        switch self {
        case .create: "new"
        case .settings(let id): "settings-" + id.uuidString
        case .join(let id, _): "join-" + id.uuidString
        case .edit(_, let id): "member-" + id.uuidString
        case .topic(let id): "topic-" + id.uuidString
        }
    }
    var title: String {
        switch self {
        case .create: "New group"
        case .settings: "Group settings"
        case .join: "Add member"
        case .edit: "Edit member"
        case .topic: "New topic"
        }
    }
    var isNew: Bool { if case .create = self { return true }; return false }
    var isTopic: Bool { if case .topic = self { return true }; return false }
    var isMember: Bool {
        switch self {
        case .join, .edit: true
        default: false
        }
    }
}

struct MotifChoice: View {
    @AppStorage(ScoreTheme.preferenceKey) private var theme = ScoreTheme.music
    @Environment(\.appLanguage) private var lang
    @EnvironmentObject private var store: AppStore
    private let role: GroupIconRole
    private let size: CGFloat
    private let source: Source
    @ViewState private var open = false
    @ViewState private var expected = 0

    private enum Source {
        case draft(Binding<Int>)
        case saved(group: UUID, member: UUID?, index: Int)
    }

    init(index: Binding<Int>, role: GroupIconRole) {
        source = .draft(index)
        self.role = role
        size = 34
    }

    init(profile: GroupProfile, member: GroupMember? = nil, size: CGFloat) {
        source = .saved(group: profile.id, member: member?.id, index: member?.motif ?? profile.motif)
        role = member == nil ? .room : .member
        self.size = size
    }

    private var index: Int {
        switch source {
        case .draft(let value): value.wrappedValue
        case .saved(_, _, let index): index
        }
    }

    private func choose(_ slot: Int) {
        switch source {
        case .draft(let value):
            value.wrappedValue = slot
        case .saved(let group, let member, _):
            let original = expected
            guard slot != ScoreTheme.slot(original) else { return }
            Task {
                do { try await store.groups.setMotif(slot, in: group, member: member, replacing: original) }
                catch { store.alert = error.localizedDescription }
            }
        }
    }

    var body: some View {
        if role == .member && theme == .mystery && PortraitSheet.bundled == nil {
            role.mark(index, size: size)
        } else {
            picker
        }
    }

    private var picker: some View {
        Button {
            expected = index
            open.toggle()
        } label: {
            HStack(spacing: 4) {
                role.mark(index, size: size)
                if case .draft = source {
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .medium))
                        .foregroundStyle(.secondary)
                }
            }
            .frame(minWidth: 28, minHeight: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(DetailRowStyle()).help(lang.text(role == .room ? "Change group icon" : "Change member icon"))
        .accessibilityLabel(lang.text(role == .room ? "Change group icon" : "Change member icon"))
        .accessibilityValue(lang.text("Icon %@", String(ScoreTheme.slot(index) + 1)))
        .popover(isPresented: $open, arrowEdge: .bottom) {
            MotifGrid(index: Binding(get: { index }, set: choose), role: role) { open = false }
        }
    }
}

/// The same chooser edits the room and an individual member, never both.
struct MotifGrid: View {
    @Environment(\.appLanguage) private var lang
    @Binding var index: Int
    let role: GroupIconRole
    let close: () -> Void

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(48), spacing: 4), count: 4), spacing: 4) {
            ForEach(0..<ScoreTheme.count, id: \.self) { slot in
                let selected = slot == ScoreTheme.slot(index)
                Button {
                    index = slot
                    close()
                } label: {
                    role.mark(slot, size: 36)
                        .frame(width: 48, height: 48)
                        .background(selected ? Surface.selection : .clear, in: RoundedRectangle(cornerRadius: 9))
                        .contentShape(Rectangle())
                }.buttonStyle(DetailRowStyle())
                    .accessibilityLabel(lang.text("Icon %@", String(slot + 1)))
                    .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .frame(width: 204).padding(10)
    }
}

struct GroupField: View {
    @Environment(\.appLanguage) private var lang
    let prompt: String
    @Binding var value: String
    var mention = false

    var body: some View {
        HStack(spacing: 4) {
            if mention {
                Text(verbatim: "@").foregroundStyle(.secondary).accessibilityHidden(true)
            }
            TextField(lang.text(prompt), text: $value)
                .textFieldStyle(.plain).accessibilityLabel(lang.text(prompt))
        }
        .padding(.horizontal, 11).frame(height: 33)
        .background(Surface.rule, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .help(lang.text(mention ? "Name for @mentions" : prompt))
    }
}

@MainActor struct GroupEditorSheet: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.appLanguage) private var lang
    @ObservedObject var shelf: GroupShelf
    let editor: GroupEditor

    var body: some View {
        GroupEditorForm(shelf: shelf, editor: editor, store: store, language: lang)
    }
}

@MainActor private struct GroupEditorForm: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.appLanguage) private var lang
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var shelf: GroupShelf
    let editor: GroupEditor
    @ViewState private var revision: Int
    @ViewState private var joinedAfter: Int
    @ViewState private var original: GroupProfile?
    @ViewState private var profile: GroupProfile
    @ViewState private var member: GroupMember?
    @ViewState private var previousChoice: GroupMember?
    @ViewState private var topicName = ""
    @ViewState private var query = ""
    @ViewState private var saving = false
    @ViewState private var removing = false
    @ViewState private var errorKey: String?

    init(shelf: GroupShelf, editor: GroupEditor, store: AppStore, language: AppLanguage) {
        self.shelf = shelf
        self.editor = editor
        let room = editor.roomID.flatMap(shelf.room)
        let count = room?.messages.count ?? 0
        _revision = ViewState(initialValue: room?.revision ?? 0)
        _joinedAfter = ViewState(initialValue: count)
        _original = ViewState(initialValue: room?.profile)
        // Resolve a dropped session before the first measurement. Otherwise
        // the sheet opens at the full picker height and shrinks immediately.
        var initial = room?.profile ?? GroupProfile(title: "", motif: ScoreTheme.nextSlot(in: shelf.rooms.lazy.map(\.profile.motif)))
        if case .edit(_, let id) = editor {
            _member = ViewState(initialValue: room?.profile.member(id))
        } else if let seed = editor.seed {
            if let session = store.sessionsByID[seed], store.workspace.enabledAgents.contains(session.agent),
               GroupTurnDriver.canSend(session) {
                if shelf.owner(of: session.id) != nil {
                    _errorKey = ViewState(initialValue: GroupIssue.occupied.rawValue)
                } else if let directory = session.replyDirectory(), session.supportsOriginalDesktop(in: directory) {
                    if editor.isNew { initial.title = session.roots.first.map { store.tree.label($0) } ?? "" }
                    _member = ViewState(initialValue: Self.suggestion(session, directory, initial, count, language))
                }
            } else {
                _errorKey = ViewState(initialValue: GroupIssue.missing.rawValue)
            }
        }
        _profile = ViewState(initialValue: initial)
    }

    private var removalTitle: String? {
        switch editor {
        case .settings: "Delete group"
        case .edit: member == nil ? nil : "Remove member"
        default: nil
        }
    }

    // A missing source can still be removed. A stale membership cannot.
    private var blocked: String? {
        if let issue = shelf.issue { return issue.rawValue }
        if let id = editor.roomID {
            guard let room = shelf.room(id), room.revision == revision else { return "This group has changed." }
            if case .edit(_, let target) = editor, member?.id != target || room.profile.member(target) == nil {
                return "This group has changed."
            }
            if shelf.running.contains(id) || shelf.locked.contains(id) { return "This group is busy." }
            if case .join = editor, room.profile.members.count >= 24 { return "This group is full." }
        }
        return nil
    }

    private var motifChange: (member: UUID?, expected: Int, value: Int)? {
        guard let original else { return nil }
        switch editor {
        case .settings where profile.motif != original.motif && profile.sameWork(as: original):
            return (nil, original.motif, profile.motif)
        case .edit(_, let id):
            guard let member, member.id == id, let before = original.member(id),
                  member.motif != before.motif, member.sameAssignment(as: before) else { return nil }
            return (id, before.motif, member.motif)
        default: return nil
        }
    }

    private var problem: String? {
        if motifChange != nil { return shelf.issue?.rawValue }
        if let blocked { return blocked }
        if profile.title.count > 80 || topicName.count > 80 { return "Use up to 80 characters." }
        if case .topic = editor, profile.topics.contains(where: { GroupMember.key($0.title) == GroupMember.key(topicTitle) }) {
            return "This topic already exists."
        }
        guard let member else { return nil }
        if shelf.session(member, store: store) == nil { return "Session unavailable" }
        if profile.member(member.id) == nil, shelf.owner(of: member.sessionID) != nil {
            return GroupIssue.occupied.rawValue
        }
        if !GroupMember.valid(member.alias) { return "Use 1–32 letters, numbers, spaces, - or _." }
        if member.role.count > 120 { return "Use up to 120 characters for the role." }
        if profile.members.contains(where: { $0.id != member.id && GroupMember.key($0.alias) == GroupMember.key(member.alias) }) {
            return "Choose a different name for this member."
        }
        return nil
    }

    private var topicTitle: String { topicName.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canSave: Bool {
        guard !saving, !removing, shelf.ready, problem == nil else { return false }
        if case .topic = editor { return !topicTitle.isEmpty }
        if editor.isMember || editor.seed != nil { guard member != nil else { return false } }
        return !profile.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    private var saveTitle: String {
        switch editor {
        case .create, .topic: "Create"
        case .join: "Add member"
        default: "Save"
        }
    }

    private func choose(_ session: Session, directory: String) {
        guard let latest = store.sessionsByID[session.id], store.workspace.enabledAgents.contains(latest.agent),
              latest.projectID == session.projectID, latest.codexProjectID == session.codexProjectID,
              latest.supportsOriginalDesktop(in: directory) else {
            errorKey = GroupIssue.missing.rawValue
            return
        }
        guard shelf.owner(of: latest.id) == nil else {
            errorKey = GroupIssue.occupied.rawValue
            return
        }
        if editor.isNew, profile.title.isEmpty { profile.title = store.tree.label(directory) }
        var choice = Self.suggestion(latest, directory, profile, joinedAfter, lang)
        if let previousChoice, previousChoice.sessionID == latest.id {
            choice.alias = previousChoice.alias
            choice.role = previousChoice.role
            choice.motif = previousChoice.motif
            if previousChoice.participation != .smart { choice.participation = previousChoice.participation }
        }
        member = choice
        previousChoice = nil
        errorKey = nil
    }

    private static func suggestion(_ session: Session, _ directory: String, _ profile: GroupProfile,
                                   _ joinedAfter: Int, _ lang: AppLanguage) -> GroupMember {
        let motif = ScoreTheme.nextSlot(in: profile.members.lazy.map(\.motif))
        let name = GroupMember.suggested(session.displayTitle(in: lang), agent: session.agent,
                                         excluding: profile.members.map(\.alias))
        var next = GroupMember(session: session, directory: directory, alias: name, role: "", motif: motif,
                               participation: .smart, joinedAfter: joinedAfter)
        if profile.usesAnotherProject(next) { next.participation = .named }
        return next
    }

    private func apply(deleting: Bool = false) {
        guard !saving, shelf.ready, deleting ? (removalTitle != nil && blocked == nil) : canSave else { return }
        let icon = deleting ? nil : motifChange
        saving = true
        errorKey = nil
        Task {
            defer { saving = false }
            do {
                if let icon {
                    try await shelf.setMotif(icon.value, in: profile.id, member: icon.member, replacing: icon.expected)
                    dismiss()
                    return
                }
                if deleting, case .settings = editor {
                    try await shelf.delete(profile.id, revision: revision)
                    dismiss()
                    if store.route == .groups(profile.id) { store.select(.groups(nil)) }
                    return
                }
                var next = profile
                next.title = next.title.trimmingCharacters(in: .whitespacesAndNewlines)
                if let member {
                    if deleting {
                        next.members.removeAll { $0.id == member.id }
                    } else {
                        guard shelf.session(member, store: store) != nil else { throw GroupIssue.missing }
                        next.set(member)
                    }
                }
                var topic: GroupTopic?
                if case .topic = editor {
                    let created = GroupTopic(topicTitle)
                    next.topics.append(created)
                    topic = created
                }
                try await shelf.save(next, revision: revision)
                if let topic { shelf.lastTopic[next.id] = topic.id }
                dismiss()
                if store.route != .groups(next.id) || !store.trail.isEmpty { store.select(.groups(next.id)) }
            } catch { errorKey = error.localizedDescription }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 16) {
                Text(lang.text(editor.title)).font(AppTypography.dialogTitle).fixedSize()
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                if editor.isMember || editor.isTopic {
                    Text(verbatim: profile.title).lineLimit(1).foregroundStyle(.secondary)
                        .help(profile.title)
                }
            }
            Group {
                switch editor {
                case .create, .settings: groupOptions
                case .join, .edit: memberOptions
                case .topic: GroupField(prompt: "Topic name", value: $topicName)
                }
            }
            .disabled(saving)
            if !saving, let key = problem ?? errorKey {
                Text(lang.text(key)).foregroundStyle(.red).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            actions
        }
        .padding(.horizontal, 22).padding(.vertical, 20).frame(width: 472)
        .interactiveDismissDisabled(saving)
        .alert(lang.text(editor.isMember ? "Remove member?" : "Delete this group?"), isPresented: $removing) {
            Button(lang.text("Cancel"), role: .cancel) {}.keyboardShortcut(.defaultAction)
            if let removalTitle {
                Button(lang.text(removalTitle), role: .destructive) { apply(deleting: true) }
            }
        } message: {
            Text(lang.text(editor.isMember
                ? "The original session and past group replies will stay in place."
                : "Group messages will be deleted from this Mac. Original sessions will stay in place."))
        }
    }

    private var actions: some View {
        HStack(spacing: 8) {
            if let removalTitle {
                Button(role: .destructive) { removing = true } label: {
                    Text(lang.text(removalTitle)).foregroundStyle(.red)
                }
                .buttonStyle(InlineActionStyle(inset: 8, minimumHeight: 30))
                .padding(.leading, -8)
                .disabled(!shelf.ready || blocked != nil)
            }
            Spacer()
            Button(lang.text("Cancel")) { dismiss() }
                .buttonStyle(InlineActionStyle(inset: 12, minimumHeight: 30))
                .keyboardShortcut(.cancelAction)
            if member != nil || (!editor.isMember && editor.seed == nil) {
                Button(lang.text(saveTitle)) { apply() }
                    .buttonStyle(InlineActionStyle(appearance: .primary, inset: 16))
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canSave)
            }
        }
        .disabled(saving)
    }

    @ViewBuilder private var groupOptions: some View {
        HStack(spacing: 12) {
            MotifChoice(index: $profile.motif, role: .room)
            GroupField(prompt: "Group name", value: $profile.title)
        }
        Toggle(lang.text("Suggest a member from the message"), isOn: $profile.smart)
            .toggleStyle(AppSwitchStyle(labeled: true))
        if editor.seed != nil && (member != nil || errorKey == nil) {
            Hairline()
            memberOptions
        } else if case .settings = editor, let members = shelf.room(profile.id)?.profile.members, !members.isEmpty {
            Hairline()
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(members) { memberRow($0) }
                }
            }
            .frame(height: CGFloat(min(7, members.count) * 38 - 2))
            .compactScroller()
            .disabled(profile != original || removing)
        }
    }

    private func memberRow(_ person: GroupMember) -> some View {
        let edit = lang.text("Edit member") + " · " + person.alias
        return HStack(spacing: 4) {
            Button { store.groupEditor = .edit(profile.id, person.id) } label: {
                HStack(spacing: 8) {
                    PlayerFace(person.motif, size: 22)
                    Text(verbatim: person.alias).lineLimit(1)
                    AgentIcon(agent: person.agent, size: .inline)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 6).frame(height: 36).contentShape(Rectangle())
            }
            .buttonStyle(DetailRowStyle())
            .accessibilityLabel(edit + " · " + person.agent.name).help(edit)
            if let session = shelf.session(person, store: store) {
                let open = lang.text("Open original session")
                HeaderIconButton {
                    dismiss()
                    store.openInLibrary(session.id, rememberRoute: true)
                } label: { Image(systemName: "arrow.up.right") }
                .accessibilityLabel(open + " · " + person.alias)
                .help(open + " · " + session.displayTitle(in: lang))
            }
        }
    }

    @ViewBuilder private var memberOptions: some View {
        if let binding = Binding($member) {
            let current = binding.wrappedValue
            let cross = profile.usesAnotherProject(current)
            source(current, cross: cross)
            HStack(alignment: .top, spacing: 12) {
                MotifChoice(index: binding.motif, role: .member)
                VStack(spacing: 10) {
                    GroupField(prompt: "Member name", value: binding.alias, mention: true)
                    GroupField(prompt: "Role or speciality", value: binding.role)
                }
            }
            HStack(spacing: 8) {
                Text(lang.text("Participation"))
                Spacer(minLength: 0)
                ChartModePicker(selection: binding.participation,
                                modes: GroupMember.Participation.allCases.filter { !cross || $0 != .smart },
                                label: lang.text("Participation"), title: { lang.text($0.title) })
                    .padding(.trailing, -6)
            }
        } else if blocked == nil && (editor.seed == nil || errorKey == nil) {
            GroupSessionChoices(shelf: shelf, query: $query, seed: editor.seed, choose: choose)
                .onChange(of: query) { errorKey = nil }
        }
    }

    private func source(_ current: GroupMember, cross: Bool) -> some View {
        let session = shelf.session(current, store: store)
        let title = session?.displayTitle(in: lang)
        let project = store.projectLabel(for: current.directory)
        let original = profile.member(current.id)
        let multiple = session.map { $0.replyDirectory() == nil && $0.roots.count > 1 } ?? false
        let showTitle = original != nil && original?.alias != title && !multiple
        let sourceLabel = showTitle ? title ?? project : project
        return HStack(spacing: 8) {
            HStack(spacing: 8) {
                AgentIcon(agent: current.agent)
                Text(verbatim: sourceLabel).lineLimit(1).truncationMode(.middle)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel([current.agent.name, title, project].compactMap { $0 }.joined(separator: ", "))
            .help([session?.clientName ?? current.agent.name, title, displayPath(current.directory)]
                .compactMap { $0 }.joined(separator: "\n"))
            if cross {
                Text(lang.text("Different project")).font(.callout).fixedSize()
                    .help(lang.text("Different project. Mention this member explicitly. Only this request and your selected quote will be shared."))
            }
            Spacer(minLength: 0)
            if original == nil && (editor.seed == nil || multiple) {
                Button(lang.text("Choose another")) {
                    if editor.isNew && profile.title == store.tree.label(current.directory) { profile.title = "" }
                    previousChoice = current
                    member = nil
                    errorKey = nil
                }
                .buttonStyle(InlineActionStyle(inset: 8))
                .padding(.trailing, -8).fixedSize()
            }
        }
    }
}

private struct GroupSessionChoices: View {
    @Environment(\.appLanguage) private var lang
    @EnvironmentObject private var store: AppStore
    @ObservedObject var shelf: GroupShelf
    @Binding var query: String
    let seed: String?
    var choose: (Session, String) -> Void
    @FocusState private var searching: Bool
    @ViewState private var options: [Choice] = []

    private struct Choice: Identifiable {
        let session: Session
        let directory: String
        let project: String
        var id: String { session.id + "/" + directory }
        var detail: String?
    }

    private var occupied: Set<String> {
        Set(shelf.rooms.flatMap { $0.profile.members.map(\.sessionID) })
    }

    private var matches: [Choice] {
        let keyword = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { return options }
        return options.filter {
            $0.session.displayTitle(in: lang).localizedCaseInsensitiveContains(keyword) ||
                $0.project.localizedCaseInsensitiveContains(keyword) ||
                $0.directory.localizedCaseInsensitiveContains(keyword)
        }
    }

    private func choices() -> [Choice] {
        let taken = occupied
        let enabled = store.workspace.enabledAgents
        let sessions = store.sessionsByID.values.filter {
            (seed == nil || seed == $0.id) && !taken.contains($0.id) && enabled.contains($0.agent) &&
                GroupTurnDriver.canSend($0)
        }.sorted { $0.updated == $1.updated ? $0.id < $1.id : $0.updated > $1.updated }
        var rows: [Choice] = []
        var groups: [[String]: [Int]] = [:]
        for session in sessions {
            let paths = session.replyDirectory().map { [$0] } ?? Array(Set(session.roots)).sorted()
            for path in paths where session.supportsOriginalDesktop(in: path) {
                let project = paths.count == 1 ? store.treeLabel(path) : store.projectLabel(for: path)
                let key = [session.agent.rawValue, session.displayTitle(in: lang), project]
                groups[key, default: []].append(rows.count)
                rows.append(Choice(session: session, directory: path, project: project))
            }
        }
        // Keep unique rows quiet. Only disambiguate genuinely identical labels.
        for indices in groups.values where indices.count > 1 {
            let times = Dictionary(grouping: indices) { lang.timestamp(rows[$0].session.updated) }
            for (time, matching) in times {
                for i in matching {
                    rows[i].detail = matching.count == 1 ? time : String(rows[i].session.uuid.suffix(8))
                }
            }
        }
        return rows
    }

    var body: some View {
        let visible = matches
        if seed == nil {
            let search = "Search project or session"
            LibrarySearchField(label: search, prompt: search, text: $query, focused: $searching)
                .onAppear { searching = true }
                .onSubmit {
                    if visible.count == 1, let choice = visible.first { choose(choice.session, choice.directory) }
                }
        } else if let session = visible.first?.session {
            HStack(spacing: 8) {
                AgentIcon(agent: session.agent)
                Text(verbatim: session.displayTitle(in: lang)).lineLimit(1)
            }
        }
        ScrollView {
            LazyVStack(spacing: 2) {
                if visible.isEmpty {
                    Text(lang.text(query.isEmpty ? "No available sessions" : "No matching sessions"))
                        .foregroundStyle(.secondary).padding(.vertical, 8)
                }
                ForEach(visible) { row($0) }
            }
        }
        .frame(height: CGFloat(min(7, max(1, options.count)) * 38 - 2))
        .compactScroller()
        .onChange(of: store.libraryRevision, initial: true) { _, _ in options = choices() }
        .onChange(of: occupied) { options = choices() }
        .onChange(of: store.workspace.enabledAgents) { options = choices() }
    }

    private func row(_ choice: Choice) -> some View {
        let session = choice.session
        let title = session.displayTitle(in: lang)
        let detail = choice.detail
        return Button { choose(session, choice.directory) } label: {
            HStack(spacing: 10) {
                if seed == nil {
                    AgentIcon(agent: session.agent)
                    Text(verbatim: title).lineLimit(1)
                    Spacer(minLength: 0)
                    if let detail { Text(verbatim: detail).font(.caption).foregroundStyle(.secondary).fixedSize() }
                    Text(verbatim: choice.project).lineLimit(1).truncationMode(.middle)
                        .font(.callout).foregroundStyle(.secondary)
                        .frame(maxWidth: 150, alignment: .trailing).fixedSize(horizontal: true, vertical: false)
                } else {
                    ProjectFolderGlyph(side: 16).foregroundStyle(.secondary)
                    Text(verbatim: choice.project).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                }
            }
            .padding(.horizontal, 10).frame(height: 36).contentShape(Rectangle())
        }
        .buttonStyle(DetailRowStyle())
        .help([session.clientName, title, displayPath(choice.directory), detail].compactMap { $0 }.joined(separator: "\n"))
        .accessibilityLabel([title, session.clientName, choice.project, detail].compactMap { $0 }.joined(separator: ", "))
    }
}
