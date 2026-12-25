import Foundation

public enum ShelfPersistenceError: Error, Equatable, LocalizedError {
    case invalidAssetName(String)
    case unsupportedSchema(Int)

    public var errorDescription: String? {
        switch self {
        case .invalidAssetName(let name):
            return "RelayShelf 管理的文件名无效：\(name)"
        case .unsupportedSchema(let version):
            return "暂存架数据版本（\(version)）高于此版本 RelayShelf 支持的版本。"
        }
    }
}

public struct ShelfLoadResult: Sendable {
    public let items: [ShelfItem]
    /// Non-nil when a damaged or newer document was preserved in Backups/.
    public let warning: String?
    public let backupURL: URL?

    public init(items: [ShelfItem], warning: String? = nil, backupURL: URL? = nil) {
        self.items = items
        self.warning = warning
        self.backupURL = backupURL
    }
}

/// Local JSON and managed-assets storage. It never reads, writes, moves, or
/// deletes a referenced user file. Only files below `assetsDirectoryURL` are
/// managed temporary copies and may be removed.
public final class ShelfPersistence {
    public let directoryURL: URL
    public let documentURL: URL
    public let assetsDirectoryURL: URL
    public let backupsDirectoryURL: URL

    private let fileManager: FileManager
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    public init(directoryURL: URL, fileManager: FileManager = .default) {
        self.directoryURL = directoryURL.standardizedFileURL
        self.documentURL = self.directoryURL.appendingPathComponent("shelf.json", isDirectory: false)
        self.assetsDirectoryURL = self.directoryURL.appendingPathComponent("Assets", isDirectory: true)
        self.backupsDirectoryURL = self.directoryURL.appendingPathComponent("Backups", isDirectory: true)
        self.fileManager = fileManager

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .millisecondsSince1970
        self.encoder = encoder

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        self.decoder = decoder
    }

    public func load(now: Date = Date()) -> ShelfLoadResult {
        do {
            try createDirectoriesIfNeeded()
        } catch {
            return ShelfLoadResult(items: [], warning: "无法创建本地数据目录：\(error.localizedDescription)")
        }

        guard fileManager.fileExists(atPath: documentURL.path) else {
            return ShelfLoadResult(items: [])
        }

        do {
            let data = try Data(contentsOf: documentURL)
            let document = try decoder.decode(ShelfDocument.self, from: data)
            guard document.schemaVersion <= ShelfDocument.currentSchemaVersion else {
                let backup = try backupExistingDocument(reason: "newer-schema-v\(document.schemaVersion)", now: now)
                return ShelfLoadResult(
                    items: [],
                    warning: "暂存数据来自更新的 RelayShelf 版本；原文件已完整备份，未覆盖。",
                    backupURL: backup
                )
            }
            return ShelfLoadResult(items: document.items)
        } catch {
            do {
                let backup = try backupExistingDocument(reason: "unreadable", now: now)
                return ShelfLoadResult(
                    items: [],
                    warning: "暂存数据无法读取，已把原文件备份到 Backups 文件夹，暂存架以空列表启动。",
                    backupURL: backup
                )
            } catch {
                return ShelfLoadResult(
                    items: [],
                    warning: "暂存数据无法读取，且备份失败：\(error.localizedDescription)"
                )
            }
        }
    }

    public func save(_ items: [ShelfItem]) throws {
        try createDirectoriesIfNeeded()
        let document = ShelfDocument(items: items)
        let data = try encoder.encode(document)
        try data.write(to: documentURL, options: .atomic)
    }

    /// Writes a new managed copy and returns its generated file name. The
    /// extension is restricted to a short alphanumeric suffix.
    public func saveAsset(data: Data, preferredExtension: String) throws -> String {
        try createDirectoriesIfNeeded()
        let name = UUID().uuidString.lowercased() + "." + sanitizedExtension(preferredExtension)
        let url = assetsDirectoryURL.appendingPathComponent(name, isDirectory: false)
        try data.write(to: url, options: .atomic)
        return name
    }

    public func copyAsset(from sourceURL: URL) throws -> String {
        let data = try Data(contentsOf: sourceURL)
        return try saveAsset(data: data, preferredExtension: sourceURL.pathExtension)
    }

    public func removeAsset(named name: String) throws {
        guard let url = ShelfItem.safeAssetURL(named: name, in: assetsDirectoryURL) else {
            throw ShelfPersistenceError.invalidAssetName(name)
        }
        if fileManager.fileExists(atPath: url.path) {
            try fileManager.removeItem(at: url)
        }
    }

    /// Removes files inside Assets/ that are not referenced by the supplied
    /// items. Never call this after loading a damaged document as empty: its
    /// original assets are retained alongside the backup.
    public func pruneOrphanAssets(keeping items: [ShelfItem]) throws {
        guard fileManager.fileExists(atPath: assetsDirectoryURL.path) else { return }
        let referenced = Set(items.compactMap(\.storedAssetName))
        let entries = try fileManager.contentsOfDirectory(
            at: assetsDirectoryURL,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        )
        for entry in entries {
            let values = try entry.resourceValues(forKeys: [.isRegularFileKey])
            if values.isRegularFile == true, !referenced.contains(entry.lastPathComponent) {
                try fileManager.removeItem(at: entry)
            }
        }
    }

    private func createDirectoriesIfNeeded() throws {
        try fileManager.createDirectory(
            at: directoryURL,
            withIntermediateDirectories: true,
            attributes: nil
        )
        try fileManager.createDirectory(
            at: assetsDirectoryURL,
            withIntermediateDirectories: true,
            attributes: nil
        )
    }

    private func sanitizedExtension(_ value: String) -> String {
        let allowed = CharacterSet.alphanumerics
        let cleaned = String(value.lowercased().unicodeScalars.filter { allowed.contains($0) })
        return cleaned.isEmpty ? "dat" : String(cleaned.prefix(12))
    }

    private func backupExistingDocument(reason: String, now: Date) throws -> URL {
        try fileManager.createDirectory(
            at: backupsDirectoryURL,
            withIntermediateDirectories: true,
            attributes: nil
        )
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let base = "shelf-\(formatter.string(from: now))-\(reason)"
        var destination = backupsDirectoryURL.appendingPathComponent(base + ".json")
        var suffix = 2
        while fileManager.fileExists(atPath: destination.path) {
            destination = backupsDirectoryURL.appendingPathComponent("\(base)-\(suffix).json")
            suffix += 1
        }
        try fileManager.moveItem(at: documentURL, to: destination)
        return destination
    }
}

