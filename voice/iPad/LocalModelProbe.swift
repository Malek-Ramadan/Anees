import SwiftUI
import AneesVoiceKit
import UniformTypeIdentifiers
import CryptoKit
import Darwin
import AVFoundation
import llama

private let padNativeGate = NSLock()

private struct ProbeError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

private final class ProbeCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    func cancel() { lock.lock(); stopped = true; lock.unlock() }
    var cancelled: Bool { lock.lock(); defer { lock.unlock() }; return stopped }

    func check() throws {
        if cancelled { throw CancellationError() }
        #if !targetEnvironment(simulator)
        if os_proc_available_memory() < 512 * 1024 * 1024 {
            throw ProbeError(message: "The iPad has insufficient available process memory.")
        }
        #endif
    }
}

// The experimental mobile loader uses the pinned llama.cpp implementation.
// A profile is eligible only after its exact file set passes the device probe.
private struct LocalPart {
    let size: Int
    let hash: String
}
private struct LocalArtifact {
    let id: String
    let parts: [LocalPart]
    var qwen: Bool { id.hasPrefix("qwen.") }
    static let muse = [
        LocalArtifact(id: "muse.iq2", parts: [.init(size: 8_713_868_064, hash: "f062439ec2f0f8e18610e9c56679248ec0d06b69db8d2c0beb8d7f4cf1b52d4f")]),
        LocalArtifact(id: "muse.iq3", parts: [.init(size: 12_524_101_920, hash: "5431a57d341ec16fa2a53b8388a45ff741292be770d4913e3ddbbf3b93b227e3")]),
        LocalArtifact(id: "muse.q4", parts: [.init(size: 16_935_315_776, hash: "0e9c64737b4d660a0e7399714792e7a2f55d75fef205e7354e6deec5136feb5e")])
    ]
    static let qwenQ4 = LocalArtifact(id: "qwen.q4", parts: [
        .init(size: 10_948_032, hash: "3541f3a49fa532033534566924d059f408365636fb0bb7e43743e3a1868e972c"),
        .init(size: 27_989_660_224, hash: "5adee87dac6970b651dae0221d822f8ffbe99f3dbd49b9f654c750ae091a0634"),
        .init(size: 4_897_230_240, hash: "70d8ede707bb6c36bdd91c3d728b76378e61a991177cdcc7b65bee70dde5f5e7")
    ])
    static let iq2 = LocalPart(size: 13_576_174_848, hash: "653065a213236b4a04a3013879b70f123925a9aa25683d35cc615df646549d0c")
    static let iq3 = LocalPart(size: 16_092_757_248, hash: "580dfd60c4d23afb0811d50f913b573b1c79f356799e7e43eb37f5bb66aea719")
    static let compactPLE = LocalPart(size: 11_822_289_472, hash: "3611e0719be9874560077117bd4d3ca9cb0ccda7f2c4ccb3e105bae50e5705d8")
    static let fullPLE = LocalPart(size: 27_989_660_224, hash: "922b950dbbd357f988090025a32fc07706523d5a206bc86c6e06fa181a6b1f13")
    static let choices = muse + [qwenQ4,
        LocalArtifact(id: "qwen.iq2", parts: [iq2, compactPLE]),
        LocalArtifact(id: "qwen.iq2", parts: [iq2, fullPLE]),
        LocalArtifact(id: "qwen.iq3", parts: [iq3, compactPLE]),
        LocalArtifact(id: "qwen.iq3", parts: [iq3, fullPLE])
    ]
}

private enum NativeModelProbe {
    struct Answer {
        let text: String
        let tokens: Data
        let id: String
        let truncated: Bool
    }

