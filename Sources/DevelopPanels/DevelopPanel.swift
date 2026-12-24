import EditEngine
import SwiftUI

public struct DevelopCameraEXIF: Equatable, Sendable {
    public let iso: Int?
    public let lensModel: String?
    public let focalLength: Double?
    public let fNumber: Double?
    public let shutterSpeedDescription: String?

    public init(
        iso: Int? = nil,
        lensModel: String? = nil,
        focalLength: Double? = nil,
        fNumber: Double? = nil,
        shutterSpeedDescription: String? = nil
    ) {
        self.iso = iso
        self.lensModel = lensModel
        self.focalLength = focalLength
        self.fNumber = fNumber
        self.shutterSpeedDescription = shutterSpeedDescription
    }
}

public struct DevelopPanel: View {
    @Binding private var settings: EditSettings
    private let histogram: Histogram?
    private let asShotTemperature: Double?
    private let asShotTint: Double?
    @Binding private var isWhiteBalanceEyedropperActive: Bool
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
    @Binding private var isLiquifyMode: Bool
    @Binding private var liquifyTab: LiquifyPanelTab
    @Binding private var liquifyActiveTool: PhotoLiquifyToolKind
    @Binding private var liquifyBrushRadius: Double
    @Binding private var liquifyBrushStrength: Double
    @Binding private var selectedLiquifyFaceID: UUID?
    @Binding private var selectedLiquifyBodyID: UUID?
    private let liquifyDetectedFaces: [PhotoLiquifyDetectedFace]
    private let liquifyDetectedBodies: [PhotoLiquifyDetectedBody]
    private let isDetectingLiquifyAnchors: Bool
    private let canUndoLiquifyStroke: Bool
    private let canRedoLiquifyStroke: Bool
    private let onUndoLiquifyStroke: (() -> Void)?
    private let onRedoLiquifyStroke: (() -> Void)?
    private let onClearLiquifyStrokes: (() -> Void)?
    private let onResetLiquifyAll: (() -> Void)?
    private let onFocusLiquifyFace: (() -> Void)?
    private let onFocusLiquifyBody: (() -> Void)?
    private let onResetCanvasZoom: (() -> Void)?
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
    private let cameraEXIF: DevelopCameraEXIF?
    private let isNativeRAW: Bool
    private let onSmartEnhance: (() -> Void)?
    private let photoNoiseAnalysis: PhotoNoiseAnalysis?
    private let isAnalyzingPhotoNoise: Bool
    private let onAnalyzePhotoNoise: (() -> Void)?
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
        isWhiteBalanceEyedropperActive: Binding<Bool> = .constant(false),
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
        isLiquifyMode: Binding<Bool> = .constant(false),
        liquifyTab: Binding<LiquifyPanelTab> = .constant(.manual),
        liquifyActiveTool: Binding<PhotoLiquifyToolKind> = .constant(.push),
        liquifyBrushRadius: Binding<Double> = .constant(0.10),
        liquifyBrushStrength: Binding<Double> = .constant(0.55),
        selectedLiquifyFaceID: Binding<UUID?> = .constant(nil),
        selectedLiquifyBodyID: Binding<UUID?> = .constant(nil),
        liquifyDetectedFaces: [PhotoLiquifyDetectedFace] = [],
        liquifyDetectedBodies: [PhotoLiquifyDetectedBody] = [],
        isDetectingLiquifyAnchors: Bool = false,
        canUndoLiquifyStroke: Bool = false,
        canRedoLiquifyStroke: Bool = false,
        onUndoLiquifyStroke: (() -> Void)? = nil,
        onRedoLiquifyStroke: (() -> Void)? = nil,
        onClearLiquifyStrokes: (() -> Void)? = nil,
        onResetLiquifyAll: (() -> Void)? = nil,
        onFocusLiquifyFace: (() -> Void)? = nil,
        onFocusLiquifyBody: (() -> Void)? = nil,
        onResetCanvasZoom: (() -> Void)? = nil,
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
        cameraEXIF: DevelopCameraEXIF? = nil,
        isNativeRAW: Bool = false,
        onSmartEnhance: (() -> Void)? = nil,
        photoNoiseAnalysis: PhotoNoiseAnalysis? = nil,
        isAnalyzingPhotoNoise: Bool = false,
        onAnalyzePhotoNoise: (() -> Void)? = nil,
        onPanDetailLoupe: @escaping (CGSize) -> Void = { _ in },
        onRecenterDetailLoupe: @escaping () -> Void = {},
        onEditingChanged: @escaping (Bool) -> Void
    ) {
        self._settings = settings
        self.histogram = histogram
        self.asShotTemperature = asShotTemperature
        self.asShotTint = asShotTint
        self._isWhiteBalanceEyedropperActive = isWhiteBalanceEyedropperActive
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
        self._isLiquifyMode = isLiquifyMode
        self._liquifyTab = liquifyTab
        self._liquifyActiveTool = liquifyActiveTool
        self._liquifyBrushRadius = liquifyBrushRadius
        self._liquifyBrushStrength = liquifyBrushStrength
        self._selectedLiquifyFaceID = selectedLiquifyFaceID
        self._selectedLiquifyBodyID = selectedLiquifyBodyID
        self.liquifyDetectedFaces = liquifyDetectedFaces
        self.liquifyDetectedBodies = liquifyDetectedBodies
        self.isDetectingLiquifyAnchors = isDetectingLiquifyAnchors
        self.canUndoLiquifyStroke = canUndoLiquifyStroke
        self.canRedoLiquifyStroke = canRedoLiquifyStroke
        self.onUndoLiquifyStroke = onUndoLiquifyStroke
        self.onRedoLiquifyStroke = onRedoLiquifyStroke
        self.onClearLiquifyStrokes = onClearLiquifyStrokes
        self.onResetLiquifyAll = onResetLiquifyAll
        self.onFocusLiquifyFace = onFocusLiquifyFace
        self.onFocusLiquifyBody = onFocusLiquifyBody
        self.onResetCanvasZoom = onResetCanvasZoom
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
        self.cameraEXIF = cameraEXIF
        self.isNativeRAW = isNativeRAW
        self.onSmartEnhance = onSmartEnhance
        self.photoNoiseAnalysis = photoNoiseAnalysis
        self.isAnalyzingPhotoNoise = isAnalyzingPhotoNoise
        self.onAnalyzePhotoNoise = onAnalyzePhotoNoise
        self.onPanDetailLoupe = onPanDetailLoupe
        self.onRecenterDetailLoupe = onRecenterDetailLoupe
        self.onEditingChanged = onEditingChanged
    }

    public var body: some View {
        VStack(spacing: 0) {
            PanelSection(title: "Histogram", isExpanded: $expandHistogram) {
                HistogramView(
                    histogram: histogram,
                    showShadowClipping: $showShadowClipping,
                    showHighlightClipping: $showHighlightClipping
                )
            }

            cameraEXIFBar

            toolStrip

            ScrollView(.vertical) {
                LazyVStack(spacing: 0) {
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
                    } else if isLiquifyMode {
                        LiquifySection(
                            liquify: $settings.liquify,
                            activeTab: $liquifyTab,
                            activeTool: $liquifyActiveTool,
                            brushRadius: $liquifyBrushRadius,
                            brushStrength: $liquifyBrushStrength,
                            selectedFaceID: $selectedLiquifyFaceID,
                            selectedBodyID: $selectedLiquifyBodyID,
                            detectedFaces: liquifyDetectedFaces,
                            detectedBodies: liquifyDetectedBodies,
                            isDetectingAnchors: isDetectingLiquifyAnchors,
                            canUndoStroke: canUndoLiquifyStroke,
                            canRedoStroke: canRedoLiquifyStroke,
                            onUndoStroke: { onUndoLiquifyStroke?() },
                            onRedoStroke: { onRedoLiquifyStroke?() },
                            onClearStrokes: { onClearLiquifyStrokes?() },
                            onResetAll: { onResetLiquifyAll?() },
                            onFocusSelectedFace: { onFocusLiquifyFace?() },
                            onFocusSelectedBody: { onFocusLiquifyBody?() },
                            onResetCanvasZoom: { onResetCanvasZoom?() },
                            onEditingChanged: onEditingChanged
                        )
                    } else {
                        if isCropToolActive {
                            CropDrawerSection(
                                crop: $settings.crop,
                                isCropToolActive: $isCropToolActive,
                                onEditingChanged: onEditingChanged
                            )
                        }

                        BasicSection(
                            settings: $settings,
                            asShotTemperature: asShotTemperature,
                            asShotTint: asShotTint,
                            isWhiteBalanceEyedropperActive: $isWhiteBalanceEyedropperActive,
                            isExpanded: $expandBasic,
                            onSmartEnhance: onSmartEnhance,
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
                            photoNoiseAnalysis: photoNoiseAnalysis,
                            isAnalyzingPhotoNoise: isAnalyzingPhotoNoise,
                            onAnalyzePhotoNoise: onAnalyzePhotoNoise,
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

    @ViewBuilder
    private var cameraEXIFBar: some View {
        if let exif = cameraEXIF {
            let exposureParts = Self.formattedExposureParts(from: exif)
            let lensName = exif.lensModel?.trimmingCharacters(in: .whitespacesAndNewlines)
            let hasLens = (lensName?.isEmpty == false)
            if !exposureParts.isEmpty || hasLens {
                VStack(alignment: .leading, spacing: 3) {
                    if !exposureParts.isEmpty {
                        Text(exposureParts.joined(separator: "  ·  "))
                            .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                            .foregroundStyle(DevelopTheme.labelPrimary.opacity(0.92))
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if let lensName, !lensName.isEmpty {
                        Text(lensName)
                            .font(.system(size: 10, weight: .regular))
                            .foregroundStyle(DevelopTheme.labelSecondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .help(lensName)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(DevelopTheme.panelBackground)
                .overlay(alignment: .bottom) {
                    Rectangle()
                        .fill(DevelopTheme.divider)
                        .frame(height: 1)
                }
            }
        }
    }

    private static func formattedExposureParts(from exif: DevelopCameraEXIF) -> [String] {
        var parts: [String] = []
        if let iso = exif.iso {
            parts.append("ISO \(iso)")
        }
        if let fl = exif.focalLength, fl > 0 {
            let rounded = fl.rounded()
            if abs(fl - rounded) < 0.05 {
                parts.append("\(Int(rounded))mm")
            } else {
                parts.append(String(format: "%.1fmm", fl))
            }
        }
        if let f = exif.fNumber, f > 0 {
            let rounded = f.rounded()
            if abs(f - rounded) < 0.05 {
                parts.append(String(format: "f/%.0f", rounded))
            } else {
                parts.append(String(format: "f/%.1f", f))
            }
        }
        if let rawShutter = exif.shutterSpeedDescription?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawShutter.isEmpty {
            let normalized = rawShutter.replacingOccurrences(of: " s", with: "s")
            parts.append(normalized.hasSuffix("s") ? normalized : "\(normalized)s")
        }
        return parts
    }

    private var toolStrip: some View {
        HStack(spacing: 10) {
            Spacer()

            toolStripButton(
                systemImage: "slider.horizontal.3",
                active: !isMaskingMode && !isCropToolActive && !isLiquifyMode,
                hasIndicator: false,
                badgeText: nil,
                help: "编辑面板 (Edit)"
            ) {
                withAnimation(.easeInOut(duration: 0.14)) {
                    isCropToolActive = false
                    isMaskingMode = false
                    isLiquifyMode = false
                }
            }

            toolStripButton(
                systemImage: "crop",
                active: isCropToolActive,
                hasIndicator: settings.crop != .none,
                badgeText: nil,
                help: "裁剪并修齐 (R)"
            ) {
                withAnimation(.easeInOut(duration: 0.14)) {
                    if isCropToolActive {
                        isCropToolActive = false
                    } else {
                        isMaskingMode = false
                        isLiquifyMode = false
                        isCropToolActive = true
                    }
                }
            }

            toolStripButton(
                systemImage: "circle.dotted.circle",
                active: isMaskingMode,
                hasIndicator: false,
                badgeText: settings.masks.isEmpty ? nil : "\(settings.masks.count)",
                help: "AI 蒙版与画笔 (Shift+W)"
            ) {
                withAnimation(.easeInOut(duration: 0.14)) {
                    if isMaskingMode {
                        isMaskingMode = false
                    } else {
                        isCropToolActive = false
                        isLiquifyMode = false
                        isMaskingMode = true
                    }
                }
            }

            toolStripButton(
                systemImage: "wand.and.rays",
                active: isLiquifyMode,
                hasIndicator: !settings.liquify.isDefault,
                badgeText: nil,
                help: "非破坏性 GPU 液化（手动推拉 / AI 美颜 / AI 美体）"
            ) {
                withAnimation(.easeInOut(duration: 0.14)) {
                    if isLiquifyMode {
                        isLiquifyMode = false
                    } else {
                        isCropToolActive = false
                        isMaskingMode = false
                        isLiquifyMode = true
                    }
                }
            }

            Spacer()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(DevelopTheme.sectionHeaderBackground)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(DevelopTheme.divider)
                .frame(height: 1)
        }
    }

    private func toolStripButton(
        systemImage: String,
        active: Bool,
        hasIndicator: Bool,
        badgeText: String?,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            ZStack(alignment: .topTrailing) {
                Image(systemName: systemImage)
                    .font(.system(size: 13.5, weight: active ? .semibold : .regular))
                    .foregroundStyle(active ? DevelopTheme.accent : DevelopTheme.labelSecondary)
                    .frame(width: 34, height: 24)
                    .background(active ? DevelopTheme.wellBackground : Color.clear)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    .overlay(
                        RoundedRectangle(cornerRadius: 4)
                            .stroke(active ? DevelopTheme.accent.opacity(0.85) : Color.clear, lineWidth: 0.9)
                    )

                if let badgeText {
                    Text(badgeText)
                        .font(.system(size: 8.5, weight: .bold).monospacedDigit())
                        .foregroundStyle(DevelopTheme.accentForeground)
                        .padding(.horizontal, 3.5)
                        .padding(.vertical, 0.5)
                        .background(DevelopTheme.accent)
                        .clipShape(Capsule())
                        .offset(x: 3, y: -3)
                } else if hasIndicator {
                    Circle()
                        .fill(DevelopTheme.accent)
                        .frame(width: 5, height: 5)
                        .offset(x: -3, y: 3)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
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
