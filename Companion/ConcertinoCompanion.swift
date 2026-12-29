import AVFoundation
import SwiftUI
import UIKit
import VisionKit

@main struct ConcertinoCompanion: App {
    var body: some Scene { WindowGroup { CompanionView() } }
}

struct ConcertinoSymbol: View {
    var body: some View {
        Image("Score").renderingMode(.template).resizable().scaledToFit().accessibilityHidden(true)
    }
}

/// Resolve only the surfaces, leaving native controls and semantic colors intact.
struct PhonePage: DynamicProperty {
    @Environment(\.pageIvory) var ivory
    @Environment(\.colorScheme) private var scheme

    var canvas: Color { ivory ? PagePalette.color(.canvas, dark: scheme == .dark) : Color(uiColor: .systemBackground) }
    var panel: Color { ivory ? PagePalette.color(.panel, dark: scheme == .dark) : Color(uiColor: .systemBackground) }
    var row: Color? { ivory ? .clear : nil }
}

extension View {
    func phonePanel(_ page: PhonePage) -> some View {
        scrollContentBackground(page.ivory ? .hidden : .automatic)
            .background { if page.ivory { page.panel.ignoresSafeArea() } }
    }
}

struct PrivateContent: ViewModifier {
    @Environment(\.scenePhase) private var scene
    var page = PhonePage()

    func body(content: Content) -> some View {
        content.privacySensitive().accessibilityHidden(scene != .active)
            .overlay {
                if scene != .active {
                    page.canvas.ignoresSafeArea()
                        .overlay { ConcertinoSymbol().frame(width: 46).foregroundStyle(.secondary) }
                }
            }
    }
}

private struct PrimaryAction: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.headline.weight(.regular))
            .frame(maxWidth: .infinity, minHeight: 36)
            .padding(.horizontal, 18).padding(.vertical, 9)
            .foregroundStyle(Color(uiColor: .systemBackground))
            .background(Color(uiColor: .label), in: Capsule())
            .contentShape(Capsule())
            .opacity(enabled ? (configuration.isPressed ? 0.74 : 1) : 0.35)
    }
}

private struct PairingMark: View {
    var body: some View {
        ZStack {
            Image(systemName: "macbook")
                .font(.system(size: 108, weight: .thin))
                .overlay { ConcertinoSymbol().frame(height: 54).offset(y: -4) }
                .offset(x: -11)
            Image(systemName: "iphone.gen3")
                .font(.system(size: 61, weight: .light))
                .background { RoundedRectangle(cornerRadius: 10).fill(Color(uiColor: .systemBackground)).padding(-4) }
                .overlay { Image(systemName: "viewfinder").font(.system(size: 17, weight: .regular)) }
                .offset(x: 59, y: 23)
        }
        .frame(height: 136)
        .accessibilityHidden(true)
    }
}

private struct CompanionView: View {
    @StateObject private var client = RemoteClient()
    @StateObject private var desk = PhoneWorkspace()
    @Environment(\.scenePhase) private var scene
    @State private var managing = false
    @State private var scanAfterDismiss = false
    @State private var scanning = false
    @State private var askingCamera = false
    @State private var cameraIssue = false
    @State private var pairing = false

    private struct Link: Equatable {
        let id: UUID?
        let online: Bool
        let foreground: Bool
    }