    static func run(urls: [URL], cancellation: ProbeCancellation,
                    question: String = "Answer with one number. What is seven plus five?",
                    prior: Data = Data(), capacity: UInt32 = 512, limit: Int = 32) throws -> Answer {
        #if targetEnvironment(simulator)
        throw ProbeError(message: "Native weight qualification requires a physical iPad.")
        #else
        guard padNativeGate.try() else { throw ProbeError(message: "The iPad model worker is still busy.") }
        defer { padNativeGate.unlock() }
        let scopes = urls.map { $0.startAccessingSecurityScopedResource() }
        defer { for (i, url) in urls.enumerated() where scopes[i] { url.stopAccessingSecurityScopedResource() } }
        var files: [Int: URL] = [:]
        for url in urls {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard values.isRegularFile == true, let size = values.fileSize, files[size] == nil else {
                throw ProbeError(message: "Select one complete model file set.")
            }
            files[size] = url
        }
        guard let artifact = LocalArtifact.choices.first(where: { profile in
            profile.parts.count == files.count && profile.parts.allSatisfy { files[$0.size] != nil }
        }) else {
            throw ProbeError(message: "Select one Muse GGUF, three Qwen Q4 shards, or an IQ core and PLE.")
        }
        let minimumPhysical = (artifact.qwen ? 11 : 7) * 1024 * 1024 * 1024
        guard ProcessInfo.processInfo.physicalMemory >= UInt64(minimumPhysical),
              os_proc_available_memory() >= 1536 * 1024 * 1024 else {
            throw ProbeError(message: "This iPad lacks the headroom for the experimental model test.")
        }
        let ordered = try artifact.parts.map { part -> URL in
            guard let url = files[part.size] else { throw ProbeError(message: "Missing model file.") }
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            var hash = SHA256()
            while let bytes = try file.read(upToCount: 1024 * 1024), !bytes.isEmpty {
                try cancellation.check()
                hash.update(data: bytes)
            }
            guard hash.finalize().map({ String(format: "%02x", $0) }).joined() == part.hash else {
                throw ProbeError(message: "A weight file failed its SHA-256 check.")
            }
            return url
        }

        try cancellation.check()
        llama_backend_init()
        defer { llama_backend_free() }
        var mp = llama_model_default_params()
        mp.n_gpu_layers = 0
        mp.use_extra_bufts = false
        mp.load_mode = LLAMA_LOAD_MODE_MMAP
        mp.lazy_mode = artifact.qwen ? LLAMA_LAZY_MODE_ON : LLAMA_LAZY_MODE_OFF
        let handle = Unmanaged.passUnretained(cancellation).toOpaque()
        mp.progress_callback_user_data = handle
        mp.progress_callback = { _, context in
            guard let context else { return false }
            return (try? Unmanaged<ProbeCancellation>.fromOpaque(context).takeUnretainedValue().check()) != nil
        }
        let loaded: OpaquePointer?
        if ordered.count == 1 {
            loaded = llama_model_load_from_file(ordered[0].path, mp)
        } else {
            let owned = ordered.map { strdup($0.path) }
            defer { for pointer in owned { free(pointer) } }
            guard owned.allSatisfy({ $0 != nil }) else {
                throw ProbeError(message: "Could not allocate model paths.")
            }
            var paths = owned.map { $0.map { UnsafePointer<CChar>($0) } }
            loaded = paths.withUnsafeMutableBufferPointer {
                llama_model_load_from_splits($0.baseAddress, $0.count, mp)
            }
        }
        guard let model = loaded else { throw ProbeError(message: "The native loader failed or stopped.") }
        defer { llama_model_free(model) }
        try cancellation.check()
        let vocabCount = artifact.qwen ? 248320 : 202048
        let ordinaryLimit: Int32 = artifact.qwen ? 248044 : 200000
        let stops: Set<Int32> = artifact.qwen ? [248044, 248046, 248063, 248064, 248065] : [200001, 200007, 200008]
        guard let vocab = llama_model_get_vocab(model), llama_vocab_n_tokens(vocab) == vocabCount else {
            throw ProbeError(message: "Unexpected model vocabulary.")
        }
        if !artifact.qwen && (llama_vocab_bos(vocab) != 200000 || llama_vocab_eos(vocab) != 200001) {
            throw ProbeError(message: "Unexpected Muse special tokens.")
        }
        func encode(_ text: String) throws -> [Int32] {
            var tokens = [Int32](repeating: 0, count: text.utf8.count + 16)
            let count = text.withCString { str in
                llama_tokenize(vocab, str, Int32(text.utf8.count), &tokens, Int32(tokens.count), false, false)
            }
            guard count >= 0, tokens.prefix(Int(count)).allSatisfy({ $0 >= 0 && $0 < ordinaryLimit }) else {
                throw ProbeError(message: "Could not tokenize probe.")
            }
            return Array(tokens.prefix(Int(count)))
        }
        func role(_ name: String) throws -> [Int32] { [200022] + (try encode(name)) + [200023] }
        guard prior.count % 4 == 0, prior.count / 4 < capacity else {
            throw ProbeError(message: "Context is full.")
        }
        var tokens: [Int32] = prior.withUnsafeBytes { raw in
            stride(from: 0, to: raw.count, by: 4).map { raw.loadUnaligned(fromByteOffset: $0, as: Int32.self) }
        }
        guard tokens.allSatisfy({ $0 >= 0 && $0 < vocabCount }) else {
            throw ProbeError(message: "Invalid prior context.")
        }
        let escaped = question.replacingOccurrences(of: "<|", with: "< |")
            .replacingOccurrences(of: "<image>", with: "< image>").replacingOccurrences(of: "<video>", with: "< video>")
        let identity = "You are Anees Voice running locally on an iPad. Answer briefly in the user’s language. You cannot operate apps or search the web."
        if artifact.qwen {
            guard let prompt = AneesQwenMobileTurn(ordered[0].path, question, identity, tokens.isEmpty),
                  prompt.count % 4 == 0 else {
                throw ProbeError(message: "The Qwen tokenizer could not construct the native template.")
            }
            tokens += prompt.withUnsafeBytes { raw in
                stride(from: 0, to: raw.count, by: 4).map { raw.loadUnaligned(fromByteOffset: $0, as: Int32.self) }
            }
        } else {
            if tokens.isEmpty {
                tokens = [200000]
                tokens += try role("system")
                tokens += try encode("You are an open source large language model trained by Meta Superintelligence Labs\n\nKnowledge cutoff: 2026-02-28.\n\n" + identity + "\n\nReasoning strength: 8.\n\nUse the appropriate recipient for each message:\n\n- \"self\": private reasoning and tool planning.\n- \"user\": messages that end the assistant turn.\n\n# Valid recipients: \"self\", \"user\".")
            }
            tokens += [200008]
            tokens += try role("user")
            tokens += try encode(escaped)
            tokens += [200008]
            tokens += try role("assistant to=user")
        }

        var cp = llama_context_default_params()
        guard tokens.count + limit < capacity else { throw ProbeError(message: "Context is full. End the session to start again.") }
        cp.n_ctx = capacity
        cp.n_batch = 8
        cp.n_ubatch = 8
        cp.swa_full = false
        cp.op_offload = false
        cp.abort_callback_data = handle
        cp.abort_callback = { context in
            guard let context else { return true }
            return (try? Unmanaged<ProbeCancellation>.fromOpaque(context).takeUnretainedValue().check()) == nil
        }
        guard let ctx = llama_init_from_model(model, cp) else {
            throw ProbeError(message: "Could not allocate the probe context.")
        }
        defer { llama_free(ctx) }
        guard let batch = llama_batch_ext_init(ctx) else {
            throw ProbeError(message: "Could not allocate the probe batch.")
        }
        defer { llama_batch_ext_free(batch) }
        guard let sampler = llama_sampler_init_greedy() else {
            throw ProbeError(message: "Could not allocate the sampler.")
        }
        defer { llama_sampler_free(sampler) }
        var position: Int32 = 0
        func decode(_ input: ArraySlice<Int32>) throws {
            try cancellation.check()
            llama_batch_ext_clear(batch)
            for (offset, token) in input.enumerated() {
                var pos = position + Int32(offset)
                guard llama_batch_ext_add_token(batch, 0, token) == Int32(offset),
                      llama_batch_ext_set_pos(batch, Int32(offset), &pos),
                      llama_batch_ext_set_output_logits(batch, Int32(offset), offset == input.count - 1) else {
                    throw ProbeError(message: "Could not prepare the probe batch.")
                }
            }
            guard llama_process(ctx, LLAMA_PROCESS_TYPE_DECODE, batch) == 0 else {
                throw ProbeError(message: "Probe decode failed or stopped.")
            }
            position += Int32(input.count)
        }
        for start in stride(from: 0, to: tokens.count, by: 8) {
            try decode(tokens[start..<min(tokens.count, start + 8)])
        }
        var answer = Data()
        var completed = false
        for _ in 0..<limit {
            try cancellation.check()
            guard let logits = llama_get_logits_ith(ctx, -1) else {
                throw ProbeError(message: "No model logits.")
            }
            for id in Int(ordinaryLimit)..<vocabCount where !stops.contains(Int32(id)) {
                logits[id] = -.infinity
            }
            let token = llama_sampler_sample(sampler, ctx, -1)
            if stops.contains(token) { completed = true; break }
            if token >= ordinaryLimit { throw ProbeError(message: "Unexpected control token.") }
            guard token >= 0 else { throw ProbeError(message: "Invalid token.") }
            var bytes = [CChar](repeating: 0, count: 4096)
            let count = llama_token_to_piece(vocab, token, &bytes, 4096, 0, false)
            guard count >= 0 else { throw ProbeError(message: "Token exceeds probe buffer.") }
            answer.append(contentsOf: bytes.prefix(Int(count)).map { UInt8(bitPattern: $0) })
            tokens.append(token)
            try decode([token][...])
        }
        guard let result = String(data: answer, encoding: .utf8), !result.isEmpty else {
            throw ProbeError(message: "The model did not return usable text.")
        }
        let ids = tokens.withUnsafeBytes { Data($0) }
        return Answer(text: result, tokens: ids, id: artifact.id, truncated: !completed)
        #endif
    }
}

