#if os(macOS)
import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Foundation

// MARK: - Office App Kinds & Safety

enum OfficeAppKind: String, Equatable, CaseIterable, Sendable {
    case excel
    case word
    case powerpoint
    case numbers
    case pages
    case keynote

    var displayName: String {
        switch self {
        case .excel: return "Microsoft Excel"
        case .word: return "Microsoft Word"
        case .powerpoint: return "Microsoft PowerPoint"
        case .numbers: return "Numbers"
        case .pages: return "Pages"
        case .keynote: return "Keynote"
        }
    }

    var bundleID: String {
        switch self {
        case .excel: return "com.microsoft.Excel"
        case .word: return "com.microsoft.Word"
        case .powerpoint: return "com.microsoft.Powerpoint"
        case .numbers: return "com.apple.iWork.Numbers"
        case .pages: return "com.apple.iWork.Pages"
        case .keynote: return "com.apple.iWork.Keynote"
        }
    }

    var isSpreadsheet: Bool { self == .excel || self == .numbers }
    var isDocument: Bool { self == .word || self == .pages }
    var isPresentation: Bool { self == .powerpoint || self == .keynote }

    nonisolated static func detect(frontApp: String?, visibleApp: String? = nil) -> OfficeAppKind? {
        for raw in [frontApp, visibleApp] {
            if let hit = parse(raw) { return hit }
        }
        return nil
    }

    nonisolated static func parse(_ raw: String?) -> OfficeAppKind? {
        guard let raw else { return nil }
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return nil }
        if lower.contains("excel") || lower.contains("اكسل") || lower.contains("إكسل") || lower.contains("اكسيل") { return .excel }
        if lower.contains("powerpoint") || lower.contains("power point") || lower == "ppt" || lower.contains("باوربوينت") { return .powerpoint }
        if lower.contains("word") || lower.contains("وورد") { return .word }
        if lower.contains("numbers") { return .numbers }
        if lower.contains("pages") { return .pages }
        if lower.contains("keynote") { return .keynote }
        return nil
    }
}

enum OfficeSafetyDecision: Equatable, Sendable {
    case allow
    case requireConfirmation(reason: String)
    case blocked(reason: String)
}

enum MacOfficeSafety {
    private static let blockedOps: Set<String> = [
        "run_macro", "execute_macro", "vba", "run_vba", "eval_script", "run_script",
        "shell", "trust_center", "macro_security", "disable_security", "enable_macros"
    ]

    private static let destructiveOps: Set<String> = [
        "clear_all", "clear_contents", "clear_formats", "clear_sheet",
        "delete_table", "delete_all_tables", "delete_sheet", "delete_rows",
        "delete_columns", "delete_slide", "delete_chart", "delete_selection",
        "replace_all", "remove_duplicates", "close_without_saving"
    ]

    nonisolated static func classify(app: OfficeAppKind,
                                     op: String,
                                     target: String? = nil,
                                     params: [String: String] = [:]) -> OfficeSafetyDecision {
        let cleanOp = op.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            .replacingOccurrences(of: "-", with: "_")
            .replacingOccurrences(of: " ", with: "_")
        let joinedParams = params.values.joined(separator: " ").lowercased()
        let combined = "\(cleanOp) \((target ?? "").lowercased()) \(joinedParams)"

        if blockedOps.contains(cleanOp) ||
           combined.contains("run_macro") || combined.contains("vba") ||
           combined.contains("trust_center") || combined.contains("shell(") {
            return .blocked(reason: "Running Office macros, scripts, or changing Trust Center security is blocked.")
        }

        if destructiveOps.contains(cleanOp) ||
           (cleanOp == "find_replace" && (params["replace_all"]?.lowercased() == "true" || params["all"]?.lowercased() == "true")) {
            let label = target.map { " on “\($0)”" } ?? ""
            return .requireConfirmation(
                reason: "\(app.displayName) action “\(cleanOp)”\(label) deletes or overwrites document content."
            )
        }

        return .allow
    }
}

// MARK: - Live Bounded Office Snapshot

