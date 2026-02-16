import Foundation

struct OutputPathService: Sendable {
    func uniqueOutputURL(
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
