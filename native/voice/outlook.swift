#if os(macOS)
import AppKit
import ApplicationServices

@MainActor
enum OutlookFilter {
    static func showUnread() async throws -> String {
        try Task.checkCancellation()
        guard let outlook = NSWorkspace.shared.frontmostApplication,
              outlook.bundleIdentifier == "com.microsoft.Outlook" else { throw OutlookIssue.focus }
        // The SDK exposes kAXTrustedCheckOptionPrompt as a mutable C global.
        let options = ["AXTrustedCheckOptionPrompt": true]
        guard AXIsProcessTrustedWithOptions(options as CFDictionary) else { throw OutlookIssue.access }
        let menu = OutlookMenu(pid: outlook.processIdentifier)
        return try await apply { selectIfNeeded in try await menu.checked(selectIfNeeded: selectIfNeeded) }
    }

    // Only the first pass may press anything. Even a timed-out AXPress may
    // have toggled the filter, so retrying the action could undo the request.
    static func apply(_ check: (Bool) async throws -> Bool) async throws -> String {
        try Task.checkCancellation()
        if try await check(true) { return "Outlook is already showing unread mail." }
        for delay in [80, 160, 300] {
            try await Task.sleep(for: .milliseconds(delay))
            do {
                if try await check(false) { return "Outlook is showing unread mail." }
            } catch OutlookIssue.menu {
                // Menu items may be rebuilt just after filtering.
            } catch is OutlookIssue {
                throw OutlookIssue.unverified
            }
        }
        throw OutlookIssue.unverified
    }
}

enum OutlookIssue: LocalizedError {
    case access, focus, menu, state, unverified
    var errorDescription: String? {
        switch self {
        case .access: return "Allow this Anees app in System Settings → Privacy & Security → Accessibility. Return to Outlook and ask again."
        case .focus: return "Keep Outlook in front with a mail folder open, then ask again."
        case .menu: return "I couldn’t find the Unread filter. Open a mail folder in Outlook and check View → Filter By → Unread."
        case .state: return "I couldn’t read the Unread checkmark in Outlook. I left the filter alone."
        case .unverified: return "I couldn’t confirm the change. Check View → Filter By → Unread in Outlook."
        }
    }
}

// Keep synchronous cross-process AX calls off the audio and main threads.
// Only inspect menu controls. Never enumerate windows, message rows or text.
private actor OutlookMenu {
    let pid: pid_t
    let app: AXUIElement
    init(pid: pid_t) {
        self.pid = pid
        app = AXUIElementCreateApplication(pid)
    }

    private func value(_ item: AXUIElement, _ attribute: String) throws -> CFTypeRef? {
        try Task.checkCancellation()
        AXUIElementSetMessagingTimeout(item, 0.25)
        var result: CFTypeRef?
        switch AXUIElementCopyAttributeValue(item, attribute as CFString, &result) {
        case .success: return result
        case .noValue: return nil
        case .attributeUnsupported where attribute == kAXTitleAttribute: return nil // separator
        case .apiDisabled: throw OutlookIssue.access
        default: throw OutlookIssue.menu
        }
    }

    private func child(_ parent: AXUIElement, _ role: String, _ titles: [String] = []) throws -> AXUIElement {
        guard let children = try value(parent, kAXChildrenAttribute) as? [AXUIElement],
              children.count <= 128 else { throw OutlookIssue.menu }
        let matches = try children.filter { item in
            guard try value(item, kAXRoleAttribute) as? String == role else { return false }
            if titles.isEmpty { return true }
            let title = try value(item, kAXTitleAttribute) as? String ?? ""
            return titles.contains { $0.caseInsensitiveCompare(title) == .orderedSame }
        }
        guard matches.count == 1 else { throw OutlookIssue.menu }
        return matches[0]
    }

    private func requireFocus() throws {
        guard try value(app, kAXFrontmostAttribute) as? Bool == true else { throw OutlookIssue.focus }
    }

    func checked(selectIfNeeded: Bool) throws -> Bool {
        try requireFocus()
        guard let bar = try value(app, kAXMenuBarAttribute),
              CFGetTypeID(bar) == AXUIElementGetTypeID() else { throw OutlookIssue.menu }
        let view = try child(bar as! AXUIElement, kAXMenuBarItemRole, ["View", "عرض"])
        let filter = try child(child(view, kAXMenuRole), kAXMenuItemRole, ["Filter By", "تصفية حسب"])
        let unread = try child(child(filter, kAXMenuRole), kAXMenuItemRole, ["Unread", "غير مقروء"])
        var owner: pid_t = 0
        guard AXUIElementGetPid(unread, &owner) == .success, owner == pid,
              try value(unread, kAXEnabledAttribute) as? Bool == true else { throw OutlookIssue.menu }
        try requireFocus()
        var mark: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(unread, kAXMenuItemMarkCharAttribute as CFString, &mark)
        if try outlookMarkChecked(status, mark as? String) { return true }
        if selectIfNeeded {
            try requireFocus()
            try Task.checkCancellation()
            let result = AXUIElementPerformAction(unread, kAXPressAction as CFString)
            guard result == .success || result == .cannotComplete else { throw OutlookIssue.menu }
        }
        return false
    }
}

// AXNoValue means this menu item has no mark. An unsupported attribute,
// failed query or mixed-state dash is not evidence that the filter is off.
func outlookMarkChecked(_ status: AXError, _ mark: String?) throws -> Bool {
    if status == .noValue { return false }
    guard status == .success, let mark else { throw OutlookIssue.state }
    if mark.isEmpty { return false }
    guard mark == "✓" || mark == "✔" else { throw OutlookIssue.state }
    return true
}
#endif
