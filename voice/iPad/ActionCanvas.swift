import SwiftUI
import AVFoundation
import Speech
import PhotosUI
import Vision
import UniformTypeIdentifiers

private enum CanvasMarkStyle { case highlight, circle, arrow }

/// A closed list of actions. A screenshot supplies pixels and label bounds only.
private enum CanvasAction {
    case mark(String, style: CanvasMarkStyle), share(String), copy(String), open(URL)

    static func parse(_ prompt: String) throws -> Self {
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.utf8.count <= 4096 else { throw CanvasIssue("Shorten this request to 4 KB or less.") }
        let lower = text.lowercased()
        let arrowPrefixes = ["point out ", "arrow to ", "arrow ", "show me where ", "أشر إلى ", "اشر الى "]
        for prefix in arrowPrefixes where lower.hasPrefix(prefix) {
            var label = String(text.dropFirst(prefix.count)).trimmingCharacters(in: CharacterSet(charactersIn: " .?!؟“”\""))
            if prefix == "show me where ", label.lowercased().hasSuffix(" is") { label.removeLast(3) }
            label = label.trimmingCharacters(in: .whitespaces)
            guard !label.isEmpty, label.count <= 100 else { throw CanvasIssue("Use a short, visible label.") }
            return .mark(label, style: .arrow)
        }
        guard let separator = text.firstIndex(where: \.isWhitespace) else { throw CanvasIssue.example }
        let verb = text[..<separator].lowercased()
        let content = text[separator...].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !content.isEmpty else { throw CanvasIssue.example }
        switch verb {
        case "highlight", "mark", "circle", "حدد", "حوط":
            let label = content.trimmingCharacters(in: CharacterSet(charactersIn: " .?!؟“”\""))
            guard !label.isEmpty, label.count <= 100 else { throw CanvasIssue("Use a short, visible label.") }
            let style: CanvasMarkStyle = (verb == "circle" || verb == "حوط") ? .circle : .highlight
            return .mark(label, style: style)
        case "copy", "انسخ": return .copy(content)
        case "share", "شارك": return .share(content)
        case "open", "افتح":
            guard content.utf8.allSatisfy({ (33...126).contains($0) && $0 != 92 }),
                  let url = URL(string: content, encodingInvalidCharacters: false),
                  url.scheme?.lowercased() == "https", url.user == nil, url.password == nil,
                  let host = url.host(), host.contains("."), !host.contains("%"),
                  host.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) ||
                      (48...57).contains($0) || $0 == 45 || $0 == 46 }) else {
                throw CanvasIssue("Use a complete HTTPS address without a login, such as https://example.com.")
            }
            return .open(url)
        default: throw CanvasIssue.example
        }
    }
}

private struct CanvasIssue: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
    static let example = CanvasIssue("Try “Highlight Search”, “Circle Save”, “Point out Save”, “Share Hello”, “Copy Hello” or “Open https://example.com”.")
}

