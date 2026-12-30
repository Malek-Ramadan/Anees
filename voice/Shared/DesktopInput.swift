#if os(macOS)
import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Security

/// Explicit post-action result states. Dispatched events are never retried automatically.
enum DesktopActionOutcome: Equatable {
    case verified(String)
    case sentUnverified(String)
    case cancelled(String)
    case failed(String)

    var tag: String {
        switch self {
        case .verified: return "Verified"
        case .sentUnverified: return "Sent (unverified)"
        case .cancelled: return "Cancelled"
        case .failed: return "Failed"
        }
    }

    var summary: String {
        switch self {
        case .verified(let detail): return "Verified · \(detail)"
        case .sentUnverified(let detail): return "Sent (unverified) · \(detail)"
        case .cancelled(let detail): return "Cancelled · \(detail)"
        case .failed(let detail): return "Failed · \(detail)"
        }
    }
}

/// Pure post-action verification rules shared by live execution and unit tests.
enum DesktopVerifier {
    struct TypingSnapshot: Equatable {
        let value: String?
        let selectionLocation: Int?
        let selectionLength: Int?
    }

    struct ControlSnapshot: Equatable {
        let valueDescription: String?
        let focusChanged: Bool
        let windowFrame: CGRect?
    }

    static func verifyTyping(literal: String, before: TypingSnapshot?, after: TypingSnapshot?, app: String) -> DesktopActionOutcome {
        guard let after else {
            return .sentUnverified("Sent typing to \(app), but couldn’t read back the field.")
        }
        if let afterVal = after.value {
            if let beforeVal = before?.value {
                let expectedDelta = literal.utf16.count - (before?.selectionLength ?? 0)
                if afterVal != beforeVal && (afterVal.contains(literal) || afterVal.utf16.count == beforeVal.utf16.count + expectedDelta) {
                    return .verified("Typed into \(app).")
                }
            } else if afterVal.contains(literal) {
                return .verified("Typed into \(app).")
            }
        }
        if let beforeLoc = before?.selectionLocation, let afterLoc = after.selectionLocation,
           afterLoc == beforeLoc + literal.utf16.count {
            return .verified("Typed into \(app).")
        }
        return .sentUnverified("Sent typing to \(app), but couldn’t confirm the updated text.")
    }

    static func verifyMove(expected: CGPoint, actual: CGPoint?, app: String) -> DesktopActionOutcome {
        guard let actual, hypot(actual.x - expected.x, actual.y - expected.y) <= 4.0 else {
            return .sentUnverified("Moved pointer in \(app), but couldn’t confirm cursor position.")
        }
        return .verified("Moved pointer in \(app).")
    }

    static func verifyInteraction(kind: String, before: ControlSnapshot?, after: ControlSnapshot?,
                                  frameChanged: Bool, app: String) -> DesktopActionOutcome {
        if after?.focusChanged == true {
            return .verified("\(kind) changed focus in \(app).")
        }
        if let beforeValue = before?.valueDescription, let afterValue = after?.valueDescription,
           beforeValue != afterValue {
            return .verified("\(kind) updated control state in \(app).")
        }
        if let beforeWindow = before?.windowFrame, let afterWindow = after?.windowFrame,
           beforeWindow != afterWindow {
            return .verified("\(kind) updated window layout in \(app).")
        }
        if frameChanged {
            return .verified("\(kind) updated the view in \(app).")
        }
        return .sentUnverified("Sent \(kind.lowercased()) to \(app), but couldn’t confirm a state change.")
    }
}

struct DesktopDispatchReceipt {
    let expectedPoint: CGPoint?
    let beforeTyping: DesktopVerifier.TypingSnapshot?
    let beforeControl: DesktopVerifier.ControlSnapshot?
    let targetControl: AXUIElement
}

/// Direct user commands only. Never parse model output or screen content here.
enum DesktopInput: Equatable {
    case move(Int, Int), click(Int, Int), scroll(Int), key(String), type(String)

    fileprivate static let keys = [
        "up": kVK_UpArrow, "down": kVK_DownArrow, "left": kVK_LeftArrow, "right": kVK_RightArrow,
        "tab": kVK_Tab, "escape": kVK_Escape, "page up": kVK_PageUp, "page down": kVK_PageDown
    ]

