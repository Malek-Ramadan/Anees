#if os(macOS)
import AppKit
import AVFoundation
import SwiftUI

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

enum CopilotPillState: String, Equatable {
    case idle = "Idle"
    case listening = "Listening"
    case acting = "Acting"
    case paused = "Paused"
    case reviewing = "Reviewing"

    var badgeColor: NSColor {
        switch self {
        case .idle: return .systemGreen
        case .listening: return .systemBlue
        case .acting: return .systemOrange
        case .paused: return .systemYellow
        case .reviewing: return .systemPurple
        }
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

/// Vector primitives rendered on the transparent click-through full-screen overlay.
enum OverlayGraphic {
    case circle(center: CGPoint, radius: CGFloat, colorHex: String, label: String)
    case box(rect: CGRect, colorHex: String, label: String)
    case arrow(from: CGPoint, to: CGPoint, colorHex: String, label: String)
    case spotlight(rect: CGRect, label: String)
    case textCard(text: String, anchor: CGPoint, backgroundHex: String, textHex: String, opacity: CGFloat)
    case answerCard(AnswerCard, backgroundHex: String, textHex: String, accentHex: String, opacity: CGFloat)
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
    var onPushToTalk: (() -> Void)? { didSet { refreshControls() } }
    var onResume: (() -> Void)? { didSet { refreshControls() } }
    var onTypingBegan: (() -> Void)?
    var micEnabled = false { didSet { refreshControls() } }
    var voiceMode: CopilotVoiceMode = .continuous { didSet { refreshControls() } }
    var pillState: CopilotPillState = .idle { didSet { refreshStatusAppearance() } }
    var allowAnyFrontApp = false
    /// Whether the person reads Arabic. Set by the session.
    var inArabic: () -> Bool = { false }

    /// A label next to the pointer. Names chosen by the person or read from the screen stay as they are.
    private func shown(_ label: String) -> String {
        guard inArabic(), !ArabicReply.isArabic(label) else { return label }
        if label.hasPrefix("Anees · ") { return ArabicReply.known(label) ?? "أنيس" }
        return ArabicReply.known(label) ?? label
    }
    var settings: CopilotSettings = .shared

    private var submit: ((String) -> Void)?
    private var stop: (() -> Void)?
    private var bar: NSPanel?
    private var barMinimized = false
    private var settingsPopover: NSPopover?
    private var annotation: NSPanel?
    private weak var annotationCanvas: DesktopAnnotationCanvas?
    private var graphics: [OverlayGraphic] = []
    private var cursorOverlay: NSPanel?
    private weak var cursorView: LiveCursorView?
    private var cursorExpiry: Task<Void, Never>?

    private weak var statusDot: NSView?
    private weak var stateBadge: NSTextField?
    private weak var field: CommandField?
    private weak var statusLabel: NSTextField?
    private weak var sendButton: NSButton?
    private weak var micButton: NSButton?
    private weak var pttButton: NSButton?
    private weak var resumeButton: NSButton?
    private weak var settingsButton: NSButton?

    private var draftApp: NSRunningApplication?
    private var ready = true
    private var pending: Task<Void, Never>?
    private var expiry: Task<Void, Never>?

    private var controls: DesktopBarControls {
        DesktopBarControls(ready: ready, pending: pending != nil, micEnabled: micEnabled)
    }

    var isBarVisible: Bool { bar?.isVisible == true && !barMinimized }
    var activeGraphicsCount: Int { graphics.count }

    private func screen(_ display: CGDirectDisplayID) -> NSScreen? {
        guard display == CGMainDisplayID() else { return nil }
        return NSScreen.screens.first {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == display
        }
    }

    func showBar(onSubmit: @escaping (String) -> Void, onStop: @escaping () -> Void) {
        pending?.cancel()
        pending = nil
        settingsPopover?.performClose(nil)
        bar?.orderOut(nil)
        draftApp = nil
        barMinimized = false
        guard let visible = screen(CGMainDisplayID())?.visibleFrame,
              visible.width >= 360, visible.height >= 120 else { close(); onStop(); return }
        submit = onSubmit
        stop = onStop
        ready = true
        let size = CGSize(width: min(560, visible.width - 32), height: 90)
        let rect = CGRect(origin: CGPoint(x: visible.midX - size.width / 2, y: visible.minY + 18), size: size)
        let panel = CommandPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel],
                                 backing: .buffered, defer: false)
        panel.title = "Anees Co-Pilot"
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
        background.material = .hudWindow
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 20
        background.layer?.masksToBounds = true
        background.layer?.borderWidth = 1
        background.layer?.borderColor = NSColor.white.withAlphaComponent(0.14).cgColor
        panel.contentView = background

        let dot = NSView()
        dot.wantsLayer = true
        dot.layer?.backgroundColor = pillState.badgeColor.cgColor
        dot.layer?.cornerRadius = 4.5
        dot.translatesAutoresizingMaskIntoConstraints = false
        dot.widthAnchor.constraint(equalToConstant: 9).isActive = true
        dot.heightAnchor.constraint(equalToConstant: 9).isActive = true

        let badge = NSTextField(labelWithString: pillState.rawValue)
        badge.font = .systemFont(ofSize: 11, weight: .bold)
        badge.textColor = pillState.badgeColor

        let status = NSTextField(labelWithString: "Ready · \(settings.hotkey.display)")
        status.font = .systemFont(ofSize: 12)
        status.textColor = .secondaryLabelColor
        status.lineBreakMode = .byTruncatingTail
        status.setAccessibilityLabel("Desktop status")
        status.setContentHuggingPriority(.defaultLow, for: .horizontal)
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let resume = NSButton(title: "Resume", target: self, action: #selector(resumeClicked))
        resume.controlSize = .small
        resume.bezelColor = .systemGreen
        resume.isHidden = true
        resume.setAccessibilityLabel("Resume paused task")

        let ptt = NSButton(title: "PTT", target: self, action: #selector(pttClicked))
        ptt.image = NSImage(systemSymbolName: "waveform", accessibilityDescription: nil)
        ptt.imagePosition = .imageLeading
        ptt.controlSize = .small
        ptt.toolTip = "Push-to-Talk: click once to speak, click again to finish"
        ptt.setAccessibilityLabel("Push to talk")

        let microphone = NSButton(title: "Voice", target: self, action: #selector(toggleMic))
        microphone.imagePosition = .imageLeading
        microphone.keyEquivalent = ""
        microphone.controlSize = .small
        microphone.toolTip = "Toggle continuous live microphone"

        let gear = NSButton(image: NSImage(systemSymbolName: "gearshape.fill", accessibilityDescription: "Settings")!,
                            target: self, action: #selector(toggleSettingsPopover))
        gear.bezelStyle = .recessed
        gear.isBordered = false
        gear.controlSize = .small
        gear.toolTip = "Co-Pilot settings (speed, instructions, hotkey, overlay colors)"
        gear.setAccessibilityLabel("Co-Pilot settings")

        let end = NSButton(title: "Stop", target: self, action: #selector(endSharing))
        end.bezelColor = .systemRed
        end.contentTintColor = .white
        end.controlSize = .small
        end.toolTip = "Instant kill switch (also double-tap Esc within 500ms or press \(settings.hotkey.display))"
        end.setAccessibilityLabel("Stop desktop sharing")

        let header = NSStackView(views: [dot, badge, status, resume, ptt, microphone, gear, end])

        let input = CommandField()
        input.controlSize = .large
        input.bezelStyle = .roundedBezel
        input.usesSingleLineMode = true
        input.placeholderString = "Speak or type an instruction (mid-task redirect supported)…"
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
            row.spacing = 7
            row.translatesAutoresizingMaskIntoConstraints = false
            background.addSubview(row)
            row.leadingAnchor.constraint(equalTo: background.leadingAnchor, constant: 14).isActive = true
            row.trailingAnchor.constraint(equalTo: background.trailingAnchor, constant: -14).isActive = true
        }
        header.centerYAnchor.constraint(equalTo: background.topAnchor, constant: 22).isActive = true
        entry.centerYAnchor.constraint(equalTo: background.bottomAnchor, constant: -28).isActive = true

        bar = panel
        statusDot = dot
        stateBadge = badge
        field = input
        statusLabel = status
        sendButton = send
        micButton = microphone
        pttButton = ptt
        resumeButton = resume
        settingsButton = gear
        refreshStatusAppearance()
        refreshControls()
        panel.orderFrontRegardless()
    }

    func toggleBarVisibility() {
        guard let bar else { return }
        if barMinimized || !bar.isVisible {
            barMinimized = false
            bar.orderFrontRegardless()
        } else {
            barMinimized = true
            settingsPopover?.performClose(nil)
            bar.orderOut(nil)
        }
    }

    func updateBar(status: String, ready: Bool, state: CopilotPillState? = nil) {
        self.ready = ready
        if let state { self.pillState = state }
        statusLabel?.stringValue = status
        statusLabel?.toolTip = status
        if !ready && pillState == .reviewing, bar?.isKeyWindow == true { releaseKeyboard() }
        refreshStatusAppearance()
        refreshControls()
    }

    private func refreshStatusAppearance() {
        statusDot?.layer?.backgroundColor = pillState.badgeColor.cgColor
        stateBadge?.stringValue = pillState.rawValue
        stateBadge?.textColor = pillState.badgeColor
        resumeButton?.isHidden = (pillState != .paused || onResume == nil)
    }

    private func refreshControls() {
        // Keep the text input enabled in Idle, Listening, Acting, and Paused so
        // the user can switch seamlessly to text or redirect mid-task.
        let editable = (ready || pillState == .acting || pillState == .paused) && pending == nil
        field?.isEnabled = editable
        let hasText = !(field?.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        sendButton?.isEnabled = editable && hasText
        micButton?.isHidden = onMic == nil
        micButton?.isEnabled = controls.canToggleMic
        micButton?.image = NSImage(systemSymbolName: micEnabled ? "mic.fill" : "mic.slash", accessibilityDescription: nil)
        micButton?.title = micEnabled ? "Live" : "Mic"
        micButton?.setAccessibilityLabel(micEnabled ? "Turn continuous microphone off" : "Turn continuous microphone on")
        pttButton?.isHidden = onPushToTalk == nil
        pttButton?.isEnabled = pending == nil
        pttButton?.contentTintColor = (pillState == .listening && voiceMode == .pushToTalk) ? .systemBlue : nil
    }

    @objc private func toggleMic() {
        guard controls.canToggleMic else { return }
        if bar?.isKeyWindow == true { releaseKeyboard() }
        onMic?()
    }

    @objc private func pttClicked() {
        if bar?.isKeyWindow == true { releaseKeyboard() }
        onPushToTalk?()
    }

    @objc private func resumeClicked() {
        onResume?()
    }

    @objc private func toggleSettingsPopover() {
        if let popover = settingsPopover, popover.isShown {
            popover.performClose(nil)
            return
        }
        guard let anchorButton = settingsButton else { return }
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentSize = NSSize(width: 340, height: 390)
        popover.contentViewController = NSHostingController(rootView: CopilotPillSettingsView(settings: settings))
        popover.show(relativeTo: anchorButton.bounds, of: anchorButton, preferredEdge: .maxY)
        settingsPopover = popover
    }

    @objc private func endSharing() {
        let done = stop
        close()
        done?()
    }

    func controlTextDidBeginEditing(_ notification: Notification) {
        draftApp = NSWorkspace.shared.frontmostApplication
        onTypingBegan?()
        guard let editor = field?.currentEditor() as? NSTextView else { return }
        editor.isAutomaticTextReplacementEnabled = false
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
    }

    func controlTextDidChange(_ notification: Notification) { refreshControls() }

    // Only the panel's field editor receives these commands.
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
        guard let field,
              (field.currentEditor() as? NSTextView)?.hasMarkedText() != true else { return }
        let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        guard text.utf8.count <= 16_384 else { updateBar(status: "Please shorten the command.", ready: true); return }
        releaseKeyboard(command: text)
    }

    private func releaseKeyboard(command: String? = nil) {
        guard let bar, pending == nil else { return }
        let target = draftApp
        bar.makeFirstResponder(nil)
        bar.orderOut(nil)
        pending = Task { @MainActor [weak self, weak bar] in
            await Task.yield()
            guard !Task.isCancelled, let self, let bar, self.bar === bar else { return }
            self.pending = nil
            if !self.barMinimized { bar.orderFrontRegardless() }
            guard let command else { self.refreshControls(); return }
            if !self.allowAnyFrontApp && self.ready {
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

    // MARK: - Transparent Full-Screen Vector Annotation & Text Card Layer

    private func ensureAnnotationCanvas(display: CGDirectDisplayID) -> (panel: NSPanel, canvas: DesktopAnnotationCanvas, screen: NSScreen)? {
        guard let screen = screen(display) else { return nil }
        if let panel = annotation, let canvas = annotationCanvas, panel.frame == screen.frame {
            canvas.visible = panel.convertFromScreen(screen.visibleFrame)
            return (panel, canvas, screen)
        }
        annotation?.orderOut(nil)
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
        let canvas = DesktopAnnotationCanvas(frame: CGRect(origin: .zero, size: screen.frame.size))
        canvas.visible = panel.convertFromScreen(screen.visibleFrame)
        canvas.setAccessibilityElement(false)
        panel.contentView = canvas
        annotation = panel
        annotationCanvas = canvas
        panel.orderFrontRegardless()
        return (panel, canvas, screen)
    }

    private func scheduleAnnotationExpiry(display: CGDirectDisplayID, seconds: Double,
                                          invalidateOnAppSwitch: Bool,
                                          shouldInvalidate: (() -> Bool)? = nil) {
        expiry?.cancel()
        let initialFrame = screen(display)?.frame
        let app = NSWorkspace.shared.frontmostApplication
        let ticks = max(1, Int((seconds * 5).rounded()))
        expiry = Task { [weak self] in
            for _ in 0..<ticks {
                do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
                guard let self else { return }
                if invalidateOnAppSwitch && (app?.isActive != true || app?.isTerminated == true) { break }
                if let initialFrame, self.screen(display)?.frame != initialFrame { break }
                if shouldInvalidate?() == true { break }
            }
            self?.clearOverlay()
        }
    }

    func drawCircle(display: CGDirectDisplayID, center: CGPoint, radius: CGFloat = 36,
                    colorHex: String? = nil, label: String = "", append: Bool = true) throws {
        guard let (panel, canvas, scr) = ensureAnnotationCanvas(display: display),
              let screenPt = DesktopOverlayLayout.anchor(center, in: scr.frame) else {
            throw NSError(domain: "Anees.DesktopOverlay", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "That circle is outside the shared main display."])
        }
        avoid(display: display, point: center)
        if !append { graphics.removeAll() }
        let localPt = panel.convertPoint(fromScreen: screenPt)
        let color = OverlayStyleSettings.sanitizeHex(colorHex) ?? settings.overlayStyle.accentHex
        graphics.append(.circle(center: localPt, radius: max(14, min(240, radius)),
                                colorHex: color, label: String(label.prefix(80))))
        canvas.graphics = graphics
        canvas.needsDisplay = true
        scheduleAnnotationExpiry(display: display, seconds: 10, invalidateOnAppSwitch: false)
    }

    func drawBox(display: CGDirectDisplayID, normalizedRect: CGRect,
                 colorHex: String? = nil, label: String = "", append: Bool = true) throws {
        guard let (panel, canvas, scr) = ensureAnnotationCanvas(display: display),
              let screenRect = DesktopOverlayLayout.rect(normalizedRect, in: scr.frame) else {
            throw NSError(domain: "Anees.DesktopOverlay", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "That box is outside the shared main display."])
        }
        avoid(display: display, point: CGPoint(x: normalizedRect.midX, y: normalizedRect.midY))
        if !append { graphics.removeAll() }
        let localRect = panel.convertFromScreen(screenRect)
        let color = OverlayStyleSettings.sanitizeHex(colorHex) ?? settings.overlayStyle.accentHex
        graphics.append(.box(rect: localRect, colorHex: color, label: String(label.prefix(80))))
        canvas.graphics = graphics
        canvas.needsDisplay = true
        scheduleAnnotationExpiry(display: display, seconds: 10, invalidateOnAppSwitch: false)
    }

    func drawArrow(display: CGDirectDisplayID, from: CGPoint, to: CGPoint,
                   colorHex: String? = nil, label: String = "", append: Bool = true) throws {
        guard let (panel, canvas, scr) = ensureAnnotationCanvas(display: display),
              let startScreen = DesktopOverlayLayout.anchor(from, in: scr.frame),
              let endScreen = DesktopOverlayLayout.anchor(to, in: scr.frame) else {
            throw NSError(domain: "Anees.DesktopOverlay", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "That arrow is outside the shared main display."])
        }
        avoid(display: display, point: to)
        if !append { graphics.removeAll() }
        let startLocal = panel.convertPoint(fromScreen: startScreen)
        let endLocal = panel.convertPoint(fromScreen: endScreen)
        let color = OverlayStyleSettings.sanitizeHex(colorHex) ?? settings.overlayStyle.accentHex
        graphics.append(.arrow(from: startLocal, to: endLocal, colorHex: color, label: String(label.prefix(80))))
        canvas.graphics = graphics
        canvas.needsDisplay = true
        scheduleAnnotationExpiry(display: display, seconds: 10, invalidateOnAppSwitch: false)
    }

    func drawSpotlight(display: CGDirectDisplayID, normalizedRect: CGRect, label: String = "") throws {
        guard let (panel, canvas, scr) = ensureAnnotationCanvas(display: display),
              let screenRect = DesktopOverlayLayout.rect(normalizedRect, in: scr.frame) else {
            throw NSError(domain: "Anees.DesktopOverlay", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "That spotlight region is outside the shared main display."])
        }
        avoid(display: display, point: CGPoint(x: normalizedRect.midX, y: normalizedRect.midY))
        // Replace previous spotlight so dim layers never stack.
        graphics.removeAll { if case .spotlight = $0 { return true }; return false }
        let localRect = panel.convertFromScreen(screenRect)
        graphics.insert(.spotlight(rect: localRect, label: String(label.prefix(100))), at: 0)
        canvas.graphics = graphics
        canvas.needsDisplay = true
        scheduleAnnotationExpiry(display: display, seconds: 10, invalidateOnAppSwitch: false)
    }

    /// Renders a concise On-Screen Text Card directly on the overlay using
    /// customizable background & text colors for faster iteration than voice playback.
    func showTextCard(display: CGDirectDisplayID, text: String, at normalizedPoint: CGPoint = CGPoint(x: 0.5, y: 0.14),
                      backgroundHex: String? = nil, textHex: String? = nil, durationSeconds: Double = 10) {
        let span = VoiceTelemetry.shared.begin("overlay.render")
        let trimmed = shown(text).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let (panel, canvas, scr) = ensureAnnotationCanvas(display: display),
              let screenPt = DesktopOverlayLayout.anchor(normalizedPoint, in: scr.frame) else { return }
        let localPt = panel.convertPoint(fromScreen: screenPt)
        let bg = OverlayStyleSettings.sanitizeHex(backgroundHex) ?? settings.overlayStyle.cardBackgroundHex
        let fg = OverlayStyleSettings.sanitizeHex(textHex) ?? settings.overlayStyle.cardTextHex
        let opacity = CGFloat(max(0.45, min(1.0, settings.overlayStyle.cardOpacity)))
        // Keep only the latest text card to avoid visual clutter.
        graphics.removeAll { if case .textCard = $0 { return true }; return false }
        graphics.append(.textCard(text: String(trimmed.prefix(360)), anchor: localPt,
                                  backgroundHex: bg, textHex: fg, opacity: opacity))
        canvas.graphics = graphics
        canvas.needsDisplay = true
        scheduleAnnotationExpiry(display: display, seconds: durationSeconds, invalidateOnAppSwitch: false)
        VoiceTelemetry.shared.end(span, meta: ["kind": "text_card", "chars": "\(trimmed.count)"])
    }

    /// Shows an answer, with its flowchart or drawing, in the top right corner until it has been read
    /// or the next request starts. Clicks pass through it.
    func showAnswerCard(display: CGDirectDisplayID, card: AnswerCard, durationSeconds: Double) {
        guard let (_, canvas, _) = ensureAnnotationCanvas(display: display) else { return }
        let style = settings.overlayStyle
        graphics = [.answerCard(card, backgroundHex: style.cardBackgroundHex, textHex: style.cardTextHex,
                                accentHex: style.accentHex, opacity: CGFloat(max(0.85, min(1.0, style.cardOpacity))))]
        canvas.graphics = graphics
        canvas.needsDisplay = true
        scheduleAnnotationExpiry(display: display, seconds: durationSeconds, invalidateOnAppSwitch: false)
        let kind: String
        switch card.visual {
        case .flow: kind = "answer_flowchart"
        case .drawing: kind = "answer_drawing"
        case nil: kind = "answer_text"
        }
        VoiceTelemetry.shared.record(stage: "overlay.render", meta: ["kind": kind, "chars": "\(card.text.count)"])
    }

    func highlight(display: CGDirectDisplayID, point: CGPoint, bounds: CGRect? = nil,
                   style: AnnotationStyle = .highlight, label: String,
                   shouldInvalidate: (() -> Bool)? = nil) throws {
        clearOverlay()
        guard let (panel, canvas, scr) = ensureAnnotationCanvas(display: display),
              let anchor = DesktopOverlayLayout.anchor(point, in: scr.frame) else {
            throw NSError(domain: "Anees.DesktopOverlay", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "That point is outside the shared main display."])
        }
        avoid(display: display, point: point)
        let localAnchor = panel.convertPoint(fromScreen: anchor)
        let localTarget = bounds.flatMap { DesktopOverlayLayout.rect($0, in: scr.frame) }.map { panel.convertFromScreen($0) }
        let accent = settings.overlayStyle.accentHex
        let safeLabel = String(shown(label).prefix(80))

        switch style {
        case .highlight:
            let box = localTarget?.insetBy(dx: -8, dy: -6) ?? CGRect(x: localAnchor.x - 32, y: localAnchor.y - 22, width: 64, height: 44)
            graphics = [.box(rect: box, colorHex: accent, label: safeLabel)]
        case .circle:
            let radius = localTarget.map { max($0.width, $0.height) * 0.55 + 10 } ?? 28
            let center = localTarget.map { CGPoint(x: $0.midX, y: $0.midY) } ?? localAnchor
            graphics = [.circle(center: center, radius: radius, colorHex: "#FF9F0A", label: safeLabel)]
        case .arrow:
            let visible = panel.convertFromScreen(scr.visibleFrame)
            let dx: CGFloat = localAnchor.x - 90 >= visible.minX + 12 ? -68 : 68
            let dy: CGFloat = localAnchor.y + 84 <= visible.maxY - 12 ? 58 : -58
            let tail = CGPoint(x: localAnchor.x + dx, y: localAnchor.y + dy)
            graphics = [.arrow(from: tail, to: localAnchor, colorHex: accent, label: safeLabel)]
        }

        canvas.graphics = graphics
        canvas.needsDisplay = true
        scheduleAnnotationExpiry(display: display, seconds: 7, invalidateOnAppSwitch: true,
                                 shouldInvalidate: shouldInvalidate)
    }

    func showDragPath(display: CGDirectDisplayID, from: CGPoint, to: CGPoint, label: String) {
        try? drawArrow(display: display, from: from, to: to, colorHex: "#22D3EE", label: shown(label), append: false)
        scheduleAnnotationExpiry(display: display, seconds: 4, invalidateOnAppSwitch: false)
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
        view.label = String(shown(label ?? "").prefix(36))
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

    func clearOverlay() {
        expiry?.cancel()
        expiry = nil
        graphics.removeAll()
        annotationCanvas?.graphics = []
        annotation?.orderOut(nil)
        annotation = nil
        annotationCanvas = nil
    }

    func clearHighlight() {
        clearOverlay()
    }

    func close() {
        pending?.cancel()
        pending = nil
        settingsPopover?.performClose(nil)
        settingsPopover = nil
        clearOverlay()
        clearLiveCursor()
        draftApp = nil
        submit = nil
        stop = nil
        onMic = nil
        onPushToTalk = nil
        onResume = nil
        onTypingBegan = nil
        micEnabled = false
        barMinimized = false
        field?.delegate = nil
        field?.abortEditing()
        field?.stringValue = ""
        bar?.orderOut(nil)
        bar = nil
    }

    isolated deinit { close() }
}

// MARK: - Full-Screen Transparent Vector Canvas

private final class DesktopAnnotationCanvas: NSView {
    var graphics: [OverlayGraphic] = []
    var visible = CGRect.zero

    override func draw(_ dirtyRect: NSRect) {
        for graphic in graphics {
            switch graphic {
            case .spotlight(let rect, let label):
                drawSpotlight(rect: rect, label: label)
            case .box(let rect, let colorHex, let label):
                drawBox(rect: rect, color: NSColor.fromHex(colorHex), label: label)
            case .circle(let center, let radius, let colorHex, let label):
                drawCircle(center: center, radius: radius, color: NSColor.fromHex(colorHex), label: label)
            case .arrow(let from, let to, let colorHex, let label):
                drawArrow(from: from, to: to, color: NSColor.fromHex(colorHex), label: label)
            case .textCard(let text, let anchor, let bgHex, let fgHex, let opacity):
                drawTextCard(text: text, anchor: anchor, bg: NSColor.fromHex(bgHex, alpha: opacity),
                             fg: NSColor.fromHex(fgHex))
            case .answerCard(let card, let bgHex, let fgHex, let accentHex, let opacity):
                card.draw(in: visible, background: NSColor.fromHex(bgHex, alpha: opacity),
                          foreground: NSColor.fromHex(fgHex), accent: NSColor.fromHex(accentHex))
            }
        }
    }

    private func drawSpotlight(rect: CGRect, label: String) {
        let cutout = rect.insetBy(dx: -8, dy: -8)
        let scrim = NSBezierPath(rect: bounds)
        scrim.append(NSBezierPath(roundedRect: cutout, xRadius: 14, yRadius: 14))
        scrim.windingRule = .evenOdd
        NSColor.black.withAlphaComponent(0.52).setFill()
        scrim.fill()

        let ring = NSBezierPath(roundedRect: cutout, xRadius: 14, yRadius: 14)
        NSColor.white.withAlphaComponent(0.95).setStroke()
        ring.lineWidth = 3.5
        ring.stroke()

        if !label.isEmpty {
            drawLabelPill(label, anchor: CGPoint(x: cutout.midX, y: cutout.maxY + 10))
        }
    }

    private func drawBox(rect: CGRect, color: NSColor, label: String) {
        let clamped = rect.intersection(visible.insetBy(dx: 4, dy: 4))
        let focus = clamped.isEmpty ? rect : clamped
        let path = NSBezierPath(roundedRect: focus, xRadius: 10, yRadius: 10)
        color.withAlphaComponent(0.20).setFill()
        path.fill()
        NSColor.black.withAlphaComponent(0.75).setStroke()
        path.lineWidth = 7
        path.stroke()
        color.setStroke()
        path.lineWidth = 3.5
        path.stroke()
        if !label.isEmpty {
            let y = focus.maxY + 42 < visible.maxY ? focus.maxY + 10 : focus.minY - 42
            drawLabelPill(label, anchor: CGPoint(x: focus.midX, y: y))
        }
    }

    private func drawCircle(center: CGPoint, radius: CGFloat, color: NSColor, label: String) {
        let box = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
        let ring = NSBezierPath(ovalIn: box)
        color.withAlphaComponent(0.14).setFill()
        ring.fill()
        NSColor.black.withAlphaComponent(0.80).setStroke()
        ring.lineWidth = 7
        ring.stroke()
        color.setStroke()
        ring.lineWidth = 4
        ring.stroke()
        if !label.isEmpty {
            drawLabelPill(label, anchor: CGPoint(x: box.midX, y: box.maxY + 10))
        }
    }

    private func drawArrow(from: CGPoint, to: CGPoint, color: NSColor, label: String) {
        let angle = atan2(to.y - from.y, to.x - from.x)
        let headLength: CGFloat = 18
        let wing1 = CGPoint(x: to.x - headLength * cos(angle - .pi / 6),
                            y: to.y - headLength * sin(angle - .pi / 6))
        let wing2 = CGPoint(x: to.x - headLength * cos(angle + .pi / 6),
                            y: to.y - headLength * sin(angle + .pi / 6))
        let path = NSBezierPath()
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        path.move(to: from)
        path.line(to: to)
        path.move(to: wing1)
        path.line(to: to)
        path.line(to: wing2)
        NSColor.black.withAlphaComponent(0.82).setStroke()
        path.lineWidth = 9
        path.stroke()
        color.setStroke()
        path.lineWidth = 4.5
        path.stroke()

        let tipDot = NSBezierPath(ovalIn: CGRect(x: to.x - 5, y: to.y - 5, width: 10, height: 10))
        color.setFill()
        tipDot.fill()

        if !label.isEmpty {
            let mid = CGPoint(x: (from.x + to.x) / 2, y: max(from.y, to.y) + 12)
            drawLabelPill(label, anchor: mid)
        }
    }

    private func drawLabelPill(_ label: String, anchor: CGPoint) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        paragraph.alignment = .center
        let text = NSAttributedString(string: label, attributes: [
            .font: NSFont.systemFont(ofSize: 13.5, weight: .semibold),
            .foregroundColor: NSColor.white,
            .paragraphStyle: paragraph
        ])
        let width = min(320, max(60, visible.width - 16), ceil(text.size().width) + 24)
        let x = min(max(visible.minX + 8, anchor.x - width / 2), visible.maxX - width - 8)
        let y = min(max(visible.minY + 8, anchor.y), visible.maxY - 40)
        let box = CGRect(x: x, y: y, width: width, height: 32)
        NSColor.black.withAlphaComponent(0.90).setFill()
        NSBezierPath(roundedRect: box, xRadius: 10, yRadius: 10).fill()
        text.draw(in: box.insetBy(dx: 10, dy: 7))
    }

    private func drawTextCard(text: String, anchor: CGPoint, bg: NSColor, fg: NSColor) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        paragraph.lineSpacing = 3
        let attributed = NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: 14, weight: .medium),
            .foregroundColor: fg,
            .paragraphStyle: paragraph
        ])
        let maxCardWidth = min(460, visible.width - 36)
        let measured = attributed.boundingRect(
            with: CGSize(width: maxCardWidth - 32, height: 260),
            options: [.usesLineFragmentOrigin, .usesFontLeading]
        )
        let width = min(maxCardWidth, max(180, ceil(measured.width) + 32))
        let height = min(280, max(44, ceil(measured.height) + 24))
        let x = min(max(visible.minX + 16, anchor.x - width / 2), visible.maxX - width - 16)
        let y = min(max(visible.minY + 120, anchor.y - height / 2), visible.maxY - height - 16)
        let cardRect = CGRect(x: x, y: y, width: width, height: height)

        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.38)
        shadow.shadowBlurRadius = 16
        shadow.shadowOffset = NSSize(width: 0, height: -4)
        shadow.set()
        let cardPath = NSBezierPath(roundedRect: cardRect, xRadius: 14, yRadius: 14)
        bg.setFill()
        cardPath.fill()
        NSGraphicsContext.restoreGraphicsState()

        fg.withAlphaComponent(0.22).setStroke()
        cardPath.lineWidth = 1.2
        cardPath.stroke()

        attributed.draw(in: cardRect.insetBy(dx: 16, dy: 12))
    }
}

