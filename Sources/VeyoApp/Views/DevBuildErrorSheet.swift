import AppKit
import DevelopPanels
import SwiftUI

struct DevBuildErrorSheet: View {
    @ObservedObject var appState: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var copiedRecently = false

    private var failure: DevRestartService.BuildFailure? {
        appState.devRestartService.lastFailure
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 18))
                    .foregroundStyle(.red)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Rebuild Failed")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(DevelopTheme.labelPrimary)
                    if let failure {
                        Text("build_app.sh --quick exited with code \(failure.exitCode) at \(failure.timestamp.formatted(date: .omitted, time: .standard))")
                            .font(.system(size: 11))
                            .foregroundStyle(DevelopTheme.labelSecondary)
                    }
                }
                Spacer()
            }

            Divider()

            ScrollView([.vertical, .horizontal]) {
                Text(failure?.excerpt ?? "No build output available.")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Color(white: 0.9))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            }
            .frame(minHeight: 240, maxHeight: 340)
            .background(DevelopTheme.wellBackground)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .stroke(DevelopTheme.border, lineWidth: 1)
            )

            HStack(spacing: 10) {
                Button {
                    guard let log = failure?.fullLog else { return }
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(log, forType: .string)
                    copiedRecently = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.5))
                        copiedRecently = false
                    }
                } label: {
                    Label(copiedRecently ? "Copied" : "Copy Log", systemImage: copiedRecently ? "checkmark" : "doc.on.doc")
                }
                .buttonStyle(.bordered)
                .disabled(failure == nil)

                Spacer()

                Button("Close") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Button("Retry") {
                    dismiss()
                    appState.triggerDevRebuildAndRestart()
                }
                .buttonStyle(.borderedProminent)
                .disabled(appState.devRestartService.isBuilding)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 640)
        .background(DevelopTheme.panelBackground)
        .preferredColorScheme(.dark)
    }
}
