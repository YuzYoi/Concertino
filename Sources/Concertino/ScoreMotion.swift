import SwiftUI

@MainActor
final class ScoreMotion: NSObject, ObservableObject {
    @Published private(set) var elapsed: TimeInterval = 0
    private weak var statusButton: NSButton?
    private var timer: Timer?
    private var startedAt: TimeInterval = 0
    private var continuous = false
    private var displayAsleep = false
    private var sessionInactive = false
    private var frames: [Int: NSImage] = [:]
    private var lastRenderedFrame: Int?
    private let frameRate = 30.0
    private let notifications = NSWorkspace.shared.notificationCenter

    deinit {
        timer?.invalidate()
        notifications.removeObserver(self)
    }

    func attach(to button: NSButton) {
        statusButton = button
        notifications.removeObserver(self)
        notifications.addObserver(self, selector: #selector(updatePlayback), name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        notifications.addObserver(self, selector: #selector(displaySlept), name: NSWorkspace.screensDidSleepNotification, object: nil)
        notifications.addObserver(self, selector: #selector(displayWoke), name: NSWorkspace.screensDidWakeNotification, object: nil)
        notifications.addObserver(self, selector: #selector(sessionResigned), name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        notifications.addObserver(self, selector: #selector(sessionActivated), name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
        drawStatusMark(frame: 0)
    }

    func setContinuous(_ value: Bool) {
        continuous = value
        updatePlayback()
    }

    @objc private func displaySlept() { displayAsleep = true; updatePlayback() }
    @objc private func displayWoke() { displayAsleep = false; updatePlayback() }
    @objc private func sessionResigned() { sessionInactive = true; updatePlayback() }
    @objc private func sessionActivated() { sessionInactive = false; updatePlayback() }
    @objc private func updatePlayback() {
        if continuous && !displayAsleep && !sessionInactive && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            play()
        } else {
            stop()
        }
    }

    func play() {
        guard timer == nil, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        startedAt = ProcessInfo.processInfo.systemUptime
        let clock = Timer(timeInterval: 1 / frameRate, repeats: true) { [weak self] clock in
            MainActor.assumeIsolated {
                guard let self else { clock.invalidate(); return }
                self.advance()
            }
        }
        timer = clock
        RunLoop.main.add(clock, forMode: .common)
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        frames = frames[0].map { [0: $0] } ?? [:]
        lastRenderedFrame = nil
        if statusButton != nil { drawStatusMark(frame: 0) }
        if elapsed != 0 { elapsed = 0 }
    }

    private func advance() {
        let time = ProcessInfo.processInfo.systemUptime - startedAt
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, continuous || time < ScoreMark.duration else {
            stop()
            return
        }
        let position = time.truncatingRemainder(dividingBy: ScoreMark.duration)
        if statusButton != nil {
            drawStatusMark(frame: Int(position * frameRate))
        } else {
            elapsed = position
        }
    }

    private func drawStatusMark(frame: Int) {
        guard let statusButton, lastRenderedFrame != frame else { return }
        lastRenderedFrame = frame
        if let image = frames[frame] {
            statusButton.image = image
            return
        }
        let image = ScoreMark.shared.image(size: NSSize(width: 19, height: 21), time: Double(frame) / frameRate, placement: .menuBar)
        frames[frame] = image
        statusButton.image = image
    }
}

struct SidebarScore: View {
    @Environment(\.colorScheme) private var colorScheme
    @StateObject private var motion = ScoreMotion()

    var body: some View {
        Image(nsImage: ScoreMark.shared.image(size: NSSize(width: 26, height: 26), time: motion.elapsed))
            .renderingMode(.template)
            .foregroundStyle(colorScheme == .dark ? Color.white : Color.black)
            .contentShape(Rectangle())
            .onHover { if $0 { motion.play() } else { motion.stop() } }
            .onDisappear { motion.stop() }
            .accessibilityHidden(true)
    }
}