struct MacOfficeSnapshot: Equatable, Sendable {
    let app: OfficeAppKind
    let documentName: String?
    let locationSummary: String?
    let selectionSummary: String?
    let structureSummary: String?
    let headersPreview: [String]

    nonisolated func promptLine(maxChars: Int = 320) -> String {
        var parts = ["\(app.displayName)"]
        if let doc = documentName, !doc.isEmpty {
            parts.append("doc=\"\(String(doc.prefix(48)))\"")
        }
        if let loc = locationSummary, !loc.isEmpty {
            parts.append(loc)
        }
        if let sel = selectionSummary, !sel.isEmpty {
            parts.append("sel=\(sel)")
        }
        if let structure = structureSummary, !structure.isEmpty {
            parts.append(structure)
        }
        if !headersPreview.isEmpty {
            let preview = headersPreview.prefix(6).map { String($0.prefix(18)) }.joined(separator: ",")
            parts.append("headers=[\(preview)]")
        }
        return String(parts.joined(separator: " | ").prefix(maxChars))
    }
}

// MARK: - JXA Bridge Result & Execution Engine

struct OfficeBridgeResult: Equatable, Sendable {
    let ok: Bool
    let verified: Bool
    let summary: String
    let data: [String: String]
    let tccDenied: Bool
    let errorMessage: String?

    static func success(_ summary: String, verified: Bool = true, data: [String: String] = [:]) -> OfficeBridgeResult {
        OfficeBridgeResult(ok: true, verified: verified, summary: summary, data: data, tccDenied: false, errorMessage: nil)
    }

    static func failure(_ message: String, tccDenied: Bool = false) -> OfficeBridgeResult {
        OfficeBridgeResult(ok: false, verified: false, summary: message, data: [:], tccDenied: tccDenied, errorMessage: message)
    }
}

struct OfficeActionExecutionError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

/// Core macOS Office Automation bridge:
/// - Tier 1: Injection-safe JXA (`osascript -l JavaScript`) passing JSON via environment variable
/// - Tier 2: Accessibility (`AXMenuBar`) fallback when Automation TCC (`-1743`) is not yet granted
/// - Bounded in-memory read-only `MacOfficeSnapshot`
@MainActor
enum MacOfficeBridge {
    nonisolated private static let defaultTimeoutSeconds: Double = 6.0

    nonisolated static func isAutomationDenied(_ stderr: String) -> Bool {
        let lower = stderr.lowercased()
        return lower.contains("-1743") ||
               lower.contains("not authorized to send apple events") ||
               lower.contains("not permitted to send apple events") ||
               lower.contains("errAEEventNotPermitted".lowercased())
    }

