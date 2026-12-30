import Foundation
import SwiftUI
import os
#if os(macOS)
import AppKit
#endif

// MARK: - Structured Pipeline Metric Event

public struct VoiceMetricEvent: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public let ts: String
    public let monoMs: Int64
    public let turnId: String?
    public let step: Int?
    public let stage: String
    public let durationMs: Double?
    public let status: String
    public let meta: [String: String]

    public init(id: UUID = UUID(), ts: String, monoMs: Int64, turnId: String?, step: Int?,
                stage: String, durationMs: Double?, status: String, meta: [String: String]) {
        self.id = id
        self.ts = ts
        self.monoMs = monoMs
        self.turnId = turnId
        self.step = step
        self.stage = stage
        self.durationMs = durationMs
        self.status = status
        self.meta = meta
    }
}

public struct VoiceStageStats: Identifiable, Equatable, Sendable {
    public var id: String { stage }
    public let stage: String
    public let count: Int
    public let lastMs: Double
    public let avgMs: Double
    public let p50Ms: Double
    public let p95Ms: Double
    public let maxMs: Double
}

public struct VoiceStepLog: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public let step: Int
    public let action: String
    public let thought: String
    public let result: String
    public let status: String
    public let durationMs: Double
    public let breakdown: String

    public init(id: UUID = UUID(), step: Int, action: String, thought: String, result: String,
                status: String, durationMs: Double, breakdown: String = "") {
        self.id = id
        self.step = step
        self.action = action
        self.thought = thought
        self.result = result
        self.status = status
        self.durationMs = durationMs
        self.breakdown = breakdown
    }
}

public struct VoiceCommandLog: Codable, Identifiable, Equatable, Sendable {
    public let id: String // matches turnId
    public let ts: String
    public let command: String
    public let source: String
    public var route: String
    public var model: String
    public var mode: String
    public var outcome: String
    public var totalMs: Double?
    public var steps: [VoiceStepLog]
}

/// High-precision monotonic span timer backed by `ContinuousClock`.
public struct VoiceSpan: Sendable {
    public let stage: String
    public let turnId: String?
    public let step: Int?
    public let startedAt: ContinuousClock.Instant

    public init(stage: String, turnId: String? = nil, step: Int? = nil) {
        self.stage = stage
        self.turnId = turnId
        self.step = step
        self.startedAt = .now
    }

    public var elapsedMs: Double {
        let d = startedAt.duration(to: .now)
        return Double(d.components.seconds) * 1000.0 + Double(d.components.attoseconds) / 1_000_000_000_000_000.0
    }
}

/// Accumulates per-stage durations within a single end-to-end voice/co-pilot turn.
public final class VoiceTurnMetrics {
    public let turnId: String
    public let source: String
    public let startedAt: ContinuousClock.Instant
    public var route: String = "unknown"
    public var steps: Int = 0
    public var asrMs: Double = 0
    public var axMs: Double = 0
    public var ocrMs: Double = 0
    public var pixelResizeMs: Double = 0
    public var visionProjectMs: Double = 0
    public var firstTokenMs: Double?
    public var modelTotalMs: Double = 0
    public var safetyMs: Double = 0
    public var reviewMs: Double = 0
    public var actionMs: Double = 0
    public var postFrameWaitMs: Double = 0
    public var firstTtsMs: Double?

    public init(turnId: String = String(UUID().uuidString.prefix(8)).lowercased(), source: String) {
        self.turnId = turnId
        self.source = source
        self.startedAt = .now
    }

    public var totalElapsedMs: Double {
        let d = startedAt.duration(to: .now)
        return Double(d.components.seconds) * 1000.0 + Double(d.components.attoseconds) / 1_000_000_000_000_000.0
    }

