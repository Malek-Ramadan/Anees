import Foundation
import Vision
import ImageIO
#if os(macOS)
import ScreenCaptureKit
#endif

struct ScreenFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

struct VoiceScreenObservation {
    let image: CGImage
    let text: String
}

struct VoiceScreenPixels {
    let rgb: Data
    let width: Int
    let height: Int
}

/// Selected-screen evidence is bounded and stays in memory.
enum VoiceScreen {
    static func observe(_ url: URL) throws -> VoiceScreenObservation {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true, let size = values.fileSize, size > 0, size <= 16 * 1024 * 1024,
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Int,
              let height = info[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, width <= 20000, height <= 20000,
              width * height <= 20_000_000 else {
            throw ScreenFailure(message: "Select a readable screenshot under 16 MiB and 20 megapixels.")
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 2200,
            kCGImageSourceCreateThumbnailWithTransform: true
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw ScreenFailure(message: "Could not read the selected screenshot.")
        }
        return VoiceScreenObservation(image: image, text: (try? read(image)) ?? "")
    }

    /// Qwen’s limit. `VoiceModel.imageArea` has the limits for each model.
    static let imageArea = 147456.0

    static func pixels(_ image: CGImage, maxArea: Double = imageArea, limit: Double = imageArea) throws -> VoiceScreenPixels {
        let clampedArea = max(1024.0, min(limit, maxArea))
        let scale = min(1.0, sqrt(clampedArea / Double(image.width * image.height)))
        var width = max(32, Int(Double(image.width) * scale) / 32 * 32)
        var height = max(32, Int(Double(image.height) * scale) / 32 * 32)
        while width * height > Int(clampedArea) {
            if width >= height { width -= 32 } else { height -= 32 }
        }
        var rgba = Data(count: width * height * 4)
        let rendered = rgba.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return false }
            context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard rendered else { throw ScreenFailure(message: "Could not resize the selected frame.") }
        var rgb = Data(count: width * height * 3)
        rgb.withUnsafeMutableBytes { dst in
            rgba.withUnsafeBytes { src in
                let input = src.bindMemory(to: UInt8.self)
                let output = dst.bindMemory(to: UInt8.self)
                for i in 0..<(width * height) {
                    output[3*i] = input[4*i]
                    output[3*i+1] = input[4*i+1]
                    output[3*i+2] = input[4*i+2]
                }
            }
        }
        return VoiceScreenPixels(rgb: rgb, width: width, height: height)
    }

    static func read(_ image: CGImage) throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.automaticallyDetectsLanguage = true
        let supported = try request.supportedRecognitionLanguages()
        let preferred = ["en-US", "ar-SA"].filter { supported.contains($0) }
        if !preferred.isEmpty { request.recognitionLanguages = preferred }
        try VNImageRequestHandler(cgImage: image).perform([request])
        let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
        let result = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !result.isEmpty else { throw ScreenFailure(message: "No readable text detected. Try a closer screenshot.") }
        return String(result.prefix(2000))
    }
}

#if os(macOS)
@MainActor
final class VoiceWindowPicker: NSObject, SCContentSharingPickerObserver {
    private var callback: ((Result<VoiceScreenObservation, Error>) -> Void)?
    private var epoch = UUID()

    func open(_ completion: @escaping (Result<VoiceScreenObservation, Error>) -> Void) {
        cancel()
        callback = completion
        let picker = SCContentSharingPicker.shared
        var configuration = SCContentSharingPickerConfiguration()
        configuration.allowedPickerModes = [.singleWindow]
        configuration.excludedBundleIDs = [Bundle.main.bundleIdentifier].compactMap { $0 }
        configuration.allowsChangingSelectedContent = false
        picker.defaultConfiguration = configuration
        picker.add(self)
        picker.isActive = true
        picker.present(using: .window)
    }

    func cancel() {
        epoch = UUID()
        callback = nil
        SCContentSharingPicker.shared.remove(self)
        SCContentSharingPicker.shared.isActive = false
    }

    private func resolve(_ result: Result<VoiceScreenObservation, Error>, id: UUID) {
        guard epoch == id else { return }
        let completion = callback
        cancel()
        completion?(result)
    }

    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.resolve(.failure(ScreenFailure(message: "Window sharing was cancelled.")), id: self.epoch)
        }
    }

    nonisolated func contentSharingPickerStartDidFailWithError(_ error: Error) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.resolve(.failure(error), id: self.epoch)
        }
    }

    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didUpdateWith filter: SCContentFilter, for stream: SCStream?) {
        Task { @MainActor [weak self] in
            guard let self, self.callback != nil, stream == nil else { return }
            let id = self.epoch
            do {
                let configuration = SCStreamConfiguration()
                let bounds = filter.contentRect
                guard bounds.width > 0, bounds.height > 0 else { throw ScreenFailure(message: "Window is unavailable.") }
                let scale = min(CGFloat(filter.pointPixelScale), 2200 / max(bounds.width, bounds.height))
                configuration.width = max(1, Int(bounds.width * scale))
                configuration.height = max(1, Int(bounds.height * scale))
                configuration.showsCursor = false
                configuration.capturesAudio = false
                let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
                guard self.epoch == id else { return }
                let observation = await Task.detached(priority: .userInitiated) {
                    VoiceScreenObservation(image: image, text: (try? VoiceScreen.read(image)) ?? "")
                }.value
                self.resolve(.success(observation), id: id)
            } catch { self.resolve(.failure(error), id: id) }
        }
    }
}
#endif
