#if os(macOS)
import AppKit
import SwiftUI

/// Visual style for display-only screen annotations.
enum AnnotationStyle: Equatable {
    case highlight, circle, arrow
}

/// A model can supply only the position of a requested visible control.
/// The verb, target process, and any typed text come from the local user.
struct DesktopIntent {
    let annotationStyle: AnnotationStyle?
    var annotate: Bool { annotationStyle != nil }
    let click: Bool
    let label: String

    static func parse(_ request: String) -> DesktopIntent? {
        var text = request.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count <= 120, !text.contains(where: \.isNewline) else { return nil }
        if text.hasSuffix(".") { text.removeLast() }
        let lower = text.lowercased()
        let styledPrefixes: [(String, AnnotationStyle?)] = [
            ("highlight ", .highlight), ("mark ", .highlight), ("حدد ", .highlight),
            ("circle ", .circle), ("حوط ", .circle),
            ("show me where ", .arrow), ("point out ", .arrow), ("arrow to ", .arrow), ("arrow ", .arrow),
            ("أشر إلى ", .arrow), ("اشر الى ", .arrow),
            ("click on ", nil), ("click ", nil), ("move the cursor to ", nil), ("move to ", nil), ("point to ", nil)
        ]
        for (prefix, style) in styledPrefixes where lower.hasPrefix(prefix) {
            var label = String(text.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
            if prefix == "show me where ", label.lowercased().hasSuffix(" is") { label.removeLast(3) }
            if label.lowercased().hasPrefix("the ") { label.removeFirst(4) }
            if label.lowercased().hasSuffix(" button") { label.removeLast(7) }
            guard !label.isEmpty, !label.lowercased().hasPrefix("at "),
                  label.rangeOfCharacter(from: .letters) != nil,
                  label.range(of: #"(?i)\b(and|then|type|press|delete|send|submit|purchase|buy|install|pay|confirm|approve|allow)\b|[\p{Cc}\p{Cf};]"#, options: .regularExpression) == nil else { return nil }
            return DesktopIntent(annotationStyle: style, click: prefix.hasPrefix("click"), label: label)
        }
        return nil
    }

    func input(x: Int, y: Int) -> DesktopInput { click ? .click(x, y) : .move(x, y) }

    func resolveMatch(_ labels: [DesktopLabel]) throws -> (input: DesktopInput, bounds: CGRect?)? {
        let hits = labels.filter { $0.text.localizedCaseInsensitiveCompare(label) == .orderedSame }
        guard hits.count < 2 else { throw ScreenFailure(message: "I found multiple matches. Use a more specific target.") }
        guard let hit = hits.first else { return nil }
        return (input(x: hit.x, y: hit.y), hit.rect)
    }

    func resolve(_ labels: [DesktopLabel]) throws -> DesktopInput? {
        try resolveMatch(labels)?.input
    }

    func coordinates(_ response: String) -> DesktopInput? {
        guard response.utf8.count <= 128 else { return nil }
        let compact = response.filter { !$0.isWhitespace }
        guard let values = try? JSONDecoder().decode([String: Int].self, from: Data(response.utf8)),
              let x = values["x"], let y = values["y"], (0...1000).contains(x), (0...1000).contains(y),
              compact == "{\"x\":\(x),\"y\":\(y)}" || compact == "{\"y\":\(y),\"x\":\(x)}" else { return nil }
        return input(x: x, y: y)
    }
}

extension DesktopInput {
    var point: CGPoint? {
        switch self {
        case .move(let x, let y), .click(let x, let y):
            return CGPoint(x: Double(x) / 1000, y: Double(y) / 1000)
        default: return nil
        }
    }
}

enum DesktopChange {
    /// Compare the target neighborhood, or the whole view for keyboard
    /// input. This supplements application, window and focus checks.
    static func stable(_ old: DesktopFrame, _ new: DesktopFrame, _ input: DesktopInput) -> Bool {
        guard old.display == new.display, old.image.width == new.image.width,
              old.image.height == new.image.height else { return false }
        if old.stamp == new.stamp { return true }
        let size = CGSize(width: old.image.width, height: old.image.height)
        var region = CGRect(origin: .zero, size: size)
        if let point = input.point {
            region = region.intersection(CGRect(x: size.width * point.x - 48, y: size.height * point.y - 32,
                                                width: 96, height: 64).integral)
        }
        func sample(_ image: CGImage) -> [UInt8]? {
            guard let crop = image.cropping(to: region) else { return nil }
            var bytes = [UInt8](repeating: 0, count: 64 * 48)
            let ok = bytes.withUnsafeMutableBytes { buffer -> Bool in
                guard let context = CGContext(data: buffer.baseAddress, width: 64, height: 48, bitsPerComponent: 8,
                                              bytesPerRow: 64, space: CGColorSpaceCreateDeviceGray(),
                                              bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
                context.draw(crop, in: CGRect(x: 0, y: 0, width: 64, height: 48))
                return true
            }
            return ok ? bytes : nil
        }
        guard let a = sample(old.image), let b = sample(new.image) else { return false }
        return zip(a, b).filter { abs(Int($0) - Int($1)) > 20 }.count < 70
    }

    enum Extent: Equatable { case none, small, large }

    /// How much of the screen differs after a step. The pointer itself and a menu-bar clock stay
    /// below the threshold. A video that is playing counts as a change.
    static func extent(_ old: DesktopFrame, _ new: DesktopFrame) -> Extent {
        guard old.display == new.display, old.image.width == new.image.width,
              old.image.height == new.image.height else { return .large }
        if old.stamp == new.stamp { return .none }
        let w = 160, h = 100
        func sample(_ image: CGImage) -> [UInt8]? {
            var bytes = [UInt8](repeating: 0, count: w * h)
            let ok = bytes.withUnsafeMutableBytes { buffer -> Bool in
                guard let context = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                              bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(),
                                              bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
                context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
                return true
            }
            return ok ? bytes : nil
        }
        guard let a = sample(old.image), let b = sample(new.image) else { return .large }
        let changed = zip(a, b).filter { abs(Int($0) - Int($1)) > 14 }.count
        return changed < 24 ? .none : changed < 640 ? .small : .large
    }

    /// Checks whether a drag stroke between normalized 0–1000 points produced almost no
    /// visible pixel change inside its padded bounding box (e.g. an eraser drag missing
    /// a drawn shape or a drag performed with an inactive tool).
    static func dragRegionUnchanged(_ old: DesktopFrame, _ new: DesktopFrame,
                                    fromX: Int, fromY: Int, toX: Int, toY: Int) -> Bool {
        guard old.display == new.display, old.image.width == new.image.width,
              old.image.height == new.image.height else { return false }
        if old.stamp == new.stamp { return true }
        let width = CGFloat(old.image.width)
        let height = CGFloat(old.image.height)
        guard width > 0, height > 0 else { return false }
        let x1 = width * CGFloat(max(0, min(1000, fromX))) / 1000.0
        let y1 = height * CGFloat(max(0, min(1000, fromY))) / 1000.0
        let x2 = width * CGFloat(max(0, min(1000, toX))) / 1000.0
        let y2 = height * CGFloat(max(0, min(1000, toY))) / 1000.0
        let pad = max(36.0, min(width, height) * 0.03)
        let full = CGRect(x: 0, y: 0, width: width, height: height)
        let region = CGRect(
            x: min(x1, x2) - pad,
            y: min(y1, y2) - pad,
            width: abs(x2 - x1) + pad * 2,
            height: abs(y2 - y1) + pad * 2
        ).intersection(full).integral
        guard !region.isNull, region.width >= 8, region.height >= 8 else { return false }

        let sampleW = max(16, min(160, Int(region.width)))
        let sampleH = max(16, min(160, Int(region.height)))
        func sample(_ image: CGImage) -> [UInt8]? {
            guard let crop = image.cropping(to: region) else { return nil }
            var bytes = [UInt8](repeating: 0, count: sampleW * sampleH)
            let ok = bytes.withUnsafeMutableBytes { buffer -> Bool in
                guard let context = CGContext(data: buffer.baseAddress, width: sampleW, height: sampleH,
                                              bitsPerComponent: 8, bytesPerRow: sampleW,
                                              space: CGColorSpaceCreateDeviceGray(),
                                              bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
                context.draw(crop, in: CGRect(x: 0, y: 0, width: sampleW, height: sampleH))
                return true
            }
            return ok ? bytes : nil
        }
        guard let a = sample(old.image), let b = sample(new.image) else { return false }
        return zip(a, b).filter { abs(Int($0) - Int($1)) > 15 }.count < 6
    }

    /// Normalized 0–1000 display-grid bounds of the drawable canvas interior inside a paint app.
    struct PaintCanvasBounds: Equatable, Sendable {
        let minX: Int
        let minY: Int
        let maxX: Int
        let maxY: Int

        static let standard = PaintCanvasBounds(minX: 65, minY: 72, maxX: 985, maxY: 970)

        /// Maps a canvas-relative 0–1000 coordinate into the 0–1000 display grid,
        /// inset slightly so strokes never collide with toolbar chrome or window borders.
        func toDisplayGrid(x: Int, y: Int, padding: Int = 10) -> (x: Int, y: Int) {
            let safeMinX = min(maxX - 40, minX + padding)
            let safeMaxX = max(safeMinX + 40, maxX - padding)
            let safeMinY = min(maxY - 40, minY + padding)
            let safeMaxY = max(safeMinY + 40, maxY - padding)
            let cx = max(0, min(1000, x))
            let cy = max(0, min(1000, y))
            let gx = safeMinX + Int((Double(safeMaxX - safeMinX) * Double(cx) / 1000.0).rounded())
            let gy = safeMinY + Int((Double(safeMaxY - safeMinY) * Double(cy) / 1000.0).rounded())
            return (max(safeMinX, min(safeMaxX, gx)), max(safeMinY, min(safeMaxY, gy)))
        }

        /// Canvas width divided by its height in real pixels, for drawing round circles.
        func aspect(in image: CGImage) -> CGFloat {
            let start = toDisplayGrid(x: 0, y: 0), end = toDisplayGrid(x: 1000, y: 1000)
            return CGFloat((end.x - start.x) * image.width) / CGFloat(max(1, (end.y - start.y) * image.height))
        }
    }

    /// Infers the interior canvas bounds of a paint app from its actual on-screen window rect
    /// (when available) plus Accessibility/OCR toolbar labels, excluding left tool palettes,
    /// top title/toolbars, optional right inspector rails, and anything outside the window.
    static func inferPaintCanvasBounds(labels: [DesktopLabel],
                                       windowBounds: PaintCanvasBounds? = nil) -> PaintCanvasBounds {
        let win = windowBounds ?? PaintCanvasBounds(minX: 0, minY: 0, maxX: 1000, maxY: 1000)
        var leftEdge = min(win.maxX - 200, win.minX + 62)
        var topEdge = min(win.maxY - 200, win.minY + 68)
        var rightEdge = min(985, win.maxX - 16)
        let bottomEdge = min(970, win.maxY - 16)

        let leftRailControls = labels.filter {
            $0.x >= win.minX && $0.x < win.minX + 135 && $0.y > win.minY + 45 && $0.y < win.maxY - 30
        }
        if !leftRailControls.isEmpty {
            let maxRight = leftRailControls.map { label -> Int in
                if let rect = label.rect { return Int((rect.maxX * 1000.0).rounded()) + 12 }
                return label.x + 28
            }.max() ?? leftEdge
            leftEdge = max(win.minX + 48, min(win.minX + 150, maxRight))
        }

        let topBarControls = labels.filter {
            $0.y >= win.minY && $0.y < win.minY + 115 && $0.x >= leftEdge - 20 && $0.x <= win.maxX
        }
        if !topBarControls.isEmpty {
            let maxBottom = topBarControls.map { label -> Int in
                if let rect = label.rect { return Int((rect.maxY * 1000.0).rounded()) + 12 }
                return label.y + 24
            }.max() ?? topEdge
            topEdge = max(win.minY + 56, min(win.minY + 135, maxBottom))
        }

        let rightRailControls = labels.filter {
            $0.x > win.maxX - 165 && $0.x <= win.maxX && $0.y > topEdge + 30 && $0.y < win.maxY - 40
        }
        if rightRailControls.count >= 4 {
            let minLeft = rightRailControls.map { label -> Int in
                if let rect = label.rect { return Int((rect.minX * 1000.0).rounded()) - 12 }
                return label.x - 28
            }.min() ?? rightEdge
            rightEdge = max(win.maxX - 280, min(win.maxX - 16, minLeft))
        }

        guard rightEdge - leftEdge >= 220, bottomEdge - topEdge >= 200 else {
            return windowBounds != nil
                ? PaintCanvasBounds(minX: win.minX + 52, minY: win.minY + 58,
                                    maxX: max(win.minX + 260, win.maxX - 14),
                                    maxY: max(win.minY + 240, win.maxY - 14))
                : .standard
        }
        return PaintCanvasBounds(minX: leftEdge, minY: topEdge, maxX: rightEdge, maxY: bottomEdge)
    }

    /// Counts non-background "ink" pixels inside a paint canvas region on a live frame.
    /// Uses a high enough grayscale sampling resolution (up to 400×260) that 1-px pencil/line
    /// strokes stand out clearly from a solid light or dark canvas background.
    static func canvasInkPixelCount(_ frame: DesktopFrame, bounds: PaintCanvasBounds = .standard) -> Int? {
        inkSample(frame, bounds: bounds)?.ink.reduce(0) { $1 ? $0 + 1 : $0 }
    }

    /// Where the canvas already has ink, in canvas-relative 0–1000 units (one point per 10×10 cell).
    static func canvasInkPoints(_ frame: DesktopFrame, bounds: PaintCanvasBounds) -> [CGPoint] {
        guard let sample = inkSample(frame, bounds: bounds) else { return [] }
        let origin = bounds.toDisplayGrid(x: 0, y: 0), end = bounds.toDisplayGrid(x: 1000, y: 1000)
        let sx = 1000 / CGFloat(frame.image.width), sy = 1000 / CGFloat(frame.image.height)
        var cells: Set<Int> = []
        for (index, isInk) in sample.ink.enumerated() where isInk {
            let gx = (sample.region.minX + (CGFloat(index % sample.width) + 0.5) / CGFloat(sample.width) * sample.region.width) * sx
            let gy = (sample.region.minY + (CGFloat(index / sample.width) + 0.5) / CGFloat(sample.height) * sample.region.height) * sy
            let x = (gx - CGFloat(origin.x)) / CGFloat(end.x - origin.x) * 100
            let y = (gy - CGFloat(origin.y)) / CGFloat(end.y - origin.y) * 100
            if (0..<100).contains(x), (0..<100).contains(y) { cells.insert(Int(y) * 100 + Int(x)) }
        }
        return cells.map { CGPoint(x: Double($0 % 100) * 10 + 5, y: Double($0 / 100) * 10 + 5) }
    }

    private static func inkSample(_ frame: DesktopFrame, bounds: PaintCanvasBounds)
        -> (ink: [Bool], width: Int, height: Int, region: CGRect)? {
        let width = CGFloat(frame.image.width)
        let height = CGFloat(frame.image.height)
        guard width >= 64, height >= 64 else { return nil }

        // Inset inside bounds to avoid sampling window borders, rounded corners, or canvas drop shadows.
        let insetX = max(12, (bounds.maxX - bounds.minX) / 28)
        let insetY = max(12, (bounds.maxY - bounds.minY) / 28)
        let x0 = width * CGFloat(max(0, min(990, bounds.minX + insetX))) / 1000.0
        let y0 = height * CGFloat(max(0, min(990, bounds.minY + insetY))) / 1000.0
        let x1 = width * CGFloat(max(10, min(1000, bounds.maxX - insetX))) / 1000.0
        let y1 = height * CGFloat(max(10, min(1000, bounds.maxY - insetY))) / 1000.0
        guard x1 - x0 >= 24, y1 - y0 >= 24 else { return nil }

        let region = CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0).integral
        guard let crop = frame.image.cropping(to: region) else { return nil }
        let sampleW = max(64, min(400, Int(region.width)))
        let sampleH = max(48, min(260, Int(region.height)))
        var bytes = [UInt8](repeating: 0, count: sampleW * sampleH)
        let ok = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: sampleW, height: sampleH,
                                          bitsPerComponent: 8, bytesPerRow: sampleW,
                                          space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.interpolationQuality = .low
            context.draw(crop, in: CGRect(x: 0, y: 0, width: sampleW, height: sampleH))
            return true
        }
        guard ok else { return nil }

        // Find dominant background luminance via 16-level histogram mode.
        var buckets = [Int](repeating: 0, count: 16)
        for v in bytes { buckets[Int(v >> 4)] += 1 }
        let modeBucket = buckets.enumerated().max(by: { $0.element < $1.element })?.offset ?? 15
        let bgLow = modeBucket * 16
        let bgHigh = bgLow + 15
        var bgSum = 0
        var bgCount = 0
        for v in bytes {
            let iv = Int(v)
            if iv >= bgLow && iv <= bgHigh {
                bgSum += iv
                bgCount += 1
            }
        }
        let bg = bgCount > 0 ? bgSum / bgCount : 255
        return (bytes.map { abs(Int($0) - bg) > 16 }, sampleW, sampleH, region)
    }

    /// Returns `true` if drawn strokes/ink are detected inside the paint canvas bounds.
    static func canvasHasInk(_ frame: DesktopFrame, bounds: PaintCanvasBounds = .standard) -> Bool {
        guard let ink = canvasInkPixelCount(frame, bounds: bounds) else { return false }
        return ink >= 10
    }

    /// Checks whether a normalized 0–1000 rectangular region changed visually between two frames
    /// (used to verify `canvas_shapes` strokes produced visible drawing on the canvas).
    static func regionChanged(_ old: DesktopFrame, _ new: DesktopFrame,
                              minX: Int, minY: Int, maxX: Int, maxY: Int) -> Bool {
        guard old.display == new.display, old.image.width == new.image.width,
              old.image.height == new.image.height else { return true }
        if old.stamp == new.stamp { return false }
        let width = CGFloat(old.image.width)
        let height = CGFloat(old.image.height)
        guard width > 0, height > 0 else { return true }
        let pad = max(24.0, min(width, height) * 0.02)
        let x0 = max(0, width * CGFloat(max(0, min(1000, minX))) / 1000.0 - pad)
        let y0 = max(0, height * CGFloat(max(0, min(1000, minY))) / 1000.0 - pad)
        let x1 = min(width, width * CGFloat(max(0, min(1000, maxX))) / 1000.0 + pad)
        let y1 = min(height, height * CGFloat(max(0, min(1000, maxY))) / 1000.0 + pad)
        let region = CGRect(x: x0, y: y0, width: max(8, x1 - x0), height: max(8, y1 - y0)).integral
        guard !region.isNull, region.width >= 8, region.height >= 8 else { return true }
        let sampleW = max(32, min(240, Int(region.width)))
        let sampleH = max(32, min(240, Int(region.height)))
        func sample(_ image: CGImage) -> [UInt8]? {
            guard let crop = image.cropping(to: region) else { return nil }
            var bytes = [UInt8](repeating: 0, count: sampleW * sampleH)
            let ok = bytes.withUnsafeMutableBytes { buffer -> Bool in
                guard let context = CGContext(data: buffer.baseAddress, width: sampleW, height: sampleH,
                                              bitsPerComponent: 8, bytesPerRow: sampleW,
                                              space: CGColorSpaceCreateDeviceGray(),
                                              bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
                context.interpolationQuality = .low
                context.draw(crop, in: CGRect(x: 0, y: 0, width: sampleW, height: sampleH))
                return true
            }
            return ok ? bytes : nil
        }
        guard let a = sample(old.image), let b = sample(new.image) else { return true }
        return zip(a, b).filter { abs(Int($0) - Int($1)) > 14 }.count >= 8
    }
}

private struct InputReviewView: View {
    let image: CGImage?
    let point: CGPoint?
    let title: String
    let app: String
    let request: String
    let safetyWarning: String?
    let arabic: Bool
    let choose: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                if safetyWarning != nil {
                    Image(systemName: "exclamationmark.shield.fill").foregroundStyle(.orange)
                }
                Text("Anees  ·  \(app)").font(.headline).lineLimit(1)
            }
            if let safetyWarning {
                Text(safetyWarning)
                    .font(.caption.bold())
                    .foregroundStyle(.orange)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 8))
            }
            Text(request).lineLimit(2)
            if let point, let image {
                Image(decorative: image, scale: 1)
                    .resizable().aspectRatio(contentMode: .fit)
                    .overlay {
                        GeometryReader { proxy in
                            Circle().stroke(.red, lineWidth: 3).background(Circle().stroke(.white, lineWidth: 6))
                                .frame(width: 18, height: 18)
                                .position(x: point.x * proxy.size.width, y: point.y * proxy.size.height)
                        }
                    }
                    .frame(maxWidth: 380, maxHeight: 220)
            }
            Text(title).font(.body.bold()).lineLimit(5)
            HStack {
                Button(arabic ? "إلغاء" : "Cancel") { choose(false) }
                Spacer()
                Button(arabic ? "موافق مرة واحدة" : "Approve once") { choose(true) }.buttonStyle(.borderedProminent)
            }
        }.padding(16).frame(width: 408).background(.regularMaterial)
    }
}

