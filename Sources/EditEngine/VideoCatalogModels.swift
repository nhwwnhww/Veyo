import Foundation

public enum ChromaSubsampling: String, Codable, CaseIterable, Sendable {
    case yuv420 = "4:2:0"
    case yuv422 = "4:2:2"
    case yuv444 = "4:4:4"
}

/// Log-profile detection result. Canon does not tag C-Log3 in the HEVC VUI, so detection is a
/// heuristic (`probable`) until the user confirms it by choosing an input space.
public enum LogProfileHint: String, Codable, CaseIterable, Sendable {
    case none
    case canonLog3Probable
    case canonLog3Confirmed
    case appleLogConfirmed

    public var badgeText: String? {
        switch self {
        case .none: nil
        case .canonLog3Probable: "C-Log3?"
        case .canonLog3Confirmed: "C-Log3"
        case .appleLogConfirmed: "Apple Log"
        }
    }
}

/// Codable mirror of `CMTime` (value / timescale) so EditEngine stays CoreMedia-free.
public struct VideoTimecode: Codable, Equatable, Hashable, Sendable {
    public var value: Int64
    public var timescale: Int32

    public init(value: Int64, timescale: Int32) {
        self.value = value
        self.timescale = timescale
    }

    public var seconds: Double {
        timescale > 0 ? Double(value) / Double(timescale) : 0
    }
}

/// Clip In/Out marks. `nil` means clip start / clip end respectively.
public struct VideoClipRange: Codable, Equatable, Sendable {
    public var inPoint: VideoTimecode?
    public var outPoint: VideoTimecode?

    public static let full = VideoClipRange()

    public init(inPoint: VideoTimecode? = nil, outPoint: VideoTimecode? = nil) {
        self.inPoint = inPoint
        self.outPoint = outPoint
    }
}

public struct VideoAssetMetadata: Codable, Equatable, Sendable {
    public var durationSeconds: Double
    public var nominalFrameRate: Double
    public var minFrameDuration: VideoTimecode?
    public var pixelWidth: Int
    public var pixelHeight: Int
    /// Four-character media subtype, e.g. `hvc1`, `avc1`, `apch`.
    public var codecFourCC: String
    /// Human-readable codec, e.g. `HEVC`, `H.264`, `ProRes 422 HQ`.
    public var codecDisplayName: String
    public var bitDepth: Int?
    public var chromaSubsampling: ChromaSubsampling?
    public var isFullRange: Bool?
    /// Raw `kCMFormatDescriptionExtension_*` strings (e.g. `ITU_R_709_2`), `nil` when untagged.
    public var colorPrimaries: String?
    public var transferFunction: String?
    public var ycbcrMatrix: String?
    public var cameraMake: String?
    public var cameraModel: String?
    public var captureDate: Date?
    public var hasAudio: Bool
    public var fileSizeBytes: Int64?
    public var logProfileHint: LogProfileHint

    public init(
        durationSeconds: Double,
        nominalFrameRate: Double,
        minFrameDuration: VideoTimecode? = nil,
        pixelWidth: Int,
        pixelHeight: Int,
        codecFourCC: String,
        codecDisplayName: String,
        bitDepth: Int? = nil,
        chromaSubsampling: ChromaSubsampling? = nil,
        isFullRange: Bool? = nil,
        colorPrimaries: String? = nil,
        transferFunction: String? = nil,
        ycbcrMatrix: String? = nil,
        cameraMake: String? = nil,
        cameraModel: String? = nil,
        captureDate: Date? = nil,
        hasAudio: Bool = false,
        fileSizeBytes: Int64? = nil,
        logProfileHint: LogProfileHint = .none
    ) {
        self.durationSeconds = durationSeconds
        self.nominalFrameRate = nominalFrameRate
        self.minFrameDuration = minFrameDuration
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.codecFourCC = codecFourCC
        self.codecDisplayName = codecDisplayName
        self.bitDepth = bitDepth
        self.chromaSubsampling = chromaSubsampling
        self.isFullRange = isFullRange
        self.colorPrimaries = colorPrimaries
        self.transferFunction = transferFunction
        self.ycbcrMatrix = ycbcrMatrix
        self.cameraMake = cameraMake
        self.cameraModel = cameraModel
        self.captureDate = captureDate
        self.hasAudio = hasAudio
        self.fileSizeBytes = fileSizeBytes
        self.logProfileHint = logProfileHint
    }
}

