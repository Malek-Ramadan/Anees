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