    public func summaryMeta(outcome: String) -> [String: String] {
        var meta: [String: String] = [
            "source": source,
            "route": route,
            "steps": "\(steps)",
            "outcome": outcome
        ]
        if asrMs > 0 { meta["asr_ms"] = VoiceTelemetry.formatMs(asrMs) }
        if axMs > 0 { meta["ax_ms"] = VoiceTelemetry.formatMs(axMs) }
        if ocrMs > 0 { meta["ocr_ms"] = VoiceTelemetry.formatMs(ocrMs) }
        if pixelResizeMs > 0 { meta["resize_ms"] = VoiceTelemetry.formatMs(pixelResizeMs) }
        if visionProjectMs > 0 { meta["vision_ms"] = VoiceTelemetry.formatMs(visionProjectMs) }
        if let firstTokenMs { meta["ttft_ms"] = VoiceTelemetry.formatMs(firstTokenMs) }
        if modelTotalMs > 0 { meta["model_ms"] = VoiceTelemetry.formatMs(modelTotalMs) }
        if safetyMs > 0 { meta["safety_ms"] = VoiceTelemetry.formatMs(safetyMs) }
        if reviewMs > 0 { meta["review_ms"] = VoiceTelemetry.formatMs(reviewMs) }
        if actionMs > 0 { meta["action_ms"] = VoiceTelemetry.formatMs(actionMs) }
        if postFrameWaitMs > 0 { meta["post_frame_ms"] = VoiceTelemetry.formatMs(postFrameWaitMs) }
        if let firstTtsMs { meta["first_tts_ms"] = VoiceTelemetry.formatMs(firstTtsMs) }
        return meta
    }
}

// MARK: - Rotating Owner-Only JSONL File Sink

private final class TelemetryFileWriter: @unchecked Sendable {
    private let queue = DispatchQueue(label: "local.anees.voice.telemetry.io", qos: .utility)
    private let encoder: JSONEncoder = {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        return enc
    }()
    private let maxBytes: UInt64 = 5 * 1024 * 1024 // 5 MiB rotation cap
    private var fileURL: URL

    init(fileURL: URL) {
        self.fileURL = fileURL
    }

    func setFileURL(_ url: URL) {
        queue.async { self.fileURL = url }
    }

    func append(_ event: VoiceMetricEvent) {
        queue.async { [self] in
            guard var line = try? encoder.encode(event) else { return }
            line.append(0x0A) // newline
            let dir = fileURL.deletingLastPathComponent()
            let fm = FileManager.default
            if !fm.fileExists(atPath: dir.path) {
                try? fm.createDirectory(at: dir, withIntermediateDirectories: true,
                                        attributes: [.posixPermissions: 0o700])
            }
            if let attrs = try? fm.attributesOfItem(atPath: fileURL.path),
               let size = attrs[.size] as? UInt64, size >= maxBytes {
                let backup = fileURL.deletingPathExtension().appendingPathExtension("1.jsonl")
                try? fm.removeItem(at: backup)
                try? fm.moveItem(at: fileURL, to: backup)
            }
            let path = fileURL.path
            let fd = open(path, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC | O_NOFOLLOW, 0o600)
            guard fd >= 0 else { return }
            defer { close(fd) }
            line.withUnsafeBytes { raw in
                guard let ptr = raw.baseAddress else { return }
                var written = 0
                while written < line.count {
                    let n = Darwin.write(fd, ptr.advanced(by: written), line.count - written)
                    if n <= 0 { break }
                    written += n
                }
            }
        }
    }

    func clear() {
        queue.async { [self] in
            try? FileManager.default.removeItem(at: fileURL)
        }
    }

    func flushSync() {
        queue.sync {}
    }
}

// MARK: - Main Pipeline Telemetry Coordinator

/// Comprehensive structured logger and timing tracker for the entire Anees
/// Voice & Co-Pilot pipeline. Writes zero raw media (no images or PCM audio).
@MainActor
public final class VoiceTelemetry: ObservableObject {
    public static let shared = VoiceTelemetry()

    public static var defaultLogFileURL: URL {
        #if os(macOS)
        let base = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/Anees", isDirectory: true)
        #else
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        #endif
        return base.appendingPathComponent("voice-pipeline.jsonl")
    }

    private let logger = Logger(subsystem: "local.anees.voice", category: "pipeline")
    private let writer: TelemetryFileWriter
    private let maxRingCount = 400
    private let maxCommandCount = 40
    private let maxSamplesPerStage = 200
    private var samplesByStage: [String: [Double]] = [:]
    private let isoFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    /// Active turn ID automatically attached to native C++ bridge events when
    /// the bridge does not pass an explicit turn ID.
    public var activeTurnId: String?
    public var activeStep: Int?