@MainActor
private final class PadNativeProvider: NSObject, AneesVoiceProvider {
    let urls: [URL]
    let artifact: String
    private var control: ProbeCancellation?

    init(urls: [URL], artifact: String) {
        self.urls = urls
        self.artifact = artifact
    }

    func unavailableReason(_ model: String, mode: String) -> String? {
        if model != artifact { return "Run the model test for the requested local format first." }
        if mode != "Hybrid" { return "The iPad experimental profile supports Hybrid only." }
        return nil
    }

    func generate(_ text: String, model: String, mode: String, prior: Data,
                  update: @escaping (String) -> Void, done: @escaping (Data?, String?) -> Void) {
        guard control == nil, unavailableReason(model, mode: mode) == nil else {
            done(nil, "The local iPad engine is busy or the profile is unavailable.")
            return
        }
        let control = ProbeCancellation()
        self.control = control
        let urls = self.urls
        Task {
            do {
                let answer = try await Task.detached(priority: .userInitiated) {
                    try NativeModelProbe.run(urls: urls, cancellation: control, question: text, prior: prior, capacity: 2048, limit: 96)
                }.value
                try control.check()
                update(answer.text)
                done(answer.truncated ? nil : answer.tokens, answer.truncated ? "Reply limit reached." : nil)
            } catch { done(nil, error.localizedDescription) }
            self.control = nil
        }
    }

