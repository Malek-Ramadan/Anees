#if os(macOS)
import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Foundation

enum AgentMouseButton: String, Equatable {
    case left, right
}

struct DiagramNode: Equatable {
    let id: String
    let label: String
    let tier: Int
    let kind: String
}

struct DiagramEdge: Equatable {
    let from: String
    let to: String
    let label: String
}

/// Generates a clean, color-coded editable draw.io (`app.diagrams.net/#R...`) URL
/// directly from structured architecture nodes and edges using raw DEFLATE + Base64.
enum DrawIOBuilder {
    static func xml(title: String, nodes: [DiagramNode], edges: [DiagramEdge]) -> String {
        func esc(_ s: String) -> String {
            s.replacingOccurrences(of: "&", with: "&amp;")
             .replacingOccurrences(of: "<", with: "&lt;")
             .replacingOccurrences(of: ">", with: "&gt;")
             .replacingOccurrences(of: "\"", with: "&quot;")
             .replacingOccurrences(of: "'", with: "&apos;")
        }
        func style(for kind: String) -> String {
            switch kind.lowercased() {
            case "client", "user", "frontend", "web", "mobile":
                return "rounded=1;whiteSpace=wrap;html=1;fillColor=#dae8fc;strokeColor=#6c8ebf;fontStyle=1;"
            case "gateway", "proxy", "lb", "cdn", "edge":
                return "rounded=1;whiteSpace=wrap;html=1;fillColor=#e1d5e7;strokeColor=#9673a6;fontStyle=1;"
            case "database", "db", "storage", "postgres", "sql", "nosql":
                return "shape=cylinder3;whiteSpace=wrap;html=1;boundedLbl=1;backgroundOutline=1;size=12;fillColor=#f8cecc;strokeColor=#b85450;fontStyle=1;"
            case "cache", "queue", "broker", "kafka", "redis":
                return "rounded=1;whiteSpace=wrap;html=1;fillColor=#ffe6cc;strokeColor=#d79b00;fontStyle=1;"
            default:
                return "rounded=1;whiteSpace=wrap;html=1;fillColor=#d5e8d4;strokeColor=#82b366;fontStyle=1;"
            }
        }
        var grouped: [Int: [DiagramNode]] = [:]
        for node in nodes { grouped[max(0, min(6, node.tier)), default: []].append(node) }
        let tiers = grouped.keys.sorted()
        var cells = [
            "<mxCell id=\"0\"/>",
            "<mxCell id=\"1\" parent=\"0\"/>"
        ]
        var idMap: [String: String] = [:]
        var nextID = 2
        let boxW = 160, boxH = 64, gapX = 50, gapY = 95
        let maxCols = grouped.values.map(\.count).max() ?? 1
        let canvasW = max(720, maxCols * (boxW + gapX) + 80)

        for (rowIdx, tier) in tiers.enumerated() {
            let row = grouped[tier] ?? []
            let rowW = row.count * boxW + max(0, row.count - 1) * gapX
            let startX = max(40, (canvasW - rowW) / 2)
            let y = 60 + rowIdx * (boxH + gapY)
            for (colIdx, node) in row.enumerated() {
                let cellID = "n\(nextID)"
                nextID += 1
                idMap[node.id] = cellID
                let x = startX + colIdx * (boxW + gapX)
                let h = ["database", "db", "storage", "postgres", "sql", "nosql"].contains(node.kind.lowercased()) ? 76 : boxH
                cells.append("<mxCell id=\"\(cellID)\" value=\"\(esc(node.label))\" style=\"\(style(for: node.kind))\" vertex=\"1\" parent=\"1\"><mxGeometry x=\"\(x)\" y=\"\(y)\" width=\"\(boxW)\" height=\"\(h)\" as=\"geometry\"/></mxCell>")
            }
        }
        for edge in edges {
            guard let src = idMap[edge.from], let dst = idMap[edge.to] else { continue }
            let edgeID = "e\(nextID)"
            nextID += 1
            let val = esc(edge.label)
            cells.append("<mxCell id=\"\(edgeID)\" value=\"\(val)\" style=\"edgeStyle=orthogonalEdgeStyle;rounded=1;orthogonalLoop=1;jettySize=auto;html=1;endArrow=classic;strokeWidth=2;\" edge=\"1\" parent=\"1\" source=\"\(src)\" target=\"\(dst)\"><mxGeometry relative=\"1\" as=\"geometry\"/></mxCell>")
        }
        let name = esc(title.isEmpty ? "Architecture" : title)
        return "<mxfile host=\"app.diagrams.net\"><diagram id=\"arch1\" name=\"\(name)\"><mxGraphModel dx=\"1000\" dy=\"700\" grid=\"1\" gridSize=\"10\" guides=\"1\" tooltips=\"1\" connect=\"1\" arrows=\"1\" fold=\"1\" page=\"1\" pageScale=\"1\" pageWidth=\"1100\" pageHeight=\"850\"><root>\(cells.joined())</root></mxGraphModel></diagram></mxfile>"
    }

