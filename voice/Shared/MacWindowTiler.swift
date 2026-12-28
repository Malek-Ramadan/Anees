#if os(macOS)
import AppKit
import ApplicationServices
import Foundation

// MARK: - Window Tiling Models

enum TileLayoutMode: String, Equatable, CaseIterable, Sendable {
    case auto
    case grid
    case columns
    case rows
    case leftRight = "left_right"
    case topBottom = "top_bottom"
    case mainLeft = "main_left"
    case mainRight = "main_right"
    case thirds
    case quarters

    nonisolated static func parse(_ raw: String?) -> TileLayoutMode {
        guard let raw else { return .auto }
        let norm = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "-", with: "_")
            .replacingOccurrences(of: " ", with: "_")
        switch norm {
        case "grid", "balanced": return .grid
        case "columns", "column", "cols", "vertical", "side_by_side": return .columns
        case "rows", "row", "horizontal", "stacked": return .rows
        case "left_right", "leftright", "halves": return .leftRight
        case "top_bottom", "topbottom": return .topBottom
        case "main_left", "mainleft", "primary_left": return .mainLeft
        case "main_right", "mainright", "primary_right": return .mainRight
        case "thirds", "third": return .thirds
        case "quarters", "quarter": return .quarters
        default: return .auto
        }
    }
}

struct TileSwapPair: Equatable, Sendable {
    let first: Int
    let second: Int
}

enum TileTarget: Equatable, Sendable {
    case app(String)
    case folder(String)
    case anyWindow

    var displayLabel: String {
        switch self {
        case .app(let name): return name
        case .folder(let name): return "\(name) folder"
        case .anyWindow: return "open window"
        }
    }
}

// MARK: - Pure Testable N-Pane Layout Calculator

enum TileRectCalculator {
    /// Returns balanced row counts summing to `count` for any N >= 1.
    /// Landscape defaults: 1->[1], 2->[2], 3->[3], 4->[2,2], 5->[2,3], 6->[3,3], 7->[3,4], 8->[4,4].
    nonisolated static func rowCounts(for count: Int, aspectRatio: Double) -> [Int] {
        guard count > 0 else { return [] }
        if count == 1 { return [1] }

        let landscape = aspectRatio >= 1.0
        if landscape {
            switch count {
            case 2: return [2]
            case 3: return [3]
            case 4: return [2, 2]
            case 5: return [2, 3]
            case 6: return [3, 3]
            case 7: return [3, 4]
            case 8: return [4, 4]
            default:
                let rows = max(2, Int(round(sqrt(Double(count) / max(0.75, aspectRatio)))))
                let base = count / rows
                let extra = count % rows
                // Put extra items in trailing rows (consistent with 5->[2,3] and 7->[3,4]).
                return (0..<rows).map { r in r >= (rows - extra) ? base + 1 : base }
            }
        } else {
            // Portrait display: stack vertically first.
            switch count {
            case 2: return [1, 1]
            case 3: return [1, 1, 1]
            case 4: return [2, 2]
            case 5: return [1, 2, 2]
            case 6: return [2, 2, 2]
            case 7: return [2, 2, 3]
            case 8: return [2, 3, 3]
            default:
                let cols = max(2, Int(round(sqrt(Double(count) * max(0.35, aspectRatio)))))
                let rows = Int(ceil(Double(count) / Double(cols)))
                let base = count / rows
                let extra = count % rows
                return (0..<rows).map { r in r >= (rows - extra) ? base + 1 : base }
            }
        }
    }

