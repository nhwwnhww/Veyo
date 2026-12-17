import EditEngine
import SwiftUI

public struct PresetsListView: View {
    private let activePresetID: String?
    private let presetIntensity: Binding<Double>
    private let onIntensityEditingChanged: (Bool) -> Void
    private let onSmartEnhance: (() -> Void)?
    private let onApply: (Preset) -> Void

    @State private var hoveredPresetID: String? = nil

    public init(
        activePresetID: String? = nil,
        presetIntensity: Binding<Double> = .constant(1.0),
        onIntensityEditingChanged: @escaping (Bool) -> Void = { _ in },
        onSmartEnhance: (() -> Void)? = nil,
        onApply: @escaping (Preset) -> Void
    ) {
        self.activePresetID = activePresetID
        self.presetIntensity = presetIntensity
        self.onIntensityEditingChanged = onIntensityEditingChanged
        self.onSmartEnhance = onSmartEnhance
        self.onApply = onApply
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let onSmartEnhance {
                Button(action: onSmartEnhance) {
                    HStack(spacing: 6) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 11, weight: .semibold))
                        Text("智能优化")
                            .font(.system(size: 11.5, weight: .semibold))
                        Spacer()
                        Text("高光保护")
                            .font(.system(size: 9.5, weight: .medium))
                            .opacity(0.82)
                    }
                    .foregroundStyle(DevelopTheme.accentForeground)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background(DevelopTheme.accent)
                    .clipShape(RoundedRectangle(cornerRadius: 5))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("基于当前画面直方图自动提亮暗部、增强微反差并保护高光不溢出")
            }

            if activePresetID != nil {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("预设强度")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(DevelopTheme.labelSecondary)
                        Spacer()
                        Text("\(Int((presetIntensity.wrappedValue * 100.0).rounded()))%")
                            .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                            .foregroundStyle(DevelopTheme.accent)
                    }

                    Slider(
                        value: presetIntensity,
                        in: 0.0...1.0,
                        onEditingChanged: onIntensityEditingChanged
                    )
                    .controlSize(.mini)
                    .tint(DevelopTheme.accent)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(DevelopTheme.wellBackground)
                .clipShape(RoundedRectangle(cornerRadius: 5))
                .overlay(
                    RoundedRectangle(cornerRadius: 5)
                        .stroke(DevelopTheme.border, lineWidth: 0.75)
                )
            }

            presetGroup(title: "胶片风格", icon: "film", presets: PresetLibrary.filmPresets)
        }
        .padding(4)
        .background(DevelopTheme.panelBackground)
        .preferredColorScheme(.dark)
    }

    private func presetGroup(title: String, icon: String, presets: [Preset]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(DevelopTheme.labelMuted)
                .padding(.horizontal, 6)
                .padding(.bottom, 2)

            ForEach(presets) { preset in
                let isActive = (activePresetID == preset.id)
                Button {
                    onApply(preset)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: isActive ? "checkmark.circle.fill" : icon)
                            .font(.system(size: 10))
                            .foregroundStyle(isActive ? DevelopTheme.accent : DevelopTheme.labelSecondary)
                        Text(preset.name)
                            .font(DevelopTheme.labelFont)
                            .foregroundStyle(isActive ? DevelopTheme.labelPrimary : DevelopTheme.labelPrimary.opacity(0.9))
                            .lineLimit(1)
                        Spacer()
                        if preset.settings.bloomAmount > 1.0 {
                            Text("柔光")
                                .font(.system(size: 9, weight: .medium))
                                .foregroundStyle(DevelopTheme.accent)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1)
                                .background(DevelopTheme.accent.opacity(0.14))
                                .clipShape(RoundedRectangle(cornerRadius: 3))
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(
                        isActive
                            ? DevelopTheme.accent.opacity(0.16)
                            : (hoveredPresetID == preset.id ? Color.white.opacity(0.10) : Color.clear)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { hovering in
                    hoveredPresetID = hovering ? preset.id : (hoveredPresetID == preset.id ? nil : hoveredPresetID)
                }
            }
        }
    }
}

#Preview("Presets List") {
    let sample = EditSettings.default
    return PresetsListView(
        activePresetID: "film-black-mist",
        presetIntensity: .constant(0.8),
        onSmartEnhance: {}
    ) { preset in
        _ = PresetLibrary.apply(preset, to: sample)
    }
    .frame(width: 240)
}