    func cancelGeneration() { control?.cancel() }
}

private enum SpeechProbe {
    static func run(urls: [URL], cancellation: ProbeCancellation) throws -> String {
        #if targetEnvironment(simulator)
        throw ProbeError(message: "Native speech qualification requires a physical iPad.")
        #else
        guard urls.count == 2 else {
            throw ProbeError(message: "Select the Whisper Q5_0 file and a short WAV file.")
        }
        let scopes = urls.map { $0.startAccessingSecurityScopedResource() }
        defer { for (index, url) in urls.enumerated() where scopes[index] { url.stopAccessingSecurityScopedResource() } }
        guard let model = urls.first(where: { (try? $0.resourceValues(forKeys: [.fileSizeKey]))?.fileSize == 574_041_195 }),
              let audio = urls.first(where: { $0 != model && $0.pathExtension.lowercased() == "wav" }) else {
            throw ProbeError(message: "Select the pinned Whisper large-v3-turbo Q5_0 model and a WAV file.")
        }
        try verifyModel(model, cancellation: cancellation)
        let source = try AVAudioFile(forReading: audio)
        let rate = source.processingFormat.sampleRate
        guard rate >= 8000, rate <= 192000, source.processingFormat.channelCount <= 8,
              source.length > 0, Double(source.length) / rate < 30,
              let capture = CaptureBuffer(format: source.processingFormat),
              let input = AVAudioPCMBuffer(pcmFormat: source.processingFormat, frameCapacity: AVAudioFrameCount(source.length)) else {
            throw ProbeError(message: "Select a WAV clip shorter than 30 seconds.")
        }
        try source.read(into: input)
        capture.append(input)
        guard capture.freeze() else { throw ProbeError(message: "Audio exceeds the test limit.") }
        let text = try transcribe(model: model, pcm: capture.converted(), cancellation: cancellation)
        return text.isEmpty ? "Speech probe returned no words." : "Local Whisper probe: " + text
        #endif
    }

