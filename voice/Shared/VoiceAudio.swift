import Foundation
import AVFoundation
import Darwin

private struct AudioFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// A conservative energy endpoint for half-duplex turn-taking. The final
/// Mac transcription still runs Silero and Whisper before sending anything.
struct EnergyEndpoint {
    let sampleRate: Double
    private var voiced = 0
    private var quiet = 0
    private(set) var reached = false

    mutating func observe(_ samples: UnsafePointer<Float>, count: Int) {
        guard count > 0, !reached else { return }
        var power: Float = 0
        for index in 0..<count { power += samples[index] * samples[index] }
        if power / Float(count) > 0.000144 {
            voiced += count
            quiet = 0
        } else if voiced >= Int(sampleRate * 0.16) {
            quiet += count
            if quiet >= Int(sampleRate * 0.65) { reached = true }
        }
    }
}

/// One bounded capture. The tap only copies into a preallocated buffer.
public final class CaptureBuffer: @unchecked Sendable {
    let storage: AVAudioPCMBuffer
    private let lock = NSLock()
    private var stopped = false
    private var overflow = false
    private var detector: EnergyEndpoint

    public init?(format: AVAudioFormat) {
        guard format.sampleRate >= 8_000, format.sampleRate <= 192_000,
              format.channelCount > 0, format.channelCount <= 8,
              format.commonFormat == .pcmFormatFloat32, !format.isInterleaved,
              let storage = AVAudioPCMBuffer(pcmFormat: format,
                                                 frameCapacity: AVAudioFrameCount(format.sampleRate * 30)) else { return nil }
        self.storage = storage
        detector = EnergyEndpoint(sampleRate: format.sampleRate)
    }

    public func append(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        defer { lock.unlock() }
        guard !stopped, !overflow else { return }
        guard buffer.format == storage.format,
              buffer.frameLength <= storage.frameCapacity - storage.frameLength,
              let source = buffer.floatChannelData, let destination = storage.floatChannelData else {
            overflow = true
            return
        }
        detector.observe(source[0], count: Int(buffer.frameLength))
        for channel in 0..<Int(storage.format.channelCount) {
            destination[channel].advanced(by: Int(storage.frameLength))
                .update(from: source[channel], count: Int(buffer.frameLength))
        }
        storage.frameLength += buffer.frameLength
    }

    public var endpointReached: Bool {
        lock.lock()
        defer { lock.unlock() }
        return detector.reached
    }

    public func freeze() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        stopped = true
        return !overflow
    }

    public func converted() throws -> Data {
        guard storage.frameLength > 0 else { return Data() }
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000,
                                        channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: storage.format, to: format),
              let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 480_000) else {
            throw AudioFailure(message: "Could not convert microphone audio.")
        }
        var supplied = false
        var error: NSError?
        let result = converter.convert(to: output, error: &error) { _, status in
            if supplied {
                status.pointee = .endOfStream
                return nil
            }
            supplied = true
            status.pointee = .haveData
            return self.storage
        }
        guard result != .error, let data = output.floatChannelData?[0] else {
            throw error ?? AudioFailure(message: "Audio conversion failed.") as NSError
        }
        for index in 0..<Int(output.frameLength) {
            data[index] = max(-1, min(1, data[index]))
        }
        return Data(bytes: data, count: Int(output.frameLength) * 4)
    }
}

@MainActor
public protocol VoiceRecorder: AnyObject {
    func start(automatic: Bool, onEndpoint: @escaping () -> Void, completion: @escaping (Result<String, Error>) -> Void)
    func finish()
    func cancel()
}

#if os(macOS)
/// The pipe stays open across turns. Read available bytes immediately, even
/// when the helper has sent fewer than 4096 bytes and is waiting for more PCM.
struct SpeechEvent: Decodable {
    let v: Int
    let id: String?
    let type: String
    let text: String?
    let error: String?
    var confidence: Double?
}

final class SpeechWorker {
    private let process = Process()
    private let writer: FileHandle
    private let queue = DispatchQueue(label: "local.anees.speech.writer", qos: .userInitiated)
    var running: Bool { process.isRunning }

