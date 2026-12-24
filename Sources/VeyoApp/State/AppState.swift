import AppKit
import Combine
import CoreImage
import EditEngine
import Foundation
import RawCore
import UniformTypeIdentifiers
import VideoEngine

struct HandoffVolumeScanResult: Sendable, Equatable {
    let scannedVolumeNames: [String]
    let matchedVolumeNames: [String]
    let matchedFileURLs: [URL]
    let matchedCount: Int
    let totalCount: Int
    let missingFilenames: [String]
}

@MainActor
final class ZoomController: ObservableObject {
    struct Viewport: Equatable {
        var zoomScale: CGFloat
        var panOffset: CGSize
        var isInteracting: Bool = false
    }

    @Published var zoomScale: CGFloat = 1.0 {
        didSet { emitViewportIfNeeded() }
    }
    @Published var isPinchingZoom: Bool = false
    @Published var isZoomedTo100: Bool = false
    @Published var panOffset: CGSize = .zero {
        didSet { emitViewportIfNeeded() }
    }
    /// Non-published viewport interaction flag so toggling it never triggers SwiftUI body diffing.
    var isInteracting: Bool = false {
        didSet { emitViewportIfNeeded() }
    }
    var dragStartPan: CGSize = .zero

    let viewportSubject = PassthroughSubject<Viewport, Never>()
    private var batchDepth: Int = 0
    private var lastEmittedViewport = Viewport(zoomScale: 1.0, panOffset: .zero, isInteracting: false)
    private var scrollIdleResetTask: Task<Void, Never>?

    func updateViewport(_ mutate: (ZoomController) -> Void) {
        batchDepth += 1
        mutate(self)
        batchDepth -= 1
        emitViewportIfNeeded()
    }

    func markTransientScrollInteraction() {
        if !isInteracting {
            isInteracting = true
        }
        scrollIdleResetTask?.cancel()
        scrollIdleResetTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(120))
            } catch {
                return
            }
            guard let self, !Task.isCancelled else { return }
            if self.isInteracting && !self.isPinchingZoom {
                self.isInteracting = false
            }
        }
    }

    private func emitViewportIfNeeded() {
        guard batchDepth == 0 else { return }
        let current = Viewport(zoomScale: zoomScale, panOffset: panOffset, isInteracting: isInteracting)
        guard current != lastEmittedViewport else { return }
        lastEmittedViewport = current
        viewportSubject.send(current)
    }
}

@MainActor
final class CanvasFrameBus {
    struct State {
        var ciImage: CIImage?
        var rubylithMask: MaskLayer?
        var cropSettings: CropSettings = .none
        var maskBaseDirectory: URL?
        var showHighlightClipping: Bool = false
        var showShadowClipping: Bool = false
        var isCropToolActive: Bool = false
        var isFullscreenPreview: Bool = false
        var isInteractiveDrag: Bool = false
        var revision: UInt64 = 0
        var contentRevision: UInt64 = 0
    }

    private(set) var state = State()
    let subject = PassthroughSubject<State, Never>()

    func update(contentChanged: Bool = false, _ mutate: (inout State) -> Void) {
        mutate(&state)
        state.revision &+= 1
        if contentChanged {
            state.contentRevision &+= 1
        }
        subject.send(state)
    }
}

@MainActor
final class AppState: ObservableObject {
    @Published var mediaMode: MediaMode = .photo
    let videoWorkspace = VideoWorkspaceState()

    @Published var photos: [PhotoItem] = []
    @Published var activePhotoID: UUID? {
        didSet {
            if !isRestoringCatalog && oldValue != activePhotoID {
                scheduleCatalogSave()
            }
        }
    }
    @Published var selectedPhotoIDs: Set<UUID> = []

    @Published var activeModule: AppModule = .library
    @Published var thumbnailSize: Double = 180 {
        didSet {
            if !isRestoringCatalog && abs(oldValue - thumbnailSize) > 0.5 {
                scheduleCatalogSave()
            }
        }
    }
    @Published var photoSortOption: PhotoSortOption = .date {
        didSet {
            if oldValue != photoSortOption {
                UserDefaults.standard.set(photoSortOption.rawValue, forKey: LibraryFilterPreferencesStore.Keys.photo.sortOption)
            }
        }
    }
    @Published var photoSortDirection: SortDirection = .descending {
        didSet {
            if oldValue != photoSortDirection {
                UserDefaults.standard.set(photoSortDirection.rawValue, forKey: LibraryFilterPreferencesStore.Keys.photo.sortDirection)
            }
        }
    }
    @Published var ratingComparisonMode: RatingComparisonMode = .atLeast {
        didSet {
            if oldValue != ratingComparisonMode {
                UserDefaults.standard.set(ratingComparisonMode.rawValue, forKey: LibraryFilterPreferencesStore.Keys.photo.ratingComparisonMode)
            }
        }
    }
    @Published var availabilityFilter: MediaAvailabilityFilter = .all {
        didSet {
            if oldValue != availabilityFilter {
                UserDefaults.standard.set(availabilityFilter.rawValue, forKey: LibraryFilterPreferencesStore.Keys.photo.availabilityFilter)
            }
        }
    }
    @Published var minimumRating: Int = 0 {
        didSet {
            let clamped = max(0, min(5, minimumRating))
            if minimumRating != clamped {
                minimumRating = clamped
                return
            }
            if oldValue != minimumRating {
                UserDefaults.standard.set(minimumRating, forKey: LibraryFilterPreferencesStore.Keys.photo.minimumRating)
            }
            if !isRestoringCatalog && oldValue != minimumRating {
                scheduleCatalogSave()
            }
        }
    }

    @Published var isCropToolActive: Bool = false {
        didSet {
            if oldValue != isCropToolActive {
                if isCropToolActive {
                    if isMaskingMode { isMaskingMode = false }
                    if isLiquifyMode { isLiquifyMode = false }
                    isToneCurveTATActive = false
                    tatHoverNormalizedLuminance = nil
                    isDetailLoupePickerActive = false
                    isWhiteBalanceEyedropperActive = false
                    whiteBalanceHoverSample = nil
                    isPointColorEyedropperActive = false
                    pointColorHoverSample = nil
                    resetZoom()
                }
                refreshDisplayOverlay()
                scheduleRender(immediatePreview: true)
            }
        }
    }
    let zoomState = ZoomController()
    var zoomScale: CGFloat {
        get { zoomState.zoomScale }
        set { zoomState.zoomScale = newValue }
    }
    var isPinchingZoom: Bool {
        get { zoomState.isPinchingZoom }
        set { zoomState.isPinchingZoom = newValue }
    }
    var isZoomedTo100: Bool {
        get { zoomState.isZoomedTo100 }
        set {
            let oldValue = zoomState.isZoomedTo100
            zoomState.isZoomedTo100 = newValue
            if oldValue != newValue {
                if newValue && activeModule == .develop && !isCropToolActive {
                    if zoomState.zoomScale <= 1.01 {
                        zoomState.zoomScale = computed100PercentZoomScale()
                    }
                    scheduleFullQualityRefine(immediate: true)
                } else if !newValue {
                    fullRenderTask?.cancel()
                    fullRenderTask = nil
                    panRefineTask?.cancel()
                    panRefineTask = nil
                    if !zoomState.isPinchingZoom && zoomState.zoomScale > 1.01 {
                        zoomState.updateViewport { zoom in
                            zoom.zoomScale = 1.0
                            zoom.panOffset = .zero
                            zoom.dragStartPan = .zero
                        }
                    }
                }
            }
        }
    }
    @Published var showBeforeAfter: Bool = false {
        didSet {
            if oldValue != showBeforeAfter {
                scheduleRender(immediatePreview: true)
            }
        }
    }
    @Published var showShadowClipping: Bool = false {
        didSet {
            if oldValue != showShadowClipping {
                refreshDisplayOverlay()
            }
        }
    }
    @Published var showHighlightClipping: Bool = false {
        didSet {
            if oldValue != showHighlightClipping {
                refreshDisplayOverlay()
            }
        }
    }
    @Published var areSidebarsHidden: Bool = false
    @Published var isDevelopLeftSidebarCollapsed: Bool = false
    @Published var isFullscreenPreview: Bool = false {
        didSet {
            if oldValue != isFullscreenPreview {
                refreshDisplayOverlay()
            }
        }
    }
    @Published var autoAdvanceEnabled: Bool = false
    @Published var isMaskingMode: Bool = false {
        didSet {
            if oldValue != isMaskingMode {
                if isMaskingMode {
                    if isCropToolActive { isCropToolActive = false }
                    if isLiquifyMode { isLiquifyMode = false }
                    isToneCurveTATActive = false
                    tatHoverNormalizedLuminance = nil
                    isDetailLoupePickerActive = false
                    isWhiteBalanceEyedropperActive = false
                    whiteBalanceHoverSample = nil
                    isPointColorEyedropperActive = false
                    pointColorHoverSample = nil
                    if selectedMaskID == nil {
                        selectedMaskID = activePhoto?.settings.masks.first?.id
                    }
                } else {
                    maskBrushSettings.isActive = false
                    isMaskBoxSelectActive = false
                    activeBrushStroke = nil
                    scheduleDetailLoupeRender(immediate: true)
                }
                refreshDisplayOverlay()
            }
        }
    }
    @Published var isDetailSectionExpanded: Bool = false {
        didSet {
            if oldValue != isDetailSectionExpanded {
                if isDetailSectionExpanded {
                    scheduleDetailLoupeRender(immediate: true)
                } else {
                    isDetailLoupePickerActive = false
                }
            }
        }
    }
    @Published var isDetailLoupeExpanded: Bool = true {
        didSet {
            if oldValue != isDetailLoupeExpanded && isDetailLoupeExpanded {
                scheduleDetailLoupeRender(immediate: true)
            }
        }
    }
    @Published var detailLoupeFocusNormalized: CGPoint = CGPoint(x: 0.5, y: 0.5)
    @Published var detailLoupeImage: CGImage? = nil
    @Published var isDetailLoupePickerActive: Bool = false {
        didSet {
            if oldValue != isDetailLoupePickerActive && isDetailLoupePickerActive {
                isCropToolActive = false
                isToneCurveTATActive = false
                isMaskingMode = false
                isLiquifyMode = false
                isWhiteBalanceEyedropperActive = false
                isPointColorEyedropperActive = false
                showBeforeAfter = false
            }
        }
    }
    @Published var showSharpeningMaskPreview: Bool = false {
        didSet {
            if oldValue != showSharpeningMaskPreview {
                scheduleRender(immediatePreview: true)
                scheduleDetailLoupeRender(immediate: true)
            }
        }
    }
    var isDetailLoupeVisible: Bool {
        activeModule == .develop && !isMaskingMode && !isLiquifyMode && isDetailSectionExpanded && isDetailLoupeExpanded
    }
    @Published var activeToneCurveMode: ToneCurveMode = .rgb {
        didSet {
            if oldValue != activeToneCurveMode {
                selectedToneCurvePointIndex = nil
            }
        }
    }
    @Published var isToneCurveTATActive: Bool = false {
        didSet {
            if oldValue != isToneCurveTATActive {
                if isToneCurveTATActive {
                    isCropToolActive = false
                    isMaskingMode = false
                    isLiquifyMode = false
                    isDetailLoupePickerActive = false
                    isWhiteBalanceEyedropperActive = false
                    isPointColorEyedropperActive = false
                    showBeforeAfter = false
                } else {
                    tatHoverNormalizedLuminance = nil
                }
            }
        }
    }
    @Published var tatHoverNormalizedLuminance: Double? = nil
    @Published var selectedToneCurvePointIndex: Int? = nil
    @Published var isToneCurveEditorFocused: Bool = false
    @Published var activeColorMixerTab: ColorMixerTab = .mixer {
        didSet {
            if oldValue != activeColorMixerTab && activeColorMixerTab != .pointColor {
                isPointColorEyedropperActive = false
                pointColorHoverSample = nil
                isPointColorEditorFocused = false
                visualizePointColorRange = false
                isOptionPreviewingPointColorRange = false
            }
        }
    }
    @Published var selectedPointColorSwatchID: UUID? = nil {
        didSet {
            if oldValue != selectedPointColorSwatchID && activePointColorVisualizationSwatch != nil {
                scheduleRender(immediatePreview: true)
            }
        }
    }
    @Published var isWhiteBalanceEyedropperActive: Bool = false {
        didSet {
            if oldValue != isWhiteBalanceEyedropperActive {
                if isWhiteBalanceEyedropperActive {
                    isCropToolActive = false
                    isMaskingMode = false
                    isLiquifyMode = false
                    isToneCurveTATActive = false
                    isDetailLoupePickerActive = false
                    isPointColorEyedropperActive = false
                    showBeforeAfter = false
                    visualizePointColorRange = false
                    isOptionPreviewingPointColorRange = false
                } else {
                    whiteBalanceHoverSample = nil
                }
            }
        }
    }
    @Published var whiteBalanceHoverSample: (r: Double, g: Double, b: Double)? = nil
    @Published var isPointColorEyedropperActive: Bool = false {
        didSet {
            if oldValue != isPointColorEyedropperActive {
                if isPointColorEyedropperActive {
                    isCropToolActive = false
                    isMaskingMode = false
                    isLiquifyMode = false
                    isToneCurveTATActive = false
                    isDetailLoupePickerActive = false
                    isWhiteBalanceEyedropperActive = false
                    showBeforeAfter = false
                    visualizePointColorRange = false
                    isOptionPreviewingPointColorRange = false
                } else {
                    pointColorHoverSample = nil
                }
            }
        }
    }
    @Published var pointColorHoverSample: (r: Double, g: Double, b: Double)? = nil
    @Published var isPointColorEditorFocused: Bool = false
    @Published var visualizePointColorRange: Bool = false {
        didSet {
            if oldValue != visualizePointColorRange {
                if visualizePointColorRange {
                    isPointColorEyedropperActive = false
                }
                scheduleRender(immediatePreview: true)
            }
        }
    }
    @Published var isOptionPreviewingPointColorRange: Bool = false {
        didSet {
            if oldValue != isOptionPreviewingPointColorRange {
                scheduleRender(immediatePreview: true)
            }
        }
    }
    @Published var isSyncSheetPresented: Bool = false
    @Published var isDevRestartErrorSheetPresented: Bool = false
    @Published var isHandoffImportSheetPresented: Bool = false
    @Published var pendingHandoffReport: HandoffPreviewReport?
    @Published var pendingHandoffPack: VeyoHandoffPack?
    @Published var pendingHandoffSourcePeerID: String?
    @Published var pendingHandoffSourcePeerName: String?
    @Published var pendingHandoffSourcePlatform: LANSyncPlatform?
    @Published var isScanningHandoffVolumes: Bool = false
    @Published var handoffVolumeScanResult: HandoffVolumeScanResult?
    @Published var isCloningHandoffProject: Bool = false
    @Published var handoffCloneProgressText: String?
    @Published var isLANSyncSheetPresented: Bool = false
    let lanSync = LANSyncManager()
    @Published var isCloudEffectsSheetPresented: Bool = false
    @Published var isAssetHubSheetPresented: Bool = false
    @Published var assetHubInitialTab: AssetHubTab = .music
    let cloudEffects = CloudEffectsCacheManager()

    func openAssetHub(tab: AssetHubTab = .music) {
        assetHubInitialTab = tab
        isAssetHubSheetPresented = true
    }
    private var lanSyncChangeCancellable: AnyCancellable?
    private var lastOpenedHandoffSignature: (path: String, timestamp: CFAbsoluteTime)?
    private var handoffVolumeScanTask: Task<Void, Never>?
    @Published var lastSyncOptions: EditSettingsSyncOptions = EditSettingsSyncOptions()
    @Published var selectedMaskID: UUID? {
        didSet {
            if oldValue != selectedMaskID {
                refreshDisplayOverlay()
            }
        }
    }
    @Published var hoveredMaskID: UUID? {
        didSet {
            if oldValue != hoveredMaskID {
                refreshDisplayOverlay()
            }
        }
    }
    @Published var showMaskOverlay: Bool = false {
        didSet {
            if oldValue != showMaskOverlay {
                refreshDisplayOverlay()
            }
        }
    }
    @Published var isGeneratingMask: Bool = false
    @Published var maskBrushSettings: MaskBrushSettings = MaskBrushSettings() {
        didSet {
            if maskBrushSettings.isActive && isMaskBoxSelectActive {
                isMaskBoxSelectActive = false
            }
        }
    }
    @Published var isMaskBoxSelectActive: Bool = false {
        didSet {
            if isMaskBoxSelectActive && maskBrushSettings.isActive {
                maskBrushSettings.isActive = false
                activeBrushStroke = nil
            }
        }
    }
    @Published var lensProfiles: [LensProfile] = []
    @Published var activePresetID: String? = nil
    @Published var presetIntensity: Double = 1.0
    private var presetBaselineSettings: EditSettings? = nil

    // Smart Style Enhance V2 (Analyze -> Recommend Top-4 -> Adaptive Apply)
    @Published var isSmartEnhancePresented: Bool = false
    @Published var isAnalyzingSmartEnhance: Bool = false
    @Published var smartEnhanceSession: SmartEnhanceSessionResult? = nil
    @Published var smartEnhanceSelectedStyleID: String? = nil
    @Published var smartEnhanceIntensity: Double = 0.90
    @Published var smartEnhanceThumbnails: [String: CGImage] = [:]
    @Published var smartEnhanceSceneOverride: AutoEnhanceSceneOverride = .auto
    private var smartEnhanceRawAnalysis: PhotoAnalysisProfile? = nil
    private var smartEnhanceBaselineSettings: EditSettings? = nil
    private var smartEnhanceTargetPhotoID: UUID? = nil
    private var smartEnhanceTask: Task<Void, Never>? = nil
    private var smartEnhanceThumbTask: Task<Void, Never>? = nil

    // MARK: - On-Device Scene Tag & Optical Cue Cache (Two-Stage: Preliminary Pre-tag + Debounced Refine)
    @Published var sceneAnalysisCache: [UUID: PhotoSceneAnalysisResult] = [:]
    private var refinedScenePhotoIDs: Set<UUID> = []
    private var sceneAnalysisTask: Task<Void, Never>? = nil
    private var sceneAnalysisInFlightPhotoID: UUID? = nil
    private var scenePretagQueue: [(UUID, CGImage)] = []
    private var scenePretagQueuedIDs: Set<UUID> = []
    private var scenePretagTask: Task<Void, Never>? = nil

    // MARK: - Smart Photo Filter (On-Device Focus Culling & Face Registration)
    @Published var isSmartFilterSheetPresented: Bool = false
    @Published var smartFilterOptions: PhotoFilterOptions = PhotoFilterOptions()
    @Published var smartFilterResults: [UUID: PhotoFocusAnalysisResult] = [:]
    @Published var isRunningSmartFilter: Bool = false
    @Published var smartFilterProgressCompleted: Int = 0
    @Published var smartFilterProgressTotal: Int = 0
    @Published var registeredPersons: [RegisteredPersonProfile] = []
    private var smartFilterTask: Task<Void, Never>? = nil
    private var hasLoadedRegisteredPersons: Bool = false

    // MARK: - Inline GPU Metal Non-Destructive Liquify
    @Published var isLiquifyMode: Bool = false {
        didSet {
            if oldValue != isLiquifyMode {
                if isLiquifyMode {
                    if isCropToolActive { isCropToolActive = false }
                    if isMaskingMode { isMaskingMode = false }
                    isToneCurveTATActive = false
                    tatHoverNormalizedLuminance = nil
                    isDetailLoupePickerActive = false
                    isWhiteBalanceEyedropperActive = false
                    whiteBalanceHoverSample = nil
                    isPointColorEyedropperActive = false
                    pointColorHoverSample = nil
                    showBeforeAfter = false
                    if areSidebarsHidden { areSidebarsHidden = false }
                    detectLiquifyAnchorsIfNeeded()
                } else {
                    liquifyActiveStrokeBaseline = nil
                    liquifyActiveStrokeIndex = nil
                    isLiquifyFocusZoomActive = false
                    scheduleDetailLoupeRender(immediate: true)
                }
                refreshDisplayOverlay()
            }
        }
    }
    @Published var liquifyTab: LiquifyPanelTab = .manual {
        didSet {
            guard liquifyTab != oldValue else { return }
            handleLiquifyTabChanged(from: oldValue, to: liquifyTab)
        }
    }
    @Published var liquifyActiveTool: PhotoLiquifyToolKind = .push
    @Published var liquifyBrushRadius: Double = 0.10
    @Published var liquifyBrushStrength: Double = 0.55
    @Published var liquifyDetectedFaces: [PhotoLiquifyDetectedFace] = []
    @Published var liquifyDetectedBodies: [PhotoLiquifyDetectedBody] = []
    @Published var selectedLiquifyFaceID: UUID? = nil {
        didSet {
            guard selectedLiquifyFaceID != oldValue,
                  selectedLiquifyFaceID != nil,
                  !isUpdatingLiquifyFocusZoom,
                  isLiquifyFocusZoomActive,
                  isLiquifyMode,
                  activeModule == .develop,
                  !isCropToolActive,
                  zoomState.zoomScale > 1.05 else {
                return
            }
            focusZoomOnSelectedLiquifyFace()
        }
    }
    @Published var selectedLiquifyBodyID: UUID? = nil {
        didSet {
            guard selectedLiquifyBodyID != oldValue,
                  selectedLiquifyBodyID != nil,
                  !isUpdatingLiquifyFocusZoom,
                  isLiquifyFocusZoomActive,
                  isLiquifyMode,
                  activeModule == .develop,
                  !isCropToolActive,
                  zoomState.zoomScale > 1.05 else {
                return
            }
            focusZoomOnSelectedLiquifyBody()
        }
    }
    @Published var isDetectingLiquifyAnchors: Bool = false
    @Published var liquifyStrokeRedoStack: [PhotoLiquifyStroke] = []
    private var liquifyDetectedPhotoID: UUID? = nil
    private var liquifyAnchorTask: Task<Void, Never>? = nil
    private var liquifyActiveStrokeBaseline: EditSettings? = nil
    private var liquifyActiveStrokeIndex: Int? = nil
    private var isLiquifyFocusZoomActive: Bool = false
    private var isUpdatingLiquifyFocusZoom: Bool = false

    // MARK: - Video Music Library & Google Drive Public Catalog
    @Published var isMusicLibrarySheetPresented: Bool = false
    let musicLibrary = MusicLibraryManager()

    @Published var copiedSettings: EditSettings?
    @Published var isExportSheetPresented: Bool = false {
        didSet {
            if isExportSheetPresented {
                isWhiteBalanceEyedropperActive = false
                whiteBalanceHoverSample = nil
                isPointColorEyedropperActive = false
                pointColorHoverSample = nil
                visualizePointColorRange = false
                isOptionPreviewingPointColorRange = false
                showSharpeningMaskPreview = false
            }
        }
    }
    @Published var workspaceDirectory: URL?
    @Published var isWorkspaceSetupPresented: Bool = false
    @Published var isShowingProjectsHome: Bool = false
    @Published var recentProjects: [RecentProjectRecord] = []
    @Published var projectCoverThumbnails: [String: CGImage] = [:]
    @Published var lastMobileHandoff: MobileHandoffRecord?
    @Published var linkedMobileProjectID: UUID?
    @Published var albumSyncID: UUID?
    @Published var lastBidirectionalSyncAt: Date?
    private var isApplyingRemoteSync: Bool = false
    private var recentProjectsRefreshTask: Task<Void, Never>?
    @Published var pendingDeletePhotos: [PhotoItem] = []
    @Published var pendingDeleteVideos: [VideoItem] = []
    @Published var pendingDeleteTitle: String = ""
    @Published var isDeleteConfirmationPresented: Bool = false
    @Published var isImporting: Bool = false
    @Published var isRelinkingMissingMedia: Bool = false
    @Published var statusMessage: String?

    private var workspaceSecurityScopedURL: URL?
    private var pendingImportURLs: [URL]?
    private var pendingOpenImportPanel: Bool = false

    // Zero-copy GPU Develop canvas bus (bypasses SwiftUI AppState invalidation on slider ticks)
    let canvasFrameBus = CanvasFrameBus()

    @Published var hasRenderedCanvas: Bool = false
    @Published var renderedImageSize: CGSize = .zero
    @Published var navigatorPreviewImage: CGImage?
    @Published var isRendering: Bool = false
    @Published var histogram: Histogram?

    private var currentCanvasCIImage: CIImage?

    var activeRubylithMask: MaskLayer? {
        guard activeModule == .develop,
              !isCropToolActive,
              !showBeforeAfter,
              !isDraggingSlider,
              let photo = activePhoto else {
            return nil
        }
        if let hid = hoveredMaskID,
           let hovered = photo.settings.masks.first(where: { $0.id == hid }) {
            return hovered
        }
        if showMaskOverlay {
            if let sid = selectedMaskID,
               let selected = photo.settings.masks.first(where: { $0.id == sid }) {
                return selected
            }
            return photo.settings.masks.first(where: \.isEnabled) ?? photo.settings.masks.first
        }
        return nil
    }

    // Canvas geometry updated from DevelopView
    var backingScaleFactor: CGFloat = NSScreen.main?.backingScaleFactor ?? 2.0
    var canvasPointSize: CGSize = CGSize(width: 1200, height: 800)
    private var hasMeasuredCanvasPixelSize: Bool = false
    var canvasPixelSize: CGSize = CGSize(width: 1200, height: 800) {
        didSet {
            let wasMeasured = hasMeasuredCanvasPixelSize
            hasMeasuredCanvasPixelSize = true
            guard activeModule == .develop, let photo = activePhoto else { return }
            let oldBucket = fittedLongEdge(for: photo, settings: photo.settings, pixelSize: oldValue, measured: wasMeasured)
            let newBucket = fittedLongEdge(for: photo, settings: photo.settings, pixelSize: canvasPixelSize, measured: true)
            if oldBucket != newBucket {
                scheduleRender(immediatePreview: false)
            }
        }
    }

    private struct PendingRenderRequest {
        let photo: PhotoItem
        let settings: EditSettings
        let uncropped: Bool
        let maxPixelSize: Int
        let showSharpeningMask: Bool
        let visualizePointColorSwatch: PointColorSwatch?
        let isInteractiveDrag: Bool
        let generation: UInt64
    }

    var activePointColorVisualizationSwatch: PointColorSwatch? {
        guard activeModule == .develop,
              !showBeforeAfter,
              !isCropToolActive,
              !isMaskingMode,
              !isLiquifyMode,
              (visualizePointColorRange || isOptionPreviewingPointColorRange),
              let photo = activePhoto,
              !photo.settings.pointColorSwatches.isEmpty else {
            return nil
        }
        if let sid = selectedPointColorSwatchID,
           let matched = photo.settings.pointColorSwatches.first(where: { $0.id == sid }) {
            return matched
        }
        return photo.settings.pointColorSwatches.first
    }

    private struct FullQualityKey: Equatable {
        let photoID: UUID
        let settings: EditSettings
        let showBeforeAfter: Bool
    }

    private let halfDecodeLRU = LRUCache<UUID, PhotoItem>(capacity: 6)
    private let fullDecodeLRU = LRUCache<UUID, PhotoItem>(capacity: 2)
    private var inFlightSourceLoads: [UUID: Task<EditPipeline?, Never>] = [:]

    private var dragBaselineSettings: EditSettings?
    private var isDraggingSlider: Bool = false
    private var tatDragBaselineCurve: ToneCurve?
    private var tatDragMode: ToneCurveMode = .rgb
    private var tatDragSampleX: Double = 0.5
    private var tatDragPointIndex: Int?
    private var tatDragAccumulatedDeltaY: CGFloat = 0
    private var tatDragFineAccumulatedY: CGFloat = 0
    private var tatDragLastDeltaY: CGFloat = 0
    private var pendingRenderRequest: PendingRenderRequest?
    private var isPreviewRenderInFlight: Bool = false
    private var previewLoopTask: Task<Void, Never>?
    private var previewLoopID: UUID?
    private var fullRenderTask: Task<Void, Never>?
    private var panRefineTask: Task<Void, Never>?
    private var prefetchTask: Task<Void, Never>?
    private var histogramTask: Task<Void, Never>?
    private var navigatorPreviewTask: Task<Void, Never>?
    private var detailLoupeTask: Task<Void, Never>?
    private var maskGenerationTask: Task<Void, Never>?
    private struct MaskBrushStrokeSession {
        let photoID: UUID
        let maskID: UUID
        let cacheKey: String
        let width: Int
        let height: Int
        var maskBytes: [UInt8]
        var guideRGBA: [UInt8]?
        var lastNormPoint: CGPoint
        var lastFlushTime: CFAbsoluteTime
    }
    private var activeBrushStroke: MaskBrushStrokeSession?
    private var fullQualityRenderedKey: FullQualityKey?
    private var renderGeneration: UInt64 = 0
    private var lastHistogramTime: CFAbsoluteTime = 0
    private var sidecarSaveTasks: [UUID: Task<Void, Never>] = [:]
    private var catalogSaveTask: Task<Void, Never>?
    private var isRestoringCatalog: Bool = false
    private var statusClearTask: Task<Void, Never>?
    private var loadingQueueTask: Task<Void, Never>?
    private var catalogLoadTask: Task<Void, Never>?
    private var revalidationTask: Task<Void, Never>?
    private var relinkTask: Task<Void, Never>?
    private let volumeMonitor = VolumeMonitor()
    let devRestartService = DevRestartService()
    private var devRestartChangeCancellable: AnyCancellable?
    private var pendingRestartSession: DevRestartSessionState?
    private var videoWorkspaceChangeCancellable: AnyCancellable?

    init() {
        let restartSession = DevRestartSessionStore.consume()
        self.pendingRestartSession = restartSession
        self.recentProjects = RecentProjectsStore.load(from: .standard)

        let prefs = LibraryFilterPreferencesStore.load(for: .photo, from: .standard)
        _photoSortOption = Published(initialValue: prefs.sortOption)
        _photoSortDirection = Published(initialValue: prefs.sortDirection)
        _ratingComparisonMode = Published(initialValue: prefs.ratingComparisonMode)
        _availabilityFilter = Published(initialValue: prefs.availabilityFilter)
        _minimumRating = Published(initialValue: prefs.minimumRating)

        configureDevRestartCallbacks()
        configureVideoWorkspaceCallbacks()
        lanSyncChangeCancellable = lanSync.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        lanSync.start(appState: self)
        startVolumeMonitoring()

        var resolvedDir: URL?
        var resolvedFromLegacyKey = false
        if let resolved = Self.resolveSavedWorkspaceLocation(from: .standard) {
            self.workspaceSecurityScopedURL = resolved.securityScopedURL
            resolvedDir = resolved.url
            resolvedFromLegacyKey = resolved.fromLegacyKey
        }

        if let restartWorkspacePath = restartSession?.workspaceDirectoryPath {
            var isRestartDir: ObjCBool = false
            let restartURL = URL(fileURLWithPath: restartWorkspacePath).standardizedFileURL
            if FileManager.default.fileExists(atPath: restartURL.path, isDirectory: &isRestartDir),
               isRestartDir.boolValue,
               resolvedDir?.standardizedFileURL.path != restartURL.path {
                if let scoped = self.workspaceSecurityScopedURL {
                    scoped.stopAccessingSecurityScopedResource()
                    self.workspaceSecurityScopedURL = nil
                }
                resolvedDir = restartURL
                resolvedFromLegacyKey = false
            }
        }

        if let url = resolvedDir {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                let standardized = url.standardizedFileURL
                self.workspaceDirectory = standardized
                SidecarStore.storageDirectory = standardized
                if resolvedFromLegacyKey {
                    Self.persistWorkspaceDefaults(for: standardized)
                }
                self.recentProjects = RecentProjectsStore.upsert(
                    directory: standardized,
                    bookmarkData: CatalogStore.createBookmark(for: standardized),
                    lastOpenedAt: nil,
                    in: .standard
                )
                if restartSession == nil {
                    self.isShowingProjectsHome = true
                    refreshRecentProjectsMetadata()
                }
                reloadLensProfiles(from: standardized)
                loadCatalog(from: standardized)
                return
            }
        }

        if let restartSession = self.pendingRestartSession {
            self.pendingRestartSession = nil
            self.mediaMode = restartSession.mediaMode
            self.activeModule = AppModule(rawValue: restartSession.activeModuleRawValue) ?? .library
            if let tab = restartSession.videoDevelopTab {
                self.videoWorkspace.developTab = tab
            }
        }