    static func verifyModel(_ model: URL, cancellation: ProbeCancellation) throws {
        guard (try model.resourceValues(forKeys: [.fileSizeKey])).fileSize == 574_041_195 else {
            throw ProbeError(message: "Select the pinned Whisper large-v3-turbo Q5_0 model.")
        }
        let file = try FileHandle(forReadingFrom: model)
        defer { try? file.close() }
        var hash = SHA256()
        while let bytes = try file.read(upToCount: 1024 * 1024), !bytes.isEmpty {
            try cancellation.check()
            hash.update(data: bytes)
        }
        guard hash.finalize().map({ String(format: "%02x", $0) }).joined() ==
                "394221709cd5ad1f40c46e6031ca61bce88931e6e088c188294c6d5a55ffa7e2" else {
            throw ProbeError(message: "Whisper file failed its SHA-256 check.")
        }
    }

    static func transcribe(model: URL, pcm: Data, cancellation: ProbeCancellation) throws -> String {
        guard !pcm.isEmpty else { return "" }
        guard padNativeGate.try() else { throw ProbeError(message: "The iPad model worker is still busy.") }
        defer { padNativeGate.unlock() }
        guard pcm.count % 4 == 0, pcm.count <= 1_920_000 else {
            throw ProbeError(message: "Invalid microphone recording.")
        }
        let hasSignal = pcm.withUnsafeBytes { raw in raw.bindMemory(to: Float.self).contains { abs($0) > 0.0001 } }
        guard hasSignal else { return "" }
        try cancellation.check()
        whisper_log_set({ _, _, _ in }, nil)
        var cp = whisper_context_default_params()
        cp.use_gpu = false
        guard let ctx = whisper_init_from_file_with_params(model.path, cp) else {
            throw ProbeError(message: "Could not load Whisper.")
        }
        defer { whisper_free(ctx) }
        var params = whisper_full_default_params(WHISPER_SAMPLING_GREEDY)
        params.n_threads = 4
        params.no_context = true
        params.print_progress = false
        params.print_realtime = false
        params.print_special = false
        params.print_timestamps = false
        params.abort_callback_user_data = Unmanaged.passUnretained(cancellation).toOpaque()
        params.abort_callback = { ptr in
            guard let ptr else { return true }
            return (try? Unmanaged<ProbeCancellation>.fromOpaque(ptr).takeUnretainedValue().check()) == nil
        }
        let outcome = "auto".withCString { language in
            params.language = language
            return pcm.withUnsafeBytes { bytes in
                whisper_full(ctx, params, bytes.bindMemory(to: Float.self).baseAddress, Int32(pcm.count / 4))
            }
        }
        try cancellation.check()
        guard outcome == 0 else { throw ProbeError(message: "Whisper decode failed.") }
        let text = (0..<whisper_full_n_segments(ctx)).compactMap { index in
            guard whisper_full_get_segment_no_speech_prob(ctx, index) <= 0.8 else { return nil }
            return whisper_full_get_segment_text(ctx, index).map { String(cString: $0) }
        }.joined().trimmingCharacters(in: .whitespacesAndNewlines)
        return text
    }
}

