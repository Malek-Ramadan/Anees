#if os(macOS)
import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Foundation

// MARK: - Excel through its own interface
//
// Anees changes Excel the way a person does: it moves the visible pointer to the Name Box,
// the menu bar, dialog fields and sheet tabs, clicks, and types. Every change therefore lands
// in Excel’s own Undo history, so Edit → Undo and Command+Z keep working after Anees is closed.
//
// Scripting (JXA) is used only to read the workbook: reads and selections leave Excel’s Undo
// history intact, but a single scripted write erases all of it. Nothing here writes through
// scripting.

struct ExcelUIError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

/// One level of an Excel menu path, matched on the visible title.
struct ExcelMenuStep {
    let label: String
    let matches: (String) -> Bool

    static func named(_ names: String...) -> ExcelMenuStep {
        let wanted = Set(names.map(ExcelUIDriver.normalizedTitle))
        return ExcelMenuStep(label: names.first ?? "") { wanted.contains(ExcelUIDriver.normalizedTitle($0)) }
    }

    static func prefixed(_ prefix: String) -> ExcelMenuStep {
        let start = ExcelUIDriver.normalizedTitle(prefix)
        return ExcelMenuStep(label: prefix) { ExcelUIDriver.normalizedTitle($0).hasPrefix(start) }
    }
}

/// What Anees reads from the active workbook before acting. Read-only.
struct ExcelSheetState: Decodable, Equatable {
    struct Table: Decodable, Equatable {
        let name: String
        let addr: String
    }

    var books: Int?
    var wb: String?
    var path: String?
    var sheet: String?
    var sheets: [String]?
    var used: String?
    var usedBlank: Bool?
    var ur: Int?
    var uc: Int?
    var urows: Int?
    var ucols: Int?
    var active: String?
    var sel: String?
    var tables: [Table]?
    var charts: [String]?
    var region: String?
    var regionBlank: Bool?
    var rr: Int?
    var rc: Int?
    var rrows: Int?
    var rcols: Int?
    var headers: [String]?
    var regionTable: String?
    var probeBlank: Bool?
    var formulas: [[String]]?
    var bold: Bool?
    var italic: Bool?
    var frozen: Bool?
}

// MARK: - Pointer, keyboard and Accessibility driver

@MainActor
final class ExcelUIDriver {
    let pid: pid_t
    let appElement: AXUIElement
    private let display: CGDirectDisplayID
    private let overlay: DesktopOverlay
    private let speed: CopilotActionSpeed
    private let source: CGEventSource

    private init(pid: pid_t, display: CGDirectDisplayID, overlay: DesktopOverlay,
                 speed: CopilotActionSpeed, source: CGEventSource) {
        self.pid = pid
        self.appElement = AXUIElementCreateApplication(pid)
        self.display = display
        self.overlay = overlay
        self.speed = speed
        self.source = source
        AXUIElementSetMessagingTimeout(appElement, 1.5)
    }

    /// Brings Excel to the front and checks that it can be driven safely.
    /// With no workbook open (Excel’s start screen or an empty menu bar), opens one with
    /// File → New, as a person would before drawing a table. Otherwise applies the same checks
    /// as `attach(requireWorkbook: true)`.
    func ensureWorkbook() async throws {
        if documentWindow() == nil {
            try await chooseMenu([.named("File"), .named("New")], label: "New workbook")
            guard try await waitFor(5.0, { () -> Bool? in documentWindow() != nil ? true : nil }) == true else {
                throw ExcelUIError("Excel didn’t open a new workbook.")
            }
            try await Task.sleep(for: .milliseconds(400))
        }
        try await clearBlockers()
        try await finishCellEditing()
    }

    /// Closes open menus, pop-ups and dialogs in Excel without confirming anything, and fails only
    /// if one is still open afterwards.
    func clearBlockers() async throws {
        try ensureFront()
        await ScreenBlockers.clearAll(pid: pid)
        if let blocking = modalTitle() {
            throw ExcelUIError("Excel is showing “\(blocking)”, and Anees couldn’t close it safely. Close it, then ask again.")
        }
    }

    static func attach(display: CGDirectDisplayID, overlay: DesktopOverlay, speed: CopilotActionSpeed,
                       requireWorkbook: Bool = true) async throws -> ExcelUIDriver {
        guard AXIsProcessTrusted() else {
            throw ExcelUIError("Anees needs Accessibility permission (System Settings → Privacy & Security → Accessibility) to work in Excel with the pointer.")
        }
        guard !IsSecureEventInputEnabled() else {
            throw ExcelUIError("Paused: a password field is active, so Anees will not type.")
        }
        guard let app = await MacOfficeBridge.activateApp(.excel, launchIfNeeded: !requireWorkbook) else {
            throw ExcelUIError("Microsoft Excel is not running.")
        }
        guard let source = CGEventSource(stateID: .hidSystemState) else {
            throw ExcelUIError("Couldn’t create input events.")
        }
        source.localEventsSuppressionInterval = 0
        let driver = ExcelUIDriver(pid: app.processIdentifier, display: display, overlay: overlay,
                                   speed: speed, source: source)
        for _ in 0..<30 where NSWorkspace.shared.frontmostApplication?.processIdentifier != app.processIdentifier {
            try await Task.sleep(for: .milliseconds(50))
        }
        try driver.ensureFront()
        // A menu left open blocks Excel’s clicks and its Automation reads, and a leftover notice
        // swallows clicks: clear them as a person would before starting.
        try await driver.clearBlockers()
        if requireWorkbook {
            guard driver.documentWindow() != nil else {
                throw ExcelUIError("Open a workbook in Microsoft Excel first.")
            }
            try await driver.finishCellEditing()
        }
        return driver
    }

    // MARK: Safety

    /// Every click and key press is preceded by this check, so input never lands in another app.
    func ensureFront() throws {
        try Task.checkCancellation()
        guard !IsSecureEventInputEnabled() else {
            throw ExcelUIError("Paused: a password field is active, so Anees will not type.")
        }
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else {
            throw ExcelUIError("Stopped: Excel is no longer the front app, so Anees did not click or type anything else.")
        }
    }

    // MARK: Pointer

    func glide(to point: CGPoint, label: String) async throws {
        try ensureFront()
        let start = CGEvent(source: nil)?.location ?? point
        let path = AgentExecutor.mouseTrajectory(from: start, to: point, speed: speed)
        for p in path {
            try Task.checkCancellation()
            GlobalSafetyMonitor.shared.markSyntheticMouse(at: p)
            CGWarpMouseCursorPosition(p)
            CGEvent.plainMouse(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left)?
                .post(tap: .cghidEventTap)
            overlay.showLiveCursor(display: display, quartzPoint: p, clicking: false, label: label)
            if path.count > 1 {
                try await Task.sleep(for: .milliseconds(speed.moveStepDelayMs))
            }
        }
    }

    func click(at point: CGPoint, label: String, count: Int = 1) async throws {
        try await glide(to: point, label: label)
        try await Task.sleep(for: .milliseconds(speed.clickSettleMs))
        try ensureFront()
        overlay.showLiveCursor(display: display, quartzPoint: point, clicking: true, label: label)
        for n in 1...max(1, count) {
            guard let down = CGEvent.plainMouse(mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: point, mouseButton: .left),
                  let up = CGEvent.plainMouse(mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: point, mouseButton: .left) else {
                throw ExcelUIError("Couldn’t create a click.")
            }
            down.setIntegerValueField(.mouseEventClickState, value: Int64(n))
            up.setIntegerValueField(.mouseEventClickState, value: Int64(n))
            GlobalSafetyMonitor.shared.markSyntheticMouse(at: point)
            down.post(tap: .cghidEventTap)
            try await Task.sleep(for: .milliseconds(speed.clickHoldMs))
            GlobalSafetyMonitor.shared.markSyntheticMouse(at: point)
            up.post(tap: .cghidEventTap)
            if n < count { try await Task.sleep(for: .milliseconds(70)) }
        }
        try await Task.sleep(for: .milliseconds(140))
    }

    func click(_ element: AXUIElement, label: String, xFraction: CGFloat = 0.5) async throws {
        guard let f = Self.frame(of: element) else {
            throw ExcelUIError("Couldn’t locate “\(label)” on screen.")
        }
        try await click(at: CGPoint(x: f.minX + f.width * xFraction, y: f.midY), label: label)
    }

    // MARK: Keyboard