/// Decode at a bounded size while the temporary picker file is still available.
private struct CanvasImage: Transferable {
    let image: CGImage
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { file in try CanvasImage(url: file.file) }
    }

    init(url: URL) throws {
        let scope = url.startAccessingSecurityScopedResource()
        defer { if scope { url.stopAccessingSecurityScopedResource() } }
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceShouldCacheImmediately: true,
                                        kCGImageSourceThumbnailMaxPixelSize: 2400]
        guard values.isRegularFile == true, let count = values.fileSize, (1...16_777_216).contains(count),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let details = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = details[kCGImagePropertyPixelWidth] as? Int, (1...20_000).contains(width),
              let height = details[kCGImagePropertyPixelHeight] as? Int, (1...20_000).contains(height),
              width * height <= 20_000_000,
              let decoded = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw CanvasIssue("Select an image up to 16 MiB and 20 megapixels.")
        }
        image = decoded
    }

    static func annotate(_ image: CGImage, label: String, style: CanvasMarkStyle) async throws -> CGImage {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        let supported = try request.supportedRecognitionLanguages()
        request.recognitionLanguages = ["en-US", "ar-SA"].filter { supported.contains($0) }
        try Task.checkCancellation()
        try VNImageRequestHandler(cgImage: image).perform([request])
        try Task.checkCancellation()
        let boundary = #"[\p{L}\p{M}\p{N}_]"#
        let regex = try NSRegularExpression(pattern: "(?<!" + boundary + ")" +
            NSRegularExpression.escapedPattern(for: label) + "(?!" + boundary + ")", options: .caseInsensitive)
        var match: CGRect?
        for item in request.results ?? [] {
            guard let candidate = item.topCandidates(1).first else { continue }
            let line = candidate.string
            for hit in regex.matches(in: line, range: NSRange(line.startIndex..., in: line)) {
                guard match == nil else { throw CanvasIssue("More than one match. Use a longer label or crop the image.") }
                guard let range = Range(hit.range, in: line), let rect = try candidate.boundingBox(for: range)?.boundingBox,
                      !rect.isEmpty else { throw CanvasIssue("I couldn’t locate the label precisely.") }
                match = rect
            }
        }
        guard let match else { throw CanvasIssue("No matching label. Check the spelling or use a closer screenshot.") }
        let w = image.width, h = image.height
        guard let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw CanvasIssue("I couldn’t prepare the image.") }
        // Both Vision and this bitmap context use a bottom-left origin.
        let bounds = CGRect(x: 0, y: 0, width: w, height: h)
        context.draw(image, in: bounds)
        let box = VNImageRectForNormalizedRect(match, w, h)
        let weight = max(3, CGFloat(max(w, h)) / 260)
        let circle = style == .circle
        let extent = box.insetBy(dx: -max(weight * 2, box.width * (circle ? 0.22 : 0.05)),
                                 dy: -max(weight, box.height * (circle ? 0.33 : 0.15)))
            .intersection(bounds.insetBy(dx: weight, dy: weight))
        guard !extent.isEmpty else { throw CanvasIssue("Try a larger screenshot.") }
        if style == .arrow {
            let offsetX: CGFloat = extent.minX > CGFloat(w) * 0.24 ? -max(weight * 16, 64) : max(weight * 16, 64)
            let offsetY: CGFloat = extent.maxY < CGFloat(h) * 0.76 ? max(weight * 14, 52) : -max(weight * 14, 52)
            let tip = CGPoint(x: offsetX < 0 ? extent.minX - weight : extent.maxX + weight,
                              y: offsetY > 0 ? extent.maxY + weight : extent.minY - weight)
            let tail = CGPoint(x: min(max(weight * 3, tip.x + offsetX), CGFloat(w) - weight * 3),
                               y: min(max(weight * 3, tip.y + offsetY), CGFloat(h) - weight * 3))
            let angle = atan2(tip.y - tail.y, tip.x - tail.x)
            let headLen = max(weight * 4.5, 18)
            let wing1 = CGPoint(x: tip.x - headLen * cos(angle - .pi / 6), y: tip.y - headLen * sin(angle - .pi / 6))
            let wing2 = CGPoint(x: tip.x - headLen * cos(angle + .pi / 6), y: tip.y - headLen * sin(angle + .pi / 6))
            let arrow = CGMutablePath()
            arrow.move(to: tail)
            arrow.addLine(to: tip)
            arrow.move(to: wing1)
            arrow.addLine(to: tip)
            arrow.addLine(to: wing2)
            context.setLineCap(.round)
            context.setLineJoin(.round)
            context.addPath(arrow)
            context.setStrokeColor(red: 1, green: 1, blue: 1, alpha: 0.95)
            context.setLineWidth(weight * 2.1)
            context.strokePath()
            context.addPath(arrow)
            context.setStrokeColor(red: 0.92, green: 0.42, blue: 0, alpha: 1)
            context.setLineWidth(weight * 1.2)
            context.strokePath()
        } else {
            let path = circle ? CGPath(ellipseIn: extent, transform: nil) :
                CGPath(roundedRect: extent, cornerWidth: weight, cornerHeight: weight, transform: nil)
            context.addPath(path)
            context.setStrokeColor(red: 1, green: 1, blue: 1, alpha: 0.95)
            context.setLineWidth(weight * 1.6)
            context.strokePath()
            context.addPath(path)
            context.setLineWidth(weight)
            context.setStrokeColor(red: 0.92, green: circle ? 0.08 : 0.46, blue: circle ? 0.28 : 0, alpha: 1)
            context.setFillColor(red: 1, green: 0.82, blue: 0, alpha: 0.32)
            context.drawPath(using: circle ? .stroke : .fillStroke)
        }
        guard let output = context.makeImage() else { throw CanvasIssue("The image couldn’t be rendered.") }
        return output
    }

    @MainActor static func sample() -> CGImage? {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: 840, height: 470), format: format).image { _ in
            func panel(_ color: UIColor, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) {
                color.setFill()
                UIBezierPath(roundedRect: CGRect(x: x, y: y, width: width, height: height), cornerRadius: 24).fill()
            }
            func label(_ text: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat, _ color: UIColor) {
                (text as NSString).draw(at: .init(x: x, y: y), withAttributes: [
                    .font: UIFont.systemFont(ofSize: size, weight: .semibold), .foregroundColor: color
                ])
            }
            let ink = UIColor(red: 0.06, green: 0.16, blue: 0.25, alpha: 1)
            panel(UIColor(red: 0.88, green: 0.94, blue: 0.96, alpha: 1), 0, 0, 840, 470)
            label("Reading list", 60, 48, 54, ink)
            panel(.white, 56, 152, 728, 112)
            label("Search", 96, 180, 46, ink)
            panel(ink, 534, 318, 250, 100)
            label("Save", 606, 340, 44, .white)
        }.cgImage
    }
}

