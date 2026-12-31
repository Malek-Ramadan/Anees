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

struct DiagramShape: Equatable {
    let id: String
    let kind: String
    let label: String
    let x: Int
    let y: Int
    let width: Int
    let height: Int
    let fill: String?
    let stroke: String?
    let rotation: Int
}

struct FolderCategoryPlan: Equatable {
    let name: String
    let files: [String]
}

struct CanvasPoint: Equatable, Sendable {
    let x: Int
    let y: Int
}

/// Pure-Swift SVG path `d` parser and curve tessellator (`M/m`, `L/l`, `H/h`, `V/v`,
/// `Q/q`, `T/t`, `C/c`, `S/s`, `A/a`, `Z/z`) producing continuous stroke polylines
/// so Qwen can draw any arbitrary organic or geometric illustration on a paint canvas.
enum SVGPathTessellator {
    private static func tokenize(_ d: String) -> [String] {
        var tokens: [String] = []
        let chars = Array(d)
        var i = 0
        while i < chars.count {
            let ch = chars[i]
            if ch.isWhitespace || ch == "," {
                i += 1
                continue
            }
            if ch.isLetter {
                tokens.append(String(ch))
                i += 1
                continue
            }
            if ch == "+" || ch == "-" || ch == "." || ch.isNumber {
                var num = String(ch)
                var hasDot = (ch == ".")
                var hasExp = false
                i += 1
                while i < chars.count {
                    let c = chars[i]
                    if c.isNumber {
                        num.append(c); i += 1
                    } else if c == "." && !hasDot && !hasExp {
                        hasDot = true; num.append(c); i += 1
                    } else if (c == "e" || c == "E") && !hasExp {
                        hasExp = true; num.append(c); i += 1
                        if i < chars.count && (chars[i] == "+" || chars[i] == "-") {
                            num.append(chars[i]); i += 1
                        }
                    } else {
                        break
                    }
                }
                tokens.append(num)
                continue
            }
            i += 1
        }
        return tokens
    }

    /// `detail` is how much the path will be enlarged afterwards, so small pictures keep smooth curves.
    static func tessellate(_ d: String, detail: Double = 1) -> [[(Double, Double)]] {
        let tokens = tokenize(d)
        guard !tokens.isEmpty else { return [] }
        var idx = 0
        var cmd: Character = "M"
        var cur = (0.0, 0.0)
        var start = (0.0, 0.0)
        var lastCtrl: (Double, Double)? = nil
        var lastCmd: Character = " "
        var polylines: [[(Double, Double)]] = []
        var current: [(Double, Double)] = []

        func isCommand(_ s: String) -> Bool {
            s.count == 1 && s.first?.isLetter == true
        }
        func nextNum() -> Double? {
            guard idx < tokens.count, !isCommand(tokens[idx]), let v = Double(tokens[idx]) else { return nil }
            idx += 1
            return v
        }
        func flush() {
            if current.count >= 2 { polylines.append(current) }
            current.removeAll()
        }
        func appendPoint(_ p: (Double, Double)) {
            if let last = current.last, hypot(last.0 - p.0, last.1 - p.1) < 0.75 { return }
            current.append(p)
        }
        func addQuad(p0: (Double, Double), p1: (Double, Double), p2: (Double, Double)) {
            let approxLen = hypot(p1.0 - p0.0, p1.1 - p0.1) + hypot(p2.0 - p1.0, p2.1 - p1.1)
            let steps = max(6, min(detail > 1 ? 40 : 16, Int((approxLen * detail / 22.0).rounded())))
            for s in 1...steps {
                let t = Double(s) / Double(steps)
                let mt = 1.0 - t
                let x = mt * mt * p0.0 + 2 * mt * t * p1.0 + t * t * p2.0
                let y = mt * mt * p0.1 + 2 * mt * t * p1.1 + t * t * p2.1
                appendPoint((x, y))
            }
        }
        func addCubic(p0: (Double, Double), p1: (Double, Double), p2: (Double, Double), p3: (Double, Double)) {
            let approxLen = hypot(p1.0 - p0.0, p1.1 - p0.1) + hypot(p2.0 - p1.0, p2.1 - p1.1) + hypot(p3.0 - p2.0, p3.1 - p2.1)
            let steps = max(8, min(detail > 1 ? 40 : 18, Int((approxLen * detail / 22.0).rounded())))
            for s in 1...steps {
                let t = Double(s) / Double(steps)
                let mt = 1.0 - t
                let x = mt*mt*mt*p0.0 + 3*mt*mt*t*p1.0 + 3*mt*t*t*p2.0 + t*t*t*p3.0
                let y = mt*mt*mt*p0.1 + 3*mt*mt*t*p1.1 + 3*mt*t*t*p2.1 + t*t*t*p3.1
                appendPoint((x, y))
            }
        }
        func addArc(p0: (Double, Double), rxIn: Double, ryIn: Double, rotDeg: Double, largeArc: Bool, sweep: Bool, p1: (Double, Double)) {
            var rx = abs(rxIn), ry = abs(ryIn)
            guard rx > 1e-4, ry > 1e-4, hypot(p1.0 - p0.0, p1.1 - p0.1) > 1e-4 else {
                appendPoint(p1); return
            }
            let phi = rotDeg * Double.pi / 180.0
            let cosP = cos(phi), sinP = sin(phi)
            let dx2 = (p0.0 - p1.0) / 2.0, dy2 = (p0.1 - p1.1) / 2.0
            let x1p = cosP * dx2 + sinP * dy2
            let y1p = -sinP * dx2 + cosP * dy2
            let lam = (x1p * x1p) / (rx * rx) + (y1p * y1p) / (ry * ry)
            if lam > 1.0 { let s = sqrt(lam); rx *= s; ry *= s }
            let num = max(0.0, rx*rx*ry*ry - rx*rx*y1p*y1p - ry*ry*x1p*x1p)
            let den = max(1e-9, rx*rx*y1p*y1p + ry*ry*x1p*x1p)
            let sign = (largeArc == sweep) ? -1.0 : 1.0
            let coef = sign * sqrt(num / den)
            let cxp = coef * (rx * y1p / ry)
            let cyp = coef * (-ry * x1p / rx)
            let cx = cosP * cxp - sinP * cyp + (p0.0 + p1.0) / 2.0
            let cy = sinP * cxp + cosP * cyp + (p0.1 + p1.1) / 2.0
            func vecAngle(_ ux: Double, _ uy: Double, _ vx: Double, _ vy: Double) -> Double {
                let dot = ux * vx + uy * vy
                let mag = max(1e-9, hypot(ux, uy) * hypot(vx, vy))
                var a = acos(max(-1.0, min(1.0, dot / mag)))
                if ux * vy - uy * vx < 0 { a = -a }
                return a
            }
            let ux = (x1p - cxp) / rx, uy = (y1p - cyp) / ry
            let vx = (-x1p - cxp) / rx, vy = (-y1p - cyp) / ry
            let theta1 = vecAngle(1, 0, ux, uy)
            var dTheta = vecAngle(ux, uy, vx, vy)
            if !sweep && dTheta > 0 { dTheta -= 2 * Double.pi }
            if sweep && dTheta < 0 { dTheta += 2 * Double.pi }
            let steps = max(6, min(detail > 1 ? 48 : 20, Int((abs(dTheta) * max(rx, ry) * detail / 20.0).rounded())))
            for s in 1...steps {
                let a = theta1 + dTheta * (Double(s) / Double(steps))
                let ex = rx * cos(a), ey = ry * sin(a)
                let x = cosP * ex - sinP * ey + cx
                let y = sinP * ex + cosP * ey + cy
                appendPoint((x, y))
            }
        }

        while idx < tokens.count && polylines.count < 48 {
            if isCommand(tokens[idx]) {
                cmd = tokens[idx].first!
                idx += 1
            }
            let rel = cmd.isLowercase
            let upper = Character(cmd.uppercased())
            switch upper {
            case "M":
                guard let x = nextNum(), let y = nextNum() else { idx += 1; continue }
                flush()
                cur = rel ? (cur.0 + x, cur.1 + y) : (x, y)
                start = cur
                current = [cur]
                lastCtrl = nil
                lastCmd = upper
                // Subsequent coordinate pairs after M/m are implicit L/l.
                cmd = rel ? "l" : "L"
            case "L":
                guard let x = nextNum(), let y = nextNum() else { idx += 1; continue }
                cur = rel ? (cur.0 + x, cur.1 + y) : (x, y)
                if current.isEmpty { current = [cur] } else { appendPoint(cur) }
                lastCtrl = nil
                lastCmd = upper
            case "H":
                guard let x = nextNum() else { idx += 1; continue }
                cur = rel ? (cur.0 + x, cur.1) : (x, cur.1)
                if current.isEmpty { current = [cur] } else { appendPoint(cur) }
                lastCtrl = nil
                lastCmd = upper
            case "V":
                guard let y = nextNum() else { idx += 1; continue }
                cur = rel ? (cur.0, cur.1 + y) : (cur.0, y)
                if current.isEmpty { current = [cur] } else { appendPoint(cur) }
                lastCtrl = nil
                lastCmd = upper
            case "Q":
                guard let cx = nextNum(), let cy = nextNum(), let x = nextNum(), let y = nextNum() else { idx += 1; continue }
                let ctrl = rel ? (cur.0 + cx, cur.1 + cy) : (cx, cy)
                let end = rel ? (cur.0 + x, cur.1 + y) : (x, y)
                if current.isEmpty { current = [cur] }
                addQuad(p0: cur, p1: ctrl, p2: end)
                cur = end; lastCtrl = ctrl; lastCmd = upper
            case "T":
                guard let x = nextNum(), let y = nextNum() else { idx += 1; continue }
                let ctrl: (Double, Double)
                if (lastCmd == "Q" || lastCmd == "T"), let prev = lastCtrl {
                    ctrl = (2 * cur.0 - prev.0, 2 * cur.1 - prev.1)
                } else {
                    ctrl = cur
                }
                let end = rel ? (cur.0 + x, cur.1 + y) : (x, y)
                if current.isEmpty { current = [cur] }
                addQuad(p0: cur, p1: ctrl, p2: end)
                cur = end; lastCtrl = ctrl; lastCmd = upper
            case "C":
                guard let c1x = nextNum(), let c1y = nextNum(),
                      let c2x = nextNum(), let c2y = nextNum(),
                      let x = nextNum(), let y = nextNum() else { idx += 1; continue }
                let c1 = rel ? (cur.0 + c1x, cur.1 + c1y) : (c1x, c1y)
                let c2 = rel ? (cur.0 + c2x, cur.1 + c2y) : (c2x, c2y)
                let end = rel ? (cur.0 + x, cur.1 + y) : (x, y)
                if current.isEmpty { current = [cur] }
                addCubic(p0: cur, p1: c1, p2: c2, p3: end)
                cur = end; lastCtrl = c2; lastCmd = upper
            case "S":
                guard let c2x = nextNum(), let c2y = nextNum(),
                      let x = nextNum(), let y = nextNum() else { idx += 1; continue }
                let c1: (Double, Double)
                if (lastCmd == "C" || lastCmd == "S"), let prev = lastCtrl {
                    c1 = (2 * cur.0 - prev.0, 2 * cur.1 - prev.1)
                } else {
                    c1 = cur
                }
                let c2 = rel ? (cur.0 + c2x, cur.1 + c2y) : (c2x, c2y)
                let end = rel ? (cur.0 + x, cur.1 + y) : (x, y)
                if current.isEmpty { current = [cur] }
                addCubic(p0: cur, p1: c1, p2: c2, p3: end)
                cur = end; lastCtrl = c2; lastCmd = upper
            case "A":
                guard let rx = nextNum(), let ry = nextNum(), let rot = nextNum(),
                      let large = nextNum(), let sweep = nextNum(),
                      let x = nextNum(), let y = nextNum() else { idx += 1; continue }
                let end = rel ? (cur.0 + x, cur.1 + y) : (x, y)
                if current.isEmpty { current = [cur] }
                addArc(p0: cur, rxIn: rx, ryIn: ry, rotDeg: rot, largeArc: large != 0, sweep: sweep != 0, p1: end)
                cur = end; lastCtrl = nil; lastCmd = upper
            case "Z":
                if !current.isEmpty {
                    appendPoint(start)
                    flush()
                }
                cur = start; lastCtrl = nil; lastCmd = upper
            default:
                idx += 1
            }
        }
        flush()
        return polylines
    }

    /// Exact outlines of every element in an `<svg>`, in the picture's own coordinates. Unlike
    /// `parseSVGMarkup`, nothing is rounded, clamped to the canvas or raised to a minimum size,
    /// so an eye of radius 3 stays small and centred.
    static func outlines(inSVG markup: String, detail: Double = 4) -> [[(Double, Double)]] {
        guard let tags = try? NSRegularExpression(pattern: #"<(path|circle|ellipse|rect|line|polygon|polyline)\b([^>]*)>"#, options: .caseInsensitive),
              let pairs = try? NSRegularExpression(pattern: #"([A-Za-z][\w:-]*)\s*=\s*(?:"([^"]*)"|'([^']*)')"#) else { return [] }
        let ns = markup as NSString
        var result: [[(Double, Double)]] = []
        for tag in tags.matches(in: markup, range: NSRange(location: 0, length: ns.length)).prefix(48) {
            let body = ns.substring(with: tag.range(at: 2)) as NSString
            var attributes: [String: String] = [:]
            for pair in pairs.matches(in: body as String, range: NSRange(location: 0, length: body.length)) {
                let value = pair.range(at: 2).location != NSNotFound ? pair.range(at: 2) : pair.range(at: 3)
                attributes[body.substring(with: pair.range(at: 1)).lowercased()] = body.substring(with: value)
            }
            func number(_ name: String) -> Double? {
                attributes[name].flatMap { Double($0.trimmingCharacters(in: .whitespaces)) }.flatMap { $0.isFinite ? $0 : nil }
            }
            func ellipse(_ rx: Double, _ ry: Double) {
                guard rx > 0, ry > 0 else { return }
                let cx = number("cx") ?? 0, cy = number("cy") ?? 0
                let count = max(20, min(56, 20 + Int(max(rx, ry) * detail / 6)))
                result.append((0...count).map {
                    let angle = 2 * Double.pi * Double($0) / Double(count)
                    return (cx + rx * cos(angle), cy + ry * sin(angle))
                })
            }
            let kind = ns.substring(with: tag.range(at: 1)).lowercased()
            switch kind {
            case "path":
                result += tessellate(attributes["d"] ?? "", detail: detail)
            case "circle":
                if let r = number("r") { ellipse(r, r) }
            case "ellipse":
                if let rx = number("rx") ?? number("ry") { ellipse(rx, number("ry") ?? rx) }
            case "rect":
                guard let w = number("width"), let h = number("height"), w > 0, h > 0 else { continue }
                let x = number("x") ?? 0, y = number("y") ?? 0
                result.append([(x, y), (x + w, y), (x + w, y + h), (x, y + h), (x, y)])
            case "line":
                result.append([(number("x1") ?? 0, number("y1") ?? 0), (number("x2") ?? 0, number("y2") ?? 0)])
            default:
                var points = coordinatePairs(attributes["points"] ?? "")
                guard points.count >= 2 else { continue }
                if kind == "polygon" { points.append(points[0]) }
                result.append(points)
            }
        }
        return result
    }

    /// Reads "10,20 30,40" and "10 20 30 40" alike.
    static func coordinatePairs(_ text: String) -> [(Double, Double)] {
        let numbers = text.split(whereSeparator: { $0.isWhitespace || $0 == "," }).compactMap { Double($0) }.filter(\.isFinite)
        return stride(from: 0, to: numbers.count - 1, by: 2).map { (numbers[$0], numbers[$0 + 1]) }
    }

    /// Lightweight parser for inline `<svg>` snippets (`<path d="...">`, `<circle>`, `<ellipse>`,
    /// `<rect>`, `<line>`, `<polygon>`, `<polyline>`), turning raw SVG into `CanvasShape` items.
    static func parseSVGMarkup(_ markup: String) -> [CanvasShape] {
        var shapes: [CanvasShape] = []
        let tagPattern = #"<(path|circle|ellipse|rect|line|polygon|polyline)\b([^>]*)/?>"#
        guard let tagRegex = try? NSRegularExpression(pattern: tagPattern, options: .caseInsensitive) else { return [] }
        let ns = markup as NSString
        func attr(_ name: String, in attrs: String) -> String? {
            // Not a plain word boundary: "width" must not match inside "stroke-width".
            let p = #"(?<![\w-])"# + name + #"\s*=\s*["']([^"']+)["']"#
            guard let rx = try? NSRegularExpression(pattern: p, options: .caseInsensitive),
                  let m = rx.firstMatch(in: attrs, range: NSRange(location: 0, length: (attrs as NSString).length)),
                  m.numberOfRanges >= 2 else { return nil }
            return (attrs as NSString).substring(with: m.range(at: 1))
        }
        func num(_ name: String, in attrs: String) -> Int? {
            guard let s = attr(name, in: attrs), let d = Double(s.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
            return Int(d.rounded())
        }
        let matches = tagRegex.matches(in: markup, range: NSRange(location: 0, length: ns.length))
        for m in matches.prefix(24) {
            let tag = ns.substring(with: m.range(at: 1)).lowercased()
            let attrs = ns.substring(with: m.range(at: 2))
            switch tag {
            case "path":
                if let d = attr("d", in: attrs), !d.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    shapes.append(CanvasShape.fromSVGPath(d))
                }
            case "circle":
                if let cx = num("cx", in: attrs), let cy = num("cy", in: attrs), let r = num("r", in: attrs) {
                    shapes.append(CanvasShape(kind: "circle", x: cx - r, y: cy - r, width: r * 2, height: r * 2))
                }
            case "ellipse":
                if let cx = num("cx", in: attrs), let cy = num("cy", in: attrs),
                   let rx = num("rx", in: attrs), let ry = num("ry", in: attrs) {
                    shapes.append(CanvasShape(kind: "ellipse", x: cx - rx, y: cy - ry, width: rx * 2, height: ry * 2))
                }
            case "rect":
                if let x = num("x", in: attrs), let y = num("y", in: attrs),
                   let w = num("width", in: attrs), let h = num("height", in: attrs) {
                    shapes.append(CanvasShape(kind: "rectangle", x: x, y: y, width: w, height: h))
                }
            case "line":
                if let x1 = num("x1", in: attrs), let y1 = num("y1", in: attrs),
                   let x2 = num("x2", in: attrs), let y2 = num("y2", in: attrs) {
                    shapes.append(CanvasShape(kind: "line", x: min(x1, x2), y: min(y1, y2),
                                              width: max(12, abs(x2 - x1)), height: max(12, abs(y2 - y1)),
                                              points: [CanvasPoint(x: x1, y: y1), CanvasPoint(x: x2, y: y2)]))
                }
            case "polygon", "polyline":
                if let rawPts = attr("points", in: attrs) {
                    let nums = rawPts.replacingOccurrences(of: ",", with: " ")
                        .split(whereSeparator: { $0.isWhitespace })
                        .compactMap { Double($0) }
                    var pts: [CanvasPoint] = []
                    var i = 0
                    while i + 1 < nums.count {
                        pts.append(CanvasPoint(x: Int(nums[i].rounded()), y: Int(nums[i + 1].rounded())))
                        i += 2
                    }
                    if pts.count >= 2 {
                        let xs = pts.map(\.x), ys = pts.map(\.y)
                        shapes.append(CanvasShape(kind: tag, x: xs.min() ?? 0, y: ys.min() ?? 0,
                                                  width: max(12, (xs.max() ?? 100) - (xs.min() ?? 0)),
                                                  height: max(12, (ys.max() ?? 100) - (ys.min() ?? 0)),
                                                  points: pts))
                    }
                }
            default: break
            }
        }
        return shapes
    }
}

/// High-level vector shape or SVG path rendered as mouse strokes on a paint/canvas app
/// in canvas-relative 0–1000 coordinates.
struct CanvasShape: Equatable, Sendable {
    let kind: String
    let x: Int
    let y: Int
    let width: Int
    let height: Int
    let points: [CanvasPoint]
    let rotation: Double
    let startDeg: Double
    let endDeg: Double
    let repeatCount: Int
    let svgPath: String?

    init(kind: String, x: Int, y: Int, width: Int, height: Int,
         points: [CanvasPoint] = [], rotation: Double = 0,
         startDeg: Double = 0, endDeg: Double = 180,
         repeatCount: Int = 1, svgPath: String? = nil) {
        self.kind = kind
        self.x = max(0, min(1000, x))
        self.y = max(0, min(1000, y))
        self.width = max(12, min(1000, width))
        self.height = max(12, min(1000, height))
        self.points = points.map { CanvasPoint(x: max(0, min(1000, $0.x)), y: max(0, min(1000, $0.y))) }
        self.rotation = rotation
        self.startDeg = startDeg
        self.endDeg = endDeg
        self.repeatCount = max(1, min(16, repeatCount))
        self.svgPath = svgPath
    }

    static func fromSVGPath(_ d: String) -> CanvasShape {
        let polys = SVGPathTessellator.tessellate(d)
        let allPts = polys.flatMap { $0 }
        let minX = Int((allPts.map(\.0).min() ?? 0).rounded())
        let minY = Int((allPts.map(\.1).min() ?? 0).rounded())
        let maxX = Int((allPts.map(\.0).max() ?? 100).rounded())
        let maxY = Int((allPts.map(\.1).max() ?? 100).rounded())
        return CanvasShape(kind: "path",
                           x: max(0, min(1000, minX)), y: max(0, min(1000, minY)),
                           width: max(12, min(1000, maxX - minX)), height: max(12, min(1000, maxY - minY)),
                           svgPath: d)
    }

    /// True if this shape uses curved/organic geometry where smooth continuous Pencil/Brush strokes shine.
    var prefersContinuousStroke: Bool {
        if svgPath != nil { return true }
        switch kind.lowercased() {
        case "circle", "ellipse", "oval", "arc", "curve", "bezier", "spline",
             "petal", "leaf", "teardrop", "heart", "cloud", "crescent", "moon":
            return true
        default:
            return points.count >= 5 || repeatCount > 1
        }
    }

    /// Generates continuous stroke polylines in canvas-relative 0–1000 coordinates.
    func polylines() -> [[CanvasPoint]] {
        if let d = svgPath, !d.isEmpty {
            return SVGPathTessellator.tessellate(d).compactMap { raw in
                let pts = raw.map { CanvasPoint(x: max(0, min(1000, Int($0.0.rounded()))),
                                                y: max(0, min(1000, Int($0.1.rounded())))) }
                return pts.count >= 2 ? pts : nil
            }
        }

        let k = kind.lowercased()
        let x0 = Double(x)
        let y0 = Double(y)
        let x1 = Double(min(1000, x + width))
        let y1 = Double(min(1000, y + height))
        let cx = (x0 + x1) / 2.0
        let cy = (y0 + y1) / 2.0
        let rx = (x1 - x0) / 2.0
        let ry = (y1 - y0) / 2.0

        func clampPt(_ px: Double, _ py: Double) -> CanvasPoint {
            CanvasPoint(x: max(0, min(1000, Int(px.rounded()))),
                        y: max(0, min(1000, Int(py.rounded()))))
        }
        func rotate(_ pts: [(Double, Double)], deg: Double, around origin: (Double, Double)) -> [(Double, Double)] {
            guard abs(deg) > 0.1 else { return pts }
            let rad = deg * Double.pi / 180.0
            let c = cos(rad), s = sin(rad)
            return pts.map { (px, py) in
                let dx = px - origin.0, dy = py - origin.1
                return (origin.0 + dx * c - dy * s, origin.1 + dx * s + dy * c)
            }
        }
        func closePoly(_ pts: [(Double, Double)]) -> [(Double, Double)] {
            guard let f = pts.first, let l = pts.last, hypot(f.0 - l.0, f.1 - l.1) > 0.5 else { return pts }
            return pts + [f]
        }

        if !points.isEmpty {
            let dbl = points.map { (Double($0.x), Double($0.y)) }
            if (k == "curve" || k == "bezier" || k == "spline") && dbl.count >= 3 {
                var sampled: [(Double, Double)] = [dbl[0]]
                if dbl.count == 3 {
                    let steps = 12
                    for s in 1...steps {
                        let t = Double(s) / Double(steps), mt = 1 - t
                        sampled.append((
                            mt*mt*dbl[0].0 + 2*mt*t*dbl[1].0 + t*t*dbl[2].0,
                            mt*mt*dbl[0].1 + 2*mt*t*dbl[1].1 + t*t*dbl[2].1
                        ))
                    }
                } else if dbl.count == 4 {
                    let steps = 14
                    for s in 1...steps {
                        let t = Double(s) / Double(steps), mt = 1 - t
                        sampled.append((
                            mt*mt*mt*dbl[0].0 + 3*mt*mt*t*dbl[1].0 + 3*mt*t*t*dbl[2].0 + t*t*t*dbl[3].0,
                            mt*mt*mt*dbl[0].1 + 3*mt*mt*t*dbl[1].1 + 3*mt*t*t*dbl[2].1 + t*t*t*dbl[3].1
                        ))
                    }
                } else {
                    // Catmull-Rom smooth spline through all control points.
                    for i in 0..<(dbl.count - 1) {
                        let p0 = dbl[max(0, i - 1)]
                        let p1 = dbl[i]
                        let p2 = dbl[i + 1]
                        let p3 = dbl[min(dbl.count - 1, i + 2)]
                        for s in 1...6 {
                            let t = Double(s) / 6.0
                            let t2 = t * t, t3 = t2 * t
                            let px = 0.5 * ((2*p1.0) + (-p0.0 + p2.0)*t + (2*p0.0 - 5*p1.0 + 4*p2.0 - p3.0)*t2 + (-p0.0 + 3*p1.0 - 3*p2.0 + p3.0)*t3)
                            let py = 0.5 * ((2*p1.1) + (-p0.1 + p2.1)*t + (2*p0.1 - 5*p1.1 + 4*p2.1 - p3.1)*t2 + (-p0.1 + 3*p1.1 - 3*p2.1 + p3.1)*t3)
                            sampled.append((px, py))
                        }
                    }
                }
                return [rotate(sampled, deg: rotation, around: (cx, cy)).map { clampPt($0.0, $0.1) }]
            }
            let shouldClose = k == "polygon" || k == "triangle" || k == "pyramid" || k == "closed"
            let raw = shouldClose ? closePoly(dbl) : dbl
            return [rotate(raw, deg: rotation, around: (cx, cy)).map { clampPt($0.0, $0.1) }]
        }

        // Radial symmetry repetition (e.g. flower petals, sun rays, star bursts) around (cx, cy).
        if repeatCount > 1 {
            var radialPolys: [[CanvasPoint]] = []
            let outerR = max(rx, ry)
            let innerR = outerR * 0.36
            let petalW = min(outerR * 0.34, (2.0 * Double.pi * (outerR * 0.65)) / Double(repeatCount) * 0.45)
            for i in 0..<repeatCount {
                let deg = rotation + (360.0 * Double(i)) / Double(repeatCount)
                var unit: [(Double, Double)] = []
                if k == "line" || k == "ray" || k == "segment" {
                    unit = [(cx, cy - innerR), (cx, cy - outerR)]
                } else {
                    // Smooth teardrop/petal/leaf/ellipse extending upward from innerR to outerR, then rotated.
                    let topY = cy - outerR
                    let baseY = cy - innerR
                    let midY = (topY + baseY) / 2.0
                    let steps = 12
                    for s in 0...steps {
                        let a = (2.0 * Double.pi * Double(s)) / Double(steps)
                        let px = cx + petalW * sin(a)
                        let py = midY - ((baseY - topY) / 2.0) * cos(a)
                        unit.append((px, py))
                    }
                }
                let rotated = rotate(unit, deg: deg, around: (cx, cy))
                radialPolys.append(rotated.map { clampPt($0.0, $0.1) })
            }
            return radialPolys
        }

        var rawPolys: [[(Double, Double)]] = []
        switch k {
        case "triangle", "pyramid":
            rawPolys = [closePoly([(cx, y0), (x1, y1), (x0, y1)])]
        case "rectangle", "rect", "box":
            rawPolys = [closePoly([(x0, y0), (x1, y0), (x1, y1), (x0, y1)])]
        case "square":
            let side = min(x1 - x0, y1 - y0)
            rawPolys = [closePoly([(x0, y0), (x0 + side, y0), (x0 + side, y0 + side), (x0, y0 + side)])]
        case "diamond", "rhombus":
            rawPolys = [closePoly([(cx, y0), (x1, cy), (cx, y1), (x0, cy)])]
        case "circle", "ellipse", "oval":
            let n = 36
            let verts = (0..<n).map { i -> (Double, Double) in
                let a = (2.0 * Double.pi * Double(i)) / Double(n)
                return (cx + rx * cos(a), cy + ry * sin(a))
            }
            rawPolys = [closePoly(verts)]
        case "arc", "smile", "semicircle":
            let sDeg = (k == "smile") ? 20.0 : startDeg
            let eDeg = (k == "smile") ? 160.0 : endDeg
            let span = eDeg - sDeg
            let steps = max(8, min(20, Int((abs(span) / 14.0).rounded())))
            let verts = (0...steps).map { i -> (Double, Double) in
                let a = (sDeg + span * Double(i) / Double(steps)) * Double.pi / 180.0
                return (cx + rx * cos(a), cy + ry * sin(a))
            }
            rawPolys = [verts]
        case "petal", "leaf", "teardrop":
            // Pointed leaf/petal silhouette along vertical axis (rotatable via `rotation`).
            let p0 = (cx, y1)
            let pTop = (cx, y0)
            let leftCtrl = (x0, cy)
            let rightCtrl = (x1, cy)
            var verts: [(Double, Double)] = [p0]
            for s in 1...7 {
                let t = Double(s) / 7.0, mt = 1 - t
                verts.append((mt*mt*p0.0 + 2*mt*t*leftCtrl.0 + t*t*pTop.0,
                              mt*mt*p0.1 + 2*mt*t*leftCtrl.1 + t*t*pTop.1))
            }
            for s in 1...7 {
                let t = Double(s) / 7.0, mt = 1 - t
                verts.append((mt*mt*pTop.0 + 2*mt*t*rightCtrl.0 + t*t*p0.0,
                              mt*mt*pTop.1 + 2*mt*t*rightCtrl.1 + t*t*p0.1))
            }
            rawPolys = [verts]
        case "heart":
            let n = 20
            let verts = (0...n).map { i -> (Double, Double) in
                let t = (2.0 * Double.pi * Double(i)) / Double(n)
                let hx = 16.0 * pow(sin(t), 3)
                let hy = -(13.0 * cos(t) - 5.0 * cos(2*t) - 2.0 * cos(3*t) - cos(4*t))
                return (cx + rx * (hx / 17.0), cy + ry * (hy / 16.0))
            }
            rawPolys = [verts]
        case "cloud":
            let bumps: [(Double, Double, Double, Double, Double)] = [
                (x0 + (x1 - x0)*0.22, y0 + (y1 - y0)*0.65, rx*0.32, 110, 260),
                (x0 + (x1 - x0)*0.45, y0 + (y1 - y0)*0.42, rx*0.38, 195, 345),
                (x0 + (x1 - x0)*0.74, y0 + (y1 - y0)*0.56, rx*0.34, 240, 420)
            ]
            var verts: [(Double, Double)] = []
            for (bx, by, br, a0, a1) in bumps {
                for s in 0...5 {
                    let a = (a0 + (a1 - a0) * Double(s) / 5.0) * Double.pi / 180.0
                    verts.append((bx + br * cos(a), by + br * 0.78 * sin(a)))
                }
            }
            rawPolys = [closePoly(verts)]
        case "crescent", "moon":
            var verts: [(Double, Double)] = []
            for i in 0...10 {
                let a = (-70.0 + 260.0 * Double(i) / 10.0) * Double.pi / 180.0
                verts.append((cx + rx * cos(a), cy + ry * sin(a)))
            }
            for i in (0...8).reversed() {
                let a = (-55.0 + 230.0 * Double(i) / 8.0) * Double.pi / 180.0
                verts.append((cx + rx * 0.35 + rx * 0.75 * cos(a), cy - ry * 0.08 + ry * 0.78 * sin(a)))
            }
            rawPolys = [closePoly(verts)]
        case "pentagon", "hexagon":
            let n = k == "pentagon" ? 5 : 6
            let verts = (0..<n).map { i -> (Double, Double) in
                let a = -Double.pi / 2.0 + (2.0 * Double.pi * Double(i)) / Double(n)
                return (cx + rx * cos(a), cy + ry * sin(a))
            }
            rawPolys = [closePoly(verts)]
        case "star":
            let verts = (0..<10).map { i -> (Double, Double) in
                let a = -Double.pi / 2.0 + (Double.pi * Double(i)) / 5.0
                let scale = (i % 2 == 0) ? 1.0 : 0.42
                return (cx + rx * scale * cos(a), cy + ry * scale * sin(a))
            }
            rawPolys = [closePoly(verts)]
        case "house":
            let roofY = y0 + (y1 - y0) * 0.42
            rawPolys = [
                closePoly([(cx, y0), (x1, roofY), (x0, roofY)]),
                [(x0, roofY), (x0, y1), (x1, y1), (x1, roofY)]
            ]
        case "arrow":
            let head = min(rx, ry) * 0.45
            rawPolys = [
                [(x0, cy), (x1, cy)],
                [(x1 - head, cy - head), (x1, cy), (x1 - head, cy + head)]
            ]
        case "cross", "plus":
            rawPolys = [[(cx, y0), (cx, y1)], [(x0, cy), (x1, cy)]]
        case "line", "segment":
            rawPolys = [[(x0, y0), (x1, y1)]]
        default:
            rawPolys = [closePoly([(cx, y0), (x1, y1), (x0, y1)])]
        }

        return rawPolys.map { poly in
            rotate(poly, deg: rotation, around: (cx, cy)).map { clampPt($0.0, $0.1) }
        }
    }

    /// Converts this shape into ordered straight stroke segments `(start, end)` in canvas-relative 0–1000 space.
    /// Used as a safe fallback whenever the active paint tool is the straight Line tool.
    func segments() -> [(CanvasPoint, CanvasPoint)] {
        var segs: [(CanvasPoint, CanvasPoint)] = []
        for poly in polylines() where poly.count >= 2 {
            for i in 0..<(poly.count - 1) {
                segs.append((poly[i], poly[i + 1]))
            }
        }
        return segs
    }

    func boundingBox() -> (minX: Int, minY: Int, maxX: Int, maxY: Int) {
        let allPts = polylines().flatMap { $0 }
        if !allPts.isEmpty {
            let xs = allPts.map(\.x)
            let ys = allPts.map(\.y)
            return (xs.min() ?? x, ys.min() ?? y, xs.max() ?? min(1000, x + width), ys.max() ?? min(1000, y + height))
        }
        return (x, y, min(1000, x + width), min(1000, y + height))
    }

    /// Scales a batch of shapes/paths cleanly into the 0–1000 canvas if the model used a smaller
    /// coordinate system (e.g. an explicit `viewBox` or SVG icon `0..100` coordinates).
    static func normalizeScaleIfNeeded(_ shapes: [CanvasShape], viewBox: (Double, Double)? = nil) -> [CanvasShape] {
        guard !shapes.isEmpty else { return shapes }
        let allPolys = shapes.map { $0.polylines() }
        let allPts = allPolys.flatMap { $0 }.flatMap { $0 }
        guard !allPts.isEmpty else { return shapes }
        let minX = Double(allPts.map(\.x).min() ?? 0)
        let minY = Double(allPts.map(\.y).min() ?? 0)
        let maxX = Double(allPts.map(\.x).max() ?? 1000)
        let maxY = Double(allPts.map(\.y).max() ?? 1000)

        let scale: Double
        let offsetX: Double
        let offsetY: Double
        if let vb = viewBox, vb.0 > 1, vb.1 > 1, (vb.0 < 850 || vb.1 < 850) {
            scale = min(820.0 / vb.0, 820.0 / vb.1)
            offsetX = (1000.0 - vb.0 * scale) / 2.0
            offsetY = (1000.0 - vb.1 * scale) / 2.0
        } else if maxX <= 130 && maxY <= 130 && max(maxX - minX, maxY - minY) >= 5 {
            // Auto-detect compact 0..100 SVG coordinates and scale cleanly into 150..850.
            let spanW = max(1.0, maxX - minX)
            let spanH = max(1.0, maxY - minY)
            scale = min(680.0 / spanW, 680.0 / spanH)
            offsetX = (1000.0 - spanW * scale) / 2.0 - minX * scale
            offsetY = (1000.0 - spanH * scale) / 2.0 - minY * scale
        } else {
            return shapes
        }

        var normalized: [CanvasShape] = []
        for (shape, polys) in zip(shapes, allPolys) {
            for poly in polys where poly.count >= 2 {
                let scaled = poly.map { pt in
                    CanvasPoint(x: max(10, min(990, Int((Double(pt.x) * scale + offsetX).rounded()))),
                                y: max(10, min(990, Int((Double(pt.y) * scale + offsetY).rounded()))))
                }
                let xs = scaled.map(\.x), ys = scaled.map(\.y)
                normalized.append(CanvasShape(kind: shape.kind == "path" ? "polyline" : shape.kind,
                                              x: xs.min() ?? 0, y: ys.min() ?? 0,
                                              width: max(12, (xs.max() ?? 100) - (xs.min() ?? 0)),
                                              height: max(12, (ys.max() ?? 100) - (ys.min() ?? 0)),
                                              points: scaled))
            }
        }
        return normalized.isEmpty ? shapes : normalized
    }

    var shortDescription: String {
        let bb = boundingBox()
        return "\(kind)@(\(bb.minX)..\(bb.maxX),\(bb.minY)..\(bb.maxY))"
    }
}

/// Compact paint-canvas state carried across steps and consecutive turns inside the same paint app
/// so the model never forgets finished shapes, active tool, blank status, or canvas bounds.
struct PaintCanvasState: Sendable {
    var appName: String = ""
    var bounds: DesktopChange.PaintCanvasBounds = .standard
    var drawnItems: [String] = []
    /// Whole pictures drawn so far, so "beside it" and "next to the car" have something to mean.
    var drawings: [(subject: String, box: CGRect)] = []
    var activeTool: String? = nil
    var isBlank: Bool? = nil

    mutating func syncApp(_ app: String) {
        let normalized = app.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !normalized.isEmpty && !appName.isEmpty && normalized != appName {
            drawnItems.removeAll()
            drawings.removeAll()
            activeTool = nil
            isBlank = nil
            bounds = .standard
        }
        if !normalized.isEmpty { appName = normalized }
    }

    mutating func recordClear(blank: Bool) {
        drawnItems.removeAll()
        drawings.removeAll()
        // Clearing with Command+A + Backspace switches paint apps (e.g. ItsPaint) to the Select tool.
        activeTool = nil
        isBlank = blank
    }

    mutating func recordDrawing(_ subject: String, box: CGRect) {
        drawings = Array((drawings + [(subject, box)]).suffix(10))
        drawnItems = Array((drawnItems + ["\(subject)@(\(Int(box.minX))..\(Int(box.maxX)),\(Int(box.minY))..\(Int(box.maxY)))"]).suffix(10))
        isBlank = false
    }

    mutating func recordShapes(_ shapes: [CanvasShape]) {
        for shape in shapes {
            drawnItems.append(shape.shortDescription)
        }
        if drawnItems.count > 10 {
            drawnItems = Array(drawnItems.suffix(10))
        }
        isBlank = false
    }

    mutating func recordDrag(fromX: Int, fromY: Int, toX: Int, toY: Int) {
        drawnItems.append("edge(\(fromX),\(fromY)→\(toX),\(toY))")
        if drawnItems.count > 10 {
            drawnItems = Array(drawnItems.suffix(10))
        }
        if activeTool != "eraser" {
            isBlank = false
        }
    }

    func promptLine() -> String {
        var parts = ["bounds=x:\(bounds.minX)..\(bounds.maxX),y:\(bounds.minY)..\(bounds.maxY)"]
        if let isBlank {
            parts.append("blank=\(isBlank ? "yes" : "no")")
        }
        if let activeTool, !activeTool.isEmpty {
            parts.append("tool=\(activeTool)")
        }
        if drawnItems.isEmpty {
            parts.append("drawn=none")
        } else {
            parts.append("drawn=" + drawnItems.suffix(6).joined(separator: ", "))
        }
        return parts.joined(separator: " · ")
    }
}

/// Resolves paint/canvas tool names (e.g. `line`, `pencil`, `brush`, `eraser`) against Accessibility/OCR labels.
enum PaintToolResolver {
    static let synonyms: [String: [String]] = [
        "line": ["line", "straight line", "line tool", "segment"],
        "pencil": ["pencil", "pencil tool", "pen", "pen tool", "freehand", "draw"],
        "brush": ["brush", "paintbrush", "paint brush", "brush tool", "marker"],
        "eraser": ["eraser", "eraser tool", "erase", "rubber"],
        "fill": ["fill", "paint bucket", "bucket", "flood fill"],
        "select": ["select", "selection", "marquee", "rectangle select", "rectangular selection", "lasso"],
        "text": ["text", "text tool", "type"],
        "eyedropper": ["eyedropper", "color picker", "colour picker", "dropper", "picker"],
        "rectangle": ["rectangle", "rect", "square"],
        "oval": ["oval", "ellipse", "circle"]
    ]

    private static let nonToolModifierWords: Set<String> = [
        "size", "width", "height", "opacity", "alpha", "hardness", "spacing", "flow",
        "color", "colour", "thickness", "weight", "radius", "feather", "tolerance",
        "all", "none", "invert", "clear", "delete", "menu", "settings", "options"
    ]

    private static let toolControlRoles: Set<String> = [
        "button", "tab", "toggle", "radio", "checkbox"
    ]

    private static let nonToolRoles: Set<String> = [
        "field", "search", "heading"
    ]

    struct DrawingToolSelection {
        let label: DesktopLabel
        let canonical: String
        let needsClick: Bool
    }

    static func isDrawingTool(_ name: String?) -> Bool {
        guard let name, !name.isEmpty else { return false }
        let canon = canonicalName(for: name)
        return canon == "pencil" || canon == "brush" || canon == "line"
    }

    private static func words(in text: String) -> [String] {
        text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
    }

    private static func matchesAliasWordBoundary(_ text: String, alias: String) -> Bool {
        if text == alias { return true }
        let textWords = words(in: text)
        let aliasWords = words(in: alias)
        guard !textWords.isEmpty, !aliasWords.isEmpty, textWords.count >= aliasWords.count else { return false }
        for i in 0...(textWords.count - aliasWords.count) {
            if Array(textWords[i..<(i + aliasWords.count)]) == aliasWords {
                return true
            }
        }
        return false
    }

    private static func hasDisqualifyingModifier(_ text: String) -> Bool {
        let tokens = words(in: text)
        guard tokens.count >= 2 else { return false }
        return tokens.contains { nonToolModifierWords.contains($0) }
    }

    static func canonicalName(for raw: String) -> String {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if synonyms[lower] != nil { return lower }
        for (canonical, aliases) in synonyms {
            if aliases.contains(where: { matchesAliasWordBoundary(lower, alias: $0) }) {
                return canonical
            }
        }
        return lower
    }

    static func inferToolName(from labelText: String) -> String? {
        let lower = labelText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty, !hasDisqualifyingModifier(lower) else { return nil }
        for (canonical, aliases) in synonyms {
            if aliases.contains(where: { matchesAliasWordBoundary(lower, alias: $0) }) {
                return canonical
            }
        }
        return nil
    }

    static func isLabelSelected(_ label: DesktopLabel) -> Bool {
        guard let v = label.value?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !v.isEmpty else {
            return false
        }
        return v == "1" || v == "true" || v == "selected" || v == "on"
    }

    /// Detects the currently active paint tool from live Accessibility selection attributes.
    static func selectedTool(in labels: [DesktopLabel],
                             windowBounds: DesktopChange.PaintCanvasBounds? = nil) -> String? {
        let winMinX = windowBounds?.minX ?? 0
        let winMinY = windowBounds?.minY ?? 0
        var best: (tool: String, score: Int)?
        for label in labels where isLabelSelected(label) {
            if let role = label.role, nonToolRoles.contains(role) { continue }
            guard let tool = inferToolName(from: label.text) else { continue }
            var score = 50
            if (label.x >= winMinX && label.x < winMinX + 150) || (label.y >= winMinY && label.y < winMinY + 120) {
                score += 25
            }
            if let role = label.role, toolControlRoles.contains(role) { score += 10 }
            if best == nil || score > best!.score {
                best = (tool, score)
            }
        }
        return best?.tool
    }

    /// Picks a drawing tool to restore after clearing the canvas (`⌘A` + `⌫` leaves paint apps on Select).
    static func preferredDrawingTool(priorTool: String?,
                                     in labels: [DesktopLabel],
                                     windowBounds: DesktopChange.PaintCanvasBounds? = nil) -> String? {
        var candidates: [String] = []
        if let prior = priorTool.map(canonicalName(for:)), isDrawingTool(prior) {
            candidates.append(prior)
        }
        for fallback in ["pencil", "brush", "line"] where !candidates.contains(fallback) {
            candidates.append(fallback)
        }
        for candidate in candidates {
            if resolve(tool: candidate, in: labels, windowBounds: windowBounds) != nil {
                return candidate
            }
        }
        return nil
    }

    static func resolve(tool rawName: String, in labels: [DesktopLabel],
                        windowBounds: DesktopChange.PaintCanvasBounds? = nil) -> (label: DesktopLabel, canonical: String, alreadySelected: Bool)? {
        let canonical = canonicalName(for: rawName)
        guard !canonical.isEmpty else { return nil }
        let aliases = synonyms[canonical] ?? [canonical]
        let winMinX = windowBounds?.minX ?? 0
        let winMinY = windowBounds?.minY ?? 0

        var best: (label: DesktopLabel, score: Int)?
        for label in labels {
            if let role = label.role, nonToolRoles.contains(role) { continue }
            let text = label.text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !text.isEmpty, !hasDisqualifyingModifier(text) else { continue }
            var score = 0
            if aliases.contains(text) {
                score = 100
            } else if aliases.contains(where: { matchesAliasWordBoundary(text, alias: $0) }) {
                score = 75
            } else {
                continue
            }
            // Prefer toolbar controls on the window's left rail or top bar.
            if (label.x >= winMinX && label.x < winMinX + 150) || (label.y >= winMinY && label.y < winMinY + 120) {
                score += 25
            }
            if let role = label.role, toolControlRoles.contains(role) { score += 10 }
            if best == nil || score > best!.score {
                best = (label, score)
            }
        }
        guard let matched = best?.label else { return nil }
        return (matched, canonical, isLabelSelected(matched))
    }

    /// Resolves which drawing tool `canvas_shapes` should activate before dragging strokes.
    /// Never trusts stale in-memory state: only skips clicking when live Accessibility confirms
    /// a suitable drawing tool is already selected and `forceClick` is false.
    static func resolveDrawingTool(requestedTool: String?,
                                   hasCurves: Bool,
                                   forceClick: Bool,
                                   in labels: [DesktopLabel],
                                   windowBounds: DesktopChange.PaintCanvasBounds? = nil) -> DrawingToolSelection? {
        let requestedCanonical: String? = {
            guard let requestedTool, !requestedTool.isEmpty else { return nil }
            let canon = canonicalName(for: requestedTool)
            if canon == "pencil" || canon == "brush" { return canon }
            if canon == "line" && !hasCurves { return canon }
            return "pencil"
        }()

        if requestedCanonical == nil && !forceClick,
           let liveSelected = selectedTool(in: labels, windowBounds: windowBounds),
           (liveSelected == "pencil" || liveSelected == "brush" || (!hasCurves && liveSelected == "line")),
           let match = resolve(tool: liveSelected, in: labels, windowBounds: windowBounds) {
            return DrawingToolSelection(label: match.label, canonical: match.canonical, needsClick: false)
        }

        let candidates: [String]
        switch requestedCanonical {
        case "brush":
            candidates = hasCurves ? ["brush", "pencil"] : ["brush", "pencil", "line"]
        case "line":
            candidates = ["line", "pencil", "brush"]
        default:
            candidates = hasCurves ? ["pencil", "brush"] : ["pencil", "brush", "line"]
        }

        for candidate in candidates {
            if let match = resolve(tool: candidate, in: labels, windowBounds: windowBounds) {
                return DrawingToolSelection(label: match.label,
                                            canonical: match.canonical,
                                            needsClick: forceClick || !match.alreadySelected)
            }
        }
        return nil
    }
}

/// Generates a clean, color-coded editable draw.io diagram or vector scene as
/// `.drawio` XML (for the offline draw.io app) or a compressed `app.diagrams.net/#R...` URL.
enum DrawIOBuilder {
    private static func esc(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
         .replacingOccurrences(of: "<", with: "&lt;")
         .replacingOccurrences(of: ">", with: "&gt;")
         .replacingOccurrences(of: "\"", with: "&quot;")
         .replacingOccurrences(of: "'", with: "&apos;")
    }

    private static func safeHex(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.range(of: #"^#[0-9A-Fa-f]{6}$"#, options: .regularExpression) != nil else { return nil }
        return trimmed
    }

    private static func shapeStyle(for shape: DiagramShape) -> String {
        let kind = shape.kind.lowercased()
        let defaults: (base: String, fill: String, stroke: String)
        switch kind {
        case "triangle", "pyramid":
            defaults = ("triangle;whiteSpace=wrap;html=1;direction=north;fontStyle=1;", "#ffe6cc", "#d79b00")
        case "ellipse", "circle", "oval", "sun":
            defaults = ("ellipse;whiteSpace=wrap;html=1;fontStyle=1;", "#fff2cc", "#d6b656")
        case "diamond", "rhombus":
            defaults = ("rhombus;whiteSpace=wrap;html=1;fontStyle=1;", "#e1d5e7", "#9673a6")
        case "hexagon":
            defaults = ("shape=hexagon;perimeter=hexagonPerimeter2;whiteSpace=wrap;html=1;fixedSize=1;fontStyle=1;", "#dae8fc", "#6c8ebf")
        case "star":
            defaults = ("shape=mxgraph.basic.star;whiteSpace=wrap;html=1;fontStyle=1;", "#fff2cc", "#d6b656")
        case "cloud":
            defaults = ("ellipse;shape=cloud;whiteSpace=wrap;html=1;fontStyle=1;", "#dae8fc", "#6c8ebf")
        case "cylinder", "database", "db", "storage":
            defaults = ("shape=cylinder3;whiteSpace=wrap;html=1;boundedLbl=1;backgroundOutline=1;size=12;fontStyle=1;", "#f8cecc", "#b85450")
        case "text":
            return "text;html=1;align=center;verticalAlign=middle;whiteSpace=wrap;rounded=0;fontStyle=1;fontSize=14;"
        case "line":
            let stroke = safeHex(shape.stroke) ?? "#666666"
            return "line;strokeWidth=2;html=1;strokeColor=\(stroke);"
        case "rectangle", "rect", "box", "square", "ground":
            defaults = ("whiteSpace=wrap;html=1;fontStyle=1;", "#d5e8d4", "#82b366")
        default:
            defaults = ("rounded=1;whiteSpace=wrap;html=1;fontStyle=1;", "#d5e8d4", "#82b366")
        }
        let fill = safeHex(shape.fill) ?? defaults.fill
        let stroke = safeHex(shape.stroke) ?? defaults.stroke
        let rot = shape.rotation != 0 ? "rotation=\(shape.rotation);" : ""
        return "\(defaults.base)fillColor=\(fill);strokeColor=\(stroke);\(rot)"
    }

    static func xml(title: String, nodes: [DiagramNode], edges: [DiagramEdge], shapes: [DiagramShape] = []) -> String {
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
            case "triangle", "pyramid":
                return "triangle;whiteSpace=wrap;html=1;direction=north;fillColor=#ffe6cc;strokeColor=#d79b00;fontStyle=1;"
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

        for shape in shapes {
            let cellID = "s\(nextID)"
            nextID += 1
            idMap[shape.id] = cellID
            let x = max(0, min(1400, shape.x))
            let y = max(0, min(1000, shape.y))
            let w = max(16, min(900, shape.width))
            let h = max(16, min(700, shape.height))
            cells.append("<mxCell id=\"\(cellID)\" value=\"\(esc(shape.label))\" style=\"\(shapeStyle(for: shape))\" vertex=\"1\" parent=\"1\"><mxGeometry x=\"\(x)\" y=\"\(y)\" width=\"\(w)\" height=\"\(h)\" as=\"geometry\"/></mxCell>")
        }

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
        let name = esc(title.isEmpty ? "Diagram" : title)
        return "<mxfile host=\"app.diagrams.net\"><diagram id=\"arch1\" name=\"\(name)\"><mxGraphModel dx=\"1000\" dy=\"700\" grid=\"1\" gridSize=\"10\" guides=\"1\" tooltips=\"1\" connect=\"1\" arrows=\"1\" fold=\"1\" page=\"1\" pageScale=\"1\" pageWidth=\"1100\" pageHeight=\"850\"><root>\(cells.joined())</root></mxGraphModel></diagram></mxfile>"
    }

    static func url(title: String, nodes: [DiagramNode], edges: [DiagramEdge], shapes: [DiagramShape] = []) -> URL? {
        let rawXML = xml(title: title, nodes: nodes, edges: edges, shapes: shapes)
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

    static func writeFile(title: String, nodes: [DiagramNode], edges: [DiagramEdge], shapes: [DiagramShape] = []) throws -> URL {
        let rawXML = xml(title: title, nodes: nodes, edges: edges, shapes: shapes)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("AneesDiagrams", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let slug = title.lowercased()
            .replacingOccurrences(of: #"[^a-z0-9]+"#, with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        let base = slug.isEmpty ? "diagram" : String(slug.prefix(40))
        let fileURL = dir.appendingPathComponent("\(base)-\(Int(Date().timeIntervalSince1970)).drawio")
        try Data(rawXML.utf8).write(to: fileURL, options: .atomic)
        return fileURL
    }
}

/// Pure-Swift OOXML `.xlsx` generator for Microsoft Excel templates with
/// styled title banner, column headers, zebra rows, borders, auto-fit column
/// widths, numeric cells, and live Excel formulas (`=SUM(...)`, etc.).
enum ExcelBuilder {
    private static func esc(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
         .replacingOccurrences(of: "<", with: "&lt;")
         .replacingOccurrences(of: ">", with: "&gt;")
         .replacingOccurrences(of: "\"", with: "&quot;")
         .replacingOccurrences(of: "'", with: "&apos;")
    }

    static func columnName(_ zeroBasedIndex: Int) -> String {
        var n = zeroBasedIndex + 1
        var out = ""
        while n > 0 {
            let rem = (n - 1) % 26
            out = String(UnicodeScalar(65 + rem)!) + out
            n = (n - 1) / 26
        }
        return out
    }

    private static func safeSheetName(_ raw: String) -> String {
        let forbidden = CharacterSet(charactersIn: "[]:*?/\\")
        let cleaned = raw.components(separatedBy: forbidden).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let base = cleaned.isEmpty ? "Sheet1" : cleaned
        return String(base.prefix(31))
    }

    private static func isNumeric(_ text: String) -> Bool {
        guard !text.isEmpty, text.count <= 24 else { return false }
        if text.hasPrefix("0") && text.count > 1 && !text.hasPrefix("0.") { return false }
        return Double(text) != nil && text.range(of: #"^-?[0-9]+(?:\.[0-9]+)?$"#, options: .regularExpression) != nil
    }

    static func sheetXML(title: String, headers: [String], rows: [[String]]) -> String {
        let colCount = max(1, max(headers.count, rows.map(\.count).max() ?? 1))
        var maxLens = [Int](repeating: 10, count: colCount)
        for (idx, h) in headers.prefix(colCount).enumerated() {
            maxLens[idx] = max(maxLens[idx], h.count + 4)
        }
        for row in rows {
            for (idx, cell) in row.prefix(colCount).enumerated() {
                let displayLen = cell.hasPrefix("=") ? 12 : cell.count + 3
                maxLens[idx] = max(maxLens[idx], displayLen)
            }
        }
        let colsXML = (0..<colCount).map { idx in
            let w = max(12, min(36, maxLens[idx]))
            return "<col min=\"\(idx + 1)\" max=\"\(idx + 1)\" width=\"\(w)\" customWidth=\"1\"/>"
        }.joined()

        var sheetRows = [String]()
        let cleanTitle = title.isEmpty ? "Workbook Template" : title
        // Row 1: Styled Title Banner
        var bannerCells = "<c r=\"A1\" t=\"inlineStr\" s=\"1\"><is><t>\(esc(cleanTitle))</t></is></c>"
        if colCount > 1 {
            for c in 1..<colCount {
                bannerCells += "<c r=\"\(columnName(c))1\" s=\"1\"/>"
            }
        }
        sheetRows.append("<row r=\"1\" ht=\"28\" customHeight=\"1\">\(bannerCells)</row>")

        // Row 2: Styled Column Headers
        let headerRowIndex = 2
        var headerCells = ""
        for c in 0..<colCount {
            let text = c < headers.count ? headers[c] : "Column \(c + 1)"
            headerCells += "<c r=\"\(columnName(c))\(headerRowIndex)\" t=\"inlineStr\" s=\"2\"><is><t>\(esc(text))</t></is></c>"
        }
        sheetRows.append("<row r=\"\(headerRowIndex)\" ht=\"22\" customHeight=\"1\">\(headerCells)</row>")

        // Rows 3+: Data & Formula Rows
        for (rIdx, row) in rows.enumerated() {
            let excelRow = headerRowIndex + 1 + rIdx
            let firstLower = (row.first ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let isTotalRow = firstLower.hasPrefix("total") || firstLower.hasPrefix("summary") ||
                firstLower.hasPrefix("grand total") || (rIdx == rows.count - 1 && row.contains { $0.trimmingCharacters(in: .whitespaces).uppercased().hasPrefix("=SUM(") })
            let styleID = isTotalRow ? 5 : (rIdx % 2 == 0 ? 3 : 4)
            var cells = ""
            for c in 0..<colCount {
                let raw = c < row.count ? row[c].trimmingCharacters(in: .whitespacesAndNewlines) : ""
                let ref = "\(columnName(c))\(excelRow)"
                if raw.isEmpty {
                    cells += "<c r=\"\(ref)\" s=\"\(styleID)\"/>"
                } else if raw.hasPrefix("=") && raw.count > 1 {
                    let formula = String(raw.dropFirst())
                    cells += "<c r=\"\(ref)\" s=\"\(styleID)\"><f>\(esc(formula))</f></c>"
                } else if isNumeric(raw) {
                    cells += "<c r=\"\(ref)\" s=\"\(styleID)\"><v>\(raw)</v></c>"
                } else {
                    cells += "<c r=\"\(ref)\" t=\"inlineStr\" s=\"\(styleID)\"><is><t>\(esc(raw))</t></is></c>"
                }
            }
            sheetRows.append("<row r=\"\(excelRow)\" ht=\"20\" customHeight=\"1\">\(cells)</row>")
        }

        let mergeXML = colCount > 1
            ? "<mergeCells count=\"1\"><mergeCell ref=\"A1:\(columnName(colCount - 1))1\"/></mergeCells>"
            : ""
        return """
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
            <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
            <cols>\(colsXML)</cols>
            <sheetData>\(sheetRows.joined())</sheetData>
            \(mergeXML)
            </worksheet>
            """
    }

    static func xlsxData(title: String, sheetName: String, headers: [String], rows: [[String]]) -> Data {
        let safeSheet = esc(safeSheetName(sheetName))
        let contentTypes = """
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
            <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
            <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
            <Default Extension="xml" ContentType="application/xml"/>
            <Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>
            <Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>
            <Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/>
            </Types>
            """
        let rootRels = """
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
            <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
            <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/>
            </Relationships>
            """
        let workbook = """
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
            <workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
            <sheets><sheet name="\(safeSheet)" sheetId="1" r:id="rId1"/></sheets>
            </workbook>
            """
        let workbookRels = """
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
            <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
            <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/>
            <Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>
            </Relationships>
            """
        let styles = """
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
            <styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
            <fonts count="4">
            <font><sz val="11"/><color rgb="FF1F1F1F"/><name val="Calibri"/></font>
            <font><b/><sz val="14"/><color rgb="FFFFFFFF"/><name val="Calibri"/></font>
            <font><b/><sz val="11"/><color rgb="FF1F4E78"/><name val="Calibri"/></font>
            <font><b/><sz val="11"/><color rgb="FF1F1F1F"/><name val="Calibri"/></font>
            </fonts>
            <fills count="6">
            <fill><patternFill patternType="none"/></fill>
            <fill><patternFill patternType="gray125"/></fill>
            <fill><patternFill patternType="solid"><fgColor rgb="FF1F4E78"/><bgColor indexed="64"/></patternFill></fill>
            <fill><patternFill patternType="solid"><fgColor rgb="FFD9E1F2"/><bgColor indexed="64"/></patternFill></fill>
            <fill><patternFill patternType="solid"><fgColor rgb="FFF2F6FC"/><bgColor indexed="64"/></patternFill></fill>
            <fill><patternFill patternType="solid"><fgColor rgb="FFE2EFDA"/><bgColor indexed="64"/></patternFill></fill>
            </fills>
            <borders count="3">
            <border><left/><right/><top/><bottom/><diagonal/></border>
            <border><left style="thin"><color rgb="FFBFBFBF"/></left><right style="thin"><color rgb="FFBFBFBF"/></right><top style="thin"><color rgb="FFBFBFBF"/></top><bottom style="thin"><color rgb="FFBFBFBF"/></bottom><diagonal/></border>
            <border><left style="thin"><color rgb="FFBFBFBF"/></left><right style="thin"><color rgb="FFBFBFBF"/></right><top style="thin"><color rgb="FF1F4E78"/></top><bottom style="double"><color rgb="FF1F4E78"/></bottom><diagonal/></border>
            </borders>
            <cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs>
            <cellXfs count="6">
            <xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/>
            <xf numFmtId="0" fontId="1" fillId="2" borderId="0" xfId="0" applyFont="1" applyFill="1" applyAlignment="1"><alignment horizontal="center" vertical="center"/></xf>
            <xf numFmtId="0" fontId="2" fillId="3" borderId="1" xfId="0" applyFont="1" applyFill="1" applyBorder="1" applyAlignment="1"><alignment horizontal="left" vertical="center"/></xf>
            <xf numFmtId="0" fontId="0" fillId="0" borderId="1" xfId="0" applyBorder="1" applyAlignment="1"><alignment vertical="center"/></xf>
            <xf numFmtId="0" fontId="0" fillId="4" borderId="1" xfId="0" applyFill="1" applyBorder="1" applyAlignment="1"><alignment vertical="center"/></xf>
            <xf numFmtId="0" fontId="3" fillId="5" borderId="2" xfId="0" applyFont="1" applyFill="1" applyBorder="1" applyAlignment="1"><alignment vertical="center"/></xf>
            </cellXfs>
            </styleSheet>
            """
        let sheet = sheetXML(title: title, headers: headers, rows: rows)
        return zipArchive([
            ("[Content_Types].xml", Data(contentTypes.utf8)),
            ("_rels/.rels", Data(rootRels.utf8)),
            ("xl/workbook.xml", Data(workbook.utf8)),
            ("xl/_rels/workbook.xml.rels", Data(workbookRels.utf8)),
            ("xl/styles.xml", Data(styles.utf8)),
            ("xl/worksheets/sheet1.xml", Data(sheet.utf8))
        ])
    }

    static func writeFile(title: String, sheetName: String, headers: [String], rows: [[String]]) throws -> URL {
        let data = xlsxData(title: title, sheetName: sheetName, headers: headers, rows: rows)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("AneesSpreadsheets", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let slug = title.lowercased()
            .replacingOccurrences(of: #"[^a-z0-9]+"#, with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        let base = slug.isEmpty ? "template" : String(slug.prefix(40))
        let fileURL = dir.appendingPathComponent("\(base)-\(Int(Date().timeIntervalSince1970)).xlsx")
        try data.write(to: fileURL, options: .atomic)
        return fileURL
    }

    private static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xEDB8_8320 : (crc >> 1)
            }
        }
        return ~crc
    }

    private static func appendLE16(_ value: UInt16, to data: inout Data) {
        var v = value.littleEndian
        withUnsafeBytes(of: &v) { data.append(contentsOf: $0) }
    }

    private static func appendLE32(_ value: UInt32, to data: inout Data) {
        var v = value.littleEndian
        withUnsafeBytes(of: &v) { data.append(contentsOf: $0) }
    }

    private static func zipArchive(_ entries: [(String, Data)]) -> Data {
        var archive = Data()
        var central = Data()
        for (name, content) in entries {
            let nameData = Data(name.utf8)
            let crc = crc32(content)
            let size = UInt32(content.count)
            let offset = UInt32(archive.count)
            // Local file header (STORE method 0)
            appendLE32(0x0403_4B50, to: &archive)
            appendLE16(20, to: &archive)
            appendLE16(0, to: &archive)
            appendLE16(0, to: &archive)
            appendLE16(0, to: &archive)
            appendLE16(0, to: &archive)
            appendLE32(crc, to: &archive)
            appendLE32(size, to: &archive)
            appendLE32(size, to: &archive)
            appendLE16(UInt16(nameData.count), to: &archive)
            appendLE16(0, to: &archive)
            archive.append(nameData)
            archive.append(content)
            // Central directory header
            appendLE32(0x0201_4B50, to: &central)
            appendLE16(20, to: &central)
            appendLE16(20, to: &central)
            appendLE16(0, to: &central)
            appendLE16(0, to: &central)
            appendLE16(0, to: &central)
            appendLE16(0, to: &central)
            appendLE32(crc, to: &central)
            appendLE32(size, to: &central)
            appendLE32(size, to: &central)
            appendLE16(UInt16(nameData.count), to: &central)
            appendLE16(0, to: &central)
            appendLE16(0, to: &central)
            appendLE16(0, to: &central)
            appendLE16(0, to: &central)
            appendLE32(0, to: &central)
            appendLE32(offset, to: &central)
            central.append(nameData)
        }
        let centralOffset = UInt32(archive.count)
        let centralSize = UInt32(central.count)
        archive.append(central)
        // End of central directory record
        appendLE32(0x0605_4B50, to: &archive)
        appendLE16(0, to: &archive)
        appendLE16(0, to: &archive)
        appendLE16(UInt16(entries.count), to: &archive)
        appendLE16(UInt16(entries.count), to: &archive)
        appendLE32(centralSize, to: &archive)
        appendLE32(centralOffset, to: &archive)
        appendLE16(0, to: &archive)
        return archive
    }
}

/// Closed, strictly validated desktop actions proposed one step at a time by
/// the local vision model during an explicit live desktop agent session.
enum AgentAction: Equatable {
    case openURL(url: URL, browser: String?)
    case openApp(name: String)
    case openFolder(name: String)
    case organizeFolder(folder: String, categories: [FolderCategoryPlan])
    case windowAction(operation: String, app: String?)
    case systemControl(category: String, operation: String, target: String?, value: String?)
    case systemQuery(topic: String)
    case tileWindows(targets: [TileTarget], count: Int?, layout: TileLayoutMode, displayIndex: Int?, swapIndices: TileSwapPair?, restore: Bool)
    case openSystemSetting(pane: String, targetApp: String?, settingQuery: String?, desiredState: String?, autoClose: Bool)
    case officeAction(app: String?, op: String, target: String?, params: [String: String])
    case officeQuery(app: String?, topic: String, target: String?)
    case drawDiagram(title: String, nodes: [DiagramNode], edges: [DiagramEdge], browser: String?)
    case drawShapes(title: String, shapes: [DiagramShape], edges: [DiagramEdge], target: String?)
    case drawCanvasShapes(shapes: [CanvasShape], clearFirst: Bool, tool: String?)
    case selectTool(name: String)
    case createSpreadsheet(title: String, sheetName: String, headers: [String], rows: [[String]])
    case clearSpreadsheet
    case click(x: Int, y: Int, button: AgentMouseButton, clicks: Int)
    case move(x: Int, y: Int)
    case drag(fromX: Int, fromY: Int, toX: Int, toY: Int)
    case type(text: String, submit: Bool)
    case key(name: String)
    case hotkey(modifiers: [String], key: String)
    case copyPaste(fromX: Int?, fromY: Int?, toX: Int?, toY: Int?, sourceLabel: String?, targetLabel: String?, sourceText: String?)
    case scroll(x: Int, y: Int, dy: Int)
    case wait(ms: Int)
    case annotate(x: Int, y: Int, style: AnnotationStyle, label: String)
    case drawCircle(x: Int, y: Int, radius: Int, colorHex: String?, label: String)
    case drawBox(x: Int, y: Int, width: Int, height: Int, colorHex: String?, label: String)
    case drawArrow(fromX: Int?, fromY: Int?, toX: Int, toY: Int, colorHex: String?, label: String)
    case drawSpotlight(x: Int, y: Int, width: Int, height: Int, label: String)
    case showText(text: String, x: Int, y: Int, backgroundHex: String?, textHex: String?)
    case clearOverlay
    case setOverlayStyle(backgroundHex: String?, textHex: String?, accentHex: String?)
    case askUser(question: String)
    case done(summary: String)

    var title: String {
        switch self {
        case .openURL(let url, let browser):
            let host = url.host ?? url.absoluteString
            if let browser, !browser.isEmpty { return "Open \(host) in \(browser.capitalized)" }
            return "Open \(host)"
        case .openApp(let name): return "Open \(name)"
        case .openFolder(let name): return "Open \(name) folder"
        case .organizeFolder(let folder, let categories):
            return "Organize \(folder) into \(categories.count) category folders"
        case .windowAction(let op, let app):
            let verb = op == "close_window" ? "Close window" : op.capitalized
            if let app, !app.isEmpty { return "\(verb) \(app)" }
            return "\(verb) active window"
        case .systemControl(let category, let operation, let target, let value):
            let extra = [target, value].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
            return extra.isEmpty ? "System \(category): \(operation)" : "System \(category): \(operation) (\(extra))"
        case .systemQuery(let topic):
            return "Check system \(topic)"
        case .tileWindows(let targets, let count, _, _, let swap, let restore):
            if restore { return "Restore previous window layout" }
            if let swap { return "Swap pane \(swap.first) and pane \(swap.second)" }
            let n = count ?? max(2, targets.count)
            if targets.isEmpty { return "Split screen into \(n) sections" }
            return "Tile \(targets.map(\.displayLabel).joined(separator: ", ")) (\(n) sections)"
        case .openSystemSetting(let pane, let targetApp, _, let desiredState, _):
            if let targetApp, !targetApp.isEmpty, let desiredState, !desiredState.isEmpty {
                return "System Settings (\(pane)): \(targetApp) → \(desiredState)"
            }
            return "Open System Settings (\(pane))"
        case .officeAction(let app, let op, let target, _):
            let appLabel = OfficeAppKind.parse(app)?.displayName ?? (app?.capitalized ?? "Office")
            let opLabel = op.replacingOccurrences(of: "_", with: " ")
            if let target, !target.isEmpty {
                return "\(appLabel): \(opLabel) (\(target))"
            }
            return "\(appLabel): \(opLabel)"
        case .officeQuery(let app, let topic, let target):
            let appLabel = OfficeAppKind.parse(app)?.displayName ?? (app?.capitalized ?? "Office")
            if let target, !target.isEmpty {
                return "Inspect \(appLabel) \(topic) (\(target))"
            }
            return "Inspect \(appLabel) \(topic)"
        case .drawDiagram(let title, let nodes, _, let browser):
            let target = (browser == nil || browser == "draw.io") ? "draw.io" : "draw.io (\(browser!.capitalized))"
            return "Draw “\(title)” (\(nodes.count) components) in \(target)"
        case .drawShapes(let title, let shapes, _, let target):
            let dest = (target == nil || target == "draw.io") ? "draw.io" : "draw.io (\(target!.capitalized))"
            return "Draw “\(title)” (\(shapes.count) shapes) in \(dest)"
        case .drawCanvasShapes(let shapes, let clearFirst, _):
            let noun = shapes.count == 1 ? shapes[0].kind : "\(shapes.count) shapes"
            return clearFirst ? "Clear canvas and draw \(noun)" : "Draw \(noun) on canvas"
        case .selectTool(let name):
            return "Select \(name) tool"
        case .createSpreadsheet(let title, _, let headers, let rows):
            return "Create Excel template “\(title)” (\(headers.count) columns, \(rows.count) rows)"
        case .clearSpreadsheet:
            return "Clear active Excel sheet (contents, formatting, and tables)"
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
        case .copyPaste(let fx, let fy, let tx, let ty, let srcLabel, let dstLabel, _):
            let srcDesc = srcLabel.map { "“\($0)”" } ?? ((fx != nil && fy != nil) ? "(\(fx!), \(fy!))" : nil)
            let dstDesc = dstLabel.map { "“\($0)”" } ?? ((tx != nil && ty != nil) ? "(\(tx!), \(ty!))" : nil)
            if let srcDesc, let dstDesc { return "Copy from \(srcDesc) and paste into \(dstDesc)" }
            if let srcDesc { return "Copy text from \(srcDesc)" }
            if let dstDesc { return "Paste into \(dstDesc)" }
            return "Copy and paste"
        case .scroll(_, _, let dy): return dy > 0 ? "Scroll up" : "Scroll down"
        case .wait(let ms): return "Wait \(ms) ms"
        case .annotate(_, _, _, let label): return "Annotate “\(label)”"
        case .drawCircle(_, _, _, _, let label): return label.isEmpty ? "Draw circle overlay" : "Circle “\(label)”"
        case .drawBox(_, _, _, _, _, let label): return label.isEmpty ? "Draw box overlay" : "Highlight box “\(label)”"
        case .drawArrow(_, _, _, _, _, let label): return label.isEmpty ? "Draw arrow overlay" : "Point arrow “\(label)”"
        case .drawSpotlight(_, _, _, _, let label): return label.isEmpty ? "Spotlight region" : "Spotlight “\(label)”"
        case .showText(let text, _, _, _, _): return "Show card “\(String(text.prefix(40)))”"
        case .clearOverlay: return "Clear overlay"
        case .setOverlayStyle: return "Update overlay colors"
        case .askUser(let question): return question
        case .done(let summary): return summary
        }
    }

    var primaryPoint: CGPoint? {
        switch self {
        case .click(let x, let y, _, _), .move(let x, let y), .scroll(let x, let y, _),
             .annotate(let x, let y, _, _), .drawCircle(let x, let y, _, _, _):
            return CGPoint(x: Double(x) / 1000, y: Double(y) / 1000)
        case .drawBox(let x, let y, let w, let h, _, _), .drawSpotlight(let x, let y, let w, let h, _):
            return CGPoint(x: Double(x + w / 2) / 1000, y: Double(y + h / 2) / 1000)
        case .drawArrow(_, _, let tx, let ty, _, _):
            return CGPoint(x: Double(tx) / 1000, y: Double(ty) / 1000)
        case .drag(_, _, let tx, let ty):
            return CGPoint(x: Double(tx) / 1000, y: Double(ty) / 1000)
        case .copyPaste(let fx, let fy, let tx, let ty, _, _, _):
            if let tx, let ty { return CGPoint(x: Double(tx) / 1000, y: Double(ty) / 1000) }
            if let fx, let fy { return CGPoint(x: Double(fx) / 1000, y: Double(fy) / 1000) }
            return nil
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

    var kindName: String {
        switch self {
        case .openURL: return "open_url"
        case .openApp: return "open_app"
        case .openFolder: return "open_folder"
        case .organizeFolder: return "organize_folder"
        case .windowAction(let op, _): return op
        case .systemControl: return "system_control"
        case .systemQuery: return "system_query"
        case .tileWindows: return "tile_windows"
        case .openSystemSetting: return "open_system_setting"
        case .officeAction: return "office_action"
        case .officeQuery: return "office_query"
        case .drawDiagram: return "draw_diagram"
        case .drawShapes: return "draw_shapes"
        case .drawCanvasShapes: return "canvas_shapes"
        case .selectTool: return "select_tool"
        case .createSpreadsheet: return "create_spreadsheet"
        case .clearSpreadsheet: return "clear_spreadsheet"
        case .click(_, _, let btn, let clicks):
            return btn == .right ? "right_click" : (clicks == 2 ? "double_click" : "click")
        case .move: return "mouse_move"
        case .drag: return "drag"
        case .type: return "type_text"
        case .key: return "key"
        case .hotkey: return "hotkey"
        case .copyPaste: return "copy_paste"
        case .scroll: return "scroll"
        case .wait: return "wait"
        case .annotate: return "annotate"
        case .drawCircle: return "draw_circle"
        case .drawBox: return "draw_box"
        case .drawArrow: return "draw_arrow"
        case .drawSpotlight: return "draw_spotlight"
        case .showText: return "show_text"
        case .clearOverlay: return "clear_overlay"
        case .setOverlayStyle: return "set_overlay_style"
        case .askUser: return "ask_user"
        case .done: return "done"
        }
    }
}

struct AgentStep: Equatable {
    let thought: String
    let action: AgentAction

    static let blockedBundleIDs: Set<String> = [
        "com.apple.Terminal", "com.googlecode.iterm2", "com.apple.Passwords",
        "com.apple.keychainaccess", "com.apple.SecurityAgent",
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

    static let appBundleAliases: [String: String] = [
        "draw.io": "com.jgraph.drawio.desktop",
        "drawio": "com.jgraph.drawio.desktop",
        "diagrams.net": "com.jgraph.drawio.desktop",
        "vscode": "com.microsoft.VSCode",
        "vs code": "com.microsoft.VSCode",
        "visual studio code": "com.microsoft.VSCode"
    ]

    /// Extract and validate a single JSON action object from model output.
    /// Accepts canonical `{"action":"..."}` as well as common Qwen variants
    /// (`tool`/`name` + `arguments`, `coordinates:[x,y]`, `direction:"down"|"up"`,
    /// or `click(x,y)` strings) so valid model intents never waste retry turns.
    static func parse(_ raw: String) -> AgentStep? {
        if let step = parseSingle(raw) { return step }
        let repaired = repairMissingKeyQuotes(raw)
        if repaired != raw, let step = parseSingle(repaired) { return step }
        return parseUnclosed(repaired)
    }

    /// Small quants sometimes end their turn before the closing brackets
    /// (`{"action":"hotkey","keys":["command","["`). Closes them only when the reply stops right
    /// after a whole string or value. A reply cut inside a string or a number stays an error,
    /// because its meaning is unknown.
    static func closeMissingBrackets(_ raw: String) -> String? {
        guard raw.utf8.count <= 16384, let start = raw.firstIndex(of: "{") else { return nil }
        var text = raw[start...].trimmingCharacters(in: .whitespacesAndNewlines)
        if text.last == "," { text.removeLast() }
        guard let last = text.last, "\"]}el".contains(last) else { return nil }
        var closers: [Character] = []
        var inString = false
        var escaped = false
        for ch in text {
            if inString {
                if escaped { escaped = false }
                else if ch == "\\" { escaped = true }
                else if ch == "\"" { inString = false }
                continue
            }
            switch ch {
            case "\"": inString = true
            case "{": closers.append("}")
            case "[": closers.append("]")
            case "}", "]":
                guard closers.popLast() == ch else { return nil }
            default: break
            }
        }
        guard !inString, !closers.isEmpty else { return nil }
        return text + String(closers.reversed())
    }

    /// Only simple input actions are repaired. A longer payload may have lost real content.
    private static func parseUnclosed(_ raw: String) -> AgentStep? {
        guard let closed = closeMissingBrackets(raw), let step = parseSingle(closed) else { return nil }
        switch step.action {
        case .hotkey, .key, .scroll, .click, .openApp: return step
        default: return nil
        }
    }

    private static func parseSingle(_ raw: String) -> AgentStep? {
        guard raw.utf8.count <= 16384, let extracted = extractJSONObject(raw) else { return nil }
        let cleaned = extracted.replacingOccurrences(of: #",\s*([}\]])"#, with: "$1", options: .regularExpression)
        guard let data = cleaned.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return parseObject(root)
    }

    /// Restores the opening quote that low-bit models sometimes drop from object keys
    /// (`{ action": "click", x": 217, "y": 54 }`). Used only after a normal parse fails,
    /// so well-formed JSON is never rewritten.
    static func repairMissingKeyQuotes(_ raw: String) -> String {
        raw.replacingOccurrences(of: #"([{,]\s*)([A-Za-z_][A-Za-z0-9_]*)"\s*:"#,
                                 with: "$1\"$2\":", options: .regularExpression)
    }

    /// Extract and validate either a single action object or a batched multi-step plan
    /// (`{"steps":[...]}` / `{"actions":[...]}` / `{"plan":[...]}` / top-level `[...]`),
    /// capped at 6 steps so predictable sequences execute in one model turn.
    static func parsePlan(_ raw: String) -> [AgentStep] {
        let steps = parsePlanCore(raw)
        guard steps.isEmpty else { return steps }
        let repaired = repairMissingKeyQuotes(raw)
        if repaired != raw {
            let fixed = parsePlanCore(repaired)
            if !fixed.isEmpty { return fixed }
        }
        return parseUnclosed(repaired).map { [$0] } ?? []
    }

    private static func parsePlanCore(_ raw: String) -> [AgentStep] {
        guard raw.utf8.count <= 16384 else { return [] }
        if let extracted = extractJSONObject(raw) {
            let cleaned = extracted.replacingOccurrences(of: #",\s*([}\]])"#, with: "$1", options: .regularExpression)
            if let data = cleaned.data(using: .utf8),
               let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                let outerThought = ((root["thought"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if let rawSteps = (root["steps"] as? [[String: Any]])
                    ?? (root["actions"] as? [[String: Any]])
                    ?? (root["plan"] as? [[String: Any]]),
                   !rawSteps.isEmpty {
                    var parsed: [AgentStep] = []
                    for item in rawSteps.prefix(6) {
                        guard let step = parseObject(item, fallbackThought: outerThought) else { continue }
                        parsed.append(step)
                        if step.action.isTerminal { break }
                    }
                    if !parsed.isEmpty { return parsed }
                }
                if let single = parseObject(root) {
                    return [single]
                }
            }
        }
        // Fallback: top-level JSON array of action objects `[ {...}, {...} ]`
        if let arrExtracted = extractJSONArray(raw) {
            let cleaned = arrExtracted.replacingOccurrences(of: #",\s*([}\]])"#, with: "$1", options: .regularExpression)
            if let data = cleaned.data(using: .utf8),
               let items = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
                var parsed: [AgentStep] = []
                for item in items.prefix(6) {
                    guard let step = parseObject(item) else { continue }
                    parsed.append(step)
                    if step.action.isTerminal { break }
                }
                if !parsed.isEmpty { return parsed }
            }
        }
        // Fallback: salvage complete leading step/shape objects from truncated JSON batches
        // (e.g. when generation hit the token cap mid-way through a multi-step array).
        return salvageTruncatedPlan(raw)
    }

    /// Extracts every complete balanced `{...}` object inside an unclosed `"steps":[...]` /
    /// `"actions":[...]` / `"plan":[...]` or `"canvas_shapes"` `"shapes":[...]` array so
    /// truncated model outputs don't waste a full turn on `parse_error`.
    private static func salvageTruncatedPlan(_ raw: String) -> [AgentStep] {
        func extractCompleteObjects(startingFrom arrayStart: String.Index) -> [[String: Any]] {
            var objects: [[String: Any]] = []
            var idx = raw.index(after: arrayStart)
            var inString = false
            var escaped = false
            var objDepth = 0
            var objStart: String.Index?
            while idx < raw.endIndex {
                let ch = raw[idx]
                if inString {
                    if escaped { escaped = false }
                    else if ch == "\\" { escaped = true }
                    else if ch == "\"" { inString = false }
                } else {
                    if ch == "\"" {
                        inString = true
                    } else if ch == "{" {
                        if objDepth == 0 { objStart = idx }
                        objDepth += 1
                    } else if ch == "}" {
                        if objDepth > 0 {
                            objDepth -= 1
                            if objDepth == 0, let s = objStart {
                                let slice = String(raw[s...idx])
                                    .replacingOccurrences(of: #",\s*([}\]])"#, with: "$1", options: .regularExpression)
                                if let data = slice.data(using: .utf8),
                                   let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                                    objects.append(dict)
                                }
                                objStart = nil
                            }
                        }
                    } else if ch == "]" && objDepth == 0 {
                        break
                    }
                }
                idx = raw.index(after: idx)
            }
            return objects
        }

        let lower = raw.lowercased()
        // 1. Truncated canvas_shapes / canvas_draw reply: salvage complete shapes and/or SVG path strings before the cut-off.
        if lower.contains("\"canvas_shapes\"") || lower.contains("\"draw_canvas_shapes\"") ||
           lower.contains("\"paint_shapes\"") || lower.contains("\"canvas_draw\"") || lower.contains("\"draw_canvas\"") {
            var root: [String: Any] = ["action": "canvas_shapes"]
            if let shapesKey = raw.range(of: "\"shapes\"", options: .caseInsensitive),
               let bracket = raw[shapesKey.upperBound...].firstIndex(of: "[") {
                let dicts = extractCompleteObjects(startingFrom: bracket)
                if !dicts.isEmpty { root["shapes"] = dicts }
            }
            if let pathsKey = raw.range(of: "\"paths\"", options: .caseInsensitive),
               let bracket = raw[pathsKey.upperBound...].firstIndex(of: "[") {
                var salvagedPaths: [String] = []
                var idx = raw.index(after: bracket)
                var inStr = false
                var esc = false
                var strStart: String.Index?
                while idx < raw.endIndex {
                    let ch = raw[idx]
                    if inStr {
                        if esc { esc = false }
                        else if ch == "\\" { esc = true }
                        else if ch == "\"" {
                            if let s = strStart {
                                let candidate = String(raw[raw.index(after: s)..<idx]).trimmingCharacters(in: .whitespacesAndNewlines)
                                if !candidate.isEmpty { salvagedPaths.append(candidate) }
                            }
                            inStr = false; strStart = nil
                        }
                    } else {
                        if ch == "\"" { inStr = true; strStart = idx }
                        else if ch == "]" { break }
                    }
                    idx = raw.index(after: idx)
                }
                if !salvagedPaths.isEmpty { root["paths"] = salvagedPaths }
            }
            if root["shapes"] != nil || root["paths"] != nil {
                if lower.contains("\"clear\":true") || lower.contains("\"clear\": true") ||
                   lower.contains("\"clear_first\":true") || lower.contains("\"clear_first\": true") {
                    root["clear"] = true
                }
                if let step = parseObject(root) {
                    return [step]
                }
            }
        }

        // 2. Truncated steps/actions/plan batch or top-level array.
        let arrayBracket: String.Index? = {
            for key in ["\"steps\"", "\"actions\"", "\"plan\""] {
                if let r = raw.range(of: key, options: .caseInsensitive),
                   let b = raw[r.upperBound...].firstIndex(of: "[") {
                    return b
                }
            }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("["), let b = raw.firstIndex(of: "[") { return b }
            return nil
        }()
        guard let bracket = arrayBracket else { return [] }
        let dicts = extractCompleteObjects(startingFrom: bracket)
        var parsed: [AgentStep] = []
        for dict in dicts.prefix(6) {
            guard let step = parseObject(dict) else { continue }
            parsed.append(step)
            if step.action.isTerminal { break }
        }
        return parsed
    }

    /// Returns a targeted correction hint when a model reply fails to parse,
    /// preventing repeated identical parse errors (e.g. `{"action":"key","key":"command"}`).
    static func parseFailureHint(_ raw: String) -> String {
        let lower = raw.lowercased()
        if lower.contains("\"key\"") && (lower.contains("\"command\"") || lower.contains("\"cmd\"") ||
            lower.contains("\"control\"") || lower.contains("\"ctrl\"") || lower.contains("\"option\"") ||
            lower.contains("\"alt\"") || lower.contains("\"shift\"")) {
            return "a modifier alone is invalid; use {\"action\":\"hotkey\",\"keys\":[\"command\",\"a\"]} (or [\"command\",\"z\"]) or {\"action\":\"key\",\"key\":\"backspace\"} or batch via {\"steps\":[...]}."
        }
        if lower.contains("\"draw_diagram\"") && (lower.contains("\"from_x\"") || lower.contains("\"to_x\"")) {
            return "use {\"action\":\"drag\",\"from_x\":400,\"from_y\":300,\"to_x\":600,\"to_y\":500} to draw strokes on a canvas (draw_diagram is only for draw.io nodes/shapes)."
        }
        if (lower.contains("\"draw_box\"") || lower.contains("\"draw_rect\"") || lower.contains("\"draw_circle\"") || lower.contains("\"draw_arrow\"") || lower.contains("\"draw_line\"")) &&
            (lower.contains("\"from_x\"") || lower.contains("\"to_x\"") || lower.contains("\"x1\"") || lower.contains("\"y1\"") || lower.contains("\"stroke\"") || lower.contains("\"fill\"") || lower.contains("\"line_")) {
            return "draw_box/draw_circle/draw_arrow are screen overlay annotations, NOT canvas drawing tools. To draw shapes on a paint canvas, use {\"action\":\"canvas_shapes\",\"shapes\":[{\"kind\":\"pyramid\",\"x\":80,\"y\":180,\"width\":220,\"height\":320}]} or {\"action\":\"drag\",\"from_x\":400,\"from_y\":300,\"to_x\":450,\"to_y\":400}."
        }
        if lower.contains("office_action") && !raw.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("}") {
            return "your office_action reply was cut off before it closed. Keep it short: no long rows (use params.sample:true for random values), and a short target (a range like A1:D7, or leave it out). For a new empty workbook use op new_workbook."
        }
        if lower.contains("\"drag\"") {
            return "drag needs integer 0-1000 coordinates from_x, from_y, to_x, to_y (or use hotkey/key)."
        }
        if lower.contains("null") && (lower.contains("coordinates") || lower.contains("\"x\"")) {
            return "click requires concrete integer 0-1000 coordinates x and y (never null), or use {\"action\":\"ask_user\",\"question\":\"...\"}."
        }
        return "return ONLY {\"action\":\"click\",\"x\":400,\"y\":350}, {\"action\":\"hotkey\",\"keys\":[\"command\",\"a\"]}, {\"steps\":[...,{\"action\":\"done\",\"summary\":\"...\"}]}, or {\"action\":\"done\",\"summary\":\"...\"}."
    }

    private static func parseObject(_ root: [String: Any], fallbackThought: String = "") -> AgentStep? {
        // Unwrap nested `arguments` / `params` / `parameters` / `args` or single-key `{"click":{...}}` shapes.
        var object = root
        if let nested = (root["arguments"] as? [String: Any])
            ?? (root["params"] as? [String: Any])
            ?? (root["parameters"] as? [String: Any])
            ?? (root["args"] as? [String: Any]) {
            for (k, v) in nested where object[k] == nil { object[k] = v }
        }
        var rawActionCandidate = (object["action"] as? String)
            ?? (object["tool"] as? String)
            ?? (object["name"] as? String)
            ?? (object["type"] as? String)
        if rawActionCandidate == nil {
            let knownActionKeys = ["click", "double_click", "right_click", "move", "mouse_move", "drag",
                                   "canvas_shapes", "select_tool",
                                   "type", "type_text", "key", "hotkey", "copy_paste", "scroll", "open_app", "open_url",
                                   "wait", "done", "ask_user", "draw_circle", "draw_box", "draw_arrow",
                                   "draw_spotlight", "show_text", "clear_overlay"]
            for k in knownActionKeys {
                if let sub = root[k] as? [String: Any] {
                    rawActionCandidate = k
                    for (sk, sv) in sub where object[sk] == nil { object[sk] = sv }
                    break
                }
            }
        }
        guard var rawAction = rawActionCandidate?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !rawAction.isEmpty else { return nil }

        // Handle function-call strings inside action, e.g. {"action": "click(300, 350)"} or {"action": "scroll(500, 500, -5)"}.
        if let parenStart = rawAction.firstIndex(of: "("), rawAction.hasSuffix(")") {
            let fnName = String(rawAction[..<parenStart]).trimmingCharacters(in: .whitespacesAndNewlines)
            let argStr = String(rawAction[rawAction.index(after: parenStart)..<rawAction.index(before: rawAction.endIndex)])
            let nums = argStr.split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
            rawAction = fnName
            if nums.count >= 2 && object["x"] == nil && object["y"] == nil {
                if fnName == "drag" && nums.count >= 4 {
                    object["from_x"] = nums[0]; object["from_y"] = nums[1]
                    object["to_x"] = nums[2]; object["to_y"] = nums[3]
                } else {
                    object["x"] = nums[0]; object["y"] = nums[1]
                    if fnName == "scroll" && nums.count >= 3 && object["dy"] == nil { object["dy"] = nums[2] }
                }
            } else if fnName == "scroll" && nums.count == 1 && object["dy"] == nil {
                object["dy"] = nums[0]
            }
        }

        // Unpack `coordinates` / `point` / `pos` / `coordinate` array `[x, y]` if present,
        // or handle malformed `"x": [82, 152], "y": [152]` slips from small quants.
        if object["x"] == nil || object["y"] == nil {
            let coordArray = (object["coordinates"] as? [Any])
                ?? (object["coordinate"] as? [Any])
                ?? (object["point"] as? [Any])
                ?? (object["pos"] as? [Any])
            if let arr = coordArray, arr.count >= 2 {
                if object["x"] == nil { object["x"] = arr[0] }
                if object["y"] == nil { object["y"] = arr[1] }
            }
        }
        if let xArr = object["x"] as? [Any], xArr.count == 2 {
            object["x"] = xArr[0]
            if object["y"] == nil { object["y"] = xArr[1] }
        }

        var rawKind: String
        switch rawAction {
        case "finish", "complete", "completed": rawKind = "done"
        case "left_click", "tap": rawKind = "click"
        case "mouse_move", "move_cursor", "move_mouse": rawKind = "move"
        case "press", "press_key": rawKind = "key"
        case "shortcut", "key_combo", "combo": rawKind = "hotkey"
        case "type_text", "input", "write", "enter_text": rawKind = "type"
        case "scroll_down": rawKind = "scroll"; if object["direction"] == nil && object["dy"] == nil { object["direction"] = "down" }
        case "scroll_up": rawKind = "scroll"; if object["direction"] == nil && object["dy"] == nil { object["direction"] = "up" }
        case "create_excel", "draw_excel", "build_spreadsheet", "make_spreadsheet", "excel_template", "create_table":
            rawKind = "create_spreadsheet"
        case "clear_spreadsheet", "clear_excel", "clear_excel_sheet", "clear_sheet", "clear_table", "delete_table", "remove_table":
            rawKind = "clear_spreadsheet"
        case "draw_line", "draw_stroke", "stroke": rawKind = "drag"
        case "canvas_shapes", "draw_canvas_shapes", "paint_shapes", "draw_canvas", "canvas_draw", "draw_svg": rawKind = "canvas_shapes"
        case "select_tool", "pick_tool", "use_tool", "choose_tool": rawKind = "select_tool"
        case "system_control", "sys_control", "set_system", "system": rawKind = "system_control"
        case "system_query", "system_status", "get_system_status", "query_system": rawKind = "system_query"
        case "tile_windows", "split_screen", "tile_screen", "arrange_windows", "split_windows": rawKind = "tile_windows"
        case "open_system_setting", "system_setting", "system_settings", "open_setting", "configure_setting": rawKind = "open_system_setting"
        case "office_action", "office", "excel_action", "word_action", "powerpoint_action", "ppt_action", "spreadsheet_action", "document_action", "slide_action":
            rawKind = "office_action"
        case "office_query", "excel_query", "word_query", "powerpoint_query", "inspect_office", "read_spreadsheet":
            rawKind = "office_query"
        case "open": rawKind = object["url"] != nil ? "open_url" : "open_app"
        default: rawKind = rawAction
        }
        // Models mix up {"action":"key","key":"escape"} and
        // {"action":"hotkey","keys":["escape"]}. Both still get validated below.
        if rawKind == "key" || rawKind == "hotkey", object["key"] == nil {
            let keys = (object["keys"] as? [String]) ?? (object["keys"] as? String)?.split(separator: "+").map(String.init) ?? []
            if keys.count == 1 {
                rawKind = "key"
                object["key"] = keys[0]
            } else if keys.count > 1 { rawKind = "hotkey" }
        }
        let thought = ((object["thought"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let boundedThought = String(thought.prefix(200))

        func parseScalarInt(_ raw: Any?) -> Int? {
            if let num = raw as? NSNumber, CFGetTypeID(num) != CFBooleanGetTypeID() {
                return Int(num.doubleValue.rounded())
            }
            if let str = raw as? String,
               let dbl = Double(str.trimmingCharacters(in: .whitespacesAndNewlines)) {
                return Int(dbl.rounded())
            }
            if let arr = raw as? [Any], arr.count == 1 {
                return parseScalarInt(arr[0])
            }
            return nil
        }
        func intVal(_ key: String, in dict: [String: Any] = object) -> Int? {
            parseScalarInt(dict[key])
        }
        func coord(_ key: String) -> Int? {
            guard let v = intVal(key), (0...1000).contains(v) else { return nil }
            return v
        }
        func boolVal(_ key: String) -> Bool {
            if let num = object[key] as? NSNumber, CFGetTypeID(num) == CFBooleanGetTypeID() {
                return num.boolValue
            }
            if let str = (object[key] as? String)?.lowercased() {
                return str == "true"
            }
            return false
        }
        func parseEdges() -> [DiagramEdge] {
            var edges = [DiagramEdge]()
            if let rawEdges = object["edges"] as? [[String: Any]] {
                for item in rawEdges.prefix(50) {
                    let rawFrom = (item["from"] as? String) ?? (item["source"] as? String)
                    let rawTo = (item["to"] as? String) ?? (item["target"] as? String)
                    guard let from = rawFrom?.trimmingCharacters(in: .whitespacesAndNewlines),
                          let to = rawTo?.trimmingCharacters(in: .whitespacesAndNewlines),
                          !from.isEmpty, !to.isEmpty else { continue }
                    let label = ((item["label"] as? String) ?? (item["text"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    edges.append(DiagramEdge(from: String(from.prefix(40)), to: String(to.prefix(40)), label: String(label.prefix(40))))
                }
            }
            return edges
        }
        func parseDrawTarget() -> (valid: Bool, target: String?) {
            guard let raw = (object["app"] as? String ?? object["browser"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !raw.isEmpty else {
                return (true, nil)
            }
            if ["draw.io", "drawio", "diagrams.net", "offline", "desktop", "app", "local"].contains(raw) {
                return (true, "draw.io")
            }
            if browserBundleIDs[raw] != nil { return (true, raw) }
            return (false, nil)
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
            guard let name = (object["app"] as? String
                              ?? object["name"] as? String
                              ?? object["app_name"] as? String
                              ?? object["application"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
                  !name.isEmpty, name.count <= 80,
                  !AgentExecutor.isBlockedAppQuery(name) else { return nil }
            action = .openApp(name: name)
        case "draw_diagram", "draw_shapes":
            let parsedTarget = parseDrawTarget()
            guard parsedTarget.valid else { return nil }
            let title = ((object["title"] as? String) ?? "Diagram").trimmingCharacters(in: .whitespacesAndNewlines)
            let edges = parseEdges()
            if let rawShapes = object["shapes"] as? [[String: Any]], !rawShapes.isEmpty, rawShapes.count <= 30 {
                var shapes = [DiagramShape]()
                for (idx, item) in rawShapes.enumerated() {
                    let id = ((item["id"] as? String) ?? "s\(idx)").trimmingCharacters(in: .whitespacesAndNewlines)
                    let kind = ((item["kind"] as? String ?? item["shape"] as? String ?? item["type"] as? String) ?? "rounded")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    let label = ((item["label"] as? String ?? item["name"] as? String ?? item["text"] as? String) ?? "")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !id.isEmpty, !kind.isEmpty, label.count <= 80,
                          let x = intVal("x", in: item), let y = intVal("y", in: item),
                          let w = intVal("width", in: item) ?? intVal("w", in: item),
                          let h = intVal("height", in: item) ?? intVal("h", in: item) else { continue }
                    let fill = (item["fill"] as? String ?? item["color"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                    let stroke = (item["stroke"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                    let rotation = intVal("rotation", in: item) ?? 0
                    shapes.append(DiagramShape(id: String(id.prefix(40)), kind: String(kind.prefix(24)),
                                               label: String(label.prefix(80)),
                                               x: max(0, min(1400, x)), y: max(0, min(1000, y)),
                                               width: max(16, min(900, w)), height: max(16, min(700, h)),
                                               fill: fill, stroke: stroke, rotation: rotation))
                }
                guard !shapes.isEmpty else { return nil }
                action = .drawShapes(title: String(title.prefix(80)), shapes: shapes, edges: edges, target: parsedTarget.target)
            } else if let rawNodes = object["nodes"] as? [[String: Any]], !rawNodes.isEmpty, rawNodes.count <= 30 {
                var nodes = [DiagramNode]()
                for (idx, item) in rawNodes.enumerated() {
                    let id = ((item["id"] as? String) ?? "n\(idx)").trimmingCharacters(in: .whitespacesAndNewlines)
                    let label = ((item["label"] as? String ?? item["name"] as? String ?? item["text"] as? String ?? item["title"] as? String) ?? id)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !id.isEmpty, !label.isEmpty, label.count <= 80 else { continue }
                    let tier = intVal("tier", in: item) ?? min(3, idx / 3)
                    let kind = ((item["kind"] as? String ?? item["type"] as? String) ?? "service").trimmingCharacters(in: .whitespacesAndNewlines)
                    nodes.append(DiagramNode(id: String(id.prefix(40)), label: String(label.prefix(80)), tier: tier, kind: String(kind.prefix(24))))
                }
                guard !nodes.isEmpty else { return nil }
                action = .drawDiagram(title: String(title.prefix(80)), nodes: nodes, edges: edges, browser: parsedTarget.target)
            } else if let fx = coord("from_x") ?? coord("start_x"),
                      let fy = coord("from_y") ?? coord("start_y"),
                      let tx = coord("to_x") ?? coord("end_x"),
                      let ty = coord("to_y") ?? coord("end_y") {
                // Model emitted canvas drag coordinates under action="draw_diagram" in a paint app.
                action = .drag(fromX: fx, fromY: fy, toX: tx, toY: ty)
            } else {
                return nil
            }
        case "canvas_shapes":
            func doubleVal(_ key: String, in dict: [String: Any]) -> Double? {
                if let num = dict[key] as? NSNumber, CFGetTypeID(num) != CFBooleanGetTypeID() { return num.doubleValue }
                if let str = dict[key] as? String { return Double(str.trimmingCharacters(in: .whitespacesAndNewlines)) }
                return nil
            }
            var shapes: [CanvasShape] = []
            if let rawShapes = (object["shapes"] as? [[String: Any]]) ?? (object["items"] as? [[String: Any]]) {
                for item in rawShapes.prefix(24) {
                    if let d = (item["d"] as? String ?? item["path"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !d.isEmpty {
                        shapes.append(CanvasShape.fromSVGPath(d))
                        continue
                    }
                    let kind = ((item["kind"] as? String ?? item["k"] as? String ?? item["shape"] as? String ?? item["type"] as? String) ?? "triangle")
                        .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    guard !kind.isEmpty else { continue }
                    let rot = doubleVal("rotation", in: item) ?? doubleVal("angle", in: item) ?? doubleVal("rot", in: item) ?? 0
                    let startDeg = doubleVal("start_deg", in: item) ?? doubleVal("start_angle", in: item) ?? 0
                    let endDeg = doubleVal("end_deg", in: item) ?? doubleVal("end_angle", in: item) ?? 180
                    let rep = intVal("count", in: item) ?? intVal("repeat", in: item) ?? intVal("petals", in: item) ?? 1
                    var pts: [CanvasPoint] = []
                    if let rawPts = (item["points"] as? [[Any]]) ?? (item["p"] as? [[Any]]) {
                        for pair in rawPts.prefix(48) where pair.count >= 2 {
                            if let px = parseScalarInt(pair[0]), let py = parseScalarInt(pair[1]) {
                                pts.append(CanvasPoint(x: px, y: py))
                            }
                        }
                    } else if let list = item["points"] as? String {
                        // Small quants often write SVG-style "250,650 300,750" here.
                        pts = SVGPathTessellator.coordinatePairs(list).prefix(48).map {
                            CanvasPoint(x: Int(max(-9999, min(9999, $0.0)).rounded()), y: Int(max(-9999, min(9999, $0.1)).rounded()))
                        }
                    }
                    if !pts.isEmpty {
                        let xs = pts.map(\.x), ys = pts.map(\.y)
                        let minX = xs.min() ?? 0, minY = ys.min() ?? 0
                        let maxX = xs.max() ?? minX + 100, maxY = ys.max() ?? minY + 100
                        shapes.append(CanvasShape(kind: String(kind.prefix(24)), x: minX, y: minY,
                                                  width: max(12, maxX - minX), height: max(12, maxY - minY),
                                                  points: pts, rotation: rot, startDeg: startDeg, endDeg: endDeg, repeatCount: rep))
                        continue
                    }
                    if (kind == "line" || kind == "segment"),
                       let fx = intVal("from_x", in: item) ?? intVal("start_x", in: item) ?? intVal("x1", in: item),
                       let fy = intVal("from_y", in: item) ?? intVal("start_y", in: item) ?? intVal("y1", in: item),
                       let tx = intVal("to_x", in: item) ?? intVal("end_x", in: item) ?? intVal("x2", in: item),
                       let ty = intVal("to_y", in: item) ?? intVal("end_y", in: item) ?? intVal("y2", in: item) {
                        shapes.append(CanvasShape(kind: "line", x: min(fx, tx), y: min(fy, ty),
                                                  width: max(12, abs(tx - fx)), height: max(12, abs(ty - fy)),
                                                  points: [CanvasPoint(x: fx, y: fy), CanvasPoint(x: tx, y: ty)],
                                                  rotation: rot))
                        continue
                    }
                    if let cx = intVal("cx", in: item), let cy = intVal("cy", in: item) {
                        let rx = intVal("rx", in: item) ?? intVal("r", in: item) ?? intVal("radius", in: item) ?? 90
                        let ry = intVal("ry", in: item) ?? intVal("r", in: item) ?? intVal("radius", in: item) ?? rx
                        let safeRx = max(8, min(500, rx))
                        let safeRy = max(8, min(500, ry))
                        shapes.append(CanvasShape(kind: String(kind.prefix(24)),
                                                  x: max(0, cx - safeRx), y: max(0, cy - safeRy),
                                                  width: min(1000, safeRx * 2), height: min(1000, safeRy * 2),
                                                  rotation: rot, startDeg: startDeg, endDeg: endDeg, repeatCount: rep))
                        continue
                    }
                    guard let x = intVal("x", in: item), let y = intVal("y", in: item) else { continue }
                    let w = intVal("width", in: item) ?? intVal("w", in: item) ?? intVal("size", in: item) ?? 180
                    let h = intVal("height", in: item) ?? intVal("h", in: item) ?? intVal("size", in: item) ?? w
                    shapes.append(CanvasShape(kind: String(kind.prefix(24)), x: x, y: y, width: w, height: h,
                                              rotation: rot, startDeg: startDeg, endDeg: endDeg, repeatCount: rep))
                }
            }
            if let rawPaths = object["paths"] as? [Any] {
                for entry in rawPaths.prefix(24) {
                    if let d = entry as? String, !d.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        shapes.append(CanvasShape.fromSVGPath(d))
                    } else if let dict = entry as? [String: Any],
                              let d = (dict["d"] as? String ?? dict["path"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                              !d.isEmpty {
                        shapes.append(CanvasShape.fromSVGPath(d))
                    }
                }
            }
            if let singlePath = (object["path"] as? String ?? object["d"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !singlePath.isEmpty {
                shapes.append(CanvasShape.fromSVGPath(singlePath))
            }
            if let svgMarkup = (object["svg"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !svgMarkup.isEmpty {
                shapes.append(contentsOf: SVGPathTessellator.parseSVGMarkup(svgMarkup))
            }
            // Parse optional viewBox `[w, h]`, `[0, 0, w, h]`, or `"0 0 100 100"`.
            let viewBox: (Double, Double)? = {
                if let arr = (object["viewBox"] as? [Any]) ?? (object["viewbox"] as? [Any]) {
                    let nums = arr.compactMap { v -> Double? in
                        if let n = v as? NSNumber { return n.doubleValue }
                        if let s = v as? String { return Double(s) }
                        return nil
                    }
                    if nums.count >= 4 { return (nums[2], nums[3]) }
                    if nums.count >= 2 { return (nums[0], nums[1]) }
                } else if let str = (object["viewBox"] as? String) ?? (object["viewbox"] as? String) {
                    let nums = str.replacingOccurrences(of: ",", with: " ")
                        .split(whereSeparator: { $0.isWhitespace })
                        .compactMap { Double($0) }
                    if nums.count >= 4 { return (nums[2], nums[3]) }
                    if nums.count >= 2 { return (nums[0], nums[1]) }
                }
                return nil
            }()
            shapes = CanvasShape.normalizeScaleIfNeeded(shapes, viewBox: viewBox)
            guard !shapes.isEmpty else { return nil }
            let clearFirst = boolVal("clear") || boolVal("clear_first") || boolVal("clear_canvas")
            let rawTool = (object["tool"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let tool = (rawTool?.isEmpty == false) ? String(rawTool!.prefix(32)) : nil
            action = .drawCanvasShapes(shapes: shapes, clearFirst: clearFirst, tool: tool)
        case "select_tool":
            guard let rawTool = (object["tool"] as? String ?? object["name"] as? String ?? object["label"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
                  !rawTool.isEmpty else { return nil }
            action = .selectTool(name: PaintToolResolver.canonicalName(for: String(rawTool.prefix(32))))
        case "create_spreadsheet":
            func stringifyCell(_ value: Any) -> String {
                if let str = value as? String { return String(str.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120)) }
                if let num = value as? NSNumber {
                    if CFGetTypeID(num) == CFBooleanGetTypeID() { return num.boolValue ? "TRUE" : "FALSE" }
                    return num.stringValue
                }
                return ""
            }
            let title = ((object["title"] as? String) ?? "Excel Template").trimmingCharacters(in: .whitespacesAndNewlines)
            let sheetName = ((object["sheet"] as? String ?? object["sheet_name"] as? String) ?? "Template")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let rawHeaders = (object["headers"] as? [Any]) ?? (object["columns"] as? [Any]) ?? []
            let headers = rawHeaders.prefix(16).map(stringifyCell).filter { !$0.isEmpty }
            let rawRows = (object["rows"] as? [[Any]]) ?? (object["data"] as? [[Any]]) ?? []
            let rows = rawRows.prefix(60).map { row in row.prefix(16).map(stringifyCell) }
            guard !headers.isEmpty else { return nil }
            action = .createSpreadsheet(title: String(title.prefix(80)),
                                        sheetName: String(sheetName.prefix(31)),
                                        headers: headers, rows: rows)
        case "clear_spreadsheet":
            action = .clearSpreadsheet
        case "click", "double_click", "right_click":
            guard let x = coord("x"), let y = coord("y") else { return nil }
            let button: AgentMouseButton = (rawKind == "right_click" || (object["button"] as? String)?.lowercased() == "right") ? .right : .left
            let clicks: Int = rawKind == "double_click" ? 2 : max(1, min(2, intVal("clicks") ?? 1))
            action = .click(x: x, y: y, button: button, clicks: button == .right ? 1 : clicks)
        case "move":
            guard let x = coord("x"), let y = coord("y") else { return nil }
            action = .move(x: x, y: y)
        case "drag":
            func pairCoords(_ key: String) -> (Int, Int)? {
                guard let arr = object[key] as? [Any], arr.count >= 2,
                      let x = parseScalarInt(arr[0]), let y = parseScalarInt(arr[1]),
                      (0...1000).contains(x), (0...1000).contains(y) else { return nil }
                return (x, y)
            }
            let fromPair = pairCoords("from") ?? pairCoords("start")
            let toPair = pairCoords("to") ?? pairCoords("end")
            let hasX1ToX2 = coord("from_x") == nil && coord("start_x") == nil && coord("x0") == nil &&
                coord("x1") != nil && coord("y1") != nil && coord("x2") != nil && coord("y2") != nil
            guard let fx = hasX1ToX2 ? coord("x1") : (coord("from_x") ?? coord("start_x") ?? coord("x0") ?? fromPair?.0),
                  let fy = hasX1ToX2 ? coord("y1") : (coord("from_y") ?? coord("start_y") ?? coord("y0") ?? fromPair?.1),
                  let tx = hasX1ToX2 ? coord("x2") : (coord("to_x") ?? coord("end_x") ?? coord("x1") ?? toPair?.0),
                  let ty = hasX1ToX2 ? coord("y2") : (coord("to_y") ?? coord("end_y") ?? coord("y1") ?? toPair?.1) else { return nil }
            action = .drag(fromX: fx, fromY: fy, toX: tx, toY: ty)
        case "type":
            guard let text = object["text"] as? String, validAgentText(text) else { return nil }
            action = .type(text: text, submit: boolVal("submit"))
        case "key":
            guard var name = (object["key"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                  !name.isEmpty else { return nil }
            if name.contains("+") {
                let parts = name.split(separator: "+").map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
                guard parts.count >= 2, parts.count <= 4 else { return nil }
                let comboKey = normalizeKeyName(parts.last!)
                let mods = parts.dropLast().map(normalizeModifierName)
                guard !mods.contains(""), Set(mods).count == mods.count, keyCodes[comboKey] != nil,
                      !isBlockedHotkey(modifiers: mods, key: comboKey) else { return nil }
                action = .hotkey(modifiers: mods, key: comboKey)
            } else {
                name = normalizeKeyName(name)
                guard keyCodes[name] != nil, name.count > 1 || ["return", "tab", "space"].contains(name) else { return nil }
                action = .key(name: name)
            }
        case "hotkey":
            let rawKeys: [String]
            if let arr = object["keys"] as? [String] {
                rawKeys = arr
            } else if let str = object["keys"] as? String {
                rawKeys = str.split(separator: "+").map(String.init)
            } else {
                return nil
            }
            guard rawKeys.count >= 2, rawKeys.count <= 4 else { return nil }
            let normalized = rawKeys.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            let key = normalizeKeyName(normalized.last!)
            let mods = normalized.dropLast().map(normalizeModifierName)
            guard !mods.contains(""), Set(mods).count == mods.count, keyCodes[key] != nil,
                  !isBlockedHotkey(modifiers: mods, key: key) else { return nil }
            action = .hotkey(modifiers: mods, key: key)
        case "copy_paste", "copy_and_paste", "transfer_text":
            let fx = coord("from_x") ?? coord("source_x") ?? coord("start_x")
            let fy = coord("from_y") ?? coord("source_y") ?? coord("start_y")
            let tx = coord("to_x") ?? coord("target_x") ?? coord("end_x")
            let ty = coord("to_y") ?? coord("target_y") ?? coord("end_y")
            let hasSrc = (fx != nil && fy != nil)
            let hasDst = (tx != nil && ty != nil)
            guard hasSrc || hasDst else { return nil }
            let srcLabel = (object["source_label"] as? String ?? object["from_label"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let dstLabel = (object["target_label"] as? String ?? object["to_label"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            action = .copyPaste(
                fromX: hasSrc ? fx : nil, fromY: hasSrc ? fy : nil,
                toX: hasDst ? tx : nil, toY: hasDst ? ty : nil,
                sourceLabel: srcLabel?.isEmpty == true ? nil : srcLabel.map { String($0.prefix(60)) },
                targetLabel: dstLabel?.isEmpty == true ? nil : dstLabel.map { String($0.prefix(60)) },
                sourceText: nil
            )
        case "scroll":
            let x = coord("x") ?? 500
            let y = coord("y") ?? 500
            let rawDir = (object["direction"] as? String ?? object["dir"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let dy: Int
            if let rawDir {
                let mag = max(1, min(12, abs(intVal("amount") ?? intVal("dy") ?? 6)))
                if rawDir == "down" { dy = -mag }
                else if rawDir == "up" { dy = mag }
                else { return nil }
            } else if let rawDy = intVal("dy"), rawDy != 0 {
                dy = max(-12, min(12, rawDy))
            } else {
                return nil
            }
            action = .scroll(x: x, y: y, dy: dy)
        case "open_folder", "reveal_folder":
            guard let raw = (object["folder"] as? String ?? object["name"] as? String ?? object["path"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
                  let canonical = AgentExecutor.canonicalFolderName(raw) else { return nil }
            action = .openFolder(name: canonical)
        case "organize_folder", "categorize_folder", "categorize_files", "create_category_folders":
            let rawFolder = (object["folder"] as? String ?? object["directory"] as? String ?? object["target"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? "Desktop"
            let folderName = AgentExecutor.canonicalFolderName(rawFolder) ?? (rawFolder.isEmpty ? "Desktop" : String(rawFolder.prefix(64)))
            let rawCategories = (object["categories"] as? [[String: Any]])
                ?? (object["folders"] as? [[String: Any]])
                ?? (object["groups"] as? [[String: Any]])
                ?? []
            var categories: [FolderCategoryPlan] = []
            var seenNames = Set<String>()
            var totalFiles = 0
            for item in rawCategories.prefix(24) {
                guard let rawName = (item["name"] as? String ?? item["folder"] as? String ?? item["category"] as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                      let safeName = AgentExecutor.sanitizeCategoryFolderName(rawName),
                      seenNames.insert(safeName.lowercased()).inserted else { continue }
                let rawFiles = (item["files"] as? [Any]) ?? (item["items"] as? [Any]) ?? []
                var safeFiles: [String] = []
                for f in rawFiles {
                    guard totalFiles < 200,
                          let fname = (f as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                          AgentExecutor.isSafeDirectFileName(fname) else { continue }
                    safeFiles.append(fname)
                    totalFiles += 1
                }
                categories.append(FolderCategoryPlan(name: safeName, files: safeFiles))
            }
            guard !categories.isEmpty else { return nil }
            action = .organizeFolder(folder: folderName, categories: categories)
        case "minimize", "minimize_window":
            let app = (object["app"] as? String ?? object["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let app, !app.isEmpty, AgentStep.blockedAppNames.contains(app.lowercased()) { return nil }
            action = .windowAction(operation: "minimize", app: app?.isEmpty == true ? nil : app)
        case "maximize", "maximize_window", "zoom_window":
            let app = (object["app"] as? String ?? object["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let app, !app.isEmpty, AgentStep.blockedAppNames.contains(app.lowercased()) { return nil }
            action = .windowAction(operation: "maximize", app: app?.isEmpty == true ? nil : app)
        case "hide", "hide_app", "hide_window":
            let app = (object["app"] as? String ?? object["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let app, !app.isEmpty, AgentStep.blockedAppNames.contains(app.lowercased()) { return nil }
            action = .windowAction(operation: "hide", app: app?.isEmpty == true ? nil : app)
        case "close_window":
            let app = (object["app"] as? String ?? object["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let app, !app.isEmpty, AgentStep.blockedAppNames.contains(app.lowercased()) { return nil }
            action = .windowAction(operation: "close_window", app: app?.isEmpty == true ? nil : app)
        case "window_action", "window":
            var op = ((object["operation"] as? String) ?? (object["op"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if op == "close" { op = "close_window" }
            guard ["minimize", "maximize", "hide", "close_window"].contains(op) else { return nil }
            let app = (object["app"] as? String ?? object["name"] as? String ?? object["target"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let app, !app.isEmpty, AgentStep.blockedAppNames.contains(app.lowercased()) { return nil }
            action = .windowAction(operation: op, app: app?.isEmpty == true ? nil : app)
        case "wait":
            let ms = max(200, min(3000, intVal("ms") ?? 1000))
            action = .wait(ms: ms)
        case "annotate", "highlight":
            guard let x = coord("x"), let y = coord("y") else { return nil }
            let label = ((object["label"] as? String) ?? boundedThought).trimmingCharacters(in: .whitespacesAndNewlines)
            let styleName = (object["style"] as? String)?.lowercased() ?? "highlight"
            let style: AnnotationStyle = styleName == "circle" ? .circle : (styleName == "arrow" ? .arrow : .highlight)
            action = .annotate(x: x, y: y, style: style, label: String(label.prefix(80)))
        case "draw_circle":
            guard let x = coord("x"), let y = coord("y") else { return nil }
            let radius = max(12, min(240, intVal("radius") ?? 36))
            let color = OverlayStyleSettings.sanitizeHex(object["color"] as? String)
            let label = ((object["label"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            action = .drawCircle(x: x, y: y, radius: radius, colorHex: color, label: String(label.prefix(80)))
        case "draw_box", "draw_rect":
            guard let x = coord("x"), let y = coord("y"),
                  let rawW = intVal("width") ?? intVal("w"),
                  let rawH = intVal("height") ?? intVal("h"),
                  rawW >= 10, rawH >= 10 else { return nil }
            let w = min(1000 - x, rawW)
            let h = min(1000 - y, rawH)
            guard w >= 10, h >= 10 else { return nil }
            let color = OverlayStyleSettings.sanitizeHex(object["color"] as? String)
            let label = ((object["label"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            action = .drawBox(x: x, y: y, width: w, height: h, colorHex: color, label: String(label.prefix(80)))
        case "draw_arrow":
            guard let tx = coord("to_x") ?? coord("x"), let ty = coord("to_y") ?? coord("y") else { return nil }
            let fx = coord("from_x")
            let fy = coord("from_y")
            let color = OverlayStyleSettings.sanitizeHex(object["color"] as? String)
            let label = ((object["label"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            action = .drawArrow(fromX: fx, fromY: fy, toX: tx, toY: ty, colorHex: color, label: String(label.prefix(80)))
        case "draw_spotlight", "spotlight":
            guard let x = coord("x"), let y = coord("y"),
                  let rawW = intVal("width") ?? intVal("w"),
                  let rawH = intVal("height") ?? intVal("h"),
                  rawW >= 20, rawH >= 20 else { return nil }
            let w = min(1000 - x, rawW)
            let h = min(1000 - y, rawH)
            guard w >= 20, h >= 20 else { return nil }
            let label = ((object["label"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            action = .drawSpotlight(x: x, y: y, width: w, height: h, label: String(label.prefix(100)))
        case "show_text", "show_card":
            guard let text = (object["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !text.isEmpty else { return nil }
            let x = coord("x") ?? 500
            let y = coord("y") ?? 140
            let bg = OverlayStyleSettings.sanitizeHex(object["background_color"] as? String ?? object["bg"] as? String)
            let fg = OverlayStyleSettings.sanitizeHex(object["text_color"] as? String ?? object["color"] as? String)
            action = .showText(text: String(text.prefix(360)), x: x, y: y, backgroundHex: bg, textHex: fg)
        case "clear_overlay", "clear_annotations":
            action = .clearOverlay
        case "set_overlay_style":
            let bg = OverlayStyleSettings.sanitizeHex(object["background_color"] as? String)
            let fg = OverlayStyleSettings.sanitizeHex(object["text_color"] as? String)
            let accent = OverlayStyleSettings.sanitizeHex(object["accent_color"] as? String)
            guard bg != nil || fg != nil || accent != nil else { return nil }
            action = .setOverlayStyle(backgroundHex: bg, textHex: fg, accentHex: accent)
        case "system_control":
            guard let cat = ((object["category"] as? String) ?? (object["setting"] as? String) ?? (object["domain"] as? String))?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !cat.isEmpty else { return nil }
            let op = ((object["operation"] as? String) ?? (object["op"] as? String) ?? (object["command"] as? String) ?? "set").trimmingCharacters(in: .whitespacesAndNewlines)
            let tgt = ((object["target"] as? String) ?? (object["device"] as? String) ?? (object["app"] as? String))?.trimmingCharacters(in: .whitespacesAndNewlines)
            let val: String?
            if let s = (object["value"] as? String) ?? (object["level"] as? String) ?? (object["state"] as? String) {
                val = s.trimmingCharacters(in: .whitespacesAndNewlines)
            } else if let num = object["value"] as? NSNumber {
                if CFGetTypeID(num) == CFBooleanGetTypeID() {
                    val = num.boolValue ? "on" : "off"
                } else {
                    val = "\(Int(num.doubleValue.rounded()))%"
                }
            } else {
                val = nil
            }
            action = .systemControl(category: String(cat.prefix(48)), operation: String(op.prefix(48)), target: tgt.map { String($0.prefix(80)) }, value: val.map { String($0.prefix(80)) })
        case "system_query":
            let topic = ((object["topic"] as? String) ?? (object["category"] as? String) ?? (object["query"] as? String) ?? "overview").trimmingCharacters(in: .whitespacesAndNewlines)
            action = .systemQuery(topic: topic.isEmpty ? "overview" : String(topic.prefix(48)))
        case "tile_windows":
            let restore = boolVal("restore") || boolVal("undo")
            var swapPair: TileSwapPair? = nil
            if let swapArr = object["swap"] as? [Any], swapArr.count == 2,
               let a = parseScalarInt(swapArr[0]), let b = parseScalarInt(swapArr[1]), a >= 1, b >= 1 {
                swapPair = TileSwapPair(first: a, second: b)
            }
            var parsedTargets: [TileTarget] = []
            if let rawTargets = object["targets"] as? [Any] {
                for item in rawTargets.prefix(16) {
                    if let s = item as? String {
                        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
                        if t.lowercased().hasPrefix("folder:") {
                            let f = String(t.dropFirst(7)).trimmingCharacters(in: .whitespacesAndNewlines)
                            if !f.isEmpty { parsedTargets.append(.folder(f)) }
                        } else if t.lowercased().hasPrefix("app:") {
                            let a = String(t.dropFirst(4)).trimmingCharacters(in: .whitespacesAndNewlines)
                            if !a.isEmpty { parsedTargets.append(.app(a)) }
                        } else if !t.isEmpty {
                            let low = t.lowercased()
                            if ["desktop", "downloads", "documents", "applications", "pictures", "movies", "music", "home"].contains(low) {
                                parsedTargets.append(.folder(t))
                            } else {
                                parsedTargets.append(.app(t))
                            }
                        }
                    } else if let dict = item as? [String: Any] {
                        let kind = (dict["kind"] as? String ?? dict["type"] as? String ?? "app").lowercased()
                        if let name = (dict["name"] as? String ?? dict["folder"] as? String ?? dict["app"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                           !name.isEmpty {
                            parsedTargets.append(kind == "folder" ? .folder(name) : .app(name))
                        }
                    }
                }
            }
            if let rawFolders = object["folders"] as? [String] {
                for f in rawFolders.prefix(16) {
                    let clean = f.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !clean.isEmpty { parsedTargets.append(.folder(clean)) }
                }
            }
            if let rawApps = object["apps"] as? [String] {
                for a in rawApps.prefix(16) {
                    let clean = a.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !clean.isEmpty { parsedTargets.append(.app(clean)) }
                }
            }
            let count = intVal("count") ?? intVal("sections") ?? intVal("panes")
            let layout = TileLayoutMode.parse(object["layout"] as? String)
            let displayIdx = intVal("display") ?? intVal("display_index") ?? intVal("monitor")
            action = .tileWindows(targets: parsedTargets, count: count, layout: layout, displayIndex: displayIdx, swapIndices: swapPair, restore: restore)
        case "open_system_setting":
            let pane = ((object["pane"] as? String) ?? (object["category"] as? String) ?? (object["setting"] as? String) ?? "general").trimmingCharacters(in: .whitespacesAndNewlines)
            let targetApp = ((object["target_app"] as? String) ?? (object["app"] as? String))?.trimmingCharacters(in: .whitespacesAndNewlines)
            let query = ((object["query"] as? String) ?? (object["setting_query"] as? String) ?? (object["option"] as? String))?.trimmingCharacters(in: .whitespacesAndNewlines)
            let desiredState: String?
            if let s = (object["state"] as? String) ?? (object["desired_state"] as? String) ?? (object["value"] as? String) {
                desiredState = s.trimmingCharacters(in: .whitespacesAndNewlines)
            } else if let num = object["state"] as? NSNumber, CFGetTypeID(num) == CFBooleanGetTypeID() {
                desiredState = num.boolValue ? "on" : "off"
            } else {
                desiredState = nil
            }
            let autoClose = boolVal("auto_close") || boolVal("close_after")
            action = .openSystemSetting(
                pane: pane.isEmpty ? "general" : String(pane.prefix(64)),
                targetApp: targetApp.map { String($0.prefix(80)) },
                settingQuery: query.map { String($0.prefix(100)) },
                desiredState: desiredState.map { String($0.prefix(32)) },
                autoClose: autoClose
            )
        case "office_action":
            let inferredApp: String? = {
                if let explicit = (object["app"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !explicit.isEmpty {
                    return String(explicit.prefix(32))
                }
                if rawAction.hasPrefix("excel") || rawAction.hasPrefix("spreadsheet") { return "excel" }
                if rawAction.hasPrefix("word") || rawAction.hasPrefix("document") { return "word" }
                if rawAction.hasPrefix("powerpoint") || rawAction.hasPrefix("ppt") || rawAction.hasPrefix("slide") { return "powerpoint" }
                return nil
            }()
            let opRaw = ((object["op"] as? String) ?? (object["operation"] as? String) ?? (object["command"] as? String) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !opRaw.isEmpty else { return nil }
            let targetStr = ((object["target"] as? String) ?? (object["range"] as? String) ?? (object["cell"] as? String))?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            var params: [String: String] = [:]
            if let paramDict = object["params"] as? [String: Any] {
                for (k, v) in paramDict {
                    if let arr = v as? [Any],
                       let data = try? JSONSerialization.data(withJSONObject: arr),
                       let json = String(data: data, encoding: .utf8) {
                        params["\(k)_json"] = String(json.prefix(4000))
                    } else if let num = v as? NSNumber, CFGetTypeID(num) == CFBooleanGetTypeID() {
                        params[k] = num.boolValue ? "true" : "false"
                    } else {
                        params[k] = String("\(v)".prefix(500))
                    }
                }
            }
            for flatKey in ["value", "formula", "text", "title", "body", "name", "format", "number_format", "by", "order", "find", "replace", "rows", "cols", "columns", "row", "column", "slide", "level", "type", "chart_type", "align", "bold", "italic", "underline", "color", "fill", "size", "font", "mode", "notes", "path", "headers", "values", "data", "sample", "random", "chart", "with_chart", "count", "table_name", "start", "match_case", "whole"] where params[flatKey] == nil {
                if let v = object[flatKey] {
                    if let arr = v as? [Any],
                       let data = try? JSONSerialization.data(withJSONObject: arr),
                       let json = String(data: data, encoding: .utf8) {
                        params["\(flatKey)_json"] = String(json.prefix(4000))
                    } else if let num = v as? NSNumber, CFGetTypeID(num) == CFBooleanGetTypeID() {
                        params[flatKey] = num.boolValue ? "true" : "false"
                    } else {
                        params[flatKey] = String("\(v)".prefix(500))
                    }
                }
            }
            action = .officeAction(
                app: inferredApp,
                op: String(opRaw.lowercased().replacingOccurrences(of: "-", with: "_").prefix(48)),
                target: (targetStr?.isEmpty == false) ? String(targetStr!.prefix(80)) : nil,
                params: params
            )
        case "office_query":
            let appStr = (object["app"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let topic = ((object["topic"] as? String) ?? (object["query"] as? String) ?? "summary").trimmingCharacters(in: .whitespacesAndNewlines)
            let targetStr = ((object["target"] as? String) ?? (object["range"] as? String) ?? (object["cell"] as? String))?.trimmingCharacters(in: .whitespacesAndNewlines)
            action = .officeQuery(
                app: (appStr?.isEmpty == false) ? String(appStr!.prefix(32)) : nil,
                topic: topic.isEmpty ? "summary" : String(topic.prefix(48)),
                target: (targetStr?.isEmpty == false) ? String(targetStr!.prefix(80)) : nil
            )
        case "ask_user":
            let rawQuestion = (object["question"] as? String)
                ?? (object["text"] as? String)
                ?? (object["message"] as? String)
                ?? (object["prompt"] as? String)
                ?? (object["query"] as? String)
                ?? (object["content"] as? String)
                ?? (object["answer"] as? String)
            guard let q = rawQuestion?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !q.isEmpty else { return nil }
            action = .askUser(question: String(q.prefix(400)))
        case "done":
            let rawSummary = (object["summary"] as? String)
                ?? (object["text"] as? String)
                ?? (object["message"] as? String)
                ?? boundedThought
            let summary = rawSummary.trimmingCharacters(in: .whitespacesAndNewlines)
            action = .done(summary: summary.isEmpty ? "Finished the task." : String(summary.prefix(600)))
        default:
            return nil
        }
        let resolvedThought = boundedThought.isEmpty
            ? (fallbackThought.isEmpty ? action.title : String(fallbackThought.prefix(200)))
            : boundedThought
        return AgentStep(thought: resolvedThought, action: action)
    }

    private static func normalizeKeyName(_ raw: String) -> String {
        switch raw {
        case "del", "bksp", "back", "back_space", "clear": return "backspace"
        case "forward_delete", "fwd_delete", "fn+delete": return "delete"
        default: return raw
        }
    }

    private static func normalizeModifierName(_ mod: String) -> String {
        switch mod {
        case "cmd", "command", "meta", "super": return "command"
        case "ctrl", "control": return "control"
        case "alt", "opt", "option": return "option"
        case "shift": return "shift"
        default: return ""
        }
    }

    static func validateURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= 1024,
              trimmed.rangeOfCharacter(from: .controlCharacters) == nil,
              !trimmed.contains(where: \.isNewline) else { return nil }
        // Support UTF-8 / Arabic query parameters and spaces inside query values
        // without rejecting valid model-proposed search URLs.
        let candidate: String
        if let direct = URL(string: trimmed), direct.scheme != nil, direct.host != nil {
            candidate = trimmed
        } else {
            var allowed = CharacterSet.urlQueryAllowed
            allowed.insert(charactersIn: ":/?#[]@!$&'()*+,;=-._~%")
            guard let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
            candidate = encoded
        }
        guard let url = URL(string: candidate), let scheme = url.scheme?.lowercased(),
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
            if scalar == "\n" || scalar == "\t" { return true }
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

    private static func extractJSONArray(_ raw: String) -> String? {
        guard let start = raw.firstIndex(of: "[") else { return nil }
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
                else if ch == "[" { depth += 1 }
                else if ch == "]" {
                    depth -= 1
                    if depth == 0 { return String(raw[start...index]) }
                }
            }
            index = raw.index(after: index)
        }
        return nil
    }
}

/// “Close the current tab”, including how speech recognition mishears it (“close the current tape”,
/// “close the current to open the tab in Chrome right now”).
struct CloseTabIntent: Equatable {
    /// The browser named in the request, if any.
    let browser: String?
    /// True when the word heard was “tape” or “tap”, which means a tab only while a browser is in front.
    let misheard: Bool

    static func parse(_ raw: String) -> CloseTabIntent? {
        var text = AgentFastPath.deduplicateRepeatedSentence(raw).lowercased()
            .trimmingCharacters(in: CharacterSet(charactersIn: " \t\n\r.,!?"))
        let leadIn = #"^(?:(?:hey\s+anees|anees|okay|ok|now|so|just|well|please|can\s+you|could\s+you)[,\s]+)+"#
        if let r = text.range(of: leadIn, options: .regularExpression) { text.removeSubrange(r) }
        var browser: String?
        for name in AgentStep.browserBundleIDs.keys.sorted(by: { $0.count > $1.count }) {
            let named = #"\s+(?:in|on|from)\s+(?:the\s+)?\#(NSRegularExpression.escapedPattern(for: name))\b"#
            if let r = text.range(of: named, options: .regularExpression) {
                browser = name
                text.removeSubrange(r)
                break
            }
        }
        let tail = #"(?:\s+(?:right\s+now|now|please|for\s+me))*$"#
        let words = #"(?:(?:the|this|that|my|current|currently|active|open|opened|to)\s+)"#
        if text.range(of: "^close\\s+\(words)*(?:browser\\s+)?tab" + tail, options: .regularExpression) != nil {
            return CloseTabIntent(browser: browser, misheard: false)
        }
        if text.range(of: "^close\\s+\(words)+(?:tape|tap)" + tail, options: .regularExpression) != nil {
            return CloseTabIntent(browser: browser, misheard: true)
        }
        return nil
    }

    /// Command+W goes to the front app, so it must be the named browser, or any browser for “tape”.
    func applies(activeBrowser: String?) -> Bool {
        if let browser { return activeBrowser != nil && activeBrowser == AgentFastPath.activeBrowserName(frontApp: browser) }
        return !misheard || activeBrowser != nil
    }
}

/// “Move the mouse a little to the right”, measured from where the pointer is now. It may follow
/// an explanation (“This is not the first video. So move the mouse a little bit to the right.”).
struct RelativeMoveIntent: Equatable {
    let dx: Int
    let dy: Int

    static func parse(_ raw: String) -> RelativeMoveIntent? {
        let text = AgentFastPath.deduplicateRepeatedSentence(raw).lowercased()
            .trimmingCharacters(in: CharacterSet(charactersIn: " \t\n\r.,!?"))
        guard text.count <= 300 else { return nil }
        let amount = #"((?:\s+(?:just|a|an|little|tiny|small|bit|slightly|more|further|lot|far))*)"#
        let pattern = #"(?:^|[.,!?]\s*|\b(?:so|please|now|just|okay|ok|you)\s+)move\s+(?:the\s+|your\s+)?(?:mouse|cursor|pointer)"#
            + amount + #"(?:\s+to(?:\s+the)?)?\s+(right|left|up|down)(?:\s+side)?"# + amount + #"(?:\s+(?:please|now))*$"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let before = Range(match.range(at: 1), in: text),
              let side = Range(match.range(at: 2), in: text),
              let after = Range(match.range(at: 3), in: text) else { return nil }
        let size = "\(text[before]) \(text[after])"
        let step: Int
        if size.range(of: #"\b(?:little|tiny|small|bit|slightly)\b"#, options: .regularExpression) != nil { step = 60 }
        else if size.range(of: #"\b(?:lot|far)\b"#, options: .regularExpression) != nil { step = 250 }
        else { step = 120 }
        switch text[side] {
        case "right": return RelativeMoveIntent(dx: step, dy: 0)
        case "left": return RelativeMoveIntent(dx: -step, dy: 0)
        case "up": return RelativeMoveIntent(dx: 0, dy: -step)
        default: return RelativeMoveIntent(dx: 0, dy: step)
        }
    }

    func resolve(from pointer: (x: Int, y: Int)) -> AgentStep {
        let side = dx > 0 ? "right" : dx < 0 ? "left" : dy < 0 ? "up" : "down"
        return AgentStep(thought: "Moving the pointer \(side)",
                         action: .move(x: max(5, min(995, pointer.x + dx)), y: max(5, min(995, pointer.y + dy))))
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

    private static let arabicBrowserAliases: [(names: [String], browser: String)] = [
        (["جوجل كروم", "غوغل كروم", "قوقل كروم", "كروم", "chrome", "google chrome"], "chrome"),
        (["سفاري", "سافاري", "safari"], "safari"),
        (["فايرفوكس", "فاير فوكس", "firefox"], "firefox"),
        (["ايدج", "إيدج", "ادج", "edge"], "edge"),
        (["بريف", "brave"], "brave"),
        (["ارك", "آرك", "arc"], "arc")
    ]

    private static let arabicSearchSites: [(names: [String], template: String, display: String)] = [
        (["يوتيوب", "اليوتيوب", "يو تيوب", "youtube"], "https://www.youtube.com/results?search_query=%@", "YouTube"),
        (["جوجل", "غوغل", "قوقل", "google"], "https://www.google.com/search?q=%@", "Google"),
        (["ويكيبيديا", "ويكيبديا", "wikipedia"], "https://ar.wikipedia.org/w/index.php?search=%@", "Wikipedia"),
        (["امازون", "أمازون", "amazon"], "https://www.amazon.com/s?k=%@", "Amazon"),
        (["جيت هاب", "جيتهاب", "github"], "https://github.com/search?q=%@", "GitHub"),
        (["خرائط جوجل", "جوجل مابس", "maps"], "https://www.google.com/maps/search/%@", "Google Maps")
    ]

    private static let arabicDirectApps: [String: String] = [
        "اكسل": "Microsoft Excel",
        "مايكروسوفت اكسل": "Microsoft Excel",
        "الاكسيل": "Microsoft Excel",
        "اكسيل": "Microsoft Excel",
        "وورد": "Microsoft Word",
        "مايكروسوفت وورد": "Microsoft Word",
        "باوربوينت": "Microsoft PowerPoint",
        "اوتلوك": "Microsoft Outlook",
        "اوت لوك": "Microsoft Outlook",
        "الملاحظات": "Notes",
        "نوتس": "Notes",
        "الحاسبه": "Calculator",
        "الكالكوليتر": "Calculator",
        "فايندر": "Finder",
        "المعاينه": "Preview",
        "التقويم": "Calendar",
        "درو اي او": "draw.io"
    ]

    private static let arabicDirectSites: [String: (url: String, display: String)] = [
        "يوتيوب": ("https://www.youtube.com", "YouTube"),
        "اليوتيوب": ("https://www.youtube.com", "YouTube"),
        "جوجل": ("https://www.google.com", "Google"),
        "غوغل": ("https://www.google.com", "Google"),
        "قوقل": ("https://www.google.com", "Google"),
        "جيميل": ("https://mail.google.com", "Gmail"),
        "ويكيبيديا": ("https://ar.wikipedia.org", "Wikipedia"),
        "فيسبوك": ("https://www.facebook.com", "Facebook"),
        "فيس بوك": ("https://www.facebook.com", "Facebook"),
        "انستجرام": ("https://www.instagram.com", "Instagram"),
        "انستقرام": ("https://www.instagram.com", "Instagram"),
        "لينكد ان": ("https://www.linkedin.com", "LinkedIn"),
        "شات جي بي تي": ("https://chatgpt.com", "ChatGPT")
    ]

    /// Normalizes common Arabic/Egyptian spelling variants (alef/ya/taa-marbuta/diacritics)
    /// for pattern matching while preserving the original query string for search URLs.
    private static func normalizeArabicForMatch(_ s: String) -> String {
        let stripped = s.unicodeScalars.filter { scalar in
            // Strip Arabic harakat/tashkeel & tatweel
            !(0x064B...0x065F).contains(scalar.value) && scalar.value != 0x0640 && scalar.value != 0x0670
        }
        return String(String.UnicodeScalarView(stripped))
            .replacingOccurrences(of: "أ", with: "ا")
            .replacingOccurrences(of: "إ", with: "ا")
            .replacingOccurrences(of: "آ", with: "ا")
            .replacingOccurrences(of: "ى", with: "ي")
            .replacingOccurrences(of: "ة", with: "ه")
    }

    private static func parseArabicFastPath(_ raw: String, preferredBrowser: String) -> AgentStep? {
        guard raw.unicodeScalars.contains(where: { (0x0600...0x06FF).contains($0.value) }) else { return nil }
        var text = raw.trimmingCharacters(in: CharacterSet(charactersIn: " \t\n\r.,!?؟،؛\"'“”"))
        // Strip conversational Arabic & Egyptian lead-ins
        let leadPattern = #"^(?:(?:يا\s+)?(?:أنيس|انيس|أنس|انس)[،,\s]+)*(?:(?:لو\s+سمحت|من\s+فضلك|بعد\s+إذنك|بعد\s+اذنك|ممكن|عايزك|عاوزك|محتاجك|أريدك|اريدك|تقدر|ينفع)\s+)*"#
        if let range = text.range(of: leadPattern, options: .regularExpression), !range.isEmpty {
            text = String(text[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !text.isEmpty else { return nil }
        let norm = normalizeArabicForMatch(text)

        if ["امسح التحديد", "امسح الاوفرلاي", "اخفي الاوفرلاي", "شيل التحديد"].contains(norm) {
            return AgentStep(thought: "Clearing screen overlay", action: .clearOverlay)
        }
        if ["ارجع", "ارجع لورا", "رجعني", "ارجع تاني", "رجعني تاني"].contains(norm) {
            return AgentStep(thought: "Navigating back", action: .hotkey(modifiers: ["command"], key: "["))
        }
        if norm == "صغر النافذه" || norm == "صغر الشباك" || norm == "صغرها" {
            return AgentStep(thought: "Minimizing active window", action: .windowAction(operation: "minimize", app: nil))
        }
        if norm == "كبر النافذه" || norm == "كبر الشباك" || norm == "كبرها" {
            return AgentStep(thought: "Maximizing active window", action: .windowAction(operation: "maximize", app: nil))
        }
        if norm == "اقفل النافذه" || norm == "اغلق النافذه" || norm == "اقفل الشباك" || norm == "اقفلها" || norm == "اغلقها" {
            return AgentStep(thought: "Closing active window", action: .windowAction(operation: "close_window", app: nil))
        }
        if let tileStep = TileWindowsIntent.parse(text) { return tileStep }
        if let sysSettingsStep = SystemSettingsIntent.parse(text) { return sysSettingsStep }
        if let sysControlStep = SystemControlIntent.parse(text) { return sysControlStep }
        let arabicClosePat = #"^(?:اقفل|اغلق|قفل)\s+(?:تطبيق\s+|برنامج\s+|نافذه\s+)?(.+)$"#
        if let regex = try? NSRegularExpression(pattern: arabicClosePat),
           let match = regex.firstMatch(in: norm, range: NSRange(norm.startIndex..., in: norm)),
           let targetRange = Range(match.range(at: 1), in: norm) {
            let target = String(norm[targetRange]).trimmingCharacters(in: .whitespacesAndNewlines)
            for (k, appName) in arabicDirectApps where normalizeArabicForMatch(k) == target {
                return AgentStep(thought: "Closing \(appName)", action: .windowAction(operation: "close_window", app: appName))
            }
            for entry in arabicBrowserAliases where entry.names.contains(where: { normalizeArabicForMatch($0) == target }) {
                return AgentStep(thought: "Closing \(entry.browser.capitalized)", action: .windowAction(operation: "close_window", app: entry.browser))
            }
        }
        let arabicFolders: [(String, String)] = [
            ("سطح المكتب", "Desktop"), ("الديسكتوب", "Desktop"),
            ("التنزيلات", "Downloads"), ("الداونلودز", "Downloads"), ("الداونلود", "Downloads"),
            ("المستندات", "Documents"), ("الملفات", "Documents"),
            ("التطبيقات", "Applications"), ("الصور", "Pictures")
        ]
        for (arName, canonical) in arabicFolders {
            if norm.range(of: #"^(?:افتح|روح علي|روح ل|ادخل علي)\s+(?:فايندر\s+(?:و|ثم)\s*(?:روح علي|روح ل|ادخل علي|افتح)\s+)?(?:مجلد\s+|فولدر\s+)?"# + NSRegularExpression.escapedPattern(for: arName) + #"$"#, options: .regularExpression) != nil {
                return AgentStep(thought: "Opening \(canonical) folder in Finder", action: .openFolder(name: canonical))
            }
        }

        // Detect optional browser mention (e.g. "افتح كروم وابحث عن ...", "في كروم", "على سفاري")
        var browser = AgentStep.browserBundleIDs[preferredBrowser.lowercased()] != nil ? preferredBrowser.lowercased() : "chrome"
        var working = text
        var workingNorm = norm
        for entry in arabicBrowserAliases {
            for alias in entry.names {
                let normAlias = normalizeArabicForMatch(alias)
                // Match leading "افتح كروم و..." / "افتح جوجل كروم و..."
                let conj = #"(?:\s*(?:و(?:\s+|(?=ابحث|تبحث|دور|تدور|فتش|افتح|تفتح|شغل|تشغل|روح|تروح|ادخل|سيرش|اعمل|هات))|ثم\s+|[,،]\s*))?"#
                let openPrefix = #"^(?:افتح|تفتح|افتحلي|تفتحلي|افتح لي|تفتح لي|شغل|تشغل|روح علي|روح ل|ادخل علي)\s+(?:متصفح\s+)?"# + NSRegularExpression.escapedPattern(for: normAlias) + conj + #"\s*"#
                if let r = workingNorm.range(of: openPrefix, options: .regularExpression) {
                    browser = entry.browser
                    let prefixCount = workingNorm.distance(from: workingNorm.startIndex, to: r.upperBound)
                    // Slice original string safely by splitting on the same word boundary
                    if prefixCount < workingNorm.count {
                        let remainderNorm = String(workingNorm[r.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                        // Also drop equivalent leading tokens from `working`
                        let origConj = #"(?:\s*(?:و(?:\s+|(?=ابحث|أبحث|إبحث|تبحث|دور|تدور|فتش|افتح|أفتح|تفتح|شغل|تشغل|روح|تروح|ادخل|أدخل|سيرش|اعمل|أعمل|هات))|ثم\s+|[,،]\s*))?"#
                        let origPattern = #"^(?:افتح|أفتح|تفتح|افتحلي|تفتحلي|افتح\s+لي|تفتح\s+لي|شغل|تشغل|روح\s+عل[ىي]|روح\s+ل|ادخل\s+عل[ىي])\s+(?:متصفح\s+)?\S+(?:\s+\S+)?"# + origConj + #"\s*"#
                        if alias.contains(" "), let orng = working.range(of: origPattern, options: .regularExpression) {
                            working = String(working[orng.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                        } else {
                            let singlePattern = #"^(?:افتح|أفتح|تفتح|افتحلي|تفتحلي|افتح\s+لي|تفتح\s+لي|شغل|تشغل|روح\s+عل[ىي]|روح\s+ل|ادخل\s+عل[ىي])\s+(?:متصفح\s+)?\S+"# + origConj + #"\s*"#
                            if let orng = working.range(of: singlePattern, options: .regularExpression) {
                                working = String(working[orng.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                            } else {
                                working = remainderNorm
                            }
                        }
                        workingNorm = normalizeArabicForMatch(working)
                    } else {
                        // Pure "افتح كروم" with nothing after
                        return AgentStep(thought: "Opening \(entry.browser.capitalized)", action: .openApp(name: entry.browser))
                    }
                    break
                }
                // Match trailing "في كروم" / "على كروم"
                let trailPattern = #"\s+(?:في|علي|ب|باستخدام)\s+"# + NSRegularExpression.escapedPattern(for: normAlias) + #"$"#
                if let r = workingNorm.range(of: trailPattern, options: .regularExpression) {
                    browser = entry.browser
                    let keepWords = workingNorm[..<r.lowerBound].split(separator: " ").count
                    let origWords = working.split(separator: " ")
                    if keepWords > 0 && keepWords <= origWords.count {
                        working = origWords.prefix(keepWords).joined(separator: " ")
                        workingNorm = normalizeArabicForMatch(working)
                    }
                    break
                }
            }
        }

        // Helper to extract query from the original Arabic text after matching a search verb prefix
        func extractOriginalQuery(afterNormRange range: Range<String.Index>, in original: String, normStr: String) -> String {
            let prefixWords = normStr[..<range.upperBound].split(whereSeparator: \.isWhitespace).count
            let origWords = original.split(whereSeparator: \.isWhitespace)
            let rawQuery: String
            if prefixWords > 0 && prefixWords < origWords.count {
                rawQuery = origWords.dropFirst(prefixWords).joined(separator: " ")
            } else {
                rawQuery = String(normStr[range.upperBound...])
            }
            return rawQuery.trimmingCharacters(in: CharacterSet(charactersIn: " \t\n\r.,!?؟،؛\"'“”"))
        }

        // 1. Arabic site-specific search: "افتح يوتيوب وابحث عن ..." / "ابحث في يوتيوب عن ..." / "دور على ... في يوتيوب"
        for site in arabicSearchSites {
            for alias in site.names {
                let normAlias = normalizeArabicForMatch(alias)
                let esc = NSRegularExpression.escapedPattern(for: normAlias)
                let prefixPatterns = [
                    #"^(?:افتح|تفتح|افتحلي|تفتحلي|افتح لي|تفتح لي|شغل|تشغل|روح علي|ادخل علي)\s+(?:موقع\s+)?"# + esc + #"\s*(?:و|ثم)?\s*(?:ابحث|تبحث|ابحثلي|ابحث لي|دور|تدور|دورلي|دور لي|فتش|هات|هاتلي|شغل|شغلي|اعرض)(?:\s+(?:عن|علي|في))?\s+"#,
                    #"^(?:ابحث|تبحث|ابحثلي|ابحث لي|دور|تدور|دورلي|دور لي|فتش)\s+(?:في|علي)\s+"# + esc + #"(?:\s+(?:عن|علي))?\s+"#
                ]
                for pat in prefixPatterns {
                    if let r = workingNorm.range(of: pat, options: .regularExpression) {
                        let query = extractOriginalQuery(afterNormRange: r, in: working, normStr: workingNorm)
                        if !query.isEmpty, let url = searchURL(template: site.template, query: query) {
                            return AgentStep(thought: "Searching \(site.display) for “\(query)”",
                                             action: .openURL(url: url, browser: browser))
                        }
                    }
                }
                let suffixPattern = #"\s+(?:في|علي)\s+"# + esc + #"$"#
                if let sr = workingNorm.range(of: suffixPattern, options: .regularExpression) {
                    let headNorm = String(workingNorm[..<sr.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                    let headWords = headNorm.split(whereSeparator: \.isWhitespace).count
                    let origWords = working.split(whereSeparator: \.isWhitespace)
                    let headOrig = headWords <= origWords.count ? origWords.prefix(headWords).joined(separator: " ") : headNorm
                    let verbPat = #"^(?:ابحث|ابحثلي|ابحث لي|دور|دورلي|دور لي|فتش|هات|هاتلي|شغل|شغلي)\s*(?:عن|علي)?\s+"#
                    if let vr = headNorm.range(of: verbPat, options: .regularExpression) {
                        let query = extractOriginalQuery(afterNormRange: vr, in: headOrig, normStr: headNorm)
                        if !query.isEmpty, let url = searchURL(template: site.template, query: query) {
                            return AgentStep(thought: "Searching \(site.display) for “\(query)”",
                                             action: .openURL(url: url, browser: browser))
                        }
                    }
                }
            }
        }

        // 2. Generic Arabic/Egyptian search: "ابحث عن ..." / "وابحث عن ..." / "دور على ..." / "دورلي على ..." / "فتش عن ..."
        let genericArabicSearch = #"^(?:و\s*)?(?:ابحث|تبحث|ابحثلي|ابحث لي|دور|تدور|دورلي|دور لي|فتش|سيرش|اعمل سيرش|اعمل بحث)(?:\s+(?:عن|علي|في))?\s+"#
        if let r = workingNorm.range(of: genericArabicSearch, options: .regularExpression) {
            let query = extractOriginalQuery(afterNormRange: r, in: working, normStr: workingNorm)
            if !query.isEmpty, let url = searchURL(template: "https://www.google.com/search?q=%@", query: query) {
                return AgentStep(thought: "Searching Google for “\(query)”",
                                 action: .openURL(url: url, browser: browser))
            }
        }

        // 3. Direct Arabic open app or site: "افتح اكسل", "افتح يوتيوب", "افتح جوجل", "افتح ItsPaint"
        let openOnlyPat = #"^(?:افتح|تفتح|افتحلي|تفتحلي|افتح لي|تفتح لي|شغل|تشغل|روح علي|ادخل علي)\s+(?:موقع\s+|تطبيق\s+|برنامج\s+)?(.+)$"#
        if let regex = try? NSRegularExpression(pattern: openOnlyPat),
           let match = regex.firstMatch(in: workingNorm, range: NSRange(workingNorm.startIndex..., in: workingNorm)),
           let targetRange = Range(match.range(at: 1), in: workingNorm) {
            let target = String(workingNorm[targetRange]).trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: #"\s+(?:مره\s+)?(?:تاني|تانيه)$"#, with: "", options: .regularExpression)
            for (k, appName) in arabicDirectApps where normalizeArabicForMatch(k) == target {
                return AgentStep(thought: "Opening \(appName)", action: .openApp(name: appName))
            }
            for (k, site) in arabicDirectSites where normalizeArabicForMatch(k) == target {
                if let url = URL(string: site.url) {
                    return AgentStep(thought: "Opening \(site.display)", action: .openURL(url: url, browser: browser))
                }
            }
            for entry in arabicBrowserAliases where entry.names.contains(where: { normalizeArabicForMatch($0) == target }) {
                return AgentStep(thought: "Opening \(entry.browser.capitalized)", action: .openApp(name: entry.browser))
            }
            // Mixed Arabic verb + Latin installed app name (e.g. "افتح its paint", "افتح Zoom").
            if target.range(of: #"[A-Za-z]"#, options: .regularExpression) != nil,
               !target.contains(" و"), !target.contains(" ثم "),
               let resolved = AgentExecutor.resolveInstalledAppName(named: target, allowFuzzy: false) {
                return AgentStep(thought: "Opening \(resolved)", action: .openApp(name: resolved))
            }
        }

        return nil
    }

    /// Collapses a 2-copy Whisper sentence glitch (e.g. "Open Excel. Open Excel.")
    /// when the duplicated phrase is not a repeatable motion command like scroll/undo.
    static func deduplicateRepeatedSentence(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 6 else { return trimmed }
        let parts = trimmed
            .components(separatedBy: CharacterSet(charactersIn: ".!?؟\n"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard parts.count >= 2 else { return trimmed }
        func norm(_ s: String) -> String {
            s.lowercased()
                .trimmingCharacters(in: CharacterSet(charactersIn: " \t\n\r.,!?;:؟،؛\"'“”"))
                .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        }
        let first = norm(parts[0])
        guard !first.isEmpty, first.split(whereSeparator: \.isWhitespace).count <= 8 else { return trimmed }
        let repeatable: Set<String> = [
            "scroll down", "scroll up", "page down", "page up", "go back", "back",
            "forward", "go forward", "undo", "redo", "zoom in", "zoom out"
        ]
        guard !repeatable.contains(first) else { return trimmed }
        if parts.allSatisfy({ norm($0) == first }) {
            return parts[0]
        }
        return trimmed
    }

    /// Detects if the frontmost (or visible non-Anees) application is a supported web browser.
    static func activeBrowserName(frontApp: String?, visibleApp: String? = nil) -> String? {
        for raw in [frontApp, visibleApp] {
            guard let name = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                  !name.isEmpty, !name.contains("anees") else { continue }
            if let exact = AgentStep.browserBundleIDs.keys.first(where: { $0 == name }) {
                return exact == "google chrome" ? "chrome" : (exact == "microsoft edge" ? "edge" : exact)
            }
            if name.contains("safari") { return "safari" }
            if name.contains("chrome") { return "chrome" }
            if name.contains("firefox") { return "firefox" }
            if name.contains("edge") { return "edge" }
            if name.contains("brave") { return "brave" }
            if name.contains("arc") { return "arc" }
            if name.contains("vivaldi") { return "vivaldi" }
        }
        return nil
    }

    /// Detects if the active browser is currently displaying a searchable site (e.g. YouTube)
    /// so a generic "Search for X" searches inside that site instead of hijacking to Google.
    static func activeSearchSite(windowTitle: String?, frontApp: String?, visibleApp: String? = nil,
                                 recentContext: [String] = []) -> String? {
        guard activeBrowserName(frontApp: frontApp, visibleApp: visibleApp) != nil else { return nil }
        let siteSignals: [(site: String, tokens: [String])] = [
            ("youtube", ["youtube", "youtube.com"]),
            ("github", ["github", "github.com"]),
            ("wikipedia", ["wikipedia", "wikipedia.org"]),
            ("amazon", ["amazon", "amazon.com"]),
            ("reddit", ["reddit", "reddit.com"]),
            ("stack overflow", ["stack overflow", "stackoverflow.com"])
        ]
        if let title = windowTitle?.lowercased(), !title.isEmpty {
            for entry in siteSignals where entry.tokens.contains(where: { title.contains($0) }) {
                return entry.site
            }
        }
        if let last = recentContext.last?.lowercased() {
            for entry in siteSignals where entry.tokens.contains(where: { last.contains($0) }) {
                return entry.site
            }
        }
        return nil
    }

    /// True for “scroll to the top”, false for the bottom, nil for anything else.
    static func pageEdge(_ lower: String) -> Bool? {
        let way = #"(?:all\s+the\s+way\s+)?"#
        let until = #"(?:to|until|till|til)\s+(?:(?:you\s+)?(?:reach|get\s+to)\s+)?(?:the\s+)?(?:very\s+)?"#
        let page = #"(?:\s+of\s+(?:the\s+|this\s+)?page)"#
        let tail = #"(?:\s+(?:again|please|now))*$"#
        for (direction, edge, toTop) in [("up", "(?:top|beginning|start)", true), ("down", "(?:bottom|end)", false)] {
            let word = toTop ? "top" : "(?:bottom|end)"
            let patterns = [
                "^scroll\\s+\(way)(?:back\\s+)?(?:\(direction)\\s+)?\(way)\(until)\(edge)\(page)?\(tail)",
                "^scroll\\s+all\\s+the\\s+way\\s+(?:back\\s+)?\(direction)\(tail)",
                "^go\\s+(?:back\\s+)?(?:\(direction)\\s+)?to\\s+(?:the\\s+)?(?:\(word)\(page)?|\(edge)\(page))\(tail)"
            ]
            if patterns.contains(where: { lower.range(of: $0, options: .regularExpression) != nil }) { return toTop }
        }
        return nil
    }

    static func parse(_ raw: String,
                      preferredBrowser: String = "chrome",
                      activeSearchSite: String? = nil,
                      hasInstalledApp: ((String) -> Bool)? = nil,
                      resolveInstalledApp: ((String) -> String?)? = nil) -> AgentStep? {
        var text = deduplicateRepeatedSentence(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= 300, !text.contains(where: \.isNewline) else { return nil }
        while let last = text.last, [".", "!", "?", "؟", "،"].contains(last) { text.removeLast() }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let arabicStep = parseArabicFastPath(text, preferredBrowser: preferredBrowser) {
            return arabicStep
        }
        // Strip natural conversational lead-ins (including clipped Whisper fragments like "to open excel").
        let leadIn = #"(?i)^(?:(?:hey\s+anees|anees|okay|ok|now|so|just|well)[,\s]+)*(?:(?:please|police)[,\s]+)*(?:(?:i\s+(?:need|want|would\s+like)\s+(?:you\s+)?to|can\s+you|could\s+you|would\s+you|help\s+me(?:\s+to)?|go\s+ahead\s+and|let(?:'s|\s+us)|try\s+to|to)\s+)*(?:(?:please|police|just)\s+)*"#
        if let range = text.range(of: leadIn, options: .regularExpression), !range.isEmpty {
            text = String(text[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !text.isEmpty else { return nil }
        // “Go to the home of YouTube” and “go to the YouTube home page” both open the site.
        for pattern in [#"(?i)^(?:go|navigate|return|take\s+me)\s+(?:back\s+)?to\s+(?:the\s+)?(?:home|main|front)(?:\s*page|\s+screen)?\s+(?:of|on|for|in)\s+(?:the\s+)?(youtube|google|github|gmail|linkedin|reddit)$"#,
                        #"(?i)^(?:go|navigate|return|take\s+me)\s+(?:back\s+)?to\s+(?:the\s+)?(youtube|google|github|gmail|linkedin|reddit)(?:'s)?\s+(?:home|main|front)(?:\s*page|\s+screen)?$"#]
        where text.range(of: pattern, options: .regularExpression) != nil {
            text = text.replacingOccurrences(of: pattern, with: "open $1", options: .regularExpression)
        }
        let lower = text.lowercased()

        // Generic explicitly-dimensioned table (e.g. "Draw a table of 7 columns and 4 rows")
        // creates the exact requested grid immediately instead of waiting on a 50s template generation.
        if let tableStep = parseDimensionedTable(text) {
            return tableStep
        }

        // Never fast-path multi-step diagram or domain spreadsheet template creation — let Qwen design them.
        if AgentPromptBuilder.isDiagramGoal(text) || AgentPromptBuilder.isSpreadsheetGoal(text) { return nil }

        // Detect optional browser preference ("in chrome", "in safari", etc.).
        var browser = AgentStep.browserBundleIDs[preferredBrowser.lowercased()] != nil ? preferredBrowser.lowercased() : "chrome"
        var explicitBrowser = false
        var cleaned = text
        for (name, _) in AgentStep.browserBundleIDs {
            if let range = cleaned.range(of: #"(?i)\s+(?:in|on|with|using)\s+\#(name)\b"#, options: .regularExpression) {
                browser = name
                explicitBrowser = true
                cleaned.removeSubrange(range)
                cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
                break
            }
        }
        let cleanLower = cleaned.lowercased()

        // 0. Overlay clearing & color styling fast-path
        if ["clear overlay", "clear annotations", "clear screen", "hide overlay", "hide card"].contains(lower) {
            return AgentStep(thought: "Clearing screen overlay", action: .clearOverlay)
        }
        if let updatedStyle = OverlayStyleSettings.parseVoiceStyleCommand(text, current: .default) {
            return AgentStep(
                thought: "Updating overlay colors",
                action: .setOverlayStyle(backgroundHex: updatedStyle.cardBackgroundHex,
                                         textHex: updatedStyle.cardTextHex,
                                         accentHex: updatedStyle.accentHex)
            )
        }

        // 0b. Natural scroll, navigation, window-control, system control, tiling, and Finder folder fast-paths
        if let tileStep = TileWindowsIntent.parse(text) {
            return tileStep
        }
        if let sysSettingsStep = SystemSettingsIntent.parse(text) {
            return sysSettingsStep
        }
        if let sysControlStep = SystemControlIntent.parse(text) {
            return sysControlStep
        }
        if let toTop = pageEdge(lower) {
            return AgentStep(thought: "Scrolling to \(toTop ? "top" : "bottom") of page",
                             action: .hotkey(modifiers: ["command"], key: toTop ? "up" : "down"))
        }
        if lower.range(of: #"^scroll\s+down(?:\s+(?:again|more|a\s+bit|a\s+little|further|please|now))*$"#, options: .regularExpression) != nil {
            return AgentStep(thought: "Scrolling down", action: .scroll(x: 500, y: 500, dy: -6))
        }
        if lower.range(of: #"^scroll\s+up(?:\s+(?:again|more|a\s+bit|a\s+little|further|please|now))*$"#, options: .regularExpression) != nil {
            return AgentStep(thought: "Scrolling up", action: .scroll(x: 500, y: 500, dy: 6))
        }
        if lower.range(of: #"^(?:go\s+)?back(?:\s+(?:again|one\s+more\s+time|please|now))*$"#, options: .regularExpression) != nil {
            return AgentStep(thought: "Navigating back", action: .hotkey(modifiers: ["command"], key: "["))
        }
        if lower.range(of: #"^(?:go\s+)?forward(?:\s+(?:again|one\s+more\s+time|please|now))*$"#, options: .regularExpression) != nil {
            return AgentStep(thought: "Navigating forward", action: .hotkey(modifiers: ["command"], key: "]"))
        }
        if lower.range(of: #"^page\s+down(?:\s+(?:again|more|please|now))*$"#, options: .regularExpression) != nil {
            return AgentStep(thought: "Scrolling page down", action: .key(name: "page_down"))
        }
        if lower.range(of: #"^page\s+up(?:\s+(?:again|more|please|now))*$"#, options: .regularExpression) != nil {
            return AgentStep(thought: "Scrolling page up", action: .key(name: "page_up"))
        }
        if lower.range(of: #"^(?:refresh|reload)(?:\s+(?:the\s+)?page)?(?:\s+(?:again|please|now))*$"#, options: .regularExpression) != nil {
            return AgentStep(thought: "Refreshing page", action: .hotkey(modifiers: ["command"], key: "r"))
        }
        switch lower {
        case "new tab", "open new tab": return AgentStep(thought: "Opening new tab", action: .hotkey(modifiers: ["command"], key: "t"))
        default: break
        }
        if CloseTabIntent.parse(raw) != nil {
            return AgentStep(thought: "Closing tab", action: .hotkey(modifiers: ["command"], key: "w"))
        }

        // 0c. Native macOS window management fast-paths (minimize / maximize / hide / close window)
        // Handles direct ("Minimize GitHub Desktop") and corrective ("... so please minimize it") requests.
        let windowOpPatterns: [(String, String)] = [
            ("minimize", #"(?:^|(?:so|please|now|just)\s+)minimize(?:\s+(?:the\s+|this\s+|current\s+|active\s+)?(?:window|it|app|application)|\s+([a-z0-9][a-z0-9 ._-]{0,40}))?(?:\s+window)?$"#),
            ("maximize", #"(?:^|(?:so|please|now|just)\s+)maximize(?:\s+(?:the\s+|this\s+|current\s+|active\s+)?(?:window|it|app|application)|\s+([a-z0-9][a-z0-9 ._-]{0,40}))?(?:\s+window)?$"#),
            ("hide", #"^hide(?:\s+(?:the\s+|this\s+|current\s+|active\s+)?(?:window|it|app|application)|\s+([a-z0-9][a-z0-9 ._-]{0,40}))?$"#),
            ("close_window", #"(?:^|(?:so|please|now|just)\s+)close(?:\s+(?:the\s+|this\s+|current\s+|active\s+)?(?:window|it|app|application)|\s+([a-z0-9][a-z0-9 ._-]{0,40}))(?:\s+window)?$"#)
        ]
        for (op, pat) in windowOpPatterns {
            if let regex = try? NSRegularExpression(pattern: pat, options: .caseInsensitive),
               let match = regex.firstMatch(in: cleaned, range: NSRange(cleaned.startIndex..., in: cleaned)) {
                var targetApp: String?
                if match.numberOfRanges > 1, let r = Range(match.range(at: 1), in: cleaned) {
                    var raw = String(cleaned[r]).trimmingCharacters(in: CharacterSet(charactersIn: " \t\n\r.,!?"))
                    if let lr = raw.range(of: #"(?i)^(?:(?:the|this|that|current|active)\s+)+"#, options: .regularExpression) {
                        raw.removeSubrange(lr)
                    }
                    if let nr = raw.range(of: #"(?i)(?:\s+(?:right\s+now|now|please))+$"#, options: .regularExpression) {
                        raw.removeSubrange(nr)
                    }
                    if let tr = raw.range(of: #"(?i)\s+(?:window|app|application)$"#, options: .regularExpression) {
                        raw.removeSubrange(tr)
                    }
                    let rawLower = raw.lowercased()
                    if rawLower.contains(" and ") || rawLower.contains(" then ") || rawLower.range(of: #"\b(?:tabs?|to|the|open|opened|all|other|every)\b"#, options: .regularExpression) != nil {
                        // A sentence rather than an app name, so leave it to the model.
                        continue
                    }
                    let pronouns: Set<String> = ["it", "this", "that", "window", "app", "application"]
                    if !raw.isEmpty && !pronouns.contains(rawLower) {
                        if AgentStep.blockedAppNames.contains(rawLower) { return nil }
                        targetApp = raw
                    }
                }
                let verb: String
                switch op {
                case "minimize": verb = "Minimizing"
                case "maximize": verb = "Maximizing"
                case "hide": verb = "Hiding"
                case "close_window": verb = "Closing window"
                default: verb = op.capitalized
                }
                let desc = targetApp.map { "\(verb) \($0)" } ?? "\(verb) active window"
                return AgentStep(thought: desc, action: .windowAction(operation: op, app: targetApp))
            }
        }

        // 0d. Direct Finder folder navigation ("Open the desktop", "Open Finder and navigate to desktop folder", "Open Downloads")
        let folderRegex = #"^(?:(?:open|launch|go\s+to|switch\s+to)\s+finder\s+(?:and\s+)?(?:then\s+)?)?(?:open|go\s+to|navigate\s+to|show|reveal)\s+(?:the\s+|my\s+)?(desktop|downloads|documents|applications|pictures|movies|music|home)(?:\s+(?:folder|directory))?$"#
        if let m = matchRegex(folderRegex, in: cleanLower), let rawFolder = m.first,
           let canonical = AgentExecutor.canonicalFolderName(rawFolder) {
            return AgentStep(thought: "Opening \(canonical) folder in Finder", action: .openFolder(name: canonical))
        }

        // 1. "open <site> [again] and search [for] <query> [inside <site>]" / "search [for] <query> on/in/inside <site>"
        for entry in searchTemplates {
            for site in entry.names {
                let escSite = NSRegularExpression.escapedPattern(for: site)
                let patterns = [
                    #"^(?:please\s+)?(?:open|go to|launch)\s+(?:the\s+)?\#(escSite)(?:\.com)?(?:\s+(?:website|site|again|back|now))*\s+(?:and\s+|then\s+)?(?:search|look up|find)(?:\s+for)?\s+(.+)$"#,
                    #"^(?:please\s+)?(?:search|look up|find)\s+(?:(?:on|in|inside)\s+)?\#(escSite)(?:\.com)?(?:\s+for)?\s+(.+)$"#,
                    #"^(?:please\s+)?(?:search|look up|find)(?:\s+for)?\s+(.+?)\s+(?:on|in|inside)\s+(?:the\s+)?\#(escSite)(?:\.com)?(?:\s+(?:again|now))?$"#
                ]
                for pattern in patterns {
                    if let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
                       let match = regex.firstMatch(in: cleaned, range: NSRange(cleaned.startIndex..., in: cleaned)),
                       let qRange = Range(match.range(at: 1), in: cleaned) {
                        var query = String(cleaned[qRange]).trimmingCharacters(in: CharacterSet(charactersIn: " \"'“”"))
                        // Strip redundant trailing "inside/in/on <site>" (e.g. "Open YouTube again and search for X inside YouTube")
                        if let trail = query.range(of: #"(?i)\s+(?:on|in|inside)\s+(?:the\s+)?\#(escSite)(?:\.com)?$"#, options: .regularExpression) {
                            query.removeSubrange(trail)
                            query = query.trimmingCharacters(in: CharacterSet(charactersIn: " \"'“”"))
                        }
                        if !query.isEmpty, let url = searchURL(template: entry.template, query: query) {
                            return AgentStep(thought: "Searching \(entry.display) for “\(query)”",
                                             action: .openURL(url: url, browser: browser))
                        }
                    }
                }
            }
        }

        // 2. Generic "search [for] <query>" (respecting active searchable site like YouTube) or "google <query>"
        let explicitGooglePatterns = [
            #"^(?:please\s+)?google\s+(.+)$"#,
            #"^(?:please\s+)?open\s+chrome\s+(?:and\s+|then\s+)?(?:search|look up)(?:\s+for)?\s+(.+)$"#
        ]
        for pattern in explicitGooglePatterns {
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
        let genericSearchPattern = #"^(?:please\s+)?(?:search|look up)(?:\s+for)?\s+(.+)$"#
        if let regex = try? NSRegularExpression(pattern: genericSearchPattern, options: .caseInsensitive),
           let match = regex.firstMatch(in: cleaned, range: NSRange(cleaned.startIndex..., in: cleaned)),
           let qRange = Range(match.range(at: 1), in: cleaned) {
            let query = String(cleaned[qRange]).trimmingCharacters(in: CharacterSet(charactersIn: " \"'“”"))
            if !query.isEmpty, !query.lowercased().contains(" and ") {
                if let activeSite = activeSearchSite?.lowercased(),
                   let entry = searchTemplates.first(where: { $0.names.contains(activeSite) }),
                   let url = searchURL(template: entry.template, query: query) {
                    return AgentStep(thought: "Searching \(entry.display) for “\(query)”",
                                     action: .openURL(url: url, browser: browser))
                }
                if let url = searchURL(template: "https://www.google.com/search?q=%@", query: query) {
                    return AgentStep(thought: "Searching Google for “\(query)”",
                                     action: .openURL(url: url, browser: browser))
                }
            }
        }

        // 3. Direct single-step "open <site or app>" (only if no follow-up "and"/"then")
        if !cleanLower.contains(" and ") && !cleanLower.contains(" then ") {
            let resolveAppName: (String, Bool) -> String? = { candidate, allowFuzzy in
                if let resolveInstalledApp { return resolveInstalledApp(candidate) }
                if let hasInstalledApp { return hasInstalledApp(candidate) ? candidate : nil }
                return AgentExecutor.resolveInstalledAppName(named: candidate, allowFuzzy: allowFuzzy)
            }
            for verb in ["open ", "go to ", "launch ", "start ", "switch to ", "bring up ", "focus "] where cleanLower.hasPrefix(verb) {
                let rawTarget = String(cleaned.dropFirst(verb.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                let rawLower = rawTarget.lowercased()
                let wantsWeb = explicitBrowser || rawLower.contains("website") || rawLower.contains("online") || rawLower.contains(" web")
                let wantsLocalApp = !wantsWeb && (
                    rawLower.contains("offline") || rawLower.contains("installed") ||
                    rawLower.contains("desktop") || rawLower.contains("local") ||
                    rawLower.hasSuffix(" app") || rawLower.hasSuffix(" application") ||
                    rawLower.contains("application of ") || rawLower.contains("app of ")
                )
                let target = AgentExecutor.normalizeAppName(rawTarget)
                let targetLower = target.lowercased()
                guard !targetLower.isEmpty else { continue }
                if AgentExecutor.isBlockedAppQuery(target, allowFuzzy: wantsLocalApp) { return nil }
                if !wantsLocalApp, let site = directSites[targetLower], let url = URL(string: site.url) {
                    return AgentStep(thought: "Opening \(site.display)",
                                     action: .openURL(url: url, browser: browser))
                }
                let looksLikeAppName = target.count <= 42 && target.split(whereSeparator: \.isWhitespace).count <= 4
                let resolvedInstalled = (!wantsWeb && (wantsLocalApp || looksLikeAppName))
                    ? resolveAppName(target, wantsLocalApp)
                    : nil
                if !wantsWeb && (wantsLocalApp || resolvedInstalled != nil) {
                    if let resolved = resolvedInstalled {
                        return AgentStep(thought: "Opening \(resolved)", action: .openApp(name: resolved))
                    }
                    if AgentStep.browserBundleIDs[targetLower] != nil ||
                       VoiceAction.applications[targetLower] != nil ||
                       AgentStep.appBundleAliases[targetLower] != nil {
                        return AgentStep(thought: "Opening \(target)", action: .openApp(name: target))
                    }
                }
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
                if AgentStep.browserBundleIDs[targetLower] != nil || VoiceAction.applications[targetLower] != nil {
                    return AgentStep(thought: "Opening \(target)", action: .openApp(name: target))
                }
            }
        }

        // 4. Instant direct mouse, drag, scroll, key, hotkey, and typing commands
        if let dragMatch = matchRegex(#"^(?:drag|drag mouse|drag cursor)\s+(?:from\s+)?([0-9]{1,4})(?:,\s*|\s+)([0-9]{1,4})\s+(?:to\s+)([0-9]{1,4})(?:,\s*|\s+)([0-9]{1,4})$"#, in: lower),
           dragMatch.count == 4,
           let fx = Int(dragMatch[0]), let fy = Int(dragMatch[1]),
           let tx = Int(dragMatch[2]), let ty = Int(dragMatch[3]),
           (0...1000).contains(fx), (0...1000).contains(fy),
           (0...1000).contains(tx), (0...1000).contains(ty) {
            return AgentStep(thought: "Dragging (\(fx), \(fy)) → (\(tx), \(ty))",
                             action: .drag(fromX: fx, fromY: fy, toX: tx, toY: ty))
        }
        if let dblMatch = matchRegex(#"^double[- ]?click(?:\s+at)?\s+([0-9]{1,4})(?:,\s*|\s+)([0-9]{1,4})$"#, in: lower),
           dblMatch.count == 2, let x = Int(dblMatch[0]), let y = Int(dblMatch[1]),
           (0...1000).contains(x), (0...1000).contains(y) {
            return AgentStep(thought: "Double-clicking at (\(x), \(y))",
                             action: .click(x: x, y: y, button: .left, clicks: 2))
        }
        if let rightMatch = matchRegex(#"^right[- ]?click(?:\s+at)?\s+([0-9]{1,4})(?:,\s*|\s+)([0-9]{1,4})$"#, in: lower),
           rightMatch.count == 2, let x = Int(rightMatch[0]), let y = Int(rightMatch[1]),
           (0...1000).contains(x), (0...1000).contains(y) {
            return AgentStep(thought: "Right-clicking at (\(x), \(y))",
                             action: .click(x: x, y: y, button: .right, clicks: 1))
        }
        if let typeSubmit = matchRegex(#"(?i)^type\s+(.+?)\s+(?:and\s+)?press\s+(?:enter|return)$"#, in: text),
           let literal = typeSubmit.first, AgentStep.validAgentText(literal) {
            return AgentStep(thought: "Typing “\(literal)” and pressing Return",
                             action: .type(text: literal, submit: true))
        }
        if lower.hasPrefix("type ") {
            let literal = String(text.dropFirst(5))
            if AgentStep.validAgentText(literal) {
                return AgentStep(thought: "Typing “\(literal)”", action: .type(text: literal, submit: false))
            }
        }
        switch lower {
        case "copy", "copy that", "press command c", "press cmd c":
            return AgentStep(thought: "Pressing Command+C", action: .hotkey(modifiers: ["command"], key: "c"))
        case "paste", "paste it", "press command v", "press cmd v":
            return AgentStep(thought: "Pressing Command+V", action: .hotkey(modifiers: ["command"], key: "v"))
        case "select all", "press command a", "press cmd a":
            return AgentStep(thought: "Pressing Command+A", action: .hotkey(modifiers: ["command"], key: "a"))
        case "undo", "press command z", "press cmd z":
            return AgentStep(thought: "Pressing Command+Z", action: .hotkey(modifiers: ["command"], key: "z"))
        case "press enter", "press return", "hit enter", "hit return":
            return AgentStep(thought: "Pressing Return", action: .key(name: "return"))
        case "press space", "press spacebar":
            return AgentStep(thought: "Pressing Space", action: .key(name: "space"))
        case "press backspace", "press delete":
            return AgentStep(thought: "Pressing Backspace", action: .key(name: "backspace"))
        default: break
        }
        if let direct = DesktopInput.parse(lower.hasPrefix("type ") ? text : lower) {
            switch direct {
            case .move(let x, let y):
                return AgentStep(thought: "Moving mouse to (\(x), \(y))", action: .move(x: x, y: y))
            case .click(let x, let y):
                return AgentStep(thought: "Clicking at (\(x), \(y))",
                                 action: .click(x: x, y: y, button: .left, clicks: 1))
            case .scroll(let dy):
                return AgentStep(thought: dy > 0 ? "Scrolling up" : "Scrolling down",
                                 action: .scroll(x: 500, y: 500, dy: dy * 2))
            case .key(let k):
                return AgentStep(thought: "Pressing \(k)", action: .key(name: k))
            case .type(let literal):
                return AgentStep(thought: "Typing “\(literal)”", action: .type(text: literal, submit: false))
            }
        }
        return nil
    }

    /// Phonetic / typo-tolerant installed-app launch fallback run AFTER exact fast-path
    /// and on-screen Accessibility/OCR label checks fail, so speech mishearings like
    /// "Open its bend." or "Open its bent." immediately open `ItsPaint` instead of stalling
    /// in a multi-step vision loop, while still letting literal on-screen UI labels win first.
    static func parseFuzzyAppOpen(
        _ raw: String,
        resolveInstalledApp: (String) -> String? = { AgentExecutor.resolveInstalledAppName(named: $0, allowFuzzy: true) }
    ) -> AgentStep? {
        var text = deduplicateRepeatedSentence(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= 160, !text.contains(where: \.isNewline) else { return nil }
        while let last = text.last, [".", "!", "?", "؟", "،"].contains(last) { text.removeLast() }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }

        // Mixed Arabic verb + misheard Latin app name (e.g. "افتح its bent").
        if text.unicodeScalars.contains(where: { (0x0600...0x06FF).contains($0.value) }) {
            let norm = normalizeArabicForMatch(text)
            let arOpenPat = #"^(?:(?:يا\s+)?(?:انيس|انس)[،,\s]+)*(?:(?:لو\s+سمحت|من\s+فضلك|ممكن|عايزك|عاوزك)\s+)*(?:افتح|تفتح|افتحلي|تفتحلي|افتح لي|تفتح لي|شغل|تشغل)\s+(?:تطبيق\s+|برنامج\s+)?(.+)$"#
            if let regex = try? NSRegularExpression(pattern: arOpenPat),
               let m = regex.firstMatch(in: norm, range: NSRange(norm.startIndex..., in: norm)),
               let r = Range(m.range(at: 1), in: norm) {
                let candidate = String(norm[r]).trimmingCharacters(in: .whitespacesAndNewlines)
                if candidate.range(of: #"[A-Za-z]"#, options: .regularExpression) != nil,
                   !candidate.contains(" و"), !candidate.contains(" ثم "),
                   !AgentExecutor.isBlockedAppQuery(candidate, allowFuzzy: true),
                   let resolved = resolveInstalledApp(candidate) {
                    return AgentStep(thought: "Opening \(resolved)", action: .openApp(name: resolved))
                }
            }
            return nil
        }

        let leadIn = #"(?i)^(?:(?:hey\s+anees|anees|okay|ok|now|so|just|well)[,\s]+)*(?:(?:please|police)[,\s]+)*(?:(?:i\s+(?:need|want|would\s+like)\s+(?:you\s+)?to|can\s+you|could\s+you|would\s+you|help\s+me(?:\s+to)?|go\s+ahead\s+and|let(?:'s|\s+us)|try\s+to|to)\s+)*(?:(?:please|police|just)\s+)*"#
        if let range = text.range(of: leadIn, options: .regularExpression), !range.isEmpty {
            text = String(text[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !text.isEmpty else { return nil }
        if AgentPromptBuilder.isDiagramGoal(text) || AgentPromptBuilder.isSpreadsheetGoal(text) { return nil }
        let lower = text.lowercased()
        if lower.contains(" and ") || lower.contains(" then ") { return nil }
        if lower.contains("website") || lower.contains("online") || lower.contains(" web") { return nil }
        for (browserName, _) in AgentStep.browserBundleIDs {
            if lower.range(of: #"\s+(?:in|on|with|using)\s+\#(browserName)\b"#, options: .regularExpression) != nil {
                return nil
            }
        }
        for verb in ["open ", "launch ", "start ", "switch to ", "bring up ", "focus "] where lower.hasPrefix(verb) {
            let rawTarget = String(text.dropFirst(verb.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            let target = AgentExecutor.normalizeAppName(rawTarget)
            let targetLower = target.lowercased()
            guard !targetLower.isEmpty,
                  target.count <= 42,
                  target.split(whereSeparator: \.isWhitespace).count <= 4,
                  directSites[targetLower] == nil,
                  !AgentExecutor.isBlockedAppQuery(target, allowFuzzy: true) else { return nil }
            if let resolved = resolveInstalledApp(target) {
                return AgentStep(thought: "Opening \(resolved)", action: .openApp(name: resolved))
            }
        }
        return nil
    }

    /// Recovery fast-path when the user says "I can't see it on the screen" / "Bring it to the front"
    /// immediately after an app-launch turn (e.g. `... => Opened ItsPaint.`), re-surfacing the
    /// app's window instead of burning multi-step vision clicks on whatever is behind it.
    static func parseBringBackLastApp(
        _ raw: String,
        recentContext: [String],
        resolveInstalledApp: (String) -> String? = { AgentExecutor.resolveInstalledAppName(named: $0, allowFuzzy: false) }
    ) -> AgentStep? {
        guard let last = recentContext.last else { return nil }
        guard let arrowRange = last.range(of: " => ") else { return nil }
        let outcome = String(last[arrowRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard outcome.hasPrefix("Opened ") else { return nil }
        var appName = String(outcome.dropFirst("Opened ".count)).trimmingCharacters(in: CharacterSet(charactersIn: " .!"))
        guard !appName.isEmpty, !appName.contains("/"), !appName.hasSuffix(" in Finder") else { return nil }
        // Exclude website hosts (e.g. "www.youtube.com") unless they resolve to an actual installed app (e.g. "zoom.us", "draw.io").
        guard let resolved = resolveInstalledApp(appName) else { return nil }
        appName = resolved

        var text = deduplicateRepeatedSentence(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= 140, !text.contains(where: \.isNewline) else { return nil }
        while let lastCh = text.last, [".", "!", "?", "؟", "،"].contains(lastCh) { text.removeLast() }
        let leadIn = #"(?i)^(?:(?:hey\s+anees|anees|okay|ok|now|so|well|but|still)[,\s]+)*(?:(?:please)[,\s]+)*"#
        if let r = text.range(of: leadIn, options: .regularExpression), !r.isEmpty {
            text = String(text[r.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let lower = text.lowercased()
        let recoveryPatterns = [
            #"^(?:i\s+)?(?:can'?t|cannot|don'?t|do\s+not)\s+see\s+(?:it|the\s+app|the\s+window)(?:\s+(?:on\s+(?:the\s+|my\s+)?screen|here|anywhere))?$"#,
            #"^(?:it'?s|it\s+is)\s+not\s+(?:on\s+(?:the\s+|my\s+)?screen|visible|showing|shown|here|in\s+front|open|opened)(?:\s+yet)?$"#,
            #"^(?:it\s+)?(?:didn'?t|did\s+not)\s+(?:open|appear|show\s+up|come\s+up)$"#,
            #"^(?:bring|show|focus|restore|unminimize)\s+(?:it|the\s+app|the\s+window)(?:\s+(?:to\s+(?:the\s+)?front|on\s+(?:the\s+)?screen|up|back))?$"#,
            #"^(?:مش\s+شايفه|مش\s+ظاهر|مفتحش|ما\s+فتحش|هاته\s+قدام|اظهره)$"#
        ]
        guard recoveryPatterns.contains(where: { lower.range(of: $0, options: .regularExpression) != nil }) else {
            return nil
        }
        return AgentStep(thought: "Bringing \(appName) to the screen", action: .openApp(name: appName))
    }

    private static func parseDimensionedTable(_ text: String) -> AgentStep? {
        let lower = text.lowercased()
        guard lower.contains("table"),
              lower.range(of: #"\b(draw|create|make|build|insert|add|generate)\b"#, options: .regularExpression) != nil else {
            return nil
        }
        // Leave domain-specific templates (budget, payroll, tracker, etc.) for Qwen to design headers & formulas.
        let domainKeywords = [
            "budget", "payroll", "invoice", "tracker", "schedule", "inventory", "expense",
            "sales", "report", "calendar", "timeline", "gantt", "checklist", "kpi", "template",
            "employee", "project", "student", "grade", "attendance", "financial", "profit"
        ]
        if domainKeywords.contains(where: { lower.contains($0) }) { return nil }
        guard let dims = AgentPromptBuilder.parseRequestedTableDimensions(text) else { return nil }
        let cols = max(1, min(16, dims.columns))
        let rows = max(1, min(60, dims.rows))
        let headers = (1...cols).map { "Column \($0)" }
        let dataRows = (1...rows).map { r in
            ["Row \(r)"] + Array(repeating: "", count: max(0, cols - 1))
        }
        let title = "Table (\(cols) Columns x \(rows) Rows)"
        return AgentStep(
            thought: "Creating \(cols)-column by \(rows)-row Excel table",
            action: .createSpreadsheet(title: title, sheetName: "Table", headers: headers, rows: dataRows)
        )
    }

    private static func matchRegex(_ pattern: String, in text: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              match.numberOfRanges > 1 else { return nil }
        return (1..<match.numberOfRanges).compactMap { idx in
            guard let range = Range(match.range(at: idx), in: text) else { return nil }
            return String(text[range])
        }
    }

    private static func searchURL(template: String, query: String) -> URL? {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&+=?#/")
        guard let encoded = query.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        return URL(string: String(format: template, encoded))
    }
}

/// Parsed field-level copy/paste request (e.g. "Copy the mail in From text box and paste it in To").
struct CopyPasteIntent: Equatable {
    let sourceField: String?
    let targetField: String?
    let wantsEmail: Bool

    static func parse(_ raw: String) -> CopyPasteIntent? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= 300, !text.contains(where: \.isNewline) else { return nil }
        while let last = text.last, [".", "!", "?", "؟", "،"].contains(last) { text.removeLast() }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)

        // Arabic copy/paste between named fields:
        // "انسخ الايميل من حقل من والصقه في حقل إلى" / "انسخ النص الموجود في حقل From والصقه في To"
        if text.unicodeScalars.contains(where: { (0x0600...0x06FF).contains($0.value) }) {
            return parseArabic(text)
        }

        let leadIn = #"(?i)^(?:(?:hey\s+anees|anees|okay|ok|now|so|just|well)[,\s]+)*(?:(?:please|police)[,\s]+)*(?:(?:i\s+(?:need|want|would\s+like)\s+(?:you\s+)?to|can\s+you|could\s+you|would\s+you|help\s+me(?:\s+to)?|go\s+ahead\s+and|let(?:'s|\s+us)|try\s+to)\s+)*(?:(?:please|police|just)\s+)*"#
        if let range = text.range(of: leadIn, options: .regularExpression), !range.isEmpty {
            text = String(text[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !text.isEmpty else { return nil }
        let lower = text.lowercased()

        // Never hijack plain shortcut commands or cross-app selection transfer.
        if ["copy", "copy that", "copy it", "paste", "paste it", "paste that"].contains(lower) { return nil }
        if lower.hasPrefix("copy selection to ") || lower.hasPrefix("copy selected text to ") || lower.hasPrefix("copy the selection to ") {
            return nil
        }

        // Normalize common Whisper homophones for "text box" ("textbooks", "text book").
        let normalized = lower
            .replacingOccurrences(of: #"\btext\s*books?\b"#, with: "text box", options: .regularExpression)
            .replacingOccurrences(of: #"\btext\s*boxes\b"#, with: "text box", options: .regularExpression)
            .replacingOccurrences(of: #"\btextbox(?:es)?\b"#, with: "text box", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let wantsEmail = normalized.range(of: #"\b(?:e-?mail|mail|email\s+address|mail\s+address)\b"#, options: .regularExpression) != nil

        // 1. Copy + Paste: "copy ... and paste [it] ..."
        let pasteSplit = #"(?:,?\s+and\s+(?:then\s+)?|,?\s+then\s+|\s+)paste(?:\s+(?:it|that|this|them|the\s+(?:text|e-?mail|mail|value|content)))?\s+"#
        if normalized.hasPrefix("copy "),
           let splitRange = normalized.range(of: pasteSplit, options: .regularExpression) {
            let copyPart = String(normalized[..<splitRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            let pastePart = String(normalized[splitRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard let src = extractSourceField(from: copyPart),
                  let dst = extractTargetField(from: pastePart, sourceHint: src) else { return nil }
            return CopyPasteIntent(sourceField: src, targetField: dst, wantsEmail: wantsEmail)
        }

        // 2. Copy from <source> to <target> (without repeating "paste")
        if normalized.hasPrefix("copy "),
           let toMatch = firstRegexGroups(#"^copy\s+(?:the\s+)?(?:(?:e-?mail|mail|text|address|value|content|number|name|title|line|message)\s+)?(?:(?:that\s+)?(?:is\s+)?(?:exist(?:s|ed|ing)?|found|located|written|shown)\s+)?(?:from|in|inside)\s+(?:the\s+)?(.+?)\s+(?:into|to)\s+(?:the\s+)?(.+)$"#, in: normalized),
           toMatch.count == 2 {
            let src = cleanFieldReference(toMatch[0], isTarget: false, sourceHint: nil)
            let dst = cleanFieldReference(toMatch[1], isTarget: true, sourceHint: src)
            if let src, let dst, !dst.isEmpty {
                return CopyPasteIntent(sourceField: src, targetField: dst, wantsEmail: wantsEmail)
            }
        }

        // 3. Copy-only from named field: "copy the mail existed in from [text box]"
        if normalized.hasPrefix("copy "), !normalized.contains("paste") {
            if let src = extractSourceField(from: normalized) {
                return CopyPasteIntent(sourceField: src, targetField: nil, wantsEmail: wantsEmail)
            }
        }

        // 4. Paste-only into named field: "paste [it] into to text box" / "paste in two"
        if normalized.hasPrefix("paste ") {
            let afterPaste = normalized.replacingOccurrences(
                of: #"^paste(?:\s+(?:it|that|this|them|the\s+(?:text|e-?mail|mail|value|content)))?\s+"#,
                with: "", options: .regularExpression
            )
            if let dst = extractTargetField(from: afterPaste, sourceHint: nil) {
                return CopyPasteIntent(sourceField: nil, targetField: dst, wantsEmail: wantsEmail)
            }
        }

        return nil
    }

    private static func parseArabic(_ raw: String) -> CopyPasteIntent? {
        let wantsEmail = raw.contains("ايميل") || raw.contains("إيميل") || raw.contains("بريد") ||
            raw.lowercased().contains("mail")
        let stripFieldNoun: (String) -> String? = { fragment in
            var s = fragment.trimmingCharacters(in: CharacterSet(charactersIn: " \t\n\r.,!?؟،؛\"'“”"))
            let prefixPat = #"^(?:حقل|مربع\s+نص|مربع|خانة|خانه|صندوق|مكان)\s+"#
            if let r = s.range(of: prefixPat, options: .regularExpression) {
                s = String(s[r.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            let lower = s.lowercased()
            if lower == "من" { return "from" }
            if lower == "الى" || lower == "إلى" || lower == "ل" { return "to" }
            if lower == "الموضوع" { return "subject" }
            return s.isEmpty || s.count > 48 ? nil : lower
        }
        let copyPastePat = #"(?:انسخ|انقل)\s+.*?(?:من|في)\s+(.+?)\s+(?:و\s*)?(?:الصق|ألصق|الصقه|ألصقه|حطه|ضعه)\s+(?:في|إلى|الى)\s+(.+)$"#
        if let g = firstRegexGroups(copyPastePat, in: raw), g.count == 2,
           let src = stripFieldNoun(g[0]), let dst = stripFieldNoun(g[1]) {
            return CopyPasteIntent(sourceField: src, targetField: dst, wantsEmail: wantsEmail)
        }
        return nil
    }

    private static func extractSourceField(from copyClause: String) -> String? {
        // Handles "copy the mail exists in from text box", "copy the text from subject field", "copy from first name".
        let pat = #"^copy\s+(?:(?:the|what|all|everything)\s+)?(?:(?:is|are|was|were)\s+)?(?:(?:e-?mail|mail|text|address|value|content|number|name|title|line|words?|message|email\s+address|mail\s+address)\s+)?(?:(?:that|which)\s+)?(?:(?:is|are|was|were)\s+)?(?:(?:exist(?:s|ed|ing)?|found|located|written|shown|present)\s+)?(?:in|from|inside)\s+(?:the\s+)?(.+)$"#
        guard let groups = firstRegexGroups(pat, in: copyClause), let rawField = groups.first else { return nil }
        return cleanFieldReference(rawField, isTarget: false, sourceHint: nil)
    }

    private static func extractTargetField(from pasteClause: String, sourceHint: String?) -> String? {
        let trimmed = pasteClause.trimmingCharacters(in: .whitespacesAndNewlines)
        // Whisper often merges "in To text box" -> "into text box" / "into textbooks".
        if sourceHint == "from",
           trimmed.range(of: #"^into\s+(?:the\s+)?(?:text\s*box|field|box|input|area|bar)$"#, options: .regularExpression) != nil {
            return "to"
        }
        let pat = #"^(?:into|in|to|on|onto|inside)\s+(?:the\s+)?(.+)$"#
        guard let groups = firstRegexGroups(pat, in: trimmed), let rawField = groups.first else { return nil }
        return cleanFieldReference(rawField, isTarget: true, sourceHint: sourceHint)
    }

    private static func cleanFieldReference(_ raw: String, isTarget: Bool, sourceHint: String?) -> String? {
        var s = raw.trimmingCharacters(in: CharacterSet(charactersIn: " \t\n\r.,!?\"'“”:"))
        let suffixPat = #"\s+(?:text\s*box|field|box|input(?:\s+box|\s+field)?|area|bar|dropdown|menu|line)$"#
        if let r = s.range(of: suffixPat, options: .regularExpression) {
            s.removeSubrange(r)
        }
        s = s.trimmingCharacters(in: CharacterSet(charactersIn: " \t\n\r.,!?\"'“”:"))
        if isTarget && (s == "two" || s == "too") {
            s = "to"
        }
        guard !s.isEmpty, s.count <= 48 else { return nil }
        // Reject pure pronouns / generic nouns with no identifiable field name.
        let generic: Set<String> = ["it", "that", "this", "here", "there", "box", "field", "text box", "input", "clipboard"]
        if generic.contains(s) {
            if isTarget && sourceHint == "from" && s == "text box" { return "to" }
            return nil
        }
        return s
    }

    private static func firstRegexGroups(_ pattern: String, in text: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              match.numberOfRanges > 1 else { return nil }
        return (1..<match.numberOfRanges).compactMap { idx in
            guard let range = Range(match.range(at: idx), in: text) else { return nil }
            return String(text[range])
        }
    }
}

/// Resolves a `CopyPasteIntent` against live macOS Accessibility labels to produce
/// an instant, single-step `.copyPaste` action without waiting on vision model inference.
enum DesktopCopyPasteResolver {
    private struct Candidate {
        let x: Int
        let y: Int
        let displayLabel: String
        let textValue: String?
        let score: Int
        let isEditable: Bool
    }

    static func resolve(_ intent: CopyPasteIntent, labels: [DesktopLabel]) -> AgentStep? {
        guard !labels.isEmpty else { return nil }
        let sources: [Candidate] = intent.sourceField.map { findSourceCandidates(named: $0, in: labels, wantsEmail: intent.wantsEmail) } ?? []
        let targets: [Candidate] = intent.targetField.map { findTargetCandidates(named: $0, in: labels) } ?? []

        if intent.sourceField != nil && intent.targetField != nil {
            var bestPair: (src: Candidate, dst: Candidate, total: Int)?
            for src in sources {
                for dst in targets {
                    let dist = hypot(Double(src.x - dst.x), Double(src.y - dst.y))
                    guard dist >= 12 else { continue }
                    var total = src.score + dst.score
                    // Strongly prefer fields aligned in the same form/compose pane.
                    if abs(src.x - dst.x) <= 280 && abs(src.y - dst.y) <= 360 {
                        total += 45
                    }
                    if bestPair == nil || total > bestPair!.total {
                        bestPair = (src, dst, total)
                    }
                }
            }
            guard let pair = bestPair else { return nil }
            let action = AgentAction.copyPaste(
                fromX: pair.src.x, fromY: pair.src.y,
                toX: pair.dst.x, toY: pair.dst.y,
                sourceLabel: pair.src.displayLabel,
                targetLabel: pair.dst.displayLabel,
                sourceText: pair.src.textValue
            )
            return AgentStep(thought: action.title, action: action)
        }

        if intent.sourceField != nil, let src = sources.first {
            let action = AgentAction.copyPaste(
                fromX: src.x, fromY: src.y,
                toX: nil, toY: nil,
                sourceLabel: src.displayLabel,
                targetLabel: nil,
                sourceText: src.textValue
            )
            return AgentStep(thought: action.title, action: action)
        }

        if intent.targetField != nil, let dst = targets.first {
            let action = AgentAction.copyPaste(
                fromX: nil, fromY: nil,
                toX: dst.x, toY: dst.y,
                sourceLabel: nil,
                targetLabel: dst.displayLabel,
                sourceText: nil
            )
            return AgentStep(thought: action.title, action: action)
        }

        return nil
    }

    private static func normalizeLabel(_ s: String) -> String {
        s.trimmingCharacters(in: CharacterSet(charactersIn: " \t\n\r:.")).lowercased()
    }

    private static func labelMatchScore(_ fieldName: String, against labelText: String) -> Int {
        let norm = normalizeLabel(labelText)
        guard !norm.isEmpty else { return 0 }
        if norm == fieldName { return 100 }
        if norm.hasPrefix(fieldName + ":") || norm.hasPrefix(fieldName + " ") { return 80 }
        let words = norm.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        if words.first == fieldName { return 75 }
        if fieldName.count >= 3 && words.contains(fieldName) { return 55 }
        return 0
    }

    private static func extractValue(from label: DesktopLabel, fieldName: String, wantsEmail: Bool) -> String? {
        var raw: String?
        if let val = label.value?.trimmingCharacters(in: .whitespacesAndNewlines),
           !val.isEmpty, normalizeLabel(val) != fieldName {
            raw = val
        } else {
            let text = label.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let lower = text.lowercased()
            if lower.hasPrefix(fieldName + ":") {
                let suffix = String(text.dropFirst(fieldName.count + 1)).trimmingCharacters(in: .whitespacesAndNewlines)
                if !suffix.isEmpty { raw = suffix }
            } else if lower.hasPrefix(fieldName + " ") {
                let suffix = String(text.dropFirst(fieldName.count + 1)).trimmingCharacters(in: .whitespacesAndNewlines)
                if !suffix.isEmpty && !["field", "box", "text box", "button"].contains(suffix.lowercased()) {
                    raw = suffix
                }
            } else if normalizeLabel(text) != fieldName {
                raw = text
            }
        }
        guard let text = raw, !text.isEmpty else { return nil }
        if wantsEmail, let email = extractEmailAddress(from: text) {
            return email
        }
        return text
    }

    private static func extractEmailAddress(from text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: #"[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}"#, options: .caseInsensitive),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range, in: text) else { return nil }
        return String(text[range])
    }

    private static func findSourceCandidates(named fieldName: String, in labels: [DesktopLabel], wantsEmail: Bool) -> [Candidate] {
        var out: [Candidate] = []
        let prettyName = fieldName.capitalized
        for lbl in labels {
            let match = labelMatchScore(fieldName, against: lbl.text)
            guard match > 0 else { continue }
            let role = lbl.role ?? ""
            let directValue = extractValue(from: lbl, fieldName: fieldName, wantsEmail: wantsEmail)
            if lbl.isEditable || role == "field" || role == "search" || role == "menu" || directValue != nil {
                var score = match
                if lbl.isEditable || role == "field" || role == "search" { score += 35 }
                else if role == "menu" { score += 30 }
                if directValue != nil { score += 25 }
                if wantsEmail, let v = directValue, v.contains("@") { score += 25 }
                out.append(Candidate(x: lbl.x, y: lbl.y, displayLabel: prettyName,
                                     textValue: directValue, score: score, isEditable: lbl.isEditable))
            }
            // If this is a row header label ("From"), also inspect controls immediately to its right.
            if role == "text" || role == "button" || role == "heading" {
                let rightNeighbors = labels.filter { other in
                    abs(other.y - lbl.y) <= 24 && other.x > lbl.x && (other.x - lbl.x) <= 720 &&
                    normalizeLabel(other.text) != fieldName
                }
                for neighbor in rightNeighbors {
                    let nRole = neighbor.role ?? ""
                    let val = extractValue(from: neighbor, fieldName: fieldName, wantsEmail: wantsEmail)
                    if !neighbor.isEditable && nRole != "field" && nRole != "search" && nRole != "menu" && val == nil {
                        continue
                    }
                    var score = match + 15
                    if neighbor.isEditable || nRole == "field" || nRole == "search" { score += 30 }
                    else if nRole == "menu" { score += 28 }
                    else if nRole == "button" || nRole == "text" { score += 12 }
                    if val != nil { score += 20 }
                    if wantsEmail, let v = val, v.contains("@") { score += 30 }
                    // Prefer the closest control to the right of the header.
                    score -= min(20, (neighbor.x - lbl.x) / 25)
                    out.append(Candidate(x: neighbor.x, y: neighbor.y, displayLabel: prettyName,
                                         textValue: val, score: score, isEditable: neighbor.isEditable))
                }
            }
        }
        return out.sorted { $0.score > $1.score }
    }

    private static func findTargetCandidates(named fieldName: String, in labels: [DesktopLabel]) -> [Candidate] {
        var out: [Candidate] = []
        let prettyName = fieldName.capitalized
        for lbl in labels {
            let match = labelMatchScore(fieldName, against: lbl.text)
            guard match > 0 else { continue }
            let role = lbl.role ?? ""
            if lbl.isEditable || role == "field" || role == "search" {
                out.append(Candidate(x: lbl.x, y: lbl.y, displayLabel: prettyName,
                                     textValue: nil, score: match + 50, isEditable: true))
                continue
            }
            // If a button/text label ("To") has an editable field directly to its right, target that field
            // rather than clicking the "To" button (which opens Contacts in Outlook/Mail).
            if role == "text" || role == "button" || role == "heading" {
                let rightFields = labels.filter { other in
                    (other.isEditable || other.role == "field" || other.role == "search") &&
                    abs(other.y - lbl.y) <= 24 && other.x > lbl.x && (other.x - lbl.x) <= 720
                }
                for field in rightFields {
                    let proximityPenalty = min(20, (field.x - lbl.x) / 25)
                    out.append(Candidate(x: field.x, y: field.y, displayLabel: prettyName,
                                         textValue: nil, score: match + 42 - proximityPenalty, isEditable: true))
                }
            }
        }
        return out.sorted { $0.score > $1.score }
    }

    /// Resolves a named editable field (e.g. "Subject", "To", "Search") to its best click coordinate.
    static func resolveEditableField(named fieldName: String, in labels: [DesktopLabel]) -> (x: Int, y: Int, displayLabel: String)? {
        guard let best = findTargetCandidates(named: fieldName.lowercased(), in: labels).first else { return nil }
        return (best.x, best.y, best.displayLabel)
    }
}

/// Agent-mode Accessibility/OCR click, open-visible-item, double-click, right-click, and move intent
/// handling natural lead-ins, Whisper homophones (e.g. "Double click and Blank Workbook"), and
/// visible links/video titles (e.g. "Open Apple will never make a Mac like this again.").
struct AgentClickIntent: Equatable {
    let label: String
    let button: AgentMouseButton
    let clicks: Int
    let moveOnly: Bool

    private static let genericOpenTargets: Set<String> = [
        "it", "this", "that", "video", "link", "page", "tab", "window", "file", "folder",
        "document", "email", "mail", "message", "app", "application", "website", "site",
        "result", "item", "post", "article", "new tab", "new window",
        "first", "second", "third", "fourth", "fifth", "1st", "2nd", "3rd", "4th", "5th",
        "next", "last", "top", "previous",
        "first video", "second video", "third video", "fourth video", "fifth video",
        "next video", "last video", "top video", "this video", "that video",
        "first link", "second link", "third link", "first result", "second result", "third result"
    ]

    static func parse(_ raw: String) -> AgentClickIntent? {
        var text = AgentFastPath.deduplicateRepeatedSentence(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= 200, !text.contains(where: \.isNewline) else { return nil }
        while let last = text.last, [".", "!", "?", "؟", "،"].contains(last) { text.removeLast() }
        let leadIn = #"(?i)^(?:(?:hey\s+anees|anees|okay|ok|now|so|just|well|يا\s+أنيس|يا\s+انيس|أنيس|انيس|لو\s+سمحت|من\s+فضلك|ممكن)[,\s]+)*(?:(?:please|police)[,\s]+)*(?:(?:i\s+(?:need|want|would\s+like)\s+(?:you\s+)?to|can\s+you|could\s+you|would\s+you|go\s+ahead\s+and|try\s+to)\s+)*(?:(?:please|police|just)\s+)*"#
        if let r = text.range(of: leadIn, options: .regularExpression), !r.isEmpty {
            text = String(text[r.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !text.isEmpty else { return nil }
        let lower = text.lowercased()

        let prefixes: [(prefix: String, button: AgentMouseButton, clicks: Int, moveOnly: Bool, isOpenVerb: Bool)] = [
            ("double-click on ", .left, 2, false, false),
            ("double click on ", .left, 2, false, false),
            ("double-click and ", .left, 2, false, false),
            ("double click and ", .left, 2, false, false),
            ("double-click ", .left, 2, false, false),
            ("double click ", .left, 2, false, false),
            ("right-click on ", .right, 1, false, false),
            ("right click on ", .right, 1, false, false),
            ("right-click ", .right, 1, false, false),
            ("right click ", .right, 1, false, false),
            ("click on ", .left, 1, false, false),
            ("click ", .left, 1, false, false),
            ("tap on ", .left, 1, false, false),
            ("tap ", .left, 1, false, false),
            ("move the cursor to ", .left, 0, true, false),
            ("move mouse to ", .left, 0, true, false),
            ("move to ", .left, 0, true, false),
            ("point to ", .left, 0, true, false),
            ("open ", .left, 1, false, true),
            ("play ", .left, 1, false, true),
            ("watch ", .left, 1, false, true),
            ("run ", .left, 1, false, true),
            ("select ", .left, 1, false, true),
            ("choose ", .left, 1, false, true),
            ("اضغط على ", .left, 1, false, false),
            ("اضغط علي ", .left, 1, false, false),
            ("دوس على ", .left, 1, false, false),
            ("دوس علي ", .left, 1, false, false),
            ("افتح ", .left, 1, false, true),
            ("أفتح ", .left, 1, false, true),
            ("شغل ", .left, 1, false, true)
        ]

        for entry in prefixes where lower.hasPrefix(entry.prefix) {
            if entry.isOpenVerb && (AgentPromptBuilder.isDiagramGoal(text) || AgentPromptBuilder.isSpreadsheetGoal(text) || ExcelBlankWorkbookPlan.matches(text, frontApp: "Microsoft Excel")) {
                return nil
            }
            var target = String(text.dropFirst(entry.prefix.count)).trimmingCharacters(in: CharacterSet(charactersIn: " \t\"'“”"))
            if target.lowercased().hasPrefix("the ") { target = String(target.dropFirst(4)) }
            if entry.isOpenVerb {
                if genericOpenTargets.contains(target.lowercased()) { return nil }
                let itemLeadPat = #"(?i)^(?:(?:video|link|article|result|post|tab|item|episode|clip|song|track)(?:\s+(?:with\s+(?:the\s+)?(?:title|name)(?:\s+(?:of|as))?|whose\s+(?:title|name)\s+is|titled|called|named|about))?[\s,:]+|(?:فيديو|الفيديو|مقطع|المقطع|رابط|الرابط)(?:\s+(?:بعنوان|اسمه|باسم))?[\s,:]+)"#
                if let r = target.range(of: itemLeadPat, options: .regularExpression) {
                    let remainder = String(target[r.upperBound...]).trimmingCharacters(in: CharacterSet(charactersIn: " \t,:;\"'“”"))
                    if !remainder.isEmpty { target = remainder }
                }
            }
            for suffix in [" button", " icon", " tab", " link", " option", " item", " video"] {
                if target.lowercased().hasSuffix(suffix) {
                    let trimmed = String(target.dropLast(suffix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { target = trimmed }
                    break
                }
            }
            target = target.trimmingCharacters(in: CharacterSet(charactersIn: " \t\"'“”"))
            let targetLower = target.lowercased()
            guard !target.isEmpty, target.count <= 120,
                  !targetLower.hasPrefix("at "),
                  target.rangeOfCharacter(from: .letters) != nil else {
                return nil
            }
            if entry.isOpenVerb && genericOpenTargets.contains(targetLower) {
                return nil
            }
            // Reject ordinal targets (e.g. "first video in short", "second search result") and
            // visual/descriptive relative clauses (e.g. "which have a red scarf", "with a blue shirt")
            // so they don't trigger wasted literal AX/OCR lookups or false single-click matches.
            let ordinalOrVisualPat = #"(?i)^(?:(?:first|second|third|fourth|fifth|1st|2nd|3rd|4th|5th|top|next|last|previous)\s+(?:video|short|shorts|link|result|search\s+result|item|post|article|one)\b|(?:which|that|who)\s+(?:has|have|had|is|are|shows?|wears?|wearing|holding|contains?)\b|(?:with|wearing|showing|featuring)\s+(?:a|an|the)?\s*(?:red|blue|green|yellow|black|white|orange|purple|pink|brown|gray|grey|gold|silver|dark|light|bright|big|small|scarf|shirt|hat|jacket|glasses|dress|coat|logo|icon|thumbnail|background)\b)"#
            if targetLower.range(of: ordinalOrVisualPat, options: .regularExpression) != nil {
                return nil
            }
            // Reject compound multi-step clauses (e.g. "click Search and type hello", "open X then scroll"),
            // while allowing ordinary titles that contain the word "and" (e.g. "Mac and iPad").
            let multiStepPat = #"(?i)\b(?:then|and\s+(?:then|type|write|click|double|right|press|paste|copy|scroll|search|draw|create|make|build|open|close|send|filter|delete|remove|play|watch|run|find|go|navigate|select|choose|download|fill|highlight|circle))\b|[\p{Cc}\p{Cf};]"#
            if target.range(of: multiStepPat, options: .regularExpression) != nil {
                return nil
            }
            if !entry.isOpenVerb {
                let bareVerbPat = #"(?i)\b(?:type|write|press|paste|copy|scroll)\b"#
                if target.range(of: bareVerbPat, options: .regularExpression) != nil {
                    return nil
                }
            }
            return AgentClickIntent(label: target, button: entry.button, clicks: entry.clicks, moveOnly: entry.moveOnly)
        }
        return nil
    }

    func resolve(in labels: [DesktopLabel]) -> AgentStep? {
        guard !labels.isEmpty else { return nil }
        func norm(_ s: String) -> String {
            s.lowercased()
                .replacingOccurrences(of: #"([0-9])([a-z])"#, with: "$1 $2", options: .regularExpression)
                .replacingOccurrences(of: #"[^\p{L}\p{N}\s]+"#, with: " ", options: .regularExpression)
                .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        func tokens(_ s: String) -> [String] {
            norm(s).split(whereSeparator: \.isWhitespace).map(String.init)
        }
        let target = norm(label)
        guard !target.isEmpty else { return nil }

        func roleWeight(_ lbl: DesktopLabel) -> Int {
            switch lbl.role ?? "" {
            case "link", "button", "tab", "menuitem", "checkbox", "radio": return 30
            case "field", "search", "menu", "cell": return 20
            case "heading": return 10
            default: return 5
            }
        }

        // Collapse multiple matching AX elements from the same UI card (e.g., YouTube thumbnail link,
        // heading, and title link within ~120x140 grid units) before deciding uniqueness.
        func pickBest(from candidates: [(label: DesktopLabel, score: Int)]) -> DesktopLabel? {
            guard !candidates.isEmpty else { return nil }
            let sorted = candidates.sorted { a, b in
                if a.score != b.score { return a.score > b.score }
                let wa = roleWeight(a.label), wb = roleWeight(b.label)
                if wa != wb { return wa > wb }
                return a.label.text.count < b.label.text.count
            }
            var clusters: [(label: DesktopLabel, score: Int)] = []
            for item in sorted {
                let sameCard = clusters.contains { existing in
                    abs(existing.label.x - item.label.x) <= 120 && abs(existing.label.y - item.label.y) <= 140
                }
                if !sameCard {
                    clusters.append(item)
                }
            }
            guard let top = clusters.first else { return nil }
            if clusters.count == 1 { return top.label }
            let runnerUp = clusters[1]
            if top.score > runnerUp.score { return top.label }
            if roleWeight(top.label) > roleWeight(runnerUp.label) { return top.label }
            return nil
        }

        // 1. Exact normalized match
        let exact = labels.filter { norm($0.text) == target }.map { ($0, 1000) }
        var chosen = pickBest(from: exact)

        // 2. Prefix / word-boundary substring match (e.g. "Blank Workbook" inside "Blank Workbook template"
        // or YouTube title inside "Apple Will Never Make a Mac Like This Again by Channel 12 minutes 1M views")
        if chosen == nil {
            let fuzzy: [(DesktopLabel, Int)] = labels.compactMap { lbl in
                let candidate = norm(lbl.text)
                guard !candidate.isEmpty else { return nil }
                if candidate.hasPrefix(target + " ") {
                    return (lbl, 900)
                }
                if candidate.contains(" " + target + " ") || candidate.hasSuffix(" " + target) {
                    return (lbl, 820)
                }
                return nil
            }
            chosen = pickBest(from: fuzzy)
        }

        // 3. Multi-word token-overlap match for longer titles/labels (tolerates minor Whisper word slips
        // or truncated AX titles on YouTube/news feeds while refusing short partial matches).
        if chosen == nil {
            let queryWords = tokens(label)
            let stop: Set<String> = ["a", "an", "the", "of", "to", "in", "on", "at", "for", "is", "it"]
            let sigWords = queryWords.filter { $0.count >= 2 && !stop.contains($0) }
            let querySet = Set(queryWords)
            let sigSet = Set(sigWords)
            if queryWords.count >= 3 || (sigWords.count >= 2 && target.count >= 10) {
                let minSigHits = max(2, Int(ceil(Double(sigSet.count) * 0.75)))
                let minAllHits = max(2, Int(ceil(Double(querySet.count) * 0.72)))
                let scored: [(DesktopLabel, Int)] = labels.compactMap { lbl in
                    let candWords = Set(tokens(lbl.text))
                    guard candWords.count >= 2 else { return nil }
                    let sigHits = sigSet.intersection(candWords).count
                    let allHits = querySet.intersection(candWords).count
                    guard sigHits >= minSigHits && allHits >= minAllHits else { return nil }
                    let coverage = Int((Double(allHits) / Double(max(1, querySet.count))) * 500.0)
                    let bonus = norm(lbl.text).hasPrefix(queryWords.prefix(2).joined(separator: " ")) ? 40 : 0
                    return (lbl, 200 + coverage + bonus)
                }
                chosen = pickBest(from: scored)
            }
        }

        guard let hit = chosen else { return nil }
        if moveOnly {
            return AgentStep(thought: "Moving mouse to “\(label)”", action: .move(x: hit.x, y: hit.y))
        }
        let verb = button == .right ? "Right-clicking" : (clicks == 2 ? "Double-clicking" : "Clicking")
        return AgentStep(thought: "\(verb) “\(label)”",
                         action: .click(x: hit.x, y: hit.y, button: button, clicks: clicks))
    }
}

/// Resolves ordinal target requests (e.g. "Click on the first search result",
/// "Open the second video", "Click the third link") directly against Accessibility
/// main-content links/headings without burning multi-step vision inference.
struct OrdinalClickIntent: Equatable {
    let ordinal: Int // 1-based (1...5)
    let noun: String // "search result", "result", "link", "video", "article", "post", "item"
    let button: AgentMouseButton
    let clicks: Int
    let scope: String? // e.g. "shorts" when user asks for "first video in shorts"
    let side: String? // "right" or "left" for "first video on the right"
    /// Where counting starts. “From the right” and “the middle one” count along the first row.
    enum Place { case reading, fromRight, middle }
    let place: Place

    init(ordinal: Int, noun: String, button: AgentMouseButton, clicks: Int, scope: String? = nil, side: String? = nil, place: Place = .reading) {
        self.side = side
        self.place = place
        self.ordinal = ordinal
        self.noun = noun
        self.button = button
        self.clicks = clicks
        self.scope = scope
    }

    private static let ignoredChromeTexts: Set<String> = [
        "skip to main content", "accessibility help", "accessibility feedback", "sign in",
        "google", "all", "images", "videos", "news", "maps", "shopping", "books",
        "flights", "finance", "tools", "more", "search", "search tools", "settings",
        "privacy", "terms", "feedback", "filters and topics", "ai mode", "ai overview",
        "show more", "people also ask", "next", "previous", "home", "shorts",
        "subscriptions", "library", "history", "watch later", "liked videos", "you",
        "trending", "music", "gaming", "sports", "podcasts", "courses", "live",
        "clear search", "search by voice", "search by image", "google apps", "send feedback"
    ]

    static func parse(_ raw: String) -> OrdinalClickIntent? {
        var text = AgentFastPath.deduplicateRepeatedSentence(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= 140, !text.contains(where: \.isNewline) else { return nil }
        while let last = text.last, [".", "!", "?", "؟", "،"].contains(last) { text.removeLast() }
        let leadIn = #"(?i)^(?:(?:hey\s+anees|anees|okay|ok|now|so|just|well)[,\s]+)*(?:(?:please|police)[,\s]+)*(?:(?:i\s+(?:need|want|would\s+like)\s+(?:you\s+)?to|can\s+you|could\s+you|would\s+you|go\s+ahead\s+and|try\s+to)\s+)*(?:(?:please|police|just)\s+)*"#
        if let r = text.range(of: leadIn, options: .regularExpression), !r.isEmpty {
            text = String(text[r.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let lower = text.lowercased()
        let multiStep = #"\b(?:and|then|after|before)\b"#
        if lower.range(of: multiStep, options: .regularExpression) != nil { return nil }

        let pattern = #"^(double[- ]?click(?:\s+on)?|right[- ]?click(?:\s+on)?|click(?:\s+on)?|tap(?:\s+on)?|open|play|watch|select|choose)\s+(?:the\s+)?(first|1st|top|second|2nd|third|3rd|fourth|4th|fifth|5th|middle)\s+(search\s+result|result|link|video|short|article|post|item)(?:\s+(?:in|on|from|under)\s+(?:the\s+)?(shorts?|youtube|feed|page|list|results?|screen|shelf|(?:cent(?:er|re)|middle)(?:\s+of\s+(?:the\s+)?(?:screen|page))?))?(?:\s+(?:on|at|to|in|from)\s+(?:the\s+)?(right|left)(?:[- ]hand)?(?:\s+(?:side|column))?(?:\s+of\s+(?:the\s+)?(?:page|screen))?)?$"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
              let match = regex.firstMatch(in: lower, range: NSRange(lower.startIndex..., in: lower)),
              match.numberOfRanges >= 4,
              let verbRange = Range(match.range(at: 1), in: lower),
              let ordRange = Range(match.range(at: 2), in: lower),
              let nounRange = Range(match.range(at: 3), in: lower) else { return nil }

        let verb = String(lower[verbRange])
        let ordWord = String(lower[ordRange])
        let rawNoun = String(lower[nounRange]).replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        let noun = rawNoun == "short" ? "video" : rawNoun
        var scope: String? = rawNoun == "short" ? "shorts" : nil
        if match.numberOfRanges > 4, let scopeRange = Range(match.range(at: 4), in: lower) {
            let rawScope = String(lower[scopeRange])
            if rawScope == "short" || rawScope == "shorts" {
                scope = "shorts"
            }
        }
        let ordinal: Int
        switch ordWord {
        case "first", "1st", "top", "middle": ordinal = 1
        case "second", "2nd": ordinal = 2
        case "third", "3rd": ordinal = 3
        case "fourth", "4th": ordinal = 4
        case "fifth", "5th": ordinal = 5
        default: return nil
        }
        let button: AgentMouseButton = verb.hasPrefix("right") ? .right : .left
        let clicks = verb.hasPrefix("double") ? 2 : 1
        var side = match.numberOfRanges > 5 ? Range(match.range(at: 5), in: lower).map { String(lower[$0]) } : nil
        var place = ordWord == "middle" ? Place.middle : .reading
        // “The second video from the right” counts along the row. “On the right” names the column.
        if ordinal > 1, side != nil, lower.range(of: #"\bfrom\s+(?:the\s+)?(?:right|left)\b"#, options: .regularExpression) != nil {
            if side == "right" { place = .fromRight }
            side = nil
        }
        return OrdinalClickIntent(ordinal: ordinal, noun: noun, button: button, clicks: clicks, scope: scope, side: side, place: place)
    }

    /// The items on the page in reading order.
    func cards(in labels: [DesktopLabel]) -> [DesktopLabel] {
        guard !labels.isEmpty else { return [] }
        var minY = 175
        if scope == "shorts" {
            // Only resolve directly in Shorts when an in-page Shorts shelf heading is actually visible
            // (ignoring the left-rail "Shorts" navigation button at x < 95).
            guard let shortsHeading = labels.first(where: { lbl in
                lbl.x >= 95 && lbl.y >= 130 &&
                lbl.text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "shorts"
            }) else { return [] }
            minY = max(175, shortsHeading.y - 10)
        }
        var candidates = labels.filter { lbl in
            let role = lbl.role ?? ""
            guard role == "link" || role == "heading" else { return false }
            // Exclude top browser chrome, tabs, address bar, search bar, and narrow left nav rails.
            guard lbl.y >= minY && lbl.y <= 940 && lbl.x >= 95 && lbl.x <= 920 else { return false }
            let trimmed = lbl.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let lower = trimmed.lowercased()
            guard trimmed.count >= 10 else { return false }
            if Self.ignoredChromeTexts.contains(lower) { return false }
            if lower.hasPrefix("sponsored") || lower.hasPrefix("ad ") || lower.hasPrefix("ad·") ||
               lower.hasPrefix("about ") && lower.contains(" results") ||
               lower.hasPrefix("http://") || lower.hasPrefix("https://") {
                return false
            }
            // Skip pure short metadata crumbs or URL breadcrumbs like "www.example.com › ..."
            if lower.contains(" › ") && !trimmed.contains(" ") { return false }
            let words = lower.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            guard words.count >= 2 || trimmed.count >= 16 else { return false }
            return true
        }
        // “On the right” means the outermost column. With a single column, leave it to the model.
        if let side {
            let xs = candidates.map(\.x)
            guard let low = xs.min(), let high = xs.max(), high - low >= 200 else { return [] }
            candidates = candidates.filter { side == "right" ? $0.x >= high - 140 : $0.x <= low + 140 }
        }
        guard !candidates.isEmpty else { return [] }

        if noun == "video", let grid = Self.gridCards(candidates) { return grid }
        // Sort top-to-bottom (preferring links over headings at nearly the same position)
        // and collapse multiple AX nodes belonging to the same result card.
        let ordered = candidates.sorted { a, b in
            if abs(a.y - b.y) > 22 { return a.y < b.y }
            let aIsLink = (a.role == "link")
            let bIsLink = (b.role == "link")
            if aIsLink != bIsLink { return aIsLink }
            return a.x < b.x
        }
        var cards: [DesktopLabel] = []
        for item in ordered {
            let sameCard = cards.contains { existing in
                abs(existing.y - item.y) <= 55 && abs(existing.x - item.x) <= 280
            }
            if !sameCard {
                cards.append(item)
            }
        }
        return cards
    }

    /// Reads a page of thumbnails, such as the YouTube home page, row by row. Each tile holds several
    /// links (thumbnail, title, channel), and an ad tile has more of them, so tiles are counted by
    /// column. Counting links once made the title of the first tile the “second video”.
    /// Returns nil for a list, such as search results or the videos beside a player.
    static func gridCards(_ links: [DesktopLabel]) -> [DesktopLabel]? {
        var columns: [[DesktopLabel]] = []
        for link in links.sorted(by: { $0.x < $1.x }) {
            if let first = columns.last?.first, link.x - first.x <= 120 { columns[columns.count - 1].append(link) }
            else { columns.append([link]) }
        }
        guard columns.count >= 2 else { return nil }
        let lefts = columns.map { $0[0].x }
        let pitch = Double(zip(lefts, lefts.dropFirst()).map { $1 - $0 }.min() ?? 0)
        guard pitch >= 180 else { return nil }
        // A tile is about 0.87 column widths tall, plus its title. Links closer than this share a tile.
        let reach = Int(pitch * 0.65)
        for column in columns {
            let ys = column.map(\.y).sorted()
            var spaced: [Int] = []
            for y in ys where spaced.last.map({ y - $0 > 40 }) ?? true { spaced.append(y) }
            if spaced.count >= 3, zip(spaced, spaced.dropFirst(2)).contains(where: { $1 - $0 < reach }) { return nil }
        }
        // A row starts where links in at least two columns line up.
        var rows: [Int] = []
        for link in links.sorted(by: { $0.y < $1.y }) where rows.last.map({ link.y - $0 > reach }) ?? true {
            if columns.filter({ $0.contains { abs($0.y - link.y) <= 22 } }).count >= 2 { rows.append(link.y) }
        }
        guard !rows.isEmpty else { return nil }
        var cards: [DesktopLabel] = []
        for (index, row) in rows.enumerated() {
            let next = index + 1 < rows.count ? rows[index + 1] : Int.max
            for column in columns {
                let tile = column.filter { $0.y >= row - reach && $0.y <= row + reach && abs($0.y - row) < abs(next - $0.y) }
                if let best = tile.min(by: { (abs($0.y - row), $0.role == "link" ? 0 : 1) < (abs($1.y - row), $1.role == "link" ? 0 : 1) }) {
                    cards.append(best)
                }
            }
        }
        return cards
    }

    func resolve(in labels: [DesktopLabel]) -> AgentStep? {
        index(in: labels).flatMap { step(at: $0, in: labels) }
    }

    /// The position in reading order, counted from 0. Nil when the first row has no such item.
    func index(in labels: [DesktopLabel]) -> Int? {
        guard place != .reading else { return ordinal - 1 }
        let cards = cards(in: labels)
        guard let first = cards.first else { return nil }
        let row = cards.prefix { abs($0.y - first.y) <= 40 }
        guard row.count > 1, zip(row, row.dropFirst()).allSatisfy({ $0.x < $1.x }) else { return nil }
        if place == .middle { return row.count.isMultiple(of: 2) ? nil : row.count / 2 }
        return ordinal <= row.count ? row.count - ordinal : nil
    }

    /// The same pick, counted in reading order.
    func counted(at index: Int) -> OrdinalClickIntent {
        place == .reading ? self : OrdinalClickIntent(ordinal: index + 1, noun: noun, button: button, clicks: clicks, scope: scope)
    }

    /// The click for the item at `index`, counted from 0 in reading order.
    func step(at index: Int, in labels: [DesktopLabel]) -> AgentStep? {
        let cards = cards(in: labels)
        guard cards.indices.contains(index) else { return nil }
        let hit = cards[index]
        let ordNames = ["first", "second", "third", "fourth", "fifth"]
        let ordLabel = ordNames[max(0, min(4, ordinal - 1))]
        let verb = button == .right ? "Right-clicking" : (clicks == 2 ? "Double-clicking" : "Clicking")
        return AgentStep(
            thought: "\(verb) \(ordLabel) \(noun) (“\(String(hit.text.prefix(40)))”)",
            action: .click(x: hit.x, y: hit.y, button: button, clicks: clicks)
        )
    }
}

/// The last “open the second video” style pick, kept so a correction can start from it.
struct OrdinalPick: Equatable {
    let intent: OrdinalClickIntent
    /// Position among the items on the page, counted from 0.
    let index: Int
    let titleBefore: String?
    var titleAfter: String? = nil
}

/// “This is not the second video” or “This is the first video, so close the current tab and open the
/// second one”: go back and pick again, counted from the item that turned out to be wrong.
struct PickCorrection: Equatable {
    let wanted: OrdinalClickIntent
    let index: Int
    let closesTab: Bool

    static func parse(_ raw: String, last: OrdinalPick) -> PickCorrection? {
        let text = AgentFastPath.deduplicateRepeatedSentence(raw).lowercased().replacingOccurrences(of: "’", with: "'")
        guard text.count <= 300, RelativeMoveIntent.parse(raw) == nil else { return nil }
        func has(_ pattern: String) -> Bool { text.range(of: pattern, options: .regularExpression) != nil }
        // Any other instruction needs the model.
        guard !has(#"\b(?:scroll|search|type|write|move|explain|describe|pause|mute|\w+\s+tabs)\b|\?"#) else { return nil }
        let ordinals = ["first", "second", "third", "fourth", "fifth"]
        let ordinal = "(first|second|third|fourth|fifth)"
        let noun = #"(?:search\s+result|result|link|video|short|article|post|item)"#
        func number(_ pattern: String) -> Int? {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  let r = Range(match.range(at: 1), in: text) else { return nil }
            return ordinals.firstIndex(of: String(text[r]))
        }
        let this = #"\b(?:this|that|it)(?:\s+is|\s+was|'s)?"#
        let actual = number(this + #"\s+(?:actually\s+)?the\s+"# + ordinal + "\\s+" + noun)
        let wrong = has(this + #"(?:\s+not|n't)\s+(?:the\s+)?(?:first|second|third|fourth|fifth|right|correct|same)\s+"# + noun)
            || has(#"\bwrong\s+"# + noun)
        guard actual != nil || wrong else { return nil }
        let asked = number(#"\b(?:open|play|watch|click(?:\s+on)?|choose|select)\s+the\s+"# + ordinal + "\\s+" + noun)
        // “This is the first video” alone is only a remark when the first one was asked for.
        guard wrong || asked != nil || actual != last.intent.ordinal - 1 else { return nil }
        let target = asked ?? last.intent.ordinal - 1
        let offset = actual.map { last.index - $0 } ?? (last.index - (last.intent.ordinal - 1) + 1)
        let index = target + offset
        guard index >= 0, index != last.index else { return nil }
        let wanted = OrdinalClickIntent(ordinal: target + 1, noun: last.intent.noun, button: .left, clicks: 1,
                                        scope: last.intent.scope, side: last.intent.side)
        return PickCorrection(wanted: wanted, index: index, closesTab: has(#"\bclose\b[^.!?]*\b(?:tab|tape|it)\b"#))
    }
}

/// “Skip the ad”, “Click on Skip”. While an ad plays, the microphone also hears the ad, so whatever
/// follows the request is ignored.
enum SkipAdIntent {
    static func matches(_ raw: String) -> Bool {
        let text = raw.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " \t\n\r.,!?؟،"))
        let start = #"^(?:(?:hey\s+anees|anees|okay|ok|now|so|please|just|can\s+you|could\s+you)[,\s]+)*(?:(?:click|press|tap|hit)\s+(?:on\s+)?)?(?:the\s+)?skip\b"#
        if let r = text.range(of: start, options: .regularExpression) {
            let rest = String(text[r.upperBound...])
            return rest.range(of: #"^(?:\s+(?:it|button|now|please))*$"#, options: .regularExpression) != nil
                || rest.prefix(60).range(of: #"^[\s,.]*(?:skip\s+)?(?:the\s+|this\s+|that\s+|these\s+)?(?:video\s+)?(?:ads?|adverts?|advertisements?|advertising|commercials?)\b"#, options: .regularExpression) != nil
        }
        return text.range(of: #"^(?:دوس\s+على\s+|اضغط\s+(?:على\s+)?)?(?:[اإ]?تخط[يى]|عدي|سكيب|skip)\s*(?:ال[اإ]علان)?$"#, options: .regularExpression) != nil
    }

    static func button(in labels: [DesktopLabel]) -> AgentStep? {
        let name = #"^\W*(?:skip(?:\s+(?:video\s+)?(?:ads?|this\s+ad|the\s+ad|advertisement))?|تخط[يى](?:\s+ال[اإ]علان(?:ات)?)?)\W*$"#
        guard let hit = labels.first(where: {
            $0.y >= 100 && $0.text.lowercased().range(of: name, options: .regularExpression) != nil
        }) else { return nil }
        return AgentStep(thought: "Skipping the ad", action: .click(x: hit.x, y: hit.y, button: .left, clicks: 1))
    }
}

/// Guards batched multi-step plans and terminal `done` actions against premature completion
/// (for example, returning `[{"action":"scroll",...},{"action":"done",...}]` on an "Open <video>" goal
/// before actually finding or clicking the requested item).
enum AgentPlanGuard {
    static func isExploratoryAction(_ action: AgentAction) -> Bool {
        switch action {
        case .scroll, .wait, .move: return true
        default: return false
        }
    }

    static func isSelectionOrNavigationOnly(_ action: AgentAction) -> Bool {
        switch action {
        case .scroll, .wait, .move, .click:
            return true
        case .hotkey(let mods, let key):
            let modSet = Set(mods.map { $0.lowercased() })
            let k = key.lowercased()
            return (modSet == ["command"] && k == "a") || (modSet.isEmpty && ["escape", "tab", "up", "down", "left", "right"].contains(k))
        case .key(let name):
            return ["escape", "tab", "up", "down", "left", "right", "page_up", "page_down"].contains(name.lowercased())
        default:
            return false
        }
    }

    static func isMutatingOrDeleteGoal(_ goal: String) -> Bool {
        let lower = goal.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return false }
        let mutatingPat = #"\b(?:delete|remove|clear|erase|wipe|empty|type|write|enter|fill|insert|add|rename|format|bold|italic|sort|filter|replace|merge|unmerge|autofit|freeze|create|draw|sketch|paint|not\s+(?:deleted|removed|cleared)|still\s+exists?)\b"#
        if lower.range(of: mutatingPat, options: .regularExpression) != nil { return true }
        return ["امسح", "احذف", "شيل", "اكتب", "اضف", "أضف", "لسه موجود", "متمسحش"].contains { goal.contains($0) }
    }

    static func hasSubstantiveAction(_ actions: [AgentAction]) -> Bool {
        actions.contains { !$0.isTerminal && !isExploratoryAction($0) }
    }

    static func hasMutatingAction(_ actions: [AgentAction]) -> Bool {
        actions.contains { !$0.isTerminal && !isSelectionOrNavigationOnly($0) }
    }

    static func isScrollOrWaitOnlyGoal(_ goal: String) -> Bool {
        let lower = goal.trimmingCharacters(in: CharacterSet(charactersIn: " \t\n\r.,!?؟،؛")).lowercased()
        guard !lower.isEmpty else { return false }
        let nonScrollIntent = #"\b(?:open|play|watch|run|click|double|right|tap|select|choose|type|write|copy|paste|delete|remove|clear|draw|create|make|search|find|close|minimize|maximize|hide|send)\b"#
        if lower.range(of: nonScrollIntent, options: .regularExpression) != nil { return false }
        let scrollOrWait = #"\b(?:scroll|page\s+down|page\s+up|wait|pause|move\s+(?:the\s+)?(?:mouse|cursor|pointer)|hover)\b"#
        return lower.range(of: scrollOrWait, options: .regularExpression) != nil
    }

    /// “Move the mouse to the Search button”: finished once the pointer has moved.
    static func isPointerMoveOnlyGoal(_ goal: String) -> Bool {
        let lower = goal.lowercased()
        let move = #"\b(?:move\s+(?:the\s+|your\s+)?(?:mouse|cursor|pointer)|hover)\b"#
        guard lower.range(of: move, options: .regularExpression) != nil else { return false }
        let more = #"\b(?:and|then|after|click|double[- ]?click|right[- ]?click|tap|press|open|play|watch|type|write|drag|draw|scroll|select|choose|close|copy|paste)\b"#
        // Look only at what follows the move, so an explanation before it does not count.
        guard let at = lower.range(of: move, options: [.regularExpression, .backwards]) else { return false }
        return lower[at.upperBound...].range(of: more, options: .regularExpression) == nil
    }

    /// A video, result or article the person asked to open, so a Verified reply needs proof that a page opened.
    static func opensContentItem(_ goal: String) -> Bool {
        let lower = goal.lowercased()
        return lower.range(of: #"\b(?:video|short|result|article|post)\b"#, options: .regularExpression) != nil
            && lower.range(of: #"\b(?:open|play|watch|run|click|tap)\b"#, options: .regularExpression) != nil
            && lower.range(of: #"\bright[- ]?click\b"#, options: .regularExpression) == nil
    }

    /// How often the same action may run in a row. Scrolling and moving through a list may continue
    /// while the screen keeps changing. A click that already worked must not run again, because the
    /// same spot can now hold something else, such as the next tab's close button.
    static func repeatLimit(_ action: AgentAction, screenChanged: Bool?, goal: String = "") -> Int {
        switch action {
        // A second Command+W closes another tab, so only repeat it when several were asked for.
        case .hotkey(let mods, let key) where mods.map({ $0.lowercased() }) == ["command"] && ["w", "[", "]", "t", "n"].contains(key.lowercased()):
            let several = #"\b(?:tabs|windows|pages|twice|times|all|both|every|other|two|three|four|five|\d+)\b"#
            return goal.lowercased().range(of: several, options: .regularExpression) != nil ? 12 : 1
        case .click, .wait, .drag: return 1
        case .scroll: return screenChanged == true ? 12 : 2
        case .key(let name) where ["up", "down", "left", "right", "tab", "page_up", "page_down", "page up", "page down"]
            .contains(name.lowercased()):
            return screenChanged == true ? 12 : 2
        default: return 2
        }
    }

    /// Actions worth one more model turn when they are about to repeat. Clicks and drags have their own.
    static func asksForNextPart(_ action: AgentAction) -> Bool {
        switch action {
        case .hotkey, .key, .type, .move, .scroll: return true
        default: return false
        }
    }

    /// The part of a request with several actions that has not been attempted yet, so `done` can be
    /// questioned once. Nil when nothing is clearly missing.
    static func missingPart(_ goal: String, done actions: [AgentAction]) -> String? {
        let lower = goal.lowercased()
        func asks(_ pattern: String) -> Bool { lower.range(of: pattern, options: .regularExpression) != nil }
        guard asks(#"\b(?:and|then|after\s+that)\b|[.;,]\s+\w"#), !AgentPromptBuilder.isQuestionGoal(goal) else { return nil }
        func did(_ test: (AgentAction) -> Bool) -> Bool { actions.contains(where: test) }
        let wantsItem = asks(#"\b(?:open|play|watch|click(?:\s+on)?)\s+(?:the|this|that|a|on)\s+(?:[\w-]+\s+){0,3}(?:video|result|link|article|post|item|button|email|message)\b"#)
        if wantsItem, !did({
            switch $0 {
            case .click, .openURL, .openApp: return true
            case .key(let name): return ["return", "enter", "space"].contains(name.lowercased())
            default: return false
            }
        }) { return "opening or clicking the item" }
        if asks(#"(?:^|\b(?:and|then)\s+|[.;,]\s+)(?:please\s+)?(?:type|write)\s+\w"#), !did({
            switch $0 {
            case .type, .copyPaste, .officeAction, .createSpreadsheet: return true
            default: return false
            }
        }) { return "typing the text" }
        if asks(#"(?:^|\b(?:and|then)\s+|[.;,]\s+)(?:please\s+)?scroll\s+(?:up|down|to)\b"#), !did({
            switch $0 {
            case .scroll, .key, .hotkey: return true
            default: return false
            }
        }) { return "scrolling" }
        return nil
    }

    /// What the model reads after a step. Actions that normally change nothing visible, such as
    /// copying, are not described as failures.
    static func resultNote(_ action: AgentAction, change: DesktopChange.Extent?, editable: Bool = false) -> String {
        guard let change else { return "" }
        switch (action, change) {
        case (.move, _), (.wait, _): return ""
        case (.scroll, .none): return " — the page did not move, so it is already at the end in that direction"
        case (.click, .none): return editable ? "" : " — no visible screen change"
        case (.hotkey(let mods, let key), .none):
            let changesPage = mods.map { $0.lowercased() } == ["command"] && ["[", "]", "w", "t", "r", "left", "right"].contains(key.lowercased())
            return changesPage ? " — no visible screen change" : ""
        case (_, .none): return ""
        case (_, .small): return " — a small part of the screen changed"
        case (_, .large): return " — the screen changed"
        }
    }

    static func requiresSubstantiveAction(_ goal: String) -> Bool {
        !AgentPromptBuilder.isQuestionGoal(goal) && !isScrollOrWaitOnlyGoal(goal)
    }

    /// True when an Office write would insert the whole spoken request verbatim (for example
    /// writing “Okay now please.” into A1) although the request never asked to write anything.
    static func isEchoedWrite(_ action: AgentAction, goal: String) -> Bool {
        let written: String
        switch action {
        case .officeAction(_, let op, _, let params)
            where ["set_cell", "insert_text", "append_paragraph", "set_title"].contains(op):
            written = params["value"] ?? params["text"] ?? params["title"] ?? ""
        // “Explain what you see” was once typed into the page.
        case .type(let text, _): written = text
        default: return false
        }
        func words(_ s: String) -> String {
            s.lowercased()
                .components(separatedBy: CharacterSet.alphanumerics.inverted)
                .filter { !$0.isEmpty }
                .joined(separator: " ")
        }
        let value = words(written)
        let request = words(goal)
        guard !value.isEmpty, value == request else { return false }
        let asksToWrite = request.range(of: #"\b(?:write|type|put|enter|set|fill|add|insert|say|title|label|name)\b"#,
                                        options: .regularExpression) != nil ||
            ["اكتب", "حط", "ضيف", "اضف", "أضف"].contains { goal.contains($0) }
        return !asksToWrite
    }

    /// Strips queued steps predicted after a screen-changing exploratory action (`.scroll` / `.wait`),
    /// drops a pre-bundled `.done` after `.drag` so canvas/GUI drag results are visually re-observed
    /// before claiming completion, and drops a premature queued `.done` if the plan contains only
    /// exploratory actions for a goal that requires a substantive action. An Office write that
    /// merely echoes the spoken request becomes a question instead.
    static func sanitizePlan(_ steps: [AgentStep], goal: String) -> [AgentStep] {
        guard !steps.isEmpty, !isScrollOrWaitOnlyGoal(goal) else { return steps }
        var kept: [AgentStep] = []
        var sawDrag = false
        for step in steps {
            if isEchoedWrite(step.action, goal: goal) {
                let spoken = goal.trimmingCharacters(in: .whitespacesAndNewlines)
                kept.append(AgentStep(
                    thought: "Not writing the request itself into the document",
                    action: .askUser(question: "Should I type “\(spoken)” into the document? Say “write” followed by the text to confirm, or tell me what you need.")
                ))
                return kept
            }
            switch step.action {
            case .scroll, .wait:
                kept.append(step)
                // Screen contents change after scrolling/waiting — never execute queued
                // post-scroll clicks or a pre-bundled `done` before re-observing.
                return kept
            case .drag, .drawCanvasShapes:
                sawDrag = true
                kept.append(step)
            case .done:
                if sawDrag {
                    // Never accept a pre-bundled `done` right after canvas/mouse drags;
                    // re-observe the resulting screen first so incomplete strokes or missed erasures
                    // are caught instead of blindly marked Verified.
                    return kept
                }
                if requiresSubstantiveAction(goal) && !hasSubstantiveAction(kept.map(\.action)) && !kept.isEmpty {
                    return kept
                }
                // Never accept a pre-bundled `done` after pure click / Command+A selection steps
                // when the goal asks to delete, remove, clear, type, format, or edit content.
                if isMutatingOrDeleteGoal(goal) && !kept.isEmpty && !hasMutatingAction(kept.map(\.action)) {
                    return kept
                }
                kept.append(step)
                return kept
            default:
                kept.append(step)
            }
        }
        return kept
    }

    /// Detects repeating multi-step cycles (period 2 such as A→B→A→B or period 3 such as
    /// A→B→C→A→B→C) across arbitrary action kinds (e.g. repeated Command+A → Backspace loops).
    /// Returns the detected cycle period (2 or 3) when `history + [next]` completes at least
    /// two consecutive identical cycles, or `nil` otherwise.
    static func repeatingCycleLength(history: [String], next: String) -> Int? {
        let seq = history + [next]
        let n = seq.count
        for period in 2...3 {
            guard n >= period * 2 else { continue }
            let recent = seq[(n - period)..<n]
            let prior = seq[(n - 2 * period)..<(n - period)]
            if Array(recent) == Array(prior) {
                // Ensure the cycle has at least two distinct actions (period-1 repeats are handled separately).
                if Set(recent).count >= 2 {
                    return period
                }
            }
        }
        return nil
    }
}

/// Parsed field-targeted typing intent (e.g. "Okay, now write on the subject, Hello World"
/// or "Type Hello World in the Subject field") resolved directly via Accessibility.
struct WriteInFieldIntent: Equatable {
    let fieldName: String
    let text: String
    let submit: Bool

    static func parse(_ raw: String) -> WriteInFieldIntent? {
        var cleaned = AgentFastPath.deduplicateRepeatedSentence(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, cleaned.count <= 320, !cleaned.contains(where: \.isNewline) else { return nil }
        while let last = cleaned.last, [".", "!", "?", "؟", "،"].contains(last) { cleaned.removeLast() }
        cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)

        // Arabic: "اكتب <text> في [حقل] <field>"
        if cleaned.unicodeScalars.contains(where: { (0x0600...0x06FF).contains($0.value) }) {
            let pat = #"^(?:(?:يا\s+)?(?:أنيس|انيس)[،,\s]+)*(?:ممكن\s+)?(?:اكتب|أكتب|ادخل|أدخل)\s+(.+?)\s+(?:في|على|علي)\s+(?:حقل\s+|خانة\s+|خانه\s+|مربع\s+)?(.+)$"#
            if let g = firstGroups(pat, in: cleaned), g.count == 2 {
                let text = g[0].trimmingCharacters(in: CharacterSet(charactersIn: " \t\"'“”"))
                let rawField = g[1].trimmingCharacters(in: CharacterSet(charactersIn: " \t\"'“”"))
                let mappedField: String
                switch rawField {
                case "الموضوع": mappedField = "subject"
                case "إلى", "الى": mappedField = "to"
                case "البحث": mappedField = "search"
                default: mappedField = rawField.lowercased()
                }
                if !mappedField.isEmpty, AgentStep.validAgentText(text) {
                    return WriteInFieldIntent(fieldName: mappedField, text: text, submit: false)
                }
            }
            return nil
        }

        let leadIn = #"(?i)^(?:(?:hey\s+anees|anees|okay|ok|now|so|just|well)[,\s]+)*(?:(?:please|police)[,\s]+)*(?:(?:i\s+(?:need|want|would\s+like)\s+(?:you\s+)?to|can\s+you|could\s+you|would\s+you|go\s+ahead\s+and)\s+)*(?:(?:please|police|just)\s+)*"#
        if let r = cleaned.range(of: leadIn, options: .regularExpression), !r.isEmpty {
            cleaned = String(cleaned[r.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !cleaned.isEmpty else { return nil }

        var submit = false
        if let r = cleaned.range(of: #"(?i)\s+(?:and\s+)?press\s+(?:enter|return)$"#, options: .regularExpression) {
            submit = true
            cleaned.removeSubrange(r)
            cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        func cleanField(_ rawField: String) -> String? {
            var f = rawField.trimmingCharacters(in: CharacterSet(charactersIn: " \t.,!?:;\"'“”")).lowercased()
            f = f.replacingOccurrences(of: #"\btext\s*books?\b"#, with: "text box", options: .regularExpression)
            if let r = f.range(of: #"\s+(?:text\s*box|field|box|input(?:\s+box|\s+field)?|area|bar|line)$"#, options: .regularExpression) {
                f.removeSubrange(r)
            }
            f = f.trimmingCharacters(in: CharacterSet(charactersIn: " \t.,!?:;\"'“”"))
            if f == "two" || f == "too" { f = "to" }
            guard !f.isEmpty, f.count <= 40, !["it", "this", "that", "here", "there"].contains(f) else { return nil }
            return f
        }

        func cleanText(_ rawText: String, isEmailField: Bool = false) -> String? {
            var t = rawText.trimmingCharacters(in: CharacterSet(charactersIn: " \t\"'“”"))
            if isEmailField, let normalizedEmail = Self.normalizeSpokenEmail(t) {
                t = normalizedEmail
            }
            guard !t.isEmpty, AgentStep.validAgentText(t) else { return nil }
            return t
        }

        let emailFields: Set<String> = ["to", "cc", "bcc", "email", "recipient", "from"]

        // Pattern 0: Whisper often merges spoken "write in To, <email>" into "write into <email>"
        // (e.g. "Okay now write into Ramadan at gmail.com" -> field "to", text "ramadan@gmail.com").
        let intoEmailPat = #"(?i)^(?:write|type|enter|put|input)\s+(?:into|in\s+to)\s+(.+)$"#
        if let g = firstGroups(intoEmailPat, in: cleaned), g.count == 1 {
            let rawTarget = g[0].trimmingCharacters(in: CharacterSet(charactersIn: " \t\"'“”"))
            if let email = Self.normalizeSpokenEmail(rawTarget), AgentStep.validAgentText(email) {
                return WriteInFieldIntent(fieldName: "to", text: email, submit: submit)
            }
        }

        // Pattern 0b: Whisper also merges trailing "write <email> in To" into "write <email> into"
        // (e.g. "Write Ramadan.a at adapt.ai into." -> field "to", text "ramadan.a@adapt.ai").
        let trailingIntoPat = #"(?i)^(?:write|type|enter|put|input)\s+(.+?)\s+(?:into|in\s+to|in\s+two|in\s+too)$"#
        if let g = firstGroups(trailingIntoPat, in: cleaned), g.count == 1,
           let text = cleanText(g[0], isEmailField: true) {
            return WriteInFieldIntent(fieldName: "to", text: text, submit: submit)
        }

        // Pattern 1: "write/type/enter/put on/in/into [the] <field>[,|:|that|saying] <text>"
        // e.g. "write on the subject, Hello World" / "type in the search box: Swift"
        let fieldFirstPat = #"(?i)^(?:write|type|enter|put|input)\s+(?:on|in|into|inside)\s+(?:the\s+)?([a-z0-9][a-z0-9\s\-]{0,36}?)(?:\s*(?:,|:)\s*|\s+(?:saying|that|text)\s+)(.+)$"#
        if let g = firstGroups(fieldFirstPat, in: cleaned), g.count == 2,
           let field = cleanField(g[0]),
           let text = cleanText(g[1], isEmailField: emailFields.contains(field)) {
            return WriteInFieldIntent(fieldName: field, text: text, submit: submit)
        }

        // Pattern 1b: Known common fields without comma/colon separator
        // (e.g. "write in subject Hello World", "type in to ramadan at gmail.com").
        let knownFieldPat = #"(?i)^(?:write|type|enter|put|input)\s+(?:on|in|into|inside)\s+(?:the\s+)?(to|cc|bcc|subject|body|message|search|title|name|email|recipient)(?:\s+(?:text\s*box|field|box|input|line|bar))?\s+(.+)$"#
        if let g = firstGroups(knownFieldPat, in: cleaned), g.count == 2,
           let field = cleanField(g[0]),
           let text = cleanText(g[1], isEmailField: emailFields.contains(field)) {
            return WriteInFieldIntent(fieldName: field, text: text, submit: submit)
        }

        // Pattern 2: "fill/set [the] <field> [field/box] with/to <text>"
        let fillPat = #"(?i)^(?:fill|set)\s+(?:in\s+)?(?:the\s+)?(.+?)\s+(?:with|to|as)\s+(.+)$"#
        if let g = firstGroups(fillPat, in: cleaned), g.count == 2,
           let field = cleanField(g[0]),
           let text = cleanText(g[1], isEmailField: emailFields.contains(field)) {
            return WriteInFieldIntent(fieldName: field, text: text, submit: submit)
        }

        // Pattern 3: "write/type/enter/put <text> in/into/on [the] <field> [field/box]"
        let textFirstPat = #"(?i)^(?:write|type|enter|put|input)\s+(.+?)\s+(?:in|into|on|inside)\s+(?:the\s+)?([a-z0-9][a-z0-9\s\-]{0,36})$"#
        if let g = firstGroups(textFirstPat, in: cleaned), g.count == 2,
           let field = cleanField(g[1]),
           let text = cleanText(g[0], isEmailField: emailFields.contains(field)) {
            return WriteInFieldIntent(fieldName: field, text: text, submit: submit)
        }

        return nil
    }

    /// Normalizes a spoken or literal email address (e.g. "Ramadan at gmail.com" -> "ramadan@gmail.com",
    /// "john dot doe at company dot com" -> "john.doe@company.com"). Returns nil if not an email.
    static func normalizeSpokenEmail(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: CharacterSet(charactersIn: " \t\n\r.,!?:;\"'“”"))
        guard !trimmed.isEmpty, trimmed.count <= 120 else { return nil }
        if trimmed.range(of: #"^[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,10}$"#, options: .regularExpression) != nil {
            return trimmed.lowercased()
        }
        let spokenPat = #"(?i)^([a-z0-9][a-z0-9._%+\-]*(?:\s+(?:dot|underscore|dash|hyphen)\s+[a-z0-9._%+\-]+)*)\s+at\s+([a-z0-9][a-z0-9.\-]*(?:(?:\s*\.\s*|\s+dot\s+)[a-z0-9\-]+)+)$"#
        guard let groups = firstGroups(spokenPat, in: trimmed), groups.count == 2 else { return nil }
        let local = groups[0].lowercased()
            .replacingOccurrences(of: #"\s+dot\s+"#, with: ".", options: .regularExpression)
            .replacingOccurrences(of: #"\s+underscore\s+"#, with: "_", options: .regularExpression)
            .replacingOccurrences(of: #"\s+(?:dash|hyphen)\s+"#, with: "-", options: .regularExpression)
        let domain = groups[1].lowercased()
            .replacingOccurrences(of: #"\s+dot\s+"#, with: ".", options: .regularExpression)
            .replacingOccurrences(of: #"\s*\.\s*"#, with: ".", options: .regularExpression)
        let candidate = "\(local)@\(domain)"
        guard candidate.range(of: #"^[a-z0-9._%+\-]+@[a-z0-9.\-]+\.[a-z]{2,10}$"#, options: .regularExpression) != nil else {
            return nil
        }
        return candidate
    }

    func resolvePlan(in labels: [DesktopLabel]) -> [AgentStep]? {
        guard let target = DesktopCopyPasteResolver.resolveEditableField(named: fieldName, in: labels) else { return nil }
        return [
            AgentStep(thought: "Focusing \(target.displayLabel) field",
                      action: .click(x: target.x, y: target.y, button: .left, clicks: 1)),
            AgentStep(thought: "Typing “\(text)” in \(target.displayLabel)",
                      action: .type(text: text, submit: submit))
        ]
    }

    private static func firstGroups(_ pattern: String, in text: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              match.numberOfRanges > 1 else { return nil }
        return (1..<match.numberOfRanges).compactMap { idx in
            guard let range = Range(match.range(at: idx), in: text) else { return nil }
            return String(text[range])
        }
    }
}

/// Deterministic multi-step plan for clearing/removing a table or sheet in Excel/Numbers/editors
/// (e.g. "Okay, now remove the table again", "Remove the table on the screen",
/// "No, I need you to delete the table on the workbook"), eliminating blind click/drag loops.
enum DocumentClearPlan {
    static func parse(_ raw: String, frontApp: String, visibleApp: String? = nil) -> [AgentStep]? {
        var text = AgentFastPath.deduplicateRepeatedSentence(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= 180, !text.contains(where: \.isNewline) else { return nil }
        while let last = text.last, [".", "!", "?", "؟", "،"].contains(last) { text.removeLast() }
        let leadIn = #"(?i)^(?:(?:hey\s+anees|anees|no|actually|wait|sorry|okay|ok|alright|all\s+right|now|so|just|well|hey|hi)[,\s]+)*(?:(?:please|police)[,\s]+)*(?:(?:i\s+(?:asked|told)\s+you\s+to|i\s+(?:need|want|would\s+like)\s+(?:you\s+)?to|can\s+you|could\s+you|would\s+you|go\s+ahead\s+and|let(?:'s|\s+us))\s+)*(?:(?:please|police|just)\s+)*"#
        if let r = text.range(of: leadIn, options: .regularExpression), !r.isEmpty {
            text = String(text[r.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let lower = text.lowercased()
        let locative = #"(?:\s+(?:(?:that(?:'s|\s+is|\s+was)?\s+)?(?:currently\s+|already\s+)?(?:exist|exists|existing|there|here|open|present|shown|visible)))?(?:\s+(?:on|in|from|inside)\s+(?:the\s+|this\s+|that\s+|my\s+|current\s+)?(?:current\s+)?(?:screen|workbook|sheet|worksheet|spreadsheet|excel|page|document))?(?:\s+(?:here|there))?"#
        let trailing = #"(?:\s+(?:again|now|please|completely|entirely|totally|all|for\s+me))*"#
        let det = #"(?:all\s+(?:of\s+)?)?(?:(?:the|this|that)\s+)?(?:(?:whole|entire|full|current|existing)\s+)?"#
        let tableOrContentMatch = lower.range(
            of: #"^(?:remove|delete|clear|erase|wipe|empty)\s+\#(det)(?:table|tables|sheet|worksheet|spreadsheet|cells|content|contents|data)\#(locative)\#(trailing)$"#,
            options: .regularExpression
        ) != nil
        let clearWorkbookMatch = lower.range(
            of: #"^(?:clear|erase|wipe|empty)\s+\#(det)(?:workbook|everything)\#(locative)\#(trailing)$"#,
            options: .regularExpression
        ) != nil
        let englishMatch = tableOrContentMatch || clearWorkbookMatch
        let trimmedAr = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let arabicPrefixes = [
            "امسح الجدول", "احذف الجدول", "شيل الجدول", "امسح الشيت", "فضي الشيت",
            "نظف الشيت", "امسح الورقة", "امسح الخلايا", "امسح البيانات"
        ]
        let arabicCompound = trimmedAr.contains(" و") && (trimmedAr.contains("ارسم") || trimmedAr.contains("اعمل") || trimmedAr.contains("انشئ"))
        let arabicMatch = !arabicCompound && arabicPrefixes.contains { trimmedAr == $0 || trimmedAr.hasPrefix($0 + " ") }
        guard englishMatch || arabicMatch else { return nil }

        let activeApps = [frontApp.lowercased(), (visibleApp ?? "").lowercased()]
        let isExcel = activeApps.contains { $0.contains("excel") }
        let isEditor = isExcel || activeApps.contains {
            $0.contains("numbers") || $0.contains("word") || $0.contains("pages") ||
            $0.contains("notes") || $0.contains("textedit")
        }
        guard isEditor else { return nil }

        if isExcel {
            // Atomic Excel sheet clear: ensures Excel focus, exits edit mode, selects the full
            // sheet (3x Cmd+A to cover ListObject tables and merged banners), and invokes
            // Edit -> Clear -> All via Accessibility so contents, fills, borders, merges, and
            // Excel tables are all removed cleanly after a single upfront confirmation.
            return [
                AgentStep(thought: "Clear table and formatting in Excel",
                          action: .clearSpreadsheet)
            ]
        }
        return [
            AgentStep(thought: "Selecting all content",
                      action: .hotkey(modifiers: ["command"], key: "a")),
            AgentStep(thought: "Remove selected table content",
                      action: .key(name: "backspace"))
        ]
    }
}

/// Deterministic fast-path for opening a blank Excel workbook (e.g. "Create a new blank workbook",
/// "Open a blank workbook", "New workbook"), preventing Qwen from generating a populated sample template.
enum ExcelBlankWorkbookPlan {
    static func matches(_ raw: String, frontApp: String, visibleApp: String? = nil) -> Bool {
        var text = AgentFastPath.deduplicateRepeatedSentence(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= 140, !text.contains(where: \.isNewline) else { return false }
        while let last = text.last, [".", "!", "?", "؟", "،"].contains(last) { text.removeLast() }
        let leadIn = #"(?i)^(?:(?:hey\s+anees|anees|no|actually|wait|okay|ok|alright|now|so|just|well)[,\s]+)*(?:(?:please|police)[,\s]+)*(?:(?:i\s+(?:need|want|would\s+like)\s+(?:you\s+)?to|can\s+you|could\s+you|would\s+you|go\s+ahead\s+and|let(?:'s|\s+us))\s+)*(?:(?:please|police|just)\s+)*"#
        if let r = text.range(of: leadIn, options: .regularExpression), !r.isEmpty {
            text = String(text[r.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let lower = text.lowercased()
        let activeApps = [frontApp.lowercased(), (visibleApp ?? "").lowercased()]
        let inExcel = activeApps.contains { $0.contains("excel") }
        let mentionsExcelOrWorkbook = lower.contains("workbook") || lower.contains("excel") || lower.contains("بوك")
        guard inExcel || mentionsExcelOrWorkbook else { return false }

        let englishMatch = lower.range(
            of: #"^(?:(?:create|open|start|make|add)\s+)?(?:a\s+)?(?:new\s+)?(?:blank|empty)\s+(?:excel\s+)?(?:workbook|spreadsheet|sheet)(?:\s+in\s+(?:microsoft\s+)?excel)?(?:\s+(?:please|now))*$"#,
            options: .regularExpression
        ) != nil || lower.range(
            of: #"^(?:(?:create|open|start|make|add)\s+)?(?:a\s+)?new\s+(?:excel\s+)?workbook(?:\s+in\s+(?:microsoft\s+)?excel)?(?:\s+(?:please|now))*$"#,
            options: .regularExpression
        ) != nil
        let trimmedAr = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let arabicMatch = ["ملف اكسل فاضي", "ملف إكسل فاضي", "شيت فاضي جديد", "ورك بوك جديد", "افتح ورك بوك جديد", "افتح ملف اكسل فاضي"]
            .contains(trimmedAr)
            // English words that speech recognition wrote in Arabic letters.
            || lower.range(of: #"^(?:افتح|اعمل)\s+(?:بلانك|بلان|blank)\s+(?:و?ور[كق]\s?بوك|workbook)(?:\s+جديد)?$"#, options: .regularExpression) != nil
        return englishMatch || arabicMatch
    }

    static func resolve(in labels: [DesktopLabel], excelIsActive: Bool) -> [AgentStep] {
        if excelIsActive {
            if let hit = AgentClickIntent(label: "Blank Workbook", button: .left, clicks: 2, moveOnly: false).resolve(in: labels) {
                return [hit]
            }
            return [AgentStep(thought: "Creating a new blank workbook in Excel",
                              action: .hotkey(modifiers: ["command"], key: "n"))]
        }
        return [
            AgentStep(thought: "Opening Microsoft Excel", action: .openApp(name: "Microsoft Excel")),
            AgentStep(thought: "Creating a new blank workbook in Excel", action: .hotkey(modifiers: ["command"], key: "n"))
        ]
    }
}

/// Deterministic fast-path plans for paint/canvas apps (ItsPaint, Paintbrush, Sketchbook, Krita, etc.):
/// 1) Standalone canvas clear ("Clear the screen", "Erase the canvas", "امسح الشاشة") via ⌘A + ⌫.
/// 2) Detecting compound clear-before-draw ("Erase the screen and start drawing the pyramids again").
/// 3) Deterministic layout for explicit counted geometric shape requests ("Draw 3 pyramids from the left").
enum PaintCanvasPlan {
    private static let leadInRegex = #"(?i)^(?:(?:hey\s+anees|anees|okay|ok|now|so|just|well)[,\s]+)*(?:(?:please|police)[,\s]+)*(?:(?:i\s+(?:need|want|would\s+like)\s+(?:you\s+)?to|can\s+you|could\s+you|would\s+you|go\s+ahead\s+and)\s+)*(?:(?:please|police|just)\s+)*"#

    private static func clean(_ raw: String) -> String {
        var text = AgentFastPath.deduplicateRepeatedSentence(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        while let last = text.last, [".", "!", "?", "؟", "،"].contains(last) { text.removeLast() }
        if let r = text.range(of: leadInRegex, options: .regularExpression), !r.isEmpty {
            text = String(text[r.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return text
    }

    static func isInPaintApp(frontApp: String, visibleApp: String? = nil) -> Bool {
        AgentPromptBuilder.isPaintOrCanvasApp(frontApp) || (visibleApp.map(AgentPromptBuilder.isPaintOrCanvasApp) ?? false)
    }

    /// Returns true for standalone whole-canvas clear requests inside a paint app (no follow-up drawing requested).
    static func matchesClearCanvasOnly(_ raw: String, frontApp: String, visibleApp: String? = nil) -> Bool {
        guard isInPaintApp(frontApp: frontApp, visibleApp: visibleApp) else { return false }
        let text = clean(raw)
        guard !text.isEmpty, text.count <= 160, !text.contains(where: \.isNewline) else { return false }
        let lower = text.lowercased()
        // Never intercept compound clear + draw goals as clear-only.
        if lower.range(of: #"\b(?:draw|drawing|sketch|paint|make|create|pyramid|pyramids|triangle|triangles|square|squares|circle|circles|house|star)\b"#, options: .regularExpression) != nil {
            return false
        }
        let englishMatch = lower.range(
            of: #"^(?:(?:clear|erase|wipe|clean|reset)\s+(?:the\s+|this\s+|that\s+|whole\s+|entire\s+|all\s+)?(?:screen|canvas|drawing|drawings|board|page|everything|all)(?:\s+(?:again|now|please|completely|clean|all))*|start\s+(?:over|fresh|from\s+scratch)(?:\s+(?:again|now|please))*)$"#,
            options: .regularExpression
        ) != nil
        let arabicTargets = [
            "امسح الشاشة", "امسح الشاشه", "امسح الرسم", "امسح الرسمة", "امسح الرسمه",
            "امسح اللوحة", "امسح اللوحه", "امسح الكل", "امسح كل حاجة", "امسح كل حاجه",
            "نظف الشاشة", "نظف الشاشه", "فضي الشاشة", "فضي الشاشه"
        ]
        let arabicMatch = !PaintWords.asksToDraw(raw) &&
            (arabicTargets.contains { text == $0 || text.hasPrefix($0 + " ") } || PaintWords.onlyClears(text))
        return englishMatch || arabicMatch
    }

    /// Returns true when the user explicitly asks to clear/erase the screen/canvas BEFORE drawing.
    static func wantsClearBeforeDraw(_ raw: String, frontApp: String, visibleApp: String? = nil) -> Bool {
        guard isInPaintApp(frontApp: frontApp, visibleApp: visibleApp) else { return false }
        let lower = raw.lowercased()
        let hasClear = lower.range(
            of: #"\b(?:clear|erase|wipe|clean|reset)\s+(?:the\s+|this\s+|whole\s+|entire\s+)?(?:screen|canvas|drawing|board|everything|all)\b"#,
            options: .regularExpression
        ) != nil || PaintWords.asksToClear(raw)
        return hasClear && PaintWords.asksToDraw(raw)
    }

    /// Standard two-step clear sequence (`⌘A` + `⌫`) using non-destructive "clear" phrasing.
    static func clearCanvasSteps() -> [AgentStep] {
        [
            AgentStep(thought: "Selecting canvas", action: .hotkey(modifiers: ["command"], key: "a")),
            AgentStep(thought: "Clearing canvas", action: .key(name: "backspace"))
        ]
    }

    /// Optional deterministic layout for clear counted geometric shape requests like
    /// "Draw 3 pyramids from the left" or "Erase the screen and draw 2 squares".
    /// Leaves uncounted or open-ended requests ("Draw the pyramids", "Draw a house with a sun")
    /// to Qwen's `canvas_shapes` single-turn planner.
    static func parseCountedShapes(_ raw: String, frontApp: String, visibleApp: String? = nil) -> AgentStep? {
        guard isInPaintApp(frontApp: frontApp, visibleApp: visibleApp) else { return nil }
        let lower = clean(raw).lowercased()
        guard !lower.isEmpty, lower.count <= 220 else { return nil }
        let clearFirst = wantsClearBeforeDraw(raw, frontApp: frontApp, visibleApp: visibleApp)

        let numberMap: [String: Int] = [
            "1": 1, "one": 1, "a": 1, "an": 1,
            "2": 2, "two": 2,
            "3": 3, "three": 3,
            "4": 4, "four": 4,
            "5": 5, "five": 5,
            "6": 6, "six": 6
        ]
        let shapeMap: [String: String] = [
            "pyramid": "pyramid", "pyramids": "pyramid",
            "triangle": "triangle", "triangles": "triangle",
            "square": "square", "squares": "square",
            "rectangle": "rectangle", "rectangles": "rectangle",
            "diamond": "diamond", "diamonds": "diamond",
            "circle": "circle", "circles": "circle",
            "star": "star", "stars": "star",
            "hexagon": "hexagon", "hexagons": "hexagon",
            "pentagon": "pentagon", "pentagons": "pentagon"
        ]
        // Only match pure single-shape-kind counted requests (no extra objects like "and a sun" or "with a tree").
        let pattern = #"\b(?:start\s+)?(?:draw|drawing|sketch|paint)\s+(1|2|3|4|5|6|one|two|three|four|five|six|a|an)\s+(pyramids?|triangles?|squares?|rectangles?|diamonds?|circles?|stars?|hexagons?|pentagons?)(?:\s+(?:from\s+the\s+left|on\s+the\s+left|in\s+a\s+row|side\s+by\s+side|across\s+the\s+(?:screen|canvas)|again|now|please))*$"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: lower, range: NSRange(lower.startIndex..., in: lower)),
              match.numberOfRanges >= 3,
              let countRange = Range(match.range(at: 1), in: lower),
              let shapeRange = Range(match.range(at: 2), in: lower),
              let count = numberMap[String(lower[countRange])],
              let kind = shapeMap[String(lower[shapeRange])] else {
            return nil
        }

        // Lay out `count` evenly spaced shapes from left to right inside canvas-relative 0–1000 space.
        let marginX = 70
        let gap = count <= 3 ? 60 : 35
        let usableW = 1000 - marginX * 2 - gap * (count - 1)
        let shapeW = max(90, min(260, usableW / count))
        let shapeH = (kind == "square" || kind == "circle") ? shapeW : max(140, min(320, Int(Double(shapeW) * 1.15)))
        let startY = max(120, (700 - shapeH) / 2)
        var shapes: [CanvasShape] = []
        for i in 0..<count {
            let x = marginX + i * (shapeW + gap)
            shapes.append(CanvasShape(kind: kind, x: x, y: startY, width: shapeW, height: shapeH))
        }
        let noun = count == 1 ? kind : "\(count) \(kind)s"
        let thought = clearFirst ? "Clearing canvas and drawing \(noun)" : "Drawing \(noun)"
        return AgentStep(thought: thought, action: .drawCanvasShapes(shapes: shapes, clearFirst: clearFirst, tool: nil))
    }
}

/// Deterministic fast-path for starting a new email in Outlook or Apple Mail
/// (e.g. "Create a new mail", "Compose a new email", "New mail"), avoiding
/// multi-step blind clicks and a redundant trailing `done` turn.
enum ComposeMailPlan {
    static func matches(_ raw: String, frontApp: String, visibleApp: String? = nil) -> Bool {
        let activeApps = [frontApp.lowercased(), (visibleApp ?? "").lowercased()]
        let inMailApp = activeApps.contains { $0.contains("outlook") || $0 == "mail" || $0.contains("apple mail") }
        guard inMailApp else { return false }
        var text = AgentFastPath.deduplicateRepeatedSentence(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= 120, !text.contains(where: \.isNewline) else { return false }
        while let last = text.last, [".", "!", "?", "؟", "،"].contains(last) { text.removeLast() }
        let leadIn = #"(?i)^(?:(?:hey\s+anees|anees|okay|ok|now|so|just|well)[,\s]+)*(?:(?:please|police)[,\s]+)*(?:(?:i\s+(?:need|want|would\s+like)\s+(?:you\s+)?to|can\s+you|could\s+you|would\s+you|go\s+ahead\s+and)\s+)*(?:(?:please|police|just)\s+)*"#
        if let r = text.range(of: leadIn, options: .regularExpression), !r.isEmpty {
            text = String(text[r.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let lower = text.lowercased()
        let englishMatch = lower.range(
            of: #"^(?:(?:create|compose|start|open|write|make|draft)\s+)?(?:a\s+)?new\s+(?:e-?mail|mail|message)(?:\s+(?:window|draft))?$"#,
            options: .regularExpression
        ) != nil || lower.range(
            of: #"^compose\s+(?:an?\s+)?(?:e-?mail|mail|message)$"#,
            options: .regularExpression
        ) != nil
        let arabicMatch = ["رسالة جديدة", "رساله جديده", "ايميل جديد", "إيميل جديد", "بريد جديد", "انشاء بريد جديد", "إنشاء بريد جديد"]
            .contains(text.trimmingCharacters(in: .whitespacesAndNewlines))
        return englishMatch || arabicMatch
    }

    static func resolve(in labels: [DesktopLabel]) -> AgentStep {
        for candidate in ["New Mail", "New Message", "Compose"] {
            if let hit = AgentClickIntent(label: candidate, button: .left, clicks: 1, moveOnly: false).resolve(in: labels) {
                return hit
            }
        }
        return AgentStep(thought: "Creating a new mail", action: .hotkey(modifiers: ["command"], key: "n"))
    }
}

/// Builds concise, structured per-step prompts for Qwen4 during live agent runs.
enum AgentPromptBuilder {
    private static func wantsManualMouseControl(_ lower: String) -> Bool {
        lower.range(of: #"\b(?:with|using|by)\s+(?:the\s+)?(?:mouse|cursor)\b|\bdrag\s+(?:a|an|the|from)\b|\bmove\s+(?:the\s+)?(?:mouse|cursor)\b"#,
                    options: .regularExpression) != nil
    }

    static func isDiagramGoal(_ goal: String, frontApp: String = "", visibleApp: String? = nil) -> Bool {
        let lower = goal.lowercased()
        if wantsManualMouseControl(lower) { return false }
        if lower.contains("excel") || lower.contains("spreadsheet") || lower.contains("workbook") { return false }
        let mentionsDrawIO = lower.contains("draw.io") || lower.contains("drawio") || lower.contains("diagrams.net")
        let drawIOActive = [frontApp, visibleApp ?? ""].contains {
            let app = $0.lowercased()
            return app.contains("draw.io") || app.contains("drawio") || app.contains("diagrams.net")
        }
        let withoutAppName = lower
            .replacingOccurrences(of: "draw.io", with: " ")
            .replacingOccurrences(of: "drawio", with: " ")
            .replacingOccurrences(of: "diagrams.net", with: " ")
        let wantsDiagram = withoutAppName.contains("diagram") || withoutAppName.contains("architecture") ||
            withoutAppName.contains("flowchart") || withoutAppName.contains("org chart") ||
            withoutAppName.contains("mind map") || withoutAppName.contains("system design")
        let hasCreateVerb = withoutAppName.range(of: #"\b(draw|drawing|sketch|create|design|build|make|paint|render|illustrate|generate)\b"#, options: .regularExpression) != nil
        if wantsDiagram && (hasCreateVerb || mentionsDrawIO || drawIOActive) { return true }
        if (mentionsDrawIO || drawIOActive) && hasCreateVerb { return true }
        return false
    }

    static func isSpreadsheetGoal(_ goal: String, frontApp: String = "", visibleApp: String? = nil) -> Bool {
        let lower = goal.lowercased()
        if wantsManualMouseControl(lower) { return false }
        if lower.range(of: #"\b(?:click|double[- ]?click|type)\s+(?:in|on|into)?\s*(?:cell|workbook)\b"#, options: .regularExpression) != nil {
            return false
        }
        let mentionsExcel = lower.contains("excel") || lower.contains("spreadsheet") || lower.contains("workbook") || lower.contains("xlsx")
        let excelActive = [frontApp, visibleApp ?? ""].contains {
            let app = $0.lowercased()
            return app.contains("excel") || app.contains("numbers")
        }
        let wantsTemplate = lower.contains("template") || lower.contains("spreadsheet") || lower.contains("table") ||
            lower.contains("payroll") || lower.contains("budget") || lower.contains("invoice") ||
            lower.contains("tracker") || lower.contains("schedule") || lower.contains("sheet") ||
            lower.contains("report") || lower.contains("expense") || lower.contains("inventory")
        // Never hijack "create a new blank workbook" / "create a new workbook" into a sample template.
        let wantsBlankWorkbook = lower.range(
            of: #"\b(?:blank|empty)\s+(?:excel\s+)?(?:workbook|spreadsheet|sheet)\b|\bnew\s+(?:excel\s+)?workbook\b"#,
            options: .regularExpression
        ) != nil
        if wantsBlankWorkbook && !wantsTemplate { return false }
        if lower.range(of: #"\b(?:blank|empty)\s+(?:excel\s+)?(?:workbook|spreadsheet|sheet)\b"#, options: .regularExpression) != nil &&
           !lower.contains("template") && !lower.contains("table") && !lower.contains("budget") && !lower.contains("payroll") {
            return false
        }
        let hasCreateVerb = lower.range(of: #"\b(draw|drawing|create|design|build|make|generate|fill|populate|prepare|format)\b"#, options: .regularExpression) != nil
        // create_spreadsheet writes a separate new workbook. With Excel in front, tables and charts
        // belong in the open workbook (office_action) unless a new file or template is asked for.
        let excelFront = [frontApp, visibleApp ?? ""].contains { $0.lowercased().contains("excel") }
        if excelFront && !wantsNewSpreadsheetFile(lower) { return false }
        if mentionsExcel && hasCreateVerb && (wantsTemplate || lower.contains("workbook")) { return true }
        if excelActive && hasCreateVerb && wantsTemplate { return true }
        return false
    }

    /// “Create a new workbook with a budget”, “Make an expense template”, “Build a spreadsheet for …”,
    /// but not “Draw a table in this workbook” or “Add a chart to the sheet”.
    static func wantsNewSpreadsheetFile(_ lower: String) -> Bool {
        if lower.range(of: #"\b(?:charts?|graphs?)\b"#, options: .regularExpression) != nil { return false }
        let current = lower.replacingOccurrences(
            of: #"\b(?:in|on|into|to|inside)\s+(?:this|the|current|my|existing|open|same)\s+(?:open\s+)?(?:excel\s+)?(?:workbook|spreadsheet|sheet|worksheet|file)\b"#,
            with: " ", options: .regularExpression)
        return current.range(of: #"\b(?:new|separate|another)\s+(?:excel\s+)?(?:workbook|spreadsheet|file|document|xlsx)\b|\b(?:template|workbook|spreadsheet|xlsx)\b|\.xlsx\b"#, options: .regularExpression) != nil
    }

    static func wantsWebDrawIO(_ goal: String) -> Bool {
        let lower = goal.lowercased()
        if lower.contains("offline") || lower.contains("installed") || lower.contains("desktop") || lower.contains("local") {
            return false
        }
        if lower.contains("website") || lower.contains("online") || lower.contains("browser") { return true }
        return AgentStep.browserBundleIDs.keys.contains { lower.contains("in \($0)") || lower.contains("on \($0)") || lower.contains("using \($0)") }
    }

    /// Detects pure conversational filler utterances (e.g. "Okay, please.", "Thanks.")
    /// that contain no actionable instruction so they don't spin up a 25s vision turn.
    static func isEmptyFiller(_ raw: String) -> Bool {
        let stripped = raw.lowercased()
            .replacingOccurrences(of: #"[.,!?؟،؛"'“”]+"#, with: " ", options: .regularExpression)
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        guard !stripped.isEmpty, !ArabicCommand.clean(stripped).isEmpty else { return true }
        let fillers: Set<String> = ["لا", "اه", "أه", "ايوه", "أيوه",
            "ok", "okay", "okay please", "ok please", "please", "thanks", "thank you",
            "alright", "all right", "yes", "yeah", "yep", "no", "nope", "um", "uh", "hmm",
            "hey anees", "anees", "hello", "hi", "ماشي", "تمام", "شكرا", "شكراً", "يا أنيس", "أنيس"
        ]
        return fillers.contains(stripped)
    }

    /// Detects phantom Whisper hallucinations on ambient noise/TV speech (such as YouTube
    /// outros or long third-person narratives with zero assistant/desktop/question intent)
    /// so they never trigger autonomous desktop clicks or typing.
    static func isLikelySpeechHallucination(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        let lower = trimmed.lowercased()
        let knownPhantoms = [
            "thank you for watching", "thanks for watching", "subscribe to my channel",
            "please subscribe", "like and subscribe", "subtitles by", "captions by",
            "amara.org", "see you in the next video", "thank you for listening",
            // Whisper writes these Arabic subtitle credits and outros for silence or noise.
            "نانسي قنقر", "اشتركوا في القناة", "اشترك في القناة", "شكرا للمشاهدة", "شكراً للمشاهدة", "شكرا على المشاهدة"
        ]
        if knownPhantoms.contains(where: { lower.contains($0) }) { return true }

        // Only apply the narrative heuristic to English-script long utterances without a question mark.
        if trimmed.contains("?") || trimmed.contains("؟") { return false }
        if trimmed.unicodeScalars.contains(where: { (0x0600...0x06FF).contains($0.value) }) { return false }
        let words = lower
            .replacingOccurrences(of: #"[^a-z0-9'\s]+"#, with: " ", options: .regularExpression)
            .split(whereSeparator: \.isWhitespace)
            .map(String.init)
        guard words.count >= 14 else { return false }
        let wordSet = Set(words)
        let strongIndicators: Set<String> = [
            "i", "me", "my", "you", "your", "we", "us", "please", "anees", "hey",
            "open", "close", "click", "double", "tap", "type", "write",
            "search", "scroll", "copy", "paste", "draw", "create",
            "delete", "remove", "clear", "erase", "undo", "redo", "drag", "press",
            "highlight", "circle", "arrow", "spotlight", "minimize", "maximize",
            "excel", "outlook", "chrome", "safari", "finder", "mail", "word", "notes", "browser",
            "table", "sheet", "spreadsheet", "workbook", "window", "tab", "page", "screen", "file",
            "folder", "email", "message", "subject", "field", "box", "button", "menu", "link", "video",
            "app", "website", "document", "text", "cursor", "mouse", "keyboard"
        ]
        if !wordSet.isDisjoint(with: strongIndicators) { return false }
        let leadCommands: Set<String> = [
            "make", "build", "find", "go", "show", "tell", "read", "explain", "describe",
            "help", "move", "hide", "enter", "fill", "hit", "what", "where", "how", "who", "why",
            "can", "could", "would", "switch", "select", "play", "pause", "stop", "start"
        ]
        let leadSkip: Set<String> = ["okay", "ok", "now", "so", "well", "just", "um", "uh", "alright"]
        if let firstContent = words.first(where: { !leadSkip.contains($0) }), leadCommands.contains(firstContent) {
            return false
        }
        return true
    }

    /// Parses explicit table/grid dimensions from a prompt (e.g. "7 columns and 4 rows" or "4x7 table").
    static func parseRequestedTableDimensions(_ goal: String) -> (columns: Int, rows: Int)? {
        let lower = goal.lowercased()
        func firstInt(_ pattern: String) -> Int? {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let match = regex.firstMatch(in: lower, range: NSRange(lower.startIndex..., in: lower)),
                  match.numberOfRanges > 1,
                  let range = Range(match.range(at: 1), in: lower) else { return nil }
            return Int(lower[range])
        }
        let cols = firstInt(#"\b([0-9]{1,2})\s*(?:columns?|cols?)\b"#)
        let rows = firstInt(#"\b([0-9]{1,2})\s*(?:rows?)\b"#)
        if let cols, let rows, cols > 0, rows > 0 {
            return (cols, rows)
        }
        if let regex = try? NSRegularExpression(pattern: #"\b([0-9]{1,2})\s*(?:x|×|by)\s*([0-9]{1,2})\s*(?:table|grid|spreadsheet)\b"#),
           let match = regex.firstMatch(in: lower, range: NSRange(lower.startIndex..., in: lower)),
           let r1 = Range(match.range(at: 1), in: lower),
           let r2 = Range(match.range(at: 2), in: lower),
           let a = Int(lower[r1]), let b = Int(lower[r2]), a > 0, b > 0 {
            return (a, b)
        }
        return nil
    }

    /// True when the current goal uses anaphora or continuation words that depend on the previous turn.
    static func referencesPriorContext(_ goal: String) -> Bool {
        let lower = goal.lowercased()
        if lower.range(of: #"\b(it|that|this|them|those|there|again|same|undo|back|more|also|too|instead|previous|last|remove|delete|clear|fix|change|now)\b"#, options: .regularExpression) != nil {
            return true
        }
        return ["تاني", "نفس", "امسح", "احذف", "شيل", "رجع", "كمل", "تعديل"].contains { goal.contains($0) }
    }

    /// “This is not the second video”, “you missed the button”, “wrong one, try again”.
    static func isCorrection(_ goal: String) -> Bool {
        let lower = goal.lowercased().replacingOccurrences(of: "’", with: "'")
        let english = #"\b(?:this|that|it)(?:'s|\s+is|\s+was)?(?:\s+not|n't)\s+(?:the|what|right|correct|working|opened|done)\b|\bwrong\b|\bincorrect\b|\byou\s+(?:missed|forgot|didn't|did\s+not|have\s+not|haven't|skipped|(?:have\s+)?clicked|(?:have\s+)?opened|(?:have\s+)?closed)\b|\btry\s+again\b|\bnot\s+(?:this|that)\s+one\b"#
        return lower.range(of: english, options: .regularExpression) != nil
            || goal.range(of: #"(?<!\p{L})(?:غلط|مش\s+(?:ده|دي|هو|هي|صح)|نسيت|حاول\s+تاني)(?!\p{L})"#, options: .regularExpression) != nil
    }

    static func isSimpleOpenAppGoal(_ goal: String) -> Bool {
        let lower = goal.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty, lower.count <= 90 else { return false }
        let hasOpenVerb = lower.range(of: #"\b(open|launch|start|switch to|bring up|focus)\b"#, options: .regularExpression) != nil ||
            lower.contains("افتح") || lower.contains("تفتح") || lower.contains("شغل")
        guard hasOpenVerb else { return false }
        // If there is a follow-up verb or task after opening, do NOT auto-finish after open_app.
        let secondaryPattern = #"\b(and|then|search|find|type|write|click|drag|draw|create|make|build|edit|send|filter|scroll|highlight|circle|template|diagram|spreadsheet|budget|payroll|email|message)\b"#
        if lower.range(of: secondaryPattern, options: .regularExpression) != nil { return false }
        if ["ابحث", "دور", "ارسم", "اكتب", "اعمل", "اضغط", "وسيرش", "وابحث", "ودور"].contains(where: { lower.contains($0) }) {
            return false
        }
        return true
    }

    static func isQuestionGoal(_ goal: String) -> Bool {
        let trimmed = goal.trimmingCharacters(in: .whitespacesAndNewlines)
        var lower = trimmed.lowercased()
            .replacingOccurrences(of: "draw.io", with: "drawio")
        let actionPattern = #"\b(open|launch|start|draw|drawing|click|double[- ]?click|right[- ]?click|drag|type|press|scroll|close|create|make|build|move|switch|highlight|search|go to)\b"#
        if lower.range(of: actionPattern, options: .regularExpression) != nil { return false }
        if trimmed.hasSuffix("?") { return true }
        let leadIn = #"^(?:(?:hey\s+anees|anees|cool|great|nice|awesome|okay|ok|alright|now|so|well|please|can\s+you|could\s+you)[,\s]+)+"#
        if let r = lower.range(of: leadIn, options: .regularExpression) {
            lower = String(lower[r.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let questionStarts = ["what ", "where ", "who ", "why ", "how ", "which ", "is ", "are ", "do you see", "can you see", "describe ", "explain ", "read ", "tell me", "look at"]
        return questionStarts.contains { lower.hasPrefix($0) }
    }

    /// True for single-action click/select/play-item goals (e.g. "Click on the second video",
    /// "Open the second search result") that are complete as soon as the target click executes,
    /// avoiding a redundant second 15s model turn just to emit `done`.
    static func isSingleClickGoal(_ goal: String) -> Bool {
        if let clickIntent = AgentClickIntent.parse(goal), !clickIntent.moveOnly {
            return true
        }
        var lower = goal.trimmingCharacters(in: CharacterSet(charactersIn: " \t\n\r.,!?؟،؛")).lowercased()
        let leadIns = #"^(?:(?:okay|ok|alright|hey|hi|please|now|so|um|uh|anees)[,\s]+)+"#
        if let r = lower.range(of: leadIns, options: .regularExpression) {
            lower = String(lower[r.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let multiStep = #"\b(and|then|after|before|search\s+(?:for|on|in|about)|find|type|write|enter|draw|create|make|scroll|fill|copy|paste|download)\b"#
        if lower.range(of: multiStep, options: .regularExpression) != nil { return false }
        if lower.contains(" ثم ") || lower.contains(" وابحث") || lower.contains(" و ") { return false }
        let clickLead = #"^(?:(?:double|right)[- ]?click|click|tap|press|select|choose|play|run|watch|open\s+(?:the\s+)?(?:first|second|third|fourth|fifth|1st|2nd|3rd|4th|5th|next|last|top)\b|open\s+(?:this|that|the)\s+(?:video|link|result|item|tab|post|article|email|message)\b)"#
        if lower.range(of: clickLead, options: .regularExpression) != nil { return true }
        if lower.range(of: #"\b(?:try\s+to\s+)?(?:run|play|watch|open)\s+(?:the|this|that)\s+(?:video|link|result)\b"#, options: .regularExpression) != nil {
            return true
        }
        return false
    }

    static func isFolderOrganizeGoal(_ goal: String, frontApp: String = "", visibleApp: String? = nil) -> Bool {
        let lower = goal.lowercased()
        if wantsManualMouseControl(lower) { return false }
        let finderActive = [frontApp, visibleApp ?? ""].contains { $0.lowercased().contains("finder") }
        let mentionsFolderPlace = lower.range(of: #"\b(?:finder|desktop|downloads|documents|pictures|movies|music|files?)\b"#, options: .regularExpression) != nil
        guard finderActive || mentionsFolderPlace else { return false }
        let hasStrongCategorizeVerb = lower.range(of: #"\b(?:categorize|categorise|organize|organise|classify)\b"#, options: .regularExpression) != nil ||
            ["صنف", "نظم"].contains { goal.contains($0) }
        let hasOrganizeVerb = hasStrongCategorizeVerb ||
            lower.range(of: #"\b(?:group|sort|order|arrange|tidy|clean\s+up)\b"#, options: .regularExpression) != nil ||
            ["رتب", "قسم"].contains { goal.contains($0) }
        let wantsFolders = lower.range(of: #"\b(?:folders?|director(?:y|ies)|categor(?:y|ies)|subfolders?)\b"#, options: .regularExpression) != nil ||
            ["مجلد", "فولدر", "تصنيف", "فئة"].contains { goal.contains($0) }
        return (hasOrganizeVerb && wantsFolders) || (hasStrongCategorizeVerb && mentionsFolderPlace)
    }

    /// True only when the user asks for custom semantic grouping (e.g. by project, client, topic,
    /// or specific custom folder names) rather than standard file-type categorization.
    static func wantsCustomSemanticCategories(_ goal: String) -> Bool {
        let lower = goal.lowercased()
        let customPatterns = [
            #"\b(?:by|into|for)\s+(?:project|projects|client|clients|topic|topics|subject|subjects|theme|themes|year|years|month|months|date|dates|person|people|team|teams|department|departments|work\s+and\s+personal|personal\s+and\s+work)\b"#,
            #"\b(?:named|called)\s+"#
        ]
        if customPatterns.contains(where: { lower.range(of: $0, options: .regularExpression) != nil }) {
            return true
        }
        return ["حسب المشروع", "حسب العميل", "حسب الموضوع", "حسب التاريخ", "حسب السنة"].contains { goal.contains($0) }
    }

    static func isPaintOrCanvasApp(_ appName: String) -> Bool {
        let lower = appName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return false }
        if lower.contains("draw.io") || lower.contains("drawio") || lower.contains("diagrams.net") { return false }
        let paintApps = [
            "itspaint", "paint", "paintbrush", "sketchbook", "krita", "gimp",
            "pixelmator", "photoshop", "freeform", "procreate", "affinity", "inkpad", "tayasi"
        ]
        return paintApps.contains { lower.contains($0) }
    }

    static func isVisualAttributeGoal(_ goal: String) -> Bool {
        let lower = goal.lowercased()
        let visualCues = #"\b(?:red|blue|green|yellow|black|white|orange|purple|pink|brown|gray|grey|gold|silver|scarf|shirt|hat|jacket|glasses|dress|coat|wearing|holding|smiling|thumbnail|photo|picture|portrait|background|color|colour|looks?\s+like|icon\s+with)\b"#
        return lower.range(of: visualCues, options: .regularExpression) != nil
    }

    static func needsHighDetailVision(goal: String, frontApp: String = "", visibleApp: String? = nil) -> Bool {
        if isVisualAttributeGoal(goal) { return true }
        if isPaintOrCanvasApp(frontApp) || (visibleApp.map(isPaintOrCanvasApp) ?? false) { return true }
        if isSpreadsheetGoal(goal, frontApp: frontApp, visibleApp: visibleApp) ||
           isDiagramGoal(goal, frontApp: frontApp, visibleApp: visibleApp) { return false }
        let lower = goal.lowercased()
        let canvasCues = #"\b(?:draw|drawing|sketch|paint|erase|eraser|canvas|pyramid|pyramids|triangle|stroke|strokes|brush|pencil|shape|shapes|missing\s+(?:side|edge|line|part))\b"#
        if lower.range(of: canvasCues, options: .regularExpression) != nil { return true }
        return ["ارسم", "رسم", "امسح", "مثلث", "هرم"].contains { goal.contains($0) }
    }

    static func isSystemControlGoal(_ goal: String) -> Bool {
        let lower = goal.lowercased()
        let cues = #"\b(?:brightness|volume|mute|unmute|dark\s+mode|light\s+mode|night\s+shift|true\s+tone|wi-?fi|bluetooth|airdrop|focus|do\s+not\s+disturb|dnd|battery|low\s+power|lock\s+screen|sleep|restart|shut\s*down|dock|stage\s+manager|menu\s+bar|notification|notifications|system\s+settings|system\s+preferences|privacy|security|firewall|filevault|keyboard\s+backlight|keyboard\s+language|input\s+source|trackpad|natural\s+scrolling|tap\s+to\s+click|hidden\s+files|printer|time\s+machine|wallpaper|screen\s+saver|spotlight|accessibility|reduce\s+motion|caffeinate|keep\s+awake)\b"#
        if lower.range(of: cues, options: .regularExpression) != nil { return true }
        return ["سطوع", "إضاءة", "اضاءة", "الصوت", "الوضع الداكن", "البطارية", "واي فاي", "بلوتوث", "إشعارات", "اشعارات", "إعدادات", "اعدادات",
                // Not "الشاشة" alone: "امسح الشاشة" clears a drawing.
                "قفل الشاشة", "اقفل الشاشة", "شاشة القفل", "اطفي الشاشة", "شاشة التوقف", "نور الشاشة"].contains { goal.contains($0) }
    }

    static func isWindowTilingGoal(_ goal: String) -> Bool {
        let lower = goal.lowercased()
        let cues = #"\b(?:split\s+(?:the\s+)?screen|split\s+into|tile\s+(?:the\s+)?(?:windows?|screen|apps?|folders?)|divide\s+(?:the\s+)?screen|swap\s+(?:window|pane|section)|undo\s+(?:screen\s+)?split|restore\s+(?:window\s+)?layout|side\s+by\s+side)\b"#
        if lower.range(of: cues, options: .regularExpression) != nil { return true }
        return ["اقسم الشاشة", "قسم الشاشة", "رتب النوافذ", "رجع النوافذ", "بدل النافذة"].contains { goal.contains($0) }
    }

    /// Shown after a step failed or changed nothing, so the model checks the screen before retrying.
    static let recoveryHint = "Recover: the last step did not work. Look at the screen first. If a menu, pop-up or dialog is open over your target, close it with {\"action\":\"key\",\"key\":\"escape\"} or its Cancel/OK button, then retry. If the wrong window or app is in front, switch to the right one first."

    static func needsRecoveryHint(_ lastHistory: String) -> Bool {
        let lower = lastHistory.lowercased()
        return lower.contains(" failed (") || lower.contains("no visible screen change") || lower.contains("still open on screen")
    }

    static func prompt(goal: String, frontApp: String, visibleApp: String? = nil, openApps: [String] = [],
                       recentContext: [String] = [], customInstructions: String = "",
                       step: Int, maxSteps: Int, history: [String],
                       preferOfflineDrawIO: Bool = false,
                       folderContext: (name: String, files: [String])? = nil,
                       canvasSummary: String? = nil,
                       systemSnapshot: String? = nil,
                       officeSnapshot: String? = nil,
                       pointer: (x: Int, y: Int)? = nil,
                       replyInArabic: Bool = false) -> String {
        var lines = ["Goal: \(goal)"]
        let trimmedInstructions = customInstructions.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedInstructions.isEmpty {
            lines.append("Prefs: \(String(trimmedInstructions.prefix(240)))")
        }
        let corrects = isCorrection(goal)
        if !recentContext.isEmpty && (corrects || referencesPriorContext(goal)) {
            lines.append("Prev: " + recentContext.suffix(corrects ? 2 : 1).joined(separator: " | "))
        }
        if corrects && !recentContext.isEmpty {
            lines.append("The person says the last action was wrong or incomplete. Compare the screen with what they asked for in Prev, then do the missing or corrected action on the right target. Never repeat the wrong click. Use ask_user if the screen does not show which target they mean.")
        }
        var appLine = "App: \(frontApp)"
        if frontApp.lowercased().contains("anees"), let visibleApp, !visibleApp.isEmpty {
            appLine += " (visible: \(visibleApp))"
        }
        appLine += " | Step \(step)/\(maxSteps)"
        lines.append(appLine)
        let inPaintApp = isPaintOrCanvasApp(frontApp) || (visibleApp.map(isPaintOrCanvasApp) ?? false)
        if let pointer { lines.append("Pointer now: x=\(pointer.x) y=\(pointer.y)") }
        if let canvasSummary, !canvasSummary.isEmpty, inPaintApp {
            lines.append("Canvas: \(canvasSummary)")
        }
        if let systemSnapshot, !systemSnapshot.isEmpty {
            lines.append("System: \(systemSnapshot)")
        }
        if let officeSnapshot, !officeSnapshot.isEmpty {
            lines.append("Office: \(officeSnapshot)")
        }
        if !history.isEmpty {
            let historyWindow = inPaintApp ? 6 : 3
            lines.append("Done:\n" + history.suffix(historyWindow).joined(separator: "\n"))
            if let last = history.last, needsRecoveryHint(last) {
                lines.append(recoveryHint)
            }
        }
        let noRealStepYet = !history.contains(where: { !$0.contains("invalid reply") })
        if isSpreadsheetGoal(goal, frontApp: frontApp, visibleApp: visibleApp) && noRealStepYet {
            let dimNote: String
            if let dims = parseRequestedTableDimensions(goal) {
                dimNote = "EXACT DIMENSIONS REQUIRED: output EXACTLY \(dims.columns) headers and EXACTLY \(dims.rows) rows (do not add extra columns or rows)."
            } else {
                dimNote = "Include a clear title, short sheet name, 4-8 descriptive headers, 5-10 realistic template rows, and live Excel formulas (starting with =) such as =SUM(...) or row calculations:"
            }
            lines.append("""
                Return ONLY ONE create_spreadsheet JSON object (start with { and end with }) to build this formatted Excel workbook directly. Do NOT output click, move, or type.
                \(dimNote)
                {"action":"create_spreadsheet","title":"Monthly Budget Template","sheet":"Budget","headers":["Category","Planned","Actual","Variance"],"rows":[["Housing",1500,1500,"=B3-C3"],["Groceries",500,460,"=B4-C4"],["Utilities",200,185,"=B5-C5"],["Total","=SUM(B3:B5)","=SUM(C3:C5)","=SUM(D3:D5)"]]}
                Note: Row 1 is the merged title banner, Row 2 is the headers, so data rows start at Row 3!
                Output ONLY valid JSON starting with {.
                """)
            return lines.joined(separator: "\n")
        }
        if isDiagramGoal(goal, frontApp: frontApp, visibleApp: visibleApp) && noRealStepYet {
            let targetApp = (preferOfflineDrawIO && !wantsWebDrawIO(goal)) ? "draw.io" : "chrome"
            let targetDesc = targetApp == "draw.io" ? "the offline draw.io app" : "draw.io in Chrome"
            lines.append("""
                Return ONLY ONE draw_diagram JSON object (start with { and end with }) to draw this directly in \(targetDesc). Do NOT output click, move, or drag.
                For system architectures/flowcharts, use 5-10 nodes (tier 0..3; kind: client|gateway|service|cache|queue|database) and edges (from, to, label):
                {"action":"draw_diagram","app":"\(targetApp)","title":"WhatsApp Architecture","nodes":[{"id":"c","label":"Mobile & Web Clients","tier":0,"kind":"client"},{"id":"gw","label":"Chat Gateway","tier":1,"kind":"gateway"},{"id":"msg","label":"Messaging Service","tier":2,"kind":"service"},{"id":"media","label":"Media Service","tier":2,"kind":"service"},{"id":"db","label":"Message DB","tier":3,"kind":"database"}],"edges":[{"from":"c","to":"gw","label":"WebSocket"},{"from":"gw","to":"msg","label":"Route"},{"from":"gw","to":"media","label":"Upload"},{"from":"msg","to":"db","label":"Store"}]}
                For shapes/scenes/drawings (e.g. pyramids, houses, geometry), use shapes (kind: triangle|pyramid|rectangle|ellipse|diamond|hexagon|star|cloud|cylinder|line|text; x:0..950, y:0..700, width, height, optional fill/stroke hex):
                {"action":"draw_diagram","app":"\(targetApp)","title":"Pyramids","shapes":[{"id":"p1","kind":"pyramid","label":"Great Pyramid","x":140,"y":220,"width":260,"height":240,"fill":"#ffe6cc","stroke":"#d79b00"},{"id":"sun","kind":"ellipse","label":"Sun","x":680,"y":60,"width":90,"height":90,"fill":"#fff2cc","stroke":"#d6b656"}]}
                Output ONLY valid JSON starting with {.
                """)
            return lines.joined(separator: "\n")
        }
        if let folderContext, noRealStepYet {
            let fileList = folderContext.files.isEmpty
                ? "(folder is currently empty)"
                : folderContext.files.prefix(80).joined(separator: ", ")
            lines.append("""
                Active folder: \(folderContext.name)
                Files: \(fileList)
                Return ONLY ONE organize_folder JSON object (start with { and end with }) to create meaningful category folders (like Images, Documents, Videos, Archives, Code, Spreadsheets, PDFs, Audio, Other) and move matching files into them in one step. Do NOT output click, type_text, or wait.
                Only include exact filenames from the Files list above; omit empty categories unless there are no files.
                {"action":"organize_folder","folder":"\(folderContext.name)","categories":[{"name":"Images","files":["photo.png"]},{"name":"Documents","files":["notes.pdf"]}]}
                Output ONLY valid JSON starting with {.
                """)
            return lines.joined(separator: "\n")
        }
        let goalLower = goal.lowercased()
        if noRealStepYet, !inPaintApp, let matchedApp = AgentExecutor.resolveInstalledAppHint(inGoal: goal) {
            lines.append("Installed app match: \"\(matchedApp)\" (use {\"action\":\"open_app\",\"app\":\"\(matchedApp)\"} to open it directly).")
        }
        if goalLower.contains("go back") || goalLower.contains("navigate back") {
            lines.append("To go back in a browser or Finder, prefer {\"action\":\"hotkey\",\"keys\":[\"command\",\"[\"]} instead of clicking tiny back buttons. If that changes nothing, the page opened in its own tab: close it with {\"action\":\"hotkey\",\"keys\":[\"command\",\"w\"]}.")
        } else if goalLower.range(of: #"\bclose\b.*\btab\b"#, options: .regularExpression) != nil {
            lines.append("To close the current browser tab, use {\"action\":\"hotkey\",\"keys\":[\"command\",\"w\"]} once, never close_window.")
        }
        if goalLower.contains("copy") || goalLower.contains("paste") || goal.contains("انسخ") || goal.contains("الصق") {
            lines.append("Copy/paste: prefer {\"action\":\"copy_paste\",\"from_x\":X,\"from_y\":Y,\"to_x\":X2,\"to_y\":Y2} when both fields are visible; otherwise batch {\"steps\":[click source, hotkey [\"command\",\"a\"], hotkey [\"command\",\"c\"], click target, hotkey [\"command\",\"v\"], done]}.")
        }
        let isEraseOrClear = goalLower.contains("remove") || goalLower.contains("delete") || goalLower.contains("clear") ||
            goalLower.contains("erase") || goalLower.contains("undo") || goal.contains("امسح") || goal.contains("احذف") || PaintWords.asksToClear(goal)
        let isAlsoDraw = PaintWords.asksToDraw(goal)
        if inPaintApp {
            if isEraseOrClear && !isAlsoDraw {
                lines.append("Paint canvas erase: prefer {\"action\":\"hotkey\",\"keys\":[\"command\",\"z\"]} (undo) or {\"steps\":[{\"action\":\"hotkey\",\"keys\":[\"command\",\"a\"]},{\"action\":\"key\",\"key\":\"backspace\"}]} to clear the canvas cleanly instead of single-line eraser drags. Check Canvas blank=yes before repeating; if blank=yes emit done immediately.")
            } else {
                lines.append("Paint canvas: draw ANY subject in ONE compact {\"action\":\"canvas_shapes\",\"tool\":\"pencil\",\"shapes\":[...],\"paths\":[...]} call (0-1000 canvas coords, <=10 items total, close } quickly; never draw_box/draw_circle/draw_diagram overlays). Give every shape its own true proportions: rectangle, square, triangle, diamond, star, house, heart, cloud, leaf take x,y,width,height; circle takes cx,cy,r; ellipse takes cx,cy,rx,ry; line takes x1,y1,x2,y2; polygon and curve take points:[[x,y],...]; optional rotation. \"paths\" takes SVG path strings (M,L,Q,C,A,Z) for anything else. Parts of one object must touch, stay in free space unless the goal changes an existing drawing (see drawn=), and match the goal's subject exactly. For plural geometric requests (e.g. pyramids), include 2-3 shapes side by side.")
            }
        } else if isEraseOrClear {
            let inExcel = [frontApp, visibleApp ?? ""].contains { $0.lowercased().contains("excel") }
            let isUndoGoal = goalLower.range(of: #"\b(?:undo|revert|roll\s*back)\b"#, options: .regularExpression) != nil || goal.contains("تراجع")
            if inExcel && isUndoGoal {
                lines.append("To undo the last Excel change, return {\"action\":\"office_action\",\"app\":\"excel\",\"op\":\"undo\"} (params.count for several steps; op redo reverses an undo). It clicks Excel's own Edit > Undo, so the history stays in Excel. Never use clear_all to undo.")
            } else if inExcel {
                lines.append("To remove a table or clear the active Excel sheet (contents, formatting, borders, merges, tables, and charts), return {\"action\":\"office_action\",\"app\":\"excel\",\"op\":\"clear_all\"} directly instead of clicking cells or pressing Command+A.")
            } else {
                lines.append("To undo or clear typed text/selection, prefer {\"action\":\"hotkey\",\"keys\":[\"command\",\"z\"]} or batch {\"steps\":[{\"action\":\"hotkey\",\"keys\":[\"command\",\"a\"]},{\"action\":\"key\",\"key\":\"backspace\"},{\"action\":\"done\",\"summary\":\"Cleared.\"}]} (use {\"action\":\"office_action\",\"app\":\"excel\",\"op\":\"clear_all\"} in Excel; never key:command).")
            }
        }
        if let activeOffice = OfficeAppKind.detect(frontApp: frontApp, visibleApp: visibleApp) {
            if activeOffice.isSpreadsheet {
                lines.append("Office skill (\(activeOffice.displayName)): prefer {\"action\":\"office_action\",\"app\":\"\(activeOffice.rawValue)\",\"op\":\"undo|redo|clear_all|clear_contents|clear_formats|delete_table|new_workbook|add_sheet|rename_sheet|switch_sheet|delete_sheet|duplicate_sheet|set_cell|set_formula|set_range|insert_rows|delete_rows|insert_columns|delete_columns|format_range|number_format|autofit|merge_cells|unmerge_cells|freeze_panes|sort_range|find_replace|create_table|create_chart|delete_chart|save|export_pdf\",\"target\":\"...\",\"params\":{...}} or {\"action\":\"office_query\",\"app\":\"\(activeOffice.rawValue)\",\"topic\":\"summary|sheets|tables|range|formulas\",\"target\":\"...\"} instead of clicking the Ribbon. create_table takes params.rows (2D, first row = headers) or params.sample:true for random values, plus params.chart:\"column|bar|line|pie\" to link a chart; undo and redo use Excel's own Undo history, which also holds the person's changes. Put tables and charts in the open workbook with create_table/create_chart; never make a separate new workbook file unless one is asked for.")
            } else if activeOffice.isDocument {
                lines.append("Office skill (\(activeOffice.displayName)): prefer {\"action\":\"office_action\",\"app\":\"\(activeOffice.rawValue)\",\"op\":\"new_document|insert_text|append_paragraph|insert_heading|format_selection|insert_table|delete_table|find_replace|insert_page_break|clear_all|save|export_pdf\",\"target\":\"...\",\"params\":{...}} or {\"action\":\"office_query\",\"app\":\"\(activeOffice.rawValue)\",\"topic\":\"summary|word_count|tables\"}.")
            } else if activeOffice.isPresentation {
                lines.append("Office skill (\(activeOffice.displayName)): prefer {\"action\":\"office_action\",\"app\":\"\(activeOffice.rawValue)\",\"op\":\"new_presentation|add_slide|duplicate_slide|delete_slide|goto_slide|set_title|set_body_bullets|set_speaker_notes|start_slideshow|end_slideshow|next_slide|previous_slide|save|export_pdf\",\"target\":\"...\",\"params\":{...}} or {\"action\":\"office_query\",\"app\":\"\(activeOffice.rawValue)\",\"topic\":\"summary\"}.")
            }
        }
        if isWindowTilingGoal(goal) && noRealStepYet {
            lines.append("Window/folder tiling: prefer {\"action\":\"tile_windows\",\"targets\":[\"Safari\",\"Downloads\"],\"count\":4,\"layout\":\"auto\"} (layout: auto|grid|columns|rows|main_left|main_right; supports any count 2..12, folders open in separate Finder windows, or {\"action\":\"tile_windows\",\"restore\":true} to undo).")
        } else if isSystemControlGoal(goal) && noRealStepYet {
            lines.append("macOS settings priority: (1) Native {\"action\":\"system_control\",\"category\":\"brightness|volume|appearance|wifi|bluetooth|focus|power|dock|stage_manager|finder|keyboard|trackpad|media|printers|time_machine\",\"operation\":\"...\",\"value\":\"...\"} or {\"action\":\"system_query\",\"topic\":\"overview|battery|brightness|volume|wifi|bluetooth|storage|displays|windows\"}. (2) UI-only settings (e.g. per-app notifications, privacy panes): {\"action\":\"open_system_setting\",\"pane\":\"notifications|displays|sound|bluetooth|focus|privacy_security|...\",\"target_app\":\"Slack\",\"query\":\"Allow notifications\",\"state\":\"off\"}. Never bypass Touch ID/password dialogs — emit ask_user instead.")
        }
        if replyInArabic {
            lines.append("The person reads and hears only Egyptian Arabic. Write every done summary, ask_user question, show_text text and label in short Egyptian Arabic. Keep names and titles from the screen as they are.")
        }
        lines.append("Return ONE JSON object only (single action or short steps batch; never bundle done after scroll/wait/drag).")
        return lines.joined(separator: "\n")
    }
}

extension CGEvent {
    /// A mouse event with no modifier keys. A new event copies the modifiers macOS believes are held,
    /// and right after a posted shortcut such as Command+W that can still include Command. The click
    /// then opened a link in a background tab.
    static func plainMouse(mouseEventSource source: CGEventSource?, mouseType: CGEventType,
                           mouseCursorPosition: CGPoint, mouseButton: CGMouseButton) -> CGEvent? {
        let event = CGEvent(mouseEventSource: source, mouseType: mouseType,
                            mouseCursorPosition: mouseCursorPosition, mouseButton: mouseButton)
        event?.flags = []
        return event
    }
}

private struct AgentIssue: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

/// Executes a single validated `AgentAction` on macOS using NSWorkspace and Quartz.
@MainActor
enum AgentExecutor {
    /// Updated by `VoiceSession` before executing paint actions so `canvas_shapes` and `select_tool`
    /// use the live inferred canvas rectangle, window bounds, active tool, and Accessibility labels
    /// without changing the executor signature.
    static var currentPaintCanvasBounds: DesktopChange.PaintCanvasBounds = .standard
    static var currentPaintWindowBounds: DesktopChange.PaintCanvasBounds? = nil
    static var currentPaintActiveTool: String? = nil
    static var currentPaintToolStale: Bool = false
    static var currentDesktopLabels: [DesktopLabel] = []
    static var lastOfficeActionVerified: Bool = true
    static var lastOfficeActionUsedAXFallback: Bool = false

    /// Returns the frontmost visible on-screen window bounds of a paint/canvas app normalized onto
    /// the 0–1000 display grid, so ink verification and drawing strokes never spill outside floating windows.
    static func frontPaintWindowBounds(display: CGDirectDisplayID, appName: String) -> DesktopChange.PaintCanvasBounds? {
        let displayBounds = CGDisplayBounds(display)
        guard displayBounds.width > 100, displayBounds.height > 100 else { return nil }
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }
        let targetLower = appName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let myPID = getpid()
        for info in list {
            guard let layer = info[kCGWindowLayer as String] as? Int, layer == 0,
                  let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid > 0, pid != myPID,
                  let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: boundsDict),
                  rect.width >= 200, rect.height >= 200 else { continue }
            let owner = ((info[kCGWindowOwnerName as String] as? String)
                         ?? NSRunningApplication(processIdentifier: pid)?.localizedName ?? "").lowercased()
            let matchesTarget = (!targetLower.isEmpty && (owner.contains(targetLower) || targetLower.contains(owner)))
                || AgentPromptBuilder.isPaintOrCanvasApp(owner)
            guard matchesTarget else { continue }
            let inter = rect.intersection(displayBounds)
            guard !inter.isNull, inter.width >= 200, inter.height >= 200 else { continue }
            let minX = max(0, min(990, Int(((inter.minX - displayBounds.minX) / displayBounds.width * 1000.0).rounded())))
            let minY = max(0, min(990, Int(((inter.minY - displayBounds.minY) / displayBounds.height * 1000.0).rounded())))
            let maxX = max(minX + 100, min(1000, Int(((inter.maxX - displayBounds.minX) / displayBounds.width * 1000.0).rounded())))
            let maxY = max(minY + 100, min(1000, Int(((inter.maxY - displayBounds.minY) / displayBounds.height * 1000.0).rounded())))
            return DesktopChange.PaintCanvasBounds(minX: minX, minY: minY, maxX: maxX, maxY: maxY)
        }
        return nil
    }

    static func execute(_ action: AgentAction, display: CGDirectDisplayID, overlay: DesktopOverlay) async throws -> String {
        try await execute(action, display: display, overlay: overlay, speed: CopilotSettings.shared.actionSpeed)
    }

    static func execute(_ action: AgentAction, display: CGDirectDisplayID, overlay: DesktopOverlay,
                        speed: CopilotActionSpeed) async throws -> String {
        try Task.checkCancellation()
        let span = VoiceTelemetry.shared.begin("action.execute")
        recoveryNotes = []
        if clearsMenusBeforeRunning(action) {
            // Menus and pop-ups are always transient: one left open (in the front app or the
            // system menu bar) would swallow this step or stall the app’s scripting.
            let cleared = await ScreenBlockers.clearCovering(point: nil)
            if !cleared.isEmpty { recoveryNotes.append(ScreenBlockerPolicy.note(cleared)) }
        }
        do {
            var result: String
            do {
                result = try await executeInner(action, display: display, overlay: overlay, speed: speed)
            } catch where !(error is CancellationError) && retriesAfterClearingBlockers(action) {
                // Something on screen may have swallowed the step: look, clear it, and try once more.
                // A failed click only clears what covers its own point, so a dialog the agent is
                // working in stays open; any other step clears everything in the front app.
                let cleared: [ScreenBlocker]
                switch action {
                case .click(let x, let y, _, _), .scroll(let x, let y, _):
                    let b = CGDisplayBounds(display)
                    cleared = await ScreenBlockers.clearCovering(point: CGPoint(x: b.minX + b.width * CGFloat(x) / 1000,
                                                                                y: b.minY + b.height * CGFloat(y) / 1000))
                default:
                    cleared = await ScreenBlockers.clearAll()
                }
                guard !cleared.isEmpty else { throw error }
                recoveryNotes.append(ScreenBlockerPolicy.note(cleared))
                VoiceTelemetry.shared.record(stage: "recovery.retry", status: "ok", meta: [
                    "kind": action.kindName,
                    "cleared": ScreenBlockerPolicy.note(cleared),
                    "error": error.localizedDescription
                ])
                result = try await executeInner(action, display: display, overlay: overlay, speed: speed)
            }
            if !recoveryNotes.isEmpty {
                let note = recoveryNotes.joined(separator: "; ")
                result += " (First \(note), which was in the way.)"
            }
            VoiceTelemetry.shared.end(span, status: "ok", meta: [
                "kind": action.kindName,
                "speed": speed.rawValue
            ])
            return result
        } catch {
            VoiceTelemetry.shared.end(span, status: error is CancellationError ? "cancelled" : "error", meta: [
                "kind": action.kindName,
                "speed": speed.rawValue,
                "error": error.localizedDescription
            ])
            throw error
        }
    }

    /// What Anees cleared out of the way during the current step, for its result text.
    private static var recoveryNotes: [String] = []

    /// Steps that run with open menus and pop-ups closed first. Pointer and keyboard steps are left
    /// out because `postInput` checks them against their own target (a click inside an open menu
    /// is deliberate), as are overlay drawings, waits and questions, which touch no app.
    nonisolated static func clearsMenusBeforeRunning(_ action: AgentAction) -> Bool {
        switch action {
        case .click, .move, .drag, .scroll, .type, .key, .hotkey, .wait, .annotate, .drawCircle, .drawBox,
             .drawArrow, .drawSpotlight, .showText, .clearOverlay, .setOverlayStyle, .askUser, .done, .systemQuery:
            return false
        default:
            return true
        }
    }

    /// Steps that can safely run again after a menu or dialog swallowed them. Typing and drawing
    /// are left out, because a partial first attempt could repeat text or strokes.
    nonisolated static func retriesAfterClearingBlockers(_ action: AgentAction) -> Bool {
        switch action {
        case .click, .scroll, .hotkey, .officeAction, .officeQuery, .clearSpreadsheet, .selectTool,
             .windowAction, .systemQuery:
            return true
        default:
            return false
        }
    }

    /// Before pointer or shortcut input, closes a menu or dialog that would swallow it: a click
    /// outside an open menu only closes the menu, and a click outside a dialog does nothing.
    private static func clearBlockersBeforeInput(_ action: AgentAction, area: DesktopArea) async {
        let point: CGPoint?
        switch action {
        case .click(let x, let y, _, _), .scroll(let x, let y, _):
            guard let p = try? area.point(x: x, y: y) else { return }
            point = p
        case .drag(let fx, let fy, _, _):
            guard let p = try? area.point(x: fx, y: fy) else { return }
            point = p
        case .hotkey(let modifiers, _) where !modifiers.isEmpty:
            point = nil
        case .type:
            point = nil
        default:
            return
        }
        let cleared = await ScreenBlockers.clearCovering(point: point)
        if !cleared.isEmpty { recoveryNotes.append(ScreenBlockerPolicy.note(cleared)) }
    }

    private static func executeInner(_ action: AgentAction, display: CGDirectDisplayID, overlay: DesktopOverlay,
                                     speed: CopilotActionSpeed) async throws -> String {
        switch action {
        case .openURL(let url, let browser):
            try await openURL(url, browser: browser)
            return "Opened \(url.host ?? url.absoluteString)."
        case .openApp(let name):
            try await openApp(named: name)
            return "Opened \(name)."
        case .openFolder(let name):
            return try openFolder(named: name)
        case .organizeFolder(let folder, let categories):
            return try organizeFolder(named: folder, categories: categories)
        case .windowAction(let operation, let appName):
            return try await performWindowAction(operation: operation, appName: appName, display: display)
        case .systemControl(let category, let operation, let target, let value):
            return try await MacSystemController.executeControl(category: category, operation: operation, target: target, value: value, display: display)
        case .systemQuery(let topic):
            return try await MacSystemController.executeQuery(topic: topic, display: display)
        case .tileWindows(let targets, let count, let layout, let displayIndex, let swapIndices, let restore):
            return try await MacWindowTiler.execute(targets: targets, count: count, layout: layout, displayIndex: displayIndex, swapIndices: swapIndices, restore: restore, defaultDisplay: display)
        case .openSystemSetting(let pane, let targetApp, let settingQuery, let desiredState, let autoClose):
            return try await MacSystemSettingsNavigator.openAndNavigate(pane: pane, targetApp: targetApp, settingQuery: settingQuery, desiredState: desiredState, autoClose: autoClose)
        case .officeAction(let app, let op, let target, let params):
            let res = try await MacOfficeBridge.executeAction(app: app, op: op, target: target, params: params,
                                                              display: display, overlay: overlay, speed: speed)
            lastOfficeActionVerified = res.verified
            lastOfficeActionUsedAXFallback = (res.data["method"] == "ax_fallback")
            return res.summary
        case .officeQuery(let app, let topic, let target):
            lastOfficeActionVerified = true
            lastOfficeActionUsedAXFallback = false
            return try await MacOfficeBridge.executeQuery(app: app, topic: topic, target: target)
        case .drawDiagram(let title, let nodes, let edges, let browser):
            return try await openDrawIO(title: title, nodes: nodes, edges: edges, shapes: [], target: browser)
        case .drawShapes(let title, let shapes, let edges, let target):
            return try await openDrawIO(title: title, nodes: [], edges: edges, shapes: shapes, target: target)
        case .drawCanvasShapes(let shapes, let clearFirst, let tool):
            return try await executeCanvasShapes(shapes, clearFirst: clearFirst, tool: tool,
                                                 canvasBounds: currentPaintCanvasBounds,
                                                 labels: currentDesktopLabels,
                                                 display: display, overlay: overlay, speed: speed)
        case .selectTool(let name):
            return try await executeSelectTool(name: name, labels: currentDesktopLabels,
                                               display: display, overlay: overlay, speed: speed)
        case .createSpreadsheet(let title, let sheetName, let headers, let rows):
            return try await openExcel(title: title, sheetName: sheetName, headers: headers, rows: rows)
        case .clearSpreadsheet:
            let res = try await MacOfficeBridge.executeAction(app: "excel", op: "clear_all", target: nil, params: [:],
                                                              display: display, overlay: overlay, speed: speed)
            lastOfficeActionVerified = res.verified
            lastOfficeActionUsedAXFallback = (res.data["method"] == "ax_fallback")
            return res.summary
        case .wait(let ms):
            try await Task.sleep(for: .milliseconds(ms))
            return "Waited \(ms) ms."
        case .annotate(let x, let y, let style, let label):
            let point = CGPoint(x: Double(x) / 1000, y: Double(y) / 1000)
            try overlay.highlight(display: display, point: point, bounds: nil, style: style, label: label)
            return "Annotated \(label)."
        case .drawCircle(let x, let y, let radius, let colorHex, let label):
            let center = CGPoint(x: Double(x) / 1000, y: Double(y) / 1000)
            try overlay.drawCircle(display: display, center: center, radius: CGFloat(radius), colorHex: colorHex, label: label)
            return label.isEmpty ? "Drew circle overlay." : "Circled \(label)."
        case .drawBox(let x, let y, let width, let height, let colorHex, let label):
            let rect = CGRect(x: Double(x) / 1000, y: Double(y) / 1000, width: Double(width) / 1000, height: Double(height) / 1000)
            try overlay.drawBox(display: display, normalizedRect: rect, colorHex: colorHex, label: label)
            return label.isEmpty ? "Drew box overlay." : "Highlighted \(label)."
        case .drawArrow(let fromX, let fromY, let toX, let toY, let colorHex, let label):
            let to = CGPoint(x: Double(toX) / 1000, y: Double(toY) / 1000)
            let from: CGPoint
            if let fx = fromX, let fy = fromY {
                from = CGPoint(x: Double(fx) / 1000, y: Double(fy) / 1000)
            } else {
                let offsetX = to.x > 0.2 ? to.x - 0.08 : to.x + 0.08
                let offsetY = to.y > 0.2 ? to.y - 0.08 : to.y + 0.08
                from = CGPoint(x: offsetX, y: offsetY)
            }
            try overlay.drawArrow(display: display, from: from, to: to, colorHex: colorHex, label: label)
            return label.isEmpty ? "Drew arrow overlay." : "Pointed to \(label)."
        case .drawSpotlight(let x, let y, let width, let height, let label):
            let rect = CGRect(x: Double(x) / 1000, y: Double(y) / 1000, width: Double(width) / 1000, height: Double(height) / 1000)
            try overlay.drawSpotlight(display: display, normalizedRect: rect, label: label)
            return label.isEmpty ? "Spotlighted target area." : "Spotlighted \(label)."
        case .showText(let text, let x, let y, let backgroundHex, let textHex):
            let pt = CGPoint(x: Double(x) / 1000, y: Double(y) / 1000)
            overlay.showTextCard(display: display, text: text, at: pt, backgroundHex: backgroundHex, textHex: textHex)
            return text
        case .clearOverlay:
            overlay.clearOverlay()
            return "Cleared the overlay."
        case .setOverlayStyle(let bg, let fg, let accent):
            if let bg { overlay.settings.overlayStyle.cardBackgroundHex = bg }
            if let fg { overlay.settings.overlayStyle.cardTextHex = fg }
            if let accent { overlay.settings.overlayStyle.accentHex = accent }
            overlay.showTextCard(display: display, text: "Updated overlay card colors.", durationSeconds: 3)
            return "Updated overlay styling."
        case .askUser(let q): return q
        case .done(let summary): return summary
        case .copyPaste(let fx, let fy, let tx, let ty, let srcLabel, let dstLabel, let srcText):
            return try await executeCopyPaste(fromX: fx, fromY: fy, toX: tx, toY: ty,
                                              sourceLabel: srcLabel, targetLabel: dstLabel,
                                              sourceText: srcText, display: display,
                                              overlay: overlay, speed: speed)
        case .click, .move, .drag, .type, .key, .hotkey, .scroll:
            let note = try await postInput(action, display: display, overlay: overlay, speed: speed)
            if let note, !note.isEmpty {
                return "\(action.title) (\(note))"
            }
            return action.title
        }
    }

    private static func openDrawIO(title: String, nodes: [DiagramNode], edges: [DiagramEdge],
                                   shapes: [DiagramShape], target: String?) async throws -> String {
        let wantsBrowser = target.map { AgentStep.browserBundleIDs[$0.lowercased()] != nil } ?? false
        if !wantsBrowser, let drawioApp = findInstalledApp(named: "draw.io") {
            let fileURL = try DrawIOBuilder.writeFile(title: title, nodes: nodes, edges: edges, shapes: shapes)
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            let launched = try await NSWorkspace.shared.open([fileURL], withApplicationAt: drawioApp, configuration: config)
            launched.activate()
            for _ in 0..<30 where NSWorkspace.shared.frontmostApplication?.processIdentifier != launched.processIdentifier {
                try await Task.sleep(for: .milliseconds(80))
            }
            let count = shapes.isEmpty ? nodes.count : shapes.count
            let unit = shapes.isEmpty ? "components" : "shapes"
            return "Opened “\(title)” in draw.io with \(count) \(unit)."
        }
        guard let url = DrawIOBuilder.url(title: title, nodes: nodes, edges: edges, shapes: shapes) else {
            throw AgentIssue("Couldn’t encode the draw.io diagram URL.")
        }
        let browser = wantsBrowser ? target : "chrome"
        try await openURL(url, browser: browser)
        let count = shapes.isEmpty ? nodes.count : shapes.count
        let unit = shapes.isEmpty ? "components" : "shapes"
        return "Opened “\(title)” in draw.io with \(count) \(unit) and \(edges.count) connections."
    }

    private static func openExcel(title: String, sheetName: String, headers: [String], rows: [[String]]) async throws -> String {
        let fileURL = try ExcelBuilder.writeFile(title: title, sheetName: sheetName, headers: headers, rows: rows)
        let workspace = NSWorkspace.shared
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        if let excelApp = workspace.urlForApplication(withBundleIdentifier: "com.microsoft.Excel")
            ?? workspace.urlForApplication(withBundleIdentifier: "com.apple.iWork.Numbers") {
            let launched = try await workspace.open([fileURL], withApplicationAt: excelApp, configuration: config)
            launched.activate()
            for _ in 0..<30 where NSWorkspace.shared.frontmostApplication?.processIdentifier != launched.processIdentifier {
                try await Task.sleep(for: .milliseconds(80))
            }
            let appLabel = excelApp.deletingPathExtension().lastPathComponent
            return "Created “\(title)” in \(appLabel) with \(headers.count) columns and \(rows.count) rows."
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            workspace.open(fileURL, configuration: config) { _, error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume() }
            }
        }
        return "Created Excel template “\(title)” with \(headers.count) columns and \(rows.count) rows."
    }

    enum ExcelClearMenuOutcome: String, Equatable, Sendable {
        case pressedClearAll = "menu_clear_all"
        case pressedClearContents = "menu_clear_contents"
        case disabled = "menu_disabled"
        case notFound = "menu_not_found"
    }

    nonisolated static func isExcelEditMenuTitle(_ title: String) -> Bool {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return t == "edit" || t == "تحرير"
    }

    nonisolated static func isExcelClearMenuTitle(_ title: String) -> Bool {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return t == "clear" || t == "مسح"
    }

    nonisolated static func isExcelClearAllMenuTitle(_ title: String) -> Bool {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return t == "all" || t == "clear all" || t == "الكل" || t == "مسح الكل"
    }

    nonisolated static func isExcelClearContentsMenuTitle(_ title: String) -> Bool {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return t == "contents" || t == "clear contents" || t == "المحتويات" || t == "مسح المحتويات"
    }

    /// Invokes `Edit -> Clear -> All` on Microsoft Excel through its native macOS AX menu bar off the main actor.
    /// Unlike Forward Delete (which only clears cell values and leaves fills, borders, merged banners, and
    /// ListObject table structures intact), `Edit -> Clear -> All` removes values, formulas, fills, borders,
    /// merges, and selected Excel tables completely.
    private static func pressExcelClearAllMenuItem(for pid: pid_t) async -> ExcelClearMenuOutcome {
        await Task.detached(priority: .userInitiated) {
            guard AXIsProcessTrusted() else { return .notFound }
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
                return s.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            func isEnabled(_ el: AXUIElement) -> Bool {
                var ref: CFTypeRef?
                if AXUIElementCopyAttributeValue(el, kAXEnabledAttribute as CFString, &ref) == .success,
                   let flag = ref as? Bool {
                    return flag
                }
                return true
            }

            var barRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(appEl, kAXMenuBarAttribute as CFString, &barRef) == .success,
                  let barVal = barRef, CFGetTypeID(barVal) == AXUIElementGetTypeID() else { return .notFound }
            let menuBar = barVal as! AXUIElement

            guard let editMenuItem = children(menuBar).first(where: { isExcelEditMenuTitle(title($0)) }) else {
                return .notFound
            }
            var clearMenuItem: AXUIElement?
            for editSubmenu in children(editMenuItem) {
                if let hit = children(editSubmenu).first(where: { isExcelClearMenuTitle(title($0)) }) {
                    clearMenuItem = hit
                    break
                }
            }
            guard let clearItem = clearMenuItem else { return .notFound }
            if !isEnabled(clearItem) { return .disabled }

            var allItem: AXUIElement?
            var contentsItem: AXUIElement?
            for clearSubmenu in children(clearItem) {
                for leaf in children(clearSubmenu) {
                    let leafTitle = title(leaf)
                    if allItem == nil && isExcelClearAllMenuTitle(leafTitle) {
                        allItem = leaf
                    } else if contentsItem == nil && isExcelClearContentsMenuTitle(leafTitle) {
                        contentsItem = leaf
                    }
                }
            }
            if let allItem {
                guard isEnabled(allItem) else { return .disabled }
                let err = AXUIElementPerformAction(allItem, kAXPressAction as CFString)
                if err == .success || err == .cannotComplete { return .pressedClearAll }
            }
            if let contentsItem, isEnabled(contentsItem) {
                let err = AXUIElementPerformAction(contentsItem, kAXPressAction as CFString)
                if err == .success || err == .cannotComplete { return .pressedClearContents }
            }
            return .notFound
        }.value
    }

    private static func frontWindowRect(for pid: pid_t, display: CGDirectDisplayID) -> CGRect? {
        let displayBounds = CGDisplayBounds(display)
        guard displayBounds.width > 100, displayBounds.height > 100 else { return nil }
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }
        for info in list {
            guard let layer = info[kCGWindowLayer as String] as? Int, layer == 0,
                  let ownerPID = info[kCGWindowOwnerPID as String] as? pid_t, ownerPID == pid,
                  let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: boundsDict),
                  rect.width >= 200, rect.height >= 200 else { continue }
            let inter = rect.intersection(displayBounds)
            if !inter.isNull, inter.width >= 200, inter.height >= 200 {
                return inter
            }
        }
        return nil
    }

    /// Atomically clears the active Microsoft Excel worksheet via Accessibility (`Edit -> Clear -> All`)
    /// with grid-focus retry and `Fn+Delete` fallback when Automation TCC is unavailable.
    static func clearExcelSheetAX(display: CGDirectDisplayID, overlay: DesktopOverlay,
                                  speed: CopilotActionSpeed) async throws -> String {
        try await ensureTargetForeground(display: display, action: .clearSpreadsheet)
        if let front = NSWorkspace.shared.frontmostApplication,
           !(front.localizedName?.lowercased().contains("excel") ?? false),
           front.bundleIdentifier?.lowercased() != "com.microsoft.excel",
           let excel = NSWorkspace.shared.runningApplications.first(where: {
               !$0.isTerminated && (
                   $0.bundleIdentifier?.lowercased() == "com.microsoft.excel" ||
                   ($0.localizedName?.lowercased().contains("excel") ?? false)
               )
           }) {
            if excel.isHidden { excel.unhide() }
            excel.activate()
            for _ in 0..<20 where NSWorkspace.shared.frontmostApplication?.processIdentifier != excel.processIdentifier {
                try await Task.sleep(for: .milliseconds(40))
            }
            try await Task.sleep(for: .milliseconds(80))
        }

        let (pid, area) = try validateForeground(display: display)

        func selectEntireWorksheet() async throws {
            // Exit cell edit mode, Formula Bar, or Name Box if active.
            _ = try await postInput(.key(name: "escape"), display: display, overlay: overlay, speed: speed)
            try await Task.sleep(for: .milliseconds(45))
            // 3x Command+A guarantees full-sheet selection across all starting states:
            // empty cell (1x), styled range / merged banner (2x), and native Excel ListObject table (3x).
            for i in 0..<3 {
                _ = try await postInput(.hotkey(modifiers: ["command"], key: "a"), display: display, overlay: overlay, speed: speed)
                try await Task.sleep(for: .milliseconds(i < 2 ? 70 : 60))
            }
        }

        try await selectEntireWorksheet()
        var outcome = await pressExcelClearAllMenuItem(for: pid)
        var didGridRetry = false

        if outcome == .disabled {
            // Focus was likely on the Ribbon, Formula Bar, or sheet tab; click safely inside the worksheet grid and retry.
            didGridRetry = true
            _ = try await postInput(.key(name: "escape"), display: display, overlay: overlay, speed: speed)
            try await Task.sleep(for: .milliseconds(45))
            if let winRect = frontWindowRect(for: pid, display: display) {
                let targetX = winRect.minX + winRect.width * 0.35
                let targetY = winRect.minY + winRect.height * 0.55
                let normX = max(50, min(950, Int(((targetX - area.usable.minX) / max(1, area.usable.width) * 1000.0).rounded())))
                let normY = max(220, min(880, Int(((targetY - area.usable.minY) / max(1, area.usable.height) * 1000.0).rounded())))
                _ = try await postInput(.click(x: normX, y: normY, button: .left, clicks: 1), display: display, overlay: overlay, speed: speed)
                try await Task.sleep(for: .milliseconds(80))
            }
            try await selectEntireWorksheet()
            outcome = await pressExcelClearAllMenuItem(for: pid)
        }

        switch outcome {
        case .pressedClearAll:
            try await Task.sleep(for: .milliseconds(110))
            _ = try? await postInput(.key(name: "up"), display: display, overlay: overlay, speed: speed)
            VoiceTelemetry.shared.record(
                stage: "action.excel_clear",
                status: "ok",
                meta: ["method": didGridRetry ? "grid_retry_menu_clear_all" : "menu_clear_all"]
            )
            return "Cleared the active Excel sheet (contents, formatting, and tables)."
        case .pressedClearContents:
            try await Task.sleep(for: .milliseconds(110))
            _ = try? await postInput(.key(name: "up"), display: display, overlay: overlay, speed: speed)
            VoiceTelemetry.shared.record(
                stage: "action.excel_clear",
                status: "ok",
                meta: ["method": didGridRetry ? "grid_retry_menu_clear_contents" : "menu_clear_contents"]
            )
            return "Cleared table contents in Microsoft Excel."
        case .disabled, .notFound:
            _ = try await postInput(.key(name: "delete"), display: display, overlay: overlay, speed: speed)
            try await Task.sleep(for: .milliseconds(100))
            _ = try? await postInput(.key(name: "up"), display: display, overlay: overlay, speed: speed)
            VoiceTelemetry.shared.record(
                stage: "action.excel_clear",
                status: "fallback",
                meta: ["method": "forward_delete_fallback", "menu_outcome": outcome.rawValue]
            )
            return "Cleared table contents in Microsoft Excel."
        }
    }

    struct InstalledAppEntry: Equatable, Sendable {
        let name: String
        let stem: String
        let display: String
        let bundleName: String
        let splitStem: String
        let compactStem: String
        let compactDisplay: String
        let compactBundleName: String
        let url: URL

        nonisolated init(name: String, stem: String, display: String? = nil, bundleName: String? = nil, url: URL) {
            let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
            let stemLower = stem.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let dispLower = (display?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()).flatMap { $0.isEmpty ? nil : $0 } ?? stemLower
            let bndLower = (bundleName?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()).flatMap { $0.isEmpty ? nil : $0 } ?? stemLower
            self.name = trimmedName.isEmpty ? stem : trimmedName
            self.stem = stemLower
            self.display = dispLower
            self.bundleName = bndLower
            self.splitStem = AgentExecutor.splitCamelCase(stem)
            self.compactStem = AgentExecutor.compactAlphanumeric(stemLower)
            self.compactDisplay = AgentExecutor.compactAlphanumeric(dispLower)
            self.compactBundleName = AgentExecutor.compactAlphanumeric(bndLower)
            self.url = url
        }
    }

    nonisolated static func normalizeAppName(_ rawName: String) -> String {
        var name = rawName.trimmingCharacters(in: CharacterSet(charactersIn: " \t\n\r\"'“”.,!?"))
        let leading = #"(?i)^(?:the\s+|my\s+|an?\s+|opened\s+|open\s+|offline\s+|installed\s+|desktop\s+|local\s+|native\s+)+"#
        if let range = name.range(of: leading, options: .regularExpression) {
            name.removeSubrange(range)
        }
        let ofPrefix = #"(?i)^(?:application|app)\s+(?:of|called|named)\s+|^application\s+"#
        if let range = name.range(of: ofPrefix, options: .regularExpression) {
            name.removeSubrange(range)
        }
        let trailing = #"(?i)(?:\s+(?:application|app|desktop|offline|installed|local|program|website))+$"#
        if let range = name.range(of: trailing, options: .regularExpression) {
            name.removeSubrange(range)
        }
        return name.trimmingCharacters(in: CharacterSet(charactersIn: " \t\n\r\"'“”.,!?"))
    }

    /// Splits CamelCase, acronym boundaries, and punctuation separators into lowercase words
    /// (e.g. "ItsPaint" -> "its paint", "OneDrive" -> "one drive", "ChatGPT" -> "chat gpt",
    /// "zoom.us" -> "zoom us").
    nonisolated static func splitCamelCase(_ raw: String) -> String {
        var spaced = raw
            .replacingOccurrences(of: #"([a-z0-9])([A-Z])"#, with: "$1 $2", options: .regularExpression)
            .replacingOccurrences(of: #"([A-Z]+)([A-Z][a-z])"#, with: "$1 $2", options: .regularExpression)
            .replacingOccurrences(of: #"[^\p{L}\p{N}]+"#, with: " ", options: .regularExpression)
            .lowercased()
        spaced = spaced.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        return spaced.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Collapses a name to lowercase letters and digits only so space/apostrophe/punctuation
    /// differences ("ItsPaint", "its paint", "it's paint", "draw.io", "draw io") compare equal.
    nonisolated static func compactAlphanumeric(_ raw: String) -> String {
        let lower = raw.lowercased()
        var out = ""
        out.reserveCapacity(lower.count)
        for ch in lower where ch.isLetter || ch.isNumber {
            out.append(ch)
        }
        return out
    }

    /// Voicing- and vowel-normalized phonetic skeleton for catching English ASR confusions
    /// (e.g. "its bend" / "its bent" -> "ATSPNT" == "ItsPaint", "north vpn" -> "NRTFPN" == "NordVPN").
    nonisolated static func phoneticKey(_ raw: String) -> String {
        let s = compactAlphanumeric(raw)
        guard !s.isEmpty else { return "" }
        let chars = Array(s)
        var out = ""
        out.reserveCapacity(chars.count)
        let vowels: Set<Character> = ["a", "e", "i", "o", "u"]
        var i = 0
        while i < chars.count {
            let ch = chars[i]
            let next: Character? = (i + 1 < chars.count) ? chars[i + 1] : nil
            if i == 0 && vowels.contains(ch) {
                out.append("A")
                i += 1
                continue
            }
            if ch == "p" && next == "h" { out.append("F"); i += 2; continue }
            if ch == "c" && next == "k" { out.append("K"); i += 2; continue }
            if ch == "t" && next == "h" { out.append("T"); i += 2; continue }
            if ch == "s" && next == "h" { out.append("S"); i += 2; continue }
            if ch == "c" && next == "h" { out.append("C"); i += 2; continue }
            if ch == "w" && next == "h" { out.append("W"); i += 2; continue }
            if ch == "q" && next == "u" { out.append("K"); i += 2; continue }
            if ch == "k" && next == "n" && i == 0 { out.append("N"); i += 2; continue }
            if ch == "w" && next == "r" && i == 0 { out.append("R"); i += 2; continue }

            if vowels.contains(ch) || ch == "h" {
                i += 1
                continue
            }
            if ch == "c", let next, (next == "e" || next == "i" || next == "y") {
                out.append("S"); i += 1; continue
            }
            if ch == "g", let next, (next == "e" || next == "i" || next == "y") {
                out.append("J"); i += 1; continue
            }
            switch ch {
            case "p", "b": out.append("P")
            case "t", "d": out.append("T")
            case "k", "g", "c", "q": out.append("K")
            case "f", "v": out.append("F")
            case "s", "z": out.append("S")
            case "x": out.append("KS")
            case "j": out.append("J")
            case "m": out.append("M")
            case "n": out.append("N")
            case "l": out.append("L")
            case "r": out.append("R")
            case "w": out.append("W")
            case "y": out.append("Y")
            default:
                if ch.isNumber { out.append(ch) }
            }
            i += 1
        }
        var collapsed = ""
        collapsed.reserveCapacity(out.count)
        for ch in out where collapsed.last != ch {
            collapsed.append(ch)
        }
        return collapsed
    }

    nonisolated static func damerauLevenshtein(_ a: String, _ b: String) -> Int {
        let s = Array(a), t = Array(b)
        let n = s.count, m = t.count
        if n == 0 { return m }
        if m == 0 { return n }
        var dp = Array(repeating: Array(repeating: 0, count: m + 1), count: n + 1)
        for i in 0...n { dp[i][0] = i }
        for j in 0...m { dp[0][j] = j }
        for i in 1...n {
            for j in 1...m {
                let cost = (s[i - 1] == t[j - 1]) ? 0 : 1
                var best = min(dp[i - 1][j] + 1, min(dp[i][j - 1] + 1, dp[i - 1][j - 1] + cost))
                if i > 1 && j > 1 && s[i - 1] == t[j - 2] && s[i - 2] == t[j - 1] {
                    best = min(best, dp[i - 2][j - 2] + 1)
                }
                dp[i][j] = best
            }
        }
        return dp[n][m]
    }

    nonisolated static func weightedPhoneticDistance(_ a: String, _ b: String) -> Double {
        let s = Array(a), t = Array(b)
        let n = s.count, m = t.count
        if n == 0 { return Double(m) }
        if m == 0 { return Double(n) }
        let vowels: Set<Character> = ["a", "e", "i", "o", "u", "y"]
        func isVoicingPair(_ x: Character, _ y: Character) -> Bool {
            switch (x, y) {
            case ("p", "b"), ("b", "p"), ("t", "d"), ("d", "t"),
                 ("k", "g"), ("g", "k"), ("c", "k"), ("k", "c"),
                 ("c", "s"), ("s", "c"), ("f", "v"), ("v", "f"),
                 ("s", "z"), ("z", "s"), ("j", "g"), ("g", "j"):
                return true
            default:
                return false
            }
        }
        func insertDeleteCost(_ ch: Character) -> Double {
            if ch == "h" { return 0.35 }
            if vowels.contains(ch) { return 0.50 }
            return 1.0
        }
        func subCost(_ x: Character, _ y: Character) -> Double {
            if x == y { return 0.0 }
            if isVoicingPair(x, y) { return 0.35 }
            if vowels.contains(x) && vowels.contains(y) { return 0.40 }
            return 1.0
        }
        var dp = Array(repeating: Array(repeating: 0.0, count: m + 1), count: n + 1)
        for i in 1...n { dp[i][0] = dp[i - 1][0] + insertDeleteCost(s[i - 1]) }
        for j in 1...m { dp[0][j] = dp[0][j - 1] + insertDeleteCost(t[j - 1]) }
        for i in 1...n {
            for j in 1...m {
                var best = min(
                    dp[i - 1][j] + insertDeleteCost(s[i - 1]),
                    min(dp[i][j - 1] + insertDeleteCost(t[j - 1]),
                        dp[i - 1][j - 1] + subCost(s[i - 1], t[j - 1]))
                )
                if i > 1 && j > 1 && s[i - 1] == t[j - 2] && s[i - 2] == t[j - 1] {
                    best = min(best, dp[i - 2][j - 2] + 0.60)
                }
                dp[i][j] = best
            }
        }
        return dp[n][m]
    }

    nonisolated static func isBlockedAppQuery(_ rawName: String, allowFuzzy: Bool = false) -> Bool {
        let rawLower = rawName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let normalized = normalizeAppName(rawName).lowercased()
        if AgentStep.blockedAppNames.contains(rawLower) || AgentStep.blockedAppNames.contains(normalized) {
            return true
        }
        let compactRaw = compactAlphanumeric(rawLower)
        let compactNorm = compactAlphanumeric(normalized)
        for blocked in AgentStep.blockedAppNames {
            let compactBlocked = compactAlphanumeric(blocked)
            if (!compactRaw.isEmpty && compactRaw == compactBlocked) ||
               (!compactNorm.isEmpty && compactNorm == compactBlocked) {
                return true
            }
            if allowFuzzy && compactNorm.count >= 5 && compactBlocked.count >= 5 {
                let pQ = phoneticKey(compactNorm)
                let pB = phoneticKey(compactBlocked)
                let dist = damerauLevenshtein(compactNorm, compactBlocked)
                if (!pQ.isEmpty && pQ == pB && dist <= 3) || dist <= 1 {
                    return true
                }
            }
        }
        return false
    }

    private nonisolated static let genericPartialAppWords: Set<String> = [
        "app", "apps", "application", "desktop", "client", "player", "studio", "viewer",
        "portal", "helper", "agent", "manager", "service", "system", "store", "cloud",
        "pro", "box", "new", "open", "my", "the", "this", "that", "one", "time", "book",
        "home", "mail", "video", "image", "photo", "music", "movie", "window", "screen",
        "folder", "document", "message", "email", "letter", "button", "search", "result",
        "article", "browser", "website", "settings", "preferences"
    ]

    private nonisolated static let nonAppFuzzyStopWords: Set<String> = [
        "video", "videos", "short", "shorts", "result", "results", "link", "links",
        "article", "post", "item", "tab", "tabs", "page", "window", "file", "files",
        "folder", "document", "email", "emails", "mail", "message", "messages", "inbox",
        "button", "menu", "icon", "box", "field", "first", "second", "third", "fourth",
        "fifth", "next", "last", "previous", "this", "that", "new", "settings",
        "preferences", "screen", "search", "play", "watch", "click", "scroll", "auto"
    ]

    private nonisolated static let vendorPrefixes = [
        "microsoft ", "google ", "adobe ", "apple ", "aws ", "azure ", "vmware "
    ]

    private nonisolated(unsafe) static var cachedAppsLock = NSLock()
    private nonisolated(unsafe) static var cachedAppsTimestamp: TimeInterval = 0
    private nonisolated(unsafe) static var cachedApps: [InstalledAppEntry] = []

    private nonisolated static func installedAppIndex() -> [InstalledAppEntry] {
        let now = ProcessInfo.processInfo.systemUptime
        cachedAppsLock.lock()
        if !cachedApps.isEmpty && (now - cachedAppsTimestamp) < 60 {
            let copy = cachedApps
            cachedAppsLock.unlock()
            return copy
        }
        cachedAppsLock.unlock()

        let fm = FileManager.default
        let roots = [
            URL(fileURLWithPath: "/Applications"),
            URL(fileURLWithPath: "/System/Applications"),
            fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications")
        ]
        var found: [InstalledAppEntry] = []
        var seenPaths = Set<String>()

        func appendAppBundle(at item: URL) {
            let standardized = item.standardizedFileURL.path
            guard seenPaths.insert(standardized).inserted else { return }
            let rawStem = item.deletingPathExtension().lastPathComponent
            let bundle = Bundle(url: item)
            if let bundleID = bundle?.bundleIdentifier, AgentStep.blockedBundleIDs.contains(bundleID) { return }
            let rawDisplay = (bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let rawBundleName = (bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let entry = InstalledAppEntry(
                name: (rawDisplay?.isEmpty == false ? rawDisplay! : rawStem),
                stem: rawStem,
                display: rawDisplay,
                bundleName: rawBundleName,
                url: item
            )
            if isBlockedAppQuery(entry.stem) || isBlockedAppQuery(entry.display) || isBlockedAppQuery(entry.bundleName) {
                return
            }
            found.append(entry)
        }

        let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey]
        for root in roots {
            guard let items = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else { continue }
            for item in items {
                if item.pathExtension.lowercased() == "app" {
                    appendAppBundle(at: item)
                } else if let vals = try? item.resourceValues(forKeys: Set(keys)),
                          vals.isDirectory == true, vals.isPackage != true {
                    // Also index 1-level vendor subfolders (e.g. /Applications/Adobe Acrobat DC/*.app, /Applications/Utilities/*.app).
                    guard let subItems = try? fm.contentsOfDirectory(at: item, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { continue }
                    for sub in subItems where sub.pathExtension.lowercased() == "app" {
                        appendAppBundle(at: sub)
                    }
                }
            }
        }
        cachedAppsLock.lock()
        cachedApps = found
        cachedAppsTimestamp = now
        cachedAppsLock.unlock()
        return found
    }

    /// Pure, testable tiered matcher against an installed-app list:
    /// 1. Exact, CamelCase-split, and compact (space/apostrophe/punctuation-insensitive) match.
    /// 2. Word-boundary prefix, whole-word / contiguous word-slice, and distinctive substring match.
    /// 3. Optional phonetic + weighted-edit-distance fuzzy match (for ASR mishearings like
    ///    "its bend" / "its bent" -> `ItsPaint`), guarded by length, stop-word, blocklist, and uniqueness checks.
    nonisolated static func matchInstalledApp(named rawName: String,
                                              in entries: [InstalledAppEntry],
                                              allowFuzzy: Bool = false) -> InstalledAppEntry? {
        let normalized = normalizeAppName(rawName)
        let lower = normalized.lowercased()
        let compactQuery = compactAlphanumeric(lower)
        guard !lower.isEmpty, !compactQuery.isEmpty,
              !isBlockedAppQuery(rawName, allowFuzzy: allowFuzzy),
              !isBlockedAppQuery(normalized, allowFuzzy: allowFuzzy) else { return nil }

        func vendorStrippedVariants(_ entry: InstalledAppEntry) -> [String] {
            var variants: [String] = []
            for base in [entry.stem, entry.display, entry.bundleName] {
                for prefix in vendorPrefixes where base.hasPrefix(prefix) {
                    let rest = String(base.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !rest.isEmpty { variants.append(rest) }
                }
            }
            return variants
        }

        // Tier 1: Exact, CamelCase-split, or space/punctuation-insensitive compact match.
        for entry in entries {
            if entry.stem == lower || entry.display == lower || entry.bundleName == lower || entry.splitStem == lower {
                return entry
            }
            if compactQuery.count >= 3 &&
               (entry.compactStem == compactQuery || entry.compactDisplay == compactQuery || entry.compactBundleName == compactQuery) {
                return entry
            }
            for stripped in vendorStrippedVariants(entry) {
                if stripped == lower || (compactQuery.count >= 4 && compactAlphanumeric(stripped) == compactQuery) {
                    return entry
                }
            }
        }

        // Tier 2: Word-boundary prefix, whole-word / contiguous slice, or distinctive >=5-char substring match.
        let queryWords = splitCamelCase(lower).split(whereSeparator: \.isWhitespace).map(String.init)
        var bestWordPrefix: InstalledAppEntry?
        var bestWordMatch: InstalledAppEntry?

        func matchesWordBoundary(_ candidate: String) -> (prefix: Bool, contained: Bool) {
            if candidate == lower { return (true, true) }
            if candidate.hasPrefix(lower + " ") || candidate.hasPrefix(lower + "-") || candidate.hasPrefix(lower + ".") {
                return (true, true)
            }
            let candWords = candidate.split { !$0.isLetter && !$0.isNumber }.map(String.init)
            if queryWords.count == 1, let onlyWord = queryWords.first {
                if !genericPartialAppWords.contains(onlyWord) && candWords.contains(onlyWord) {
                    return (false, true)
                }
                if onlyWord.count >= 5 && !genericPartialAppWords.contains(onlyWord) && candidate.contains(onlyWord) {
                    return (false, true)
                }
            } else if queryWords.count >= 2 && candWords.count >= queryWords.count {
                for start in 0...(candWords.count - queryWords.count) {
                    if Array(candWords[start..<(start + queryWords.count)]) == queryWords {
                        return (start == 0, true)
                    }
                }
            }
            return (false, false)
        }

        for entry in entries {
            for cand in [entry.stem, entry.display, entry.bundleName, entry.splitStem] {
                let m = matchesWordBoundary(cand)
                if bestWordPrefix == nil && m.prefix { bestWordPrefix = entry }
                if bestWordMatch == nil && m.contained { bestWordMatch = entry }
            }
        }
        if let hit = bestWordPrefix ?? bestWordMatch {
            return hit
        }

        // Tier 3: Phonetic & typo-tolerant fuzzy match for ASR mishearings.
        guard allowFuzzy, compactQuery.count >= 5, queryWords.count <= 4 else { return nil }
        if queryWords.contains(where: { nonAppFuzzyStopWords.contains($0) }) { return nil }

        let pQuery = phoneticKey(compactQuery)
        guard !pQuery.isEmpty else { return nil }

        var scored: [(entry: InstalledAppEntry, score: Double)] = []
        for entry in entries {
            var compactCandidates = Set<String>([entry.compactStem, entry.compactDisplay, entry.compactBundleName])
            for stripped in vendorStrippedVariants(entry) {
                let c = compactAlphanumeric(stripped)
                if c.count >= 5 { compactCandidates.insert(c) }
            }
            var bestEntryScore: Double = -1
            for cand in compactCandidates where cand.count >= 5 {
                let minLen = min(compactQuery.count, cand.count)
                let maxLen = max(compactQuery.count, cand.count)
                if abs(compactQuery.count - cand.count) > max(2, minLen / 3) { continue }
                let pCand = phoneticKey(cand)
                guard !pCand.isEmpty else { continue }
                let wDist = weightedPhoneticDistance(compactQuery, cand)
                let sim = 1.0 - (wDist / Double(maxLen))
                let exactPhonetic = (pQuery == pCand && pQuery.count >= 4 && sim >= 0.72)
                if exactPhonetic {
                    bestEntryScore = max(bestEntryScore, sim + 0.08)
                    continue
                }
                let editDist = damerauLevenshtein(compactQuery, cand)
                let maxEdits = maxLen >= 7 ? 2 : 1
                let pDist = damerauLevenshtein(pQuery, pCand)
                if editDist <= maxEdits && pDist <= 1 && sim >= 0.78 && pQuery.first == pCand.first {
                    bestEntryScore = max(bestEntryScore, sim)
                }
            }
            if bestEntryScore > 0 {
                scored.append((entry: entry, score: bestEntryScore))
            }
        }
        guard !scored.isEmpty else { return nil }
        scored.sort { $0.score > $1.score }
        if scored.count >= 2 && (scored[0].score - scored[1].score) < 0.06 &&
           scored[0].entry.url != scored[1].entry.url {
            return nil
        }
        return scored[0].entry
    }

    nonisolated static func resolveInstalledApp(named rawName: String, allowFuzzy: Bool = false) -> InstalledAppEntry? {
        let normalized = normalizeAppName(rawName)
        let lower = normalized.lowercased()
        let compactQuery = compactAlphanumeric(lower)
        guard !lower.isEmpty,
              !isBlockedAppQuery(rawName, allowFuzzy: allowFuzzy),
              !isBlockedAppQuery(normalized, allowFuzzy: allowFuzzy) else { return nil }
        let workspace = NSWorkspace.shared
        let aliasBundleID = AgentStep.appBundleAliases[lower]
            ?? AgentStep.appBundleAliases[compactQuery]
            ?? AgentStep.browserBundleIDs[lower]
            ?? AgentStep.browserBundleIDs[compactQuery]
            ?? VoiceAction.applications[lower]?.id
            ?? VoiceAction.applications[compactQuery]?.id
        if let bundleID = aliasBundleID,
           !AgentStep.blockedBundleIDs.contains(bundleID),
           let url = workspace.urlForApplication(withBundleIdentifier: bundleID) {
            let rawStem = url.deletingPathExtension().lastPathComponent
            let bundle = Bundle(url: url)
            let rawDisplay = (bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let rawBundleName = (bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return InstalledAppEntry(
                name: (rawDisplay?.isEmpty == false ? rawDisplay! : rawStem),
                stem: rawStem,
                display: rawDisplay,
                bundleName: rawBundleName,
                url: url
            )
        }
        return matchInstalledApp(named: normalized, in: installedAppIndex(), allowFuzzy: allowFuzzy)
    }

    nonisolated static func resolveInstalledAppName(named rawName: String, allowFuzzy: Bool = false) -> String? {
        resolveInstalledApp(named: rawName, allowFuzzy: allowFuzzy)?.name
    }

    nonisolated static func findInstalledApp(named rawName: String, allowFuzzy: Bool = false) -> URL? {
        resolveInstalledApp(named: rawName, allowFuzzy: allowFuzzy)?.url
    }

    /// Extracts an installed-app match from a compound goal (e.g. "Open its bent and draw a triangle")
    /// so the agent loop prompt can give Qwen the exact installed app name on step 1.
    nonisolated static func resolveInstalledAppHint(inGoal goal: String) -> String? {
        let trimmed = goal.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 220 else { return nil }
        let pattern = #"(?i)\b(?:open|launch|start|switch\s+to|bring\s+up|focus)\s+(?:the\s+|my\s+)?([a-z0-9][a-z0-9 .'\-]{1,40}?)(?:\s+(?:and|then|to|in|on|with|for)\b|[.,!?]|$)"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
              let range = Range(match.range(at: 1), in: trimmed) else { return nil }
        let candidate = String(trimmed[range]).trimmingCharacters(in: .whitespacesAndNewlines)
        let norm = normalizeAppName(candidate)
        guard !norm.isEmpty, norm.split(whereSeparator: \.isWhitespace).count <= 4 else { return nil }
        return resolveInstalledAppName(named: norm, allowFuzzy: true)
    }

    static func visibleApp(at point: CGPoint? = nil) -> NSRunningApplication? {
        let myPID = getpid()
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }
        var fallback: NSRunningApplication?
        for info in list {
            guard let layer = info[kCGWindowLayer as String] as? Int, layer == 0,
                  let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid > 0, pid != myPID,
                  let app = NSRunningApplication(processIdentifier: pid),
                  app.activationPolicy == .regular, !app.isTerminated else { continue }
            if fallback == nil { fallback = app }
            if let point, let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
               let rect = CGRect(dictionaryRepresentation: boundsDict),
               rect.width >= 24, rect.height >= 24, rect.contains(point) {
                return app
            }
        }
        return fallback
    }

    static func openRegularAppNames() -> [String] {
        let myPID = getpid()
        var names = [String]()
        var seen = Set<pid_t>()
        if let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] {
            for info in list {
                guard let layer = info[kCGWindowLayer as String] as? Int, layer == 0,
                      let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid > 0, pid != myPID,
                      !seen.contains(pid),
                      let app = NSRunningApplication(processIdentifier: pid),
                      app.activationPolicy == .regular, !app.isTerminated else { continue }
                if let bid = app.bundleIdentifier, AgentStep.blockedBundleIDs.contains(bid) { continue }
                if let name = app.localizedName, !AgentStep.blockedAppNames.contains(name.lowercased()) {
                    seen.insert(pid)
                    names.append(name)
                }
            }
        }
        return names
    }

    private static func openURL(_ url: URL, browser: String?) async throws {
        let workspace = NSWorkspace.shared
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        if let browser, let bundleID = AgentStep.browserBundleIDs[browser.lowercased()],
           let appURL = workspace.urlForApplication(withBundleIdentifier: bundleID) {
            let launched = try await workspace.open([url], withApplicationAt: appURL, configuration: config)
            launched.activate()
            for _ in 0..<25 where NSWorkspace.shared.frontmostApplication?.processIdentifier != launched.processIdentifier {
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

    /// Pure testable check over a `CGWindowListCopyWindowInfo` snapshot for whether `pid`
    /// currently has at least one visible, normal-layer window on the active display/Space.
    nonisolated static func hasVisibleOnScreenWindow(inWindowList list: [[String: Any]], pid: pid_t) -> Bool {
        guard pid > 0 else { return false }
        for info in list {
            guard let ownerPID = info[kCGWindowOwnerPID as String] as? pid_t, ownerPID == pid,
                  let layer = info[kCGWindowLayer as String] as? Int, layer == 0 else { continue }
            if let alpha = info[kCGWindowAlpha as String] as? Double, alpha <= 0.01 { continue }
            guard let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: boundsDict),
                  rect.width >= 60, rect.height >= 60 else { continue }
            return true
        }
        return false
    }

    private nonisolated static func hasVisibleOnScreenWindowSync(pid: pid_t) -> Bool {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return false
        }
        return hasVisibleOnScreenWindow(inWindowList: list, pid: pid)
    }

    private static func hasVisibleOnScreenWindow(pid: pid_t) async -> Bool {
        await Task.detached(priority: .userInitiated) {
            hasVisibleOnScreenWindowSync(pid: pid)
        }.value
    }

    private static func waitForVisibleWindow(pid: pid_t, attempts: Int, stepMs: Int = 50) async throws -> Bool {
        for _ in 0..<attempts {
            if await hasVisibleOnScreenWindow(pid: pid) { return true }
            try await Task.sleep(for: .milliseconds(stepMs))
        }
        return await hasVisibleOnScreenWindow(pid: pid)
    }

    nonisolated static func isNewWindowMenuTitle(_ raw: String) -> Bool {
        let cleaned = raw
            .trimmingCharacters(in: CharacterSet(charactersIn: " \t\n\r.…"))
            .lowercased()
        let allowed: Set<String> = [
            "new", "new document", "new window", "new drawing", "new canvas",
            "new file", "new blank document", "new untitled", "new image", "new sketch"
        ]
        return allowed.contains(cleaned)
    }

    /// Unminimizes Dock-minimized windows or raises existing AX windows for `pid` off the main actor.
    private static func restoreAndRaiseAXWindows(for pid: pid_t) async -> Bool {
        await Task.detached(priority: .userInitiated) {
            guard AXIsProcessTrusted() else { return false }
            let appEl = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(appEl, 0.2)
            var winsRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(appEl, kAXWindowsAttribute as CFString, &winsRef) == .success,
                  let windows = winsRef as? [AXUIElement], !windows.isEmpty else {
                return false
            }
            var touched = false
            for win in windows {
                var minRef: CFTypeRef?
                let isMin = AXUIElementCopyAttributeValue(win, kAXMinimizedAttribute as CFString, &minRef) == .success &&
                    (minRef as? Bool) == true
                if isMin {
                    _ = AXUIElementSetAttributeValue(win, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
                    _ = AXUIElementSetAttributeValue(win, kAXMainAttribute as CFString, kCFBooleanTrue)
                    _ = AXUIElementPerformAction(win, kAXRaiseAction as CFString)
                    touched = true
                }
            }
            if !touched, let first = windows.first {
                _ = AXUIElementSetAttributeValue(first, kAXMainAttribute as CFString, kCFBooleanTrue)
                _ = AXUIElementPerformAction(first, kAXRaiseAction as CFString)
                touched = true
            }
            return touched
        }.value
    }

    /// Triggers macOS LaunchServices reopen (`kAEReopenApplication` / Dock-click behavior)
    /// without shell interpolation, switching Spaces or prompting document apps to open a window.
    private static func reopenViaLaunchServices(appURL: URL) async {
        let path = appURL.path
        await Task.detached(priority: .userInitiated) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            process.arguments = [path]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try? process.run()
            process.waitUntilExit()
        }.value
    }

    /// Attempts `File -> New` (or `New Document` / `New Window`) through the app's AX menu bar off the main actor.
    private static func pressFileNewMenuItem(for pid: pid_t) async -> Bool {
        await Task.detached(priority: .userInitiated) {
            guard AXIsProcessTrusted() else { return false }
            let appEl = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(appEl, 0.2)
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
                return s.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            var barRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(appEl, kAXMenuBarAttribute as CFString, &barRef) == .success,
                  let barVal = barRef, CFGetTypeID(barVal) == AXUIElementGetTypeID() else { return false }
            let menuBar = barVal as! AXUIElement
            let fileMenuItem = children(menuBar).first {
                let t = title($0).lowercased()
                return t == "file" || t == "ملف"
            }
            guard let fileMenuItem else { return false }
            for submenu in children(fileMenuItem) {
                for item in children(submenu) {
                    let itemTitle = title(item)
                    guard isNewWindowMenuTitle(itemTitle) else { continue }
                    var enabledRef: CFTypeRef?
                    if AXUIElementCopyAttributeValue(item, kAXEnabledAttribute as CFString, &enabledRef) == .success,
                       (enabledRef as? Bool) == false {
                        continue
                    }
                    if AXUIElementPerformAction(item, kAXPressAction as CFString) == .success {
                        return true
                    }
                }
            }
            return false
        }.value
    }

    static func openApp(named rawName: String) async throws {
        let normalized = normalizeAppName(rawName)
        let lower = normalized.lowercased()
        let compactQuery = compactAlphanumeric(lower)
        guard !lower.isEmpty,
              !isBlockedAppQuery(rawName, allowFuzzy: true),
              !isBlockedAppQuery(normalized, allowFuzzy: true) else {
            throw AgentIssue("Blocked opening protected app \(rawName).")
        }
        if let targetURL = findInstalledApp(named: normalized, allowFuzzy: false)
            ?? findInstalledApp(named: normalized, allowFuzzy: true)
            ?? findRunningApp(named: normalized)?.bundleURL {
            if let bundleID = Bundle(url: targetURL)?.bundleIdentifier,
               AgentStep.blockedBundleIDs.contains(bundleID) {
                throw AgentIssue("Blocked opening protected app \(rawName).")
            }
            let targetBundleID = Bundle(url: targetURL)?.bundleIdentifier
            let wasAlreadyRunning = NSWorkspace.shared.runningApplications.contains { running in
                !running.isTerminated && (
                    (targetBundleID != nil && running.bundleIdentifier == targetBundleID) ||
                    running.bundleURL?.standardizedFileURL == targetURL.standardizedFileURL
                )
            }
            let workspace = NSWorkspace.shared
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            config.hides = false
            config.hidesOthers = false
            let launched = try await workspace.openApplication(at: targetURL, configuration: config)
            let pid = launched.processIdentifier
            let displayName = launched.localizedName ?? targetURL.deletingPathExtension().lastPathComponent
            if launched.isHidden { launched.unhide() }
            launched.activate()
            for _ in 0..<30 where NSWorkspace.shared.frontmostApplication?.processIdentifier != pid {
                try await Task.sleep(for: .milliseconds(80))
            }

            // Cold launches can take a moment after becoming frontmost to map their initial window.
            let initialWaitAttempts = wasAlreadyRunning ? 4 : 24
            var visible = try await waitForVisibleWindow(pid: pid, attempts: initialWaitAttempts, stepMs: 50)
            var recoveryStage = "direct"

            // Recovery 1: unminimize Dock-minimized windows or raise existing AX windows.
            if !visible, await restoreAndRaiseAXWindows(for: pid) {
                if launched.isHidden { launched.unhide() }
                launched.activate()
                visible = try await waitForVisibleWindow(pid: pid, attempts: 14, stepMs: 50)
                if visible { recoveryStage = "ax_restore" }
            }

            // Recovery 2: LaunchServices reopen (`rapp` / Dock-click behavior) to switch Spaces
            // or trigger `applicationShouldHandleReopen:hasVisibleWindows:` on document apps.
            if !visible {
                await reopenViaLaunchServices(appURL: targetURL)
                if launched.isHidden { launched.unhide() }
                launched.activate()
                visible = try await waitForVisibleWindow(pid: pid, attempts: 20, stepMs: 50)
                if visible { recoveryStage = "launchservices_reopen" }
            }

            // Recovery 3: for regular apps still running with 0 windows (e.g. NSDocument apps after
            // closing the last document), trigger File -> New or Cmd+N while the app is frontmost.
            if !visible, launched.activationPolicy == .regular, AXIsProcessTrusted() {
                if launched.isHidden { launched.unhide() }
                launched.activate()
                for _ in 0..<15 where NSWorkspace.shared.frontmostApplication?.processIdentifier != pid {
                    try await Task.sleep(for: .milliseconds(40))
                }
                if NSWorkspace.shared.frontmostApplication?.processIdentifier == pid {
                    if await pressFileNewMenuItem(for: pid) {
                        visible = try await waitForVisibleWindow(pid: pid, attempts: 20, stepMs: 50)
                        if visible { recoveryStage = "menu_file_new" }
                    }
                    if !visible, let source = CGEventSource(stateID: .hidSystemState),
                       let down = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_N), keyDown: true),
                       let up = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_N), keyDown: false) {
                        down.flags = .maskCommand
                        up.flags = .maskCommand
                        GlobalSafetyMonitor.shared.markSyntheticKeyboard()
                        down.post(tap: .cghidEventTap)
                        up.post(tap: .cghidEventTap)
                        visible = try await waitForVisibleWindow(pid: pid, attempts: 20, stepMs: 50)
                        if visible { recoveryStage = "cmd_n" }
                    }
                }
            }

            VoiceTelemetry.shared.record(
                stage: "action.open_app_window",
                status: visible ? "ok" : "miss",
                meta: [
                    "app": displayName,
                    "already_running": wasAlreadyRunning ? "true" : "false",
                    "window_visible": visible ? "true" : "false",
                    "recovery": recoveryStage
                ]
            )
            if launched.activationPolicy == .regular && !visible {
                throw AgentIssue("\(displayName) is running, but no visible window appeared on this screen. Check the Dock or another desktop Space.")
            }
            return
        }
        if lower == "draw.io" || compactQuery == "drawio" || lower == "diagrams.net" {
            if let url = URL(string: "https://app.diagrams.net/?splash=0") {
                try await openURL(url, browser: "chrome")
                return
            }
        }
        throw AgentIssue("I couldn’t find \(rawName) installed on this Mac.")
    }

    /// If Anees itself is frontmost (because the user spoke from or clicked
    /// the Voice window while another app is visible behind the excluded Anees
    /// window), bring that non-blocked visible target app forward first.
    private static func ensureTargetForeground(display: CGDirectDisplayID, action: AgentAction) async throws {
        if let front = NSWorkspace.shared.frontmostApplication,
           front.isActive, front.activationPolicy == .regular,
           front.processIdentifier > 0, front.processIdentifier != getpid() {
            return
        }
        var targetPoint: CGPoint?
        if display == CGMainDisplayID(), let screen = NSScreen.screens.first,
           (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == display,
           let area = try? DesktopArea(bounds: CGDisplayBounds(display), frame: screen.frame, visible: screen.visibleFrame) {
            switch action {
            case .click(let x, let y, _, _), .move(let x, let y), .scroll(let x, let y, _):
                targetPoint = try? area.point(x: x, y: y)
            case .drag(let fx, let fy, _, _):
                targetPoint = try? area.point(x: fx, y: fy)
            case .copyPaste(let fx, let fy, let tx, let ty, _, _, _):
                if let fx, let fy { targetPoint = try? area.point(x: fx, y: fy) }
                else if let tx, let ty { targetPoint = try? area.point(x: tx, y: ty) }
            default:
                break
            }
        }
        guard let candidate = visibleApp(at: targetPoint) else { return }
        if let id = candidate.bundleIdentifier, AgentStep.blockedBundleIDs.contains(id) {
            throw AgentIssue("Paused: \(candidate.localizedName ?? id) is protected from autonomous input.")
        }
        if let name = candidate.localizedName, AgentStep.blockedAppNames.contains(name.lowercased()) {
            throw AgentIssue("Paused: \(name) is protected from autonomous input.")
        }
        candidate.activate()
        for _ in 0..<20 where NSWorkspace.shared.frontmostApplication?.processIdentifier != candidate.processIdentifier {
            try await Task.sleep(for: .milliseconds(40))
        }
        try await Task.sleep(for: .milliseconds(80))
    }

    private static func validateForeground(display: CGDirectDisplayID) throws -> (pid: pid_t, area: DesktopArea) {
        try Task.checkCancellation()
        if let message = DesktopAccess.issueMessage() {
            throw AgentIssue(message)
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

    /// Pure smooth cubic ease-in-out trajectory for visible mouse control,
    /// parameterized by the user's configured Action Speed profile.
    nonisolated static func mouseTrajectory(from start: CGPoint, to end: CGPoint,
                                            speed: CopilotActionSpeed = .balanced) -> [CGPoint] {
        let distance = hypot(end.x - start.x, end.y - start.y)
        guard distance >= 2 else { return [end] }
        let steps = max(speed.minMoveSteps, min(speed.maxMoveSteps, Int((distance / speed.movePixelsPerStep).rounded())))
        return (1...steps).map { i in
            let u = CGFloat(i) / CGFloat(steps)
            let eased = u * u * (3 - 2 * u)
            return CGPoint(x: start.x + (end.x - start.x) * eased,
                           y: start.y + (end.y - start.y) * eased)
        }
    }

    /// Fast linear stroke trajectory for paint/canvas drawing: paint apps connect straight
    /// lines between drag events, so 4–12 evenly spaced points produce crisp edges in ~100 ms.
    nonisolated static func paintStrokeTrajectory(from start: CGPoint, to end: CGPoint,
                                                  speed: CopilotActionSpeed = .balanced) -> [CGPoint] {
        let distance = hypot(end.x - start.x, end.y - start.y)
        guard distance >= 2 else { return [end] }
        let maxSteps: Int
        let pxPerStep: CGFloat
        switch speed {
        case .deliberate: maxSteps = 14; pxPerStep = 28
        case .balanced: maxSteps = 10; pxPerStep = 40
        case .fast: maxSteps = 6; pxPerStep = 65
        }
        let steps = max(4, min(maxSteps, Int((distance / pxPerStep).rounded())))
        return (1...steps).map { i in
            let u = CGFloat(i) / CGFloat(steps)
            return CGPoint(x: start.x + (end.x - start.x) * u,
                           y: start.y + (end.y - start.y) * u)
        }
    }

    private static func strokeStepDelayMs(for speed: CopilotActionSpeed) -> Int {
        switch speed {
        case .deliberate: return 10
        case .balanced: return 6
        case .fast: return 3
        }
    }

    private static func performFastPaintStroke(from start: CGPoint, to end: CGPoint,
                                               source: CGEventSource, display: CGDirectDisplayID,
                                               overlay: DesktopOverlay, label: String,
                                               speed: CopilotActionSpeed,
                                               moveBeforeDown: Bool = true) async throws {
        if moveBeforeDown {
            GlobalSafetyMonitor.shared.markSyntheticMouse(at: start)
            CGWarpMouseCursorPosition(start)
            CGEvent.plainMouse(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: start, mouseButton: .left)?
                .post(tap: .cghidEventTap)
            overlay.showLiveCursor(display: display, quartzPoint: start, clicking: false, label: label)
            try await Task.sleep(for: .milliseconds(min(20, max(8, speed.clickSettleMs / 2))))
        }
        _ = try validateForeground(display: display)
        GlobalSafetyMonitor.shared.markSyntheticMouse(at: start)
        guard let down = CGEvent.plainMouse(mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: start, mouseButton: .left) else {
            throw AgentIssue("Couldn’t start stroke.")
        }
        overlay.showLiveCursor(display: display, quartzPoint: start, clicking: true, label: label)
        down.post(tap: .cghidEventTap)
        var currentPos = start
        defer {
            GlobalSafetyMonitor.shared.markSyntheticMouse(at: currentPos)
            CGEvent.plainMouse(mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: currentPos, mouseButton: .left)?
                .post(tap: .cghidEventTap)
            overlay.showLiveCursor(display: display, quartzPoint: currentPos, clicking: false, label: label)
        }
        let points = paintStrokeTrajectory(from: start, to: end, speed: speed)
        let delayMs = strokeStepDelayMs(for: speed)
        for (idx, p) in points.enumerated() {
            try Task.checkCancellation()
            try await Task.sleep(for: .milliseconds(delayMs))
            currentPos = p
            GlobalSafetyMonitor.shared.markSyntheticMouse(at: p)
            CGWarpMouseCursorPosition(p)
            CGEvent.plainMouse(mouseEventSource: source, mouseType: .leftMouseDragged, mouseCursorPosition: p, mouseButton: .left)?
                .post(tap: .cghidEventTap)
            if idx % 4 == 0 || idx == points.count - 1 {
                overlay.showLiveCursor(display: display, quartzPoint: p, clicking: true, label: label)
            }
        }
        try await Task.sleep(for: .milliseconds(12))
    }

    /// Executes a smooth continuous freehand stroke through an ordered polyline (for Pencil/Brush tools):
    /// holds `leftMouseDown` across all curve/polygon vertices so curved drawings like flowers, clouds,
    /// hearts, and SVG paths render smoothly and ~5x faster than segment-by-segment drags.
    private static func performContinuousPolylineStroke(_ points: [CGPoint],
                                                        source: CGEventSource, display: CGDirectDisplayID,
                                                        overlay: DesktopOverlay, label: String,
                                                        speed: CopilotActionSpeed) async throws {
        guard let first = points.first, points.count >= 2 else { return }
        GlobalSafetyMonitor.shared.markSyntheticMouse(at: first)
        CGWarpMouseCursorPosition(first)
        CGEvent.plainMouse(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: first, mouseButton: .left)?
            .post(tap: .cghidEventTap)
        overlay.showLiveCursor(display: display, quartzPoint: first, clicking: false, label: label)
        try await Task.sleep(for: .milliseconds(min(18, max(8, speed.clickSettleMs / 2))))

        _ = try validateForeground(display: display)
        GlobalSafetyMonitor.shared.markSyntheticMouse(at: first)
        guard let down = CGEvent.plainMouse(mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: first, mouseButton: .left) else {
            throw AgentIssue("Couldn’t start stroke.")
        }
        overlay.showLiveCursor(display: display, quartzPoint: first, clicking: true, label: label)
        down.post(tap: .cghidEventTap)
        var currentPos = first
        defer {
            GlobalSafetyMonitor.shared.markSyntheticMouse(at: currentPos)
            CGEvent.plainMouse(mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: currentPos, mouseButton: .left)?
                .post(tap: .cghidEventTap)
            overlay.showLiveCursor(display: display, quartzPoint: currentPos, clicking: false, label: label)
        }

        let baseDelayMs = max(3, min(6, strokeStepDelayMs(for: speed)))
        var emitted = 0
        for i in 1..<points.count {
            try Task.checkCancellation()
            let segStart = points[i - 1]
            let segEnd = points[i]
            let dist = hypot(segEnd.x - segStart.x, segEnd.y - segStart.y)
            guard dist >= 1.5 else { continue }
            let substeps: [CGPoint] = dist > 48
                ? paintStrokeTrajectory(from: segStart, to: segEnd, speed: speed)
                : [segEnd]
            for p in substeps {
                try Task.checkCancellation()
                try await Task.sleep(for: .milliseconds(baseDelayMs))
                currentPos = p
                GlobalSafetyMonitor.shared.markSyntheticMouse(at: p)
                CGWarpMouseCursorPosition(p)
                CGEvent.plainMouse(mouseEventSource: source, mouseType: .leftMouseDragged, mouseCursorPosition: p, mouseButton: .left)?
                    .post(tap: .cghidEventTap)
                emitted += 1
                if emitted % 5 == 0 {
                    overlay.showLiveCursor(display: display, quartzPoint: p, clicking: true, label: label)
                }
            }
            if dist > 48 {
                // Brief corner settle on long straight edges so sharp polygon tips stay crisp.
                try await Task.sleep(for: .milliseconds(10))
            }
        }
        try await Task.sleep(for: .milliseconds(12))
    }

    private static func executeSelectTool(name: String, labels: [DesktopLabel],
                                          display: CGDirectDisplayID, overlay: DesktopOverlay,
                                          speed: CopilotActionSpeed) async throws -> String {
        let effectiveLabels: [DesktopLabel] = {
            if !labels.isEmpty { return labels }
            if let target = DesktopAccessibility.currentTarget(for: display) {
                return DesktopAccessibility.read(target: target)
            }
            return []
        }()
        guard let match = PaintToolResolver.resolve(tool: name, in: effectiveLabels, windowBounds: currentPaintWindowBounds) else {
            throw AgentIssue("Couldn’t find a “\(name)” tool in the paint toolbar.")
        }
        if !currentPaintToolStale && match.alreadySelected {
            currentPaintActiveTool = match.canonical
            return "Tool \(match.canonical) is already selected."
        }
        _ = try await postInput(.click(x: match.label.x, y: match.label.y, button: .left, clicks: 1),
                                display: display, overlay: overlay, speed: speed)
        currentPaintToolStale = false
        currentPaintActiveTool = match.canonical
        return "Selected \(match.canonical) tool (\(match.label.text))."
    }

    private static func executeCanvasShapes(_ shapes: [CanvasShape], clearFirst: Bool, tool: String?,
                                            canvasBounds: DesktopChange.PaintCanvasBounds,
                                            labels: [DesktopLabel],
                                            display: CGDirectDisplayID, overlay: DesktopOverlay,
                                            speed: CopilotActionSpeed) async throws -> String {
        try await ensureTargetForeground(display: display, action: .drawCanvasShapes(shapes: shapes, clearFirst: clearFirst, tool: tool))
        let (_, area) = try validateForeground(display: display)
        guard let source = CGEventSource(stateID: .hidSystemState) else {
            throw AgentIssue("Couldn’t create input event source.")
        }
        source.localEventsSuppressionInterval = 0

        if clearFirst {
            _ = try await postInput(.hotkey(modifiers: ["command"], key: "a"), display: display, overlay: overlay, speed: speed)
            try await Task.sleep(for: .milliseconds(60))
            _ = try await postInput(.key(name: "backspace"), display: display, overlay: overlay, speed: speed)
            try await Task.sleep(for: .milliseconds(180))
            // Command+A switches paint apps (e.g. ItsPaint) to the Select tool; invalidate stale tool state.
            currentPaintActiveTool = nil
            currentPaintToolStale = true
        }

        let effectiveLabels: [DesktopLabel] = {
            if !labels.isEmpty { return labels }
            if let target = DesktopAccessibility.currentTarget(for: display) {
                return DesktopAccessibility.read(target: target)
            }
            return []
        }()

        let hasCurves = shapes.contains(where: \.prefersContinuousStroke)
        let forceClick = clearFirst || currentPaintToolStale
        var effectiveTool = currentPaintActiveTool
        if let selection = PaintToolResolver.resolveDrawingTool(
            requestedTool: tool,
            hasCurves: hasCurves,
            forceClick: forceClick,
            in: effectiveLabels,
            windowBounds: currentPaintWindowBounds
        ) {
            if selection.needsClick {
                _ = try await postInput(.click(x: selection.label.x, y: selection.label.y, button: .left, clicks: 1),
                                        display: display, overlay: overlay, speed: speed)
                try await Task.sleep(for: .milliseconds(80))
            }
            effectiveTool = selection.canonical
            currentPaintActiveTool = selection.canonical
            currentPaintToolStale = false
            VoiceTelemetry.shared.record(
                stage: "action.paint_tool",
                status: "ok",
                meta: [
                    "requested": tool ?? "auto",
                    "resolved": selection.canonical,
                    "label": selection.label.text,
                    "clicked": selection.needsClick ? "true" : "false",
                    "clear_first": clearFirst ? "true" : "false"
                ]
            )
        } else {
            VoiceTelemetry.shared.record(
                stage: "action.paint_tool",
                status: "miss",
                meta: [
                    "requested": tool ?? "auto",
                    "labels": "\(effectiveLabels.count)",
                    "clear_first": clearFirst ? "true" : "false"
                ]
            )
        }
        let useContinuous = (effectiveTool != "line")

        var totalStrokes = 0
        for (shapeIdx, shape) in shapes.enumerated() {
            try Task.checkCancellation()
            let label = "Anees · Drawing \(shape.kind) (\(shapeIdx + 1)/\(shapes.count))"
            if useContinuous {
                let polys = shape.polylines()
                for poly in polys where poly.count >= 2 {
                    let mapped = poly.map { pt -> CGPoint in
                        let g = canvasBounds.toDisplayGrid(x: pt.x, y: pt.y)
                        return area.clampedPoint(x: g.x, y: g.y, inset: 4).point
                    }
                    try await performContinuousPolylineStroke(mapped, source: source,
                                                              display: display, overlay: overlay,
                                                              label: label, speed: speed)
                    totalStrokes += 1
                    try await Task.sleep(for: .milliseconds(16))
                }
            } else {
                let segments = shape.segments()
                for (segStart, segEnd) in segments {
                    let gStart = canvasBounds.toDisplayGrid(x: segStart.x, y: segStart.y)
                    let gEnd = canvasBounds.toDisplayGrid(x: segEnd.x, y: segEnd.y)
                    let pStart = area.clampedPoint(x: gStart.x, y: gStart.y, inset: 4).point
                    let pEnd = area.clampedPoint(x: gEnd.x, y: gEnd.y, inset: 4).point
                    try await performFastPaintStroke(from: pStart, to: pEnd, source: source,
                                                     display: display, overlay: overlay,
                                                     label: label, speed: speed)
                    totalStrokes += 1
                    try await Task.sleep(for: .milliseconds(16))
                }
            }
            if shapeIdx + 1 < shapes.count {
                try await Task.sleep(for: .milliseconds(25))
            }
        }
        let kindCounts = Dictionary(grouping: shapes, by: { $0.kind.lowercased() })
        if kindCounts.count == 1, let onlyKind = shapes.first?.kind.lowercased() {
            let noun = shapes.count == 1 ? "a \(onlyKind)" : "\(shapes.count) \(onlyKind)s"
            let prefix = clearFirst ? "Cleared canvas and drew" : "Drew"
            return "\(prefix) \(noun) (\(totalStrokes) strokes)."
        }
        let prefix = clearFirst ? "Cleared canvas and drew" : "Drew"
        return "\(prefix) \(shapes.count) shapes (\(totalStrokes) strokes)."
    }

    private static func smoothMoveMouse(to target: CGPoint, source: CGEventSource,
                                        display: CGDirectDisplayID, overlay: DesktopOverlay,
                                        label: String, speed: CopilotActionSpeed) async throws {
        let start = CGEvent(source: nil)?.location ?? target
        let points = mouseTrajectory(from: start, to: target, speed: speed)
        for p in points {
            try Task.checkCancellation()
            GlobalSafetyMonitor.shared.markSyntheticMouse(at: p)
            CGWarpMouseCursorPosition(p)
            CGEvent.plainMouse(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left)?
                .post(tap: .cghidEventTap)
            overlay.showLiveCursor(display: display, quartzPoint: p, clicking: false, label: label)
            if points.count > 1 {
                try await Task.sleep(for: .milliseconds(speed.moveStepDelayMs))
            }
        }
    }

    /// Maps printable ASCII characters to real macOS hardware virtual keycodes
    /// so apps like Microsoft Excel and draw.io reliably enter edit mode and
    /// receive typed text (avoiding dropped multi-char keyCode-0 batches).
    nonisolated static func asciiKeyMapping(for ch: Character) -> (code: Int, shift: Bool)? {
        switch ch {
        case "a": return (kVK_ANSI_A, false); case "A": return (kVK_ANSI_A, true)
        case "b": return (kVK_ANSI_B, false); case "B": return (kVK_ANSI_B, true)
        case "c": return (kVK_ANSI_C, false); case "C": return (kVK_ANSI_C, true)
        case "d": return (kVK_ANSI_D, false); case "D": return (kVK_ANSI_D, true)
        case "e": return (kVK_ANSI_E, false); case "E": return (kVK_ANSI_E, true)
        case "f": return (kVK_ANSI_F, false); case "F": return (kVK_ANSI_F, true)
        case "g": return (kVK_ANSI_G, false); case "G": return (kVK_ANSI_G, true)
        case "h": return (kVK_ANSI_H, false); case "H": return (kVK_ANSI_H, true)
        case "i": return (kVK_ANSI_I, false); case "I": return (kVK_ANSI_I, true)
        case "j": return (kVK_ANSI_J, false); case "J": return (kVK_ANSI_J, true)
        case "k": return (kVK_ANSI_K, false); case "K": return (kVK_ANSI_K, true)
        case "l": return (kVK_ANSI_L, false); case "L": return (kVK_ANSI_L, true)
        case "m": return (kVK_ANSI_M, false); case "M": return (kVK_ANSI_M, true)
        case "n": return (kVK_ANSI_N, false); case "N": return (kVK_ANSI_N, true)
        case "o": return (kVK_ANSI_O, false); case "O": return (kVK_ANSI_O, true)
        case "p": return (kVK_ANSI_P, false); case "P": return (kVK_ANSI_P, true)
        case "q": return (kVK_ANSI_Q, false); case "Q": return (kVK_ANSI_Q, true)
        case "r": return (kVK_ANSI_R, false); case "R": return (kVK_ANSI_R, true)
        case "s": return (kVK_ANSI_S, false); case "S": return (kVK_ANSI_S, true)
        case "t": return (kVK_ANSI_T, false); case "T": return (kVK_ANSI_T, true)
        case "u": return (kVK_ANSI_U, false); case "U": return (kVK_ANSI_U, true)
        case "v": return (kVK_ANSI_V, false); case "V": return (kVK_ANSI_V, true)
        case "w": return (kVK_ANSI_W, false); case "W": return (kVK_ANSI_W, true)
        case "x": return (kVK_ANSI_X, false); case "X": return (kVK_ANSI_X, true)
        case "y": return (kVK_ANSI_Y, false); case "Y": return (kVK_ANSI_Y, true)
        case "z": return (kVK_ANSI_Z, false); case "Z": return (kVK_ANSI_Z, true)
        case "0": return (kVK_ANSI_0, false); case ")": return (kVK_ANSI_0, true)
        case "1": return (kVK_ANSI_1, false); case "!": return (kVK_ANSI_1, true)
        case "2": return (kVK_ANSI_2, false); case "@": return (kVK_ANSI_2, true)
        case "3": return (kVK_ANSI_3, false); case "#": return (kVK_ANSI_3, true)
        case "4": return (kVK_ANSI_4, false); case "$": return (kVK_ANSI_4, true)
        case "5": return (kVK_ANSI_5, false); case "%": return (kVK_ANSI_5, true)
        case "6": return (kVK_ANSI_6, false); case "^": return (kVK_ANSI_6, true)
        case "7": return (kVK_ANSI_7, false); case "&": return (kVK_ANSI_7, true)
        case "8": return (kVK_ANSI_8, false); case "*": return (kVK_ANSI_8, true)
        case "9": return (kVK_ANSI_9, false); case "(": return (kVK_ANSI_9, true)
        case " ": return (kVK_Space, false)
        case "-": return (kVK_ANSI_Minus, false); case "_": return (kVK_ANSI_Minus, true)
        case "=": return (kVK_ANSI_Equal, false); case "+": return (kVK_ANSI_Equal, true)
        case "[": return (kVK_ANSI_LeftBracket, false); case "{": return (kVK_ANSI_LeftBracket, true)
        case "]": return (kVK_ANSI_RightBracket, false); case "}": return (kVK_ANSI_RightBracket, true)
        case "\\": return (kVK_ANSI_Backslash, false); case "|": return (kVK_ANSI_Backslash, true)
        case ";": return (kVK_ANSI_Semicolon, false); case ":": return (kVK_ANSI_Semicolon, true)
        case "'": return (kVK_ANSI_Quote, false); case "\"": return (kVK_ANSI_Quote, true)
        case ",": return (kVK_ANSI_Comma, false); case "<": return (kVK_ANSI_Comma, true)
        case ".": return (kVK_ANSI_Period, false); case ">": return (kVK_ANSI_Period, true)
        case "/": return (kVK_ANSI_Slash, false); case "?": return (kVK_ANSI_Slash, true)
        case "`": return (kVK_ANSI_Grave, false); case "~": return (kVK_ANSI_Grave, true)
        default: return nil
        }
    }

    @discardableResult
    private static func postInput(_ action: AgentAction, display: CGDirectDisplayID, overlay: DesktopOverlay,
                                  speed: CopilotActionSpeed) async throws -> String? {
        try await ensureTargetForeground(display: display, action: action)
        let (_, preflightArea) = try validateForeground(display: display)
        await clearBlockersBeforeInput(action, area: preflightArea)
        let (_, area) = try validateForeground(display: display)
        let frontAppName = NSWorkspace.shared.frontmostApplication?.localizedName ?? ""
        let inPaintApp = AgentPromptBuilder.isPaintOrCanvasApp(frontAppName)
        guard let source = CGEventSource(stateID: .hidSystemState) else {
            throw AgentIssue("Couldn’t create input event source.")
        }
        source.localEventsSuppressionInterval = 0

        func sendKey(_ code: Int, flags: CGEventFlags = [], unicode: [UInt16] = []) throws {
            _ = try validateForeground(display: display)
            GlobalSafetyMonitor.shared.markSyntheticKeyboard()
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
            try await smoothMoveMouse(to: pt, source: source, display: display, overlay: overlay,
                                      label: "Anees · Moving", speed: speed)
        case .click(let x, let y, let button, let clicks):
            let pt = try area.point(x: x, y: y)
            let clickLabel = button == .right ? "Anees · Right-clicking" : (clicks == 2 ? "Anees · Double-clicking" : "Anees · Clicking")
            try await smoothMoveMouse(to: pt, source: source, display: display, overlay: overlay,
                                      label: clickLabel, speed: speed)
            try await Task.sleep(for: .milliseconds(speed.clickSettleMs))
            let downType: CGEventType = button == .right ? .rightMouseDown : .leftMouseDown
            let upType: CGEventType = button == .right ? .rightMouseUp : .leftMouseUp
            let mouseButton: CGMouseButton = button == .right ? .right : .left
            for count in 1...clicks {
                _ = try validateForeground(display: display)
                GlobalSafetyMonitor.shared.markSyntheticMouse(at: pt)
                guard let down = CGEvent.plainMouse(mouseEventSource: source, mouseType: downType, mouseCursorPosition: pt, mouseButton: mouseButton),
                      let up = CGEvent.plainMouse(mouseEventSource: source, mouseType: upType, mouseCursorPosition: pt, mouseButton: mouseButton) else {
                    throw AgentIssue("Couldn’t create mouse click.")
                }
                down.setIntegerValueField(.mouseEventClickState, value: Int64(count))
                up.setIntegerValueField(.mouseEventClickState, value: Int64(count))
                overlay.showLiveCursor(display: display, quartzPoint: pt, clicking: true, label: clickLabel)
                down.post(tap: .cghidEventTap)
                try await Task.sleep(for: .milliseconds(speed.clickHoldMs))
                up.post(tap: .cghidEventTap)
                if count < clicks { try await Task.sleep(for: .milliseconds(max(25, speed.clickSettleMs))) }
            }
            overlay.showLiveCursor(display: display, quartzPoint: pt, clicking: false, label: clickLabel)
        case .drag(let fx, let fy, let tx, let ty):
            if inPaintApp {
                let startMapped = area.clampedPoint(x: fx, y: fy, inset: 4)
                let endMapped = area.clampedPoint(x: tx, y: ty, inset: 4)
                try await performFastPaintStroke(from: startMapped.point, to: endMapped.point,
                                                 source: source, display: display, overlay: overlay,
                                                 label: "Anees · Drawing", speed: speed)
                return (startMapped.clamped || endMapped.clamped) ? "clamped to canvas bounds" : nil
            }
            let start = try area.point(x: fx, y: fy)
            let end = try area.point(x: tx, y: ty)
            try await smoothMoveMouse(to: start, source: source, display: display, overlay: overlay,
                                      label: "Anees · Dragging", speed: speed)
            try await Task.sleep(for: .milliseconds(speed.clickSettleMs))
            GlobalSafetyMonitor.shared.markSyntheticMouse(at: start)
            guard let down = CGEvent.plainMouse(mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: start, mouseButton: .left) else {
                throw AgentIssue("Couldn’t start drag.")
            }
            overlay.showLiveCursor(display: display, quartzPoint: start, clicking: true, label: "Anees · Dragging")
            down.post(tap: .cghidEventTap)
            var currentPos = start
            defer {
                GlobalSafetyMonitor.shared.markSyntheticMouse(at: currentPos)
                CGEvent.plainMouse(mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: currentPos, mouseButton: .left)?
                    .post(tap: .cghidEventTap)
                overlay.showLiveCursor(display: display, quartzPoint: currentPos, clicking: false, label: "Anees · Dragged")
            }
            let dragPoints = mouseTrajectory(from: start, to: end, speed: speed)
            for p in dragPoints {
                try await Task.sleep(for: .milliseconds(speed.dragStepDelayMs))
                _ = try validateForeground(display: display)
                currentPos = p
                GlobalSafetyMonitor.shared.markSyntheticMouse(at: p)
                CGWarpMouseCursorPosition(p)
                CGEvent.plainMouse(mouseEventSource: source, mouseType: .leftMouseDragged, mouseCursorPosition: p, mouseButton: .left)?
                    .post(tap: .cghidEventTap)
                overlay.showLiveCursor(display: display, quartzPoint: p, clicking: true, label: "Anees · Dragging")
            }
            try await Task.sleep(for: .milliseconds(speed.clickSettleMs))
        case .type(let text, let submit):
            let cursor = CGEvent(source: nil)?.location ?? CGPoint(x: area.usable.midX, y: area.usable.midY)
            overlay.showLiveCursor(display: display, quartzPoint: cursor, clicking: false, label: "Anees · Typing")
            for ch in text {
                try Task.checkCancellation()
                if ch == "\n" {
                    try sendKey(kVK_Return)
                    try await Task.sleep(for: .milliseconds(speed.keyDelayMs + 12))
                } else if ch == "\t" {
                    try sendKey(kVK_Tab)
                    try await Task.sleep(for: .milliseconds(speed.keyDelayMs + 12))
                } else if let mapped = asciiKeyMapping(for: ch) {
                    let units = Array(ch.utf16)
                    try sendKey(mapped.code, flags: mapped.shift ? [.maskShift] : [], unicode: units)
                    try await Task.sleep(for: .milliseconds(speed.keyDelayMs))
                } else {
                    let units = Array(ch.utf16)
                    try sendKey(0, unicode: units)
                    try await Task.sleep(for: .milliseconds(speed.keyDelayMs))
                }
            }
            if submit {
                try await Task.sleep(for: .milliseconds(speed.clickSettleMs))
                try sendKey(kVK_Return)
            }
        case .key(let name):
            guard let code = AgentStep.keyCodes[name] else { throw AgentIssue("Unsupported key \(name).") }
            let cursor = CGEvent(source: nil)?.location ?? CGPoint(x: area.usable.midX, y: area.usable.midY)
            overlay.showLiveCursor(display: display, quartzPoint: cursor, clicking: true, label: "Anees · Key \(name.capitalized)")
            let keyFlags: CGEventFlags = (code == kVK_ForwardDelete) ? [.maskSecondaryFn] : []
            _ = try validateForeground(display: display)
            GlobalSafetyMonitor.shared.markSyntheticKeyboard()
            guard let down = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(code), keyDown: true),
                  let up = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(code), keyDown: false) else {
                throw AgentIssue("Couldn’t create key event.")
            }
            down.flags = keyFlags
            up.flags = keyFlags
            down.post(tap: .cghidEventTap)
            try await Task.sleep(for: .milliseconds(16))
            GlobalSafetyMonitor.shared.markSyntheticKeyboard()
            up.post(tap: .cghidEventTap)
            try await Task.sleep(for: .milliseconds(25))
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
            let cursor = CGEvent(source: nil)?.location ?? CGPoint(x: area.usable.midX, y: area.usable.midY)
            overlay.showLiveCursor(display: display, quartzPoint: cursor, clicking: true,
                                   label: "Anees · \((mods + [key]).joined(separator: "+"))")
            _ = try validateForeground(display: display)
            GlobalSafetyMonitor.shared.markSyntheticKeyboard()
            guard let down = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(code), keyDown: true),
                  let up = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(code), keyDown: false) else {
                throw AgentIssue("Couldn’t create key event.")
            }
            down.flags = flags
            up.flags = flags
            down.post(tap: .cghidEventTap)
            try await Task.sleep(for: .milliseconds(20))
            GlobalSafetyMonitor.shared.markSyntheticKeyboard()
            up.post(tap: .cghidEventTap)
            try await Task.sleep(for: .milliseconds(45))
        case .scroll(let x, let y, let dy):
            let pt = try area.point(x: x, y: y)
            try await smoothMoveMouse(to: pt, source: source, display: display, overlay: overlay,
                                      label: dy > 0 ? "Anees · Scrolling up" : "Anees · Scrolling down", speed: speed)
            let total = abs(dy)
            let dir: Int32 = dy > 0 ? 1 : -1
            let ticks = max(1, min(6, total))
            let perTick = max(1, total / ticks)
            for idx in 0..<ticks {
                try Task.checkCancellation()
                GlobalSafetyMonitor.shared.markSyntheticMouse(at: pt)
                let lines = idx == ticks - 1 ? max(1, total - perTick * (ticks - 1)) : perTick
                guard let event = CGEvent(scrollWheelEvent2Source: source, units: .line, wheelCount: 1,
                                          wheel1: dir * Int32(lines), wheel2: 0, wheel3: 0) else {
                    throw AgentIssue("Couldn’t create scroll event.")
                }
                event.location = pt
                event.flags = [] // A stuck Command key would zoom instead of scrolling.
                event.post(tap: .cghidEventTap)
                if idx + 1 < ticks { try await Task.sleep(for: .milliseconds(max(12, speed.keyDelayMs + 10))) }
            }
        default: break
        }
        return nil
    }

    private static func inspectAXControl(at quartzPoint: CGPoint) -> (isSecure: Bool, isEditable: Bool, text: String?) {
        guard AXIsProcessTrusted() else { return (false, true, nil) }
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.15)
        var hitRef: AXUIElement?
        guard AXUIElementCopyElementAtPosition(system, Float(quartzPoint.x), Float(quartzPoint.y), &hitRef) == .success,
              let el = hitRef else { return (false, true, nil) }
        func str(_ key: String) -> String? {
            var ref: CFTypeRef?
            guard AXUIElementCopyAttributeValue(el, key as CFString, &ref) == .success,
                  let s = ref as? String else { return nil }
            let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        var protRef: CFTypeRef?
        let isProtected = AXUIElementCopyAttributeValue(el, "AXProtectedContent" as CFString, &protRef) == .success && (protRef as? Bool) == true
        let role = str(kAXRoleAttribute) ?? ""
        let subrole = str(kAXSubroleAttribute) ?? ""
        let isSecure = role == "AXSecureTextField" || subrole == "AXSecureTextField" || isProtected
        if isSecure { return (true, false, nil) }
        var settable = DarwinBoolean(false)
        let selectedSettable = AXUIElementIsAttributeSettable(el, kAXSelectedTextAttribute as CFString, &settable) == .success && settable.boolValue
        let isEditable = selectedSettable || ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"].contains(role)
        let text = str(kAXValueAttribute) ?? (isEditable ? nil : (str(kAXTitleAttribute) ?? str(kAXDescriptionAttribute)))
        return (false, isEditable, text)
    }

    private static func executeCopyPaste(fromX: Int?, fromY: Int?, toX: Int?, toY: Int?,
                                         sourceLabel: String?, targetLabel: String?, sourceText: String?,
                                         display: CGDirectDisplayID, overlay: DesktopOverlay,
                                         speed: CopilotActionSpeed) async throws -> String {
        let action = AgentAction.copyPaste(fromX: fromX, fromY: fromY, toX: toX, toY: toY,
                                           sourceLabel: sourceLabel, targetLabel: targetLabel, sourceText: sourceText)
        try await ensureTargetForeground(display: display, action: action)
        let (_, area) = try validateForeground(display: display)
        guard let source = CGEventSource(stateID: .hidSystemState) else {
            throw AgentIssue("Couldn’t create input event source.")
        }
        source.localEventsSuppressionInterval = 0

        func postClick(at pt: CGPoint, clicks: Int = 1, label: String) async throws {
            try await smoothMoveMouse(to: pt, source: source, display: display, overlay: overlay,
                                      label: label, speed: speed)
            try await Task.sleep(for: .milliseconds(speed.clickSettleMs))
            for count in 1...clicks {
                _ = try validateForeground(display: display)
                GlobalSafetyMonitor.shared.markSyntheticMouse(at: pt)
                guard let down = CGEvent.plainMouse(mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: pt, mouseButton: .left),
                      let up = CGEvent.plainMouse(mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: pt, mouseButton: .left) else {
                    throw AgentIssue("Couldn’t create mouse click.")
                }
                down.setIntegerValueField(.mouseEventClickState, value: Int64(count))
                up.setIntegerValueField(.mouseEventClickState, value: Int64(count))
                overlay.showLiveCursor(display: display, quartzPoint: pt, clicking: true, label: label)
                down.post(tap: .cghidEventTap)
                try await Task.sleep(for: .milliseconds(speed.clickHoldMs))
                up.post(tap: .cghidEventTap)
                if count < clicks { try await Task.sleep(for: .milliseconds(max(25, speed.clickSettleMs))) }
            }
            overlay.showLiveCursor(display: display, quartzPoint: pt, clicking: false, label: label)
        }

        func postCmd(_ keyCode: Int, label: String) async throws {
            _ = try validateForeground(display: display)
            let cursor = CGEvent(source: nil)?.location ?? CGPoint(x: area.usable.midX, y: area.usable.midY)
            overlay.showLiveCursor(display: display, quartzPoint: cursor, clicking: true, label: label)
            GlobalSafetyMonitor.shared.markSyntheticKeyboard()
            guard let down = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(keyCode), keyDown: true),
                  let up = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(keyCode), keyDown: false) else {
                throw AgentIssue("Couldn’t create shortcut event.")
            }
            down.flags = .maskCommand
            up.flags = .maskCommand
            down.post(tap: .cghidEventTap)
            try await Task.sleep(for: .milliseconds(22))
            GlobalSafetyMonitor.shared.markSyntheticKeyboard()
            up.post(tap: .cghidEventTap)
            try await Task.sleep(for: .milliseconds(60))
        }

        // 1. Copy phase
        if let fx = fromX, let fy = fromY {
            let srcPt = try area.point(x: fx, y: fy)
            let axInfo = inspectAXControl(at: srcPt)
            if axInfo.isSecure {
                throw AgentIssue("Paused: secure password field is active.")
            }
            let nonSecureText = (sourceText?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? axInfo.text

            if !axInfo.isEditable, let direct = nonSecureText {
                // Non-editable source (e.g. Outlook "From" popup/menu or static value):
                // point to it visibly without clicking open a dropdown menu, then copy its value.
                try await smoothMoveMouse(to: srcPt, source: source, display: display, overlay: overlay,
                                          label: "Anees · Reading source", speed: speed)
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(direct, forType: .string)
                try await Task.sleep(for: .milliseconds(40))
            } else {
                try await postClick(at: srcPt, clicks: 1, label: "Anees · Selecting source")
                try await Task.sleep(for: .milliseconds(max(80, speed.clickSettleMs)))
                let beforeCount = NSPasteboard.general.changeCount
                try await postCmd(kVK_ANSI_A, label: "Anees · Select All")
                try await postCmd(kVK_ANSI_C, label: "Anees · Copying")
                try await Task.sleep(for: .milliseconds(70))
                var copied = NSPasteboard.general.changeCount != beforeCount
                if !copied {
                    // Fallback: triple-click to select field text, then copy again.
                    try await postClick(at: srcPt, clicks: 3, label: "Anees · Selecting text")
                    try await Task.sleep(for: .milliseconds(60))
                    try await postCmd(kVK_ANSI_C, label: "Anees · Copying")
                    try await Task.sleep(for: .milliseconds(70))
                    copied = NSPasteboard.general.changeCount != beforeCount
                }
                if !copied {
                    if let fallback = nonSecureText {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(fallback, forType: .string)
                    } else {
                        throw AgentIssue("Couldn’t copy text from \(sourceLabel ?? "the source field").")
                    }
                }
            }
        }

        // 2. Paste phase
        if let tx = toX, let ty = toY {
            let dstPt = try area.point(x: tx, y: ty)
            let axInfo = inspectAXControl(at: dstPt)
            if axInfo.isSecure {
                throw AgentIssue("Paused: secure password field is active.")
            }
            try await postClick(at: dstPt, clicks: 1, label: "Anees · Focusing target")
            try await Task.sleep(for: .milliseconds(max(100, speed.clickSettleMs)))
            try await postCmd(kVK_ANSI_V, label: "Anees · Pasting")
            try await Task.sleep(for: .milliseconds(60))
        }

        let srcDesc = sourceLabel ?? "source field"
        let dstDesc = targetLabel ?? "target field"
        if fromX != nil && toX != nil {
            return "Copied from \(srcDesc) and pasted into \(dstDesc)."
        } else if fromX != nil {
            return "Copied text from \(srcDesc)."
        } else {
            return "Pasted into \(dstDesc)."
        }
    }

    nonisolated static func canonicalFolderName(_ raw: String) -> String? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "desktop", "the desktop", "desktop folder": return "Desktop"
        case "downloads", "download", "downloads folder": return "Downloads"
        case "documents", "document", "documents folder": return "Documents"
        case "applications", "apps", "applications folder": return "Applications"
        case "pictures", "photos folder", "pictures folder": return "Pictures"
        case "movies", "videos", "movies folder": return "Movies"
        case "music", "music folder": return "Music"
        case "home", "home folder": return "Home"
        default: return nil
        }
    }

    private static func openFolder(named canonical: String) throws -> String {
        guard let url = safeStandardFolderURL(named: canonical) else {
            throw AgentIssue("Unsupported folder “\(canonical)”.")
        }
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw AgentIssue("The \(canonical) folder was not found.")
        }
        guard NSWorkspace.shared.open(url) else {
            throw AgentIssue("Couldn’t open the \(canonical) folder in Finder.")
        }
        return "Opened \(canonical) folder in Finder."
    }

    nonisolated static func safeStandardFolderURL(named canonical: String) -> URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        switch canonical {
        case "Desktop": return home.appendingPathComponent("Desktop", isDirectory: true)
        case "Downloads": return home.appendingPathComponent("Downloads", isDirectory: true)
        case "Documents": return home.appendingPathComponent("Documents", isDirectory: true)
        case "Applications": return URL(fileURLWithPath: "/Applications", isDirectory: true)
        case "Pictures": return home.appendingPathComponent("Pictures", isDirectory: true)
        case "Movies": return home.appendingPathComponent("Movies", isDirectory: true)
        case "Music": return home.appendingPathComponent("Music", isDirectory: true)
        case "Home": return home
        default: return nil
        }
    }

    nonisolated static func sanitizeCategoryFolderName(_ raw: String) -> String? {
        var name = raw.trimmingCharacters(in: CharacterSet(charactersIn: " \t\n\r\"'“”"))
        name = name.replacingOccurrences(of: #"[/\\:]+"#, with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        guard !name.isEmpty, name.count <= 64,
              !name.hasPrefix("."), !name.contains(".."),
              name.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        return name
    }

    nonisolated static func isSafeDirectFileName(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 255,
              !trimmed.hasPrefix("."), !trimmed.contains("/"), !trimmed.contains("\\"),
              !trimmed.contains(".."),
              !trimmed.lowercased().hasSuffix(".app"),
              trimmed.rangeOfCharacter(from: .controlCharacters) == nil else { return false }
        return true
    }

    /// Where the pointer is on `display`, in the 0–1000 grid the model uses. Nil on another display.
    static func pointerPosition(on display: CGDirectDisplayID) -> (x: Int, y: Int)? {
        let bounds = CGDisplayBounds(display)
        guard bounds.width > 0, bounds.height > 0, let at = CGEvent(source: nil)?.location, bounds.contains(at) else { return nil }
        return (Int((at.x - bounds.minX) / bounds.width * 1000), Int((at.y - bounds.minY) / bounds.height * 1000))
    }

    /// Reads the active non-Anees app's focused/main window title via read-only Accessibility.
    static func frontWindowTitle() -> String? {
        guard AXIsProcessTrusted() else { return nil }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let targetApp: NSRunningApplication?
        if let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != ownPID {
            targetApp = front
        } else {
            targetApp = visibleApp()
        }
        guard let app = targetApp, !app.isTerminated else { return nil }
        let appEl = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(appEl, 0.08)
        func axStr(_ el: AXUIElement, _ attr: String) -> String? {
            var ref: CFTypeRef?
            guard AXUIElementCopyAttributeValue(el, attr as CFString, &ref) == .success,
                  let s = ref as? String, !s.isEmpty else { return nil }
            return s
        }
        func axEl(_ el: AXUIElement, _ attr: String) -> AXUIElement? {
            var ref: CFTypeRef?
            guard AXUIElementCopyAttributeValue(el, attr as CFString, &ref) == .success,
                  let val = ref, CFGetTypeID(val) == AXUIElementGetTypeID() else { return nil }
            return (val as! AXUIElement)
        }
        if let win = axEl(appEl, kAXFocusedWindowAttribute) ?? axEl(appEl, kAXMainWindowAttribute),
           let title = axStr(win, kAXTitleAttribute) {
            return title
        }
        return nil
    }

    /// Returns true only for safe user-owned directories inside ~/Desktop, ~/Downloads,
    /// ~/Documents, ~/Pictures, ~/Movies, or ~/Music (never /, /System, /Applications, or hidden paths).
    nonisolated static func isAllowedOrganizeDirectory(_ url: URL) -> Bool {
        let resolved = url.standardizedFileURL.resolvingSymlinksInPath().path
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.resolvingSymlinksInPath().path
        let allowedRoots = ["Desktop", "Downloads", "Documents", "Pictures", "Movies", "Music"].map {
            home + "/" + $0
        }
        return allowedRoots.contains { root in
            resolved == root || resolved.hasPrefix(root + "/")
        }
    }

    nonisolated static func normalizeFilenameForMatch(_ name: String) -> String {
        var out = ""
        out.reserveCapacity(name.count)
        var lastWasSpace = false
        for scalar in name.precomposedStringWithCanonicalMapping.unicodeScalars {
            let v = scalar.value
            let isSpace = CharacterSet.whitespacesAndNewlines.contains(scalar) ||
                v == 0x00A0 || v == 0x202F || v == 0x2007 || (v >= 0x2000 && v <= 0x200B)
            if isSpace {
                if !lastWasSpace {
                    out.append(" ")
                    lastWasSpace = true
                }
            } else {
                out.unicodeScalars.append(scalar)
                lastWasSpace = false
            }
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    struct OrganizableEntry: Equatable, Sendable {
        let url: URL
        let name: String
        let isShortcut: Bool
    }

    /// Resolves the active Finder window folder (without inspecting destination names in the goal).
    static func resolveActiveFinderFolder() -> (name: String, url: URL)? {
        if let title = frontWindowTitle(), let canonical = canonicalFolderName(title),
           let url = safeStandardFolderURL(named: canonical),
           isAllowedOrganizeDirectory(url),
           FileManager.default.fileExists(atPath: url.path) {
            return (canonical, url)
        }
        if let script = NSAppleScript(source: "tell application \"Finder\" to if (count of windows) > 0 then return POSIX path of (target of front Finder window as alias)"),
           let descriptor = script.executeAndReturnError(nil).stringValue, !descriptor.isEmpty {
            let url = URL(fileURLWithPath: descriptor, isDirectory: true)
            if isAllowedOrganizeDirectory(url), FileManager.default.fileExists(atPath: url.path) {
                return (url.lastPathComponent, url)
            }
        }
        if let desktop = safeStandardFolderURL(named: "Desktop"), FileManager.default.fileExists(atPath: desktop.path) {
            return ("Desktop", desktop)
        }
        return nil
    }

    /// Resolves the target user folder to organize (explicitly named in goal, or active Finder window).
    static func resolveOrganizableFolder(goal: String) -> (name: String, url: URL)? {
        let lower = goal.lowercased()
        let namedCandidates: [(String, String)] = [
            ("desktop", "Desktop"), ("downloads", "Downloads"), ("documents", "Documents"),
            ("pictures", "Pictures"), ("movies", "Movies"), ("music", "Music")
        ]
        for (kw, canonical) in namedCandidates {
            if lower.range(of: #"\b\#(kw)\b"#, options: .regularExpression) != nil,
               let url = safeStandardFolderURL(named: canonical),
               FileManager.default.fileExists(atPath: url.path) {
                return (canonical, url)
            }
        }
        return resolveActiveFinderFolder()
    }

    /// Pure testable enumerator for direct, non-hidden organizable entries (regular files plus Finder
    /// aliases/symlinks, excluding folders, hidden files, and `.app` bundles) in an explicit directory.
    nonisolated static func listOrganizableEntriesInDirectory(_ folderURL: URL, limit: Int = 200) -> [OrganizableEntry] {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .isPackageKey, .isSymbolicLinkKey, .isAliasFileKey, .isHiddenKey]
        guard let items = try? fm.contentsOfDirectory(
            at: folderURL,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        ) else { return [] }
        var entries: [OrganizableEntry] = []
        for item in items {
            let name = item.lastPathComponent
            guard isSafeDirectFileName(name) else { continue }
            guard let vals = try? item.resourceValues(forKeys: Set(keys)) else { continue }
            if vals.isHidden == true { continue }
            let isShortcut = (vals.isSymbolicLink == true || vals.isAliasFile == true)
            if isShortcut {
                entries.append(OrganizableEntry(url: item, name: name, isShortcut: true))
                continue
            }
            if vals.isPackage == true || vals.isDirectory == true { continue }
            if vals.isRegularFile == true {
                entries.append(OrganizableEntry(url: item, name: name, isShortcut: false))
            }
        }
        return Array(entries.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }.prefix(limit))
    }

    /// Lists direct, non-hidden organizable entries inside a validated safe user directory.
    nonisolated static func listOrganizableEntries(in folderURL: URL, limit: Int = 200) -> [OrganizableEntry] {
        guard isAllowedOrganizeDirectory(folderURL) else { return [] }
        return listOrganizableEntriesInDirectory(folderURL, limit: limit)
    }

    /// Lists direct, non-hidden organizable filenames inside a safe user directory for categorization.
    nonisolated static func listOrganizableFiles(in folderURL: URL, limit: Int = 80) -> [String] {
        listOrganizableEntries(in: folderURL, limit: limit).map(\.name)
    }

    /// Creates category subfolders and non-destructively moves matching direct files into them.
    /// Never deletes files, never overwrites existing destinations, and never escapes the target directory.
    static func organizeFolder(named folder: String, categories: [FolderCategoryPlan], explicitURL: URL? = nil) throws -> String {
        let folderURL: URL
        if let explicitURL {
            folderURL = explicitURL
        } else if let canonical = canonicalFolderName(folder), let std = safeStandardFolderURL(named: canonical) {
            folderURL = std
        } else if let resolved = resolveOrganizableFolder(goal: folder) {
            folderURL = resolved.url
        } else {
            throw AgentIssue("Folder “\(folder)” is not an allowed user folder.")
        }
        guard isAllowedOrganizeDirectory(folderURL) else {
            throw AgentIssue("Organizing “\(folderURL.lastPathComponent)” is restricted to user folders (Desktop, Downloads, Documents, Pictures, Movies, Music).")
        }
        return try organizeDirectory(at: folderURL, displayName: folderURL.lastPathComponent, categories: categories)
    }

    /// Pure testable directory organizer operating on an explicit validated directory URL.
    /// Matches filenames across Unicode whitespace (e.g. macOS U+202F before AM/PM) and NFD/NFC forms,
    /// moves both regular files and Finder alias/symlink shortcuts, reuses existing subfolders case-insensitively,
    /// and never creates empty category folders.
    nonisolated static func organizeDirectory(at folderURL: URL, displayName: String, categories: [FolderCategoryPlan]) throws -> String {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: folderURL.path, isDirectory: &isDir), isDir.boolValue else {
            throw AgentIssue("The \(displayName) folder was not found.")
        }
        let entries = listOrganizableEntriesInDirectory(folderURL, limit: 1000)
        var exactByName: [String: OrganizableEntry] = [:]
        var normalizedByName: [String: OrganizableEntry] = [:]
        for entry in entries {
            exactByName[entry.name] = entry
            let norm = normalizeFilenameForMatch(entry.name)
            if normalizedByName[norm] == nil {
                normalizedByName[norm] = entry
            }
        }
        var existingSubdirsByLower: [String: String] = [:]
        if let rawItems = try? fm.contentsOfDirectory(at: folderURL, includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey], options: [.skipsHiddenFiles]) {
            for item in rawItems {
                if let vals = try? item.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey]),
                   vals.isDirectory == true, vals.isPackage != true {
                    existingSubdirsByLower[item.lastPathComponent.lowercased()] = item.lastPathComponent
                }
            }
        }

        var usedFolders: [String] = []
        var usedFolderSet = Set<String>()
        var movedCount = 0
        var skippedCount = 0
        var movedActualNames = Set<String>()
        let baseResolved = folderURL.standardizedFileURL.resolvingSymlinksInPath().path

        for plan in categories {
            guard let safeName = sanitizeCategoryFolderName(plan.name) else { continue }
            var matchedEntries: [OrganizableEntry] = []
            var seenInPlan = Set<String>()
            for rawFile in plan.files {
                guard isSafeDirectFileName(rawFile) else { continue }
                let resolved = exactByName[rawFile] ?? normalizedByName[normalizeFilenameForMatch(rawFile)]
                guard let entry = resolved,
                      !movedActualNames.contains(entry.name),
                      !seenInPlan.contains(entry.name) else { continue }
                seenInPlan.insert(entry.name)
                matchedEntries.append(entry)
            }
            // Never create empty folders when no matching files actually exist on disk.
            guard !matchedEntries.isEmpty else { continue }

            let targetFolderName = existingSubdirsByLower[safeName.lowercased()] ?? safeName
            let destDir = folderURL.appendingPathComponent(targetFolderName, isDirectory: true)
            let destDirResolved = destDir.standardizedFileURL.path
            guard destDirResolved.hasPrefix(baseResolved + "/") else { continue }

            var existingIsDir: ObjCBool = false
            if fm.fileExists(atPath: destDir.path, isDirectory: &existingIsDir) {
                guard existingIsDir.boolValue else { continue }
            } else {
                try fm.createDirectory(at: destDir, withIntermediateDirectories: false)
                existingSubdirsByLower[targetFolderName.lowercased()] = targetFolderName
            }

            var movedIntoThisFolder = 0
            for entry in matchedEntries {
                let dstURL = destDir.appendingPathComponent(entry.name, isDirectory: false)
                if fm.fileExists(atPath: dstURL.path) {
                    skippedCount += 1
                    continue
                }
                try fm.moveItem(at: entry.url, to: dstURL)
                movedActualNames.insert(entry.name)
                movedCount += 1
                movedIntoThisFolder += 1
            }
            if movedIntoThisFolder > 0 && !usedFolderSet.contains(targetFolderName) {
                usedFolderSet.insert(targetFolderName)
                usedFolders.append(targetFolderName)
            }
        }

        let folderPreview = usedFolders.prefix(5).joined(separator: ", ")
        if movedCount > 0 {
            let skipNote = skippedCount > 0 ? " (\(skippedCount) skipped to avoid overwriting)" : ""
            if usedFolders.count == 1, let onlyFolder = usedFolders.first {
                return "Moved \(movedCount) file\(movedCount == 1 ? "" : "s") into \(onlyFolder) in \(displayName)\(skipNote)."
            }
            return "Organized \(movedCount) file\(movedCount == 1 ? "" : "s") in \(displayName) into \(usedFolders.count) folders (\(folderPreview))\(skipNote)."
        }
        if skippedCount > 0 {
            return "Skipped \(skippedCount) file\(skippedCount == 1 ? "" : "s") in \(displayName) to avoid overwriting existing copies."
        }
        return "No matching files were found to organize in \(displayName)."
    }

    static func findRunningApp(named rawName: String?) -> NSRunningApplication? {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        if let rawName, !rawName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let norm = normalizeAppName(rawName).lowercased()
            let rawLower = rawName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let compactQuery = compactAlphanumeric(norm)
            let candidates = NSWorkspace.shared.runningApplications.filter {
                !$0.isTerminated && $0.processIdentifier != ownPID && $0.activationPolicy == .regular
            }
            if let exact = candidates.first(where: {
                let loc = ($0.localizedName ?? "").lowercased()
                return loc == norm || loc == rawLower ||
                    (compactQuery.count >= 3 && compactAlphanumeric(loc) == compactQuery)
            }) { return exact }
            if let partial = candidates.first(where: {
                let loc = ($0.localizedName ?? "").lowercased()
                let bid = ($0.bundleIdentifier ?? "").lowercased()
                return loc.contains(norm) || norm.contains(loc) || loc.contains(rawLower) ||
                    (!compactQuery.isEmpty && bid.contains(compactQuery))
            }) { return partial }
            // Phonetic / typo fallback against currently running regular apps (e.g. "Minimize its bent").
            let runningEntries: [(app: NSRunningApplication, entry: InstalledAppEntry)] = candidates.compactMap { app in
                guard let url = app.bundleURL else { return nil }
                if let bid = app.bundleIdentifier, AgentStep.blockedBundleIDs.contains(bid) { return nil }
                let stem = url.deletingPathExtension().lastPathComponent
                let loc = app.localizedName ?? stem
                let entry = InstalledAppEntry(name: loc, stem: stem, display: loc, bundleName: loc, url: url)
                return (app: app, entry: entry)
            }
            if let matched = matchInstalledApp(named: norm, in: runningEntries.map(\.entry), allowFuzzy: true) {
                return runningEntries.first(where: { $0.entry.url == matched.url })?.app
            }
            return nil
        }
        if let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != ownPID {
            return front
        }
        return visibleApp()
    }

    private static func performWindowAction(operation: String, appName: String?, display: CGDirectDisplayID) async throws -> String {
        guard let target = findRunningApp(named: appName) else {
            if let appName { throw AgentIssue("\(appName) is not currently running.") }
            throw AgentIssue("No active window found to \(operation).")
        }
        let bid = target.bundleIdentifier ?? ""
        let displayName = target.localizedName ?? appName ?? "Window"
        guard !AgentStep.blockedBundleIDs.contains(bid),
              !AgentStep.blockedAppNames.contains(displayName.lowercased()) else {
            throw AgentIssue("\(displayName) is protected and cannot be controlled.")
        }
        if operation == "hide" {
            target.hide()
            return "Hid \(displayName)."
        }

        // Prefer native macOS Accessibility window attributes/buttons (zero traffic-light coordinate guessing).
        let appEl = AXUIElementCreateApplication(target.processIdentifier)
        AXUIElementSetMessagingTimeout(appEl, 0.2)
        func axElement(_ parent: AXUIElement, _ attr: String) -> AXUIElement? {
            var ref: CFTypeRef?
            guard AXUIElementCopyAttributeValue(parent, attr as CFString, &ref) == .success,
                  let val = ref, CFGetTypeID(val) == AXUIElementGetTypeID() else { return nil }
            return (val as! AXUIElement)
        }
        func targetWindow() -> AXUIElement? {
            if let w = axElement(appEl, kAXFocusedWindowAttribute) { return w }
            if let w = axElement(appEl, kAXMainWindowAttribute) { return w }
            var ref: CFTypeRef?
            if AXUIElementCopyAttributeValue(appEl, kAXWindowsAttribute as CFString, &ref) == .success,
               let wins = ref as? [AXUIElement] {
                return wins.first
            }
            return nil
        }

        if AXIsProcessTrusted(), let win = targetWindow() {
            switch operation {
            case "minimize":
                if AXUIElementSetAttributeValue(win, kAXMinimizedAttribute as CFString, kCFBooleanTrue) == .success {
                    return "Minimized \(displayName)."
                }
                if let btn = axElement(win, kAXMinimizeButtonAttribute),
                   AXUIElementPerformAction(btn, kAXPressAction as CFString) == .success {
                    return "Minimized \(displayName)."
                }
            case "maximize":
                if let btn = axElement(win, kAXZoomButtonAttribute),
                   AXUIElementPerformAction(btn, kAXPressAction as CFString) == .success {
                    return "Maximized \(displayName)."
                }
            case "close_window":
                if let btn = axElement(win, kAXCloseButtonAttribute),
                   AXUIElementPerformAction(btn, kAXPressAction as CFString) == .success {
                    return "Closed \(displayName) window."
                }
            default: break
            }
        }

        // Fallback: activate the app and send standard macOS window shortcut (Cmd+M / Cmd+W).
        if operation == "minimize" || operation == "close_window" {
            target.activate()
            try await Task.sleep(for: .milliseconds(80))
            guard let source = CGEventSource(stateID: .hidSystemState) else {
                throw AgentIssue("Couldn’t create keyboard event source.")
            }
            let keyCode = CGKeyCode(operation == "minimize" ? kVK_ANSI_M : kVK_ANSI_W)
            guard let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
                  let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false) else {
                throw AgentIssue("Couldn’t create window shortcut event.")
            }
            down.flags = .maskCommand
            up.flags = .maskCommand
            GlobalSafetyMonitor.shared.markSyntheticKeyboard()
            down.post(tap: .cghidEventTap)
            up.post(tap: .cghidEventTap)
            return operation == "minimize" ? "Minimized \(displayName)." : "Closed \(displayName) window."
        }
        throw AgentIssue("Couldn’t \(operation) \(displayName). Ensure Accessibility permission is enabled.")
    }
}

/// Deterministic zero-latency file-type categorizer for Finder folders.
/// Classifies regular files by extension and Finder aliases/symlinks as `Shortcuts`,
/// omitting empty categories so no empty folders are ever created.
enum FolderOrganizer {
    private static let categoryOrder = [
        "Images", "Videos", "Documents", "Spreadsheets",
        "Audio", "Archives", "Code", "Shortcuts", "Other"
    ]

    private static let imageExts: Set<String> = [
        "png", "jpg", "jpeg", "heic", "heif", "webp", "gif", "bmp", "tiff", "tif",
        "svg", "ico", "psd", "raw", "cr2", "nef", "arw", "dng", "avif"
    ]
    private static let videoExts: Set<String> = [
        "mov", "mp4", "m4v", "mkv", "avi", "webm", "wmv", "flv", "mpeg", "mpg", "3gp"
    ]
    private static let documentExts: Set<String> = [
        "pdf", "doc", "docx", "txt", "md", "rtf", "pages", "odt",
        "ppt", "pptx", "key", "odp", "epub", "tex"
    ]
    private static let spreadsheetExts: Set<String> = [
        "xls", "xlsx", "csv", "tsv", "numbers", "ods"
    ]
    private static let audioExts: Set<String> = [
        "mp3", "wav", "m4a", "aac", "flac", "ogg", "aiff", "aif", "opus", "wma"
    ]
    private static let archiveExts: Set<String> = [
        "zip", "tar", "gz", "tgz", "bz2", "xz", "rar", "7z", "dmg", "pkg", "iso"
    ]
    private static let codeExts: Set<String> = [
        "swift", "py", "js", "ts", "tsx", "jsx", "html", "htm", "css", "scss",
        "json", "xml", "yaml", "yml", "toml", "sh", "zsh", "bash",
        "c", "cpp", "cc", "h", "hpp", "mm", "m", "java", "kt", "go", "rs",
        "sql", "rb", "php", "ipynb"
    ]

    nonisolated static func categoryName(for entry: AgentExecutor.OrganizableEntry) -> String {
        if entry.isShortcut { return "Shortcuts" }
        let ext = entry.url.pathExtension.lowercased()
        if imageExts.contains(ext) { return "Images" }
        if videoExts.contains(ext) { return "Videos" }
        if documentExts.contains(ext) { return "Documents" }
        if spreadsheetExts.contains(ext) { return "Spreadsheets" }
        if audioExts.contains(ext) { return "Audio" }
        if archiveExts.contains(ext) { return "Archives" }
        if codeExts.contains(ext) { return "Code" }
        return "Other"
    }

    nonisolated static func buildCategoryPlan(entries: [AgentExecutor.OrganizableEntry]) -> [FolderCategoryPlan] {
        var buckets: [String: [String]] = [:]
        for entry in entries {
            let cat = categoryName(for: entry)
            buckets[cat, default: []].append(entry.name)
        }
        return categoryOrder.compactMap { cat in
            guard let files = buckets[cat], !files.isEmpty else { return nil }
            return FolderCategoryPlan(name: cat, files: files)
        }
    }

    /// Pure testable planner for any explicit directory URL.
    nonisolated static func buildCategoryPlanInDirectory(_ folderURL: URL, limit: Int = 500) -> [FolderCategoryPlan] {
        let entries = AgentExecutor.listOrganizableEntriesInDirectory(folderURL, limit: limit)
        return buildCategoryPlan(entries: entries)
    }

    /// Safe planner restricted to allowed user folders (Desktop, Downloads, Documents, etc.).
    nonisolated static func buildCategoryPlan(in folderURL: URL, limit: Int = 500) -> [FolderCategoryPlan] {
        let entries = AgentExecutor.listOrganizableEntries(in: folderURL, limit: limit)
        return buildCategoryPlan(entries: entries)
    }
}

/// Deterministic zero-latency parser and resolver for Finder file-move requests
/// (e.g. "Okay now please move all the screenshots into images", "Move all PDFs to Documents",
/// "Move app shortcuts into Shortcuts", and Arabic equivalents).
struct MoveFilesIntent: Equatable, Sendable {
    enum FileFilter: Equatable, Sendable {
        case screenshots
        case screenRecordings
        case images
        case videos
        case documents
        case spreadsheets
        case audio
        case archives
        case code
        case shortcuts
        case allFiles
        case fileExtension(String)
        case nameContains(String)

        var displayName: String {
            switch self {
            case .screenshots: return "screenshots"
            case .screenRecordings: return "screen recordings"
            case .images: return "images"
            case .videos: return "videos"
            case .documents: return "documents"
            case .spreadsheets: return "spreadsheets"
            case .audio: return "audio files"
            case .archives: return "archives"
            case .code: return "code files"
            case .shortcuts: return "shortcuts"
            case .allFiles: return "files"
            case .fileExtension(let ext): return ".\(ext) files"
            case .nameContains(let kw): return "“\(kw)” files"
            }
        }

        nonisolated func matches(_ entry: AgentExecutor.OrganizableEntry) -> Bool {
            let norm = AgentExecutor.normalizeFilenameForMatch(entry.name)
            switch self {
            case .screenshots:
                return !entry.isShortcut && (norm.contains("screenshot") || norm.contains("screen shot"))
            case .screenRecordings:
                if entry.isShortcut { return false }
                if norm.contains("screen recording") { return true }
                return norm.contains("recording") && FolderOrganizer.categoryName(for: entry) == "Videos"
            case .images:
                return FolderOrganizer.categoryName(for: entry) == "Images"
            case .videos:
                return FolderOrganizer.categoryName(for: entry) == "Videos"
            case .documents:
                return FolderOrganizer.categoryName(for: entry) == "Documents"
            case .spreadsheets:
                return FolderOrganizer.categoryName(for: entry) == "Spreadsheets"
            case .audio:
                return FolderOrganizer.categoryName(for: entry) == "Audio"
            case .archives:
                return FolderOrganizer.categoryName(for: entry) == "Archives"
            case .code:
                return FolderOrganizer.categoryName(for: entry) == "Code"
            case .shortcuts:
                return entry.isShortcut
            case .allFiles:
                return true
            case .fileExtension(let ext):
                return !entry.isShortcut && entry.url.pathExtension.lowercased() == ext
            case .nameContains(let kw):
                return norm.contains(kw)
            }
        }
    }

    enum Resolution: Equatable {
        case plan(AgentStep)
        case noMatches(String)
    }

    let filter: FileFilter
    let destinationFolder: String
    let sourceFolder: String?

    nonisolated static func parse(_ raw: String) -> MoveFilesIntent? {
        var text = raw.trimmingCharacters(in: CharacterSet(charactersIn: " \t\n\r.,!?؟،؛"))
        guard !text.isEmpty, text.count <= 220 else { return nil }
        let leadIns = #"(?i)^(?:(?:okay|ok|alright|hey|hi|please|now|so|well|just|can\s+you|could\s+you|would\s+you|anees|من\s+فضلك|لو\s+سمحت|طيب|حسنا|الآن|أنيس)[,\s]+)+"#
        if let r = text.range(of: leadIns, options: .regularExpression) {
            text = String(text[r.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        // Parse English: "move/put/transfer [all] [the] <filter> [from/on/in <source>] into/to/in/inside [the] <dest> [folder]"
        let enPattern = #"(?i)^(?:move|put|transfer|place)\s+(.+?)\s+(?:into|to|inside|in)\s+(.+)$"#
        let arPattern = #"^(?:انقل|نقل|حط)\s+(.+?)\s+(?:إلى|الى|داخل|في|ل)\s+(.+)$"#
        let rawFilterPart: String
        let rawDestPart: String
        if let regex = try? NSRegularExpression(pattern: enPattern),
           let m = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
           let r1 = Range(m.range(at: 1), in: text),
           let r2 = Range(m.range(at: 2), in: text) {
            rawFilterPart = String(text[r1]).trimmingCharacters(in: .whitespacesAndNewlines)
            rawDestPart = String(text[r2]).trimmingCharacters(in: .whitespacesAndNewlines)
        } else if let regex = try? NSRegularExpression(pattern: arPattern),
                  let m = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  let r1 = Range(m.range(at: 1), in: text),
                  let r2 = Range(m.range(at: 2), in: text) {
            rawFilterPart = String(text[r1]).trimmingCharacters(in: .whitespacesAndNewlines)
            rawDestPart = String(text[r2]).trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            return nil
        }

        let lowerFilterRaw = rawFilterPart.lowercased()
        let lowerDestRaw = rawDestPart.lowercased()
        // Reject pointer/window/selection moves and coordinate destinations.
        let nonFileTarget = #"\b(?:mouse|cursor|pointer|window|focus|selection|selected\s+text|tab|tabs|slider|scrollbar|caret)\b"#
        if lowerFilterRaw.range(of: nonFileTarget, options: .regularExpression) != nil { return nil }
        let nonFolderDest = #"^(?:\d+\s*,?\s*\d+|the\s+)?(?:left|right|top|bottom|up|down|center|middle|front|back|screen|display|monitor)$"#
        if lowerDestRaw.range(of: nonFolderDest, options: .regularExpression) != nil { return nil }
        if lowerDestRaw.range(of: #"^\d+\s*,?\s*\d+$"#, options: .regularExpression) != nil { return nil }

        // Extract optional explicit source folder (e.g. "all screenshots from Desktop")
        var filterChunk = rawFilterPart
        var sourceFolder: String? = nil
        if let srcRegex = try? NSRegularExpression(pattern: #"(?i)^(.+?)\s+(?:from|on|in)\s+(?:the\s+)?(desktop|downloads|documents|pictures|movies|music)(?:\s+folder)?$"#),
           let m = srcRegex.firstMatch(in: filterChunk, range: NSRange(filterChunk.startIndex..., in: filterChunk)),
           let r1 = Range(m.range(at: 1), in: filterChunk),
           let r2 = Range(m.range(at: 2), in: filterChunk) {
            let extractedFilter = String(filterChunk[r1]).trimmingCharacters(in: .whitespacesAndNewlines)
            let extractedSource = String(filterChunk[r2])
            filterChunk = extractedFilter
            sourceFolder = AgentExecutor.canonicalFolderName(extractedSource)
        }

        // Clean destination folder name
        var dest = rawDestPart
            .replacingOccurrences(of: #"(?i)^(?:the\s+|my\s+|مجلد\s+|فولدر\s+)+"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"(?i)\s+(?:folder|directory|subfolder|dir)$"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: " \t\n\r.,!?؟،؛\"'“”"))
        guard let sanitizedDest = AgentExecutor.sanitizeCategoryFolderName(dest), !sanitizedDest.isEmpty else {
            return nil
        }
        // Normalize lowercase ASCII single-word destinations (e.g. "images" -> "Images")
        let normalizedDest: String
        if sanitizedDest == sanitizedDest.lowercased(),
           let first = sanitizedDest.first, first.isASCII && first.isLetter {
            normalizedDest = sanitizedDest.prefix(1).uppercased() + sanitizedDest.dropFirst()
        } else {
            normalizedDest = sanitizedDest
        }

        guard let filter = parseFilter(filterChunk) else { return nil }
        return MoveFilesIntent(filter: filter, destinationFolder: normalizedDest, sourceFolder: sourceFolder)
    }

    private nonisolated static func parseFilter(_ raw: String) -> FileFilter? {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        cleaned = cleaned.replacingOccurrences(
            of: #"(?i)^(?:all\s+(?:of\s+)?|every\s+|the\s+|these\s+|those\s+|my\s+|كل\s+|جميع\s+|هذه\s+)+"#,
            with: "",
            options: .regularExpression
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }
        let lower = cleaned.lowercased()

        // Explicit well-known categories
        if lower == "screenshot" || lower == "screenshots" || lower == "screen shot" || lower == "screen shots" ||
            lower == "screenshot files" || lower == "screen shot files" ||
            cleaned.contains("سكرين شوت") || cleaned.contains("لقطات الشاشة") {
            return .screenshots
        }
        if lower == "screen recording" || lower == "screen recordings" || lower == "recordings" || lower == "recording" ||
            lower == "screen recording files" || cleaned.contains("تسجيلات الشاشة") {
            return .screenRecordings
        }
        if ["image", "images", "photo", "photos", "picture", "pictures", "pic", "pics", "image files", "photo files"].contains(lower) ||
            cleaned.contains("الصور") || cleaned == "صور" {
            return .images
        }
        if ["video", "videos", "movie", "movies", "clip", "clips", "video files"].contains(lower) ||
            cleaned.contains("الفيديوهات") || cleaned == "فيديوهات" {
            return .videos
        }
        if ["document", "documents", "doc", "docs", "document files"].contains(lower) ||
            cleaned.contains("المستندات") || cleaned == "مستندات" {
            return .documents
        }
        if ["spreadsheet", "spreadsheets", "excel", "excel files", "sheets", "csvs", "csv files"].contains(lower) {
            return .spreadsheets
        }
        if ["audio", "audio files", "music", "songs", "sound files"].contains(lower) ||
            cleaned.contains("الصوتيات") {
            return .audio
        }
        if ["archive", "archives", "zip", "zips", "zip files", "dmg", "dmgs", "dmg files", "compressed files"].contains(lower) {
            return .archives
        }
        if ["code", "code files", "scripts", "source files"].contains(lower) {
            return .code
        }
        if ["shortcut", "shortcuts", "app shortcut", "app shortcuts", "alias", "aliases", "app alias", "app aliases", "apps", "app links", "symlinks"].contains(lower) ||
            cleaned.contains("الاختصارات") || cleaned == "اختصارات" {
            return .shortcuts
        }
        if ["file", "files", "items", "everything", "them"].contains(lower) ||
            cleaned.contains("الملفات") || cleaned == "ملفات" {
            return .allFiles
        }

        // Explicit extension patterns: "pdfs", "pdf files", ".png files", "movs", "jpgs"
        let extTrimmed = lower
            .replacingOccurrences(of: #"^\."#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\s+files?$"#, with: "", options: .regularExpression)
        let knownExts: Set<String> = [
            "pdf", "png", "jpg", "jpeg", "heic", "webp", "gif", "svg",
            "mov", "mp4", "mkv", "avi", "webm",
            "doc", "docx", "txt", "md", "rtf", "ppt", "pptx", "xls", "xlsx", "csv",
            "mp3", "wav", "m4a", "zip", "dmg", "pkg", "tar", "gz", "json", "swift", "py", "js", "ts"
        ]
        if knownExts.contains(extTrimmed) {
            return .fileExtension(extTrimmed)
        }
        if extTrimmed.hasSuffix("s"), extTrimmed.count >= 3 {
            let singular = String(extTrimmed.dropLast())
            if knownExts.contains(singular) {
                return .fileExtension(singular)
            }
        }

        // Named file filter: "<keyword> files" (e.g. "invoice files", "report files")
        if lower.hasSuffix(" files") || lower.hasSuffix(" file") {
            let kw = lower.replacingOccurrences(of: #"\s+files?$"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if kw.count >= 2 && kw.count <= 40 {
                return .nameContains(kw)
            }
        }
        return nil
    }

    /// Resolves matching files in `folderURL` and builds a single non-destructive `organize_folder` step.
    nonisolated func resolve(in folderURL: URL, folderDisplayName: String) -> Resolution {
        let entries = AgentExecutor.listOrganizableEntriesInDirectory(folderURL, limit: 1000)
        let matched = entries.filter { filter.matches($0) }
        guard !matched.isEmpty else {
            return .noMatches("No matching \(filter.displayName) found in \(folderDisplayName).")
        }
        var targetDest = destinationFolder
        if let rawItems = try? FileManager.default.contentsOfDirectory(
            at: folderURL,
            includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey],
            options: [.skipsHiddenFiles]
        ) {
            for item in rawItems {
                if let vals = try? item.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey]),
                   vals.isDirectory == true, vals.isPackage != true,
                   item.lastPathComponent.lowercased() == destinationFolder.lowercased() {
                    targetDest = item.lastPathComponent
                    break
                }
            }
        }
        let step = AgentStep(
            thought: "Move \(matched.count) \(filter.displayName) into \(targetDest) in \(folderDisplayName)",
            action: .organizeFolder(
                folder: folderDisplayName,
                categories: [FolderCategoryPlan(name: targetDest, files: matched.map(\.name))]
            )
        )
        return .plan(step)
    }
}
#endif
