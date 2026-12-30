import Foundation
import SwiftUI
#if os(macOS)
import AppKit
import AVFoundation
import ApplicationServices
import Carbon.HIToolbox
#endif

// MARK: - Action Speed Profiles

public enum CopilotActionSpeed: String, CaseIterable, Identifiable, Codable, Sendable {
    case deliberate
    case balanced
    case fast

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .deliberate: return "Deliberate"
        case .balanced: return "Balanced"
        case .fast: return "Fast"
        }
    }

    public var summary: String {
        switch self {
        case .deliberate: return "Slower pointer motion and visible pauses for sensitive tasks"
        case .balanced: return "Default fluid pointer and typing speed"
        case .fast: return "Near-instant cursor jumps and rapid input execution"
        }
    }

    /// Cursor interpolation step bounds and per-step sleep duration.
    var minMoveSteps: Int {
        switch self {
        case .deliberate: return 24
        case .balanced: return 14
        case .fast: return 2
        }
    }

    var maxMoveSteps: Int {
        switch self {
        case .deliberate: return 46
        case .balanced: return 28
        case .fast: return 5
        }
    }

    var movePixelsPerStep: CGFloat {
        switch self {
        case .deliberate: return 12
        case .balanced: return 20
        case .fast: return 140
        }
    }

    var moveStepDelayMs: Int {
        switch self {
        case .deliberate: return 17
        case .balanced: return 10
        case .fast: return 3
        }
    }

    var clickSettleMs: Int {
        switch self {
        case .deliberate: return 140
        case .balanced: return 40
        case .fast: return 12
        }
    }

    var clickHoldMs: Int {
        switch self {
        case .deliberate: return 80
        case .balanced: return 40
        case .fast: return 15
        }
    }

    var dragStepDelayMs: Int {
        switch self {
        case .deliberate: return 22
        case .balanced: return 14
        case .fast: return 6
        }
    }

    var keyDelayMs: Int {
        switch self {
        case .deliberate: return 34
        case .balanced: return 15
        case .fast: return 4
        }
    }

    var interStepPauseMs: Int {
        switch self {
        case .deliberate: return 450
        case .balanced: return 180
        case .fast: return 45
        }
    }
}

// MARK: - Voice Input Mode

public enum CopilotVoiceMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case continuous
    case pushToTalk

    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .continuous: return "Continuous"
        case .pushToTalk: return "Push-to-Talk"
        }
    }
}

// MARK: - Global Hotkey Configuration

public struct CopilotHotkey: Hashable, Codable, Sendable {
    public let keyCode: UInt32
    public let modifiers: UInt32 // Carbon modifier flags (controlKey, optionKey, shiftKey, cmdKey)
    public let display: String

    #if os(macOS)
    public static let controlSpace = CopilotHotkey(
        keyCode: UInt32(kVK_Space),
        modifiers: UInt32(controlKey),
        display: "⌃ Space"
    )
    public static let optionSpace = CopilotHotkey(
        keyCode: UInt32(kVK_Space),
        modifiers: UInt32(optionKey),
        display: "⌥ Space"
    )
    public static let controlShiftSpace = CopilotHotkey(
        keyCode: UInt32(kVK_Space),
        modifiers: UInt32(controlKey | shiftKey),
        display: "⌃⇧ Space"
    )
    public static let commandShiftSpace = CopilotHotkey(
        keyCode: UInt32(kVK_Space),
        modifiers: UInt32(cmdKey | shiftKey),
        display: "⌘⇧ Space"
    )
    public static let presets: [CopilotHotkey] = [
        .controlSpace, .optionSpace, .controlShiftSpace, .commandShiftSpace
    ]
    #else
    public static let controlSpace = CopilotHotkey(keyCode: 49, modifiers: 4096, display: "⌃ Space")
    public static let presets: [CopilotHotkey] = [.controlSpace]
    #endif
}

// MARK: - Overlay Visual Styling

public struct OverlayStyleSettings: Equatable, Codable, Sendable {
    public var cardBackgroundHex: String
    public var cardTextHex: String
    public var accentHex: String
    public var cardOpacity: Double

    public static let `default` = OverlayStyleSettings(
        cardBackgroundHex: "#141824",
        cardTextHex: "#FFFFFF",
        accentHex: "#FFD60A",
        cardOpacity: 0.92
    )

    public static let namedColors: [String: String] = [
        "black": "#11131A",
        "charcoal": "#1C1F2A",
        "dark": "#141824",
        "slate": "#273043",
        "white": "#FFFFFF",
        "light": "#F6F7FB",
        "cream": "#FFF8E7",
        "blue": "#1D4ED8",
        "dark blue": "#102A5C",
        "navy": "#0F1E3D",
        "cyan": "#0891B2",
        "teal": "#0F766E",
        "green": "#15803D",
        "dark green": "#14532D",
        "emerald": "#047857",
        "yellow": "#FACC15",
        "gold": "#EAB308",
        "orange": "#EA580C",
        "red": "#DC2626",
        "crimson": "#991B1B",
        "purple": "#7E22CE",
        "indigo": "#4338CA",
        "pink": "#DB2777",
        "gray": "#4B5563",
        "grey": "#4B5563"
    ]

    public static func sanitizeHex(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.range(of: #"^#[0-9A-Fa-f]{6}$"#, options: .regularExpression) != nil {
            return trimmed.uppercased()
        }
        return namedColors[trimmed.lowercased()]
    }