@MainActor
private final class PadVoiceAudio: VoiceRecorder {
    private let modelURL: URL
    private var engine: AVAudioEngine?
    private var capture: CaptureBuffer?
    private var completion: ((Result<String, Error>) -> Void)?
    private var control: ProbeCancellation?
    private var timer: Task<Void, Never>?
    private var epoch = UUID()

    init(modelURL: URL) { self.modelURL = modelURL }

    func start(automatic: Bool, onEndpoint: @escaping () -> Void, completion: @escaping (Result<String, Error>) -> Void) {
        cancel()
        self.completion = completion
        let id = epoch
        Task { [weak self] in
            let allowed = await AVAudioApplication.requestRecordPermission()
            guard let self, self.epoch == id else { return }
            guard allowed else { resolve(.failure(ProbeError(message: "Microphone permission denied."))); return }
            do {
                try AVAudioSession.sharedInstance().setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker])
                try AVAudioSession.sharedInstance().setActive(true)
                let engine = AVAudioEngine()
                let input = engine.inputNode
                let format = input.outputFormat(forBus: 0)
                guard let capture = CaptureBuffer(format: format) else {
                    throw ProbeError(message: "Unsupported microphone format.")
                }
                self.engine = engine
                self.capture = capture
                input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in capture.append(buffer) }
                try engine.start()
                timer = Task { [weak self] in
                    for _ in 0..<290 {
                        do { try await Task.sleep(nanoseconds: 100_000_000) } catch { return }
                        guard let self, self.epoch == id else { return }
                        if automatic && capture.endpointReached {
                            onEndpoint()
                            self.finish()
                            return
                        }
                    }
                    self?.resolve(.failure(ProbeError(message: "Recording time limit reached. Try a shorter question.")))
                }
            } catch { resolve(.failure(error)) }
        }
    }

    func finish() {
        guard let capture else {
            resolve(.failure(ProbeError(message: "Microphone has not started.")))
            return
        }
        timer?.cancel()
        stopCapture()
        guard capture.freeze() else {
            resolve(.failure(ProbeError(message: "Recording exceeded the limit.")))
            return
        }
        let url = modelURL
        let control = ProbeCancellation()
        self.control = control
        let id = epoch
        Task {
            let result: Result<String, Error>
            do {
                result = .success(try await Task.detached(priority: .userInitiated) {
                    let scope = url.startAccessingSecurityScopedResource()
                    defer { if scope { url.stopAccessingSecurityScopedResource() } }
                    try SpeechProbe.verifyModel(url, cancellation: control)
                    return try SpeechProbe.transcribe(model: url, pcm: capture.converted(), cancellation: control)
                }.value)
            } catch { result = .failure(error) }
            guard epoch == id else { return }
            resolve(result)
        }
    }

    private func stopCapture() {
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
        }
        engine = nil
        capture = nil
    }

    func cancel() {
        epoch = UUID()
        timer?.cancel()
        timer = nil
        stopCapture()
        control?.cancel()
        control = nil
        completion = nil
    }

    private func resolve(_ result: Result<String, Error>) {
        let callback = completion
        cancel()
        callback?(result)
    }
}