/// Path-only catalog entry for a video clip. Original media is never copied or modified.
public struct CatalogVideoRecord: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var originalPath: String
    public var bookmarkData: Data?
    public var filename: String
    public var importedAt: Date
    public var metadata: VideoAssetMetadata?
    public var rating: Int
    public var flag: PickFlag
    public var grade: VideoGradeSettings
    public var range: VideoClipRange
    public var editedAt: Date?
    public var ratingUpdatedAt: Date?
    public var gradeUpdatedAt: Date?

    public init(
        id: UUID = UUID(),
        originalPath: String,
        bookmarkData: Data? = nil,
        filename: String,
        importedAt: Date = Date(),
        metadata: VideoAssetMetadata? = nil,
        rating: Int = 0,
        flag: PickFlag = .none,
        grade: VideoGradeSettings = .default,
        range: VideoClipRange = .full,
        editedAt: Date? = nil,
        ratingUpdatedAt: Date? = nil,
        gradeUpdatedAt: Date? = nil
    ) {
        self.id = id
        self.originalPath = originalPath
        self.bookmarkData = bookmarkData
        self.filename = filename
        self.importedAt = importedAt
        self.metadata = metadata
        self.rating = rating
        self.flag = flag
        self.grade = grade
        self.range = range
        self.editedAt = editedAt
        self.ratingUpdatedAt = ratingUpdatedAt
        self.gradeUpdatedAt = gradeUpdatedAt
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(UUID.self, forKey: .id)
        self.originalPath = try container.decode(String.self, forKey: .originalPath)
        self.bookmarkData = try container.decodeIfPresent(Data.self, forKey: .bookmarkData)
        self.filename = try container.decode(String.self, forKey: .filename)
        self.importedAt = try container.decode(Date.self, forKey: .importedAt)
        self.metadata = try container.decodeIfPresent(VideoAssetMetadata.self, forKey: .metadata)
        self.rating = try container.decodeIfPresent(Int.self, forKey: .rating) ?? 0
        self.flag = try container.decodeIfPresent(PickFlag.self, forKey: .flag) ?? .none
        self.grade = try container.decodeIfPresent(VideoGradeSettings.self, forKey: .grade) ?? .default
        self.range = try container.decodeIfPresent(VideoClipRange.self, forKey: .range) ?? .full
        self.editedAt = try container.decodeIfPresent(Date.self, forKey: .editedAt)
        self.ratingUpdatedAt = try container.decodeIfPresent(Date.self, forKey: .ratingUpdatedAt)
        self.gradeUpdatedAt = try container.decodeIfPresent(Date.self, forKey: .gradeUpdatedAt)
    }
}

/// Secondary sub-module tabs inside Video Mode `Develop`.
public enum VideoDevelopTab: String, Codable, CaseIterable, Identifiable, Sendable {
    case edit
    case color
    case export

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .edit: "Edit"
        case .color: "Color"
        case .export: "Export"
        }
    }
}

public enum TimelineTrackKind: String, Codable, Sendable {
    case video
    case audio
    case text
}

public enum TimelineTransitionEasing: String, Codable, CaseIterable, Identifiable, Sendable {
    case easeInOut
    case linear
    case easeIn
    case easeOut

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .easeInOut: "缓入缓出"
        case .linear: "线性"
        case .easeIn: "缓入"
        case .easeOut: "缓出"
        }
    }

    public func evaluate(_ t: Double) -> Double {
        let x = min(max(t.isFinite ? t : 0, 0), 1)
        switch self {
        case .linear:
            return x
        case .easeIn:
            return x * x * x
        case .easeOut:
            return 1.0 - pow(1.0 - x, 3.0)
        case .easeInOut:
            return x < 0.5
                ? 4.0 * x * x * x
                : 1.0 - pow(-2.0 * x + 2.0, 3.0) / 2.0
        }
    }
}

public enum TimelineTransitionSource: String, Codable, Equatable, Sendable {
    case builtIn
    case cloud
}

public struct TimelineTransition: Codable, Equatable, Sendable {
    public static let minDurationSeconds: Double = 0.10
    public static let maxDurationSeconds: Double = 2.00
    public static let defaultDurationSeconds: Double = 0.50

    public var effectID: String
    public var name: String
    public var durationSeconds: Double
    public var easing: TimelineTransitionEasing
    public var parameters: [String: Double]
    public var source: TimelineTransitionSource
    public var cloudVersion: String?

