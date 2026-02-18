//
//  CaddyVideoOverlayApp.swift
//  CaddyVideoOverlay
//
//  Created by Oren Teich on 2/15/26.
//

import SwiftUI

@main
struct CaddyVideoOverlayApp: App {
    @State private var viewModel = AppViewModel()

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
            }

            CommandGroup(after: .pasteboard) {
                Divider()

                Button("Select All Files") {
                    viewModel.selectAll()
                }
                .keyboardShortcut("a")
                .disabled(viewModel.droppedFiles.isEmpty)

                Button("Deselect All Files") {
                    viewModel.deselectAll()
                }
                .keyboardShortcut("a", modifiers: [.command, .shift])
                .disabled(viewModel.selectedFilePathKeys.isEmpty)

                Divider()

                Button("Remove Selected") {
                    viewModel.removeSelectedFiles()
                }
                .keyboardShortcut(.delete)
                .disabled(viewModel.selectedFilePathKeys.isEmpty || viewModel.isProcessing)
            }
        }

        Settings {
            OverlayTimingSettingsView(viewModel: viewModel)
        }
    }
}
