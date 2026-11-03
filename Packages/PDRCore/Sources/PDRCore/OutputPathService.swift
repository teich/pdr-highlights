import Foundation

public struct OutputPathService: Sendable {
    public init() {}

    public func outputURL(
        for input: URL,
        mode: ProcessingMode,
        outputTarget: OutputTarget,
        usedOutputPaths: inout Set<String>
    ) -> URL {
        switch outputTarget {
        case let .singleFile(fileURL):
            usedOutputPaths.insert(fileURL.standardizedFileURL.path)
            return fileURL
        case let .folder(folderURL):
            return uniqueOutputURL(for: input, mode: mode, in: folderURL, usedOutputPaths: &usedOutputPaths)
        }
    }

    public func highlightsReelOutputURL(from outputTarget: OutputTarget) throws -> URL {
        guard case let .singleFile(outputURL) = outputTarget else {
            throw ExportError.unsupportedOutputType
        }
        return outputURL
    }

    public func defaultHighlightsReelOutputName(for inputs: [URL]) -> String {
        if inputs.count == 1, let first = inputs.first {
            return ProcessingMode.highlights.defaultOutputName(for: first)
        }
        return "highlights.reel.mp4"
    }

    public func uniqueOutputURL(
        for input: URL,
        mode: ProcessingMode,
        in folderURL: URL,
        usedOutputPaths: inout Set<String>
    ) -> URL {
        let preferredName = mode.defaultOutputName(for: input)
        let preferredURL = folderURL.appendingPathComponent(preferredName)
        let ext = preferredURL.pathExtension
        let stem = preferredURL.deletingPathExtension().lastPathComponent

        var suffix = 0
        while true {
            let candidateName: String
            if suffix == 0 {
                candidateName = preferredName
            } else if ext.isEmpty {
                candidateName = "\(stem)-\(suffix + 1)"
            } else {
                candidateName = "\(stem)-\(suffix + 1).\(ext)"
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
