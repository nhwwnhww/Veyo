import EditEngine
import SwiftUI

struct BasicSection: View {
    @Binding var settings: EditSettings
    let asShotTemperature: Double?
    let asShotTint: Double?
    @Binding var isWhiteBalanceEyedropperActive: Bool
    @Binding var isExpanded: Bool
    var onSmartEnhance: (() -> Void)? = nil
    let onEditingChanged: (Bool) -> Void

    private var isBlackAndWhite: Bool {
        settings.saturation <= -99.5
    }

    private var defaultTemp: Double {
        let raw = asShotTemperature ?? 6500
        return min(max(raw, 2000), 50000)
    }

    private var defaultTint: Double {
        let raw = asShotTint ?? 0
        return min(max(raw, -150), 150)
    }

    private var tempBinding: Binding<Double> {
        Binding(
            get: { settings.temperature ?? defaultTemp },
            set: { settings.temperature = $0 }
        )
    }

    private var tintBinding: Binding<Double> {
        Binding(
            get: { settings.tint ?? defaultTint },
            set: { settings.tint = $0 }
        )
    }

    private var isModified: Bool {
        settings.temperature != nil ||
        settings.tint != nil ||
        settings.exposure != 0 ||
        settings.contrast != 0 ||
        settings.highlights != 0 ||
        settings.shadows != 0 ||
        settings.whites != 0 ||
        settings.blacks != 0 ||
        settings.texture != 0 ||
        settings.clarity != 0 ||
        settings.dehaze != 0 ||
        settings.vibrance != 0 ||
        settings.saturation != 0
    }