    static func url(title: String, nodes: [DiagramNode], edges: [DiagramEdge]) -> URL? {
        let rawXML = xml(title: title, nodes: nodes, edges: edges)
        var jsAllowed = CharacterSet.alphanumerics
        jsAllowed.insert(charactersIn: "-_.!~*'()")
        guard let uriEncoded = rawXML.addingPercentEncoding(withAllowedCharacters: jsAllowed),
              let compressed = try? (Data(uriEncoded.utf8) as NSData).compressed(using: .zlib) as Data else { return nil }
        let b64 = compressed.base64EncodedString()
        var fragAllowed = CharacterSet.alphanumerics
        fragAllowed.insert(charactersIn: "-_.~")
        guard let payload = b64.addingPercentEncoding(withAllowedCharacters: fragAllowed) else { return nil }
        return URL(string: "https://app.diagrams.net/?splash=0#R\(payload)")
    }
}

/// Closed, strictly validated desktop actions proposed one step at a time by
/// the local vision model during an explicit live desktop agent session.
enum AgentAction: Equatable {
    case openURL(url: URL, browser: String?)
    case openApp(name: String)
    case drawDiagram(title: String, nodes: [DiagramNode], edges: [DiagramEdge], browser: String?)
    case click(x: Int, y: Int, button: AgentMouseButton, clicks: Int)
    case move(x: Int, y: Int)
    case drag(fromX: Int, fromY: Int, toX: Int, toY: Int)
    case type(text: String, submit: Bool)
    case key(name: String)
    case hotkey(modifiers: [String], key: String)
    case scroll(x: Int, y: Int, dy: Int)
    case wait(ms: Int)
    case annotate(x: Int, y: Int, style: AnnotationStyle, label: String)
    case askUser(question: String)
    case done(summary: String)

    var title: String {
        switch self {
        case .openURL(let url, let browser):
            let host = url.host ?? url.absoluteString
            if let browser, !browser.isEmpty { return "Open \(host) in \(browser.capitalized)" }
            return "Open \(host)"
        case .openApp(let name): return "Open \(name)"
        case .drawDiagram(let title, let nodes, _, let browser):
            let target = (browser ?? "chrome").capitalized
            return "Draw “\(title)” (\(nodes.count) components) in draw.io (\(target))"
        case .click(let x, let y, let button, let clicks):
            let kind = button == .right ? "Right-click" : (clicks == 2 ? "Double-click" : "Click")
            return "\(kind) at (\(x), \(y))"
        case .move(let x, let y): return "Move pointer to (\(x), \(y))"
        case .drag(let fx, let fy, let tx, let ty): return "Drag (\(fx), \(fy)) → (\(tx), \(ty))"
        case .type(let text, let submit):
            let preview = String(text.prefix(40))
            return submit ? "Type “\(preview)” and press Return" : "Type “\(preview)”"
        case .key(let name): return "Press \(name)"
        case .hotkey(let mods, let key): return "Press \((mods + [key]).joined(separator: "+"))"
        case .scroll(_, _, let dy): return dy > 0 ? "Scroll up" : "Scroll down"
        case .wait(let ms): return "Wait \(ms) ms"
        case .annotate(_, _, _, let label): return "Annotate “\(label)”"
        case .askUser(let question): return question
        case .done(let summary): return summary
        }
    }

    var primaryPoint: CGPoint? {
        switch self {
        case .click(let x, let y, _, _), .move(let x, let y), .scroll(let x, let y, _), .annotate(let x, let y, _, _):
            return CGPoint(x: Double(x) / 1000, y: Double(y) / 1000)
        case .drag(_, _, let tx, let ty):
            return CGPoint(x: Double(tx) / 1000, y: Double(ty) / 1000)
        default: return nil
        }
    }

    var dragOrigin: CGPoint? {
        guard case .drag(let fx, let fy, _, _) = self else { return nil }
        return CGPoint(x: Double(fx) / 1000, y: Double(fy) / 1000)
    }

    var isTerminal: Bool {
        switch self {
        case .done, .askUser: return true
        default: return false
        }
    }
}

struct AgentStep: Equatable {
    let thought: String
    let action: AgentAction

    static let blockedBundleIDs: Set<String> = [
        "com.apple.Terminal", "com.googlecode.iterm2", "com.apple.Passwords",
        "com.apple.keychainaccess", "com.apple.systempreferences", "com.apple.SecurityAgent",
        "local.qwen4.m4.chat.q4km", "local.qwen4.m4.chat.streaming"
    ]

    static let blockedAppNames: Set<String> = [
        "terminal", "iterm", "iterm2", "passwords", "keychain access",
        "system settings", "system preferences", "activity monitor", "disk utility", "anees"
    ]

    static let browserBundleIDs: [String: String] = [
        "chrome": "com.google.Chrome",
        "google chrome": "com.google.Chrome",
        "safari": "com.apple.Safari",
        "firefox": "org.mozilla.firefox",
        "edge": "com.microsoft.edgemac",
        "microsoft edge": "com.microsoft.edgemac",
        "brave": "com.brave.Browser",
        "arc": "company.thebrowser.Browser",
        "vivaldi": "com.vivaldi.Vivaldi"
    ]

