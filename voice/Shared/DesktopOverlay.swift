#if os(macOS)
import AppKit

/// ScreenCaptureKit uses a top-left origin. AppKit uses bottom-left points.
enum DesktopOverlayLayout {
    static func anchor(_ point: CGPoint, in frame: CGRect) -> CGPoint? {
        guard !frame.isEmpty, (0...1).contains(point.x), (0...1).contains(point.y) else { return nil }
        return CGPoint(x: frame.minX + frame.width * point.x, y: frame.maxY - frame.height * point.y)
    }

    static func rect(_ normalized: CGRect, in frame: CGRect) -> CGRect? {
        guard !frame.isEmpty, normalized.width > 0, normalized.height > 0,
              normalized.minX.isFinite, normalized.minY.isFinite,
              normalized.width.isFinite, normalized.height.isFinite,
              normalized.minX >= 0, normalized.minY >= 0,
              normalized.maxX <= 1, normalized.maxY <= 1 else { return nil }
        return CGRect(x: frame.minX + frame.width * normalized.minX,
                      y: frame.maxY - frame.height * normalized.maxY,
                      width: frame.width * normalized.width,
                      height: frame.height * normalized.height)
    }

    static func avoiding(_ point: CGPoint, bar: CGRect, visible: CGRect) -> CGRect {
        guard bar.insetBy(dx: -42, dy: -72).contains(point) else { return bar }
        let y = point.y < visible.midY ? visible.maxY - bar.height - 16 : visible.minY + 16
        let x = min(max(bar.minX, visible.minX), visible.maxX - bar.width)
        return CGRect(origin: CGPoint(x: x, y: y), size: bar.size)
    }
}

