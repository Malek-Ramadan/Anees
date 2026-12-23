import Foundation
import CoreFoundation

/// Closed, locally interpreted proposals. Parsing never performs an action.
enum VoiceAction: Equatable {
    case openApp(String)
    case setMute(Bool)
    // Only a complete direct user command can create either Outlook action.
    // They are deliberately absent from the model's JSON proposal schema.
    case openOutlook
    case unreadOutlook

    // Only the desktop grammar may propose these additional launch targets.
    // The model JSON schema below retains its original two-app limit.
    static let applications: [String: (name: String, id: String)] = [
        "textedit": ("TextEdit", "com.apple.TextEdit"), "calculator": ("Calculator", "com.apple.calculator"),
        "notes": ("Notes", "com.apple.Notes"), "safari": ("Safari", "com.apple.Safari"),
        "mail": ("Mail", "com.apple.mail"), "calendar": ("Calendar", "com.apple.iCal"),
        "finder": ("Finder", "com.apple.finder"), "preview": ("Preview", "com.apple.Preview"),
        "pages": ("Pages", "com.apple.iWork.Pages"), "numbers": ("Numbers", "com.apple.iWork.Numbers"),
        "keynote": ("Keynote", "com.apple.iWork.Keynote"), "chrome": ("Chrome", "com.google.Chrome"),
        "word": ("Word", "com.microsoft.Word"), "excel": ("Excel", "com.microsoft.Excel"),
        "powerpoint": ("PowerPoint", "com.microsoft.Powerpoint"), "edge": ("Edge", "com.microsoft.edgemac"),
        "firefox": ("Firefox", "org.mozilla.firefox")
    ]

    static func direct(_ text: String) -> VoiceAction? {
        switch SpokenCommand.parse(text) {
        case .openOutlook: return .openOutlook
        case .showUnread: return .unreadOutlook
        default: return nil
        }
    }

    static func parse(_ text: String) -> VoiceAction? {
        guard text.utf8.count <= 1024,
              let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
              let operation = object["operation"] as? String else { return nil }
        // Exact scalar schemas also reject duplicate keys that a JSON parser
        // could otherwise collapse. Values in these schemas contain no spaces.
        let compact = text.filter { !$0.isWhitespace }
        let keys = object.keys.sorted()
        guard keys.count == 2 else { return nil }
        let entries = keys.compactMap { key -> String? in
            guard let value = object[key] as? String else {
                if let value = object[key] as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID() {
                    return "\"\(key)\":\(value.boolValue)"
                }
                return nil
            }
            return "\"\(key)\":\"\(value)\""
        }
        guard entries.count == 2,
              compact == "{" + entries.joined(separator: ",") + "}" ||
              compact == "{" + entries.reversed().joined(separator: ",") + "}" else { return nil }
        switch operation {
        case "open_app":
            guard Set(object.keys) == ["operation", "application"], let app = object["application"] as? String,
                  ["textedit", "calculator"].contains(app) else { return nil }
            return .openApp(app)
        case "set_mute":
            guard Set(object.keys) == ["operation", "value"], let value = object["value"] as? NSNumber,
                  CFGetTypeID(value) == CFBooleanGetTypeID() else { return nil }
            return .setMute(value.boolValue)
        default: return nil
        }
    }

    var title: String {
        switch self {
        case .openApp(let app): return "Open " + (Self.applications[app]?.name ?? "unknown app")
        case .setMute(let value): return value ? "Mute Anees Voice" : "Unmute Anees Voice"
        case .openOutlook: return "Open Microsoft Outlook"
        case .unreadOutlook: return "Bring Outlook forward and show unread mail in its current folder"
        }
    }

    var bundleID: String? {
        switch self {
        case .openApp(let app): return Self.applications[app]?.id
        case .openOutlook, .unreadOutlook: return "com.microsoft.Outlook"
        case .setMute: return nil
        }
    }
}

#if os(macOS)
import AppKit
import Security

private struct ActionFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

enum MacVoiceActions {
    @MainActor static func execute(_ action: VoiceAction) async throws -> String {
        try Task.checkCancellation()
        guard let id = action.bundleID,
              let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id),
              Bundle(url: url)?.bundleIdentifier == id,
              let requirement = DesktopTarget.signingRequirement(for: id) else {
            throw ActionFailure(message: "I couldn’t find that application on this Mac.")
        }
        var code: SecStaticCode?
        var rule: SecRequirement?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(requirement as CFString, [], &rule) == errSecSuccess, let rule,
              SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSDoNotValidateResources), rule) == errSecSuccess else {
            throw ActionFailure(message: "I couldn’t verify the publisher of that application.")
        }
        // Approving from the Voice sheet brings Anees to the front. Activate
        // only the approved application, then pin the filter to its process.
        let workspace = NSWorkspace.shared
        if workspace.frontmostApplication?.bundleIdentifier != id {
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = true
            let launched = try await workspace.openApplication(at: url, configuration: configuration)
            guard launched.bundleIdentifier == id else { throw OutlookIssue.focus }
            for _ in 0..<25 where !launched.isActive {
                try await Task.sleep(for: .milliseconds(80))
            }
        }
        try Task.checkCancellation()
        guard workspace.frontmostApplication?.bundleIdentifier == id else {
            throw ActionFailure(message: "I couldn’t bring the requested app to the front.")
        }
        if action == .unreadOutlook { return try await OutlookFilter.showUnread() }
        return action == .openOutlook ? "Outlook is open." : "Opened the requested application."
    }
}
#endif

struct VoiceApproval {
    let id = UUID()
    let action: VoiceAction
    let epoch: UInt64
    let expires = ContinuousClock.now.advanced(by: .seconds(30))
}
