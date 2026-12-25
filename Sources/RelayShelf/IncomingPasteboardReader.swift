import AppKit
import RelayShelfCore

/// Converts a drag pasteboard or an explicitly requested clipboard read into
/// cards. It never observes the clipboard on a timer.
enum IncomingPasteboardReader {
    static let supportedTypes: [NSPasteboard.PasteboardType] = [
        .fileURL, .URL, .string, .png, .tiff
    ]

    static func canRead(_ pasteboard: NSPasteboard) -> Bool {
        guard let types = pasteboard.types else { return false }
        return !Set(types).isDisjoint(with: Set(supportedTypes))
    }

    static func read(_ pasteboard: NSPasteboard, now: Date = Date()) -> [IncomingContent] {
        // 1. Files: Finder drags often also include preview TIFF/image and text.
        let referencedFiles = fileURLs(from: pasteboard)
        if !referencedFiles.isEmpty {
            return referencedFiles.map { url in
                if IncomingPayloadPolicy.isTransientFilePath(url.path),
                   let png = pngFromFile(url) {
                    return .imagePNG(png, suggestedTitle: imageTitle(for: url, now: now))
                }
                return .fileReference(url)
            }
        }

        // 2. Images beat an accompanying link (dragging an image in a browser).
        if let png = imagePNG(from: pasteboard) {
            return [.imagePNG(png, suggestedTitle: defaultImageTitle(now: now))]
        }

        // 3. Explicit link representation, then text that is exactly one link.
        if let rawURL = pasteboard.string(forType: .URL),
           let normalized = IncomingPayloadPolicy.normalizedWebURL(rawURL) {
            return [.link(normalized)]
        }
        if let text = pasteboard.string(forType: .string) {
            if let normalized = IncomingPayloadPolicy.normalizedWebURL(text) {
                return [.link(normalized)]
            }
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return [.text(text)]
            }
        }
        return []
    }

    private static func fileURLs(from pasteboard: NSPasteboard) -> [URL] {
        var result: [URL] = []
        var seen = Set<String>()
        func append(_ url: URL) {
            guard url.isFileURL else { return }
            let key = url.standardizedFileURL.path
            if seen.insert(key).inserted {
                result.append(url)
            }
        }

        let options: [NSPasteboard.ReadingOptionKey: Any] = [
            .urlReadingFileURLsOnly: true
        ]
        if let objects = pasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [NSURL] {
            for object in objects {
                append(object as URL)
            }
        }
        // Finder drags provide one pasteboard item per file, each with its own
        // public.file-url. Reading them explicitly also handles older/odd
        // suppliers for which readObjects collapses to the first item.
        for item in pasteboard.pasteboardItems ?? [] {
            if let value = item.string(forType: .fileURL),
               let url = URL(string: value) {
                append(url)
            }
        }
        if pasteboard.types?.contains(.fileURL) == true,
           let value = pasteboard.string(forType: .fileURL),
           let url = URL(string: value),
           url.isFileURL {
            append(url)
        }
        return result
    }

    private static func imagePNG(from pasteboard: NSPasteboard) -> Data? {
        let types = pasteboard.types ?? []
        if types.contains(.png), let data = pasteboard.data(forType: .png), let png = normalizedPNG(data) {
            return png
        }
        if types.contains(.tiff), let data = pasteboard.data(forType: .tiff), let png = normalizedPNG(data) {
            return png
        }
        if let image = NSImage(pasteboard: pasteboard) {
            return normalizedPNG(from: image)
        }
        return nil
    }

    private static func pngFromFile(_ url: URL) -> Data? {
        if let data = try? Data(contentsOf: url), let png = normalizedPNG(data) {
            return png
        }
        guard let image = NSImage(contentsOf: url) else { return nil }
        return normalizedPNG(from: image)
    }

    static func normalizedPNG(_ data: Data) -> Data? {
        let pngSignature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        if data.count >= pngSignature.count,
           Array(data.prefix(pngSignature.count)) == pngSignature,
           NSImage(data: data) != nil {
            return data
        }
        if let image = NSImage(data: data) {
            if let png = normalizedPNG(from: image) { return png }
        }
        if let representation = NSBitmapImageRep(data: data),
           let png = representation.representation(using: .png, properties: [:]) {
            return png
        }
        return nil
    }

    private static func normalizedPNG(from image: NSImage) -> Data? {
        if let tiff = image.tiffRepresentation,
           let representation = NSBitmapImageRep(data: tiff),
           let png = representation.representation(using: .png, properties: [:]) {
            return png
        }
        return nil
    }

    private static func imageTitle(for url: URL, now: Date) -> String {
        let name = url.deletingPathExtension().lastPathComponent
        return name.isEmpty ? defaultImageTitle(now: now) : name
    }

    private static func defaultImageTitle(now: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "HH:mm"
        return "图像 · \(formatter.string(from: now))"
    }
}
