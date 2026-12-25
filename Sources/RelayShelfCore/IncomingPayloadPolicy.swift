import Foundation

/// Which representation to keep when one pasteboard carries several types.
/// File URLs are strongest (Finder drags include previews as well as files),
/// while an image representation beats an accompanying web URL so dragging an
/// image out of a browser stores the image rather than just its source link.
public enum IncomingSource: Equatable, Sendable {
    case files
    case image
    case url
    case text
}

public enum IncomingPayloadPolicy {
    public static func primarySource(
        hasFileURLs: Bool,
        hasImage: Bool,
        hasURL: Bool,
        hasText: Bool
    ) -> IncomingSource? {
        if hasFileURLs { return .files }
        if hasImage { return .image }
        if hasURL { return .url }
        if hasText { return .text }
        return nil
    }

    /// Returns a normalized http(s) URL when the whole string is a single link.
    public static func normalizedWebURL(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.contains(where: \.isWhitespace),
              let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host,
              !host.isEmpty else {
            return nil
        }
        return trimmed
    }

    /// Screenshot thumbnails are commonly handed over as file URLs in a
    /// per-session temporary or cache folder. Such files are copied into
    /// RelayShelf Assets; ordinary documents stay as references.
    public static func isTransientFilePath(
        _ path: String,
        transientRoots: [String]? = nil,
        homeDirectory: String = NSHomeDirectory()
    ) -> Bool {
        guard !path.isEmpty else { return false }
        let resolvedPath = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
        let roots: [String]
        if let transientRoots {
            roots = transientRoots
        } else {
            roots = [
                NSTemporaryDirectory(),
                "/tmp",
                "/private/tmp",
                homeDirectory + "/Library/Caches"
            ]
        }
        return roots.contains { root in
            guard !root.isEmpty else { return false }
            let normalizedRoot = URL(fileURLWithPath: root).resolvingSymlinksInPath().standardizedFileURL.path
            let prefix = normalizedRoot.hasSuffix("/") ? normalizedRoot : normalizedRoot + "/"
            return resolvedPath.hasPrefix(prefix)
        }
    }
}