struct DesktopBarControls {
    let ready: Bool
    let pending: Bool
    let micEnabled: Bool
    var canEdit: Bool { ready && !pending }
    var canToggleMic: Bool { micEnabled || canEdit }
    func canSend(_ draft: String) -> Bool {
        canEdit && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

private final class CommandPanel: NSPanel {
    override var canBecomeMain: Bool { false }
    override var canBecomeKey: Bool { true }
}

private final class CommandField: NSTextField {
    override var needsPanelToBecomeKey: Bool { true }
    override var acceptsFirstResponder: Bool { isEnabled }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor
final class DesktopOverlay: NSObject, NSTextFieldDelegate {
    var onMic: (() -> Void)? { didSet { refreshControls() } }
    var micEnabled = false { didSet { refreshControls() } }
    var allowAnyFrontApp = false
    private var submit: ((String) -> Void)?
    private var stop: (() -> Void)?
    private var bar: NSPanel?
    private var annotation: NSPanel?
    private var cursorOverlay: NSPanel?
    private weak var cursorView: LiveCursorView?
    private var cursorExpiry: Task<Void, Never>?
    private weak var field: CommandField?
    private weak var statusLabel: NSTextField?
    private weak var sendButton: NSButton?
    private weak var micButton: NSButton?
    private var draftApp: NSRunningApplication?
    private var ready = true
    private var pending: Task<Void, Never>?
    private var expiry: Task<Void, Never>?
    private var controls: DesktopBarControls {
        DesktopBarControls(ready: ready, pending: pending != nil, micEnabled: micEnabled)
    }

    private func screen(_ display: CGDirectDisplayID) -> NSScreen? {
        guard display == CGMainDisplayID() else { return nil }
        return NSScreen.screens.first {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == display
        }
    }

    func showBar(onSubmit: @escaping (String) -> Void, onStop: @escaping () -> Void) {
        pending?.cancel()
        pending = nil
        bar?.orderOut(nil)
        draftApp = nil
        guard let visible = screen(CGMainDisplayID())?.visibleFrame,
              visible.width >= 320, visible.height >= 120 else { close(); onStop(); return }
        submit = onSubmit
        stop = onStop
        ready = true
        let size = CGSize(width: min(490, visible.width - 32), height: 86)
        let rect = CGRect(origin: CGPoint(x: visible.midX - size.width / 2, y: visible.minY + 16), size: size)
        let panel = CommandPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel],
                                 backing: .buffered, defer: false)
        panel.title = "Anees desktop commands"
        panel.level = .floating
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.isMovableByWindowBackground = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.animationBehavior = .none

        let background = NSVisualEffectView(frame: CGRect(origin: .zero, size: size))
        background.material = .popover
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 16
        background.layer?.masksToBounds = true
        panel.contentView = background
        let liveDot = NSView()
        liveDot.wantsLayer = true
        liveDot.layer?.backgroundColor = NSColor.systemRed.cgColor
        liveDot.layer?.cornerRadius = 4
        liveDot.translatesAutoresizingMaskIntoConstraints = false
        liveDot.widthAnchor.constraint(equalToConstant: 8).isActive = true
        liveDot.heightAnchor.constraint(equalToConstant: 8).isActive = true
        let brand = NSTextField(labelWithString: "Anees LIVE")
        brand.font = .systemFont(ofSize: 13, weight: .semibold)
        let status = NSTextField(labelWithString: "Ready")
        status.font = .systemFont(ofSize: 12)
        status.textColor = .secondaryLabelColor
        status.lineBreakMode = .byTruncatingTail
        status.setAccessibilityLabel("Desktop status")
        status.setContentHuggingPriority(.defaultLow, for: .horizontal)
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let microphone = NSButton(title: "Mic off", target: self, action: #selector(toggleMic))
        microphone.imagePosition = .imageLeading
        microphone.keyEquivalent = ""
        let end = NSButton(title: "Stop", target: self, action: #selector(endSharing))
        end.contentTintColor = .systemRed
        end.setAccessibilityLabel("Stop desktop sharing")
        for button in [microphone, end] { button.controlSize = .small }
        let header = NSStackView(views: [liveDot, brand, status, microphone, end])
        let input = CommandField()
        input.controlSize = .large
        input.bezelStyle = .roundedBezel
        input.usesSingleLineMode = true
        input.placeholderString = "Ask about this screen or give a command"
        input.setAccessibilityLabel("Desktop question or command")
        input.delegate = self
        input.setContentHuggingPriority(.defaultLow, for: .horizontal)
        input.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let send = NSButton(title: "Send", target: self, action: #selector(sendCommand))
        send.controlSize = .large
        send.bezelColor = .controlAccentColor
        send.setAccessibilityLabel("Send desktop command")
        let entry = NSStackView(views: [input, send])
        for row in [header, entry] {
            row.orientation = .horizontal
            row.alignment = .centerY
            row.spacing = 8
            row.translatesAutoresizingMaskIntoConstraints = false
            background.addSubview(row)
            row.leadingAnchor.constraint(equalTo: background.leadingAnchor, constant: 14).isActive = true
            row.trailingAnchor.constraint(equalTo: background.trailingAnchor, constant: -14).isActive = true
        }
        header.centerYAnchor.constraint(equalTo: background.topAnchor, constant: 21).isActive = true
        entry.centerYAnchor.constraint(equalTo: background.bottomAnchor, constant: -28).isActive = true
        bar = panel
        field = input
        statusLabel = status
        sendButton = send
        micButton = microphone
        refreshControls()
        panel.orderFrontRegardless()
    }

    func updateBar(status: String, ready: Bool) {
        self.ready = ready
        statusLabel?.stringValue = status
        statusLabel?.toolTip = status
        if !ready, bar?.isKeyWindow == true { releaseKeyboard() }
        refreshControls()
    }

    private func refreshControls() {
        field?.isEnabled = controls.canEdit
        sendButton?.isEnabled = controls.canSend(field?.stringValue ?? "")
        micButton?.isHidden = onMic == nil
        micButton?.isEnabled = controls.canToggleMic
        micButton?.image = NSImage(systemSymbolName: micEnabled ? "mic.fill" : "mic.slash", accessibilityDescription: nil)
        micButton?.title = micEnabled ? "Mic on" : "Mic off"
        micButton?.setAccessibilityLabel(micEnabled ? "Turn microphone off" : "Turn microphone on")
    }

    @objc private func toggleMic() {
        guard controls.canToggleMic else { return }
        if bar?.isKeyWindow == true { releaseKeyboard() }
        onMic?()
    }

    @objc private func endSharing() {
        let done = stop
        close()
        done?()
    }

    func controlTextDidBeginEditing(_ notification: Notification) {
        draftApp = NSWorkspace.shared.frontmostApplication
        guard let editor = field?.currentEditor() as? NSTextView else { return }
        editor.isAutomaticTextReplacementEnabled = false
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
    }

    func controlTextDidChange(_ notification: Notification) { refreshControls() }

    // Only the panel's field editor receives these commands. No event monitor.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard control === field, !textView.hasMarkedText() else { return false }
        switch selector {
        case #selector(NSResponder.insertNewline(_:)): sendCommand()
        case #selector(NSResponder.cancelOperation(_:)): releaseKeyboard()
        default: return false
        }
        return true
    }

    @objc private func sendCommand() {
        guard let field, controls.canSend(field.stringValue),
              (field.currentEditor() as? NSTextView)?.hasMarkedText() != true else { return }
        let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.utf8.count <= 16_384 else { updateBar(status: "Please shorten the command.", ready: true); return }
        releaseKeyboard(command: text)
    }

    /// A nonactivating panel can borrow keyboard focus without changing the
    /// frontmost application. Ordering it out gives the keyboard back. Never
    /// activate another app or guess which target the user meant.
    private func releaseKeyboard(command: String? = nil) {
        guard let bar, pending == nil else { return }
        let target = draftApp
        bar.makeFirstResponder(nil)
        bar.orderOut(nil)
        pending = Task { @MainActor [weak self, weak bar] in
            await Task.yield()
            guard !Task.isCancelled, let self, let bar, self.bar === bar else { return }
            self.pending = nil
            bar.orderFrontRegardless()
            guard let command, self.ready else { self.refreshControls(); return }
            if !self.allowAnyFrontApp {
                guard let target, !target.isTerminated, NSWorkspace.shared.frontmostApplication == target,
                      !bar.isKeyWindow else {
                    self.draftApp = NSWorkspace.shared.frontmostApplication
                    self.updateBar(status: "App changed. Review and send again.", ready: true)
                    return
                }
            }
            self.draftApp = nil
            self.field?.stringValue = ""
            self.refreshControls()
            self.submit?(command)
        }
    }

    func avoid(display: CGDirectDisplayID, point: CGPoint?) {
        guard let bar, let point, let screen = screen(display),
              let anchor = DesktopOverlayLayout.anchor(point, in: screen.frame) else { return }
        let frame = DesktopOverlayLayout.avoiding(anchor, bar: bar.frame, visible: screen.visibleFrame)
        if frame != bar.frame { bar.setFrame(frame, display: true, animate: false) }
    }

    func highlight(display: CGDirectDisplayID, point: CGPoint, bounds: CGRect? = nil,
                   style: AnnotationStyle = .highlight, label: String,
                   shouldInvalidate: (() -> Bool)? = nil) throws {
        clearHighlight()
        guard let screen = screen(display), let anchor = DesktopOverlayLayout.anchor(point, in: screen.frame) else {
            throw NSError(domain: "Anees.DesktopOverlay", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "That point is outside the shared main display."])
        }
        let initialFrame = screen.frame
        let screenTarget = bounds.flatMap { DesktopOverlayLayout.rect($0, in: initialFrame) }
        avoid(display: display, point: point)
        let panel = NSPanel(contentRect: initialFrame, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .floating
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .ignoresCycle]
        panel.animationBehavior = .none
        let marker = DesktopMarker(frame: CGRect(origin: .zero, size: initialFrame.size))
        marker.anchor = panel.convertPoint(fromScreen: anchor)
        marker.targetRect = screenTarget.map { panel.convertFromScreen($0) }
        marker.style = style
        marker.visible = panel.convertFromScreen(screen.visibleFrame)
        marker.label = String(label.prefix(80))
        marker.setAccessibilityElement(false)
        panel.contentView = marker
        annotation = panel
        panel.orderFrontRegardless()
        let app = NSWorkspace.shared.frontmostApplication
        expiry = Task { [weak self] in
            for _ in 0..<35 {
                do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
                guard let self else { return }
                if app?.isActive != true || app?.isTerminated == true { break }
                if self.screen(display)?.frame != initialFrame { break }
                if shouldInvalidate?() == true { break }
            }
            self?.clearHighlight()
        }
    }

    func showDragPath(display: CGDirectDisplayID, from: CGPoint, to: CGPoint, label: String) {
        clearHighlight()
        guard let screen = screen(display),
              let start = DesktopOverlayLayout.anchor(from, in: screen.frame),
              let end = DesktopOverlayLayout.anchor(to, in: screen.frame) else { return }
        avoid(display: display, point: to)
        let panel = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .floating
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .ignoresCycle]
        panel.animationBehavior = .none
        let marker = DesktopMarker(frame: CGRect(origin: .zero, size: screen.frame.size))
        marker.anchor = panel.convertPoint(fromScreen: end)
        marker.dragStart = panel.convertPoint(fromScreen: start)
        marker.style = .arrow
        marker.visible = panel.convertFromScreen(screen.visibleFrame)
        marker.label = String(label.prefix(80))
        marker.setAccessibilityElement(false)
        panel.contentView = marker
        annotation = panel
        panel.orderFrontRegardless()
        expiry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(4)) } catch { return }
            self?.clearHighlight()
        }
    }

    /// Shows a lightweight click-through visual halo following the real macOS
    /// cursor while Anees moves, clicks, drags, scrolls, or types on screen.
    func showLiveCursor(display: CGDirectDisplayID, quartzPoint: CGPoint, clicking: Bool, label: String?) {
        guard let screen = screen(display) else { return }
        let bounds = CGDisplayBounds(display)
        let appKitPoint = CGPoint(x: screen.frame.minX + (quartzPoint.x - bounds.minX),
                                  y: screen.frame.maxY - (quartzPoint.y - bounds.minY))
        let panelSize = CGSize(width: 240, height: 84)
        let origin = CGPoint(x: appKitPoint.x - panelSize.width / 2, y: appKitPoint.y - panelSize.height / 2)
        let panel: NSPanel
        let view: LiveCursorView
        if let existing = cursorOverlay, let existingView = cursorView {
            panel = existing
            view = existingView
            panel.setFrameOrigin(origin)
        } else {
            panel = NSPanel(contentRect: CGRect(origin: origin, size: panelSize),
                            styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
            panel.isReleasedWhenClosed = false
            panel.hidesOnDeactivate = false
            panel.ignoresMouseEvents = true
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.level = .statusBar
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            panel.animationBehavior = .none
            view = LiveCursorView(frame: CGRect(origin: .zero, size: panelSize))
            view.setAccessibilityElement(false)
            panel.contentView = view
            cursorOverlay = panel
            cursorView = view
            panel.orderFrontRegardless()
        }
        view.clicking = clicking
        view.label = String((label ?? "").prefix(36))
        view.needsDisplay = true
        cursorExpiry?.cancel()
        cursorExpiry = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(1300)) } catch { return }
            self?.clearLiveCursor()
        }
    }

    func clearLiveCursor() {
        cursorExpiry?.cancel()
        cursorExpiry = nil
        cursorOverlay?.orderOut(nil)
        cursorOverlay = nil
        cursorView = nil
    }

    func clearHighlight() {
        expiry?.cancel()
        expiry = nil
        annotation?.orderOut(nil)
        annotation = nil
    }

    func close() {
        pending?.cancel()
        pending = nil
        clearHighlight()
        clearLiveCursor()
        draftApp = nil
        submit = nil
        stop = nil
        onMic = nil
        micEnabled = false
        field?.delegate = nil
        field?.abortEditing()
        field?.stringValue = ""
        bar?.orderOut(nil)
        bar = nil
    }

    isolated deinit { close() }
}