@MainActor final class ActionWorkspace: ObservableObject {
    @Published var prompt = "" { didSet { review = nil; notice = nil } }
    @Published fileprivate var original: CGImage?
    @Published fileprivate var review: Review?
    @Published fileprivate var notice: String?
    @Published fileprivate var working = false
    @Published fileprivate var mic: Mic = .off
    fileprivate enum Mic { case off, authorizing, listening, finishing }
    fileprivate enum Review { case image(CGImage), copy(String), share(String), open(URL) }
    private var work: Task<Void, Never>?
    private var recognizer: SFSpeechRecognizer?
    private var speech: SFSpeechRecognitionTask?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var engine: AVAudioEngine?
    private var timer: Task<Void, Never>?
    private var pause: Task<Void, Never>?
    private var lastPartial: String?
    private var epoch = UUID()

    private func process(_ operation: @escaping @MainActor () async throws -> Void) {
        cancel()
        working = true
        notice = nil
        let id = epoch
        work = Task {
            guard id == epoch else { return }
            do { try await operation() }
            catch where id == epoch { notice = error.localizedDescription }
            catch {}
            if id == epoch { working = false; work = nil }
        }
    }

    fileprivate func load(_ image: @escaping () async throws -> CGImage) {
        original = nil
        process {
            let decoded = try await image()
            try Task.checkCancellation()
            self.original = decoded
        }
    }

    fileprivate func preview() {
        process {
            switch try CanvasAction.parse(self.prompt) {
            case .mark(let label, let style):
                guard let image = self.original else { throw CanvasIssue("Choose a screenshot or try the sample first.") }
                let result = try await CanvasImage.annotate(image, label: label, style: style)
                try Task.checkCancellation()
                self.review = .image(result)
            case .copy(let text): self.review = .copy(text)
            case .share(let text): self.review = .share(text)
            case .open(let url): self.review = .open(url)
            }
        }
    }

    func cancel() {
        epoch = UUID()
        work?.cancel()
        work = nil
        working = false
        review = nil
        cancelDictation()
    }

    func clear() {
        cancel()
        prompt = ""
        original = nil
    }

    func cancelDictation(unlessAuthorizing: Bool = false) {
        if mic == .off || (unlessAuthorizing && mic == .authorizing) { return }
        epoch = UUID()
        timer?.cancel()
        timer = nil
        pause?.cancel()
        pause = nil
        lastPartial = nil
        stopInput()
        speech?.cancel()
        speech = nil
        recognizer = nil
        request = nil
        mic = .off
    }