    init(bundle: URL = Bundle.main.bundleURL,
         receive: @escaping @MainActor (Result<SpeechEvent, Error>) -> Void) throws {
        let input = Pipe(), output = Pipe()
        writer = input.fileHandleForWriting
        _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
        process.executableURL = bundle.appendingPathComponent("Contents/Helpers/QwenSpeech")
        process.currentDirectoryURL = bundle.deletingLastPathComponent()
        process.arguments = ["--stream"]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let reader = output.fileHandleForReading
        DispatchQueue.global(qos: .userInitiated).async {
            defer { try? reader.close() }
            do {
                var buffer = [UInt8](repeating: 0, count: 4096)
                var pending = Data()
                let decoder = JSONDecoder()
                while true {
                    let n = Darwin.read(reader.fileDescriptor, &buffer, buffer.count)
                    if n == -1 && errno == EINTR { continue }
                    guard n > 0 else { throw AudioFailure(message: "The speech worker stopped. Try again.") }
                    pending.append(contentsOf: buffer.prefix(n))
                    guard pending.count < 131072 else { throw AudioFailure(message: "Invalid speech response.") }
                    while let lf = pending.firstIndex(of: 10) {
                        let event = try decoder.decode(SpeechEvent.self, from: pending.prefix(upTo: lf))
                        pending.removeSubrange(...lf)
                        guard event.v == 1 else { throw AudioFailure(message: "Update the speech worker.") }
                        DispatchQueue.main.async { receive(.success(event)) }
                    }
                }
            } catch {
                DispatchQueue.main.async { receive(.failure(error)) }
            }
        }
    }

    func submit(_ job: @escaping (FileHandle) throws -> Void) {
        queue.async { [writer, process] in
            guard process.isRunning else { return }
            do { try job(writer) }
            catch {
                // Unblock the reader, which owns the single failure callback.
                if process.isRunning { process.terminate() }
            }
        }
    }

    func stop() {
        if process.isRunning { process.terminate() }
        queue.async { [writer] in try? writer.close() }
    }
    deinit { stop() }
}

/// Only the serial writer touches the converter and read cursor. Copy the
/// committed prefix under the tap lock, then convert and write off the tap.
final class SpeechStream {
    private let capture: CaptureBuffer
    private let converter: AVAudioConverter
    private let output: AVAudioPCMBuffer
    private var cursor: AVAudioFrameCount = 0
    private let name: String
    private let worker: SpeechWorker

    init(worker: SpeechWorker, capture: CaptureBuffer, id: UUID, automatic: Bool, language: String) throws {
        self.worker = worker
        self.capture = capture
        self.name = id.uuidString
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000,
                                         channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: capture.storage.format, to: format),
              let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16384) else {
            throw AudioFailure(message: "Could not convert microphone audio.")
        }
        self.converter = converter
        self.output = output
        let mode = automatic ? " auto" : ""
        let lang = automatic && ["en", "ar"].contains(language) ? "-" + language : ""
        let command = "start \(name)\(mode)\(lang)\n"
        worker.submit { try $0.write(contentsOf: Data(command.utf8)) }
    }

    func pump(final: Bool = false) {
        worker.submit { [self] writer in
            while true {
                let input = try capture.chunk(from: cursor)
                if let input { cursor += input.frameLength }
                else if !final { return }
                var supplied = false
                var error: NSError?
                let status = converter.convert(to: output, error: &error) { _, flag in
                    if let input, !supplied {
                        supplied = true
                        flag.pointee = .haveData
                        return input
                    }
                    flag.pointee = input == nil ? .endOfStream : .noDataNow
                    return nil
                }
                guard status != .error, let data = output.floatChannelData?[0] else {
                    throw AudioFailure(message: "Audio conversion failed.")
                }
                let frames = Int(output.frameLength)
                if frames > 0 {
                    for i in 0..<frames { data[i] = max(-1, min(1, data[i])) }
                    try writer.write(contentsOf: Data("pcm \(name) \(frames * 4)\n".utf8))
                    try writer.write(contentsOf: Data(bytes: data, count: frames * 4))
                }
                if input == nil {
                    if status == .haveData && frames > 0 { continue }
                    try writer.write(contentsOf: Data("finish \(name)\n".utf8))
                    return
                }
            }
        }
    }
}

