#if os(macOS)
import AppKit
import AVFoundation
@preconcurrency import ScreenCaptureKit

private struct DesktopFailure: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

/// Adaptive FPS profile for continuous zero-retention capture.
/// Stays low-overhead (2 FPS) when idle, ramping up to 6 FPS during active UI
/// transitions, user speech, or agent actions.
enum AdaptiveCaptureCadence: Equatable {
    case idle
    case active

    var targetFPS: Int32 {
        switch self {
        case .idle: return 2
        case .active: return 6
        }
    }

    var frameInterval: CMTime {
        CMTime(value: 1, timescale: targetFPS)
    }
}

/// One explicit sharing session. No display fallback, snapshots or recording files.
/// All frames and audio buffers remain strictly ephemeral in memory (zero retention).
@MainActor
final class DesktopStream: NSObject {
    private static let editions = ["local.qwen4.m4.chat.q4km", "local.qwen4.m4.chat.streaming"]
    private var stream: SCStream?
    private var output: DesktopOutput?
    private var activeConfig: SCStreamConfiguration?
    private var activeDisplayID: CGDirectDisplayID = kCGNullDirectDisplay
    private var activeDisplayBounds: CGRect = .zero
    private var currentCadence: AdaptiveCaptureCadence = .idle
    private var generation = UUID()
    private var report: (@MainActor (String) -> Void)?
    private var firstFrame: Task<Void, Never>?