    nonisolated static func encodePayload(_ payload: [String: Any]) -> String? {
        guard JSONSerialization.isValidJSONObject(payload),
              let data = try? JSONSerialization.data(withJSONObject: payload, options: []) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    /// Runs a JXA script off the main actor with strict JSON payload passing (`ANEES_OFFICE_JSON`)
    /// and a hard watchdog timeout so a modal dialog in an Office app can never hang Anees.
    static func runJXA(script: String,
                       payload: [String: Any] = [:],
                       timeoutSeconds: Double = defaultTimeoutSeconds) async -> OfficeBridgeResult {
        guard let encoded = encodePayload(payload) else {
            return .failure("Could not serialize Office action payload.")
        }
        return await Task.detached(priority: .userInitiated) {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            proc.arguments = ["-l", "JavaScript", "-"]
            var env = ProcessInfo.processInfo.environment
            env["ANEES_OFFICE_JSON"] = encoded
            proc.environment = env

            let stdinPipe = Pipe()
            let stdoutPipe = Pipe()
            let stderrPipe = Pipe()
            proc.standardInput = stdinPipe
            proc.standardOutput = stdoutPipe
            proc.standardError = stderrPipe

            do {
                try proc.run()
            } catch {
                return .failure("Failed to launch Office Automation bridge: \(error.localizedDescription)")
            }

            if let scriptData = script.data(using: .utf8) {
                stdinPipe.fileHandleForWriting.write(scriptData)
            }
            try? stdinPipe.fileHandleForWriting.close()

            let deadline = Date().addingTimeInterval(max(1.0, timeoutSeconds))
            while proc.isRunning && Date() < deadline {
                try? await Task.sleep(for: .milliseconds(25))
            }
            if proc.isRunning {
                proc.terminate()
                try? await Task.sleep(for: .milliseconds(50))
                if proc.isRunning { kill(proc.processIdentifier, SIGKILL) }
                return .failure("Office app did not respond within \(Int(timeoutSeconds))s (check for an open dialog).")
            }

            let outData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
            let errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
            let stdout = String(data: outData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let stderr = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

            if isAutomationDenied(stderr) {
                return .failure("Automation permission is needed in System Settings → Privacy & Security → Automation.", tccDenied: true)
            }
            if proc.terminationStatus != 0 {
                let msg = stderr.isEmpty ? (stdout.isEmpty ? "Office Automation exited with status \(proc.terminationStatus)." : stdout) : stderr
                return .failure(String(msg.prefix(240)))
            }
            guard !stdout.isEmpty,
                  let jsonData = stdout.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any] else {
                return .success(stdout.isEmpty ? "Done." : String(stdout.prefix(240)))
            }
            let ok = (obj["ok"] as? Bool) ?? true
            let verified = (obj["verified"] as? Bool) ?? ok
            let summary = (obj["summary"] as? String) ?? (obj["error"] as? String) ?? (ok ? "Done." : "Office action failed.")
            var stringData: [String: String] = [:]
            if let dict = obj["data"] as? [String: Any] {
                for (k, v) in dict {
                    stringData[k] = "\(v)"
                }
            }
            if ok {
                return .success(summary, verified: verified, data: stringData)
            }
            return .failure(summary, tccDenied: isAutomationDenied(summary))
        }.value
    }

    /// Runs an AppleScript off the main actor with JSON/arguments passed safely via argv
    /// (zero string interpolation) and a hard watchdog timeout.
    static func runAppleScript(script: String,
                               arguments: [String] = [],
                               timeoutSeconds: Double = defaultTimeoutSeconds) async -> OfficeBridgeResult {
        return await Task.detached(priority: .userInitiated) {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            proc.arguments = ["-"] + arguments

            let stdinPipe = Pipe()
            let stdoutPipe = Pipe()
            let stderrPipe = Pipe()
            proc.standardInput = stdinPipe
            proc.standardOutput = stdoutPipe
            proc.standardError = stderrPipe

            do {
                try proc.run()
            } catch {
                return .failure("Failed to launch AppleScript bridge: \(error.localizedDescription)")
            }

            if let scriptData = script.data(using: .utf8) {
                stdinPipe.fileHandleForWriting.write(scriptData)
            }
            try? stdinPipe.fileHandleForWriting.close()

            let deadline = Date().addingTimeInterval(max(1.0, timeoutSeconds))
            while proc.isRunning && Date() < deadline {
                try? await Task.sleep(for: .milliseconds(25))
            }
            if proc.isRunning {
                proc.terminate()
                try? await Task.sleep(for: .milliseconds(50))
                if proc.isRunning { kill(proc.processIdentifier, SIGKILL) }
                return .failure("Office app did not respond within \(Int(timeoutSeconds))s.")
            }

            let outData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
            let errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
            let stdout = String(data: outData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let stderr = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if isAutomationDenied(stderr) {
                return .failure("Automation permission is needed in System Settings → Privacy & Security → Automation.", tccDenied: true)
            }
            if proc.terminationStatus != 0 {
                let msg = stderr.isEmpty ? (stdout.isEmpty ? "AppleScript exited with status \(proc.terminationStatus)." : stdout) : stderr
                return .failure(String(msg.prefix(240)))
            }
            return .success(stdout.isEmpty ? "Done." : String(stdout.prefix(240)))
        }.value
    }

    /// Ensures the requested Office app is running and frontmost before executing an action.
    @discardableResult
    static func activateApp(_ kind: OfficeAppKind, launchIfNeeded: Bool = false) async -> NSRunningApplication? {
        let workspace = NSWorkspace.shared
        if let running = workspace.runningApplications.first(where: {
            !$0.isTerminated && (
                $0.bundleIdentifier?.lowercased() == kind.bundleID.lowercased() ||
                ($0.localizedName?.lowercased().contains(kind.rawValue) ?? false)
            )
        }) {
            if running.isHidden { running.unhide() }
            running.activate()
            for _ in 0..<20 where workspace.frontmostApplication?.processIdentifier != running.processIdentifier {
                try? await Task.sleep(for: .milliseconds(40))
            }
            return running
        }
        guard launchIfNeeded,
              let url = workspace.urlForApplication(withBundleIdentifier: kind.bundleID) else {
            return nil
        }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        if let launched = try? await workspace.openApplication(at: url, configuration: config) {
            launched.activate()
            for _ in 0..<30 where workspace.frontmostApplication?.processIdentifier != launched.processIdentifier {
                try? await Task.sleep(for: .milliseconds(60))
            }
            return launched
        }
        return nil
    }

    /// Walks a localized multi-level macOS menu path (e.g. `[["Edit","تحرير"], ["Clear","مسح"], ["All","الكل"]]`)
    /// through Accessibility (`AXMenuBar`) off the main actor.
    static func pressAXMenuPath(pid: pid_t, path: [[String]]) async -> Bool {
        guard !path.isEmpty else { return false }
        return await Task.detached(priority: .userInitiated) {
            guard AXIsProcessTrusted() else { return false }
            let appEl = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(appEl, 0.25)

            func children(_ el: AXUIElement) -> [AXUIElement] {
                var ref: CFTypeRef?
                guard AXUIElementCopyAttributeValue(el, kAXChildrenAttribute as CFString, &ref) == .success,
                      let list = ref as? [AXUIElement] else { return [] }
                return list
            }
            func title(_ el: AXUIElement) -> String {
                var ref: CFTypeRef?
                guard AXUIElementCopyAttributeValue(el, kAXTitleAttribute as CFString, &ref) == .success,
                      let s = ref as? String else { return "" }
                return s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            }
            func isEnabled(_ el: AXUIElement) -> Bool {
                var ref: CFTypeRef?
                if AXUIElementCopyAttributeValue(el, kAXEnabledAttribute as CFString, &ref) == .success,
                   let flag = ref as? Bool {
                    return flag
                }
                return true
            }
            func matches(_ el: AXUIElement, candidates: [String]) -> Bool {
                let t = title(el)
                guard !t.isEmpty else { return false }
                return candidates.contains { $0.lowercased() == t }
            }

            var barRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(appEl, kAXMenuBarAttribute as CFString, &barRef) == .success,
                  let barVal = barRef, CFGetTypeID(barVal) == AXUIElementGetTypeID() else { return false }
            var current: AXUIElement = barVal as! AXUIElement

            for (depth, candidates) in path.enumerated() {
                if depth == 0 {
                    guard let hit = children(current).first(where: { matches($0, candidates: candidates) }) else {
                        return false
                    }
                    current = hit
                } else {
                    var found: AXUIElement?
                    for submenu in children(current) {
                        if let hit = children(submenu).first(where: { matches($0, candidates: candidates) }) {
                            found = hit
                            break
                        }
                    }
                    guard let next = found, isEnabled(next) else { return false }
                    current = next
                }
            }
            let err = AXUIElementPerformAction(current, kAXPressAction as CFString)
            return err == .success || err == .cannotComplete
        }.value
    }

    // MARK: - Unified Entry Points

    static func resolveTargetApp(explicit: String?, frontApp: String?, visibleApp: String?) -> OfficeAppKind? {
        if let exp = OfficeAppKind.parse(explicit) { return exp }
        return OfficeAppKind.detect(frontApp: frontApp, visibleApp: visibleApp)
    }

    static func captureSnapshot(frontApp: String?, visibleApp: String? = nil) async -> MacOfficeSnapshot? {
        guard let kind = OfficeAppKind.detect(frontApp: frontApp, visibleApp: visibleApp) else { return nil }
        switch kind {
        case .excel, .numbers:
            return await MacOfficeExcel.captureSnapshot(app: kind)
        case .word, .pages:
            return await MacOfficeWordPowerPoint.captureDocumentSnapshot(app: kind)
        case .powerpoint, .keynote:
            return await MacOfficeWordPowerPoint.capturePresentationSnapshot(app: kind)
        }
    }

    static func executeAction(app rawApp: String?,
                              op rawOp: String,
                              target: String?,
                              params: [String: String],
                              display: CGDirectDisplayID,
                              overlay: DesktopOverlay,
                              speed: CopilotActionSpeed) async throws -> OfficeBridgeResult {
        let frontName = NSWorkspace.shared.frontmostApplication?.localizedName
        let visibleName = AgentExecutor.visibleApp()?.localizedName
        guard let kind = resolveTargetApp(explicit: rawApp, frontApp: frontName, visibleApp: visibleName) else {
            throw OfficeActionExecutionError("No supported Office app (Excel, Word, PowerPoint, Numbers, Pages, Keynote) is active.")
        }
        let op = rawOp.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            .replacingOccurrences(of: "-", with: "_")
            .replacingOccurrences(of: " ", with: "_")

        if case .blocked(let reason) = MacOfficeSafety.classify(app: kind, op: op, target: target, params: params) {
            throw OfficeActionExecutionError(reason)
        }

        let span = VoiceTelemetry.shared.begin("action.office")
        let result: OfficeBridgeResult
        switch kind {
        case .excel, .numbers:
            result = await MacOfficeExcel.execute(app: kind, op: op, target: target, params: params,
                                                  display: display, overlay: overlay, speed: speed)
        case .word, .pages:
            result = await MacOfficeWordPowerPoint.executeDocument(app: kind, op: op, target: target, params: params,
                                                                   display: display, overlay: overlay, speed: speed)
        case .powerpoint, .keynote:
            result = await MacOfficeWordPowerPoint.executePresentation(app: kind, op: op, target: target, params: params,
                                                                       display: display, overlay: overlay, speed: speed)
        }
        var officeMeta: [String: String] = [
            "app": kind.rawValue,
            "op": op,
            "verified": result.verified ? "true" : "false",
            "tcc_denied": result.tccDenied ? "true" : "false"
        ]
        if let stage = result.data["stage"], !stage.isEmpty { officeMeta["stage"] = stage }
        if let diag = result.data["diag"], !diag.isEmpty { officeMeta["diag"] = String(diag.prefix(160)) }
        VoiceTelemetry.shared.end(span, status: result.ok ? (result.verified ? "ok" : "unverified") : "error", meta: officeMeta)
        if !result.ok {
            throw OfficeActionExecutionError(result.errorMessage ?? result.summary)
        }
        return result
    }

    static func executeQuery(app rawApp: String?,
                             topic rawTopic: String,
                             target: String?) async throws -> String {
        let frontName = NSWorkspace.shared.frontmostApplication?.localizedName
        let visibleName = AgentExecutor.visibleApp()?.localizedName
        guard let kind = resolveTargetApp(explicit: rawApp, frontApp: frontName, visibleApp: visibleName) else {
            throw OfficeActionExecutionError("No supported Office app is open to inspect.")
        }
        let topic = rawTopic.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let result: OfficeBridgeResult
        switch kind {
        case .excel, .numbers:
            result = await MacOfficeExcel.query(app: kind, topic: topic, target: target)
        case .word, .pages:
            result = await MacOfficeWordPowerPoint.queryDocument(app: kind, topic: topic, target: target)
        case .powerpoint, .keynote:
            result = await MacOfficeWordPowerPoint.queryPresentation(app: kind, topic: topic, target: target)
        }
        if !result.ok {
            throw OfficeActionExecutionError(result.errorMessage ?? result.summary)
        }
        return result.summary
    }
}
#endif
