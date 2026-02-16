import Foundation

enum ProcessingMode: String, CaseIterable, Identifiable, Codable {
    case full
    case highlights

    var id: String { rawValue }

    var title: String {
        switch self {
        case .full:
            return "Full Per File"
        case .highlights:
            return "Highlights Reel"
        }
    }

    var detail: String {
        switch self {
        case .full:
            return "Export one full overlay video per selected file."
        case .highlights:
            return "Create one combined highlights reel from all selected files."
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