    /// Computes `count` exact non-overlapping frames in AppKit coordinates inside `visibleFrame`,
    /// ordered top-to-bottom, left-to-right (Pane 1 is top-left).
    nonisolated static func computeFrames(count: Int,
                                          visibleFrame: CGRect,
                                          layout: TileLayoutMode = .auto,
                                          gap: CGFloat = 0,
                                          ratio: Double? = nil) -> [CGRect] {
        guard count > 0, visibleFrame.width > 0, visibleFrame.height > 0 else { return [] }
        let g = max(0, min(24, gap))

        if count == 1 {
            return [visibleFrame.insetBy(dx: g, dy: g)]
        }

        // Main + stacked side layout (e.g. 1 large window on left, N-1 stacked on right).
        if layout == .mainLeft || layout == .mainRight {
            let mainFraction = CGFloat(max(0.25, min(0.75, ratio ?? 0.55)))
            let usableW = visibleFrame.width - g * 3
            let mainW = (usableW * mainFraction).rounded()
            let sideW = usableW - mainW
            let sideCount = count - 1

            let mainX = layout == .mainLeft
                ? visibleFrame.minX + g
                : visibleFrame.minX + g + sideW + g
            let sideX = layout == .mainLeft
                ? visibleFrame.minX + g + mainW + g
                : visibleFrame.minX + g

            let mainRect = CGRect(
                x: mainX,
                y: visibleFrame.minY + g,
                width: mainW,
                height: visibleFrame.height - g * 2
            )

            var frames: [CGRect] = [mainRect]
            let totalSideGap = g * CGFloat(sideCount + 1)
            let availH = visibleFrame.height - totalSideGap
            for i in 0..<sideCount {
                // Top-to-bottom in AppKit (higher y is top).
                let topEdge = visibleFrame.maxY - g - (availH * CGFloat(i) / CGFloat(sideCount)).rounded() - g * CGFloat(i)
                let bottomEdge = visibleFrame.maxY - g - (availH * CGFloat(i + 1) / CGFloat(sideCount)).rounded() - g * CGFloat(i)
                frames.append(CGRect(x: sideX, y: bottomEdge, width: sideW, height: max(1, topEdge - bottomEdge)))
            }
            return frames
        }

        // Row counts per horizontal band (top band = index 0).
        let bands: [Int]
        switch layout {
        case .columns, .leftRight, .thirds:
            bands = [count]
        case .rows, .topBottom:
            bands = Array(repeating: 1, count: count)
        case .quarters:
            bands = count == 4 ? [2, 2] : rowCounts(for: count, aspectRatio: Double(visibleFrame.width / visibleFrame.height))
        case .auto, .grid:
            bands = rowCounts(for: count, aspectRatio: Double(visibleFrame.width / visibleFrame.height))
        case .mainLeft, .mainRight:
            bands = [count]
        }

        let numRows = bands.count
        let availH = visibleFrame.height - g * CGFloat(numRows + 1)
        var result: [CGRect] = []
        result.reserveCapacity(count)

        for rowIdx in 0..<numRows {
            let cols = bands[rowIdx]
            let rowTop = visibleFrame.maxY - g - (availH * CGFloat(rowIdx) / CGFloat(numRows)).rounded() - g * CGFloat(rowIdx)
            let rowBottom = visibleFrame.maxY - g - (availH * CGFloat(rowIdx + 1) / CGFloat(numRows)).rounded() - g * CGFloat(rowIdx)
            let rowH = max(1, rowTop - rowBottom)

            let availW = visibleFrame.width - g * CGFloat(cols + 1)
            for colIdx in 0..<cols {
                let colLeft = visibleFrame.minX + g + (availW * CGFloat(colIdx) / CGFloat(cols)).rounded() + g * CGFloat(colIdx)
                let colRight = visibleFrame.minX + g + (availW * CGFloat(colIdx + 1) / CGFloat(cols)).rounded() + g * CGFloat(colIdx)
                let colW = max(1, colRight - colLeft)
                result.append(CGRect(x: colLeft, y: rowBottom, width: colW, height: rowH))
            }
        }
        return result
    }

    /// Converts an AppKit bottom-left frame (on ANY display, primary or secondary) into
    /// Quartz / Accessibility (`AXUIElement`) top-left global screen coordinates.
    nonisolated static func appKitToAX(_ rect: CGRect, primaryScreenHeight: CGFloat) -> CGRect {
        CGRect(
            x: rect.origin.x.rounded(),
            y: (primaryScreenHeight - (rect.origin.y + rect.size.height)).rounded(),
            width: rect.size.width.rounded(),
            height: rect.size.height.rounded()
        )
    }
}

// MARK: - Window Undo / Last Layout History

private struct SavedWindowFrame {
    let pid: pid_t
    let appName: String
    let windowTitle: String?
    let windowIndex: Int
    let axFrame: CGRect
}

// MARK: - macOS Window & Folder Tiling Engine

@MainActor
enum MacWindowTiler {
    private static var undoStack: [[SavedWindowFrame]] = []
    private static var lastTiledWindows: [SavedWindowFrame] = []

    private struct TileError: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    private struct ResolvedWindow {
        let pid: pid_t
        let app: NSRunningApplication
        let appName: String
        let element: AXUIElement
        let title: String?
        let windowIndex: Int
    }

    // MARK: Public Entry Point

