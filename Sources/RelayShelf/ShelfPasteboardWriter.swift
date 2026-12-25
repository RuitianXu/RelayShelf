import AppKit
import RelayShelfCore

/// Produces pasteboard items for copy-to-clipboard and for drag sessions. The
/// drag source advertises `.copy` only, and original files are represented by
/// their URL, never moved or rewritten.
enum ShelfPasteboardWriter {
    static let itemIDsType = NSPasteboard.PasteboardType("com.relayshelf.item-ids")

    static func pasteboardItems(
        for items: [ShelfItem],
        assetsDirectory: URL
    ) -> [NSPasteboardItem] {
        var result: [NSPasteboardItem] = []
        for item in items where item.availability(assetsDirectory: assetsDirectory) == .available {
            switch item.kind {
            case .file, .folder:
                guard let path = item.referencePath else { continue }
                let pasteboardItem = NSPasteboardItem()
                pasteboardItem.setString(URL(fileURLWithPath: path).absoluteString, forType: .fileURL)
                pasteboardItem.setString(path, forType: .string)
                result.append(pasteboardItem)
            case .image:
                guard let assetURL = item.resolvedURL(assetsDirectory: assetsDirectory),
                      let data = try? Data(contentsOf: assetURL) else { continue }
                let pasteboardItem = NSPasteboardItem()
                pasteboardItem.setString(assetURL.absoluteString, forType: .fileURL)
                let png = IncomingPasteboardReader.normalizedPNG(data) ?? data
                pasteboardItem.setData(png, forType: .png)
                if let image = NSImage(data: data), let tiff = image.tiffRepresentation {
                    pasteboardItem.setData(tiff, forType: .tiff)
                }
                result.append(pasteboardItem)
            case .url:
                guard let value = item.urlString,
                      let normalized = IncomingPayloadPolicy.normalizedWebURL(value) else { continue }
                let pasteboardItem = NSPasteboardItem()
                pasteboardItem.setString(normalized, forType: .URL)
                pasteboardItem.setString(normalized, forType: .string)
                result.append(pasteboardItem)
            case .text:
                guard let text = item.text else { continue }
                let pasteboardItem = NSPasteboardItem()
                pasteboardItem.setString(text, forType: .string)
                result.append(pasteboardItem)
            }
        }
        return result
    }

    static func pasteboardItemsForDrag(
        from items: [ShelfItem],
        internalIDs: [UUID],
        assetsDirectory: URL
    ) -> [NSPasteboardItem] {
        let items = pasteboardItems(for: items, assetsDirectory: assetsDirectory)
        if let first = items.first {
            first.setPropertyList(internalIDs.map(\.uuidString), forType: itemIDsType)
        }
        return items
    }

    @discardableResult
    static func copyToGeneralPasteboard(
        items: [ShelfItem],
        assetsDirectory: URL
    ) -> Int {
        write(items: items, assetsDirectory: assetsDirectory, to: .general)
    }

    /// Shared by the explicit Copy command and the isolated UI self-test. A
    /// named pasteboard in the self-test keeps the user's real clipboard intact.
    @discardableResult
    static func write(
        items: [ShelfItem],
        assetsDirectory: URL,
        to pasteboard: NSPasteboard
    ) -> Int {
        let pasteboardItems = pasteboardItems(for: items, assetsDirectory: assetsDirectory)
        guard !pasteboardItems.isEmpty else { return 0 }
        pasteboard.clearContents()
        return pasteboard.writeObjects(pasteboardItems) ? pasteboardItems.count : 0
    }

    static func internalIDs(from pasteboard: NSPasteboard) -> [UUID]? {
        guard let strings = pasteboard.propertyList(forType: itemIDsType) as? [String] else {
            return nil
        }
        let ids = strings.compactMap(UUID.init(uuidString:))
        return ids.isEmpty ? nil : ids
    }
}
