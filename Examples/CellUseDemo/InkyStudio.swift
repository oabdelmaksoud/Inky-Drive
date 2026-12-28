import SwiftUI

struct InkyToolsButton: View {
    let model: ProbeModel
    @Binding var presented: Bool
    var body: some View {
        Button { presented = true } label: {
            Image(systemName: "square.stack.3d.up")
                .font(.title3).frame(width: 44, height: 44)
        }
        .accessibilityLabel("Connection diagnostics")
        .onChange(of: SkydiveLaunch.tools.pending, initial: true) { _, _ in
            if SkydiveLaunch.tools.consume() { presented = true }
        }
        .sheet(isPresented: $presented) { InkyStudio(model: model) }
    }
}

private struct InkyStudio: View {
    let model: ProbeModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                InkyPreflight(model: model)
            }
            .navigationTitle("Connection diagnostics")
            .toolbar { Button("Done") { dismiss() } }
        }
    }
}
