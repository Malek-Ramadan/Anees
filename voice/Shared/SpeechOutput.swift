import AVFoundation
import NaturalLanguage

/// An installed voice, from Supertonic or from macOS. `AVSpeechSynthesisVoice(language:)` returns the small “compact” voice
/// even when a better one is installed, which is why replies sounded robotic. macOS hides the Siri
/// voices from other apps, so Anees prefers Supertonic, which runs in its own helper program.
struct SpeechVoice: Identifiable, Equatable {
    let id: String
    let name: String
    let language: String
    /// 1 is basic, 2 enhanced, 3 premium and 4 Supertonic.
    let quality: Int
    var isNovelty = false

    var isNatural: Bool { quality >= 2 }
    var isSupertonic: Bool { quality == 4 }
    var label: String {
        if isSupertonic { return "Supertonic \(name) (\(name.hasPrefix("F") ? "female" : "male"))" }
        let region = Locale.current.localizedString(forIdentifier: language) ?? language
        return "\(name), \(region)" + (isNatural ? " (natural)" : " (basic)")
    }

    @MainActor
    static func installed() -> [SpeechVoice] {
        #if os(macOS)
        return NaturalVoice.shared.voices + system()
        #else
        return system()
        #endif
    }

    static func system() -> [SpeechVoice] {
        AVSpeechSynthesisVoice.speechVoices().map {
            var novelty = false
            if #available(macOS 14.0, iOS 17.0, *) { novelty = !$0.voiceTraits.isDisjoint(with: [.isNoveltyVoice, .isPersonalVoice]) }
            return SpeechVoice(id: $0.identifier, name: $0.name, language: $0.language, quality: $0.quality.rawValue, isNovelty: novelty)
        }
    }

    /// Voices worth offering for a language, best first.
    static func choices(_ language: String, from voices: [SpeechVoice]) -> [SpeechVoice] {
        let code = language.prefix(2).lowercased()
        var seen = Set<String>()
        return voices.filter { !$0.isNovelty && $0.language.lowercased().hasPrefix(code) && !$0.id.contains(".eloquence.") && !$0.id.contains(".speech.synthesis.") }
            .sorted { ($0.quality, $1.id.contains(".super-compact.") ? 1 : 0) > ($1.quality, $0.id.contains(".super-compact.") ? 1 : 0) }
            .filter { seen.insert("\($0.name) \($0.language) \($0.quality)").inserted }
    }

    /// The chosen voice, or else the best natural one. Nil means the system default.
    static func pick(_ language: String, preferred: String, from voices: [SpeechVoice], region: String? = nil) -> SpeechVoice? {
        if let chosen = voices.first(where: { $0.id == preferred && $0.language.prefix(2) == language.prefix(2) }) { return chosen }
        let natural = choices(language, from: voices).filter(\.isNatural)
        guard let best = natural.first?.quality else { return nil }
        let top = natural.filter { $0.quality == best }
        return top.first { $0.language == region } ?? top.first
    }

    /// Short English replies with a title in them were sometimes taken for another language.
    static func language(of text: String) -> String {
        let letters = text.unicodeScalars.filter(\.properties.isAlphabetic)
        let arabic = letters.filter { (0x0600...0x06FF).contains($0.value) || (0x0750...0x077F).contains($0.value) }.count
        if arabic * 2 > letters.count { return "ar" }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        guard let (language, confidence) = recognizer.languageHypotheses(withMaximum: 1).first,
              letters.count >= 20, confidence >= 0.8 else { return "en" }
        return language.rawValue
    }
}

/// Speaks replies one after another. The next sentence is prepared while the current one plays.
@MainActor
final class SpeechOutput: NSObject, AVSpeechSynthesizerDelegate, AVAudioPlayerDelegate {
    /// Called when everything queued has been heard.
    var onFinish: () -> Void = {}
    var volume: Float = 1
    var isSpeaking: Bool { !queue.isEmpty }
    /// Sentences spoken by a Mac voice because Supertonic failed.
    private(set) var fallbacks = 0