// MARK: - Live Cursor Halo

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

// MARK: - Floating Pill Settings Popover

@MainActor
struct CopilotPillSettingsView: View {
    @State private var voices = SpeechVoice.installed()
    @State private var preview = SpeechOutput()
    private var hasSupertonic: Bool { voices.contains(where: \.isSupertonic) }

    private func voicePicker(_ title: String, _ language: String, sample: String) -> some View {
        HStack {
            Picker(title, selection: Binding(
                get: { settings.speechVoices[language] ?? "" },
                set: { settings.speechVoices[language] = $0.isEmpty ? nil : $0 }
            )) {
                Text("Automatic").tag("")
                ForEach(SpeechVoice.choices(language, from: voices)) { Text($0.label).tag($0.id) }
            }
            .font(.caption)
            Button("Play") {
                preview.stop()
                _ = preview.speak(sample, language: language, voice: SpeechVoice.pick(
                    language, preferred: settings.preferredVoice(language), from: voices, region: AVSpeechSynthesisVoice.currentLanguageCode()))
            }
            .controlSize(.mini)
            .accessibilityLabel("Play \(title) voice")
        }
    }

    @ObservedObject var settings: CopilotSettings
    @State private var permissions = CopilotPermissionState.current()
    @State private var showTelemetry = false