    static func parse(_ request: String) -> DesktopInput? {
        guard request.utf8.count <= 512, request.rangeOfCharacter(from: .controlCharacters) == nil,
              !request.contains(where: \.isNewline) else { return nil }
        let text = request.trimmingCharacters(in: .whitespaces)
        if text.prefix(5).lowercased() == "type " {
            let literal = String(text.dropFirst(5))
            return validLiteral(literal) ? .type(literal) : nil
        }
        var command = text.lowercased()
        if command.last == "." { command.removeLast() }
        switch command {
        case "scroll up": return .scroll(3)
        case "scroll down": return .scroll(-3)
        default: break
        }
        if command.hasPrefix("press ") {
            var key = String(command.dropFirst(6))
            for arrow in ["up", "down", "left", "right"] where key == "\(arrow) arrow" || key == "arrow \(arrow)" {
                key = arrow
            }
            return keys[key] == nil ? nil : .key(key)
        }
        for prefix in ["move to ", "move mouse to ", "move pointer to ", "click at ", "click "] where command.hasPrefix(prefix) {
            let coords = command.dropFirst(prefix.count)
            guard coords.range(of: #"^[0-9]{1,4}(?:, *| +)[0-9]{1,4}$"#, options: .regularExpression) != nil else { return nil }
            let parts = coords.split { $0 == "," || $0 == " " }
            guard parts.count == 2, let x = Int(parts[0]), let y = Int(parts[1]), x <= 1000, y <= 1000 else { return nil }
            return prefix.hasPrefix("move") ? .move(x, y) : .click(x, y)
        }
        return nil
    }

    static func selection(_ value: String) -> DesktopInput? {
        validLiteral(value) ? .type(value) : nil
    }

    fileprivate static func validLiteral(_ text: String) -> Bool {
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty, text.utf16.count <= 80,
              text.allSatisfy({ $0.utf16.count <= 16 }),
              text.range(of: #"[;|&$<>\\\x60]|\b(password|passphrase|passcode|secret|otp|pin|sudo|bash|zsh|osascript)\b|\bpress (enter|return)\b"#,
                         options: [.regularExpression, .caseInsensitive]) == nil else { return false }
        // Exclude private function keys, newlines, bidi controls and invisible formatting.
        return text.unicodeScalars.allSatisfy { scalar in
            switch scalar.properties.generalCategory {
            case .control, .format, .surrogate, .privateUse, .unassigned, .lineSeparator, .paragraphSeparator: return false
            case .spaceSeparator: return scalar == " "
            default: return true
            }
        }
    }

    var title: String {
        switch self {
        case .move(let x, let y): return "Move pointer to \(x), \(y) on the 0–1000 display grid"
        case .click(let x, let y): return "Click once at \(x), \(y) on the 0–1000 display grid"
        case .scroll(let amount): return "Scroll \(amount > 0 ? "up" : "down") three lines at the window center"
        case .key(let key): return "Press \(key.capitalized)"
        case .type(let text): return "Type “\(text)” in the focused field"
        }
    }
}

/// Shared macOS Accessibility / Quartz event-posting diagnostics.
/// Ad-hoc rebuilds change the binary CDHash and invalidate existing
/// Accessibility toggles, while `CGPreflightPostEventAccess()` can remain
/// false in-process until Anees is quit and reopened.
enum DesktopAccess {
    static func issueMessage(axTrusted: Bool = AXIsProcessTrusted(),
                             postEventAccess: Bool = CGPreflightPostEventAccess()) -> String? {
        if axTrusted && postEventAccess { return nil }
        if axTrusted {
            return "Accessibility is enabled, but macOS needs Anees to restart before sending clicks or typing. Quit Anees (⌘Q) and reopen it."
        }
        return "Allow this Anees app in System Settings → Privacy & Security → Accessibility. If Anees is already turned on after a rebuild, remove it (−), add this copy (+), then quit and reopen Anees."
    }

    static func privacySettingsURL(for message: String) -> URL? {
        let lower = message.lowercased()
        if lower.contains("screen") && lower.contains("recording") || lower.contains("تسجيل الشاشة") {
            return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
        }
        if lower.contains("accessibility") || lower.contains("إمكانية الوصول") {
            return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
        }
        if lower.contains("microphone") || lower.contains("إذن لاستخدام الميكروفون") {
            return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")
        }
        return nil
    }

