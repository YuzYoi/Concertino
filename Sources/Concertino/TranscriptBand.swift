import SwiftUI

/// Only keep the views around the reader alive. Each group keeps its own
/// height while offscreen, so a single long answer cannot change the
/// estimated height of every other row in the conversation.
struct TranscriptBand<Content: View>: View {
    let count: Int
    let required: Bool
    @ViewBuilder var content: () -> Content
    @ViewState private var measured: CGFloat?
    @ViewState private var nearby = false

    var body: some View {
        Group {
            if required || nearby {
                content()
                    .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) {
                        if $0 > 0 { measured = $0 }
                    }
            } else {
                Color.clear.frame(height: measured ?? CGFloat(count) * 105 - 14)
            }
        }
        .background {
            TranscriptVisibility(visible: $nearby, kind: .messages).allowsHitTesting(false).accessibilityHidden(true)
        }
    }
}

/// Read the native clip after a bookmark, resize or height correction.
/// SwiftUI geometry can describe the previous scroll position for one frame.
/// Delay only the removal of web content, never the loading of an incoming row.
struct TranscriptVisibility: NSViewRepresentable {
    enum Kind { case messages, math, preview }
    @Binding var visible: Bool
    let kind: Kind
    var measured = true

    func makeNSView(context: Context) -> Marker { Marker() }
    func updateNSView(_ view: Marker, context: Context) {
        view.position = context.environment.transcriptLandmarks
        view.measured = measured
        if kind != .messages { view.position?.addPreview(view) }
        view.observe($visible, kind: kind)
    }
    static func dismantleNSView(_ view: Marker, coordinator: ()) { view.stop() }

    final class Marker: NSView {
        weak var position: TranscriptPosition?
        var measured = true
        private var binding: Binding<Bool>?
        private var kind: Kind = .preview
        private weak var clip: NSClipView?
        private var scheduled = false
        private var active = false
        private var pendingRemoval: Task<Void, Never>?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil { install() }
        }

        func observe(_ binding: Binding<Bool>, kind: Kind) {
            self.kind = kind
            self.binding = binding
            active = binding.wrappedValue
            install()
        }

        private func install() {
            guard window != nil else { return }
            let viewport = enclosingScrollView?.contentView
            if viewport !== clip {
                let center = NotificationCenter.default
                center.removeObserver(self)
                clip = viewport
                if let viewport {
                    viewport.postsBoundsChangedNotifications = true
                    center.addObserver(self, selector: #selector(check), name: NSView.boundsDidChangeNotification, object: viewport)
                    for view in [self, viewport.documentView].compactMap({ $0 }) {
                        view.postsFrameChangedNotifications = true
                        center.addObserver(self, selector: #selector(check), name: NSView.frameDidChangeNotification, object: view)
                    }
                }
            }
            check()
        }

        func stop() {
            NotificationCenter.default.removeObserver(self)
            pendingRemoval?.cancel()
            pendingRemoval = nil
            binding = nil
            clip = nil
        }

        private func nearby(active: Bool) -> Bool {
            guard let clip else { return kind != .messages }
            let height = clip.bounds.height
            let preload: CGFloat = switch kind {
            // Keep one screen in reserve. A fast swipe extends just its leading edge.
            case .messages: min(780, max(460, height * 1.05))
            case .math: min(1100, max(620, height * 1.65))
            case .preview: min(720, max(380, height * 1.2))
            }
            let margin = preload + (active ? 300 : 0)
            let ahead = kind == .preview ? 0 : (position?.ahead ?? 0)
            let interest = clip.bounds.insetBy(dx: 0, dy: -margin - abs(ahead) / 2)
                .offsetBy(dx: 0, dy: ahead / 2)
            return interest.intersects(convert(bounds, to: clip))
        }

        @objc private func check() {
            guard !scheduled, binding != nil, active != nearby(active: active) else { return }
            scheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                scheduled = false
                measure()
            }
        }

        private func measure(allowRemoval: Bool = false) {
            guard let binding, window != nil else { return }
            active = binding.wrappedValue
            guard active != nearby(active: active) else { return }
            if kind != .messages, active, !allowRemoval {
                guard pendingRemoval == nil else { return }
                pendingRemoval = Task { @MainActor [weak self] in
                    do { try await Task.sleep(for: .milliseconds(85)) } catch { return }
                    self?.pendingRemoval = nil
                    self?.measure(allowRemoval: true)
                }
            } else {
                active.toggle()
                binding.wrappedValue = active
            }
        }
    }
}

/// NSScrollView moves the viewport in document coordinates. Remember which
/// visible row is under the reader before earlier content changes height.
struct TranscriptLandmark: NSViewRepresentable {
    let position: SessionTranscriptState.Position
    let messageID: Int

    final class Marker: NSView {
        var messageID = 0
    }

    func makeNSView(context: Context) -> Marker { Marker() }

    func updateNSView(_ view: Marker, context: Context) {
        view.messageID = messageID
        position.add(view)
    }
}

@MainActor protocol TranscriptPositionObserver: AnyObject {
    func readingLineMoved()
}

