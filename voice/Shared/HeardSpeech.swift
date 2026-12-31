#if os(macOS)
import Foundation

/// One finished transcript.
struct HeardSpeech {
    let text: String
    /// 0 to 1, from the speech recognizer. Nil when an older helper does not report it.
    let confidence: Double?
}

@MainActor protocol HeardSpeechSource: AnyObject {
    /// Returns the last transcript once.
    func takeHeard() -> HeardSpeech?
}

/// Whisper writes fluent commands for some background talk and noise. It is less sure of most of them.
enum SpeechCheck {
    /// No real command in the tests scored lower. Refusing one is worse than acting on noise now and then.
    static let unsure = 0.5
    static let unsureRepeat = 0.6

    static func trusts(_ text: String, confidence: Double?) -> Bool {
        guard let confidence else { return true }
        return confidence >= (repeatsItself(text) ? unsureRepeat : unsure)
    }

    /// 1 for the same letters, 0 for nothing in common.
    static func agreement(_ first: String, _ second: String) -> Double {
        let a = Array(letters(first).prefix(400)), b = Array(letters(second).prefix(400))
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        var row = Array(0...b.count)
        for i in 1...a.count {
            var diagonal = row[0]
            row[0] = i
            for j in 1...b.count {
                let above = row[j]
                row[j] = min(above + 1, row[j - 1] + 1, diagonal + (a[i - 1] == b[j - 1] ? 0 : 1))
                diagonal = above
            }
        }
        return 1 - Double(row[b.count]) / Double(max(a.count, b.count))
    }

    /// “امسح الشاشة. امسح الشاشة.” from a single sound.
    static func repeatsItself(_ text: String) -> Bool {
        let parts = text.components(separatedBy: CharacterSet(charactersIn: ".!?؟\n")).map(letters).filter { !$0.isEmpty }
        return parts.count >= 2 && Set(parts).count == 1
    }

    private static func letters(_ text: String) -> String {
        ArabicCommand.normalize(text).replacingOccurrences(of: " ", with: "")
    }
}

/// Puts back paint commands that speech recognition writes as similar-sounding words. Only used for
/// speech while a paint app is in use, where “raise the canvas” can only mean “erase the canvas”.
enum PaintHearing {
    /// The intended command, or nil to keep the words as they are. `drawn` lists what is on the canvas.
    static func repair(_ raw: String, drawn: [String] = []) -> String? {
        guard raw.count <= 300 else { return nil }
        if ArabicCommand.isArabic(raw) { return arabic(raw) }
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let original = text
        // “the boat” is how “the board” was heard, unless there is a boat to talk about.
        let boat = drawn.contains { $0.range(of: #"(?i)\b(?:boat|ship)"#, options: .regularExpression) != nil } ? "" : "|boats?|boards?"
        let surface = "(?:canvas(?:es)?|canva|campus|camera|candles?\(boat))"
        text = replace(text, #"(?i)\b(?:raise|raised|raises|rays|race|raze|ease|eraser?|arrays|arrest|iris)\s+(?:the|this|that|a)\s+\#(surface)\b"#, "erase the canvas")
        // “Erase the canvas” heard as “This is a canvas.”
        text = replace(text, #"(?i)(^|[.!?,]\s*)(?:please\s+)?(?:it|this|that|he|she)(?:['’]s|\s+is|\s+has)\s+(?:a\s+|the\s+)?canvas(?=\s*(?:[.!?]|$))"#, "$1erase the canvas")
        text = replace(text, #"(?i)^((?:(?:please|okay|ok|now|and)[,\s]+)*)(?:throw|through|threw|drew|it['’]?s\s+raw|raw)\s+(?=(?:(?:a|an|the|another|two|three|some)\s+)?\p{L}+)"#, "$1draw ")
        if clearsOnly(text) { return "erase the canvas" }
        return text == original ? nil : text
    }

    /// “Perform another action. And erase the canvas.” holds one command and no other.
    private static func clearsOnly(_ text: String) -> Bool {
        let other = #"(?i)\b(?:draw|drawing|sketch|paint|save|export|open|close|copy|paste|undo|redo|select|click|type|write|make|create|add|move|search|scroll|then)\b"#
        guard text.range(of: other, options: .regularExpression) == nil,
              text.range(of: #"(?i)\b(?:don['’]?t|do\s+not|never|without|why|did(?:n['’]?t)?|how|stop)\b"#, options: .regularExpression) == nil else { return false }
        return text.components(separatedBy: CharacterSet(charactersIn: ".!?,;:\n")).contains { part in
            let clause = replace(part.trimmingCharacters(in: .whitespaces), #"(?i)^(?:(?:and|so|okay|ok|now|just|i|i\s+(?:said|want\s+you\s+to|need\s+you\s+to))\s+)+"#, "")
            return PaintCanvasPlan.matchesClearCanvasOnly(clause, frontApp: "ItsPaint")
        }
    }

    /// “امسح الشاشة” heard as “نضع الشاشة” or “يمسح الشاشة يمسح”.
    private static func arabic(_ raw: String) -> String? {
        let text = ArabicCommand.normalize(raw)
        let wipe = "(?:[اينت]?مس[حع]|نضع|يضع|تضع|انضح|امسك)"
        guard text.range(of: "^(?:\(wipe) )?\(wipe) (?:ال)?(?:شاشه|لوحه|دوحه)(?: \(wipe))?$", options: .regularExpression) != nil else { return nil }
        return "امسح الشاشة"
    }

    private static func replace(_ text: String, _ pattern: String, _ with: String) -> String {
        text.replacingOccurrences(of: pattern, with: with, options: .regularExpression)
    }
}
#endif
