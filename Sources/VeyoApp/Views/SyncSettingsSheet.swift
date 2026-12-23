import DevelopPanels
import EditEngine
import SwiftUI

struct SyncSettingsSheet: View {
    @ObservedObject var appState: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var options: EditSettingsSyncOptions = EditSettingsSyncOptions()

    var body: some View {
        let targetCount = appState.syncTargetPhotos.count

        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Synchronize Settings")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(DevelopTheme.labelPrimary)
                    Text("Copy selected adjustments from current photo to \(targetCount) selected photo\(targetCount == 1 ? "" : "s").")
                        .font(.system(size: 11))
                        .foregroundStyle(DevelopTheme.labelSecondary)
                }
                Spacer()
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                Toggle("White Balance (Temp & Tint)", isOn: $options.whiteBalance)
                Toggle("Basic Tone & Presence", isOn: $options.basicTone)
                Toggle("Tone Curve (Parametric, Point & Refine Saturation)", isOn: $options.toneCurve)
                Toggle("Color Mixer (HSL & Point Color)", isOn: $options.hsl)
                Toggle("Color Grading (3-Way & Global)", isOn: $options.colorGrading)
                Toggle("Detail (Sharpening & Noise Reduction)", isOn: $options.detail)
                Toggle("Lens Correction & Effects", isOn: $options.opticsAndEffects)
                Toggle("Crop & Rotate", isOn: $options.crop)
                Toggle("AI Masks", isOn: $options.masks)
                Toggle("AI Face & Body Liquify (auto-match per photo)", isOn: $options.liquifyAI)
            }
            .toggleStyle(.checkbox)
            .font(.system(size: 12))
            .foregroundStyle(DevelopTheme.labelPrimary)

            Divider()

            HStack(spacing: 10) {
                Button("Check All") {
                    options = EditSettingsSyncOptions(
                        whiteBalance: true,
                        basicTone: true,
                        toneCurve: true,
                        hsl: true,
                        colorGrading: true,
                        detail: true,
                        opticsAndEffects: true,
                        crop: true,
                        masks: true,
                        liquifyAI: true
                    )
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button("Check None") {
                    options = EditSettingsSyncOptions(
                        whiteBalance: false,
                        basicTone: false,
                        toneCurve: false,
                        hsl: false,
                        colorGrading: false,
                        detail: false,
                        opticsAndEffects: false,
                        crop: false,
                        masks: false,
                        liquifyAI: false
                    )
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Spacer()

                Button("Cancel") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Button("Synchronize") {
                    appState.syncActiveSettings(options: options)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled(targetCount == 0 || !options.hasAnySelected)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 410)
        .background(DevelopTheme.panelBackground)
        .preferredColorScheme(.dark)
        .onAppear {
            options = appState.lastSyncOptions
        }
    }
}