@MainActor final class TranscriptPosition: NSObject {
    typealias Marker = TranscriptLandmark.Marker
    private let markers = NSHashTable<Marker>.weakObjects()
    private let previews = NSHashTable<NSView>.weakObjects()
    private weak var current: Marker?
    private weak var reference: NSView?
    weak var observer: (any TranscriptPositionObserver)?

    private func observe(_ view: NSView?) {
        guard reference !== view else { return }
        let center = NotificationCenter.default
        center.removeObserver(self)
        reference = view
        guard let view else { return }
        // SwiftUI can move a hosting wrapper rather than the native view.
        // Listen only along the current reading line and stop at the document.
        var ancestor: NSView? = view
        let document = view.enclosingScrollView?.documentView
        while let next = ancestor, next !== document {
            next.postsFrameChangedNotifications = true
            center.addObserver(self, selector: #selector(moved), name: NSView.frameDidChangeNotification, object: next)
            ancestor = next.superview
        }
    }

    @objc private func moved() { observer?.readingLineMoved() }

    private(set) var ahead: CGFloat = 0
    private var trailing = false
    weak var clip: NSClipView?
    var pin: SessionReading.Anchor?
    var rowY: CGFloat = 0
    var clipY: CGFloat = 0
    var holding: Bool { pin != nil && clip != nil }

    func userScrolled(in view: NSClipView) {
        guard view === clip else { return }
        // Give fast gestures extra lead in their direction of travel.
        // Reflows and explicit jumps must not count as scroll velocity.
        let movement = view.bounds.minY - clipY
        if pin != nil { ahead = 0 }
        else if abs(movement) > 0.5 { ahead = min(1120, max(-1120, movement * 9)) }
        pin = nil
        clipY = view.bounds.minY
    }

    func origin(for row: CGRect, in bounds: CGRect, documentHeight: CGFloat) -> CGFloat? {
        if let pin { return row.minY + row.height * pin.fraction - pin.leadingGap }
        // AppKit can clamp to the new bottom before we see the new row
        // position. Apply that correction only once.
        let clamped = clipY + bounds.height > documentHeight && abs(bounds.maxY - documentHeight) <= 1
        // A Retina clip can round a computed destination to a half point.
        guard rowY < clipY + bounds.height, abs(clipY - bounds.minY) <= 0.5 || clamped else { return nil }
        return clipY + row.minY - rowY
    }

    func add(_ view: Marker) { markers.add(view) }

    func addPreview(_ view: NSView) { previews.add(view) }

    func remember(in clip: NSClipView) -> SessionReading.Anchor? {
        self.clip = clip
        let viewport = clip.bounds
        // Prefer a bubble crossing the reading line. In the 14 + 8 pt
        // inter-speaker gap the next bubble is the nearest stable landmark.
        var next: (Marker, CGFloat)?
        func visible(_ marker: Marker, allowGap: Bool = false) -> SessionReading.Anchor? {
            guard marker.window != nil, marker.enclosingScrollView?.contentView === clip else { return nil }
            let row = marker.convert(marker.bounds, to: clip)
            guard row.maxY > viewport.minY, row.height > 0 else { return nil }
            if row.minY > viewport.minY, !allowGap {
                if row.minY - viewport.minY <= 22, row.minY < (next?.1 ?? .infinity) {
                    next = (marker, row.minY)
                }
                return nil
            }
            current = marker
            rowY = row.minY
            clipY = viewport.minY
            // One answer may contain several independent equations. Keep
            // the nearest block edge above the reading line stationary.
            var block: NSView?
            trailing = false
            if clipY > rowY {
                for view in previews.allObjects where view.window != nil {
                    let frame = view.convert(view.bounds, to: clip)
                    guard frame.minY >= rowY, frame.minY <= clipY else { continue }
                    block = view
                    trailing = frame.maxY <= clipY || (view as? TranscriptVisibility.Marker)?.measured == false
                    rowY = trailing ? frame.maxY : frame.minY
                }
            }
            observe(block ?? marker)
            return .init(messageID: marker.messageID, fraction: max(0, (clipY - row.minY) / row.height),
                         leadingGap: max(0, row.minY - clipY))
        }
        if let current, let anchor = visible(current) { return anchor }
        for marker in markers.allObjects {
            if let anchor = visible(marker) { return anchor }
        }
        if let next { return visible(next.0, allowGap: true) }
        forget()
        return nil
    }

    func forget() {
        ahead = 0
        current = nil
        observe(nil)
    }

    func origin(in clip: NSClipView, height: CGFloat) -> CGFloat? {
        guard let current, current.window != nil, current.enclosingScrollView?.contentView === clip else { return nil }
        guard let view = reference, view.window != nil else { return nil }
        let row = view.convert(view.bounds, to: clip)
        let y = trailing ? row.maxY : row.minY
        let edge = CGRect(x: 0, y: y, width: 0, height: 0)
        guard let origin = origin(for: edge, in: clip.bounds, documentHeight: height) else { return nil }
        rowY = y
        clipY = origin
        return origin
    }
}

private struct TranscriptPositionKey: EnvironmentKey {
    static let defaultValue: TranscriptPosition? = nil
}

extension EnvironmentValues {
    var transcriptLandmarks: TranscriptPosition? {
        get { self[TranscriptPositionKey.self] }
        set { self[TranscriptPositionKey.self] = newValue }
    }
}