    static func needsPrivacySettings(_ message: String?) -> Bool {
        guard let message else { return false }
        return privacySettingsURL(for: message) != nil
    }
}

private enum DesktopIssue: LocalizedError {
    case access(String), blocked, focus, point, field, invalid, event, held
    var errorDescription: String? {
        switch self {
        case .access(let message): return message
        case .blocked: return "Use a supported browser or Mac app with a normal window on the main display."
        case .focus: return "I couldn’t confirm the same app, window and focus. Keep the target in front and ask again."
        case .point: return "Choose a visible point inside the active window, away from the menu bar, Dock and screen edges."
        case .field: return "Use a normal editable text field. Secure input and protected controls are blocked."
        case .invalid: return "This command is unsupported or needs a new review."
        case .event: return "I couldn’t create the requested input event."
        case .held: return "Release modifier keys and mouse buttons, then ask again."
        }
    }
}

/// AX and Quartz use global points with Y increasing down. NSScreen uses
/// points with Y increasing up. A Retina screenshot's pixel size is irrelevant.
struct DesktopArea: Equatable {
    let bounds: CGRect
    let usable: CGRect

    init(bounds: CGRect, frame: CGRect, visible: CGRect) throws {
        guard bounds.width > 64, bounds.height > 64, frame.size == bounds.size,
              frame.contains(visible) else { throw DesktopIssue.point }
        self.bounds = bounds
        let content = CGRect(x: bounds.minX + visible.minX - frame.minX,
                             y: bounds.minY + frame.maxY - visible.maxY,
                             width: visible.width, height: visible.height)
        // Keep away from hot corners and auto-hiding system controls as well.
        usable = content.intersection(bounds.insetBy(dx: 4, dy: 4))
            .intersection(bounds.divided(atDistance: 32, from: .minYEdge).remainder)
        guard !usable.isEmpty else { throw DesktopIssue.point }
    }

    func point(x: Int, y: Int) throws -> CGPoint {
        guard (0...1000).contains(x), (0...1000).contains(y) else { throw DesktopIssue.point }
        let point = CGPoint(x: bounds.minX + bounds.width * CGFloat(x) / 1000,
                            y: bounds.minY + bounds.height * CGFloat(y) / 1000)
        guard usable.contains(point) else { throw DesktopIssue.point }
        return point
    }

    /// Maps a 0–1000 display-grid coordinate onto the display and clamps it strictly inside
    /// `usable` (inset from edges, menu bar, and Dock) so paint/canvas strokes near window
    /// boundaries clamp cleanly instead of failing with an out-of-bounds error.
    func clampedPoint(x: Int, y: Int, inset: CGFloat = 2) -> (point: CGPoint, clamped: Bool) {
        let clampedXGrid = max(0, min(1000, x))
        let clampedYGrid = max(0, min(1000, y))
        let raw = CGPoint(x: bounds.minX + bounds.width * CGFloat(clampedXGrid) / 1000,
                          y: bounds.minY + bounds.height * CGFloat(clampedYGrid) / 1000)
        let safeInset = min(inset, max(0, min(usable.width, usable.height) / 4))
        let minX = usable.minX + safeInset
        let maxX = usable.maxX - safeInset
        let minY = usable.minY + safeInset
        let maxY = usable.maxY - safeInset
        let cx = min(max(raw.x, minX), maxX)
        let cy = min(max(raw.y, minY), maxY)
        let wasClamped = (clampedXGrid != x) || (clampedYGrid != y) || abs(cx - raw.x) > 0.5 || abs(cy - raw.y) > 0.5
        return (CGPoint(x: cx, y: cy), wasClamped)
    }
}

@MainActor
struct DesktopTarget {
    let name: String
    let pid: pid_t
    private let app: NSRunningApplication
    private let display: CGDirectDisplayID
    private let area: DesktopArea
    private let window: AXUIElement
    private let frame: CGRect
    private let focus: AXUIElement
    private var review: Review?

    // Copies of a prepared struct share a single attempt, even on failure.
    private final class Review {
        let input: DesktopInput
        let control: AXUIElement
        let expires = ContinuousClock.now.advanced(by: .seconds(30))
        var consumed = false
        init(_ input: DesktopInput, _ control: AXUIElement) {
            self.input = input
            self.control = control
        }
    }

