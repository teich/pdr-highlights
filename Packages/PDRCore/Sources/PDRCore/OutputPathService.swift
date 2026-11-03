import Foundation

/// Picks output file names inside a user-chosen folder. Never returns a path that already
/// exists on disk or was already handed out in this run, so exports never overwrite anything.
public struct OutputPathService: Sendable {
    public init() {}

    public func uniqueOutputURL(
        for input: URL,
        mode: ProcessingMode,
        in folderURL: URL,
        usedOutputPaths: inout Set<String>
    ) -> URL {
        uniqueURL(preferredName: mode.defaultOutputName(for: input), in: folderURL, usedOutputPaths: &usedOutputPaths)
    }

    public func uniqueHighlightsReelURL(for inputs: [URL], in folderURL: URL) -> URL {
        var usedOutputPaths: Set<String> = []
        return uniqueURL(preferredName: highlightsReelOutputName(for: inputs), in: folderURL, usedOutputPaths: &usedOutputPaths)
    }

    public func highlightsReelOutputName(for inputs: [URL]) -> String {
        if inputs.count == 1, let first = inputs.first {
            return ProcessingMode.highlights.defaultOutputName(for: first)
        }
        return "highlights.reel.mp4"
    }

    private func uniqueURL(preferredName: String, in folderURL: URL, usedOutputPaths: inout Set<String>) -> URL {
        let preferredURL = folderURL.appendingPathComponent(preferredName)
        let ext = preferredURL.pathExtension
        let stem = preferredURL.deletingPathExtension().lastPathComponent

        var suffix = 1
        while true {
            let candidateName: String
            if suffix == 1 {
                candidateName = preferredName
            } else if ext.isEmpty {
                candidateName = "\(stem)-\(suffix)"
            } else {
                candidateName = "\(stem)-\(suffix).\(ext)"
            }

            let candidateURL = folderURL.appendingPathComponent(candidateName)
            let candidatePath = candidateURL.standardizedFileURL.path
            if !usedOutputPaths.contains(candidatePath), !FileManager.default.fileExists(atPath: candidatePath) {
                usedOutputPaths.insert(candidatePath)
                return candidateURL
            }

            suffix += 1
        }
    }
}