    func start(systemAudio: Bool,
               onFrame: @escaping @MainActor (CGImage, CGDirectDisplayID) -> Void,
               onAudio: @escaping @MainActor (AVAudioPCMBuffer) -> Void,
               onError: @escaping @MainActor (String) -> Void) async throws {
        stop()
        try Task.checkCancellation()
        let token = generation
        let id = CGMainDisplayID()
        let bounds = CGDisplayBounds(id)
        guard Self.available(id, bounds) else { throw DesktopFailure("The main display is unavailable.") }
        activeDisplayID = id
        activeDisplayBounds = bounds
        if !CGPreflightScreenCaptureAccess() {
            _ = CGRequestScreenCaptureAccess()
        }
        report = onError
        observeChanges()
        let startSpan = VoiceTelemetry.shared.begin("stream.start")
        var firstFrameSpan: VoiceSpan? = VoiceTelemetry.shared.begin("stream.first_frame")
        do {
            try await withTaskCancellationHandler {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
                try Task.checkCancellation()
                guard token == generation else { throw CancellationError() }
                guard Self.available(id, bounds), let display = content.displays.first(where: { $0.displayID == id })
                else { throw DesktopFailure("The main display changed. Start sharing again.") }

                let pid = ProcessInfo.processInfo.processIdentifier
                let excluded = content.applications.filter {
                    Self.editions.contains($0.bundleIdentifier) || $0.processID == pid
                }
                let protected = Set(excluded.map(\.processID))
                let visibleAneesPIDs = Set(content.windows.compactMap { window -> pid_t? in
                    guard let owner = window.owningApplication else { return nil }
                    return (owner.processID == pid || Self.editions.contains(owner.bundleIdentifier)) ? owner.processID : nil
                })
                guard protected.contains(pid), visibleAneesPIDs.isSubset(of: protected) else {
                    throw DesktopFailure("I couldn’t exclude Anees from screen capture. Close extra Anees windows and try again.")
                }
                let filter = SCContentFilter(display: display, excludingApplications: excluded, exceptingWindows: [])
                let config = try Self.configuration(size: filter.contentRect.size,
                                                    scale: CGFloat(filter.pointPixelScale), systemAudio: systemAudio)
                let receiver = DesktopOutput(audio: systemAudio) { [weak self] batch in
                    guard let self, self.generation == token else { return }
                    if let error = batch.error { self.fail(error); return }
                    guard Self.available(id, bounds) else { self.interrupted(); return }
                    if let image = batch.image {
                        self.firstFrame?.cancel()
                        self.firstFrame = nil
                        if let span = firstFrameSpan {
                            firstFrameSpan = nil
                            VoiceTelemetry.shared.end(span, meta: [
                                "width": "\(image.width)",
                                "height": "\(image.height)"
                            ])
                        }
                        onFrame(image, id)
                    }
                    for buffer in batch.buffers {
                        guard token == self.generation else { return }
                        onAudio(buffer)
                    }
                }
                let capture = SCStream(filter: filter, configuration: config, delegate: receiver)
                try capture.addStreamOutput(receiver, type: .screen,
                                            sampleHandlerQueue: DispatchQueue(label: "anees.desktop.video", qos: .userInitiated))
                if systemAudio {
                    try capture.addStreamOutput(receiver, type: .audio,
                                                sampleHandlerQueue: DispatchQueue(label: "anees.desktop.audio", qos: .userInitiated))
                }
                stream = capture
                output = receiver
                activeConfig = config
                currentCadence = .idle
                try await capture.startCapture()
                VoiceTelemetry.shared.end(startSpan, meta: [
                    "width": "\(config.width)",
                    "height": "\(config.height)",
                    "fps": "\(currentCadence.targetFPS)",
                    "system_audio": systemAudio ? "true" : "false"
                ])
                // A stop requested during startCapture may have arrived too early.
                guard token == generation, !Task.isCancelled else {
                    try? await capture.stopCapture()
                    throw CancellationError()
                }
                guard Self.available(id, bounds) else {
                    throw DesktopFailure("Sharing conditions changed. Start sharing again.")
                }
                firstFrame = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(5)) } catch { return }
                    guard let self, self.generation == token else { return }
                    self.fail("No display frame arrived. Check Screen Recording access and try again.")
                }
                receiver.beginDelivery()
            } onCancel: {
                Task { @MainActor [weak self] in
                    if self?.generation == token { self?.stop() }
                }
            }
        } catch {
            guard token == generation else { throw CancellationError() }
            stop()
            if (error as NSError).domain == SCStreamErrorDomain,
               (error as NSError).code == SCStreamError.userDeclined.rawValue {
                throw DesktopFailure("Allow Anees in System Settings → Privacy & Security → Screen & System Audio Recording, then reopen Anees.")
            }
            throw error
        }
    }

    /// Dynamically adjusts ScreenCaptureKit frame cadence between idle (2 FPS)
    /// and active transition / action mode (6 FPS) without restarting capture.
    func setCadence(_ cadence: AdaptiveCaptureCadence) {
        guard cadence != currentCadence, let stream, let config = activeConfig else { return }
        let previous = currentCadence
        currentCadence = cadence
        config.minimumFrameInterval = cadence.frameInterval
        VoiceTelemetry.shared.record(stage: "stream.cadence", meta: [
            "from_fps": "\(previous.targetFPS)",
            "to_fps": "\(cadence.targetFPS)",
            "mode": cadence == .active ? "active" : "idle"
        ])
        Task {
            try? await stream.updateConfiguration(config)
        }
    }

    func stop() {
        generation = UUID()
        report = nil
        firstFrame?.cancel()
        firstFrame = nil
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        output?.close()
        output = nil
        activeConfig = nil
        activeDisplayID = kCGNullDirectDisplay
        activeDisplayBounds = .zero
        currentCadence = .idle
        stream?.stopCapture(completionHandler: nil)
        stream = nil
    }

    isolated deinit { stop() }

    private func fail(_ message: String) {
        VoiceTelemetry.shared.record(stage: "stream.error", status: "error", meta: ["reason": message])
        let callback = report
        stop()
        callback?(message)
    }

    private static func available(_ id: CGDirectDisplayID, _ bounds: CGRect) -> Bool {
        id != kCGNullDirectDisplay && CGMainDisplayID() == id && CGDisplayIsActive(id) != 0 &&
        CGDisplayIsAsleep(id) == 0 && CGDisplayBounds(id) == bounds && !bounds.isEmpty
    }

    private func observeChanges() {
        NotificationCenter.default.addObserver(self, selector: #selector(screenParametersChanged(_:)),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.screensDidSleepNotification, NSWorkspace.willSleepNotification,
                     NSWorkspace.sessionDidResignActiveNotification] {
            center.addObserver(self, selector: #selector(sessionInterrupted(_:)), name: name, object: nil)
        }
        for name in [NSWorkspace.willLaunchApplicationNotification, NSWorkspace.didLaunchApplicationNotification] {
            center.addObserver(self, selector: #selector(appLaunched(_:)), name: name, object: nil)
        }
    }

    /// Returns `true` only when a `didChangeScreenParametersNotification` represents a real
    /// main-display disconnect, sleep, switch, or resolution change. macOS also fires this
    /// notification during benign app launches (e.g. Metal/color-profile/ProMotion/Dock updates
    /// when opening apps like ItsPaint) while the shared main display and bounds stay identical.
    nonisolated static func shouldStopOnScreenParametersChange(activeID: CGDirectDisplayID,
                                                               activeBounds: CGRect,
                                                               currentMainID: CGDirectDisplayID,
                                                               currentBounds: CGRect,
                                                               isActive: Bool,
                                                               isAsleep: Bool) -> Bool {
        guard activeID != kCGNullDirectDisplay, !activeBounds.isEmpty else { return false }
        guard currentMainID == activeID, isActive, !isAsleep, !currentBounds.isEmpty else { return true }
        return abs(currentBounds.origin.x - activeBounds.origin.x) > 1 ||
            abs(currentBounds.origin.y - activeBounds.origin.y) > 1 ||
            abs(currentBounds.width - activeBounds.width) > 1 ||
            abs(currentBounds.height - activeBounds.height) > 1
    }

    @objc private func appLaunched(_ notification: Notification) {
        if let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
           let bundle = app.bundleIdentifier, Self.editions.contains(bundle) { interrupted() }
    }

    @objc private func screenParametersChanged(_ notification: Notification) {
        let currentMainID = CGMainDisplayID()
        let currentBounds = CGDisplayBounds(activeDisplayID)
        let isActive = CGDisplayIsActive(activeDisplayID) != 0
        let isAsleep = CGDisplayIsAsleep(activeDisplayID) != 0
        if Self.shouldStopOnScreenParametersChange(activeID: activeDisplayID,
                                                   activeBounds: activeDisplayBounds,
                                                   currentMainID: currentMainID,
                                                   currentBounds: currentBounds,
                                                   isActive: isActive,
                                                   isAsleep: isAsleep) {
            interrupted()
        } else {
            VoiceTelemetry.shared.record(stage: "stream.display_params_ignored", status: "ok", meta: [
                "display": "\(activeDisplayID)",
                "bounds": "\(Int(currentBounds.width))x\(Int(currentBounds.height))"
            ])
        }
    }

    @objc private func sessionInterrupted(_ notification: Notification) { interrupted() }

    private func interrupted() {
        fail("Display sharing stopped because the display or session changed. Start sharing again when ready.")
    }

    static func trimAudioQueue(_ buffers: inout [AVAudioPCMBuffer], totalFrames: inout Int,
                               maxFrames: Int = 32_000, maxBuffers: Int = 256) {
        DesktopOutput.trimAudioQueue(&buffers, totalFrames: &totalFrames, maxFrames: maxFrames, maxBuffers: maxBuffers)
    }

    static func shouldIgnoreFrameStatus(_ status: SCFrameStatus, hasImageBuffer: Bool) -> Bool {
        DesktopOutput.shouldIgnoreFrameStatus(status, hasImageBuffer: hasImageBuffer)
    }

    static func configuration(size: CGSize, scale: CGFloat, systemAudio: Bool) throws -> SCStreamConfiguration {
        let edge = max(size.width, size.height)
        guard size.width > 0, size.height > 0, edge.isFinite, scale.isFinite, scale > 0 else {
            throw DesktopFailure("Invalid display size.")
        }
        let factor = min(scale, 1600 / edge)
        let config = SCStreamConfiguration()
        config.width = max(1, Int((size.width * factor).rounded()))
        config.height = max(1, Int((size.height * factor).rounded()))
        config.minimumFrameInterval = AdaptiveCaptureCadence.idle.frameInterval
        config.queueDepth = 3
        config.showsCursor = true
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.colorSpaceName = CGColorSpace.sRGB
        config.captureMicrophone = false
        config.capturesAudio = systemAudio
        config.excludesCurrentProcessAudio = true
        if systemAudio { config.sampleRate = 16_000; config.channelCount = 1 }
        return config
    }
}

/// The stream owns its IOSurfaces and audio lists. Copy them on the sample
/// queues. A busy main actor can retain just one pending image and 1 s of PCM.
private final class DesktopOutput: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    struct Batch {
        var image: CGImage?
        var buffers: [AVAudioPCMBuffer] = []
        var frames = 0
        var error: String?

        mutating func appendAudio(_ pcm: AVAudioPCMBuffer,
                                  maxFrames: Int = DesktopOutput.maxPendingAudioFrames,
                                  maxBuffers: Int = DesktopOutput.maxPendingAudioBuffers) {
            frames += Int(pcm.frameLength)
            buffers.append(pcm)
            while (frames > maxFrames || buffers.count > maxBuffers) && buffers.count > 1 {
                let dropped = buffers.removeFirst()
                frames = max(0, frames - Int(dropped.frameLength))
            }
        }
    }

    private let audio: Bool
    private let deliver: @MainActor @Sendable (Batch) -> Void
    private let lock = NSLock()
    private var pending = Batch()
    private var scheduled = true // hold callbacks until startCapture succeeds
    private var closed = false

    init(audio: Bool, deliver: @escaping @MainActor @Sendable (Batch) -> Void) {
        self.audio = audio
        self.deliver = deliver
    }

    func close() {
        lock.withLock {
            closed = true
            pending = Batch()
        }
    }

    func beginDelivery() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let batch = self.lock.withLock {
                defer { self.pending = Batch(); self.scheduled = false }
                return self.pending
            }
            self.deliver(batch)
        }
    }

    private static let maxPendingAudioFrames = 32_000
    private static let maxPendingAudioBuffers = 256

    /// Bounds pending system-audio PCM in memory by dropping the oldest chunks
    /// when the main actor is briefly busy (e.g., app launch or TTS startup),
    /// rather than tearing down the entire live desktop session.
    static func trimAudioQueue(_ buffers: inout [AVAudioPCMBuffer], totalFrames: inout Int,
                               maxFrames: Int = maxPendingAudioFrames,
                               maxBuffers: Int = maxPendingAudioBuffers) {
        while (totalFrames > maxFrames || buffers.count > maxBuffers) && buffers.count > 1 {
            let dropped = buffers.removeFirst()
            totalFrames = max(0, totalFrames - Int(dropped.frameLength))
        }
    }

    static func shouldIgnoreFrameStatus(_ status: SCFrameStatus, hasImageBuffer: Bool) -> Bool {
        switch status {
        case .idle, .blank, .suspended:
            return true
        case .started:
            return !hasImageBuffer
        case .complete:
            return !hasImageBuffer
        case .stopped:
            return false
        @unknown default:
            return !hasImageBuffer
        }
    }

    private func enqueue(image: CGImage? = nil, pcm: AVAudioPCMBuffer? = nil, error: String? = nil) {
        lock.withLock {
            guard !closed else { return }
            if let error {
                closed = true
                pending = Batch(error: error)
            } else {
                if let image { pending.image = image }
                if let pcm {
                    pending.appendAudio(pcm)
                }
            }
            if !scheduled { scheduled = true; beginDelivery() }
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        enqueue(error: "Display sharing stopped. " + error.localizedDescription)
    }

    func streamDidBecomeInactive(_ stream: SCStream) {
        enqueue(error: "Display sharing is no longer active.")
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard !lock.withLock({ closed }) else { return }
        guard sample.isValid else { enqueue(error: "Display sharing was interrupted."); return }
        switch type {
        case .screen:
            guard let rows = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
                  let raw = rows.first?[.status] as? Int, let status = SCFrameStatus(rawValue: raw)
            else { return }
            if Self.shouldIgnoreFrameStatus(status, hasImageBuffer: sample.imageBuffer != nil) {
                return // preserve the last complete desktop frame across idle/blank/suspended transitions
            }
            guard status == .complete || status == .started,
                  let pixels = sample.imageBuffer, let image = Self.copyImage(pixels)
            else { enqueue(error: "The shared display stopped or went blank."); return }
            enqueue(image: image)
        case .audio:
            guard audio, sample.numSamples > 0 else { return }
            guard let pcm = Self.copyAudio(sample) else {
                enqueue(error: "Unsupported system audio format. Try sharing without audio.")
                return
            }
            enqueue(pcm: pcm)
        default: break
        }
    }

    static func copyImage(_ pixels: CVPixelBuffer) -> CGImage? {
        let width = CVPixelBufferGetWidth(pixels), height = CVPixelBufferGetHeight(pixels)
        let stride = CVPixelBufferGetBytesPerRow(pixels)
        guard (1...1600).contains(width), (1...1600).contains(height), (width * 4...16384).contains(stride),
              CVPixelBufferGetPixelFormatType(pixels) == kCVPixelFormatType_32BGRA,
              CVPixelBufferLockBaseAddress(pixels, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
        guard let bytes = CVPixelBufferGetBaseAddress(pixels),
              let data = CGDataProvider(data: Data(bytes: bytes, count: stride * height) as CFData),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let info = CGBitmapInfo.byteOrder32Little.union(CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue))
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: stride, space: space, bitmapInfo: info, provider: data,
                       decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    static func copyAudio(_ sample: CMSampleBuffer) -> AVAudioPCMBuffer? {
        guard let source = sample.formatDescription?.audioStreamBasicDescription,
              source.mFormatID == kAudioFormatLinearPCM, source.mFormatFlags & kAudioFormatFlagIsFloat != 0,
              source.mSampleRate == 16_000, source.mChannelsPerFrame == 1, source.mBytesPerFrame == 4,
              (1...16_000).contains(sample.numSamples),
              let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1),
              let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(sample.numSamples))
        else { return nil }
        pcm.frameLength = pcm.frameCapacity
        do { try sample.copyPCMData(fromRange: 0..<sample.numSamples, into: pcm.mutableAudioBufferList) }
        catch { return nil }
        return pcm
    }
}
#endif
