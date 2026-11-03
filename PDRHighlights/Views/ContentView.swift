import PDRCore
import SwiftUI

struct ContentView: View {
    var viewModel: AppViewModel
    @State private var preview = PreviewPlayerModel()
    @State private var selectedHighlightSegmentIndex: Int?
    @State private var isExportModalPresented = false

    var body: some View {
        NavigationSplitView {
            SidebarView(viewModel: viewModel)
        } detail: {
            DetailPaneView(
                viewModel: viewModel,
                preview: preview,
                selectedHighlightSegmentIndex: $selectedHighlightSegmentIndex
            )
        }
        .navigationSplitViewStyle(.balanced)
        .frame(minWidth: 980, minHeight: 620)
        .task(id: viewModel.primaryFile?.id) {
            preview.show(viewModel.primaryFile)
            selectedHighlightSegmentIndex = nil
        }
        .onChange(of: viewModel.highlightFilterMode) {
            selectedHighlightSegmentIndex = nil
        }
        .onChange(of: viewModel.isProcessing) { _, isProcessing in
            if isProcessing {
                isExportModalPresented = true
            }
        }
        .onChange(of: viewModel.isCompletionAlertPresented) { _, isPresented in
            if isPresented {
                isExportModalPresented = true
            }
        }
        .onDisappear {
            preview.teardown()
        }
        .sheet(isPresented: $isExportModalPresented) {
            ExportProgressSheet(viewModel: viewModel, isPresented: $isExportModalPresented)
        }
        .alert("Some Files Were Skipped", isPresented: Binding(
            get: { viewModel.isRejectionAlertPresented },
            set: { if !$0 { viewModel.dismissRejectionAlert() } }
        )) {
            Button("OK") {
                viewModel.dismissRejectionAlert()
            }
        } message: {
            Text(viewModel.rejectedFileSummaries.joined(separator: "\n"))
        }
    }
}

#Preview {
    ContentView(viewModel: AppViewModel())
}