    var body: some View {
        let link = Link(id: client.activeID, online: client.online, foreground: scene != .background)
        Group {
            if !pairing, let id = client.activeID, desk.peer == id,
               let peer = client.peers.first(where: { $0.id == id }) {
                PhoneLibrary(mac: peer, manage: { managing = true }).id(id)
            } else {
                welcome
            }
        }
        .modifier(PrivateContent())
        .sheet(isPresented: $managing, onDismiss: {
            if scanAfterDismiss { scanAfterDismiss = false; requestCamera() }
        }) {
            MacList { scanAfterDismiss = true; managing = false }
                .modifier(PrivateContent())
        }
        .sheet(item: $desk.approval) { item in
            if client.online, item.key == desk.current, item.key.peer == client.activeID, desk.approval?.id == item.id {
                ApprovalSheet(item: item).modifier(PrivateContent())
            }
        }
        .fullScreenCover(isPresented: $scanning) {
            scanner.modifier(PrivateContent())
        }
        .alert("Camera unavailable", isPresented: $cameraIssue) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Allow camera access in Settings and use an iPhone that supports live QR scanning.")
        }
        .environmentObject(client).environmentObject(desk)
        .environment(\.colorAgentIcons, desk.design?.colored ?? desk.library?.colorAgentIcons ?? false)
        .environment(\.colorGroupAvatars, desk.design?.coloredAvatars ?? desk.design?.colored ?? desk.library?.colorAgentIcons ?? false)
        .environment(\.pageIvory, desk.design?.ivory == true)
        .environment(\.scoreTheme, desk.design.map { $0.theme == .mystery ? .mystery : .music }
            ?? (desk.library?.theme == .mystery ? .mystery : .music))
        .preferredColorScheme(desk.design?.appearance.scheme)
        .environment(\.openURL, OpenURLAction { _ in .discarded })
        .tint(Color(uiColor: .label))
        .onChange(of: scene, initial: true) { _, phase in
            if phase == .active { client.start() }
            if phase == .background {
                scanning = false
                askingCamera = false
                pairing = false
                desk.bind(client, active: false)
                client.pause()
            }
        }
        .onChange(of: client.online) { _, online in
            if online { pairing = false }
            desk.bind(client, active: scene != .background)
        }
        .onChange(of: client.activeID) { _, id in if id != nil { pairing = false } }
        .task(id: link) {
            guard !Task.isCancelled else { return }
            desk.bind(client, active: link.foreground)
            if link.foreground && link.online { await desk.monitor() }
        }
    }

    private var welcome: some View {
        GeometryReader { size in
            ScrollView {
                VStack(spacing: 16) {
                    Spacer(minLength: 10)
                    if pairing, let code = client.code {
                        Text("Check both screens").font(.title2)
                        Text(verbatim: code)
                            .font(.system(size: 46, design: .rounded).monospacedDigit())
                            .tracking(4).lineLimit(1).minimumScaleFactor(0.55)
                            .accessibilityLabel(Text(verbatim: code.map(String.init).joined(separator: " ")))
                        Text("Approve on your Mac only if both codes match.")
                            .foregroundStyle(.secondary)
                    } else {
                        PairingMark()
                        Text("Connect your Mac").font(.largeTitle).padding(.top, 8)
                        if let issue = client.issue {
                            Text(LocalizedStringKey(issue)).foregroundStyle(.secondary)
                        } else if pairing {
                            ProgressView("Connecting to your Mac…")
                        } else {
                            Text("On the same Wi-Fi, open Concertino on your Mac and go to Settings → Remote access.")
                                .foregroundStyle(.secondary).lineSpacing(3)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Spacer(minLength: 22)
                    if client.issue == "Device storage is unavailable." {
                        Button("Try again") { client.start() }.buttonStyle(PrimaryAction())
                    } else if !pairing || client.issue != nil {
                        Button(action: requestCamera) {
                            Label("Scan Mac’s QR code", systemImage: "qrcode.viewfinder")
                        }
                        .buttonStyle(PrimaryAction())
                        .disabled(askingCamera)
                    }
                    if pairing {
                        Button("Cancel", role: .cancel) { pairing = false; client.cancelOffer() }
                            .frame(minHeight: 44)
                    } else if !client.peers.isEmpty {
                        Button("Choose a Mac") { managing = true }.frame(minHeight: 44)
                    }
                }
                .multilineTextAlignment(.center)
                .frame(maxWidth: 374, minHeight: max(0, size.size.height - 60))
                .padding(.horizontal, 27).padding(.top, 30).padding(.bottom, 30)
                .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    private func requestCamera() {
        guard !askingCamera, scene == .active else { return }
        askingCamera = true
        Task {
            let granted = await AVCaptureDevice.requestAccess(for: .video)
            guard askingCamera else { return }
            askingCamera = false
            guard granted, DataScannerViewController.isSupported, DataScannerViewController.isAvailable else {
                cameraIssue = true
                return
            }
            scanning = true
        }
    }

    private var scanner: some View {
        ZStack(alignment: .top) {
            CodeScanner { value in
                guard scanning else { return }
                scanning = false
                guard scene == .active else { return }
                guard let value else { cameraIssue = true; return }
                pairing = true
                desk.bind(client, active: false)
                client.pair(value, name: UIDevice.current.model)
            }
            .ignoresSafeArea()
            HStack {
                Text("Point the camera at your Mac’s code.")
                Spacer()
                Button("Cancel") { scanning = false }.buttonStyle(.plain)
                    .frame(minHeight: 44)
            }
            .foregroundStyle(.white).padding(.horizontal, 20).padding(.vertical, 8)
            .background(.black.opacity(0.65))
        }
    }
}

private struct MacList: View {
    var page = PhonePage()
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var client: RemoteClient
    @EnvironmentObject private var desk: PhoneWorkspace
    @State private var forgetting: RemotePeer?
    let scan: () -> Void

    var body: some View {
        NavigationStack {
            List {
                ForEach(client.peers) { peer in
                    HStack {
                        Button {
                            client.connect(peer.id)
                            dismiss()
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "desktopcomputer")
                                Text(verbatim: peer.name).lineLimit(2).foregroundStyle(.primary)
                                Spacer()
                                if client.activeID == peer.id { Image(systemName: "checkmark") }
                            }
                            .frame(minHeight: 40).contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
                        .accessibilityAddTraits(peer.id == client.activeID ? .isSelected : [])
                        Menu {
                            Button("Forget this Mac", systemImage: "trash", role: .destructive) { forgetting = peer }
                        } label: {
                            Image(systemName: "ellipsis").frame(width: 44, height: 44)
                        }
                        .accessibilityLabel("Mac options")
                    }
                    .listRowBackground(page.row)
                }
                Button(action: scan) { Label("Pair another Mac", systemImage: "qrcode.viewfinder") }
                    .frame(minHeight: 40).listRowBackground(page.row)
                if desk.storageIssue { StorageWarning().listRowBackground(page.row) }
            }
            .phonePanel(page)
            .navigationTitle("Paired Macs")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done", systemImage: "xmark") { dismiss() }.labelStyle(.iconOnly) } }
            .confirmationDialog("Forget this Mac?", isPresented: Binding(
                get: { forgetting != nil }, set: { if !$0 { forgetting = nil } }
            ), titleVisibility: .visible, presenting: forgetting) { peer in
                Button("Forget this Mac", role: .destructive) { desk.forget(peer.id) }
                Button("Cancel", role: .cancel) {}
            } message: { peer in
                Text("This removes \(peer.name) and its drafts from this iPhone. Work on the Mac may continue.")
            }
        }
        .presentationDetents([.medium, .large])
    }
}

private struct StorageWarning: View {
    @EnvironmentObject private var desk: PhoneWorkspace

    var body: some View {
        Button(action: desk.restoreDrafts) {
            Label("Drafts unavailable. Tap to retry.", systemImage: "exclamationmark.triangle")
        }
        .font(.footnote).foregroundStyle(.orange)
    }
}


extension RemoteProblem {
    var message: String {
        switch self {
        case .locked: String(localized: "Unlock your Mac to continue.")
        case .notFound: String(localized: "This conversation is no longer available on the Mac.")
        case .stale: String(localized: "This has changed on the Mac. Open the latest version.")
        case .offline: String(localized: "Check that Concertino and the original app are available on your Mac.")
        case .busy: String(localized: "This conversation is busy. Wait for the current reply.")
        case .tooLong: String(localized: "This message is too long. Send a shorter message.")
        case .failed: String(localized: "The Mac couldn’t finish this request.")
        case .invalid: String(localized: "The Mac couldn’t use this request. Check your message.")
        case .noMember: String(localized: "Mention an available group member with @.")
        case .readOnly: String(localized: "Sending is disabled on your Mac.")
        case .interrupted: String(localized: "Interrupted. Check the conversation on your Mac before sending again.")
        case .unknown: String(localized: "Delivery is unconfirmed. Check your Mac before sending again.")
        case .limited: String(localized: "The Mac has reached its limit. Try again later.")
        }
    }
}

private extension RemoteRoom {
    func displayName(in area: String?) -> String {
        guard kind == .group, let area, area != title else { return title }
        return isMain == true ? area : area + " · " + title
    }

    @ViewBuilder func mark(side: CGFloat, groupMotif: Int? = nil) -> some View {
        if kind == .group, let motif = groupMotif ?? motif, (0..<ScoreDrawing.count).contains(motif) {
            RoomMark(index: motif, size: side)
        } else if kind == .group {
            Image(systemName: "person.2").font(.system(size: side * 0.69, weight: .medium))
                .frame(width: side, height: side)
        } else {
            AgentMark(agent: clientName, side: side)
        }
    }

    var clientName: String {
        switch kind {
        case .codex: "Codex"
        case .antigravity: "Antigravity"
        case .group: String(localized: "Group")
        }
    }
}

struct AgentMark: View {
    @Environment(\.colorAgentIcons) private var colored
    let agent: String
    let side: CGFloat

    var body: some View {
        let rendered = WorkspaceSymbol.artwork(antigravity: agent == "Antigravity", in: side)
        Image(colored ? "Brand" + agent : agent)
            .renderingMode(colored ? .original : .template)
            .resizable().scaledToFit().frame(width: rendered, height: rendered)
            .frame(width: side, height: side).accessibilityHidden(true)
    }
}

private enum InboxFilter: CaseIterable {
    case all, groups, review, running, drafts

    var label: LocalizedStringKey {
        switch self {
        case .all: "All chats"
        case .groups: "Groups"
        case .review: "Needs review"
        case .running: "In progress"
        case .drafts: "Drafts"
        }
    }
}

private extension InboxEntry {
    func included(in filter: InboxFilter, matching search: String) -> Bool {
        switch filter {
        case .all: break
        case .groups: if room.kind != .group { return false }
        case .review: if !needsAttention { return false }
        case .running: if !working { return false }
        case .drafts: if !draft { return false }
        }
        return search.isEmpty || room.title.localizedStandardContains(search)
            || space.localizedStandardContains(search) || room.clientName.localizedStandardContains(search)
            || room.preview?.localizedStandardContains(search) == true
            || note?.draft.localizedStandardContains(search) == true
    }
}

private extension View {
    @ViewBuilder func transcriptAnchor() -> some View {
        if #available(iOS 18, *) {
            defaultScrollAnchor(.bottom).defaultScrollAnchor(.top, for: .alignment)
        } else {
            defaultScrollAnchor(.bottom)
        }
    }

    func readingEdge(_ paper: Color) -> some View {
        background {
            paper.overlay(alignment: .top) {
                LinearGradient(colors: [paper.opacity(0), paper], startPoint: .top, endPoint: .bottom)
                    .frame(height: 18).offset(y: -18)
            }
            .ignoresSafeArea(edges: .bottom)
            .allowsHitTesting(false)
        }
    }

    @ViewBuilder func floatingControl(_ active: Bool = true) -> some View {
        if #available(iOS 26.0, *) {
            glassEffect(.regular.interactive(active), in: .capsule)
        } else {
            background(.regularMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(.primary.opacity(0.09), lineWidth: 0.5).allowsHitTesting(false))
        }
    }
}

/// Keep the visible control compact without shrinking the hit target.
private struct PhoneControl: View {
    static let diameter: CGFloat = 40
    let symbol: String
    var size: CGFloat = 18

    var body: some View {
        Image(systemName: symbol).font(.system(size: size, weight: .regular))
            // The pencil extends past the square. Align the visible square to the disk.
            .offset(symbol == WorkspaceSymbol.compose ? CGSize(width: -0.5, height: -0.8) : .zero)
            .frame(width: Self.diameter, height: Self.diameter).floatingControl()
            .frame(width: 44, height: 44).contentShape(Rectangle())
    }
}

private enum InboxLayout {
    static let inset: CGFloat = 20
    static let mark: CGFloat = 28
    static let gap: CGFloat = 12
    static let reviewLabel = Text("Review plan").font(.subheadline)
}

private struct InboxRow: View {
    @Environment(\.dynamicTypeSize) private var size
    let item: InboxEntry

    private var room: RemoteRoom { item.room }
    private var compact: Bool { size.isAccessibilitySize }

    var body: some View {
        HStack(alignment: .top, spacing: InboxLayout.gap) {
            if !compact {
                room.mark(side: room.kind == .group ? 27 : 26)
                    .frame(width: InboxLayout.mark, height: 42)
                    .accessibilityLabel(Text(verbatim: room.clientName))
            }
            VStack(alignment: .leading, spacing: 4) {
                let title = Text(verbatim: room.displayName(in: item.space)).font(.body)
                if compact {
                    title
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) { clientLabel; detail }
                        VStack(alignment: .leading, spacing: 4) { clientLabel; detail }
                    }
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        title.lineLimit(1)
                        Spacer(minLength: 0)
                        detail.fixedSize()
                    }
                }
                summary.font(.subheadline).foregroundStyle(.primary.opacity(0.64)).lineSpacing(1)
                    .lineLimit(compact ? 3 : 2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .multilineTextAlignment(.leading)
        .padding(.vertical, 11)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var clientLabel: some View {
        HStack(spacing: 6) {
            room.mark(side: 22)
            Text(verbatim: room.clientName).font(.footnote).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var detail: some View {
        Group {
            if item.check {
                Text("Check delivery").foregroundStyle(.blue)
            } else if item.review {
                // Reserve space on the title line only. The button has its own hit target.
                if !compact { InboxLayout.reviewLabel.frame(minWidth: 44).hidden().accessibilityHidden(true) }
            } else if item.working {
                Label("In progress", systemImage: "waveform").foregroundStyle(.blue)
            } else if let updated = item.date {
                if Calendar.current.isDateInToday(updated) { Text(updated, style: .time) }
                else { Text(updated, format: .dateTime.month(.abbreviated).day()) }
            }
        }
        .font(.footnote).foregroundStyle(.secondary)
    }

    private var summary: Text {
        if item.draft, let draft = item.note?.draft {
            return Text("Draft").foregroundColor(.blue) + Text(verbatim: "  " +
                String(draft.prefix(160)).split(whereSeparator: \.isWhitespace).joined(separator: " "))
        }
        if let text = room.preview, !text.isEmpty { return Text(verbatim: text) }
        return Text(verbatim: room.clientName + (item.space == room.displayName(in: item.space) ? "" : " · " + item.space))
    }
}

private struct PhoneLibrary: View {
    var page = PhonePage()
    @Environment(\.dynamicTypeSize) private var size
    @EnvironmentObject private var client: RemoteClient
    @EnvironmentObject private var desk: PhoneWorkspace
    @State private var query = ""
    @State private var inbox: [InboxEntry] = []
    @State private var filter = InboxFilter.all
    @State private var scope: String?
    @State private var picker: PickerMode?
    @State private var openPlan: String?
    @FocusState private var searching: Bool
    let mac: RemotePeer
    let manage: () -> Void

    private enum PickerMode: Identifiable {
        case spaces, compose, design
        var id: Self { self }
    }

    private var space: RemoteLibrary.Space? { desk.library?.spaces.first { $0.id == scope } }
    private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            Group {
                if client.online, let library = desk.library, desk.peer == mac.id {
                    directory(library).refreshable { await desk.reload() }
                        .safeAreaInset(edge: .bottom, spacing: 0) { searchBar(library) }
                } else if let error = desk.libraryIssue, client.online {
                    ContentUnavailableView {
                        Label("Can’t open workspace", systemImage: "desktopcomputer.trianglebadge.exclamationmark")
                    } description: {
                        Text(verbatim: error.message)
                    } actions: {
                        Button("Refresh") { Task { await desk.reload() } }
                    }
                } else {
                    connection
                }
            }
            .navigationTitle("Chats")
            .toolbar(.hidden, for: .navigationBar)
            .safeAreaInset(edge: .top, spacing: 0) { masthead }
            .background { if page.ivory { page.canvas.ignoresSafeArea() } }
            .navigationDestination(isPresented: Binding(
                get: { client.online && desk.peer == mac.id && desk.room != nil },
                set: { if !$0 { openPlan = nil; desk.select(nil, on: mac.id) } }
            )) {
                if let key = desk.current { PhoneChat(key: key, openPlan: $openPlan).id(key) }
            }
            .sheet(item: $picker) { mode in
                if client.online, desk.peer == mac.id, let library = desk.library {
                    if mode == .design {
                        PairedDesign(mac: mac.id).modifier(PrivateContent())
                    } else {
                        RoomPicker(library: library, compose: mode == .compose, scope: scope) { selected, room in
                            picker = nil
                            if let room { open(room) }
                            else { scope = selected; filter = .all; query = "" }
                        }
                        .modifier(PrivateContent())
                    }
                }
            }
            .onChange(of: client.online) { _, online in
                if !online { picker = nil; searching = false; query = ""; inbox = []; openPlan = nil }
            }
            .onChange(of: desk.design != nil) { _, available in
                if !available && picker == .design { picker = nil }
            }
        }
    }

    private var connection: some View {
        VStack(spacing: 14) {
            if client.online { ProgressView() }
            else {
                Image(systemName: "wifi.slash").font(.largeTitle).foregroundStyle(.secondary)
                Text(verbatim: mac.name).font(.title3)
                Text(LocalizedStringKey(client.issue ?? "Connecting to Mac…"))
                    .foregroundStyle(.secondary).multilineTextAlignment(.center)
                Button("Reconnect") { client.connect(mac.id) }
                    .buttonStyle(.bordered).buttonBorderShape(.capsule).controlSize(.large)
            }
        }
        .padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var masthead: some View {
        HStack(spacing: 2) {
            HStack(spacing: InboxLayout.gap) {
                ConcertinoSymbol().frame(width: 34, height: 34).offset(x: 3.5).frame(width: InboxLayout.mark)
                Text("Concertino").font(.system(size: 20, weight: .semibold))
            }
            .lineLimit(1).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 5)
            if client.online && desk.library != nil {
                Button {
                    searching = false
                    picker = .spaces
                } label: {
                    ProjectFolderGlyph(open: space != nil || picker == .spaces, side: 21)
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .accessibilityLabel("Projects")
                .accessibilityIdentifier("inbox.projects")
            }
            Menu {
                if client.online && desk.library != nil {
                    Picker("Filter", selection: $filter) {
                        ForEach(InboxFilter.allCases, id: \.self) { item in Text(item.label).tag(item) }
                    }
                    .pickerStyle(.inline)
                    Divider()
                }
                if client.online, desk.design != nil {
                    Button {
                        searching = false
                        picker = .design
                    } label: {
                        Label("Design", systemImage: "paintpalette")
                    }
                    .accessibilityIdentifier("inbox.design")
                }
                Button {
                    searching = false
                    manage()
                } label: {
                    Label("Paired Macs", systemImage: "macbook")
                    Text(verbatim: mac.name)
                }
                .accessibilityIdentifier("inbox.devices")
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 19, weight: .semibold))
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel("More").accessibilityIdentifier("inbox.more")
        }
        .buttonStyle(.plain).foregroundStyle(.primary)
        .padding(.leading, InboxLayout.inset).padding(.trailing, 8).padding(.vertical, 4)
        .background(page.canvas)
    }

    private func open(_ room: RemoteRoom, review: Bool = false) {
        searching = false
        openPlan = review ? room.id : nil
        desk.select(room, on: mac.id)
    }

    private struct Snapshot: Equatable {
        let library: RemoteLibrary
        let notes: [RoomKey: LocalNote]
        let problems: [RoomKey: RemoteProblem]
    }

    private func directory(_ library: RemoteLibrary) -> some View {
        let snapshot = desk.current == nil ? Snapshot(library: library, notes: desk.notes, problems: desk.problems) : nil
        let selected = space?.id, query = term
        let items = inbox.filter { (selected == nil || $0.spaceID == selected) && $0.included(in: filter, matching: query) }
        return List {
            if space != nil || filter != .all || !library.canSend || desk.storageIssue || desk.libraryIssue != nil {
                VStack(alignment: .leading, spacing: 5) {
                    if desk.storageIssue { StorageWarning() }
                    if let error = desk.libraryIssue {
                        Button { Task { await desk.reload() } } label: {
                            Label(error.message, systemImage: "arrow.clockwise").font(.footnote)
                        }
                    }
                    HStack(spacing: 8) {
                        if let area = space {
                            Button { scope = nil } label: {
                                Label { Text(verbatim: area.title) } icon: { Image(systemName: "xmark.circle.fill") }
                            }.accessibilityHint("Clear filter")
                        }
                        if filter != .all {
                            Button { filter = .all } label: {
                                Label { Text(filter.label) } icon: { Image(systemName: "xmark.circle.fill") }
                            }.accessibilityHint("Clear filter")
                        }
                        Spacer(minLength: 0)
                        if !library.canSend { Label("Read only", systemImage: "lock") }
                    }.buttonStyle(.borderless).font(.subheadline).foregroundStyle(.secondary)
                }.listRowSeparator(.hidden).listRowBackground(page.row)
            }
            let split = items.firstIndex { !$0.needsAttention } ?? items.endIndex
            if split > 0 {
                rows(items[..<split], title: "Needs attention")
            }
            if split < items.endIndex {
                rows(items[split...], title: split > 0 ? "Recent" : "Chats")
            }
            if items.isEmpty {
                Group {
                    if term.isEmpty {
                        ContentUnavailableView("No conversations yet", systemImage: "bubble.left.and.bubble.right")
                    } else {
                        ContentUnavailableView.search(text: term)
                    }
                }.listRowSeparator(.hidden).listRowBackground(page.row)
            }
        }
        .listStyle(.plain)
        .environment(\.defaultMinListRowHeight, 32)
        .scrollDismissesKeyboard(.interactively)
        .scrollContentBackground(.hidden)
        .onChange(of: snapshot, initial: true) { _, updated in
            guard let updated else { return }
            inbox = InboxEntry.ordered(updated.library, peer: mac.id, notes: updated.notes, problems: updated.problems)
        }
    }

    private func rows(_ entries: ArraySlice<InboxEntry>, title: LocalizedStringKey?) -> some View {
        Group {
            if let title {
                Text(title).font(.subheadline).foregroundStyle(.secondary)
                    .accessibilityAddTraits(.isHeader)
                    .listRowInsets(EdgeInsets(top: 10, leading: InboxLayout.inset, bottom: 2, trailing: InboxLayout.inset))
                    .listRowSeparator(.hidden)
                    .listRowBackground(page.row)
            }
            let layout = size.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
                : AnyLayout(ZStackLayout(alignment: .topTrailing))
            ForEach(entries) { entry in
                layout {
                    Button { open(entry.room) } label: {
                        InboxRow(item: entry)
                    }
                    .accessibilityIdentifier(entry.needsAttention ? "inbox.attention" : "inbox.chat")
                    if entry.review {
                        Button { open(entry.room, review: true) } label: {
                            InboxLayout.reviewLabel.foregroundStyle(.blue)
                                .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                        }
                        .accessibilityIdentifier("inbox.review")
                        .accessibilityValue(Text(verbatim: entry.room.displayName(in: entry.space)))
                    }
                }
                .buttonStyle(.plain)
                .listRowInsets(EdgeInsets(top: 0, leading: InboxLayout.inset, bottom: 0, trailing: InboxLayout.inset))
                .listRowSeparator(.hidden)
                .listRowBackground(page.row)
            }
        }
    }

    private func searchBar(_ library: RemoteLibrary) -> some View {
        HStack(spacing: 8) {
            HStack(spacing: -1) {
                Image(systemName: WorkspaceSymbol.search)
                    .font(.system(size: 16, weight: .medium)).foregroundStyle(.secondary)
                    .frame(width: PhoneControl.diameter).accessibilityHidden(true)
                TextField("Search", text: $query).focused($searching).accessibilityIdentifier("inbox.search")
                    .font(.callout).textFieldStyle(.plain).autocorrectionDisabled().textInputAutocapitalization(.never)
                    .submitLabel(.search).onSubmit { searching = false }
            }
            .padding(.trailing, query.isEmpty ? 14 : 44)
            .frame(minHeight: PhoneControl.diameter)
            .floatingControl(false).frame(minHeight: 44)
            .contentShape(Rectangle()).onTapGesture { searching = true }
            .overlay(alignment: .trailing) {
                if !query.isEmpty {
                    Button { query = ""; searching = true } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                            .frame(width: 44, height: 44).contentShape(Rectangle())
                    }.accessibilityLabel("Clear search")
                }
            }
            if searching {
                Button { query = ""; searching = false } label: {
                    PhoneControl(symbol: "xmark", size: 16)
                }.accessibilityLabel("Cancel")
            } else if library.canSend && library.spaces.contains(where: { $0.rooms.contains { $0.writable && $0.newChat } }) {
                Button { picker = .compose } label: {
                    PhoneControl(symbol: WorkspaceSymbol.compose)
                }.accessibilityLabel("New chat").accessibilityIdentifier("inbox.new")
            }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 18).padding(.vertical, 7).readingEdge(page.canvas)
    }
}

private struct RoomPicker: View {
    var page = PhonePage()
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    let library: RemoteLibrary
    let compose: Bool
    let scope: String?
    let pick: (String?, RemoteRoom?) -> Void

    var body: some View {
        NavigationStack {
            List {
                if !compose && query.isEmpty {
                    Button { pick(nil, nil) } label: {
                        Label("All chats", systemImage: "bubble.left.and.bubble.right")
                    }
                    .listRowBackground(page.row)
                }
                ForEach(areas) { area in
                    if compose {
                        Section {
                            ForEach(area.rooms.filter { $0.writable && $0.newChat }) { room in
                                Button { pick(nil, room) } label: {
                                    HStack(spacing: 12) {
                                        room.mark(side: 23)
                                        Text(verbatim: room.title)
                                    }.frame(minHeight: 40)
                                }
                                .disabled(!library.canSend)
                                .listRowBackground(page.row)
                            }
                        } header: {
                            Text(verbatim: area.title).font(.subheadline)
                                .textCase(nil)
                        }
                    } else {
                        Button { pick(area.id, nil) } label: {
                            HStack(spacing: 12) {
                                if area.group, let group = area.rooms.first {
                                    group.mark(side: 25)
                                } else {
                                    ProjectFolderGlyph(open: area.id == scope, side: 22).frame(width: 25)
                                }
                                Text(verbatim: area.title).lineLimit(2)
                                Spacer()
                                if area.id == scope { Image(systemName: "checkmark") }
                            }.frame(minHeight: 40)
                        }
                        .listRowBackground(page.row)
                    }
                }
            }
            .listStyle(.plain)
            .phonePanel(page)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .automatic), prompt: "Search projects")
            .overlay { if areas.isEmpty && !query.isEmpty { ContentUnavailableView.search(text: query) } }
            .navigationTitle(compose ? Text("New chat") : Text("Projects"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", systemImage: "xmark") { dismiss() }.labelStyle(.iconOnly)
                }
            }
        }
        .presentationDetents(compose ? [.large] : [.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private var areas: [RemoteLibrary.Space] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let matching = library.spaces.filter { area in
            (!compose || area.rooms.contains { $0.newChat && $0.writable })
                && (term.isEmpty || area.title.localizedStandardContains(term)
                    || area.rooms.contains { $0.title.localizedStandardContains(term) })
        }
        guard let current = matching.first(where: { $0.id == scope }) else { return matching }
        return [current] + matching.filter { $0.id != current.id }
    }
}

private struct PhoneChat: View {
    var page = PhonePage()
    @EnvironmentObject private var client: RemoteClient
    @EnvironmentObject private var desk: PhoneWorkspace
    @FocusState private var editing: Bool
    @Environment(\.verticalSizeClass) private var vertical
    @Environment(\.scoreTheme) private var theme
    @State private var atBottom = true
    @State private var roster = false
    @State private var selectedMember: String?
    @State private var groupIcon: AvatarTarget?
    @State private var memberAvatar: AvatarTarget?
    @State private var acknowledging: UUID?
    let key: RoomKey
    @Binding var openPlan: String?

    private var condensed: Bool { vertical == .compact && editing }
    private var note: LocalNote { desk.notes[key] ?? LocalNote() }
    private var turn: RemoteTurn? { desk.turns[key] }
    private var members: [String] { desk.page?.members ?? [] }
    private var editable: Bool { desk.library?.canSend == true && desk.room?.writable == true }
    private var invalid: Bool { note.editableText.utf8.count > RemoteWire.inputLimit || note.editableText.utf8.contains(0) }
    private var submitted: String? {
        guard let text = note.pending?.submitted else { return nil }
        if let last = desk.page?.messages.last, last.fromMe && last.text == text { return nil }
        return text
    }

    var body: some View {
        if client.online, desk.current == key, client.activeID == key.peer, let room = desk.room {
            VStack(spacing: 0) {
                messages(room)
                VStack(spacing: 8) {
                    if desk.storageIssue { StorageWarning() }
                    status
                    if !editable && !desk.canEditMotifs {
                        Label("Read only", systemImage: "lock").font(.footnote).foregroundStyle(.secondary)
                    }
                    if desk.canEditDraft && (editable || !note.editableText.isEmpty) { composer }
                }
                .padding(.horizontal, 15).padding(.vertical, condensed ? 3 : 8)
                .readingEdge(page.canvas)
            }
                .background { if page.ivory { page.canvas.ignoresSafeArea() } }
                .navigationTitle(room.title).navigationBarTitleDisplayMode(.inline)
                .toolbar(condensed ? .hidden : .visible, for: .navigationBar)
                .toolbarBackground(page.canvas, for: .navigationBar)
                .toolbarBackground(.visible, for: .navigationBar)
                .toolbar { ToolbarItem(placement: .principal) { heading(room) } }
                .sheet(item: $groupIcon) { AvatarPicker(target: $0) }
                .sheet(isPresented: $roster, onDismiss: {
                    defer { selectedMember = nil }
                    if let name = selectedMember, client.online, desk.current == key, editable, members.contains(name) {
                        mention(name)
                    }
                }) { rosterSheet }
                .task(id: key) {
                    if room.newChat && editable && note.draft.isEmpty { editing = true }
                    await desk.read()
                }
                .onChange(of: desk.page?.version, initial: true) { _, version in
                    guard version != nil, openPlan == room.id, desk.current == key else { return }
                    openPlan = nil
                    if let plan = desk.page?.messages.last(where: \.proposal), desk.writable(key) {
                        desk.review(plan, in: key)
                    }
                }
                .confirmationDialog("Checked the conversation on your Mac?", isPresented: Binding(
                    get: { acknowledging != nil }, set: { if !$0 { acknowledging = nil } }
                ), titleVisibility: .visible, presenting: acknowledging) { id in
                    Button("Stop checking", role: .destructive) { desk.acknowledge(key, id: id) }
                    Button("Cancel", role: .cancel) {}
                } message: { _ in
                    Text("This stops checking for a receipt. It won’t cancel work or send the message again.")
                }
        }
    }

    @ViewBuilder private func heading(_ room: RemoteRoom) -> some View {
        let group = room.kind == .group
        let title = group && room.isMain == true ? desk.spaceTitle ?? room.title : room.title
        let icon = group && desk.canEditMotifs ? validSlot(desk.page?.groupMotif) : nil
        let label = VStack(spacing: 1) {
            HStack(spacing: 6) {
                if group && icon == nil { room.mark(side: 22, groupMotif: desk.page?.groupMotif) }
                Text(verbatim: title).font(.headline.weight(.regular))
                if group && !members.isEmpty {
                    Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                }
            }
            if !group || (desk.spaceTitle != nil && desk.spaceTitle != title) {
                HStack(spacing: 4) {
                    if !group && !room.newChat {
                        AgentMark(agent: room.clientName, side: 13)
                        Text(verbatim: room.clientName).layoutPriority(1)
                        if desk.spaceTitle != nil { Text(verbatim: "·") }
                    }
                    if let space = desk.spaceTitle { Text(verbatim: space) }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
        }
        .lineLimit(1).accessibilityElement(children: .combine)
        HStack(spacing: 0) {
            if let icon {
                avatarButton(AvatarTarget(key: key, member: nil, name: desk.spaceTitle ?? title, original: icon))
            }
            if group && !members.isEmpty {
                Button { editing = false; roster = true } label: {
                    label.frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityIdentifier("chat.members").accessibilityHint("Members")
            } else { label }
        }
    }

    private func validSlot(_ value: Int?) -> Int? {
        guard let value, (0..<ScoreTheme.count).contains(value) else { return nil }
        return value
    }

    private func avatarButton(_ target: AvatarTarget) -> some View {
        Button {
            if target.member == nil {
                editing = false
                groupIcon = target
            } else {
                memberAvatar = target
            }
        } label: {
            target.role.mark(target.original, size: target.member == nil ? 26 : 30)
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(target.title)
        .accessibilityValue(Text(verbatim: target.name))
        .accessibilityIdentifier(target.member == nil ? "chat.groupIcon" : "chat.memberAvatar")
    }

    private var rosterSheet: some View {
        NavigationStack {
            List(members, id: \.self) { name in
                let player = participant(name)
                HStack(spacing: 7) {
                    if desk.canEditMotifs, theme != .mystery || PortraitSheet.bundled != nil,
                       let member = player?.avatarKey, !member.isEmpty, let slot = validSlot(player?.motif) {
                        avatarButton(AvatarTarget(key: key, member: member, name: name, original: slot))
                    } else {
                        MemberMark(motif: player?.motif, size: 30).frame(width: 44, height: 44)
                    }
                    Button {
                        selectedMember = name
                        roster = false
                    } label: {
                        HStack(spacing: 14) {
                            Text(verbatim: name).font(.body)
                            Spacer(minLength: 6)
                            if let player { Text(verbatim: player.agent).font(.subheadline).foregroundStyle(.secondary) }
                            if editable { Image(systemName: WorkspaceSymbol.mention).accessibilityHidden(true) }
                        }.frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).disabled(!editable)
                    .accessibilityHint(editable ? Text("Mention a member") : Text("Read only"))
                }
                .listRowSeparator(.hidden)
                .listRowBackground(page.row)
            }
            .listStyle(.plain)
            .phonePanel(page)
            .navigationTitle("Members").navigationBarTitleDisplayMode(.inline)
            .sheet(item: $memberAvatar) { AvatarPicker(target: $0) }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", systemImage: "xmark") { roster = false }.labelStyle(.iconOnly)
                }
            }
        }
        .presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
        .modifier(PrivateContent())
    }

    private func participant(_ name: String) -> RemotePage.Participant? {
        desk.page?.participants?.first { $0.name == name }
    }

    private enum Marker: Hashable { case end, line(String) }

    private struct Viewport: Equatable {
        let size: CGSize
        let atEnd: Bool
    }
    @State private var viewport: Viewport?

    private func messages(_ room: RemoteRoom) -> some View {
        let lines = desk.page?.messages ?? []
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    if desk.page?.older != nil {
                        Button {
                            let first = desk.page?.messages.first?.id
                            Task {
                                await desk.read(earlier: true)
                                if let first, desk.current == key { proxy.scrollTo(Marker.line(first), anchor: .top) }
                            }
                        } label: {
                            Group {
                                if desk.loadingEarlier { ProgressView() }
                                else {
                                    Text("Earlier messages").font(.subheadline)
                                        .foregroundStyle(.secondary)
                                }
                            }.frame(minHeight: 44).contentShape(Rectangle())
                        }
                        .disabled(!client.online || desk.loadingEarlier)
                    }
                    ForEach(Array(lines.enumerated()), id: \.element.id) { index, line in
                        let previous = index > 0 ? lines[index - 1] : nil
                        let interval = line.date.flatMap { date in previous?.date.map(date.timeIntervalSince) }
                        let separated = interval.map { $0 >= 1_200 } ?? (previous == nil)
                        let joined = !separated && previous?.fromMe == line.fromMe && previous?.name == line.name &&
                            previous?.avatarKey == line.avatarKey
                        VStack(alignment: .leading, spacing: 0) {
                            ChatBubble(line: line, group: room.kind == .group, joined: joined, stamp: separated,
                                       motif: desk.motif(for: line.avatarKey, fallback: line.motif))
                                .equatable()
                            if line.proposal && editable {
                                Button {
                                    editing = false
                                    desk.review(line, in: key)
                                } label: {
                                    HStack(spacing: 7) {
                                        Image(systemName: "checklist").imageScale(.small)
                                        Text("Review plan")
                                        Image(systemName: "chevron.right").font(.caption2.weight(.semibold))
                                    }
                                    .font(.subheadline)
                                    .frame(minHeight: 44).contentShape(Rectangle())
                                }
                                .buttonStyle(.plain).disabled(!desk.writable(key)).accessibilityIdentifier("chat.review")
                                .padding(.leading, room.kind == .group ? 38 : 2)
                            }
                        }
                        .padding(.top, joined ? 4 : 14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .id(Marker.line(line.id))
                    }
                    if let submitted, let pending = note.pending {
                        ChatBubble(line: .init(id: pending.id.uuidString, name: "", fromMe: true, text: submitted,
                                               date: nil, proposal: false)).equatable().padding(.top, 12)
                    }
                    if room.kind != .group, let turn, turn.state == .completed, let answer = turn.reply, !answer.isEmpty,
                       !room.newChat, desk.problems[key] == nil, desk.page?.messages.isEmpty != false {
                        ChatBubble(line: .init(id: turn.id.uuidString, name: room.clientName, fromMe: false,
                                               text: answer, date: nil, proposal: false)).equatable().padding(.top, 12)
                    }
                    Color.clear.frame(height: 6).id(Marker.end)
                }
                .padding(.horizontal, 16)
                // Lazy rows stay mounted under the keyboard. Follow the tail only
                // if the previous viewport was already showing it.
                .onGeometryChange(for: Viewport?.self) { frame in
                    guard let rect = frame.bounds(of: .scrollView(axis: .vertical)),
                          rect.height > 0, rect.width > 0 else { return nil }
                    return Viewport(size: rect.size, atEnd: rect.maxY >= frame.size.height - 2)
                } action: { next in
                    guard let next else { return }
                    let previous = viewport
                    viewport = next
                    if let previous, previous.size != next.size, atBottom {
                        proxy.scrollTo(Marker.end, anchor: .bottom)
                    } else { atBottom = next.atEnd }
                }
            }
            .transcriptAnchor().scrollDismissesKeyboard(.interactively)
            .refreshable { await desk.read() }
            .overlay {
                if lines.isEmpty && turn?.reply == nil && submitted == nil {
                    if room.newChat || desk.page != nil {
                        if !editing {
                            room.mark(side: 48, groupMotif: desk.page?.groupMotif)
                                .foregroundStyle(.primary)
                                .accessibilityLabel(Text(verbatim: room.clientName))
                                .allowsHitTesting(false)
                        }
                    } else if desk.problems[key] == nil && client.online { ProgressView() }
                }
            }
            .overlay(alignment: .bottom) {
                if !atBottom, !lines.isEmpty, (viewport?.size.height ?? 0) > 80 {
                    Button { proxy.scrollTo(Marker.end, anchor: .bottom) } label: {
                        PhoneControl(symbol: "arrow.down")
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Latest").accessibilityIdentifier("chat.latest").padding(.bottom, 8)
                }
            }
            .onChange(of: lines.last?.id) { old, _ in
                if old == nil || atBottom { proxy.scrollTo(Marker.end, anchor: .bottom) }
            }
            .onChange(of: note.pending?.id) { _, id in
                if id != nil { atBottom = true; proxy.scrollTo(Marker.end, anchor: .bottom) }
            }
        }
    }

    @ViewBuilder private var status: some View {
        if let problem = desk.problems[key], client.online {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: problem.message).font(.footnote).foregroundStyle(.secondary)
                if problem.requiresCheck, let pending = note.pending {
                    HStack(spacing: 22) {
                        Button { Task { await desk.check(key) } } label: {
                            Text("Check status").frame(minHeight: 44).contentShape(Rectangle())
                        }
                        Button { acknowledging = pending.id } label: {
                            Text("I checked on the Mac").frame(minHeight: 44).contentShape(Rectangle())
                        }
                    }.font(.footnote).frame(minHeight: 44)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        } else if let pending = note.pending {
            HStack(spacing: 9) {
                ProgressView().controlSize(.small)
                if pending.stopRequested { Text("Stop requested") }
                else if desk.stopping[pending.id] != nil { Text("Stopping…") }
                else if turn?.state == .running { Text("Working…") }
                else { Text("Waiting for the Mac…") }
                Spacer()
                if turn?.canStop == true && desk.room?.kind == .group && editable &&
                    !pending.stopRequested && desk.stopping[pending.id] == nil {
                    Button(role: .destructive) { desk.stop(key) } label: {
                        Text("Stop next steps").frame(minHeight: 44).contentShape(Rectangle())
                    }
                }
            }.font(.footnote)
        } else if desk.reviewing || desk.page?.active == true {
            HStack { ProgressView().controlSize(.small); Text("Working…") }.font(.footnote)
        } else if let state = turn?.state {
            switch state {
            case .stopped: Text("Stopped").font(.footnote).foregroundStyle(.secondary)
            case .failed: Text(verbatim: RemoteProblem.failed.message).font(.footnote).foregroundStyle(.secondary)
            case .interrupted: Text(verbatim: RemoteProblem.interrupted.message).font(.footnote).foregroundStyle(.secondary)
            default: EmptyView()
            }
        }
    }

    private var composer: some View {
        let text = Binding(get: { note.editableText }, set: { desk.edit($0, in: key) })
        let canSend = desk.writable(key) && !invalid && !note.editableText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return VStack(spacing: 8) {
            if invalid {
                Text("Use plain text up to 32 KB.").font(.footnote).foregroundStyle(.red)
            }
            if !condensed, !members.isEmpty, let token = GroupMentions.completion(in: note.editableText) {
                let matches = members.filter { token.isEmpty || $0.localizedCaseInsensitiveContains(token) }
                if !matches.isEmpty {
                    ScrollView(.horizontal) {
                        HStack(spacing: 8) {
                            ForEach(matches, id: \.self) { name in
                                Button { mention(name) } label: {
                                    HStack(spacing: 6) {
                                        MemberMark(motif: participant(name)?.motif, size: 21)
                                        Text(verbatim: "@" + name)
                                    }
                                    .padding(.horizontal, 14).frame(minHeight: 44)
                                    .background(.primary.opacity(0.05), in: Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }.font(.subheadline.weight(.regular))
                    }.scrollIndicators(.hidden)
                }
            }
            HStack(alignment: .bottom, spacing: 9) {
                if !members.isEmpty {
                    Menu {
                        ForEach(members, id: \.self) { name in
                            Button { mention(name) } label: { Text(verbatim: "@" + name) }
                        }
                    } label: {
                        PhoneControl(symbol: WorkspaceSymbol.mention)
                    }
                    .buttonStyle(.plain).accessibilityLabel("Mention a member").accessibilityIdentifier("chat.mention")
                }
                HStack(alignment: .bottom, spacing: 0) {
                    let field = TextField("Message", text: text, axis: .vertical)
                        .font(.body.weight(.regular))
                        .lineLimit(1...(vertical == .compact ? 2 : 5)).textFieldStyle(.plain).focused($editing).accessibilityIdentifier("chat.message")
                        .autocorrectionDisabled().textInputAutocapitalization(.never)
                        .padding(.vertical, 10).frame(minHeight: 44)
                        .contentShape(Rectangle())
                        .onTapGesture { editing = true }
                    if #available(iOS 18, *) { field.writingToolsBehavior(.disabled) } else { field }
                    Button {
                        desk.send(key)
                    } label: {
                        SendArrow().stroke(style: SendArrow.stroke(for: 32))
                            .frame(width: 32, height: 32).offset(y: 0.75)
                            .foregroundStyle(Color(uiColor: .systemBackground))
                            .background(Color(uiColor: .label).opacity(canSend ? 1 : 0.19), in: Circle())
                            .frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(!canSend)
                    .accessibilityLabel("Send").accessibilityIdentifier("chat.send")
                }
                .padding(.leading, 16)
                .background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                if condensed {
                    Button { editing = false } label: {
                        Image(systemName: "keyboard.chevron.compact.down")
                            .font(.system(size: 18)).frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).accessibilityLabel("Hide keyboard").accessibilityIdentifier("chat.hideKeyboard")
                }
            }
        }
    }

    private func mention(_ name: String) {
        let updated = GroupMentions.inserting(name, in: note.editableText, aliases: members, completing: true)
        desk.edit(updated, in: key)
        editing = true
    }
}

private struct AvatarTarget: Identifiable {
    let key: RoomKey
    let member: String?
    let name: String
    let original: Int

    var id: String { member ?? "" }
    var role: GroupIconRole { member == nil ? .room : .member }
    var title: Text { member == nil ? Text("Change group icon") : Text("Change member avatar") }
}

private struct AvatarPicker: View {
    var page = PhonePage()
    @EnvironmentObject private var client: RemoteClient
    @EnvironmentObject private var desk: PhoneWorkspace
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.scoreTheme) private var theme
    @State private var saving: Int?
    @State private var problem: RemoteProblem?
    let target: AvatarTarget

    private var available: Bool {
        client.online && client.activeID == target.key.peer && desk.current == target.key && desk.canEditMotifs &&
            (target.member == nil || theme != .mystery || PortraitSheet.bundled != nil)
    }

    private var current: Int? {
        if let member = target.member { return desk.motif(for: member, fallback: nil) }
        return desk.page?.groupMotif
    }

    private var warning: String? {
        guard available, saving == nil else { return nil }
        if current != target.original || problem == .stale {
            return String(localized: "Changed on Mac. Choose again.")
        }
        return problem?.message
    }

    private var canChoose: Bool {
        available && saving == nil && current == target.original && problem != .stale
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    Text(verbatim: target.name).font(.subheadline).foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 52, maximum: 74), spacing: 9),
                                             count: 4), spacing: 10) {
                        ForEach(0..<ScoreTheme.count, id: \.self) { slot in
                            let selected = current == slot
                            Button { choose(slot) } label: {
                                target.role.mark(slot, size: 42)
                                    .frame(maxWidth: .infinity, minHeight: 60)
                                    .background {
                                        if selected {
                                            Circle().strokeBorder(Color.primary, lineWidth: 1.5)
                                                .frame(width: 56, height: 56)
                                        }
                                    }
                                    .overlay(alignment: .bottomTrailing) {
                                        if saving == slot { ProgressView().controlSize(.small) }
                                    }
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(Text("Icon \(String(slot + 1))"))
                            .accessibilityAddTraits(selected ? .isSelected : [])
                            .accessibilityIdentifier("chat.avatar.\(slot)")
                        }
                    }
                    .disabled(!canChoose)
                    if let warning {
                        Text(verbatim: warning).font(.footnote).foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                }
                .padding(.horizontal, 18).padding(.vertical, 12)
            }
            .scrollBounceBehavior(.basedOnSize)
            .phonePanel(page)
            .navigationTitle(target.title).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", systemImage: "xmark") { dismiss() }.labelStyle(.iconOnly)
                }
            }
        }
        .presentationDetents(type.isAccessibilitySize ? [.large] : [.height(362), .large])
        .presentationDragIndicator(.visible)
        .modifier(PrivateContent())
        .onChange(of: available, initial: true) { _, allowed in
            if !allowed && saving == nil { dismiss() }
        }
        .onChange(of: warning) { _, message in
            if let message { AccessibilityNotification.Announcement(message).post() }
        }
    }

    private func choose(_ slot: Int) {
        guard canChoose else { return }
        guard slot != target.original else { dismiss(); return }
        saving = slot
        problem = nil
        Task {
            await desk.changeMotif(member: target.member, from: target.original, to: slot, in: target.key)
            guard available, let issue = desk.motifIssue else { dismiss(); return }
            problem = issue
            saving = nil
        }
    }
}

