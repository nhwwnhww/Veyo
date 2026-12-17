import AppKit
import EditEngine
import SwiftUI

struct DetailSection: View {
    @Binding var settings: EditSettings
    @Binding var isExpanded: Bool
    let detailLoupeImage: CGImage?
    let detailLoupeBackingScale: CGFloat
    @Binding var isLoupeExpanded: Bool
    @Binding var isLoupePickerActive: Bool
    @Binding var showSharpeningMaskPreview: Bool
    let photoISO: Int?
    let isNativeRAW: Bool
    let onPanLoupe: (CGSize) -> Void
    let onRecenterLoupe: () -> Void
    let onEditingChanged: (Bool) -> Void

    @State private var expandManualNR = true
    @State private var lastLoupeTranslation: CGSize = .zero

    init(
        settings: Binding<EditSettings>,
        isExpanded: Binding<Bool>,
        detailLoupeImage: CGImage? = nil,
        detailLoupeBackingScale: CGFloat = 2.0,
        isLoupeExpanded: Binding<Bool> = .constant(true),
        isLoupePickerActive: Binding<Bool> = .constant(false),
        showSharpeningMaskPreview: Binding<Bool> = .constant(false),
        photoISO: Int? = nil,
        isNativeRAW: Bool = false,
        onPanLoupe: @escaping (CGSize) -> Void = { _ in },
        onRecenterLoupe: @escaping () -> Void = {},
        onEditingChanged: @escaping (Bool) -> Void
    ) {
        self._settings = settings
        self._isExpanded = isExpanded
        self.detailLoupeImage = detailLoupeImage
        self.detailLoupeBackingScale = detailLoupeBackingScale
        self._isLoupeExpanded = isLoupeExpanded
        self._isLoupePickerActive = isLoupePickerActive
        self._showSharpeningMaskPreview = showSharpeningMaskPreview
        self.photoISO = photoISO
        self.isNativeRAW = isNativeRAW
        self.onPanLoupe = onPanLoupe
        self.onRecenterLoupe = onRecenterLoupe
        self.onEditingChanged = onEditingChanged
    }

    private var isModified: Bool {
        settings.detail.isModified
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar

            if isExpanded {
                VStack(alignment: .leading, spacing: 8) {
                    loupeSection

                    VStack(alignment: .leading, spacing: 7) {
                        sharpeningSection

                        Rectangle()
                            .fill(DevelopTheme.divider)
                            .frame(height: 1)
                            .padding(.vertical, 2)

                        noiseReductionSection
                    }
                    .opacity(settings.detailEnabled ? 1.0 : 0.55)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(DevelopTheme.panelBackground)
            }

            Rectangle()
                .fill(DevelopTheme.divider)
                .frame(height: 1)
        }
    }

    // MARK: - Header Bar