private final class DesktopMarker: NSView {
    var anchor = CGPoint.zero
    var dragStart: CGPoint?
    var targetRect: CGRect?
    var style: AnnotationStyle = .highlight
    var visible = CGRect.zero
    var label = ""

    override func draw(_ dirtyRect: NSRect) {
        if let start = dragStart {
            let angle = atan2(anchor.y - start.y, anchor.x - start.x)
            let headLength: CGFloat = 18
            let wing1 = CGPoint(x: anchor.x - headLength * cos(angle - .pi / 6),
                                y: anchor.y - headLength * sin(angle - .pi / 6))
            let wing2 = CGPoint(x: anchor.x - headLength * cos(angle + .pi / 6),
                                y: anchor.y - headLength * sin(angle + .pi / 6))
            let path = NSBezierPath()
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            path.move(to: start)
            path.line(to: anchor)
            path.move(to: wing1)
            path.line(to: anchor)
            path.line(to: wing2)
            NSColor.black.withAlphaComponent(0.82).setStroke()
            path.lineWidth = 8
            path.stroke()
            NSColor.systemCyan.setStroke()
            path.lineWidth = 4
            path.stroke()
            let originDot = NSBezierPath(ovalIn: CGRect(x: start.x - 8, y: start.y - 8, width: 16, height: 16))
            NSColor.systemCyan.setFill()
            originDot.fill()
            if !label.isEmpty {
                let styleParagraph = NSMutableParagraphStyle()
                styleParagraph.lineBreakMode = .byTruncatingTail
                styleParagraph.alignment = .center
                let text = NSAttributedString(string: label, attributes: [
                    .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
                    .foregroundColor: NSColor.white,
                    .paragraphStyle: styleParagraph
                ])
                let width = min(320, visible.width - 16, ceil(text.size().width) + 24)
                let mid = CGPoint(x: (start.x + anchor.x) / 2, y: (start.y + anchor.y) / 2)
                let x = min(max(visible.minX + 8, mid.x - width / 2), visible.maxX - width - 8)
                let y = min(max(visible.minY + 8, mid.y + 12), visible.maxY - 40)
                let box = CGRect(x: x, y: y, width: width, height: 30)
                NSColor.black.withAlphaComponent(0.90).setFill()
                NSBezierPath(roundedRect: box, xRadius: 10, yRadius: 10).fill()
                text.draw(in: box.insetBy(dx: 10, dy: 6))
            }
            return
        }
        let baseBox = targetRect?.insetBy(dx: -8, dy: -6) ?? CGRect(x: anchor.x - 28, y: anchor.y - 20, width: 56, height: 40)
        let clampedBox = baseBox.intersection(visible.insetBy(dx: 4, dy: 4))
        let focusBox = clampedBox.isEmpty ? baseBox : clampedBox
        var pillOriginAnchor = CGPoint(x: focusBox.midX, y: focusBox.maxY)

        switch style {
        case .highlight:
            let path = NSBezierPath(roundedRect: focusBox, xRadius: 10, yRadius: 10)
            NSColor.systemYellow.withAlphaComponent(0.24).setFill()
            path.fill()
            NSColor.black.withAlphaComponent(0.75).setStroke()
            path.lineWidth = 7
            path.stroke()
            NSColor.systemYellow.setStroke()
            path.lineWidth = 3.5
            path.stroke()
        case .circle:
            let circleBox = targetRect?.insetBy(dx: -14, dy: -10) ?? CGRect(x: anchor.x - 24, y: anchor.y - 24, width: 48, height: 48)
            let ring = NSBezierPath(ovalIn: circleBox)
            NSColor.black.withAlphaComponent(0.8).setStroke()
            ring.lineWidth = 7
            ring.stroke()
            NSColor.systemOrange.setStroke()
            ring.lineWidth = 4
            ring.stroke()
            pillOriginAnchor = CGPoint(x: circleBox.midX, y: circleBox.maxY)
        case .arrow:
            let dx: CGFloat = anchor.x - 90 >= visible.minX + 12 ? -64 : 64
            let dy: CGFloat = anchor.y + 84 <= visible.maxY - 12 ? 56 : -56
            let tail = CGPoint(x: anchor.x + dx, y: anchor.y + dy)
            let tip = CGPoint(x: anchor.x + (dx > 0 ? 10 : -10), y: anchor.y + (dy > 0 ? 10 : -10))
            let angle = atan2(tip.y - tail.y, tip.x - tail.x)
            let headLength: CGFloat = 18
            let wing1 = CGPoint(x: tip.x - headLength * cos(angle - .pi / 6),
                                y: tip.y - headLength * sin(angle - .pi / 6))
            let wing2 = CGPoint(x: tip.x - headLength * cos(angle + .pi / 6),
                                y: tip.y - headLength * sin(angle + .pi / 6))
            let shaft = NSBezierPath()
            shaft.lineCapStyle = .round
            shaft.lineJoinStyle = .round
            shaft.move(to: tail)
            shaft.line(to: tip)
            shaft.move(to: wing1)
            shaft.line(to: tip)
            shaft.line(to: wing2)
            NSColor.black.withAlphaComponent(0.82).setStroke()
            shaft.lineWidth = 9
            shaft.stroke()
            NSColor.systemYellow.setStroke()
            shaft.lineWidth = 4.5
            shaft.stroke()
            let dot = NSBezierPath(ovalIn: CGRect(x: anchor.x - 5, y: anchor.y - 5, width: 10, height: 10))
            NSColor.systemYellow.setFill()
            dot.fill()
            pillOriginAnchor = CGPoint(x: tail.x, y: dy > 0 ? tail.y + 8 : tail.y - 40)
        }

        guard !label.isEmpty else { return }
        let styleParagraph = NSMutableParagraphStyle()
        styleParagraph.lineBreakMode = .byTruncatingTail
        styleParagraph.alignment = .center
        let text = NSAttributedString(string: label, attributes: [
            .font: NSFont.systemFont(ofSize: 14, weight: .semibold),
            .foregroundColor: NSColor.white,
            .paragraphStyle: styleParagraph
        ])
        let width = min(300, visible.width - 16, ceil(text.size().width) + 24)
        let x = min(max(visible.minX + 8, pillOriginAnchor.x - width / 2), visible.maxX - width - 8)
        let defaultY = focusBox.maxY + 42 < visible.maxY ? focusBox.maxY + 10 : focusBox.minY - 42
        let desiredY = style == .arrow ? pillOriginAnchor.y : defaultY
        let box = CGRect(x: x, y: min(max(desiredY, visible.minY + 8), visible.maxY - 40), width: width, height: 32)
        NSColor.black.withAlphaComponent(0.90).setFill()
        NSBezierPath(roundedRect: box, xRadius: 10, yRadius: 10).fill()
        text.draw(in: box.insetBy(dx: 10, dy: 7))
    }
}

