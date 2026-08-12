import AppKit
import ImageIO
import UniformTypeIdentifiers
import Combine

/// Drop an image on the shelf, get a different format or a smaller one.
///
/// Everything is written next to the original with a suffix — nothing is
/// overwritten or moved, so a wrong click costs you a file you can delete
/// rather than an original you can't get back.
final class ImageConvertService: ObservableObject {

    enum Format: String, CaseIterable, Identifiable {
        case png, jpeg, heic, tiff
        var id: String { rawValue }

        var title: String {
            switch self {
            case .png: return "PNG"
            case .jpeg: return "JPEG"
            case .heic: return "HEIC"
            case .tiff: return "TIFF"
            }
        }

        var fileExtension: String {
            switch self {
            case .png: return "png"
            case .jpeg: return "jpg"
            case .heic: return "heic"
            case .tiff: return "tiff"
            }
        }

        var contentType: UTType {
            switch self {
            case .png: return .png
            case .jpeg: return .jpeg
            case .heic: return UTType("public.heic") ?? .jpeg
            case .tiff: return .tiff
            }
        }
    }

    enum Resize: String, CaseIterable, Identifiable {
        case half, quarter, w1024, w2048
        var id: String { rawValue }

        var title: String {
            switch self {
            case .half: return "50%"
            case .quarter: return "25%"
            case .w1024: return "1024px wide"
            case .w2048: return "2048px wide"
            }
        }

        func targetSize(for size: CGSize) -> CGSize {
            switch self {
            case .half: return CGSize(width: size.width / 2, height: size.height / 2)
            case .quarter: return CGSize(width: size.width / 4, height: size.height / 4)
            case .w1024: return Resize.scaled(size, toWidth: 1024)
            case .w2048: return Resize.scaled(size, toWidth: 2048)
            }
        }

        private static func scaled(_ size: CGSize, toWidth width: CGFloat) -> CGSize {
            guard size.width > width, size.width > 0 else { return size }
            let ratio = width / size.width
            return CGSize(width: width, height: (size.height * ratio).rounded())
        }
    }

    @Published private(set) var status: String?

    static func isImage(_ url: URL) -> Bool {
        guard let type = try? url.resourceValues(forKeys: [.contentTypeKey]).contentType else {
            return false
        }
        return type.conforms(to: .image)
    }

    /// - Returns: the URL of the new file, or nil on failure.
    @discardableResult
    func convert(_ url: URL, to format: Format, resize: Resize? = nil, quality: Double = 0.85) -> URL? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let original = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            report("Couldn't read \(url.lastPathComponent)")
            return nil
        }

        let originalSize = CGSize(width: original.width, height: original.height)
        let image: CGImage
        if let resize {
            let target = resize.targetSize(for: originalSize)
            image = Self.redraw(original, to: target) ?? original
        } else {
            image = original
        }

        let destinationURL = Self.uniqueURL(for: url, format: format, resized: resize != nil)

        guard let destination = CGImageDestinationCreateWithURL(destinationURL as CFURL,
                                                               format.contentType.identifier as CFString,
                                                               1,
                                                               nil) else {
            report("\(format.title) isn't supported on this Mac")
            return nil
        }

        let options: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
        CGImageDestinationAddImage(destination, image, options as CFDictionary)

        guard CGImageDestinationFinalize(destination) else {
            report("Couldn't write \(destinationURL.lastPathComponent)")
            return nil
        }

        report("Saved \(destinationURL.lastPathComponent)")
        return destinationURL
    }

    private static func redraw(_ image: CGImage, to size: CGSize) -> CGImage? {
        let width = max(Int(size.width.rounded()), 1)
        let height = max(Int(size.height.rounded()), 1)

        guard let context = CGContext(data: nil,
                                      width: width,
                                      height: height,
                                      bitsPerComponent: 8,
                                      bytesPerRow: 0,
                                      space: image.colorSpace ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }

        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    /// `photo.png` → `photo-small.jpg`, and `photo-small-2.jpg` if that exists.
    private static func uniqueURL(for original: URL, format: Format, resized: Bool) -> URL {
        let directory = original.deletingLastPathComponent()
        let base = original.deletingPathExtension().lastPathComponent + (resized ? "-small" : "")

        var candidate = directory.appendingPathComponent(base).appendingPathExtension(format.fileExtension)
        var counter = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = directory
                .appendingPathComponent("\(base)-\(counter)")
                .appendingPathExtension(format.fileExtension)
            counter += 1
        }
        return candidate
    }

    private func report(_ message: String) {
        status = message
        let snapshot = message
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            if self?.status == snapshot { self?.status = nil }
        }
    }
}

/// AirDrop, from the shelf.
///
/// `NSSharingService` puts up Apple's own device picker, which means no
/// Bluetooth or networking code here and no permissions to ask for.
enum AirDrop {
    static var isAvailable: Bool {
        NSSharingService(named: .sendViaAirDrop) != nil
    }

    @discardableResult
    static func send(_ urls: [URL]) -> Bool {
        guard !urls.isEmpty, let service = NSSharingService(named: .sendViaAirDrop) else {
            return false
        }
        guard service.canPerform(withItems: urls) else { return false }
        service.perform(withItems: urls)
        return true
    }
}