    static let keyCodes: [String: Int] = [
        "return": kVK_Return, "enter": kVK_Return, "tab": kVK_Tab, "space": kVK_Space,
        "escape": kVK_Escape, "esc": kVK_Escape, "backspace": kVK_Delete, "delete": kVK_ForwardDelete,
        "up": kVK_UpArrow, "down": kVK_DownArrow, "left": kVK_LeftArrow, "right": kVK_RightArrow,
        "page up": kVK_PageUp, "page_up": kVK_PageUp, "page down": kVK_PageDown, "page_down": kVK_PageDown,
        "home": kVK_Home, "end": kVK_End,
        "a": kVK_ANSI_A, "b": kVK_ANSI_B, "c": kVK_ANSI_C, "d": kVK_ANSI_D, "e": kVK_ANSI_E,
        "f": kVK_ANSI_F, "g": kVK_ANSI_G, "h": kVK_ANSI_H, "i": kVK_ANSI_I, "j": kVK_ANSI_J,
        "k": kVK_ANSI_K, "l": kVK_ANSI_L, "m": kVK_ANSI_M, "n": kVK_ANSI_N, "o": kVK_ANSI_O,
        "p": kVK_ANSI_P, "q": kVK_ANSI_Q, "r": kVK_ANSI_R, "s": kVK_ANSI_S, "t": kVK_ANSI_T,
        "u": kVK_ANSI_U, "v": kVK_ANSI_V, "w": kVK_ANSI_W, "x": kVK_ANSI_X, "y": kVK_ANSI_Y, "z": kVK_ANSI_Z,
        "0": kVK_ANSI_0, "1": kVK_ANSI_1, "2": kVK_ANSI_2, "3": kVK_ANSI_3, "4": kVK_ANSI_4,
        "5": kVK_ANSI_5, "6": kVK_ANSI_6, "7": kVK_ANSI_7, "8": kVK_ANSI_8, "9": kVK_ANSI_9,
        "-": kVK_ANSI_Minus, "minus": kVK_ANSI_Minus, "=": kVK_ANSI_Equal, "plus": kVK_ANSI_Equal,
        "[": kVK_ANSI_LeftBracket, "]": kVK_ANSI_RightBracket
    ]