    /// Controls JSONL persistence to `logFileURL`. Disabled automatically in XCTest runs
    /// unless overridden by a test instance with a custom temp path.
    @Published public var fileLoggingEnabled: Bool
    public let logFileURL: URL

    @Published public private(set) var recentEvents: [VoiceMetricEvent] = []
    @Published public private(set) var stageStats: [VoiceStageStats] = []
    @Published public private(set) var commandHistory: [VoiceCommandLog] = []

    /// The step being carried out now. It stays here until its summary is logged, so a command
    /// that ends early still records what it was doing.
    private struct OpenStep {
        let turnId: String, step: Int, action: String, thought: String
        let span: VoiceSpan
        var result: String?
    }
    private var openStep: OpenStep?

    private var restoredPrevious = false

    public init(logFileURL: URL? = nil, fileLoggingEnabled: Bool? = nil) {
        let isTesting = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        // Tests clear the shared log, which must never be the one from real sessions.
        let url = logFileURL ?? (isTesting
            ? FileManager.default.temporaryDirectory.appendingPathComponent("anees-test-voice-pipeline.jsonl")
            : Self.defaultLogFileURL)
        self.logFileURL = url
        self.writer = TelemetryFileWriter(fileURL: url)
        self.fileLoggingEnabled = fileLoggingEnabled ?? !isTesting
    }

    public nonisolated static func formatMs(_ ms: Double) -> String {
        String(format: "%.1f", ms)
    }

    public func begin(_ stage: String, turnId: String? = nil, step: Int? = nil) -> VoiceSpan {
        VoiceSpan(stage: stage, turnId: turnId ?? activeTurnId, step: step ?? activeStep)
    }

    @discardableResult
    public func end(_ span: VoiceSpan, status: String = "ok", meta: [String: String] = [:]) -> Double {
        let ms = span.elapsedMs
        record(stage: span.stage, durationMs: ms, status: status, turnId: span.turnId, step: span.step, meta: meta)
        return ms
    }

    public func record(stage: String, durationMs: Double? = nil, status: String = "ok",
                       turnId: String? = nil, step: Int? = nil, meta: [String: String] = [:]) {
        let effectiveTurn = turnId ?? activeTurnId
        let effectiveStep = step ?? activeStep
        let sanitizedMeta = Self.sanitize(meta)
        let roundedMs = durationMs.map { (($0 * 10.0).rounded()) / 10.0 }
        let monoMs = Int64((ProcessInfo.processInfo.systemUptime * 1000.0).rounded())
        let event = VoiceMetricEvent(
            ts: isoFormatter.string(from: Date()),
            monoMs: monoMs,
            turnId: effectiveTurn,
            step: effectiveStep,
            stage: stage,
            durationMs: roundedMs,
            status: status,
            meta: sanitizedMeta
        )

        recentEvents.append(event)
        if recentEvents.count > maxRingCount {
            recentEvents.removeFirst(recentEvents.count - maxRingCount)
        }

        if let ms = roundedMs {
            var list = samplesByStage[stage, default: []]
            list.append(ms)
            if list.count > maxSamplesPerStage {
                list.removeFirst(list.count - maxSamplesPerStage)
            }
            samplesByStage[stage] = list
            recomputeStats()
        }

        emitUnifiedLog(event)
        if fileLoggingEnabled {
            writer.append(event)
        }
    }

    public func flushFile() {
        writer.flushSync()
    }

    /// Shows commands from before this launch, so the inspector is not empty after a crash or restart.
    public func restorePreviousSession() async {
        guard fileLoggingEnabled, !restoredPrevious else { return }
        restoredPrevious = true
        let url = logFileURL, writer = writer
        let saved = await Task.detached(priority: .userInitiated) {
            writer.flushSync()
            return Self.readTail(of: url)
        }.value
        let liveEvents = Set(recentEvents.map(\.id)), liveCommands = Set(commandHistory.map(\.id))
        recentEvents = Array((saved.filter { !liveEvents.contains($0.id) } + recentEvents).suffix(maxRingCount))
        commandHistory = Array((Self.commands(from: saved).filter { !liveCommands.contains($0.id) } + commandHistory).suffix(maxCommandCount))
    }

