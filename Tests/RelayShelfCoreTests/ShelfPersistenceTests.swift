import Foundation
import Testing
@testable import RelayShelfCore

struct ShelfPersistenceTests {
    private func makeTemporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("RelayShelfTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test
    func savesAndRestoresEveryItemKindAndLeavesReferencedFilesUntouched() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let dataDirectory = root.appendingPathComponent("Data", isDirectory: true)
        let persistence = ShelfPersistence(directoryURL: dataDirectory)

        let originalFile = root.appendingPathComponent("report.txt")
        let originalBytes = Data("original document — do not modify\n".utf8)
        try originalBytes.write(to: originalFile)
        let folder = root.appendingPathComponent("Projects", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let assetName = try persistence.saveAsset(data: Data([0x89, 0x50, 0x4E, 0x47]), preferredExtension: "png")
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let items = [
            ShelfItem.localFile(url: originalFile, date: date),
            ShelfItem.localFile(url: folder, date: date),
            ShelfItem.managedImage(assetName: assetName, title: "图像 · 测试", byteSize: 4, date: date),
            ShelfItem.webURL("https://example.com/docs?q=1", date: date)!,
            ShelfItem.plainText("第一行\n第二行", date: date)!
        ]
        try persistence.save(items)

        let reloaded = ShelfPersistence(directoryURL: dataDirectory)
        let result = reloaded.load()
        #expect(result.warning == nil)
        #expect(result.backupURL == nil)
        #expect(result.items == items)
        #expect(result.items.map(\.kind) == [.file, .folder, .image, .url, .text])
        #expect(try Data(contentsOf: originalFile) == originalBytes)
        #expect(try Data(contentsOf: persistence.assetURL(named: assetName)!) == Data([0x89, 0x50, 0x4E, 0x47]))

        // Saving metadata and removing a managed copy must still not alter the
        // referenced original.
        try reloaded.removeAsset(named: assetName)
        #expect(!FileManager.default.fileExists(atPath: persistence.assetURL(named: assetName)!.path))
        #expect(try Data(contentsOf: originalFile) == originalBytes)
        #expect(FileManager.default.fileExists(atPath: originalFile.path))
    }

    @Test
    func loadsEmptyWhenNoDocumentExists() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let persistence = ShelfPersistence(directoryURL: root.appendingPathComponent("NewData"))
        let result = persistence.load()
        #expect(result.items.isEmpty)
        #expect(result.warning == nil)
        #expect(FileManager.default.fileExists(atPath: persistence.assetsDirectoryURL.path))
    }

    @Test
    func corruptDocumentIsBackedUpByteForByteBeforeStartingEmpty() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let dataDirectory = root.appendingPathComponent("Data")
        let persistence = ShelfPersistence(directoryURL: dataDirectory)
        try FileManager.default.createDirectory(at: dataDirectory, withIntermediateDirectories: true)
        let damaged = Data("{ definitely not valid shelf json".utf8)
        try damaged.write(to: persistence.documentURL)

        let fixedNow = Date(timeIntervalSince1970: 1_700_000_000)
        let first = persistence.load(now: fixedNow)
        #expect(first.items.isEmpty)
        #expect(first.warning != nil)
        let backup = try #require(first.backupURL)
        #expect(try Data(contentsOf: backup) == damaged)
        #expect(backup.deletingLastPathComponent().lastPathComponent == "Backups")
        #expect(!FileManager.default.fileExists(atPath: persistence.documentURL.path))