/// The review stays above the target app without taking keyboard focus.
@MainActor
final class DesktopReview {
    private var panel: NSPanel?
    private var expiry: Task<Void, Never>?
    private var callback: ((Bool) -> Void)?
    /// Whether the person reads Arabic. Set by the session.
    var inArabic: () -> Bool = { false }

    func present(_ action: DesktopInput, target: DesktopTarget, frame: DesktopFrame,
                 request: String, completion: @escaping (Bool) -> Void) {
        show(action.title, app: target.name, request: request, display: frame.display,
             image: frame.image, point: action.point, completion: completion)
    }

    func present(_ action: VoiceAction, request: String, selectionFrom: String?, completion: @escaping (Bool) -> Void) {
        let title = selectionFrom.map { "Read the selection in " + $0 + " (up to 80 characters). " + action.title + ". Review typing separately." } ?? action.title
        show(title, app: "Review app action", request: request, display: CGMainDisplayID(),
             image: nil, point: nil, completion: completion)
    }

    func presentAgentStep(_ step: AgentStep, frame: DesktopFrame, stepNumber: Int,
                          safetyWarning: String? = nil, completion: @escaping (Bool) -> Void) {
        let heading = safetyWarning == nil ? "Qwen Agent · Step \(stepNumber)" : "Safety Check · Step \(stepNumber)"
        show(step.action.title, app: heading, request: step.thought,
             display: frame.display, image: frame.image, point: step.action.primaryPoint,
             safetyWarning: safetyWarning, completion: completion)
    }

