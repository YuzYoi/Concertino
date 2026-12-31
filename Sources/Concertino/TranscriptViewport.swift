import SwiftUI

/// Use the window for type and the pane for margins. Opening a sidebar
/// must never change the size of the text being read.
struct TranscriptTypography: Equatable {
    let increase: CGFloat

    init(windowWidth: CGFloat) {
        // Quarter-point steps avoid a full point of reflow at a breakpoint
        // without invalidating the editor's font at every drag event.
        let steps = ((windowWidth - 1100) / 100).rounded()
        increase = min(3, max(0, steps * 0.25))
    }

    private static let calloutSize = NSFont.preferredFont(forTextStyle: .callout).pointSize
    var body: Font { increase == 0 ? .body : .system(size: NSFont.systemFontSize + increase) }
    var callout: Font { increase == 0 ? .callout : .system(size: Self.calloutSize + increase) }
    var lineSpacing: CGFloat { 2.5 + increase }
    var bubbleWidth: CGFloat { 680 + 80 * increase }
}

private struct TranscriptMeasure: Equatable {
    let width: CGFloat
    let typography: TranscriptTypography
}

/// Let the window track the pointer without measuring every paragraph at
/// every intermediate width. The title, controls and scroll bars remain live.
struct TranscriptViewport<Content: View>: View {
    @Environment(\.detailLayout) private var layout
    let inset: CGFloat
    @Binding var following: Bool
    let revision: Int
    let position: SessionTranscriptState.Position
    let didScroll: (SessionReading.Anchor) -> Void
    let willReflow: () -> Void
    @ViewBuilder let content: (TranscriptTypography) -> Content
    @ViewState private var settled: TranscriptMeasure?

    static var reflowDelay: Duration { .milliseconds(105) }

    var body: some View {
        ConversationScrollView(following: $following, revision: revision,
                               position: position, didScroll: didScroll) { size in
            let proposed = TranscriptMeasure(width: max(1, size.width - 2 * inset),
                                             typography: layout.readerTypography)
            let measure = settled ?? proposed
            content(measure.typography)
                .environment(\.transcriptLandmarks, position)
                .frame(width: measure.width, alignment: .leading)
                .padding(.horizontal, inset).padding(.vertical, 14)
                .frame(width: max(1, size.width), alignment: .topLeading)
                .onAppear { if proposed.width > 1 { settled = proposed } }
                .task(id: proposed) {
                    guard proposed.width > 1, settled != proposed else { return }
                    if settled != nil {
                        do { try await Task.sleep(for: Self.reflowDelay) } catch { return }
                    }
                    guard !Task.isCancelled else { return }
                    if settled != nil { willReflow() }
                    settled = proposed
                }
        }
        .clipped()
    }
}

/// Start long conversations on the latest message without bottom-aligning a
/// short one. Only the indicator's track shrinks when just a few lines overflow.
struct ConversationScrollView<Content: View>: View {
    @Binding var following: Bool
    let revision: Int
    var position: SessionTranscriptState.Position?
    var didScroll: ((SessionReading.Anchor) -> Void)?
    @ViewBuilder let content: (CGSize) -> Content
    @ViewState private var indicatorInset: CGFloat = 0

    var body: some View {
        GeometryReader { viewport in
            let height = viewport.size.height
            DetailScrollView {
                content(viewport.size)
                    .frame(minHeight: height, alignment: .topLeading)
                    .background {
                        TranscriptEnd(following: $following, revision: revision, position: position, didScroll: didScroll)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                    .onGeometryChange(for: CGFloat.self) { frame in
                        CompactScrollBar.conversationInset(viewport: height, document: frame.size.height)
                    } action: { indicatorInset = $0 }
            }
            .contentMargins(.vertical, indicatorInset, for: .scrollIndicators)
            .modifier(InitialTranscriptAnchor(atEnd: following))
        }
    }
}

private struct InitialTranscriptAnchor: ViewModifier {
    let atEnd: Bool

    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
            content.defaultScrollAnchor(atEnd ? .bottom : nil, for: .initialOffset)
        } else {
            content.defaultScrollAnchor(atEnd ? .bottom : nil)
        }
    }
}

/// The document height changes as older rows replace estimates and as rich
/// content is measured. Follow its real bottom until the reader scrolls away.
/// Observing the clip avoids updating the whole SwiftUI tree on each scroll.
struct TranscriptEnd: NSViewRepresentable {
    @Binding var following: Bool
    let revision: Int
    let position: SessionTranscriptState.Position?
    let didScroll: ((SessionReading.Anchor) -> Void)?