    private final class Item {
        enum State { case waiting, preparing, ready(AVAudioPlayer), system }
        let text: String
        let language: String
        let voice: SpeechVoice?
        var state: State
        init(_ text: String, _ language: String, _ voice: SpeechVoice?, _ state: State) {
            self.text = text; self.language = language; self.voice = voice; self.state = state
        }
    }
    private var queue: [Item] = []
    private var playing: AnyObject?
    private lazy var synthesizer: AVSpeechSynthesizer = {
        let synthesizer = AVSpeechSynthesizer()
        synthesizer.delegate = self
        return synthesizer
    }()

    #if os(macOS)
    private let natural: NaturalVoice
    init(natural: NaturalVoice = .shared) { self.natural = natural }
    #endif

    /// Loads the voice while the answer is still being written.
    func prepare(_ voice: SpeechVoice?) {
        #if os(macOS)
        if voice?.isSupertonic == true { natural.prepare() }
        #endif
    }

    /// False when the language has no voice at all.
    func speak(_ text: String, language: String, voice: SpeechVoice?) -> Bool {
        #if os(macOS)
        if let voice, voice.isSupertonic {
            // Split first. A full stop inside a number is gone once the number is in words.
            let sentences = SpokenText.sentences(text)
            queue += sentences.map { Item(SpokenText.prepare($0, language: language), language, voice, .waiting) }
            if sentences.isEmpty { queue.append(Item(text, language, voice, .system)) }
            advance()
            return true
        }
        #endif
        guard system(voice, language) != nil else { return false }
        queue.append(Item(text, language, voice, .system))
        advance()
        return true
    }

    func stop() {
        guard !queue.isEmpty else { return }
        queue.removeAll()
        let current = playing
        playing = nil
        if let player = current as? AVAudioPlayer { player.stop() }
        else if current != nil { synthesizer.stopSpeaking(at: .immediate) }
    }

    private func system(_ voice: SpeechVoice?, _ language: String) -> AVSpeechSynthesisVoice? {
        voice.flatMap { $0.isSupertonic ? nil : AVSpeechSynthesisVoice(identifier: $0.id) } ?? AVSpeechSynthesisVoice(language: language)
    }

    private func advance() {
        #if os(macOS)
        let busy = queue.contains { if case .preparing = $0.state { return true } else { return false } }
        if !busy, let item = queue.first(where: { if case .waiting = $0.state { return true } else { return false } }) {
            item.state = .preparing
            natural.request(item.text, language: item.language, voice: item.voice?.name ?? "") { [weak self, weak item] sound in
                guard let self, let item, self.queue.contains(where: { $0 === item }) else { return }
                if let sound, let player = try? AVAudioPlayer(data: sound.wav) {
                    player.delegate = self
                    player.volume = self.volume
                    player.prepareToPlay()
                    item.state = .ready(player)
                } else {
                    self.fallbacks += 1
                    item.state = .system
                }
                self.advance()
            }
        }
        #endif
        guard playing == nil, let item = queue.first else { return }
        switch item.state {
        case .waiting, .preparing: return
        case .ready(let player):
            playing = player
            if !player.play() { playing = nil; item.state = .system; fallbacks += 1; advance() }
        case .system:
            // A language without a Mac voice is skipped. Its text is still on the screen.
            guard let voice = system(item.voice, item.language) else { finished(nil); return }
            let utterance = AVSpeechUtterance(string: item.text)
            utterance.voice = voice
            utterance.volume = volume
            playing = utterance
            synthesizer.speak(utterance)
        }
    }

    private func finished(_ id: ObjectIdentifier?) {
        guard playing.map(ObjectIdentifier.init) == id, !queue.isEmpty else { return }
        playing = nil
        queue.removeFirst()
        if queue.isEmpty { onFinish() } else { advance() }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor in self.finished(id) }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        speechSynthesizer(synthesizer, didFinish: utterance)
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let id = ObjectIdentifier(player)
        Task { @MainActor in self.finished(id) }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        audioPlayerDidFinishPlaying(player, successfully: false)
    }
}