    static func execute(targets: [TileTarget],
                        count: Int?,
                        layout: TileLayoutMode,
                        displayIndex: Int? = nil,
                        swapIndices: TileSwapPair? = nil,
                        restore: Bool = false,
                        defaultDisplay: CGDirectDisplayID = CGMainDisplayID()) async throws -> String {
        guard AXIsProcessTrusted() else {
            throw TileError("Window tiling requires Accessibility permission. Allow Anees in System Settings → Privacy & Security → Accessibility.")
        }

        if restore {
            return try restorePreviousLayout()
        }
        if let pair = swapIndices {
            return try swapPanes(firstOneBased: pair.first, secondOneBased: pair.second)
        }

        // Resolve target NSScreen (1-based displayIndex if given, else screen matching defaultDisplay or NSScreen.main).
        let screens = NSScreen.screens
        guard let primaryScreen = screens.first else {
            throw TileError("No active display found.")
        }
        let targetScreen: NSScreen
        if let dIdx = displayIndex, dIdx >= 1, dIdx <= screens.count {
            targetScreen = screens[dIdx - 1]
        } else if let matched = screens.first(where: { screenDisplayID($0) == defaultDisplay }) {
            targetScreen = matched
        } else {
            targetScreen = NSScreen.main ?? primaryScreen
        }
        let primaryHeight = primaryScreen.frame.height

        // Resolve concrete windows to tile.
        let desiredCount = max(targets.count, count ?? targets.count)
        let resolved: [ResolvedWindow]
        if targets.isEmpty || targets.allSatisfy({ $0 == .anyWindow }) {
            let n = max(2, desiredCount)
            resolved = collectTopVisibleWindows(limit: n)
            guard !resolved.isEmpty else {
                throw TileError("No movable open windows were found to tile.")
            }
        } else {
            resolved = try await resolveExplicitTargets(targets, fillToCount: count)
        }

        guard !resolved.isEmpty else {
            throw TileError("Couldn’t find any matching windows to tile.")
        }

        // Snapshot original frames for undo before mutating geometry.
        var priorSnapshot: [SavedWindowFrame] = []
        for win in resolved {
            if let cur = readAXFrame(win.element) {
                priorSnapshot.append(SavedWindowFrame(
                    pid: win.pid,
                    appName: win.appName,
                    windowTitle: win.title,
                    windowIndex: win.windowIndex,
                    axFrame: cur
                ))
            }
        }
        if !priorSnapshot.isEmpty {
            undoStack.append(priorSnapshot)
            if undoStack.count > 10 { undoStack.removeFirst() }
        }

        // Compute target AX frames.
        let appKitFrames = TileRectCalculator.computeFrames(
            count: resolved.count,
            visibleFrame: targetScreen.visibleFrame,
            layout: layout,
            gap: 0
        )
        let axFrames = appKitFrames.map { TileRectCalculator.appKitToAX($0, primaryScreenHeight: primaryHeight) }

        var newTiledRecord: [SavedWindowFrame] = []
        var clampedNotes: [String] = []
        var labels: [String] = []

        for (idx, win) in resolved.enumerated() {
            let targetAX = axFrames[idx]
            win.app.unhide()
            _ = AXUIElementSetAttributeValue(win.element, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
            _ = AXUIElementPerformAction(win.element, kAXRaiseAction as CFString)

            // Battle-tested macOS AX resize sequence: size -> position -> size
            // handles cross-display jumps and min-width/height constraints cleanly.
            applyAXSize(win.element, size: targetAX.size)
            applyAXPosition(win.element, origin: targetAX.origin)
            applyAXSize(win.element, size: targetAX.size)

            if let actual = readAXFrame(win.element) {
                if actual.width > targetAX.width + 24 || actual.height > targetAX.height + 24 {
                    clampedNotes.append("\(win.appName) enforced a minimum window size (\(Int(actual.width))×\(Int(actual.height)))")
                }
                newTiledRecord.append(SavedWindowFrame(
                    pid: win.pid,
                    appName: win.appName,
                    windowTitle: win.title,
                    windowIndex: win.windowIndex,
                    axFrame: actual
                ))
            } else {
                newTiledRecord.append(SavedWindowFrame(
                    pid: win.pid,
                    appName: win.appName,
                    windowTitle: win.title,
                    windowIndex: win.windowIndex,
                    axFrame: targetAX
                ))
            }
            if let t = win.title, !t.isEmpty, win.appName == "Finder" {
                labels.append(t)
            } else {
                labels.append(win.appName)
            }
        }

        // Raise tiled apps cleanly so all panes sit above background windows.
        for win in resolved.reversed() {
            win.app.activate()
            _ = AXUIElementPerformAction(win.element, kAXRaiseAction as CFString)
        }
        lastTiledWindows = newTiledRecord

        let summaryList = labels.joined(separator: ", ")
        var message = "Split the screen into \(resolved.count) section\(resolved.count == 1 ? "" : "s") (\(summaryList))."
        if resolved.count < desiredCount {
            message += " Only \(resolved.count) open window\(resolved.count == 1 ? "" : "s") were available."
        }
        if !clampedNotes.isEmpty {
            message += " Note: " + clampedNotes.joined(separator: "; ") + "."
        }
        return message
    }

    // MARK: Undo & Swap

    private static func restorePreviousLayout() throws -> String {
        guard let prior = undoStack.popLast(), !prior.isEmpty else {
            throw TileError("There is no previous window layout to restore.")
        }
        var restoredCount = 0
        for saved in prior {
            guard let win = locateWindow(pid: saved.pid, title: saved.windowTitle, fallbackIndex: saved.windowIndex) else { continue }
            applyAXSize(win, size: saved.axFrame.size)
            applyAXPosition(win, origin: saved.axFrame.origin)
            applyAXSize(win, size: saved.axFrame.size)
            _ = AXUIElementPerformAction(win, kAXRaiseAction as CFString)
            restoredCount += 1
        }
        guard restoredCount > 0 else {
            throw TileError("Couldn’t restore the previous windows (they may have been closed).")
        }
        return "Restored \(restoredCount) window\(restoredCount == 1 ? "" : "s") to their previous layout."
    }

    private static func swapPanes(firstOneBased: Int, secondOneBased: Int) throws -> String {
        guard lastTiledWindows.count >= 2 else {
            throw TileError("Tile at least 2 windows first before swapping panes.")
        }
        let a = firstOneBased - 1
        let b = secondOneBased - 1
        guard a >= 0, b >= 0, a < lastTiledWindows.count, b < lastTiledWindows.count, a != b else {
            throw TileError("Pane numbers must be between 1 and \(lastTiledWindows.count).")
        }
        let first = lastTiledWindows[a]
        let second = lastTiledWindows[b]
        guard let winA = locateWindow(pid: first.pid, title: first.windowTitle, fallbackIndex: first.windowIndex),
              let winB = locateWindow(pid: second.pid, title: second.windowTitle, fallbackIndex: second.windowIndex) else {
            throw TileError("Couldn’t locate both windows to swap.")
        }
        applyAXSize(winA, size: second.axFrame.size)
        applyAXPosition(winA, origin: second.axFrame.origin)
        applyAXSize(winA, size: second.axFrame.size)

        applyAXSize(winB, size: first.axFrame.size)
        applyAXPosition(winB, origin: first.axFrame.origin)
        applyAXSize(winB, size: first.axFrame.size)

        lastTiledWindows[a] = SavedWindowFrame(pid: first.pid, appName: first.appName, windowTitle: first.windowTitle, windowIndex: first.windowIndex, axFrame: second.axFrame)
        lastTiledWindows[b] = SavedWindowFrame(pid: second.pid, appName: second.appName, windowTitle: second.windowTitle, windowIndex: second.windowIndex, axFrame: first.axFrame)
        return "Swapped pane \(firstOneBased) (\(first.appName)) and pane \(secondOneBased) (\(second.appName))."
    }

    // MARK: Target Resolution (Apps, Separate Finder Folder Windows, Top-N Windows)

    private static func resolveExplicitTargets(_ targets: [TileTarget], fillToCount: Int?) async throws -> [ResolvedWindow] {
        var resolved: [ResolvedWindow] = []
        var usedElements: [AXUIElement] = []

        func alreadyClaimed(_ el: AXUIElement) -> Bool {
            usedElements.contains { CFEqual($0, el) }
        }

        for target in targets {
            switch target {
            case .folder(let folderName):
                let folderURL = try resolveFolderURL(named: folderName)
                let win = try await ensureFinderWindow(for: folderURL, excluding: usedElements)
                resolved.append(win)
                usedElements.append(win.element)

            case .app(let appName):
                var running = AgentExecutor.findRunningApp(named: appName)
                if running == nil {
                    do {
                        try await AgentExecutor.openApp(named: appName)
                        try await Task.sleep(for: .milliseconds(450))
                        running = AgentExecutor.findRunningApp(named: appName)
                    } catch {
                        // Fall back to resolving as a named subfolder (e.g. "Projects") if no app matches.
                        if let folderURL = try? resolveFolderURL(named: appName) {
                            let win = try await ensureFinderWindow(for: folderURL, excluding: usedElements)
                            resolved.append(win)
                            usedElements.append(win.element)
                            continue
                        }
                        throw error
                    }
                }
                guard let app = running else {
                    throw TileError("Couldn’t find or open “\(appName)”.")
                }
                if let bid = app.bundleIdentifier, AgentStep.blockedBundleIDs.contains(bid) {
                    throw TileError("\(app.localizedName ?? appName) is protected and cannot be tiled.")
                }
                app.unhide()
                let appWins = standardWindows(of: app)
                if let pick = appWins.enumerated().first(where: { !alreadyClaimed($0.element) }) {
                    resolved.append(ResolvedWindow(
                        pid: app.processIdentifier,
                        app: app,
                        appName: app.localizedName ?? appName,
                        element: pick.element,
                        title: axString(pick.element, kAXTitleAttribute),
                        windowIndex: pick.offset
                    ))
                    usedElements.append(pick.element)
                } else {
                    throw TileError("\(app.localizedName ?? appName) has no available window to tile.")
                }

            case .anyWindow:
                let extra = collectTopVisibleWindows(limit: resolved.count + 8)
                if let pick = extra.first(where: { !alreadyClaimed($0.element) }) {
                    resolved.append(pick)
                    usedElements.append(pick.element)
                }
            }
        }

        if let fill = fillToCount, resolved.count < fill {
            let extra = collectTopVisibleWindows(limit: fill + 4)
            for candidate in extra where resolved.count < fill {
                if !alreadyClaimed(candidate.element) {
                    resolved.append(candidate)
                    usedElements.append(candidate.element)
                }
            }
        }
        return resolved
    }

    /// Resolves a standard macOS folder or an existing subfolder inside Home/Desktop/Documents/Downloads.
    nonisolated static func resolveFolderURL(named rawName: String) throws -> URL {
        let trimmed = rawName.trimmingCharacters(in: CharacterSet(charactersIn: " \t\n\r\"'“”"))
        let lower = trimmed.lowercased()
        let canonicalMap: [String: String] = [
            "desktop": "Desktop", "سطح المكتب": "Desktop",
            "downloads": "Downloads", "download": "Downloads", "التنزيلات": "Downloads", "التحميلات": "Downloads",
            "documents": "Documents", "document": "Documents", "المستندات": "Documents",
            "applications": "Applications", "apps": "Applications", "التطبيقات": "Applications",
            "pictures": "Pictures", "photos": "Pictures", "الصور": "Pictures",
            "movies": "Movies", "videos": "Movies", "الأفلام": "Movies", "الفيديوهات": "Movies",
            "music": "Music", "الموسيقى": "Music",
            "home": "Home", "الرئيسية": "Home"
        ]
        if let canonical = canonicalMap[lower],
           let url = AgentExecutor.safeStandardFolderURL(named: canonical),
           FileManager.default.fileExists(atPath: url.path) {
            return url
        }

        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        let searchRoots = [
            home,
            home.appendingPathComponent("Desktop", isDirectory: true),
            home.appendingPathComponent("Documents", isDirectory: true),
            home.appendingPathComponent("Downloads", isDirectory: true)
        ]
        for root in searchRoots {
            let direct = root.appendingPathComponent(trimmed, isDirectory: true)
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: direct.path, isDirectory: &isDir), isDir.boolValue {
                return direct
            }
            if let items = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) {
                if let match = items.first(where: {
                    (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true &&
                    $0.lastPathComponent.lowercased() == lower
                }) {
                    return match
                }
            }
        }
        throw TileError("Couldn’t find folder “\(trimmed)”.")
    }