    private func stopInput() {
        guard let engine else { return }
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        self.engine = nil
        request?.endAudio()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    fileprivate func dictate() {
        if mic == .listening {
            pause?.cancel()
            pause = nil
            stopInput()
            mic = .finishing
            timeout(2)
            return
        }
        if mic != .off { cancelDictation(); return }
        cancel()
        notice = nil
        mic = .authorizing
        let id = epoch
        Task { [self] in
            let granted = await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0 == .authorized) }
            }
            guard epoch == id else { return }
            guard granted else {
                cancelDictation()
                notice = "Allow Speech Recognition in Settings, or type instead."
                return
            }
            guard let recognizer = SFSpeechRecognizer(), recognizer.supportsOnDeviceRecognition, recognizer.isAvailable else {
                cancelDictation()
                notice = "On-device speech is unavailable for this language. Type a request instead."
                return
            }
            let microphone = await AVAudioApplication.requestRecordPermission()
            // Permission sheets can resolve before the scene becomes active.
            for _ in 0..<20 where epoch == id && UIApplication.shared.applicationState == .inactive {
                try? await Task.sleep(for: .milliseconds(50))
            }
            guard epoch == id else { return }
            guard microphone, UIApplication.shared.applicationState == .active, recognizer.supportsOnDeviceRecognition else {
                cancelDictation()
                notice = microphone ? "Tap Dictate when the app is active." : "Allow Microphone in Settings, or type instead."
                return
            }
            do {
                let input = AVAudioEngine()
                let session = AVAudioSession.sharedInstance()
                try session.setCategory(.record, mode: .measurement)
                try session.setActive(true)
                let format = input.inputNode.outputFormat(forBus: 0)
                guard format.sampleRate > 0, format.channelCount > 0 else { throw CanvasIssue("No microphone input.") }
                let stream = SFSpeechAudioBufferRecognitionRequest()
                stream.requiresOnDeviceRecognition = true
                stream.shouldReportPartialResults = true
                stream.contextualStrings = ["Highlight", "Circle", "Point out", "Arrow", "Copy", "Share", "Open"]
                request = stream
                self.recognizer = recognizer
                speech = recognizer.recognitionTask(with: stream) { [weak self] result, error in
                    let text = result?.bestTranscription.formattedString.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    let final = result?.isFinal == true
                    let failed = error != nil
                    Task { @MainActor in
                        guard let self, self.epoch == id else { return }
                        if !text.isEmpty { self.prompt = text }
                        if failed || final {
                            self.cancelDictation()
                            if !failed && final && !text.isEmpty { self.preview() }
                            else { self.notice = "Dictation stopped. Check the text or type a request." }
                        } else if self.mic == .listening && !text.isEmpty && self.lastPartial != text {
                            self.lastPartial = text
                            self.pause?.cancel()
                            self.pause = Task { [weak self] in
                                do { try await Task.sleep(for: .milliseconds(900)) } catch { return }
                                guard let self, self.epoch == id, self.mic == .listening else { return }
                                self.dictate() // End the audio. Only a final result can create a preview.
                            }
                        }
                    }
                }
                input.inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in stream.append(buffer) }
                engine = input
                try input.start()
                mic = .listening
                timeout(15)
            } catch {
                cancelDictation()
                try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
                notice = "I couldn’t use the microphone. Type instead."
            }
        }
    }

    private func timeout(_ seconds: Int) {
        timer?.cancel()
        let id = epoch
        timer = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            guard let self, self.epoch == id else { return }
            self.cancelDictation()
            self.notice = "Dictation timed out. Edit the text and tap Preview."
        }
    }
}

@MainActor struct ActionCanvas: View {
    @ObservedObject var workspace: ActionWorkspace
    @State private var photo: PhotosPickerItem?
    @State private var files = false
    @FocusState private var editing: Bool
    @Environment(\.openURL) private var openURL
    @Environment(\.dynamicTypeSize) private var typeSize
    private var dictating: Bool { workspace.mic != .off }

    var body: some View {
        NavigationStack {
            GeometryReader { proxy in
                let wide = proxy.size.width >= 780 && !typeSize.isAccessibilitySize
                let layout = wide ? AnyLayout(HStackLayout(alignment: .top, spacing: 20)) :
                                    AnyLayout(VStackLayout(spacing: 16))
                ScrollView {
                    layout {
                        commands.frame(maxWidth: wide ? 380 : .infinity)
                        screenshot.frame(maxWidth: .infinity)
                    }.padding(16).frame(maxWidth: 1160).frame(maxWidth: .infinity)
                }
                .scrollDismissesKeyboard(.interactively)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("Actions").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                Button("Clear") { editing = false; workspace.clear() }
                    .accessibilityIdentifier("actions.clear")
            }
            .fileImporter(isPresented: $files, allowedContentTypes: [.image]) { result in
                if case .success(let url) = result { workspace.load { try CanvasImage(url: url).image } }
            }
            .onChange(of: photo) { _, item in
                guard let item else { return }
                photo = nil
                workspace.load {
                    guard let input = try await item.loadTransferable(type: CanvasImage.self) else {
                        throw CanvasIssue("Choose a still image or try Files.")
                    }
                    return input.image
                }
            }
        }
    }