    public init(
        effectID: String,
        name: String,
        durationSeconds: Double = TimelineTransition.defaultDurationSeconds,
        easing: TimelineTransitionEasing = .easeInOut,
        parameters: [String: Double] = [:],
        source: TimelineTransitionSource = .builtIn,
        cloudVersion: String? = nil
    ) {
        self.effectID = effectID
        self.name = name
        let safeDuration = durationSeconds.isFinite ? durationSeconds : Self.defaultDurationSeconds
        self.durationSeconds = min(max(Self.minDurationSeconds, safeDuration), Self.maxDurationSeconds)
        self.easing = easing
        self.parameters = parameters
        self.source = source
        self.cloudVersion = cloudVersion
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.effectID = try container.decode(String.self, forKey: .effectID)
        self.name = try container.decodeIfPresent(String.self, forKey: .name) ?? self.effectID
        let rawDuration = try container.decodeIfPresent(Double.self, forKey: .durationSeconds) ?? Self.defaultDurationSeconds
        let safeDuration = rawDuration.isFinite ? rawDuration : Self.defaultDurationSeconds
        self.durationSeconds = min(max(Self.minDurationSeconds, safeDuration), Self.maxDurationSeconds)
        self.easing = try container.decodeIfPresent(TimelineTransitionEasing.self, forKey: .easing) ?? .easeInOut
        self.parameters = try container.decodeIfPresent([String: Double].self, forKey: .parameters) ?? [:]
        self.source = try container.decodeIfPresent(TimelineTransitionSource.self, forKey: .source) ?? .builtIn
        self.cloudVersion = try container.decodeIfPresent(String.self, forKey: .cloudVersion)
    }
}

/// A placed segment on the PR-style timeline referencing a cataloged `CatalogVideoRecord`,
/// with its own source trim bounds and independent `VideoGradeSettings`.
public struct TimelineClip: Codable, Identifiable, Equatable, Sendable {
    public static let minimumDurationSeconds: Double = 0.05

    public var id: UUID
    public var sourceVideoID: UUID
    public var timelineStartSeconds: Double
    public var trimStartSeconds: Double
    public var trimEndSeconds: Double
    public var grade: VideoGradeSettings
    public var crop: VideoCropSettings
    public var hasAudio: Bool
    public var isAudioMuted: Bool
    public var outgoingTransition: TimelineTransition?

    public var durationSeconds: Double {
        max(Self.minimumDurationSeconds, trimEndSeconds - trimStartSeconds)
    }

    public var timelineEndSeconds: Double {
        timelineStartSeconds + durationSeconds
    }

    public init(
        id: UUID = UUID(),
        sourceVideoID: UUID,
        timelineStartSeconds: Double = 0,
        trimStartSeconds: Double = 0,
        trimEndSeconds: Double,
        grade: VideoGradeSettings = .default,
        crop: VideoCropSettings = .full,
        hasAudio: Bool = true,
        isAudioMuted: Bool = false,
        outgoingTransition: TimelineTransition? = nil
    ) {
        let safeStart = (trimStartSeconds.isFinite && trimStartSeconds >= 0) ? trimStartSeconds : 0
        let safeEnd = trimEndSeconds.isFinite
            ? max(safeStart + Self.minimumDurationSeconds, trimEndSeconds)
            : (safeStart + Self.minimumDurationSeconds)
        self.id = id
        self.sourceVideoID = sourceVideoID
        self.timelineStartSeconds = (timelineStartSeconds.isFinite && timelineStartSeconds >= 0) ? timelineStartSeconds : 0
        self.trimStartSeconds = safeStart
        self.trimEndSeconds = safeEnd
        self.grade = grade
        self.crop = crop
        self.hasAudio = hasAudio
        self.isAudioMuted = isAudioMuted
        self.outgoingTransition = outgoingTransition
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        self.sourceVideoID = try container.decode(UUID.self, forKey: .sourceVideoID)
        let tlStart = try container.decodeIfPresent(Double.self, forKey: .timelineStartSeconds) ?? 0
        let trStart = try container.decodeIfPresent(Double.self, forKey: .trimStartSeconds) ?? 0
        let trEnd = try container.decodeIfPresent(Double.self, forKey: .trimEndSeconds) ?? (trStart + 5.0)
        self.timelineStartSeconds = (tlStart.isFinite && tlStart >= 0) ? tlStart : 0
        self.trimStartSeconds = (trStart.isFinite && trStart >= 0) ? trStart : 0
        self.trimEndSeconds = trEnd.isFinite ? max(self.trimStartSeconds + Self.minimumDurationSeconds, trEnd) : (self.trimStartSeconds + Self.minimumDurationSeconds)
        self.grade = try container.decodeIfPresent(VideoGradeSettings.self, forKey: .grade) ?? .default
        self.crop = try container.decodeIfPresent(VideoCropSettings.self, forKey: .crop) ?? .full
        self.hasAudio = try container.decodeIfPresent(Bool.self, forKey: .hasAudio) ?? true
        self.isAudioMuted = try container.decodeIfPresent(Bool.self, forKey: .isAudioMuted) ?? false
        self.outgoingTransition = try container.decodeIfPresent(TimelineTransition.self, forKey: .outgoingTransition)
    }
}

