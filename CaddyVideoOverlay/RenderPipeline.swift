import Foundation

enum RenderError: LocalizedError, Sendable {
    case outputCreationFailed(String)

    var errorDescription: String? {
        switch self {
        case let .outputCreationFailed(message):
            return message
        }
    }
}

protocol RenderService: Sendable {
    func render(inputURL: URL, outputURL: URL) async throws
}

struct PassthroughRenderService: RenderService {
    func render(inputURL: URL, outputURL: URL) async throws {
        let fileManager = FileManager.default

        do {
            let outputFolder = outputURL.deletingLastPathComponent()
            try fileManager.createDirectory(at: outputFolder, withIntermediateDirectories: true)

            if fileManager.fileExists(atPath: outputURL.path) {
                try fileManager.removeItem(at: outputURL)
            }

            try fileManager.copyItem(at: inputURL, to: outputURL)
        } catch {
            throw RenderError.outputCreationFailed("Failed to write output: \(error.localizedDescription)")
        }
    }
}