    /// Parses natural voice/text commands that adjust overlay card or highlight styling.
    /// Examples:
    /// - "Change overlay card to dark blue"
    /// - "Set overlay background to green with white text"
    /// - "Use light text card"
    /// - "Change highlight color to cyan"
    public static func parseVoiceStyleCommand(_ raw: String, current: OverlayStyleSettings) -> OverlayStyleSettings? {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard lower.count <= 160 else { return nil }
        let mentionsOverlay = lower.contains("overlay") || lower.contains("text card") ||
            lower.contains("card color") || lower.contains("card background") ||
            lower.contains("highlight color") || lower.contains("annotation color")
        guard mentionsOverlay else { return nil }
        let hasVerb = lower.contains("change") || lower.contains("set") || lower.contains("make") ||
            lower.contains("switch") || lower.contains("use") || lower.contains("reset")
        guard hasVerb else { return nil }

        if lower.contains("reset") || lower.contains("default") {
            return .default
        }

        var updated = current
        var changed = false

        // Match explicit hex codes or longest named color first.
        let sortedNames = namedColors.keys.sorted { $0.count > $1.count }
        func findColor(in fragment: String) -> String? {
            if let hexRange = fragment.range(of: #"#[0-9a-f]{6}"#, options: .regularExpression) {
                return String(fragment[hexRange]).uppercased()
            }
            for name in sortedNames {
                if fragment.range(of: #"\b\#(NSRegularExpression.escapedPattern(for: name))\b"#, options: .regularExpression) != nil {
                    return namedColors[name]
                }
            }
            return nil
        }

        if let textRange = lower.range(of: #"(?:with|and)\s+([a-z0-9#]+(?:\s+[a-z0-9#]+)?)\s+text\b"#, options: .regularExpression) {
            let segment = String(lower[textRange])
            if let hex = findColor(in: segment) {
                updated.cardTextHex = hex
                changed = true
            }
        } else if let textAfter = lower.range(of: #"text(?:\s+color)?\s+(?:to\s+)?([a-z0-9#]+(?:\s+[a-z0-9#]+)?)"#, options: .regularExpression) {
            let segment = String(lower[textAfter])
            if let hex = findColor(in: segment) {
                updated.cardTextHex = hex
                changed = true
            }
        }

        if lower.contains("highlight color") || lower.contains("annotation color") || lower.contains("accent") {
            if let hex = findColor(in: lower) {
                updated.accentHex = hex
                changed = true
            }
        } else {
            // Strip any matched text-color phrase so background picks up the primary color.
            let stripped = lower
                .replacingOccurrences(of: #"(?:with|and)\s+[a-z0-9#]+(?:\s+[a-z0-9#]+)?\s+text\b"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: #"text(?:\s+color)?\s+(?:to\s+)?[a-z0-9#]+(?:\s+[a-z0-9#]+)?"#, with: "", options: .regularExpression)
            if let hex = findColor(in: stripped) {
                updated.cardBackgroundHex = hex
                if hex == "#FFFFFF" || hex == "#F6F7FB" || hex == "#FFF8E7" || hex == "#FACC15" {
                    if !lower.contains("text") { updated.cardTextHex = "#11131A" }
                } else if !lower.contains("text") {
                    updated.cardTextHex = "#FFFFFF"
                }
                changed = true
            }
        }

        return changed ? updated : nil
    }
}

#if os(macOS)
extension NSColor {
    static func fromHex(_ hex: String, alpha: CGFloat = 1.0) -> NSColor {
        let cleaned = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard cleaned.count == 6, let rgb = UInt32(cleaned, radix: 16) else {
            return NSColor(calibratedWhite: 0.1, alpha: alpha)
        }
        let r = CGFloat((rgb >> 16) & 0xFF) / 255.0
        let g = CGFloat((rgb >> 8) & 0xFF) / 255.0
        let b = CGFloat(rgb & 0xFF) / 255.0
        return NSColor(srgbRed: r, green: g, blue: b, alpha: alpha)
    }
}
#endif

// MARK: - Persistent Cross-Session Settings

@MainActor
public final class CopilotSettings: ObservableObject {
    public static let shared = CopilotSettings()

    private enum Keys {
        static let actionSpeed = "anees.copilot.actionSpeed"
        static let customInstructions = "anees.copilot.customInstructions"
        static let hotkey = "anees.copilot.hotkey"
        static let overlayStyle = "anees.copilot.overlayStyle"
        static let voiceMode = "anees.copilot.voiceMode"
        static let safetyInterceptor = "anees.copilot.safetyInterceptor"
        static let showOnScreenCards = "anees.copilot.showOnScreenCards"
        static let speechVoices = "anees.copilot.speechVoices"
    }

    private let defaults: UserDefaults

