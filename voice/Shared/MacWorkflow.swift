#if os(macOS)
import Foundation

/// Only a submitted prompt or final microphone utterance can enter this grammar.
/// A chain has a known launch followed by exactly one bounded step.
enum MacWorkflow: Equatable {
    case stop, clear, transfer(VoiceAction), action(VoiceAction, followUp: String?), desktop, unsupported

    static func parse(_ request: String) -> MacWorkflow {
        let text = request.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.utf8.count <= 4096, !text.contains(where: \.isNewline),
              text.rangeOfCharacter(from: .controlCharacters) == nil else { return .unsupported }
        if SpokenCommand.parse(text) == .stopListening { return .stop }
        let lower = text.lowercased()
        let simple = lower.hasSuffix(".") ? String(lower.dropLast()) : lower
        if ["clear annotation", "clear highlight", "clear annotations", "remove highlight"].contains(simple) { return .clear }
        for prefix in ["copy selection to ", "copy selected text to ", "copy the selection to "] where simple.hasPrefix(prefix) {
            let name = String(simple.dropFirst(prefix.count))
            guard let destination = app("open " + name),
                  [.openApp("notes"), .openApp("textedit")].contains(destination) else { return .unsupported }
            return .transfer(destination)
        }
        // A type literal is never split into two actions.
        if lower.hasPrefix("type ") { return DesktopInput.parse(text) == nil ? .unsupported : .desktop }
        if let separator = text.range(of: #"(?i),? +(?:and +)?then +"#, options: .regularExpression) {
            let first = String(text[..<separator.lowerBound])
            guard let launch = app(first), launch != .unreadOutlook else {
                return isCommand(first) ? .unsupported : .desktop
            }
            let next = String(text[separator.upperBound...])
            guard !next.isEmpty, !next.lowercased().contains(" then ") else { return .unsupported }
            if let second = app(next) {
                guard second != .unreadOutlook || launch == .openOutlook else { return .unsupported }
            } else if DesktopInput.parse(next) == nil && DesktopIntent.parse(next) == nil { return .unsupported }
            return .action(launch, followUp: next)
        }
        if let action = app(text) { return .action(action, followUp: nil) }
        if DesktopInput.parse(text) != nil || DesktopIntent.parse(text) != nil { return .desktop }
        return isCommand(text) ? .unsupported : .desktop
    }

    private static func isCommand(_ text: String) -> Bool {
        ["open ", "launch ", "start ", "click ", "move to ", "press ", "type ", "highlight ", "circle ", "mark ", "point out ", "arrow ", "scroll "]
            .contains { text.lowercased().hasPrefix($0) }
    }

    static func app(_ request: String) -> VoiceAction? {
        if let direct = VoiceAction.direct(request) { return direct }
        var command = request.lowercased()
        if command.hasSuffix(".") { command.removeLast() }
        if command.hasPrefix("please ") { command.removeFirst(7) }
        for verb in ["open ", "launch ", "start "] where command.hasPrefix(verb) {
            let name = String(command.dropFirst(verb.count))
            let app = name == "text edit" ? "textedit" : name
            guard VoiceAction.applications[app] != nil else { return nil }
            return .openApp(app)
        }
        return nil
    }
}
#endif