    /// The last 1 MiB of the log. A partial first line and any damaged line are skipped.
    private nonisolated static func readTail(of url: URL) -> [VoiceMetricEvent] {
        guard let file = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? file.close() }
        guard let size = try? file.seekToEnd() else { return [] }
        try? file.seek(toOffset: size > 1 << 20 ? size - 1 << 20 : 0)
        guard let data = try? file.readToEnd() else { return [] }
        let decoder = JSONDecoder()
        return data.split(separator: 0x0A).compactMap { try? decoder.decode(VoiceMetricEvent.self, from: Data($0)) }
    }

    private static func commands(from events: [VoiceMetricEvent]) -> [VoiceCommandLog] {
        var result: [VoiceCommandLog] = []
        for event in events {
            guard let turn = event.turnId else { continue }
            let meta = event.meta
            if event.stage == "turn.start" {
                // Without a turn.summary the app closed or crashed during this command.
                result.append(VoiceCommandLog(id: turn, ts: event.ts, command: meta["command"] ?? "", source: meta["source"] ?? "",
                                              route: "pending", model: meta["model"] ?? "", mode: meta["mode"] ?? "",
                                              outcome: "Interrupted", totalMs: nil, steps: []))
                continue
            }
            guard let index = result.lastIndex(where: { $0.id == turn }) else { continue }
            switch event.stage {
            case "route.dispatch":
                result[index].route = meta["route"] ?? result[index].route
            case "step.summary":
                result[index].steps.append(VoiceStepLog(
                    step: event.step ?? 0, action: meta["action"] ?? "", thought: meta["thought"] ?? "",
                    result: meta["result"] ?? "", status: event.status, durationMs: event.durationMs ?? 0,
                    breakdown: breakdown(meta)))
            case "turn.summary":
                result[index].route = meta["route"] ?? result[index].route
                result[index].outcome = meta["outcome"] ?? event.status
                result[index].totalMs = event.durationMs
            default: break
            }
        }
        return result
    }

    private static func breakdown(_ meta: [String: String]) -> String {
        ["ax_ms", "ocr_ms", "vision_ms", "ttft_ms", "model_ms", "review_ms", "action_ms", "post_frame_ms"]
            .compactMap { key in meta[key].map { "\(key)=\($0)" } }.joined(separator: " ")
    }

    public func clear() {
        openStep = nil
        recentEvents.removeAll()
        samplesByStage.removeAll()
        stageStats.removeAll()
        commandHistory.removeAll()
        writer.clear()
    }

    public func beginCommand(turnId: String, command: String, source: String, model: String, mode: String) {
        let trimmed = String(command.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200))
        let entry = VoiceCommandLog(
            id: turnId,
            ts: isoFormatter.string(from: Date()),
            command: trimmed,
            source: source,
            route: "pending",
            model: model,
            mode: mode,
            outcome: "Running…",
            totalMs: nil,
            steps: []
        )
        commandHistory.append(entry)
        if commandHistory.count > maxCommandCount {
            commandHistory.removeFirst(commandHistory.count - maxCommandCount)
        }
        record(stage: "turn.start", turnId: turnId, step: nil, meta: [
            "command": trimmed,
            "source": source,
            "model": model,
            "mode": mode
        ])
    }

    public func updateCommandRoute(turnId: String, route: String) {
        guard let idx = commandHistory.lastIndex(where: { $0.id == turnId }) else { return }
        commandHistory[idx].route = route
    }

    public func beginStep(turnId: String, step: Int, action: String, thought: String) {
        openStep = OpenStep(turnId: turnId, step: step, action: action, thought: thought,
                            span: VoiceSpan(stage: "step.summary", turnId: turnId, step: step))
    }

    /// The action returned, but its on-screen check and summary are still to come.
    public func stepReturned(turnId: String, step: Int, result: String) {
        guard openStep?.turnId == turnId, openStep?.step == step else { return }
        openStep?.result = result
    }

    /// Logs a step the command left without a summary because it was paused, stopped or replaced.
    public func closeOpenStep(turnId: String, outcome: String) {
        guard let open = openStep, open.turnId == turnId else { return }
        recordStepSummary(turnId: turnId, step: open.step, action: open.action, thought: open.thought,
                          result: open.result.map { "\(outcome) after: \($0)" } ?? outcome,
                          status: "cancelled", durationMs: open.span.elapsedMs)
    }

    public func recordStepSummary(turnId: String, step: Int, action: String, thought: String,
                                  result: String, status: String, durationMs: Double,
                                  meta: [String: String] = [:]) {
        if openStep?.turnId == turnId, openStep?.step == step { openStep = nil }
        let rounded = ((durationMs * 10.0).rounded()) / 10.0
        var fullMeta = meta
        fullMeta["action"] = String(action.prefix(100))
        if !thought.isEmpty { fullMeta["thought"] = String(thought.prefix(100)) }
        fullMeta["result"] = String(result.prefix(100))
        record(stage: "step.summary", durationMs: rounded, status: status, turnId: turnId, step: step, meta: fullMeta)

        let stepLog = VoiceStepLog(
            step: step,
            action: String(action.prefix(100)),
            thought: String(thought.prefix(100)),
            result: String(result.prefix(100)),
            status: status,
            durationMs: rounded,
            breakdown: Self.breakdown(meta)
        )
        if let idx = commandHistory.lastIndex(where: { $0.id == turnId }) {
            commandHistory[idx].steps.append(stepLog)
        }
    }

    public func finishCommand(turnId: String, route: String, outcome: String, totalMs: Double) {
        guard let idx = commandHistory.lastIndex(where: { $0.id == turnId }) else { return }
        commandHistory[idx].route = route
        commandHistory[idx].outcome = outcome
        commandHistory[idx].totalMs = ((totalMs * 10.0).rounded()) / 10.0
    }

    public func stats(for stage: String) -> VoiceStageStats? {
        stageStats.first { $0.stage == stage }
    }

    /// Generates a concise human-readable timing report (p50/p95/max + last 25 events)
    /// for quick copy-paste debugging and optimization analysis.
    public func diagnosticReport() -> String {
        var lines = [
            "Anees Voice & Co-Pilot Pipeline Telemetry",
            "Log file: \(logFileURL.path) (\(fileLoggingEnabled ? "enabled" : "disabled"))",
            ""
        ]
        if !commandHistory.isEmpty {
            lines.append("Commands & Step Breakdown:")
            for cmd in commandHistory {
                let total = cmd.totalMs.map { String(format: "%.1fms", $0) } ?? "running"
                lines.append("  [\(cmd.id)] \"\(cmd.command)\" (\(cmd.source) · route=\(cmd.route) · \(cmd.model)/\(cmd.mode) · \(cmd.steps.count) steps · \(total) · \(cmd.outcome))")
                for s in cmd.steps {
                    let extra = s.breakdown.isEmpty ? "" : " (\(s.breakdown))"
                    lines.append(String(format: "    s%-2d %7.1fms [%-7s] %@ -> %@%@",
                                        s.step, s.durationMs, (s.status as NSString).utf8String ?? "",
                                        s.action, s.result, extra))
                }
            }
            lines.append("")
        }
        if stageStats.isEmpty {
            lines.append("No timed stages recorded yet.")
        } else {
            lines.append("Stage Latency Summary (ms):")
            for s in stageStats {
                lines.append(String(format: "  %-28s n=%-3d  p50=%6.1f  p95=%6.1f  avg=%6.1f  max=%6.1f  last=%6.1f",
                                    (s.stage as NSString).utf8String ?? "", s.count,
                                    s.p50Ms, s.p95Ms, s.avgMs, s.maxMs, s.lastMs))
            }
        }
        lines.append("")
        lines.append("Recent Events (last \(min(25, recentEvents.count))):")
        for ev in recentEvents.suffix(25) {
            let turnTag = ev.turnId.map { "[\($0)]" } ?? "[-]"
            let stepTag = ev.step.map { " s\($0)" } ?? ""
            let durTag = ev.durationMs.map { String(format: " %.1fms", $0) } ?? ""
            let metaText = ev.meta.keys.sorted().map { "\($0)=\(ev.meta[$0] ?? "")" }.joined(separator: " ")
            lines.append("  \(ev.ts) \(turnTag)\(stepTag) \(ev.stage)\(durTag) [\(ev.status)] \(metaText)")
        }
        return lines.joined(separator: "\n")
    }

    private func emitUnifiedLog(_ event: VoiceMetricEvent) {
        let dur = event.durationMs.map { String(format: "%.1fms", $0) } ?? "-"
        let turn = event.turnId ?? "-"
        let step = event.step.map { "\($0)" } ?? "-"
        let pairs = event.meta.keys.sorted().map { "\($0)=\(event.meta[$0] ?? "")" }.joined(separator: " ")
        if event.status == "error" {
            logger.error("turn=\(turn, privacy: .public) step=\(step, privacy: .public) stage=\(event.stage, privacy: .public) dur=\(dur, privacy: .public) status=\(event.status, privacy: .public) \(pairs, privacy: .public)")
        } else {
            logger.info("turn=\(turn, privacy: .public) step=\(step, privacy: .public) stage=\(event.stage, privacy: .public) dur=\(dur, privacy: .public) status=\(event.status, privacy: .public) \(pairs, privacy: .public)")
        }
    }

    private func recomputeStats() {
        stageStats = samplesByStage.keys.sorted().compactMap { stage in
            guard let samples = samplesByStage[stage], !samples.isEmpty else { return nil }
            let sorted = samples.sorted()
            let sum = sorted.reduce(0, +)
            return VoiceStageStats(
                stage: stage,
                count: samples.count,
                lastMs: samples.last ?? 0,
                avgMs: sum / Double(samples.count),
                p50Ms: Self.percentile(sorted, p: 0.50),
                p95Ms: Self.percentile(sorted, p: 0.95),
                maxMs: sorted.last ?? 0
            )
        }
    }

    static func percentile(_ sorted: [Double], p: Double) -> Double {
        guard !sorted.isEmpty else { return 0 }
        if sorted.count == 1 { return sorted[0] }
        let idx = max(0, min(sorted.count - 1, Int((Double(sorted.count - 1) * p).rounded())))
        return sorted[idx]
    }

    /// Strips control characters and bounds metadata lengths so logs remain compact and safe.
    private static func sanitize(_ meta: [String: String]) -> [String: String] {
        var out: [String: String] = [:]
        out.reserveCapacity(meta.count)
        for (k, v) in meta {
            let cleanKey = String(k.prefix(40))
            let singleLine = v.replacingOccurrences(of: "\n", with: " ")
                .replacingOccurrences(of: "\r", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            out[cleanKey] = String(singleLine.prefix(120))
        }
        return out
    }
}

