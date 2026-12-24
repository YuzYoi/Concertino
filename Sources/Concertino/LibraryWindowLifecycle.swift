import AppKit
import Combine
import SwiftUI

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

extension NSWindow {
    /// SwiftUI resets contentMinSize when its hosting view is the window's
    /// content view, even with sizingOptions disabled. Keep AppKit in charge
    /// of the window limits and let the hosted view follow its bounds.
    func installLibraryContent<Content: View>(_ host: NSHostingController<Content>) {
        host.sizingOptions = []
        host.safeAreaRegions = []
        let container = NSViewController()
        container.view = NSView(frame: contentView?.bounds ?? NSRect(origin: .zero, size: frame.size))
        container.addChild(host)
        host.view.frame = container.view.bounds
        host.view.autoresizingMask = [.width, .height]
        container.view.addSubview(host.view)
        contentViewController = container
    }

    /// AppKit adds the unified toolbar's extra height to minSize on some
    /// macOS versions. Measure the frame constraint instead of guessing it.
    func applyLibraryMinimum(in visible: NSRect?, restoringToolbar: Bool = false) {
        guard !styleMask.contains(.fullScreen) else { return }
        let saved = frame
        // AppKit can grow a minimum-sized window as soon as the toolbar
        // returns. Fit the frame from before that change, including on exit
        // from full screen, so the extra height never accumulates.
        if restoringToolbar && toolbar == nil {
            toolbarStyle = .unifiedCompact
            toolbar = NSToolbar(identifier: "LibraryToolbar")
            titlebarSeparatorStyle = .none
        }
        let target = DesignTokens.windowMinimum(in: visible?.size)
        if minSize != target {
            minSize = target
            let extra = minSize.height - target.height
            if extra > 0 && extra < target.height {
                minSize = NSSize(width: target.width, height: target.height - extra)
            }
        }
        let fitted = visible.map { DesignTokens.restoredWindowFrame(saved, in: $0) } ?? saved
        if fitted != frame { setFrame(fitted, display: isVisible) }
    }
}
