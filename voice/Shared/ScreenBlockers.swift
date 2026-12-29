#if os(macOS)
import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Foundation

// MARK: - Things that swallow Anees's input
//
// An open menu, popover, alert, sheet or dialog in the front app catches clicks and keys meant
// for the window underneath. The click then only closes the menu, or does nothing at all, and
// Excel stops answering Automation reads while a menu is tracking. Anees looks for these with
// Accessibility before pointer input and after a failed step, clears them the way a person
// would, and tries once more.
//
// Clearing never confirms anything: menus and popovers get Escape, and dialogs get their
// cancelling or acknowledging button (Cancel, Close, OK on a one-button notice) or Escape.
// Buttons such as Delete, Replace, Save or Don’t Save are never pressed.

/// Something in the front app that is covering or capturing input.
struct ScreenBlocker: Equatable {
    enum Kind: String {
        case menu, popover, alert, sheet, dialog
    }

    let kind: Kind
    /// A short human name: “Edit menu”, “Spell check complete. You're good to go!”.
    let title: String
    /// Screen frame in global top-left coordinates, the same space as mouse events.
    let frame: CGRect?
    /// Visible button titles, for dialogs.
    let buttons: [String]

    var spoken: String {
        switch kind {
        case .menu: return title.lowercased().hasSuffix("menu") ? "the \(title)" : "the \(title) menu"
        case .popover: return title == "pop-up panel" ? "a pop-up panel" : title
        case .alert, .sheet, .dialog: return "“\(title)”"
        }
    }

    func contains(_ point: CGPoint) -> Bool {
        guard let frame else { return false }
        return frame.insetBy(dx: -2, dy: -2).contains(point)
    }
}

enum ScreenBlockerPolicy {
    /// Buttons that close a dialog without changing anything, best first.
    static let cancelling = ["cancel", "not now", "no thanks", "close", "dismiss", "later", "skip"]
    /// Buttons that only acknowledge a notice; pressed only when they are the dialog’s sole choice.
    static let acknowledging = ["ok", "done", "got it", "close", "dismiss"]

    /// The button to press to clear a dialog, or nil to use Escape. Never a confirming or
    /// destructive button: a one-button notice gets its acknowledgement, anything else its
    /// cancelling button.
    static func dismissButton(_ buttons: [String]) -> String? {
        let named = buttons.map { ($0, normalized($0)) }.filter { !$0.1.isEmpty }
        for wanted in cancelling {
            if let hit = named.first(where: { $0.1 == wanted }) { return hit.0 }
        }
        if named.count == 1, acknowledging.contains(named[0].1) { return named[0].0 }
        return nil
    }

    /// Whether input aimed at `point` would be swallowed by `blocker`. A click inside an open menu
    /// or dialog, or on the menu bar, is the agent using it on purpose.
    static func covers(_ blocker: ScreenBlocker, point: CGPoint, menuBar: CGRect?) -> Bool {
        if blocker.contains(point) { return false }
        if blocker.kind == .menu, let menuBar, menuBar.insetBy(dx: 0, dy: -2).contains(point) { return false }
        return true
    }

    static func normalized(_ title: String) -> String {
        var t = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while t.hasSuffix("…") || t.hasSuffix(".") || t.hasSuffix("!") { t.removeLast() }
        return t.replacingOccurrences(of: "’", with: "'")
    }

    /// A one-line note for the agent's history and the step result.
    static func note(_ cleared: [ScreenBlocker]) -> String {
        guard !cleared.isEmpty else { return "" }
        return "closed " + cleared.map(\.spoken).joined(separator: " and ")
    }
}

@MainActor
enum ScreenBlockers {
    // MARK: Detection

    /// Menus, popovers and modal windows currently open in the app with `pid`.
    static func detect(pid: pid_t) -> [ScreenBlocker] {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.6)
        var found: [ScreenBlocker] = []