struct LocalModelProbe: View {
    @ObservedObject var session: VoiceSession
    @Binding var probeBusy: Bool
    @State private var qualifiedModel: ([URL], String)?
    @State private var speechInstall = false
    @State private var importing = false
    @State private var speech = false
    @State private var cancellation: ProbeCancellation?
    @State private var result = "Select a complete local model set. Start with Muse IQ2_XS. Qwen is experimental on higher-memory iPads."
    @Environment(\.scenePhase) private var phase

    var body: some View {
        Form {
            Section("Native model test") {
                Text(result)
                #if targetEnvironment(simulator)
                Text("Connect an Apple silicon iPad for a real test.").foregroundStyle(.secondary)
                #else
                Button("Test Muse or Qwen weight set") { speechInstall = false; speech = false; importing = true }.disabled(cancellation != nil || session.busy)
                Button("Select Whisper model and public WAV") { speechInstall = false; speech = true; importing = true }.disabled(cancellation != nil || session.busy)
                Button("Enable microphone with Whisper model") { speechInstall = true; speech = false; importing = true }
                    .disabled(cancellation != nil || session.busy)
                #endif
                if let qualifiedModel {
                    Button("Use tested model for Voice (experimental)") {
                        session.installProvider(PadNativeProvider(urls: qualifiedModel.0, artifact: qualifiedModel.1), model: qualifiedModel.1)
                        result = "Selected " + qualifiedModel.1 + ". Return to the Voice tab."
                    }.disabled(session.busy || cancellation != nil)
                }
                if cancellation != nil {
                    ProgressView()
                    Button("Stop") { cancellation?.cancel() }
                }
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.item], allowsMultipleSelection: !speechInstall) { selection in
            switch selection {
            case .failure(let error): result = error.localizedDescription
            case .success(let urls):
                if !speech && !speechInstall { qualifiedModel = nil }
                let control = ProbeCancellation()
                cancellation = control
                probeBusy = true
                result = "Checking file integrity and available memory…"
                let speechTest = speech
                let install = speechInstall
                Task {
                    do {
                        if install {
                            guard let url = urls.first else { throw ProbeError(message: "Select a Whisper model.") }
                            try await Task.detached(priority: .userInitiated) {
                                let scope = url.startAccessingSecurityScopedResource()
                                defer { if scope { url.stopAccessingSecurityScopedResource() } }
                                try SpeechProbe.verifyModel(url, cancellation: control)
                            }.value
                            try control.check()
                            session.installRecorder(PadVoiceAudio(modelURL: url))
                            result = "Whisper verified. Record a question in the Voice tab after selecting a local or remote model."
                        } else if speechTest {
                            result = try await Task.detached(priority: .userInitiated) { try SpeechProbe.run(urls: urls, cancellation: control) }.value
                        } else {
                            guard !urls.isEmpty else { throw ProbeError(message: "No model files selected.") }
                            let started = ContinuousClock.now
                            let answer = try await Task.detached(priority: .userInitiated) {
                                try NativeModelProbe.run(urls: urls, cancellation: control)
                            }.value
                            guard answer.text.contains("12"), !answer.truncated, !control.cancelled else {
                                throw ProbeError(message: "The model did not complete the expected probe answer.")
                            }
                            result = "Local CPU probe passed in " + started.duration(to: .now).formatted() + ". You may try the model in Voice."
                            qualifiedModel = (urls, answer.id)
                        }
                    } catch { result = error.localizedDescription }
                    cancellation = nil
                    probeBusy = false
                }
            }
        }
        .onChange(of: phase) { _, value in if value != .active { cancellation?.cancel() } }
        .onDisappear { cancellation?.cancel() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            cancellation?.cancel()
        }
    }
}