private struct MemberMark: View {
    let motif: Int?
    let size: CGFloat

    var body: some View {
        if let motif, (0..<ScoreDrawing.count).contains(motif) {
            PlayerFace(motif, size: size)
        } else {
            Image(systemName: "person").font(.system(size: size * 0.72))
                .frame(width: size, height: size).accessibilityHidden(true)
        }
    }
}

private struct ChatBubble: View, Equatable {
    let line: RemotePage.Line
    var group = false
    var joined = false
    var stamp = false
    var motif: Int?

    var body: some View {
        VStack(spacing: 14) {
            if stamp, let date = line.date {
                Group {
                    if Calendar.current.isDateInToday(date) { Text(date, style: .time) }
                    else { Text(date, format: .dateTime.month(.abbreviated).day().hour().minute()) }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
            HStack(alignment: .bottom, spacing: 8) {
                if line.fromMe { Spacer(minLength: 30) }
                else if group {
                    MemberMark(motif: motif ?? line.motif, size: 27).padding(.bottom, 4)
                }
                VStack(alignment: .leading, spacing: 5) {
                    if group && !line.fromMe && !joined {
                        Text(verbatim: line.name).font(.footnote)
                            .foregroundStyle(.secondary).padding(.leading, 8)
                    }
                    message
                }
                if !line.fromMe { Spacer(minLength: group ? 6 : 14) }
            }
            .frame(maxWidth: .infinity, alignment: line.fromMe ? .trailing : .leading)
        }
    }

    private var message: some View {
        Group {
            if line.fromMe { Text(verbatim: line.text).lineSpacing(2) }
            else { MessageMarkdown(text: line.text) }
        }
        .textSelection(.enabled)
        .padding(.horizontal, 15).padding(.vertical, 11)
        .foregroundStyle(Color.primary)
        .background(line.fromMe ? Color.blue.opacity(0.115) : Color.primary.opacity(0.055),
                    in: UnevenRoundedRectangle(topLeadingRadius: 21, bottomLeadingRadius: line.fromMe ? 21 : 7,
                                               bottomTrailingRadius: line.fromMe ? 7 : 21, topTrailingRadius: 21))
        .contextMenu {
            Button("Copy", systemImage: "doc.on.doc") {
                UIPasteboard.general.setItems([["public.utf8-plain-text": line.text]],
                    options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(120)])
            }
        }
    }
}

private struct MessageMarkdown: View {
    private enum Block {
        case plain(String)
        case paragraph(AttributedString, marker: String?, quote: Bool)
        case heading(AttributedString)
        case code(String)
        case table([[AttributedString]])
        case rule
    }