        let second = persistence.load(now: fixedNow)
        #expect(second.items.isEmpty)
        #expect(second.warning == nil)
    }

    @Test
    func documentFromNewerSchemaIsPreservedNotOverwritten() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let dataDirectory = root.appendingPathComponent("Data")
        let persistence = ShelfPersistence(directoryURL: dataDirectory)
        try FileManager.default.createDirectory(at: dataDirectory, withIntermediateDirectories: true)
        let newer = Data("{\"schemaVersion\":99,\"items\":[]}".utf8)
        try newer.write(to: persistence.documentURL)

        let result = persistence.load(now: Date(timeIntervalSince1970: 1_700_000_000))
        #expect(result.items.isEmpty)
        #expect(result.warning?.contains("更新") == true)
        let backup = try #require(result.backupURL)
        #expect(try Data(contentsOf: backup) == newer)
    }

    @Test
    func managedAssetOperationsRejectTraversalAndNeverDeleteOutsideFiles() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let persistence = ShelfPersistence(directoryURL: root.appendingPathComponent("Data"))
        let outside = root.appendingPathComponent("outside.dat")
        try Data("outside".utf8).write(to: outside)

        for badName in ["../outside.dat", "nested/name.png", "..", ".", "a\\b.png", ""] {
            #expect(ShelfItem.safeAssetURL(named: badName, in: persistence.assetsDirectoryURL) == nil)
            do {
                try persistence.removeAsset(named: badName)
                Issue.record("Expected invalid asset name to fail: \(badName)")
            } catch let error as ShelfPersistenceError {
                #expect(error == .invalidAssetName(badName))
            }
        }
        #expect(FileManager.default.fileExists(atPath: outside.path))

        let storedName = try persistence.saveAsset(data: Data("managed".utf8), preferredExtension: "../../PNG")
        #expect(storedName.hasSuffix(".png"))
        #expect(!storedName.contains("/"))
        #expect(try Data(contentsOf: persistence.assetURL(named: storedName)!) == Data("managed".utf8))
        try persistence.removeAsset(named: storedName)
        #expect(!FileManager.default.fileExists(atPath: persistence.assetURL(named: storedName)!.path))
        #expect(FileManager.default.fileExists(atPath: outside.path))
    }

    @Test
    func pruneOnlyRemovesUnreferencedFilesInsideAssets() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let persistence = ShelfPersistence(directoryURL: root.appendingPathComponent("Data"))
        let keep = try persistence.saveAsset(data: Data("keep".utf8), preferredExtension: "png")
        let orphan = try persistence.saveAsset(data: Data("orphan".utf8), preferredExtension: "png")
        let outside = root.appendingPathComponent("outside.png")
        try Data("outside".utf8).write(to: outside)
        let item = ShelfItem.managedImage(assetName: keep, title: "keep", byteSize: 4)

        try persistence.pruneOrphanAssets(keeping: [item])
        #expect(FileManager.default.fileExists(atPath: persistence.assetURL(named: keep)!.path))
        #expect(!FileManager.default.fileExists(atPath: persistence.assetURL(named: orphan)!.path))
        #expect(FileManager.default.fileExists(atPath: outside.path))
    }

    @Test
    func referenceAvailabilityDistinguishesReadableMissingAndUnreadable() throws {
        let root = try makeTemporaryDirectory()
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: root.appendingPathComponent("private.txt").path)
            try? FileManager.default.removeItem(at: root)
        }
        let assets = root.appendingPathComponent("Assets", isDirectory: true)
        try FileManager.default.createDirectory(at: assets, withIntermediateDirectories: true)
        let file = root.appendingPathComponent("private.txt")
        try Data("private".utf8).write(to: file)
        let item = ShelfItem.localFile(url: file)
        #expect(item.availability(assetsDirectory: assets) == .available)

        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: file.path)
        #expect(item.availability(assetsDirectory: assets) == .unreadable)

        try FileManager.default.removeItem(at: file)
        #expect(item.availability(assetsDirectory: assets) == .missing)

        let imageItem = ShelfItem.managedImage(assetName: "../private.txt", title: "bad path", byteSize: nil)
        #expect(imageItem.availability(assetsDirectory: assets) == .missing)
        let missingAsset = ShelfItem.managedImage(assetName: "gone.png", title: "gone", byteSize: nil)
        #expect(missingAsset.availability(assetsDirectory: assets) == .missing)
    }
}

private extension ShelfPersistence {
    func assetURL(named name: String) -> URL? {
        ShelfItem.safeAssetURL(named: name, in: assetsDirectoryURL)
    }
}

