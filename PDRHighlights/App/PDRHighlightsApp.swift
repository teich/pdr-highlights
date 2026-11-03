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

                Button("Include All Files in Export") {
                    viewModel.includeAll()
                }
                .keyboardShortcut("a", modifiers: [.command, .option])
                .disabled(viewModel.includableFiles.isEmpty || viewModel.isBetaExpired)

                Button("Exclude All Files from Export") {
                    viewModel.excludeAll()
                }
                .keyboardShortcut("a", modifiers: [.command, .option, .shift])
                .disabled(viewModel.includedFileCount == 0 || viewModel.isBetaExpired)

                Divider()

                Button("Remove Selected") {
                    viewModel.removeSidebarSelection()
                }
                .keyboardShortcut(.delete)
                .disabled(viewModel.sidebarSelection.isEmpty || viewModel.isProcessing || viewModel.isBetaExpired)
            }
        }

        Settings {
            OverlayTimingSettingsView(viewModel: viewModel)
        }
    }
}
