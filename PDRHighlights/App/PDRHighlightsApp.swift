//
//  PDRHighlightsApp.swift
//  PDRHighlights
//
//  Created by Oren Teich on 2/15/26.
//

import SwiftUI

@main
struct PDRHighlightsApp: App {
    @State private var viewModel = AppViewModel(
        betaExpirationStatus: BetaExpirationPolicy.fromBundle(.main)
    )

    var body: some Scene {
        WindowGroup {
            ContentView(viewModel: viewModel)
        }
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Add Files\u{2026}") {
                    viewModel.chooseAndAddFiles()
                }
                .keyboardShortcut("o")
                .disabled(viewModel.isBetaExpired)
            }

            CommandGroup(after: .pasteboard) {
                Divider()

                Button("Select All Files") {
                    viewModel.selectAll()
                }
                .keyboardShortcut("a")
                .disabled(viewModel.droppedFiles.isEmpty || viewModel.isBetaExpired)

                Button("Deselect All Files") {
                    viewModel.deselectAll()
                }
                .keyboardShortcut("a", modifiers: [.command, .shift])
                .disabled(viewModel.selectedFilePathKeys.isEmpty || viewModel.isBetaExpired)

                Divider()

                Button("Remove Selected") {
                    viewModel.removeSelectedFiles()
                }
                .keyboardShortcut(.delete)
                .disabled(viewModel.selectedFilePathKeys.isEmpty || viewModel.isProcessing || viewModel.isBetaExpired)
            }
        }

        Settings {
            OverlayTimingSettingsView(viewModel: viewModel)
        }
    }
}