    @Published public var actionSpeed: CopilotActionSpeed {
        didSet { defaults.set(actionSpeed.rawValue, forKey: Keys.actionSpeed) }
    }
    @Published public var customInstructions: String {
        didSet { defaults.set(customInstructions, forKey: Keys.customInstructions) }
    }
    @Published public var hotkey: CopilotHotkey {
        didSet {
            if let data = try? JSONEncoder().encode(hotkey) {
                defaults.set(data, forKey: Keys.hotkey)
            }
            onHotkeyChanged?(hotkey)
        }
    }
    @Published public var overlayStyle: OverlayStyleSettings {
        didSet {
            if let data = try? JSONEncoder().encode(overlayStyle) {
                defaults.set(data, forKey: Keys.overlayStyle)
            }
        }
    }
    @Published public var voiceMode: CopilotVoiceMode {
        didSet { defaults.set(voiceMode.rawValue, forKey: Keys.voiceMode) }
    }
    @Published public var safetyInterceptorEnabled: Bool {
        didSet { defaults.set(safetyInterceptorEnabled, forKey: Keys.safetyInterceptor) }
    }
    /// Chosen voice identifiers by language code. A missing entry means the best installed voice.
    @Published var speechVoices: [String: String] {
        didSet { defaults.set(speechVoices, forKey: Keys.speechVoices) }
    }
    func preferredVoice(_ language: String) -> String { speechVoices[String(language.prefix(2))] ?? "" }
    @Published public var showOnScreenCards: Bool {
        didSet { defaults.set(showOnScreenCards, forKey: Keys.showOnScreenCards) }
    }

    public var onHotkeyChanged: ((CopilotHotkey) -> Void)?

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let raw = defaults.string(forKey: Keys.actionSpeed),
           let parsed = CopilotActionSpeed(rawValue: raw) {
            self.actionSpeed = parsed
        } else {
            self.actionSpeed = .balanced
        }
        self.speechVoices = defaults.dictionary(forKey: Keys.speechVoices) as? [String: String] ?? [:]
        self.customInstructions = defaults.string(forKey: Keys.customInstructions) ?? ""
        if let data = defaults.data(forKey: Keys.hotkey),
           let parsed = try? JSONDecoder().decode(CopilotHotkey.self, from: data) {
            self.hotkey = parsed
        } else {
            self.hotkey = .controlSpace
        }
        if let data = defaults.data(forKey: Keys.overlayStyle),
           let parsed = try? JSONDecoder().decode(OverlayStyleSettings.self, from: data) {
            self.overlayStyle = parsed
        } else {
            self.overlayStyle = .default
        }
        if let raw = defaults.string(forKey: Keys.voiceMode),
           let parsed = CopilotVoiceMode(rawValue: raw) {
            self.voiceMode = parsed
        } else {
            self.voiceMode = .continuous
        }
        if defaults.object(forKey: Keys.safetyInterceptor) != nil {
            self.safetyInterceptorEnabled = defaults.bool(forKey: Keys.safetyInterceptor)
        } else {
            self.safetyInterceptorEnabled = true
        }
        if defaults.object(forKey: Keys.showOnScreenCards) != nil {
            self.showOnScreenCards = defaults.bool(forKey: Keys.showOnScreenCards)
        } else {
            self.showOnScreenCards = true
        }
    }

    /// Returns a browser explicitly requested in custom instructions, or `nil` when none is set.
    public var explicitPreferredBrowser: String? {
        let lower = customInstructions.lowercased()
        let candidates = ["safari", "arc", "firefox", "brave", "edge", "vivaldi", "chrome"]
        for name in candidates {
            if lower.range(of: #"\b(?:default|use|prefer|preferred|open\s+links?\s+in)\s+(?:browser\s+)?\#(name)\b"#,
                           options: .regularExpression) != nil ||
               lower.range(of: #"\b\#(name)\s+as\s+(?:my\s+)?default\b"#,
                           options: .regularExpression) != nil {
                return name
            }
        }
        return nil
    }

    /// Infers a preferred default browser from custom instructions if mentioned.
    public var preferredBrowser: String {
        explicitPreferredBrowser ?? "chrome"
    }

    /// Returns a bounded, sanitized custom instructions block ready for system/prompt injection.
    public var promptContextBlock: String {
        let trimmed = customInstructions.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        return String(trimmed.prefix(600))
    }
}

// MARK: - Double-Escape Kill Switch State Machine

/// Pure, clock-injectable detector for double-tapping Esc within 500 ms.
struct DoubleEscapeDetector {
    let windowSeconds: TimeInterval
    private var lastEscapeTime: TimeInterval?

    init(windowSeconds: TimeInterval = 0.5) {
        self.windowSeconds = windowSeconds
    }

    mutating func recordEscape(at timestamp: TimeInterval) -> Bool {
        guard let previous = lastEscapeTime else {
            lastEscapeTime = timestamp
            return false
        }
        let delta = timestamp - previous
        if delta >= 0 && delta <= windowSeconds {
            lastEscapeTime = nil // reset after firing so a 3rd tap doesn't immediately re-fire
            return true
        }
        lastEscapeTime = timestamp
        return false
    }

    mutating func reset() {
        lastEscapeTime = nil
    }
}

// MARK: - Pre-Action Safety Interceptor

#if os(macOS)
enum SafetyRiskCategory: String, Equatable {
    case sendingCommunication = "Sending email or message"
    case deletingData = "Deleting files or data"
    case financialPayment = "Payment or purchase"
    case systemModification = "Modifying system or security settings"
}

enum SafetyVerdict: Equatable {
    case allow
    case requireConfirmation(category: SafetyRiskCategory, reason: String)

    var requiresConfirmation: Bool {
        if case .requireConfirmation = self { return true }
        return false
    }
}