        Self.clearSavedWorkspaceDefaults(from: .standard)
        SidecarStore.storageDirectory = nil
        reloadLensProfiles(from: nil)
        if restartSession == nil {
            self.isShowingProjectsHome = true
            refreshRecentProjectsMetadata()
        }
    }

    private func configureDevRestartCallbacks() {
        devRestartChangeCancellable = devRestartService.objectWillChange
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
    }

    private func configureVideoWorkspaceCallbacks() {
        videoWorkspaceChangeCancellable = videoWorkspace.objectWillChange
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
        videoWorkspace.workspaceDirectoryProvider = { [weak self] in
            self?.workspaceDirectory
        }
        videoWorkspace.onCatalogDirty = { [weak self] in
            self?.scheduleCatalogSave()
        }
        videoWorkspace.onOpenDevelop = { [weak self] in
            self?.setModule(.develop)
        }
        videoWorkspace.onRequestImport = { [weak self] in
            self?.importViaPanel()
        }
        videoWorkspace.onRequestDeleteConfirmation = { [weak self] targets, title in
            self?.presentVideoDeleteConfirmation(for: targets, title: title)
        }
        videoWorkspace.onStatusToast = { [weak self] message in
            self?.showToast(message)
        }
        videoWorkspace.onRequestBatchRelink = { [weak self] in
            self?.presentBatchRelinkPanel(forMode: .video)
        }
        videoWorkspace.cloudEffects = cloudEffects
        videoWorkspace.onOpenCloudEffectsVault = { [weak self] in
            self?.isCloudEffectsSheetPresented = true
        }
    }

    private func startVolumeMonitoring() {
        volumeMonitor.start(
            onMount: { [weak self] in
                self?.handleVolumeMounted()
            },
            onUnmount: { [weak self] in
                self?.handleVolumeUnmounted()
            }
        )
    }

    private func handleVolumeMounted() {
        revalidateMissingItems()
        if isHandoffImportSheetPresented && pendingHandoffPack != nil {
            scanExternalVolumesForPendingHandoff()
        }
    }

    private func handleVolumeUnmounted() {
        revalidateOnlineItemsAfterUnmount()
    }

    private static func resolveSavedWorkspaceLocation(
        from defaults: UserDefaults
    ) -> (url: URL, securityScopedURL: URL?, fromLegacyKey: Bool)? {
        let bookmarkKeys = [
            (BrandIdentity.workspaceBookmarkDefaultsKey, false),
            (BrandIdentity.legacyWorkspaceBookmarkDefaultsKey, true),
        ]
        for (key, isLegacy) in bookmarkKeys {
            if let bookmark = defaults.data(forKey: key),
               let resolved = CatalogStore.resolveBookmark(bookmark) {
                var scopedURL: URL?
                if resolved.isSecurityScoped && resolved.url.startAccessingSecurityScopedResource() {
                    scopedURL = resolved.url
                }
                return (resolved.url, scopedURL, isLegacy)
            }
        }
        let pathKeys = [
            (BrandIdentity.workspacePathDefaultsKey, false),
            (BrandIdentity.legacyWorkspacePathDefaultsKey, true),
        ]
        for (key, isLegacy) in pathKeys {
            if let savedPath = defaults.string(forKey: key) {
                return (URL(fileURLWithPath: savedPath, isDirectory: true), nil, isLegacy)
            }
        }
        return nil
    }

    private static func persistWorkspaceDefaults(for url: URL, in defaults: UserDefaults = .standard) {
        defaults.set(url.path, forKey: BrandIdentity.workspacePathDefaultsKey)
        if let bookmark = CatalogStore.createBookmark(for: url) {
            defaults.set(bookmark, forKey: BrandIdentity.workspaceBookmarkDefaultsKey)
        }
    }

    private static func clearSavedWorkspaceDefaults(from defaults: UserDefaults) {
        defaults.removeObject(forKey: BrandIdentity.workspacePathDefaultsKey)
        defaults.removeObject(forKey: BrandIdentity.workspaceBookmarkDefaultsKey)
        defaults.removeObject(forKey: BrandIdentity.legacyWorkspacePathDefaultsKey)
        defaults.removeObject(forKey: BrandIdentity.legacyWorkspaceBookmarkDefaultsKey)
    }

    deinit {
        volumeMonitor.stop()
        workspaceSecurityScopedURL?.stopAccessingSecurityScopedResource()
    }

    var hasValidWorkspaceDirectory: Bool {
        guard let dir = workspaceDirectory else { return false }
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: dir.path, isDirectory: &isDir) && isDir.boolValue
    }

    var needsFullQuality: Bool {
        isZoomedTo100 || zoomScale > 1.25
    }

    func computed100PercentZoomScale() -> CGFloat {
        let backingScale = max(1.0, backingScaleFactor)
        let canvasPtsW = max(1, canvasPixelSize.width / backingScale - 40)
        let canvasPtsH = max(1, canvasPixelSize.height / backingScale - 40)

        let imgSize: CGSize = {
            if let native = effectiveNativeSize(for: activePhoto) {
                let turns = ((activePhoto?.settings.crop.quarterTurns ?? 0) % 4 + 4) % 4
                let oriented = (turns % 2 == 1) ? CGSize(width: native.height, height: native.width) : native
                let rect = activePhoto?.settings.crop.rect ?? CGRect(x: 0, y: 0, width: 1, height: 1)
                return CGSize(
                    width: max(1, oriented.width * rect.width),
                    height: max(1, oriented.height * rect.height)
                )
            }
            if renderedImageSize.width > 0, renderedImageSize.height > 0 {
                return renderedImageSize
            }
            return CGSize(width: 1200, height: 800)
        }()

        let fitScale = min(canvasPtsW / imgSize.width, canvasPtsH / imgSize.height)
        let fitPtsW = max(1, imgSize.width * fitScale)
        let nativePtsW = imgSize.width / backingScale
        let ratio = nativePtsW / fitPtsW
        if !ratio.isFinite { return 2.0 }
        return max(1.0, min(8.0, ratio))
    }

    func zoomIn() {
        guard activeModule == .develop, !isCropToolActive else { return }
        isZoomedTo100 = false
        let next = max(1.0, min(8.0, zoomState.zoomScale * 1.25))
        zoomState.zoomScale = next
        if next > 1.25 {
            scheduleFullQualityRefine(immediate: false, delayMilliseconds: 400)
        }
    }

    func zoomOut() {
        guard activeModule == .develop, !isCropToolActive else { return }
        isZoomedTo100 = false
        let next = zoomState.zoomScale / 1.25
        if next <= 1.03 {
            resetZoom()
        } else {
            zoomState.zoomScale = next
            if next > 1.25 {
                scheduleFullQualityRefine(immediate: false, delayMilliseconds: 400)
            }
        }
    }

    func resetZoom() {
        fullRenderTask?.cancel()
        fullRenderTask = nil
        panRefineTask?.cancel()
        panRefineTask = nil
        isLiquifyFocusZoomActive = false
        zoomState.isPinchingZoom = false
        zoomState.updateViewport { zoom in
            if zoom.zoomScale != 1.0 {
                zoom.zoomScale = 1.0
            }
            if zoom.panOffset != .zero {
                zoom.panOffset = .zero
            }
            zoom.dragStartPan = .zero
        }
        if zoomState.isZoomedTo100 {
            zoomState.isZoomedTo100 = false
        }
    }

    func toggleFitOr100() {
        guard activeModule == .develop, !isCropToolActive else { return }
        if zoomState.isZoomedTo100 || zoomState.zoomScale > 1.01 {
            resetZoom()
        } else {
            zoomState.zoomScale = computed100PercentZoomScale()
            isZoomedTo100 = true
        }
    }

    func setZoomScaleFromPinch(_ newScale: CGFloat, phaseEnded: Bool) {
        guard activeModule == .develop, !isCropToolActive, newScale.isFinite else { return }
        let clamped = max(1.0, min(8.0, newScale))
        if clamped <= 1.005 {
            zoomState.isPinchingZoom = !phaseEnded
            if phaseEnded {
                resetZoom()
            } else {
                if zoomState.isZoomedTo100 { zoomState.isZoomedTo100 = false }
                zoomState.updateViewport { zoom in
                    if zoom.zoomScale != 1.0 { zoom.zoomScale = 1.0 }
                    if zoom.panOffset != .zero { zoom.panOffset = .zero }
                    zoom.dragStartPan = .zero
                }
            }
            return
        }

        zoomState.isPinchingZoom = !phaseEnded
        if zoomState.isZoomedTo100 {
            zoomState.isZoomedTo100 = false
        }
        zoomState.zoomScale = clamped

        if phaseEnded && clamped > 1.25 {
            scheduleFullQualityRefine(immediate: false, delayMilliseconds: 250)
        } else if !phaseEnded {
            cancelPrefetch()
            fullRenderTask?.cancel()
            fullRenderTask = nil
            panRefineTask?.cancel()
            panRefineTask = nil
        }
    }

    func scheduleViewportPanRefine(delayMilliseconds: Int = 90) {
        guard activeModule == .develop,
              !isCropToolActive,
              !isDraggingSlider,
              !isPinchingZoom,
              needsFullQuality,
              let photo = activePhoto else { return }

        let effectiveSettings = showBeforeAfter ? EditSettings.default : photo.settings
        let fullKey = FullQualityKey(
            photoID: photo.id,
            settings: effectiveSettings,
            showBeforeAfter: showBeforeAfter
        )
        if fullQualityRenderedKey == fullKey && hasRenderedCanvas {
            return
        }

        panRefineTask?.cancel()
        panRefineTask = Task { [weak self] in
            if delayMilliseconds > 0 {
                do {
                    try await Task.sleep(for: .milliseconds(delayMilliseconds))
                } catch {
                    return
                }
            }
            guard let self, !Task.isCancelled else { return }
            self.scheduleFullQualityRefine(immediate: true)
        }
    }

    var activePhoto: PhotoItem? {
        guard let id = activePhotoID else { return nil }
        return photos.first(where: { $0.id == id })
    }

    var sortedPhotos: [PhotoItem] {
        PhotoSortEngine.sort(photos, option: photoSortOption, direction: photoSortDirection) { photo, index in
            PhotoSortKey(
                id: photo.id,
                filename: photo.filename,
                rating: photo.rating,
                isMissing: photo.isMissing,
                captureDate: photo.metadata?.captureDate,
                fileTimestamp: photo.fileTimestamp,
                importedAt: photo.importedAt,
                catalogIndex: index
            )
        }
    }

    var filteredPhotos: [PhotoItem] {
        PhotoSortEngine.filterAndSort(
            photos,
            availability: availabilityFilter,
            minimumRating: minimumRating,
            ratingComparison: ratingComparisonMode,
            sortOption: photoSortOption,
            sortDirection: photoSortDirection
        ) { photo, index in
            PhotoSortKey(
                id: photo.id,
                filename: photo.filename,
                rating: photo.rating,
                isMissing: photo.isMissing,
                captureDate: photo.metadata?.captureDate,
                fileTimestamp: photo.fileTimestamp,
                importedAt: photo.importedAt,
                catalogIndex: index
            )
        }
    }

    func toggleRatingComparisonMode() {
        ratingComparisonMode.toggle()
    }

    func selectPhotoSortOption(_ option: PhotoSortOption) {
        guard photoSortOption != option else { return }
        photoSortOption = option
    }

    func togglePhotoSortDirection() {
        photoSortDirection.toggle()
    }

    func resetPhotoFilters() {
        availabilityFilter = .all
        minimumRating = 0
    }

    var missingPhotoCount: Int {
        photos.filter(\.isMissing).count
    }

    var targetPhotosForBatchAction: [PhotoItem] {
        if activeModule == .library && !selectedPhotoIDs.isEmpty {
            return sortedPhotos.filter { selectedPhotoIDs.contains($0.id) }
        }
        if let active = activePhoto {
            return [active]
        }
        return []
    }

    var exportTargets: [PhotoItem] {
        let selected = sortedPhotos.filter { selectedPhotoIDs.contains($0.id) }
        if !selected.isEmpty { return selected }
        if let active = activePhoto { return [active] }
        return []
    }

    func contextTargets(for photo: PhotoItem) -> [PhotoItem] {
        MediaFilterEngine.contextTargets(for: photo, in: sortedPhotos, selectedIDs: selectedPhotoIDs)
    }

    // MARK: - Global Media Mode (Photo | Video)

    func setMediaMode(_ mode: MediaMode) {
        guard mediaMode != mode else { return }
        if isDeleteConfirmationPresented {
            cancelPendingDelete()
        }

        switch mode {
        case .photo:
            videoWorkspace.deactivateFromDevelop()
            videoWorkspace.releasePlaybackResources()
            mediaMode = .photo
            if activeModule == .develop {
                if activePhotoID == nil, let first = filteredPhotos.first ?? sortedPhotos.first {
                    activePhotoID = first.id
                    selectedPhotoIDs = [first.id]
                }
                if let photo = activePhoto {
                    presentImmediateCachedPreviewIfAvailable(for: photo)
                }
                scheduleRender(immediatePreview: true)
            }
        case .video:
            isCropToolActive = false
            isToneCurveTATActive = false
            tatHoverNormalizedLuminance = nil
            isDetailLoupePickerActive = false
            showSharpeningMaskPreview = false
            isWhiteBalanceEyedropperActive = false
            whiteBalanceHoverSample = nil
            isPointColorEyedropperActive = false
            pointColorHoverSample = nil
            isPointColorEditorFocused = false
            visualizePointColorRange = false
            isOptionPreviewingPointColorRange = false
            isFullscreenPreview = false
            hoveredMaskID = nil
            showMaskOverlay = false
            cancelRenders()
            mediaMode = .video
            videoWorkspace.ensureEngineInitialized()
            if activeModule == .develop {
                videoWorkspace.activateForDevelop()
            }
        }
        scheduleCatalogSave()
    }

    // MARK: - Workspace Data Folder

    func setWorkspaceDirectory(_ url: URL) throws {
        let standardized = url.standardizedFileURL
        try CatalogStore.prepareCatalogDirectory(standardized)

        if let oldScoped = workspaceSecurityScopedURL, oldScoped != standardized {
            oldScoped.stopAccessingSecurityScopedResource()
            workspaceSecurityScopedURL = nil
        }

        SidecarStore.storageDirectory = standardized
        workspaceDirectory = standardized
        reloadLensProfiles(from: standardized)
        Self.persistWorkspaceDefaults(for: standardized)
        recentProjects = RecentProjectsStore.upsert(
            directory: standardized,
            bookmarkData: CatalogStore.createBookmark(for: standardized),
            lastOpenedAt: Date(),
            in: .standard
        )
        loadCatalog(from: standardized)
    }

    private struct ResolvedPhotoEntry: Sendable {
        let record: CatalogPhotoRecord
        let resolved: MediaBookmarkResolver.ResolvedRecord
        let fileTimestamp: Date?
    }

    private struct ResolvedVideoEntry: Sendable {
        let record: CatalogVideoRecord
        let resolved: MediaBookmarkResolver.ResolvedRecord
        let fileTimestamp: Date?
    }

    private enum CatalogLoadOutcome: Sendable {
        case loaded(
            doc: CatalogDocument,
            photos: [ResolvedPhotoEntry],
            videos: [ResolvedVideoEntry]
        )
        case initializedEmpty
        case failed(String)
        case cancelled
    }

    func loadCatalog(from directory: URL) {
        catalogLoadTask?.cancel()
        catalogLoadTask = nil
        revalidationTask?.cancel()
        revalidationTask = nil
        relinkTask?.cancel()
        relinkTask = nil
        isRelinkingMissingMedia = false
        loadingQueueTask?.cancel()
        loadingQueueTask = nil
        for (_, task) in inFlightSourceLoads {
            task.cancel()
        }
        inFlightSourceLoads.removeAll()
        catalogSaveTask?.cancel()
        catalogSaveTask = nil
        for (_, task) in sidecarSaveTasks {
            task.cancel()
        }
        sidecarSaveTasks.removeAll()
        maskGenerationTask?.cancel()
        maskGenerationTask = nil
        isGeneratingMask = false
        cancelRenders()
        clearAllLRUCaches()
        resetZoom()
        showBeforeAfter = false
        fullQualityRenderedKey = nil
        publishCanvasCIImage(nil)
        navigatorPreviewImage = nil
        histogram = nil
        sceneAnalysisTask?.cancel()
        sceneAnalysisTask = nil
        sceneAnalysisInFlightPhotoID = nil
        scenePretagTask?.cancel()
        scenePretagTask = nil
        scenePretagQueue.removeAll()
        scenePretagQueuedIDs.removeAll()
        refinedScenePhotoIDs.removeAll()
        sceneAnalysisCache.removeAll()
        smartFilterTask?.cancel()
        smartFilterTask = nil
        isRunningSmartFilter = false
        smartFilterProgressCompleted = 0
        smartFilterProgressTotal = 0
        smartFilterResults.removeAll()
        isCropToolActive = false
        isWhiteBalanceEyedropperActive = false
        whiteBalanceHoverSample = nil
        isPointColorEyedropperActive = false
        pointColorHoverSample = nil
        isPointColorEditorFocused = false
        visualizePointColorRange = false
        isOptionPreviewingPointColorRange = false
        showSharpeningMaskPreview = false
        selectedMaskID = nil
        hoveredMaskID = nil
        showMaskOverlay = false
        isMaskingMode = false
        isLiquifyMode = false
        liquifyAnchorTask?.cancel()
        liquifyAnchorTask = nil
        liquifyDetectedPhotoID = nil
        liquifyDetectedFaces = []
        liquifyDetectedBodies = []
        selectedLiquifyFaceID = nil
        selectedLiquifyBodyID = nil
        isDetectingLiquifyAnchors = false
        liquifyStrokeRedoStack = []
        liquifyActiveStrokeBaseline = nil
        liquifyActiveStrokeIndex = nil
        maskBrushSettings.isActive = false
        isMaskBoxSelectActive = false
        activeBrushStroke = nil
        activePresetID = nil
        presetIntensity = 1.0
        presetBaselineSettings = nil

        videoWorkspace.resetForCatalogLoad()

        catalogLoadTask = Task { [weak self] in
            let outcome: CatalogLoadOutcome = await Task.detached(priority: .userInitiated) {
                if Task.isCancelled { return .cancelled }
                do {
                    guard let doc = try CatalogStore.load(from: directory) else {
                        try? CatalogStore.save(CatalogDocument(), to: directory)
                        return .initializedEmpty
                    }

                    var resolvedPhotos: [ResolvedPhotoEntry] = []
                    resolvedPhotos.reserveCapacity(doc.photos.count)
                    var seenPhotoPaths = Set<String>()

                    for var record in doc.photos {
                        if Task.isCancelled {
                            for entry in resolvedPhotos {
                                entry.resolved.securityScopedURL?.stopAccessingSecurityScopedResource()
                            }
                            return .cancelled
                        }
                        let resolved = MediaBookmarkResolver.resolve(
                            originalPath: record.originalPath,
                            bookmarkData: record.bookmarkData
                        )
                        record.bookmarkData = resolved.refreshedBookmark
                        let stdPath = resolved.url.path
                        guard !seenPhotoPaths.contains(stdPath) else {
                            resolved.securityScopedURL?.stopAccessingSecurityScopedResource()
                            continue
                        }
                        seenPhotoPaths.insert(stdPath)
                        let fileTimestamp = resolved.isMissing ? nil : PhotoSortEngine.probeFileTimestamp(at: resolved.url)
                        resolvedPhotos.append(
                            ResolvedPhotoEntry(
                                record: record,
                                resolved: resolved,
                                fileTimestamp: fileTimestamp
                            )
                        )
                    }

                    var resolvedVideos: [ResolvedVideoEntry] = []
                    resolvedVideos.reserveCapacity(doc.videos.count)
                    var seenVideoPaths = Set<String>()

                    for var record in doc.videos {
                        if Task.isCancelled {
                            for entry in resolvedPhotos {
                                entry.resolved.securityScopedURL?.stopAccessingSecurityScopedResource()
                            }
                            for entry in resolvedVideos {
                                entry.resolved.securityScopedURL?.stopAccessingSecurityScopedResource()
                            }
                            return .cancelled
                        }
                        let resolved = MediaBookmarkResolver.resolve(
                            originalPath: record.originalPath,
                            bookmarkData: record.bookmarkData
                        )
                        record.bookmarkData = resolved.refreshedBookmark
                        let stdPath = resolved.url.path
                        guard !seenVideoPaths.contains(stdPath) else {
                            resolved.securityScopedURL?.stopAccessingSecurityScopedResource()
                            continue
                        }
                        seenVideoPaths.insert(stdPath)
                        let fileTimestamp = resolved.isMissing ? nil : PhotoSortEngine.probeFileTimestamp(at: resolved.url)
                        resolvedVideos.append(
                            ResolvedVideoEntry(
                                record: record,
                                resolved: resolved,
                                fileTimestamp: fileTimestamp
                            )
                        )
                    }

                    return .loaded(doc: doc, photos: resolvedPhotos, videos: resolvedVideos)
                } catch {
                    return .failed(error.localizedDescription)
                }
            }.value

            guard let self else {
                if case let .loaded(_, resolvedPhotos, resolvedVideos) = outcome {
                    for entry in resolvedPhotos {
                        entry.resolved.securityScopedURL?.stopAccessingSecurityScopedResource()
                    }
                    for entry in resolvedVideos {
                        entry.resolved.securityScopedURL?.stopAccessingSecurityScopedResource()
                    }
                }
                return
            }

            if Task.isCancelled || self.workspaceDirectory != directory {
                if case let .loaded(_, resolvedPhotos, resolvedVideos) = outcome {
                    for entry in resolvedPhotos {
                        entry.resolved.securityScopedURL?.stopAccessingSecurityScopedResource()
                    }
                    for entry in resolvedVideos {
                        entry.resolved.securityScopedURL?.stopAccessingSecurityScopedResource()
                    }
                }
                return
            }

            self.isRestoringCatalog = true
            defer { self.isRestoringCatalog = false }

            switch outcome {
            case .cancelled:
                return

            case .initializedEmpty:
                self.photos = []
                self.activePhotoID = nil
                self.selectedPhotoIDs = []
                self.thumbnailSize = 180
                self.lastMobileHandoff = nil
                self.linkedMobileProjectID = nil
                self.albumSyncID = UUID()
                self.lastBidirectionalSyncAt = nil
                if let restartSession = self.pendingRestartSession {
                    self.pendingRestartSession = nil
                    self.mediaMode = restartSession.mediaMode
                    self.activeModule = AppModule(rawValue: restartSession.activeModuleRawValue) ?? .library
                    if let tab = restartSession.videoDevelopTab {
                        self.videoWorkspace.developTab = tab
                    }
                } else {
                    self.mediaMode = .photo
                }
                self.syncCurrentWorkspaceToRecentProjects()
                self.showToast("Initialized catalog in \(directory.lastPathComponent)")

            case .failed(let message):
                self.pendingRestartSession = nil
                self.photos = []
                self.activePhotoID = nil
                self.selectedPhotoIDs = []
                self.mediaMode = .photo
                self.lastMobileHandoff = nil
                self.linkedMobileProjectID = nil
                self.albumSyncID = UUID()
                self.lastBidirectionalSyncAt = nil
                self.showToast("Failed to load catalog: \(message)")

            case let .loaded(doc, resolvedPhotos, resolvedVideos):
                let restartSession = self.pendingRestartSession
                self.pendingRestartSession = nil
                self.lastMobileHandoff = doc.lastMobileHandoff
                self.linkedMobileProjectID = doc.linkedMobileProjectID
                self.albumSyncID = doc.albumSyncID ?? doc.linkedMobileProjectID ?? UUID()
                self.lastBidirectionalSyncAt = doc.lastBidirectionalSyncAt

                self.thumbnailSize = LibraryThumbnailZoom.clamped(doc.filterState.thumbnailSize)

                let restoredItems = resolvedPhotos.map { entry in
                    PhotoItem(
                        record: entry.record,
                        resolvedURL: entry.resolved.url,
                        isMissing: entry.resolved.isMissing,
                        securityScopedURL: entry.resolved.securityScopedURL,
                        fileTimestamp: entry.fileTimestamp
                    )
                }

                self.photos = restoredItems
                let validPhotoIDs = Set(restoredItems.map(\.id))
                if let restartActivePhotoID = restartSession?.activePhotoID,
                   validPhotoIDs.contains(restartActivePhotoID) {
                    self.activePhotoID = restartActivePhotoID
                } else if let savedActive = doc.activePhotoID,
                          validPhotoIDs.contains(savedActive) {
                    self.activePhotoID = savedActive
                } else {
                    self.activePhotoID = self.filteredPhotos.first?.id ?? self.sortedPhotos.first?.id
                }
                if let restartSession {
                    var restoredSelection = Set(restartSession.selectedPhotoIDs).intersection(validPhotoIDs)
                    if let activePhotoID = self.activePhotoID {
                        restoredSelection.insert(activePhotoID)
                    }
                    self.selectedPhotoIDs = restoredSelection
                } else if let activePhotoID = self.activePhotoID {
                    self.selectedPhotoIDs = [activePhotoID]
                } else {
                    self.selectedPhotoIDs = []
                }
                self.selectedPointColorSwatchID = self.activePhoto?.settings.pointColorSwatches.first?.id
                self.selectedMaskID = self.activePhoto?.settings.masks.first?.id

                let restoredVideos = resolvedVideos.map { entry in
                    VideoItem(
                        record: entry.record,
                        resolvedURL: entry.resolved.url,
                        isMissing: entry.resolved.isMissing,
                        securityScopedURL: entry.resolved.securityScopedURL,
                        fileTimestamp: entry.fileTimestamp
                    )
                }
                let validVideoIDs = Set(restoredVideos.map(\.id))

                if let restartSession {
                    self.mediaMode = restartSession.mediaMode
                    self.activeModule = AppModule(rawValue: restartSession.activeModuleRawValue) ?? .library
                } else {
                    self.mediaMode = doc.mediaMode
                }

                let desiredActiveVideoID: UUID? = {
                    if let restartVideoID = restartSession?.activeVideoID,
                       validVideoIDs.contains(restartVideoID) {
                        return restartVideoID
                    }
                    return doc.activeVideoID
                }()
                self.videoWorkspace.restore(
                    videos: restoredVideos,
                    activeVideoID: desiredActiveVideoID,
                    timeline: doc.timeline,
                    filterState: doc.filterState,
                    workspaceDir: directory
                )
                if let restartSession {
                    var restoredVideoSelection = Set(restartSession.selectedVideoIDs).intersection(validVideoIDs)
                    if let activeVideoID = self.videoWorkspace.activeVideoID {
                        restoredVideoSelection.insert(activeVideoID)
                    }
                    if !restoredVideoSelection.isEmpty {
                        self.videoWorkspace.selectedVideoIDs = restoredVideoSelection
                    }
                    if let tab = restartSession.videoDevelopTab {
                        self.videoWorkspace.developTab = tab
                    }
                }

                if self.mediaMode == .video {
                    self.videoWorkspace.ensureEngineInitialized()
                    if self.activeModule == .develop {
                        self.videoWorkspace.activateForDevelop()
                    }
                } else if self.activeModule == .develop, let photo = self.activePhoto {
                    self.presentImmediateCachedPreviewIfAvailable(for: photo)
                    self.scheduleRender(immediatePreview: true)
                }

                if !restoredItems.isEmpty {
                    let prioritized: [PhotoItem]
                    if let activeID = self.activePhotoID,
                       let activeIdx = restoredItems.firstIndex(where: { $0.id == activeID }),
                       activeIdx > 0 {
                        var reordered = restoredItems
                        let activeItem = reordered.remove(at: activeIdx)
                        reordered.insert(activeItem, at: 0)
                        prioritized = reordered
                    } else {
                        prioritized = restoredItems
                    }
                    self.loadItemsInBackground(prioritized)
                }

                let missingPhotos = restoredItems.filter(\.isMissing).count
                let missingVideos = restoredVideos.filter(\.isMissing).count
                let totalMissing = missingPhotos + missingVideos
                if restoredItems.isEmpty && restoredVideos.isEmpty {
                    self.showToast("Opened empty catalog: \(directory.lastPathComponent)")
                } else {
                    var parts: [String] = []
                    if !restoredItems.isEmpty {
                        parts.append("\(restoredItems.count) photo\(restoredItems.count == 1 ? "" : "s")")
                    }
                    if !restoredVideos.isEmpty {
                        parts.append("\(restoredVideos.count) clip\(restoredVideos.count == 1 ? "" : "s")")
                    }
                    let summary = parts.joined(separator: ", ")
                    if totalMissing > 0 {
                        self.showToast("Restored \(summary) (\(totalMissing) missing)")
                    } else {
                        self.showToast("Restored \(summary) from \(directory.lastPathComponent)")
                    }
                }
                self.syncCurrentWorkspaceToRecentProjects()
            }
        }
    }

    func completeWorkspaceSetup(with url: URL) throws {
        try setWorkspaceDirectory(url)
        isWorkspaceSetupPresented = false
        let urlsToImport = pendingImportURLs
        let shouldOpenPanel = pendingOpenImportPanel
        pendingImportURLs = nil
        pendingOpenImportPanel = false

        if let urlsToImport, !urlsToImport.isEmpty {
            importURLs(urlsToImport)
        } else if shouldOpenPanel {
            importViaPanel()
        }
    }

    func cancelWorkspaceSetup() {
        pendingImportURLs = nil
        pendingOpenImportPanel = false
        isWorkspaceSetupPresented = false
    }

    func presentWorkspaceFolderOpenPanel() -> URL? {
        let panel = NSOpenPanel()
        panel.title = "Select or Create \(BrandIdentity.displayName) Data Folder"
        panel.prompt = "Use Folder"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        if let current = workspaceDirectory {
            panel.directoryURL = current.deletingLastPathComponent()
        }
        return panel.runModal() == .OK ? panel.url : nil
    }

    func chooseWorkspaceDirectoryViaPanel() {
        guard let url = presentWorkspaceFolderOpenPanel() else { return }
        do {
            try setWorkspaceDirectory(url)
        } catch {
            showToast("Failed to set data folder: \(error.localizedDescription)")
        }
    }

    func revealWorkspaceDirectoryInFinder() {
        guard let dir = workspaceDirectory else { return }
        NSWorkspace.shared.activateFileViewerSelecting([dir])
    }

    // MARK: - Projects Home

    func openProjectsHome() {
        syncCurrentWorkspaceToRecentProjects()
        isShowingProjectsHome = true
        refreshRecentProjectsMetadata()
    }

    func closeProjectsHomeIfPossible() {
        guard hasValidWorkspaceDirectory else { return }
        isShowingProjectsHome = false
    }

    func openRecentProject(_ project: RecentProjectRecord) {
        var targetURL = project.url
        var scopedURL: URL?

        if let bookmarkData = project.bookmarkData,
           let resolved = CatalogStore.resolveBookmark(bookmarkData) {
            targetURL = resolved.url.standardizedFileURL
            if resolved.isSecurityScoped, resolved.url.startAccessingSecurityScopedResource() {
                scopedURL = resolved.url
            }
        }

        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: targetURL.path, isDirectory: &isDir), isDir.boolValue else {
            scopedURL?.stopAccessingSecurityScopedResource()
            showToast("相册文件夹已移动或不存在：\(project.name)")
            refreshRecentProjectsMetadata()
            return
        }

        if workspaceDirectory?.standardizedFileURL.path == targetURL.path {
            scopedURL?.stopAccessingSecurityScopedResource()
            syncCurrentWorkspaceToRecentProjects()
            isShowingProjectsHome = false
            return
        }

        do {
            try setWorkspaceDirectory(targetURL)
            if let scopedURL {
                workspaceSecurityScopedURL = scopedURL
            }
            isShowingProjectsHome = false
        } catch {
            scopedURL?.stopAccessingSecurityScopedResource()
            showToast("无法打开相册：\(error.localizedDescription)")
        }
    }

    func importHandoffPackIntoRecentProject(_ project: RecentProjectRecord) {
        openRecentProject(project)
        guard !isShowingProjectsHome else { return }
        importHandoffPackViaPanel()
    }

    func openExistingProjectViaPanel() {
        guard let url = presentWorkspaceFolderOpenPanel() else { return }
        do {
            try setWorkspaceDirectory(url)
            isShowingProjectsHome = false
        } catch {
            showToast("无法打开相册文件夹：\(error.localizedDescription)")
        }
    }

    @discardableResult
    func createNewProject(name: String, parentDirectory: URL) -> Bool {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty, !cleanName.contains("/"), !cleanName.contains(":") else {
            showToast("相册名称不能为空，且不能包含 / 或 :")
            return false
        }

        let targetDir = parentDirectory.appendingPathComponent(cleanName, isDirectory: true).standardizedFileURL
        do {
            try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)
            try setWorkspaceDirectory(targetDir)
            isShowingProjectsHome = false
            showToast("已创建相册：\(cleanName)")
            return true
        } catch {
            showToast("创建相册失败：\(error.localizedDescription)")
            return false
        }
    }

    func revealRecentProjectInFinder(_ project: RecentProjectRecord) {
        NSWorkspace.shared.activateFileViewerSelecting([project.url])
    }

    func removeRecentProject(_ project: RecentProjectRecord) {
        recentProjects = RecentProjectsStore.remove(path: project.path, in: .standard)
        projectCoverThumbnails.removeValue(forKey: project.path)
    }

    func refreshRecentProjectsMetadata() {
        recentProjectsRefreshTask?.cancel()
        let snapshot = RecentProjectsStore.load(from: .standard)
        if recentProjects != snapshot {
            recentProjects = snapshot
        }
        guard !snapshot.isEmpty else { return }

        recentProjectsRefreshTask = Task.detached(priority: .utility) { [weak self] in
            var updatedRecords: [RecentProjectRecord] = []
            var loadedCovers: [String: CGImage] = [:]

            for var record in snapshot {
                if Task.isCancelled { return }
                var inspectURL = record.url
                var scopedURL: URL?

                if let bookmarkData = record.bookmarkData,
                   let resolved = CatalogStore.resolveBookmark(bookmarkData) {
                    inspectURL = resolved.url.standardizedFileURL
                    if resolved.isSecurityScoped, resolved.url.startAccessingSecurityScopedResource() {
                        scopedURL = resolved.url
                    }
                }
                defer { scopedURL?.stopAccessingSecurityScopedResource() }

                let summary = RecentProjectsStore.inspect(directory: inspectURL)
                record.photoCount = summary.photoCount
                record.videoCount = summary.videoCount
                record.ratedCount = summary.ratedCount
                record.editedCount = summary.editedCount
                record.coverPhotoID = summary.coverPhotoID
                record.lastMobileHandoff = summary.lastMobileHandoff
                record.isMissingDirectory = summary.isMissingDirectory

                if !summary.isMissingDirectory, let coverID = summary.coverPhotoID,
                   let image = CatalogStore.loadThumbnail(for: coverID, in: inspectURL) {
                    loadedCovers[record.path] = image
                }
                updatedRecords.append(record)
            }

            if Task.isCancelled { return }
            let finalRecords = updatedRecords
            let finalCovers = loadedCovers
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.recentProjects = finalRecords
                RecentProjectsStore.save(finalRecords, to: .standard)
                for (path, image) in finalCovers {
                    self.projectCoverThumbnails[path] = image
                }
            }
        }
    }

    private func syncCurrentWorkspaceToRecentProjects() {
        guard let dir = workspaceDirectory?.standardizedFileURL else { return }
        let ratedCount = photos.filter { $0.rating > 0 }.count + videoWorkspace.videos.filter { $0.rating > 0 }.count
        let editedCount = photos.filter { !$0.settings.isDefault }.count + videoWorkspace.videos.filter { !$0.grade.isDefault }.count
        let coverPhotoID = activePhotoID ?? photos.first?.id

        let summary = CatalogQuickSummary(
            photoCount: photos.count,
            videoCount: videoWorkspace.videos.count,
            ratedCount: ratedCount,
            editedCount: editedCount,
            coverPhotoID: coverPhotoID,
            lastMobileHandoff: lastMobileHandoff,
            isMissingDirectory: false
        )
        recentProjects = RecentProjectsStore.upsert(
            directory: dir,
            bookmarkData: CatalogStore.createBookmark(for: dir),
            summary: summary,
            lastOpenedAt: nil,
            in: .standard
        )
        if let coverThumb = activePhoto?.thumbnail ?? photos.first?.thumbnail {
            projectCoverThumbnails[dir.path] = coverThumb
        }
    }

    // MARK: - Import

    func importViaPanel() {
        if !hasValidWorkspaceDirectory {
            workspaceDirectory = nil
            SidecarStore.storageDirectory = nil
            pendingImportURLs = nil
            pendingOpenImportPanel = true
            isWorkspaceSetupPresented = true
            return
        }

        let panel = NSOpenPanel()
        panel.title = "Import Media or Folder"
        panel.prompt = "Import"
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.canCreateDirectories = false

        if panel.runModal() == .OK {
            importURLs(panel.urls)
        }
    }

    // MARK: - Mobile Handoff (.veyopack) Import

    func handleOpenedURLs(_ urls: [URL]) {
        let handoffURLs = urls.filter { $0.pathExtension.lowercased() == VeyoHandoffPack.fileExtension }
        let mediaURLs = urls.filter { $0.pathExtension.lowercased() != VeyoHandoffPack.fileExtension }
        if let firstPack = handoffURLs.first {
            openHandoffPack(from: firstPack)
        }
        if !mediaURLs.isEmpty {
            importURLs(mediaURLs)
        }
    }

    func importHandoffPackViaPanel() {
        let panel = NSOpenPanel()
        panel.title = "导入手机接力包 (.veyopack)"
        panel.prompt = "打开接力包"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        var allowed: [UTType] = [.json]
        if let packType = UTType(filenameExtension: VeyoHandoffPack.fileExtension) {
            allowed.insert(packType, at: 0)
        }
        panel.allowedContentTypes = allowed

        guard panel.runModal() == .OK, let url = panel.url else { return }
        openHandoffPack(from: url)
    }

    func openHandoffPack(from url: URL) {
        let standardized = url.standardizedFileURL
        let now = CFAbsoluteTimeGetCurrent()
        if let last = lastOpenedHandoffSignature,
           last.path == standardized.path,
           (now - last.timestamp) < 1.2 {
            return
        }
        lastOpenedHandoffSignature = (standardized.path, now)

        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.catalogLoadTask?.value

            let decodedResult: Result<VeyoHandoffPack, Error> = await Task.detached(priority: .userInitiated) {
                Result { try VeyoHandoffPack.decode(from: standardized) }
            }.value

            switch decodedResult {
            case .failure(let error):
                self.showToast("无法读取接力包：\(error.localizedDescription)")
            case .success(let pack):
                self.pendingHandoffPack = pack
                self.pendingHandoffSourcePeerID = nil
                self.pendingHandoffSourcePeerName = nil
                self.pendingHandoffSourcePlatform = Self.inferredPlatform(fromSourceApp: pack.sourceApp)
                self.rebuildPendingHandoffReport()
                self.isHandoffImportSheetPresented = true
                self.scanExternalVolumesForPendingHandoff()
                NSApplication.shared.activate(ignoringOtherApps: true)
            }
        }
    }

    func ensureAlbumSyncID() -> UUID {
        if let albumSyncID {
            return albumSyncID
        }
        let generated = linkedMobileProjectID ?? UUID()
        albumSyncID = generated
        if !isRestoringCatalog && hasValidWorkspaceDirectory {
            scheduleCatalogSave()
        }
        return generated
    }

    private static func inferredPlatform(fromSourceApp sourceApp: String?) -> LANSyncPlatform? {
        guard let normalized = sourceApp?.lowercased(), !normalized.isEmpty else { return nil }
        if normalized.contains("windows") || normalized.contains("win") {
            return .windows
        }
        if normalized.contains("mobile") || normalized.contains("ios") || normalized.contains("iphone") {
            return .iOS
        }
        if normalized.contains("desktop") || normalized.contains("mac") {
            return .macOS
        }
        return nil
    }

    func receiveHandoffPackFromLAN(
        _ pack: VeyoHandoffPack,
        peerName: String,
        peerID: String?,
        peerPlatform: LANSyncPlatform? = nil,
        allowAutoMergeIfLinked: Bool = true
    ) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.unifyAlbumFromLAN(
                pack,
                peerName: peerName,
                peerID: peerID,
                peerPlatform: peerPlatform,
                isExplicitPull: !allowAutoMergeIfLinked
            )
        }
    }

    /// Silently merges an incoming LAN project pack by v2 field-level timestamps.
    /// If the album's `albumSyncID` does not exist locally, automatically creates a full local album,
    /// pulls all missing original media files from the peer (or connected volumes), and applies all
    /// star ratings and grading parameters without touching global theme or export settings.
    func unifyAlbumFromLAN(
        _ pack: VeyoHandoffPack,
        peerName: String,
        peerID: String?,
        peerPlatform: LANSyncPlatform? = nil,
        isExplicitPull: Bool = false
    ) async {
        let resolvedPlatform = peerPlatform ?? Self.inferredPlatform(fromSourceApp: pack.sourceApp)
        let targetSyncID = pack.effectiveAlbumSyncID

        let isSameProjectOpen: Bool = {
            guard hasValidWorkspaceDirectory else { return false }
            if let albumSyncID, albumSyncID == targetSyncID { return true }
            if linkedMobileProjectID == pack.projectID || linkedMobileProjectID == targetSyncID { return true }
            if let dirName = workspaceDirectory?.lastPathComponent,
               dirName.caseInsensitiveCompare(pack.projectName) == .orderedSame {
                return true
            }
            return false
        }()

        if isSameProjectOpen {
            let result = await applyBidirectionalMergeFromMobilePack(
                pack,
                sourceDeviceName: peerName,
                sourcePlatform: resolvedPlatform,
                sourcePeerID: peerID,
                pullMissingOriginalsFromLAN: true
            )
            let updated = result.updatedPhotos + result.updatedVideos
            if updated > 0 || result.linkedFromUSB > 0 || result.pulledFromLAN > 0 {
                var parts: [String] = []
                if result.linkedFromUSB > 0 { parts.append("直连 \(result.linkedFromUSB) 个原片") }
                if result.pulledFromLAN > 0 { parts.append("拉取 \(result.pulledFromLAN) 个缺失原片") }
                if updated > 0 { parts.append("同步 \(updated) 项改动") }
                showToast("已从 \(peerName) 静默同步「\(pack.projectName)」：\(parts.joined(separator: "、"))")
            } else if isExplicitPull {
                showToast("「\(pack.projectName)」已是最新一致")
            }
            return
        }

        // Check if an existing local album in recentProjects matches this albumSyncID (or name).
        var existingLocalURL: URL?
        for recent in recentProjects {
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: recent.url.path, isDirectory: &isDir), isDir.boolValue else { continue }
            if let catalog = try? CatalogStore.load(from: recent.url), catalog.albumSyncID == targetSyncID {
                existingLocalURL = recent.url
                break
            }
        }
        if existingLocalURL == nil {
            existingLocalURL = recentProjects.first(where: { recent in
                var isDir: ObjCBool = false
                guard FileManager.default.fileExists(atPath: recent.url.path, isDirectory: &isDir), isDir.boolValue else { return false }
                return recent.url.lastPathComponent.caseInsensitiveCompare(pack.projectName) == .orderedSame
            })?.url
        }

        if let existingLocalURL {
            do {
                try setWorkspaceDirectory(existingLocalURL)
                await catalogLoadTask?.value
                let result = await applyBidirectionalMergeFromMobilePack(
                    pack,
                    sourceDeviceName: peerName,
                    sourcePlatform: resolvedPlatform,
                    sourcePeerID: peerID,
                    pullMissingOriginalsFromLAN: true
                )
                let updated = result.updatedPhotos + result.updatedVideos
                var parts: [String] = []
                if result.linkedFromUSB > 0 { parts.append("直连 \(result.linkedFromUSB) 个原片") }
                if result.pulledFromLAN > 0 { parts.append("拉取 \(result.pulledFromLAN) 个缺失原片") }
                if updated > 0 { parts.append("同步 \(updated) 项改动") }
                if !parts.isEmpty || isExplicitPull {
                    let detail = parts.isEmpty ? "已是最新一致" : parts.joined(separator: "、")
                    showToast("已切换并统一「\(pack.projectName)」：\(detail)")
                }
                return
            } catch {
                // Fall through to creating a new local album if opening failed
            }
        }

        // Unknown albumSyncID: automatically create a full local album, pull all missing originals, and apply ratings/grades.
        let parentDirectory = defaultNewProjectParentDirectory()
        let rawName = pack.projectName.trimmingCharacters(in: .whitespacesAndNewlines)
        let baseName = (rawName.isEmpty ? "Synced Album" : rawName)
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        let fm = FileManager.default
        var finalName = baseName
        var suffix = 2
        while fm.fileExists(atPath: parentDirectory.appendingPathComponent(finalName, isDirectory: true).path) {
            finalName = "\(baseName) (\(suffix))"
            suffix += 1
        }

        guard createNewProject(name: finalName, parentDirectory: parentDirectory) else {
            return
        }
        await catalogLoadTask?.value
        self.albumSyncID = targetSyncID
        self.linkedMobileProjectID = pack.projectID

        let result = await applyBidirectionalMergeFromMobilePack(
            pack,
            sourceDeviceName: peerName,
            sourcePlatform: resolvedPlatform,
            sourcePeerID: peerID,
            pullMissingOriginalsFromLAN: true
        )

        let workflowMode = pack.workflowMode.lowercased()
        if workflowMode == "video" && !videoWorkspace.videos.isEmpty {
            mediaMode = .video
        } else if !photos.isEmpty {
            mediaMode = .photo
        } else if !videoWorkspace.videos.isEmpty {
            mediaMode = .video
        }

        if mediaMode == .photo {
            if let first = photos.first(where: { !$0.settings.isDefault || $0.rating > 0 }) ?? photos.first {
                selectPhoto(first)
            }
        } else if let firstVideo = videoWorkspace.videos.first(where: { !$0.grade.isDefault || $0.rating > 0 }) ?? videoWorkspace.videos.first {
            videoWorkspace.activeVideoID = firstVideo.id
        }

        let mediaTotal = result.linkedFromUSB + result.pulledFromLAN
        let editTotal = result.updatedPhotos + result.updatedVideos
        showToast("已自动建立并统一相册「\(finalName)」：导入 \(mediaTotal) 个原片，应用 \(editTotal) 项评星与调色")
    }

    func rebuildPendingHandoffReport() {
        guard let pack = pendingHandoffPack else {
            pendingHandoffReport = nil
            return
        }
        pendingHandoffReport = buildHandoffReport(for: pack)
    }

    private func buildHandoffReport(for pack: VeyoHandoffPack) -> HandoffPreviewReport {
        let photoCandidates = photos.map { photo in
            HandoffCatalogCandidate(
                id: photo.id,
                filename: photo.filename,
                fileSizeBytes: photo.fileSizeBytes,
                isEdited: !photo.settings.isDefault || photo.rating > 0,
                editedAt: photo.editedAt
            )
        }
        let videoCandidates = videoWorkspace.videos.map { video in
            HandoffCatalogCandidate(
                id: video.id,
                filename: video.filename,
                fileSizeBytes: video.fileSizeBytes ?? video.metadata?.fileSizeBytes,
                isEdited: !video.grade.isDefault || video.rating > 0,
                editedAt: video.editedAt
            )
        }
        return VeyoHandoffMatcher.preview(
            pack: pack,
            photos: photoCandidates,
            videos: videoCandidates
        )
    }

    func defaultNewProjectParentDirectory() -> URL {
        let fm = FileManager.default
        if let current = workspaceDirectory?.deletingLastPathComponent().standardizedFileURL {
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: current.path, isDirectory: &isDir), isDir.boolValue {
                return current
            }
        }
        if let firstRecent = recentProjects.first?.url.deletingLastPathComponent().standardizedFileURL {
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: firstRecent.path, isDirectory: &isDir), isDir.boolValue {
                return firstRecent
            }
        }
        if let pictures = fm.urls(for: .picturesDirectory, in: .userDomainMask).first {
            let veyoProjects = pictures.appendingPathComponent("Veyo Projects", isDirectory: true)
            if !fm.fileExists(atPath: veyoProjects.path) {
                try? fm.createDirectory(at: veyoProjects, withIntermediateDirectories: true)
            }
            return veyoProjects.standardizedFileURL
        }
        return fm.homeDirectoryForCurrentUser.appendingPathComponent("Desktop", isDirectory: true).standardizedFileURL
    }

    func scanExternalVolumesForPendingHandoff(additionalDirectories: [URL] = []) {
        guard let pack = pendingHandoffPack else { return }
        handoffVolumeScanTask?.cancel()
        isScanningHandoffVolumes = true
        let targetProjectID = pack.projectID
        handoffVolumeScanTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let result = await Task.detached(priority: .userInitiated) {
                Self.scanExternalVolumes(for: pack, additionalDirectories: additionalDirectories)
            }.value
            guard !Task.isCancelled, self.pendingHandoffPack?.projectID == targetProjectID else { return }
            self.handoffVolumeScanResult = result
            self.isScanningHandoffVolumes = false
        }
    }

    func pickAdditionalFolderForHandoffClone() {
        let panel = NSOpenPanel()
        panel.title = "选择包含原片的外接盘或本地文件夹"
        panel.prompt = "扫描匹配"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let folderURL = panel.url else { return }
        scanExternalVolumesForPendingHandoff(additionalDirectories: [folderURL])
    }

    func autoLinkUnmatchedHandoffFilesFromExternalVolumes() {
        guard let report = pendingHandoffReport, !report.unmatchedFilenames.isEmpty else { return }
        let unmatchedSet = Set(report.unmatchedFilenames.map { $0.lowercased() })
        guard let scanResult = handoffVolumeScanResult else {
            scanExternalVolumesForPendingHandoff()
            return
        }
        let urlsToLink = scanResult.matchedFileURLs.filter { unmatchedSet.contains($0.lastPathComponent.lowercased()) }
        guard !urlsToLink.isEmpty else {
            showToast("外接 U 盘中未找到可补齐的未匹配原片")
            return
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            let added = await self.importURLsAsync(urlsToLink, suppressToast: true)
            self.rebuildPendingHandoffReport()
            let total = added.addedPhotos + added.addedVideos
            if total > 0 {
                self.showToast("已从外接盘自动 Link \(total) 个原片文件")
            } else {
                self.showToast("外接盘原片已在当前相册中")
            }
        }
    }

    func cloneMobileProjectToMac(
        projectName: String,
        parentDirectory: URL,
        matchedMediaURLs: [URL],
        pullMissingFromLAN: Bool
    ) {
        guard let pack = pendingHandoffPack, !isCloningHandoffProject else { return }
        let rawName = projectName.trimmingCharacters(in: .whitespacesAndNewlines)
        let baseName = (rawName.isEmpty ? pack.projectName : rawName)
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")

        let fm = FileManager.default
        var finalName = baseName
        var suffix = 2
        while fm.fileExists(atPath: parentDirectory.appendingPathComponent(finalName, isDirectory: true).path) {
            finalName = "\(baseName) (\(suffix))"
            suffix += 1
        }

        isCloningHandoffProject = true
        handoffCloneProgressText = "正在创建 Mac 相册「\(finalName)」…"

        Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.isCloningHandoffProject = false
                self.handoffCloneProgressText = nil
            }

            guard self.createNewProject(name: finalName, parentDirectory: parentDirectory) else {
                return
            }
            await self.catalogLoadTask?.value

            if !matchedMediaURLs.isEmpty {
                self.handoffCloneProgressText = "正在零拷贝直连 \(matchedMediaURLs.count) 个外接盘原片…"
                _ = await self.importURLsAsync(matchedMediaURLs, suppressToast: true)
            }

            self.rebuildPendingHandoffReport()

            if pullMissingFromLAN,
               let report = self.pendingHandoffReport,
               !report.unmatchedFilenames.isEmpty,
               let workspaceDir = self.workspaceDirectory,
               let peerID = self.pendingHandoffSourcePeerID,
               let peer = self.lanSync.discoveredPeers.first(where: { $0.id == peerID }) {
                self.handoffCloneProgressText = "正在从 \(peer.name) 拉取 \(report.unmatchedFilenames.count) 个缺失原片…"
                let destDir = workspaceDir.appendingPathComponent("SyncedMedia", isDirectory: true)
                let savedURLs = await self.lanSync.pullOriginalMediaFiles(
                    from: peer,
                    projectID: pack.projectID,
                    albumSyncID: pack.effectiveAlbumSyncID,
                    filenames: report.unmatchedFilenames,
                    into: destDir
                )
                if !savedURLs.isEmpty {
                    _ = await self.importURLsAsync(savedURLs, suppressToast: true)
                    self.rebuildPendingHandoffReport()
                }
            }

            self.handoffCloneProgressText = "正在应用手机端评星与调色参数…"
            let workflowMode = pack.workflowMode.lowercased()
            self.applyPendingHandoffPack(policy: .overwriteAll, customToastTitle: "已一键克隆「\(finalName)」")

            if workflowMode == "video" && !self.videoWorkspace.videos.isEmpty {
                self.mediaMode = .video
            } else if !self.photos.isEmpty {
                self.mediaMode = .photo
            } else if !self.videoWorkspace.videos.isEmpty {
                self.mediaMode = .video
            }

            if self.mediaMode == .photo {
                if let firstEdited = self.photos.first(where: { !$0.settings.isDefault || $0.rating > 0 }) ?? self.photos.first {
                    self.selectPhoto(firstEdited)
                }
            } else if let firstVideo = self.videoWorkspace.videos.first(where: { !$0.grade.isDefault || $0.rating > 0 }) ?? self.videoWorkspace.videos.first {
                self.videoWorkspace.activeVideoID = firstVideo.id
            }
        }
    }

    nonisolated private static func scanExternalVolumes(
        for pack: VeyoHandoffPack,
        additionalDirectories: [URL]
    ) -> HandoffVolumeScanResult {
        let fm = FileManager.default
        let volumeKeys: [URLResourceKey] = [
            .volumeNameKey,
            .volumeIsInternalKey,
            .volumeIsRemovableKey,
            .volumeIsEjectableKey,
            .volumeIsLocalKey
        ]
        let mounted = fm.mountedVolumeURLs(includingResourceValuesForKeys: volumeKeys, options: [.skipHiddenVolumes]) ?? []

        var roots: [(url: URL, name: String)] = []
        var seenRootPaths = Set<String>()

        for volumeURL in mounted {
            let std = volumeURL.standardizedFileURL
            if std.path == "/" || std.path.hasPrefix("/System") { continue }
            let values = try? std.resourceValues(forKeys: Set(volumeKeys))
            let isLocal = values?.volumeIsLocal ?? true
            let isInternal = values?.volumeIsInternal ?? true
            let isRemovable = values?.volumeIsRemovable ?? false
            let isEjectable = values?.volumeIsEjectable ?? false
            guard isLocal && (!isInternal || isRemovable || isEjectable) else { continue }
            if seenRootPaths.insert(std.path).inserted {
                roots.append((std, values?.volumeName ?? std.lastPathComponent))
            }
        }

        for dir in additionalDirectories {
            let std = dir.standardizedFileURL
            if seenRootPaths.insert(std.path).inserted {
                roots.append((std, std.lastPathComponent))
            }
        }

        let scannedNames = roots.map(\.name)
        let targetNames = Set(pack.items.map { $0.filename.lowercased() })
        guard !roots.isEmpty, !targetNames.isEmpty else {
            return HandoffVolumeScanResult(
                scannedVolumeNames: scannedNames,
                matchedVolumeNames: [],
                matchedFileURLs: [],
                matchedCount: 0,
                totalCount: pack.items.count,
                missingFilenames: pack.items.map(\.filename)
            )
        }

        struct Candidate {
            let url: URL
            let rootName: String
            let rootPath: String
            let relativePathLower: String
            let filenameLower: String
            let fileSize: Int64?
        }

        let skippedDirNames: Set<String> = [
            ".Spotlight-V100",
            ".Trashes",
            ".fseventsd",
            ".TemporaryItems",
            ".DocumentRevisions-V100",
            "Backups.backupdb",
            "$RECYCLE.BIN",
            "System Volume Information"
        ]

        var candidatesByFilename: [String: [Candidate]] = [:]
        var hitCountByRoot: [String: Int] = [:]
        let fileKeys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .fileSizeKey]

        for root in roots {
            let rootPrefix = root.url.path.hasSuffix("/") ? root.url.path : root.url.path + "/"
            guard let enumerator = fm.enumerator(
                at: root.url,
                includingPropertiesForKeys: fileKeys,
                options: [.skipsHiddenFiles, .skipsPackageDescendants]
            ) else { continue }

            for case let fileURL as URL in enumerator {
                let name = fileURL.lastPathComponent
                if skippedDirNames.contains(name) {
                    enumerator.skipDescendants()
                    continue
                }
                let lowerName = name.lowercased()
                guard targetNames.contains(lowerName) else { continue }
                let values = try? fileURL.resourceValues(forKeys: Set(fileKeys))
                guard values?.isRegularFile == true else { continue }
                let std = fileURL.standardizedFileURL
                let relPath = std.path.hasPrefix(rootPrefix) ? String(std.path.dropFirst(rootPrefix.count)) : name
                let size = values?.fileSize.map { Int64($0) }
                let candidate = Candidate(
                    url: std,
                    rootName: root.name,
                    rootPath: root.url.path,
                    relativePathLower: relPath.lowercased(),
                    filenameLower: lowerName,
                    fileSize: size
                )
                candidatesByFilename[lowerName, default: []].append(candidate)
                hitCountByRoot[root.url.path, default: 0] += 1
            }
        }

        var matchedURLs: [URL] = []
        var seenMatchedPaths = Set<String>()
        var matchedRootNames = Set<String>()
        var missingFilenames: [String] = []
        var matchedCount = 0

        for item in pack.items {
            let lowerName = item.filename.lowercased()
            guard let candidates = candidatesByFilename[lowerName], !candidates.isEmpty else {
                missingFilenames.append(item.filename)
                continue
            }
            let normalizedRel = item.relativePath?
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                .lowercased()

            let best = candidates.max { lhs, rhs in
                func score(_ c: Candidate) -> (Int, Int, Int) {
                    let relMatch: Bool = {
                        guard let rel = normalizedRel, !rel.isEmpty else { return false }
                        return c.relativePathLower == rel || c.relativePathLower.hasSuffix("/" + rel)
                    }()
                    let sizeMatch: Bool = {
                        guard let expected = item.fileSizeBytes, let actual = c.fileSize else { return false }
                        return expected == actual
                    }()
                    let tier: Int
                    if relMatch && sizeMatch {
                        tier = 100
                    } else if relMatch {
                        tier = 80
                    } else if sizeMatch {
                        tier = 60
                    } else {
                        tier = 40
                    }
                    let affinity = hitCountByRoot[c.rootPath] ?? 0
                    return (tier, affinity, -c.url.path.count)
                }
                return score(lhs) < score(rhs)
            }

            if let chosen = best {
                matchedCount += 1
                matchedRootNames.insert(chosen.rootName)
                if seenMatchedPaths.insert(chosen.url.path).inserted {
                    matchedURLs.append(chosen.url)
                }
            } else {
                missingFilenames.append(item.filename)
            }
        }

        let orderedMatchedRoots = scannedNames.filter { matchedRootNames.contains($0) }
        return HandoffVolumeScanResult(
            scannedVolumeNames: scannedNames,
            matchedVolumeNames: orderedMatchedRoots,
            matchedFileURLs: matchedURLs,
            matchedCount: matchedCount,
            totalCount: pack.items.count,
            missingFilenames: missingFilenames
        )
    }

    func autoLinkUnmatchedHandoffFilesFromFolder() {
        guard let report = pendingHandoffReport, !report.unmatchedFilenames.isEmpty else { return }
        let panel = NSOpenPanel()
        panel.title = "选择包含原片的本地文件夹或 SD 卡进行自动 Link"
        panel.prompt = "扫描并自动 Link"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let folderURL = panel.url else { return }

        let targetNames = Set(report.unmatchedFilenames.map { $0.lowercased() })
        Task { @MainActor [weak self] in
            guard let self else { return }
            let matchedURLs: [URL] = await Task.detached(priority: .userInitiated) {
                Self.scanMatchingMediaFiles(in: folderURL, targetNames: targetNames)
            }.value

            guard !matchedURLs.isEmpty else {
                self.showToast("所选目录中未找到匹配的未导入原片")
                return
            }
            _ = await self.importURLsAsync(matchedURLs, suppressToast: true)
            self.rebuildPendingHandoffReport()
            self.showToast("已自动 Link \(matchedURLs.count) 个原片文件")
        }
    }

    nonisolated private static func scanMatchingMediaFiles(in folderURL: URL, targetNames: Set<String>) -> [URL] {
        var found: [URL] = []
        let keys: [URLResourceKey] = [.isRegularFileKey]
        if let enumerator = FileManager.default.enumerator(
            at: folderURL,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        ) {
            for case let fileURL as URL in enumerator {
                if targetNames.contains(fileURL.lastPathComponent.lowercased()) {
                    found.append(fileURL)
                }
            }
        }
        return found
    }

    func pullUnmatchedOriginalsFromLANPeer(starredOnly: Bool) {
        guard let pack = pendingHandoffPack,
              let report = pendingHandoffReport,
              let workspaceDir = workspaceDirectory,
              let peerID = pendingHandoffSourcePeerID,
              let peer = lanSync.discoveredPeers.first(where: { $0.id == peerID }) else {
            showToast("未连接到来源手机设备，请确认两台设备在同一 Wi-Fi 下")
            return
        }
        let unmatchedSet = Set(report.unmatchedFilenames.map { $0.lowercased() })
        let targetFilenames = pack.items.compactMap { item -> String? in
            guard unmatchedSet.contains(item.filename.lowercased()) else { return nil }
            if starredOnly && item.rating < 3 { return nil }
            return item.filename
        }
        guard !targetFilenames.isEmpty else {
            showToast(starredOnly ? "未匹配文件中没有 ≥3 星的精选素材" : "没有需要拉取的未匹配文件")
            return
        }

        let destDir = workspaceDir.appendingPathComponent("SyncedMedia", isDirectory: true)
        Task { @MainActor [weak self] in
            guard let self else { return }
            let savedURLs = await self.lanSync.pullOriginalMediaFiles(
                from: peer,
                projectID: pack.projectID,
                albumSyncID: pack.effectiveAlbumSyncID,
                filenames: targetFilenames,
                into: destDir
            )
            guard !savedURLs.isEmpty else {
                self.showToast("未能从手机拉取原片，请确认手机端 Veyo 处于前台")
                return
            }
            _ = await self.importURLsAsync(savedURLs, suppressToast: true)
            self.rebuildPendingHandoffReport()
            self.showToast("已从 \(peer.name) 拉取并 Link \(savedURLs.count) 个原片")
        }
    }

    func dismissHandoffImportSheet() {
        handoffVolumeScanTask?.cancel()
        handoffVolumeScanTask = nil
        isHandoffImportSheetPresented = false
        pendingHandoffReport = nil
        pendingHandoffPack = nil
        pendingHandoffSourcePeerID = nil
        pendingHandoffSourcePeerName = nil
        pendingHandoffSourcePlatform = nil
        isScanningHandoffVolumes = false
        handoffVolumeScanResult = nil
        isCloningHandoffProject = false
        handoffCloneProgressText = nil
    }

    private static func shouldIncomingWin(
        incomingItem: VeyoHandoffItem,
        incomingExportedAt: Date,
        localIsEdited: Bool,
        localEditedAt: Date?
    ) -> Bool {
        let incomingHasEdits = incomingItem.isEdited || incomingItem.rating > 0
        if !incomingHasEdits && localIsEdited {
            if let inDate = incomingItem.editedAt, let locDate = localEditedAt {
                return inDate.timeIntervalSince(locDate) > 0.5
            }
            return false
        }
        if !localIsEdited && incomingHasEdits {
            return true
        }
        if let inDate = incomingItem.editedAt, let locDate = localEditedAt {
            return inDate.timeIntervalSince(locDate) > 0.5
        }
        if incomingItem.editedAt != nil && localEditedAt == nil {
            return true
        }
        if incomingItem.editedAt == nil && localEditedAt != nil {
            return false
        }
        return incomingHasEdits && incomingExportedAt > (localEditedAt ?? .distantPast)
    }

    @discardableResult
    private func applyHandoffReport(
        _ report: HandoffPreviewReport,
        pack: VeyoHandoffPack?,
        policy: HandoffMergePolicy,
        sourceDeviceName: String? = nil,
        sourcePlatform: LANSyncPlatform? = nil,
        sourcePeerID: String? = nil
    ) -> (updatedPhotos: Int, updatedVideos: Int) {
        isApplyingRemoteSync = true
        lanSync.suppressAutoPush(for: 2.0)
        defer { isApplyingRemoteSync = false }
        var updatedPhotoCount = 0
        var updatedVideoCount = 0
        var activePhotoAffected = false
        var activeVideoAffected = false
        let resolvedPlatform = sourcePlatform ?? Self.inferredPlatform(fromSourceApp: pack?.sourceApp ?? report.sourceApp)
        let historyLabel = "Sync: \(sourceDeviceName ?? resolvedPlatform?.displayName ?? report.projectName)"

        let photosByID = Dictionary(uniqueKeysWithValues: photos.map { ($0.id, $0) })
        for match in report.matchedPhotos {
            guard let photo = photosByID[match.targetID] else { continue }
            if policy == .newestWins && VeyoHandoffMatcher.shouldSkipEchoItem(
                lastModifiedByDeviceID: match.item.lastModifiedByDeviceID,
                localDeviceID: lanSync.deviceID
            ) {
                continue
            }
            if policy == .fillUneditedOnly && match.isTargetEdited {
                continue
            }

            let hasExplicitRatingTs = match.item.ratingUpdatedAt != nil
            let hasExplicitGradeTs = match.item.gradeUpdatedAt != nil
            let isLegacyItem = !hasExplicitRatingTs && !hasExplicitGradeTs
            let mappedFromDefault = match.item.photoGrade.map { VeyoHandoffMapper.applyPhotoGrade($0, to: .default) }
            let incomingHasNonDefaultGrade = mappedFromDefault.map { !$0.isDefault } ?? false
            let incomingRatingAt = match.item.ratingUpdatedAt ?? (isLegacyItem && match.item.rating > 0 ? match.item.editedAt : nil)
            let incomingGradeAt = match.item.gradeUpdatedAt ?? (isLegacyItem && incomingHasNonDefaultGrade ? match.item.editedAt : nil)
            let incomingHasRating = hasExplicitRatingTs || match.item.rating > 0
            let incomingHasGrade = hasExplicitGradeTs || incomingHasNonDefaultGrade
            let localRatingAt = photo.ratingUpdatedAt ?? (photo.rating > 0 ? photo.editedAt : nil)
            let localGradeAt = photo.gradeUpdatedAt ?? (!photo.settings.isDefault ? photo.editedAt : nil)
            let localHasRating = photo.rating > 0 || photo.ratingUpdatedAt != nil
            let localHasGrade = !photo.settings.isDefault || photo.gradeUpdatedAt != nil

            let shouldApplyRating: Bool
            let shouldApplyGrade: Bool
            switch policy {
            case .newestWins:
                shouldApplyRating = VeyoHandoffMatcher.shouldIncomingFieldWin(
                    incomingHasValue: incomingHasRating,
                    incomingUpdatedAt: incomingRatingAt,
                    localHasValue: localHasRating,
                    localUpdatedAt: localRatingAt
                )
                shouldApplyGrade = match.item.photoGrade != nil && VeyoHandoffMatcher.shouldIncomingFieldWin(
                    incomingHasValue: incomingHasGrade,
                    incomingUpdatedAt: incomingGradeAt,
                    localHasValue: localHasGrade,
                    localUpdatedAt: localGradeAt
                )
            case .fillUneditedOnly:
                shouldApplyRating = match.item.rating > 0
                shouldApplyGrade = match.item.photoGrade != nil
            case .ratingsOnly:
                shouldApplyRating = match.item.rating > 0 || hasExplicitRatingTs
                shouldApplyGrade = false
            case .overwriteAll:
                shouldApplyRating = true
                shouldApplyGrade = match.item.photoGrade != nil
            }

            if !shouldApplyRating && !shouldApplyGrade {
                continue
            }

            var changed = false
            photo.suppressEditedAtTracking = true
            defer { photo.suppressEditedAtTracking = false }

            if shouldApplyRating && photo.rating != match.item.rating {
                photo.rating = match.item.rating
                photo.ratingUpdatedAt = incomingRatingAt ?? match.item.editedAt ?? report.exportedAt
                changed = true
            }
            if shouldApplyGrade, let mobileGrade = match.item.photoGrade {
                let mapped = VeyoHandoffMapper.applyPhotoGrade(mobileGrade, to: photo.settings)
                if mapped != photo.settings {
                    photo.settings = mapped
                    photo.recordHistory(label: historyLabel, newSettings: mapped)
                    photo.gradeUpdatedAt = incomingGradeAt ?? match.item.editedAt ?? report.exportedAt
                    changed = true
                }
            }
            if changed {
                photo.editedAt = [photo.editedAt, photo.ratingUpdatedAt, photo.gradeUpdatedAt].compactMap { $0 }.max()
                photo.lastModifiedByDeviceID = match.item.lastModifiedByDeviceID ?? sourcePeerID
                updatedPhotoCount += 1
                scheduleSidecarSave(for: photo)
                if photo.id == activePhotoID {
                    activePhotoAffected = true
                }
            }
        }

        let videosByID = Dictionary(uniqueKeysWithValues: videoWorkspace.videos.map { ($0.id, $0) })
        var updatedTimelineClips = videoWorkspace.timeline.v1Clips
        var timelineChanged = false

        for match in report.matchedVideos {
            guard let video = videosByID[match.targetID] else { continue }
            if policy == .newestWins && VeyoHandoffMatcher.shouldSkipEchoItem(
                lastModifiedByDeviceID: match.item.lastModifiedByDeviceID,
                localDeviceID: lanSync.deviceID
            ) {
                continue
            }
            if policy == .fillUneditedOnly && match.isTargetEdited {
                continue
            }

            let hasExplicitRatingTs = match.item.ratingUpdatedAt != nil
            let hasExplicitGradeTs = match.item.gradeUpdatedAt != nil
            let isLegacyItem = !hasExplicitRatingTs && !hasExplicitGradeTs
            let mappedGradeFromDefault = match.item.videoGrade.map { VeyoHandoffMapper.applyVideoGrade($0, to: .default) }
            let mappedRangeFromIncoming = match.item.videoGrade.map {
                VeyoHandoffMapper.makeVideoClipRange(
                    trimStartSeconds: $0.trimStartSeconds,
                    trimEndSeconds: $0.trimEndSeconds
                )
            }
            let incomingHasNonDefaultGrade = (mappedGradeFromDefault.map { !$0.isDefault } ?? false)
                || (mappedRangeFromIncoming.map { $0 != .full } ?? false)
            let incomingRatingAt = match.item.ratingUpdatedAt ?? (isLegacyItem && match.item.rating > 0 ? match.item.editedAt : nil)
            let incomingGradeAt = match.item.gradeUpdatedAt ?? (isLegacyItem && incomingHasNonDefaultGrade ? match.item.editedAt : nil)
            let incomingHasRating = hasExplicitRatingTs || match.item.rating > 0
            let incomingHasGrade = hasExplicitGradeTs || incomingHasNonDefaultGrade
            let localRatingAt = video.ratingUpdatedAt ?? (video.rating > 0 ? video.editedAt : nil)
            let localGradeAt = video.gradeUpdatedAt ?? ((!video.grade.isDefault || video.range != .full) ? video.editedAt : nil)
            let localHasRating = video.rating > 0 || video.ratingUpdatedAt != nil
            let localHasGrade = !video.grade.isDefault || video.range != .full || video.gradeUpdatedAt != nil

            let shouldApplyRating: Bool
            let shouldApplyGrade: Bool
            switch policy {
            case .newestWins:
                shouldApplyRating = VeyoHandoffMatcher.shouldIncomingFieldWin(
                    incomingHasValue: incomingHasRating,
                    incomingUpdatedAt: incomingRatingAt,
                    localHasValue: localHasRating,
                    localUpdatedAt: localRatingAt
                )
                shouldApplyGrade = match.item.videoGrade != nil && VeyoHandoffMatcher.shouldIncomingFieldWin(
                    incomingHasValue: incomingHasGrade,
                    incomingUpdatedAt: incomingGradeAt,
                    localHasValue: localHasGrade,
                    localUpdatedAt: localGradeAt
                )
            case .fillUneditedOnly:
                shouldApplyRating = match.item.rating > 0
                shouldApplyGrade = match.item.videoGrade != nil
            case .ratingsOnly:
                shouldApplyRating = match.item.rating > 0 || hasExplicitRatingTs
                shouldApplyGrade = false
            case .overwriteAll:
                shouldApplyRating = true
                shouldApplyGrade = match.item.videoGrade != nil
            }

            if !shouldApplyRating && !shouldApplyGrade {
                continue
            }

            var changed = false
            video.suppressEditedAtTracking = true
            defer { video.suppressEditedAtTracking = false }

            if shouldApplyRating && video.rating != match.item.rating {
                video.rating = match.item.rating
                video.ratingUpdatedAt = incomingRatingAt ?? match.item.editedAt ?? report.exportedAt
                changed = true
            }
            if shouldApplyGrade, let mobileGrade = match.item.videoGrade {
                var gradeChanged = false
                let mappedGrade = VeyoHandoffMapper.applyVideoGrade(mobileGrade, to: video.grade)
                if mappedGrade != video.grade {
                    video.grade = mappedGrade
                    gradeChanged = true
                    for idx in updatedTimelineClips.indices where updatedTimelineClips[idx].sourceVideoID == video.id {
                        updatedTimelineClips[idx].grade = mappedGrade
                        timelineChanged = true
                    }
                }
                let mappedRange = VeyoHandoffMapper.makeVideoClipRange(
                    trimStartSeconds: mobileGrade.trimStartSeconds,
                    trimEndSeconds: mobileGrade.trimEndSeconds
                )
                if mappedRange != video.range {
                    video.range = mappedRange
                    gradeChanged = true
                }
                if gradeChanged {
                    video.gradeUpdatedAt = incomingGradeAt ?? match.item.editedAt ?? report.exportedAt
                    changed = true
                }
            }
            if changed {
                video.editedAt = [video.editedAt, video.ratingUpdatedAt, video.gradeUpdatedAt].compactMap { $0 }.max()
                video.lastModifiedByDeviceID = match.item.lastModifiedByDeviceID ?? sourcePeerID
                updatedVideoCount += 1
                if video.id == videoWorkspace.activeVideoID {
                    activeVideoAffected = true
                }
            }
        }

        if timelineChanged {
            videoWorkspace.timeline.v1Clips = updatedTimelineClips
        }

        if let pack {
            self.albumSyncID = pack.effectiveAlbumSyncID
            self.linkedMobileProjectID = pack.projectID
        }

        if updatedPhotoCount > 0 || updatedVideoCount > 0 {
            objectWillChange.send()
            videoWorkspace.objectWillChange.send()
            scheduleCatalogSave()
            if activePhotoAffected && activeModule == .develop && mediaMode == .photo {
                scheduleRender(immediatePreview: true)
            }
            if activeVideoAffected && activeModule == .develop && mediaMode == .video,
               let activeVideo = videoWorkspace.activeVideo {
                videoWorkspace.updateActiveGrade(activeVideo.grade)
            }
        }

        if report.matchedPhotos.count + report.matchedVideos.count > 0 || sourceDeviceName != nil {
            self.lastMobileHandoff = MobileHandoffRecord(
                projectName: report.projectName,
                importedAt: Date(),
                matchedPhotoCount: report.matchedPhotos.count,
                matchedVideoCount: report.matchedVideos.count,
                updatedPhotoCount: updatedPhotoCount,
                updatedVideoCount: updatedVideoCount,
                unmatchedCount: report.unmatchedFilenames.count + report.ambiguousFilenames.count,
                policyRawValue: policy.rawValue,
                sourceDeviceName: sourceDeviceName,
                sourcePlatform: resolvedPlatform
            )
            scheduleCatalogSave()
            syncCurrentWorkspaceToRecentProjects()
        }

        return (updatedPhotoCount, updatedVideoCount)
    }

    func applyBidirectionalMergeFromMobilePack(
        _ pack: VeyoHandoffPack,
        sourceDeviceName: String? = nil,
        sourcePlatform: LANSyncPlatform? = nil,
        sourcePeerID: String? = nil,
        pullMissingOriginalsFromLAN: Bool = false
    ) async -> (linkedFromUSB: Int, pulledFromLAN: Int, updatedPhotos: Int, updatedVideos: Int) {
        guard hasValidWorkspaceDirectory else { return (0, 0, 0, 0) }
        await catalogLoadTask?.value

        var report = buildHandoffReport(for: pack)
        var linkedFromUSB = 0
        var pulledFromLAN = 0

        if !report.unmatchedFilenames.isEmpty {
            let unmatchedSet = Set(report.unmatchedFilenames.map { $0.lowercased() })
            let scanResult = await Task.detached(priority: .userInitiated) {
                Self.scanExternalVolumes(for: pack, additionalDirectories: [])
            }.value
            let urlsToLink = scanResult.matchedFileURLs.filter { unmatchedSet.contains($0.lastPathComponent.lowercased()) }
            if !urlsToLink.isEmpty {
                let added = await importURLsAsync(urlsToLink, suppressToast: true)
                linkedFromUSB = added.addedPhotos + added.addedVideos
                report = buildHandoffReport(for: pack)
            }
        }

        if pullMissingOriginalsFromLAN,
           !report.unmatchedFilenames.isEmpty,
           let workspaceDir = workspaceDirectory,
           let peerID = sourcePeerID,
           let peer = lanSync.discoveredPeers.first(where: { $0.id == peerID }) {
            let destDir = workspaceDir.appendingPathComponent("SyncedMedia", isDirectory: true)
            let savedURLs = await lanSync.pullOriginalMediaFiles(
                from: peer,
                projectID: pack.projectID,
                albumSyncID: pack.effectiveAlbumSyncID,
                filenames: report.unmatchedFilenames,
                into: destDir
            )
            if !savedURLs.isEmpty {
                let added = await importURLsAsync(savedURLs, suppressToast: true)
                pulledFromLAN = added.addedPhotos + added.addedVideos
                report = buildHandoffReport(for: pack)
            }
        }

        let applied = applyHandoffReport(
            report,
            pack: pack,
            policy: .newestWins,
            sourceDeviceName: sourceDeviceName,
            sourcePlatform: sourcePlatform ?? Self.inferredPlatform(fromSourceApp: pack.sourceApp),
            sourcePeerID: sourcePeerID
        )
        self.albumSyncID = pack.effectiveAlbumSyncID
        self.linkedMobileProjectID = pack.projectID
        self.lastBidirectionalSyncAt = Date()
        scheduleCatalogSave()
        return (linkedFromUSB, pulledFromLAN, applied.updatedPhotos, applied.updatedVideos)
    }

    func applyPendingHandoffPack(policy: HandoffMergePolicy, customToastTitle: String? = nil) {
        guard let report = pendingHandoffReport else {
            dismissHandoffImportSheet()
            return
        }
        let pack = pendingHandoffPack
        let sourcePeerName = pendingHandoffSourcePeerName
        let sourcePlatform = pendingHandoffSourcePlatform ?? Self.inferredPlatform(fromSourceApp: pack?.sourceApp)
        let applied = applyHandoffReport(
            report,
            pack: pack,
            policy: policy,
            sourceDeviceName: sourcePeerName,
            sourcePlatform: sourcePlatform
        )
        let updatedPhotoCount = applied.updatedPhotos
        let updatedVideoCount = applied.updatedVideos

        dismissHandoffImportSheet()

        if let customToastTitle {
            var parts: [String] = []
            if report.matchedPhotos.count > 0 { parts.append("\(report.matchedPhotos.count) 张照片") }
            if report.matchedVideos.count > 0 { parts.append("\(report.matchedVideos.count) 段视频") }
            if parts.isEmpty {
                showToast(customToastTitle)
            } else {
                let editNote = (updatedPhotoCount + updatedVideoCount) > 0
                    ? "（含 \(updatedPhotoCount + updatedVideoCount) 项调色/星标）"
                    : ""
                showToast("\(customToastTitle)：直连 \(parts.joined(separator: "、"))\(editNote)")
            }
        } else if updatedPhotoCount == 0 && updatedVideoCount == 0 {
            showToast("没有需要更新的素材（已跳过已编辑或参数一致的文件）")
        } else {
            var parts: [String] = []
            if updatedPhotoCount > 0 { parts.append("\(updatedPhotoCount) 张照片") }
            if updatedVideoCount > 0 { parts.append("\(updatedVideoCount) 段视频") }
            let sourceLabel: String
            if let sourcePeerName {
                sourceLabel = "来自 \(sourcePeerName)"
            } else if let sourcePlatform {
                sourceLabel = "来自 \(sourcePlatform.displayName)"
            } else {
                sourceLabel = "已导入接力包"
            }
            showToast("\(sourceLabel)：更新 \(parts.joined(separator: "、"))")
        }
    }

    func importURLs(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        let handoffURLs = urls.filter { $0.pathExtension.lowercased() == VeyoHandoffPack.fileExtension }
        let nonHandoffURLs = urls.filter { $0.pathExtension.lowercased() != VeyoHandoffPack.fileExtension }
        if let firstPack = handoffURLs.first {
            openHandoffPack(from: firstPack)
        }
        guard !nonHandoffURLs.isEmpty else { return }
        let urls = nonHandoffURLs
        if !hasValidWorkspaceDirectory {
            workspaceDirectory = nil
            SidecarStore.storageDirectory = nil
            pendingOpenImportPanel = false
            pendingImportURLs = urls
            isWorkspaceSetupPresented = true
            return
        }
        Task {
            _ = await importURLsAsync(urls, suppressToast: false)
        }
    }

    @discardableResult
    func importURLsAsync(_ urls: [URL], suppressToast: Bool = false) async -> (addedPhotos: Int, addedVideos: Int) {
        guard !urls.isEmpty, hasValidWorkspaceDirectory else { return (0, 0) }
        isImporting = true
        defer { isImporting = false }

        await catalogLoadTask?.value

            let discovered: (
                photos: [(url: URL, bookmark: Data?, fileSizeBytes: Int64?, fileTimestamp: Date?)],
                videos: [(url: URL, bookmark: Data?, fileSizeBytes: Int64?)]
            ) = await Task.detached(priority: .userInitiated) {
                let partitioned = Self.discoverSupportedFiles(from: urls)
                let photoEntries = partitioned.photos.map { fileURL in
                    let standardized = fileURL.standardizedFileURL
                    return (
                        standardized,
                        CatalogStore.createBookmark(for: standardized),
                        MediaRelinkEngine.fileSize(at: standardized),
                        PhotoSortEngine.probeFileTimestamp(at: standardized)
                    )
                }
                let videoEntries = partitioned.videos.map { fileURL in
                    let standardized = fileURL.standardizedFileURL
                    return (
                        standardized,
                        CatalogStore.createBookmark(for: standardized),
                        MediaRelinkEngine.fileSize(at: standardized)
                    )
                }
                return (photoEntries, videoEntries)
            }.value

            var existingByPath: [String: PhotoItem] = [:]
            for item in photos {
                existingByPath[item.url.standardizedFileURL.path] = item
            }

            var newlyAddedPhotos: [PhotoItem] = []
            var relinkedPhotos: [PhotoItem] = []
            var skippedPhotoDuplicates = 0
            var seenBatchPhotoPaths = Set<String>()

            for entry in discovered.photos {
                let path = entry.url.path
                guard !seenBatchPhotoPaths.contains(path) else { continue }
                seenBatchPhotoPaths.insert(path)

                if let existing = existingByPath[path] {
                    if existing.isMissing {
                        existing.updateOriginalLocation(
                            url: entry.url,
                            bookmarkData: entry.bookmark ?? existing.bookmarkData,
                            securityScopedURL: nil,
                            fileSizeBytes: entry.fileSizeBytes,
                            fileTimestamp: entry.fileTimestamp
                        )
                        relinkedPhotos.append(existing)
                    } else {
                        skippedPhotoDuplicates += 1
                    }
                } else {
                    let item = PhotoItem(
                        url: entry.url,
                        bookmarkData: entry.bookmark,
                        fileSizeBytes: entry.fileSizeBytes,
                        importedAt: Date(),
                        fileTimestamp: entry.fileTimestamp
                    )
                    newlyAddedPhotos.append(item)
                    existingByPath[path] = item
                }
            }

            if !relinkedPhotos.isEmpty {
                objectWillChange.send()
                for photo in relinkedPhotos {
                    scheduleSidecarSave(for: photo)
                }
            }

            if !newlyAddedPhotos.isEmpty {
                photos.append(contentsOf: newlyAddedPhotos)
                if activePhotoID == nil, let first = filteredPhotos.first ?? newlyAddedPhotos.first {
                    activePhotoID = first.id
                    selectedPhotoIDs = [first.id]
                }
            }

            let itemsToLoad = newlyAddedPhotos + relinkedPhotos
            if !itemsToLoad.isEmpty {
                scheduleCatalogSave()
                loadItemsInBackground(itemsToLoad)
            }

            let videoImportResult = videoWorkspace.importVideoEntries(
                discovered.videos,
                workspaceDir: workspaceDirectory
            )

            let importedAnyPhotos = !newlyAddedPhotos.isEmpty || !relinkedPhotos.isEmpty
            let importedAnyVideos = !videoImportResult.added.isEmpty || !videoImportResult.relinked.isEmpty
            if importedAnyVideos && !importedAnyPhotos && mediaMode == .photo {
                setMediaMode(.video)
            } else if importedAnyPhotos && !importedAnyVideos && mediaMode == .video {
                setMediaMode(.photo)
            }

            let totalSkipped = skippedPhotoDuplicates + videoImportResult.skippedDuplicates
            var summaryParts: [String] = []
            if !newlyAddedPhotos.isEmpty {
                summaryParts.append("\(newlyAddedPhotos.count) photo\(newlyAddedPhotos.count == 1 ? "" : "s")")
            }
            if !videoImportResult.added.isEmpty {
                summaryParts.append("\(videoImportResult.added.count) clip\(videoImportResult.added.count == 1 ? "" : "s")")
            }

        if !suppressToast {
            if !summaryParts.isEmpty {
                let dupNote = totalSkipped > 0 ? " (\(totalSkipped) duplicate skipped)" : ""
                showToast("Imported \(summaryParts.joined(separator: ", "))\(dupNote)")
            } else if !relinkedPhotos.isEmpty || !videoImportResult.relinked.isEmpty {
                var relinkParts: [String] = []
                if !relinkedPhotos.isEmpty {
                    relinkParts.append("\(relinkedPhotos.count) photo\(relinkedPhotos.count == 1 ? "" : "s")")
                }
                if !videoImportResult.relinked.isEmpty {
                    relinkParts.append("\(videoImportResult.relinked.count) clip\(videoImportResult.relinked.count == 1 ? "" : "s")")
                }
                showToast("Relinked \(relinkParts.joined(separator: ", "))")
            } else if totalSkipped > 0 {
                showToast("Already in catalog (\(totalSkipped) skipped)")
            } else if discovered.photos.isEmpty && discovered.videos.isEmpty {
                showToast("No supported photo or video files found")
            }
        }

        return (newlyAddedPhotos.count, videoImportResult.added.count)
    }

    // MARK: - Auto-Reconnect & Batch Relink

    func revalidateMissingItems() {
        revalidationTask?.cancel()
        let loadTask = catalogLoadTask
        let activeWorkspace = workspaceDirectory

        revalidationTask = Task { [weak self] in
            if let loadTask {
                _ = await loadTask.value
            }
            guard let self, !Task.isCancelled, self.workspaceDirectory == activeWorkspace else { return }

            let missingPhotoDescriptors = self.photos.filter(\.isMissing).map { photo in
                MissingMediaDescriptor(
                    id: photo.id,
                    originalPath: photo.url.standardizedFileURL.path,
                    filename: photo.filename,
                    bookmarkData: photo.bookmarkData,
                    fileSizeBytes: photo.fileSizeBytes
                )
            }
            let missingVideoDescriptors = self.videoWorkspace.missingVideoDescriptors()

            guard !missingPhotoDescriptors.isEmpty || !missingVideoDescriptors.isEmpty else { return }

            let outcomes: (photos: RevalidationResult, videos: RevalidationResult) =
                await Task.detached(priority: .utility) {
                    let photoResult = MediaRelinkEngine.revalidateMissingItems(missingPhotoDescriptors)
                    let videoResult = MediaRelinkEngine.revalidateMissingItems(missingVideoDescriptors)
                    return (photoResult, videoResult)
                }.value

            guard !Task.isCancelled, self.workspaceDirectory == activeWorkspace else {
                outcomes.photos.releaseSecurityScopedResources()
                outcomes.videos.releaseSecurityScopedResources()
                return
            }

            var recoveredPhotos: [PhotoItem] = []
            for record in outcomes.photos.recovered {
                guard let photo = self.photos.first(where: { $0.id == record.id }) else {
                    record.securityScopedURL?.stopAccessingSecurityScopedResource()
                    continue
                }
                photo.updateOriginalLocation(
                    url: record.url,
                    bookmarkData: record.bookmarkData,
                    securityScopedURL: record.securityScopedURL,
                    fileSizeBytes: record.fileSizeBytes
                )
                self.scheduleSidecarSave(for: photo)
                recoveredPhotos.append(photo)
            }

            if !recoveredPhotos.isEmpty {
                self.loadItemsInBackground(recoveredPhotos)
                if self.activeModule == .develop,
                   self.mediaMode == .photo,
                   let activeID = self.activePhotoID,
                   recoveredPhotos.contains(where: { $0.id == activeID }),
                   let active = self.activePhoto {
                    self.fullQualityRenderedKey = nil
                    self.presentImmediateCachedPreviewIfAvailable(for: active)
                    self.scheduleRender(immediatePreview: true)
                }
            }

            let recoveredVideoCount = self.videoWorkspace.applyRecoveredVideos(
                outcomes.videos.recovered,
                workspaceDir: self.workspaceDirectory
            )

            let totalRecovered = recoveredPhotos.count + recoveredVideoCount
            let totalStaleRefreshed = outcomes.photos.staleBookmarkRefreshedCount + outcomes.videos.staleBookmarkRefreshedCount
            if totalRecovered > 0 {
                self.objectWillChange.send()
                self.scheduleCatalogSave()
                self.showToast("外接硬盘已连接：已自动恢复 \(totalRecovered) 个文件")
            } else if totalStaleRefreshed > 0 {
                self.scheduleCatalogSave()
            }
        }
    }

    func revalidateOnlineItemsAfterUnmount() {
        revalidationTask?.cancel()
        let loadTask = catalogLoadTask
        let activeWorkspace = workspaceDirectory

        revalidationTask = Task { [weak self] in
            if let loadTask {
                _ = await loadTask.value
            }
            guard let self, !Task.isCancelled, self.workspaceDirectory == activeWorkspace else { return }

            let onlinePhotoDescriptors = self.photos.filter { !$0.isMissing }.map { photo in
                MissingMediaDescriptor(
                    id: photo.id,
                    originalPath: photo.url.standardizedFileURL.path,
                    filename: photo.filename,
                    bookmarkData: photo.bookmarkData,
                    fileSizeBytes: photo.fileSizeBytes
                )
            }
            let onlineVideoDescriptors = self.videoWorkspace.onlineVideoDescriptors()
            guard !onlinePhotoDescriptors.isEmpty || !onlineVideoDescriptors.isEmpty else { return }

            let offlineIDs: (photos: Set<UUID>, videos: Set<UUID>) =
                await Task.detached(priority: .utility) {
                    let pOffline = Set(MediaRelinkEngine.revalidateOnlineItems(onlinePhotoDescriptors))
                    let vOffline = Set(MediaRelinkEngine.revalidateOnlineItems(onlineVideoDescriptors))
                    return (pOffline, vOffline)
                }.value

            guard !Task.isCancelled, self.workspaceDirectory == activeWorkspace else { return }

            var newlyMissingPhotos = 0
            for photo in self.photos where !photo.isMissing && offlineIDs.photos.contains(photo.id) {
                self.inFlightSourceLoads[photo.id]?.cancel()
                self.inFlightSourceLoads.removeValue(forKey: photo.id)
                self.removeFromLRUCaches(photoID: photo.id)
                photo.markMissing()
                newlyMissingPhotos += 1
            }

            if newlyMissingPhotos > 0,
               self.activeModule == .develop,
               self.mediaMode == .photo,
               let activeID = self.activePhotoID,
               offlineIDs.photos.contains(activeID) {
                self.cancelRenders()
                self.fullQualityRenderedKey = nil
                self.publishCanvasCIImage(nil)
                self.histogram = nil
            }

            let newlyMissingVideos = self.videoWorkspace.applyOfflineVideoIDs(offlineIDs.videos)
            let totalOffline = newlyMissingPhotos + newlyMissingVideos
            if totalOffline > 0 {
                self.objectWillChange.send()
                self.showToast("外接硬盘已断开：\(totalOffline) 个文件已标记为 Missing")
            }
        }
    }

    func presentBatchRelinkPanel(forMode mode: MediaMode? = nil) {
        let targetMode = mode ?? mediaMode
        let panel = NSOpenPanel()
        panel.title = targetMode == .video
            ? "Select Folder or Drive to Relink Missing Video Clips"
            : "Select Folder or Drive to Relink Missing Photos"
        panel.prompt = "Relink"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false

        guard panel.runModal() == .OK, let folderURL = panel.url else { return }
        let standardized = folderURL.standardizedFileURL
        switch targetMode {
        case .photo:
            relinkMissingItems(in: standardized)
        case .video:
            videoWorkspace.relinkMissingVideos(in: standardized)
        }
    }

    func relinkMissingItems(
        in searchRootURL: URL,
        prioritizedTargetID: UUID? = nil,
        prelinkedCount: Int = 0,
        prelinkedTotal: Int? = nil
    ) {
        relinkTask?.cancel()
        var descriptors = photos.filter(\.isMissing).map { photo in
            MissingMediaDescriptor(
                id: photo.id,
                originalPath: photo.url.standardizedFileURL.path,
                filename: photo.filename,
                bookmarkData: photo.bookmarkData,
                fileSizeBytes: photo.fileSizeBytes
            )
        }
        if let prioritizedTargetID,
           let idx = descriptors.firstIndex(where: { $0.id == prioritizedTargetID }),
           idx > 0 {
            let preferred = descriptors.remove(at: idx)
            descriptors.insert(preferred, at: 0)
        }

        let totalCount = prelinkedTotal ?? (prelinkedCount + descriptors.count)
        guard !descriptors.isEmpty else {
            if prelinkedCount > 0 {
                showToast("已重新匹配 \(prelinkedCount)/\(totalCount) 个文件")
            }
            return
        }

        let onlinePaths = Set(photos.filter { !$0.isMissing }.map { $0.url.standardizedFileURL.path })
        let activeWorkspace = workspaceDirectory
        isRelinkingMissingMedia = true

        relinkTask = Task { [weak self] in
            defer {
                self?.isRelinkingMissingMedia = false
            }

            let result = await Task.detached(priority: .userInitiated) {
                MediaRelinkEngine.relinkMissingItems(
                    descriptors,
                    in: searchRootURL,
                    allowedExtensions: SupportedFormats.allExtensions,
                    excludedExistingPaths: onlinePaths
                )
            }.value

            guard let self, !Task.isCancelled, self.workspaceDirectory == activeWorkspace else {
                result.releaseSecurityScopedResources()
                return
            }

            var matchedPhotos: [PhotoItem] = []
            for match in result.matches {
                guard let photo = self.photos.first(where: { $0.id == match.id }) else {
                    match.securityScopedURL?.stopAccessingSecurityScopedResource()
                    continue
                }
                photo.updateOriginalLocation(
                    url: match.matchedURL,
                    bookmarkData: match.bookmarkData,
                    securityScopedURL: match.securityScopedURL,
                    fileSizeBytes: match.fileSizeBytes
                )
                self.scheduleSidecarSave(for: photo)
                matchedPhotos.append(photo)
            }

            if !matchedPhotos.isEmpty {
                self.objectWillChange.send()
                self.scheduleCatalogSave()
                self.loadItemsInBackground(matchedPhotos)
                if self.activeModule == .develop,
                   self.mediaMode == .photo,
                   let activeID = self.activePhotoID,
                   matchedPhotos.contains(where: { $0.id == activeID }),
                   let active = self.activePhoto {
                    self.fullQualityRenderedKey = nil
                    self.presentImmediateCachedPreviewIfAvailable(for: active)
                    self.scheduleRender(immediatePreview: true)
                }
            }

            let combinedCount = prelinkedCount + matchedPhotos.count
            if combinedCount > 0 {
                self.showToast("已重新匹配 \(combinedCount)/\(totalCount) 个文件")
            } else {
                self.showToast("未在所选目录中找到匹配的丢失文件 (0/\(totalCount))")
            }
        }
    }

    func relocateMissingPhoto(_ item: PhotoItem) {
        let panel = NSOpenPanel()
        panel.title = "Relink Media \"\(item.filename)\""
        panel.prompt = "Relink"
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false

        guard panel.runModal() == .OK, let selectedURL = panel.url else { return }
        let standardized = selectedURL.standardizedFileURL
        let itemID = item.id
        let activeWorkspace = workspaceDirectory
        let totalMissingBefore = max(1, missingPhotoCount)

        relinkTask?.cancel()
        isRelinkingMissingMedia = true

        relinkTask = Task { [weak self] in
            let inspection: (isDirectory: Bool, isSupported: Bool, bookmark: Data?, scopedURL: URL?, sizeBytes: Int64?, fileTimestamp: Date?) =
                await Task.detached(priority: .userInitiated) {
                    let isDir = (try? standardized.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                    if isDir {
                        return (true, true, nil, nil, nil, nil)
                    }
                    guard SupportedFormats.isSupported(standardized) else {
                        return (false, false, nil, nil, nil, nil)
                    }
                    let bookmark = CatalogStore.createBookmark(for: standardized)
                    var scopedURL: URL?
                    if let bookmark,
                       let resolved = CatalogStore.resolveBookmark(bookmark),
                       resolved.isSecurityScoped,
                       resolved.url.startAccessingSecurityScopedResource() {
                        scopedURL = resolved.url
                    }
                    let sizeBytes = MediaRelinkEngine.fileSize(at: standardized)
                    let fileTimestamp = PhotoSortEngine.probeFileTimestamp(at: standardized)
                    return (false, true, bookmark, scopedURL, sizeBytes, fileTimestamp)
                }.value

            guard let self, !Task.isCancelled, self.workspaceDirectory == activeWorkspace else {
                inspection.scopedURL?.stopAccessingSecurityScopedResource()
                self?.isRelinkingMissingMedia = false
                return
            }

            if inspection.isDirectory {
                self.isRelinkingMissingMedia = false
                self.relinkMissingItems(in: standardized, prioritizedTargetID: itemID)
                return
            }

            guard inspection.isSupported else {
                inspection.scopedURL?.stopAccessingSecurityScopedResource()
                self.isRelinkingMissingMedia = false
                self.showToast("Unsupported image format: \(standardized.pathExtension)")
                return
            }

            guard let targetPhoto = self.photos.first(where: { $0.id == itemID }) else {
                inspection.scopedURL?.stopAccessingSecurityScopedResource()
                self.isRelinkingMissingMedia = false
                return
            }

            targetPhoto.updateOriginalLocation(
                url: standardized,
                bookmarkData: inspection.bookmark ?? targetPhoto.bookmarkData,
                securityScopedURL: inspection.scopedURL,
                fileSizeBytes: inspection.sizeBytes,
                fileTimestamp: inspection.fileTimestamp
            )
            self.objectWillChange.send()
            self.scheduleSidecarSave(for: targetPhoto)
            self.loadItemsInBackground([targetPhoto])
            if targetPhoto.id == self.activePhotoID && self.activeModule == .develop {
                self.fullQualityRenderedKey = nil
                self.presentImmediateCachedPreviewIfAvailable(for: targetPhoto)
                self.scheduleRender(immediatePreview: true)
            }

            if self.missingPhotoCount > 0 {
                let parentDir = standardized.deletingLastPathComponent()
                self.isRelinkingMissingMedia = false
                self.relinkMissingItems(
                    in: parentDir,
                    prelinkedCount: 1,
                    prelinkedTotal: totalMissingBefore
                )
            } else {
                self.isRelinkingMissingMedia = false
                self.showToast("已重新匹配 1/\(totalMissingBefore) 个文件")
            }
        }
    }

    private nonisolated static func discoverSupportedFiles(from inputURLs: [URL]) -> (photos: [URL], videos: [URL]) {
        let fm = FileManager.default
        var photoResults: [URL] = []
        var videoResults: [URL] = []

        func appendIfSupported(_ fileURL: URL) {
            if SupportedFormats.isSupported(fileURL) {
                photoResults.append(fileURL)
            } else if VideoSupportedFormats.isSupportedVideo(fileURL) {
                videoResults.append(fileURL)
            }
        }

        for url in inputURLs {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { continue }
            if isDir.boolValue {
                if let enumerator = fm.enumerator(
                    at: url,
                    includingPropertiesForKeys: [.isRegularFileKey, .isHiddenKey],
                    options: [.skipsHiddenFiles, .skipsPackageDescendants]
                ) {
                    for case let fileURL as URL in enumerator {
                        appendIfSupported(fileURL)
                    }
                }
            } else {
                appendIfSupported(url)
            }
        }

        let sortByName: (URL, URL) -> Bool = {
            $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
        }
        return (photoResults.sorted(by: sortByName), videoResults.sorted(by: sortByName))
    }

    private func loadItemsInBackground(_ items: [PhotoItem]) {
        loadingQueueTask = Task { [weak self] in
            guard let self else { return }
            let didMutate = await withTaskGroup(of: Bool.self) { group in
                var iterator = items.makeIterator()
                let maxConcurrent = 3

                for _ in 0..<maxConcurrent {
                    guard !Task.isCancelled, let next = iterator.next() else { break }
                    group.addTask { [weak self] in
                        guard let self else { return false }
                        return await self.loadSingleItemMetadataAndThumbnail(next)
                    }
                }

                var anyMutated = false
                while let mutated = await group.next() {
                    if mutated { anyMutated = true }
                    if !Task.isCancelled, let next = iterator.next() {
                        group.addTask { [weak self] in
                            guard let self else { return false }
                            return await self.loadSingleItemMetadataAndThumbnail(next)
                        }
                    }
                }
                return anyMutated
            }

            if didMutate && !Task.isCancelled {
                self.scheduleCatalogSave()
            }
        }
    }

    private func loadSingleItemMetadataAndThumbnail(_ item: PhotoItem) async -> Bool {
        if Task.isCancelled { return false }
        let url = item.url
        let photoID = item.id
        let workspaceDir = workspaceDirectory
        let existingThumb = item.thumbnail
        var didMutateCatalog = false

        let needsFileSize = (item.fileSizeBytes == nil)
        let needsFileTimestamp = (item.fileTimestamp == nil)

        let diskCheck: (thumb: CGImage?, fileExists: Bool, sizeBytes: Int64?, fileTimestamp: Date?) =
            await Task.detached(priority: .userInitiated) {
                let thumb: CGImage? = if existingThumb == nil, let workspaceDir {
                    CatalogStore.loadThumbnail(for: photoID, in: workspaceDir)
                } else {
                    existingThumb
                }
                let exists = FileManager.default.fileExists(atPath: url.path)
                let sizeBytes: Int64? = (exists && needsFileSize) ? MediaRelinkEngine.fileSize(at: url) : nil
                let fileTimestamp: Date? = (exists && needsFileTimestamp) ? PhotoSortEngine.probeFileTimestamp(at: url) : nil
                return (thumb, exists, sizeBytes, fileTimestamp)
            }.value

        if Task.isCancelled { return false }

        let diskThumb = diskCheck.thumb
        if item.thumbnail == nil, let diskThumb {
            item.thumbnail = diskThumb
            enqueuePreliminarySceneTag(for: photoID, thumbnail: diskThumb)
            if item.id == activePhotoID && activeModule == .develop && !hasRenderedCanvas {
                presentImmediateCachedPreviewIfAvailable(for: item)
            }
        }

        let fileExists = diskCheck.fileExists
        guard fileExists else {
            if !item.isMissing {
                item.markMissing()
                objectWillChange.send()
                didMutateCatalog = true
            } else {
                item.source = nil
                item.pipeline = nil
                item.loadError = nil
            }
            return didMutateCatalog
        }

        if item.isMissing {
            item.isMissing = false
            objectWillChange.send()
            didMutateCatalog = true
        }
        if let sizeBytes = diskCheck.sizeBytes {
            item.fileSizeBytes = sizeBytes
            didMutateCatalog = true
        }
        if let fileTimestamp = diskCheck.fileTimestamp {
            item.fileTimestamp = fileTimestamp
            objectWillChange.send()
        }

        let needsThumbnailGeneration = (diskThumb == nil)
        let needsMetadata = (item.metadata == nil || item.metadata?.pixelWidth == 0 || item.metadata?.iso == nil)
        let isPristine = (item.history.count == 1 && item.settings.isDefault && item.rating == 0 && item.flag == .none)

        async let thumbTask: CGImage? = needsThumbnailGeneration
            ? ThumbnailService.thumbnail(for: url, maxPixelSize: 480)
            : diskThumb

        async let metadataAndSidecarTask: (PhotoMetadata?, SidecarDocument?) = Task.detached(priority: .utility) {
            if Task.isCancelled { return (nil, nil) }
            let meta = needsMetadata ? RawImageSource.extractLightweightMetadata(from: url) : nil
            let sidecar = isPristine ? SidecarStore.load(for: url) : nil
            return (meta, sidecar)
        }.value

        let thumb = await thumbTask
        let (meta, sidecar) = await metadataAndSidecarTask

        if Task.isCancelled { return didMutateCatalog }

        if let thumb {
            item.thumbnail = thumb
            enqueuePreliminarySceneTag(for: photoID, thumbnail: thumb)
            if item.id == activePhotoID && activeModule == .develop && !hasRenderedCanvas {
                presentImmediateCachedPreviewIfAvailable(for: item)
            }
            if needsThumbnailGeneration, let workspaceDir {
                Task.detached(priority: .utility) {
                    try? CatalogStore.saveThumbnail(thumb, for: photoID, in: workspaceDir)
                }
            }
        }

        if let sidecar, isPristine {
            let oldRating = item.rating
            item.applyLoadedSidecar(sidecar)
            if item.rating != oldRating {
                objectWillChange.send()
            }
            didMutateCatalog = true
        }
        if let meta {
            let captureDateChanged = (item.metadata?.captureDate != meta.captureDate)
            item.metadata = meta
            if captureDateChanged {
                objectWillChange.send()
            }
            didMutateCatalog = true
        }

        return didMutateCatalog
    }

    func ensureSourceLoaded(for item: PhotoItem) async -> EditPipeline? {
        if let pipeline = item.pipeline {
            return pipeline
        }
        if let existingTask = inFlightSourceLoads[item.id] {
            return await existingTask.value
        }

        let itemID = item.id
        let task = Task<EditPipeline?, Never> { [weak self, weak item] in
            guard let self, let item else { return nil }
            defer {
                self.inFlightSourceLoads.removeValue(forKey: itemID)
            }

            let url = item.url
            let result: (fileExists: Bool, source: RawImageSource?, sidecar: SidecarDocument?, error: String?) =
                await Task.detached(priority: .userInitiated) {
                    guard FileManager.default.fileExists(atPath: url.path) else {
                        return (false, nil, nil, nil)
                    }
                    let sidecar = SidecarStore.load(for: url)
                    do {
                        let src = try RawImageSource(url: url)
                        return (true, src, sidecar, nil)
                    } catch {
                        return (true, nil, sidecar, error.localizedDescription)
                    }
                }.value

            guard !Task.isCancelled else { return item.pipeline }

            guard result.fileExists else {
                item.isMissing = true
                item.source = nil
                item.pipeline = nil
                return nil
            }

            item.isMissing = false
            let isPristine = (item.history.count == 1 && item.settings.isDefault && item.rating == 0 && item.flag == .none)
            if let sidecar = result.sidecar, isPristine {
                item.applyLoadedSidecar(sidecar)
            }
            if let src = result.source {
                let captureDateChanged = (item.metadata?.captureDate != src.metadata.captureDate)
                item.source = src
                item.metadata = src.metadata
                if captureDateChanged {
                    objectWillChange.send()
                }
                let pipeline = EditPipeline(source: src)
                item.pipeline = pipeline
                item.loadError = nil
                self.scheduleCatalogSave()
                return pipeline
            } else {
                item.loadError = result.error ?? "Unable to decode photo"
                return nil
            }
        }

        inFlightSourceLoads[itemID] = task
        return await task.value
    }

    // MARK: - Selection & Navigation

    func selectPhoto(_ item: PhotoItem, commandDown: Bool = false, shiftDown: Bool = false) {
        MediaFilterEngine.applySelection(
            item: item,
            in: filteredPhotos,
            selectedIDs: &selectedPhotoIDs,
            activeID: &activePhotoID,
            commandDown: commandDown,
            shiftDown: shiftDown
        )

        onActivePhotoChanged()
    }

    func openInDevelop(_ item: PhotoItem) {
        if !selectedPhotoIDs.contains(item.id) {
            selectedPhotoIDs = [item.id]
        }
        let photoChanged = activePhotoID != item.id
        activePhotoID = item.id
        if activeModule == .develop && photoChanged {
            onActivePhotoChanged()
        } else {
            setModule(.develop)
        }
    }

    func setModule(_ module: AppModule) {
        guard activeModule != module else { return }
        activeModule = module

        if mediaMode == .video {
            if module == .develop {
                videoWorkspace.activateForDevelop()
            } else {
                isFullscreenPreview = false
                videoWorkspace.deactivateFromDevelop()
            }
            return
        }

        if module == .develop {
            cancelRenders()
            resetZoom()
            showBeforeAfter = false
            fullQualityRenderedKey = nil
            publishCanvasCIImage(nil)
            navigatorPreviewImage = nil
            histogram = nil
            if activePhotoID == nil, let first = filteredPhotos.first ?? sortedPhotos.first {
                activePhotoID = first.id
                selectedPhotoIDs = [first.id]
            }
            if let photo = activePhoto {
                presentImmediateCachedPreviewIfAvailable(for: photo)
            }
            scheduleRender(immediatePreview: true)
        } else {
            if isSmartEnhancePresented {
                cancelSmartEnhance()
            }
            isCropToolActive = false
            isLiquifyMode = false
            isToneCurveTATActive = false
            tatHoverNormalizedLuminance = nil
            isToneCurveEditorFocused = false
            isDetailLoupePickerActive = false
            showSharpeningMaskPreview = false
            isWhiteBalanceEyedropperActive = false
            whiteBalanceHoverSample = nil
            isPointColorEyedropperActive = false
            pointColorHoverSample = nil
            isPointColorEditorFocused = false
            visualizePointColorRange = false
            isOptionPreviewingPointColorRange = false
            isFullscreenPreview = false
            hoveredMaskID = nil
            showMaskOverlay = false
            publishCanvasCIImage(nil)
            navigatorPreviewImage = nil
            resetZoom()
            cancelRenders()
        }
    }

    func selectNextPhoto() {
        if let next = MediaFilterEngine.neighborItem(
            offset: 1,
            in: filteredPhotos,
            all: sortedPhotos,
            activeID: activePhotoID
        ) {
            selectPhoto(next)
        }
    }

    func selectPreviousPhoto() {
        if let prev = MediaFilterEngine.neighborItem(
            offset: -1,
            in: filteredPhotos,
            all: sortedPhotos,
            activeID: activePhotoID
        ) {
            selectPhoto(prev)
        }
    }

    var canSelectAllMedia: Bool {
        switch mediaMode {
        case .photo:
            let targets = (activeModule == .develop && filteredPhotos.isEmpty) ? sortedPhotos : filteredPhotos
            return !targets.isEmpty
        case .video:
            let targets = activeModule == .develop
                ? (videoWorkspace.filteredVideos.isEmpty ? videoWorkspace.videos : videoWorkspace.filteredVideos)
                : videoWorkspace.displayedVideos
            return !targets.isEmpty
        }
    }

    func selectAllPhotos() {
        let targets = (activeModule == .develop && filteredPhotos.isEmpty) ? sortedPhotos : filteredPhotos
        let previousActiveID = activePhotoID
        MediaFilterEngine.selectAll(
            in: targets,
            selectedIDs: &selectedPhotoIDs,
            activeID: &activePhotoID
        )
        if previousActiveID != activePhotoID {
            onActivePhotoChanged()
        }
    }

    func selectAllMedia() {
        switch mediaMode {
        case .photo:
            selectAllPhotos()
        case .video:
            videoWorkspace.selectAllVideos(inDevelop: activeModule == .develop)
        }
    }

    private func onActivePhotoChanged() {
        if isSmartEnhancePresented {
            cancelSmartEnhance()
        }
        dragBaselineSettings = nil
        isDraggingSlider = false
        cancelRenders()
        resetZoom()
        showBeforeAfter = false
        fullQualityRenderedKey = nil
        selectedToneCurvePointIndex = nil
        isToneCurveEditorFocused = false
        tatHoverNormalizedLuminance = nil
        isDetailLoupePickerActive = false
        showSharpeningMaskPreview = false
        isWhiteBalanceEyedropperActive = false
        whiteBalanceHoverSample = nil
        isPointColorEyedropperActive = false
        pointColorHoverSample = nil
        isPointColorEditorFocused = false
        visualizePointColorRange = false
        isOptionPreviewingPointColorRange = false
        selectedPointColorSwatchID = activePhoto?.settings.pointColorSwatches.first?.id
        detailLoupeFocusNormalized = CGPoint(x: 0.5, y: 0.5)
        detailLoupeImage = nil
        hoveredMaskID = nil
        showMaskOverlay = false
        maskBrushSettings.isActive = false
        isMaskBoxSelectActive = false
        activeBrushStroke = nil
        selectedMaskID = activePhoto?.settings.masks.first?.id
        liquifyAnchorTask?.cancel()
        liquifyAnchorTask = nil
        liquifyDetectedPhotoID = nil
        liquifyDetectedFaces = []
        liquifyDetectedBodies = []
        selectedLiquifyFaceID = activePhoto?.settings.liquify.faceAdjustments.first?.id
        selectedLiquifyBodyID = activePhoto?.settings.liquify.bodyAdjustments.first?.id
        isDetectingLiquifyAnchors = false
        liquifyStrokeRedoStack = []
        liquifyActiveStrokeBaseline = nil
        liquifyActiveStrokeIndex = nil
        if isLiquifyMode && activeModule == .develop {
            detectLiquifyAnchorsIfNeeded()
        }
        activePresetID = nil
        presetIntensity = 1.0
        presetBaselineSettings = nil
        sceneAnalysisTask?.cancel()
        sceneAnalysisTask = nil
        sceneAnalysisInFlightPhotoID = nil
        if activeModule == .develop {
            histogram = nil
            if let photo = activePhoto {
                presentImmediateCachedPreviewIfAvailable(for: photo)
                if sceneAnalysisCache[photo.id] == nil, let thumb = photo.thumbnail {
                    schedulePreliminaryActiveSceneAnalysis(for: photo.id, thumbnail: thumb)
                }
            } else {
                publishCanvasCIImage(nil)
                navigatorPreviewImage = nil
            }
            scheduleRender(immediatePreview: true)
        }
    }

    // MARK: - Lens Profiles

    func reloadLensProfiles(from directory: URL?) {
        LensProfileManager.shared.reload(from: directory)
        lensProfiles = LensProfileManager.shared.allProfiles
    }

    func activeLensProfileSummary(for photo: PhotoItem) -> String {
        guard photo.settings.lensCorrection else { return "Disabled" }
        let supportsBuiltInRAW = (photo.source?.mode == .nativeRAW) && (photo.source?.usesAppleCIRAW == true)
        guard let match = LensProfileManager.shared.resolveMatch(
            for: photo.metadata,
            preferredProfileID: photo.settings.lensProfileID,
            supportsBuiltInRAW: supportsBuiltInRAW,
            usingCustomProfiles: lensProfiles
        ) else {
            return photo.settings.lensProfileID == LensProfileManager.disabledProfileID
                ? "None"
                : "No Matching Profile"
        }

        if match.profile.source == .builtInRAW {
            return "Built-in RAW Profile"
        }
        let prefix = match.isAutoMatched ? "Auto: " : ""
        return "\(prefix)\(match.profile.displayName) (\(match.profile.source.badgeLabel))"
    }

    func importLensProfileViaPanel() {
        guard let dir = workspaceDirectory, hasValidWorkspaceDirectory else {
            showToast("Please select a \(BrandIdentity.displayName) Data folder first")
            return
        }

        let panel = NSOpenPanel()
        panel.title = "Import Adobe .lcp or Lensfun XML Profiles"
        panel.prompt = "Import"
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        var allowed: [UTType] = [.xml, .folder]
        if let lcpType = UTType(filenameExtension: "lcp") {
            allowed.insert(lcpType, at: 0)
        }
        panel.allowedContentTypes = allowed

        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }

        do {
            let count = try LensProfileManager.shared.importProfiles(from: panel.urls, into: dir)
            lensProfiles = LensProfileManager.shared.allProfiles
            if count > 0 {
                clearAllLRUCaches()
                fullQualityRenderedKey = nil
                if activeModule == .develop {
                    scheduleRender(immediatePreview: true)
                }
                showToast("Imported \(count) lens profile file\(count == 1 ? "" : "s")")
            } else {
                showToast("No valid .lcp or Lensfun XML profiles found")
            }
        } catch {
            showToast("Failed to import profile: \(error.localizedDescription)")
        }
    }

    // MARK: - Rating, Flag & Creator Quick Modes

    func toggleMaskingMode() {
        guard activeModule == .develop else { return }
        isMaskingMode.toggle()
        if isMaskingMode && areSidebarsHidden {
            areSidebarsHidden = false
        }
        if isMaskingMode {
            if let photo = activePhoto,
               selectedMaskID == nil || !photo.settings.masks.contains(where: { $0.id == selectedMaskID }) {
                selectedMaskID = photo.settings.masks.first?.id
            }
        }
    }

    func toggleMaskOverlay() {
        guard activeModule == .develop else { return }
        showMaskOverlay.toggle()
        if let photo = activePhoto, !photo.settings.masks.isEmpty {
            showToast(showMaskOverlay ? "Mask Overlay: On" : "Mask Overlay: Off")
        } else {
            showToast("Mask Overlay: \(showMaskOverlay ? "On" : "Off")")
        }
    }

    func createMask(kind: MaskKind) {
        guard activeModule == .develop, let photo = activePhoto, !photo.isMissing else {
            showToast("Select an online photo in Develop to create a mask")
            return
        }
        guard !isGeneratingMask else { return }

        let targetPhotoID = photo.id
        let workspaceDir = self.workspaceDirectory
        let existingCount = photo.settings.masks.filter { $0.kind == kind }.count
        let layerName = existingCount == 0 ? kind.defaultName : "\(kind.defaultName) \(existingCount + 1)"

        if kind == .objectBox {
            isMaskingMode = true
            if areSidebarsHidden { areSidebarsHidden = false }
            maskBrushSettings.isActive = false
            activeBrushStroke = nil
            isMaskBoxSelectActive = true
            showToast("在画布上拖拽框选要抠取的物体")
            return
        }

        if kind == .brush {
            isMaskingMode = true
            isMaskBoxSelectActive = false
            if areSidebarsHidden { areSidebarsHidden = false }

            let rawNative = effectiveNativeSize(for: photo) ?? renderedImageSize
            let nativeSize = (rawNative.width > 1 && rawNative.height > 1)
                ? rawNative
                : CGSize(width: 1400, height: 933)
            let dims = MaskBrushEngine.resolvedMaskDimensions(for: nativeSize)
            let maskID = UUID()
            let cacheKey = MaskStore.brushCacheKey(photoID: targetPhotoID, maskID: maskID)

            if let blankCG = MaskBrushEngine.createBlankMask(width: dims.width, height: dims.height) {
                MaskStore.updateMemoryMask(blankCG, forKey: cacheKey, in: workspaceDir)
                Task.detached(priority: .utility) {
                    try? MaskStore.saveMask(blankCG, forKey: cacheKey, in: workspaceDir)
                }
            }

            let layer = MaskLayer(
                id: maskID,
                name: layerName,
                kind: .brush,
                maskCacheKey: cacheKey,
                isEnabled: true,
                isInverted: false
            )
            photo.settings.masks.append(layer)
            photo.recordHistory(label: "Add Mask: \(layer.name)", newSettings: photo.settings)
            selectedMaskID = layer.id
            showMaskOverlay = true
            maskBrushSettings.isActive = true
            maskBrushSettings.mode = .add
            scheduleSidecarSave(for: photo)
            scheduleCatalogSave()
            objectWillChange.send()
            scheduleRender(immediatePreview: true)
            refreshDisplayOverlay()
            showToast("已创建画笔蒙版：在画布上涂抹")
            return
        }

        maskGenerationTask?.cancel()
        isGeneratingMask = true
        isMaskingMode = true
        if areSidebarsHidden { areSidebarsHidden = false }

        maskGenerationTask = Task { [weak self] in
            guard let self else { return }
            defer { self.isGeneratingMask = false }

            guard let pipeline = await self.ensureSourceLoaded(for: photo) else {
                self.showToast("Unable to load photo for mask generation")
                return
            }
            guard !Task.isCancelled else { return }

            let guideCG: CGImage? = await Task.detached(priority: .userInitiated) {
                if let uncroppedCI = try? pipeline.renderUncropped(.default, quality: .preview(maxPixelSize: 1600)),
                   let renderedGuide = RenderContext.shared.makeCGImage(uncroppedCI) {
                    return renderedGuide
                }
                return pipeline.source.embeddedPreview(maxPixelSize: 1600)
            }.value

            guard !Task.isCancelled else { return }
            guard let guideCG else {
                self.showToast("Could not prepare guide image for AI masking")
                return
            }

            do {
                let cacheKey = try await MaskGenerator.generateMask(
                    kind: kind,
                    photoID: targetPhotoID,
                    guideImage: guideCG,
                    baseDirectory: workspaceDir
                )
                guard !Task.isCancelled,
                      let currentTarget = self.photos.first(where: { $0.id == targetPhotoID }) else {
                    return
                }
                let layer = MaskLayer(
                    name: layerName,
                    kind: kind,
                    maskCacheKey: cacheKey,
                    isEnabled: true,
                    isInverted: (kind == .background)
                )
                currentTarget.settings.masks.append(layer)
                currentTarget.recordHistory(label: "Add Mask: \(layer.name)", newSettings: currentTarget.settings)
                if self.activePhotoID == targetPhotoID {
                    self.selectedMaskID = layer.id
                    self.scheduleRender(immediatePreview: true)
                    self.refreshDisplayOverlay()
                }
                self.scheduleSidecarSave(for: currentTarget)
                self.scheduleCatalogSave()
                self.objectWillChange.send()
                self.showToast("Created \(layer.name) mask")
            } catch is CancellationError {
                return
            } catch {
                self.showToast(error.localizedDescription)
            }
        }
    }

    func commitMaskDiscreteChange(label: String) {
        guard let photo = activePhoto else { return }
        photo.recordHistory(label: label, newSettings: photo.settings)
        objectWillChange.send()
        scheduleSidecarSave(for: photo)
        scheduleCatalogSave()
        if activeModule == .develop {
            scheduleRender(immediatePreview: true)
            refreshDisplayOverlay()
        }
    }

    // MARK: - Interactive Mask Brush

    func maskBrushDiameterInCanvasPoints(canvasSize: CGSize) -> CGFloat {
        let imgSize = currentCanvasCIImage?.extent.size ?? renderedImageSize
        guard imgSize.width > 1, imgSize.height > 1, canvasSize.width > 1, canvasSize.height > 1 else {
            return max(12.0, CGFloat(maskBrushSettings.size) * 400.0)
        }
        let padding: CGFloat = isFullscreenPreview ? 8 : 20
        let fitted = developFittedRect(imageSize: imgSize, in: canvasSize, padding: padding)
        let effectiveScale: CGFloat = isCropToolActive ? 1.0 : max(1.0, zoomState.zoomScale)
        let displaySize = CGSize(width: fitted.width * effectiveScale, height: fitted.height * effectiveScale)
        return max(8.0, CGFloat(maskBrushSettings.size) * max(displaySize.width, displaySize.height))
    }

    private func normalizedMaskPoint(
        forCanvasPoint localPt: CGPoint,
        canvasSize: CGSize,
        crop: CropSettings
    ) -> CGPoint? {
        guard let img = currentCanvasCIImage,
              !img.extent.isEmpty,
              !img.extent.isInfinite,
              canvasSize.width > 1,
              canvasSize.height > 1 else {
            return nil
        }
        let imgSize = img.extent.size
        guard imgSize.width >= 1, imgSize.height >= 1 else { return nil }

        let padding: CGFloat = isFullscreenPreview ? 8 : 20
        let fitted = developFittedRect(imageSize: imgSize, in: canvasSize, padding: padding)
        let effectiveScale: CGFloat = isCropToolActive ? 1.0 : max(1.0, zoomState.zoomScale)
        let displaySize = CGSize(width: fitted.width * effectiveScale, height: fitted.height * effectiveScale)
        let activePan: CGSize = effectiveScale > 1.005
            ? developClampedPan(zoomState.panOffset, displaySize: displaySize, canvasSize: canvasSize)
            : .zero

        let cx = canvasSize.width * 0.5 + activePan.width
        let cy = canvasSize.height * 0.5 + activePan.height
        let dispOriginX = cx - displaySize.width * 0.5
        let dispOriginY = cy - displaySize.height * 0.5

        var normX = (localPt.x - dispOriginX) / max(1.0, displaySize.width)
        var normYTopDown = (localPt.y - dispOriginY) / max(1.0, displaySize.height)
        guard normX >= -0.05 && normX <= 1.05 && normYTopDown >= -0.05 && normYTopDown <= 1.05 else {
            return nil
        }
        normX = min(1.0, max(0.0, normX))
        normYTopDown = min(1.0, max(0.0, normYTopDown))

        if !crop.isIdentityRect {
            let r = crop.rect
            normX = min(1.0, max(0.0, r.origin.x + normX * r.size.width))
            normYTopDown = min(1.0, max(0.0, r.origin.y + normYTopDown * r.size.height))
        }
        return CGPoint(x: normX, y: normYTopDown)
    }

    @discardableResult
    func beginMaskBrushStroke(atCanvasPoint localPt: CGPoint, canvasSize: CGSize) -> Bool {
        guard activeModule == .develop,
              isMaskingMode,
              maskBrushSettings.isActive,
              !isCropToolActive,
              let photo = activePhoto,
              !photo.isMissing else {
            return false
        }

        let resolvedMask: MaskLayer?
        if let selID = selectedMaskID,
           let found = photo.settings.masks.first(where: { $0.id == selID }) {
            resolvedMask = found
        } else if let first = photo.settings.masks.first {
            selectedMaskID = first.id
            resolvedMask = first
        } else {
            resolvedMask = nil
        }

        guard let mask = resolvedMask,
              let normPt = normalizedMaskPoint(forCanvasPoint: localPt, canvasSize: canvasSize, crop: photo.settings.crop) else {
            return false
        }

        let rawNative = effectiveNativeSize(for: photo) ?? renderedImageSize
        let nativeSize = (rawNative.width > 1 && rawNative.height > 1)
            ? rawNative
            : CGSize(width: 1400, height: 933)
        let dims = MaskBrushEngine.resolvedMaskDimensions(for: nativeSize)
        var bytes = MaskBrushEngine.loadEditableMaskBytes(
            forKey: mask.maskCacheKey,
            targetWidth: dims.width,
            targetHeight: dims.height,
            baseDirectory: workspaceDirectory
        )

        let guideRGBA: [UInt8]?
        if maskBrushSettings.style == .autoMask, let canvasCI = currentCanvasCIImage {
            guideRGBA = MaskBrushEngine.extractGuideRGBABytes(
                from: canvasCI,
                width: dims.width,
                height: dims.height
            )
        } else {
            guideRGBA = nil
        }

        MaskBrushEngine.paintSegment(
            maskBytes: &bytes,
            width: dims.width,
            height: dims.height,
            from: normPt,
            to: normPt,
            settings: maskBrushSettings,
            guideRGBA: guideRGBA
        )

        activeBrushStroke = MaskBrushStrokeSession(
            photoID: photo.id,
            maskID: mask.id,
            cacheKey: mask.maskCacheKey,
            width: dims.width,
            height: dims.height,
            maskBytes: bytes,
            guideRGBA: guideRGBA,
            lastNormPoint: normPt,
            lastFlushTime: 0
        )
        flushBrushStrokePreview(force: true)
        return true
    }

    func continueMaskBrushStroke(toCanvasPoint localPt: CGPoint, canvasSize: CGSize) {
        guard var session = activeBrushStroke,
              let photo = activePhoto,
              photo.id == session.photoID,
              let normPt = normalizedMaskPoint(forCanvasPoint: localPt, canvasSize: canvasSize, crop: photo.settings.crop) else {
            return
        }

        MaskBrushEngine.paintSegment(
            maskBytes: &session.maskBytes,
            width: session.width,
            height: session.height,
            from: session.lastNormPoint,
            to: normPt,
            settings: maskBrushSettings,
            guideRGBA: session.guideRGBA
        )
        session.lastNormPoint = normPt
        activeBrushStroke = session
        flushBrushStrokePreview(force: false)
    }

    func endMaskBrushStroke() {
        guard let session = activeBrushStroke else { return }
        activeBrushStroke = nil

        let workspaceDir = self.workspaceDirectory
        if let finalCG = MaskBrushEngine.makeCGImage(from: session.maskBytes, width: session.width, height: session.height) {
            MaskStore.updateMemoryMask(finalCG, forKey: session.cacheKey, in: workspaceDir)
            let key = session.cacheKey
            Task.detached(priority: .utility) {
                try? MaskStore.saveMask(finalCG, forKey: key, in: workspaceDir)
            }
        }

        if let photo = photos.first(where: { $0.id == session.photoID }) {
            if let idx = photo.settings.masks.firstIndex(where: { $0.id == session.maskID }) {
                photo.settings.masks[idx].revision &+= 1
            }
            photo.recordHistory(label: "Brush Mask Stroke", newSettings: photo.settings)
            scheduleSidecarSave(for: photo)
            if activePhotoID == photo.id {
                scheduleRender(immediatePreview: true)
                refreshDisplayOverlay()
            }
            objectWillChange.send()
        }
    }

    func commitMaskBoxSelection(startCanvasPoint: CGPoint, endCanvasPoint: CGPoint, canvasSize: CGSize) {
        guard activeModule == .develop,
              let photo = activePhoto,
              !photo.isMissing,
              !isGeneratingMask else {
            isMaskBoxSelectActive = false
            return
        }

        guard let p0 = normalizedMaskPoint(forCanvasPoint: startCanvasPoint, canvasSize: canvasSize, crop: photo.settings.crop),
              let p1 = normalizedMaskPoint(forCanvasPoint: endCanvasPoint, canvasSize: canvasSize, crop: photo.settings.crop) else {
            showToast("请在照片画面内拖拽框选")
            return
        }

        let normRect = CGRect(
            x: min(p0.x, p1.x),
            y: min(p0.y, p1.y),
            width: abs(p1.x - p0.x),
            height: abs(p1.y - p0.y)
        )
        guard normRect.width >= 0.015, normRect.height >= 0.015 else {
            showToast("框选区域太小，请重新拖拽")
            return
        }

        isMaskBoxSelectActive = false
        maskGenerationTask?.cancel()
        isGeneratingMask = true
        isMaskingMode = true
        if areSidebarsHidden { areSidebarsHidden = false }

        let targetPhotoID = photo.id
        let workspaceDir = self.workspaceDirectory
        let maskID = UUID()
        let existingCount = photo.settings.masks.filter { $0.kind == .objectBox }.count
        let layerName = existingCount == 0 ? MaskKind.objectBox.defaultName : "\(MaskKind.objectBox.defaultName) \(existingCount + 1)"

        maskGenerationTask = Task { [weak self] in
            guard let self else { return }
            defer { self.isGeneratingMask = false }

            guard let pipeline = await self.ensureSourceLoaded(for: photo) else {
                self.showToast("无法加载原图进行框选分割")
                return
            }
            guard !Task.isCancelled else { return }

            let guideCG: CGImage? = await Task.detached(priority: .userInitiated) {
                if let uncroppedCI = try? pipeline.renderUncropped(.default, quality: .preview(maxPixelSize: 1600)),
                   let renderedGuide = RenderContext.shared.makeCGImage(uncroppedCI) {
                    return renderedGuide
                }
                return pipeline.source.embeddedPreview(maxPixelSize: 1600)
            }.value

            guard !Task.isCancelled else { return }
            guard let guideCG else {
                self.showToast("无法准备框选引导图")
                return
            }

            do {
                let cacheKey = try await MaskGenerator.generateObjectBoxMask(
                    photoID: targetPhotoID,
                    maskID: maskID,
                    guideImage: guideCG,
                    normalizedRect: normRect,
                    baseDirectory: workspaceDir
                )
                guard !Task.isCancelled,
                      let currentTarget = self.photos.first(where: { $0.id == targetPhotoID }) else {
                    return
                }
                let layer = MaskLayer(
                    id: maskID,
                    name: layerName,
                    kind: .objectBox,
                    maskCacheKey: cacheKey,
                    isEnabled: true,
                    isInverted: false
                )
                currentTarget.settings.masks.append(layer)
                currentTarget.recordHistory(label: "Add Mask: \(layer.name)", newSettings: currentTarget.settings)
                if self.activePhotoID == targetPhotoID {
                    self.selectedMaskID = layer.id
                    self.showMaskOverlay = true
                    self.scheduleRender(immediatePreview: true)
                    self.refreshDisplayOverlay()
                }
                self.scheduleSidecarSave(for: currentTarget)
                self.scheduleCatalogSave()
                self.objectWillChange.send()
                self.showToast("已框选生成蒙版（可用画笔微调）")
            } catch is CancellationError {
                return
            } catch {
                self.showToast(error.localizedDescription)
            }
        }
    }

    private func flushBrushStrokePreview(force: Bool) {
        guard var session = activeBrushStroke else { return }
        let now = CFAbsoluteTimeGetCurrent()
        if !force && (now - session.lastFlushTime) < 0.033 {
            return
        }
        session.lastFlushTime = now
        activeBrushStroke = session

        guard let previewCG = MaskBrushEngine.makeCGImage(from: session.maskBytes, width: session.width, height: session.height) else {
            return
        }
        MaskStore.updateMemoryMask(previewCG, forKey: session.cacheKey, in: workspaceDirectory)
        if let photo = activePhoto,
           photo.id == session.photoID,
           let idx = photo.settings.masks.firstIndex(where: { $0.id == session.maskID }) {
            photo.settings.masks[idx].revision &+= 1
        }
        refreshDisplayOverlay()
        scheduleRender(immediatePreview: false)
    }

    func toggleClippingOverlay() {
        guard activeModule == .develop else { return }
        if showShadowClipping || showHighlightClipping {
            showShadowClipping = false
            showHighlightClipping = false
            showToast("Clipping Warnings: Off")
        } else {
            showShadowClipping = true
            showHighlightClipping = true
            showToast("Clipping Warnings: On (Shadows/Highlights)")
        }
    }

    func toggleAutoAdvance() {
        autoAdvanceEnabled.toggle()
        showToast(autoAdvanceEnabled ? "Auto-Advance: On" : "Auto-Advance: Off")
    }

    func refreshDisplayOverlay() {
        let rubylith = activeRubylithMask
        let crop = activePhoto?.settings.crop ?? .none
        let showHL = showHighlightClipping
        let showSH = showShadowClipping
        let maskDir = workspaceDirectory
        let cropActive = isCropToolActive
        let fullscreen = isFullscreenPreview

        let prev = canvasFrameBus.state
        let overlayContentChanged =
            prev.rubylithMask != rubylith ||
            prev.cropSettings != crop ||
            prev.maskBaseDirectory != maskDir ||
            prev.showHighlightClipping != showHL ||
            prev.showShadowClipping != showSH
        let layoutChanged =
            prev.isCropToolActive != cropActive ||
            prev.isFullscreenPreview != fullscreen
        guard overlayContentChanged || layoutChanged else { return }

        canvasFrameBus.update(contentChanged: overlayContentChanged) { state in
            state.rubylithMask = rubylith
            state.cropSettings = crop
            state.maskBaseDirectory = maskDir
            state.showHighlightClipping = showHL
            state.showShadowClipping = showSH
            state.isCropToolActive = cropActive
            state.isFullscreenPreview = fullscreen
        }
    }

    func setRating(_ rating: Int, for item: PhotoItem? = nil, allowAutoAdvance: Bool = false) {
        let clamped = max(0, min(5, rating))
        let targets = item.map { [$0] } ?? targetPhotosForBatchAction
        guard !targets.isEmpty else { return }
        for target in targets {
            target.rating = clamped
            scheduleSidecarSave(for: target)
        }
        objectWillChange.send()
        if allowAutoAdvance,
           item == nil,
           targets.count == 1,
           (autoAdvanceEnabled || NSEvent.modifierFlags.contains(.capsLock)) {
            selectNextPhoto()
        }
    }

    // MARK: - Editing, Undo/Redo, Presets, Copy/Paste

    func updateActiveSettings(_ newSettings: EditSettings) {
        guard let photo = activePhoto else { return }
        var adjusted = newSettings
        if adjusted.crop.aspectRatio != photo.settings.crop.aspectRatio,
           adjusted.crop.aspectRatio != .free,
           adjusted.crop != .none {
            adjusted.crop.rect = Self.snapCropRect(
                adjusted.crop.rect,
                to: adjusted.crop.aspectRatio,
                sourceSize: photo.source?.nativeSize ?? renderedImageSize,
                quarterTurns: adjusted.crop.quarterTurns
            )
        }
        guard photo.settings != adjusted else { return }
        let previousSettings = photo.settings
        photo.settings = adjusted
        if activeModule == .develop {
            let isCropRectOnlyChange: Bool = {
                guard isCropToolActive && !showBeforeAfter else { return false }
                var prevNorm = previousSettings
                var nextNorm = adjusted
                prevNorm.crop.rect = .zero
                nextNorm.crop.rect = .zero
                prevNorm.crop.aspectRatio = .original
                nextNorm.crop.aspectRatio = .original
                return prevNorm == nextNorm
            }()
            if !isCropRectOnlyChange {
                scheduleRender(immediatePreview: false)
            }
        }
        scheduleSidecarSave(for: photo)
    }

    private static func snapCropRect(
        _ rect: CGRect,
        to aspectRatio: AspectRatio,
        sourceSize: CGSize,
        quarterTurns: Int
    ) -> CGRect {
        let orientedSize: CGSize = (quarterTurns % 2 == 1)
            ? CGSize(width: sourceSize.height, height: sourceSize.width)
            : sourceSize
        guard orientedSize.width > 0, orientedSize.height > 0 else { return rect }

        let targetVisual: CGFloat = switch aspectRatio {
        case .free:
            orientedSize.width / orientedSize.height
        case .original:
            orientedSize.width / orientedSize.height
        case .square:
            1.0
        case .r4x5:
            orientedSize.width >= orientedSize.height ? 5.0 / 4.0 : 4.0 / 5.0
        case .r3x2:
            orientedSize.width >= orientedSize.height ? 3.0 / 2.0 : 2.0 / 3.0
        case .r16x9:
            orientedSize.width >= orientedSize.height ? 16.0 / 9.0 : 9.0 / 16.0
        }

        let normRatio = targetVisual / (orientedSize.width / orientedSize.height)
        let currentW = max(0.05, rect.width)
        let currentH = max(0.05, rect.height)

        var newW = currentW
        var newH = newW / normRatio
        if newH > currentH {
            newH = currentH
            newW = newH * normRatio
        }
        newW = min(1.0, max(0.05, newW))
        newH = min(1.0, max(0.05, newH))

        let cx = rect.midX
        let cy = rect.midY
        let x = max(0, min(1 - newW, cx - newW / 2))
        let y = max(0, min(1 - newH, cy - newH / 2))
        return CGRect(x: x, y: y, width: newW, height: newH)
    }

    func onEditingChanged(_ editing: Bool) {
        guard let photo = activePhoto else { return }
        if editing {
            isDraggingSlider = true
            cancelPrefetch()
            if dragBaselineSettings == nil {
                dragBaselineSettings = photo.settings
            }
            refreshDisplayOverlay()
        } else {
            isDraggingSlider = false
            let baseline = dragBaselineSettings ?? photo.history[photo.historyIndex].settings
            dragBaselineSettings = nil
            if photo.settings != baseline {
                let label = EditSettings.describeChange(from: baseline, to: photo.settings)
                photo.recordHistory(label: label, newSettings: photo.settings)
                scheduleSidecarSave(for: photo)
                objectWillChange.send()
            }
            refreshDisplayOverlay()
            if activeModule == .develop {
                scheduleRender(immediatePreview: true)
            }
        }
    }

    func undo() {
        guard let photo = activePhoto else { return }
        if photo.undo() {
            if let sid = selectedMaskID, !photo.settings.masks.contains(where: { $0.id == sid }) {
                selectedMaskID = photo.settings.masks.first?.id
            } else if selectedMaskID == nil {
                selectedMaskID = photo.settings.masks.first?.id
            }
            reconcilePointColorSelection(for: photo)
            objectWillChange.send()
            scheduleRender(immediatePreview: true)
            refreshDisplayOverlay()
            scheduleSidecarSave(for: photo)
            showToast("Undo: \(photo.history[photo.historyIndex].label)")
        }
    }

    func redo() {
        guard let photo = activePhoto else { return }
        if photo.redo() {
            if let sid = selectedMaskID, !photo.settings.masks.contains(where: { $0.id == sid }) {
                selectedMaskID = photo.settings.masks.first?.id
            } else if selectedMaskID == nil {
                selectedMaskID = photo.settings.masks.first?.id
            }
            reconcilePointColorSelection(for: photo)
            objectWillChange.send()
            scheduleRender(immediatePreview: true)
            refreshDisplayOverlay()
            scheduleSidecarSave(for: photo)
            showToast("Redo: \(photo.history[photo.historyIndex].label)")
        }
    }

    func jumpToHistory(index: Int) {
        guard let photo = activePhoto else { return }
        if photo.jumpToHistory(index: index) {
            if let sid = selectedMaskID, !photo.settings.masks.contains(where: { $0.id == sid }) {
                selectedMaskID = photo.settings.masks.first?.id
            } else if selectedMaskID == nil {
                selectedMaskID = photo.settings.masks.first?.id
            }
            reconcilePointColorSelection(for: photo)
            objectWillChange.send()
            scheduleRender(immediatePreview: true)
            refreshDisplayOverlay()
            scheduleSidecarSave(for: photo)
        }
    }

    func applyPreset(_ preset: Preset) {
        guard let photo = activePhoto else { return }
        let baseline = presetBaselineSettings ?? photo.settings
        presetBaselineSettings = baseline
        activePresetID = preset.id
        presetIntensity = 1.0
        let updated = PresetLibrary.apply(preset, to: baseline, intensity: 1.0)
        if updated != photo.settings {
            photo.settings = updated
            photo.recordHistory(label: "Apply Preset: \(preset.name)", newSettings: updated)
            objectWillChange.send()
            scheduleRender(immediatePreview: true)
            scheduleSidecarSave(for: photo)
        }
        showToast("Applied preset: \(preset.name)")
    }

    func updateActivePresetIntensity(_ newIntensity: Double) {
        let clamped = min(1.0, max(0.0, newIntensity))
        presetIntensity = clamped
        guard let photo = activePhoto,
              let presetID = activePresetID,
              let preset = PresetLibrary.preset(withID: presetID) else {
            return
        }
        let baseline = presetBaselineSettings ?? photo.settings
        presetBaselineSettings = baseline
        let updated = PresetLibrary.apply(preset, to: baseline, intensity: clamped)
        guard updated != photo.settings else { return }
        photo.settings = updated
        if activeModule == .develop {
            scheduleRender(immediatePreview: false)
        }
        scheduleSidecarSave(for: photo)
    }

    func onPresetIntensityEditingChanged(_ editing: Bool) {
        onEditingChanged(editing)
    }

    @Published var photoNoiseAnalysis: PhotoNoiseAnalysis? = nil
    @Published var isAnalyzingPhotoNoise: Bool = false

    func analyzeActivePhotoNoise() {
        guard activeModule == .develop, let photo = activePhoto, !photo.isMissing, !isAnalyzingPhotoNoise else { return }
        isAnalyzingPhotoNoise = true
        let targetPhotoID = photo.id
        let isoHint = photo.metadata?.iso
        Task { [weak self] in
            guard let self else { return }
            guard let pipeline = await self.ensureSourceLoaded(for: photo) else {
                guard self.activePhoto?.id == targetPhotoID else { return }
                self.isAnalyzingPhotoNoise = false
                self.showToast("无法加载原图进行噪点评估")
                return
            }
            let analysis: PhotoNoiseAnalysis? = await Task.detached(priority: .userInitiated) {
                try? pipeline.estimateNoise(isoHint: isoHint)
            }.value
            guard self.activePhoto?.id == targetPhotoID else { return }
            self.isAnalyzingPhotoNoise = false
            guard let analysis else {
                self.showToast("噪点评估失败，请重试")
                return
            }
            self.photoNoiseAnalysis = analysis
            var updated = photo.settings
            updated.aiDenoise = analysis.recommended
            photo.settings = updated
            photo.recordHistory(label: "AI 噪点评估", newSettings: updated)
            self.objectWillChange.send()
            self.scheduleSidecarSave(for: photo)
            self.scheduleRender(immediatePreview: true)
            self.showToast("AI 噪点评估：\(analysis.severityLabel)")
        }
    }

    func applySmartEnhance() {
        openSmartEnhanceSheet()
    }

    func openSmartEnhanceSheet() {
        guard activeModule == .develop, let photo = activePhoto, !photo.isMissing else { return }
        if isSmartEnhancePresented && smartEnhanceTargetPhotoID == photo.id {
            return
        }
        if isSmartEnhancePresented {
            cancelSmartEnhance()
        }

        isCropToolActive = false
        isToneCurveTATActive = false
        isPointColorEyedropperActive = false
        isDetailLoupePickerActive = false
        showBeforeAfter = false

        activePresetID = nil
        presetIntensity = 1.0
        presetBaselineSettings = nil

        let baseline = photo.settings
        let targetPhotoID = photo.id
        smartEnhanceTask?.cancel()
        smartEnhanceThumbTask?.cancel()
        smartEnhanceThumbTask = nil
        smartEnhanceBaselineSettings = baseline
        smartEnhanceTargetPhotoID = targetPhotoID
        smartEnhanceRawAnalysis = nil
        smartEnhanceSceneOverride = .auto
        smartEnhanceSession = nil
        smartEnhanceSelectedStyleID = nil
        smartEnhanceThumbnails = [:]
        smartEnhanceIntensity = 0.90
        isAnalyzingSmartEnhance = true
        isSmartEnhancePresented = true

        let hasPortraitHint = baseline.masks.contains { $0.kind == .people }
        let hasSkyHint = baseline.masks.contains { $0.kind == .sky }

        smartEnhanceTask = Task { [weak self] in
            guard let self else { return }
            guard let pipeline = await self.ensureSourceLoaded(for: photo) else {
                guard !Task.isCancelled, self.smartEnhanceTargetPhotoID == targetPhotoID else { return }
                self.isAnalyzingSmartEnhance = false
                self.isSmartEnhancePresented = false
                self.showToast("无法加载原图进行智能分析")
                return
            }
            guard !Task.isCancelled, self.smartEnhanceTargetPhotoID == targetPhotoID else { return }

            let session: SmartEnhanceSessionResult? = await Task.detached(priority: .userInitiated) {
                if Task.isCancelled { return nil }
                guard let baseCI = try? pipeline.renderForDisplay(
                    baseline,
                    quality: .preview(maxPixelSize: 320),
                    includeCrop: true,
                    overlays: .init(),
                    interactive: false
                ) else {
                    return nil
                }
                return SmartStyleEnhancer.analyzeAndRecommend(
                    from: baseCI,
                    baseSettings: baseline,
                    ciContext: RenderContext.shared.histogramCIContext,
                    hasPortrait: hasPortraitHint,
                    hasSky: hasSkyHint
                )
            }.value

            guard !Task.isCancelled,
                  self.isSmartEnhancePresented,
                  self.activePhotoID == targetPhotoID,
                  self.smartEnhanceTargetPhotoID == targetPhotoID else {
                return
            }

            guard let session, !session.recommendations.isEmpty else {
                self.isAnalyzingSmartEnhance = false
                self.isSmartEnhancePresented = false
                self.showToast("智能分析未能生成推荐方案")
                return
            }

            self.smartEnhanceRawAnalysis = session.analysis
            self.smartEnhanceSession = session
            self.smartEnhanceIntensity = session.defaultIntensity
            self.isAnalyzingSmartEnhance = false
            if let first = session.recommendations.first {
                self.selectSmartEnhanceStyle(first.templateID)
            }

            self.scheduleSmartEnhanceThumbnails(
                for: session,
                baseline: baseline,
                targetPhotoID: targetPhotoID,
                pipeline: pipeline
            )
        }
    }

    func overrideSmartEnhanceScene(_ mode: AutoEnhanceSceneOverride) {
        guard isSmartEnhancePresented,
              mode != smartEnhanceSceneOverride,
              let rawAnalysis = smartEnhanceRawAnalysis,
              let baseline = smartEnhanceBaselineSettings,
              let targetPhotoID = smartEnhanceTargetPhotoID,
              let photo = activePhoto,
              photo.id == targetPhotoID else {
            return
        }

        smartEnhanceSceneOverride = mode
        let updatedSession = SmartStyleEnhancer.recomputeRecommendations(
            from: rawAnalysis,
            baseSettings: baseline,
            override: mode
        )
        smartEnhanceSession = updatedSession
        smartEnhanceThumbnails = [:]
        if let first = updatedSession.recommendations.first {
            selectSmartEnhanceStyle(first.templateID)
        }

        smartEnhanceThumbTask?.cancel()
        smartEnhanceThumbTask = Task { [weak self] in
            guard let self else { return }
            guard let pipeline = await self.ensureSourceLoaded(for: photo) else { return }
            guard !Task.isCancelled,
                  self.isSmartEnhancePresented,
                  self.activePhotoID == targetPhotoID,
                  self.smartEnhanceTargetPhotoID == targetPhotoID else {
                return
            }
            self.scheduleSmartEnhanceThumbnails(
                for: updatedSession,
                baseline: baseline,
                targetPhotoID: targetPhotoID,
                pipeline: pipeline
            )
        }
    }

    private func scheduleSmartEnhanceThumbnails(
        for session: SmartEnhanceSessionResult,
        baseline: EditSettings,
        targetPhotoID: UUID,
        pipeline: EditPipeline
    ) {
        smartEnhanceThumbTask?.cancel()
        let intensity = smartEnhanceIntensity
        let recs = session.recommendations
        smartEnhanceThumbTask = Task { [weak self] in
            let renderedThumbs: [String: CGImage] = await Task.detached(priority: .userInitiated) {
                var map: [String: CGImage] = [:]
                let ctx = RenderContext.shared.histogramCIContext
                let cs = RenderContext.shared.displayColorSpace
                for rec in recs {
                    if Task.isCancelled { break }
                    let blended = SmartStyleEnhancer.blend(
                        recommendation: rec,
                        onto: baseline,
                        intensity: intensity
                    )
                    if let ci = try? pipeline.renderForDisplay(
                        blended,
                        quality: .preview(maxPixelSize: 280),
                        includeCrop: true,
                        overlays: .init(),
                        interactive: false
                    ),
                    !ci.extent.isEmpty,
                    !ci.extent.isInfinite,
                    let cg = ctx.createCGImage(ci, from: ci.extent, format: .RGBA8, colorSpace: cs) {
                        map[rec.templateID] = cg
                    }
                }
                return map
            }.value

            guard let self,
                  !Task.isCancelled,
                  self.isSmartEnhancePresented,
                  self.activePhotoID == targetPhotoID,
                  self.smartEnhanceTargetPhotoID == targetPhotoID else {
                return
            }
            self.smartEnhanceThumbnails = renderedThumbs
        }
    }

    func selectSmartEnhanceStyle(_ styleID: String) {
        guard isSmartEnhancePresented,
              let session = smartEnhanceSession,
              session.recommendations.contains(where: { $0.templateID == styleID }) else {
            return
        }
        smartEnhanceSelectedStyleID = styleID
        applySmartEnhancePreview(immediate: true)
    }

    func updateSmartEnhanceIntensity(_ value: Double) {
        let clamped = min(1.0, max(0.0, value))
        guard abs(clamped - smartEnhanceIntensity) > 1e-4 else { return }
        smartEnhanceIntensity = clamped
        applySmartEnhancePreview(immediate: false)
    }

    private func applySmartEnhancePreview(immediate: Bool) {
        guard let photo = activePhoto,
              photo.id == smartEnhanceTargetPhotoID,
              let baseline = smartEnhanceBaselineSettings,
              let session = smartEnhanceSession,
              let selectedID = smartEnhanceSelectedStyleID,
              let rec = session.recommendations.first(where: { $0.templateID == selectedID }) else {
            return
        }
        let blended = SmartStyleEnhancer.blend(
            recommendation: rec,
            onto: baseline,
            intensity: smartEnhanceIntensity
        )
        guard photo.settings != blended else { return }
        photo.settings = blended
        if activeModule == .develop {
            scheduleRender(immediatePreview: immediate)
        }
    }

    func commitSmartEnhance() {
        smartEnhanceTask?.cancel()
        smartEnhanceTask = nil
        smartEnhanceThumbTask?.cancel()
        smartEnhanceThumbTask = nil
        defer {
            isSmartEnhancePresented = false
            isAnalyzingSmartEnhance = false
            smartEnhanceSession = nil
            smartEnhanceSelectedStyleID = nil
            smartEnhanceThumbnails = [:]
            smartEnhanceSceneOverride = .auto
            smartEnhanceRawAnalysis = nil
            smartEnhanceBaselineSettings = nil
            smartEnhanceTargetPhotoID = nil
        }
        guard let photo = activePhoto,
              photo.id == smartEnhanceTargetPhotoID,
              let baseline = smartEnhanceBaselineSettings,
              let session = smartEnhanceSession,
              let selectedID = smartEnhanceSelectedStyleID,
              let rec = session.recommendations.first(where: { $0.templateID == selectedID }) else {
            return
        }
        let finalSettings = SmartStyleEnhancer.blend(
            recommendation: rec,
            onto: baseline,
            intensity: smartEnhanceIntensity
        )
        photo.settings = finalSettings
        if finalSettings != baseline {
            photo.recordHistory(label: "智能风格：\(rec.name)", newSettings: finalSettings)
            scheduleSidecarSave(for: photo)
            objectWillChange.send()
        }
        if activeModule == .develop {
            scheduleRender(immediatePreview: true)
        }
        let pct = Int((smartEnhanceIntensity * 100.0).rounded())
        showToast("已应用「\(rec.name)」(\(pct)%)")
    }

    func cancelSmartEnhance() {
        smartEnhanceTask?.cancel()
        smartEnhanceTask = nil
        smartEnhanceThumbTask?.cancel()
        smartEnhanceThumbTask = nil
        let baseline = smartEnhanceBaselineSettings
        let targetID = smartEnhanceTargetPhotoID
        isSmartEnhancePresented = false
        isAnalyzingSmartEnhance = false
        smartEnhanceSession = nil
        smartEnhanceSelectedStyleID = nil
        smartEnhanceThumbnails = [:]
        smartEnhanceSceneOverride = .auto
        smartEnhanceRawAnalysis = nil
        smartEnhanceBaselineSettings = nil
        smartEnhanceTargetPhotoID = nil

        if let baseline,
           let targetID,
           let photo = photos.first(where: { $0.id == targetID }),
           photo.settings != baseline {
            photo.settings = baseline
            if activeModule == .develop && activePhotoID == targetID {
                scheduleRender(immediatePreview: true)
            }
        }
    }

    func copySettings() {
        guard let photo = activePhoto else { return }
        copiedSettings = photo.settings
        showToast("Copied edit settings")
    }

    func pasteSettings() {
        guard let copied = copiedSettings else {
            showToast("No copied settings")
            return
        }
        let targets = targetPhotosForBatchAction
        guard !targets.isEmpty else { return }
        var changed = false
        for target in targets {
            if target.settings != copied {
                target.settings = copied
                target.recordHistory(label: "Paste Settings", newSettings: copied)
                scheduleSidecarSave(for: target)
                changed = true
            }
        }
        if changed {
            objectWillChange.send()
        }
        if activeModule == .develop {
            scheduleRender(immediatePreview: true)
        }
        showToast("Pasted settings to \(targets.count) photo\(targets.count == 1 ? "" : "s")")
    }

    var syncTargetPhotos: [PhotoItem] {
        guard let activeID = activePhotoID else { return [] }
        return sortedPhotos.filter { selectedPhotoIDs.contains($0.id) && $0.id != activeID }
    }

    func syncActiveSettings(options: EditSettingsSyncOptions) {
        guard let source = activePhoto else { return }
        let targets = syncTargetPhotos
        guard !targets.isEmpty, options.hasAnySelected else { return }
        lastSyncOptions = options

        var changedCount = 0
        for target in targets {
            let synced = options.applying(from: source.settings, to: target.settings)
            if target.settings != synced {
                target.settings = synced
                target.recordHistory(label: "Sync Settings", newSettings: synced)
                scheduleSidecarSave(for: target)
                changedCount += 1
            }
        }
        if changedCount > 0 {
            objectWillChange.send()
            scheduleCatalogSave()
        }

        let faceTemplate = options.liquifyAI && source.settings.liquify.hasActiveFaceAdjustments
            ? source.settings.liquify.primaryFaceSliderTemplate
            : nil
        let bodyTemplate = options.liquifyAI && source.settings.liquify.hasActiveBodyAdjustments
            ? source.settings.liquify.primaryBodySliderTemplate
            : nil

        if faceTemplate != nil || bodyTemplate != nil {
            let targetsNeedingAnchors = targets.filter { target in
                guard !target.isMissing else { return false }
                let needsFace = (faceTemplate != nil) && target.settings.liquify.faceAdjustments.isEmpty
                let needsBody = (bodyTemplate != nil) && target.settings.liquify.bodyAdjustments.isEmpty
                return needsFace || needsBody
            }

            if !targetsNeedingAnchors.isEmpty {
                let sourceEnabled = source.settings.liquify.isEnabled
                let sourceProtectBG = source.settings.liquify.protectBackground
                showToast("已同步基础参数，正在为 \(targetsNeedingAnchors.count) 张照片自动识别人脸/体态…")
                Task { [weak self] in
                    guard let self else { return }
                    var matchedCount = 0
                    for target in targetsNeedingAnchors {
                        guard !Task.isCancelled else { break }
                        guard let pipeline = await self.ensureSourceLoaded(for: target) else { continue }
                        var baseSettings = target.settings
                        baseSettings.liquify = .default
                        let existingFaces = target.settings.liquify.faceAdjustments
                        let existingBodies = target.settings.liquify.bodyAdjustments
                        let needFace = faceTemplate != nil && existingFaces.isEmpty
                        let needBody = bodyTemplate != nil && existingBodies.isEmpty

                        let detected: ([PhotoLiquifyFaceAdjustment], [PhotoLiquifyBodyAdjustment])? =
                            await Task.detached(priority: .userInitiated) {
                                guard let ci = try? pipeline.renderForDisplay(
                                    baseSettings,
                                    quality: .preview(maxPixelSize: 1280),
                                    includeCrop: true,
                                    overlays: .init(),
                                    interactive: false
                                ),
                                      let cg = RenderContext.shared.makeCGImage(ci) else {
                                    return nil
                                }
                                var faces = existingFaces
                                if needFace {
                                    let detectedFaces = PhotoLiquifyFaceAnchorDetector().detectFaces(
                                        in: cg,
                                        existingAdjustments: existingFaces
                                    )
                                    faces = detectedFaces.map(\.adjustment)
                                }
                                var bodies = existingBodies
                                if needBody {
                                    let mask = PhotoLiquifyPersonMaskGenerator().generateMask(from: cg, gridSize: 224)
                                    let detectedBodies = PhotoLiquifyBodyAnchorDetector().detectBodies(
                                        in: cg,
                                        personMask: mask,
                                        maskGridSize: 224,
                                        existingAdjustments: existingBodies
                                    )
                                    bodies = detectedBodies.map(\.adjustment)
                                }
                                return (faces, bodies)
                            }.value

                        guard let (detectedFaces, detectedBodies) = detected else { continue }
                        var updated = target.settings
                        updated.liquify.isEnabled = sourceEnabled
                        updated.liquify.protectBackground = sourceProtectBG

                        var appliedAny = false
                        if let fTpl = faceTemplate, !detectedFaces.isEmpty {
                            var adjustedFaces = detectedFaces
                            for idx in adjustedFaces.indices {
                                adjustedFaces[idx].applySliders(from: fTpl)
                            }
                            updated.liquify.faceAdjustments = adjustedFaces
                            appliedAny = true
                        }
                        if let bTpl = bodyTemplate, !detectedBodies.isEmpty {
                            var adjustedBodies = detectedBodies
                            for idx in adjustedBodies.indices {
                                adjustedBodies[idx].applySliders(from: bTpl)
                            }
                            updated.liquify.bodyAdjustments = adjustedBodies
                            appliedAny = true
                        }

                        if appliedAny && updated != target.settings {
                            target.settings = updated
                            target.recordHistory(label: "Sync AI Liquify", newSettings: updated)
                            self.scheduleSidecarSave(for: target)
                            matchedCount += 1
                            if self.activePhotoID == target.id && self.activeModule == .develop {
                                self.scheduleRender(immediatePreview: true)
                            }
                        }
                    }

                    if matchedCount > 0 {
                        self.objectWillChange.send()
                        self.scheduleCatalogSave()
                        self.showToast("已为 \(matchedCount)/\(targetsNeedingAnchors.count) 张照片同步 AI 美颜与美体参数")
                    } else {
                        self.showToast("批量同步完成（目标照片未检测到人脸/体态）")
                    }
                }
                return
            }
        }

        showToast("Synced settings to \(targets.count) photo\(targets.count == 1 ? "" : "s")")
    }

    // MARK: - Tone Curve TAT, Point Color Eyedropper & Keyboard Precision

    func sampleCanvasDisplayP3RGB(
        atCanvasPoint localPt: CGPoint,
        canvasSize: CGSize,
        patchRadius: Int = 1
    ) -> (r: Double, g: Double, b: Double)? {
        guard activeModule == .develop,
              let img = currentCanvasCIImage,
              !img.extent.isEmpty,
              !img.extent.isInfinite,
              canvasSize.width > 1,
              canvasSize.height > 1 else {
            return nil
        }

        let normalizedImg = img.extent.origin == .zero
            ? img
            : img.transformed(by: CGAffineTransform(translationX: -img.extent.origin.x, y: -img.extent.origin.y))
        let imgSize = normalizedImg.extent.size
        guard imgSize.width >= 1, imgSize.height >= 1 else { return nil }

        let padding: CGFloat = isFullscreenPreview ? 8 : 20
        let fitted = developFittedRect(imageSize: imgSize, in: canvasSize, padding: padding)
        let effectiveScale: CGFloat = isCropToolActive ? 1.0 : max(1.0, zoomState.zoomScale)
        let displaySize = CGSize(width: fitted.width * effectiveScale, height: fitted.height * effectiveScale)
        let activePan: CGSize = effectiveScale > 1.005
            ? developClampedPan(zoomState.panOffset, displaySize: displaySize, canvasSize: canvasSize)
            : .zero

        let cx = canvasSize.width * 0.5 + activePan.width
        let cy = canvasSize.height * 0.5 + activePan.height
        let dispOriginX = cx - displaySize.width * 0.5
        let dispOriginY = cy - displaySize.height * 0.5

        let normX = (localPt.x - dispOriginX) / max(1.0, displaySize.width)
        let normYTopDown = (localPt.y - dispOriginY) / max(1.0, displaySize.height)
        guard normX >= 0 && normX <= 1 && normYTopDown >= 0 && normYTopDown <= 1 else {
            return nil
        }

        // CoreImage origin is bottom-left (+Y up)
        let px = Int((normX * imgSize.width).rounded(.down))
        let py = Int(((1.0 - normYTopDown) * imgSize.height).rounded(.down))
        let clampedX = min(max(0, px), Int(imgSize.width) - 1)
        let clampedY = min(max(0, py), Int(imgSize.height) - 1)

        let radius = max(0, patchRadius)
        let patchMinX = max(0, clampedX - radius)
        let patchMinY = max(0, clampedY - radius)
        let patchMaxX = min(Int(imgSize.width), clampedX + radius + 1)
        let patchMaxY = min(Int(imgSize.height), clampedY + radius + 1)
        let patchRect = CGRect(
            x: patchMinX,
            y: patchMinY,
            width: max(1, patchMaxX - patchMinX),
            height: max(1, patchMaxY - patchMinY)
        )

        let pw = Int(patchRect.width)
        let ph = Int(patchRect.height)
        var rgba = [UInt8](repeating: 0, count: pw * ph * 4)
        RenderContext.shared.histogramCIContext.render(
            normalizedImg,
            toBitmap: &rgba,
            rowBytes: pw * 4,
            bounds: patchRect,
            format: .RGBA8,
            colorSpace: RenderContext.shared.displayColorSpace
        )

        let count = Double(pw * ph)
        var sumR = 0.0
        var sumG = 0.0
        var sumB = 0.0
        for i in 0..<(pw * ph) {
            sumR += Double(rgba[i * 4]) / 255.0
            sumG += Double(rgba[i * 4 + 1]) / 255.0
            sumB += Double(rgba[i * 4 + 2]) / 255.0
        }
        return (
            r: min(1.0, max(0.0, sumR / count)),
            g: min(1.0, max(0.0, sumG / count)),
            b: min(1.0, max(0.0, sumB / count))
        )
    }

    @discardableResult
    func applyWhiteBalanceEyedropper(atCanvasPoint localPt: CGPoint, canvasSize: CGSize) -> Bool {
        guard activeModule == .develop,
              let photo = activePhoto,
              let rgb = sampleCanvasDisplayP3RGB(atCanvasPoint: localPt, canvasSize: canvasSize, patchRadius: 2) else {
            return false
        }

        let maxC = max(rgb.r, max(rgb.g, rgb.b))
        let minC = min(rgb.r, min(rgb.g, rgb.b))
        if maxC >= 0.985 && minC >= 0.96 {
            showToast("该区域高光过曝，请选择未过曝的白色或中性灰区域")
            return false
        }
        if maxC <= 0.03 {
            showToast("该区域过暗，请选择亮度适中的白色或中性灰区域")
            return false
        }

        let baseTemp = photo.source?.asShotTemperature ?? ((photo.source?.usesCanonFilmicBaseCurve == true) ? 5500.0 : 6500.0)
        let baseTint = photo.source?.asShotTint ?? 0.0
        let currentTemp = min(50000.0, max(2000.0, photo.settings.temperature ?? baseTemp))
        let currentTint = min(150.0, max(-150.0, photo.settings.tint ?? baseTint))

        guard let solved = Self.solveNeutralWhiteBalance(
            sampledDisplayP3RGB: rgb,
            currentTemp: currentTemp,
            currentTint: currentTint
        ) else {
            showToast("无法从该区域计算白平衡，请换一个中性灰区域重试")
            return false
        }

        let roundedTemp = min(50000.0, max(2000.0, (solved.temperature / 10.0).rounded() * 10.0))
        let roundedTint = min(150.0, max(-150.0, solved.tint.rounded()))

        var updated = photo.settings
        updated.temperature = roundedTemp
        updated.tint = roundedTint
        photo.settings = updated
        photo.recordHistory(label: "White Balance Eyedropper", newSettings: updated)
        isWhiteBalanceEyedropperActive = false
        whiteBalanceHoverSample = nil
        objectWillChange.send()
        scheduleRender(immediatePreview: true)
        scheduleSidecarSave(for: photo)

        let tintStr = roundedTint > 0 ? "+\(Int(roundedTint))" : "\(Int(roundedTint))"
        showToast("白平衡已校准：\(Int(roundedTemp)) K · \(tintStr)")
        return true
    }

    private static func solveNeutralWhiteBalance(
        sampledDisplayP3RGB rgb: (r: Double, g: Double, b: Double),
        currentTemp: Double,
        currentTint: Double
    ) -> (temperature: Double, tint: Double)? {
        let displaySpace = RenderContext.shared.displayColorSpace
        guard let ciColor = CIColor(
            red: CGFloat(rgb.r),
            green: CGFloat(rgb.g),
            blue: CGFloat(rgb.b),
            alpha: 1.0,
            colorSpace: displaySpace
        ) else {
            return nil
        }

        let unitRect = CGRect(x: 0, y: 0, width: 1, height: 1)
        let sampleImage = CIImage(color: ciColor).cropped(to: unitRect)
        let linearSpace = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3) ?? displaySpace
        let targetNeutral = CIVector(x: currentTemp, y: currentTint)
        let context = RenderContext.shared.histogramCIContext

        func residual(logTemp u: Double, tint v: Double) -> (rb: Double, gm: Double)? {
            let temp = min(50000.0, max(2000.0, exp(u)))
            let clampedTint = min(150.0, max(-150.0, v))
            guard let wb = CIFilter(name: "CITemperatureAndTint") else { return nil }
            wb.setValue(sampleImage, forKey: kCIInputImageKey)
            wb.setValue(CIVector(x: temp, y: clampedTint), forKey: "inputNeutral")
            wb.setValue(targetNeutral, forKey: "inputTargetNeutral")
            guard let out = wb.outputImage else { return nil }
            var pixel = [Float](repeating: 0, count: 4)
            context.render(
                out,
                toBitmap: &pixel,
                rowBytes: 16,
                bounds: unitRect,
                format: .RGBAf,
                colorSpace: linearSpace
            )
            let r = max(1e-6, Double(pixel[0]))
            let g = max(1e-6, Double(pixel[1]))
            let b = max(1e-6, Double(pixel[2]))
            let rb = log(r / b)
            let gm = log(g / sqrt(r * b))
            return (rb, gm)
        }

        let minU = log(2000.0)
        let maxU = log(50000.0)
        var u = min(maxU, max(minU, log(currentTemp)))
        var v = min(150.0, max(-150.0, currentTint))

        guard var cur = residual(logTemp: u, tint: v) else { return nil }
        var curNorm = hypot(cur.rb, cur.gm)

        for _ in 0..<8 {
            if curNorm < 0.002 { break }
            let du = (u + 0.02 <= maxU) ? 0.02 : -0.02
            let dv = (v + 2.0 <= 150.0) ? 2.0 : -2.0
            guard let fU = residual(logTemp: u + du, tint: v),
                  let fV = residual(logTemp: u, tint: v + dv) else { break }

            let j11 = (fU.rb - cur.rb) / du
            let j21 = (fU.gm - cur.gm) / du
            let j12 = (fV.rb - cur.rb) / dv
            let j22 = (fV.gm - cur.gm) / dv
            let det = j11 * j22 - j12 * j21
            guard abs(det) > 1e-9 else { break }

            let rawStepU = -(j22 * cur.rb - j12 * cur.gm) / det
            let rawStepV = -(-j21 * cur.rb + j11 * cur.gm) / det
            let stepU = min(0.8, max(-0.8, rawStepU))
            let stepV = min(60.0, max(-60.0, rawStepV))

            var scale = 1.0
            var accepted = false
            for _ in 0..<4 {
                let candU = min(maxU, max(minU, u + stepU * scale))
                let candV = min(150.0, max(-150.0, v + stepV * scale))
                if let cand = residual(logTemp: candU, tint: candV) {
                    let candNorm = hypot(cand.rb, cand.gm)
                    if candNorm < curNorm {
                        u = candU
                        v = candV
                        cur = cand
                        curNorm = candNorm
                        accepted = true
                        break
                    }
                }
                scale *= 0.5
            }
            if !accepted { break }
        }

        return (temperature: exp(u), tint: v)
    }

    func addPointColorSample(atCanvasPoint localPt: CGPoint, canvasSize: CGSize) -> Bool {
        guard activeModule == .develop,
              let photo = activePhoto,
              photo.settings.pointColorSwatches.count < PointColorSwatch.maxSwatches,
              let rgb = sampleCanvasDisplayP3RGB(atCanvasPoint: localPt, canvasSize: canvasSize) else {
            return false
        }

        let newSwatch = PointColorSwatch(fromRGB: rgb.r, g: rgb.g, b: rgb.b)
        var updated = photo.settings
        if !updated.colorMixerEnabled {
            updated.colorMixerEnabled = true
        }
        updated.pointColorSwatches.append(newSwatch)

        onEditingChanged(true)
        updateActiveSettings(updated)
        selectedPointColorSwatchID = newSwatch.id
        isPointColorEditorFocused = true
        isPointColorEyedropperActive = false
        pointColorHoverSample = nil
        onEditingChanged(false)
        return true
    }

    func deleteSelectedPointColorSwatch() -> Bool {
        guard activeModule == .develop,
              let photo = activePhoto,
              let sid = selectedPointColorSwatchID,
              let idx = photo.settings.pointColorSwatches.firstIndex(where: { $0.id == sid }) else {
            return false
        }
        var updated = photo.settings
        updated.pointColorSwatches.remove(at: idx)
        if updated.pointColorSwatches.isEmpty {
            selectedPointColorSwatchID = nil
            visualizePointColorRange = false
            isOptionPreviewingPointColorRange = false
        } else {
            let nextIdx = min(idx, updated.pointColorSwatches.count - 1)
            selectedPointColorSwatchID = updated.pointColorSwatches[nextIdx].id
        }
        onEditingChanged(true)
        updateActiveSettings(updated)
        onEditingChanged(false)
        return true
    }

    private func reconcilePointColorSelection(for photo: PhotoItem) {
        let swatches = photo.settings.pointColorSwatches
        if swatches.isEmpty {
            selectedPointColorSwatchID = nil
            visualizePointColorRange = false
            isOptionPreviewingPointColorRange = false
        } else if let sid = selectedPointColorSwatchID, !swatches.contains(where: { $0.id == sid }) {
            selectedPointColorSwatchID = swatches.first?.id
        } else if selectedPointColorSwatchID == nil {
            selectedPointColorSwatchID = swatches.first?.id
        }
    }

    func sampleCanvasToneValue(atCanvasPoint localPt: CGPoint, canvasSize: CGSize, mode: ToneCurveMode) -> Double? {
        guard let rgb = sampleCanvasDisplayP3RGB(atCanvasPoint: localPt, canvasSize: canvasSize) else {
            return nil
        }

        switch mode {
        case .parametric, .rgb:
            return min(1.0, max(0.0, 0.2290 * rgb.r + 0.6917 * rgb.g + 0.0793 * rgb.b))
        case .red:
            return min(1.0, max(0.0, rgb.r))
        case .green:
            return min(1.0, max(0.0, rgb.g))
        case .blue:
            return min(1.0, max(0.0, rgb.b))
        }
    }

    func beginToneCurveTATDrag(at localPt: CGPoint, canvasSize: CGSize) -> Bool {
        guard isToneCurveTATActive,
              let photo = activePhoto,
              let sampledX = sampleCanvasToneValue(atCanvasPoint: localPt, canvasSize: canvasSize, mode: activeToneCurveMode) else {
            return false
        }

        tatHoverNormalizedLuminance = sampledX
        tatDragMode = activeToneCurveMode
        tatDragSampleX = sampledX
        tatDragLastDeltaY = 0
        tatDragAccumulatedDeltaY = 0
        tatDragFineAccumulatedY = 0
        onEditingChanged(true)

        var updated = photo.settings
        if !updated.toneCurve.isEnabled {
            updated.toneCurve.isEnabled = true
        }
        tatDragBaselineCurve = updated.toneCurve

        if let ch = tatDragMode.pointChannel {
            var pts = updated.toneCurve[ch]
            if pts.isEmpty {
                pts = ToneCurve.linearPoints
            }
            if let existingIdx = pts.enumerated().min(by: { abs($0.element.x - sampledX) < abs($1.element.x - sampledX) }),
               abs(existingIdx.element.x - sampledX) < 0.04 {
                tatDragPointIndex = existingIdx.offset
                selectedToneCurvePointIndex = existingIdx.offset
            } else {
                let minSpacing = 0.015
                let insertIdx = pts.firstIndex(where: { $0.x > sampledX }) ?? pts.count
                var finalX = min(1.0, max(0.0, sampledX))
                if insertIdx > 0 {
                    finalX = max(finalX, pts[insertIdx - 1].x + minSpacing)
                }
                if insertIdx < pts.count {
                    finalX = min(finalX, pts[insertIdx].x - minSpacing)
                }
                if insertIdx > 0 && insertIdx < pts.count && pts[insertIdx].x - pts[insertIdx - 1].x < minSpacing * 2 {
                    finalX = (pts[insertIdx - 1].x + pts[insertIdx].x) * 0.5
                }
                let evalY = ToneCurveLUT.evaluateCurve(pts, at: [finalX]).first ?? finalX
                let inserted = CurvePoint(x: finalX, y: evalY)
                pts.insert(inserted, at: insertIdx)
                pts.sort { $0.x < $1.x }
                let idx = pts.firstIndex(of: inserted) ?? min(insertIdx, pts.count - 1)
                updated.toneCurve[ch] = pts
                tatDragBaselineCurve = updated.toneCurve
                tatDragPointIndex = idx
                selectedToneCurvePointIndex = idx
                updateActiveSettings(updated)
            }
        } else {
            tatDragPointIndex = nil
            updateActiveSettings(updated)
        }
        return true
    }

    func updateToneCurveTATDrag(translationY: CGFloat, fineMode: Bool) {
        guard let photo = activePhoto,
              let baseline = tatDragBaselineCurve else {
            return
        }
        let stepY = translationY - tatDragLastDeltaY
        tatDragLastDeltaY = translationY
        let sensitivity: CGFloat = fineMode ? 0.25 : 1.0
        tatDragAccumulatedDeltaY += stepY * sensitivity

        var updated = photo.settings
        if let ch = tatDragMode.pointChannel {
            guard let idx = tatDragPointIndex, baseline[ch].indices.contains(idx) else { return }
            var pts = baseline[ch]
            let dy = Double(-tatDragAccumulatedDeltaY) * 0.0032
            pts[idx].y = min(1.0, max(0.0, pts[idx].y + dy))
            updated.toneCurve[ch] = pts
        } else {
            let w = ToneCurveLUT.parametricBasisWeights(at: tatDragSampleX, parametric: baseline.parametric)
            let maxW = max(w.shadows, w.darks, w.lights, w.highlights)
            guard maxW > 1e-4 else { return }
            let amount = Double(-tatDragAccumulatedDeltaY) * 0.60
            var p = baseline.parametric
            if w.shadows / maxW >= 0.15 {
                p.shadows = min(100.0, max(-100.0, (p.shadows + amount * (w.shadows / maxW)).rounded()))
            }
            if w.darks / maxW >= 0.15 {
                p.darks = min(100.0, max(-100.0, (p.darks + amount * (w.darks / maxW)).rounded()))
            }
            if w.lights / maxW >= 0.15 {
                p.lights = min(100.0, max(-100.0, (p.lights + amount * (w.lights / maxW)).rounded()))
            }
            if w.highlights / maxW >= 0.15 {
                p.highlights = min(100.0, max(-100.0, (p.highlights + amount * (w.highlights / maxW)).rounded()))
            }
            updated.toneCurve.parametric = p
        }
        updateActiveSettings(updated)
    }

    func endToneCurveTATDrag() {
        guard tatDragBaselineCurve != nil else { return }
        tatDragBaselineCurve = nil
        tatDragPointIndex = nil
        tatDragLastDeltaY = 0
        tatDragAccumulatedDeltaY = 0
        onEditingChanged(false)
    }

    func nudgeSelectedToneCurvePoint(dx255: Int, dy255: Int) -> Bool {
        guard activeModule == .develop,
              let ch = activeToneCurveMode.pointChannel,
              let photo = activePhoto,
              let idx = selectedToneCurvePointIndex,
              photo.settings.toneCurve[ch].indices.contains(idx) else {
            return false
        }
        var pts = photo.settings.toneCurve[ch]
        let current = pts[idx]
        let minSpacing = 0.015
        let minX: Double = idx == 0 ? 0.0 : pts[idx - 1].x + minSpacing
        let maxX: Double = idx == pts.count - 1 ? 1.0 : pts[idx + 1].x - minSpacing
        let nextX: Double
        if idx == 0 || idx == pts.count - 1 {
            nextX = current.x
        } else {
            let candidateX = (Double((current.x * 255.0).rounded()) + Double(dx255)) / 255.0
            nextX = min(max(candidateX, minX), max(minX, maxX))
        }
        let candidateY = (Double((current.y * 255.0).rounded()) + Double(dy255)) / 255.0
        let nextY = min(1.0, max(0.0, candidateY))

        var updated = photo.settings
        pts[idx] = CurvePoint(x: nextX, y: nextY)
        updated.toneCurve[ch] = pts
        onEditingChanged(true)
        updateActiveSettings(updated)
        onEditingChanged(false)
        return true
    }

    func deleteSelectedToneCurvePoint() -> Bool {
        guard activeModule == .develop,
              let ch = activeToneCurveMode.pointChannel,
              let photo = activePhoto,
              let idx = selectedToneCurvePointIndex else {
            return false
        }
        var pts = photo.settings.toneCurve[ch]
        guard pts.indices.contains(idx), idx > 0, idx < pts.count - 1, pts.count > 2 else {
            return false
        }
        var updated = photo.settings
        pts.remove(at: idx)
        updated.toneCurve[ch] = pts
        selectedToneCurvePointIndex = nil
        onEditingChanged(true)
        updateActiveSettings(updated)
        onEditingChanged(false)
        return true
    }

    func resetAllSettings() {
        activePresetID = nil
        presetIntensity = 1.0
        presetBaselineSettings = nil
        let targets = targetPhotosForBatchAction
        guard !targets.isEmpty else { return }
        var changedCount = 0
        for target in targets {
            if !target.settings.isDefault {
                target.settings = .default
                target.recordHistory(label: "Reset All", newSettings: .default)
                scheduleSidecarSave(for: target)
                changedCount += 1
            }
        }
        if changedCount > 0 {
            objectWillChange.send()
        }
        if activeModule == .develop {
            scheduleRender(immediatePreview: true)
        }
        if changedCount > 0 {
            showToast("Reset settings")
        }
    }

    func rotateClockwise() {
        rotate(quarterTurnsDelta: 1, label: "Rotate 90° CW")
    }

    func rotateCounterClockwise() {
        rotate(quarterTurnsDelta: 3, label: "Rotate 90° CCW")
    }

    private func rotate(quarterTurnsDelta: Int, label: String) {
        let targets = targetPhotosForBatchAction
        guard !targets.isEmpty else { return }
        for target in targets {
            var updated = target.settings
            updated.crop.quarterTurns = ((updated.crop.quarterTurns + quarterTurnsDelta) % 4 + 4) % 4
            target.settings = updated
            target.recordHistory(label: label, newSettings: updated)
            scheduleSidecarSave(for: target)
        }
        objectWillChange.send()
        if activeModule == .develop {
            scheduleRender(immediatePreview: true)
        }
        showToast(label)
    }

    // MARK: - Delete (Remove from Library / Move to Trash)

    func requestDeleteSelectedPhotos() {
        let targets = targetPhotosForBatchAction
        guard !targets.isEmpty else { return }
        requestDeletePhotos(targets)
    }

    func requestDeletePhotos(_ targets: [PhotoItem]) {
        guard !targets.isEmpty else { return }
        let title = targets.count == 1
            ? "Delete \"\(targets[0].filename)\"?"
            : "Delete \(targets.count) Photos?"
        presentDeleteConfirmation(for: targets, title: title)
    }

    private func presentDeleteConfirmation(for targets: [PhotoItem], title: String) {
        pendingDeleteVideos = []
        pendingDeletePhotos = targets
        pendingDeleteTitle = title
        isDeleteConfirmationPresented = true
    }

    private func presentVideoDeleteConfirmation(for targets: [VideoItem], title: String) {
        pendingDeletePhotos = []
        pendingDeleteVideos = targets
        pendingDeleteTitle = title
        isDeleteConfirmationPresented = true
    }

    func cancelPendingDelete() {
        pendingDeletePhotos = []
        pendingDeleteVideos = []
        pendingDeleteTitle = ""
        isDeleteConfirmationPresented = false
    }

    func confirmMovePendingToTrash() {
        if !pendingDeleteVideos.isEmpty {
            let targets = pendingDeleteVideos
            cancelPendingDelete()
            videoWorkspace.moveVideosToTrash(targets)
        } else if !pendingDeletePhotos.isEmpty {
            movePhotosToTrash(pendingDeletePhotos)
        } else {
            cancelPendingDelete()
        }
    }

    func confirmRemovePendingFromLibrary() {
        if !pendingDeleteVideos.isEmpty {
            let targets = pendingDeleteVideos
            cancelPendingDelete()
            videoWorkspace.removeVideosFromLibrary(targets)
        } else if !pendingDeletePhotos.isEmpty {
            removePhotosFromLibrary(pendingDeletePhotos)
        } else {
            cancelPendingDelete()
        }
    }

    func removePhotosFromLibrary(_ targets: [PhotoItem]) {
        guard !targets.isEmpty else {
            cancelPendingDelete()
            return
        }
        let dir = workspaceDirectory
        for target in targets {
            inFlightSourceLoads[target.id]?.cancel()
            inFlightSourceLoads.removeValue(forKey: target.id)
            sidecarSaveTasks[target.id]?.cancel()
            sidecarSaveTasks.removeValue(forKey: target.id)
            if let dir {
                CatalogStore.deleteThumbnail(for: target.id, in: dir)
                PreviewPyramidStore.deletePreviews(for: target.id, in: dir)
                MaskStore.deleteMasks(for: target.id, in: dir)
            }
            removeFromLRUCaches(photoID: target.id)
        }
        finalizeRemoval(of: targets)
        cancelPendingDelete()
        showToast("Removed \(targets.count) photo\(targets.count == 1 ? "" : "s") from library")
    }

    func movePhotosToTrash(_ targets: [PhotoItem]) {
        guard !targets.isEmpty else {
            cancelPendingDelete()
            return
        }

        let fm = FileManager.default
        let dir = workspaceDirectory
        var trashed: [PhotoItem] = []
        var firstError: String?

        for target in targets {
            inFlightSourceLoads[target.id]?.cancel()
            inFlightSourceLoads.removeValue(forKey: target.id)
            sidecarSaveTasks[target.id]?.cancel()
            sidecarSaveTasks.removeValue(forKey: target.id)

            do {
                if fm.fileExists(atPath: target.url.path) {
                    try fm.trashItem(at: target.url, resultingItemURL: nil)
                }
                trashed.append(target)

                let sidecarURL = SidecarStore.sidecarURL(for: target.url)
                if fm.fileExists(atPath: sidecarURL.path) {
                    try? fm.trashItem(at: sidecarURL, resultingItemURL: nil)
                }
                if let dir {
                    CatalogStore.deleteThumbnail(for: target.id, in: dir)
                    PreviewPyramidStore.deletePreviews(for: target.id, in: dir)
                    MaskStore.deleteMasks(for: target.id, in: dir)
                }
                removeFromLRUCaches(photoID: target.id)
            } catch {
                if firstError == nil {
                    firstError = "\(target.filename): \(error.localizedDescription)"
                }
            }
        }

        if !trashed.isEmpty {
            finalizeRemoval(of: trashed)
        }
        cancelPendingDelete()

        if let firstError {
            if trashed.isEmpty {
                showToast("Could not move to Trash: \(firstError)")
            } else {
                showToast("Moved \(trashed.count) to Trash; failed: \(firstError)")
            }
        } else {
            showToast("Moved \(trashed.count) photo\(trashed.count == 1 ? "" : "s") to Trash")
        }
    }

    private func finalizeRemoval(of targets: [PhotoItem]) {
        let targetIDs = Set(targets.map(\.id))
        let activeWasRemoved = activePhotoID.map { targetIDs.contains($0) } ?? false
        let nextActiveID = MediaFilterEngine.nextActiveAfterRemoving(
            targetIDs: targetIDs,
            filtered: filteredPhotos,
            all: sortedPhotos,
            activeID: activePhotoID,
            preferFallbackInAll: activeModule == .develop
        )

        photos.removeAll { targetIDs.contains($0.id) }
        selectedPhotoIDs.subtract(targetIDs)

        if activeWasRemoved {
            dragBaselineSettings = nil
            isDraggingSlider = false
            cancelRenders()
            activePhotoID = nextActiveID
            if let nextActiveID, selectedPhotoIDs.isEmpty {
                selectedPhotoIDs = [nextActiveID]
            }
            if activePhotoID == nil {
                fullQualityRenderedKey = nil
                publishCanvasCIImage(nil)
                navigatorPreviewImage = nil
                histogram = nil
                isCropToolActive = false
                resetZoom()
                showBeforeAfter = false
            } else if activeModule == .develop {
                fullQualityRenderedKey = nil
                histogram = nil
                if let nextPhoto = activePhoto {
                    presentImmediateCachedPreviewIfAvailable(for: nextPhoto)
                } else {
                    publishCanvasCIImage(nil)
                    navigatorPreviewImage = nil
                }
                scheduleRender(immediatePreview: true)
            }
        } else if activePhotoID == nil, let first = filteredPhotos.first ?? sortedPhotos.first {
            activePhotoID = first.id
            if selectedPhotoIDs.isEmpty {
                selectedPhotoIDs = [first.id]
            }
        }
        scheduleCatalogSave()
    }

    // MARK: - Developer Rebuild & Restart

    func triggerDevRebuildAndRestart() {
        devRestartService.triggerRebuildAndRestart(appState: self)
    }

    func flushPendingPersistenceForRestart() async {
        catalogSaveTask?.cancel()
        catalogSaveTask = nil

        var itemIDsToFlush = Set(sidecarSaveTasks.keys)
        for (_, task) in sidecarSaveTasks {
            task.cancel()
        }
        sidecarSaveTasks.removeAll()
        if let activeID = activePhotoID {
            itemIDsToFlush.insert(activeID)
        }

        let sidecarsToWrite: [(URL, SidecarDocument)] = photos
            .filter { itemIDsToFlush.contains($0.id) }
            .map { ($0.url, $0.sidecarDocument) }
        let hasSidecarStorage = SidecarStore.storageDirectory != nil
        let canSaveCatalog = hasValidWorkspaceDirectory
        let catalogDir = workspaceDirectory
        let snapshot = canSaveCatalog ? makeCatalogSnapshot() : nil

        await Task.detached(priority: .userInitiated) {
            if hasSidecarStorage {
                for (url, doc) in sidecarsToWrite {
                    try? SidecarStore.save(doc, for: url)
                }
            }
            if let catalogDir, let snapshot {
                try? CatalogStore.save(snapshot, to: catalogDir)
            }
        }.value
    }

    // MARK: - Catalog & Sidecar Autosave

    private func makeCatalogSnapshot() -> CatalogDocument {
        let activeFilterFlag = videoWorkspace.flagFilter.rawValue
        let activeMinRating = (mediaMode == .video) ? videoWorkspace.minimumRating : minimumRating
        let activeThumbSize = (mediaMode == .video) ? videoWorkspace.thumbnailSize : thumbnailSize

        return CatalogDocument(
            version: 1,
            updatedAt: Date(),
            filterState: CatalogFilterState(
                flagFilter: activeFilterFlag,
                minimumRating: activeMinRating,
                thumbnailSize: activeThumbSize
            ),
            activePhotoID: activePhotoID,
            photos: photos.map { $0.toCatalogRecord() },
            videos: videoWorkspace.videos.map { $0.toCatalogRecord() },
            activeVideoID: videoWorkspace.activeVideoID,
            mediaMode: mediaMode,
            timeline: videoWorkspace.timeline,
            lastMobileHandoff: lastMobileHandoff,
            linkedMobileProjectID: linkedMobileProjectID,
            albumSyncID: albumSyncID ?? linkedMobileProjectID ?? UUID(),
            lastBidirectionalSyncAt: lastBidirectionalSyncAt
        )
    }

    private func scheduleCatalogSave() {
        guard !isRestoringCatalog, hasValidWorkspaceDirectory, let dir = workspaceDirectory else { return }
        let shouldTriggerLiveSync = !isApplyingRemoteSync
        catalogSaveTask?.cancel()
        catalogSaveTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(350))
            } catch {
                return
            }
            guard let self, !Task.isCancelled else { return }
            let snapshot = self.makeCatalogSnapshot()
            await Task.detached(priority: .utility) {
                try? CatalogStore.save(snapshot, to: dir)
            }.value
            if shouldTriggerLiveSync && !self.isApplyingRemoteSync {
                self.lanSync.scheduleSilentAutoPushIfOnline()
            }
        }
    }

    private func scheduleSidecarSave(for item: PhotoItem) {
        scheduleCatalogSave()
        guard hasValidWorkspaceDirectory, SidecarStore.storageDirectory != nil else { return }
        let itemID = item.id
        let url = item.url
        sidecarSaveTasks[itemID]?.cancel()
        sidecarSaveTasks[itemID] = Task { [weak self, weak item] in
            do {
                try await Task.sleep(for: .milliseconds(500))
            } catch {
                return
            }
            guard let item, !Task.isCancelled else { return }
            let doc = item.sidecarDocument
            await Task.detached(priority: .utility) {
                try? SidecarStore.save(doc, for: url)
            }.value
            self?.sidecarSaveTasks.removeValue(forKey: itemID)
        }
    }

    // MARK: - Async Rendering Pipeline & Caches

    func cancelPrefetch() {
        prefetchTask?.cancel()
        prefetchTask = nil
    }

    func cancelRenders() {
        renderGeneration &+= 1
        pendingRenderRequest = nil
        previewLoopID = nil
        previewLoopTask?.cancel()
        previewLoopTask = nil
        isPreviewRenderInFlight = false
        fullRenderTask?.cancel()
        fullRenderTask = nil
        panRefineTask?.cancel()
        panRefineTask = nil
        histogramTask?.cancel()
        histogramTask = nil
        navigatorPreviewTask?.cancel()
        navigatorPreviewTask = nil
        detailLoupeTask?.cancel()
        detailLoupeTask = nil
        cancelPrefetch()
        isRendering = false
    }

    private func clearAllLRUCaches() {
        for (_, item) in halfDecodeLRU.removeAll() {
            item.pipeline?.evictAllDecodedCaches()
            item.source?.evictAllDecodedCaches()
        }
        for (_, item) in fullDecodeLRU.removeAll() {
            item.pipeline?.evictFullResolutionCache()
            item.source?.evictFullResolutionCache()
        }
    }

    private func removeFromLRUCaches(photoID: UUID) {
        if let half = halfDecodeLRU.remove(photoID) {
            half.pipeline?.evictAllDecodedCaches()
            half.source?.evictAllDecodedCaches()
        }
        if let full = fullDecodeLRU.remove(photoID) {
            full.pipeline?.evictFullResolutionCache()
            full.source?.evictFullResolutionCache()
        }
    }

    private func touchHalfDecodeLRU(_ photo: PhotoItem) {
        let evicted = halfDecodeLRU.set(photo.id, value: photo)
        for (_, oldItem) in evicted where oldItem.id != photo.id {
            oldItem.pipeline?.evictAllDecodedCaches()
            oldItem.source?.evictAllDecodedCaches()
        }
    }

    private func touchFullDecodeLRU(_ photo: PhotoItem) {
        touchHalfDecodeLRU(photo)
        let evicted = fullDecodeLRU.set(photo.id, value: photo)
        for (_, oldItem) in evicted where oldItem.id != photo.id {
            oldItem.pipeline?.evictFullResolutionCache()
            oldItem.source?.evictFullResolutionCache()
        }
    }

    private func effectiveNativeSize(for photo: PhotoItem?) -> CGSize? {
        guard let photo else { return nil }
        if let native = photo.source?.nativeSize, native.width > 0, native.height > 0 {
            return native
        }
        if let meta = photo.metadata, meta.pixelWidth > 0, meta.pixelHeight > 0 {
            return CGSize(width: meta.pixelWidth, height: meta.pixelHeight)
        }
        return nil
    }

    private func publishCanvasCIImage(_ ciImage: CIImage?, isInteractiveDrag: Bool = false) {
        currentCanvasCIImage = ciImage
        let validImage: CIImage? = if let ciImage, !ciImage.extent.isEmpty, !ciImage.extent.isInfinite {
            ciImage
        } else {
            nil
        }

        let hasCanvas = (validImage != nil)
        if hasRenderedCanvas != hasCanvas {
            hasRenderedCanvas = hasCanvas
        }

        let nextSize: CGSize = validImage?.extent.size ?? .zero
        if abs(renderedImageSize.width - nextSize.width) > 0.5 ||
            abs(renderedImageSize.height - nextSize.height) > 0.5 {
            renderedImageSize = nextSize
        }

        let rubylith = activeRubylithMask
        let crop = activePhoto?.settings.crop ?? .none
        let showHL = showHighlightClipping
        let showSH = showShadowClipping
        let maskDir = workspaceDirectory
        let cropActive = isCropToolActive
        let fullscreen = isFullscreenPreview

        canvasFrameBus.update(contentChanged: true) { state in
            state.ciImage = validImage
            state.rubylithMask = rubylith
            state.cropSettings = crop
            state.maskBaseDirectory = maskDir
            state.showHighlightClipping = showHL
            state.showShadowClipping = showSH
            state.isCropToolActive = cropActive
            state.isFullscreenPreview = fullscreen
            state.isInteractiveDrag = isInteractiveDrag
        }
    }

    private func presentImmediateCachedPreviewIfAvailable(for photo: PhotoItem) {
        // Level 0 instant fallback so photo switches never flash a blank screen
        if let thumb = photo.thumbnail {
            navigatorPreviewImage = thumb
            publishCanvasCIImage(CIImage(cgImage: thumb))
        } else {
            navigatorPreviewImage = nil
            publishCanvasCIImage(nil)
        }
    }

    private func fittedLongEdge(for photo: PhotoItem, settings: EditSettings) -> Int {
        fittedLongEdge(
            for: photo,
            settings: settings,
            pixelSize: canvasPixelSize,
            measured: hasMeasuredCanvasPixelSize
        )
    }

    private func fittedLongEdge(
        for photo: PhotoItem,
        settings: EditSettings,
        pixelSize: CGSize,
        measured: Bool
    ) -> Int {
        let rawTarget: CGFloat
        if !measured || pixelSize.width <= 1 || pixelSize.height <= 1 {
            rawTarget = 2048
        } else if let native = effectiveNativeSize(for: photo) {
            let turns = ((settings.crop.quarterTurns % 4) + 4) % 4
            let oriented = (turns % 2 == 1)
                ? CGSize(width: native.height, height: native.width)
                : native
            let fitScale = min(
                max(1, pixelSize.width) / oriented.width,
                max(1, pixelSize.height) / oriented.height
            )
            rawTarget = max(oriented.width, oriented.height) * fitScale
        } else {
            rawTarget = max(pixelSize.width, pixelSize.height)
        }

        let bucket: Int
        if rawTarget <= 1400 {
            bucket = 1600
        } else if rawTarget <= 2200 {
            bucket = 2048
        } else {
            bucket = 2560
        }

        if let native = effectiveNativeSize(for: photo) {
            let nativeLong = Int(max(native.width, native.height).rounded())
            if nativeLong > 0 {
                return min(bucket, nativeLong)
            }
        }
        return bucket
    }

    func scheduleRender(immediatePreview: Bool) {
        guard activeModule == .develop, let photo = activePhoto else { return }

        cancelPrefetch()
        fullRenderTask?.cancel()
        fullRenderTask = nil
        panRefineTask?.cancel()
        panRefineTask = nil
        renderGeneration &+= 1
        let generation = renderGeneration

        let effectiveSettings = showBeforeAfter ? EditSettings.default : photo.settings
        let uncropped = isCropToolActive && !showBeforeAfter
        let showMask = showSharpeningMaskPreview && !showBeforeAfter
        let vizSwatch = activePointColorVisualizationSwatch
        // Keep maxPixelSize stable across drag vs release so EditPipeline's persistent GPU base MTLTexture always hits.
        let maxPixelSize = fittedLongEdge(for: photo, settings: effectiveSettings)
        let isDrag = isDraggingSlider && !immediatePreview

        pendingRenderRequest = PendingRenderRequest(
            photo: photo,
            settings: effectiveSettings,
            uncropped: uncropped,
            maxPixelSize: maxPixelSize,
            showSharpeningMask: showMask,
            visualizePointColorSwatch: vizSwatch,
            isInteractiveDrag: isDrag,
            generation: generation
        )

        if !isPreviewRenderInFlight {
            startPreviewLoop()
        }
        if isDetailLoupeVisible {
            scheduleDetailLoupeRender(immediate: immediatePreview || !isDrag)
        }
    }

    private func startPreviewLoop() {
        let loopID = UUID()
        previewLoopID = loopID
        isPreviewRenderInFlight = true
        previewLoopTask?.cancel()

        previewLoopTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.previewLoopID == loopID {
                    self.isPreviewRenderInFlight = false
                    self.previewLoopTask = nil
                    self.previewLoopID = nil
                }
            }

            while !Task.isCancelled, self.previewLoopID == loopID {
                guard let request = self.pendingRenderRequest else { break }
                self.pendingRenderRequest = nil

                guard self.activeModule == .develop,
                      self.activePhotoID == request.photo.id else {
                    continue
                }

                let effectiveSettings = request.settings
                let uncropped = request.uncropped
                let maxPixelSize = request.maxPixelSize
                let showMask = request.showSharpeningMask
                let vizSwatch = request.visualizePointColorSwatch
                let isInteractive = request.isInteractiveDrag

                if !isInteractive && !self.hasRenderedCanvas {
                    self.isRendering = true
                }

                // Launch Level 0 fast embedded preview concurrently BEFORE RawImageSource.init / LibRaw probe
                let photoURL = request.photo.url
                let needsFastEmbedded = !isInteractive
                    && request.photo.pipeline == nil
                    && max(self.renderedImageSize.width, self.renderedImageSize.height) < 900
                    && effectiveSettings.crop.isIdentityRect

                var fastEmbeddedTask: Task<Void, Never>?
                if needsFastEmbedded {
                    let targetPhotoID = request.photo.id
                    let targetGeneration = request.generation
                    fastEmbeddedTask = Task { [weak self] in
                        let embeddedCG = await Task.detached(priority: .userInitiated) {
                            RawImageSource.fastEmbeddedPreview(from: photoURL, maxPixelSize: 2048)
                        }.value
                        guard let self,
                              !Task.isCancelled,
                              self.previewLoopID == loopID,
                              self.activeModule == .develop,
                              self.activePhotoID == targetPhotoID,
                              self.pendingRenderRequest == nil,
                              max(self.renderedImageSize.width, self.renderedImageSize.height) < 900,
                              let embeddedCG else {
                            return
                        }
                        let embeddedCI = CIImage(cgImage: embeddedCG)
                        self.publishCanvasCIImage(embeddedCI)
                        if self.navigatorPreviewImage == nil {
                            self.navigatorPreviewImage = embeddedCG
                        }
                        if self.histogram == nil {
                            self.scheduleHistogramUpdate(
                                from: embeddedCI,
                                photoID: targetPhotoID,
                                generation: targetGeneration,
                                isInteractiveDrag: false
                            )
                        }
                        self.isRendering = false
                    }
                }

                guard let pipeline = await self.ensureSourceLoaded(for: request.photo) else {
                    fastEmbeddedTask?.cancel()
                    if self.previewLoopID == loopID && self.isRendering {
                        self.isRendering = false
                    }
                    continue
                }

                guard !Task.isCancelled,
                      self.previewLoopID == loopID,
                      self.activeModule == .develop,
                      self.activePhotoID == request.photo.id else {
                    fastEmbeddedTask?.cancel()
                    if self.previewLoopID == loopID && self.isRendering {
                        self.isRendering = false
                    }
                    continue
                }

                // Level 0 Embedded JPEG quick-first-frame when source is loaded but preview GPU base texture isn't baked yet
                let currentEdge = max(self.renderedImageSize.width, self.renderedImageSize.height)
                if !needsFastEmbedded,
                    !isInteractive,
                    currentEdge < 900,
                    !pipeline.hasCachedPreviewBase,
                    !pipeline.source.hasCachedHalfLibRaw,
                    effectiveSettings.crop.isIdentityRect {
                    let embeddedCG = await Task.detached(priority: .userInitiated) {
                        pipeline.source.embeddedPreview(maxPixelSize: 2048)
                    }.value
                    if !Task.isCancelled,
                       self.previewLoopID == loopID,
                       self.activeModule == .develop,
                       self.activePhotoID == request.photo.id,
                       self.pendingRenderRequest == nil,
                       let embeddedCG {
                        let embeddedCI = CIImage(cgImage: embeddedCG)
                        self.publishCanvasCIImage(embeddedCI)
                        if self.navigatorPreviewImage == nil {
                            self.navigatorPreviewImage = embeddedCG
                        }
                        if self.histogram == nil {
                            self.scheduleHistogramUpdate(
                                from: embeddedCI,
                                photoID: request.photo.id,
                                generation: request.generation,
                                isInteractiveDrag: false
                            )
                        }
                        self.isRendering = false
                    }
                }

                self.touchHalfDecodeLRU(request.photo)
                let photoFilename = request.photo.filename

                let renderOutcome: (CIImage?, String?) = await Task.detached(priority: .userInitiated) {
                    if Task.isCancelled { return (nil, nil) }
                    do {
                        let quality = RenderQuality.preview(maxPixelSize: maxPixelSize)
                        let rendered = try pipeline.renderForDisplay(
                            effectiveSettings,
                            quality: quality,
                            includeCrop: !uncropped,
                            overlays: CanvasOverlayOptions(
                                showSharpeningMask: showMask,
                                visualizePointColorSwatch: vizSwatch
                            ),
                            interactive: isInteractive
                        )
                        return (rendered, nil)
                    } catch {
                        NSLog("Veyo: Preview render failed for %@: %@", photoFilename, error.localizedDescription)
                        return (nil, error.localizedDescription)
                    }
                }.value

                fastEmbeddedTask?.cancel()

                guard !Task.isCancelled,
                      self.previewLoopID == loopID,
                      self.activeModule == .develop,
                      self.activePhotoID == request.photo.id else {
                    continue
                }

                if let pending = self.pendingRenderRequest, pending.photo.id != request.photo.id {
                    continue
                }

                if let ciImage = renderOutcome.0 {
                    request.photo.loadError = nil
                    self.fullQualityRenderedKey = nil
                    self.publishCanvasCIImage(ciImage, isInteractiveDrag: isInteractive)
                    if !showMask && vizSwatch == nil {
                        self.scheduleHistogramUpdate(
                            from: ciImage,
                            photoID: request.photo.id,
                            generation: request.generation,
                            isInteractiveDrag: isInteractive
                        )
                        if !isInteractive {
                            self.scheduleNavigatorPreviewUpdate(
                                from: ciImage,
                                photoID: request.photo.id,
                                generation: request.generation
                            )
                            self.scheduleRefinedSceneAnalysisIfNeeded(
                                for: request.photo.id,
                                from: ciImage
                            )
                        }
                    }
                } else if let errorMessage = renderOutcome.1, !self.hasRenderedCanvas {
                    request.photo.loadError = errorMessage
                }
                if self.isRendering {
                    self.isRendering = false
                }

                self.finishPreviewStep(request: request)
            }
        }
    }

    private func finishPreviewStep(request: PendingRenderRequest) {
        guard pendingRenderRequest == nil,
              !isDraggingSlider,
              !isPinchingZoom,
              !showSharpeningMaskPreview,
              activePointColorVisualizationSwatch == nil else {
            return
        }
        if needsFullQuality && !isCropToolActive {
            scheduleFullQualityRefine(immediate: false, delayMilliseconds: 250, forGeneration: request.generation)
        } else if !isCropToolActive {
            scheduleLookaheadPrefetch(around: request.photo.id)
        }
    }

    // MARK: - On-Device Scene & Optical Cue Analysis (Two-Stage)

    /// Stage 1 (Import / Catalog Load): enqueues low-priority preliminary tagging from the 480px thumbnail
    /// so tags are already ready before the user opens or flips to the photo.
    private func enqueuePreliminarySceneTag(for photoID: UUID, thumbnail: CGImage) {
        guard sceneAnalysisCache[photoID] == nil,
              !scenePretagQueuedIDs.contains(photoID) else {
            return
        }
        scenePretagQueuedIDs.insert(photoID)
        scenePretagQueue.append((photoID, thumbnail))
        startScenePretagWorkerIfNeeded()
    }

    private func startScenePretagWorkerIfNeeded() {
        guard scenePretagTask == nil else { return }
        scenePretagTask = Task { [weak self] in
            defer { self?.scenePretagTask = nil }
            while let self, !Task.isCancelled {
                guard !self.scenePretagQueue.isEmpty else { break }
                let (photoID, thumb) = self.scenePretagQueue.removeFirst()
                self.scenePretagQueuedIDs.remove(photoID)
                if self.sceneAnalysisCache[photoID] != nil { continue }
                let result: PhotoSceneAnalysisResult? = await Task.detached(priority: .background) {
                    if Task.isCancelled { return nil }
                    return PhotoSceneAnalyzer().analyze(
                        cgImage: thumb,
                        includeForegroundMask: false
                    )
                }.value
                if Task.isCancelled { break }
                if let result, self.sceneAnalysisCache[photoID] == nil {
                    self.sceneAnalysisCache[photoID] = result
                }
                await Task.yield()
            }
        }
    }

    /// Fast immediate preliminary pass for the active photo when switching quickly before background pre-tag reaches it.
    private func schedulePreliminaryActiveSceneAnalysis(for photoID: UUID, thumbnail: CGImage) {
        guard sceneAnalysisCache[photoID] == nil else { return }
        sceneAnalysisTask?.cancel()
        sceneAnalysisInFlightPhotoID = photoID
        sceneAnalysisTask = Task { [weak self] in
            let result: PhotoSceneAnalysisResult? = await Task.detached(priority: .userInitiated) {
                if Task.isCancelled { return nil }
                return PhotoSceneAnalyzer().analyze(
                    cgImage: thumbnail,
                    includeForegroundMask: false
                )
            }.value
            guard let self else { return }
            if self.sceneAnalysisInFlightPhotoID == photoID {
                self.sceneAnalysisInFlightPhotoID = nil
            }
            guard !Task.isCancelled, let result else { return }
            if self.sceneAnalysisCache[photoID] == nil {
                self.sceneAnalysisCache[photoID] = result
            }
        }
    }

    /// Stage 2 (Debounced Refine): after the user settles on a photo and its preview renders,
    /// runs the full pass (including neural foreground instance mask) to refine subtle close-ups & optical cues.
    func scheduleRefinedSceneAnalysisIfNeeded(for photoID: UUID, from ciImage: CIImage) {
        guard !refinedScenePhotoIDs.contains(photoID),
              sceneAnalysisInFlightPhotoID != photoID else {
            return
        }
        sceneAnalysisTask?.cancel()
        sceneAnalysisInFlightPhotoID = photoID
        sceneAnalysisTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 180_000_000)
            guard let self, !Task.isCancelled, self.activePhotoID == photoID else {
                if self?.sceneAnalysisInFlightPhotoID == photoID {
                    self?.sceneAnalysisInFlightPhotoID = nil
                }
                return
            }
            let result: PhotoSceneAnalysisResult? = await Task.detached(priority: .utility) {
                if Task.isCancelled { return nil }
                return PhotoSceneAnalyzer().analyze(
                    ciImage: ciImage,
                    ciContext: RenderContext.shared.histogramCIContext,
                    includeForegroundMask: true
                )
            }.value
            if self.sceneAnalysisInFlightPhotoID == photoID {
                self.sceneAnalysisInFlightPhotoID = nil
            }
            guard !Task.isCancelled, let result else { return }
            self.refinedScenePhotoIDs.insert(photoID)
            self.sceneAnalysisCache[photoID] = result
        }
    }

    // MARK: - Smart Photo Filter (Focus Culling & Registered Persons)

    private static var registeredPersonsFileURL: URL? {
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        let dir = base.appendingPathComponent("Veyo", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("registered_persons.json")
    }

    private func loadRegisteredPersonsIfNeeded() {
        guard !hasLoadedRegisteredPersons else { return }
        hasLoadedRegisteredPersons = true
        guard let url = Self.registeredPersonsFileURL,
              let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([RegisteredPersonProfile].self, from: data) else {
            return
        }
        registeredPersons = decoded
    }

    private func saveRegisteredPersons() {
        let snapshot = registeredPersons
        guard let url = Self.registeredPersonsFileURL else { return }
        Task.detached(priority: .utility) {
            guard let data = try? JSONEncoder().encode(snapshot) else {
                return
            }
            try? data.write(to: url, options: .atomic)
        }
    }

    func openSmartFilterSheet() {
        guard !photos.isEmpty else {
            showToast("当前相册暂无可筛选的照片")
            return
        }
        loadRegisteredPersonsIfNeeded()
        isSmartFilterSheetPresented = true
    }

    func startSmartFilterScan(forceRescan: Bool = false) {
        let targets = photos.filter { !$0.isMissing }
        guard !targets.isEmpty else { return }

        loadRegisteredPersonsIfNeeded()
        smartFilterTask?.cancel()
        if forceRescan {
            smartFilterResults.removeAll()
        }

        let pending: [(id: UUID, url: URL, fallbackThumb: CGImage?)] = targets.compactMap { photo in
            if !forceRescan, smartFilterResults[photo.id] != nil {
                return nil
            }
            return (photo.id, photo.url, photo.thumbnail)
        }

        guard !pending.isEmpty else {
            isRunningSmartFilter = false
            smartFilterProgressCompleted = targets.count
            smartFilterProgressTotal = targets.count
            return
        }

        isRunningSmartFilter = true
        smartFilterProgressTotal = targets.count
        smartFilterProgressCompleted = targets.count - pending.count

        smartFilterTask = Task { [weak self] in
            guard let self else { return }
            let engine = PhotoFocusCullingEngine()

            await withTaskGroup(of: PhotoFocusAnalysisResult?.self) { group in
                var iterator = pending.makeIterator()
                let maxConcurrent = 3

                func enqueueNext() {
                    guard !Task.isCancelled, let item = iterator.next() else { return }
                    group.addTask(priority: .userInitiated) {
                        if Task.isCancelled { return nil }
                        let cgImage = await ThumbnailService.thumbnail(for: item.url, maxPixelSize: 1400)
                            ?? item.fallbackThumb
                        guard let cgImage, !Task.isCancelled else { return nil }
                        return engine.analyze(cgImage: cgImage, assetID: item.id)
                    }
                }

                for _ in 0..<maxConcurrent {
                    enqueueNext()
                }

                for await result in group {
                    if Task.isCancelled { break }
                    if let result {
                        self.smartFilterResults[result.assetID] = result
                        self.sceneAnalysisCache[result.assetID] = result.sceneAnalysisResult
                        self.refinedScenePhotoIDs.insert(result.assetID)
                    }
                    self.smartFilterProgressCompleted = min(
                        self.smartFilterProgressTotal,
                        self.smartFilterProgressCompleted + 1
                    )
                    enqueueNext()
                }
            }

            if !Task.isCancelled {
                self.isRunningSmartFilter = false
                self.smartFilterTask = nil
            }
        }
    }

    func cancelSmartFilterScan() {
        smartFilterTask?.cancel()
        smartFilterTask = nil
        isRunningSmartFilter = false
    }

    func registerPerson(name: String, fromFace face: DetectedFaceFocusResult) {
        guard let fpData = face.featurePrintData else { return }
        let avatarData = face.cropJPEGData ?? Data()
        if let idx = registeredPersons.firstIndex(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
            if !registeredPersons[idx].featurePrints.contains(fpData) {
                registeredPersons[idx].featurePrints.append(fpData)
            }
            if !avatarData.isEmpty && registeredPersons[idx].avatarJPEGData.isEmpty {
                registeredPersons[idx].avatarJPEGData = avatarData
            }
            showToast("已为「\(name)」补充人脸样本")
        } else {
            let profile = RegisteredPersonProfile(
                name: name,
                avatarJPEGData: avatarData,
                featurePrints: [fpData]
            )
            registeredPersons.append(profile)
            showToast("已注册人物「\(name)」")
        }
        saveRegisteredPersons()
    }

    func deleteRegisteredPerson(id: UUID) {
        registeredPersons.removeAll { $0.id == id }
        saveRegisteredPersons()
    }

    func applySmartFilterSelection(passedIDs: [UUID]) {
        guard !passedIDs.isEmpty else { return }
        selectedPhotoIDs = Set(passedIDs)
        if let first = passedIDs.first {
            activePhotoID = first
        }
        objectWillChange.send()
        showToast("已选中 \(passedIDs.count) 张通过智能选片的照片")
    }

    func applySmartFilterRatings(
        passedIDs: [UUID],
        failedIDs: [UUID],
        passRating: Int?,
        markFlags: Bool
    ) {
        let passedSet = Set(passedIDs)
        let failedSet = Set(failedIDs)
        for photo in photos {
            if passedSet.contains(photo.id) {
                if let passRating {
                    photo.rating = max(0, min(5, passRating))
                }
                if markFlags {
                    photo.flag = .pick
                }
                scheduleSidecarSave(for: photo)
            } else if failedSet.contains(photo.id), markFlags {
                photo.flag = .reject
                scheduleSidecarSave(for: photo)
            }
        }
        objectWillChange.send()
        if let passRating {
            showToast("已为 \(passedIDs.count) 张通过照片标记 \(passRating)★")
        } else if markFlags {
            showToast("已标旗通过 \(passedIDs.count) 张 · 标弃淘汰 \(failedIDs.count) 张")
        }
    }

    func openPhotoInDevelopFromSmartFilter(photoID: UUID) {
        isSmartFilterSheetPresented = false
        guard let photo = photos.first(where: { $0.id == photoID }) else { return }
        selectedPhotoIDs = [photo.id]
        activePhotoID = photo.id
        setModule(.develop)
    }

    // MARK: - Video Music Library & Google Drive Public Catalog

    func openMusicLibrarySheet() {
        isMusicLibrarySheetPresented = true
    }

    // MARK: - Inline GPU Metal Non-Destructive Liquify

    func liquifyDisplayRect(in canvasSize: CGSize) -> CGRect? {
        let imgSize = (renderedImageSize.width > 1 && renderedImageSize.height > 1)
            ? renderedImageSize
            : (currentCanvasCIImage?.extent.size ?? .zero)
        guard imgSize.width > 1, imgSize.height > 1, canvasSize.width > 1, canvasSize.height > 1 else {
            return nil
        }
        let padding: CGFloat = isFullscreenPreview ? 8 : 20
        let fitted = developFittedRect(imageSize: imgSize, in: canvasSize, padding: padding)
        let effectiveScale: CGFloat = isCropToolActive ? 1.0 : max(1.0, zoomState.zoomScale)
        let displaySize = CGSize(width: fitted.width * effectiveScale, height: fitted.height * effectiveScale)
        let activePan: CGSize = effectiveScale > 1.005
            ? developClampedPan(zoomState.panOffset, displaySize: displaySize, canvasSize: canvasSize)
            : .zero
        let originX = canvasSize.width * 0.5 + activePan.width - displaySize.width * 0.5
        let originY = canvasSize.height * 0.5 + activePan.height - displaySize.height * 0.5
        return CGRect(x: originX, y: originY, width: displaySize.width, height: displaySize.height)
    }

    func liquifyBrushDiameterInCanvasPoints(canvasSize: CGSize) -> CGFloat {
        guard let rect = liquifyDisplayRect(in: canvasSize) else {
            return max(12.0, CGFloat(liquifyBrushRadius) * 2.0 * 400.0)
        }
        return max(12.0, CGFloat(liquifyBrushRadius) * 2.0 * min(rect.width, rect.height))
    }

    /// Zoom and center the Develop canvas onto the currently selected AI face so the user can
    /// inspect and fine-tune facial features up close (especially useful in multi-person group photos).
    func focusZoomOnSelectedLiquifyFace() {
        guard activeModule == .develop, !isCropToolActive, let photo = activePhoto else { return }
        let faces = photo.settings.liquify.faceAdjustments
        guard !faces.isEmpty else { return }
        isUpdatingLiquifyFocusZoom = true
        defer { isUpdatingLiquifyFocusZoom = false }
        let targetFace: PhotoLiquifyFaceAdjustment
        if let id = selectedLiquifyFaceID, let found = faces.first(where: { $0.id == id }) {
            targetFace = found
        } else {
            targetFace = faces[0]
            selectedLiquifyFaceID = targetFace.id
        }
        isLiquifyFocusZoomActive = true
        let normRect = CGRect(
            x: targetFace.boxX,
            y: targetFace.boxY,
            width: max(0.02, targetFace.boxWidth),
            height: max(0.02, targetFace.boxHeight)
        )
        focusZoomOnNormalizedRect(normRect, targetFillFraction: 0.34)
    }

    /// Zoom and center the Develop canvas onto the currently selected AI body anchor.
    func focusZoomOnSelectedLiquifyBody() {
        guard activeModule == .develop, !isCropToolActive, let photo = activePhoto else { return }
        let bodies = photo.settings.liquify.bodyAdjustments
        guard !bodies.isEmpty else { return }
        isUpdatingLiquifyFocusZoom = true
        defer { isUpdatingLiquifyFocusZoom = false }
        let targetBody: PhotoLiquifyBodyAdjustment
        if let id = selectedLiquifyBodyID, let found = bodies.first(where: { $0.id == id }) {
            targetBody = found
        } else {
            targetBody = bodies[0]
            selectedLiquifyBodyID = targetBody.id
        }
        isLiquifyFocusZoomActive = true
        let normRect = CGRect(
            x: targetBody.boxX,
            y: targetBody.boxY,
            width: max(0.04, targetBody.boxWidth),
            height: max(0.04, targetBody.boxHeight)
        )
        focusZoomOnNormalizedRect(normRect, targetFillFraction: 0.72)
    }

    /// Sync the selected person between AI 美颜 and AI 美体 tabs, and follow-focus the canvas
    /// when the user is already in focused liquify zoom.
    private func handleLiquifyTabChanged(from oldTab: LiquifyPanelTab, to newTab: LiquifyPanelTab) {
        guard isLiquifyMode,
              activeModule == .develop,
              !isCropToolActive,
              let liquify = activePhoto?.settings.liquify else {
            return
        }

        let shouldFollowFocus = isLiquifyFocusZoomActive && zoomState.zoomScale > 1.05

        switch (oldTab, newTab) {
        case (.face, .body):
            let activeFace = liquify.faceAdjustments.first(where: { $0.id == selectedLiquifyFaceID })
                ?? liquify.faceAdjustments.first
            if let face = activeFace,
               let matchedBodyID = matchingLiquifyBodyID(for: face, in: liquify.bodyAdjustments) {
                isUpdatingLiquifyFocusZoom = true
                selectedLiquifyBodyID = matchedBodyID
                isUpdatingLiquifyFocusZoom = false
            }
            if shouldFollowFocus && !liquify.bodyAdjustments.isEmpty {
                focusZoomOnSelectedLiquifyBody()
            }

        case (.body, .face):
            let activeBody = liquify.bodyAdjustments.first(where: { $0.id == selectedLiquifyBodyID })
                ?? liquify.bodyAdjustments.first
            if let body = activeBody,
               let matchedFaceID = matchingLiquifyFaceID(for: body, in: liquify.faceAdjustments) {
                isUpdatingLiquifyFocusZoom = true
                selectedLiquifyFaceID = matchedFaceID
                isUpdatingLiquifyFocusZoom = false
            }
            if shouldFollowFocus && !liquify.faceAdjustments.isEmpty {
                focusZoomOnSelectedLiquifyFace()
            }

        default:
            break
        }
    }

    private func matchingLiquifyBodyID(
        for face: PhotoLiquifyFaceAdjustment,
        in bodies: [PhotoLiquifyBodyAdjustment]
    ) -> UUID? {
        var bestID: UUID? = nil
        var bestScore: Double = .greatestFiniteMagnitude
        for body in bodies {
            guard let score = liquifyFaceBodyMatchScore(face: face, body: body) else { continue }
            if score < bestScore {
                bestScore = score
                bestID = body.id
            }
        }
        return bestID
    }

    private func matchingLiquifyFaceID(
        for body: PhotoLiquifyBodyAdjustment,
        in faces: [PhotoLiquifyFaceAdjustment]
    ) -> UUID? {
        var bestID: UUID? = nil
        var bestScore: Double = .greatestFiniteMagnitude
        for face in faces {
            guard let score = liquifyFaceBodyMatchScore(face: face, body: body) else { continue }
            if score < bestScore {
                bestScore = score
                bestID = face.id
            }
        }
        return bestID
    }

    private func liquifyFaceBodyMatchScore(
        face: PhotoLiquifyFaceAdjustment,
        body: PhotoLiquifyBodyAdjustment
    ) -> Double? {
        let dx = face.faceCenter.x - body.headCenter.x
        let dy = face.faceCenter.y - body.headCenter.y
        let dist = hypot(dx, dy)

        let refRadius = max(face.faceRadius, body.headRadius, 0.03)
        let padX = max(body.boxWidth * 0.15, refRadius * 0.8)
        let padY = max(body.boxHeight * 0.12, refRadius * 1.2)
        let inUpperBodyBounds =
            face.faceCenter.x >= (body.boxX - padX) &&
            face.faceCenter.x <= (body.boxX + body.boxWidth + padX) &&
            face.faceCenter.y >= (body.boxY - padY) &&
            face.faceCenter.y <= (body.boxY + body.boxHeight * 0.55 + padY)

        let maxAllowedDist = max(0.18, refRadius * 4.5)
        guard dist <= maxAllowedDist || inUpperBodyBounds else {
            return nil
        }
        return inUpperBodyBounds ? dist * 0.75 : dist
    }

    private func focusZoomOnNormalizedRect(_ normRect: CGRect, targetFillFraction: CGFloat) {
        let imgSize = (renderedImageSize.width > 1 && renderedImageSize.height > 1)
            ? renderedImageSize
            : (currentCanvasCIImage?.extent.size ?? .zero)
        let canvasSize = canvasPointSize
        guard imgSize.width > 1, imgSize.height > 1, canvasSize.width > 1, canvasSize.height > 1 else {
            return
        }
        let padding: CGFloat = isFullscreenPreview ? 8 : 20
        let fitted = developFittedRect(imageSize: imgSize, in: canvasSize, padding: padding)
        let subjectW = max(1, fitted.width * normRect.width)
        let subjectH = max(1, fitted.height * normRect.height)
        let scaleForW = (canvasSize.width * targetFillFraction) / subjectW
        let scaleForH = (canvasSize.height * targetFillFraction) / subjectH
        let targetScale = max(1.5, min(8.0, min(scaleForW, scaleForH)))

        let center = CGPoint(
            x: min(max(normRect.midX, 0.0), 1.0),
            y: min(max(normRect.midY, 0.0), 1.0)
        )
        let rawPan = ViewportCropMath.panOffset(
            forNormalizedCenter: center,
            fittedSize: fitted.size,
            zoomScale: targetScale
        )
        let displaySize = CGSize(
            width: fitted.width * targetScale,
            height: fitted.height * targetScale
        )
        let clampedPan = developClampedPan(rawPan, displaySize: displaySize, canvasSize: canvasSize)

        zoomState.isPinchingZoom = false
        zoomState.isZoomedTo100 = false
        zoomState.updateViewport { zoom in
            zoom.zoomScale = targetScale
            zoom.panOffset = clampedPan
            zoom.dragStartPan = clampedPan
        }
        scheduleFullQualityRefine(immediate: true)
    }

    private func normalizedLiquifyPoint(forCanvasPoint localPt: CGPoint, canvasSize: CGSize) -> PhotoLiquifyPoint? {
        guard let rect = liquifyDisplayRect(in: canvasSize), rect.width > 1, rect.height > 1 else {
            return nil
        }
        let nx = Double((localPt.x - rect.minX) / rect.width)
        let ny = Double((localPt.y - rect.minY) / rect.height)
        guard nx >= -0.04 && nx <= 1.04 && ny >= -0.04 && ny <= 1.04 else {
            return nil
        }
        return PhotoLiquifyPoint(x: nx, y: ny)
    }

    @discardableResult
    func beginLiquifyStroke(atCanvasPoint localPt: CGPoint, canvasSize: CGSize) -> Bool {
        guard activeModule == .develop,
              isLiquifyMode,
              liquifyTab == .manual,
              !isCropToolActive,
              !showBeforeAfter,
              let photo = activePhoto,
              !photo.isMissing,
              let pt = normalizedLiquifyPoint(forCanvasPoint: localPt, canvasSize: canvasSize) else {
            return false
        }

        liquifyActiveStrokeBaseline = photo.settings
        var updated = photo.settings
        updated.liquify.isEnabled = true
        let stroke = PhotoLiquifyStroke(
            tool: liquifyActiveTool,
            points: [pt],
            radius: liquifyBrushRadius,
            strength: liquifyBrushStrength
        )
        updated.liquify.strokes.append(stroke)
        liquifyActiveStrokeIndex = updated.liquify.strokes.count - 1
        liquifyStrokeRedoStack.removeAll()
        isDraggingSlider = true
        photo.settings = updated
        scheduleRender(immediatePreview: false)
        return true
    }

    func continueLiquifyStroke(toCanvasPoint localPt: CGPoint, canvasSize: CGSize) {
        guard let strokeIdx = liquifyActiveStrokeIndex,
              let photo = activePhoto,
              photo.settings.liquify.strokes.indices.contains(strokeIdx),
              let pt = normalizedLiquifyPoint(forCanvasPoint: localPt, canvasSize: canvasSize) else {
            return
        }
        if let last = photo.settings.liquify.strokes[strokeIdx].points.last {
            let dx = pt.x - last.x
            let dy = pt.y - last.y
            if hypot(dx, dy) < 0.0025 { return }
        }
        var updated = photo.settings
        updated.liquify.strokes[strokeIdx].points.append(pt)
        photo.settings = updated
        scheduleRender(immediatePreview: false)
    }

    func endLiquifyStroke() {
        isDraggingSlider = false
        defer {
            liquifyActiveStrokeBaseline = nil
            liquifyActiveStrokeIndex = nil
        }
        guard let photo = activePhoto else { return }
        if let strokeIdx = liquifyActiveStrokeIndex,
           photo.settings.liquify.strokes.indices.contains(strokeIdx) {
            let stroke = photo.settings.liquify.strokes[strokeIdx]
            if stroke.tool == .push && stroke.points.count < 2 {
                photo.settings.liquify.strokes.remove(at: strokeIdx)
                scheduleRender(immediatePreview: true)
                return
            }
        }
        let baseline = liquifyActiveStrokeBaseline ?? photo.history[photo.historyIndex].settings
        if photo.settings != baseline {
            photo.recordHistory(label: "液化：\(liquifyActiveTool.title)", newSettings: photo.settings)
            scheduleSidecarSave(for: photo)
            objectWillChange.send()
        }
        scheduleRender(immediatePreview: true)
    }

    func undoLiquifyStroke() {
        guard let photo = activePhoto, !photo.settings.liquify.strokes.isEmpty else { return }
        var updated = photo.settings
        if let removed = updated.liquify.strokes.popLast() {
            liquifyStrokeRedoStack.append(removed)
            photo.settings = updated
            photo.recordHistory(label: "撤销液化笔画", newSettings: updated)
            scheduleSidecarSave(for: photo)
            objectWillChange.send()
            scheduleRender(immediatePreview: true)
        }
    }

    func redoLiquifyStroke() {
        guard let photo = activePhoto, let next = liquifyStrokeRedoStack.popLast() else { return }
        var updated = photo.settings
        updated.liquify.isEnabled = true
        updated.liquify.strokes.append(next)
        photo.settings = updated
        photo.recordHistory(label: "重做液化笔画", newSettings: updated)
        scheduleSidecarSave(for: photo)
        objectWillChange.send()
        scheduleRender(immediatePreview: true)
    }

    func clearLiquifyStrokes() {
        guard let photo = activePhoto, !photo.settings.liquify.strokes.isEmpty else { return }
        var updated = photo.settings
        updated.liquify.strokes.removeAll()
        liquifyStrokeRedoStack.removeAll()
        photo.settings = updated
        photo.recordHistory(label: "清空液化画笔", newSettings: updated)
        scheduleSidecarSave(for: photo)
        objectWillChange.send()
        scheduleRender(immediatePreview: true)
    }

    func resetLiquifyAll() {
        guard let photo = activePhoto else { return }
        var updated = photo.settings
        updated.liquify.reset()
        liquifyStrokeRedoStack.removeAll()
        guard updated != photo.settings else { return }
        photo.settings = updated
        photo.recordHistory(label: "重置液化", newSettings: updated)
        scheduleSidecarSave(for: photo)
        objectWillChange.send()
        scheduleRender(immediatePreview: true)
        showToast("已重置液化")
    }

    func detectLiquifyAnchorsIfNeeded() {
        guard activeModule == .develop, isLiquifyMode, let photo = activePhoto, !photo.isMissing else { return }
        if liquifyDetectedPhotoID == photo.id && !isDetectingLiquifyAnchors {
            return
        }
        let targetPhotoID = photo.id
        let existingFaces = photo.settings.liquify.faceAdjustments
        let existingBodies = photo.settings.liquify.bodyAdjustments
        liquifyAnchorTask?.cancel()
        isDetectingLiquifyAnchors = true

        liquifyAnchorTask = Task { [weak self] in
            guard let self else { return }
            guard let pipeline = await self.ensureSourceLoaded(for: photo) else {
                if self.activePhotoID == targetPhotoID {
                    self.isDetectingLiquifyAnchors = false
                }
                return
            }
            guard !Task.isCancelled, self.activePhotoID == targetPhotoID else { return }

            var baseSettings = photo.settings
            baseSettings.liquify = .default

            let detection: ([PhotoLiquifyDetectedFace], [PhotoLiquifyDetectedBody])? = await Task.detached(priority: .userInitiated) {
                if Task.isCancelled { return nil }
                guard let ci = try? pipeline.renderForDisplay(
                    baseSettings,
                    quality: .preview(maxPixelSize: 1600),
                    includeCrop: true,
                    overlays: .init(),
                    interactive: false
                ),
                      let cg = RenderContext.shared.makeCGImage(ci) else {
                    return nil
                }
                if Task.isCancelled { return nil }
                let mask = PhotoLiquifyPersonMaskGenerator().generateMask(from: cg, gridSize: 224)
                let faces = PhotoLiquifyFaceAnchorDetector().detectFaces(
                    in: cg,
                    existingAdjustments: existingFaces
                )
                let bodies = PhotoLiquifyBodyAnchorDetector().detectBodies(
                    in: cg,
                    personMask: mask,
                    maskGridSize: 224,
                    existingAdjustments: existingBodies
                )
                return (faces, bodies)
            }.value

            guard !Task.isCancelled,
                  self.activePhotoID == targetPhotoID,
                  let currentPhoto = self.activePhoto else { return }

            self.isDetectingLiquifyAnchors = false
            self.liquifyDetectedPhotoID = targetPhotoID

            guard let (faces, bodies) = detection else { return }
            self.liquifyDetectedFaces = faces
            self.liquifyDetectedBodies = bodies

            var updated = currentPhoto.settings
            updated.liquify.faceAdjustments = faces.map(\.adjustment)
            updated.liquify.bodyAdjustments = bodies.map(\.adjustment)
            currentPhoto.settings = updated

            if let selF = self.selectedLiquifyFaceID,
               !updated.liquify.faceAdjustments.contains(where: { $0.id == selF }) {
                self.selectedLiquifyFaceID = updated.liquify.faceAdjustments.first?.id
            } else if self.selectedLiquifyFaceID == nil {
                self.selectedLiquifyFaceID = updated.liquify.faceAdjustments.first?.id
            }
            if let selB = self.selectedLiquifyBodyID,
               !updated.liquify.bodyAdjustments.contains(where: { $0.id == selB }) {
                self.selectedLiquifyBodyID = updated.liquify.bodyAdjustments.first?.id
            } else if self.selectedLiquifyBodyID == nil {
                self.selectedLiquifyBodyID = updated.liquify.bodyAdjustments.first?.id
            }
        }
    }

    // MARK: - 1:1 Detail Loupe

    func recenterDetailLoupe() {
        detailLoupeFocusNormalized = CGPoint(x: 0.5, y: 0.5)
        scheduleDetailLoupeRender(immediate: true)
    }

    func panDetailLoupe(deltaPoints: CGSize) {
        guard let photo = activePhoto else { return }
        let native = effectiveNativeSize(for: photo) ?? renderedImageSize
        let imgW = max(1.0, native.width * photo.settings.crop.rect.width)
        let imgH = max(1.0, native.height * photo.settings.crop.rect.height)
        let pixelDX = deltaPoints.width * max(1.0, backingScaleFactor)
        let pixelDY = deltaPoints.height * max(1.0, backingScaleFactor)
        let nextX = min(1.0, max(0.0, Double(detailLoupeFocusNormalized.x) - Double(pixelDX / imgW)))
        let nextY = min(1.0, max(0.0, Double(detailLoupeFocusNormalized.y) - Double(pixelDY / imgH)))
        detailLoupeFocusNormalized = CGPoint(x: nextX, y: nextY)
        scheduleDetailLoupeRender(immediate: false)
    }

    func pickDetailLoupeFocus(atCanvasPoint localPt: CGPoint, canvasSize: CGSize) -> Bool {
        guard activeModule == .develop,
              let img = currentCanvasCIImage,
              !img.extent.isEmpty,
              !img.extent.isInfinite,
              canvasSize.width > 1,
              canvasSize.height > 1 else {
            return false
        }

        let imgSize = img.extent.size
        guard imgSize.width >= 1, imgSize.height >= 1 else { return false }

        let padding: CGFloat = isFullscreenPreview ? 8 : 20
        let fitted = developFittedRect(imageSize: imgSize, in: canvasSize, padding: padding)
        let effectiveScale: CGFloat = isCropToolActive ? 1.0 : max(1.0, zoomState.zoomScale)
        let displaySize = CGSize(width: fitted.width * effectiveScale, height: fitted.height * effectiveScale)
        let activePan: CGSize = effectiveScale > 1.005
            ? developClampedPan(zoomState.panOffset, displaySize: displaySize, canvasSize: canvasSize)
            : .zero

        let cx = canvasSize.width * 0.5 + activePan.width
        let cy = canvasSize.height * 0.5 + activePan.height
        let dispOriginX = cx - displaySize.width * 0.5
        let dispOriginY = cy - displaySize.height * 0.5

        let normX = (localPt.x - dispOriginX) / max(1.0, displaySize.width)
        let normYTopDown = (localPt.y - dispOriginY) / max(1.0, displaySize.height)
        guard normX >= 0 && normX <= 1 && normYTopDown >= 0 && normYTopDown <= 1 else {
            return false
        }

        detailLoupeFocusNormalized = CGPoint(x: normX, y: normYTopDown)
        isDetailLoupePickerActive = false
        if !isDetailLoupeExpanded {
            isDetailLoupeExpanded = true
        }
        scheduleDetailLoupeRender(immediate: true)
        return true
    }

    func scheduleDetailLoupeRender(immediate: Bool = false) {
        guard isDetailLoupeVisible, let photo = activePhoto else { return }

        detailLoupeTask?.cancel()
        let targetPhotoID = photo.id
        let effectiveSettings = showBeforeAfter ? EditSettings.default : photo.settings
        let focus = detailLoupeFocusNormalized
        let showMask = showSharpeningMaskPreview && !showBeforeAfter
        let targetPx = max(180, min(440, Int((240.0 * max(1.0, backingScaleFactor)).rounded())))

        detailLoupeTask = Task { [weak self] in
            if !immediate {
                do {
                    try await Task.sleep(for: .milliseconds(35))
                } catch {
                    return
                }
            }
            guard let self,
                  !Task.isCancelled,
                  self.isDetailLoupeVisible,
                  self.activePhotoID == targetPhotoID else {
                return
            }
            guard let pipeline = await self.ensureSourceLoaded(for: photo) else { return }
            guard !Task.isCancelled,
                  self.isDetailLoupeVisible,
                  self.activePhotoID == targetPhotoID else {
                return
            }
            let loupeCG = await Task.detached(priority: .userInitiated) {
                try? pipeline.renderDetailLoupe(
                    effectiveSettings,
                    focusNormalized: focus,
                    pixelSize: targetPx,
                    showSharpeningMask: showMask
                )
            }.value
            guard !Task.isCancelled,
                  self.isDetailLoupeVisible,
                  self.activePhotoID == targetPhotoID,
                  let loupeCG else {
                return
            }
            self.detailLoupeImage = loupeCG
        }
    }

    private func scheduleHistogramUpdate(
        from ciImage: CIImage,
        photoID: UUID,
        generation: UInt64,
        isInteractiveDrag: Bool
    ) {
        let now = CFAbsoluteTimeGetCurrent()
        if isInteractiveDrag && self.histogram != nil && (now - lastHistogramTime) < 0.12 {
            return
        }
        lastHistogramTime = now

        histogramTask?.cancel()
        histogramTask = Task { [weak self] in
            let hist = await Task.detached(priority: .userInitiated) {
                if Task.isCancelled { return nil as Histogram? }
                return HistogramCalculator.compute(ciImage, context: .shared)
            }.value
            guard let self,
                  !Task.isCancelled,
                  let hist,
                  self.activeModule == .develop,
                  self.activePhotoID == photoID else {
                return
            }
            if self.renderGeneration == generation || self.isDraggingSlider || self.histogram == nil {
                self.histogram = hist
            }
        }
    }

    private func scheduleNavigatorPreviewUpdate(
        from ciImage: CIImage,
        photoID: UUID,
        generation: UInt64
    ) {
        navigatorPreviewTask?.cancel()
        navigatorPreviewTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(80))
            } catch {
                return
            }
            guard let self,
                  !Task.isCancelled,
                  !self.isDraggingSlider,
                  self.activeModule == .develop,
                  self.activePhotoID == photoID,
                  self.renderGeneration == generation else {
                return
            }

            let thumbCG: CGImage? = await Task.detached(priority: .utility) {
                if Task.isCancelled { return nil }
                let extent = ciImage.extent
                guard !extent.isEmpty, !extent.isInfinite, extent.width >= 1, extent.height >= 1 else {
                    return nil
                }
                let maxEdge: CGFloat = 480
                let longEdge = max(extent.width, extent.height)
                let scaled: CIImage
                if longEdge > maxEdge {
                    let factor = maxEdge / longEdge
                    scaled = ciImage
                        .transformed(by: CGAffineTransform(scaleX: factor, y: factor))
                        .cropped(to: CGRect(
                            x: floor(extent.minX * factor),
                            y: floor(extent.minY * factor),
                            width: max(1, floor(extent.width * factor)),
                            height: max(1, floor(extent.height * factor))
                        ))
                } else {
                    scaled = ciImage
                }
                guard !Task.isCancelled else { return nil }
                return RenderContext.shared.histogramCIContext.createCGImage(
                    scaled,
                    from: scaled.extent,
                    format: .RGBA8,
                    colorSpace: RenderContext.shared.displayColorSpace
                )
            }.value

            guard !Task.isCancelled,
                  self.activeModule == .develop,
                  self.activePhotoID == photoID,
                  self.renderGeneration == generation,
                  let thumbCG else {
                return
            }
            self.navigatorPreviewImage = thumbCG
        }
    }

    private func scheduleFullQualityRefine(
        immediate: Bool,
        delayMilliseconds: Int = 250,
        forGeneration existingGeneration: UInt64? = nil
    ) {
        guard activeModule == .develop,
              needsFullQuality,
              !isCropToolActive,
              let photo = activePhoto else { return }

        let effectiveSettings = showBeforeAfter ? EditSettings.default : photo.settings
        let key = FullQualityKey(
            photoID: photo.id,
            settings: effectiveSettings,
            showBeforeAfter: showBeforeAfter
        )
        if fullQualityRenderedKey == key && hasRenderedCanvas {
            return
        }

        fullRenderTask?.cancel()
        cancelPrefetch()

        let generation = existingGeneration ?? renderGeneration
        let targetPhotoID = photo.id
        let needsHistogram = (self.histogram == nil)

        fullRenderTask = Task { [weak self] in
            guard let self else { return }
            if !immediate && delayMilliseconds > 0 {
                do {
                    try await Task.sleep(for: .milliseconds(delayMilliseconds))
                } catch {
                    return
                }
            }
            guard !Task.isCancelled,
                  !self.isDraggingSlider,
                  !self.isPinchingZoom,
                  self.needsFullQuality,
                  !self.isCropToolActive,
                  self.activeModule == .develop,
                  self.renderGeneration == generation,
                  self.activePhotoID == targetPhotoID else { return }

            guard let pipeline = await self.ensureSourceLoaded(for: photo) else { return }
            guard !Task.isCancelled,
                  self.renderGeneration == generation,
                  self.activePhotoID == targetPhotoID else { return }

            self.touchFullDecodeLRU(photo)
            self.isRendering = true

            // Zero-copy 1:1 GPU CIImage — MTKView evaluates only visible viewport pixels on GPU at 60-120fps.
            let fullCI: CIImage? = await Task.detached(priority: .userInitiated) { () -> CIImage? in
                if Task.isCancelled { return nil }
                do {
                    return try pipeline.renderForDisplay(
                        effectiveSettings,
                        quality: .full,
                        includeCrop: true,
                        overlays: .init(),
                        interactive: false
                    )
                } catch {
                    return nil
                }
            }.value

            guard !Task.isCancelled,
                  self.renderGeneration == generation,
                  self.activePhotoID == targetPhotoID else {
                if self.activePhotoID == targetPhotoID && self.isRendering {
                    self.isRendering = false
                }
                return
            }

            if let fullCI {
                self.fullQualityRenderedKey = key
                self.publishCanvasCIImage(fullCI)
                if needsHistogram {
                    self.scheduleHistogramUpdate(
                        from: fullCI,
                        photoID: targetPhotoID,
                        generation: generation,
                        isInteractiveDrag: false
                    )
                }
            }
            self.isRendering = false
            self.scheduleLookaheadPrefetch(around: targetPhotoID)
        }
    }

    // MARK: - Lookahead Prefetch

    private func scheduleLookaheadPrefetch(around centerPhotoID: UUID) {
        guard activeModule == .develop,
              !isDraggingSlider,
              !isPinchingZoom,
              !isCropToolActive,
              !isPreviewRenderInFlight else { return }

        let ordered = filteredPhotos.isEmpty ? sortedPhotos : filteredPhotos
        guard let centerIdx = ordered.firstIndex(where: { $0.id == centerPhotoID }) else { return }

        var level1Neighbors: [PhotoItem] = []
        if centerIdx + 1 < ordered.count { level1Neighbors.append(ordered[centerIdx + 1]) }
        if centerIdx - 1 >= 0 { level1Neighbors.append(ordered[centerIdx - 1]) }

        let showBA = showBeforeAfter

        prefetchTask?.cancel()
        prefetchTask = Task { [weak self] in
            // Short settle delay so rapid arrow-key skimming doesn't spawn useless decodes
            do {
                try await Task.sleep(for: .milliseconds(400))
            } catch {
                return
            }
            guard let self,
                  !Task.isCancelled,
                  self.activeModule == .develop,
                  !self.isDraggingSlider,
                  !self.isPinchingZoom,
                  !self.isCropToolActive,
                  !self.isPreviewRenderInFlight else { return }

            // Prewarm GPU preview base textures for N+1, N-1 (never eagerly prewarm 45MP .full textures at Fit zoom)
            for neighbor in level1Neighbors {
                if Task.isCancelled || self.isPreviewRenderInFlight { return }
                await self.prefetchPreview(for: neighbor, level: .standard, showBeforeAfter: showBA)
            }
        }
    }

    private func prefetchPreview(for item: PhotoItem, level: PreviewLevel, showBeforeAfter: Bool) async {
        guard !item.isMissing,
              activeModule == .develop,
              !isDraggingSlider,
              !isPinchingZoom,
              !Task.isCancelled else { return }

        guard let pipeline = await ensureSourceLoaded(for: item),
              !Task.isCancelled,
              activeModule == .develop,
              !isDraggingSlider,
              !isPinchingZoom else { return }

        let settings = showBeforeAfter ? EditSettings.default : item.settings
        let quality: RenderQuality
        switch level {
        case .standard:
            touchHalfDecodeLRU(item)
            quality = .preview(maxPixelSize: fittedLongEdge(for: item, settings: settings))
        case .full:
            touchFullDecodeLRU(item)
            quality = .full
        }

        let priority: TaskPriority = (level == .standard) ? .utility : .background
        await Task.detached(priority: priority) {
            if Task.isCancelled { return }
            try? pipeline.prewarmBaseTexture(quality: quality, settings: settings)
        }.value
    }

    // MARK: - Helpers

    func showToast(_ message: String) {
        statusClearTask?.cancel()
        statusMessage = message
        statusClearTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(2.5))
            } catch {
                return
            }
            self?.statusMessage = nil
        }
    }
}