    /// Finds an existing unclaimed Finder window pointing at `folderURL`, or creates a brand-new
    /// distinct Finder window (never a merged tab) pointing at `folderURL`.
    private static func ensureFinderWindow(for folderURL: URL, excluding used: [AXUIElement]) async throws -> ResolvedWindow {
        let targetPath = folderURL.standardizedFileURL.path
        let folderLabel = folderURL.lastPathComponent

        func findMatchingFinderWindow() -> ResolvedWindow? {
            guard let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first else {
                return nil
            }
            let wins = standardWindows(of: finder)
            for (idx, w) in wins.enumerated() {
                if used.contains(where: { CFEqual($0, w) }) { continue }
                let docURL = axString(w, kAXDocumentAttribute).flatMap { URL(string: $0)?.standardizedFileURL.path }
                let title = axString(w, kAXTitleAttribute) ?? ""
                if docURL == targetPath || title.localizedCaseInsensitiveCompare(folderLabel) == .orderedSame {
                    return ResolvedWindow(pid: finder.processIdentifier, app: finder, appName: "Finder", element: w, title: title.isEmpty ? folderLabel : title, windowIndex: idx)
                }
            }
            return nil
        }

        if let existing = findMatchingFinderWindow() {
            return existing
        }

        // Always create a NEW Finder window (never reusing/replacing a tab).
        let escaped = targetPath
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let script = """
            tell application "Finder"
                activate
                make new Finder window to (POSIX file "\(escaped)" as alias)
            end tell
            """
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        proc.arguments = ["-e", script]
        try? proc.run()
        proc.waitUntilExit()

        for _ in 0..<12 {
            try await Task.sleep(for: .milliseconds(80))
            if let created = findMatchingFinderWindow() {
                return created
            }
        }
        // Fallback: claim the newest unclaimed Finder window if AXDocument was omitted.
        if let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first {
            let wins = standardWindows(of: finder)
            if let (idx, w) = wins.enumerated().first(where: { pair in !used.contains(where: { CFEqual($0, pair.element) }) }) {
                return ResolvedWindow(pid: finder.processIdentifier, app: finder, appName: "Finder", element: w, title: folderLabel, windowIndex: idx)
            }
        }
        throw TileError("Couldn’t open a Finder window for “\(folderLabel)”.")
    }