    private let blocks: [Block]

    init(text: String) {
        blocks = Self.parse(text) ?? [.plain(text)]
    }

    private static func parse(_ text: String) -> [Block]? {
        guard text.utf8.count <= RemoteWire.inputLimit, text.utf8.contains(where: "#*_`[~>+-|.".utf8.contains),
              var parsed = try? AttributedString(markdown: text) else { return nil }
        parsed.link = nil
        parsed.imageURL = nil
        var result = [Block](), rows = [[AttributedString]]()
        var table: Int?, row: Int?
        func flushTable() {
            guard !rows.isEmpty else { return }
            result.append(.table(rows))
            rows = []
        }
        for (index, run) in parsed.runs[\.presentationIntent].enumerated() {
            guard index < 128 else { return nil }
            let (intent, range) = run
            let path = intent?.components ?? []
            let value = AttributedString(parsed[range])
            if case .tableCell(let column) = path.first?.kind, path.count >= 3,
               case .table(let columns) = path[2].kind, columns.indices.contains(column) {
                if table != path[2].identity { flushTable(); table = path[2].identity }
                if rows.isEmpty || row != path[1].identity {
                    guard rows.count < 32, columns.count <= 8 else { return nil }
                    rows.append(Array(repeating: AttributedString(), count: columns.count))
                    row = path[1].identity
                }
                rows[rows.count - 1][column] = value
                continue
            }
            flushTable()
            switch path.first?.kind {
            case .header: result.append(.heading(value))
            case .thematicBreak: result.append(.rule)
            case .codeBlock:
                var code = String(value.characters)
                if code.last == "\n" { code.removeLast() }
                if !code.isEmpty { result.append(.code(code)) }
            default:
                var marker: String?
                if case .listItem(let index) = path.dropFirst().first?.kind {
                    marker = path.dropFirst(2).first?.kind == .orderedList ? "\(index)." : "•"
                }
                result.append(.paragraph(value, marker: marker, quote: path.contains { $0.kind == .blockQuote }))
            }
        }
        flushTable()
        return result.isEmpty ? nil : result
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(blocks.indices, id: \.self) { index in
                switch blocks[index] {
                case .plain(let text): Text(verbatim: text).lineSpacing(3)
                case .heading(let title): Text(title).font(.headline).accessibilityAddTraits(.isHeader)
                case .rule: Divider()
                case .paragraph(let body, let marker, let quote):
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        if let marker { Text(verbatim: marker).foregroundStyle(.secondary) }
                        Text(body).lineSpacing(3)
                    }
                    .padding(.leading, quote ? 10 : 0)
                    .overlay(alignment: .leading) {
                        if quote { Rectangle().fill(.secondary.opacity(0.45)).frame(width: 2) }
                    }
                case .code(let code):
                    HStack(alignment: .top, spacing: 0) {
                        ScrollView(.horizontal) {
                            Text(verbatim: code).font(.system(.footnote, design: .monospaced))
                                .fixedSize().textSelection(.disabled)
                        }
                        .frame(minHeight: 44, alignment: .leading)
                        CopyCode(code: code).padding(.trailing, -10)
                    }
                case .table(let rows):
                    ScrollView(.horizontal) {
                        Grid(alignment: .leading, horizontalSpacing: 15, verticalSpacing: 6) {
                            ForEach(rows.indices, id: \.self) { row in
                                GridRow(alignment: .top) {
                                    ForEach(rows[row].indices, id: \.self) { column in
                                        Text(rows[row][column]).fixedSize()
                                    }
                                }
                                .fontWeight(row == 0 ? .semibold : .regular)
                            }
                        }.font(.subheadline)
                    }
                }
            }
        }
    }

    private struct CopyCode: View {
        let code: String
        @State private var copied = false
        var body: some View {
            Button {
                UIPasteboard.general.setItems([["public.utf8-plain-text": code]],
                    options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(120)])
                copied = true
            } label: {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel("Copy").buttonStyle(.plain).foregroundStyle(.secondary)
            .task(id: copied) {
                guard copied else { return }
                try? await Task.sleep(for: .seconds(1.5))
                if !Task.isCancelled { copied = false }
            }
        }
    }
}