    func makeNSView(context: Context) -> Marker { Marker() }
    func updateNSView(_ view: Marker, context: Context) {
        view.didScroll = didScroll
        view.position = position
        view.install($following, revision: revision)
    }
    static func dismantleNSView(_ view: Marker, coordinator: ()) { view.stop() }

    final class Marker: NSView, TranscriptPositionObserver {
        var didScroll: ((SessionReading.Anchor) -> Void)?
        weak var position: SessionTranscriptState.Position? {
            didSet {
                guard oldValue !== position else { return }
                // SwiftUI may mount the replacement before dismantling the
                // outgoing marker. Only its owner can detach the observer.
                if oldValue?.observer === self { oldValue?.observer = nil }
                position?.observer = self
            }
        }
        private weak var scroller: NSScrollView?
        private var binding: Binding<Bool>?
        private var following = false
        private var revision = -1
        private var scheduled = false
        private var documentHeight: CGFloat = 0
        private var clipHeight: CGFloat = 0
        private var moving = false
        private var hasPosition = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil { schedule() }
        }

        func install(_ binding: Binding<Bool>, revision: Int) {
            self.binding = binding
            let newPosition = self.revision != revision || following != binding.wrappedValue
            self.revision = revision
            following = binding.wrappedValue
            if newPosition || scroller == nil { schedule() }
        }

        func stop() {
            NotificationCenter.default.removeObserver(self)
            scroller = nil
            binding = nil
            didScroll = nil
            position = nil
        }

        private func schedule() {
            guard !scheduled else { return }
            scheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                scheduled = false
                settle()
            }
        }

        private func settle() {
            guard binding != nil, let scroll = enclosingScrollView, let document = scroll.documentView else { return }
            let clip = scroll.contentView
            if scroller !== scroll {
                let center = NotificationCenter.default
                center.removeObserver(self)
                scroller = scroll
                clip.postsBoundsChangedNotifications = true
                clip.postsFrameChangedNotifications = true
                document.postsFrameChangedNotifications = true
                center.addObserver(self, selector: #selector(resized), name: NSView.frameDidChangeNotification, object: clip)
                center.addObserver(self, selector: #selector(resized), name: NSView.frameDidChangeNotification, object: document)
                center.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: clip)
                center.addObserver(self, selector: #selector(userScrolled), name: NSScrollView.didLiveScrollNotification, object: scroll)
            }
            documentHeight = document.frame.height
            clipHeight = clip.bounds.height
            guard clipHeight > 0, documentHeight > 0 else { return }
            // A jump or resize can leave the whole group visible. No scroll
            // gesture is possible then, so there is nothing left to catch up on.
            if !following, position == nil, documentHeight <= clipHeight {
                following = true
                binding?.wrappedValue = true
            }
            var bounds = clip.bounds
            if following {
                bounds.origin.y = documentHeight - clipHeight
            } else if let position, !position.holding, let y = position.origin(in: clip, height: documentHeight) {
                bounds.origin.y = y
            } else { return }
            let destination = clip.constrainBoundsRect(bounds).origin
            hasPosition = true
            guard abs(destination.y - clip.bounds.minY) > 0.5 else { return }
            moving = true
            clip.scroll(to: destination)
            scroll.reflectScrolledClipView(clip)
            moving = false
        }

        func readingLineMoved() {
            guard !moving, !following else { return }
            settle()
        }

        @objc private func resized() {
            // Keep the last line attached to a live-resizing clip. The final
            // document height can arrive later, after lazy rows are measured.
            if following, hasPosition, !moving { settle() }
            schedule()
        }

        @objc private func scrolled() {
            guard !moving, let scroll = scroller, let document = scroll.documentView else { return }
            if document.frame.height != documentHeight || scroll.contentView.bounds.height != clipHeight {
                resized()
            } else if hasPosition || !following {
                let event = NSApp.currentEvent?.type
                if event == .scrollWheel || event == .leftMouseDragged || event == .keyDown {
                    userScrolled()
                }
            }
        }

        @objc private func userScrolled() {
            guard !moving, let scroll = scroller, let document = scroll.documentView else { return }
            if !following, document.frame.height != documentHeight { settle() }
            position?.userScrolled(in: scroll.contentView)
            let isAtEnd = document.frame.height - scroll.contentView.bounds.maxY < 6
            if following != isAtEnd {
                following = isAtEnd
                binding?.wrappedValue = isAtEnd
            }
            if !isAtEnd, let position, let anchor = position.remember(in: scroll.contentView) {
                position.observer = self
                didScroll?(anchor)
            }
        }
    }
}