private extension CaptureBuffer {
    func chunk(from cursor: AVAudioFrameCount) throws -> AVAudioPCMBuffer? {
        lock.lock()
        let count = min(4096, storage.frameLength - cursor)
        lock.unlock()
        guard count > 0 else { return nil }
        guard let copy = AVAudioPCMBuffer(pcmFormat: storage.format, frameCapacity: count),
              let to = copy.floatChannelData else { throw AudioFailure(message: "Audio buffer unavailable.") }
        lock.lock()
        defer { lock.unlock() }
        guard let from = storage.floatChannelData else { throw AudioFailure(message: "No microphone audio.") }
        for channel in 0..<Int(storage.format.channelCount) {
            to[channel].update(from: from[channel].advanced(by: Int(cursor)), count: Int(count))
        }
        copy.frameLength = count
        return copy
    }
}

@MainActor
final class VoiceAudio: VoiceRecorder, HeardSpeechSource {
    private var heard: HeardSpeech?
    private var completion: ((Result<String, Error>) -> Void)?
    private var onEndpoint: (() -> Void)?
    private var engine: AVAudioEngine?
    private var capture: CaptureBuffer?
    private var worker: SpeechWorker?
    private var stream: SpeechStream?
    private var timer: Task<Void, Never>?
    private var token = UUID()
    private var workerID = UUID()
    private var recordingStartedAt: ContinuousClock.Instant?
    private var endpointAt: ContinuousClock.Instant?
    private var loggedFirstPartial = false
    var language = "auto"
    var onCaption: ((String) -> Void)?

