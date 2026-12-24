import AppKit
import AVFoundation
import EditEngine
import Foundation
import UniformTypeIdentifiers
import VideoEngine

enum VideoDevelopEditBinTab: String, CaseIterable, Identifiable {
    case media
    case transitions
    case text
    case templates

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .media: "素材"
        case .transitions: "转场"
        case .text: "文字"
        case .templates: "模板"
        }
    }
}

enum VideoColorTab: String, CaseIterable, Identifiable {
    case primary
    case curves
    case hsl
    case mask
    case presets

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .primary: "Primary"
        case .curves: "Curves"
        case .hsl: "HSL"
        case .mask: "Mask"
        case .presets: "Presets"
        }
    }

    var bypassStage: VideoPipelineBypassFlags? {
        switch self {
        case .primary: .primary
        case .curves: .curves
        case .hsl: .hsl
        case .mask: .mask
        case .presets: nil
        }
    }
}

/// In-memory grade clipboard for copying and batch-pasting `VideoGradeSettings`
/// (CST + `.cube` 3D LUT + Primary Wheels + Basic) across Video timeline clips.
struct CopiedGrade: Equatable, Sendable {
    let grade: VideoGradeSettings
    let sourceClipName: String?
}

/// `@MainActor` isolated state container for Video Mode (Plan A isolation).
/// Owns video catalog items, PR-style dual-track timeline, lazy Metal engine lifecycle,
/// async LUT pre-warm/validation, background metadata probing, and safe clip unload/deletion.
@MainActor
final class VideoWorkspaceState: ObservableObject {
    @Published var videos: [VideoItem] = []
    @Published var activeVideoID: UUID? {
        didSet {
            if !isRestoring && oldValue != activeVideoID {
                onCatalogDirty?()
            }
        }
    }
    @Published var selectedVideoIDs: Set<UUID> = []
    @Published var mediaBinSelectedVideoIDs: [UUID] = []
    private var mediaBinSelectionAnchorID: UUID?

    @Published var flagFilter: FlagFilter = .all
    @Published var videoSortOption: PhotoSortOption = .date {
        didSet {
            if oldValue != videoSortOption {
                UserDefaults.standard.set(videoSortOption.rawValue, forKey: LibraryFilterPreferencesStore.Keys.video.sortOption)
            }
        }
    }
    @Published var videoSortDirection: SortDirection = .descending {
        didSet {
            if oldValue != videoSortDirection {
                UserDefaults.standard.set(videoSortDirection.rawValue, forKey: LibraryFilterPreferencesStore.Keys.video.sortDirection)
            }
        }
    }
    @Published var ratingComparisonMode: RatingComparisonMode = .atLeast {
        didSet {
            if oldValue != ratingComparisonMode {
                UserDefaults.standard.set(ratingComparisonMode.rawValue, forKey: LibraryFilterPreferencesStore.Keys.video.ratingComparisonMode)
            }
        }
    }
    @Published var availabilityFilter: MediaAvailabilityFilter = .all {
        didSet {
            if oldValue != availabilityFilter {
                UserDefaults.standard.set(availabilityFilter.rawValue, forKey: LibraryFilterPreferencesStore.Keys.video.availabilityFilter)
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
                UserDefaults.standard.set(minimumRating, forKey: LibraryFilterPreferencesStore.Keys.video.minimumRating)
            }
            if !isRestoring && oldValue != minimumRating {
                onCatalogDirty?()
            }
        }
    }
    @Published var thumbnailSize: Double = 180 {
        didSet {
            if !isRestoring && abs(oldValue - thumbnailSize) > 0.5 {
                onCatalogDirty?()
            }
        }
    }
    @Published var searchText: String = ""
    @Published var filterOnlyCLog3: Bool = false
    @Published var filterOnly10Bit: Bool = false

    @Published var waveformMode: WaveformDisplayMode = .luma
    @Published var isWaveformVisible: Bool = true
    @Published var activeOutputColorSpace: VideoOutputColorSpace = .rec709
    @Published var lutErrorMessage: String?
    @Published var rendererErrorMessage: String?
    @Published var videoNoiseAnalysis: VideoNoiseAnalysis? = nil
    @Published var isAnalyzingVideoNoise: Bool = false

    @Published var developTab: VideoDevelopTab = .edit {
        didSet {
            if !isRestoring && oldValue != developTab {
                if developTab != .edit && isEditingCrop {
                    isEditingCrop = false
                    syncCropToRenderer()
                }
                if developTab == .export && isBeforeAfterBypass {
                    setBeforeAfterBypass(false)
                }
                if developTab == .color {
                    if let playingID = playingTimelineClipID,
                       activeTimelineClipID == nil {
                        activeTimelineClipID = playingID
                        selectedTimelineClipIDs = [playingID]
                    }
                }
            }
        }
    }
    @Published var isEditingCrop: Bool = false
    @Published var isBeforeAfterBypass: Bool = false
    @Published var isRelinkingMissingMedia: Bool = false
    @Published var editBinTab: VideoDevelopEditBinTab = .media
    @Published var selectedTransitionClipID: UUID?
    @Published var selectedTextClipID: UUID?
    @Published var draggingTransitionEntry: CloudEffectCatalogEntry?
    @Published var activeColorTab: VideoColorTab = .primary
    @Published var copiedGrade: CopiedGrade?
    @Published var timeline: VideoTimelineSequence = VideoTimelineSequence() {
        didSet {
            if !isRestoring {
                onCatalogDirty?()
            }
        }
    }
    @Published var selectedTimelineClipIDs: Set<UUID> = []
    @Published var selectedAudioClipIDs: Set<UUID> = []
    @Published var activeTimelineClipID: UUID?
    @Published var playingTimelineClipID: UUID?
    @Published var audioWaveformPeaks: [String: [Float]] = [:]
    @Published var lookPresets: [VideoLookPreset] = []
    @Published var isAnalyzingSmartGrade: Bool = false
    @Published var smartGradeAnalysis: VideoSmartGradeAnalysis?
    @Published var shotMatchReference: VideoShotColorSignature?
    @Published var shotMatchStrength: Double = 0.85
    @Published var shotMatchCopyCreativeLook: Bool = true
    @Published var isRunningShotMatch: Bool = false
    @Published var lastShotMatchSummary: String?
    @Published var isBeatSyncSheetPresented: Bool = false
    @Published var isAnalyzingBeats: Bool = false
    @Published var beatSyncConfig: WorkspaceBeatSyncConfig = WorkspaceBeatSyncConfig()
    private var previewingLookPresetID: UUID?
    private var smartGradeTask: Task<Void, Never>?
    private var shotMatchTask: Task<Void, Never>?
    private var beatAnalysisTask: Task<Void, Never>?

    private(set) var renderer: VideoMetalRenderer?
    private(set) var playerController: VideoPlayerController?
    let hoverScrubService: VideoHoverScrubService
    let metadataExtractor: VideoMetadataExtractor

    private var didAttemptEngineInit = false
    private(set) var isDevelopActive = false
    private var loadedCompositionSegments: [CompositionSegment] = []
    private var loadedExtraAudioTracks: [TimelineAudioTrackInput] = []
    private var lutURLCache: [VideoLUTReference: URL] = [:]
    private var lutScopedURLs: [URL] = []
    private var audioURLCache: [String: URL] = [:]
    private var audioScopedURLs: [URL] = []
    private var isRestoring = false
    private var lutPrewarmTask: Task<Void, Never>?
    private var metadataLoadTask: Task<Void, Never>?
    private var relinkTask: Task<Void, Never>?
    private var audioWaveformTasks: [String: Task<Void, Never>] = [:]

    private struct TimelineSnapshot {
        let timeline: VideoTimelineSequence
        let selectedIDs: Set<UUID>
        let selectedAudioIDs: Set<UUID>
        let activeID: UUID?
        let selectedTransitionClipID: UUID?
        let selectedTextClipID: UUID?
    }

    private static let maxTimelineUndoDepth = 30
    private var timelineUndoStack: [TimelineSnapshot] = []
    private var timelineRedoStack: [TimelineSnapshot] = []
    private var pendingTrimSnapshot: TimelineSnapshot?
    private var pendingCropSnapshot: TimelineSnapshot?
    private var pendingTransitionSnapshot: TimelineSnapshot?
    private var pendingTextEditSnapshot: TimelineSnapshot?

    var canUndoTimeline: Bool { !timelineUndoStack.isEmpty }
    var canRedoTimeline: Bool { !timelineRedoStack.isEmpty }

    weak var cloudEffects: CloudEffectsCacheManager?
    var onCatalogDirty: (() -> Void)?
    var onOpenDevelop: (() -> Void)?
    var onRequestImport: (() -> Void)?
    var onRequestDeleteConfirmation: (([VideoItem], String) -> Void)?
    var onStatusToast: ((String) -> Void)?
    var onRequestBatchRelink: (() -> Void)?
    var onOpenCloudEffectsVault: (() -> Void)?
    var workspaceDirectoryProvider: (() -> URL?)?

    init() {
        let prefs = LibraryFilterPreferencesStore.load(for: .video, from: .standard)
        _videoSortOption = Published(initialValue: prefs.sortOption)
        _videoSortDirection = Published(initialValue: prefs.sortDirection)
        _ratingComparisonMode = Published(initialValue: prefs.ratingComparisonMode)
        _availabilityFilter = Published(initialValue: prefs.availabilityFilter)
        _minimumRating = Published(initialValue: prefs.minimumRating)

        self.hoverScrubService = VideoHoverScrubService()
        self.metadataExtractor = VideoMetadataExtractor()
        self.lookPresets = VideoLookPresetStore.loadAllPresets()
    }

    deinit {
        for scoped in lutScopedURLs {
            scoped.stopAccessingSecurityScopedResource()
        }
        for scoped in audioScopedURLs {
            scoped.stopAccessingSecurityScopedResource()
        }
    }