    private var headerBar: some View {
        HStack(spacing: 6) {
            Button {
                onEditingChanged(true)
                settings.detailEnabled.toggle()
                onEditingChanged(false)
            } label: {
                Image(systemName: settings.detailEnabled ? "eye" : "eye.slash")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(
                        settings.detailEnabled
                            ? (settings.detail.hasActiveEffect ? DevelopTheme.accent : DevelopTheme.labelPrimary)
                            : DevelopTheme.labelMuted
                    )
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(settings.detailEnabled ? "Disable Detail (Compare Before/After)" : "Enable Detail")

            Button {
                withAnimation(.easeInOut(duration: 0.14)) {
                    isExpanded.toggle()
                }
            } label: {
                HStack(spacing: 5) {
                    Text("Detail")
                        .font(DevelopTheme.sectionHeaderFont)
                        .foregroundStyle(DevelopTheme.labelPrimary)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button("Reset") {
                onEditingChanged(true)
                settings.detail = .default
                onEditingChanged(false)
            }
            .buttonStyle(.plain)
            .font(DevelopTheme.smallActionFont)
            .foregroundStyle(isModified ? DevelopTheme.accent : DevelopTheme.labelMuted)
            .disabled(!isModified)
            .help("Reset Detail Settings")

            Button {
                withAnimation(.easeInOut(duration: 0.14)) {
                    isExpanded.toggle()
                }
            } label: {
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(DevelopTheme.labelSecondary)
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    .frame(width: 12, height: 12)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(DevelopTheme.sectionHeaderBackground)
    }

    // MARK: - 1:1 Detail Loupe

    private var loupeSection: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Button {
                    isLoupePickerActive.toggle()
                    if isLoupePickerActive && !isLoupeExpanded {
                        withAnimation(.easeInOut(duration: 0.14)) {
                            isLoupeExpanded = true
                        }
                    }
                } label: {
                    Image(systemName: "scope")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(isLoupePickerActive ? DevelopTheme.accent : DevelopTheme.labelSecondary)
                        .frame(width: 20, height: 20)
                        .background(isLoupePickerActive ? DevelopTheme.accent.opacity(0.20) : DevelopTheme.wellBackground)
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                        .overlay(
                            RoundedRectangle(cornerRadius: 4)
                                .stroke(isLoupePickerActive ? DevelopTheme.accent : DevelopTheme.border, lineWidth: 0.9)
                        )
                }
                .buttonStyle(.plain)
                .help("Pick 1:1 Detail Loupe Focus Point on Main Image (Esc to cancel)")

                Text("1:1 Preview")
                    .font(DevelopTheme.subheaderFont)
                    .foregroundStyle(DevelopTheme.labelSecondary)

                if showSharpeningMaskPreview {
                    Text("Mask")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(DevelopTheme.accent)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(DevelopTheme.accent.opacity(0.16))
                        .clipShape(RoundedRectangle(cornerRadius: 3))
                }

                Spacer()

                Button {
                    withAnimation(.easeInOut(duration: 0.14)) {
                        isLoupeExpanded.toggle()
                    }
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(DevelopTheme.labelSecondary)
                        .rotationEffect(.degrees(isLoupeExpanded ? 90 : 0))
                        .frame(width: 16, height: 16)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(isLoupeExpanded ? "Collapse 1:1 Detail Preview" : "Expand 1:1 Detail Preview")
            }

            if isLoupeExpanded {
                ZStack(alignment: .bottomTrailing) {
                    Color(white: 0.08)

                    if let cgImage = detailLoupeImage {
                        Image(decorative: cgImage, scale: max(1.0, detailLoupeBackingScale), orientation: .up)
                            .resizable()
                            .interpolation(.none)
                            .scaledToFill()
                    } else {
                        VStack(spacing: 4) {
                            Image(systemName: "viewfinder")
                                .font(.system(size: 18))
                                .foregroundStyle(DevelopTheme.labelMuted)
                            Text("1:1 Native Pixels")
                                .font(.system(size: 10))
                                .foregroundStyle(DevelopTheme.labelMuted)
                        }
                    }

                    Text("1:1")
                        .font(.system(size: 9.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(Color.white.opacity(0.85))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(Color.black.opacity(0.55))
                        .clipShape(RoundedRectangle(cornerRadius: 3))
                        .padding(5)
                        .allowsHitTesting(false)
                }
                .aspectRatio(1.35, contentMode: .fit)
                .frame(maxWidth: .infinity)
                .clipped()
                .background(DevelopTheme.wellBackground)
                .clipShape(RoundedRectangle(cornerRadius: 4))
                .overlay(
                    RoundedRectangle(cornerRadius: 4)
                        .stroke(isLoupePickerActive ? DevelopTheme.accent.opacity(0.8) : DevelopTheme.border, lineWidth: 1)
                )
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 1)
                        .onChanged { gesture in
                            let dx = gesture.translation.width - lastLoupeTranslation.width
                            let dy = gesture.translation.height - lastLoupeTranslation.height
                            lastLoupeTranslation = gesture.translation
                            onPanLoupe(CGSize(width: dx, height: dy))
                        }
                        .onEnded { _ in
                            lastLoupeTranslation = .zero
                        }
                )
                .onTapGesture(count: 2) {
                    onRecenterLoupe()
                }
                .help("Drag to pan 1:1 area • Double-click to center")
            }
        }
    }

    // MARK: - Sharpening

    private var sharpeningSection: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("Sharpening")
                .font(DevelopTheme.subheaderFont)
                .foregroundStyle(DevelopTheme.labelPrimary)

            ParameterSlider(
                title: "Amount",
                value: $settings.sharpening,
                range: 0...150,
                defaultValue: EditSettings.default.sharpening,
                step: 1,
                decimals: 0,
                onEditingChanged: onEditingChanged
            )
            ParameterSlider(
                title: "Radius",
                value: $settings.sharpeningRadius,
                range: 0.5...3.0,
                defaultValue: EditSettings.default.sharpeningRadius,
                step: 0.1,
                decimals: 1,
                onEditingChanged: onEditingChanged
            )
            ParameterSlider(
                title: "Detail",
                value: $settings.sharpeningDetail,
                range: 0...100,
                defaultValue: EditSettings.default.sharpeningDetail,
                step: 1,
                decimals: 0,
                onEditingChanged: onEditingChanged
            )
            ParameterSlider(
                title: "Masking",
                value: $settings.sharpeningMasking,
                range: 0...100,
                defaultValue: EditSettings.default.sharpeningMasking,
                step: 1,
                decimals: 0,
                onOptionDragStateChanged: { isOpt in
                    if showSharpeningMaskPreview != isOpt {
                        showSharpeningMaskPreview = isOpt
                    }
                },
                onEditingChanged: onEditingChanged
            )
            .help("Hold Option while dragging Masking to preview edge mask")
        }
    }

    // MARK: - Noise Reduction

    private var noiseReductionSection: some View {
        let lumDisabled = settings.luminanceNoiseReduction < 0.5
        let colorDisabled = settings.colorNoiseReduction < 0.5

        return VStack(alignment: .leading, spacing: 7) {
            Text("Noise Reduction")
                .font(DevelopTheme.subheaderFont)
                .foregroundStyle(DevelopTheme.labelPrimary)

            HStack(spacing: 6) {
                Button {} label: {
                    HStack(spacing: 4) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 10))
                        Text("Denoise…")
                            .font(DevelopTheme.smallActionFont)
                    }
                    .foregroundStyle(DevelopTheme.labelMuted)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 5)
                    .background(DevelopTheme.wellBackground.opacity(0.6))
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    .overlay(
                        RoundedRectangle(cornerRadius: 4)
                            .stroke(DevelopTheme.border.opacity(0.6), lineWidth: 0.75)
                    )
                }
                .buttonStyle(.plain)
                .disabled(true)
                .help("Reserved for local CoreML AI Denoise model (Coming Soon)")