    private let bgSwatches: [(name: String, hex: String)] = [
        ("Dark", "#141824"), ("Navy", "#0F1E3D"), ("Green", "#14532D"),
        ("Purple", "#4C1D95"), ("Light", "#F6F7FB")
    ]
    private let textSwatches: [(name: String, hex: String)] = [
        ("White", "#FFFFFF"), ("Gold", "#FACC15"), ("Cyan", "#67E8F9"), ("Black", "#11131A")
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Co-Pilot Settings").font(.headline)

                VStack(alignment: .leading, spacing: 4) {
                    Text("Action speed").font(.caption.bold()).foregroundStyle(.secondary)
                    Picker("Action speed", selection: $settings.actionSpeed) {
                        ForEach(CopilotActionSpeed.allCases) { speed in
                            Text(speed.label).tag(speed)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    Text(settings.actionSpeed.summary).font(.caption2).foregroundStyle(.secondary)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("Global hotkey").font(.caption.bold()).foregroundStyle(.secondary)
                    Picker("Global hotkey", selection: $settings.hotkey) {
                        ForEach(CopilotHotkey.presets, id: \.display) { key in
                            Text(key.display).tag(key)
                        }
                    }
                    .labelsHidden()
                    Text("Also double-tap Esc within 500ms for instant emergency stop.")
                        .font(.caption2).foregroundStyle(.secondary)
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("Speaking voice").font(.caption.bold()).foregroundStyle(.secondary)
                    voicePicker("English", "en", sample: "Hi, I’m Anees. This is how I sound when I explain something.")
                    voicePicker("Arabic", "ar", sample: "أهلا، أنا أنيس. ده صوتي وأنا بشرح لك حاجة.")
                    Text(hasSupertonic
                         ? "Supertonic runs on this Mac’s processor and speaks 31 languages. Other languages use a Mac voice."
                         : "Replies use a Mac voice, which can sound robotic. For natural speech in 31 languages, run ./download-voice.sh in the Anees project folder, then click Refresh.")
                        .font(.caption2).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if !hasSupertonic {
                        Button("Refresh") { voices = SpeechVoice.installed() }.controlSize(.mini)
                    }
                }
                .onAppear { voices = SpeechVoice.installed() }

                VStack(alignment: .leading, spacing: 6) {
                    Toggle("Show on-screen response cards", isOn: $settings.showOnScreenCards)
                        .font(.caption)
                    Toggle("Pre-action safety interceptor", isOn: $settings.safetyInterceptorEnabled)
                        .font(.caption)
                    Text("Card background").font(.caption2).foregroundStyle(.secondary)
                    HStack(spacing: 6) {
                        ForEach(bgSwatches, id: \.hex) { swatch in
                            Button(swatch.name) {
                                settings.overlayStyle.cardBackgroundHex = swatch.hex
                                if swatch.hex == "#F6F7FB" {
                                    settings.overlayStyle.cardTextHex = "#11131A"
                                } else if settings.overlayStyle.cardTextHex == "#11131A" {
                                    settings.overlayStyle.cardTextHex = "#FFFFFF"
                                }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        }
                    }
                    Text("Card text").font(.caption2).foregroundStyle(.secondary)
                    HStack(spacing: 6) {
                        ForEach(textSwatches, id: \.hex) { swatch in
                            Button(swatch.name) {
                                settings.overlayStyle.cardTextHex = swatch.hex
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("Custom instructions (persistent)").font(.caption.bold()).foregroundStyle(.secondary)
                    TextEditor(text: $settings.customInstructions)
                        .font(.caption)
                        .frame(height: 64)
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.secondary.opacity(0.3)))
                    Text("e.g. “Default browser Safari. Keep replies concise.”")
                        .font(.caption2).foregroundStyle(.secondary)
                }

                Divider()
                HStack {
                    Text("Permissions").font(.caption.bold()).foregroundStyle(.secondary)
                    Spacer()
                    Button("Refresh") { permissions = CopilotPermissionState.current() }
                        .controlSize(.mini)
                }
                CopilotPermissionChecklistView(state: permissions, onRefresh: {
                    permissions = CopilotPermissionState.current()
                })
                Divider()
                HStack {
                    Button {
                        showTelemetry.toggle()
                    } label: {
                        Label("Pipeline Timing & Debug Log", systemImage: "gauge.with.dots.needle.67percent")
                    }
                    .controlSize(.small)
                    .popover(isPresented: $showTelemetry) {
                        VoiceTelemetryInspectorView(telemetry: .shared)
                    }
                    Spacer()
                }
            }
            .padding(14)
        }
        .frame(width: 340)
    }
}

@MainActor
struct CopilotPermissionChecklistView: View {
    let state: CopilotPermissionState
    let onRefresh: () -> Void

    private func badge(for status: CopilotPermissionState.Status) -> (String, Color) {
        switch status {
        case .granted: return ("Granted", .green)
        case .missing: return ("Required", .orange)
        case .restartRequired: return ("Restart App", .yellow)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            permissionRow(title: "Screen Recording", status: state.screenRecording,
                          url: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                _ = CGRequestScreenCaptureAccess()
            }
            permissionRow(title: "Accessibility / Input", status: state.accessibility,
                          url: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
                _ = AXIsProcessTrustedWithOptions(opts)
                _ = CGRequestPostEventAccess()
            }
            permissionRow(title: "Microphone", status: state.microphone,
                          url: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
                Task { _ = await AVCaptureDevice.requestAccess(for: .audio); onRefresh() }
            }
        }
    }

    private func permissionRow(title: String, status: CopilotPermissionState.Status,
                               url: String, request: @escaping () -> Void) -> some View {
        let info = badge(for: status)
        return HStack(spacing: 6) {
            Circle().fill(info.1).frame(width: 7, height: 7)
            Text(title).font(.caption)
            Spacer()
            Text(info.0).font(.caption2.bold()).foregroundStyle(info.1)
            if status != .granted {
                Button("Grant") {
                    request()
                    if let target = URL(string: url) { NSWorkspace.shared.open(target) }
                }
                .controlSize(.mini)
            }
        }
    }
}
#endif