    // Check the running code as well as the identifier. Browser signing IDs
    // follow Apple's password-manager-resources browser distribution list.
    static func signingRequirement(for id: String) -> String? {
        let team: String
        switch id {
        case "com.apple.Safari", "com.apple.TextEdit", "com.apple.Notes", "com.apple.Preview",
             "com.apple.mail", "com.apple.finder", "com.apple.iCal", "com.apple.calculator":
            return "identifier \"\(id)\" and anchor apple"
        case "com.apple.iWork.Pages", "com.apple.iWork.Numbers", "com.apple.iWork.Keynote": team = "74J34U3R6X"
        case "com.microsoft.Outlook", "com.microsoft.Word", "com.microsoft.Excel",
             "com.microsoft.Powerpoint", "com.microsoft.edgemac": team = "UBF8T346G9"
        case "com.google.Chrome": team = "EQHXZ8M8AV"
        case "org.mozilla.firefox": team = "43AQ936H96"
        case "com.brave.Browser": team = "KL8N8XSYF4"
        case "company.thebrowser.Browser": team = "S6N382Y83G"
        case "com.vivaldi.Vivaldi": team = "4XF3XNRN6Y"
        default: return nil
        }
        return "identifier \"\(id)\" and anchor apple generic and certificate leaf[subject.OU] = \"\(team)\""
    }

    static func capture(display: CGDirectDisplayID) throws -> DesktopTarget {
        try Task.checkCancellation()
        if let message = DesktopAccess.issueMessage() { throw DesktopIssue.access(message) }
        guard !IsSecureEventInputEnabled() else { throw DesktopIssue.field }
        guard let app = NSWorkspace.shared.frontmostApplication, app.isActive, app.activationPolicy == .regular,
              app.processIdentifier > 0, app.processIdentifier != getpid(),
              let id = app.bundleIdentifier, let requirement = signingRequirement(for: id) else { throw DesktopIssue.blocked }
        let pid = app.processIdentifier
        var guest: SecCode?
        var rule: SecRequirement?
        let attributes = [kSecGuestAttributePid as String: pid] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &guest) == errSecSuccess, let guest,
              SecRequirementCreateWithString(requirement as CFString, [], &rule) == errSecSuccess, let rule,
              SecCodeCheckValidity(guest, [], rule) == errSecSuccess else { throw DesktopIssue.blocked }
        guard display == CGMainDisplayID(), let screen = NSScreen.screens.first,
              (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == display
        else { throw DesktopIssue.point }
        let area = try DesktopArea(bounds: CGDisplayBounds(display), frame: screen.frame, visible: screen.visibleFrame)
        let root = AXUIElementCreateApplication(pid)
        let window = try element(root, kAXFocusedWindowAttribute)
        guard try attribute(window, kAXSubroleAttribute) as? String == kAXStandardWindowSubrole,
              try attribute(window, kAXModalAttribute) as? Bool == false else { throw DesktopIssue.blocked }
        let frame = try rect(window)
        guard area.usable.contains(CGPoint(x: frame.midX, y: frame.midY)) else { throw DesktopIssue.point }
        let focus = try element(root, kAXFocusedUIElementAttribute)
        let target = DesktopTarget(name: app.localizedName ?? id, pid: pid, app: app, display: display,
                                   area: area, window: window, frame: frame, focus: focus)
        try target.checkControl(focus)
        return target
    }

    /// Only called after the user approves reading from this bound window.
    /// Never pass selected content to a prompt, command parser, or pasteboard.
    func selectionForTransfer() throws -> DesktopInput {
        try confirmFocus()
        try checkControl(focus)
        guard let role = try Self.attribute(focus, kAXRoleAttribute) as? String,
              [kAXTextAreaRole, kAXTextFieldRole].contains(role),
              try Self.attribute(focus, kAXFocusedAttribute) as? Bool == true,
              try Self.attribute(focus, kAXEnabledAttribute) as? Bool == true,
              try Self.rect(focus).intersects(frame.intersection(area.usable)),
              let range = try Self.attribute(focus, kAXSelectedTextRangeAttribute),
              CFGetTypeID(range) == AXValueGetTypeID() else { throw DesktopIssue.field }
        var span = CFRange()
        guard AXValueGetValue(range as! AXValue, .cfRange, &span), (1...80).contains(span.length),
              let value = try Self.attribute(focus, kAXSelectedTextAttribute) as? String,
              value.utf16.count == span.length, let literal = DesktopInput.selection(value) else {
            throw ScreenFailure(message: "Select 1–80 characters of ordinary single-line text and try again.")
        }
        try confirmFocus()
        return literal
    }