    private func show(_ title: String, app: String, request: String, display: CGDirectDisplayID,
                      image: CGImage?, point: CGPoint?, safetyWarning: String? = nil,
                      completion: @escaping (Bool) -> Void) {
        cancel()
        let arabic = inArabic()
        // A request in the person's own words stays as it is.
        func shown(_ text: String) -> String { arabic && !ArabicReply.isArabic(text) ? ArabicReply.known(text) ?? text : text }
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.level = .floating
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isReleasedWhenClosed = false
        panel.hasShadow = true
        let view = NSHostingView(rootView: InputReviewView(image: image, point: point, title: shown(title), app: shown(app),
                                                           request: shown(request), safetyWarning: safetyWarning.map { arabic ? ArabicReply.known($0) ?? "الخطوة دي محتاجة موافقتك." : $0 },
                                                           arabic: arabic) { [weak self] choice in self?.finish(choice) })
        panel.contentView = view
        panel.setContentSize(view.fittingSize)
        guard let bounds = NSScreen.screens.first(where: {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == display
        })?.visibleFrame else { completion(false); return }
        let x = (point?.x ?? 0) > 0.5 ? bounds.minX + 18 : bounds.maxX - panel.frame.width - 18
        panel.setFrameTopLeftPoint(CGPoint(x: x, y: bounds.maxY - 18))
        self.panel = panel
        callback = completion
        panel.orderFrontRegardless()
        expiry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(20)) } catch { return }
            self?.finish(false)
        }
    }

    private func finish(_ yes: Bool) {
        let done = callback
        cancel()
        done?(yes)
    }

    func cancel() {
        expiry?.cancel()
        expiry = nil
        callback = nil
        panel?.orderOut(nil)
        panel = nil
    }
}
#endif