/// Lightweight, real-time safety check run immediately before every OS action
/// — including when Auto-run is enabled — so high-impact actions always pause
/// for an explicit user confirmation.
enum SafetyInterceptor {
    private static let messagingApps: Set<String> = [
        "mail", "microsoft outlook", "outlook", "messages", "slack", "discord",
        "microsoft teams", "teams", "whatsapp", "telegram", "signal", "spark"
    ]

    private static let sendKeywords = [
        "send", "send email", "send message", "reply all", "post", "publish",
        "submit", "tweet", "share publicly", "إرسال", "ارسل"
    ]

    private static let deleteKeywords = [
        "delete", "remove", "erase", "empty trash", "move to trash", "trash",
        "permanently delete", "destroy", "drop table", "wipe", "uninstall", "حذف", "مسح"
    ]

    private static let paymentKeywords = [
        "pay", "pay now", "purchase", "buy now", "checkout", "place order",
        "confirm payment", "complete purchase", "submit order", "transfer money",
        "wire transfer", "subscribe", "confirm order", "دفع", "شراء"
    ]

    private static let systemKeywords = [
        "system settings", "system preferences", "privacy & security", "keychain",
        "passwords", "erase all content", "reset settings", "revoke", "format disk",
        "sudo ", "rm -rf", "diskutil", "defaults write"
    ]

    private static func matchesWord(_ keyword: String, in text: String) -> Bool {
        let escaped = NSRegularExpression.escapedPattern(for: keyword)
        return text.range(of: #"(?:^|[^a-z0-9])\#(escaped)(?:$|[^a-z0-9])"#, options: .regularExpression) != nil
    }

    static func evaluate(step: AgentStep,
                         frontApp: String?,
                         nearbyLabels: [DesktopLabel]) -> SafetyVerdict {
        let appLower = (frontApp ?? "").lowercased()
        let thoughtLower = step.thought.lowercased()

        // Find OCR labels near click/move target (within 90 units on 0-1000 grid).
        var targetLabelText = ""
        if let pt = step.action.primaryPoint {
            let tx = Int((pt.x * 1000).rounded())
            let ty = Int((pt.y * 1000).rounded())
            let hits = nearbyLabels.filter { hypot(Double($0.x - tx), Double($0.y - ty)) <= 90 }
            targetLabelText = hits.map(\.text).joined(separator: " ").lowercased()
        }

        // Non-mutating, read-only, or strictly non-destructive actions never need safety interception.
        switch step.action {
        case .move, .wait, .annotate, .drawCircle, .drawBox, .drawArrow, .drawSpotlight,
             .showText, .clearOverlay, .setOverlayStyle, .askUser, .done, .scroll, .openFolder, .organizeFolder,
             .drawCanvasShapes, .selectTool, .systemQuery, .tileWindows, .officeQuery:
            return .allow
        case .windowAction(let op, _) where op != "close_window":
            return .allow
        case .systemControl(let category, let operation, let target, let value):
            switch MacSystemController.safetyClassification(category: category, operation: operation, target: target, value: value) {
            case .allow:
                return .allow
            case .requireConfirmation(let reason):
                return .requireConfirmation(category: .systemModification, reason: reason)
            case .blocked(let reason):
                return .requireConfirmation(category: .systemModification, reason: reason)
            }
        case .openSystemSetting(let pane, _, let query, let desiredState, _):
            let qLower = (query ?? "").lowercased()
            if qLower.contains("erase") || qLower.contains("reset") || qLower.contains("firewall") || qLower.contains("filevault") {
                return .requireConfirmation(category: .systemModification,
                                            reason: "Sensitive System Settings change (\(pane): \(query ?? "")).")
            }
            if MacSystemSettingsCatalog.isSecuritySensitivePane(pane),
               let st = desiredState?.lowercased(), !st.isEmpty, st != "open" {
                return .requireConfirmation(category: .systemModification,
                                            reason: "Modifying security or privacy pane “\(pane)” requires explicit confirmation.")
            }
            return .allow
        case .clearSpreadsheet:
            return .requireConfirmation(
                category: .deletingData,
                reason: "Clearing the active Excel sheet removes all cell contents, formatting, and tables."
            )
        case .officeAction(let app, let op, let target, let params):
            let kind = OfficeAppKind.parse(app) ?? OfficeAppKind.parse(frontApp) ?? .excel
            switch MacOfficeSafety.classify(app: kind, op: op, target: target, params: params) {
            case .allow:
                return .allow
            case .requireConfirmation(let reason):
                return .requireConfirmation(category: .deletingData, reason: reason)
            case .blocked(let reason):
                return .requireConfirmation(category: .systemModification, reason: reason)
            }
        default:
            break
        }

        // Check URLs for payment/checkout/delete endpoints.
        if case .openURL(let url, _) = step.action {
            let urlLower = url.absoluteString.lowercased()
            if urlLower.contains("checkout") || urlLower.contains("/pay") || urlLower.contains("payment") {
                return .requireConfirmation(category: .financialPayment,
                                            reason: "Opening a payment or checkout page (\(url.host ?? url.absoluteString)).")
            }
            return .allow
        }

        // Check hotkeys for destructive or send shortcuts.
        if case .hotkey(let mods, let key) = step.action {
            let modSet = Set(mods)
            if modSet.contains("command") && (key == "backspace" || key == "delete") {
                return .requireConfirmation(category: .deletingData,
                                            reason: "Shortcut Command+\(key.capitalized) can delete selected files or items.")
            }
            if modSet.contains("command") && (key == "return" || key == "enter") &&
               messagingApps.contains(where: { appLower.contains($0) }) {
                return .requireConfirmation(category: .sendingCommunication,
                                            reason: "Shortcut Command+Return sends a message in \(frontApp ?? "this app").")
            }
            if modSet.contains("command") && modSet.contains("shift") && key == "d" &&
               (appLower.contains("mail") || appLower.contains("outlook")) {
                return .requireConfirmation(category: .sendingCommunication,
                                            reason: "Shortcut Command+Shift+D sends an email in \(frontApp ?? "Mail").")
            }
        }

        // Check typing for shell destructive commands or submitting inside a messaging app.
        if case .type(let text, let submit) = step.action {
            let textLower = text.lowercased()
            for kw in systemKeywords where textLower.contains(kw) {
                return .requireConfirmation(category: .systemModification,
                                            reason: "Typing sensitive system command “\(text.prefix(40))”.")
            }
            if submit && messagingApps.contains(where: { appLower.contains($0) }) {
                return .requireConfirmation(category: .sendingCommunication,
                                            reason: "Typing and pressing Return in \(frontApp ?? "a messaging app") may send a message.")
            }
        }

        // Check click/key/app actions against target OCR labels and step intent.
        let combined = [targetLabelText, thoughtLower].filter { !$0.isEmpty }.joined(separator: " | ")

        for kw in paymentKeywords where matchesWord(kw, in: combined) {
            let label = targetLabelText.isEmpty ? step.action.title : "“\(targetLabelText.prefix(50))”"
            return .requireConfirmation(category: .financialPayment,
                                        reason: "High-impact payment/purchase action detected on \(label).")
        }
        for kw in deleteKeywords where matchesWord(kw, in: combined) {
            let label = targetLabelText.isEmpty ? step.action.title : "“\(targetLabelText.prefix(50))”"
            return .requireConfirmation(category: .deletingData,
                                        reason: "High-impact delete/removal action detected on \(label).")
        }
        for kw in systemKeywords where matchesWord(kw, in: combined) {
            let label = targetLabelText.isEmpty ? step.action.title : "“\(targetLabelText.prefix(50))”"
            return .requireConfirmation(category: .systemModification,
                                        reason: "High-impact system or security modification detected on \(label).")
        }
        for kw in sendKeywords where matchesWord(kw, in: combined) {
            let inMessaging = messagingApps.contains(where: { appLower.contains($0) })
            let explicitSend = kw == "send" || kw == "send email" || kw == "send message" || kw == "reply all" || kw == "publish"
            if inMessaging || explicitSend {
                let label = targetLabelText.isEmpty ? step.action.title : "“\(targetLabelText.prefix(50))”"
                return .requireConfirmation(category: .sendingCommunication,
                                            reason: "High-impact send/publish action detected on \(label).")
            }
        }

        return .allow
    }
}

// MARK: - Permission Onboarding Diagnostics

struct CopilotPermissionState: Equatable {
    enum Status: Equatable {
        case granted
        case missing
        case restartRequired
    }