    func prepared(for input: DesktopInput) throws -> DesktopTarget {
        guard review == nil else { throw DesktopIssue.invalid }
        try confirmFocus()
        var copy = self
        copy.review = Review(input, try resolve(input).control)
        return copy
    }

    private func confirmFocus() throws {
        let current = try Self.capture(display: display)
        guard !app.isTerminated, app == current.app, current.pid == pid, current.area == area,
              current.frame == frame, CFEqual(current.window, window), CFEqual(current.focus, focus)
        else { throw DesktopIssue.focus }
    }

    private static func attribute(_ item: AXUIElement, _ key: String, optional: Bool = false) throws -> CFTypeRef? {
        AXUIElementSetMessagingTimeout(item, 0.15)
        var result: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(item, key as CFString, &result)
        if optional && (status == .attributeUnsupported || status == .noValue) { return nil }
        guard status == .success else { throw DesktopIssue.focus }
        return result
    }

    private static func element(_ item: AXUIElement, _ key: String) throws -> AXUIElement {
        guard let value = try attribute(item, key), CFGetTypeID(value) == AXUIElementGetTypeID() else { throw DesktopIssue.focus }
        return value as! AXUIElement
    }

    private static func rect(_ item: AXUIElement) throws -> CGRect {
        var origin = CGPoint.zero
        var size = CGSize.zero
        guard let pos = try attribute(item, kAXPositionAttribute), CFGetTypeID(pos) == AXValueGetTypeID(),
              let dims = try attribute(item, kAXSizeAttribute), CFGetTypeID(dims) == AXValueGetTypeID(),
              AXValueGetValue(pos as! AXValue, .cgPoint, &origin),
              AXValueGetValue(dims as! AXValue, .cgSize, &size), size.width > 0, size.height > 0
        else { throw DesktopIssue.point }
        return CGRect(origin: origin, size: size)
    }

    private func checkControl(_ item: AXUIElement) throws {
        var owner: pid_t = 0
        guard AXUIElementGetPid(item, &owner) == .success, owner == pid else { throw DesktopIssue.focus }
        if CFEqual(item, window) { return }
        guard CFEqual(try Self.element(item, kAXWindowAttribute), window),
              CFEqual(try Self.element(item, kAXTopLevelUIElementAttribute), window) else { throw DesktopIssue.focus }
        let role = try Self.attribute(item, kAXRoleAttribute) as? String
        let subrole = try Self.attribute(item, kAXSubroleAttribute, optional: true) as? String
        let protected = try Self.attribute(item, "AXProtectedContent", optional: true) as? Bool
        guard let role, role != kAXSecureTextFieldSubrole, subrole != kAXSecureTextFieldSubrole,
              protected != true else { throw DesktopIssue.field }
    }