/// An independent audio / BGM clip placed at any timestamp on an extra audio track (`A2`, `A3`, ...).
public struct AudioClip: Codable, Identifiable, Equatable, Sendable {
    public static let minimumDurationSeconds: Double = 0.05

    public var id: UUID
    public var sourcePath: String
    public var bookmarkData: Data?
    public var filename: String
    public var trackID: UUID
    public var startTime: Double
    public var trimStart: Double
    public var trimEnd: Double
    public var sourceDuration: Double
    public var isMuted: Bool
    public var volume: Double
    /// Optional offline beat & climax analysis cached for adaptive beat-sync editing.
    public var beatAnalysis: WorkspaceAudioBeatAnalysis?

    public var sourceURL: URL {
        URL(fileURLWithPath: sourcePath).standardizedFileURL
    }

    public var durationSeconds: Double {
        max(Self.minimumDurationSeconds, trimEnd - trimStart)
    }

    public var endTime: Double {
        startTime + durationSeconds
    }

    public init(
        id: UUID = UUID(),
        sourcePath: String,
        bookmarkData: Data? = nil,
        filename: String? = nil,
        trackID: UUID,
        startTime: Double = 0,
        trimStart: Double = 0,
        trimEnd: Double,
        sourceDuration: Double? = nil,
        isMuted: Bool = false,
        volume: Double = 1.0,
        beatAnalysis: WorkspaceAudioBeatAnalysis? = nil
    ) {
        let safeTrimStart = (trimStart.isFinite && trimStart >= 0) ? trimStart : 0
        let safeTrimEnd = trimEnd.isFinite
            ? max(safeTrimStart + Self.minimumDurationSeconds, trimEnd)
            : (safeTrimStart + Self.minimumDurationSeconds)
        let resolvedSourceDuration = sourceDuration.flatMap { ($0.isFinite && $0 > 0) ? max($0, safeTrimEnd) : nil }
            ?? max(safeTrimEnd, Self.minimumDurationSeconds)

        self.id = id
        self.sourcePath = sourcePath
        self.bookmarkData = bookmarkData
        self.filename = filename ?? URL(fileURLWithPath: sourcePath).lastPathComponent
        self.trackID = trackID
        self.startTime = (startTime.isFinite && startTime >= 0) ? startTime : 0
        self.trimStart = safeTrimStart
        self.trimEnd = safeTrimEnd
        self.sourceDuration = resolvedSourceDuration
        self.isMuted = isMuted
        self.volume = (volume.isFinite) ? min(max(0.0, volume), 2.0) : 1.0
        self.beatAnalysis = beatAnalysis
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        self.sourcePath = try container.decode(String.self, forKey: .sourcePath)
        self.bookmarkData = try container.decodeIfPresent(Data.self, forKey: .bookmarkData)
        self.filename = try container.decodeIfPresent(String.self, forKey: .filename)
            ?? URL(fileURLWithPath: self.sourcePath).lastPathComponent
        self.trackID = try container.decode(UUID.self, forKey: .trackID)
        let rawStart = try container.decodeIfPresent(Double.self, forKey: .startTime) ?? 0
        let rawTrimStart = try container.decodeIfPresent(Double.self, forKey: .trimStart) ?? 0
        let rawTrimEnd = try container.decodeIfPresent(Double.self, forKey: .trimEnd) ?? (rawTrimStart + 5.0)
        self.startTime = (rawStart.isFinite && rawStart >= 0) ? rawStart : 0
        self.trimStart = (rawTrimStart.isFinite && rawTrimStart >= 0) ? rawTrimStart : 0
        self.trimEnd = rawTrimEnd.isFinite
            ? max(self.trimStart + Self.minimumDurationSeconds, rawTrimEnd)
            : (self.trimStart + Self.minimumDurationSeconds)
        let rawSrcDur = try container.decodeIfPresent(Double.self, forKey: .sourceDuration) ?? self.trimEnd
        self.sourceDuration = (rawSrcDur.isFinite && rawSrcDur > 0) ? max(rawSrcDur, self.trimEnd) : self.trimEnd
        self.isMuted = try container.decodeIfPresent(Bool.self, forKey: .isMuted) ?? false
        let rawVol = try container.decodeIfPresent(Double.self, forKey: .volume) ?? 1.0
        self.volume = rawVol.isFinite ? min(max(0.0, rawVol), 2.0) : 1.0
        self.beatAnalysis = try container.decodeIfPresent(WorkspaceAudioBeatAnalysis.self, forKey: .beatAnalysis)
    }
}

