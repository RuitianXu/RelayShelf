import Foundation

/// The five content kinds RelayShelf accepts from a drop or an explicit paste.
public enum ShelfItemKind: String, Codable, Sendable {
    case file
    case folder
    case image
    case url
    case text
}

/// Availability is intentionally separate from an item: a reference can stay in
/// the shelf after its original path has moved, so the UI can explain the issue.
public enum ItemAvailability: Equatable, Sendable {
    case available
    case missing
    case unreadable

    public var isAvailable: Bool { self == .available }
}

/// One card in the shelf. Local files are represented only by `referencePath`.
/// Only image data originating from a non-file source (or a transient location)
/// is copied into RelayShelf's managed assets and named by `storedAssetName`.
public struct ShelfItem: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public var kind: ShelfItemKind
    public var title: String
    public var createdAt: Date
    public var referencePath: String?
    public var storedAssetName: String?
    public var text: String?
    public var urlString: String?
    public var byteSize: Int64?

    public init(
        id: UUID = UUID(),
        kind: ShelfItemKind,
        title: String,
        createdAt: Date = Date(),
        referencePath: String? = nil,
        storedAssetName: String? = nil,
        text: String? = nil,
        urlString: String? = nil,
        byteSize: Int64? = nil
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.createdAt = createdAt
        self.referencePath = referencePath
        self.storedAssetName = storedAssetName
        self.text = text
        self.urlString = urlString
        self.byteSize = byteSize
    }

    public static func localFile(
        url: URL,
        date: Date = Date(),
        title: String? = nil
    ) -> ShelfItem {
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
        let isDirectory = values?.isDirectory ?? false
        let byteSize = (values?.fileSize).map(Int64.init)
        let fallbackTitle = url.lastPathComponent.isEmpty ? url.path : url.lastPathComponent
        return ShelfItem(
            kind: isDirectory ? .folder : .file,
            title: title ?? fallbackTitle,
            createdAt: date,
            referencePath: url.path,
            byteSize: byteSize
        )
    }

    public static func managedImage(
        assetName: String,
        title: String,
        byteSize: Int64?,
        date: Date = Date()
    ) -> ShelfItem {
        ShelfItem(
            kind: .image,
            title: title,
            createdAt: date,
            storedAssetName: assetName,
            byteSize: byteSize
        )
    }

    public static func webURL(_ value: String, date: Date = Date()) -> ShelfItem? {
        guard let normalized = IncomingPayloadPolicy.normalizedWebURL(value),
              let url = URL(string: normalized) else {
            return nil
        }
        let host = url.host?.replacingOccurrences(of: "www.", with: "") ?? normalized
        return ShelfItem(kind: .url, title: host, createdAt: date, urlString: normalized)
    }

    public static func plainText(_ value: String, date: Date = Date()) -> ShelfItem? {
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        return ShelfItem(kind: .text, title: textPreview(value), createdAt: date, text: value)
    }

    public static func textPreview(_ value: String, limit: Int = 72) -> String {
        let collapsed = value.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !collapsed.isEmpty else { return "文字" }
        if collapsed.count <= limit { return collapsed }
        return String(collapsed.prefix(limit)) + "…"
    }

    /// The original path for file references, or the managed copy for images.
    public func resolvedURL(assetsDirectory: URL) -> URL? {
        switch kind {
        case .file, .folder:
            guard let referencePath, !referencePath.isEmpty else { return nil }
            return URL(fileURLWithPath: referencePath)
        case .image:
            guard let storedAssetName,
                  let url = ShelfItem.safeAssetURL(named: storedAssetName, in: assetsDirectory) else {
                return nil
            }
            return url
        case .url:
            guard let urlString else { return nil }
            return URL(string: urlString)
        case .text:
            return nil
        }
    }

    public func availability(
        assetsDirectory: URL,
        fileManager: FileManager = .default
    ) -> ItemAvailability {
        switch kind {
        case .file, .folder:
            guard let referencePath, !referencePath.isEmpty else { return .missing }
            var isDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: referencePath, isDirectory: &isDirectory) else {
                return .missing
            }
            if isDirectory.boolValue {
                do {
                    _ = try fileManager.contentsOfDirectory(atPath: referencePath)
                    return .available
                } catch {
                    return .unreadable
                }
            }
            guard let handle = FileHandle(forReadingAtPath: referencePath) else {
                return .unreadable
            }
            try? handle.close()
            return .available
        case .image:
            guard let storedAssetName,
                  let url = ShelfItem.safeAssetURL(named: storedAssetName, in: assetsDirectory) else {
                return .missing
            }
            guard fileManager.fileExists(atPath: url.path) else { return .missing }
            guard let handle = FileHandle(forReadingAtPath: url.path) else { return .unreadable }
            try? handle.close()
            return .available
        case .url:
            guard let urlString, URL(string: urlString) != nil else { return .missing }
            return .available
        case .text:
            return (text?.isEmpty == false) ? .available : .missing
        }
    }

    /// Asset names are generated by RelayShelf. Reject path traversal even if a
    /// hand-edited or damaged store attempts to provide one.
    public static func safeAssetURL(named name: String, in assetsDirectory: URL) -> URL? {
        guard !name.isEmpty,
              name != ".",
              name != "..",
              !name.contains("/"),
              !name.contains("\\"),
              !name.contains("\0") else {
            return nil
        }
        let directory = assetsDirectory.standardizedFileURL
        let url = directory.appendingPathComponent(name, isDirectory: false).standardizedFileURL
        guard url.deletingLastPathComponent().path == directory.path else { return nil }
        return url
    }
}

public extension ShelfItemKind {
    var localizedTypeName: String {
        switch self {
        case .file: return "文件"
        case .folder: return "文件夹"
        case .image: return "图片"
        case .url: return "链接"
        case .text: return "文字"
        }
    }
}

/// Versioned on-disk document. Keep the version so a future app can refuse to
/// overwrite data it does not understand.
public struct ShelfDocument: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var items: [ShelfItem]

    public init(items: [ShelfItem], schemaVersion: Int = ShelfDocument.currentSchemaVersion) {
        self.schemaVersion = schemaVersion
        self.items = items
    }
}

