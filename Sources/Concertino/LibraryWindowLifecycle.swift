import AppKit
import Combine

/// The main window is retained across closes. Its lifetime is distinct from
/// visibility (Hide, minimization and occlusion) and from menu bar ownership.
@MainActor
protocol LibraryApplication: AnyObject {
    var isActive: Bool { get }
    var isHidden: Bool { get }
    var hasRelinquishedMenuBar: Bool { get }
    var focusChanges: AnyPublisher<Void, Never> { get }
    func activationPolicy() -> NSApplication.ActivationPolicy
    @discardableResult func setActivationPolicy(_ policy: NSApplication.ActivationPolicy) -> Bool
    func hide(_ sender: Any?)
    func unhideWithoutActivation()
    func activate(ignoringOtherApps: Bool)
}

extension NSApplication: LibraryApplication {
    var hasRelinquishedMenuBar: Bool {
        guard let owner = NSWorkspace.shared.menuBarOwningApplication else { return false }
        return owner.processIdentifier != ProcessInfo.processInfo.processIdentifier
    }

    var focusChanges: AnyPublisher<Void, Never> {
        NSWorkspace.shared.publisher(for: \.menuBarOwningApplication, options: [.new])
            .map { _ in () }
            .merge(with: NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification, object: self)
                .map { _ in () })
            .eraseToAnyPublisher()
    }
}

@MainActor
final class LibraryWindowLifecycle {
    private let app: LibraryApplication
    private var pendingClose: AnyCancellable?
    private(set) var isOpen = false
    private(set) var isTerminating = false

    init(app: LibraryApplication) {
        self.app = app
    }

    func show(_ window: NSWindow) {
        guard !isTerminating else { return }
        pendingClose = nil
        isOpen = true
        if app.activationPolicy() != .regular { app.setActivationPolicy(.regular) }
        if app.isHidden { app.unhideWithoutActivation() }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        if !app.isActive { app.activate(ignoringOtherApps: true) }
    }

    func willClose(_ window: NSWindow) {
        guard isOpen, !isTerminating else { return }
        isOpen = false
        // AppKit is still ordering the window out during windowWillClose.
        // Hide once on the next turn, then wait for BOTH the app to resign
        // and another app to own the menu. Either notification can come first.
        var requestedHide = false
        let center = NotificationCenter.default
        pendingClose = app.focusChanges
            .merge(with: center.publisher(for: NSWindow.didChangeOcclusionStateNotification, object: window).map { _ in () },
                   center.publisher(for: NSWindow.didExitFullScreenNotification, object: window).map { _ in () })
            .prepend(())
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak window] in
                guard let self, !isOpen, !isTerminating, let window,
                      !window.isVisible, !window.isMiniaturized else { return }
                if app.isActive {
                    if !requestedHide && !app.isHidden {
                        requestedHide = true
                        app.hide(nil)
                    }
                    return
                }
                guard app.hasRelinquishedMenuBar else { return }
                pendingClose = nil
                if app.activationPolicy() != .accessory { app.setActivationPolicy(.accessory) }
                if requestedHide && app.isHidden { app.unhideWithoutActivation() }
            }
    }

    func terminate() {
        isTerminating = true
        pendingClose = nil
    }
}
