import Foundation

public struct MP4DiscoveryService: Sendable {
    public init() {}

    public func discoverMP4Files(in directory: URL) -> [URL] {
        let enumerator = FileManager.default.enumerator(
            at: directory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )

        var results: [URL] = []
        while let next = enumerator?.nextObject() as? URL {
            if next.pathExtension.caseInsensitiveCompare("mp4") == .orderedSame {
                results.append(next)
            }
        }
        return results
    }

    public func dedupeByPath(_ urls: [URL]) -> [URL] {
        var seen: Set<String> = []
        var output: [URL] = []

        for url in urls {
            let key = url.standardizedFileURL.path
            if seen.insert(key).inserted {
                output.append(url)
            }
        }
        return output
    }
}