    let screenRecording: Status
    let accessibility: Status
    let microphone: Status

    var allGranted: Bool {
        screenRecording == .granted && accessibility == .granted && microphone == .granted
    }

    var missingCount: Int {
        [screenRecording, accessibility, microphone].filter { $0 != .granted }.count
    }

    static func current() -> CopilotPermissionState {
        let screen: Status = CGPreflightScreenCaptureAccess() ? .granted : .missing
        let axTrusted = AXIsProcessTrusted()
        let postEvent = CGPreflightPostEventAccess()
        let ax: Status = (axTrusted && postEvent) ? .granted : (axTrusted ? .restartRequired : .missing)
        let mic: Status
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: mic = .granted
        default: mic = .missing
        }
        return CopilotPermissionState(screenRecording: screen, accessibility: ax, microphone: mic)
    }
}

// MARK: - Global Hotkey Registration (Carbon)

@MainActor
public final class GlobalHotkeyManager {
    public static let shared = GlobalHotkeyManager()
    private var hotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?
    private var callback: (() -> Void)?
    private static let signature: OSType = 0x414E5643 // 'ANVC'

    private init() {}

    public func register(_ hotkey: CopilotHotkey, handler: @escaping () -> Void) {
        unregister()
        callback = handler

        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        let installStatus = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, eventRef, userData -> OSStatus in
                guard let userData, let eventRef else { return noErr }
                var hotKeyID = EventHotKeyID()
                let err = GetEventParameter(
                    eventRef,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotKeyID
                )
                guard err == noErr, hotKeyID.signature == GlobalHotkeyManager.signature else {
                    return noErr
                }
                let manager = Unmanaged<GlobalHotkeyManager>.fromOpaque(userData).takeUnretainedValue()
                DispatchQueue.main.async { manager.fire() }
                return noErr
            },
            1,
            &eventType,
            selfPtr,
            &handlerRef
        )
        guard installStatus == noErr else { return }

        let hotKeyID = EventHotKeyID(signature: Self.signature, id: 1)
        RegisterEventHotKey(
            hotkey.keyCode,
            hotkey.modifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )
    }

    private func fire() {
        callback?()
    }

    public func unregister() {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
            self.hotKeyRef = nil
        }
        if let handlerRef {
            RemoveEventHandler(handlerRef)
            self.handlerRef = nil
        }
        callback = nil
    }
}