public struct TimelineTrack: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var kind: TimelineTrackKind
    public var isMuted: Bool
    public var isLocked: Bool
    public var clips: [TimelineClip]
    public var audioClips: [AudioClip]

    public init(
        id: UUID = UUID(),
        name: String,
        kind: TimelineTrackKind,
        isMuted: Bool = false,
        isLocked: Bool = false,
        clips: [TimelineClip] = [],
        audioClips: [AudioClip] = []
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.isMuted = isMuted
        self.isLocked = isLocked
        self.clips = clips
        self.audioClips = audioClips
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        self.name = try container.decodeIfPresent(String.self, forKey: .name) ?? "V1"
        self.kind = try container.decodeIfPresent(TimelineTrackKind.self, forKey: .kind) ?? .video
        self.isMuted = try container.decodeIfPresent(Bool.self, forKey: .isMuted) ?? false
        self.isLocked = try container.decodeIfPresent(Bool.self, forKey: .isLocked) ?? false
        self.clips = try container.decodeIfPresent([TimelineClip].self, forKey: .clips) ?? []
        self.audioClips = try container.decodeIfPresent([AudioClip].self, forKey: .audioClips) ?? []
    }
}

/// PR-style T1 / V1 / A1+ sequence persisted inside `CatalogDocument`.
public struct VideoTimelineSequence: Codable, Equatable, Sendable {
    public var tracks: [TimelineTrack]
    public var textTrack: TextOverlayTrackState

    public init(
        tracks: [TimelineTrack] = VideoTimelineSequence.defaultTracks(),
        textTrack: TextOverlayTrackState = TextOverlayTrackState()
    ) {
        self.tracks = tracks.isEmpty ? Self.defaultTracks() : tracks
        self.textTrack = textTrack
        ensureDefaultTracks()
        recomputeOffsets()
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decoded = try container.decodeIfPresent([TimelineTrack].self, forKey: .tracks) ?? []
        self.tracks = decoded.isEmpty ? Self.defaultTracks() : decoded
        self.textTrack = try container.decodeIfPresent(TextOverlayTrackState.self, forKey: .textTrack) ?? TextOverlayTrackState()
        ensureDefaultTracks()
        recomputeOffsets()
    }

    public static func defaultTracks() -> [TimelineTrack] {
        [
            TimelineTrack(name: "V1", kind: .video),
            TimelineTrack(name: "A1", kind: .audio),
        ]
    }

    public var v1Clips: [TimelineClip] {
        get {
            tracks.first(where: { $0.kind == .video })?.clips ?? []
        }
        set {
            ensureDefaultTracks()
            if let idx = tracks.firstIndex(where: { $0.kind == .video }) {
                tracks[idx].clips = newValue
                recomputeOffsets()
            }
        }
    }

    public var allAudioTracks: [TimelineTrack] {
        tracks.filter { $0.kind == .audio }
    }

    public var a1Track: TimelineTrack? {
        allAudioTracks.first
    }

    public var extraAudioTracks: [TimelineTrack] {
        Array(allAudioTracks.dropFirst())
    }

    public var allExtraAudioClips: [AudioClip] {
        extraAudioTracks.flatMap(\.audioClips)
    }

    public var isAudioTrackMuted: Bool {
        get {
            tracks.first(where: { $0.kind == .audio })?.isMuted ?? false
        }
        set {
            ensureDefaultTracks()
            if let idx = tracks.firstIndex(where: { $0.kind == .audio }) {
                tracks[idx].isMuted = newValue
            }
        }
    }

    public var totalDurationSeconds: Double {
        let videoEnd = v1Clips.last?.timelineEndSeconds ?? 0
        let extraAudioEnd = allExtraAudioClips.map(\.endTime).max() ?? 0
        let textEnd = textTrack.totalDurationSeconds
        return max(videoEnd, extraAudioEnd, textEnd)
    }