    private static func collectTopVisibleWindows(limit: Int) -> [ResolvedWindow] {
        guard limit > 0 else { return [] }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return []
        }

        var perPidOffset: [pid_t: Int] = [:]
        var pidWindowsCache: [pid_t: [AXUIElement]] = [:]
        var collected: [ResolvedWindow] = []

        for info in list {
            guard collected.count < limit else { break }
            guard let layer = info[kCGWindowLayer as String] as? Int, layer == 0,
                  let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid > 0, pid != ownPID,
                  let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: boundsDict),
                  rect.width >= 140, rect.height >= 120 else { continue }

            guard let app = NSRunningApplication(processIdentifier: pid),
                  !app.isTerminated, app.activationPolicy == .regular else { continue }
            if let bid = app.bundleIdentifier, AgentStep.blockedBundleIDs.contains(bid) { continue }
            let appName = app.localizedName ?? (info[kCGWindowOwnerName as String] as? String) ?? ""
            if AgentStep.blockedAppNames.contains(appName.lowercased()) { continue }

            let wins: [AXUIElement]
            if let cached = pidWindowsCache[pid] {
                wins = cached
            } else {
                let fetched = standardWindows(of: app)
                pidWindowsCache[pid] = fetched
                wins = fetched
            }
            let nextIdx = perPidOffset[pid] ?? 0
            guard nextIdx < wins.count else { continue }
            perPidOffset[pid] = nextIdx + 1
            let el = wins[nextIdx]
            collected.append(ResolvedWindow(
                pid: pid,
                app: app,
                appName: appName,
                element: el,
                title: axString(el, kAXTitleAttribute),
                windowIndex: nextIdx
            ))
        }
        return collected
    }

    // MARK: AX Helpers

    private static func standardWindows(of app: NSRunningApplication) -> [AXUIElement] {
        let appEl = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(appEl, 0.25)
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appEl, kAXWindowsAttribute as CFString, &ref) == .success,
              let wins = ref as? [AXUIElement] else { return [] }
        return wins.filter { w in
            let subrole = axString(w, kAXSubroleAttribute) ?? ""
            return subrole.isEmpty || subrole == "AXStandardWindow"
        }
    }

    private static func locateWindow(pid: pid_t, title: String?, fallbackIndex: Int) -> AXUIElement? {
        guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else { return nil }
        let wins = standardWindows(of: app)
        if let title, !title.isEmpty,
           let matched = wins.first(where: { axString($0, kAXTitleAttribute) == title }) {
            return matched
        }
        if fallbackIndex >= 0 && fallbackIndex < wins.count { return wins[fallbackIndex] }
        return wins.first
    }

    private static func readAXFrame(_ el: AXUIElement) -> CGRect? {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(el, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let pVal = posRef, CFGetTypeID(pVal) == AXValueGetTypeID(),
              let sVal = sizeRef, CFGetTypeID(sVal) == AXValueGetTypeID() else { return nil }
        var pos = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(pVal as! AXValue, .cgPoint, &pos),
              AXValueGetValue(sVal as! AXValue, .cgSize, &size) else { return nil }
        return CGRect(origin: pos, size: size)
    }

    private static func applyAXPosition(_ el: AXUIElement, origin: CGPoint) {
        var pt = origin
        if let val = AXValueCreate(.cgPoint, &pt) {
            _ = AXUIElementSetAttributeValue(el, kAXPositionAttribute as CFString, val)
        }
    }

    private static func applyAXSize(_ el: AXUIElement, size: CGSize) {
        var sz = size
        if let val = AXValueCreate(.cgSize, &sz) {
            _ = AXUIElementSetAttributeValue(el, kAXSizeAttribute as CFString, val)
        }
    }

    private static func axString(_ el: AXUIElement, _ attr: String) -> String? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &ref) == .success,
              let s = ref as? String, !s.isEmpty else { return nil }
        return s
    }

    private static func screenDisplayID(_ screen: NSScreen) -> CGDirectDisplayID? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber).map { CGDirectDisplayID($0.uint32Value) }
    }
}

