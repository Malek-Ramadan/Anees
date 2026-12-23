// Compile alongside the actual Mac audio transport. This test never opens
// the microphone, starts an app, or asks for Accessibility permission.
import Foundation
import AVFoundation

@main @MainActor
struct VoicePipeTest {
    static func main() async throws {
        let args = CommandLine.arguments
        precondition(args.count == 4, "Supply the bundle path and two synthetic command audio files")
        let t0 = ProcessInfo.processInfo.systemUptime
        var events = [SpeechEvent]()
        var error: Error?
        let worker = try SpeechWorker(bundle: URL(fileURLWithPath: args[1], isDirectory: true)) { result in
            switch result {
            case .success(let event): events.append(event)
            case .failure(let issue): error = issue
            }
        }
        defer { worker.stop() }
        func wait(_ type: String, _ id: UUID?) async throws -> SpeechEvent {
            let deadline = ContinuousClock.now.advanced(by: .seconds(15))
            repeat {
                if let error { throw error }
                if let event = events.first(where: { $0.type == "error" }) {
                    fatalError(event.error ?? "Worker error")
                }
                if let found = events.first(where: { $0.id == id?.uuidString && $0.type == type }) { return found }
                try await Task.sleep(for: .milliseconds(10))
            } while ContinuousClock.now < deadline
            fatalError("Timed out waiting for \(type) while helper pipe remained open")
        }
        _ = try await wait("ready", nil)
        for (path, command) in [(args[2], SpokenCommand.openOutlook), (args[3], .showUnread)] {
            let file = try AVAudioFile(forReading: URL(fileURLWithPath: path))
            let format = file.processingFormat
            let capture = CaptureBuffer(format: format)!
            let id = UUID()
            let stream = try SpeechStream(worker: worker, capture: capture, id: id, automatic: true, language: "en")
            _ = try await wait("listening", id)
            if command == .openOutlook { print("Worker ready in \(ProcessInfo.processInfo.systemUptime - t0) s") }
            let chunk = AVAudioFrameCount(format.sampleRate / 20)
            let input = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk)!
            while file.framePosition < file.length {
                try file.read(into: input, frameCount: chunk)
                capture.append(input)
                stream.pump()
                try await Task.sleep(for: .milliseconds(50))
            }
            let tail = ProcessInfo.processInfo.systemUptime
            let quiet = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk)!
            quiet.frameLength = chunk
            for c in 0..<Int(format.channelCount) {
                quiet.floatChannelData![c].update(repeating: 0, count: Int(chunk))
            }
            for _ in 0..<30 {
                if events.contains(where: { $0.id == id.uuidString && $0.type == "endpoint" }) { break }
                capture.append(quiet)
                stream.pump()
                try await Task.sleep(for: .milliseconds(50))
            }
            _ = try await wait("endpoint", id)
            precondition(capture.freeze())
            let start = ProcessInfo.processInfo.systemUptime
            stream.pump(final: true)
            let reply = try await wait("final", id)
            let now = ProcessInfo.processInfo.systemUptime
            precondition(SpokenCommand.parse(reply.text ?? "") == command, "Synthetic command mismatch: \(reply.text ?? "")")
            print("\(command) passed, end of clip to final \(now - tail) s, endpoint to final \(now - start) s")
        }
        let url = URL(fileURLWithPath: "build-native/whisper.cpp-1.9.6/samples/jfk.wav")
        let file = try AVAudioFile(forReading: url)
        let samples = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
        try file.read(into: samples)
        let capture = CaptureBuffer(format: file.processingFormat)!
        let id = UUID()
        let stream = try SpeechStream(worker: worker, capture: capture, id: id, automatic: false, language: "auto")
        capture.append(samples)
        precondition(capture.freeze())
        stream.pump(final: true)
        let reply = try await wait("final", id)
        precondition(reply.text?.lowercased().contains("country") == true)
        precondition(worker.running)
        print("Manual speech passed with the same worker and open pipes")
    }
}