    public func audioTrack(id: UUID) -> TimelineTrack? {
        tracks.first(where: { $0.id == id && $0.kind == .audio })
    }

    @discardableResult
    public mutating func addAudioTrack() -> TimelineTrack {
        ensureDefaultTracks()
        let nextNumber = allAudioTracks.count + 1
        let newTrack = TimelineTrack(name: "A\(nextNumber)", kind: .audio)
        tracks.append(newTrack)
        return newTrack
    }

    public mutating func toggleAudioTrackMute(trackID: UUID) {
        ensureDefaultTracks()
        if let idx = tracks.firstIndex(where: { $0.id == trackID && $0.kind == .audio }) {
            tracks[idx].isMuted.toggle()
        }
    }

    public mutating func recomputeOffsets() {
        guard let idx = tracks.firstIndex(where: { $0.kind == .video }) else { return }
        let count = tracks[idx].clips.count
        guard count > 0 else { return }
        tracks[idx].clips[count - 1].outgoingTransition = nil
        tracks[idx].clips[0].timelineStartSeconds = 0
        for i in 1..<count {
            let prevEnd = tracks[idx].clips[i - 1].timelineEndSeconds
            if let transition = tracks[idx].clips[i - 1].outgoingTransition {
                let maxOverlap = min(
                    tracks[idx].clips[i - 1].durationSeconds,
                    tracks[idx].clips[i].durationSeconds
                ) * 0.45
                let effDur = max(0, min(max(TimelineTransition.minDurationSeconds, transition.durationSeconds), maxOverlap))
                tracks[idx].clips[i].timelineStartSeconds = max(0, prevEnd - effDur)
            } else {
                tracks[idx].clips[i].timelineStartSeconds = prevEnd
            }
        }
    }

    public func maxOverlapSeconds(afterClipAt index: Int) -> Double {
        let clips = v1Clips
        guard index >= 0 && index + 1 < clips.count else { return 0 }
        return min(clips[index].durationSeconds, clips[index + 1].durationSeconds) * 0.45
    }

    public func effectiveTransitionDuration(afterClipAt index: Int) -> Double {
        let clips = v1Clips
        guard index >= 0 && index + 1 < clips.count,
              let transition = clips[index].outgoingTransition else {
            return 0
        }
        let maxOverlap = maxOverlapSeconds(afterClipAt: index)
        guard maxOverlap > 0 else { return 0 }
        return max(0, min(max(TimelineTransition.minDurationSeconds, transition.durationSeconds), maxOverlap))
    }

    public func transitionWindow(afterClipAt index: Int) -> (start: Double, end: Double, transition: TimelineTransition)? {
        let clips = v1Clips
        guard index >= 0 && index + 1 < clips.count,
              let transition = clips[index].outgoingTransition else {
            return nil
        }
        let eff = effectiveTransitionDuration(afterClipAt: index)
        guard eff > 0 else { return nil }
        let end = clips[index].timelineEndSeconds
        let start = max(clips[index].timelineStartSeconds, end - eff)
        return (start: start, end: end, transition: transition)
    }

    public func activeTransition(at seconds: Double) -> (fromClip: TimelineClip, toClip: TimelineClip, transition: TimelineTransition, rawProgress: Double)? {
        guard seconds.isFinite else { return nil }
        let clips = v1Clips
        guard clips.count >= 2 else { return nil }
        for i in 0..<(clips.count - 1) {
            if let win = transitionWindow(afterClipAt: i),
               seconds >= win.start && seconds < win.end {
                let span = max(0.0001, win.end - win.start)
                let raw = min(max((seconds - win.start) / span, 0.0), 1.0)
                return (clips[i], clips[i + 1], win.transition, raw)
            }
        }
        return nil
    }

    public func clip(at seconds: Double) -> TimelineClip? {
        let clips = v1Clips
        guard !clips.isEmpty else { return nil }
        let safeSeconds = (seconds.isFinite && seconds >= 0) ? seconds : 0
        if let match = clips.first(where: { safeSeconds >= $0.timelineStartSeconds && safeSeconds < $0.timelineEndSeconds }) {
            return match
        }
        return clips.last
    }

    private mutating func ensureDefaultTracks() {
        if !tracks.contains(where: { $0.kind == .video }) {
            tracks.insert(TimelineTrack(name: "V1", kind: .video), at: 0)
        }
        if !tracks.contains(where: { $0.kind == .audio }) {
            tracks.append(TimelineTrack(name: "A1", kind: .audio))
        }
    }
}
