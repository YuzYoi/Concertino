import ConcertinoCore
import SwiftUI

/// Only the reader with content advertises an inspector. Landing pages and a
/// filtered-out session must never inherit the previous conversation's rows.
enum InspectorTarget: Hashable {
    case session(String, URL, Int)
    case group(GroupDraftKey)

    @MainActor func isCurrent(in store: AppStore) -> Bool {
        guard !store.isQuitting, store.productPage == nil, store.groupEditor == nil else { return false }
        switch self {
        case .session(let id, let file, let generation):
            return store.sourceGeneration == generation && store.activeReaderID == id
                && store.sessionsByID[id]?.sourceFile == file
        case .group(let key):
            guard store.trail.isEmpty, store.route == .groups(key.group),
                  let room = store.groups.room(key.group) else { return false }
            return room.profile.contains(topic: key.topic) && store.groups.selectedTopic(in: room) == key.topic
        }
    }
}

struct InspectorPreference: PreferenceKey {
    static let defaultValue: InspectorTarget? = nil
    static func reduce(value: inout InspectorTarget?, nextValue: () -> InspectorTarget?) {
        if let next = nextValue() { value = next }
    }
}

/// The width breakpoint is relative to the reader. A temporary limit on
/// the left rail never overwrites the user's saved divider position.
struct InspectorLayout: Equatable {
    static let wideWidth: CGFloat = 288
    static let narrowWidth: CGFloat = 264
    static let minimumReader: CGFloat = 460
    let target: InspectorTarget?
    let refreshID: Int
    let wide: Bool
    let width: CGFloat
    let overlays: Bool
    var visible: Bool { width > 0 }

    func isVisible(for candidate: InspectorTarget?) -> Bool {
        visible && candidate == target
    }

    func minimumDetail(pixel: CGFloat) -> CGFloat {
        visible && !overlays ? Self.minimumReader + width + pixel : DesignTokens.minimumConversationWidth
    }

    struct Choice {
        var wide: Bool?
        var narrow: InspectorTarget?

        mutating func toggle(_ target: InspectorTarget, in layout: InspectorLayout) {
            if layout.wide { wide = !layout.visible }
            else { narrow = layout.visible ? nil : target }
        }
    }

    init(window: CGFloat, rail: CGFloat, pixel: CGFloat, target: InspectorTarget?, choice: Choice, refreshID: Int = 0) {
        self.target = target
        self.refreshID = refreshID
        wide = window - rail - 2 * pixel - Self.wideWidth >= 720
        let open = target != nil && (wide ? choice.wide ?? true : choice.narrow == target)
        width = open ? (wide ? Self.wideWidth : Self.narrowWidth) : 0
        let smallestRail = min(rail, DesignTokens.railExpandedWidth)
        overlays = open && window - smallestRail - width - 2 * pixel < Self.minimumReader
    }
}

private struct InspectorLayoutKey: EnvironmentKey {
    static let defaultValue = InspectorLayout(window: 0, rail: 0, pixel: 1, target: nil, choice: .init())
}

extension EnvironmentValues {
    var conversationInspector: InspectorLayout {
        get { self[InspectorLayoutKey.self] }
        set { self[InspectorLayoutKey.self] = newValue }
    }
}

/// Keep the transcript, live selection and composer in exactly the same
/// position in the view hierarchy even when crossing the width threshold.
struct ConversationColumns<Reader: View, Inspector: View>: View {
    @Environment(\.conversationInspector) private var layout
    @Environment(\.pixelLength) private var pixel
    let target: InspectorTarget?
    @ViewBuilder let reader: () -> Reader
    @ViewBuilder let inspector: () -> Inspector

    var body: some View {
        let open = layout.isVisible(for: target)
        reader()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
            .padding(.trailing, open && !layout.overlays ? layout.width + pixel : 0)
            .overlay(alignment: .trailing) {
                if open {
                    HStack(spacing: 0) {
                        Hairline(axis: .vertical)
                        DetailScrollView {
                            VStack(alignment: .leading, spacing: 12) { inspector() }
                                .font(.system(size: 13))
                                .padding(.horizontal, 8).padding(.vertical, 12)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(width: layout.width)
                        .background(Surface.page)
                    }.id(target)
                }
            }
            .preference(key: InspectorPreference.self, value: target)
    }
}

struct InspectorSection<Content: View>: View {
    let section: RailSectionHeader.Section
    @ViewState private var folded = false
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            RailSectionHeader(section: section, folded: $folded)
            if !folded { content() }
        }
    }
}

struct InspectorRow<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        HStack(spacing: 10) { content() }
            .lineLimit(1)
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
            .contentShape(Rectangle())
    }
}

struct InspectorSymbol: View {
    let name: String
    var size: CGFloat = 12.5

    var body: some View {
        Image(systemName: name).font(.system(size: size))
            .frame(width: RailGlyph.side, height: 18).foregroundStyle(.secondary)
            .accessibilityHidden(true)
    }
}
