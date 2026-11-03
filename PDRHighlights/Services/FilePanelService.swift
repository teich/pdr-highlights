import AppKit
import Foundation
import PDRCore
import UniformTypeIdentifiers

@MainActor
protocol FilePanelServicing {
    func chooseFilesToAdd() -> [URL]?
    func chooseOutputTarget(
        for inputs: [URL],
        mode: ProcessingMode,
        defaultHighlightsReelOutputName: String
    ) -> OutputTarget?
}

@MainActor
struct FilePanelService: FilePanelServicing {
    func chooseFilesToAdd() -> [URL]? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.canCreateDirectories = false
        panel.allowedContentTypes = [.mpeg4Movie]
        guard panel.runModal() == .OK else { return nil }
        return panel.urls
    }

    func chooseOutputTarget(
        for inputs: [URL],
        mode: ProcessingMode,
        defaultHighlightsReelOutputName: String
    ) -> OutputTarget? {
        if mode == .highlights {
            let panel = NSSavePanel()
            panel.canCreateDirectories = true
            panel.allowedContentTypes = [.mpeg4Movie]
            panel.nameFieldStringValue = defaultHighlightsReelOutputName
            panel.title = "Save Highlights Reel"
            panel.message = "Choose where to save the combined highlights reel"
            return panel.runModal() == .OK ? panel.url.map(OutputTarget.singleFile) : nil
        }

        if inputs.count == 1 {
            let input = inputs[0]
            let panel = NSSavePanel()
            panel.canCreateDirectories = true
            panel.allowedContentTypes = [.mpeg4Movie]
            panel.nameFieldStringValue = mode.defaultOutputName(for: input)
            panel.title = "Save Output"
            panel.message = "Choose where to save the exported video"
            return panel.runModal() == .OK ? panel.url.map(OutputTarget.singleFile) : nil
        }

        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.title = "Choose Output Folder"
        panel.message = "One output file will be written per input file"

        guard panel.runModal() == .OK, let folderURL = panel.urls.first else {
            return nil
        }
        return .folder(folderURL)
    }
}