    func press(_ code: Int, flags: CGEventFlags = [], character: Character? = nil) async throws {
        try ensureFront()
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(code), keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(code), keyDown: false) else {
            throw ExcelUIError("Couldn’t create a key press.")
        }
        let units = character.map { Array(String($0).utf16) } ?? []
        for event in [down, up] {
            event.flags = flags
            if !units.isEmpty { event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units) }
        }
        GlobalSafetyMonitor.shared.markSyntheticKeyboard()
        down.post(tap: .cghidEventTap)
        try await Task.sleep(for: .milliseconds(12))
        GlobalSafetyMonitor.shared.markSyntheticKeyboard()
        up.post(tap: .cghidEventTap)
        try await Task.sleep(for: .milliseconds(max(30, speed.keyDelayMs * 2)))
    }

    /// Types text character by character. Each event carries its Unicode text, so the result
    /// does not depend on the active keyboard layout.
    func type(_ text: String) async throws {
        for ch in text {
            let mapped = AgentExecutor.asciiKeyMapping(for: ch)
            try await press(mapped?.code ?? 0, flags: (mapped?.shift ?? false) ? .maskShift : [], character: ch)
        }
    }

    // MARK: Accessibility reads

    nonisolated static func normalizedTitle(_ raw: String) -> String {
        var t = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while t.hasSuffix("…") || t.hasSuffix(".") { t.removeLast() }
        return t.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }

    static func value(_ element: AXUIElement, _ attribute: String) -> AnyObject? {
        var ref: AnyObject?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &ref) == .success else { return nil }
        return ref
    }

    static func element(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
        guard let ref = value(element, attribute), CFGetTypeID(ref) == AXUIElementGetTypeID() else { return nil }
        return (ref as! AXUIElement)
    }

    static func string(_ element: AXUIElement, _ attribute: String) -> String {
        (value(element, attribute) as? String) ?? ""
    }

    static func children(_ element: AXUIElement) -> [AXUIElement] {
        (value(element, kAXChildrenAttribute) as? [AXUIElement]) ?? []
    }

    static func role(_ e: AXUIElement) -> String { string(e, kAXRoleAttribute) }
    static func subrole(_ e: AXUIElement) -> String { string(e, kAXSubroleAttribute) }
    static func title(_ e: AXUIElement) -> String { string(e, kAXTitleAttribute) }
    static func identifier(_ e: AXUIElement) -> String { string(e, "AXIdentifier") }
    static func label(_ e: AXUIElement) -> String { string(e, kAXDescriptionAttribute) }
    static func textValue(_ e: AXUIElement) -> String { (value(e, kAXValueAttribute) as? String) ?? "" }
    static func intValue(_ e: AXUIElement) -> Int { (value(e, kAXValueAttribute) as? NSNumber)?.intValue ?? 0 }

    static func isEnabled(_ e: AXUIElement) -> Bool {
        (value(e, kAXEnabledAttribute) as? Bool) ?? true
    }

    /// Screen frame in global top-left coordinates (the same space as mouse events), or nil
    /// when the element is not on screen (closed menus report a zero size).
    static func frame(of e: AXUIElement) -> CGRect? {
        guard let pRef = value(e, kAXPositionAttribute), CFGetTypeID(pRef) == AXValueGetTypeID(),
              let sRef = value(e, kAXSizeAttribute), CFGetTypeID(sRef) == AXValueGetTypeID() else { return nil }
        var p = CGPoint.zero
        var s = CGSize.zero
        AXValueGetValue(pRef as! AXValue, .cgPoint, &p)
        AXValueGetValue(sRef as! AXValue, .cgSize, &s)
        guard s.width > 3, s.height > 3 else { return nil }
        return CGRect(origin: p, size: s)
    }

    static func descendant(of root: AXUIElement, maxDepth: Int = 10,
                           where test: (AXUIElement) -> Bool) -> AXUIElement? {
        var queue: [(AXUIElement, Int)] = [(root, 0)]
        var visited = 0
        while !queue.isEmpty, visited < 4000 {
            let (node, depth) = queue.removeFirst()
            visited += 1
            if depth > 0, test(node) { return node }
            if depth < maxDepth {
                queue.append(contentsOf: children(node).map { ($0, depth + 1) })
            }
        }
        return nil
    }

    static func descendants(of root: AXUIElement, maxDepth: Int = 10,
                            where test: (AXUIElement) -> Bool) -> [AXUIElement] {
        var out: [AXUIElement] = []
        var queue: [(AXUIElement, Int)] = [(root, 0)]
        var visited = 0
        while !queue.isEmpty, visited < 4000 {
            let (node, depth) = queue.removeFirst()
            visited += 1
            if depth > 0, test(node) { out.append(node) }
            if depth < maxDepth {
                queue.append(contentsOf: children(node).map { ($0, depth + 1) })
            }
        }
        return out
    }

    func windows() -> [AXUIElement] {
        (Self.value(appElement, kAXWindowsAttribute) as? [AXUIElement]) ?? []
    }

    private static func hasNameBox(_ window: AXUIElement) -> Bool {
        children(window).contains { identifier($0) == "NameBox" }
    }

    func documentWindow() -> AXUIElement? {
        if let main = Self.element(appElement, kAXMainWindowAttribute), Self.hasNameBox(main) { return main }
        return windows().first(where: Self.hasNameBox)
    }

    func nameBox() -> AXUIElement? {
        documentWindow().flatMap { w in Self.children(w).first { Self.identifier($0) == "NameBox" } }
    }

    /// Title of a modal dialog or sheet that would swallow Anees’s clicks, if one is open.
    func modalTitle() -> String? {
        for w in windows() {
            let sub = Self.subrole(w)
            if ["AXDialog", "AXSystemDialog", "AXFloatingWindow"].contains(sub) {
                let t = Self.title(w)
                return t.isEmpty ? (Self.staticTexts(in: w).first ?? "a dialog") : t
            }
            if let sheet = Self.children(w).first(where: { Self.role($0) == "AXSheet" }) {
                return Self.staticTexts(in: sheet).first ?? "a dialog"
            }
        }
        return nil
    }

    static func staticTexts(in root: AXUIElement) -> [String] {
        descendants(of: root, maxDepth: 6) { role($0) == "AXStaticText" }
            .map { textValue($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    func waitFor<T>(_ seconds: Double, _ probe: () -> T?) async throws -> T? {
        let deadline = Date().addingTimeInterval(seconds)
        repeat {
            if let found = probe() { return found }
            try await Task.sleep(for: .milliseconds(60))
        } while Date() < deadline
        return probe()
    }

    func window(titled name: String) -> AXUIElement? {
        windows().first { Self.title($0) == name }
    }

    /// An Excel alert (“All done. We made 3 replacements.”, “Reference isn’t valid.”).
    func alert() -> AXUIElement? {
        for w in windows() where Self.subrole(w) == "AXDialog" {
            if Self.label(w) == "alert" || Self.title(w).isEmpty { return w }
        }
        if let doc = documentWindow(), let sheet = Self.children(doc).first(where: { Self.role($0) == "AXSheet" }) {
            return sheet
        }
        return nil
    }

    func alertMessage(_ alert: AXUIElement) -> String {
        Self.staticTexts(in: alert).joined(separator: " ")
    }

    func button(_ titleText: String, in root: AXUIElement) -> AXUIElement? {
        Self.descendant(of: root, maxDepth: 8) {
            Self.role($0) == "AXButton" && (Self.title($0) == titleText || Self.label($0) == titleText)
        }
    }

    func clickButton(_ titleText: String, in root: AXUIElement, label: String) async throws {
        guard let b = button(titleText, in: root) else {
            throw ExcelUIError("Couldn’t find the “\(titleText)” button in Excel.")
        }
        try await click(b, label: label)
    }

    /// Clicks a dialog’s confirming button and waits for the dialog to close. A click that lands
    /// while a pop-up menu is still fading out is ignored by Excel, so it is retried once.
    func confirm(_ dialog: AXUIElement, button titleText: String = "OK", windowTitle: String, label: String) async throws -> Bool {
        try await Task.sleep(for: .milliseconds(250))
        for attempt in 0..<2 {
            guard let open = window(titled: windowTitle) ?? (attempt == 0 ? dialog : nil) else { return true }
            try await clickButton(titleText, in: open, label: label)
            let closed = try await waitFor(1.2) { () -> Bool? in
                self.window(titled: windowTitle) == nil || self.alert() != nil ? true : nil
            }
            if closed == true { return true }
        }
        return window(titled: windowTitle) == nil
    }

    /// Dismisses an alert with its first button and returns its message.
    @discardableResult
    func acknowledgeAlert(label: String) async throws -> String? {
        guard let a = alert() else { return nil }
        let message = alertMessage(a)
        let buttons = Self.descendants(of: a, maxDepth: 4) { Self.role($0) == "AXButton" && Self.frame(of: $0) != nil }
        if let ok = buttons.first(where: { ["OK", "Close", "Done"].contains(Self.title($0)) }) ?? buttons.first {
            try await click(ok, label: label)
        }
        return message
    }

    // MARK: Menus

    /// Opens a menu with the pointer and clicks the item at the end of the path.
    /// Returns the clicked item’s title.
    @discardableResult
    func chooseMenu(_ steps: [ExcelMenuStep], label: String) async throws -> String {
        guard steps.count >= 2, let bar = Self.element(appElement, kAXMenuBarAttribute) else {
            throw ExcelUIError("Excel’s menu bar isn’t available.")
        }
        guard let barItem = Self.children(bar).first(where: { steps[0].matches(Self.title($0)) }),
              let barFrame = Self.frame(of: barItem) else {
            throw ExcelUIError("Couldn’t find Excel’s \(steps[0].label) menu.")
        }
        try await click(at: CGPoint(x: barFrame.midX, y: barFrame.midY), label: label)
        var parent = barItem
        for index in 1..<steps.count {
            let step = steps[index]
            let item = try await waitFor(1.6) { self.openMenuItem(under: parent, matching: step) }
            guard let item else {
                await closeMenus()
                throw ExcelUIError("Couldn’t find “\(step.label)” in Excel’s \(steps[index - 1].label) menu.")
            }
            let itemTitle = Self.title(item)
            guard Self.isEnabled(item) else {
                await closeMenus()
                throw ExcelUIError("Excel’s “\(itemTitle)” command isn’t available right now.")
            }
            guard let f = Self.frame(of: item) else {
                await closeMenus()
                throw ExcelUIError("Couldn’t reach “\(itemTitle)” in Excel’s menu.")
            }
            if index == steps.count - 1 {
                try await click(at: CGPoint(x: f.midX, y: f.midY), label: label)
                try await waitForMenusClosed(barItem)
                return itemTitle
            }
            // Hover to open the submenu, then slide sideways into it.
            try await glide(to: CGPoint(x: f.midX, y: f.midY), label: label)
            try await glide(to: CGPoint(x: f.maxX - 14, y: f.midY), label: label)
            parent = item
        }
        return ""
    }

    /// Opens a top-level menu and returns the first item whose title starts with `prefix`, if it
    /// is enabled, leaving the menu open for `clickOpenItem`. Closes the menu otherwise.
    func peekMenu(_ menuName: ExcelMenuStep, itemPrefix: String, label: String) async throws -> AXUIElement? {
        guard let bar = Self.element(appElement, kAXMenuBarAttribute),
              let barItem = Self.children(bar).first(where: { menuName.matches(Self.title($0)) }),
              let barFrame = Self.frame(of: barItem) else {
            throw ExcelUIError("Couldn’t find Excel’s \(menuName.label) menu.")
        }
        try await click(at: CGPoint(x: barFrame.midX, y: barFrame.midY), label: label)
        let opened = try await waitFor(1.6) { self.openMenuItem(under: barItem, matching: ExcelMenuStep(label: "") { _ in true }) }
        let item = opened == nil ? nil : openMenuItem(under: barItem, matching: .prefixed(itemPrefix))
        guard let item, Self.isEnabled(item) else {
            await closeMenus()
            return nil
        }
        return item
    }

    /// Opens a dialog from the menu bar. If it doesn’t appear (a click landed while a menu was
    /// fading, or something else was open), clears what is in the way and tries once more.
    func openDialog(_ steps: [ExcelMenuStep], titled name: String, label: String) async throws -> AXUIElement? {
        for attempt in 0..<2 {
            if attempt > 0 { try await clearBlockers() }
            try await chooseMenu(steps, label: label)
            if let dialog = try await waitFor(2.5, { self.window(titled: name) }) { return dialog }
        }
        return nil
    }

    /// Excel ignores the next click while a menu is still fading out, so wait until it has gone.
    func waitForMenusClosed(_ barItem: AXUIElement) async throws {
        _ = try await waitFor(1.2) { () -> Bool? in
            Self.children(barItem).contains { Self.role($0) == "AXMenu" && Self.frame(of: $0) != nil } ? nil : true
        }
        try await Task.sleep(for: .milliseconds(220))
    }

    private func openMenuItem(under parent: AXUIElement, matching step: ExcelMenuStep) -> AXUIElement? {
        for menu in Self.children(parent) where Self.role(menu) == "AXMenu" {
            for item in Self.children(menu) where step.matches(Self.title(item)) {
                if Self.frame(of: item) != nil { return item }
            }
        }
        return nil
    }

    func closeMenus() async {
        for _ in 0..<2 {
            try? await press(kVK_Escape)
        }
    }

    // MARK: Cells

    /// Selects a cell, range, whole rows/columns or a chart by typing it into the Name Box.
    /// Only validated references and existing chart names are ever typed: an unknown name
    /// would create a defined name instead.
    func goTo(_ reference: String, expectNameBox: String? = nil, label: String? = nil) async throws {
        guard let doc = documentWindow() else { throw ExcelUIError("Open a workbook in Microsoft Excel first.") }
        try await bringToFront(doc)
        guard let box = nameBox(), let f = Self.frame(of: box) else {
            throw ExcelUIError("Couldn’t find Excel’s Name Box.")
        }
        let caption = label ?? "Go to \(reference)"
        // Click the text part, not the drop-down arrow at its right edge.
        let point = CGPoint(x: f.minX + min(32, f.width * 0.35), y: f.midY)
        try await click(at: point, label: caption)
        if editor(of: box) == nil {
            // A click right after another window or menu closed can be swallowed; click once more.
            try await click(at: point, label: caption)
        }
        try await requireFocus(box, label: "Name Box")
        try await selectAll(in: box)
        try await type(reference)
        try await press(kVK_Return)
        try await Task.sleep(for: .milliseconds(220))
        if let a = alert() {
            let message = alertMessage(a)
            try await acknowledgeAlert(label: caption)
            throw ExcelUIError("Excel didn’t accept “\(reference)”: \(message)")
        }
        let expected = (expectNameBox ?? ExcelUIDriver.nameBoxCaption(for: reference)).uppercased()
        let shown = try await waitFor(1.2) { () -> String? in
            let v = Self.textValue(box).uppercased()
            return v == expected ? v : nil
        }
        if shown == nil {
            throw ExcelUIError("Excel didn’t select \(reference) (the Name Box shows “\(Self.textValue(box))”).")
        }
    }

    /// What Excel’s Name Box shows after selecting `reference`: the active (top-left) cell.
    nonisolated static func nameBoxCaption(for reference: String) -> String {
        let ref = reference.trimmingCharacters(in: .whitespaces).uppercased()
        let first = ref.split(separator: ":").first.map(String.init) ?? ref
        if let _ = Int(first) { return "A\(first)" }
        if first.range(of: #"^[A-Z]{1,3}$"#, options: .regularExpression) != nil { return "\(first)1" }
        if ExcelUIActions.isCellRef(first) { return first }
        return reference.trimmingCharacters(in: .whitespaces)
    }

    /// Pastes a grid of text at the current selection through Edit → Paste, then restores the
    /// clipboard. Excel reads pasted text like typed input, so “=B2-C2” becomes a formula and the
    /// whole block is one Undo step.
    func paste(_ grid: [[String]], label: String) async throws {
        let pasteboard = NSPasteboard.general
        let saved: [[(NSPasteboard.PasteboardType, Data)]] = (pasteboard.pasteboardItems ?? []).map { item in
            item.types.compactMap { type in item.data(forType: type).map { (type, $0) } }
        }
        pasteboard.clearContents()
        pasteboard.setString(ExcelUIActions.tabSeparated(grid), forType: .string)
        var thrown: Error?
        do {
            try await chooseMenu([.named("Edit", "تحرير"), .named("Paste", "لصق")], label: label)
            try await Task.sleep(for: .milliseconds(450))
        } catch {
            thrown = error
        }
        pasteboard.clearContents()
        if !saved.isEmpty {
            let items: [NSPasteboardItem] = saved.map { entries in
                let item = NSPasteboardItem()
                for (type, data) in entries { item.setData(data, forType: type) }
                return item
            }
            pasteboard.writeObjects(items)
        }
        if let thrown { throw thrown }
    }

    /// Commits a half-typed cell (Excel ignores menus while a cell is being edited).
    func finishCellEditing() async throws {
        guard let doc = documentWindow(),
              let status = Self.children(doc).first(where: { Self.label($0) == "Status Bar" }),
              let mode = Self.children(status).first(where: { Self.role($0) == "AXStaticText" }) else { return }
        let text = Self.title(mode).lowercased()
        if text == "edit" || text == "enter" || text == "point" {
            try await press(kVK_Return)
            try await Task.sleep(for: .milliseconds(150))
        }
    }

    // MARK: Sheet tabs

    func sheetTab(named name: String) -> AXUIElement? {
        guard let doc = documentWindow() else { return nil }
        return Self.descendant(of: doc, maxDepth: 5) {
            Self.role($0) == "AXButton" && Self.identifier($0) == name
        }
    }

    func addSheetButton() -> AXUIElement? {
        guard let doc = documentWindow() else { return nil }
        return Self.descendant(of: doc, maxDepth: 5) { Self.identifier($0) == "addBlankSheetButton" }
    }

    // MARK: Dialog controls

    func setText(_ field: AXUIElement, to text: String, label: String) async throws {
        if let w = Self.element(field, kAXWindowAttribute) { try await bringToFront(w) }
        for attempt in 0..<2 {
            // Clicking a field that already has focus opens its history drop-down in Excel
            // (Find & Replace), and that menu would swallow every key. Click only to focus.
            if editor(of: field) == nil {
                try await click(field, label: label, xFraction: 0.3)
            }
            try await requireFocus(field, label: label)
            try await selectAll(in: field)
            try await type(text)
            try await Task.sleep(for: .milliseconds(80))
            let now = liveText(field)
            // Font names complete as they are typed, so a longer match is fine.
            if now == text || now.lowercased().hasPrefix(text.lowercased()) { return }
            if attempt == 0 {
                try await press(kVK_Escape) // closes a drop-down if one opened
                try await Task.sleep(for: .milliseconds(150))
            } else {
                throw ExcelUIError("Excel’s field shows “\(now)” instead of “\(text)”.")
            }
        }
    }

    /// Makes `window` Excel’s key window by clicking its title bar, as a person would.
    func bringToFront(_ window: AXUIElement) async throws {
        func isKey() -> Bool {
            Self.element(appElement, kAXFocusedWindowAttribute).map { CFEqual($0, window) } ?? false
        }
        if isKey() { return }
        if let f = Self.frame(of: window) {
            try await click(at: CGPoint(x: f.midX + min(120, f.width / 4), y: f.minY + 12), label: "Bring window forward")
        }
        if try await waitFor(0.8, { isKey() ? true : nil }) == nil {
            AXUIElementPerformAction(window, kAXRaiseAction as CFString)
            _ = try await waitFor(0.8) { isKey() ? true : nil }
        }
        guard isKey() else { throw ExcelUIError("Couldn’t bring Excel’s window forward.") }
    }

    /// Anees types only into the field it means to. The field must hold Excel’s keyboard focus
    /// and sit in Excel’s key window (a field in a background window still reports itself as
    /// focused, but keys would go elsewhere). Otherwise nothing is typed.
    func requireFocus(_ field: AXUIElement, label: String) async throws {
        let focused = try await waitFor(1.2) { () -> Bool? in
            guard self.editor(of: field) != nil else { return nil }
            if let fieldWindow = Self.element(field, kAXWindowAttribute),
               let keyWindow = Self.element(self.appElement, kAXFocusedWindowAttribute),
               !CFEqual(fieldWindow, keyWindow) { return nil }
            return true
        }
        guard focused == true else {
            throw ExcelUIError("Stopped: the \(label) field didn’t take the keyboard focus, so Anees typed nothing.")
        }
    }

    /// The element that receives typing for `field`: the field itself or its field editor
    /// (a descendant that holds the live text while editing). Nil when focus is elsewhere.
    func editor(of field: AXUIElement) -> AXUIElement? {
        guard let f = Self.element(appElement, kAXFocusedUIElementAttribute) else { return nil }
        var node: AXUIElement? = f
        for _ in 0..<4 {
            guard let n = node else { break }
            if CFEqual(n, field) { return f }
            node = Self.element(n, kAXParentAttribute)
        }
        return nil
    }

    /// Current text of a field, read from its field editor while it is being edited.
    func liveText(_ field: AXUIElement) -> String {
        Self.textValue(editor(of: field) ?? field)
    }

    private func selectionCoversAll(_ field: AXUIElement) -> Bool {
        let target = editor(of: field) ?? field
        let text = Self.textValue(target)
        let length = (text as NSString).length
        guard length > 0 else { return true }
        if let ref = Self.value(target, kAXSelectedTextRangeAttribute), CFGetTypeID(ref) == AXValueGetTypeID() {
            var r = CFRange(location: 0, length: 0)
            AXValueGetValue(ref as! AXValue, .cfRange, &r)
            return r.location == 0 && r.length == length
        }
        return (Self.value(target, kAXSelectedTextAttribute) as? String) == text
    }

    /// Selects a focused field’s whole text so typing replaces it. A click usually selects it
    /// already; otherwise end of line, then select to its start. Command+A is never used:
    /// Excel treats it as Select All for the sheet and moves the focus off the field.
    func selectAll(in field: AXUIElement) async throws {
        if selectionCoversAll(field) { return }
        try await press(kVK_RightArrow, flags: .maskCommand)
        try await press(kVK_LeftArrow, flags: [.maskCommand, .maskShift])
        if selectionCoversAll(field) { return }
        try await press(kVK_RightArrow, flags: .maskCommand)
        let length = min(400, (liveText(field) as NSString).length)
        for _ in 0..<length { try await press(kVK_Delete) }
        if !liveText(field).isEmpty {
            throw ExcelUIError("Couldn’t clear Excel’s field before typing.")
        }
    }

    func setCheckbox(_ box: AXUIElement, on: Bool, label: String) async throws {
        if (Self.intValue(box) == 1) != on {
            try await click(box, label: label, xFraction: 0.12)
        }
    }

    /// Opens a pop-up button and clicks the item chosen by `pick` from the listed titles.
    @discardableResult
    func choosePopUp(_ popup: AXUIElement, label: String, pick: ([String]) -> Int?) async throws -> String {
        try await click(popup, label: label)
        let items = try await waitFor(1.4) { () -> [AXUIElement]? in
            for menu in Self.children(popup) where Self.role(menu) == "AXMenu" {
                let list = Self.children(menu).filter { Self.frame(of: $0) != nil && !Self.title($0).isEmpty }
                if !list.isEmpty { return list }
            }
            return nil
        }
        guard let items, let index = pick(items.map(Self.title)), items.indices.contains(index) else {
            try? await press(kVK_Escape)
            throw ExcelUIError("Couldn’t find that choice in Excel’s list.")
        }
        let chosen = Self.title(items[index])
        try await click(items[index], label: label)
        // Excel ignores the next click while the pop-up menu is still fading out.
        _ = try await waitFor(1.0) { () -> Bool? in
            Self.children(popup).contains { Self.role($0) == "AXMenu" && Self.children($0).contains { Self.frame(of: $0) != nil } } ? nil : true
        }
        try await Task.sleep(for: .milliseconds(300))
        return chosen
    }

    /// Opens a colour button and clicks the named swatch (“Yellow”, “Light Blue”, “No Color”).
    func chooseColor(from button: AXUIElement, swatch: String, label: String) async throws {
        try await click(button, label: label)
        let picked = try await waitFor(1.4) { () -> AXUIElement? in
            let roots = [button] + self.windows() + [Self.element(self.appElement, kAXFocusedUIElementAttribute)].compactMap { $0 }
            for root in roots {
                if let hit = Self.descendant(of: root, maxDepth: 6, where: {
                    Self.role($0) == "AXRadioButton" && Self.label($0) == swatch && Self.frame(of: $0) != nil
                }) { return hit }
            }
            return nil
        }
        guard let picked else {
            try? await press(kVK_Escape)
            throw ExcelUIError("Couldn’t find the colour “\(swatch)” in Excel’s palette.")
        }
        try await click(picked, label: label)
        try await Task.sleep(for: .milliseconds(300))
    }
}

// MARK: - Operations

@MainActor
enum ExcelUIActions {
    static let supportedOps = [
        "undo", "redo", "set_cell", "set_formula", "set_range", "clear_contents", "clear_formats", "clear_all",
        "clear_sheet", "delete_table", "delete_all_tables", "insert_rows", "delete_rows", "insert_columns",
        "delete_columns", "add_sheet", "rename_sheet", "switch_sheet", "delete_sheet", "duplicate_sheet",
        "format_range", "number_format", "autofit", "merge_cells", "unmerge_cells", "freeze_panes",
        "sort_range", "find_replace", "replace_all", "create_table", "create_chart", "delete_chart", "save", "new_workbook",
        "export_pdf"
    ]

    static func run(op: String,
                    target rawTarget: String?,
                    params: [String: String],
                    display: CGDirectDisplayID,
                    overlay: DesktopOverlay,
                    speed: CopilotActionSpeed) async -> OfficeBridgeResult {
        let target = (rawTarget ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if op == "export_pdf" {
            return await exportPDF(params: params)
        }
        guard supportedOps.contains(op) else {
            return .failure("Unsupported Excel operation: \(op).")
        }
        var ui: ExcelUIDriver?
        do {
            let driver = try await ExcelUIDriver.attach(display: display, overlay: overlay, speed: speed,
                                                         requireWorkbook: !["new_workbook", "create_table"].contains(op))
            ui = driver
            if op == "create_table" {
                try await driver.ensureWorkbook()
            }
            var result = try await perform(op: op, target: target, params: params, ui: driver)
            var data = result.data
            data["method"] = "ui"
            result = OfficeBridgeResult(ok: result.ok, verified: result.verified, summary: result.summary,
                                        data: data, tccDenied: result.tccDenied, errorMessage: result.errorMessage)
            return result
        } catch {
            // Leave Excel as it was: close any menu or dialog Anees opened.
            if let ui, NSWorkspace.shared.frontmostApplication?.processIdentifier == ui.pid, !(error is CancellationError) {
                if ui.alert() != nil { _ = try? await ui.acknowledgeAlert(label: "Close") }
                if ui.modalTitle() != nil { await ui.closeMenus() }
            }
            if error is CancellationError {
                return .failure("Stopped before finishing in Excel.")
            }
            return .failure(error.localizedDescription)
        }
    }

    // swiftlint:disable:next cyclomatic_complexity function_body_length
    private static func perform(op: String, target: String, params: [String: String],
                                ui: ExcelUIDriver) async throws -> OfficeBridgeResult {
        switch op {
        case "undo", "redo":
            return try await undoOrRedo(op == "undo", count: clampedInt(params["count"] ?? params["times"], 1, 20, 1), ui: ui)
        case "set_cell", "set_formula":
            return try await setCell(op: op, target: target, params: params, ui: ui)
        case "set_range":
            return try await setRange(target: target, params: params, ui: ui)
        case "clear_contents", "clear_formats", "clear_all", "clear_sheet", "delete_table", "delete_all_tables":
            return try await clear(op: op, target: target, ui: ui)
        case "insert_rows", "delete_rows", "insert_columns", "delete_columns":
            return try await rowsOrColumns(op: op, target: target, params: params, ui: ui)
        case "add_sheet", "rename_sheet", "switch_sheet", "delete_sheet", "duplicate_sheet":
            return try await sheetOp(op: op, target: target, params: params, ui: ui)
        case "format_range", "number_format", "merge_cells", "unmerge_cells":
            return try await formatCells(op: op, target: target, params: params, ui: ui)
        case "autofit":
            let state = try await requireState()
            let range = try resolveRange(target, state: state)
            try await ui.goTo(range, label: "Select \(range)")
            try await ui.chooseMenu([.named("Format"), .named("Column"), .named("AutoFit Selection")], label: "AutoFit columns")
            return .success("Auto-fitted the columns of \(range) with Format → Column → AutoFit Selection.")
        case "freeze_panes":
            return try await freezePanes(target: target, params: params, ui: ui)
        case "sort_range":
            return try await sortRange(target: target, params: params, ui: ui)
        case "find_replace", "replace_all":
            return try await findReplace(target: target, params: params, ui: ui)
        case "create_table":
            return try await createTable(target: target, params: params, ui: ui)
        case "create_chart":
            return try await createChart(target: target, params: params, ui: ui)
        case "delete_chart":
            return try await deleteCharts(target: target, params: params, ui: ui)
        case "save":
            return try await save(ui: ui)
        case "new_workbook":
            let before = (await readState())?.books ?? 0
            try await ui.chooseMenu([.named("File"), .named("New")], label: "New workbook")
            let opened = try await ui.waitFor(4.0) { () -> Bool? in ui.documentWindow() != nil ? true : nil }
            let after = (await readState())?.books ?? 0
            return .success("Created a new blank workbook with File → New.", verified: opened == true && after > before)
        default:
            return .failure("Unsupported Excel operation: \(op).")
        }
    }

    // MARK: Undo / Redo

    private static func undoOrRedo(_ isUndo: Bool, count: Int, ui: ExcelUIDriver) async throws -> OfficeBridgeResult {
        var done: [String] = []
        for _ in 0..<count {
            let verb = isUndo ? "Undo" : "Redo"
            guard let item = try await ui.peekMenu(.named("Edit", "تحرير"), itemPrefix: verb, label: verb) else { break }
            let title = ExcelUIDriver.title(item)
            try await ui.click(item, label: title)
            if let bar = ExcelUIDriver.element(item, kAXParentAttribute).flatMap({ ExcelUIDriver.element($0, kAXParentAttribute) }) {
                try await ui.waitForMenusClosed(bar)
            }
            done.append(String(title.dropFirst(verb.count)).trimmingCharacters(in: .whitespaces))
        }
        if done.isEmpty {
            return .success(isUndo ? "Excel has nothing left to undo." : "Excel has nothing to redo.",
                            verified: false, data: ["stage": "empty"])
        }
        let list = done.map { $0.isEmpty ? "the last change" : "“\($0)”" }.joined(separator: ", ")
        return .success("\(isUndo ? "Undid" : "Redid") \(list) with Excel’s Edit menu.")
    }

    // MARK: Cells

    private static func setCell(op: String, target: String, params: [String: String], ui: ExcelUIDriver) async throws -> OfficeBridgeResult {
        let cellRaw = (target.isEmpty ? (params["cell"] ?? "A1") : target).uppercased()
        let cell = String(cellRaw.split(separator: ":").first ?? "A1")
        guard isCellRef(cell) else { return .failure("“\(cellRaw)” isn’t a cell address like B4.") }
        let raw = (params["formula"] ?? params["value"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let text = (op == "set_formula" && !raw.hasPrefix("=") && !raw.isEmpty) ? "=" + raw : raw
        try await ui.goTo(cell, label: "Select \(cell)")
        if text.isEmpty {
            try await ui.chooseMenu([.named("Edit", "تحرير"), .named("Clear", "مسح"), .named("Contents", "المحتويات")], label: "Clear \(cell)")
            return .success("Cleared \(cell).")
        }
        try await ui.paste([[text]], label: "Paste into \(cell)")
        let written = (await readState(["cells": cell]))?.formulas?.first?.first ?? ""
        let verb = text.hasPrefix("=") ? "Entered formula \(text) in \(cell)" : "Set \(cell) to “\(text)”"
        return .success("\(verb).", verified: sameCellText(written, text))
    }

    private static func setRange(target: String, params: [String: String], ui: ExcelUIDriver) async throws -> OfficeBridgeResult {
        let grid = gridFromParams(params)
        guard !grid.isEmpty else { return .failure("set_range needs params.rows (a 2D array, first row = headers).") }
        let start = String((target.isEmpty ? (params["start"] ?? "A1") : target).uppercased().split(separator: ":").first ?? "A1")
        guard let (r0, c0) = parseCell(start) else { return .failure("“\(start)” isn’t a cell address like B4.") }
        let area = rangeAddress(row: r0, col: c0, rows: grid.count, cols: grid[0].count)
        try await ui.goTo(start, label: "Select \(start)")
        try await ui.paste(grid, label: "Paste \(grid.count) row(s)")
        let first = (await readState(["cells": start]))?.formulas?.first?.first ?? ""
        return .success("Pasted \(grid.count) row(s) into \(area).", verified: sameCellText(first, grid[0][0]))
    }

    private static func clear(op: String, target: String, ui: ExcelUIDriver) async throws -> OfficeBridgeResult {
        let state = try await requireState()
        let sheet = state.sheet ?? "the sheet"
        let tables = state.tables ?? []
        var range = ""
        var what = ""
        let wholeSheet = isWholeSheetTarget(target, sheet: state.sheet)
        if op == "delete_table" || op == "delete_all_tables", !wholeSheet, let table = findTable(target, in: state) {
            range = table.addr
            what = "table “\(table.name)” (\(table.addr))"
        } else if wholeSheet {
            if op == "clear_formats" || !(state.usedBlank ?? true) || !tables.isEmpty { range = state.used ?? "" }
            what = range.isEmpty ? "“\(sheet)”" : "\(range) on “\(sheet)”"
        } else {
            range = try resolveRange(target, state: state)
            what = range
        }
        // Edit → Clear → All leaves charts behind, so a whole-sheet clear deletes them itself.
        let charts = clearRemovesCharts(op: op, wholeSheet: wholeSheet) ? (state.charts ?? []) : []
        if range.isEmpty && charts.isEmpty {
            return .success("“\(sheet)” is already empty.", verified: true)
        }
        let item: ExcelMenuStep
        switch op {
        case "clear_contents": item = .named("Contents", "المحتويات")
        case "clear_formats": item = .named("Formats")
        default: item = .named("All", "الكل")
        }
        if !range.isEmpty {
            try await ui.goTo(range, label: "Select \(range)")
            try await ui.chooseMenu([.named("Edit", "تحرير"), .named("Clear", "مسح"), item], label: "Clear \(item.label.lowercased())")
        }
        var chartNote = ""
        if !charts.isEmpty {
            let removed = try await removeCharts(charts, ui: ui)
            chartNote = " and deleted \(removed) chart(s)"
        }
        try await Task.sleep(for: .milliseconds(200))
        var verified = true
        if !range.isEmpty, op != "clear_formats" {
            let after = await readState(["probe": range])
            verified = after?.probeBlank ?? false
            if op == "delete_table" || op == "delete_all_tables" {
                verified = verified && (after?.tables ?? []).count < tables.count
            }
        }
        if !charts.isEmpty {
            let left = (await readState())?.charts ?? charts
            verified = verified && !charts.contains(where: left.contains)
        }
        let lead = range.isEmpty ? "Cleared “\(sheet)”" : "Cleared \(item.label == "All" ? "everything" : item.label.lowercased()) in \(what) with Edit → Clear → \(item.label)"
        return .success("\(lead)\(chartNote).", verified: verified)
    }

    private static func rowsOrColumns(op: String, target: String, params: [String: String], ui: ExcelUIDriver) async throws -> OfficeBridgeResult {
        let isRows = op.hasSuffix("rows")
        let spec: String
        if isRows {
            let raw = (params["rows"] ?? params["row"] ?? (target.isEmpty ? "" : target)).trimmingCharacters(in: .whitespaces)
            let count = clampedInt(params["count"], 1, 200, 1)
            guard let s = rowSpec(raw.isEmpty && op == "insert_rows" ? "1" : raw, count: op == "insert_rows" ? count : 1) else {
                return .failure("Specify which row(s), for example 3 or 3:5.")
            }
            spec = s
        } else {
            let raw = (params["column"] ?? params["columns"] ?? (target.isEmpty ? "" : target)).trimmingCharacters(in: .whitespaces)
            let count = clampedInt(params["count"], 1, 50, 1)
            guard let s = columnSpec(raw.isEmpty && op == "insert_columns" ? "A" : raw, count: op == "insert_columns" ? count : 1) else {
                return .failure("Specify which column(s), for example C or C:E.")
            }
            spec = s
        }
        try await ui.goTo(spec, label: "Select \(isRows ? "rows" : "columns") \(spec)")
        if op.hasPrefix("insert") {
            try await ui.chooseMenu([.named("Insert"), .named(isRows ? "Rows" : "Columns")], label: "Insert \(isRows ? "rows" : "columns")")
            return .success("Inserted \(isRows ? "row(s)" : "column(s)") at \(spec) with Insert → \(isRows ? "Rows" : "Columns").")
        }
        try await ui.chooseMenu([.named("Edit", "تحرير"), .prefixed("Delete")], label: "Delete \(isRows ? "rows" : "columns")")
        // With whole rows or columns selected Excel deletes at once; if it asks, pick the whole line.
        if let dlg = try await ui.waitFor(0.6, { ui.windows().first { ExcelUIDriver.subrole($0) == "AXDialog" && ExcelUIDriver.title($0).lowercased().hasPrefix("delete") } }) {
            let choice = isRows ? "Entire row" : "Entire column"
            if let radio = ExcelUIDriver.descendant(of: dlg, maxDepth: 6, where: { ExcelUIDriver.title($0) == choice }) {
                try await ui.click(radio, label: choice, xFraction: 0.1)
            }
            try await ui.clickButton("OK", in: dlg, label: "OK")
        }
        return .success("Deleted \(isRows ? "row(s)" : "column(s)") \(spec) with Edit → Delete.")
    }

    // MARK: Sheets

    private static func sheetOp(op: String, target: String, params: [String: String], ui: ExcelUIDriver) async throws -> OfficeBridgeResult {
        let state = try await requireState()
        let sheets = state.sheets ?? []
        switch op {
        case "add_sheet":
            let name = sanitizedSheetName(params["name"] ?? target)
            guard let plus = ui.addSheetButton() else { return .failure("Couldn’t find Excel’s Insert Sheet (+) button.") }
            try await ui.click(plus, label: "Insert sheet")
            var after = await readState()
            for _ in 0..<4 where (after?.sheets ?? []).count <= sheets.count {
                try await Task.sleep(for: .milliseconds(400))
                after = await readState()
            }
            guard (after?.sheets ?? []).count > sheets.count else { return .failure("Excel didn’t add a worksheet.") }
            var final = after?.sheet ?? "the new sheet"
            if !name.isEmpty, name != final {
                try await renameActiveSheet(to: name, ui: ui)
                final = (await readState())?.sheet ?? name
            }
            return .success("Added worksheet “\(final)” with the + button.", verified: final == name || name.isEmpty)
        case "rename_sheet":
            let name = sanitizedSheetName(params["name"] ?? params["new_name"] ?? target)
            guard !name.isEmpty else { return .failure("Specify a new worksheet name.") }
            if let from = params["sheet"] ?? params["from"], let match = matchSheet(from, in: sheets), match != state.sheet {
                try await activateSheet(match, ui: ui)
            }
            let old = (await readState())?.sheet ?? state.sheet ?? "the sheet"
            try await renameActiveSheet(to: name, ui: ui)
            let now = (await readState())?.sheet ?? ""
            return .success("Renamed “\(old)” to “\(now.isEmpty ? name : now)” with Format → Sheet → Rename.", verified: now == name)
        case "switch_sheet":
            let wanted = params["name"] ?? target
            guard let match = matchSheet(wanted, in: sheets) else { return .failure("Couldn’t find worksheet “\(wanted)”.") }
            try await activateSheet(match, ui: ui)
            let now = (await readState())?.sheet
            return .success("Switched to “\(match)”.", verified: now == match)
        case "delete_sheet":
            guard sheets.count > 1 else { return .failure("Can’t delete the only worksheet in the workbook.") }
            let wanted = params["name"] ?? target
            let match = wanted.isEmpty ? (state.sheet ?? "") : (matchSheet(wanted, in: sheets) ?? "")
            guard !match.isEmpty else { return .failure("Couldn’t find worksheet “\(wanted)”.") }
            if match != state.sheet { try await activateSheet(match, ui: ui) }
            try await ui.chooseMenu([.named("Edit", "تحرير"), .named("Sheet"), .named("Delete Sheet")], label: "Delete sheet")
            if let a = try await ui.waitFor(1.2, { ui.alert() }) {
                if let del = ui.button("Delete", in: a) {
                    try await ui.click(del, label: "Delete")
                } else {
                    try await ui.acknowledgeAlert(label: "OK")
                }
            }
            try await Task.sleep(for: .milliseconds(300))
            let gone = !((await readState())?.sheets ?? sheets).contains(match)
            return .success("Deleted worksheet “\(match)” with Edit → Sheet → Delete Sheet. Excel can’t undo deleting a sheet.", verified: gone)
        case "duplicate_sheet":
            let name = sanitizedSheetName(params["name"] ?? "")
            if let from = params["sheet"] ?? (target.isEmpty ? nil : target), let match = matchSheet(from, in: sheets), match != state.sheet {
                try await activateSheet(match, ui: ui)
            }
            guard let dlg = try await ui.openDialog([.named("Edit", "تحرير"), .named("Sheet"), .named("Move or Copy Sheet")],
                                                    titled: "Move or Copy", label: "Copy sheet") else {
                return .failure("Excel’s Move or Copy dialog didn’t open.")
            }
            if let end = ExcelUIDriver.descendant(of: dlg, maxDepth: 8, where: {
                ExcelUIDriver.role($0) == "AXRow" && ExcelUIDriver.descendant(of: $0, maxDepth: 2, where: { ExcelUIDriver.textValue($0) == "(move to end)" }) != nil
            }) {
                try await ui.click(end, label: "(move to end)")
            }
            if let copy = ExcelUIDriver.descendant(of: dlg, maxDepth: 4, where: { ExcelUIDriver.role($0) == "AXCheckBox" && ExcelUIDriver.title($0) == "Create a copy" }) {
                try await ui.setCheckbox(copy, on: true, label: "Create a copy")
            }
            _ = try await ui.confirm(dlg, windowTitle: "Move or Copy", label: "OK")
            try await Task.sleep(for: .milliseconds(400))
            var after = await readState()
            guard (after?.sheets ?? []).count > sheets.count else { return .failure("Excel didn’t copy the worksheet.") }
            if !name.isEmpty {
                try await renameActiveSheet(to: name, ui: ui)
                after = await readState()
            }
            return .success("Duplicated the worksheet as “\(after?.sheet ?? name)” with Edit → Sheet → Move or Copy Sheet.")
        default:
            return .failure("Unsupported Excel operation: \(op).")
        }
    }

    private static func renameActiveSheet(to name: String, ui: ExcelUIDriver) async throws {
        try await ui.chooseMenu([.named("Format"), .named("Sheet"), .named("Rename")], label: "Rename sheet")
        let editor = try await ui.waitFor(1.5) { () -> AXUIElement? in
            guard let f = ExcelUIDriver.element(ui.appElement, kAXFocusedUIElementAttribute),
                  ExcelUIDriver.role(f) == "AXTextField" else { return nil }
            return f
        }
        guard let editor else { throw ExcelUIError("Excel didn’t open the sheet name for editing.") }
        try await ui.requireFocus(editor, label: "sheet name")
        try await ui.selectAll(in: editor)
        try await ui.type(name)
        try await ui.press(kVK_Return)
        try await Task.sleep(for: .milliseconds(250))
        if let a = ui.alert() {
            let message = ui.alertMessage(a)
            try await ui.acknowledgeAlert(label: "OK")
            try? await ui.press(kVK_Escape)
            throw ExcelUIError("Excel didn’t accept the name “\(name)”: \(message)")
        }
    }

    private static func activateSheet(_ name: String, ui: ExcelUIDriver) async throws {
        if let tab = ui.sheetTab(named: name), ExcelUIDriver.frame(of: tab) != nil {
            try await ui.click(tab, label: name)
        } else {
            // The tab is scrolled out of view: switching sheets changes no content, so a scripted
            // activation keeps Excel’s Undo history.
            _ = await MacOfficeBridge.runJXA(script: activateSheetScript, payload: ["name": name], timeoutSeconds: 3)
        }
        try await Task.sleep(for: .milliseconds(250))
    }

    // MARK: Formatting (Format → Cells)

    private static func formatCells(op: String, target: String, params: [String: String], ui: ExcelUIDriver) async throws -> OfficeBridgeResult {
        let state = try await requireState()
        let range = try resolveRange(target.isEmpty ? (params["range"] ?? "") : target, state: state)
        let topLeft = String(range.split(separator: ":").first ?? "A1")
        let fontState = op == "format_range" ? await readState(["font": topLeft]) : nil
        var changes: [String] = []

        try await ui.goTo(range, label: "Select \(range)")
        guard let dialog = try await ui.openDialog([.named("Format"), .named("Cells")], titled: "Format Cells", label: "Format Cells") else {
            return .failure("Excel’s Format Cells dialog didn’t open.")
        }

        let numberCode: String? = op == "number_format"
            ? numberFormatCode(params["format"] ?? params["number_format"] ?? "currency")
            : params["number_format"].map(numberFormatCode)
        if let code = numberCode, !code.isEmpty {
            let tab = try await openTab("Number", in: dialog, ui: ui)
            if let custom = ExcelUIDriver.descendant(of: tab, maxDepth: 6, where: {
                ExcelUIDriver.role($0) == "AXRow" && ExcelUIDriver.descendant(of: $0, maxDepth: 2, where: { ExcelUIDriver.textValue($0) == "Custom" }) != nil
            }) {
                try await ui.click(custom, label: "Custom")
            }
            guard let field = try await ui.waitFor(1.2, { directChildren(of: tab, role: "AXTextField").first }) else {
                throw ExcelUIError("Couldn’t find the number format Type field.")
            }
            try await ui.setText(field, to: code, label: "Format \(code)")
            changes.append("number format \(code)")
        }

        if op == "merge_cells" || op == "unmerge_cells" || params["align"] != nil || params["wrap"] != nil {
            let tab = try await openTab("Alignment", in: dialog, ui: ui)
            if op == "merge_cells" || op == "unmerge_cells",
               let merge = checkbox("Merge cells", in: tab) {
                try await ui.setCheckbox(merge, on: op == "merge_cells", label: "Merge cells")
                changes.append(op == "merge_cells" ? "merged" : "unmerged")
            }
            if let wrapRaw = params["wrap"], let wrap = checkbox("Wrap text", in: tab) {
                try await ui.setCheckbox(wrap, on: truthy(wrapRaw), label: "Wrap text")
                changes.append(truthy(wrapRaw) ? "wrap text" : "no wrap")
            }
            if let align = params["align"]?.lowercased(), ["left", "center", "centre", "right"].contains(align) {
                let popups = directChildren(of: tab, role: "AXPopUpButton").sorted { (ExcelUIDriver.frame(of: $0)?.minY ?? 0) < (ExcelUIDriver.frame(of: $1)?.minY ?? 0) }
                if let horizontal = popups.first {
                    let want = align == "centre" ? "center" : align
                    try await ui.choosePopUp(horizontal, label: "Align \(want)") { titles in
                        titles.firstIndex { ExcelUIDriver.normalizedTitle($0).hasPrefix(want) }
                    }
                    changes.append("aligned \(want)")
                }
            }
        }

        let wantsFont = params["bold"] != nil || params["italic"] != nil || params["size"] != nil ||
            params["font"] != nil || params["color"] != nil
        if wantsFont {
            let tab = try await openTab("Font", in: dialog, ui: ui)
            let fields = directChildren(of: tab, role: "AXTextField").sorted { (ExcelUIDriver.frame(of: $0)?.minX ?? 0) < (ExcelUIDriver.frame(of: $1)?.minX ?? 0) }
            if let font = params["font"]?.trimmingCharacters(in: .whitespaces), !font.isEmpty, fields.count >= 1 {
                try await ui.setText(fields[0], to: font, label: "Font \(font)")
                try await ui.press(kVK_Tab)
                changes.append("font \(font)")
            }
            if params["bold"] != nil || params["italic"] != nil, fields.count >= 2 {
                let bold = params["bold"].map(truthy) ?? (fontState?.bold ?? false)
                let italic = params["italic"].map(truthy) ?? (fontState?.italic ?? false)
                let style = bold && italic ? "Bold Italic" : (bold ? "Bold" : (italic ? "Italic" : "Regular"))
                try await ui.setText(fields[1], to: style, label: style)
                try await ui.press(kVK_Tab)
                changes.append(style.lowercased())
            }
            if let sizeRaw = params["size"], let size = Double(sizeRaw), size >= 6, size <= 72, fields.count >= 3 {
                let text = size == size.rounded() ? String(Int(size)) : String(size)
                try await ui.setText(fields[2], to: text, label: "Size \(text)")
                try await ui.press(kVK_Tab)
                changes.append("size \(text)")
            }
            if let colorRaw = params["color"], let swatch = standardColor(for: colorRaw, fill: false),
               let button = ExcelUIDriver.descendant(of: tab, maxDepth: 3, where: { ExcelUIDriver.role($0) == "AXMenuButton" }) {
                try await ui.chooseColor(from: button, swatch: swatch, label: "Font colour \(swatch)")
                changes.append("font colour \(swatch)")
            }
        }

        if let fillRaw = params["fill"], let swatch = standardColor(for: fillRaw, fill: true) {
            let tab = try await openTab("Fill", in: dialog, ui: ui)
            if let button = ExcelUIDriver.descendant(of: tab, maxDepth: 4, where: { ExcelUIDriver.role($0) == "AXMenuButton" }) {
                try await ui.chooseColor(from: button, swatch: swatch, label: "Fill \(swatch)")
                changes.append("fill \(swatch)")
            }
        }

        guard !changes.isEmpty else {
            try await ui.clickButton("Cancel", in: dialog, label: "Cancel")
            return .failure("No supported formatting was given (bold, italic, size, font, color, fill, align, wrap, number_format).")
        }
        _ = try await ui.confirm(dialog, windowTitle: "Format Cells", label: "OK")
        var note = ""
        if let message = try await ui.waitFor(0.8, { ui.alert().map { ui.alertMessage($0) } }) {
            try await ui.acknowledgeAlert(label: "OK")
            if let still = ui.window(titled: "Format Cells") {
                // Excel rejected a value and kept the dialog open: cancel so nothing changes.
                try await ui.clickButton("Cancel", in: still, label: "Cancel")
                throw ExcelUIError("Excel rejected the formatting: \(message)")
            }
            note = " Excel noted: \(message)"
        }
        let closed = try await ui.waitFor(1.5) { () -> Bool? in ui.window(titled: "Format Cells") == nil ? true : nil } ?? false
        return .success("Applied \(changes.joined(separator: ", ")) to \(range) with Format → Cells.\(note)", verified: closed)
    }

    private static func openTab(_ name: String, in dialog: AXUIElement, ui: ExcelUIDriver) async throws -> AXUIElement {
        guard let tabButton = ExcelUIDriver.descendant(of: dialog, maxDepth: 4, where: {
            ExcelUIDriver.subrole($0) == "AXTabButton" && ExcelUIDriver.title($0) == name
        }) else { throw ExcelUIError("Couldn’t find the \(name) tab in Format Cells.") }
        for _ in 0..<2 where ExcelUIDriver.intValue(tabButton) != 1 {
            try await ui.click(tabButton, label: name)
            _ = try await ui.waitFor(0.6) { () -> Bool? in ExcelUIDriver.intValue(tabButton) == 1 ? true : nil }
        }
        // Wait until the tab’s own controls have replaced the previous tab’s.
        let marker = ["Number": "Category:", "Alignment": "Text control:", "Font": "Font style:", "Fill": "Background color:"][name] ?? ""
        let group = try await ui.waitFor(1.5) { () -> AXUIElement? in
            guard let g = ExcelUIDriver.descendant(of: dialog, maxDepth: 2, where: { ExcelUIDriver.role($0) == "AXTabGroup" }) else { return nil }
            if marker.isEmpty { return g }
            let found = ExcelUIDriver.descendant(of: g, maxDepth: 2) { ExcelUIDriver.role($0) == "AXStaticText" && ExcelUIDriver.textValue($0) == marker }
            return found == nil ? nil : g
        }
        guard let group else { throw ExcelUIError("Couldn’t read the \(name) tab in Format Cells.") }
        return group
    }

    private static func directChildren(of root: AXUIElement, role: String) -> [AXUIElement] {
        ExcelUIDriver.children(root).filter { ExcelUIDriver.role($0) == role && ExcelUIDriver.frame(of: $0) != nil }
    }

    private static func checkbox(_ title: String, in root: AXUIElement) -> AXUIElement? {
        ExcelUIDriver.descendant(of: root, maxDepth: 4) { ExcelUIDriver.role($0) == "AXCheckBox" && ExcelUIDriver.title($0) == title }
    }

    // MARK: Freeze, sort, find & replace

    private static func freezePanes(target: String, params: [String: String], ui: ExcelUIDriver) async throws -> OfficeBridgeResult {
        let mode = (params["mode"] ?? (target.isEmpty ? "top_row" : target)).lowercased()
        let unfreezeOnly = ["unfreeze", "off", "none", "false"].contains(mode)
        if (await readState())?.frozen ?? false {
            try await ui.chooseMenu([.named("Window"), .named("Unfreeze Panes")], label: "Unfreeze Panes")
            if unfreezeOnly { return .success("Unfroze panes with Window → Unfreeze Panes.") }
        } else if unfreezeOnly {
            return .success("Panes weren’t frozen.", verified: true)
        }
        let anchor: String
        if mode.contains("col") {
            anchor = "B1"
        } else if isCellRef(mode.uppercased()) {
            anchor = mode.uppercased()
        } else {
            anchor = "A\(clampedInt(params["rows"], 1, 200, 1) + 1)"
        }
        try await ui.goTo(anchor, label: "Select \(anchor)")
        try await ui.chooseMenu([.named("Window"), .named("Freeze Panes")], label: "Freeze Panes")
        let frozen = (await readState())?.frozen ?? true
        return .success("Froze the panes above and left of \(anchor) with Window → Freeze Panes.", verified: frozen)
    }

    private static func sortRange(target: String, params: [String: String], ui: ExcelUIDriver) async throws -> OfficeBridgeResult {
        let explicit = target.isEmpty ? (params["range"] ?? "") : target
        guard let state = await readState(["region": true, "target": isRangeRef(explicit) ? explicit : ""]),
              let region = state.region, !region.isEmpty, !(state.regionBlank ?? true) else {
            return .failure("There is no data to sort.")
        }
        let range = isRangeRef(explicit) && explicit.contains(":") ? explicit.uppercased() : region
        let headersOn = (params["header"] ?? "yes").lowercased() != "no"
        let by = (params["by"] ?? params["column"] ?? "").trimmingCharacters(in: .whitespaces)
        let descending = (params["order"] ?? "asc").lowercased().hasPrefix("desc")
        let firstCol = parseCell(String(range.split(separator: ":").first ?? "A1"))?.col ?? 1
        var keyIndex = 0
        if !by.isEmpty {
            if let idx = (state.headers ?? []).firstIndex(where: { $0.caseInsensitiveCompare(by) == .orderedSame }) {
                keyIndex = idx
            } else if let idx = columnIndex(by.uppercased()) ?? parseCell(by.uppercased())?.col {
                keyIndex = max(0, idx - firstCol)
            }
        }

        try await ui.goTo(range, label: "Select \(range)")
        guard let dlg = try await ui.openDialog([.named("Data"), .named("Sort")], titled: "Sort", label: "Sort") else {
            return .failure("Excel’s Sort dialog didn’t open.")
        }
        if let header = checkbox("My list has headers", in: dlg) {
            try await ui.setCheckbox(header, on: headersOn, label: "My list has headers")
            try await Task.sleep(for: .milliseconds(200))
        }
        // Excel rebuilds the level row after each choice, so look its pop-ups up again each time.
        func levelPopUps() -> [AXUIElement] {
            guard let row = ExcelUIDriver.descendant(of: dlg, maxDepth: 6, where: { ExcelUIDriver.role($0) == "AXRow" }) else { return [] }
            return ExcelUIDriver.children(row).filter { ExcelUIDriver.role($0) == "AXPopUpButton" && ExcelUIDriver.frame(of: $0) != nil }
                .sorted { (ExcelUIDriver.frame(of: $0)?.minX ?? 0) < (ExcelUIDriver.frame(of: $1)?.minX ?? 0) }
        }
        guard let columnPopUp = levelPopUps().first else { throw ExcelUIError("Couldn’t read Excel’s Sort levels.") }
        let column = try await ui.choosePopUp(columnPopUp, label: "Sort by") { titles in
            titles.indices.contains(keyIndex) ? keyIndex : nil
        }
        try await Task.sleep(for: .milliseconds(250))
        let popups = levelPopUps()
        guard popups.count >= 3 else { throw ExcelUIError("Couldn’t read Excel’s Sort levels.") }
        let order = try await ui.choosePopUp(popups[2], label: descending ? "Descending" : "Ascending") { titles in
            titles.count >= 2 ? (descending ? 1 : 0) : nil
        }
        let closed = try await ui.confirm(dlg, windowTitle: "Sort", label: "OK")
        guard closed else { throw ExcelUIError("Excel’s Sort dialog didn’t accept the choices.") }
        return .success("Sorted \(range) by “\(column)” (\(order)) with Data → Sort.")
    }

    private static func findReplace(target: String, params: [String: String], ui: ExcelUIDriver) async throws -> OfficeBridgeResult {
        let findText = params["find"] ?? params["what"] ?? ""
        let replaceText = params["replace"] ?? params["with"] ?? params["replacement"] ?? ""
        guard !findText.isEmpty else { return .failure("Specify text to find.") }
        let state = try await requireState()
        // A multi-cell selection limits Excel’s search to it; a single cell searches the sheet.
        if !isGenericTarget(target), isRangeRef(target) {
            try await ui.goTo(target.uppercased(), label: "Select \(target.uppercased())")
        } else {
            let start = (state.used ?? "A1").split(separator: ":").first.map(String.init) ?? "A1"
            try await ui.goTo(isCellRef(start) ? start : "A1", label: "Search the sheet")
        }
        var win = ui.window(titled: "Find & Replace")
        if win == nil {
            try await ui.chooseMenu([.named("Edit", "تحرير"), .named("Find"), .named("Replace")], label: "Replace")
            win = try await ui.waitFor(2.5) { ui.window(titled: "Find & Replace") }
        }
        guard let win else { return .failure("Excel’s Find & Replace window didn’t open.") }
        do {
            return try await runReplace(in: win, findText: findText, replaceText: replaceText, params: params, ui: ui)
        } catch {
            // Never leave the window in front: later typing would land in its fields.
            if ui.alert() != nil { _ = try? await ui.acknowledgeAlert(label: "OK") }
            if let open = ui.window(titled: "Find & Replace") { try? await ui.clickButton("Close", in: open, label: "Close") }
            throw error
        }
    }

    private static func runReplace(in win: AXUIElement, findText: String, replaceText: String,
                                   params: [String: String], ui: ExcelUIDriver) async throws -> OfficeBridgeResult {
        if let replaceTab = ExcelUIDriver.descendant(of: win, maxDepth: 4, where: { ExcelUIDriver.subrole($0) == "AXTabButton" && ExcelUIDriver.title($0) == "Replace" }),
           ExcelUIDriver.intValue(replaceTab) != 1 {
            try await ui.click(replaceTab, label: "Replace")
        }
        let fields = directChildren(of: win, role: "AXTextField").sorted { (ExcelUIDriver.frame(of: $0)?.minY ?? 0) < (ExcelUIDriver.frame(of: $1)?.minY ?? 0) }
        guard fields.count >= 2 else { throw ExcelUIError("Couldn’t find the Find and Replace fields.") }
        try await ui.setText(fields[0], to: findText, label: "Find “\(findText)”")
        try await ui.setText(fields[1], to: replaceText, label: "Replace with “\(replaceText)”")
        if let box = checkbox("Match case", in: win) {
            try await ui.setCheckbox(box, on: truthy(params["match_case"] ?? ""), label: "Match case")
        }
        if let box = checkbox("Find entire cells only", in: win) {
            let whole = truthy(params["whole"] ?? "") || (params["look_at"] ?? "").lowercased().hasPrefix("whole")
            try await ui.setCheckbox(box, on: whole, label: "Find entire cells only")
        }
        try await ui.clickButton("Replace All", in: win, label: "Replace All")
        let message = try await ui.waitFor(4.0) { ui.alert().map { ui.alertMessage($0) } } ?? ""
        try await ui.acknowledgeAlert(label: "OK")
        if let open = ui.window(titled: "Find & Replace") {
            try await ui.clickButton("Close", in: open, label: "Close")
        }
        let summary = message.isEmpty ? "Ran Replace All for “\(findText)” → “\(replaceText)”." : "Replaced “\(findText)” with “\(replaceText)” using Edit → Find → Replace. Excel: \(message)"
        return .success(summary, verified: !message.isEmpty)
    }

    // MARK: Tables and charts

    private static func createTable(target: String, params: [String: String], ui: ExcelUIDriver) async throws -> OfficeBridgeResult {
        let explicit = target.isEmpty ? (params["range"] ?? "") : target
        let explicitRange = isRangeRef(explicit) ? explicit.uppercased() : ""
        var grid = gridFromParams(params)
        var wantSample = grid.isEmpty && ["sample", "random", "sample_data", "dummy"].contains { truthy(params[$0] ?? "") }
        var regionAddr: String
        var wrote = false
        guard let state = await readState(["region": true, "target": explicitRange]) else {
            throw ExcelUIError("Anees couldn’t read the workbook. Allow Anees to control Microsoft Excel in System Settings → Privacy & Security → Automation.")
        }
        let tablesBefore = state.tables ?? []
        // “Draw a table” with nothing under the active cell: make a small sample table rather
        // than fail, so there is something to see and chart.
        if grid.isEmpty, !wantSample, truthy(params["sample_if_empty"] ?? ""),
           state.region == nil || (state.regionBlank ?? true) {
            wantSample = true
        }

        if !grid.isEmpty || wantSample {
            var r0 = 1, c0 = 1
            if !explicitRange.isEmpty, let tl = parseCell(String(explicitRange.split(separator: ":")[0])) {
                (r0, c0) = (tl.row, tl.col)
            } else if !(state.usedBlank ?? true), let ur = state.ur, let uc = state.uc, let rows = state.urows {
                (r0, c0) = (ur + rows + 1, uc)
            }
            if wantSample { grid = sampleGrid(count: clampedInt(params["count"] ?? params["row_count"], 3, 12, 6), row: r0, col: c0) }
            regionAddr = rangeAddress(row: r0, col: c0, rows: grid.count, cols: grid[0].count)
            guard (await readState(["probe": regionAddr]))?.probeBlank ?? false else {
                return .failure("Cells \(regionAddr) already contain data. Choose an empty start cell, or leave out rows to turn the existing data into a table.")
            }
            let start = rangeAddress(row: r0, col: c0, rows: 1, cols: 1)
            try await ui.goTo(start, label: "Select \(start)")
            try await ui.paste(grid, label: "Paste the table values")
            wrote = true
        } else {
            guard let region = state.region, !region.isEmpty, !(state.regionBlank ?? true) else {
                return .failure("There is no data \(explicitRange.isEmpty ? "at the active cell" : "at \(explicitRange)") to turn into a table. Pass params.rows (first row = headers) or params.sample=true.")
            }
            regionAddr = region
            if let existing = state.regionTable, !existing.isEmpty {
                let chart = try await maybeChart(params: params, source: regionAddr, ui: ui)
                return .success("\(regionAddr) is already Excel table “\(existing)”\(chart).", verified: true,
                                data: ["table": existing, "range": regionAddr])
            }
        }

        try await ui.goTo(regionAddr, label: "Select \(regionAddr)")
        try await ui.chooseMenu([.named("Insert"), .named("Table")], label: "Insert table")
        if let dlg = try await ui.waitFor(0.9, { ui.windows().first { ExcelUIDriver.subrole($0) == "AXDialog" && ExcelUIDriver.label($0) != "alert" } }) {
            if let headers = checkbox("My table has headers", in: dlg) {
                try await ui.setCheckbox(headers, on: true, label: "My table has headers")
            }
            try await ui.clickButton("OK", in: dlg, label: "OK")
        }
        try await Task.sleep(for: .milliseconds(300))
        let after = await readState()
        let newTable = (after?.tables ?? []).first { t in !tablesBefore.contains(t) }
        guard let newTable else {
            let note = wrote ? " The values were pasted; say “undo” to remove them." : ""
            return .failure("Excel didn’t create a table on \(regionAddr).\(note)")
        }
        let chart = try await maybeChart(params: params, source: newTable.addr, ui: ui)
        let filled = wrote ? (wantSample ? " with sample values" : " with the given rows") : ""
        return .success("Created Excel table “\(newTable.name)” on \(newTable.addr)\(filled) using Insert → Table\(chart).",
                        verified: true, data: ["table": newTable.name, "range": newTable.addr])
    }

    private static func maybeChart(params: [String: String], source: String, ui: ExcelUIDriver) async throws -> String {
        let raw = (params["chart"] ?? params["chart_type"] ?? "").trimmingCharacters(in: .whitespaces)
        let wants = truthy(raw) || truthy(params["with_chart"] ?? "") || truthy(params["link_chart"] ?? "")
        guard wants else { return "" }
        let kind = raw.isEmpty || raw.lowercased() == "true" ? "column" : raw
        let made = try await insertChart(kind: kind, source: source, ui: ui)
        return made.map { ", and linked a \($0.key) chart (“\($0.name)”) to it" } ?? ", but Excel didn’t add the chart"
    }

    private static func createChart(target: String, params: [String: String], ui: ExcelUIDriver) async throws -> OfficeBridgeResult {
        let explicit = target.isEmpty ? (params["range"] ?? params["table"] ?? "") : target
        let explicitRange = isRangeRef(explicit) ? explicit.uppercased() : ""
        guard let state = await readState(["region": true, "target": explicitRange]),
              let region = chartSource(explicit: explicit, explicitRange: explicitRange, state: state) else {
            return .failure("There is no data to chart\(explicit.isEmpty ? "" : " at \(explicit)"). Add values first, for example create_table with params.sample=true.")
        }
        let kind = params["type"] ?? params["chart_type"] ?? params["chart"] ?? "column"
        guard let made = try await insertChart(kind: kind, source: region, ui: ui) else {
            return .failure("Excel didn’t add a chart for \(region).")
        }
        let titleNote = (params["title"] ?? "").isEmpty ? "" : " Excel’s menu doesn’t set a chart title; click the title on the chart to type one."
        return .success("Created a \(made.key) chart (“\(made.name)”) from \(region) with Insert → Chart → \(made.menu).\(titleNote)",
                        verified: true, data: ["chart": made.name, "source": region])
    }

    /// The data a chart should use: an explicit range or table, else the data around the active
    /// cell, else the newest table on the sheet, else the used range. So “link a chart to the
    /// table” works even after clicking an empty cell.
    nonisolated static func chartSource(explicit: String, explicitRange: String, state: ExcelSheetState) -> String? {
        let tables = state.tables ?? []
        let named = explicit.trimmingCharacters(in: .whitespaces)
        if explicitRange.isEmpty, !named.isEmpty, !isGenericTarget(named),
           let table = tables.first(where: { $0.name.caseInsensitiveCompare(named) == .orderedSame }) {
            return table.addr
        }
        if let region = state.region, !region.isEmpty, !(state.regionBlank ?? true) { return region }
        guard explicitRange.isEmpty else { return nil }
        if let table = tables.last { return table.addr }
        if let used = state.used, !used.isEmpty, !(state.usedBlank ?? true) { return used }
        return nil
    }

    private static func insertChart(kind: String, source: String, ui: ExcelUIDriver) async throws -> (name: String, key: String, menu: String)? {
        let before = (await readState())?.charts ?? []
        let choice = chartMenuChoice(kind)
        try await ui.goTo(source, label: "Select \(source)")
        try await ui.chooseMenu([.named("Insert"), .named("Chart"), .named(choice.menu)], label: "Insert \(choice.menu) chart")
        try await Task.sleep(for: .milliseconds(500))
        let after = (await readState())?.charts ?? []
        guard let name = after.first(where: { !before.contains($0) }) else { return nil }
        return (name, choice.key, choice.menu)
    }

    private static func deleteCharts(target: String, params: [String: String], ui: ExcelUIDriver) async throws -> OfficeBridgeResult {
        let state = try await requireState()
        let charts = state.charts ?? []
        guard !charts.isEmpty else { return .success("There are no charts on “\(state.sheet ?? "this sheet")”.", verified: true) }
        let wanted = (params["name"] ?? target).trimmingCharacters(in: .whitespaces)
        let chosen: [String]
        if wanted.isEmpty || isGenericTarget(wanted) || wanted.lowercased() == "chart" || wanted.lowercased() == "charts" {
            chosen = charts
        } else if let match = charts.first(where: { $0.caseInsensitiveCompare(wanted) == .orderedSame }) {
            chosen = [match]
        } else if let n = Int(wanted), charts.indices.contains(n - 1) {
            chosen = [charts[n - 1]]
        } else {
            return .failure("Couldn’t find chart “\(wanted)”. Charts on this sheet: \(charts.joined(separator: ", ")).")
        }
        let removed = try await removeCharts(chosen, ui: ui)
        let left = (await readState())?.charts ?? []
        return .success("Deleted \(removed == 1 ? "chart “\(chosen[0])”" : "\(removed) charts") by selecting \(removed == 1 ? "it" : "each one") and pressing Delete.",
                        verified: chosen.allSatisfy { !left.contains($0) })
    }

    private static func removeCharts(_ names: [String], ui: ExcelUIDriver) async throws -> Int {
        var removed = 0
        for name in names {
            try await ui.goTo(name, expectNameBox: name, label: "Select \(name)")
            try await ui.press(kVK_Delete)
            try await Task.sleep(for: .milliseconds(250))
            removed += 1
        }
        return removed
    }

    // MARK: Save / export

    private static func save(ui: ExcelUIDriver) async throws -> OfficeBridgeResult {
        let state = await readState()
        try await ui.chooseMenu([.named("File"), .named("Save")], label: "Save")
        if let panel = try await ui.waitFor(1.5, { () -> AXUIElement? in
            guard let doc = ui.documentWindow() else { return nil }
            return ExcelUIDriver.children(doc).first { ExcelUIDriver.role($0) == "AXSheet" } ?? ui.windows().first { ExcelUIDriver.subrole($0) == "AXDialog" }
        }), let saveButton = ui.button("Save", in: panel) {
            try await ui.click(saveButton, label: "Save")
            return .success("Saved “\(state?.wb ?? "the workbook")” with File → Save (default name and folder).", verified: false)
        }
        return .success("Saved “\(state?.wb ?? "the workbook")” with File → Save.")
    }

    private static func exportPDF(params: [String: String]) async -> OfficeBridgeResult {
        await MacOfficeBridge.runJXA(script: exportPDFScript, payload: ["path": params["path"] ?? ""], timeoutSeconds: 20)
    }

    // MARK: - Reads (never write)

    /// Whether the last failed read was refused by macOS Automation permission, not a busy Excel.
    private static var lastReadDenied = false

    static func readState(_ request: [String: Any] = [:]) async -> ExcelSheetState? {
        let res = await MacOfficeBridge.runJXA(script: readScript, payload: request, timeoutSeconds: 5)
        lastReadDenied = res.tccDenied
        guard res.ok, let json = res.data["json"], let data = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(ExcelSheetState.self, from: data)
    }

    private static func requireState(_ request: [String: Any] = [:]) async throws -> ExcelSheetState {
        if let state = await readState(request) { return state }
        // Excel stops answering Automation while a menu is open or a dialog is up: clear it, read again.
        if !lastReadDenied, let excel = NSRunningApplication.runningApplications(withBundleIdentifier: "com.microsoft.Excel").first {
            let cleared = await ScreenBlockers.clearAll(pid: excel.processIdentifier)
            if !cleared.isEmpty, let state = await readState(request) { return state }
        }
        throw ExcelUIError(lastReadDenied
            ? "Anees couldn’t read the workbook. Allow Anees to control Microsoft Excel in System Settings → Privacy & Security → Automation."
            : "Excel didn’t answer when Anees read the workbook. Check that no Excel dialog is waiting, then ask again.")
    }

    private static func resolveRange(_ target: String, state: ExcelSheetState) throws -> String {
        let t = target.trimmingCharacters(in: .whitespaces)
        if isGenericTarget(t) {
            guard let used = state.used, !used.isEmpty else { throw ExcelUIError("The sheet is empty.") }
            return used
        }
        if t.lowercased().hasPrefix("select") {
            guard let sel = state.sel, !sel.isEmpty else { throw ExcelUIError("Nothing is selected.") }
            return sel
        }
        if let table = findTable(t, in: state) { return table.addr }
        if isRangeRef(t) || rowSpec(t, count: 1) != nil || columnSpec(t, count: 1) != nil {
            return t.uppercased()
        }
        throw ExcelUIError("“\(t)” isn’t a range like B2:D9.")
    }

    private static func findTable(_ name: String, in state: ExcelSheetState) -> ExcelSheetState.Table? {
        let tables = state.tables ?? []
        if let n = Int(name), tables.indices.contains(n - 1) { return tables[n - 1] }
        return tables.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }
    }

    private static func matchSheet(_ raw: String, in sheets: [String]) -> String? {
        let name = raw.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return nil }
        if let n = Int(name), sheets.indices.contains(n - 1) { return sheets[n - 1] }
        return sheets.first { $0.caseInsensitiveCompare(name) == .orderedSame }
            ?? sheets.first { $0.lowercased().contains(name.lowercased()) }
    }

    // MARK: - Pure helpers (unit tested)

    /// A target that means the whole active sheet: a generic word or the sheet's own name.
    nonisolated static func isWholeSheetTarget(_ t: String, sheet: String?) -> Bool {
        if isGenericTarget(t) { return true }
        guard let sheet, !sheet.isEmpty else { return false }
        return t.trimmingCharacters(in: .whitespaces).caseInsensitiveCompare(sheet) == .orderedSame
    }

    /// Whether a clear also deletes the sheet's charts, which Edit → Clear never removes.
    nonisolated static func clearRemovesCharts(op: String, wholeSheet: Bool) -> Bool {
        op == "clear_sheet" || (op == "clear_all" && wholeSheet)
    }

    nonisolated static func isGenericTarget(_ t: String) -> Bool {
        // Models also write “active_sheet”, “the current sheet”, “whole workbook” and the like.
        var key = t.trimmingCharacters(in: .whitespaces).lowercased()
            .replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " ")
        for prefix in ["the ", "this ", "active ", "current ", "whole ", "entire ", "all "] where key.hasPrefix(prefix) {
            key = String(key.dropFirst(prefix.count))
        }
        return ["", "all", "used", "used range", "sheet", "worksheet", "table", "tables", "workbook", "current",
                "everything", "data", "active", "page", "screen", "contents"].contains(key)
    }

    nonisolated static func isCellRef(_ s: String) -> Bool {
        s.range(of: #"^[A-Za-z]{1,3}[1-9][0-9]{0,6}$"#, options: .regularExpression) != nil
    }

    nonisolated static func isRangeRef(_ s: String) -> Bool {
        s.trimmingCharacters(in: .whitespaces)
            .range(of: #"^[A-Za-z]{1,3}[1-9][0-9]{0,6}(:[A-Za-z]{1,3}[1-9][0-9]{0,6})?$"#, options: .regularExpression) != nil
    }

    nonisolated static func columnIndex(_ letters: String) -> Int? {
        guard letters.range(of: #"^[A-Z]{1,3}$"#, options: .regularExpression) != nil else { return nil }
        let n = letters.unicodeScalars.reduce(0) { $0 * 26 + Int($1.value) - 64 }
        return n <= 16_384 ? n : nil
    }

    nonisolated static func columnName(_ index: Int) -> String {
        var n = index
        var s = ""
        while n > 0 {
            let m = (n - 1) % 26
            s = String(UnicodeScalar(UInt8(65 + m))) + s
            n = (n - 1) / 26
        }
        return s
    }

    nonisolated static func parseCell(_ s: String) -> (row: Int, col: Int)? {
        let up = s.trimmingCharacters(in: .whitespaces).uppercased()
        guard isCellRef(up) else { return nil }
        let letters = String(up.prefix { $0.isLetter })
        guard let col = columnIndex(letters), let row = Int(up.dropFirst(letters.count)) else { return nil }
        return (row, col)
    }

    nonisolated static func rangeAddress(row: Int, col: Int, rows: Int, cols: Int) -> String {
        let first = "\(columnName(col))\(row)"
        if rows <= 1 && cols <= 1 { return first }
        return "\(first):\(columnName(col + max(1, cols) - 1))\(row + max(1, rows) - 1)"
    }

    /// “3” → “3:3”, “3:5” → “3:5”; `count` extends a single row.
    nonisolated static func rowSpec(_ raw: String, count: Int) -> String? {
        let parts = raw.replacingOccurrences(of: " ", with: "").split(separator: ":").map(String.init)
        guard (1...2).contains(parts.count), let a = Int(parts[0]), a >= 1, a <= 1_048_576 else { return nil }
        let b = parts.count == 2 ? Int(parts[1]) : a + max(1, count) - 1
        guard let b, b >= a, b <= 1_048_576 else { return nil }
        return "\(a):\(b)"
    }

    /// “C” → “C:C”, “c:e” → “C:E”; `count` extends a single column.
    nonisolated static func columnSpec(_ raw: String, count: Int) -> String? {
        let parts = raw.replacingOccurrences(of: " ", with: "").uppercased().split(separator: ":").map(String.init)
        guard (1...2).contains(parts.count), let a = columnIndex(parts[0]) else { return nil }
        let b = parts.count == 2 ? columnIndex(parts[1]) : a + max(1, count) - 1
        guard let b, b >= a, b <= 16_384 else { return nil }
        return "\(columnName(a)):\(columnName(b))"
    }

    nonisolated static func sanitizedSheetName(_ raw: String) -> String {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: #"[\\/?*\[\]:]"#, with: "-", options: .regularExpression)
        return String(cleaned.prefix(31)).trimmingCharacters(in: CharacterSet(charactersIn: "' "))
    }

    nonisolated static func truthy(_ raw: String) -> Bool {
        let s = raw.trimmingCharacters(in: .whitespaces).lowercased()
        return !s.isEmpty && !["false", "0", "no", "none", "off"].contains(s)
    }

    nonisolated static func clampedInt(_ raw: String?, _ low: Int, _ high: Int, _ fallback: Int) -> Int {
        guard let raw, let n = Int(raw.trimmingCharacters(in: .whitespaces)) else { return fallback }
        return min(high, max(low, n))
    }

    /// Text Excel parses like typed input when pasted: tabs separate cells, newlines rows.
    /// Tabs and line breaks inside a value become spaces, and quotes are escaped so Excel
    /// keeps them.
    nonisolated static func tabSeparated(_ grid: [[String]]) -> String {
        grid.map { row in
            row.map { cell -> String in
                var v = cell.replacingOccurrences(of: "\r\n", with: " ")
                    .replacingOccurrences(of: "\n", with: " ")
                    .replacingOccurrences(of: "\r", with: " ")
                    .replacingOccurrences(of: "\t", with: " ")
                if v.contains("\"") {
                    v = "\"" + v.replacingOccurrences(of: "\"", with: "\"\"") + "\""
                }
                return v
            }.joined(separator: "\t")
        }.joined(separator: "\n")
    }

    nonisolated static func sameCellText(_ written: String, _ wanted: String) -> Bool {
        let a = written.trimmingCharacters(in: .whitespaces)
        let b = wanted.trimmingCharacters(in: .whitespaces)
        if a.caseInsensitiveCompare(b) == .orderedSame { return true }
        let num: (String) -> Double? = { Double($0.replacingOccurrences(of: ",", with: "")) }
        if let x = num(a), let y = num(b) { return abs(x - y) < 1e-9 }
        return !a.isEmpty && !b.isEmpty && a.lowercased().replacingOccurrences(of: " ", with: "") == b.lowercased().replacingOccurrences(of: " ", with: "")
    }

    /// Rows from `rows_json`/`values_json`/`data_json` (arrays, or objects keyed by header)
    /// plus optional `headers_json`. Ragged rows are padded; size is capped.
    nonisolated static func gridFromParams(_ params: [String: String]) -> [[String]] {
        func parse(_ key: String) -> [Any]? {
            guard let raw = params[key], let d = raw.data(using: .utf8) else { return nil }
            return try? JSONSerialization.jsonObject(with: d) as? [Any]
        }
        let rows = ["rows_json", "values_json", "data_json"].lazy.compactMap(parse).first { !$0.isEmpty } ?? []
        let headers = parse("headers_json") ?? []
        guard !rows.isEmpty else { return [] }
        func text(_ v: Any?) -> String {
            switch v {
            case nil, is NSNull: return ""
            case let n as NSNumber:
                // JSON numbers bridge to Bool too, so only a real boolean becomes TRUE/FALSE.
                if CFGetTypeID(n) == CFBooleanGetTypeID() { return n.boolValue ? "TRUE" : "FALSE" }
                return n.stringValue
            case let s as String: return s
            default: return "\(v!)"
            }
        }
        var out: [[String]] = []
        if !headers.isEmpty { out.append(headers.prefix(50).map(text)) }
        var keys: [String]?
        if let first = rows.first as? [String: Any] {
            keys = first.keys.sorted()
            if out.isEmpty { out.append(keys!) }
        }
        for r in rows.prefix(500) {
            if let keys, let dict = r as? [String: Any] {
                out.append(keys.map { text(dict[$0]) })
            } else if let arr = r as? [Any] {
                out.append(arr.prefix(50).map(text))
            } else {
                out.append([text(r)])
            }
        }
        let width = max(1, out.map(\.count).max() ?? 1)
        return out.map { $0 + Array(repeating: "", count: width - $0.count) }
    }

    nonisolated static func sampleGrid(count: Int, row r0: Int, col c0: Int) -> [[String]] {
        let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
        var grid = [["Month", "Revenue", "Expenses", "Profit"]]
        for i in 0..<min(12, max(1, count)) {
            let row = r0 + 1 + i
            let revenue = 100 * Int.random(in: 80...200)
            let expenses = 100 * Int.random(in: 40...max(40, revenue / 100 - 10))
            grid.append([months[i], String(revenue), String(expenses),
                         "=\(columnName(c0 + 1))\(row)-\(columnName(c0 + 2))\(row)"])
        }
        return grid
    }

    nonisolated static func numberFormatCode(_ raw: String) -> String {
        switch raw.trimmingCharacters(in: .whitespaces).lowercased() {
        case "currency", "usd", "dollar", "dollars", "money": return "$#,##0.00"
        case "egp": return "\"EGP\" #,##0.00"
        case "eur", "euro": return "€#,##0.00"
        case "percent", "percentage", "%": return "0.0%"
        case "integer", "int", "whole": return "#,##0"
        case "comma", "number", "decimal": return "#,##0.00"
        case "date": return "yyyy-mm-dd"
        case "text": return "@"
        case "general": return "General"
        default: return raw.trimmingCharacters(in: .whitespaces)
        }
    }

    /// Excel’s palette offers named swatches, so a requested colour maps to the nearest one.
    nonisolated static func standardColor(for raw: String, fill: Bool) -> String? {
        let swatches: [(String, (Int, Int, Int))] = [
            ("Dark Red", (192, 0, 0)), ("Red", (255, 0, 0)), ("Orange", (255, 192, 0)),
            ("Yellow", (255, 255, 0)), ("Light Green", (146, 208, 80)), ("Green", (0, 176, 80)),
            ("Light Blue", (0, 176, 240)), ("Blue", (0, 112, 192)), ("Dark Blue", (0, 32, 96)),
            ("Purple", (112, 48, 160)), ("White, Background 1", (255, 255, 255)), ("Black, Text 1", (0, 0, 0))
        ]
        let key = raw.trimmingCharacters(in: .whitespaces).lowercased().replacingOccurrences(of: "_", with: " ")
        if fill, ["none", "no color", "no colour", "clear", "transparent"].contains(key) { return "No Color" }
        let aliases = ["white": "White, Background 1", "black": "Black, Text 1", "navy": "Dark Blue",
                       "gray": "Black, Text 1", "grey": "Black, Text 1", "lightblue": "Light Blue",
                       "lightgreen": "Light Green", "darkred": "Dark Red", "darkblue": "Dark Blue"]
        if let alias = aliases[key.replacingOccurrences(of: " ", with: "")] { return alias }
        if let named = swatches.first(where: { $0.0.lowercased() == key }) { return named.0 }
        let hex = key.hasPrefix("#") ? String(key.dropFirst()) : key
        guard hex.count == 6, let v = Int(hex, radix: 16) else { return nil }
        let (r, g, b) = ((v >> 16) & 255, (v >> 8) & 255, v & 255)
        return swatches.min { a, c in
            let da = (a.1.0 - r) * (a.1.0 - r) + (a.1.1 - g) * (a.1.1 - g) + (a.1.2 - b) * (a.1.2 - b)
            let dc = (c.1.0 - r) * (c.1.0 - r) + (c.1.1 - g) * (c.1.1 - g) + (c.1.2 - b) * (c.1.2 - b)
            return da < dc
        }?.0
    }

    /// Insert → Chart submenu entry for a requested chart kind.
    nonisolated static func chartMenuChoice(_ raw: String) -> (menu: String, key: String) {
        let k = raw.lowercased().replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " ")
            .replacingOccurrences(of: " chart", with: "").trimmingCharacters(in: .whitespaces)
        if k.contains("bar") { return ("Bar", "bar") }
        if k.contains("line") { return ("Line", "line") }
        if k.contains("pie") || k.contains("doughnut") || k.contains("donut") { return ("Pie", "pie") }
        if k.contains("area") { return ("Area", "area") }
        if k.contains("scatter") || k == "xy" { return ("X Y (Scatter)", "scatter") }
        return ("Column", "column")
    }

    // MARK: - Scripts (read-only, plus PDF export)

    private static let readScript = #"""
    ObjC.import("Foundation");
    function run() {
      const raw = ObjC.unwrap($.NSProcessInfo.processInfo.environment.objectForKey("ANEES_OFFICE_JSON"));
      const req = raw ? JSON.parse(raw) : {};
      const excel = Application("Microsoft Excel");
      if (!excel.running()) return JSON.stringify({ ok: false, summary: "Microsoft Excel is not running." });
      const info = { books: 0 };
      try { info.books = excel.workbooks.length; } catch (_) {}
      if (info.books === 0) return JSON.stringify({ ok: true, summary: "ok", data: { json: JSON.stringify(info) } });
      const wb = excel.activeWorkbook, ws = excel.activeSheet;
      const addr = r => { try { return String(r.getAddress({ rowAbsolute: false, columnAbsolute: false })); } catch (_) { return ""; } };
      const blank = v => { if (v === null || v === undefined) return true; if (Array.isArray(v)) return v.every(blank); return String(v).trim() === ""; };
      const cells = r => { try { return r.rows.length * r.columns.length; } catch (_) { return Infinity; } };
      const colName = n => { let s = ""; while (n > 0) { const m = (n - 1) % 26; s = String.fromCharCode(65 + m) + s; n = Math.floor((n - 1) / 26); } return s; };
      const isRange = t => /^[A-Za-z]{1,3}[0-9]{1,7}(:[A-Za-z]{1,3}[0-9]{1,7})?$/.test(String(t || "").trim());
      info.wb = String(wb.name());
      info.sheet = String(ws.name());
      try { info.path = String(wb.fullName()); } catch (_) {}
      try { info.sheets = wb.worksheets.name().map(String); } catch (_) { info.sheets = [info.sheet]; }
      try {
        const u = ws.usedRange;
        info.used = addr(u);
        info.usedBlank = cells(u) > 200000 ? false : blank(u.value());
        info.ur = u.firstRowIndex(); info.uc = u.firstColumnIndex(); info.urows = u.rows.length; info.ucols = u.columns.length;
      } catch (_) { info.used = ""; info.usedBlank = true; }
      try { info.active = addr(excel.activeCell); } catch (_) { info.active = ""; }
      try { info.sel = addr(excel.selection); } catch (_) { info.sel = ""; }
      info.tables = [];
      try {
        const n = ws.listObjects.length;
        for (let i = 0; i < n; i++) { const lo = ws.listObjects[i]; info.tables.push({ name: String(lo.name()), addr: addr(lo.rangeObject) }); }
      } catch (_) {}
      info.charts = [];
      try { const n = ws.chartObjects.length; for (let i = 0; i < n; i++) info.charts.push(String(ws.chartObjects[i].name())); } catch (_) {}
      const target = String(req.target || "").trim();
      if (req.region) {
        let region = null;
        if (isRange(target)) {
          region = ws.ranges[target.toUpperCase()];
          if (cells(region) === 1) { try { region = region.currentRegion; } catch (_) {} }
        } else {
          try { if (ws.listObjects.length > 0) region = ws.listObjects[0].rangeObject; } catch (_) {}
          if (!region) { try { const cr = excel.activeCell.currentRegion; if (!blank(cr.value())) region = cr; } catch (_) {} }
          if (!region) { try { region = ws.usedRange; } catch (_) {} }
        }
        if (region) {
          info.region = addr(region);
          info.regionBlank = cells(region) > 200000 ? false : blank(region.value());
          info.rr = region.firstRowIndex(); info.rc = region.firstColumnIndex(); info.rrows = region.rows.length; info.rcols = region.columns.length;
          try {
            const hdr = ws.ranges[colName(info.rc) + info.rr + ":" + colName(info.rc + Math.min(info.rcols, 60) - 1) + info.rr].value();
            const row = Array.isArray(hdr) ? (Array.isArray(hdr[0]) ? hdr[0] : hdr) : [hdr];
            info.headers = row.map(v => (v === null || v === undefined) ? "" : String(v));
          } catch (_) { info.headers = []; }
          try { const n = ws.ranges[colName(info.rc) + info.rr].listObject.name(); info.regionTable = (n === null || n === undefined) ? "" : String(n); } catch (_) { info.regionTable = ""; }
        }
      }
      if (req.probe && isRange(req.probe)) {
        try { const r = ws.ranges[String(req.probe)]; info.probeBlank = cells(r) > 200000 ? false : blank(r.value()); } catch (_) { info.probeBlank = false; }
      }
      if (req.cells && isRange(req.cells)) {
        try {
          const r = ws.ranges[String(req.cells)];
          if (cells(r) <= 400) { const f = r.formula(); info.formulas = Array.isArray(f) ? f.map(x => Array.isArray(x) ? x.map(String) : [String(x)]) : [[String(f)]]; }
        } catch (_) {}
      }
      if (req.font && isRange(req.font)) {
        try { const f = ws.ranges[String(req.font)].fontObject; info.bold = f.bold() === true; info.italic = f.italic() === true; } catch (_) {}
      }
      try { info.frozen = excel.activeWindow.freezePanes() === true; } catch (_) {}
      return JSON.stringify({ ok: true, summary: "ok", data: { json: JSON.stringify(info) } });
    }
    """#

    private static let activateSheetScript = #"""
    ObjC.import("Foundation");
    function run() {
      const raw = ObjC.unwrap($.NSProcessInfo.processInfo.environment.objectForKey("ANEES_OFFICE_JSON"));
      const req = raw ? JSON.parse(raw) : {};
      const excel = Application("Microsoft Excel");
      excel.activeWorkbook.worksheets[String(req.name || "")].activateObject();
      return JSON.stringify({ ok: true, summary: "ok" });
    }
    """#

    private static let exportPDFScript = #"""
    ObjC.import("Foundation");
    function run() {
      const raw = ObjC.unwrap($.NSProcessInfo.processInfo.environment.objectForKey("ANEES_OFFICE_JSON"));
      const req = raw ? JSON.parse(raw) : {};
      const excel = Application("Microsoft Excel");
      if (!excel.running() || excel.workbooks.length === 0) return JSON.stringify({ ok: false, summary: "Open a workbook in Microsoft Excel first." });
      const wb = excel.activeWorkbook;
      const desktop = ObjC.unwrap($.NSHomeDirectory()) + "/Desktop/";
      const base = String(wb.name()).replace(/\.xls[xmb]?$/i, "").replace(/[^a-zA-Z0-9 _-]+/g, "_") || "Workbook";
      const outPath = (req.path && String(req.path).trim()) ? String(req.path).trim() : (desktop + base + ".pdf");
      excel.saveWorkbookAs(wb, { filename: outPath, fileFormat: "PDF file format" });
      return JSON.stringify({ ok: true, verified: true, summary: "Exported the workbook to PDF at " + outPath + "." });
    }
    """#
}
#endif