private final class LiveCursorView: NSView {
    var clicking = false
    var label = ""

    override func draw(_ dirtyRect: NSRect) {
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let outerRadius: CGFloat = clicking ? 22 : 15
        let outer = NSBezierPath(ovalIn: CGRect(x: center.x - outerRadius, y: center.y - outerRadius,
                                                width: outerRadius * 2, height: outerRadius * 2))
        (clicking ? NSColor.systemOrange : NSColor.systemCyan).withAlphaComponent(clicking ? 0.30 : 0.18).setFill()
        outer.fill()
        NSColor.black.withAlphaComponent(0.65).setStroke()
        outer.lineWidth = 4.5
        outer.stroke()
        (clicking ? NSColor.systemOrange : NSColor.systemCyan).setStroke()
        outer.lineWidth = 2.5
        outer.stroke()

        let dot = NSBezierPath(ovalIn: CGRect(x: center.x - 3.5, y: center.y - 3.5, width: 7, height: 7))
        (clicking ? NSColor.systemOrange : NSColor.systemCyan).setFill()
        dot.fill()

        guard !label.isEmpty else { return }
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        paragraph.alignment = .center
        let text = NSAttributedString(string: label, attributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: .semibold),
            .foregroundColor: NSColor.white,
            .paragraphStyle: paragraph
        ])
        let pillWidth = min(bounds.width - 8, ceil(text.size().width) + 16)
        let pill = CGRect(x: center.x - pillWidth / 2, y: 4, width: pillWidth, height: 22)
        NSColor.black.withAlphaComponent(0.84).setFill()
        NSBezierPath(roundedRect: pill, xRadius: 8, yRadius: 8).fill()
        text.draw(in: pill.insetBy(dx: 6, dy: 4))
    }
}
#endif
