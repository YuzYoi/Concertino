import SwiftUI

@MainActor
final class ScoreMotion: NSResponder, ObservableObject {
    @Published private(set) var phase: CGFloat = 0
    private weak var statusButton: NSButton?
    private var timer: Timer?
    private var startedAt: TimeInterval = 0

    func attach(to button: NSButton) {
        statusButton = button
        button.addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                              owner: self, userInfo: nil))
        drawStatusMark()
    }

    override func mouseEntered(with event: NSEvent) { play() }

    func play() {
        guard timer == nil, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        startedAt = ProcessInfo.processInfo.systemUptime
        let clock = Timer(timeInterval: 1.0 / 30, target: self, selector: #selector(advance(_:)), userInfo: nil, repeats: true)
        timer = clock
        RunLoop.main.add(clock, forMode: .common)
    }

    @objc private func advance(_ clock: Timer) {
        let elapsed = ProcessInfo.processInfo.systemUptime - startedAt
        if elapsed >= 1 || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            clock.invalidate()
            timer = nil
            phase = 0
        } else {
            phase = CGFloat(elapsed)
        }
        drawStatusMark()
    }

    private func drawStatusMark() {
        guard let statusButton else { return }
        // Keep the 19 pt score centered with the existing 10 pt optical insets.
        let image = ScoreMark.image(size: NSSize(width: 25, height: 19), white: true, phase: phase)
        image.alignmentRect = NSRect(origin: .zero, size: image.size).insetBy(dx: 1.5, dy: 0)
        statusButton.image = image
    }
}

struct SidebarScore: View {
    @ObservedObject var motion: ScoreMotion

    var body: some View {
        Image(nsImage: ScoreMark.image(size: NSSize(width: 22, height: 22), phase: motion.phase))
            .contentShape(Rectangle())
            .onHover { if $0 { motion.play() } }
            .accessibilityHidden(true)
    }
}
