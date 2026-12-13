import AppKit
import ApplicationServices
import Combine
import Security

/// Activated only by the GUI's independent, opt-in Gemini setting. No raw
/// Accessibility text, snapshots or account identifiers go to disk.
@MainActor final class GeminiPanelReader: ObservableObject {
    @Published private(set) var reading = GeminiLimits.Reading.waiting
    private var timer: AnyCancellable?
    private var task: Task<Void, Never>?
    var enabled: Bool { timer != nil }

    func configure(_ enabled: Bool) {
        guard enabled != self.enabled else { return }
        timer = nil
        task?.cancel()
        task = nil
        reading = .waiting
        guard enabled else { return }
        timer = Timer.publish(every: 5, tolerance: 1, on: .main, in: .common).autoconnect()
            .sink { [weak self] _ in self?.check() }
        check()
    }

    private func check() {
        // Never request, grant or prompt for macOS permissions.
        guard AXIsProcessTrusted() else {
            task?.cancel()
            task = nil
            if reading != .needsPermission { reading = .needsPermission }
            return
        }
        if reading == .needsPermission { reading = .waiting }
        if case let .available(limits) = reading, !limits.valid(at: Date()) { reading = .stale }
        guard task == nil, let app = NSWorkspace.shared.frontmostApplication,
              app.bundleIdentifier == PersonalApp.gemini.rawValue, app.isActive, !app.isHidden else { return }
        let pid = app.processIdentifier
        task = Task.detached(priority: .utility) { [weak self] in
            let result = GeminiPanel.read(pid)
            await self?.finish(result, from: pid)
        }
    }

    private func finish(_ result: GeminiLimits.Reading?, from pid: pid_t) {
        guard !Task.isCancelled, enabled else { return }
        task = nil
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
              AXIsProcessTrusted(), let result else { return }
        // Do not renew a cached percentage just because its panel is still visible.
        if case let .available(old) = reading, case let .available(new) = result,
           old.current == new.current, old.weekly == new.weekly,
           abs(new.updated.timeIntervalSince(old.updated)) < 60 { return }
        if result != reading { reading = result }
    }
}

private enum GeminiPanel {
    private static let requirement: SecRequirement? = {
        var check: SecRequirement?
        let rule = #"anchor apple generic and identifier "com.google.GeminiMacOS" and certificate leaf[subject.OU] = "EQHXZ8M8AV""#
        guard SecRequirementCreateWithString(rule as CFString, [], &check) == errSecSuccess else { return nil }
        return check
    }()

    private static func signedByGoogle(_ pid: pid_t) -> Bool {
        var code: SecCode?
        let attributes = [kSecGuestAttributePid as String: NSNumber(value: pid)]
        guard let requirement,
              SecCodeCopyGuestWithAttributes(nil, attributes as CFDictionary, [], &code) == errSecSuccess,
              let code else { return false }
        return SecCodeCheckValidity(code, [], requirement) == errSecSuccess
    }

    static func read(_ pid: pid_t) -> GeminiLimits.Reading? {
        guard !Task.isCancelled, let app = NSRunningApplication(processIdentifier: pid),
              app.isActive, !app.isHidden, signedByGoogle(pid) else { return nil }
        let root = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(root, 0.1)
        let cutoff = ProcessInfo.processInfo.systemUptime + 0.8
        func attribute(_ element: AXUIElement, _ key: String) -> AnyObject? {
            guard !Task.isCancelled, app.isActive, ProcessInfo.processInfo.systemUptime < cutoff else { return nil }
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else { return nil }
            return value
        }
        guard let focused = attribute(root, kAXFocusedWindowAttribute),
              CFGetTypeID(focused) == AXUIElementGetTypeID() else { return nil }
        let window = focused as! AXUIElement
        guard attribute(window, kAXRoleAttribute) as? String == kAXWindowRole,
              attribute(window, kAXMinimizedAttribute) as? Bool == false,
              let title = attribute(window, kAXTitleAttribute) as? String else { return nil }

        // A generic settings title alone is insufficient. Require the usage
        // heading in the settings window's toolbar before reading the detail pane.
        func children(_ element: AXUIElement) -> [AXUIElement] {
            let list = attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
            return list.count <= 64 ? list : []
        }
        func usageTitle(_ item: AXUIElement, depth: Int = 0) -> String? {
            guard depth < 6, let role = attribute(item, kAXRoleAttribute) as? String else { return nil }
            if role == kAXStaticTextRole, let label = attribute(item, kAXValueAttribute) as? String,
               GeminiLimits.titles.contains(label) { return label }
            guard [kAXToolbarRole, kAXGroupRole, kAXCellRole, kAXRowRole].contains(role) else { return nil }
            for child in children(item) {
                if let match = usageTitle(child, depth: depth + 1) { return match }
            }
            return nil
        }
        guard GeminiLimits.titles.contains(title) || ["Settings", "Gemini Settings", "设置", "設定"].contains(title)
        else { return nil }
        // A chat can be renamed. A matching window title without the native
        // settings sidebar or usage toolbar must not authorize any body read.
        func selectedPanel(_ element: AXUIElement, depth: Int) -> String? {
            guard depth < 6 else { return nil }
            switch attribute(element, kAXRoleAttribute) as? String {
            case kAXOutlineRole, kAXTableRole:
                guard let rows = attribute(element, kAXSelectedRowsAttribute) as? [AXUIElement],
                      rows.count == 1 else { return nil }
                return usageTitle(rows[0])
            case kAXGroupRole, kAXSplitGroupRole, kAXScrollAreaRole:
                for child in children(element) {
                    if let match = selectedPanel(child, depth: depth + 1) { return match }
                }
                return nil
            case kAXToolbarRole: return usageTitle(element)
            default: return nil
            }
        }
        func panelHeading() -> String? {
            for child in children(window) {
                if let match = selectedPanel(child, depth: 0) { return match }
            }
            return nil
        }
        guard let heading = panelHeading() else { return nil }
        var labels = [heading]
        var budget = 128
        func collect(_ element: AXUIElement, depth: Int) {
            guard depth <= 9, budget > 0 else { return }
            budget -= 1
            switch attribute(element, kAXRoleAttribute) as? String {
            case kAXStaticTextRole:
                if let label = attribute(element, kAXValueAttribute) as? String, label.utf8.count <= 120 {
                    labels.append(label)
                }
            case kAXGroupRole, kAXSplitGroupRole, kAXScrollAreaRole, kAXListRole:
                for child in children(element) { collect(child, depth: depth + 1) }
            default: break // Ignore text inputs, web content, sidebars, controls and other windows.
            }
        }
        for item in children(window) { collect(item, depth: 0) }
        guard budget > 0, ProcessInfo.processInfo.systemUptime < cutoff,
              let stillFocused = attribute(root, kAXFocusedWindowAttribute), CFEqual(stillFocused, focused),
              attribute(window, kAXTitleAttribute) as? String == title, panelHeading() == heading else { return nil }
        return GeminiLimits.parse(labels, at: Date())
    }
}
