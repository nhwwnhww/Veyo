import EditEngine
import SwiftUI

public struct DevelopPanel: View {
    @Binding private var settings: EditSettings
    private let histogram: Histogram?
    private let asShotTemperature: Double?
    private let asShotTint: Double?
    @Binding private var isCropToolActive: Bool
    @Binding private var showShadowClipping: Bool
    @Binding private var showHighlightClipping: Bool
    @Binding private var isMaskingMode: Bool
    @Binding private var selectedMaskID: UUID?
    @Binding private var hoveredMaskID: UUID?
    @Binding private var showMaskOverlay: Bool
    @Binding private var maskBrushSettings: MaskBrushSettings
    @Binding private var isBoxSelectMaskActive: Bool
    private let isGeneratingMask: Bool
    private let onCreateMask: ((MaskKind) -> Void)?
    private let onMasksMutated: ((String) -> Void)?
    private let availableLensProfiles: [LensProfile]
    private let activeLensProfileSummary: String
    private let supportsBuiltInRAWProfile: Bool
    private let onImportLensProfile: (() -> Void)?
    @Binding private var activeToneCurveMode: ToneCurveMode
    @Binding private var isToneCurveTATActive: Bool
    private let tatHoverLuminance: Double?
    @Binding private var selectedToneCurvePointIndex: Int?
    @Binding private var isToneCurveEditorFocused: Bool
    @Binding private var activeColorMixerTab: ColorMixerTab
    @Binding private var selectedPointColorSwatchID: UUID?
    @Binding private var isPointColorEyedropperActive: Bool
    @Binding private var isPointColorEditorFocused: Bool
    @Binding private var visualizePointColorRange: Bool
    @Binding private var isOptionPreviewingPointColorRange: Bool
    private let canSync: Bool
    private let onSync: (() -> Void)?
    private let externalExpandDetail: Binding<Bool>?
    @Binding private var isDetailLoupeExpanded: Bool
    private let detailLoupeImage: CGImage?
    private let detailLoupeBackingScale: CGFloat
    @Binding private var isDetailLoupePickerActive: Bool
    @Binding private var showSharpeningMaskPreview: Bool
    private let photoISO: Int?
    private let isNativeRAW: Bool
    private let onPanDetailLoupe: (CGSize) -> Void
    private let onRecenterDetailLoupe: () -> Void
    private let onEditingChanged: (Bool) -> Void

    @State private var expandHistogram = true
    @State private var expandBasic = true
    @State private var expandToneCurve = false
    @State private var expandHSL = false
    @State private var expandColorGrading = false
    @State private var localExpandDetail = false
    @State private var expandOptics = false
    @State private var expandCrop = false

    private var expandDetailBinding: Binding<Bool> {
        Binding(
            get: { externalExpandDetail?.wrappedValue ?? localExpandDetail },
            set: { newValue in
                if let externalExpandDetail {
                    externalExpandDetail.wrappedValue = newValue
                } else {
                    localExpandDetail = newValue
                }
            }
        )
    }