// MARK: - English & Arabic Tiling Fast-Path Parser

enum TileWindowsIntent {
    private static let knownFolders: Set<String> = [
        "desktop", "downloads", "download", "documents", "document",
        "applications", "pictures", "movies", "music", "home",
        "سطح المكتب", "التنزيلات", "التحميلات", "المستندات", "التطبيقات", "الصور", "الموسيقى"
    ]

    private static let numberWords: [String: Int] = [
        "two": 2, "three": 3, "four": 4, "five": 5, "six": 6,
        "seven": 7, "eight": 8, "nine": 9, "ten": 10, "eleven": 11, "twelve": 12,
        "halves": 2, "thirds": 3, "quarters": 4,
        "اثنين": 2, "اتنين": 2, "ثلاثة": 3, "تلاتة": 3, "أربعة": 4, "اربعة": 4,
        "خمسة": 5, "ستة": 6, "سبعة": 7, "ثمانية": 8, "تمانية": 8
    ]

    static func parse(_ raw: String) -> AgentStep? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 260 else { return nil }
        let lower = trimmed.lowercased()

        // 1. Undo / Restore layout
        if lower.range(of: #"^(?:undo|revert|restore)\s+(?:the\s+)?(?:screen\s+split|window\s+(?:split|tiling|layout)|split|tiling|windows?)$"#, options: .regularExpression) != nil
            || trimmed.contains("رجع النوافذ") || trimmed.contains("استعادة النوافذ") || trimmed.contains("الغاء التقسيم") || trimmed.contains("إلغاء التقسيم") {
            return AgentStep(
                thought: "Restoring previous window layout",
                action: .tileWindows(targets: [], count: nil, layout: .auto, displayIndex: nil, swapIndices: nil, restore: true)
            )
        }

        // 2. Swap panes ("swap window 1 and 2", "swap panes 2 and 3", "بدل النافذة 1 و 2")
        if let regex = try? NSRegularExpression(pattern: #"(?i)^swap\s+(?:window|pane|section)s?\s+(\d{1,2})\s+(?:and|with)\s+(\d{1,2})$"#),
           let m = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
           let r1 = Range(m.range(at: 1), in: trimmed),
           let r2 = Range(m.range(at: 2), in: trimmed),
           let a = Int(trimmed[r1]), let b = Int(trimmed[r2]) {
            return AgentStep(
                thought: "Swapping pane \(a) and pane \(b)",
                action: .tileWindows(targets: [], count: nil, layout: .auto, displayIndex: nil, swapIndices: TileSwapPair(first: a, second: b), restore: false)
            )
        }
        if let regex = try? NSRegularExpression(pattern: #"(?:بدل|اعكس)\s+(?:ال)?(?:نافذة|قسم|شاشة)\s*(\d{1,2})\s*(?:و|مع)\s*(\d{1,2})"#),
           let m = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
           let r1 = Range(m.range(at: 1), in: trimmed),
           let r2 = Range(m.range(at: 2), in: trimmed),
           let a = Int(trimmed[r1]), let b = Int(trimmed[r2]) {
            return AgentStep(
                thought: "تبديل القسم \(a) مع القسم \(b)",
                action: .tileWindows(targets: [], count: nil, layout: .auto, displayIndex: nil, swapIndices: TileSwapPair(first: a, second: b), restore: false)
            )
        }

        // 3. Explicit left/right two-app placement ("put Safari on the left and Notes on the right")
        if let regex = try? NSRegularExpression(pattern: #"(?i)^(?:put|place|snap|tile)\s+(.+?)\s+on\s+(?:the\s+)?left\s+and\s+(.+?)\s+on\s+(?:the\s+)?right$"#),
           let m = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
           let r1 = Range(m.range(at: 1), in: trimmed),
           let r2 = Range(m.range(at: 2), in: trimmed) {
            let t1 = classifyTarget(String(trimmed[r1]))
            let t2 = classifyTarget(String(trimmed[r2]))
            return AgentStep(
                thought: "Tiling \(t1.displayLabel) left and \(t2.displayLabel) right",
                action: .tileWindows(targets: [t1, t2], count: 2, layout: .leftRight, displayIndex: nil, swapIndices: nil, restore: false)
            )
        }

        // 4. General split / tile / divide commands (English & Arabic)
        let isArabicSplit = trimmed.contains("اقسم الشاشة") || trimmed.contains("قسم الشاشة") || trimmed.contains("رتب النوافذ")
        let isEnglishSplit = lower.range(of: #"\b(?:split|tile|divide|arrange)\s+(?:the\s+)?(?:screen|display|desktop|windows?|apps?|folders?)\b|\b(?:split|tile)\s+(?:between|into)\b|\b(?:split|tile)\s+(?:the\s+)?top\s+\d"#, options: .regularExpression) != nil
            || lower.range(of: #"^(?:split|tile)\s+.+?\s+(?:and|,)\s+.+"#, options: .regularExpression) != nil
        guard isArabicSplit || isEnglishSplit else { return nil }

        // Never intercept folder categorization ("organize desktop into folders").
        if lower.contains("categor") || lower.contains("organiz") || lower.contains("move all") {
            return nil
        }

        // Detect optional display index ("on display 2" / "on second monitor")
        var displayIndex: Int? = nil
        if let regex = try? NSRegularExpression(pattern: #"(?i)\bon\s+(?:the\s+)?(?:display|monitor|screen)\s+(\d)\b"#),
           let m = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
           let r = Range(m.range(at: 1), in: trimmed) {
            displayIndex = Int(trimmed[r])
        } else if lower.contains("second monitor") || lower.contains("second display") || lower.contains("second screen") {
            displayIndex = 2
        }

        // Detect layout mode
        let layout: TileLayoutMode
        if lower.contains("main left") || lower.contains("main on the left") { layout = .mainLeft }
        else if lower.contains("main right") || lower.contains("main on the right") { layout = .mainRight }
        else if lower.contains("column") || lower.contains("side by side") || lower.contains("vertical") { layout = .columns }
        else if lower.contains("row") || lower.contains("stacked") || lower.contains("top and bottom") { layout = .rows }
        else if lower.contains("grid") { layout = .grid }
        else if lower.contains("thirds") { layout = .thirds }
        else if lower.contains("quarters") { layout = .quarters }
        else { layout = .auto }

        // Extract requested count N (digits or words)
        var requestedCount = extractSectionCount(from: trimmed)

        // Extract explicit named targets if present (between X, Y, and Z)
        let targets = extractNamedTargets(from: trimmed)
        if requestedCount == nil && !targets.isEmpty {
            requestedCount = targets.count
        }
        if requestedCount == nil && targets.isEmpty {
            requestedCount = (layout == .thirds) ? 3 : ((layout == .quarters) ? 4 : 2)
        }
        if let n = requestedCount, (n < 1 || n > 16) { return nil }

        let countDesc = requestedCount.map { "\($0)" } ?? "\(targets.count)"
        let thought = targets.isEmpty
            ? "Splitting screen into \(countDesc) sections"
            : "Tiling \(targets.map(\.displayLabel).joined(separator: ", ")) into \(countDesc) sections"
        return AgentStep(
            thought: thought,
            action: .tileWindows(targets: targets, count: requestedCount, layout: layout, displayIndex: displayIndex, swapIndices: nil, restore: false)
        )
    }

    private static func extractSectionCount(from text: String) -> Int? {
        let lower = text.lowercased()
        // Explicit digit count: "into 6", "top 5", "4 sections", "7 panes", "6 أجزاء"
        let patterns = [
            #"(?:into|to|top|first)\s+(\d{1,2})\b"#,
            #"\b(\d{1,2})\s*(?:sections?|panes?|parts?|windows?|columns?|rows?|splits?|tiles?|أجزاء|اجزاء|أقسام|اقسام|نوافذ)"#,
            #"(?:الشاشة|النوافذ)\s*(?:إلى|الى|ل)?\s*(\d{1,2})\b"#
        ]
        for pat in patterns {
            if let regex = try? NSRegularExpression(pattern: pat, options: .caseInsensitive),
               let m = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
               let r = Range(m.range(at: 1), in: text),
               let n = Int(text[r]), (2...16).contains(n) {
                return n
            }
        }
        for (word, num) in numberWords {
            if lower.range(of: #"(?:^|\b|\s)\#(NSRegularExpression.escapedPattern(for: word))(?:$|\b|\s)"#, options: .regularExpression) != nil {
                return num
            }
        }
        return nil
    }

    private static func extractNamedTargets(from text: String) -> [TileTarget] {
        // Look for explicit target lists: "between X, Y, and Z" or "split X, Y, and Z into N"
        var slice: String?
        if let regex = try? NSRegularExpression(pattern: #"(?i)\bbetween\s+(.+?)(?:\s+into\s+\d+|\s+in\s+(?:columns|rows|grid)|\s+on\s+(?:the\s+)?(?:display|monitor|screen)|$)"#),
           let m = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
           let r = Range(m.range(at: 1), in: text) {
            slice = String(text[r])
        } else if let regex = try? NSRegularExpression(pattern: #"بين\s+(.+?)(?:\s+(?:إلى|الى)\s+\d+|$)"#),
                  let m = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  let r = Range(m.range(at: 1), in: text) {
            slice = String(text[r])
        } else if let regex = try? NSRegularExpression(pattern: #"(?i)^(?:split|tile)\s+(?!the\s+screen|screen|the\s+display|display|the\s+top|top|into\b|\d+\b)(.+?)(?:\s+into\s+(?:\d+|[a-z]+)(?:\s+(?:sections?|panes?|parts?|columns?|rows?))?|\s+in\s+(?:columns|rows|grid)|\s+on\s+(?:the\s+)?(?:display|monitor|screen)|$)"#),
                  let m = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  let r = Range(m.range(at: 1), in: text) {
            slice = String(text[r])
        }
        guard let rawSlice = slice else { return [] }

        let cleaned = rawSlice
            .replacingOccurrences(of: #"(?i)\b(?:folders?|apps?|applications?|windows?|the)\b"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\s+(?:and|&|و)\s+"#, with: ",", options: [.regularExpression, .caseInsensitive])
        let parts = cleaned.split(separator: ",")
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " \t\n\r.,!?؟،؛")) }
            .filter { !$0.isEmpty && Int($0) == nil }
        guard parts.count >= 2 else { return [] }
        return parts.map { classifyTarget($0) }
    }

    private static func classifyTarget(_ raw: String) -> TileTarget {
        let trimmed = raw.trimmingCharacters(in: CharacterSet(charactersIn: " \t\n\r\"'“”"))
        let lower = trimmed.lowercased()
        let strippedFolder = lower
            .replacingOccurrences(of: #"\s+folder$"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"^folder\s+"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if lower.hasSuffix(" folder") || lower.hasPrefix("folder ") || knownFolders.contains(strippedFolder) {
            return .folder(strippedFolder.isEmpty ? trimmed : strippedFolder)
        }
        return .app(trimmed)
    }
}
#endif
