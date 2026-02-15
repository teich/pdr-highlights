import Foundation

enum ProcessingMode: String, CaseIterable, Identifiable, Codable {
    case full
    case highlights

    var id: String { rawValue }

    var title: String {
        switch self {
        case .full:
            return "Full"
        case .highlights:
            return "Highlights"
        }
    }

    func defaultOutputName(for inputURL: URL) -> String {
        let stem = inputURL.deletingPathExtension().lastPathComponent
        switch self {
        case .full:
            return "\(stem).full.overlay.mp4"
        case .highlights:
            return "\(stem).highlights.mp4"
        }
    }
}
