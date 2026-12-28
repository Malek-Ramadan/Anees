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

        let sampleW = max(16, min(96, Int(region.width)))
        let sampleH = max(16, min(96, Int(region.height)))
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
}

private struct InputReviewView: View {
    let image: CGImage?
    let point: CGPoint?
    let title: String
    let app: String
    let request: String
    let safetyWarning: String?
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
                Button("Cancel") { choose(false) }
                Spacer()
                Button("Approve once") { choose(true) }.buttonStyle(.borderedProminent)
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
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.level = .floating
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isReleasedWhenClosed = false
        panel.hasShadow = true
        let view = NSHostingView(rootView: InputReviewView(image: image, point: point, title: title, app: app,
                                                           request: request, safetyWarning: safetyWarning) { [weak self] choice in self?.finish(choice) })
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