    private func resolve(_ input: DesktopInput) throws -> (control: AXUIElement, point: CGPoint?) {
        let point: CGPoint
        switch input {
        case .type(let text):
            var editable = DarwinBoolean(false)
            guard DesktopInput.validLiteral(text), let id = app.bundleIdentifier,
                  !["com.apple.finder", "com.apple.iCal", "com.apple.calculator", "com.microsoft.Excel", "com.apple.iWork.Numbers"].contains(id),
                  let role = try Self.attribute(focus, kAXRoleAttribute) as? String,
                  [kAXTextFieldRole, kAXTextAreaRole].contains(role),
                  try Self.attribute(focus, kAXEnabledAttribute) as? Bool == true,
                  try Self.attribute(focus, kAXFocusedAttribute) as? Bool == true,
                  AXUIElementIsAttributeSettable(focus, kAXSelectedTextAttribute as CFString, &editable) == .success,
                  editable.boolValue, try Self.rect(focus).intersects(frame.intersection(area.usable))
            else { throw DesktopIssue.field }
            return (focus, nil)
        case .key(let key):
            guard DesktopInput.keys[key] != nil else { throw DesktopIssue.invalid }
            return (focus, nil)
        case .move(let x, let y), .click(let x, let y):
            point = try area.point(x: x, y: y)
        case .scroll(let amount):
            guard amount == 3 || amount == -3 else { throw DesktopIssue.invalid }
            point = CGPoint(x: frame.midX, y: frame.midY)
        }
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.15)
        var hit: AXUIElement?
        guard frame.contains(point), area.usable.contains(point),
              AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &hit) == .success,
              let hit else { throw DesktopIssue.point }
        try checkControl(hit)
        return (hit, point)
    }

    /// Bounded read-only Accessibility query for focused window geometry.
    /// Returns nil when Accessibility trust is absent or the window is unavailable.
    static func focusedWindowFrame(for pid: pid_t) -> CGRect? {
        guard pid > 0, AXIsProcessTrusted() else { return nil }
        let root = AXUIElementCreateApplication(pid)
        guard let window = try? element(root, kAXFocusedWindowAttribute) else { return nil }
        return try? rect(window)
    }

    private func readTypingSnapshot() -> DesktopVerifier.TypingSnapshot? {
        guard !app.isTerminated, AXIsProcessTrusted(), !IsSecureEventInputEnabled() else { return nil }
        let value = (try? Self.attribute(focus, kAXValueAttribute, optional: true) as? String)
            .map { String($0.suffix(512)) }
        var location: Int?
        var length: Int?
        if let range = try? Self.attribute(focus, kAXSelectedTextRangeAttribute, optional: true),
           CFGetTypeID(range) == AXValueGetTypeID() {
            var span = CFRange()
            if AXValueGetValue(range as! AXValue, .cfRange, &span) {
                location = span.location
                length = span.length
            }
        }
        guard value != nil || location != nil else { return nil }
        return DesktopVerifier.TypingSnapshot(value: value, selectionLocation: location, selectionLength: length)
    }

    private func readControlSnapshot(control: AXUIElement, checkFocusChanged: Bool) -> DesktopVerifier.ControlSnapshot? {
        guard !app.isTerminated, AXIsProcessTrusted() else { return nil }
        let root = AXUIElementCreateApplication(pid)
        let currentFocus = try? Self.element(root, kAXFocusedUIElementAttribute)
        let focusChanged = checkFocusChanged && currentFocus.map { !CFEqual($0, focus) } == true
        let rawValue = try? Self.attribute(control, kAXValueAttribute, optional: true)
        let valueDescription: String?
        if let text = rawValue as? String { valueDescription = "s:\(text.utf16.count):\(text.prefix(40))" }
        else if let number = rawValue as? NSNumber { valueDescription = "n:\(number.stringValue)" }
        else { valueDescription = nil }
        let windowFrame = try? Self.rect(window)
        return DesktopVerifier.ControlSnapshot(valueDescription: valueDescription,
                                               focusChanged: focusChanged,
                                               windowFrame: windowFrame)
    }

    /// The caller owns user confirmation. Only a prepared, unchanged target
    /// can dispatch. Posting an event does not prove that the app handled it;
    /// callers should run `verify(_:receipt:beforeFrame:afterFrame:)` afterward.
    @discardableResult
    func perform(_ input: DesktopInput) throws -> DesktopDispatchReceipt {
        guard let review, !review.consumed, review.input == input else { throw DesktopIssue.invalid }
        review.consumed = true
        guard let source = CGEventSource(stateID: .privateState) else { throw DesktopIssue.event }
        let beforeTyping: DesktopVerifier.TypingSnapshot? = if case .type = input { readTypingSnapshot() } else { nil }
        let beforeControl: DesktopVerifier.ControlSnapshot? = if case .type = input { nil } else {
            readControlSnapshot(control: review.control, checkFocusChanged: false)
        }
        var dispatchedPoint: CGPoint?
        func validate() throws -> CGPoint? {
            try confirmFocus()
            let target = try resolve(input)
            guard CFEqual(target.control, review.control), !app.isTerminated, app.isActive,
                  NSWorkspace.shared.frontmostApplication == app, ContinuousClock.now < review.expires
            else { throw DesktopIssue.focus }
            guard !IsSecureEventInputEnabled() else { throw DesktopIssue.field }
            let flags: CGEventFlags = [.maskControl, .maskAlternate, .maskCommand, .maskShift, .maskSecondaryFn]
            guard CGEventSource.flagsState(.combinedSessionState).intersection(flags).isEmpty,
                  NSEvent.pressedMouseButtons == 0 else { throw DesktopIssue.held }
            try Task.checkCancellation()
            return target.point
        }
        func press(_ code: Int, _ units: [UInt16] = []) throws {
            guard let down = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(code), keyDown: true),
                  let up = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(code), keyDown: false)
            else { throw DesktopIssue.event }
            _ = try validate()
            for event in [down, up] {
                event.flags = []
                if !units.isEmpty { event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units) }
                event.postToPid(pid)
            }
        }
        switch input {
        case .key(let key):
            guard let code = DesktopInput.keys[key] else { throw DesktopIssue.invalid }
            try press(code)
        case .type(let text):
            guard DesktopInput.validLiteral(text) else { throw DesktopIssue.invalid }
            // Short UTF-16 blocks, without splitting a grapheme or using the clipboard.
            var units = [UInt16]()
            for character in text {
                if units.count + character.utf16.count > 16 {
                    try press(0, units)
                    units.removeAll(keepingCapacity: true)
                }
                units.append(contentsOf: character.utf16)
            }
            if !units.isEmpty { try press(0, units) }
        case .scroll(let amount):
            guard let point = try validate(),
                  let event = CGEvent(scrollWheelEvent2Source: source, units: .line, wheelCount: 1,
                                      wheel1: Int32(amount), wheel2: 0, wheel3: 0) else { throw DesktopIssue.event }
            dispatchedPoint = point
            event.location = point
            event.postToPid(pid)
        case .move, .click:
            guard let point = try validate() else { throw DesktopIssue.point }
            dispatchedPoint = point
            func mouse(_ kind: CGEventType) throws -> CGEvent {
                guard let event = CGEvent(mouseEventSource: source, mouseType: kind, mouseCursorPosition: point,
                                          mouseButton: .left) else { throw DesktopIssue.event }
                return event
            }
            if case .move = input {
                let event = try mouse(.mouseMoved)
                guard CGWarpMouseCursorPosition(point) == .success else { throw DesktopIssue.event }
                event.postToPid(pid)
            } else {
                _ = CGWarpMouseCursorPosition(point)
                (try? mouse(.mouseMoved))?.post(tap: .cghidEventTap)
                let down = try mouse(.leftMouseDown), up = try mouse(.leftMouseUp)
                for event in [down, up] {
                    event.setIntegerValueField(.mouseEventClickState, value: 1)
                    event.postToPid(pid)
                }
            }
        }
        return DesktopDispatchReceipt(expectedPoint: dispatchedPoint,
                                      beforeTyping: beforeTyping,
                                      beforeControl: beforeControl,
                                      targetControl: review.control)
    }

    /// Bounded, read-only post-action verification. Never retries a dispatched input.
    func verify(_ input: DesktopInput, receipt: DesktopDispatchReceipt,
                beforeFrame: DesktopFrame, afterFrame: DesktopFrame?) -> DesktopActionOutcome {
        switch input {
        case .type(let text):
            return DesktopVerifier.verifyTyping(literal: text, before: receipt.beforeTyping,
                                                after: readTypingSnapshot(), app: name)
        case .move:
            let actual = CGEvent(source: nil)?.location
            guard let expected = receipt.expectedPoint else {
                return .sentUnverified("Moved pointer in \(name), but couldn’t confirm cursor position.")
            }
            return DesktopVerifier.verifyMove(expected: expected, actual: actual, app: name)
        case .click, .scroll, .key:
            let kind: String
            switch input {
            case .click: kind = "Click"
            case .scroll: kind = "Scroll"
            case .key(let key): kind = "\(key.capitalized) key"
            default: kind = "Input"
            }
            let afterControl = readControlSnapshot(control: receipt.targetControl, checkFocusChanged: true)
            let frameChanged = afterFrame.map { $0.stamp != beforeFrame.stamp && !DesktopChange.stable(beforeFrame, $0, input) } ?? false
            return DesktopVerifier.verifyInteraction(kind: kind, before: receipt.beforeControl,
                                                     after: afterControl, frameChanged: frameChanged, app: name)
        }
    }
}
#endif