        // Pull-down menus hang off the menu bar (and menu-bar extras off the extras bar); a closed
        // one reports no on-screen size.
        for bar in [element(app, kAXMenuBarAttribute), element(app, "AXExtrasMenuBar")].compactMap({ $0 }) {
            for item in children(bar) where role(item) == kAXMenuBarItemRole {
                for menu in children(item) where role(menu) == kAXMenuRole {
                    if let f = frame(of: menu) {
                        let name = title(item)
                        found.append(ScreenBlocker(kind: .menu, title: name.isEmpty ? "open menu" : "\(name) menu",
                                                   frame: f, buttons: []))
                    }
                }
            }
        }
        // Context and pop-up menus are children of the application itself.
        for node in children(app) where role(node) == kAXMenuRole {
            if let f = frame(of: node) {
                found.append(ScreenBlocker(kind: .menu, title: "context menu", frame: f, buttons: []))
            }
        }

        for window in (value(app, kAXWindowsAttribute) as? [AXUIElement]) ?? [] {
            let sub = subrole(window)
            let modal = (value(window, "AXModal") as? Bool) ?? false
            if sub == "AXDialog" || sub == "AXSystemDialog" || modal {
                found.append(blocker(for: window, kind: isAlert(window) ? .alert : .dialog))
                continue
            }
            for child in children(window) {
                switch role(child) {
                case "AXSheet":
                    found.append(blocker(for: child, kind: .sheet))
                case "AXPopover":
                    if let f = frame(of: child) {
                        found.append(ScreenBlocker(kind: .popover, title: "pop-up panel", frame: f, buttons: []))
                    }
                default:
                    break
                }
            }
        }
        return found
    }

    /// The frontmost app's process id, or nil when it is Anees itself.
    static func frontPid() -> pid_t? {
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return nil }
        return app.processIdentifier
    }

    // MARK: Recovery

    /// Clears whatever would swallow input aimed at `point` (global top-left coordinates), or
    /// anything that captures keys when `point` is nil. Returns what was cleared.
    @discardableResult
    static func clearCovering(point: CGPoint?, pid: pid_t? = nil) async -> [ScreenBlocker] {
        var cleared = await clearSystemMenus()
        guard let pid = pid ?? frontPid() else { return cleared }
        let blockers = detect(pid: pid)
        guard !blockers.isEmpty else { return [] }
        let bar = element(AXUIElementCreateApplication(pid), kAXMenuBarAttribute).flatMap(frame(of:))
        let covering = blockers.filter { b in
            guard let point else { return b.kind == .menu || b.kind == .popover }
            return ScreenBlockerPolicy.covers(b, point: point, menuBar: bar)
        }
        guard !covering.isEmpty else { return cleared }
        cleared += await clear(covering, pid: pid)
        return cleared
    }

    /// Clears every menu, popover and dialog in the app, and any open system menu. Used after a
    /// step fails.
    @discardableResult
    static func clearAll(pid: pid_t? = nil) async -> [ScreenBlocker] {
        var cleared = await clearSystemMenus()
        guard let pid = pid ?? frontPid() else { return cleared }
        let blockers = detect(pid: pid)
        guard !blockers.isEmpty else { return cleared }
        cleared += await clear(blockers, pid: pid)
        return cleared
    }

    /// macOS processes whose menus and panels open over every app: menu-bar extras, Control
    /// Center, Notification Center and Spotlight.
    static let systemUIBundleIDs = ["com.apple.systemuiserver", "com.apple.controlcenter",
                                    "com.apple.notificationcenterui", "com.apple.Spotlight"]

    /// Open menus belonging to macOS itself (not the front app), such as a menu-bar extra.
    static func detectSystemMenus() -> [(pid: pid_t, blocker: ScreenBlocker)] {
        var found: [(pid_t, ScreenBlocker)] = []
        for id in systemUIBundleIDs {
            for app in NSRunningApplication.runningApplications(withBundleIdentifier: id) {
                let pid = app.processIdentifier
                let name = app.localizedName ?? "system"
                // Only menus: these processes keep idle windows and widgets on screen.
                for b in detect(pid: pid) where b.kind == .menu {
                    found.append((pid, ScreenBlocker(kind: .menu, title: "\(name) menu", frame: b.frame, buttons: [])))
                }
                // Control Center has no window at all until its panel or a module is open.
                if id == "com.apple.controlcenter" {
                    let ax = AXUIElementCreateApplication(pid)
                    AXUIElementSetMessagingTimeout(ax, 0.6)
                    for w in (value(ax, kAXWindowsAttribute) as? [AXUIElement]) ?? [] {
                        if let f = frame(of: w) {
                            found.append((pid, ScreenBlocker(kind: .popover, title: "Control Center", frame: f, buttons: [])))
                        }
                    }
                }
            }
        }
        return found
    }

    /// Closes open system menus with Escape, which goes to whichever menu is tracking the keyboard.
    private static func clearSystemMenus() async -> [ScreenBlocker] {
        let open = detectSystemMenus()
        guard !open.isEmpty, !IsSecureEventInputEnabled() else { return [] }
        let span = VoiceTelemetry.shared.begin("recovery.blocker")
        for _ in 0..<3 where !detectSystemMenus().isEmpty {
            postEscape()
            try? await Task.sleep(for: .milliseconds(180))
        }
        let left = detectSystemMenus().map(\.blocker)
        let cleared = open.map(\.blocker).filter { !left.contains($0) }
        VoiceTelemetry.shared.end(span, status: left.isEmpty ? "ok" : "partial", meta: [
            "found": open.map { "system_\($0.blocker.kind.rawValue):\($0.blocker.title.prefix(40))" }.joined(separator: "|"),
            "cleared": "\(cleared.count)"
        ])
        return cleared
    }

    private static func clear(_ blockers: [ScreenBlocker], pid: pid_t) async -> [ScreenBlocker] {
        guard !IsSecureEventInputEnabled(),
              NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return [] }
        let span = VoiceTelemetry.shared.begin("recovery.blocker")
        var cleared: [ScreenBlocker] = []
        // Menus first: while one is tracking, the app ignores everything else.
        for blocker in blockers.sorted(by: { order($0) < order($1) }) {
            if await clearOne(blocker, pid: pid) { cleared.append(blocker) }
        }
        VoiceTelemetry.shared.end(span, status: cleared.count == blockers.count ? "ok" : "partial", meta: [
            "found": blockers.map { "\($0.kind.rawValue):\($0.title.prefix(40))" }.joined(separator: "|"),
            "cleared": "\(cleared.count)"
        ])
        return cleared
    }

    private static func order(_ b: ScreenBlocker) -> Int {
        switch b.kind {
        case .menu: return 0
        case .popover: return 1
        case .alert, .sheet, .dialog: return 2
        }
    }

    private static func clearOne(_ blocker: ScreenBlocker, pid: pid_t) async -> Bool {
        let stillThere: () -> Bool = {
            detect(pid: pid).contains { $0.kind == blocker.kind && $0.title == blocker.title }
        }
        switch blocker.kind {
        case .menu, .popover:
            for _ in 0..<3 where stillThere() {
                pressEscape(pid: pid)
                try? await Task.sleep(for: .milliseconds(180))
            }
        case .alert, .sheet, .dialog:
            if let name = ScreenBlockerPolicy.dismissButton(blocker.buttons),
               let button = findButton(named: name, in: blocker, pid: pid) {
                AXUIElementPerformAction(button, kAXPressAction as CFString)
                try? await Task.sleep(for: .milliseconds(250))
            }
            for _ in 0..<2 where stillThere() {
                pressEscape(pid: pid)
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
        // A closing menu fades out for a moment, and the app ignores a click that lands meanwhile.
        try? await Task.sleep(for: .milliseconds(150))
        return !stillThere()
    }

    private static func findButton(named name: String, in blocker: ScreenBlocker, pid: pid_t) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        for window in (value(app, kAXWindowsAttribute) as? [AXUIElement]) ?? [] {
            let roots = [window] + children(window).filter { role($0) == "AXSheet" }
            for root in roots where frame(of: root) == blocker.frame {
                if let b = descendants(of: root, maxDepth: 6, where: { role($0) == kAXButtonRole && buttonTitle($0) == name }).first {
                    return b
                }
            }
        }
        return nil
    }

    private static func pressEscape(pid: pid_t) {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return }
        postEscape()
    }

    /// Posts one Escape. The safety monitor recognises it as Anees’s own key, so it never counts
    /// toward the Esc×2 emergency stop.
    private static func postEscape() {
        guard let source = CGEventSource(stateID: .hidSystemState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_Escape), keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_Escape), keyDown: false) else { return }
        GlobalSafetyMonitor.shared.markSyntheticKeyboard()
        down.post(tap: .cghidEventTap)
        GlobalSafetyMonitor.shared.markSyntheticKeyboard()
        up.post(tap: .cghidEventTap)
    }

    // MARK: Accessibility helpers

    private static func blocker(for root: AXUIElement, kind: ScreenBlocker.Kind) -> ScreenBlocker {
        let texts = descendants(of: root, maxDepth: 6) { role($0) == kAXStaticTextRole }
            .compactMap { (value($0, kAXValueAttribute) as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let name = title(root)
        let buttons = descendants(of: root, maxDepth: 6) { role($0) == kAXButtonRole && frame(of: $0) != nil }
            .map(buttonTitle).filter { !$0.isEmpty }
        return ScreenBlocker(kind: kind, title: name.isEmpty ? (texts.first ?? "a dialog") : name,
                             frame: frame(of: root), buttons: buttons)
    }

    private static func isAlert(_ window: AXUIElement) -> Bool {
        (value(window, kAXDescriptionAttribute) as? String) == "alert" || title(window).isEmpty
    }

    private static func buttonTitle(_ e: AXUIElement) -> String {
        let t = title(e)
        return t.isEmpty ? ((value(e, kAXDescriptionAttribute) as? String) ?? "") : t
    }

    private static func value(_ e: AXUIElement, _ attribute: String) -> AnyObject? {
        var ref: AnyObject?
        guard AXUIElementCopyAttributeValue(e, attribute as CFString, &ref) == .success else { return nil }
        return ref
    }

    private static func element(_ e: AXUIElement, _ attribute: String) -> AXUIElement? {
        guard let ref = value(e, attribute), CFGetTypeID(ref) == AXUIElementGetTypeID() else { return nil }
        return (ref as! AXUIElement)
    }

    private static func children(_ e: AXUIElement) -> [AXUIElement] {
        (value(e, kAXChildrenAttribute) as? [AXUIElement]) ?? []
    }

    private static func role(_ e: AXUIElement) -> String { (value(e, kAXRoleAttribute) as? String) ?? "" }
    private static func subrole(_ e: AXUIElement) -> String { (value(e, kAXSubroleAttribute) as? String) ?? "" }
    private static func title(_ e: AXUIElement) -> String { (value(e, kAXTitleAttribute) as? String) ?? "" }

    private static func frame(of e: AXUIElement) -> CGRect? {
        guard let pRef = value(e, kAXPositionAttribute), CFGetTypeID(pRef) == AXValueGetTypeID(),
              let sRef = value(e, kAXSizeAttribute), CFGetTypeID(sRef) == AXValueGetTypeID() else { return nil }
        var p = CGPoint.zero
        var s = CGSize.zero
        AXValueGetValue(pRef as! AXValue, .cgPoint, &p)
        AXValueGetValue(sRef as! AXValue, .cgSize, &s)
        guard s.width > 3, s.height > 3 else { return nil }
        return CGRect(origin: p, size: s)
    }

    private static func descendants(of root: AXUIElement, maxDepth: Int,
                                    where test: (AXUIElement) -> Bool) -> [AXUIElement] {
        var out: [AXUIElement] = []
        var queue: [(AXUIElement, Int)] = [(root, 0)]
        var visited = 0
        while !queue.isEmpty, visited < 1500 {
            let (node, depth) = queue.removeFirst()
            visited += 1
            if depth > 0, test(node) { out.append(node) }
            if depth < maxDepth { queue.append(contentsOf: children(node).map { ($0, depth + 1) }) }
        }
        return out
    }
}
#endif
