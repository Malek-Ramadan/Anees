import AppIntents
import Combine
import Foundation

/// Coordinates foreground navigation from App Intents into AneesVoicePad.
/// Intents only open the app and prefill editable text; final review stays in the foreground.
@MainActor
final class PadRouter: ObservableObject {
    static let shared = PadRouter()
    @Published var selectedTab = 0
    @Published var pendingActionPrompt: String?

    func openVoice() {
        selectedTab = 0
    }

    func openActions(prompt: String? = nil) {
        selectedTab = 1
        guard let prompt else { return }
        let clean = Self.sanitize(prompt)
        if !clean.isEmpty { pendingActionPrompt = clean }
    }

    static func sanitize(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let scalars = trimmed.unicodeScalars.filter {
            switch $0.properties.generalCategory {
            case .control, .format, .surrogate, .privateUse, .unassigned, .lineSeparator, .paragraphSeparator:
                return false
            default:
                return true
            }
        }
        let cleaned = String(String.UnicodeScalarView(scalars))
        guard cleaned.utf8.count <= 4000 else {
            return String(cleaned.prefix(1000))
        }
        return cleaned
    }
}

struct OpenAneesActionsIntent: AppIntent {
    static var title: LocalizedStringResource = "Open Anees Actions"
    static var description = IntentDescription("Open Anees Actions in the foreground with an optional editable request.")
    static var openAppWhenRun: Bool = true

    @Parameter(title: "Request")
    var request: String?

    func perform() async throws -> some IntentResult {
        await MainActor.run {
            PadRouter.shared.openActions(prompt: request)
        }
        return .result()
    }
}

enum AneesDraftMode: String, AppEnum {
    case share
    case copy

    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Draft Mode"
    static var caseDisplayRepresentations: [AneesDraftMode: DisplayRepresentation] = [
        .share: "Share",
        .copy: "Copy"
    ]
}

struct PrepareAneesDraftIntent: AppIntent {
    static var title: LocalizedStringResource = "Prepare Draft in Anees"
    static var description = IntentDescription("Open Anees Actions with a reviewable Share or Copy draft.")
    static var openAppWhenRun: Bool = true

    @Parameter(title: "Action", default: .share)
    var mode: AneesDraftMode

    @Parameter(title: "Text")
    var text: String

    func perform() async throws -> some IntentResult {
        let clean = await MainActor.run { PadRouter.sanitize(text) }
        guard !clean.isEmpty else {
            await MainActor.run { PadRouter.shared.openActions() }
            return .result()
        }
        let verb = mode == .copy ? "Copy" : "Share"
        await MainActor.run {
            PadRouter.shared.openActions(prompt: "\(verb) \(clean)")
        }
        return .result()
    }
}

struct OpenAneesVoiceIntent: AppIntent {
    static var title: LocalizedStringResource = "Open Anees Voice"
    static var description = IntentDescription("Open Anees Voice in the foreground. Microphone capture stays off until started.")
    static var openAppWhenRun: Bool = true

    func perform() async throws -> some IntentResult {
        await MainActor.run {
            PadRouter.shared.openVoice()
        }
        return .result()
    }
}

struct AneesShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: OpenAneesActionsIntent(),
            phrases: [
                "Open actions in \(.applicationName)",
                "Start \(.applicationName) actions"
            ],
            shortTitle: "Open Actions",
            systemImageName: "pencil.and.outline"
        )
        AppShortcut(
            intent: PrepareAneesDraftIntent(),
            phrases: [
                "Prepare a draft in \(.applicationName)"
            ],
            shortTitle: "Prepare Draft",
            systemImageName: "square.and.pencil"
        )
        AppShortcut(
            intent: OpenAneesVoiceIntent(),
            phrases: [
                "Open \(.applicationName) voice"
            ],
            shortTitle: "Open Voice",
            systemImageName: "waveform"
        )
    }
}