    func start(automatic: Bool, onEndpoint: @escaping () -> Void, completion: @escaping (Result<String, Error>) -> Void) {
        if self.completion != nil { cancel() }
        heard = nil
        self.completion = completion
        self.onEndpoint = onEndpoint
        token = UUID()
        let id = token
        let startSpan = VoiceTelemetry.shared.begin("audio.start")
        recordingStartedAt = nil
        endpointAt = nil
        loggedFirstPartial = false
        Task { [self] in
            let allowed = await AVCaptureDevice.requestAccess(for: .audio)
            guard token == id else { return }
            guard allowed else {
                VoiceTelemetry.shared.end(startSpan, status: "error", meta: ["error": "mic_denied"])
                resolve(.failure(AudioFailure(message: "Microphone access was denied.")))
                return
            }
            let engine = AVAudioEngine()
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            guard let capture = CaptureBuffer(format: format) else {
                VoiceTelemetry.shared.end(startSpan, status: "error", meta: ["error": "invalid_format"])
                resolve(.failure(AudioFailure(message: "Microphone input format is unavailable.")))
                return
            }
            do {
                let wasWarm = worker?.running == true
                if !wasWarm {
                    let workerSpan = VoiceTelemetry.shared.begin("audio.worker_spawn")
                    workerID = UUID()
                    let generation = workerID
                    worker = try SpeechWorker { [weak self] result in
                        guard let self, self.workerID == generation else { return }
                        self.receive(result)
                    }
                    VoiceTelemetry.shared.end(workerSpan, meta: ["cold": "true"])
                }
                guard let worker else { throw AudioFailure(message: "Could not start the speech worker.") }
                stream = try SpeechStream(worker: worker, capture: capture, id: id,
                                          automatic: automatic, language: automatic ? language : "auto")
                self.capture = capture
                self.engine = engine
                input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
                    capture.append(buffer)
                }
                try engine.start()
                recordingStartedAt = .now
                VoiceTelemetry.shared.end(startSpan, meta: [
                    "automatic": automatic ? "true" : "false",
                    "lang": automatic ? language : "auto",
                    "worker_warm": wasWarm ? "true" : "false",
                    "sample_rate": "\(Int(format.sampleRate))"
                ])
                timer = Task { [weak self] in
                    for _ in 0..<1160 {
                        do { try await Task.sleep(nanoseconds: 25_000_000) } catch { return }
                        guard let self, self.token == id, self.capture != nil else { return }
                        self.stream?.pump()
                    }
                    guard let self, self.token == id else { return }
                    if automatic {
                        self.onEndpoint?()
                        self.finish()
                    } else {
                        self.resolve(.failure(AudioFailure(message: "Recording reached the time limit. Try a shorter question.")))
                    }
                }
            } catch { resolve(.failure(error)) }
        }
    }

    private func receive(_ result: Result<SpeechEvent, Error>) {
        switch result {
        case .failure(let error):
            VoiceTelemetry.shared.record(stage: "audio.error", status: "error",
                                         meta: ["error": error.localizedDescription])
            resolve(.failure(error))
        case .success(let event):
            guard completion != nil, event.id == token.uuidString || event.id == nil else { return }
            switch event.type {
            case "endpoint" where capture != nil:
                let speechMs = recordingStartedAt.map { msSince($0) }
                VoiceTelemetry.shared.record(stage: "audio.endpoint", durationMs: speechMs,
                                             meta: ["trigger": "vad"])
                onEndpoint?()
                finish()
            case "partial":
                let text = Self.sanitizeTranscript(event.text ?? "")
                if !loggedFirstPartial && !text.isEmpty {
                    loggedFirstPartial = true
                    VoiceTelemetry.shared.record(stage: "audio.first_partial",
                                                 durationMs: recordingStartedAt.map { msSince($0) },
                                                 meta: ["chars": "\(text.count)"])
                }
                onCaption?(text)
            case "final" where capture == nil:
                let rawText = event.text ?? ""
                let text = Self.sanitizeTranscript(rawText)
                let asrMs = endpointAt.map { msSince($0) }
                let totalMs = recordingStartedAt.map { msSince($0) }
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                var meta: [String: String] = [
                    "chars": "\(trimmed.count)",
                    "words": "\(trimmed.split(whereSeparator: \.isWhitespace).count)",
                    "empty": trimmed.isEmpty ? "true" : "false"
                ]
                if trimmed.count < rawText.trimmingCharacters(in: .whitespacesAndNewlines).count {
                    meta["deduped"] = "true"
                }
                if let confidence = event.confidence { meta["confidence"] = String(format: "%.2f", confidence) }
                if !trimmed.isEmpty { heard = HeardSpeech(text: rawText, confidence: event.confidence) }
                if let totalMs { meta["total_utterance_ms"] = VoiceTelemetry.formatMs(totalMs) }
                VoiceTelemetry.shared.record(stage: "audio.final_transcript", durationMs: asrMs,
                                             status: trimmed.isEmpty ? "miss" : "ok", meta: meta)
                resolve(.success(text))
            case "error":
                let msg = event.error ?? "Speech worker failed."
                VoiceTelemetry.shared.record(stage: "audio.error", status: "error", meta: ["error": msg])
                resolve(.failure(AudioFailure(message: msg)))
            default: break
            }
        }
    }

    func takeHeard() -> HeardSpeech? {
        defer { heard = nil }
        return heard
    }

    private func msSince(_ instant: ContinuousClock.Instant) -> Double {
        let d = instant.duration(to: .now)
        return Double(d.components.seconds) * 1000.0 + Double(d.components.attoseconds) / 1_000_000_000_000_000.0
    }

    func finish() {
        guard let capture, let stream else {
            resolve(.failure(AudioFailure(message: "Recording has not started yet.")))
            return
        }
        if endpointAt == nil { endpointAt = .now }
        timer?.cancel()
        stopCapture()
        guard capture.freeze() else {
            resolve(.failure(AudioFailure(message: "Recording was interrupted or too long. Please try again.")))
            return
        }
        stream.pump(final: true)
        let id = token
        timer = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 15_000_000_000) } catch { return }
            guard let self, self.token == id else { return }
            self.resolve(.failure(AudioFailure(message: "Speech recognition stalled. The worker was stopped. Try again.")))
        }
    }

    private func stopCapture() {
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        engine = nil
        capture = nil
    }

    private func resetTurn() {
        token = UUID()
        timer?.cancel()
        timer = nil
        stopCapture()
        stream = nil
        completion = nil
        onEndpoint = nil
    }

    func cancel() {
        resetTurn()
        heard = nil
        workerID = UUID()
        worker?.stop()
        worker = nil
    }

    private func resolve(_ result: Result<String, Error>) {
        let callback = completion
        if case .failure = result { cancel() } else { resetTurn() }
        callback?(result)
    }

    /// Collapses degenerate Whisper repetition loops (3+ consecutive copies of a short
    /// phrase separated by commas, periods, or spaces, plus any trailing truncated copy)
    /// while leaving normal speech untouched.
    nonisolated static func sanitizeTranscript(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 6 else { return trimmed }

        func normKey(_ s: String) -> String {
            s.lowercased()
                .trimmingCharacters(in: CharacterSet(charactersIn: " \t\n\r.,!?;:؟،؛\"'“”"))
                .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        }

        // 1. Clause/punctuation-delimited repetition (e.g. "Open Outlook, Open Outlook, Open Outlook, Open").
        let clauses = trimmed
            .components(separatedBy: CharacterSet(charactersIn: ",.;:!؟،؛\n"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if clauses.count >= 3 {
            var collapsed: [String] = []
            var changed = false
            var i = 0
            while i < clauses.count {
                let key = normKey(clauses[i])
                let wordCount = key.split(whereSeparator: \.isWhitespace).count
                guard !key.isEmpty, wordCount <= 8 else {
                    collapsed.append(clauses[i])
                    i += 1
                    continue
                }
                var j = i + 1
                while j < clauses.count && normKey(clauses[j]) == key { j += 1 }
                let runLen = j - i
                if runLen >= 3 {
                    changed = true
                    collapsed.append(clauses[i])
                    // Drop an immediately trailing truncated prefix of the same repeated phrase (e.g. ", Open").
                    if j < clauses.count {
                        let tail = normKey(clauses[j])
                        if !tail.isEmpty && key.hasPrefix(tail) { j += 1 }
                    }
                    i = j
                } else {
                    collapsed.append(clauses[i])
                    i += 1
                }
            }
            if changed {
                return collapsed.joined(separator: ", ")
            }
        }

        // 2. Space-delimited n-gram repetition (3+ consecutive copies of a 1..8 word phrase).
        let words = trimmed.split(whereSeparator: \.isWhitespace).map(String.init)
        guard words.count >= 3 else { return trimmed }
        let normWords = words.map(normKey)
        var out: [String] = []
        var changed = false
        var idx = 0
        while idx < words.count {
            var matched = false
            let maxN = min(8, (words.count - idx) / 3)
            if maxN >= 1 {
                for n in 1...maxN {
                    let pattern = normWords[idx..<(idx + n)]
                    guard !pattern.contains("") else { continue }
                    var copies = 1
                    while idx + (copies + 1) * n <= words.count &&
                          normWords[(idx + copies * n)..<(idx + (copies + 1) * n)] == pattern {
                        copies += 1
                    }
                    if copies >= 3 {
                        changed = true
                        out.append(contentsOf: words[idx..<(idx + n)])
                        var nextIdx = idx + copies * n
                        // Drop trailing partial prefix of the repeated n-gram (e.g. trailing "Open").
                        var rem = 0
                        while nextIdx + rem < words.count && rem < n &&
                              normWords[nextIdx + rem] == pattern[pattern.index(pattern.startIndex, offsetBy: rem)] {
                            rem += 1
                        }
                        if nextIdx + rem == words.count {
                            nextIdx += rem
                        }
                        idx = nextIdx
                        matched = true
                        break
                    }
                }
            }
            if !matched {
                out.append(words[idx])
                idx += 1
            }
        }
        return changed ? out.joined(separator: " ") : trimmed
    }
}
#endif
