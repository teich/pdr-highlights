import SwiftUI

struct ExportProgressSheet: View {
    var viewModel: AppViewModel
    @Binding var isPresented: Bool

    private var detailMessage: String? {
        if viewModel.isProcessing {
            return viewModel.statusMessage
        }

        if let completionMessage = viewModel.completionSummary?.message,
           !completionMessage.isEmpty {
            return completionMessage
        }

        if viewModel.progress >= 1, viewModel.statusMessage.contains("%") {
            return nil
        }

        return viewModel.statusMessage
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(viewModel.isProcessing ? "Exporting" : (viewModel.completionSummary?.title ?? "Export"))
                .font(.title3.weight(.semibold))

            if let activeFileName = viewModel.activeFileName {
                Text("Current: \(activeFileName)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            ProgressView(value: viewModel.progress)
                .accessibilityValue(String(format: "%.0f percent", viewModel.progress * 100))
            if let detailMessage {
                Text(detailMessage)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            HStack {
                if !viewModel.isProcessing,
                   let summary = viewModel.completionSummary,
                   !summary.outputURLs.isEmpty {
                    Button("Show in Finder") {
                        viewModel.revealInFinder(urls: summary.outputURLs)
                    }
                }

                Spacer()

                if viewModel.isProcessing {
                    Button("Cancel Export", role: .destructive) {
                        viewModel.cancelProcessing()
                    }
                }

                Button("OK") {
                    isPresented = false
                    viewModel.dismissCompletionAlert()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(viewModel.isProcessing)
            }
        }
        .padding(20)
        .frame(minWidth: 460)
        .interactiveDismissDisabled(viewModel.isProcessing)
    }
}