    public init(
        settings: Binding<EditSettings>,
        histogram: Histogram?,
        asShotTemperature: Double?,
        asShotTint: Double?,
        isCropToolActive: Binding<Bool>,
        showShadowClipping: Binding<Bool> = .constant(false),
        showHighlightClipping: Binding<Bool> = .constant(false),
        isMaskingMode: Binding<Bool> = .constant(false),
        selectedMaskID: Binding<UUID?> = .constant(nil),
        hoveredMaskID: Binding<UUID?> = .constant(nil),
        showMaskOverlay: Binding<Bool> = .constant(false),
        maskBrushSettings: Binding<MaskBrushSettings> = .constant(MaskBrushSettings()),
        isBoxSelectMaskActive: Binding<Bool> = .constant(false),
        isGeneratingMask: Bool = false,
        onCreateMask: ((MaskKind) -> Void)? = nil,
        onMasksMutated: ((String) -> Void)? = nil,
        availableLensProfiles: [LensProfile] = [],
        activeLensProfileSummary: String = "Auto",
        supportsBuiltInRAWProfile: Bool = false,
        onImportLensProfile: (() -> Void)? = nil,
        activeToneCurveMode: Binding<ToneCurveMode> = .constant(.rgb),
        isToneCurveTATActive: Binding<Bool> = .constant(false),
        tatHoverLuminance: Double? = nil,
        selectedToneCurvePointIndex: Binding<Int?> = .constant(nil),
        isToneCurveEditorFocused: Binding<Bool> = .constant(false),
        activeColorMixerTab: Binding<ColorMixerTab> = .constant(.mixer),
        selectedPointColorSwatchID: Binding<UUID?> = .constant(nil),
        isPointColorEyedropperActive: Binding<Bool> = .constant(false),
        isPointColorEditorFocused: Binding<Bool> = .constant(false),
        visualizePointColorRange: Binding<Bool> = .constant(false),
        isOptionPreviewingPointColorRange: Binding<Bool> = .constant(false),
        canSync: Bool = false,
        onSync: (() -> Void)? = nil,
        isDetailExpanded: Binding<Bool>? = nil,
        isDetailLoupeExpanded: Binding<Bool> = .constant(true),
        detailLoupeImage: CGImage? = nil,
        detailLoupeBackingScale: CGFloat = 2.0,
        isDetailLoupePickerActive: Binding<Bool> = .constant(false),
        showSharpeningMaskPreview: Binding<Bool> = .constant(false),
        photoISO: Int? = nil,
        isNativeRAW: Bool = false,
        onPanDetailLoupe: @escaping (CGSize) -> Void = { _ in },
        onRecenterDetailLoupe: @escaping () -> Void = {},
        onEditingChanged: @escaping (Bool) -> Void
    ) {
        self._settings = settings
        self.histogram = histogram
        self.asShotTemperature = asShotTemperature
        self.asShotTint = asShotTint
        self._isCropToolActive = isCropToolActive
        self._showShadowClipping = showShadowClipping
        self._showHighlightClipping = showHighlightClipping
        self._isMaskingMode = isMaskingMode
        self._selectedMaskID = selectedMaskID
        self._hoveredMaskID = hoveredMaskID
        self._showMaskOverlay = showMaskOverlay
        self._maskBrushSettings = maskBrushSettings
        self._isBoxSelectMaskActive = isBoxSelectMaskActive
        self.isGeneratingMask = isGeneratingMask
        self.onCreateMask = onCreateMask
        self.onMasksMutated = onMasksMutated
        self.availableLensProfiles = availableLensProfiles
        self.activeLensProfileSummary = activeLensProfileSummary
        self.supportsBuiltInRAWProfile = supportsBuiltInRAWProfile
        self.onImportLensProfile = onImportLensProfile
        self._activeToneCurveMode = activeToneCurveMode
        self._isToneCurveTATActive = isToneCurveTATActive
        self.tatHoverLuminance = tatHoverLuminance
        self._selectedToneCurvePointIndex = selectedToneCurvePointIndex
        self._isToneCurveEditorFocused = isToneCurveEditorFocused
        self._activeColorMixerTab = activeColorMixerTab
        self._selectedPointColorSwatchID = selectedPointColorSwatchID
        self._isPointColorEyedropperActive = isPointColorEyedropperActive
        self._isPointColorEditorFocused = isPointColorEditorFocused
        self._visualizePointColorRange = visualizePointColorRange
        self._isOptionPreviewingPointColorRange = isOptionPreviewingPointColorRange
        self.canSync = canSync
        self.onSync = onSync
        self.externalExpandDetail = isDetailExpanded
        self._isDetailLoupeExpanded = isDetailLoupeExpanded
        self.detailLoupeImage = detailLoupeImage
        self.detailLoupeBackingScale = detailLoupeBackingScale
        self._isDetailLoupePickerActive = isDetailLoupePickerActive
        self._showSharpeningMaskPreview = showSharpeningMaskPreview
        self.photoISO = photoISO
        self.isNativeRAW = isNativeRAW
        self.onPanDetailLoupe = onPanDetailLoupe
        self.onRecenterDetailLoupe = onRecenterDetailLoupe
        self.onEditingChanged = onEditingChanged
    }