    /// Lazily initializes Metal video renderer & player on first Video Mode entry so Photo-only
    /// launches incur zero MSL compilation overhead, while surfacing any Metal init error cleanly.
    func ensureEngineInitialized() {
        guard !didAttemptEngineInit else { return }
        didAttemptEngineInit = true
        do {
            let createdRenderer = try VideoMetalRenderer()
            let controller = VideoPlayerController(renderer: createdRenderer)
            controller.onRangeChanged = { [weak self] newRange in
                self?.updateActiveRange(newRange)
            }
            controller.onActiveSegmentChanged = { [weak self] clipID in
                self?.handlePlayheadEnteredClip(clipID)
            }
            createdRenderer.updateWaveformMode(waveformMode, isVisible: isWaveformVisible)
            createdRenderer.updateBypassGrading(isBeforeAfterBypass)
            self.renderer = createdRenderer
            self.playerController = controller
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if self.rendererErrorMessage != nil {
                    self.rendererErrorMessage = nil
                }
                self.objectWillChange.send()
            }
        } catch {
            self.renderer = nil
            self.playerController = nil
            let errorMessage = error.localizedDescription
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.rendererErrorMessage = errorMessage
                self.objectWillChange.send()
            }
        }
    }

    // MARK: - Derived Collections

    var activeVideo: VideoItem? {
        guard let activeVideoID else { return nil }
        return videos.first(where: { $0.id == activeVideoID })
    }

    var missingVideoCount: Int {
        videos.filter(\.isMissing).count
    }

    var sortedVideos: [VideoItem] {
        PhotoSortEngine.sort(videos, option: videoSortOption, direction: videoSortDirection) { video, index in
            PhotoSortKey(
                id: video.id,
                filename: video.filename,
                rating: video.rating,
                isMissing: video.isMissing,
                captureDate: video.metadata?.captureDate,
                fileTimestamp: video.fileTimestamp,
                importedAt: video.importedAt,
                catalogIndex: index
            )
        }
    }

    var filteredVideos: [VideoItem] {
        PhotoSortEngine.filterAndSort(
            videos,
            availability: availabilityFilter,
            minimumRating: minimumRating,
            ratingComparison: ratingComparisonMode,
            sortOption: videoSortOption,
            sortDirection: videoSortDirection
        ) { video, index in
            PhotoSortKey(
                id: video.id,
                filename: video.filename,
                rating: video.rating,
                isMissing: video.isMissing,
                captureDate: video.metadata?.captureDate,
                fileTimestamp: video.fileTimestamp,
                importedAt: video.importedAt,
                catalogIndex: index
            )
        }
    }

    var displayedVideos: [VideoItem] {
        let base = filteredVideos
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        return base.filter { clip in
            if filterOnlyCLog3 {
                let hint = clip.metadata?.logProfileHint ?? LogProfileHint.none
                let isLog = clip.grade.inputSpace.isLog || hint != LogProfileHint.none
                if !isLog { return false }
            }
            if filterOnly10Bit {
                let bitDepth = clip.metadata?.bitDepth ?? 0
                if bitDepth < 10 { return false }
            }
            if !query.isEmpty {
                let matchesFilename = clip.filename.lowercased().contains(query)
                let matchesCodec = clip.metadata?.codecDisplayName.lowercased().contains(query) ?? false
                let matchesCamera = clip.metadata.flatMap { VideoMetadataDisplay.cameraLabel($0)?.lowercased().contains(query) } ?? false
                if !matchesFilename && !matchesCodec && !matchesCamera {
                    return false
                }
            }
            return true
        }
    }

    func selectVideoSortOption(_ option: PhotoSortOption) {
        guard videoSortOption != option else { return }
        videoSortOption = option
    }

    func toggleVideoSortDirection() {
        videoSortDirection.toggle()
    }

    func toggleRatingComparisonMode() {
        ratingComparisonMode.toggle()
    }

    func resetVideoFilters() {
        availabilityFilter = .all
        minimumRating = 0
        searchText = ""
        filterOnlyCLog3 = false
        filterOnly10Bit = false
    }

    var rejectedVideos: [VideoItem] {
        videos.filter { $0.flag == .reject }
    }

    var hasRejectedVideos: Bool {
        videos.contains { $0.flag == .reject }
    }

    var targetVideosForBatchAction: [VideoItem] {
        let selected = videos.filter { selectedVideoIDs.contains($0.id) }
        if !selected.isEmpty { return selected }
        if let active = activeVideo { return [active] }
        return []
    }

    var activeTimelineClip: TimelineClip? {
        let clips = timeline.v1Clips
        if let activeTimelineClipID,
           let found = clips.first(where: { $0.id == activeTimelineClipID }) {
            return found
        }
        if let playingTimelineClipID,
           let playing = clips.first(where: { $0.id == playingTimelineClipID }) {
            return playing
        }
        return clips.first
    }

    var playingTimelineClip: TimelineClip? {
        let clips = timeline.v1Clips
        if let playingTimelineClipID,
           let found = clips.first(where: { $0.id == playingTimelineClipID }) {
            return found
        }
        return activeTimelineClip
    }

    func sourceVideo(for clip: TimelineClip) -> VideoItem? {
        videos.first(where: { $0.id == clip.sourceVideoID })
    }

    func contextTargets(for video: VideoItem) -> [VideoItem] {
        MediaFilterEngine.contextTargets(for: video, in: videos, selectedIDs: selectedVideoIDs)
    }

    // MARK: - Catalog Restore & Import

    func resetForCatalogLoad() {
        isRestoring = true
        defer { isRestoring = false }
        relinkTask?.cancel()
        relinkTask = nil
        isRelinkingMissingMedia = false
        metadataLoadTask?.cancel()
        metadataLoadTask = nil
        lutPrewarmTask?.cancel()
        lutPrewarmTask = nil
        for (_, task) in audioWaveformTasks {
            task.cancel()
        }
        audioWaveformTasks.removeAll()
        audioWaveformPeaks.removeAll()
        playerController?.unload()
        loadedCompositionSegments = []
        loadedExtraAudioTracks = []
        lutErrorMessage = nil
        videos = []
        activeVideoID = nil
        selectedVideoIDs = []
        timeline = VideoTimelineSequence()
        selectedTimelineClipIDs = []
        selectedAudioClipIDs = []
        selectedTransitionClipID = nil
        selectedTextClipID = nil
        draggingTransitionEntry = nil
        activeTimelineClipID = nil
        playingTimelineClipID = nil
        timelineUndoStack = []
        timelineRedoStack = []
        pendingTrimSnapshot = nil
        pendingCropSnapshot = nil
        pendingTransitionSnapshot = nil
        pendingTextEditSnapshot = nil
        isEditingCrop = false
        searchText = ""
        filterOnlyCLog3 = false
        filterOnly10Bit = false
        activeOutputColorSpace = .rec709
        Task { [hoverScrubService] in
            await hoverScrubService.clearAll()
        }
    }

    func restore(
        videos restoredVideos: [VideoItem],
        activeVideoID savedActiveID: UUID?,
        timeline savedTimeline: VideoTimelineSequence,
        filterState: CatalogFilterState,
        workspaceDir: URL?
    ) {
        isRestoring = true
        videos = restoredVideos
        flagFilter = .all
        thumbnailSize = LibraryThumbnailZoom.clamped(filterState.thumbnailSize)

        if let savedActiveID, restoredVideos.contains(where: { $0.id == savedActiveID }) {
            activeVideoID = savedActiveID
        } else {
            activeVideoID = restoredVideos.first?.id
        }

        if let activeVideoID {
            selectedVideoIDs = [activeVideoID]
        } else {
            selectedVideoIDs = []
        }

        let validVideoIDs = Set(restoredVideos.map(\.id))
        var cleanTimeline = savedTimeline
        cleanTimeline.v1Clips = savedTimeline.v1Clips.filter { validVideoIDs.contains($0.sourceVideoID) }
        timeline = cleanTimeline
        let firstClipID = cleanTimeline.v1Clips.first?.id
        activeTimelineClipID = firstClipID
        playingTimelineClipID = firstClipID
        selectedTimelineClipIDs = firstClipID.map { [$0] } ?? []

        activeOutputColorSpace = activeTimelineClip?.grade.outputSpace ?? activeVideo?.grade.outputSpace ?? .rec709
        isRestoring = false

        if isDevelopActive {
            rebuildTimelineComposition(preservePlayhead: false, forceReload: true)
        }
        prewarmWaveforms(for: cleanTimeline.allExtraAudioClips)

        if !restoredVideos.isEmpty {
            loadVideosInBackground(prioritizedVideos(from: restoredVideos), workspaceDir: workspaceDir)
        }
    }

    func importVideoEntries(
        _ entries: [(url: URL, bookmark: Data?, fileSizeBytes: Int64?)],
        workspaceDir: URL?
    ) -> (added: [VideoItem], relinked: [VideoItem], skippedDuplicates: Int) {
        var existingByPath: [String: VideoItem] = [:]
        for item in videos {
            existingByPath[item.url.standardizedFileURL.path] = item
        }

        var newlyAdded: [VideoItem] = []
        var relinkedMissing: [VideoItem] = []
        var skippedDuplicates = 0
        var seenBatchPaths = Set<String>()

        for entry in entries {
            let stdURL = entry.url.standardizedFileURL
            let path = stdURL.path
            guard !seenBatchPaths.contains(path) else { continue }
            seenBatchPaths.insert(path)

            if let existing = existingByPath[path] {
                if existing.isMissing {
                    existing.updateOriginalLocation(
                        url: stdURL,
                        bookmarkData: entry.bookmark ?? existing.bookmarkData,
                        securityScopedURL: nil,
                        fileSizeBytes: entry.fileSizeBytes
                    )
                    relinkedMissing.append(existing)
                } else {
                    skippedDuplicates += 1
                }
            } else {
                let item = VideoItem(
                    url: stdURL,
                    bookmarkData: entry.bookmark,
                    fileSizeBytes: entry.fileSizeBytes
                )
                newlyAdded.append(item)
                existingByPath[path] = item
            }
        }

        if !newlyAdded.isEmpty {
            videos.append(contentsOf: newlyAdded)
            if activeVideoID == nil, let first = newlyAdded.first {
                activeVideoID = first.id
                selectedVideoIDs = [first.id]
                activeOutputColorSpace = first.grade.outputSpace
            }
        }

        let itemsToLoad = newlyAdded + relinkedMissing
        if !itemsToLoad.isEmpty {
            if !relinkedMissing.isEmpty {
                objectWillChange.send()
            }
            onCatalogDirty?()
            loadVideosInBackground(itemsToLoad, workspaceDir: workspaceDir)
            if isDevelopActive,
               let active = activeVideo,
               relinkedMissing.contains(where: { $0.id == active.id }) {
                rebuildTimelineComposition(preservePlayhead: true, forceReload: true)
            }
        }

        return (newlyAdded, relinkedMissing, skippedDuplicates)
    }

    private func prioritizedVideos(from list: [VideoItem]) -> [VideoItem] {
        guard let activeID = activeVideoID,
              let activeIdx = list.firstIndex(where: { $0.id == activeID }),
              activeIdx > 0 else {
            return list
        }
        var reordered = list
        let activeItem = reordered.remove(at: activeIdx)
        reordered.insert(activeItem, at: 0)
        return reordered
    }

    private func loadVideosInBackground(_ items: [VideoItem], workspaceDir: URL?) {
        let itemsNeedingWork = items.filter { $0.thumbnail == nil || $0.metadata == nil || $0.isMissing }
        guard !itemsNeedingWork.isEmpty else { return }

        let previousTask = metadataLoadTask
        metadataLoadTask = Task { [weak self] in
            _ = await previousTask?.value
            guard let self, !Task.isCancelled else { return }

            await withTaskGroup(of: Void.self) { group in
                var iterator = itemsNeedingWork.makeIterator()
                let maxConcurrent = 3

                for _ in 0..<maxConcurrent {
                    guard let next = iterator.next() else { break }
                    group.addTask { [weak self] in
                        await self?.loadSingleVideoMetadataAndPoster(next, workspaceDir: workspaceDir)
                    }
                }

                while await group.next() != nil {
                    if Task.isCancelled { break }
                    if let next = iterator.next() {
                        group.addTask { [weak self] in
                            await self?.loadSingleVideoMetadataAndPoster(next, workspaceDir: workspaceDir)
                        }
                    }
                }
            }
        }
    }

    private func loadSingleVideoMetadataAndPoster(_ item: VideoItem, workspaceDir: URL?) async {
        let url = item.url
        let videoID = item.id
        let existingThumb = item.thumbnail
        let needsFileSize = (item.fileSizeBytes == nil && item.metadata?.fileSizeBytes == nil)
        let needsFileTimestamp = (item.fileTimestamp == nil)

        let diskCheck: (thumb: CGImage?, exists: Bool, sizeBytes: Int64?, fileTimestamp: Date?) =
            await Task.detached(priority: .userInitiated) {
                let thumb: CGImage? = if existingThumb == nil, let workspaceDir {
                    CatalogStore.loadThumbnail(for: videoID, in: workspaceDir)
                } else {
                    existingThumb
                }
                let exists = FileManager.default.fileExists(atPath: url.path)
                let sizeBytes: Int64? = (exists && needsFileSize) ? MediaRelinkEngine.fileSize(at: url) : nil
                let fileTimestamp: Date? = (exists && needsFileTimestamp) ? PhotoSortEngine.probeFileTimestamp(at: url) : nil
                return (thumb, exists, sizeBytes, fileTimestamp)
            }.value

        if item.thumbnail == nil, let diskThumb = diskCheck.thumb {
            item.thumbnail = diskThumb
        }

        guard diskCheck.exists else {
            let wasMissing = item.isMissing
            item.markMissing()
            if !wasMissing {
                objectWillChange.send()
            }
            return
        }

        let wasMissing = item.isMissing
        item.isMissing = false
        if let sizeBytes = diskCheck.sizeBytes {
            item.fileSizeBytes = sizeBytes
        }
        if let fileTimestamp = diskCheck.fileTimestamp {
            item.fileTimestamp = fileTimestamp
        }
        if wasMissing {
            objectWillChange.send()
        }
        let needsPoster = (diskCheck.thumb == nil && item.thumbnail == nil)
        let needsMetadata = (item.metadata == nil)

        var generatedThumb: CGImage?
        if needsPoster {
            generatedThumb = await metadataExtractor.extractPosterThumbnail(
                from: url,
                maxPixelSize: VideoMetadataExtractor.defaultPosterMaxPixelSize
            )
            if let generatedThumb {
                item.thumbnail = generatedThumb
                if let workspaceDir {
                    Task.detached(priority: .utility) {
                        try? CatalogStore.saveThumbnail(generatedThumb, for: videoID, in: workspaceDir)
                    }
                }
            }
        }

        if needsMetadata {
            do {
                let probed = try await metadataExtractor.extractMetadata(from: url)
                item.metadata = probed
                item.loadError = nil
                applyAutoLogInputIfUntouched(to: item, metadata: probed)
                syncProbedMetadataIntoTimeline(for: item, metadata: probed)
            } catch {
                item.loadError = error.localizedDescription
            }
        }

        onCatalogDirty?()
    }

    private func syncProbedMetadataIntoTimeline(for item: VideoItem, metadata: VideoAssetMetadata) {
        var clips = timeline.v1Clips
        var didChange = false
        let actualDuration = metadata.durationSeconds

        for idx in clips.indices where clips[idx].sourceVideoID == item.id {
            if clips[idx].hasAudio != metadata.hasAudio {
                clips[idx].hasAudio = metadata.hasAudio
                didChange = true
            }
            if actualDuration.isFinite && actualDuration > TimelineClip.minimumDurationSeconds {
                if clips[idx].trimStartSeconds == 0 && abs(clips[idx].trimEndSeconds - 5.0) < 0.001 {
                    clips[idx].trimEndSeconds = actualDuration
                    didChange = true
                } else if clips[idx].trimEndSeconds > actualDuration {
                    clips[idx].trimEndSeconds = max(
                        clips[idx].trimStartSeconds + TimelineClip.minimumDurationSeconds,
                        actualDuration
                    )
                    didChange = true
                }
            }
            if clips[idx].grade.isDefault && !item.grade.isDefault {
                clips[idx].grade = item.grade
                didChange = true
            }
        }

        if didChange {
            timeline.v1Clips = clips
            if isDevelopActive {
                rebuildTimelineComposition(preservePlayhead: true)
            }
        }
    }

    private func applyAutoLogInputIfUntouched(to item: VideoItem, metadata: VideoAssetMetadata) {
        guard metadata.logProfileHint != .none,
              item.grade.isDefault else {
            return
        }
        let suggestedInput: VideoInputColorSpace
        switch metadata.logProfileHint {
        case .appleLogConfirmed:
            suggestedInput = .appleLog
        case .canonLog3Probable, .canonLog3Confirmed:
            suggestedInput = (metadata.colorPrimaries?.contains("2020") == true)
                ? .canonLog3Rec2020Gamut
                : .canonLog3CinemaGamut
        case .none:
            return
        }

        var updated = item.grade
        updated.inputSpace = suggestedInput
        item.grade = updated

        if item.id == activeVideoID {
            activeOutputColorSpace = updated.outputSpace
            if isDevelopActive {
                prewarmAndApplyGrade(for: item)
            }
        }
    }

    // MARK: - Selection & Navigation

    func selectVideo(_ item: VideoItem, commandDown: Bool = false, shiftDown: Bool = false) {
        let previousActiveID = activeVideoID
        let selectionPool = displayedVideos.isEmpty ? sortedVideos : displayedVideos
        MediaFilterEngine.applySelection(
            item: item,
            in: selectionPool,
            selectedIDs: &selectedVideoIDs,
            activeID: &activeVideoID,
            commandDown: commandDown,
            shiftDown: shiftDown
        )

        if let active = activeVideo {
            activeOutputColorSpace = active.grade.outputSpace
            if isDevelopActive && previousActiveID != active.id {
                rebuildTimelineComposition(preservePlayhead: false)
            }
        }
    }

    func selectMediaBinVideo(_ item: VideoItem, commandDown: Bool, shiftDown: Bool) {
        let pool = displayedVideos
        if !commandDown && !shiftDown {
            mediaBinSelectedVideoIDs = [item.id]
            mediaBinSelectionAnchorID = item.id
            selectVideo(item)
            return
        }

        if shiftDown {
            let anchorID = mediaBinSelectionAnchorID ?? mediaBinSelectedVideoIDs.last ?? activeVideoID
            if let anchorID,
               let anchorIdx = pool.firstIndex(where: { $0.id == anchorID }),
               let targetIdx = pool.firstIndex(where: { $0.id == item.id }) {
                let low = min(anchorIdx, targetIdx)
                let high = max(anchorIdx, targetIdx)
                let rangeIDs = pool[low...high].map(\.id)
                if commandDown {
                    let existing = Set(mediaBinSelectedVideoIDs)
                    for id in rangeIDs where !existing.contains(id) {
                        mediaBinSelectedVideoIDs.append(id)
                    }
                } else {
                    mediaBinSelectedVideoIDs = rangeIDs
                }
                mediaBinSelectionAnchorID = anchorID
                selectedVideoIDs = Set(mediaBinSelectedVideoIDs)
            } else {
                mediaBinSelectedVideoIDs = [item.id]
                mediaBinSelectionAnchorID = item.id
                selectVideo(item)
            }
            return
        }

        // Command-click toggle without resetting timeline playhead
        if mediaBinSelectedVideoIDs.isEmpty,
           let currentActive = activeVideoID,
           pool.contains(where: { $0.id == currentActive }) {
            mediaBinSelectedVideoIDs = [currentActive]
        }

        if let existingIdx = mediaBinSelectedVideoIDs.firstIndex(of: item.id) {
            mediaBinSelectedVideoIDs.remove(at: existingIdx)
            mediaBinSelectionAnchorID = mediaBinSelectedVideoIDs.last
        } else {
            mediaBinSelectedVideoIDs.append(item.id)
            mediaBinSelectionAnchorID = item.id
        }
        selectedVideoIDs = Set(mediaBinSelectedVideoIDs)
    }

    func clearMediaBinMultiSelection() {
        if let active = activeVideoID,
           displayedVideos.contains(where: { $0.id == active }) {
            mediaBinSelectedVideoIDs = [active]
            mediaBinSelectionAnchorID = active
            selectedVideoIDs = [active]
        } else {
            mediaBinSelectedVideoIDs = []
            mediaBinSelectionAnchorID = nil
            selectedVideoIDs = []
        }
    }

    func pruneMediaBinSelectionToDisplayed() {
        let visibleIDs = Set(displayedVideos.map(\.id))
        let filtered = mediaBinSelectedVideoIDs.filter { visibleIDs.contains($0) }
        if filtered != mediaBinSelectedVideoIDs {
            mediaBinSelectedVideoIDs = filtered
        }
        if let anchor = mediaBinSelectionAnchorID, !visibleIDs.contains(anchor) {
            mediaBinSelectionAnchorID = mediaBinSelectedVideoIDs.last
        }
    }

    func selectAllVideos(inDevelop: Bool = false) {
        let targets = inDevelop ? (displayedVideos.isEmpty ? sortedVideos : displayedVideos) : displayedVideos
        let previousActiveID = activeVideoID
        MediaFilterEngine.selectAll(
            in: targets,
            selectedIDs: &selectedVideoIDs,
            activeID: &activeVideoID
        )

        if let active = activeVideo {
            activeOutputColorSpace = active.grade.outputSpace
            if isDevelopActive && previousActiveID != active.id {
                rebuildTimelineComposition(preservePlayhead: false)
            }
        }
    }

    func openInDevelop(_ item: VideoItem) {
        if !selectedVideoIDs.contains(item.id) {
            selectedVideoIDs = [item.id]
        }
        activeVideoID = item.id
        if let existingClip = timeline.v1Clips.first(where: { $0.sourceVideoID == item.id }) {
            activeTimelineClipID = existingClip.id
            selectedTimelineClipIDs = [existingClip.id]
            activeOutputColorSpace = existingClip.grade.outputSpace
        } else {
            appendVideoToTimeline(item)
        }
        onOpenDevelop?()
    }

    func selectNextVideo() {
        if let next = MediaFilterEngine.neighborItem(
            offset: 1,
            in: displayedVideos,
            all: sortedVideos,
            activeID: activeVideoID
        ) {
            selectVideo(next)
        }
    }

    func selectPreviousVideo() {
        if let previous = MediaFilterEngine.neighborItem(
            offset: -1,
            in: displayedVideos,
            all: sortedVideos,
            activeID: activeVideoID
        ) {
            selectVideo(previous)
        }
    }

    // MARK: - Rating & Flags

    func setRating(_ rating: Int, for item: VideoItem? = nil) {
        let targets = item.map { [$0] } ?? targetVideosForBatchAction
        guard !targets.isEmpty else { return }
        let clamped = max(0, min(5, rating))
        for target in targets {
            target.rating = clamped
        }
        objectWillChange.send()
        onCatalogDirty?()
    }

    func setFlag(_ flag: PickFlag, for item: VideoItem? = nil) {
        let targets = item.map { [$0] } ?? targetVideosForBatchAction
        guard !targets.isEmpty else { return }
        for target in targets {
            target.flag = flag
        }
        objectWillChange.send()
        onCatalogDirty?()
    }

    // MARK: - Timeline Editing & Undo/Redo (V1 / A1)

    private func makeTimelineSnapshot() -> TimelineSnapshot {
        TimelineSnapshot(
            timeline: timeline,
            selectedIDs: selectedTimelineClipIDs,
            selectedAudioIDs: selectedAudioClipIDs,
            activeID: activeTimelineClipID,
            selectedTransitionClipID: selectedTransitionClipID,
            selectedTextClipID: selectedTextClipID
        )
    }

    private func pushTimelineUndoSnapshot(_ snapshot: TimelineSnapshot? = nil) {
        let entry = snapshot ?? makeTimelineSnapshot()
        timelineUndoStack.append(entry)
        if timelineUndoStack.count > Self.maxTimelineUndoDepth {
            timelineUndoStack.removeFirst(timelineUndoStack.count - Self.maxTimelineUndoDepth)
        }
        timelineRedoStack.removeAll()
        objectWillChange.send()
    }

    func undoTimeline() {
        guard let snapshot = timelineUndoStack.popLast() else { return }
        timelineRedoStack.append(makeTimelineSnapshot())
        restoreTimelineSnapshot(snapshot)
    }

    func redoTimeline() {
        guard let snapshot = timelineRedoStack.popLast() else { return }
        timelineUndoStack.append(makeTimelineSnapshot())
        restoreTimelineSnapshot(snapshot)
    }

    private func restoreTimelineSnapshot(_ snapshot: TimelineSnapshot) {
        let validVideoIDs = Set(videos.map(\.id))
        var restored = snapshot.timeline
        restored.v1Clips = restored.v1Clips.filter { validVideoIDs.contains($0.sourceVideoID) }
        timeline = restored

        let validClipIDs = Set(restored.v1Clips.map(\.id))
        let validExtraAudioIDs = Set(restored.allExtraAudioClips.map(\.id))
        let allValidAudioIDs = validClipIDs.union(validExtraAudioIDs)
        selectedTimelineClipIDs = snapshot.selectedIDs.intersection(validClipIDs)
        selectedAudioClipIDs = snapshot.selectedAudioIDs.intersection(allValidAudioIDs)
        if let active = snapshot.activeID, validClipIDs.contains(active) {
            activeTimelineClipID = active
        } else {
            activeTimelineClipID = restored.v1Clips.first?.id
        }
        if let transID = snapshot.selectedTransitionClipID,
           let idx = restored.v1Clips.firstIndex(where: { $0.id == transID }),
           restored.v1Clips[idx].outgoingTransition != nil {
            selectedTransitionClipID = transID
        } else {
            selectedTransitionClipID = nil
        }
        if let textID = snapshot.selectedTextClipID,
           restored.textTrack.clip(id: textID) != nil {
            selectedTextClipID = textID
        } else {
            selectedTextClipID = nil
        }
        if selectedTransitionClipID == nil && selectedTextClipID == nil && selectedTimelineClipIDs.isEmpty && selectedAudioClipIDs.isEmpty, let activeTimelineClipID {
            selectedTimelineClipIDs = [activeTimelineClipID]
        }
        if let activeTimelineClip = activeTimelineClip {
            activeOutputColorSpace = activeTimelineClip.grade.outputSpace
        }
        syncCropToRenderer()
        syncTransitionLiveStateToPlayer()
        prewarmWaveforms(for: restored.allExtraAudioClips)
        objectWillChange.send()
        if isDevelopActive {
            rebuildTimelineComposition(preservePlayhead: true, forceReload: true)
        }
    }

    func appendVideoToTimeline(_ video: VideoItem, at index: Int? = nil) {
        appendVideosToTimeline([video], at: index)
    }

    func appendVideosToTimeline(_ videosToAppend: [VideoItem], at index: Int? = nil) {
        guard !videosToAppend.isEmpty else { return }
        pushTimelineUndoSnapshot()
        let newClips: [TimelineClip] = videosToAppend.map { video in
            let duration = video.metadata?.durationSeconds
            let safeEnd = (duration.map { $0.isFinite && $0 > TimelineClip.minimumDurationSeconds ? $0 : 5.0 }) ?? 5.0
            return TimelineClip(
                sourceVideoID: video.id,
                trimStartSeconds: 0,
                trimEndSeconds: safeEnd,
                grade: video.grade,
                hasAudio: video.metadata?.hasAudio ?? true
            )
        }
        var clips = timeline.v1Clips
        let clampedIndex = index.map { max(0, min(clips.count, $0)) } ?? clips.count
        clips.insert(contentsOf: newClips, at: clampedIndex)
        timeline.v1Clips = clips
        if let lastVideo = videosToAppend.last, let lastClip = newClips.last {
            activeVideoID = lastVideo.id
            activeTimelineClipID = lastClip.id
            selectedTimelineClipIDs = Set(newClips.map(\.id))
            selectedAudioClipIDs = []
            if playingTimelineClipID == nil {
                playingTimelineClipID = newClips.first?.id
            }
            activeOutputColorSpace = lastClip.grade.outputSpace
        }
        if isDevelopActive {
            rebuildTimelineComposition(preservePlayhead: true)
        }
    }

    func appendSelectedMediaBinVideosToTimeline() {
        let videoByID = Dictionary(uniqueKeysWithValues: videos.map { ($0.id, $0) })
        let ordered = mediaBinSelectedVideoIDs.compactMap { videoByID[$0] }
        guard !ordered.isEmpty else { return }
        appendVideosToTimeline(ordered)
        onStatusToast?("已按顺序加入 \(ordered.count) 段素材到 V1")
    }

    /// One-click Smart Template timeline assembly (mirrors Veyo Mobile's Smart Templates workflow).
    /// Maps candidate videos across template slots, trims to each slot's target duration,
    /// attaches built-in transitions (`cross_dissolve` / `dip_to_black`), and applies audio mute preference.
    func applySmartTemplate(
        _ template: VeyoSmartTemplate,
        videos sourceVideos: [VideoItem],
        replaceExistingTimeline: Bool = true
    ) {
        let available = sourceVideos.filter { !$0.isMissing }
        guard !available.isEmpty, !template.slots.isEmpty else {
            onStatusToast?("请先导入至少 1 段可用视频素材")
            return
        }

        pushTimelineUndoSnapshot()

        var assembled: [TimelineClip] = []
        assembled.reserveCapacity(template.slots.count)

        for (slotIndex, slot) in template.slots.enumerated() {
            let video = available[slotIndex % available.count]
            let actualDuration = video.metadata?.durationSeconds ?? max(slot.durationSeconds, 5.0)
            let safeActual = (actualDuration.isFinite && actualDuration > TimelineClip.minimumDurationSeconds) ? actualDuration : 5.0
            let targetDur = min(safeActual, max(TimelineClip.minimumDurationSeconds, slot.durationSeconds))
            // Trim from gentle center-biased offset when source clip is significantly longer than the slot
            let trimStart: Double = safeActual > targetDur * 1.6 ? min((safeActual - targetDur) * 0.25, 2.0) : 0
            let trimEnd = min(safeActual, trimStart + targetDur)

            var outgoingTransition: TimelineTransition? = nil
            if slotIndex + 1 < template.slots.count,
               let effectID = slot.transitionToNext.builtInEffectID,
               let entry = BuiltInTransitionsLibrary.entry(for: effectID) {
                var trans = BuiltInTransitionsLibrary.makeTransition(from: entry, source: .builtIn)
                trans.durationSeconds = min(max(TimelineTransition.minDurationSeconds, slot.transitionDurationSeconds), TimelineTransition.maxDurationSeconds)
                outgoingTransition = trans
            }

            assembled.append(
                TimelineClip(
                    sourceVideoID: video.id,
                    trimStartSeconds: trimStart,
                    trimEndSeconds: max(trimStart + TimelineClip.minimumDurationSeconds, trimEnd),
                    grade: video.grade,
                    hasAudio: video.metadata?.hasAudio ?? true,
                    isAudioMuted: template.muteOriginalAudio,
                    outgoingTransition: outgoingTransition
                )
            )
        }

        if replaceExistingTimeline {
            timeline.v1Clips = assembled
            timeline.isAudioTrackMuted = template.muteOriginalAudio
        } else {
            var existing = timeline.v1Clips
            existing.append(contentsOf: assembled)
            timeline.v1Clips = existing
        }

        if let firstClip = assembled.first {
            activeTimelineClipID = firstClip.id
            playingTimelineClipID = firstClip.id
            selectedTimelineClipIDs = Set(assembled.map(\.id))
            selectedAudioClipIDs = []
            selectedTransitionClipID = nil
            selectedTextClipID = nil
            if let firstSource = sourceVideo(for: firstClip) {
                activeVideoID = firstSource.id
                activeOutputColorSpace = firstClip.grade.outputSpace
            }
        }

        syncTransitionLiveStateToPlayer()
        if isDevelopActive {
            rebuildTimelineComposition(preservePlayhead: !replaceExistingTimeline, forceReload: true)
            if replaceExistingTimeline {
                playerController?.seek(toSeconds: 0, exact: true)
            }
        }
        onStatusToast?("已套用模板「\(template.title)」：共 \(assembled.count) 镜")
    }

    func moveTimelineClip(id: UUID, toIndex destination: Int) {
        var clips = timeline.v1Clips
        guard let fromIndex = clips.firstIndex(where: { $0.id == id }) else { return }
        let clampedDest = max(0, min(clips.count - 1, destination))
        guard fromIndex != clampedDest else { return }
        pushTimelineUndoSnapshot()
        let moving = clips.remove(at: fromIndex)
        clips.insert(moving, at: clampedDest)
        timeline.v1Clips = clips
        validateSelectedTransition()
        if isDevelopActive {
            rebuildTimelineComposition(preservePlayhead: true)
        }
    }

    func trimTimelineClip(id: UUID, trimStart: Double, trimEnd: Double, commitComposition: Bool) {
        if pendingTrimSnapshot == nil {
            pendingTrimSnapshot = makeTimelineSnapshot()
        }
        var clips = timeline.v1Clips
        guard let idx = clips.firstIndex(where: { $0.id == id }) else { return }
        let maxDuration = sourceVideo(for: clips[idx])?.metadata?.durationSeconds ?? max(clips[idx].trimEndSeconds, 600.0)
        let clampedStart = max(0, min(trimStart, maxDuration - TimelineClip.minimumDurationSeconds))
        let clampedEnd = max(clampedStart + TimelineClip.minimumDurationSeconds, min(trimEnd, maxDuration))
        clips[idx].trimStartSeconds = clampedStart
        clips[idx].trimEndSeconds = clampedEnd
        timeline.v1Clips = clips
        validateSelectedTransition()
        if commitComposition {
            if let snapshot = pendingTrimSnapshot {
                pendingTrimSnapshot = nil
                if snapshot.timeline != timeline {
                    pushTimelineUndoSnapshot(snapshot)
                }
            }
            if isDevelopActive {
                rebuildTimelineComposition(preservePlayhead: true)
            }
        }
    }

    func removeSelectedTimelineClips() {
        if let textID = selectedTextClipID,
           timeline.textTrack.clip(id: textID) != nil {
            deleteTextClip(id: textID)
            return
        }

        if let transID = selectedTransitionClipID,
           transition(forClipID: transID) != nil {
            removeTransition(fromClipID: transID)
            return
        }

        let extraAudioIDs = Set(timeline.allExtraAudioClips.map(\.id))
        let selectedExtraAudio = selectedAudioClipIDs.intersection(extraAudioIDs)
        let selectedV1 = selectedTimelineClipIDs

        if !selectedExtraAudio.isEmpty || !selectedV1.isEmpty {
            pushTimelineUndoSnapshot()
            if !selectedExtraAudio.isEmpty {
                removeAudioClips(selectedExtraAudio, recordUndo: false)
            }
            if !selectedV1.isEmpty {
                removeTimelineClips(selectedV1, recordUndo: false)
            }
            return
        }

        // Do not delete V1 video when only linked A1 audio is independently selected.
        if !selectedAudioClipIDs.isEmpty {
            return
        }

        if let activeTimelineClipID {
            removeTimelineClips([activeTimelineClipID], recordUndo: true)
        }
    }

    func removeAudioClips(_ ids: Set<UUID>, recordUndo: Bool = true) {
        guard !ids.isEmpty else { return }
        let existingExtra = Set(timeline.allExtraAudioClips.map(\.id))
        guard !existingExtra.isDisjoint(with: ids) else { return }
        if recordUndo {
            pushTimelineUndoSnapshot()
        }
        var updatedTracks = timeline.tracks
        for tIdx in updatedTracks.indices where updatedTracks[tIdx].kind == .audio {
            updatedTracks[tIdx].audioClips.removeAll { ids.contains($0.id) }
        }
        timeline.tracks = updatedTracks
        selectedAudioClipIDs.subtract(ids)
        if isDevelopActive {
            rebuildTimelineComposition(preservePlayhead: true, forceReload: true)
        }
    }

    func removeTimelineClips(_ ids: Set<UUID>, recordUndo: Bool = true) {
        guard !ids.isEmpty else { return }
        let existingIDs = Set(timeline.v1Clips.map(\.id))
        guard !existingIDs.isDisjoint(with: ids) else { return }
        if recordUndo {
            pushTimelineUndoSnapshot()
        }
        var clips = timeline.v1Clips
        clips.removeAll { ids.contains($0.id) }
        timeline.v1Clips = clips
        selectedTimelineClipIDs.subtract(ids)
        if let activeID = activeTimelineClipID, ids.contains(activeID) {
            activeTimelineClipID = clips.first?.id
        }
        if selectedTimelineClipIDs.isEmpty, let activeID = activeTimelineClipID {
            selectedTimelineClipIDs = [activeID]
        }
        if let playingID = playingTimelineClipID, ids.contains(playingID) {
            playingTimelineClipID = clips.first?.id
        }
        validateSelectedTransition()
        if isDevelopActive {
            rebuildTimelineComposition(preservePlayhead: true)
        }
    }

    // MARK: - Split Clip at Playhead (Cmd + B)

    private enum SplitTarget {
        case video(index: Int, clip: TimelineClip, offsetInClip: Double)
        case audio(trackIndex: Int, clipIndex: Int, clip: AudioClip, offsetInClip: Double)
    }

    var canSplitAtPlayhead: Bool {
        splitTargetAtPlayhead() != nil
    }

    private func splitVideoTargetAtPlayhead(onlySelected: Bool) -> SplitTarget? {
        guard let player = playerController else { return nil }
        let playhead = player.currentTimeSeconds
        let clips = timeline.v1Clips
        guard playhead.isFinite, !clips.isEmpty else { return nil }

        let targetIndex: Int? = {
            if let activeID = activeTimelineClipID,
               selectedTimelineClipIDs.contains(activeID),
               let idx = clips.firstIndex(where: { $0.id == activeID }) {
                let c = clips[idx]
                if playhead > c.timelineStartSeconds && playhead < c.timelineEndSeconds {
                    return idx
                }
            }
            if let idx = clips.firstIndex(where: {
                selectedTimelineClipIDs.contains($0.id) &&
                playhead > $0.timelineStartSeconds &&
                playhead < $0.timelineEndSeconds
            }) {
                return idx
            }
            if onlySelected { return nil }
            return clips.firstIndex(where: {
                playhead >= $0.timelineStartSeconds && playhead <= $0.timelineEndSeconds
            })
        }()

        guard let idx = targetIndex else { return nil }
        let clip = clips[idx]
        let rawFPS = sourceVideo(for: clip)?.metadata?.nominalFrameRate ?? player.nominalFrameRate
        let fps = (rawFPS.isFinite && rawFPS > 1.0) ? rawFPS : 30.0
        let minEdge = max(1.0 / fps, TimelineClip.minimumDurationSeconds)
        let offset = playhead - clip.timelineStartSeconds
        let remaining = clip.durationSeconds - offset
        guard offset >= minEdge, remaining >= minEdge else { return nil }
        return .video(index: idx, clip: clip, offsetInClip: offset)
    }

    private func splitAudioTargetAtPlayhead(onlySelected: Bool) -> SplitTarget? {
        guard let player = playerController else { return nil }
        let playhead = player.currentTimeSeconds
        guard playhead.isFinite else { return nil }
        let rawFPS = player.nominalFrameRate
        let fps = (rawFPS.isFinite && rawFPS > 1.0) ? rawFPS : 30.0
        let minEdge = max(1.0 / fps, AudioClip.minimumDurationSeconds)

        var firstAudioTrackSeen = false
        for tIdx in timeline.tracks.indices where timeline.tracks[tIdx].kind == .audio {
            if !firstAudioTrackSeen {
                firstAudioTrackSeen = true
                continue
            }
            let audioClips = timeline.tracks[tIdx].audioClips
            for cIdx in audioClips.indices {
                let clip = audioClips[cIdx]
                if onlySelected && !selectedAudioClipIDs.contains(clip.id) {
                    continue
                }
                let offset = playhead - clip.startTime
                let remaining = clip.durationSeconds - offset
                if offset >= minEdge && remaining >= minEdge {
                    return .audio(trackIndex: tIdx, clipIndex: cIdx, clip: clip, offsetInClip: offset)
                }
            }
        }
        return nil
    }

    private func splitTargetAtPlayhead() -> SplitTarget? {
        splitAudioTargetAtPlayhead(onlySelected: true)
            ?? splitVideoTargetAtPlayhead(onlySelected: true)
            ?? splitVideoTargetAtPlayhead(onlySelected: false)
            ?? splitAudioTargetAtPlayhead(onlySelected: false)
    }

    func splitTimelineClipAtPlayhead() {
        guard let target = splitTargetAtPlayhead() else { return }
        pushTimelineUndoSnapshot()

        switch target {
        case .video(let index, let clip, let offsetInClip):
            let splitSourceTime = clip.trimStartSeconds + offsetInClip
            let leftClip = TimelineClip(
                id: clip.id,
                sourceVideoID: clip.sourceVideoID,
                timelineStartSeconds: clip.timelineStartSeconds,
                trimStartSeconds: clip.trimStartSeconds,
                trimEndSeconds: splitSourceTime,
                grade: clip.grade,
                crop: clip.crop,
                hasAudio: clip.hasAudio,
                isAudioMuted: clip.isAudioMuted,
                outgoingTransition: nil
            )
            let rightClip = TimelineClip(
                sourceVideoID: clip.sourceVideoID,
                trimStartSeconds: splitSourceTime,
                trimEndSeconds: clip.trimEndSeconds,
                grade: clip.grade,
                crop: clip.crop,
                hasAudio: clip.hasAudio,
                isAudioMuted: clip.isAudioMuted,
                outgoingTransition: clip.outgoingTransition
            )

            var clips = timeline.v1Clips
            clips.replaceSubrange(index...index, with: [leftClip, rightClip])
            timeline.v1Clips = clips
            activeTimelineClipID = rightClip.id
            selectedTimelineClipIDs = [rightClip.id]
            selectedAudioClipIDs = []
            selectedTransitionClipID = nil
            playingTimelineClipID = rightClip.id

            if isDevelopActive {
                rebuildTimelineComposition(preservePlayhead: true, forceReload: true)
            }
            onStatusToast?("Split Clip")

        case .audio(let trackIndex, let clipIndex, let clip, let offsetInClip):
            let splitSourceTime = clip.trimStart + offsetInClip
            let leftClip = AudioClip(
                id: clip.id,
                sourcePath: clip.sourcePath,
                bookmarkData: clip.bookmarkData,
                filename: clip.filename,
                trackID: clip.trackID,
                startTime: clip.startTime,
                trimStart: clip.trimStart,
                trimEnd: splitSourceTime,
                sourceDuration: clip.sourceDuration,
                isMuted: clip.isMuted,
                volume: clip.volume
            )
            let rightClip = AudioClip(
                sourcePath: clip.sourcePath,
                bookmarkData: clip.bookmarkData,
                filename: clip.filename,
                trackID: clip.trackID,
                startTime: clip.startTime + offsetInClip,
                trimStart: splitSourceTime,
                trimEnd: clip.trimEnd,
                sourceDuration: clip.sourceDuration,
                isMuted: clip.isMuted,
                volume: clip.volume
            )

            var tracks = timeline.tracks
            tracks[trackIndex].audioClips.replaceSubrange(clipIndex...clipIndex, with: [leftClip, rightClip])
            timeline.tracks = tracks
            selectedAudioClipIDs = [rightClip.id]

            if isDevelopActive {
                rebuildTimelineComposition(preservePlayhead: true, forceReload: true)
            }
            onStatusToast?("Split Audio Clip")
        }
    }

    func toggleTimelineAudioMute() {
        timeline.isAudioTrackMuted.toggle()
        if isDevelopActive {
            rebuildTimelineComposition(preservePlayhead: true, forceReload: true)
        }
    }

    // MARK: - Extra Audio Tracks (A2+) & Independent Audio Selection / Mute

    @discardableResult
    func addExtraAudioTrack() -> TimelineTrack {
        pushTimelineUndoSnapshot()
        let added = timeline.addAudioTrack()
        onStatusToast?("Added Audio Track \(added.name)")
        return added
    }

    func toggleAudioTrackMute(trackID: UUID) {
        timeline.toggleAudioTrackMute(trackID: trackID)
        if isDevelopActive {
            rebuildTimelineComposition(preservePlayhead: true, forceReload: true)
        }
    }

    func importAudioViaPanel(intoTrackID trackID: UUID? = nil) {
        let panel = NSOpenPanel()
        panel.title = "Import Audio / BGM"
        panel.prompt = "Import Audio"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = VideoSupportedFormats.allowedAudioContentTypes

        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        let insertionTime = trackID != nil ? (playerController?.currentTimeSeconds ?? 0) : nil
        importAudioFiles(panel.urls, intoTrackID: trackID, atSeconds: insertionTime)
    }

    func importAudioFiles(_ urls: [URL], intoTrackID trackID: UUID? = nil, atSeconds: Double? = nil) {
        let validURLs = urls
            .map(\.standardizedFileURL)
            .filter { VideoSupportedFormats.isSupportedAudio($0) || VideoSupportedFormats.isSupportedVideo($0) }
        guard !validURLs.isEmpty else { return }

        let targetTrackID: UUID
        var cursorSeconds = max(0, atSeconds ?? 0)
        if let trackID, let existing = timeline.audioTrack(id: trackID) {
            targetTrackID = existing.id
            if atSeconds == nil {
                cursorSeconds = existing.audioClips.map(\.endTime).max() ?? 0
            }
        } else if let firstExtra = timeline.extraAudioTracks.first {
            targetTrackID = firstExtra.id
            if atSeconds == nil {
                cursorSeconds = firstExtra.audioClips.map(\.endTime).max() ?? 0
            }
        } else {
            let created = addExtraAudioTrack()
            targetTrackID = created.id
            cursorSeconds = 0
        }

        Task { @MainActor in
            var createdClips: [AudioClip] = []
            for url in validURLs {
                let asset = AVURLAsset(url: url)
                let audioTracks = (try? await asset.loadTracks(withMediaType: .audio)) ?? []
                guard !audioTracks.isEmpty else { continue }
                let rawDuration = (try? await asset.load(.duration)) ?? .zero
                let seconds = (rawDuration.isValid && !rawDuration.isIndefinite && rawDuration.seconds.isFinite)
                    ? max(AudioClip.minimumDurationSeconds, rawDuration.seconds)
                    : 10.0
                let bookmark = CatalogStore.createBookmark(for: url)
                let clip = AudioClip(
                    sourcePath: url.path,
                    bookmarkData: bookmark,
                    filename: url.lastPathComponent,
                    trackID: targetTrackID,
                    startTime: cursorSeconds,
                    trimStart: 0,
                    trimEnd: seconds,
                    sourceDuration: seconds
                )
                createdClips.append(clip)
                cursorSeconds += clip.durationSeconds
            }

            guard !createdClips.isEmpty else {
                onStatusToast?("No readable audio track found")
                return
            }

            pushTimelineUndoSnapshot()
            if let idx = timeline.tracks.firstIndex(where: { $0.id == targetTrackID }) {
                timeline.tracks[idx].audioClips.append(contentsOf: createdClips)
            }
            selectedTimelineClipIDs = []
            selectedAudioClipIDs = Set(createdClips.map(\.id))
            prewarmWaveforms(for: createdClips)

            if isDevelopActive {
                rebuildTimelineComposition(preservePlayhead: true, forceReload: true)
            }
            let trackName = timeline.audioTrack(id: targetTrackID)?.name ?? "A2"
            onStatusToast?(
                createdClips.count == 1
                    ? "Added \(createdClips[0].filename) to \(trackName)"
                    : "Added \(createdClips.count) audio clips to \(trackName)"
            )
        }
    }

    func appendVideoAudioToExtraTrack(_ video: VideoItem, trackID: UUID? = nil, atSeconds: Double? = nil) {
        guard !video.isMissing else { return }
        importAudioFiles([video.url], intoTrackID: trackID, atSeconds: atSeconds)
    }

    func selectA1AudioOnly(_ clipID: UUID, shiftDown: Bool = false, commandDown: Bool = false) {
        let clips = timeline.v1Clips
        guard clips.contains(where: { $0.id == clipID }) else { return }
        selectedTransitionClipID = nil

        if shiftDown || commandDown {
            if selectedAudioClipIDs.contains(clipID) {
                selectedAudioClipIDs.remove(clipID)
            } else {
                selectedAudioClipIDs.insert(clipID)
            }
        } else {
            selectedTimelineClipIDs = []
            selectedAudioClipIDs = [clipID]
        }
    }

    func selectExtraAudioClip(
        _ clipID: UUID,
        onTrack trackID: UUID,
        shiftDown: Bool = false,
        commandDown: Bool = false
    ) {
        let trackClips = timeline.audioTrack(id: trackID)?.audioClips ?? []
        guard trackClips.contains(where: { $0.id == clipID }) else { return }
        selectedTransitionClipID = nil

        if shiftDown,
           let anchorIdx = trackClips.firstIndex(where: { selectedAudioClipIDs.contains($0.id) }),
           let targetIdx = trackClips.firstIndex(where: { $0.id == clipID }) {
            let range = min(anchorIdx, targetIdx)...max(anchorIdx, targetIdx)
            selectedTimelineClipIDs = []
            selectedAudioClipIDs.formUnion(trackClips[range].map(\.id))
        } else if commandDown {
            if selectedAudioClipIDs.contains(clipID) {
                selectedAudioClipIDs.remove(clipID)
            } else {
                selectedAudioClipIDs.insert(clipID)
            }
        } else {
            selectedTimelineClipIDs = []
            selectedAudioClipIDs = [clipID]
        }
    }

    func moveAudioClip(id: UUID, toTrackID targetTrackID: UUID? = nil, newStartTime: Double, commitUndo: Bool) {
        if pendingTrimSnapshot == nil {
            pendingTrimSnapshot = makeTimelineSnapshot()
        }
        guard let sourceTrackIdx = timeline.tracks.firstIndex(where: {
            $0.kind == .audio && $0.audioClips.contains(where: { $0.id == id })
        }),
        let clipIdx = timeline.tracks[sourceTrackIdx].audioClips.firstIndex(where: { $0.id == id }) else {
            return
        }

        let safeStart = (newStartTime.isFinite && newStartTime >= 0) ? newStartTime : 0
        var tracks = timeline.tracks
        var moving = tracks[sourceTrackIdx].audioClips[clipIdx]
        moving.startTime = safeStart

        if let targetTrackID,
           targetTrackID != tracks[sourceTrackIdx].id,
           let destTrackIdx = tracks.firstIndex(where: { $0.id == targetTrackID && $0.kind == .audio }),
           destTrackIdx != tracks.firstIndex(where: { $0.kind == .audio }) {
            tracks[sourceTrackIdx].audioClips.remove(at: clipIdx)
            moving.trackID = targetTrackID
            tracks[destTrackIdx].audioClips.append(moving)
        } else {
            tracks[sourceTrackIdx].audioClips[clipIdx] = moving
        }

        timeline.tracks = tracks
        if commitUndo {
            if let snapshot = pendingTrimSnapshot {
                pendingTrimSnapshot = nil
                if snapshot.timeline != timeline {
                    pushTimelineUndoSnapshot(snapshot)
                }
            }
            if isDevelopActive {
                rebuildTimelineComposition(preservePlayhead: true, forceReload: true)
            }
        }
    }

    func trimAudioClip(
        id: UUID,
        trimStart: Double,
        trimEnd: Double,
        newStartTime: Double? = nil,
        commitComposition: Bool
    ) {
        if pendingTrimSnapshot == nil {
            pendingTrimSnapshot = makeTimelineSnapshot()
        }
        var tracks = timeline.tracks
        guard let tIdx = tracks.firstIndex(where: {
            $0.kind == .audio && $0.audioClips.contains(where: { $0.id == id })
        }),
        let cIdx = tracks[tIdx].audioClips.firstIndex(where: { $0.id == id }) else {
            return
        }

        let current = tracks[tIdx].audioClips[cIdx]
        let maxDur = max(current.sourceDuration, current.trimEnd)
        let clampedStart = max(0, min(trimStart, maxDur - AudioClip.minimumDurationSeconds))
        let clampedEnd = max(clampedStart + AudioClip.minimumDurationSeconds, min(trimEnd, maxDur))
        tracks[tIdx].audioClips[cIdx].trimStart = clampedStart
        tracks[tIdx].audioClips[cIdx].trimEnd = clampedEnd
        if let newStartTime {
            tracks[tIdx].audioClips[cIdx].startTime = max(0, newStartTime.isFinite ? newStartTime : 0)
        }
        timeline.tracks = tracks

        if commitComposition {
            if let snapshot = pendingTrimSnapshot {
                pendingTrimSnapshot = nil
                if snapshot.timeline != timeline {
                    pushTimelineUndoSnapshot(snapshot)
                }
            }
            if isDevelopActive {
                rebuildTimelineComposition(preservePlayhead: true, forceReload: true)
            }
        }
    }

    // MARK: - On-Device Beat-Sync (Accelerate)

    var activeBeatSyncAudioClip: AudioClip? {
        let extras = timeline.allExtraAudioClips
        if let selected = extras.first(where: { selectedAudioClipIDs.contains($0.id) }) {
            return selected
        }
        return extras.first
    }

    func openBeatSyncSheet(forAudioClipID clipID: UUID? = nil) {
        let extras = timeline.allExtraAudioClips
        guard !extras.isEmpty else {
            onStatusToast?("请先从音乐库或本地添加一首背景音乐到音轨")
            return
        }
        if let clipID, extras.contains(where: { $0.id == clipID }) {
            selectedTimelineClipIDs = []
            selectedAudioClipIDs = [clipID]
        } else if !extras.contains(where: { selectedAudioClipIDs.contains($0.id) }), let first = extras.first {
            selectedTimelineClipIDs = []
            selectedAudioClipIDs = [first.id]
        }
        pausePlayback()
        isBeatSyncSheetPresented = true
        if activeBeatSyncAudioClip?.beatAnalysis == nil {
            analyzeBeatsForActiveAudio(force: false)
        }
    }

    func analyzeBeatsForActiveAudio(force: Bool = false) {
        guard let targetClip = activeBeatSyncAudioClip else { return }
        if !force, targetClip.beatAnalysis != nil { return }

        beatAnalysisTask?.cancel()
        isAnalyzingBeats = true
        let clipID = targetClip.id
        let audioURL = resolveAudioURL(for: targetClip)

        beatAnalysisTask = Task { [weak self] in
            let analysis = await AudioBeatAnalyzer.analyze(url: audioURL)
            guard let self, !Task.isCancelled else { return }
            self.updateAudioClip(id: clipID) { clip in
                clip.beatAnalysis = analysis
            }
            self.isAnalyzingBeats = false
            self.onCatalogDirty?()
            self.onStatusToast?("已识别 \(Int(analysis.bpm.rounded())) BPM · \(analysis.beatCount) 拍 · \(analysis.peakCount) 个高潮点")
        }
    }

    func setBeatSyncAudioEntryPoint(_ sourceSeconds: Double) {
        guard let clip = activeBeatSyncAudioClip else { return }
        let maxDuration = max(clip.sourceDuration, clip.trimEnd)
        let clampedStart = max(0, min(sourceSeconds, maxDuration - AudioClip.minimumDurationSeconds))
        let targetEnd = max(clampedStart + AudioClip.minimumDurationSeconds, maxDuration)
        pushTimelineUndoSnapshot()
        updateAudioClip(id: clip.id) { item in
            item.startTime = 0
            item.trimStart = clampedStart
            item.trimEnd = targetEnd
        }
        if isDevelopActive {
            rebuildTimelineComposition(preservePlayhead: true, forceReload: true)
        }
        onStatusToast?("已设置进曲点为 \(WorkspaceMusicFormatters.durationText(clampedStart))")
    }

    func toggleBeatMarker(id markerID: UUID) {
        guard let clip = activeBeatSyncAudioClip else { return }
        updateAudioClip(id: clip.id) { item in
            guard var analysis = item.beatAnalysis,
                  let idx = analysis.markers.firstIndex(where: { $0.id == markerID }) else { return }
            analysis.markers[idx].isEnabled.toggle()
            item.beatAnalysis = analysis
        }
        onCatalogDirty?()
    }

    func applyBeatSync() {
        guard let audioClip = activeBeatSyncAudioClip,
              let analysis = audioClip.beatAnalysis else {
            onStatusToast?("请先完成音乐节拍识别")
            return
        }

        if beatSyncConfig.mode == .markersOnly {
            isBeatSyncSheetPresented = false
            onStatusToast?("已在音轨保留 \(analysis.beatCount) 拍与 \(analysis.peakCount) 个高潮点标记")
            return
        }

        let clips = timeline.v1Clips
        guard !clips.isEmpty else {
            onStatusToast?("时间线 V1 还没有视频片段")
            return
        }

        let timelineMarkers: [(time: Double, kind: WorkspaceBeatKind, strength: Float)] = analysis.markers.compactMap { marker in
            guard marker.isEnabled else { return nil }
            let offsetSec = beatSyncConfig.offsetMilliseconds / 1000.0
            let timelineTime = audioClip.startTime + (marker.timeSeconds - audioClip.trimStart) + offsetSec
            guard timelineTime >= 0.08, timelineTime <= audioClip.endTime + 0.05 else { return nil }
            return (time: timelineTime, kind: marker.kind, strength: marker.strength)
        }.sorted { $0.time < $1.time }

        let minDur = max(TimelineClip.minimumDurationSeconds, beatSyncConfig.minClipDurationSeconds)
        let cutTimes: [Double]

        switch beatSyncConfig.mode {
        case .beats:
            let rhythm = timelineMarkers.filter { $0.kind == .beat || $0.kind == .downbeat }
            let step = max(1, beatSyncConfig.beatStep)
            var chosen: [Double] = []
            for (idx, item) in rhythm.enumerated() where idx % step == 0 {
                if let last = chosen.last, item.time - last < minDur { continue }
                chosen.append(item.time)
            }
            cutTimes = chosen

        case .peaks:
            let threshold = Float(max(0.15, min(0.95, 1.0 - beatSyncConfig.peakSensitivity * 0.72)))
            let peaks = timelineMarkers.filter { $0.kind == .peak && $0.strength >= threshold }
            let fallback = peaks.isEmpty ? timelineMarkers.filter { $0.kind == .downbeat } : peaks
            var chosen: [Double] = []
            for item in fallback {
                if let last = chosen.last, item.time - last < minDur { continue }
                chosen.append(item.time)
            }
            cutTimes = chosen

        case .buildUp:
            let rhythm = timelineMarkers.filter { $0.kind == .beat || $0.kind == .downbeat }
            let firstPeakTime = timelineMarkers.first(where: { $0.kind == .peak })?.time ?? (audioClip.startTime + audioClip.durationSeconds * 0.45)
            var chosen: [Double] = []
            var beatIdx = 0
            for item in rhythm {
                let step = item.time < firstPeakTime ? max(2, beatSyncConfig.beatStep * 2) : max(1, beatSyncConfig.beatStep)
                if beatIdx % step == 0 {
                    if let last = chosen.last, item.time - last < minDur {
                        beatIdx += 1
                        continue
                    }
                    chosen.append(item.time)
                }
                beatIdx += 1
            }
            cutTimes = chosen

        case .markersOnly:
            cutTimes = []
        }

        guard !cutTimes.isEmpty else {
            onStatusToast?("当前参数下没有可用的卡点切点，请调高灵敏度或切换模式")
            return
        }

        pushTimelineUndoSnapshot()
        var updatedClips = clips
        var cursor: Double = 0
        var cutIdx = 0
        var alignedCount = 0

        for idx in updatedClips.indices {
            while cutIdx < cutTimes.count && cutTimes[cutIdx] <= cursor + minDur {
                cutIdx += 1
            }
            guard cutIdx < cutTimes.count else { break }

            let targetDuration = cutTimes[cutIdx] - cursor
            let sourceMax = sourceVideo(for: updatedClips[idx])?.metadata?.durationSeconds ?? max(updatedClips[idx].trimEndSeconds, 600.0)
            let available = max(TimelineClip.minimumDurationSeconds, sourceMax - updatedClips[idx].trimStartSeconds)
            let clampedDur = min(available, max(minDur, targetDuration))
            updatedClips[idx].trimEndSeconds = updatedClips[idx].trimStartSeconds + clampedDur
            cursor += clampedDur
            cutIdx += 1
            alignedCount += 1
        }

        timeline.v1Clips = updatedClips
        validateSelectedTransition()
        if isDevelopActive {
            rebuildTimelineComposition(preservePlayhead: false, forceReload: true)
            playerController?.seek(toSeconds: 0, exact: true)
        }
        isBeatSyncSheetPresented = false
        onStatusToast?("已完成「\(beatSyncConfig.mode.displayName)」卡点，对齐 \(alignedCount) 个镜头（⌘Z 可撤销）")
    }

    private func updateAudioClip(id: UUID, mutate: (inout AudioClip) -> Void) {
        var updatedTracks = timeline.tracks
        for tIdx in updatedTracks.indices where updatedTracks[tIdx].kind == .audio {
            if let cIdx = updatedTracks[tIdx].audioClips.firstIndex(where: { $0.id == id }) {
                mutate(&updatedTracks[tIdx].audioClips[cIdx])
                timeline.tracks = updatedTracks
                return
            }
        }
    }

    var canMuteSelectedAudio: Bool {
        !selectedAudioClipIDs.isEmpty || !selectedTimelineClipIDs.isEmpty || activeTimelineClipID != nil
    }

    func toggleMuteSelectedAudioClips(explicitClipID: UUID? = nil) {
        let targetAudioIDs: Set<UUID>
        let targetVideoLinkedIDs: Set<UUID>

        if let explicitClipID {
            let extraIDs = Set(timeline.allExtraAudioClips.map(\.id))
            if extraIDs.contains(explicitClipID) {
                targetAudioIDs = selectedAudioClipIDs.contains(explicitClipID) ? selectedAudioClipIDs : [explicitClipID]
                targetVideoLinkedIDs = []
            } else {
                targetAudioIDs = []
                targetVideoLinkedIDs = selectedAudioClipIDs.contains(explicitClipID)
                    ? selectedAudioClipIDs
                    : (selectedTimelineClipIDs.contains(explicitClipID) ? selectedTimelineClipIDs : [explicitClipID])
            }
        } else if !selectedAudioClipIDs.isEmpty {
            let extraIDs = Set(timeline.allExtraAudioClips.map(\.id))
            targetAudioIDs = selectedAudioClipIDs.intersection(extraIDs)
            let v1IDs = Set(timeline.v1Clips.map(\.id))
            targetVideoLinkedIDs = selectedAudioClipIDs.intersection(v1IDs)
        } else if !selectedTimelineClipIDs.isEmpty {
            targetAudioIDs = []
            targetVideoLinkedIDs = selectedTimelineClipIDs
        } else if let activeTimelineClipID {
            targetAudioIDs = []
            targetVideoLinkedIDs = [activeTimelineClipID]
        } else {
            return
        }

        var hasUnmuted = false
        for clip in timeline.v1Clips where targetVideoLinkedIDs.contains(clip.id) && !clip.isAudioMuted {
            hasUnmuted = true
        }
        for clip in timeline.allExtraAudioClips where targetAudioIDs.contains(clip.id) && !clip.isMuted {
            hasUnmuted = true
        }
        guard !targetAudioIDs.isEmpty || !targetVideoLinkedIDs.isEmpty else { return }

        pushTimelineUndoSnapshot()
        let newMutedState = hasUnmuted

        var updatedTracks = timeline.tracks
        var firstAudioTrackSeen = false
        for tIdx in updatedTracks.indices where updatedTracks[tIdx].kind == .audio {
            if !firstAudioTrackSeen {
                firstAudioTrackSeen = true
                continue
            }
            for cIdx in updatedTracks[tIdx].audioClips.indices
                where targetAudioIDs.contains(updatedTracks[tIdx].audioClips[cIdx].id) {
                updatedTracks[tIdx].audioClips[cIdx].isMuted = newMutedState
            }
        }
        timeline.tracks = updatedTracks

        if !targetVideoLinkedIDs.isEmpty {
            var vClips = timeline.v1Clips
            for idx in vClips.indices where targetVideoLinkedIDs.contains(vClips[idx].id) {
                vClips[idx].isAudioMuted = newMutedState
            }
            timeline.v1Clips = vClips
        }

        if isDevelopActive {
            rebuildTimelineComposition(preservePlayhead: true, forceReload: true)
        }
        onStatusToast?(newMutedState ? "Muted Audio" : "Unmuted Audio")
    }

    func selectTimelineClip(
        _ clipID: UUID,
        commandDown: Bool = false,
        shiftDown: Bool = false,
        seekToClipIfOutside: Bool = true
    ) {
        let clips = timeline.v1Clips
        guard let target = clips.first(where: { $0.id == clipID }) else { return }
        selectedTransitionClipID = nil
        selectedTextClipID = nil

        if shiftDown,
           let anchorID = activeTimelineClipID,
           let anchorIdx = clips.firstIndex(where: { $0.id == anchorID }),
           let targetIdx = clips.firstIndex(where: { $0.id == clipID }) {
            let range = min(anchorIdx, targetIdx)...max(anchorIdx, targetIdx)
            selectedTimelineClipIDs.formUnion(clips[range].map(\.id))
            activeTimelineClipID = clipID
        } else if commandDown {
            if selectedTimelineClipIDs.contains(clipID) {
                selectedTimelineClipIDs.remove(clipID)
                if activeTimelineClipID == clipID {
                    activeTimelineClipID = selectedTimelineClipIDs.first ?? clipID
                }
            } else {
                selectedTimelineClipIDs.insert(clipID)
                activeTimelineClipID = clipID
            }
        } else {
            selectedTimelineClipIDs = [clipID]
            selectedAudioClipIDs = []
            activeTimelineClipID = clipID
        }

        if let source = sourceVideo(for: target) {
            activeVideoID = source.id
            selectedVideoIDs = [source.id]
        }

        if seekToClipIfOutside, !commandDown, !shiftDown, let player = playerController {
            handlePlayheadEnteredClip(target.id)
            let now = player.currentTimeSeconds
            if now < target.timelineStartSeconds || now >= target.timelineEndSeconds {
                let safeTargetTime: Double = target.timelineStartSeconds > 0
                    ? min(target.timelineEndSeconds - 0.001, target.timelineStartSeconds + 0.002)
                    : 0
                player.seek(toSeconds: safeTargetTime, exact: true)
            }
        }
    }

    func selectByMarquee(videoClipIDs: Set<UUID>, audioClipIDs: Set<UUID>) {
        if !videoClipIDs.isEmpty || !audioClipIDs.isEmpty {
            selectedTransitionClipID = nil
            selectedTextClipID = nil
        }
        if !videoClipIDs.isEmpty {
            selectedTimelineClipIDs = videoClipIDs
            selectedAudioClipIDs = audioClipIDs
            if let current = activeTimelineClipID, videoClipIDs.contains(current) {
                return
            }
            if let firstMatch = timeline.v1Clips.first(where: { videoClipIDs.contains($0.id) }) {
                activeTimelineClipID = firstMatch.id
                if let source = sourceVideo(for: firstMatch) {
                    activeVideoID = source.id
                }
            }
        } else if !audioClipIDs.isEmpty {
            selectedTimelineClipIDs = []
            selectedAudioClipIDs = audioClipIDs
        }
    }

    func clearTimelineSelection() {
        selectedTransitionClipID = nil
        selectedTextClipID = nil
    }

    // MARK: - Text Overlay Track (T1)

    func selectTextClip(id: UUID?) {
        guard let id else {
            selectedTextClipID = nil
            return
        }
        guard timeline.textTrack.clip(id: id) != nil else {
            selectedTextClipID = nil
            return
        }
        selectedTextClipID = id
        selectedTransitionClipID = nil
        selectedTimelineClipIDs = []
        selectedAudioClipIDs = []
    }

    func addTextPreset(_ preset: TextStylePreset, at seconds: Double? = nil) {
        guard !timeline.textTrack.isLocked else {
            onStatusToast?("文字轨 T1 已锁定")
            return
        }
        pushTimelineUndoSnapshot()
        let startTime = max(0, seconds ?? playerController?.currentTimeSeconds ?? 0)
        guard let added = timeline.textTrack.addPreset(
            preset,
            at: startTime,
            durationSeconds: TextOverlayClip.defaultDurationSeconds
        ) else {
            return
        }
        selectTextClip(id: added.id)
        onStatusToast?("已添加文字：\(preset.name)")
    }

    func updateTextClip(_ clip: TextOverlayClip, commitUndo: Bool) {
        guard !timeline.textTrack.isLocked else { return }
        if pendingTextEditSnapshot == nil {
            pendingTextEditSnapshot = makeTimelineSnapshot()
        }
        timeline.textTrack.updateClip(clip)
        if commitUndo, let snapshot = pendingTextEditSnapshot {
            pendingTextEditSnapshot = nil
            if snapshot.timeline != timeline {
                pushTimelineUndoSnapshot(snapshot)
            }
        }
    }

    func resetTextClipStyle(id: UUID) {
        guard !timeline.textTrack.isLocked,
              let clip = timeline.textTrack.clip(id: id) else { return }
        pushTimelineUndoSnapshot()
        let baseStyle = TextStylePreset.preset(id: clip.style.presetID)?.style ?? .default
        var updated = clip
        updated.style = baseStyle
        timeline.textTrack.updateClip(updated)
    }

    func deleteTextClip(id: UUID) {
        guard !timeline.textTrack.isLocked else {
            onStatusToast?("文字轨 T1 已锁定")
            return
        }
        guard timeline.textTrack.clip(id: id) != nil else { return }
        pushTimelineUndoSnapshot()
        timeline.textTrack.removeClip(id: id)
        if selectedTextClipID == id {
            selectedTextClipID = nil
        }
    }

    func toggleTextTrackVisibility() {
        timeline.textTrack.toggleVisibility()
    }

    func toggleTextTrackLock() {
        timeline.textTrack.toggleLock()
    }

    // MARK: - Timeline Transitions (Built-in & Cloud)

    private func validateSelectedTransition() {
        guard let transID = selectedTransitionClipID else { return }
        let clips = timeline.v1Clips
        guard let idx = clips.firstIndex(where: { $0.id == transID }),
              idx + 1 < clips.count,
              clips[idx].outgoingTransition != nil else {
            selectedTransitionClipID = nil
            return
        }
    }

    func resolveTransitionEntry(
        effectID: String,
        preferredSource: TimelineTransitionSource? = nil
    ) -> (entry: CloudEffectCatalogEntry, source: TimelineTransitionSource)? {
        if preferredSource == .cloud,
           let cloudEntry = cloudEffects?.catalog.items.first(where: { $0.kind == .transition && $0.id == effectID }) {
            return (cloudEntry, .cloud)
        }
        if preferredSource == .builtIn,
           let builtIn = BuiltInTransitionsLibrary.entry(for: effectID) {
            return (builtIn, .builtIn)
        }
        if let builtIn = BuiltInTransitionsLibrary.entry(for: effectID) {
            return (builtIn, .builtIn)
        }
        if let cloudEntry = cloudEffects?.catalog.items.first(where: { $0.kind == .transition && $0.id == effectID }) {
            return (cloudEntry, .cloud)
        }
        return nil
    }

    func transition(forClipID clipID: UUID) -> TimelineTransition? {
        let clips = timeline.v1Clips
        guard let idx = clips.firstIndex(where: { $0.id == clipID }),
              idx + 1 < clips.count else {
            return nil
        }
        return clips[idx].outgoingTransition
    }

    func maxTransitionOverlap(forClipID clipID: UUID) -> Double {
        let clips = timeline.v1Clips
        guard let idx = clips.firstIndex(where: { $0.id == clipID }),
              idx + 1 < clips.count else {
            return TimelineTransition.defaultDurationSeconds
        }
        return max(TimelineTransition.minDurationSeconds, timeline.maxOverlapSeconds(afterClipAt: idx))
    }

    func selectTransition(forClipID clipID: UUID) {
        let clips = timeline.v1Clips
        guard let idx = clips.firstIndex(where: { $0.id == clipID }),
              idx + 1 < clips.count,
              clips[idx].outgoingTransition != nil else {
            return
        }
        selectedTransitionClipID = clipID
        selectedTextClipID = nil
        selectedTimelineClipIDs = []
        selectedAudioClipIDs = []
        if let player = playerController,
           let win = timeline.transitionWindow(afterClipAt: idx) {
            let now = player.currentTimeSeconds
            if now < win.start || now >= win.end {
                let mid = (win.start + win.end) * 0.5
                player.seek(toSeconds: mid, exact: true)
            }
        }
    }

    func applyTransition(
        effectID: String,
        toClipID clipID: UUID,
        preferredSource: TimelineTransitionSource? = nil
    ) {
        let clipsSnapshot = timeline.v1Clips
        guard let idx = clipsSnapshot.firstIndex(where: { $0.id == clipID }),
              idx + 1 < clipsSnapshot.count else {
            onStatusToast?("请选择两个相邻视频片段之间的接缝")
            return
        }
        guard let resolved = resolveTransitionEntry(effectID: effectID, preferredSource: preferredSource) else {
            onStatusToast?("未找到转场效果：\(effectID)")
            return
        }

        if resolved.source == .cloud, let manager = cloudEffects {
            switch manager.installState(for: resolved.entry) {
            case .notDownloaded:
                onStatusToast?("正在下载云端转场「\(resolved.entry.name)」…")
                Task { @MainActor [weak self] in
                    await manager.downloadOrUpdate(resolved.entry)
                    guard let self else { return }
                    if case .installed = manager.installState(for: resolved.entry) {
                        self.applyTransition(effectID: resolved.entry.id, toClipID: clipID, preferredSource: .cloud)
                    } else {
                        self.onStatusToast?("下载云端转场失败：\(resolved.entry.name)")
                    }
                }
                return
            case .downloading:
                onStatusToast?("正在下载「\(resolved.entry.name)」，完成后即可使用")
                return
            case .incompatibleEngine(let required):
                onStatusToast?("转场「\(resolved.entry.name)」需要引擎 v\(required)")
                return
            case .installed, .updateAvailable:
                manager.markEffectUsed(id: resolved.entry.id)
            }
        }

        pushTimelineUndoSnapshot()
        var clips = timeline.v1Clips
        guard let targetIdx = clips.firstIndex(where: { $0.id == clipID }),
              targetIdx + 1 < clips.count else { return }

        let newTransition = BuiltInTransitionsLibrary.makeTransition(from: resolved.entry, source: resolved.source)
        clips[targetIdx].outgoingTransition = newTransition
        timeline.v1Clips = clips

        selectedTransitionClipID = clipID
        selectedTextClipID = nil
        selectedTimelineClipIDs = []
        selectedAudioClipIDs = []
        syncTransitionLiveStateToPlayer()

        if isDevelopActive {
            rebuildTimelineComposition(preservePlayhead: true, forceReload: true)
            if let player = playerController,
               let win = timeline.transitionWindow(afterClipAt: targetIdx) {
                let now = player.currentTimeSeconds
                if now < win.start || now >= win.end {
                    player.seek(toSeconds: (win.start + win.end) * 0.5, exact: true)
                }
            }
        }
        onStatusToast?("已添加转场：\(newTransition.name)")
    }

    func updateTransitionDuration(
        forClipID clipID: UUID,
        durationSeconds: Double,
        commitComposition: Bool
    ) {
        if pendingTransitionSnapshot == nil {
            pendingTransitionSnapshot = makeTimelineSnapshot()
        }
        var clips = timeline.v1Clips
        guard let idx = clips.firstIndex(where: { $0.id == clipID }),
              idx + 1 < clips.count,
              var trans = clips[idx].outgoingTransition else {
            return
        }
        let maxDur = max(
            TimelineTransition.minDurationSeconds,
            min(TimelineTransition.maxDurationSeconds, timeline.maxOverlapSeconds(afterClipAt: idx))
        )
        let clamped = min(max(TimelineTransition.minDurationSeconds, durationSeconds), maxDur)
        trans.durationSeconds = clamped
        clips[idx].outgoingTransition = trans
        timeline.v1Clips = clips
        syncTransitionLiveStateToPlayer()

        if commitComposition {
            if let snapshot = pendingTransitionSnapshot {
                pendingTransitionSnapshot = nil
                if snapshot.timeline != timeline {
                    pushTimelineUndoSnapshot(snapshot)
                }
            }
            if isDevelopActive {
                rebuildTimelineComposition(preservePlayhead: true, forceReload: true)
            }
        }
    }

    func updateTransitionEasing(forClipID clipID: UUID, easing: TimelineTransitionEasing) {
        var clips = timeline.v1Clips
        guard let idx = clips.firstIndex(where: { $0.id == clipID }),
              idx + 1 < clips.count,
              var trans = clips[idx].outgoingTransition,
              trans.easing != easing else {
            return
        }
        pushTimelineUndoSnapshot()
        trans.easing = easing
        clips[idx].outgoingTransition = trans
        timeline.v1Clips = clips
        syncTransitionLiveStateToPlayer()
        playerController?.refreshPausedFrame()
    }

    func updateTransitionParameter(
        forClipID clipID: UUID,
        key: String,
        value: Double,
        commitUndo: Bool
    ) {
        if pendingTransitionSnapshot == nil {
            pendingTransitionSnapshot = makeTimelineSnapshot()
        }
        var clips = timeline.v1Clips
        guard let idx = clips.firstIndex(where: { $0.id == clipID }),
              idx + 1 < clips.count,
              var trans = clips[idx].outgoingTransition else {
            return
        }
        trans.parameters[key] = value
        clips[idx].outgoingTransition = trans
        timeline.v1Clips = clips
        syncTransitionLiveStateToPlayer()
        playerController?.refreshPausedFrame()

        if commitUndo, let snapshot = pendingTransitionSnapshot {
            pendingTransitionSnapshot = nil
            if snapshot.timeline != timeline {
                pushTimelineUndoSnapshot(snapshot)
            }
        }
    }

    func resetTransitionParameters(forClipID clipID: UUID) {
        var clips = timeline.v1Clips
        guard let idx = clips.firstIndex(where: { $0.id == clipID }),
              idx + 1 < clips.count,
              let current = clips[idx].outgoingTransition else {
            return
        }
        guard let resolved = resolveTransitionEntry(effectID: current.effectID, preferredSource: current.source) else {
            return
        }
        pushTimelineUndoSnapshot()
        clips[idx].outgoingTransition = BuiltInTransitionsLibrary.makeTransition(from: resolved.entry, source: current.source)
        timeline.v1Clips = clips
        syncTransitionLiveStateToPlayer()
        if isDevelopActive {
            rebuildTimelineComposition(preservePlayhead: true, forceReload: true)
        }
        onStatusToast?("已重置转场参数")
    }

    func removeTransition(fromClipID clipID: UUID) {
        var clips = timeline.v1Clips
        guard let idx = clips.firstIndex(where: { $0.id == clipID }),
              clips[idx].outgoingTransition != nil else {
            return
        }
        pushTimelineUndoSnapshot()
        clips[idx].outgoingTransition = nil
        timeline.v1Clips = clips
        if selectedTransitionClipID == clipID {
            selectedTransitionClipID = nil
        }
        syncTransitionLiveStateToPlayer()
        if isDevelopActive {
            rebuildTimelineComposition(preservePlayhead: true, forceReload: true)
        }
        onStatusToast?("已删除转场")
    }

    func previewTransition(forClipID clipID: UUID) {
        let clips = timeline.v1Clips
        guard let idx = clips.firstIndex(where: { $0.id == clipID }),
              let win = timeline.transitionWindow(afterClipAt: idx) else {
            return
        }
        let startSec = max(0, win.start - 1.0)
        playerController?.playFrom(seconds: startSec)
    }

    private func syncTransitionLiveStateToPlayer(refreshIfInTransition: Bool = false) {
        guard let player = playerController else { return }
        let clips = timeline.v1Clips
        var transitions: [UUID: TimelineTransition] = [:]
        var configs: [UUID: VideoTransitionClipRenderConfig] = [:]
        for (idx, clip) in clips.enumerated() {
            configs[clip.id] = VideoTransitionClipRenderConfig(
                grade: clip.grade,
                crop: clip.crop,
                lutURL: resolveLUTURL(for: clip.grade)
            )
            if idx + 1 < clips.count, let trans = clip.outgoingTransition {
                transitions[clip.id] = trans
            }
        }
        player.syncTransitionLiveState(
            transitions: transitions,
            clipConfigs: configs,
            bypassGrading: isBeforeAfterBypass
        )
        if refreshIfInTransition && !player.isPlaying,
           timeline.activeTransition(at: player.currentTimeSeconds) != nil {
            player.refreshPausedFrame()
        }
    }

    // MARK: - Video AI Denoise

    func analyzeActiveVideoNoise() {
        guard !isAnalyzingVideoNoise, let renderer else { return }
        isAnalyzingVideoNoise = true
        let targetClipID = activeTimelineClip?.id ?? activeVideo?.id
        Task { [weak self] in
            let analysis = await Task.detached(priority: .userInitiated) {
                renderer.analyzeCurrentFrameNoise()
            }.value
            guard let self else { return }
            let currentID = self.activeTimelineClip?.id ?? self.activeVideo?.id
            guard currentID == targetClipID else { return }
            self.isAnalyzingVideoNoise = false
            guard let analysis else {
                self.onStatusToast?("请先定位或播放有效视频帧")
                return
            }
            self.videoNoiseAnalysis = analysis
            self.updateActiveTimelineGrade { $0.denoise = analysis.recommended }
            self.onStatusToast?("AI 帧噪点评估：\(analysis.severityLabel)")
        }
    }

    // MARK: - Grading, LUT & Range

    func updateActiveTimelineGrade(_ mutate: (inout VideoGradeSettings) -> Void) {
        let targetIDs: Set<UUID>
        if developTab == .color && !selectedTimelineClipIDs.isEmpty {
            targetIDs = selectedTimelineClipIDs
        } else if let activeID = activeTimelineClip?.id {
            targetIDs = [activeID]
        } else {
            guard let active = activeVideo else { return }
            var updated = active.grade
            mutate(&updated)
            updateActiveGrade(updated)
            return
        }

        var clips = timeline.v1Clips
        var updatedPlayingClip: TimelineClip?
        var updatedInspectorClip: TimelineClip?

        for idx in clips.indices where targetIDs.contains(clips[idx].id) {
            mutate(&clips[idx].grade)
            if clips[idx].grade.inputSpace.isLog,
               let source = sourceVideo(for: clips[idx]),
               var meta = source.metadata {
                let confirmedHint: LogProfileHint = (clips[idx].grade.inputSpace == .appleLog)
                    ? .appleLogConfirmed
                    : .canonLog3Confirmed
                if meta.logProfileHint != confirmedHint {
                    meta.logProfileHint = confirmedHint
                    source.metadata = meta
                }
            }
            if clips[idx].id == playingTimelineClipID {
                updatedPlayingClip = clips[idx]
            }
            if clips[idx].id == activeTimelineClipID {
                updatedInspectorClip = clips[idx]
            }
        }

        timeline.v1Clips = clips
        if let activeID = activeTimelineClip?.id,
           let clip = clips.first(where: { $0.id == activeID }),
           let source = sourceVideo(for: clip) {
            source.grade = clip.grade
        }

        if let playing = updatedPlayingClip {
            if activeOutputColorSpace != playing.grade.outputSpace {
                activeOutputColorSpace = playing.grade.outputSpace
            }
            prewarmAndApplyGrade(playing.grade, forClipID: playing.id)
        } else if let inspector = updatedInspectorClip, playingTimelineClipID == nil {
            if activeOutputColorSpace != inspector.grade.outputSpace {
                activeOutputColorSpace = inspector.grade.outputSpace
            }
            prewarmAndApplyGrade(inspector.grade, forClipID: inspector.id)
        }
        syncTransitionLiveStateToPlayer(refreshIfInTransition: true)
    }

    func updateActiveGrade(_ newGrade: VideoGradeSettings) {
        updateActiveTimelineGrade { $0 = newGrade }
    }

    /// Resets Color Management (CST) settings only, preserving any loaded `.cube` LUT and Primary grade.
    func resetActiveColorManagement() {
        updateActiveTimelineGrade { grade in
            grade.inputSpace = VideoGradeSettings.default.inputSpace
            grade.outputSpace = VideoGradeSettings.default.outputSpace
            grade.toneMapping = VideoGradeSettings.default.toneMapping
        }
    }

    func resetActiveBasic() {
        updateActiveTimelineGrade { grade in
            grade.primary.resetBasic()
        }
    }

    func resetActiveWheels() {
        updateActiveTimelineGrade { grade in
            grade.primary.resetWheels()
        }
    }

    func togglePipelineStageBypass(_ stage: VideoPipelineBypassFlags) {
        updateActiveTimelineGrade { grade in
            if grade.pipelineBypass.contains(stage) {
                grade.pipelineBypass.remove(stage)
            } else {
                grade.pipelineBypass.insert(stage)
            }
        }
    }

    func resetActiveCurves(channel: VideoCurveChannel? = nil) {
        updateActiveTimelineGrade { grade in
            grade.curves.reset(channel: channel)
        }
    }

    func resetActiveHSL(band: VideoHSLColorBand? = nil) {
        updateActiveTimelineGrade { grade in
            grade.hsl.reset(band: band)
        }
    }

    func previewLookPreset(
        _ preset: VideoLookPreset,
        intensity: Double = 1.0,
        preserveBalance: Bool = true
    ) {
        guard let baseGrade = playingTimelineClip?.grade ?? activeTimelineClip?.grade ?? activeVideo?.grade else {
            return
        }
        previewingLookPresetID = preset.id
        let previewGrade = preset.apply(to: baseGrade, intensity: intensity, preserveBalance: preserveBalance)
        let lutURL = resolveLUTURL(for: previewGrade)
        renderer?.updateGrade(previewGrade, lutURL: lutURL)
    }

    func endLookPresetPreview(for presetID: UUID? = nil) {
        if let presetID, previewingLookPresetID != presetID {
            return
        }
        guard previewingLookPresetID != nil else { return }
        previewingLookPresetID = nil
        if let playing = playingTimelineClip {
            prewarmAndApplyGrade(playing.grade, forClipID: playing.id)
        } else if let active = activeTimelineClip {
            prewarmAndApplyGrade(active.grade, forClipID: active.id)
        } else if let video = activeVideo {
            prewarmAndApplyGrade(for: video)
        }
    }

    func applyLookPreset(
        _ preset: VideoLookPreset,
        intensity: Double = 1.0,
        preserveBalance: Bool = true
    ) {
        previewingLookPresetID = nil
        let pct = Int((min(max(intensity, 0.0), 1.0) * 100.0).rounded())
        let toastLabel = pct < 100 ? "Applied Preset: \(preset.name) (\(pct)%)" : "Applied Preset: \(preset.name)"

        let targetIDs: Set<UUID>
        if developTab == .color && !selectedTimelineClipIDs.isEmpty {
            targetIDs = selectedTimelineClipIDs
        } else if let activeID = activeTimelineClip?.id {
            targetIDs = [activeID]
        } else {
            guard let active = activeVideo else { return }
            active.grade = preset.apply(to: active.grade, intensity: intensity, preserveBalance: preserveBalance)
            prewarmAndApplyGrade(for: active)
            onCatalogDirty?()
            onStatusToast?(toastLabel)
            return
        }

        var clips = timeline.v1Clips
        let matchedIndices = clips.indices.filter { targetIDs.contains(clips[$0].id) }
        guard !matchedIndices.isEmpty else { return }

        pushTimelineUndoSnapshot()
        var updatedPlayingClip: TimelineClip?
        var updatedInspectorClip: TimelineClip?

        for idx in matchedIndices {
            clips[idx].grade = preset.apply(to: clips[idx].grade, intensity: intensity, preserveBalance: preserveBalance)
            if clips[idx].id == playingTimelineClipID {
                updatedPlayingClip = clips[idx]
            }
            if clips[idx].id == activeTimelineClipID {
                updatedInspectorClip = clips[idx]
            }
        }

        timeline.v1Clips = clips
        if let activeID = activeTimelineClipID,
           let clip = clips.first(where: { $0.id == activeID }),
           let source = sourceVideo(for: clip) {
            source.grade = clip.grade
        }

        if let playing = updatedPlayingClip {
            if activeOutputColorSpace != playing.grade.outputSpace {
                activeOutputColorSpace = playing.grade.outputSpace
            }
            prewarmAndApplyGrade(playing.grade, forClipID: playing.id)
        } else if let inspector = updatedInspectorClip, playingTimelineClipID == nil {
            if activeOutputColorSpace != inspector.grade.outputSpace {
                activeOutputColorSpace = inspector.grade.outputSpace
            }
            prewarmAndApplyGrade(inspector.grade, forClipID: inspector.id)
        }
        syncTransitionLiveStateToPlayer(refreshIfInTransition: true)
        onStatusToast?(toastLabel)
    }

    func analyzeActiveClipForSmartGrade() {
        let clip = activeTimelineClip ?? playingTimelineClip
        let source = clip.flatMap { sourceVideo(for: $0) } ?? activeVideo
        guard let source, !source.isMissing else {
            onStatusToast?("当前没有可分析的视频片段")
            return
        }

        let targetClipID = clip?.id ?? source.id
        let trimStart = clip?.trimStartSeconds ?? 0
        let trimEnd = clip?.trimEndSeconds ?? source.metadata?.durationSeconds ?? 5.0
        let baseGrade = clip?.grade ?? source.grade
        let presetsSnapshot = lookPresets
        let url = source.url

        smartGradeTask?.cancel()
        isAnalyzingSmartGrade = true

        smartGradeTask = Task { [weak self] in
            let analysis = await VideoSmartGradeAnalyzer.analyzeClip(
                clipID: targetClipID,
                url: url,
                trimStartSeconds: trimStart,
                trimEndSeconds: trimEnd,
                baseGrade: baseGrade,
                availablePresets: presetsSnapshot
            )
            guard let self, !Task.isCancelled else { return }
            self.smartGradeAnalysis = analysis
            self.isAnalyzingSmartGrade = false
        }
    }

    func reevaluateSmartGrade(sceneOverride: VideoSmartSceneTag?) {
        guard let current = smartGradeAnalysis, !current.frameMetrics.isEmpty else {
            return
        }
        smartGradeAnalysis = VideoSmartGradePredictor.predict(
            clipID: current.clipID,
            baseGrade: current.baseGrade,
            frameMetrics: current.frameMetrics,
            availablePresets: lookPresets,
            sceneOverride: sceneOverride
        )
    }

    func previewSmartGrade(_ grade: VideoGradeSettings, token: UUID) {
        previewingLookPresetID = token
        let lutURL = resolveLUTURL(for: grade)
        renderer?.updateGrade(grade, lutURL: lutURL)
    }

    func applySmartGrade(_ grade: VideoGradeSettings, label: String) {
        previewingLookPresetID = nil
        let targetIDs: Set<UUID>
        if developTab == .color && !selectedTimelineClipIDs.isEmpty {
            targetIDs = selectedTimelineClipIDs
        } else if let activeID = activeTimelineClip?.id {
            targetIDs = [activeID]
        } else {
            guard let active = activeVideo else { return }
            var updated = active.grade
            updated.primary = grade.primary
            updated.curves = grade.curves
            updated.hsl = grade.hsl
            active.grade = updated
            prewarmAndApplyGrade(for: active)
            onCatalogDirty?()
            onStatusToast?("已应用智能方案：\(label)")
            return
        }

        var clips = timeline.v1Clips
        let matchedIndices = clips.indices.filter { targetIDs.contains(clips[$0].id) }
        guard !matchedIndices.isEmpty else { return }

        pushTimelineUndoSnapshot()
        var updatedPlayingClip: TimelineClip?
        var updatedInspectorClip: TimelineClip?

        for idx in matchedIndices {
            var updated = clips[idx].grade
            updated.primary = grade.primary
            updated.curves = grade.curves
            updated.hsl = grade.hsl
            clips[idx].grade = updated
            if clips[idx].id == playingTimelineClipID {
                updatedPlayingClip = clips[idx]
            }
            if clips[idx].id == activeTimelineClipID {
                updatedInspectorClip = clips[idx]
            }
        }

        timeline.v1Clips = clips
        if let activeID = activeTimelineClipID,
           let clip = clips.first(where: { $0.id == activeID }),
           let source = sourceVideo(for: clip) {
            source.grade = clip.grade
        }

        if let playing = updatedPlayingClip {
            if activeOutputColorSpace != playing.grade.outputSpace {
                activeOutputColorSpace = playing.grade.outputSpace
            }
            prewarmAndApplyGrade(playing.grade, forClipID: playing.id)
        } else if let inspector = updatedInspectorClip, playingTimelineClipID == nil {
            if activeOutputColorSpace != inspector.grade.outputSpace {
                activeOutputColorSpace = inspector.grade.outputSpace
            }
            prewarmAndApplyGrade(inspector.grade, forClipID: inspector.id)
        }
        syncTransitionLiveStateToPlayer(refreshIfInTransition: true)
        onStatusToast?("已应用智能方案：\(label)")
    }

    // MARK: - Multi-Shot Video Color Matching

    func setActiveClipAsShotMatchReference() {
        let clip = activeTimelineClip ?? playingTimelineClip
        let source = clip.flatMap { sourceVideo(for: $0) } ?? activeVideo
        guard let source, !source.isMissing else {
            onStatusToast?("当前没有可设为参考的视频镜头")
            return
        }

        let clipID = clip?.id ?? source.id
        let clipName = source.filename
        let trimStart = clip?.trimStartSeconds ?? 0
        let trimEnd = clip?.trimEndSeconds ?? source.metadata?.durationSeconds ?? 5.0
        let grade = clip?.grade ?? source.grade
        let url = source.url

        shotMatchTask?.cancel()
        isRunningShotMatch = true
        lastShotMatchSummary = nil

        shotMatchTask = Task { [weak self] in
            let signature = await VideoShotMatcher.extractSignature(
                clipID: clipID,
                clipName: clipName,
                url: url,
                trimStartSeconds: trimStart,
                trimEndSeconds: trimEnd,
                grade: grade,
                includePrimaryGrade: true
            )
            guard let self, !Task.isCancelled else { return }
            self.isRunningShotMatch = false
            guard let signature else {
                self.onStatusToast?("无法提取参考镜头色彩特征")
                return
            }
            self.shotMatchReference = signature
            self.onStatusToast?("已设为参考镜头：\(clipName)")
        }
    }

    func clearShotMatchReference() {
        shotMatchTask?.cancel()
        shotMatchTask = nil
        shotMatchReference = nil
        lastShotMatchSummary = nil
        isRunningShotMatch = false
    }

    func matchSelectedClipsToShotMatchReference() {
        guard let reference = shotMatchReference else {
            onStatusToast?("请先选择一个参考镜头")
            return
        }

        let strength = shotMatchStrength
        let copyCreativeLook = shotMatchCopyCreativeLook

        let timelineTargets: [TimelineClip]
        if !selectedTimelineClipIDs.isEmpty {
            timelineTargets = timeline.v1Clips.filter { selectedTimelineClipIDs.contains($0.id) && $0.id != reference.clipID }
        } else if let activeClip = activeTimelineClip, activeClip.id != reference.clipID {
            timelineTargets = [activeClip]
        } else {
            timelineTargets = []
        }

        if timelineTargets.isEmpty {
            guard let active = activeVideo, active.id != reference.clipID, !active.isMissing else {
                onStatusToast?("请选择其他目标镜头进行匹配")
                return
            }
            let targetID = active.id
            let targetName = active.filename
            let url = active.url
            let duration = active.metadata?.durationSeconds ?? 5.0
            let baseGrade = active.grade

            shotMatchTask?.cancel()
            isRunningShotMatch = true
            shotMatchTask = Task { [weak self] in
                let sig = await VideoShotMatcher.extractSignature(
                    clipID: targetID,
                    clipName: targetName,
                    url: url,
                    trimStartSeconds: 0,
                    trimEndSeconds: duration,
                    grade: baseGrade,
                    includePrimaryGrade: false
                )
                guard let self, !Task.isCancelled else { return }
                self.isRunningShotMatch = false
                guard let sig, let video = self.videos.first(where: { $0.id == targetID }) else {
                    self.onStatusToast?("无法分析目标镜头")
                    return
                }
                let result = VideoShotMatcher.match(
                    targetSignature: sig,
                    toReference: reference,
                    targetBaseGrade: video.grade,
                    strength: strength,
                    copyCreativeLook: copyCreativeLook
                )
                video.grade = result.matchedGrade
                self.prewarmAndApplyGrade(for: video)
                self.onCatalogDirty?()
                self.lastShotMatchSummary = result.summary
                self.onStatusToast?("已匹配至参考镜头（\(result.summary)）")
            }
            return
        }

        struct TargetJob: Sendable {
            let clipID: UUID
            let clipName: String
            let url: URL
            let trimStart: Double
            let trimEnd: Double
            let baseGrade: VideoGradeSettings
        }

        let jobs: [TargetJob] = timelineTargets.compactMap { clip in
            guard let src = sourceVideo(for: clip), !src.isMissing else { return nil }
            return TargetJob(
                clipID: clip.id,
                clipName: src.filename,
                url: src.url,
                trimStart: clip.trimStartSeconds,
                trimEnd: clip.trimEndSeconds,
                baseGrade: clip.grade
            )
        }
        guard !jobs.isEmpty else {
            onStatusToast?("选中的目标镜头处于离线状态")
            return
        }

        shotMatchTask?.cancel()
        isRunningShotMatch = true
        shotMatchTask = Task { [weak self] in
            var resultsByClipID: [UUID: VideoShotMatchResult] = [:]
            var firstSummary: String?

            for job in jobs {
                if Task.isCancelled { return }
                guard let sig = await VideoShotMatcher.extractSignature(
                    clipID: job.clipID,
                    clipName: job.clipName,
                    url: job.url,
                    trimStartSeconds: job.trimStart,
                    trimEndSeconds: job.trimEnd,
                    grade: job.baseGrade,
                    includePrimaryGrade: false
                ) else {
                    continue
                }
                let matched = VideoShotMatcher.match(
                    targetSignature: sig,
                    toReference: reference,
                    targetBaseGrade: job.baseGrade,
                    strength: strength,
                    copyCreativeLook: copyCreativeLook
                )
                resultsByClipID[job.clipID] = matched
                if firstSummary == nil {
                    firstSummary = matched.summary
                }
            }

            guard let self, !Task.isCancelled else { return }
            self.isRunningShotMatch = false
            guard !resultsByClipID.isEmpty else {
                self.onStatusToast?("未能完成镜头匹配")
                return
            }

            var clips = self.timeline.v1Clips
            let matchedIndices = clips.indices.filter { resultsByClipID[clips[$0].id] != nil }
            guard !matchedIndices.isEmpty else { return }

            self.pushTimelineUndoSnapshot()
            var updatedPlayingClip: TimelineClip?
            var updatedInspectorClip: TimelineClip?

            for idx in matchedIndices {
                let id = clips[idx].id
                if let result = resultsByClipID[id] {
                    clips[idx].grade = result.matchedGrade
                    if id == self.playingTimelineClipID {
                        updatedPlayingClip = clips[idx]
                    }
                    if id == self.activeTimelineClipID {
                        updatedInspectorClip = clips[idx]
                    }
                }
            }

            self.timeline.v1Clips = clips
            if let activeID = self.activeTimelineClipID,
               let clip = clips.first(where: { $0.id == activeID }),
               let src = self.sourceVideo(for: clip) {
                src.grade = clip.grade
            }

            if let playing = updatedPlayingClip {
                if self.activeOutputColorSpace != playing.grade.outputSpace {
                    self.activeOutputColorSpace = playing.grade.outputSpace
                }
                self.prewarmAndApplyGrade(playing.grade, forClipID: playing.id)
            } else if let inspector = updatedInspectorClip, self.playingTimelineClipID == nil {
                if self.activeOutputColorSpace != inspector.grade.outputSpace {
                    self.activeOutputColorSpace = inspector.grade.outputSpace
                }
                self.prewarmAndApplyGrade(inspector.grade, forClipID: inspector.id)
            }
            self.syncTransitionLiveStateToPlayer(refreshIfInTransition: true)
            self.onCatalogDirty?()

            let summaryText = firstSummary ?? "已对齐色彩与曝光"
            self.lastShotMatchSummary = summaryText
            if matchedIndices.count == 1 {
                self.onStatusToast?("已匹配当前镜头（\(summaryText)）")
            } else {
                self.onStatusToast?("已批量匹配 \(matchedIndices.count) 个镜头至参考镜头")
            }
        }
    }

    func saveCurrentGradeAsPreset(name: String) {
        let grade = activeTimelineClip?.grade ?? activeVideo?.grade ?? .default
        let preset = VideoLookPreset.from(grade: grade, name: name)
        do {
            try VideoLookPresetStore.saveUserPreset(preset)
            lookPresets = VideoLookPresetStore.loadAllPresets()
            onStatusToast?("Saved Preset: \(preset.name)")
        } catch {
            onStatusToast?("Failed to Save Preset: \(error.localizedDescription)")
        }
    }

    func renameLookPreset(id: UUID, newName: String) {
        do {
            try VideoLookPresetStore.renameUserPreset(id: id, newName: newName)
            lookPresets = VideoLookPresetStore.loadAllPresets()
        } catch {
            onStatusToast?("Failed to Rename Preset: \(error.localizedDescription)")
        }
    }

    func deleteLookPreset(id: UUID) {
        do {
            try VideoLookPresetStore.deleteUserPreset(id: id)
            lookPresets = VideoLookPresetStore.loadAllPresets()
            onStatusToast?("Deleted Preset")
        } catch {
            onStatusToast?("Failed to Delete Preset: \(error.localizedDescription)")
        }
    }

    func resetActiveGrade() {
        lutPrewarmTask?.cancel()
        lutPrewarmTask = nil
        lutErrorMessage = nil
        updateActiveTimelineGrade { $0 = .default }
    }

    func applySuggestedCanonLog3Input() {
        let targetClip = activeTimelineClip
        let source = targetClip.flatMap { sourceVideo(for: $0) } ?? activeVideo
        let suggested: VideoInputColorSpace
        if source?.metadata?.logProfileHint == .appleLogConfirmed {
            suggested = .appleLog
        } else if source?.metadata?.colorPrimaries?.contains("2020") == true {
            suggested = .canonLog3Rec2020Gamut
        } else {
            suggested = .canonLog3CinemaGamut
        }
        updateActiveTimelineGrade { $0.inputSpace = suggested }
    }

    func chooseLUTViaPanel() {
        guard activeTimelineClip != nil || activeVideo != nil else { return }
        let panel = NSOpenPanel()
        panel.title = "Select .cube 3D LUT"
        panel.prompt = "Load LUT"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if let cubeType = UTType(filenameExtension: "cube") {
            panel.allowedContentTypes = [cubeType]
        }

        guard panel.runModal() == .OK, let selectedURL = panel.url?.standardizedFileURL else {
            return
        }

        let bookmark = CatalogStore.createBookmark(for: selectedURL)
        let ref = VideoLUTReference(originalPath: selectedURL.path, bookmarkData: bookmark)
        updateActiveTimelineGrade { $0.lut = ref }
    }

    func clearActiveLUT() {
        lutPrewarmTask?.cancel()
        lutPrewarmTask = nil
        lutErrorMessage = nil
        updateActiveTimelineGrade { $0.lut = nil }
    }

    func updateActiveRange(_ newRange: VideoClipRange) {
        guard let active = activeVideo else { return }
        active.range = newRange
        onCatalogDirty?()
    }

    // MARK: - Crop (Edit Mode)

    func setCropEditing(_ editing: Bool) {
        guard isEditingCrop != editing else { return }
        isEditingCrop = editing
        syncCropToRenderer()
    }

    func toggleCropEditing() {
        setCropEditing(!isEditingCrop)
    }

    func updateActiveTimelineCrop(_ newCrop: VideoCropSettings, commitUndo: Bool) {
        guard let targetID = activeTimelineClip?.id else { return }
        if pendingCropSnapshot == nil {
            pendingCropSnapshot = makeTimelineSnapshot()
        }
        var clips = timeline.v1Clips
        guard let idx = clips.firstIndex(where: { $0.id == targetID }) else { return }
        clips[idx].crop = newCrop
        timeline.v1Clips = clips
        syncCropToRenderer()
        syncTransitionLiveStateToPlayer(refreshIfInTransition: true)
        if commitUndo {
            if let snapshot = pendingCropSnapshot {
                pendingCropSnapshot = nil
                if snapshot.timeline != timeline {
                    pushTimelineUndoSnapshot(snapshot)
                }
            }
        }
    }

    func applyCropAspectPreset(_ preset: VideoCropAspectRatio) {
        guard let clip = activeTimelineClip else { return }
        let meta = sourceVideo(for: clip)?.metadata
        let sourceAspect: Double
        if let meta, meta.pixelWidth > 0, meta.pixelHeight > 0 {
            sourceAspect = Double(meta.pixelWidth) / Double(meta.pixelHeight)
        } else {
            sourceAspect = 16.0 / 9.0
        }
        let centered = VideoCropSettings.centered(for: preset, sourceAspect: sourceAspect)
        updateActiveTimelineCrop(centered, commitUndo: true)
    }

    func resetActiveTimelineCrop() {
        updateActiveTimelineCrop(.full, commitUndo: true)
    }

    // MARK: - Copy / Batch Paste Grade & Before/After

    var canCopySelectedGrade: Bool {
        activeTimelineClip != nil || !selectedTimelineClipIDs.isEmpty
    }

    var canPasteGrade: Bool {
        copiedGrade != nil && (!selectedTimelineClipIDs.isEmpty || activeTimelineClipID != nil)
    }

    func canCopyGradeForCurrentContext(inDevelop: Bool) -> Bool {
        if inDevelop && canCopySelectedGrade {
            return true
        }
        return activeVideo != nil || !targetVideosForBatchAction.isEmpty
    }

    func canPasteGradeForCurrentContext(inDevelop: Bool) -> Bool {
        guard copiedGrade != nil else { return false }
        if inDevelop && (!selectedTimelineClipIDs.isEmpty || activeTimelineClipID != nil) {
            return true
        }
        return !targetVideosForBatchAction.isEmpty
    }

    func copyGradeForCurrentContext(inDevelop: Bool) {
        if inDevelop && canCopySelectedGrade {
            copySelectedClipGrade()
            return
        }
        guard let source = activeVideo ?? targetVideosForBatchAction.first else { return }
        copyGrade(from: source)
    }

    func pasteGradeForCurrentContext(inDevelop: Bool) {
        if inDevelop && (!selectedTimelineClipIDs.isEmpty || activeTimelineClipID != nil) {
            pasteGradeToSelectedClips()
            return
        }
        pasteGrade(to: targetVideosForBatchAction)
    }

    func copyGrade(from video: VideoItem) {
        copiedGrade = CopiedGrade(
            grade: video.grade,
            sourceClipName: video.filename
        )
        onStatusToast?("已复制调色：\(video.filename)")
    }

    func pasteGrade(to targets: [VideoItem]) {
        guard let copied = copiedGrade, !targets.isEmpty else { return }
        let targetIDs = Set(targets.map(\.id))

        for item in targets {
            item.grade = copied.grade
            if copied.grade.inputSpace.isLog, var meta = item.metadata {
                let confirmedHint: LogProfileHint = (copied.grade.inputSpace == .appleLog)
                    ? .appleLogConfirmed
                    : .canonLog3Confirmed
                if meta.logProfileHint != confirmedHint {
                    meta.logProfileHint = confirmedHint
                    item.metadata = meta
                }
            }
        }

        // Also keep any timeline clips referencing these source videos in sync.
        var clips = timeline.v1Clips
        var modifiedTimeline = false
        for idx in clips.indices where targetIDs.contains(clips[idx].sourceVideoID) {
            clips[idx].grade = copied.grade
            modifiedTimeline = true
        }
        if modifiedTimeline {
            pushTimelineUndoSnapshot()
            timeline.v1Clips = clips
        }

        if let playing = playingTimelineClip, targetIDs.contains(playing.sourceVideoID) {
            if activeOutputColorSpace != copied.grade.outputSpace {
                activeOutputColorSpace = copied.grade.outputSpace
            }
            prewarmAndApplyGrade(copied.grade, forClipID: playing.id)
        } else if let active = activeVideo, targetIDs.contains(active.id) {
            prewarmAndApplyGrade(for: active)
        }

        onCatalogDirty?()
        let countLabel = targets.count == 1 ? targets[0].filename : "\(targets.count) 个视频片段"
        onStatusToast?("已粘贴调色到 \(countLabel)")
    }

    func copySelectedClipGrade(from clipID: UUID? = nil) {
        let target: TimelineClip? = {
            if let clipID {
                return timeline.v1Clips.first(where: { $0.id == clipID })
            }
            if let active = activeTimelineClip {
                return active
            }
            return timeline.v1Clips.first(where: { selectedTimelineClipIDs.contains($0.id) })
        }()
        guard let target else { return }
        copiedGrade = CopiedGrade(
            grade: target.grade,
            sourceClipName: sourceVideo(for: target)?.filename
        )
        onStatusToast?("Copied Grade")
    }

    func pasteGradeToSelectedClips(targetClipID: UUID? = nil) {
        guard let copied = copiedGrade else { return }
        let targetIDs: Set<UUID>
        if let targetClipID {
            targetIDs = selectedTimelineClipIDs.contains(targetClipID) ? selectedTimelineClipIDs : [targetClipID]
        } else if !selectedTimelineClipIDs.isEmpty {
            targetIDs = selectedTimelineClipIDs
        } else if let activeID = activeTimelineClipID {
            targetIDs = [activeID]
        } else {
            return
        }

        var clips = timeline.v1Clips
        let matchedIndices = clips.indices.filter { targetIDs.contains(clips[$0].id) }
        guard !matchedIndices.isEmpty else { return }

        pushTimelineUndoSnapshot()
        var updatedPlayingClip: TimelineClip?
        var updatedInspectorClip: TimelineClip?

        for idx in matchedIndices {
            clips[idx].grade = copied.grade
            if copied.grade.inputSpace.isLog,
               let source = sourceVideo(for: clips[idx]),
               var meta = source.metadata {
                let confirmedHint: LogProfileHint = (copied.grade.inputSpace == .appleLog)
                    ? .appleLogConfirmed
                    : .canonLog3Confirmed
                if meta.logProfileHint != confirmedHint {
                    meta.logProfileHint = confirmedHint
                    source.metadata = meta
                }
            }
            if clips[idx].id == playingTimelineClipID {
                updatedPlayingClip = clips[idx]
            }
            if clips[idx].id == activeTimelineClipID {
                updatedInspectorClip = clips[idx]
            }
        }

        timeline.v1Clips = clips
        if let activeID = activeTimelineClipID,
           let activeClip = clips.first(where: { $0.id == activeID }),
           let source = sourceVideo(for: activeClip) {
            source.grade = activeClip.grade
        }

        if let playing = updatedPlayingClip {
            if activeOutputColorSpace != playing.grade.outputSpace {
                activeOutputColorSpace = playing.grade.outputSpace
            }
            prewarmAndApplyGrade(playing.grade, forClipID: playing.id)
        } else if let inspector = updatedInspectorClip, playingTimelineClipID == nil {
            if activeOutputColorSpace != inspector.grade.outputSpace {
                activeOutputColorSpace = inspector.grade.outputSpace
            }
            prewarmAndApplyGrade(inspector.grade, forClipID: inspector.id)
        } else {
            renderer?.renderCurrentFrame()
        }
        syncTransitionLiveStateToPlayer(refreshIfInTransition: true)

        let count = matchedIndices.count
        onStatusToast?(count == 1 ? "Pasted Grade to 1 clip" : "Pasted Grade to \(count) clips")
    }

    func setBeforeAfterBypass(_ bypass: Bool) {
        guard isBeforeAfterBypass != bypass else { return }
        isBeforeAfterBypass = bypass
        renderer?.updateBypassGrading(bypass)
        syncTransitionLiveStateToPlayer(refreshIfInTransition: true)
    }

    func toggleBeforeAfter() {
        setBeforeAfterBypass(!isBeforeAfterBypass)
    }

    private func syncCropToRenderer() {
        let targetClip = isEditingCrop ? activeTimelineClip : playingTimelineClip
        let crop = targetClip?.crop ?? .full
        renderer?.updateCrop(crop, isEditingCrop: isEditingCrop)
    }

    func setWaveformMode(_ mode: WaveformDisplayMode) {
        waveformMode = mode
        renderer?.updateWaveformMode(mode, isVisible: isWaveformVisible)
    }

    func setWaveformVisible(_ visible: Bool) {
        isWaveformVisible = visible
        renderer?.updateWaveformMode(waveformMode, isVisible: visible)
    }

    private func handlePlayheadEnteredClip(_ clipID: UUID) {
        playingTimelineClipID = clipID
        guard let clip = timeline.v1Clips.first(where: { $0.id == clipID }) else { return }
        if developTab == .color && selectedTimelineClipIDs.count <= 1 {
            if activeTimelineClipID != clipID {
                activeTimelineClipID = clipID
            }
            if selectedTimelineClipIDs != [clipID] {
                selectedTimelineClipIDs = [clipID]
            }
            if let source = sourceVideo(for: clip), activeVideoID != source.id {
                activeVideoID = source.id
                selectedVideoIDs = [source.id]
            }
        }
        if activeOutputColorSpace != clip.grade.outputSpace {
            activeOutputColorSpace = clip.grade.outputSpace
        }
        syncCropToRenderer()
        prewarmAndApplyGrade(clip.grade, forClipID: clip.id)
    }

    private func resolveLUTURL(for grade: VideoGradeSettings) -> URL? {
        guard let ref = grade.lut else { return nil }
        if let cached = lutURLCache[ref] {
            return cached
        }
        let resolvedURL: URL
        if let bookmark = ref.bookmarkData,
           let resolved = CatalogStore.resolveBookmark(bookmark) {
            if resolved.isSecurityScoped,
               resolved.url.startAccessingSecurityScopedResource() {
                lutScopedURLs.append(resolved.url)
            }
            resolvedURL = resolved.url.standardizedFileURL
        } else {
            resolvedURL = URL(fileURLWithPath: ref.originalPath).standardizedFileURL
        }
        lutURLCache[ref] = resolvedURL
        return resolvedURL
    }

    private func prewarmAndApplyGrade(for item: VideoItem) {
        let lutURL = item.resolveLUTURL()
        renderer?.updateGrade(item.grade, lutURL: lutURL)
    }

    private func prewarmAndApplyGrade(_ grade: VideoGradeSettings, forClipID clipID: UUID) {
        let lutURL = resolveLUTURL(for: grade)
        renderer?.updateGrade(grade, lutURL: lutURL)

        guard let lutURL else {
            lutPrewarmTask?.cancel()
            lutPrewarmTask = nil
            lutErrorMessage = nil
            return
        }

        if let renderer, renderer.lutCache.cachedTexture(for: lutURL) != nil {
            lutErrorMessage = nil
            return
        }

        lutPrewarmTask?.cancel()
        let targetLUTRef = grade.lut
        let activeRenderer = renderer

        lutPrewarmTask = Task { [weak self] in
            let result: Result<Void, Error> = await Task.detached(priority: .userInitiated) {
                do {
                    if let activeRenderer {
                        _ = try activeRenderer.lutCache.texture(for: lutURL)
                    } else {
                        _ = try CubeLUTParser.parse(url: lutURL)
                    }
                    return .success(())
                } catch {
                    return .failure(error)
                }
            }.value

            guard let self,
                  !Task.isCancelled,
                  let currentClip = self.timeline.v1Clips.first(where: { $0.id == clipID }),
                  currentClip.grade.lut == targetLUTRef else {
                return
            }

            switch result {
            case .success:
                self.lutErrorMessage = nil
                self.renderer?.updateGrade(currentClip.grade, lutURL: lutURL)
            case .failure(let error):
                self.lutErrorMessage = error.localizedDescription
            }
        }
    }

    // MARK: - Transport, Export & Lifecycle

    var canExportTimeline: Bool {
        timeline.v1Clips.contains { clip in
            guard let source = sourceVideo(for: clip) else { return false }
            return !source.isMissing
        }
    }

    var defaultExportOutputColorSpace: VideoOutputColorSpace {
        timeline.v1Clips.first?.grade.outputSpace ?? activeOutputColorSpace
    }

    func makeExportSegments() -> [VideoExportSegment] {
        let isTrackMuted = timeline.isAudioTrackMuted
        return timeline.v1Clips.compactMap { clip in
            guard let source = sourceVideo(for: clip), !source.isMissing else { return nil }
            return VideoExportSegment(
                clipID: clip.id,
                url: source.url,
                trimStartSeconds: clip.trimStartSeconds,
                trimEndSeconds: clip.trimEndSeconds,
                timelineStartSeconds: clip.timelineStartSeconds,
                grade: clip.grade,
                crop: clip.crop,
                lutURL: resolveLUTURL(for: clip.grade),
                metadata: source.metadata,
                hasAudio: clip.hasAudio,
                isAudioMuted: isTrackMuted || clip.isAudioMuted,
                outgoingTransition: clip.outgoingTransition
            )
        }
    }

    func makeExportAudioTracks() -> [TimelineAudioTrackInput] {
        makeExtraAudioTrackInputs()
    }

    private func resolveAudioURL(for clip: AudioClip) -> URL {
        if let cached = audioURLCache[clip.sourcePath] {
            return cached
        }
        let resolvedURL: URL
        if let bookmark = clip.bookmarkData,
           let resolved = CatalogStore.resolveBookmark(bookmark) {
            if resolved.isSecurityScoped,
               resolved.url.startAccessingSecurityScopedResource() {
                audioScopedURLs.append(resolved.url)
            }
            resolvedURL = resolved.url.standardizedFileURL
        } else {
            resolvedURL = clip.sourceURL
        }
        audioURLCache[clip.sourcePath] = resolvedURL
        return resolvedURL
    }

    private func makeExtraAudioTrackInputs() -> [TimelineAudioTrackInput] {
        timeline.extraAudioTracks.map { track in
            let clips = track.audioClips.map { clip in
                TimelineAudioClipInput(
                    clipID: clip.id,
                    url: resolveAudioURL(for: clip),
                    startTimeSeconds: clip.startTime,
                    trimStartSeconds: clip.trimStart,
                    trimEndSeconds: clip.trimEnd,
                    volume: Float(clip.volume),
                    isMuted: clip.isMuted
                )
            }
            return TimelineAudioTrackInput(
                trackID: track.id,
                name: track.name,
                isMuted: track.isMuted,
                clips: clips
            )
        }
    }

    private func prewarmWaveforms(for audioClips: [AudioClip]) {
        for clip in audioClips {
            let key = clip.sourcePath
            guard audioWaveformPeaks[key] == nil, audioWaveformTasks[key] == nil else {
                continue
            }
            let url = resolveAudioURL(for: clip)
            audioWaveformTasks[key] = Task { [weak self] in
                let peaks = await TimelineAudioCompositionBuilder.extractWaveformPeaks(from: url, binCount: 64)
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.audioWaveformTasks[key] = nil
                    if !peaks.isEmpty {
                        self.audioWaveformPeaks[key] = peaks
                    }
                }
            }
        }
    }

    func handleTransport(_ command: TransportCommand) {
        playerController?.handle(command)
    }

    func pausePlayback() {
        playerController?.pause()
    }

    func activateForDevelop() {
        isDevelopActive = true
        ensureEngineInitialized()
        if activeVideoID == nil, let first = filteredVideos.first ?? videos.first {
            activeVideoID = first.id
            selectedVideoIDs = [first.id]
            activeOutputColorSpace = first.grade.outputSpace
        }
        if timeline.v1Clips.isEmpty, let seed = activeVideo ?? filteredVideos.first ?? videos.first {
            appendVideoToTimeline(seed)
            return
        }
        if activeTimelineClipID == nil, let firstClip = timeline.v1Clips.first {
            activeTimelineClipID = firstClip.id
            selectedTimelineClipIDs = [firstClip.id]
            playingTimelineClipID = firstClip.id
        }
        rebuildTimelineComposition(preservePlayhead: false, forceReload: loadedCompositionSegments.isEmpty)
        prewarmWaveforms(for: timeline.allExtraAudioClips)
    }

    func deactivateFromDevelop() {
        isDevelopActive = false
        if isEditingCrop {
            isEditingCrop = false
            syncCropToRenderer()
        }
        if isBeforeAfterBypass {
            setBeforeAfterBypass(false)
        }
        lutPrewarmTask?.cancel()
        lutPrewarmTask = nil
        playerController?.pause()
    }

    func releasePlaybackResources() {
        isDevelopActive = false
        lutPrewarmTask?.cancel()
        lutPrewarmTask = nil
        playerController?.unload()
        loadedCompositionSegments = []
        loadedExtraAudioTracks = []
        playingTimelineClipID = nil
        Task { [hoverScrubService] in
            await hoverScrubService.clearAll()
        }
    }

    private func rebuildTimelineComposition(preservePlayhead: Bool, forceReload: Bool = false) {
        guard isDevelopActive else { return }
        let isTrackMuted = timeline.isAudioTrackMuted
        let segments: [CompositionSegment] = timeline.v1Clips.compactMap { clip in
            guard let source = sourceVideo(for: clip), !source.isMissing else { return nil }
            return CompositionSegment(
                clipID: clip.id,
                url: source.url,
                trimStartSeconds: clip.trimStartSeconds,
                trimEndSeconds: clip.trimEndSeconds,
                timelineStartSeconds: clip.timelineStartSeconds,
                metadata: source.metadata,
                hasAudio: clip.hasAudio,
                isAudioMuted: isTrackMuted || clip.isAudioMuted,
                outgoingTransition: clip.outgoingTransition
            )
        }
        let extraAudio = makeExtraAudioTrackInputs()

        guard !segments.isEmpty else {
            if !loadedCompositionSegments.isEmpty {
                playerController?.unload()
                loadedCompositionSegments = []
                loadedExtraAudioTracks = []
            }
            playingTimelineClipID = nil
            lutPrewarmTask?.cancel()
            lutPrewarmTask = nil
            lutErrorMessage = nil
            return
        }

        syncTransitionLiveStateToPlayer()
        if forceReload || loadedCompositionSegments != segments || loadedExtraAudioTracks != extraAudio {
            loadedCompositionSegments = segments
            loadedExtraAudioTracks = extraAudio
            let preserveSeconds = preservePlayhead ? playerController?.currentTimeSeconds : nil
            playerController?.loadComposition(
                segments: segments,
                extraAudioTracks: extraAudio,
                preserveTimeSeconds: preserveSeconds
            )
            renderer?.updateWaveformMode(waveformMode, isVisible: isWaveformVisible)
        }

        if let playing = playingTimelineClip {
            activeOutputColorSpace = playing.grade.outputSpace
            syncCropToRenderer()
            prewarmAndApplyGrade(playing.grade, forClipID: playing.id)
        }
    }

    // MARK: - Import, Relink, Relocate & Delete

    func requestImport() {
        onRequestImport?()
    }

    func requestBatchRelink() {
        onRequestBatchRelink?()
    }

    func missingVideoDescriptors() -> [MissingMediaDescriptor] {
        videos.filter(\.isMissing).map { item in
            MissingMediaDescriptor(
                id: item.id,
                originalPath: item.url.standardizedFileURL.path,
                filename: item.filename,
                bookmarkData: item.bookmarkData,
                fileSizeBytes: item.fileSizeBytes ?? item.metadata?.fileSizeBytes
            )
        }
    }

    func onlineVideoDescriptors() -> [MissingMediaDescriptor] {
        videos.filter { !$0.isMissing }.map { item in
            MissingMediaDescriptor(
                id: item.id,
                originalPath: item.url.standardizedFileURL.path,
                filename: item.filename,
                bookmarkData: item.bookmarkData,
                fileSizeBytes: item.fileSizeBytes ?? item.metadata?.fileSizeBytes
            )
        }
    }

    @discardableResult
    func applyRecoveredVideos(_ records: [RecoveredMediaRecord], workspaceDir: URL?) -> Int {
        guard !records.isEmpty else { return 0 }
        var recoveredItems: [VideoItem] = []

        for record in records {
            guard let item = videos.first(where: { $0.id == record.id }) else {
                record.securityScopedURL?.stopAccessingSecurityScopedResource()
                continue
            }
            item.updateOriginalLocation(
                url: record.url,
                bookmarkData: record.bookmarkData,
                securityScopedURL: record.securityScopedURL,
                fileSizeBytes: record.fileSizeBytes
            )
            recoveredItems.append(item)
        }

        guard !recoveredItems.isEmpty else { return 0 }
        objectWillChange.send()
        onCatalogDirty?()
        loadVideosInBackground(prioritizedVideos(from: recoveredItems), workspaceDir: workspaceDir)

        let recoveredIDs = Set(recoveredItems.map(\.id))
        let affectsTimeline = timeline.v1Clips.contains { recoveredIDs.contains($0.sourceVideoID) }
        if isDevelopActive && (affectsTimeline || activeVideoID.map { recoveredIDs.contains($0) } == true) {
            rebuildTimelineComposition(preservePlayhead: true, forceReload: true)
        }

        return recoveredItems.count
    }

    @discardableResult
    func applyOfflineVideoIDs(_ offlineIDs: Set<UUID>) -> Int {
        guard !offlineIDs.isEmpty else { return 0 }
        let offlineVideos = videos.filter { !$0.isMissing && offlineIDs.contains($0.id) }
        guard !offlineVideos.isEmpty else { return 0 }

        unloadPlaybackIfRemovingLoadedClip(offlineVideos)
        for item in offlineVideos {
            item.markMissing()
        }
        objectWillChange.send()
        return offlineVideos.count
    }

    @discardableResult
    func applyRelinkMatches(_ matches: [RelinkMatch], workspaceDir: URL?) -> Int {
        guard !matches.isEmpty else { return 0 }
        var relinkedItems: [VideoItem] = []

        for match in matches {
            guard let item = videos.first(where: { $0.id == match.id }) else {
                match.securityScopedURL?.stopAccessingSecurityScopedResource()
                continue
            }
            item.updateOriginalLocation(
                url: match.matchedURL,
                bookmarkData: match.bookmarkData,
                securityScopedURL: match.securityScopedURL,
                fileSizeBytes: match.fileSizeBytes
            )
            relinkedItems.append(item)
        }

        guard !relinkedItems.isEmpty else { return 0 }
        objectWillChange.send()
        onCatalogDirty?()
        loadVideosInBackground(prioritizedVideos(from: relinkedItems), workspaceDir: workspaceDir)

        let relinkedIDs = Set(relinkedItems.map(\.id))
        let affectsTimeline = timeline.v1Clips.contains { relinkedIDs.contains($0.sourceVideoID) }
        if isDevelopActive && (affectsTimeline || activeVideoID.map { relinkedIDs.contains($0) } == true) {
            rebuildTimelineComposition(preservePlayhead: true, forceReload: true)
        }

        return relinkedItems.count
    }

    func relinkMissingVideos(
        in searchRootURL: URL,
        prioritizedTargetID: UUID? = nil,
        prelinkedCount: Int = 0,
        prelinkedTotal: Int? = nil
    ) {
        relinkTask?.cancel()
        var descriptors = missingVideoDescriptors()
        if let prioritizedTargetID,
           let idx = descriptors.firstIndex(where: { $0.id == prioritizedTargetID }),
           idx > 0 {
            let preferred = descriptors.remove(at: idx)
            descriptors.insert(preferred, at: 0)
        }

        let totalCount = prelinkedTotal ?? (prelinkedCount + descriptors.count)
        guard !descriptors.isEmpty else {
            if prelinkedCount > 0 {
                onStatusToast?("已重新匹配 \(prelinkedCount)/\(totalCount) 个文件")
            }
            return
        }

        let onlinePaths = Set(videos.filter { !$0.isMissing }.map { $0.url.standardizedFileURL.path })
        let workspaceDir = workspaceDirectoryProvider?()
        isRelinkingMissingMedia = true

        relinkTask = Task { [weak self] in
            defer {
                self?.isRelinkingMissingMedia = false
            }
            let result = await Task.detached(priority: .userInitiated) {
                MediaRelinkEngine.relinkMissingItems(
                    descriptors,
                    in: searchRootURL,
                    allowedExtensions: VideoSupportedFormats.videoExtensions,
                    excludedExistingPaths: onlinePaths
                )
            }.value

            guard let self, !Task.isCancelled else {
                result.releaseSecurityScopedResources()
                return
            }

            let matchedCount = self.applyRelinkMatches(result.matches, workspaceDir: workspaceDir)
            let combinedCount = prelinkedCount + matchedCount
            if combinedCount > 0 {
                self.onStatusToast?("已重新匹配 \(combinedCount)/\(totalCount) 个文件")
            } else {
                self.onStatusToast?("未在所选目录中找到匹配的丢失文件 (0/\(totalCount))")
            }
        }
    }

    func relocateMissingVideo(_ item: VideoItem) {
        let panel = NSOpenPanel()
        panel.title = "Relink Media \"\(item.filename)\""
        panel.prompt = "Relink"
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false

        guard panel.runModal() == .OK, let selectedURL = panel.url else { return }
        let standardized = selectedURL.standardizedFileURL
        let itemID = item.id
        let workspaceDir = workspaceDirectoryProvider?()
        let totalMissingBefore = max(1, missingVideoCount)

        relinkTask?.cancel()
        isRelinkingMissingMedia = true

        relinkTask = Task { [weak self] in
            let inspection: (isDirectory: Bool, isSupportedVideo: Bool, bookmark: Data?, scopedURL: URL?, sizeBytes: Int64?) =
                await Task.detached(priority: .userInitiated) {
                    let isDir = (try? standardized.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                    if isDir {
                        return (true, true, nil, nil, nil)
                    }
                    guard VideoSupportedFormats.isSupportedVideo(standardized) else {
                        return (false, false, nil, nil, nil)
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
                    return (false, true, bookmark, scopedURL, sizeBytes)
                }.value

            guard let self, !Task.isCancelled else {
                inspection.scopedURL?.stopAccessingSecurityScopedResource()
                self?.isRelinkingMissingMedia = false
                return
            }

            if inspection.isDirectory {
                self.isRelinkingMissingMedia = false
                self.relinkMissingVideos(in: standardized, prioritizedTargetID: itemID)
                return
            }

            guard inspection.isSupportedVideo else {
                inspection.scopedURL?.stopAccessingSecurityScopedResource()
                self.isRelinkingMissingMedia = false
                self.onStatusToast?("Unsupported video format: \(standardized.pathExtension)")
                return
            }

            guard let targetItem = self.videos.first(where: { $0.id == itemID }) else {
                inspection.scopedURL?.stopAccessingSecurityScopedResource()
                self.isRelinkingMissingMedia = false
                return
            }

            targetItem.updateOriginalLocation(
                url: standardized,
                bookmarkData: inspection.bookmark ?? targetItem.bookmarkData,
                securityScopedURL: inspection.scopedURL,
                fileSizeBytes: inspection.sizeBytes
            )
            self.objectWillChange.send()
            self.onCatalogDirty?()
            self.loadVideosInBackground([targetItem], workspaceDir: workspaceDir)
            if self.isDevelopActive {
                self.rebuildTimelineComposition(preservePlayhead: true, forceReload: true)
            }

            if self.missingVideoCount > 0 {
                let parentFolder = standardized.deletingLastPathComponent()
                self.isRelinkingMissingMedia = false
                self.relinkMissingVideos(
                    in: parentFolder,
                    prelinkedCount: 1,
                    prelinkedTotal: totalMissingBefore
                )
            } else {
                self.isRelinkingMissingMedia = false
                self.onStatusToast?("已重新匹配 1/\(totalMissingBefore) 个文件")
            }
        }
    }

    func requestDeleteSelectedVideos() {
        let targets = targetVideosForBatchAction
        guard !targets.isEmpty else { return }
        requestDeleteVideos(targets)
    }

    func requestDeleteRejectedVideos() {
        let targets = rejectedVideos
        guard !targets.isEmpty else {
            onStatusToast?("No rejected clips")
            return
        }
        let title = targets.count == 1
            ? "Delete 1 Rejected Clip?"
            : "Delete \(targets.count) Rejected Clips?"
        onRequestDeleteConfirmation?(targets, title)
    }

    func requestDeleteVideos(_ targets: [VideoItem]) {
        guard !targets.isEmpty else { return }
        let title = targets.count == 1
            ? "Delete \"\(targets[0].filename)\"?"
            : "Delete \(targets.count) Clips?"
        onRequestDeleteConfirmation?(targets, title)
    }

    func removeVideosFromLibrary(_ targets: [VideoItem]) {
        guard !targets.isEmpty else { return }
        let workspaceDir = workspaceDirectoryProvider?()
        unloadPlaybackIfRemovingLoadedClip(targets)

        for target in targets {
            if let workspaceDir {
                CatalogStore.deleteThumbnail(for: target.id, in: workspaceDir)
            }
        }
        finalizeRemoval(of: targets)
        onStatusToast?("Removed \(targets.count) clip\(targets.count == 1 ? "" : "s") from library")
    }

    func moveVideosToTrash(_ targets: [VideoItem]) {
        guard !targets.isEmpty else { return }
        let fm = FileManager.default
        let workspaceDir = workspaceDirectoryProvider?()

        // Unload AVPlayer BEFORE trashing or releasing security-scoped resources on active clip.
        unloadPlaybackIfRemovingLoadedClip(targets)

        var trashed: [VideoItem] = []
        var firstError: String?

        for target in targets {
            do {
                if fm.fileExists(atPath: target.url.path) {
                    try fm.trashItem(at: target.url, resultingItemURL: nil)
                }
                trashed.append(target)
                if let workspaceDir {
                    CatalogStore.deleteThumbnail(for: target.id, in: workspaceDir)
                }
            } catch {
                if firstError == nil {
                    firstError = "\(target.filename): \(error.localizedDescription)"
                }
            }
        }

        if !trashed.isEmpty {
            finalizeRemoval(of: trashed)
        }

        if let firstError {
            if trashed.isEmpty {
                onStatusToast?("Could not move to Trash: \(firstError)")
            } else {
                onStatusToast?("Moved \(trashed.count) to Trash; failed: \(firstError)")
            }
        } else {
            onStatusToast?("Moved \(trashed.count) clip\(trashed.count == 1 ? "" : "s") to Trash")
        }
    }

    private func unloadPlaybackIfRemovingLoadedClip(_ targets: [VideoItem]) {
        let targetIDs = Set(targets.map(\.id))
        let affectsTimeline = timeline.v1Clips.contains { targetIDs.contains($0.sourceVideoID) }
        if affectsTimeline || loadedCompositionSegments.contains(where: { segment in
            timeline.v1Clips.contains(where: { $0.id == segment.clipID && targetIDs.contains($0.sourceVideoID) })
        }) {
            playerController?.unload()
            loadedCompositionSegments = []
            playingTimelineClipID = nil
        }
        if let activeVideoID, targetIDs.contains(activeVideoID) {
            lutPrewarmTask?.cancel()
            lutPrewarmTask = nil
            lutErrorMessage = nil
        }
        Task { [hoverScrubService] in
            for id in targetIDs {
                await hoverScrubService.invalidate(videoID: id)
            }
        }
    }

    private func finalizeRemoval(of targets: [VideoItem]) {
        let targetIDs = Set(targets.map(\.id))
        let activeWasRemoved = activeVideoID.map { targetIDs.contains($0) } ?? false
        let nextActiveID = MediaFilterEngine.nextActiveAfterRemoving(
            targetIDs: targetIDs,
            filtered: displayedVideos,
            all: sortedVideos,
            activeID: activeVideoID,
            preferFallbackInAll: isDevelopActive
        )

        videos.removeAll { targetIDs.contains($0.id) }
        selectedVideoIDs.subtract(targetIDs)

        let removedTimelineIDs = Set(timeline.v1Clips.filter { targetIDs.contains($0.sourceVideoID) }.map(\.id))
        if !removedTimelineIDs.isEmpty {
            removeTimelineClips(removedTimelineIDs, recordUndo: false)
        }

        if activeWasRemoved {
            activeVideoID = nextActiveID
            if let nextActiveID, selectedVideoIDs.isEmpty {
                selectedVideoIDs = [nextActiveID]
            }
            activeOutputColorSpace = activeTimelineClip?.grade.outputSpace ?? activeVideo?.grade.outputSpace ?? .rec709
            if isDevelopActive {
                rebuildTimelineComposition(preservePlayhead: false)
            }
        } else if activeVideoID == nil, let first = displayedVideos.first ?? sortedVideos.first {
            activeVideoID = first.id
            if selectedVideoIDs.isEmpty {
                selectedVideoIDs = [first.id]
            }
            activeOutputColorSpace = activeTimelineClip?.grade.outputSpace ?? first.grade.outputSpace
        }

        onCatalogDirty?()
    }
}