    var body: some View {
        PanelSection(
            title: "Basic",
            isExpanded: $isExpanded,
            isModified: isModified,
            onReset: resetBasic
        ) {
            // Quick Treatment Strip (自动 | 黑白)
            HStack(spacing: 6) {
                Spacer()

                if let onSmartEnhance {
                    Button {
                        onSmartEnhance()
                    } label: {
                        Text("自动")
                            .font(DevelopTheme.smallActionFont)
                            .foregroundStyle(DevelopTheme.labelPrimary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 3)
                            .background(DevelopTheme.surfaceSlate)
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                            .overlay(
                                RoundedRectangle(cornerRadius: 4)
                                    .stroke(DevelopTheme.border, lineWidth: 0.75)
                            )
                    }
                    .buttonStyle(.plain)
                    .help("一键智能优化（高光保护）")
                }

                Button {
                    onEditingChanged(true)
                    settings.saturation = isBlackAndWhite ? 0 : -100
                    onEditingChanged(false)
                } label: {
                    Text("黑白")
                        .font(DevelopTheme.smallActionFont)
                        .foregroundStyle(isBlackAndWhite ? DevelopTheme.accentForeground : DevelopTheme.labelPrimary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 3)
                        .background(isBlackAndWhite ? DevelopTheme.accent : DevelopTheme.surfaceSlate)
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                        .overlay(
                            RoundedRectangle(cornerRadius: 4)
                                .stroke(isBlackAndWhite ? DevelopTheme.accent : DevelopTheme.border, lineWidth: 0.75)
                        )
                }
                .buttonStyle(.plain)
                .help(isBlackAndWhite ? "恢复彩色（饱和度归零）" : "切换黑白模式")
            }

            sectionDivider

            // White Balance
            HStack(spacing: 6) {
                Text("White Balance")
                    .font(DevelopTheme.subheaderFont)
                    .foregroundStyle(DevelopTheme.labelSecondary)
                Spacer()
                Button {
                    isWhiteBalanceEyedropperActive.toggle()
                } label: {
                    Image(systemName: "eyedropper")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(isWhiteBalanceEyedropperActive ? DevelopTheme.accentForeground : DevelopTheme.labelSecondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2.5)
                        .background(isWhiteBalanceEyedropperActive ? DevelopTheme.accent : DevelopTheme.wellBackground)
                        .clipShape(RoundedRectangle(cornerRadius: 3))
                        .overlay(
                            RoundedRectangle(cornerRadius: 3)
                                .stroke(isWhiteBalanceEyedropperActive ? DevelopTheme.accent : DevelopTheme.border, lineWidth: 0.75)
                        )
                }
                .buttonStyle(.plain)
                .help("白平衡吸管 (W) — 点击画面中的白色或中性灰区域自动校准白平衡")

                Button("As Shot") {
                    onEditingChanged(true)
                    settings.temperature = nil
                    settings.tint = nil
                    onEditingChanged(false)
                }
                .buttonStyle(.plain)
                .font(DevelopTheme.smallActionFont)
                .foregroundStyle((settings.temperature != nil || settings.tint != nil) ? DevelopTheme.accent : DevelopTheme.labelMuted)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(DevelopTheme.wellBackground)
                .clipShape(RoundedRectangle(cornerRadius: 3))
                .overlay(
                    RoundedRectangle(cornerRadius: 3)
                        .stroke(DevelopTheme.border, lineWidth: 0.75)
                )
            }

            ParameterSlider(
                title: "Temp",
                value: tempBinding,
                range: 2000...50000,
                defaultValue: defaultTemp,
                step: 10,
                decimals: 0,
                unitSuffix: " K",
                scale: .logarithmic,
                trackGradient: LinearGradient(
                    colors: [
                        Color(red: 0.25, green: 0.55, blue: 1.0),
                        Color(red: 0.68, green: 0.80, blue: 0.96),
                        Color(red: 0.94, green: 0.90, blue: 0.74),
                        Color(red: 1.0, green: 0.72, blue: 0.22)
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                ),
                onReset: {
                    settings.temperature = nil
                },
                onEditingChanged: onEditingChanged
            )

            ParameterSlider(
                title: "Tint",
                value: tintBinding,
                range: -150...150,
                defaultValue: defaultTint,
                step: 1,
                decimals: 0,
                showPlusSign: true,
                trackGradient: LinearGradient(
                    colors: [
                        Color(red: 0.20, green: 0.76, blue: 0.42),
                        Color(red: 0.74, green: 0.76, blue: 0.74),
                        Color(red: 0.84, green: 0.28, blue: 0.78)
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                ),
                onReset: {
                    settings.tint = nil
                },
                onEditingChanged: onEditingChanged
            )

            sectionDivider

            // Tone
            Text("Tone")
                .font(DevelopTheme.subheaderFont)
                .foregroundStyle(DevelopTheme.labelSecondary)

            ParameterSlider(
                title: "Exposure",
                value: $settings.exposure,
                range: -5...5,
                defaultValue: 0,
                step: 0.01,
                decimals: 2,
                showPlusSign: true,
                onEditingChanged: onEditingChanged
            )

            ParameterSlider(title: "Contrast", value: $settings.contrast, range: -100...100, defaultValue: 0, step: 1, decimals: 0, showPlusSign: true, onEditingChanged: onEditingChanged)
            ParameterSlider(title: "Highlights", value: $settings.highlights, range: -100...100, defaultValue: 0, step: 1, decimals: 0, showPlusSign: true, onEditingChanged: onEditingChanged)
            ParameterSlider(title: "Shadows", value: $settings.shadows, range: -100...100, defaultValue: 0, step: 1, decimals: 0, showPlusSign: true, onEditingChanged: onEditingChanged)
            ParameterSlider(title: "Whites", value: $settings.whites, range: -100...100, defaultValue: 0, step: 1, decimals: 0, showPlusSign: true, onEditingChanged: onEditingChanged)
            ParameterSlider(title: "Blacks", value: $settings.blacks, range: -100...100, defaultValue: 0, step: 1, decimals: 0, showPlusSign: true, onEditingChanged: onEditingChanged)

            sectionDivider

            // Presence
            Text("Presence")
                .font(DevelopTheme.subheaderFont)
                .foregroundStyle(DevelopTheme.labelSecondary)

            ParameterSlider(title: "Texture", value: $settings.texture, range: -100...100, defaultValue: 0, step: 1, decimals: 0, showPlusSign: true, onEditingChanged: onEditingChanged)
            ParameterSlider(title: "Clarity", value: $settings.clarity, range: -100...100, defaultValue: 0, step: 1, decimals: 0, showPlusSign: true, onEditingChanged: onEditingChanged)
            ParameterSlider(title: "Dehaze", value: $settings.dehaze, range: -100...100, defaultValue: 0, step: 1, decimals: 0, showPlusSign: true, onEditingChanged: onEditingChanged)
            ParameterSlider(title: "Vibrance", value: $settings.vibrance, range: -100...100, defaultValue: 0, step: 1, decimals: 0, showPlusSign: true, onEditingChanged: onEditingChanged)
            ParameterSlider(title: "Saturation", value: $settings.saturation, range: -100...100, defaultValue: 0, step: 1, decimals: 0, showPlusSign: true, onEditingChanged: onEditingChanged)
        }
    }

    private var sectionDivider: some View {
        Rectangle()
            .fill(Color.white.opacity(0.06))
            .frame(height: 1)
            .padding(.vertical, 3)
    }

    private func resetBasic() {
        onEditingChanged(true)
        let d = EditSettings.default
        settings.temperature = d.temperature
        settings.tint = d.tint
        settings.exposure = d.exposure
        settings.contrast = d.contrast
        settings.highlights = d.highlights
        settings.shadows = d.shadows
        settings.whites = d.whites
        settings.blacks = d.blacks
        settings.texture = d.texture
        settings.clarity = d.clarity
        settings.dehaze = d.dehaze
        settings.vibrance = d.vibrance
        settings.saturation = d.saturation
        onEditingChanged(false)
    }
}
