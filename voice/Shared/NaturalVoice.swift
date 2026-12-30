import Foundation

/// Text as it should be read aloud. Supertonic garbles digits in Arabic and drops part of some
/// English amounts, so numbers are written out as words first.
enum SpokenText {
    static func prepare(_ text: String, language: String) -> String {
        switch language {
        case "ar": return arabic(text)
        case "en": return english(text)
        default: return text
        }
    }

    /// Sentences short enough for one request, so that speech starts after the first one.
    static func sentences(_ text: String, longest: Int = 280) -> [String] {
        var parts: [String] = []
        text.enumerateSubstrings(in: text.startIndex..., options: .bySentences) { _, range, _, _ in
            var rest = text[range]
            while rest.count > longest {
                let limit = rest.index(rest.startIndex, offsetBy: longest)
                let cut = rest[..<limit].lastIndex { ",;:،؛".contains($0) } ?? rest[..<limit].lastIndex(where: \.isWhitespace)
                let end = cut.map { rest.index(after: $0) } ?? limit
                parts.append(String(rest[..<end]))
                rest = rest[end...]
            }
            parts.append(String(rest))
        }
        return parts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.contains { $0.isLetter || $0.isNumber } }
    }

    private static func replace(_ pattern: String, in text: String, _ change: ([String]) -> String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        var result = "", last = text.startIndex
        for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let whole = Range(match.range, in: text) else { continue }
            let groups = (0..<match.numberOfRanges).map { Range(match.range(at: $0), in: text).map { String(text[$0]) } ?? "" }
            result += text[last..<whole.lowerBound] + change(groups)
            last = whole.upperBound
        }
        return result + text[last...]
    }

    private static let amount = #"(\d+(?:\.\d+)?)"#

    private static func ungrouped(_ text: String) -> String {
        replace(#"(?<![\d.,])\d{1,3}(?:,\d{3})+(?![\d,])"#, in: text) { $0[0].replacingOccurrences(of: ",", with: "") }
    }

    // MARK: English

    private static func english(_ text: String) -> String {
        var t = ungrouped(text)
        t = replace(#"([$€£])\s?(\d+)(?:\.(\d{2}))?(?![\d.]*\d)"#, in: t) { g in
            let names = ["$": ("dollar", "cent"), "€": ("euro", "cent"), "£": ("pound", "penny")][g[1]]!
            func unit(_ n: String, _ name: String) -> String { "\(n) \(n == "1" ? name : name == "penny" ? "pence" : name + "s")" }
            let cents = Int(g[3]) ?? 0
            return unit(g[2], names.0) + (cents > 0 ? " and " + unit("\(cents)", names.1) : "")
        }
        // Four digits alone are usually a year, which the model reads well.
        t = replace(#"(?<![\w.:])(\d+)(?:\.(\d+))?(?![\w:]|\.\d)"#, in: t) { g in
            guard g[1].count <= 12, !(g[1].count > 1 && g[1].hasPrefix("0")), let n = Int(g[1]) else { return g[0] }
            let whole = g[1].count > 4 || (g[1].count == 4 && text.contains(g[1].prefix(1) + "," + g[1].dropFirst())) ? words(n) : g[1]
            return g[2].isEmpty ? whole : whole + " point " + g[2].map(String.init).joined(separator: " ")
        }
        return t
    }

    private static func words(_ n: Int) -> String {
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en")
        formatter.numberStyle = .spellOut
        return formatter.string(from: n as NSNumber) ?? "\(n)"
    }

    // MARK: Arabic, with the number words used in Egypt

    private static let ones = ["صفر", "واحد", "اتنين", "تلاتة", "أربعة", "خمسة", "ستة", "سبعة", "تمانية", "تسعة", "عشرة",
                               "حداشر", "اتناشر", "تلتاشر", "أربعتاشر", "خمستاشر", "ستاشر", "سبعتاشر", "تمنتاشر", "تسعتاشر"]
    private static let counted = ["", "", "", "تلات", "أربع", "خمس", "ست", "سبع", "تمن", "تسع", "عشر"]
    private static let tens = ["", "", "عشرين", "تلاتين", "أربعين", "خمسين", "ستين", "سبعين", "تمانين", "تسعين"]
    private static let hundreds = ["", "مية", "ميتين", "تلتمية", "ربعمية", "خمسمية", "ستمية", "سبعمية", "تمنمية", "تسعمية"]

    static func arabicNumber(_ n: Int) -> String {
        var parts: [String] = []
        let millions = n / 1_000_000, thousands = n / 1000 % 1000, rest = n % 1000
        if millions > 0 { parts.append(millions == 1 ? "مليون" : "\(arabicNumber(millions)) مليون") }
        switch thousands {
        case 0: break
        case 1: parts.append("ألف")
        case 2: parts.append("ألفين")
        case 3...10: parts.append(counted[thousands] + " آلاف")
        default: parts.append(arabicNumber(thousands) + " ألف")
        }
        if rest >= 100 { parts.append(hundreds[rest / 100]) }
        let small = rest % 100
        if small >= 20 {
            if small % 10 > 0 { parts.append(ones[small % 10]) }
            parts.append(tens[small / 10])
        } else if small > 0 || parts.isEmpty { parts.append(ones[small]) }
        return parts.joined(separator: " و")
    }

    private static func arabicDigits(_ digits: String) -> String {
        guard digits.count <= 9, digits == "0" || !digits.hasPrefix("0"), let n = Int(digits) else {
            return digits.compactMap(\.wholeNumberValue).map { ones[$0] }.joined(separator: " ")
        }
        return arabicNumber(n)
    }

    private static func arabic(_ text: String) -> String {
        var t = String(text.map { c -> Character in
            switch c {
            case "٫": return "."
            case "٬": return ","
            case "٪": return "%"
            default: return c.isNumber ? c.wholeNumberValue.flatMap { (0...9).contains($0) ? Character("\($0)") : nil } ?? c : c
            }
        })
        guard t.contains(where: \.isNumber) else { return t }
        t = ungrouped(t)
        t = replace(#"(?<![\d:])(\d{1,2}):(\d{2})(?![\d:])"#, in: t) { g in
            arabicDigits("\(Int(g[1]) ?? 0)") + (Int(g[2]) == 0 ? "" : " و" + arabicDigits("\(Int(g[2]) ?? 0)"))
        }
        for (sign, name) in [("$", "دولار"), ("€", "يورو"), ("£", "جنيه إسترليني")] {
            let mark = NSRegularExpression.escapedPattern(for: sign)
            t = replace("\(mark)\\s?\(amount)|\(amount)\\s?\(mark)", in: t) { "\($0[1])\($0[2]) \(name)" }
        }
        t = replace(#"(\d)\s?%"#, in: t) { "\($0[1]) في المية" }
        t = replace(#"(\d)\s?[-–/]\s?(?=\d)"#, in: t) { "\($0[1]) " }
        // “3 فيديوهات” is تلات فيديوهات, while “الساعة 3” is تلاتة.
        t = replace(#"(?<![\d.])(\d{1,2})(?=\s+(?!و|في )[ء-ي])"#, in: t) { g in
            Int(g[1]).flatMap { (3...10).contains($0) ? counted[$0] : nil } ?? g[1]
        }
        t = replace(#"([A-Za-z])(?=\d)"#, in: t) { $0[1] + " " }
        return replace(#"(\d+)(?:\.(\d+))?"#, in: t) { g in
            arabicDigits(g[1]) + (g[2].isEmpty ? "" : " نقطة " + arabicDigits(g[2]))
        }
    }
}

#if os(macOS)
/// Turns text into speech with Supertonic 3 in a helper program, on the CPU. The helper starts when it
/// is first needed and quits after a minute without work, which returns all of its memory.
@MainActor
final class NaturalVoice {
    struct Sound: Equatable {
        let rate: Int
        let pcm: Data

        /// A WAV file in memory.
        var wav: Data {
            var data = Data("RIFF".utf8)
            func number<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
            number(UInt32(36 + pcm.count)); data += Data("WAVEfmt ".utf8)
            number(UInt32(16)); number(UInt16(1)); number(UInt16(1))
            number(UInt32(rate)); number(UInt32(rate * 2)); number(UInt16(2)); number(UInt16(16))
            data += Data("data".utf8); number(UInt32(pcm.count))
            return data + pcm
        }
    }

    static let languages: Set<String> = ["ar", "bg", "cs", "da", "de", "el", "en", "es", "et", "fi", "fr", "hi", "hr", "hu", "id", "it", "ja",
                                         "ko", "lt", "lv", "nl", "pl", "pt", "ro", "ru", "sk", "sl", "sv", "tr", "uk", "vi"]
    static let names = ["M1", "M2", "M3", "M4", "M5", "F1", "F2", "F3", "F4", "F5"]
    static let prefix = "supertonic."
    static let shared = NaturalVoice()

    let executable: URL
    let folder: URL
    let idle: Duration
    let patience: Duration

    init(executable: URL = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/AneesSpeak"),
         folder: URL = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("models/supertonic-3"),
         idle: Duration = .seconds(60), patience: Duration = .seconds(20)) {
        self.executable = executable
        self.folder = folder
        self.idle = idle
        self.patience = patience
    }

    var isInstalled: Bool {
        let files = ["duration_predictor.onnx", "text_encoder.onnx", "vector_estimator.onnx", "vocoder.onnx", "tts.json", "unicode_indexer.json"].map { "onnx/\($0)" }
            + Self.names.map { "voice_styles/\($0).json" }
        return FileManager.default.isExecutableFile(atPath: executable.path)
            && files.allSatisfy { FileManager.default.isReadableFile(atPath: folder.appendingPathComponent($0).path) }
    }

    /// Every voice speaks every language.
    var voices: [SpeechVoice] {
        guard isInstalled else { return [] }
        return Self.languages.sorted().flatMap { language in
            Self.names.map { SpeechVoice(id: Self.prefix + $0, name: $0, language: language, quality: 4) }
        }
    }

    private struct Job {
        let id: UInt32
        let line: Data
        let done: (Sound?) -> Void
    }
    private var jobs: [Job] = []
    private var active: Job?
    private var nextID: UInt32 = 0
    private var process: Process?
    private var writer: FileHandle?
    private var rate = 0
    private var timer: Task<Void, Never>?
    var isRunning: Bool { process != nil }

    /// Starts loading the voice before the first sentence is ready.
    func prepare() {
        guard process == nil, isInstalled else { return }
        try? start()
        if active == nil { rest() }
    }

    /// `done` receives nil when the helper could not speak the text.
    func request(_ text: String, language: String, voice: String, done: @escaping (Sound?) -> Void) {
        nextID = nextID == .max - 1 ? 1 : nextID + 1
        let body: [String: Any] = ["id": nextID, "text": text, "lang": language, "voice": voice]
        guard var line = try? JSONSerialization.data(withJSONObject: body) else { return done(nil) }
        line.append(10)
        jobs.append(Job(id: nextID, line: line, done: done))
        advance()
    }

    private func advance() {
        guard active == nil, !jobs.isEmpty else { return }
        let job = jobs.removeFirst()
        active = job
        do {
            if process == nil { try start() }
            try writer?.write(contentsOf: job.line)
            wait(patience) { $0.quit() }
        } catch { quit() }
    }

    private func start() throws {
        let process = Process(), input = Pipe(), output = Pipe()
        process.executableURL = executable
        process.arguments = [folder.path]
        process.environment = [:]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        try process.run()
        self.process = process
        writer = input.fileHandleForWriting
        rate = 0
        let reader = output.fileHandleForReading
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            func read(_ count: Int) -> Data? {
                var data = Data()
                while data.count < count {
                    guard let piece = try? reader.read(upToCount: count - data.count), !piece.isEmpty else { return nil }
                    data += piece
                }
                return data
            }
            while let head = read(8) {
                let number = { (offset: Int) in head.dropFirst(offset).prefix(4).reversed().reduce(UInt32(0)) { $0 << 8 | UInt32($1) } }
                let id = number(0), count = number(4)
                // The first record gives the sample rate, and the longest speech is two minutes.
                let pcm: Data?? = id == 0 || count == .max ? .some(nil) : count <= 48_000 * 121 ? read(Int(count) * 2).map(Optional.some) : nil
                guard let pcm else { break }
                DispatchQueue.main.async { self?.received(id, count: count, pcm: pcm, from: process) }
            }
            try? reader.close()
            DispatchQueue.main.async { self?.ended(process) }
        }
    }

    private func received(_ id: UInt32, count: UInt32, pcm: Data?, from source: Process) {
        guard source === process else { return }
        if id == 0 { rate = Int(count); return }
        guard let job = active, job.id == id else { return }
        active = nil
        rest()
        job.done(pcm.flatMap { rate >= 8000 ? Sound(rate: rate, pcm: $0) : nil })
        advance()
    }

    private func ended(_ source: Process) {
        guard source === process else { return }
        quit()
    }

    /// Stops the helper. A request in progress fails, and later ones start a new helper.
    func quit() {
        timer?.cancel()
        let old = process
        process = nil
        try? writer?.close()
        writer = nil
        if let old, old.isRunning { old.terminate() }
        guard let job = active else { return }
        active = nil
        job.done(nil)
        advance()
    }

    private func rest() { wait(idle) { if $0.active == nil { $0.quit() } } }

    private func wait(_ time: Duration, then act: @escaping @MainActor (NaturalVoice) -> Void) {
        timer?.cancel()
        timer = Task { [weak self] in
            try? await Task.sleep(for: time)
            guard !Task.isCancelled, let self else { return }
            act(self)
        }
    }
}
#endif
