import Foundation
import Testing
@testable import RelayShelfCore

struct IncomingPayloadPolicyTests {
    @Test
    func primaryRepresentationPriorityIsStable() {
        #expect(IncomingPayloadPolicy.primarySource(hasFileURLs: true, hasImage: true, hasURL: true, hasText: true) == .files)
        #expect(IncomingPayloadPolicy.primarySource(hasFileURLs: false, hasImage: true, hasURL: true, hasText: true) == .image)
        #expect(IncomingPayloadPolicy.primarySource(hasFileURLs: false, hasImage: false, hasURL: true, hasText: true) == .url)
        #expect(IncomingPayloadPolicy.primarySource(hasFileURLs: false, hasImage: false, hasURL: false, hasText: true) == .text)
        #expect(IncomingPayloadPolicy.primarySource(hasFileURLs: false, hasImage: false, hasURL: false, hasText: false) == nil)
    }

    @Test
    func onlySingleHTTPOrHTTPSLinksBecomeURLCards() {
        #expect(IncomingPayloadPolicy.normalizedWebURL("https://example.com/a?x=1#top") == "https://example.com/a?x=1#top")
        #expect(IncomingPayloadPolicy.normalizedWebURL("  http://localhost:8080/hello  ") == "http://localhost:8080/hello")
        #expect(IncomingPayloadPolicy.normalizedWebURL("ftp://example.com/file") == nil)
        #expect(IncomingPayloadPolicy.normalizedWebURL("www.example.com") == nil)
        #expect(IncomingPayloadPolicy.normalizedWebURL("https://example.com/two words") == nil)
        #expect(IncomingPayloadPolicy.normalizedWebURL("just some text") == nil)
        #expect(IncomingPayloadPolicy.normalizedWebURL("") == nil)

        #expect(ShelfItem.webURL("https://www.apple.com/mac/")?.title == "apple.com")
        #expect(ShelfItem.webURL("https://www.apple.com/mac/")?.kind == .url)
        #expect(ShelfItem.webURL("not a url") == nil)
    }

    @Test
    func transientLocationsAreDetectedByPathComponentNotByPrefixString() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("RelayShelfTransient-\(UUID().uuidString)", isDirectory: true)
        let cold = FileManager.default.temporaryDirectory
            .appendingPathComponent("RelayShelfCold-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: cold, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: cold)
        }
        let screenshot = root.appendingPathComponent("Screenshot 2026-12-25.png")
        let siblingWithPrefix = root.deletingLastPathComponent()
            .appendingPathComponent(root.lastPathComponent + "-other.png")
        try Data([0]).write(to: screenshot)

        #expect(IncomingPayloadPolicy.isTransientFilePath(screenshot.path, transientRoots: [root.path]))
        #expect(!IncomingPayloadPolicy.isTransientFilePath(cold.appendingPathComponent("report.pdf").path, transientRoots: [root.path]))
        #expect(!IncomingPayloadPolicy.isTransientFilePath(siblingWithPrefix.path, transientRoots: [root.path]))
        #expect(!IncomingPayloadPolicy.isTransientFilePath("", transientRoots: [root.path]))
    }

    @Test
    func textPreviewCollapsesWhitespaceAndHandlesEmptyInput() {
        #expect(ShelfItem.textPreview("  hello\n\tworld  ") == "hello world")
        let long = String(repeating: "a", count: 100)
        let preview = ShelfItem.textPreview(long, limit: 20)
        #expect(preview.count == 21)
        #expect(preview.hasSuffix("…"))
        #expect(ShelfItem.plainText(" \n\t ") == nil)
        #expect(ShelfItem.plainText("keep exact\nspacing")?.text == "keep exact\nspacing")
    }
}