private struct ApprovalSheet: View {
    @EnvironmentObject private var desk: PhoneWorkspace
    @EnvironmentObject private var client: RemoteClient
    let item: Approval

    var body: some View {
        ReviewContent(review: item.review, space: desk.spaceTitle,
                      enabled: client.online && desk.writable(item.key) && desk.approval?.id == item.id,
                      cancel: { desk.approval = nil }, confirm: { desk.confirm(item) },
                      motif: { desk.motif(for: $0.avatarKey, fallback: $0.motif) })
    }
}

private struct ReviewContent: View {
    var page = PhonePage()
    @Environment(\.dynamicTypeSize) private var type
    let review: RemoteReview
    let space: String?
    let enabled: Bool
    let cancel: () -> Void
    let confirm: () -> Void
    var motif: (RemoteReview.Item) -> Int? = { $0.motif }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(review.tasks.indices, id: \.self) { index in
                        ReviewTask(item: review.tasks[index], motif: motif(review.tasks[index]))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 22).padding(.vertical, 14)
            }
            .scrollBounceBehavior(.basedOnSize)
            .navigationTitle("Review tasks").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    VStack(spacing: 1) {
                        Text("Review tasks").font(.headline.weight(.regular))
                        if let space, !type.isAccessibilitySize {
                            Text(verbatim: space).font(.caption).foregroundStyle(.secondary)
                        }
                    }.lineLimit(1).accessibilityElement(children: .combine)
                }
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", systemImage: "xmark", action: cancel).labelStyle(.iconOnly)
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                Button("Confirm and run", action: confirm)
                    .buttonStyle(PrimaryAction()).disabled(!enabled || review.tasks.isEmpty).accessibilityIdentifier("review.confirm")
                    .padding(.horizontal, 22).padding(.vertical, 14).readingEdge(page.panel)
            }
            .phonePanel(page)
        }
        .presentationDetents(type > .xLarge || review.tasks.count > 2
            ? [.large] : [.height(review.tasks.count == 1 ? 286 : 370), .large])
        .presentationDragIndicator(.visible)
    }
}

