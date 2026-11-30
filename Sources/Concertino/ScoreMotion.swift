import SwiftUI

@MainActor
final class ScoreMotion: NSObject, ObservableObject {
    @Published private(set) var phase: CGFloat = 0
    private weak var statusButton: NSButton?
    private var timer: Timer?
    private var startedAt: TimeInterval = 0

    func attach(to button: NSButton) {
        statusButton = button
        drawStatusMark()
    }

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
        // Give the score more height within the same status item width.
        let image = ScoreMark.image(size: NSSize(width: 25, height: 21), white: true, phase: phase)
        image.alignmentRect = NSRect(origin: .zero, size: image.size).insetBy(dx: 1.5, dy: 0)
        statusButton.image = image
    }
}

struct SidebarScore: View {
    @Environment(\.appLanguage) private var lang
    @Environment(\.colorScheme) private var colorScheme
    @StateObject private var motion = ScoreMotion()

    var body: some View {
        Button(action: motion.play) {
            Image(nsImage: ScoreMark.image(size: NSSize(width: 22, height: 22), white: true, phase: motion.phase))
                .renderingMode(.template)
                .foregroundStyle(colorScheme == .dark ? Color.white : Color.black)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(lang.text("Play logo animation"))
    }
}