    /// Extract and validate a single JSON action object from model output.
    static func parse(_ raw: String) -> AgentStep? {
        guard raw.utf8.count <= 4096, let json = extractJSONObject(raw),
              let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rawKind = (object["action"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !rawKind.isEmpty else { return nil }
        let thought = ((object["thought"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let boundedThought = String(thought.prefix(200))

        func intVal(_ key: String) -> Int? {
            if let num = object[key] as? NSNumber, CFGetTypeID(num) != CFBooleanGetTypeID() {
                return Int(num.doubleValue.rounded())
            }
            return nil
        }
        func coord(_ key: String) -> Int? {
            guard let v = intVal(key), (0...1000).contains(v) else { return nil }
            return v
        }
        func boolVal(_ key: String) -> Bool {
            guard let num = object[key] as? NSNumber, CFGetTypeID(num) == CFBooleanGetTypeID() else { return false }
            return num.boolValue
        }

        let action: AgentAction
        switch rawKind {
        case "open_url":
            guard let rawURL = (object["url"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  let url = validateURL(rawURL) else { return nil }
            let browser = (object["app"] as? String ?? object["browser"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if let browser, !browser.isEmpty, browserBundleIDs[browser] == nil { return nil }
            action = .openURL(url: url, browser: browser?.isEmpty == true ? nil : browser)
        case "open_app":
            guard let name = (object["app"] as? String ?? object["name"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
                  !name.isEmpty, name.count <= 80,
                  !blockedAppNames.contains(name.lowercased()) else { return nil }
            action = .openApp(name: name)
        case "draw_diagram":
            guard let rawNodes = object["nodes"] as? [[String: Any]], !rawNodes.isEmpty, rawNodes.count <= 20 else { return nil }
            var nodes = [DiagramNode]()
            for (idx, item) in rawNodes.enumerated() {
                let id = ((item["id"] as? String) ?? "n\(idx)").trimmingCharacters(in: .whitespacesAndNewlines)
                let label = ((item["label"] as? String) ?? id).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !id.isEmpty, !label.isEmpty, label.count <= 80 else { continue }
                let tier = (item["tier"] as? NSNumber)?.intValue ?? min(3, idx / 3)
                let kind = ((item["kind"] as? String) ?? "service").trimmingCharacters(in: .whitespacesAndNewlines)
                nodes.append(DiagramNode(id: String(id.prefix(40)), label: String(label.prefix(80)), tier: tier, kind: String(kind.prefix(24))))
            }
            guard !nodes.isEmpty else { return nil }
            var edges = [DiagramEdge]()
            if let rawEdges = object["edges"] as? [[String: Any]] {
                for item in rawEdges.prefix(40) {
                    guard let from = (item["from"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                          let to = (item["to"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                          !from.isEmpty, !to.isEmpty else { continue }
                    let label = ((item["label"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    edges.append(DiagramEdge(from: String(from.prefix(40)), to: String(to.prefix(40)), label: String(label.prefix(40))))
                }
            }
            let title = ((object["title"] as? String) ?? "Architecture").trimmingCharacters(in: .whitespacesAndNewlines)
            let browser = (object["app"] as? String ?? object["browser"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if let browser, !browser.isEmpty, browserBundleIDs[browser] == nil { return nil }
            action = .drawDiagram(title: String(title.prefix(80)), nodes: nodes, edges: edges, browser: browser?.isEmpty == true ? "chrome" : browser)
        case "click", "double_click", "right_click":
            guard let x = coord("x"), let y = coord("y") else { return nil }
            let button: AgentMouseButton = (rawKind == "right_click" || (object["button"] as? String)?.lowercased() == "right") ? .right : .left
            let clicks: Int = rawKind == "double_click" ? 2 : max(1, min(2, intVal("clicks") ?? 1))
            action = .click(x: x, y: y, button: button, clicks: button == .right ? 1 : clicks)
        case "move":
            guard let x = coord("x"), let y = coord("y") else { return nil }
            action = .move(x: x, y: y)
        case "drag":
            guard let fx = coord("from_x"), let fy = coord("from_y"),
                  let tx = coord("to_x"), let ty = coord("to_y") else { return nil }
            action = .drag(fromX: fx, fromY: fy, toX: tx, toY: ty)
        case "type":
            guard let text = object["text"] as? String, validAgentText(text) else { return nil }
            action = .type(text: text, submit: boolVal("submit"))
        case "key":
            guard let name = (object["key"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                  keyCodes[name] != nil, name.count > 1 || ["return", "tab", "space"].contains(name) else { return nil }
            action = .key(name: name)
        case "hotkey":
            guard let rawKeys = object["keys"] as? [String], rawKeys.count >= 2, rawKeys.count <= 4 else { return nil }
            let normalized = rawKeys.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            let key = normalized.last!
            let mods = normalized.dropLast().map { mod -> String in
                switch mod {
                case "cmd", "command", "meta": return "command"
                case "ctrl", "control": return "control"
                case "alt", "opt", "option": return "option"
                case "shift": return "shift"
                default: return ""
                }
            }
            guard !mods.contains(""), Set(mods).count == mods.count, keyCodes[key] != nil,
                  !isBlockedHotkey(modifiers: mods, key: key) else { return nil }
            action = .hotkey(modifiers: mods, key: key)
        case "scroll":
            let x = coord("x") ?? 500
            let y = coord("y") ?? 500
            guard let dy = intVal("dy"), dy != 0 else { return nil }
            action = .scroll(x: x, y: y, dy: max(-12, min(12, dy)))
        case "wait":
            let ms = max(200, min(3000, intVal("ms") ?? 1000))
            action = .wait(ms: ms)
        case "annotate", "highlight":
            guard let x = coord("x"), let y = coord("y") else { return nil }
            let label = ((object["label"] as? String) ?? boundedThought).trimmingCharacters(in: .whitespacesAndNewlines)
            let styleName = (object["style"] as? String)?.lowercased() ?? "highlight"
            let style: AnnotationStyle = styleName == "circle" ? .circle : (styleName == "arrow" ? .arrow : .highlight)
            action = .annotate(x: x, y: y, style: style, label: String(label.prefix(80)))
        case "ask_user":
            guard let q = (object["question"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !q.isEmpty else { return nil }
            action = .askUser(question: String(q.prefix(400)))
        case "done":
            let summary = ((object["summary"] as? String) ?? boundedThought).trimmingCharacters(in: .whitespacesAndNewlines)
            action = .done(summary: summary.isEmpty ? "Finished the task." : String(summary.prefix(600)))
        default:
            return nil
        }
        return AgentStep(thought: boundedThought.isEmpty ? action.title : boundedThought, action: action)
    }

    static func validateURL(_ raw: String) -> URL? {
        guard raw.utf8.count <= 1024, !raw.contains(where: \.isWhitespace),
              let url = URL(string: raw), let scheme = url.scheme?.lowercased(),
              let host = url.host?.lowercased(), !host.isEmpty,
              url.user == nil, url.password == nil else { return nil }
        if scheme == "https" { return host.contains(".") ? url : nil }
        if scheme == "http" && (host == "localhost" || host == "127.0.0.1") { return url }
        return nil
    }

    static func isBlockedHotkey(modifiers: [String], key: String) -> Bool {
        let modSet = Set(modifiers)
        if modSet.contains("command") && key == "q" { return true }
        if modSet.contains("command") && modSet.contains("option") && (key == "escape" || key == "esc") { return true }
        return false
    }

    static func validAgentText(_ text: String) -> Bool {
        guard !text.isEmpty, text.utf16.count <= 500 else { return false }
        return text.unicodeScalars.allSatisfy { scalar in
            if scalar == "\n" { return true }
            switch scalar.properties.generalCategory {
            case .control, .format, .surrogate, .privateUse, .unassigned, .lineSeparator, .paragraphSeparator: return false
            case .spaceSeparator: return scalar == " "
            default: return true
            }
        }
    }

    private static func extractJSONObject(_ raw: String) -> String? {
        guard let start = raw.firstIndex(of: "{") else { return nil }
        var depth = 0
        var inString = false
        var escaped = false
        var index = start
        while index < raw.endIndex {
            let ch = raw[index]
            if inString {
                if escaped { escaped = false }
                else if ch == "\\" { escaped = true }
                else if ch == "\"" { inString = false }
            } else {
                if ch == "\"" { inString = true }
                else if ch == "{" { depth += 1 }
                else if ch == "}" {
                    depth -= 1
                    if depth == 0 { return String(raw[start...index]) }
                }
            }
            index = raw.index(after: index)
        }
        return nil
    }
}

/// Deterministic <300 ms fast-path for common voice/typed desktop requests
/// (site search, direct site/app open, scroll, keys, typing) so they never
/// wait on a 35B SSD-streaming model turn.
enum AgentFastPath {
    private static let searchTemplates: [(names: [String], template: String, display: String)] = [
        (["youtube", "you tube"], "https://www.youtube.com/results?search_query=%@", "YouTube"),
        (["google"], "https://www.google.com/search?q=%@", "Google"),
        (["github", "git hub"], "https://github.com/search?q=%@", "GitHub"),
        (["wikipedia", "wiki"], "https://en.wikipedia.org/w/index.php?search=%@", "Wikipedia"),
        (["amazon"], "https://www.amazon.com/s?k=%@", "Amazon"),
        (["reddit"], "https://www.reddit.com/search/?q=%@", "Reddit"),
        (["google maps", "maps"], "https://www.google.com/maps/search/%@", "Google Maps"),
        (["duckduckgo"], "https://duckduckgo.com/?q=%@", "DuckDuckGo"),
        (["stack overflow", "stackoverflow"], "https://stackoverflow.com/search?q=%@", "Stack Overflow")
    ]

    private static let directSites: [String: (url: String, display: String)] = [
        "youtube": ("https://www.youtube.com", "YouTube"),
        "you tube": ("https://www.youtube.com", "YouTube"),
        "google": ("https://www.google.com", "Google"),
        "gmail": ("https://mail.google.com", "Gmail"),
        "github": ("https://github.com", "GitHub"),
        "draw.io": ("https://app.diagrams.net/?splash=0", "draw.io"),
        "drawio": ("https://app.diagrams.net/?splash=0", "draw.io"),
        "diagrams.net": ("https://app.diagrams.net/?splash=0", "draw.io"),
        "chatgpt": ("https://chatgpt.com", "ChatGPT"),
        "claude": ("https://claude.ai", "Claude"),
        "notion": ("https://www.notion.so", "Notion"),
        "figma": ("https://www.figma.com", "Figma"),
        "reddit": ("https://www.reddit.com", "Reddit"),
        "wikipedia": ("https://en.wikipedia.org", "Wikipedia"),
        "linkedin": ("https://www.linkedin.com", "LinkedIn")
    ]

    static func parse(_ raw: String) -> AgentStep? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= 300, !text.contains(where: \.isNewline) else { return nil }
        while let last = text.last, [".", "!", "?"].contains(last) { text.removeLast() }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = text.lowercased()

        // Never fast-path multi-step diagram creation — let Qwen design the diagram.
        if AgentPromptBuilder.isDiagramGoal(text) { return nil }

        // Detect optional browser preference ("in chrome", "in safari", etc.).
        var browser = "chrome"
        var cleaned = text
        for (name, _) in AgentStep.browserBundleIDs {
            if let range = cleaned.range(of: #"(?i)\s+(?:in|on|with|using)\s+\#(name)\b"#, options: .regularExpression) {
                browser = name
                cleaned.removeSubrange(range)
                cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
                break
            }
        }
        let cleanLower = cleaned.lowercased()

        // 1. "open <site> and search [for] <query>" / "go to <site> and search [for] <query>"
        for entry in searchTemplates {
            for site in entry.names {
                let patterns = [
                    #"^(?:please\s+)?(?:open|go to|launch)\s+\#(site)(?:\.com)?(?:\s+website)?\s+(?:and\s+|then\s+)?(?:search|look up|find)(?:\s+for)?\s+(.+)$"#,
                    #"^(?:please\s+)?(?:search|look up|find)\s+(?:on\s+|in\s+)?\#(site)(?:\.com)?(?:\s+for)?\s+(.+)$"#,
                    #"^(?:please\s+)?(?:search|look up|find)(?:\s+for)?\s+(.+?)\s+(?:on|in)\s+\#(site)(?:\.com)?$"#
                ]
                for pattern in patterns {
                    if let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
                       let match = regex.firstMatch(in: cleaned, range: NSRange(cleaned.startIndex..., in: cleaned)),
                       let qRange = Range(match.range(at: 1), in: cleaned) {
                        let query = String(cleaned[qRange]).trimmingCharacters(in: CharacterSet(charactersIn: " \"'“”"))
                        if !query.isEmpty, let url = searchURL(template: entry.template, query: query) {
                            return AgentStep(thought: "Searching \(entry.display) for “\(query)”",
                                             action: .openURL(url: url, browser: browser))
                        }
                    }
                }
            }
        }

        // 2. Generic "search [for] <query>" or "google <query>"
        let genericSearchPatterns = [
            #"^(?:please\s+)?(?:open\s+chrome\s+(?:and\s+|then\s+)?)?(?:search|look up)(?:\s+for)?\s+(.+)$"#,
            #"^(?:please\s+)?google\s+(.+)$"#
        ]
        for pattern in genericSearchPatterns {
            if let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
               let match = regex.firstMatch(in: cleaned, range: NSRange(cleaned.startIndex..., in: cleaned)),
               let qRange = Range(match.range(at: 1), in: cleaned) {
                let query = String(cleaned[qRange]).trimmingCharacters(in: CharacterSet(charactersIn: " \"'“”"))
                if !query.isEmpty, !query.lowercased().contains(" and "),
                   let url = searchURL(template: "https://www.google.com/search?q=%@", query: query) {
                    return AgentStep(thought: "Searching Google for “\(query)”",
                                     action: .openURL(url: url, browser: browser))
                }
            }
        }

        // 3. Direct single-step "open <site or app>" (only if no follow-up "and"/"then")
        if !cleanLower.contains(" and ") && !cleanLower.contains(" then ") {
            for verb in ["open ", "go to ", "launch ", "please open "] where cleanLower.hasPrefix(verb) {
                var target = String(cleaned.dropFirst(verb.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                if target.lowercased().hasSuffix(" website") { target = String(target.dropLast(8)).trimmingCharacters(in: .whitespaces) }
                let targetLower = target.lowercased()
                if let site = directSites[targetLower], let url = URL(string: site.url) {
                    return AgentStep(thought: "Opening \(site.display)",
                                     action: .openURL(url: url, browser: browser))
                }
                if targetLower.contains(".") && !targetLower.contains(" ") {
                    let candidate = targetLower.hasPrefix("http://") || targetLower.hasPrefix("https://") ? target : "https://" + target
                    if let url = AgentStep.validateURL(candidate) {
                        return AgentStep(thought: "Opening \(url.host ?? target)",
                                         action: .openURL(url: url, browser: browser))
                    }
                }
                if !AgentStep.blockedAppNames.contains(targetLower),
                   AgentStep.browserBundleIDs[targetLower] != nil || VoiceAction.applications[targetLower] != nil {
                    return AgentStep(thought: "Opening \(target)", action: .openApp(name: target))
                }
            }
        }

        // 4. Instant direct scroll / key / literal type commands
        if let direct = DesktopInput.parse(lower.hasPrefix("type ") ? text : lower) {
            switch direct {
            case .scroll(let dy):
                return AgentStep(thought: dy > 0 ? "Scrolling up" : "Scrolling down",
                                 action: .scroll(x: 500, y: 500, dy: dy * 2))
            case .key(let k):
                return AgentStep(thought: "Pressing \(k)", action: .key(name: k))
            case .type(let literal):
                return AgentStep(thought: "Typing “\(literal)”", action: .type(text: literal, submit: false))
            default: break
            }
        }
        return nil
    }

    private static func searchURL(template: String, query: String) -> URL? {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&+=?#/")
        guard let encoded = query.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        return URL(string: String(format: template, encoded))
    }
}

/// Builds concise, structured per-step prompts for Qwen4 during live agent runs.
enum AgentPromptBuilder {
    static func isDiagramGoal(_ goal: String) -> Bool {
        let lower = goal.lowercased()
        let wantsDiagram = lower.contains("diagram") || lower.contains("architecture") || lower.contains("flowchart")
        let hasCreateVerb = lower.contains("draw ") || lower.contains("create ") || lower.contains("design ") ||
            lower.contains("build ") || lower.contains("make ")
        return wantsDiagram && (hasCreateVerb || lower.contains("draw.io") || lower.contains("drawio") || lower.contains("diagrams.net"))
    }

    static func prompt(goal: String, frontApp: String, step: Int, maxSteps: Int, history: [String]) -> String {
        var lines = [
            "Goal: \(goal)",
            "App: \(frontApp) | Step \(step)/\(maxSteps)"
        ]
        if !history.isEmpty {
            lines.append("Done:\n" + history.suffix(6).joined(separator: "\n"))
        }
        if isDiagramGoal(goal) && step == 1 {
            lines.append("""
                Return ONLY ONE JSON object using draw_diagram to open the complete editable diagram in draw.io (Chrome):
                {"action":"draw_diagram","app":"chrome","title":"Short Title","nodes":[{"id":"c","label":"Web App","tier":0,"kind":"client"},{"id":"gw","label":"API Gateway","tier":1,"kind":"gateway"},{"id":"s1","label":"Core Service","tier":2,"kind":"service"},{"id":"db","label":"Database","tier":3,"kind":"database"}],"edges":[{"from":"c","to":"gw","label":"HTTPS"},{"from":"gw","to":"s1"},{"from":"s1","to":"db","label":"SQL"}],"thought":"Drawing architecture in draw.io"}
                Use 5-10 relevant nodes (tier 0..3; kind: client|gateway|service|cache|queue|database) and edges for the user's requested app. Output ONLY valid JSON.
                """)
            return lines.joined(separator: "\n")
        }
        lines.append("""
            Return ONLY ONE JSON object (0-1000 top-left grid). Prefer direct search URLs (e.g. youtube.com/results?search_query=..., google.com/search?q=...) in open_url instead of clicking search boxes:
            {"action":"open_url","url":"https://...","app":"chrome","thought":"..."}
            {"action":"open_app","app":"Chrome","thought":"..."}
            {"action":"click","x":500,"y":300,"thought":"..."}
            {"action":"double_click","x":500,"y":300,"thought":"..."}
            {"action":"drag","from_x":100,"from_y":220,"to_x":420,"to_y":280,"thought":"..."}
            {"action":"type","text":"...","submit":false,"thought":"..."}
            {"action":"key","key":"return","thought":"..."}
            {"action":"hotkey","keys":["command","l"],"thought":"..."}
            {"action":"scroll","x":500,"y":500,"dy":-4,"thought":"..."}
            {"action":"wait","ms":1000,"thought":"..."}
            {"action":"ask_user","question":"..."}
            {"action":"done","summary":"..."}
            """)
        return lines.joined(separator: "\n")
    }
}

private struct AgentIssue: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

/// Executes a single validated `AgentAction` on macOS using NSWorkspace and Quartz.
@MainActor
enum AgentExecutor {
    static func execute(_ action: AgentAction, display: CGDirectDisplayID, overlay: DesktopOverlay) async throws -> String {
        try Task.checkCancellation()
        switch action {
        case .openURL(let url, let browser):
            try await openURL(url, browser: browser)
            return "Opened \(url.host ?? url.absoluteString)."
        case .openApp(let name):
            try await openApp(named: name)
            return "Opened \(name)."
        case .drawDiagram(let title, let nodes, let edges, let browser):
            guard let url = DrawIOBuilder.url(title: title, nodes: nodes, edges: edges) else {
                throw AgentIssue("Couldn’t encode the draw.io diagram URL.")
            }
            try await openURL(url, browser: browser ?? "chrome")
            return "Opened “\(title)” in draw.io with \(nodes.count) components and \(edges.count) connections."
        case .wait(let ms):
            try await Task.sleep(for: .milliseconds(ms))
            return "Waited \(ms) ms."
        case .annotate(let x, let y, let style, let label):
            let point = CGPoint(x: Double(x) / 1000, y: Double(y) / 1000)
            try overlay.highlight(display: display, point: point, bounds: nil, style: style, label: label)
            return "Annotated \(label)."
        case .askUser(let q): return q
        case .done(let summary): return summary
        case .click, .move, .drag, .type, .key, .hotkey, .scroll:
            try await postInput(action, display: display)
            return action.title
        }
    }

    private static func openURL(_ url: URL, browser: String?) async throws {
        let workspace = NSWorkspace.shared
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        if let browser, let bundleID = AgentStep.browserBundleIDs[browser.lowercased()],
           let appURL = workspace.urlForApplication(withBundleIdentifier: bundleID) {
            let launched = try await workspace.open([url], withApplicationAt: appURL, configuration: config)
            for _ in 0..<25 where !launched.isActive {
                try await Task.sleep(for: .milliseconds(80))
            }
            return
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            workspace.open(url, configuration: config) { _, error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume() }
            }
        }
        try await Task.sleep(for: .milliseconds(350))
    }

    private static func openApp(named rawName: String) async throws {
        let lower = rawName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !AgentStep.blockedAppNames.contains(lower) else {
            throw AgentIssue("Blocked opening protected app \(rawName).")
        }
        if lower == "draw.io" || lower == "drawio" || lower == "diagrams.net" {
            if let url = URL(string: "https://app.diagrams.net/?splash=0") {
                try await openURL(url, browser: "chrome")
                return
            }
        }
        let workspace = NSWorkspace.shared
        var appURL: URL?
        if let bundleID = AgentStep.browserBundleIDs[lower] ?? VoiceAction.applications[lower]?.id {
            appURL = workspace.urlForApplication(withBundleIdentifier: bundleID)
        }
        if appURL == nil {
            let roots = [URL(fileURLWithPath: "/Applications"), URL(fileURLWithPath: "/System/Applications"),
                         FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications")]
            outer: for root in roots {
                guard let items = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { continue }
                for item in items where item.pathExtension.lowercased() == "app" {
                    let stem = item.deletingPathExtension().lastPathComponent.lowercased()
                    if stem == lower || stem.contains(lower) {
                        if let bundleID = Bundle(url: item)?.bundleIdentifier,
                           AgentStep.blockedBundleIDs.contains(bundleID) {
                            throw AgentIssue("Blocked opening protected app \(rawName).")
                        }
                        appURL = item
                        break outer
                    }
                }
            }
        }
        guard let targetURL = appURL else {
            throw AgentIssue("I couldn’t find \(rawName) installed on this Mac.")
        }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        let launched = try await workspace.openApplication(at: targetURL, configuration: config)
        for _ in 0..<25 where !launched.isActive {
            try await Task.sleep(for: .milliseconds(80))
        }
    }

    private static func validateForeground(display: CGDirectDisplayID) throws -> (pid: pid_t, area: DesktopArea) {
        try Task.checkCancellation()
        guard AXIsProcessTrusted(), CGPreflightPostEventAccess() else {
            throw AgentIssue("Allow Anees in System Settings → Privacy & Security → Accessibility.")
        }
        guard !IsSecureEventInputEnabled() else {
            throw AgentIssue("Paused: secure password field is active.")
        }
        guard let app = NSWorkspace.shared.frontmostApplication, app.isActive,
              app.activationPolicy == .regular, app.processIdentifier > 0,
              app.processIdentifier != getpid() else {
            throw AgentIssue("Bring a target app window to the front.")
        }
        if let id = app.bundleIdentifier, AgentStep.blockedBundleIDs.contains(id) {
            throw AgentIssue("Paused: \(app.localizedName ?? id) is protected from autonomous input.")
        }
        guard display == CGMainDisplayID(), let screen = NSScreen.screens.first,
              (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == display else {
            throw AgentIssue("The main display is unavailable.")
        }
        let area = try DesktopArea(bounds: CGDisplayBounds(display), frame: screen.frame, visible: screen.visibleFrame)
        return (app.processIdentifier, area)
    }

    private static func postInput(_ action: AgentAction, display: CGDirectDisplayID) async throws {
        let (_, area) = try validateForeground(display: display)
        guard let source = CGEventSource(stateID: .hidSystemState) else {
            throw AgentIssue("Couldn’t create input event source.")
        }

        func sendKey(_ code: Int, flags: CGEventFlags = [], unicode: [UInt16] = []) throws {
            _ = try validateForeground(display: display)
            guard let down = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(code), keyDown: true),
                  let up = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(code), keyDown: false) else {
                throw AgentIssue("Couldn’t create key event.")
            }
            for event in [down, up] {
                event.flags = flags
                if !unicode.isEmpty { event.keyboardSetUnicodeString(stringLength: unicode.count, unicodeString: unicode) }
                event.post(tap: .cghidEventTap)
            }
        }

        switch action {
        case .move(let x, let y):
            let pt = try area.point(x: x, y: y)
            CGWarpMouseCursorPosition(pt)
            CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: pt, mouseButton: .left)?
                .post(tap: .cghidEventTap)
        case .click(let x, let y, let button, let clicks):
            let pt = try area.point(x: x, y: y)
            CGWarpMouseCursorPosition(pt)
            CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: pt, mouseButton: .left)?
                .post(tap: .cghidEventTap)
            try await Task.sleep(for: .milliseconds(30))
            let downType: CGEventType = button == .right ? .rightMouseDown : .leftMouseDown
            let upType: CGEventType = button == .right ? .rightMouseUp : .leftMouseUp
            let mouseButton: CGMouseButton = button == .right ? .right : .left
            for count in 1...clicks {
                _ = try validateForeground(display: display)
                guard let down = CGEvent(mouseEventSource: source, mouseType: downType, mouseCursorPosition: pt, mouseButton: mouseButton),
                      let up = CGEvent(mouseEventSource: source, mouseType: upType, mouseCursorPosition: pt, mouseButton: mouseButton) else {
                    throw AgentIssue("Couldn’t create mouse click.")
                }
                down.setIntegerValueField(.mouseEventClickState, value: Int64(count))
                up.setIntegerValueField(.mouseEventClickState, value: Int64(count))
                down.post(tap: .cghidEventTap)
                up.post(tap: .cghidEventTap)
                if count < clicks { try await Task.sleep(for: .milliseconds(45)) }
            }
        case .drag(let fx, let fy, let tx, let ty):
            let start = try area.point(x: fx, y: fy)
            let end = try area.point(x: tx, y: ty)
            CGWarpMouseCursorPosition(start)
            CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: start, mouseButton: .left)?
                .post(tap: .cghidEventTap)
            try await Task.sleep(for: .milliseconds(40))
            guard let down = CGEvent(mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: start, mouseButton: .left) else {
                throw AgentIssue("Couldn’t start drag.")
            }
            down.post(tap: .cghidEventTap)
            let steps = 14
            for i in 1...steps {
                try await Task.sleep(for: .milliseconds(22))
                _ = try validateForeground(display: display)
                let t = CGFloat(i) / CGFloat(steps)
                let p = CGPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t)
                CGWarpMouseCursorPosition(p)
                CGEvent(mouseEventSource: source, mouseType: .leftMouseDragged, mouseCursorPosition: p, mouseButton: .left)?
                    .post(tap: .cghidEventTap)
            }
            try await Task.sleep(for: .milliseconds(35))
            CGEvent(mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: end, mouseButton: .left)?
                .post(tap: .cghidEventTap)
        case .type(let text, let submit):
            var units = [UInt16]()
            for ch in text {
                if ch == "\n" {
                    if !units.isEmpty { try sendKey(0, unicode: units); units.removeAll(keepingCapacity: true) }
                    try sendKey(kVK_Return)
                    continue
                }
                if units.count + ch.utf16.count > 16 {
                    try sendKey(0, unicode: units)
                    units.removeAll(keepingCapacity: true)
                    try await Task.sleep(for: .milliseconds(12))
                }
                units.append(contentsOf: ch.utf16)
            }
            if !units.isEmpty { try sendKey(0, unicode: units) }
            if submit {
                try await Task.sleep(for: .milliseconds(25))
                try sendKey(kVK_Return)
            }
        case .key(let name):
            guard let code = AgentStep.keyCodes[name] else { throw AgentIssue("Unsupported key \(name).") }
            try sendKey(code)
        case .hotkey(let mods, let key):
            guard let code = AgentStep.keyCodes[key] else { throw AgentIssue("Unsupported shortcut key \(key).") }
            var flags: CGEventFlags = []
            for mod in mods {
                switch mod {
                case "command": flags.insert(.maskCommand)
                case "shift": flags.insert(.maskShift)
                case "option": flags.insert(.maskAlternate)
                case "control": flags.insert(.maskControl)
                default: break
                }
            }
            try sendKey(code, flags: flags)
        case .scroll(let x, let y, let dy):
            let pt = try area.point(x: x, y: y)
            CGWarpMouseCursorPosition(pt)
            guard let event = CGEvent(scrollWheelEvent2Source: source, units: .line, wheelCount: 1,
                                      wheel1: Int32(dy), wheel2: 0, wheel3: 0) else {
                throw AgentIssue("Couldn’t create scroll event.")
            }
            event.location = pt
            event.post(tap: .cghidEventTap)
        default: break
        }
    }
}
#endif