                Button {
                    let rec = DetailSettings.recommendedDenoise(forISO: photoISO, isNativeRAW: isNativeRAW)
                    onEditingChanged(true)
                    settings.detailEnabled = true
                    settings.luminanceNoiseReduction = rec.luminance
                    settings.luminanceNoiseDetail = rec.lumDetail
                    settings.luminanceNoiseContrast = rec.lumContrast
                    settings.colorNoiseReduction = rec.color
                    settings.colorNoiseDetail = rec.colorDetail
                    settings.colorNoiseSmoothness = rec.colorSmoothness
                    onEditingChanged(false)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "wand.and.stars")
                            .font(.system(size: 10))
                        Text("Auto Denoise")
                            .font(DevelopTheme.smallActionFont)
                    }
                    .foregroundStyle(DevelopTheme.labelPrimary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 5)
                    .background(DevelopTheme.wellBackground)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    .overlay(
                        RoundedRectangle(cornerRadius: 4)
                            .stroke(DevelopTheme.border, lineWidth: 0.75)
                    )
                }
                .buttonStyle(.plain)
                .help(photoISO.map { "Apply recommended Luminance & Color NR for ISO \($0)" } ?? "Apply recommended Luminance & Color NR")
            }

            Button {
                withAnimation(.easeInOut(duration: 0.14)) {
                    expandManualNR.toggle()
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(DevelopTheme.labelSecondary)
                        .rotationEffect(.degrees(expandManualNR ? 90 : 0))
                    Text("Manual Noise Reduction")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(DevelopTheme.labelSecondary)
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.top, 2)

            if expandManualNR {
                VStack(alignment: .leading, spacing: 7) {
                    ParameterSlider(
                        title: "Luminance",
                        value: $settings.luminanceNoiseReduction,
                        range: 0...100,
                        defaultValue: EditSettings.default.luminanceNoiseReduction,
                        step: 1,
                        decimals: 0,
                        onEditingChanged: onEditingChanged
                    )
                    ParameterSlider(
                        title: "Detail",
                        value: $settings.luminanceNoiseDetail,
                        range: 0...100,
                        defaultValue: EditSettings.default.luminanceNoiseDetail,
                        step: 1,
                        decimals: 0,
                        onEditingChanged: onEditingChanged
                    )
                    .disabled(lumDisabled)
                    .opacity(lumDisabled ? 0.38 : 1.0)

                    ParameterSlider(
                        title: "Contrast",
                        value: $settings.luminanceNoiseContrast,
                        range: 0...100,
                        defaultValue: EditSettings.default.luminanceNoiseContrast,
                        step: 1,
                        decimals: 0,
                        onEditingChanged: onEditingChanged
                    )
                    .disabled(lumDisabled)
                    .opacity(lumDisabled ? 0.38 : 1.0)

                    Rectangle()
                        .fill(Color.white.opacity(0.05))
                        .frame(height: 1)
                        .padding(.vertical, 1)

                    ParameterSlider(
                        title: "Color",
                        value: $settings.colorNoiseReduction,
                        range: 0...100,
                        defaultValue: EditSettings.default.colorNoiseReduction,
                        step: 1,
                        decimals: 0,
                        onEditingChanged: onEditingChanged
                    )
                    ParameterSlider(
                        title: "Detail",
                        value: $settings.colorNoiseDetail,
                        range: 0...100,
                        defaultValue: EditSettings.default.colorNoiseDetail,
                        step: 1,
                        decimals: 0,
                        onEditingChanged: onEditingChanged
                    )
                    .disabled(colorDisabled)
                    .opacity(colorDisabled ? 0.38 : 1.0)

                    ParameterSlider(
                        title: "Smoothness",
                        value: $settings.colorNoiseSmoothness,
                        range: 0...100,
                        defaultValue: EditSettings.default.colorNoiseSmoothness,
                        step: 1,
                        decimals: 0,
                        onEditingChanged: onEditingChanged
                    )
                    .disabled(colorDisabled)
                    .opacity(colorDisabled ? 0.38 : 1.0)
                }
            }
        }
    }
}