    private var commands: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("On this device", systemImage: "checkmark.shield.fill")
                .font(.subheadline.bold()).foregroundStyle(.teal)
            Text("What should I do?").font(.title2.bold())
            TextField("Highlight Search", text: $workspace.prompt, axis: .vertical)
                .lineLimit(2...5).focused($editing).autocorrectionDisabled()
                .accessibilityLabel("Action request").accessibilityIdentifier("actions.prompt")
                .disabled(workspace.working || dictating)
                .padding(12).background(Color(uiColor: .secondarySystemFill), in: .rect(cornerRadius: 14))
            HStack(spacing: 12) {
                Button {
                    editing = false
                    workspace.dictate()
                } label: {
                    Label(workspace.mic == .listening ? "Finish" : dictating ? "Cancel" : "Dictate",
                          systemImage: dictating ? "stop.fill" : "mic.fill")
                }.buttonStyle(.bordered).disabled(workspace.working).accessibilityIdentifier("actions.dictate")
                if workspace.working {
                    ProgressView()
                    Button("Cancel") { workspace.cancel() }
                } else {
                    Button("Preview") { editing = false; workspace.preview() }
                        .buttonStyle(.borderedProminent).accessibilityIdentifier("actions.preview")
                        .disabled(dictating || workspace.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }.controlSize(.large)
            if dictating {
                Label(workspace.mic == .listening ? "Pause to preview · 15 seconds max" :
                        workspace.mic == .finishing ? "Finishing…" : "Checking permissions…", systemImage: "waveform")
                    .foregroundStyle(.red).font(.callout)
            }
            if let notice = workspace.notice {
                Text(notice).font(.callout).accessibilityIdentifier("actions.notice")
            }
            switch workspace.review {
            case .copy(let text):
                reviewText(text)
                Button("Copy text", systemImage: "doc.on.doc") {
                    UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier: text]], options: [.localOnly: true])
                    workspace.review = nil
                    workspace.notice = "Copied on this device."
                }.buttonStyle(.borderedProminent).accessibilityIdentifier("actions.copy")
            case .share(let text):
                reviewText(text)
                ShareLink(item: text) { Label("Share text", systemImage: "square.and.arrow.up") }
                    .buttonStyle(.borderedProminent).accessibilityIdentifier("actions.share")
            case .open(let url):
                reviewText(url.absoluteString)
                Button("Open link", systemImage: "arrow.up.right.square") {
                    workspace.review = nil
                    openURL(url) { accepted in
                        if !accepted { workspace.notice = "This link couldn’t be opened." }
                    }
                }.buttonStyle(.borderedProminent).accessibilityIdentifier("actions.open")
            case .image, .none:
                Text("Try “Circle Save”, “Point out Save”, “Copy Hello”, “Share Hello” or “Open https://example.com”.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Text("No model setup needed. Review the result before opening, copying or sharing.")
                .font(.footnote).foregroundStyle(.secondary)
        }.padding(18).frame(maxWidth: .infinity, alignment: .leading)
            .background(.background, in: .rect(cornerRadius: 22))
    }

    private func reviewText(_ value: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Divider()
            Text("Review").font(.headline)
            Text(value).fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("actions.review")
        }
    }

    private var screenshot: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Screenshot", systemImage: "photo.badge.plus").font(.headline)
            Text("Choose an image, then highlight or circle a label that appears once.")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                PhotosPicker(selection: $photo, matching: .images, preferredItemEncoding: .current) {
                    Label("Photos", systemImage: "photo")
                }
                Button("Files", systemImage: "folder") { files = true }
            }.buttonStyle(.bordered).disabled(dictating || workspace.working)
            if case .image(let image) = workspace.review {
                picture(image)
                ShareLink(item: Image(uiImage: UIImage(cgImage: image)),
                          preview: SharePreview("Annotated screenshot", image: Image(decorative: image, scale: 1))) {
                    Label("Share annotated image", systemImage: "square.and.arrow.up")
                }.buttonStyle(.borderedProminent).accessibilityIdentifier("actions.export")
            } else if let original = workspace.original {
                picture(original)
            } else {
                Button {
                    editing = false
                    workspace.original = CanvasImage.sample()
                    if workspace.prompt.isEmpty { workspace.prompt = "Highlight Search" }
                    workspace.review = nil
                    workspace.notice = nil
                } label: {
                    Label("Try sample", systemImage: "rectangle.dashed.badge.record")
                        .font(.headline).frame(maxWidth: .infinity, minHeight: 102)
                        .background(Color.accentColor.opacity(0.08), in: .rect(cornerRadius: 16))
                }.disabled(dictating || workspace.working).accessibilityIdentifier("actions.sample")
            }
            if workspace.original != nil {
                Button("Remove image", role: .destructive) {
                    workspace.cancel()
                    workspace.original = nil
                    workspace.notice = nil
                }.disabled(dictating)
            }
        }.padding(18).frame(maxWidth: .infinity, alignment: .leading)
            .background(.background, in: .rect(cornerRadius: 22))
    }

    private func picture(_ image: CGImage) -> some View {
        Image(decorative: image, scale: 1).resizable().scaledToFit().frame(maxHeight: 500)
            .accessibilityElement().accessibilityLabel("Screenshot preview").accessibilityIdentifier("actions.image")
    }
}