    public var body: some View {
        VStack(spacing: 0) {
            modeBar

            ScrollView(.vertical) {
                LazyVStack(spacing: 0) {
                    PanelSection(title: "Histogram", isExpanded: $expandHistogram) {
                        HistogramView(
                            histogram: histogram,
                            showShadowClipping: $showShadowClipping,
                            showHighlightClipping: $showHighlightClipping
                        )
                    }

                    if isMaskingMode {
                        MaskingSection(
                            masks: $settings.masks,
                            selectedMaskID: $selectedMaskID,
                            hoveredMaskID: $hoveredMaskID,
                            showMaskOverlay: $showMaskOverlay,
                            brushSettings: $maskBrushSettings,
                            isBoxSelectActive: $isBoxSelectMaskActive,
                            isGeneratingMask: isGeneratingMask,
                            onCreateMask: { kind in
                                onCreateMask?(kind)
                            },
                            onMasksMutated: { label in
                                onMasksMutated?(label)
                            },
                            onEditingChanged: onEditingChanged
                        )
                    } else {
                        BasicSection(
                            settings: $settings,
                            asShotTemperature: asShotTemperature,
                            asShotTint: asShotTint,
                            isExpanded: $expandBasic,
                            onEditingChanged: onEditingChanged
                        )

                        ToneCurveSection(
                            toneCurve: $settings.toneCurve,
                            activeMode: $activeToneCurveMode,
                            isTATActive: $isToneCurveTATActive,
                            tatHoverLuminance: tatHoverLuminance,
                            selectedPointIndex: $selectedToneCurvePointIndex,
                            isEditorFocused: $isToneCurveEditorFocused,
                            histogram: histogram,
                            isExpanded: $expandToneCurve,
                            onEditingChanged: onEditingChanged
                        )

                        ColorMixerSection(
                            settings: $settings,
                            activeTab: $activeColorMixerTab,
                            selectedSwatchID: $selectedPointColorSwatchID,
                            isEyedropperActive: $isPointColorEyedropperActive,
                            isEditorFocused: $isPointColorEditorFocused,
                            visualizeRange: $visualizePointColorRange,
                            isOptionVisualizingRange: $isOptionPreviewingPointColorRange,
                            isExpanded: $expandHSL,
                            onEditingChanged: onEditingChanged
                        )

                        ColorGradingSection(
                            colorGrading: $settings.colorGrading,
                            isExpanded: $expandColorGrading,
                            onEditingChanged: onEditingChanged
                        )

                        DetailSection(
                            settings: $settings,
                            isExpanded: expandDetailBinding,
                            detailLoupeImage: detailLoupeImage,
                            detailLoupeBackingScale: detailLoupeBackingScale,
                            isLoupeExpanded: $isDetailLoupeExpanded,
                            isLoupePickerActive: $isDetailLoupePickerActive,
                            showSharpeningMaskPreview: $showSharpeningMaskPreview,
                            photoISO: photoISO,
                            isNativeRAW: isNativeRAW,
                            onPanLoupe: onPanDetailLoupe,
                            onRecenterLoupe: onRecenterDetailLoupe,
                            onEditingChanged: onEditingChanged
                        )

                        OpticsAndEffectsSection(
                            settings: $settings,
                            isExpanded: $expandOptics,
                            availableLensProfiles: availableLensProfiles,
                            activeLensProfileSummary: activeLensProfileSummary,
                            supportsBuiltInRAWProfile: supportsBuiltInRAWProfile,
                            onImportLensProfile: onImportLensProfile,
                            onEditingChanged: onEditingChanged
                        )

                        CropSection(
                            crop: $settings.crop,
                            isCropToolActive: $isCropToolActive,
                            isExpanded: $expandCrop,
                            onEditingChanged: onEditingChanged
                        )
                    }
                }
            }

            HStack(spacing: 8) {
                Button("Sync…") {
                    onSync?()
                }
                .buttonStyle(.plain)
                .font(DevelopTheme.smallActionFont)
                .foregroundStyle((canSync && onSync != nil) ? DevelopTheme.labelPrimary : DevelopTheme.labelMuted)
                .disabled(!canSync || onSync == nil)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(DevelopTheme.wellBackground.opacity((canSync && onSync != nil) ? 1.0 : 0.6))
                .clipShape(RoundedRectangle(cornerRadius: 4))
                .overlay(
                    RoundedRectangle(cornerRadius: 4)
                        .stroke(DevelopTheme.border.opacity((canSync && onSync != nil) ? 1.0 : 0.6), lineWidth: 0.75)
                )
                .help(canSync ? "Synchronize selected Develop settings to selected photos" : "Select multiple photos to synchronize settings")

                Spacer()

                Button("Reset All") {
                    onEditingChanged(true)
                    settings = .default
                    onEditingChanged(false)
                }
                .buttonStyle(.plain)
                .font(DevelopTheme.smallActionFont)
                .foregroundStyle(settings.isDefault ? DevelopTheme.labelMuted : DevelopTheme.labelPrimary)
                .disabled(settings.isDefault)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(DevelopTheme.wellBackground)
                .clipShape(RoundedRectangle(cornerRadius: 4))
                .overlay(
                    RoundedRectangle(cornerRadius: 4)
                        .stroke(DevelopTheme.border, lineWidth: 0.75)
                )
                .help("Reset All Settings (Cmd+Shift+R)")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(DevelopTheme.sectionHeaderBackground)
            .overlay(alignment: .top) {
                Rectangle()
                    .fill(DevelopTheme.divider)
                    .frame(height: 1)
            }
        }
        .background(DevelopTheme.panelBackground)
        .preferredColorScheme(.dark)
    }

    private var modeBar: some View {
        HStack(spacing: 6) {
            modeButton(title: "Edit", systemImage: "slider.horizontal.3", active: !isMaskingMode) {
                isMaskingMode = false
            }

            modeButton(
                title: settings.masks.isEmpty ? "Masking" : "Masking (\(settings.masks.count))",
                systemImage: "circle.dotted.circle",
                active: isMaskingMode
            ) {
                isMaskingMode = true
            }
            .help("Toggle AI Masking Panel (Shift+W)")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(DevelopTheme.sectionHeaderBackground)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(DevelopTheme.divider)
                .frame(height: 1)
        }
    }

    private func modeButton(title: String, systemImage: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: systemImage)
                    .font(.system(size: 11))
                Text(title)
                    .font(.system(size: 11, weight: active ? .semibold : .regular))
                    .lineLimit(1)
            }
            .foregroundStyle(active ? .white : DevelopTheme.labelSecondary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 5)
            .background(active ? Color.white.opacity(0.14) : DevelopTheme.wellBackground.opacity(0.6))
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .overlay(
                RoundedRectangle(cornerRadius: 4)
                    .stroke(active ? DevelopTheme.accent.opacity(0.8) : DevelopTheme.border.opacity(0.6), lineWidth: 0.75)
            )
        }
        .buttonStyle(.plain)
    }
}

#Preview("Develop Panel") {
    struct PreviewHost: View {
        @State var settings = EditSettings.default
        @State var isCropActive = false

        var body: some View {
            DevelopPanel(
                settings: $settings,
                histogram: nil,
                asShotTemperature: 5500,
                asShotTint: 4,
                isCropToolActive: $isCropActive,
                onEditingChanged: { _ in }
            )
            .frame(width: 290, height: 760)
        }
    }
    return PreviewHost()
}