struct OpticsAndEffectsSection: View {
    @Binding var settings: EditSettings
    @Binding var isExpanded: Bool
    var availableLensProfiles: [LensProfile] = []
    var activeLensProfileSummary: String = "Auto"
    var supportsBuiltInRAWProfile: Bool = false
    var onImportLensProfile: (() -> Void)? = nil
    let onEditingChanged: (Bool) -> Void

    private var isModified: Bool {
        let d = EditSettings.default
        return settings.lensCorrection != d.lensCorrection ||
            settings.lensProfileID != d.lensProfileID ||
            settings.removeChromaticAberration != d.removeChromaticAberration ||
            settings.lensDistortionAmount != d.lensDistortionAmount ||
            settings.lensVignettingAmount != d.lensVignettingAmount ||
            settings.vignetteAmount != d.vignetteAmount ||
            settings.grainAmount != d.grainAmount ||
            settings.bloomAmount != d.bloomAmount
    }

    var body: some View {
        PanelSection(
            title: "Optics & Effects",
            isExpanded: $isExpanded,
            isModified: isModified,
            onReset: {
                onEditingChanged(true)
                let d = EditSettings.default
                settings.lensCorrection = d.lensCorrection
                settings.lensProfileID = d.lensProfileID
                settings.removeChromaticAberration = d.removeChromaticAberration
                settings.lensDistortionAmount = d.lensDistortionAmount
                settings.lensVignettingAmount = d.lensVignettingAmount
                settings.vignetteAmount = d.vignetteAmount
                settings.grainAmount = d.grainAmount
                settings.bloomAmount = d.bloomAmount
                onEditingChanged(false)
            }
        ) {
            HStack {
                Toggle(isOn: Binding(
                    get: { settings.lensCorrection },
                    set: { newVal in
                        onEditingChanged(true)
                        settings.lensCorrection = newVal
                        onEditingChanged(false)
                    }
                )) {
                    Text("Lens Correction")
                        .font(DevelopTheme.labelFont)
                        .foregroundStyle(DevelopTheme.labelPrimary)
                }
                .toggleStyle(.checkbox)
                Spacer()
            }

            if settings.lensCorrection {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        Text("Profile")
                            .font(DevelopTheme.labelFont)
                            .foregroundStyle(DevelopTheme.labelSecondary)

                        Spacer(minLength: 4)

                        Menu {
                            Button {
                                onEditingChanged(true)
                                settings.lensProfileID = nil
                                onEditingChanged(false)
                            } label: {
                                if settings.lensProfileID == nil {
                                    Label("Auto", systemImage: "checkmark")
                                } else {
                                    Text("Auto")
                                }
                            }

                            if supportsBuiltInRAWProfile {
                                Button {
                                    onEditingChanged(true)
                                    settings.lensProfileID = LensProfileManager.builtInRAWProfileID
                                    onEditingChanged(false)
                                } label: {
                                    if settings.lensProfileID == LensProfileManager.builtInRAWProfileID {
                                        Label("Built-in RAW Profile", systemImage: "checkmark")
                                    } else {
                                        Text("Built-in RAW Profile")
                                    }
                                }
                            }

                            Button {
                                onEditingChanged(true)
                                settings.lensProfileID = LensProfileManager.disabledProfileID
                                onEditingChanged(false)
                            } label: {
                                if settings.lensProfileID == LensProfileManager.disabledProfileID {
                                    Label("None", systemImage: "checkmark")
                                } else {
                                    Text("None")
                                }
                            }

                            if !availableLensProfiles.isEmpty {
                                Divider()
                                ForEach(availableLensProfiles) { profile in
                                    Button {
                                        onEditingChanged(true)
                                        settings.lensProfileID = profile.id
                                        onEditingChanged(false)
                                    } label: {
                                        let label = "\(profile.displayName) (\(profile.source.badgeLabel))"
                                        if settings.lensProfileID == profile.id {
                                            Label(label, systemImage: "checkmark")
                                        } else {
                                            Text(label)
                                        }
                                    }
                                }
                            }

                            if let onImportLensProfile {
                                Divider()
                                Button {
                                    onImportLensProfile()
                                } label: {
                                    Label("Import .lcp Profile…", systemImage: "folder.badge.plus")
                                }
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Text(activeLensProfileSummary)
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundStyle(DevelopTheme.labelPrimary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.system(size: 8.5))
                                    .foregroundStyle(DevelopTheme.labelMuted)
                            }
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(DevelopTheme.wellBackground)
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                            .overlay(
                                RoundedRectangle(cornerRadius: 4)
                                    .stroke(DevelopTheme.border, lineWidth: 0.75)
                            )
                        }
                        .menuStyle(.borderlessButton)
                        .frame(maxWidth: 195, alignment: .trailing)
                    }

                    Toggle(isOn: Binding(
                        get: { settings.removeChromaticAberration },
                        set: { newVal in
                            onEditingChanged(true)
                            settings.removeChromaticAberration = newVal
                            onEditingChanged(false)
                        }
                    )) {
                        Text("Remove Chromatic Aberration")
                            .font(DevelopTheme.labelFont)
                            .foregroundStyle(DevelopTheme.labelPrimary)
                    }
                    .toggleStyle(.checkbox)

                    ParameterSlider(
                        title: "Distortion",
                        value: $settings.lensDistortionAmount,
                        range: 0...200,
                        defaultValue: EditSettings.default.lensDistortionAmount,
                        step: 1,
                        decimals: 0,
                        unitSuffix: "%",
                        onEditingChanged: onEditingChanged
                    )

                    ParameterSlider(
                        title: "Vignetting",
                        value: $settings.lensVignettingAmount,
                        range: 0...200,
                        defaultValue: EditSettings.default.lensVignettingAmount,
                        step: 1,
                        decimals: 0,
                        unitSuffix: "%",
                        onEditingChanged: onEditingChanged
                    )
                }
                .padding(.leading, 8)
            }

            Rectangle()
                .fill(Color.white.opacity(0.06))
                .frame(height: 1)
                .padding(.vertical, 3)

            ParameterSlider(
                title: "Vignette",
                value: $settings.vignetteAmount,
                range: -100...100,
                defaultValue: EditSettings.default.vignetteAmount,
                step: 1,
                decimals: 0,
                showPlusSign: true,
                onEditingChanged: onEditingChanged
            )

            ParameterSlider(
                title: "Grain",
                value: $settings.grainAmount,
                range: 0...100,
                defaultValue: EditSettings.default.grainAmount,
                step: 1,
                decimals: 0,
                onEditingChanged: onEditingChanged
            )

            ParameterSlider(
                title: "Bloom",
                value: $settings.bloomAmount,
                range: 0...100,
                defaultValue: EditSettings.default.bloomAmount,
                step: 1,
                decimals: 0,
                onEditingChanged: onEditingChanged
            )
        }
    }
}