private struct ReviewTask: View {
    @Environment(\.dynamicTypeSize) private var type
    @State private var expanded = false
    let item: RemoteReview.Item
    let motif: Int?

    private var title: some View {
        let layout = type.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 10))
        return HStack(spacing: 9) {
            layout {
                Text(verbatim: item.recipient).font(.headline.weight(.regular))
                Text(verbatim: item.agent).font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if item.summary != nil {
                Image(systemName: "chevron.down").font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary).rotationEffect(.degrees(expanded ? 180 : 0))
            }
        }
        .multilineTextAlignment(.leading)
        .frame(minHeight: 44).contentShape(Rectangle())
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            if !type.isAccessibilitySize {
                MemberMark(motif: motif, size: 27).frame(height: 44)
            }
            VStack(alignment: .leading, spacing: 0) {
                if item.summary != nil {
                    Button { expanded.toggle() } label: { title }
                        .buttonStyle(.plain)
                        .accessibilityHint(expanded ? Text("Hide message") : Text("Show message"))
                } else { title }
                Text(verbatim: expanded ? item.task : item.summary ?? item.task)
                    .textSelection(.enabled).lineSpacing(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

#if DEBUG
// The canvas never creates a RemoteClient, reads drafts or opens the camera.
#Preview("Group") {
    ScrollView {
        VStack(spacing: 16) {
            ChatBubble(line: .init(id: "route", name: "", fromMe: true, text: "@制图 断网还能看原来的地图吗？",
                                   date: nil, proposal: false), group: true)
            ChatBubble(line: .init(id: "draft", name: "制图", fromMe: false,
                                   text: "可以。**新地图校验通过后**，才会替换已下载的版本。",
                                   date: nil, proposal: false, motif: 0), group: true)
            ChatBubble(line: .init(id: "check", name: "质检", fromMe: false,
                                   text: "我会再检查两种情况。\n- 下载中断后重试\n- 离线重启后查看路线",
                                   date: nil, proposal: false, motif: 1), group: true)
        }.padding()
    }
}

#Preview("Review") {
    ReviewContent(review: RemoteReview(ticket: UUID(), tasks: [
        .init(recipient: "制图", agent: "Codex", task: "飞行模式下打开路线，检查地图和地标。",
              summary: "检查离线地图和地标。", motif: 0),
        .init(recipient: "质检", agent: "Antigravity", task: "中断下载，确认旧地图仍可用。", motif: 1)
    ]), space: "离线地图", enabled: true, cancel: {}, confirm: {})
    .environment(\.locale, Locale(identifier: "zh-Hans"))
}
#endif