/// Objective-C bridge so AppKit `LocalChat` can register the global hotkey
/// immediately on app launch (default Ctrl+Space) to summon/toggle Voice mode.
@MainActor
@objc(AneesGlobalHotkeyBridge)
public final class AneesGlobalHotkeyBridge: NSObject {
    @objc public static func registerDefault(_ handler: @escaping () -> Void) {
        let settings = CopilotSettings.shared
        GlobalHotkeyManager.shared.register(settings.hotkey, handler: handler)
        settings.onHotkeyChanged = { newHotkey in
            GlobalHotkeyManager.shared.register(newHotkey, handler: handler)
        }
    }

    @objc public static func unregister() {
        CopilotSettings.shared.onHotkeyChanged = nil
        GlobalHotkeyManager.shared.unregister()
    }
}

// MARK: - Global Safety Monitor (Double-Esc Kill Switch + User Input Priority)

/// Tracks synthetic events emitted by `AgentExecutor` so real user mouse or
/// keyboard input immediately yields control without false positives.
@MainActor
final class GlobalSafetyMonitor {
    static let shared = GlobalSafetyMonitor()

    private var globalKeyMonitor: Any?
    private var localKeyMonitor: Any?
    private var globalMouseMonitor: Any?
    private var escapeDetector = DoubleEscapeDetector(windowSeconds: 0.5)

    private var onKillSwitch: (() -> Void)?
    private var onUserTakeover: ((String) -> Void)?

    /// True only while the agent is actively executing a step or looping.
    var watchUserInput = false

    /// Synthetic event suppression state updated by `AgentExecutor`.
    private var syntheticPoint: CGPoint?
    private var syntheticMouseDeadline: TimeInterval = 0
    private var syntheticKeyDeadline: TimeInterval = 0

    private init() {}

    func markSyntheticMouse(at quartzPoint: CGPoint, graceSeconds: TimeInterval = 0.22) {
        syntheticPoint = quartzPoint
        syntheticMouseDeadline = ProcessInfo.processInfo.systemUptime + graceSeconds
    }

    func markSyntheticKeyboard(graceSeconds: TimeInterval = 0.25) {
        syntheticKeyDeadline = ProcessInfo.processInfo.systemUptime + graceSeconds
    }

    func clearSyntheticState() {
        syntheticPoint = nil
        syntheticMouseDeadline = 0
        syntheticKeyDeadline = 0
    }

    func start(onKillSwitch: @escaping () -> Void, onUserTakeover: @escaping (String) -> Void) {
        stop()
        self.onKillSwitch = onKillSwitch
        self.onUserTakeover = onUserTakeover
        escapeDetector.reset()

        globalKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let keyCode = event.keyCode
            let now = ProcessInfo.processInfo.systemUptime
            let synthetic = Self.postedByAnees(event)
            Task { @MainActor [weak self] in
                self?.handleKeyDown(keyCode: keyCode, timestamp: now, isLocal: false, synthetic: synthetic)
            }
        }
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let keyCode = event.keyCode
            let now = ProcessInfo.processInfo.systemUptime
            let synthetic = Self.postedByAnees(event)
            Task { @MainActor [weak self] in
                self?.handleKeyDown(keyCode: keyCode, timestamp: now, isLocal: true, synthetic: synthetic)
            }
            return event
        }
        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDown, .rightMouseDown]) { [weak self] event in
            let type = event.type
            let quartzLoc = CGEvent(source: nil)?.location
            let now = ProcessInfo.processInfo.systemUptime
            let synthetic = Self.postedByAnees(event)
            Task { @MainActor [weak self] in
                self?.handleMouseEvent(type: type, quartzLocation: quartzLoc, timestamp: now, synthetic: synthetic)
            }
        }
    }

    func stop() {
        watchUserInput = false
        clearSyntheticState()
        escapeDetector.reset()
        if let globalKeyMonitor { NSEvent.removeMonitor(globalKeyMonitor) }
        if let localKeyMonitor { NSEvent.removeMonitor(localKeyMonitor) }
        if let globalMouseMonitor { NSEvent.removeMonitor(globalMouseMonitor) }
        globalKeyMonitor = nil
        localKeyMonitor = nil
        globalMouseMonitor = nil
        onKillSwitch = nil
        onUserTakeover = nil
    }

    /// Whether macOS records this process as the event's sender, which is true of every key and
    /// click Anees posts and never of the person's own input.
    nonisolated static func postedByAnees(_ event: NSEvent) -> Bool {
        guard let cg = event.cgEvent else { return false }
        return cg.getIntegerValueField(.eventSourceUnixProcessID) == Int64(ProcessInfo.processInfo.processIdentifier)
    }

    /// Exposed for unit testing. Anees’s own keys, such as the Escape it uses to close a menu that
    /// is in the way, never count toward the Esc×2 emergency stop or as the person taking over.
    func handleKeyDown(keyCode: UInt16, timestamp: TimeInterval, isLocal: Bool, synthetic: Bool = false) {
        if synthetic { return }
        if keyCode == UInt16(kVK_Escape) {
            if timestamp <= syntheticKeyDeadline { return }
            if escapeDetector.recordEscape(at: timestamp) {
                watchUserInput = false
                onKillSwitch?()
                return
            }
        }
        guard watchUserInput, !isLocal else { return }
        if timestamp <= syntheticKeyDeadline { return }
        watchUserInput = false
        onUserTakeover?("Keyboard input detected")
    }

    /// Exposed for unit testing.
    func handleMouseEvent(type: NSEvent.EventType, quartzLocation: CGPoint?, timestamp: TimeInterval, synthetic: Bool = false) {
        guard watchUserInput, !synthetic else { return }
        if type == .leftMouseDown || type == .rightMouseDown {
            if timestamp <= syntheticMouseDeadline { return }
            watchUserInput = false
            onUserTakeover?("Manual click detected")
            return
        }
        guard let loc = quartzLocation else { return }
        if let expected = syntheticPoint {
            let dist = hypot(loc.x - expected.x, loc.y - expected.y)
            if dist <= 32 && timestamp <= syntheticMouseDeadline {
                return
            }
            if dist <= 18 { return } // ignore micro-jitter
        } else if timestamp <= syntheticMouseDeadline {
            return
        }
        watchUserInput = false
        onUserTakeover?("Manual mouse movement detected")
    }
}
#endif

