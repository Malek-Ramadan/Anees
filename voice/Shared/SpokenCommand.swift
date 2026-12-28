import Foundation

/// Match one complete final utterance. Prefixes, quotes and additional clauses
/// outside this grammar stay in conversation. The caller enforces permissions.
enum SpokenCommand: Equatable {
    case openOutlook, showUnread, stopListening

    static func parse(_ text: String) -> SpokenCommand? {
        guard text.utf8.count <= 512 else { return nil }
        let phrase = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !phrase.isEmpty, !phrase.contains(where: \.isNewline) else { return nil }
        let words = phrase.split(whereSeparator: \.isWhitespace).joined(separator: " ")

        func matches(_ command: String, arabic: Bool = false) -> Bool {
            let prefix = arabic
                ? #"(?:(?:يا )?[اأ]نيس[،,]? )?(?:(?:من فضلك|لو سمحت)[،,]? )?"#
                : #"(?:(?:hey )?anees,? )?(?:(?:can|could|would) you )?(?:please,? )?"#
            let suffix = arabic ? #"(?:[،,]? (?:من فضلك|لو سمحت))?"# : #"(?:,? please)?"#
            let pattern = #"\A"# + prefix + "(?:" + command + ")" + suffix + #"[.!?؟]?\z"#
            return words.range(of: pattern, options: .regularExpression) != nil
        }

        if matches("stop listening|end conversation|stop hands-free") ||
            matches("توقف عن الاستماع|وقف الاستماع|وقف التسجيل", arabic: true) {
            return .stopListening
        }
        // Allow a clean trailing stop-listening sentence/clause in multi-sentence utterances
        // (e.g. "It's not done. Thank you. Please stop listening.") while still rejecting
        // quoted mentions, colons ("Say: stop listening"), negation, and trailing commands.
        let forbiddenMeta = CharacterSet(charactersIn: "\"“”:")
        if words.rangeOfCharacter(from: forbiddenMeta) == nil {
            let clauses = words.components(separatedBy: CharacterSet(charactersIn: ".!?؟;,،"))
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            if clauses.count > 1, let lastClause = clauses.last,
               lastClause.rangeOfCharacter(from: CharacterSet(charactersIn: "'‘’")) == nil {
                func matchesClause(_ command: String, arabic: Bool = false) -> Bool {
                    let prefix = arabic
                        ? #"(?:(?:يا )?[اأ]نيس[،,]? )?(?:(?:من فضلك|لو سمحت)[،,]? )?"#
                        : #"(?:(?:hey )?anees,? )?(?:(?:can|could|would) you )?(?:please,? )?"#
                    let suffix = arabic ? #"(?:[،,]? (?:من فضلك|لو سمحت))?"# : #"(?:,? please)?"#
                    let pattern = #"\A"# + prefix + "(?:" + command + ")" + suffix + #"\z"#
                    return lastClause.range(of: pattern, options: .regularExpression) != nil
                }
                if matchesClause("stop listening|end conversation|stop hands-free") ||
                    matchesClause("توقف عن الاستماع|وقف الاستماع|وقف التسجيل", arabic: true) {
                    return .stopListening
                }
            }
        }
        if matches("(?:open|launch|start) (?:microsoft )?outlook") ||
            matches("[اأإ]فتح (?:لي )?(?:(?:مايكروسوفت|ميكروسوفت) )?(?:[اأ]وت ?لوك|outlook)", arabic: true) {
            return .openOutlook
        }

        let filter = #"(?:filter(?: (?:my |the )?inbox)?(?: by| to| for)?|(?:only )?show(?: me)?)"#
        let unread = #"(?: only)?(?: the| my)? unread(?: messages| e-?mails| mail)?(?: only)?"#
        if matches(filter + unread + #"(?: in (?:microsoft )?outlook)?"#) ||
            matches("(?:فلتر(?: حسب)?|[اأإ]عرض(?: لي)?|وريني) (?:الرسائل|الرسايل) (?:ال)?غير (?:ال)?مقروءة(?: فقط| بس)?", arabic: true) {
            return .showUnread
        }
        return nil
    }
}