// MARK: - Objective-C++ Native Bridge for Metal / Qwen / Vision Timing Events

@objc(AneesVoiceTelemetryBridge)
public final class AneesVoiceTelemetryBridge: NSObject {
    @objc public static func recordStage(_ stage: String, durationMs: Double, status: String, meta: [String: String]) {
        let validDuration: Double? = durationMs >= 0 ? durationMs : nil
        Task { @MainActor in
            VoiceTelemetry.shared.record(stage: stage, durationMs: validDuration, status: status, meta: meta)
        }
    }
}

// MARK: - Live Pipeline Timing Inspector View (macOS)

#if os(macOS)
@MainActor
struct VoiceTelemetryInspectorView: View {
    @ObservedObject var telemetry: VoiceTelemetry
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Pipeline Timing & Debug Log", systemImage: "gauge.with.dots.needle.67percent")
                    .font(.headline)
                Spacer()
                Toggle("Write JSONL", isOn: $telemetry.fileLoggingEnabled)
                    .toggleStyle(.checkbox)
                    .font(.caption)
            }
            Text(telemetry.logFileURL.path)
                .font(.caption2.monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)

            if !telemetry.commandHistory.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Commands & Steps (\(telemetry.commandHistory.count))").font(.caption.bold()).foregroundStyle(.secondary)
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 6) {
                            ForEach(telemetry.commandHistory.reversed()) { cmd in
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 4) {
                                        Text("“\(cmd.command)”")
                                            .font(.caption.bold())
                                            .lineLimit(1)
                                        Spacer()
                                        if let total = cmd.totalMs {
                                            Text("\(VoiceTelemetry.formatMs(total)) ms")
                                                .font(.caption2.bold().monospaced())
                                                .foregroundStyle(.blue)
                                        }
                                        Text(cmd.outcome)
                                            .font(.caption2.bold())
                                            .foregroundStyle(cmd.outcome == "Verified" ? .green : .orange)
                                    }
                                    Text("[\(cmd.id)] \(cmd.source) · \(cmd.route) · \(cmd.model)/\(cmd.mode) · \(cmd.steps.count) steps")
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(.secondary)
                                    ForEach(cmd.steps) { s in
                                        HStack(spacing: 4) {
                                            Text("s\(s.step)")
                                                .font(.caption2.bold().monospaced())
                                                .foregroundStyle(.secondary)
                                            Text("\(VoiceTelemetry.formatMs(s.durationMs))ms")
                                                .font(.caption2.monospaced())
                                                .foregroundStyle(.blue)
                                            Text("\(s.action) → \(s.result)")
                                                .font(.caption2)
                                                .lineLimit(1)
                                        }
                                    }
                                }
                                .padding(6)
                                .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
                            }
                        }
                    }
                    .frame(minHeight: 120, maxHeight: 220)
                }
            }

            if !telemetry.stageStats.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Stage Latencies (ms)").font(.caption.bold()).foregroundStyle(.secondary)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 3) {
                            ForEach(telemetry.stageStats) { stat in
                                HStack(spacing: 6) {
                                    Text(stat.stage)
                                        .font(.caption2.monospaced())
                                        .lineLimit(1)
                                    Spacer()
                                    Text("n=\(stat.count)")
                                        .font(.caption2.monospaced()).foregroundStyle(.secondary)
                                    Text("p50 \(VoiceTelemetry.formatMs(stat.p50Ms))")
                                        .font(.caption2.monospaced())
                                    Text("p95 \(VoiceTelemetry.formatMs(stat.p95Ms))")
                                        .font(.caption2.monospaced()).foregroundStyle(.orange)
                                    Text("last \(VoiceTelemetry.formatMs(stat.lastMs))")
                                        .font(.caption2.monospaced()).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    .frame(maxHeight: 130)
                    .padding(6)
                    .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Recent Pipeline Events (\(telemetry.recentEvents.count))")
                    .font(.caption.bold()).foregroundStyle(.secondary)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 3) {
                        ForEach(telemetry.recentEvents.suffix(40).reversed()) { ev in
                            HStack(alignment: .top, spacing: 6) {
                                Circle()
                                    .fill(ev.status == "error" ? Color.red : (ev.status == "cancelled" ? Color.orange : Color.green))
                                    .frame(width: 6, height: 6)
                                    .padding(.top, 4)
                                VStack(alignment: .leading, spacing: 1) {
                                    HStack(spacing: 4) {
                                        Text(ev.stage).font(.caption2.bold().monospaced())
                                        if let dur = ev.durationMs {
                                            Text("\(VoiceTelemetry.formatMs(dur)) ms")
                                                .font(.caption2.monospaced()).foregroundStyle(.blue)
                                        }
                                        if let turn = ev.turnId {
                                            Text("[\(turn)]").font(.caption2.monospaced()).foregroundStyle(.secondary)
                                        }
                                        if let step = ev.step {
                                            Text("s\(step)").font(.caption2.monospaced()).foregroundStyle(.secondary)
                                        }
                                    }
                                    if !ev.meta.isEmpty {
                                        Text(ev.meta.keys.sorted().map { "\($0)=\(ev.meta[$0] ?? "")" }.joined(separator: " · "))
                                            .font(.caption2.monospaced())
                                            .foregroundStyle(.secondary)
                                            .lineLimit(2)
                                    }
                                }
                            }
                        }
                    }
                }
                .frame(minHeight: 120, maxHeight: 200)
                .padding(6)
                .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
            }

            HStack {
                Button(copied ? "Copied!" : "Copy Report") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(telemetry.diagnosticReport(), forType: .string)
                    copied = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.5))
                        copied = false
                    }
                }
                .controlSize(.small)
                Button("Reveal Log File") {
                    telemetry.flushFile()
                    let target = FileManager.default.fileExists(atPath: telemetry.logFileURL.path)
                        ? telemetry.logFileURL
                        : telemetry.logFileURL.deletingLastPathComponent()
                    NSWorkspace.shared.activateFileViewerSelecting([target])
                }
                .controlSize(.small)
                Spacer()
                Button("Clear") { telemetry.clear() }
                    .controlSize(.small)
            }
        }
        .padding(14)
        .frame(width: 460)
        .task { await telemetry.restorePreviousSession() }
    }
}
#endif