// MARK: - Canonical JSON Tool Schema (Multimodal Real-Time API Contract)

/// Canonical JSON tool definitions for plugging any real-time multimodal
/// WebSocket/WebRTC API or local Qwen4 vision-action engine into Anees.
public enum CopilotToolSchema {
    public static let definitions: [[String: Any]] = [
        [
            "type": "function",
            "name": "mouse_move",
            "description": "Smoothly move the desktop cursor to a normalized (0-1000) screen coordinate.",
            "parameters": [
                "type": "object",
                "properties": [
                    "x": ["type": "integer", "minimum": 0, "maximum": 1000, "description": "Horizontal position (0=left, 1000=right)"],
                    "y": ["type": "integer", "minimum": 0, "maximum": 1000, "description": "Vertical position (0=top, 1000=bottom)"]
                ],
                "required": ["x", "y"]
            ]
        ],
        [
            "type": "function",
            "name": "click",
            "description": "Click at a normalized (0-1000) desktop coordinate using left or right button and single or double click.",
            "parameters": [
                "type": "object",
                "properties": [
                    "x": ["type": "integer", "minimum": 0, "maximum": 1000],
                    "y": ["type": "integer", "minimum": 0, "maximum": 1000],
                    "button": ["type": "string", "enum": ["left", "right"], "default": "left"],
                    "clicks": ["type": "integer", "minimum": 1, "maximum": 2, "default": 1]
                ],
                "required": ["x", "y"]
            ]
        ],
        [
            "type": "function",
            "name": "drag",
            "description": "Smoothly drag from (from_x, from_y) to (to_x, to_y) on the 0-1000 desktop grid.",
            "parameters": [
                "type": "object",
                "properties": [
                    "from_x": ["type": "integer", "minimum": 0, "maximum": 1000],
                    "from_y": ["type": "integer", "minimum": 0, "maximum": 1000],
                    "to_x": ["type": "integer", "minimum": 0, "maximum": 1000],
                    "to_y": ["type": "integer", "minimum": 0, "maximum": 1000]
                ],
                "required": ["from_x", "from_y", "to_x", "to_y"]
            ]
        ],
        [
            "type": "function",
            "name": "scroll",
            "description": "Scroll vertically at (x, y). Negative dy scrolls down, positive dy scrolls up.",
            "parameters": [
                "type": "object",
                "properties": [
                    "x": ["type": "integer", "minimum": 0, "maximum": 1000],
                    "y": ["type": "integer", "minimum": 0, "maximum": 1000],
                    "dy": ["type": "integer", "minimum": -12, "maximum": 12]
                ],
                "required": ["dy"]
            ]
        ],
        [
            "type": "function",
            "name": "type_text",
            "description": "Type literal text into the focused field, optionally pressing Return.",
            "parameters": [
                "type": "object",
                "properties": [
                    "text": ["type": "string", "maxLength": 500],
                    "submit": ["type": "boolean", "default": false]
                ],
                "required": ["text"]
            ]
        ],
        [
            "type": "function",
            "name": "hotkey",
            "description": "Press a keyboard shortcut combination such as ['command', 'c'] or ['control', 'l'].",
            "parameters": [
                "type": "object",
                "properties": [
                    "keys": [
                        "type": "array",
                        "items": ["type": "string"],
                        "minItems": 2,
                        "maxItems": 4
                    ]
                ],
                "required": ["keys"]
            ]
        ],
        [
            "type": "function",
            "name": "draw_circle",
            "description": "Draw a click-through circle annotation on the full-screen transparent overlay.",
            "parameters": [
                "type": "object",
                "properties": [
                    "x": ["type": "integer", "minimum": 0, "maximum": 1000],
                    "y": ["type": "integer", "minimum": 0, "maximum": 1000],
                    "radius": ["type": "integer", "minimum": 12, "maximum": 240, "default": 36],
                    "color": ["type": "string", "description": "Optional hex color (#RRGGBB) or named color"],
                    "label": ["type": "string", "maxLength": 80]
                ],
                "required": ["x", "y"]
            ]
        ],
        [
            "type": "function",
            "name": "draw_box",
            "description": "Draw a click-through bounding box highlight on the transparent overlay.",
            "parameters": [
                "type": "object",
                "properties": [
                    "x": ["type": "integer", "minimum": 0, "maximum": 1000],
                    "y": ["type": "integer", "minimum": 0, "maximum": 1000],
                    "width": ["type": "integer", "minimum": 10, "maximum": 1000],
                    "height": ["type": "integer", "minimum": 10, "maximum": 1000],
                    "color": ["type": "string"],
                    "label": ["type": "string", "maxLength": 80]
                ],
                "required": ["x", "y", "width", "height"]
            ]
        ],
        [
            "type": "function",
            "name": "draw_arrow",
            "description": "Draw a click-through directional arrow pointing from (from_x, from_y) to (to_x, to_y).",
            "parameters": [
                "type": "object",
                "properties": [
                    "from_x": ["type": "integer", "minimum": 0, "maximum": 1000],
                    "from_y": ["type": "integer", "minimum": 0, "maximum": 1000],
                    "to_x": ["type": "integer", "minimum": 0, "maximum": 1000],
                    "to_y": ["type": "integer", "minimum": 0, "maximum": 1000],
                    "color": ["type": "string"],
                    "label": ["type": "string", "maxLength": 80]
                ],
                "required": ["to_x", "to_y"]
            ]
        ],
        [
            "type": "function",
            "name": "draw_spotlight",
            "description": "Dim the desktop and spotlight a rectangular region to guide the user's attention.",
            "parameters": [
                "type": "object",
                "properties": [
                    "x": ["type": "integer", "minimum": 0, "maximum": 1000],
                    "y": ["type": "integer", "minimum": 0, "maximum": 1000],
                    "width": ["type": "integer", "minimum": 20, "maximum": 1000],
                    "height": ["type": "integer", "minimum": 20, "maximum": 1000],
                    "label": ["type": "string", "maxLength": 100]
                ],
                "required": ["x", "y", "width", "height"]
            ]
        ],
        [
            "type": "function",
            "name": "show_text",
            "description": "Render a concise on-screen text card directly on the transparent overlay for fast reading.",
            "parameters": [
                "type": "object",
                "properties": [
                    "text": ["type": "string", "maxLength": 360],
                    "x": ["type": "integer", "minimum": 0, "maximum": 1000, "default": 500],
                    "y": ["type": "integer", "minimum": 0, "maximum": 1000, "default": 140],
                    "background_color": ["type": "string"],
                    "text_color": ["type": "string"]
                ],
                "required": ["text"]
            ]
        ],
        [
            "type": "function",
            "name": "clear_overlay",
            "description": "Clear all active vector annotations and on-screen text cards from the overlay.",
            "parameters": [
                "type": "object",
                "properties": [:]
            ]
        ],
        [
            "type": "function",
            "name": "canvas_shapes",
            "description": "Draw one or more geometric shapes directly on a paint/canvas app using canvas-relative 0-1000 coordinates.",
            "parameters": [
                "type": "object",
                "properties": [
                    "shapes": [
                        "type": "array",
                        "items": [
                            "type": "object",
                            "properties": [
                                "kind": ["type": "string", "enum": ["triangle", "pyramid", "rectangle", "square", "diamond", "circle", "ellipse", "pentagon", "hexagon", "star", "house", "line", "polyline", "polygon"]],
                                "x": ["type": "integer", "minimum": 0, "maximum": 1000],
                                "y": ["type": "integer", "minimum": 0, "maximum": 1000],
                                "width": ["type": "integer", "minimum": 10, "maximum": 1000],
                                "height": ["type": "integer", "minimum": 10, "maximum": 1000]
                            ],
                            "required": ["kind", "x", "y", "width", "height"]
                        ]
                    ],
                    "clear": ["type": "boolean", "default": false],
                    "tool": ["type": "string"]
                ],
                "required": ["shapes"]
            ]
        ],
        [
            "type": "function",
            "name": "select_tool",
            "description": "Select a paint/canvas tool by its Accessibility label (e.g. line, pencil, brush, eraser, fill).",
            "parameters": [
                "type": "object",
                "properties": [
                    "tool": ["type": "string"]
                ],
                "required": ["tool"]
            ]
        ]
    ]

    public static func jsonString() -> String? {
        guard let data = try? JSONSerialization.data(withJSONObject: definitions, options: [.prettyPrinted, .sortedKeys]) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }
}

// MARK: - Bidirectional Real-Time Multimodal Stream Client Interface

public enum MultimodalStreamEvent: Sendable {
    case connected
    case textDelta(String)
    case toolCall(name: String, argumentsJSON: String)
    case disconnected(String?)
}

/// Pluggable transport interface for streaming ephemeral video frames, PCM audio
/// chunks, and typed text to a real-time multimodal API (WebSocket / WebRTC)
/// while receiving streaming text and structured tool calls.
public protocol RealtimeMultimodalClient: AnyObject, Sendable {
    func connect(systemInstructions: String, toolsJSON: String) async throws
    func sendVideoFrame(jpegData: Data, timestampMs: Int64) async
    func sendAudioChunk(pcm16Data: Data, sampleRate: Int) async
    func sendUserText(_ text: String) async
    func events() -> AsyncStream<MultimodalStreamEvent>
    func disconnect() async
}
