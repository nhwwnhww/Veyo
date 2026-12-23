import Foundation

/// Source origin for an audio track in Veyo's Music Library.
public enum WorkspaceAudioSourceKind: String, Codable, Sendable, CaseIterable, Hashable {
    case localFile = "local_file"
    case extractedFromVideo = "extracted_from_video"
    case googleDrivePublic = "google_drive_public"
    case flowMusic = "flow_music"

    public var displayName: String {
        switch self {
        case .localFile: return "本地文件"
        case .extractedFromVideo: return "视频提取"
        case .googleDrivePublic: return "Google Drive"
        case .flowMusic: return "Flow Music"
        }
    }

    public var iconName: String {
        switch self {
        case .localFile: return "music.note"
        case .extractedFromVideo: return "film.stack"
        case .googleDrivePublic: return "icloud.and.arrow.down"
        case .flowMusic: return "sparkles"
        }
    }
}

/// Single track entry inside a remote `catalog.json` hosted on Google Drive or HTTPS.
public struct WorkspaceMusicCatalogEntry: Identifiable, Codable, Hashable, Sendable {
    public var id: String
    public var title: String
    public var artist: String
    public var category: String
    public var mood: String?
    public var durationSeconds: Double?
    public var bpm: Int?
    public var driveFileID: String?
    public var downloadURL: String?
    public var fileExtension: String
    public var sourceTag: String?

    public init(
        id: String,
        title: String,
        artist: String = "Veyo Library",
        category: String = "未分类",
        mood: String? = nil,
        durationSeconds: Double? = nil,
        bpm: Int? = nil,
        driveFileID: String? = nil,
        downloadURL: String? = nil,
        fileExtension: String = "mp3",
        sourceTag: String? = nil
    ) {
        self.id = id
        self.title = title
        self.artist = artist
        self.category = category
        self.mood = mood
        self.durationSeconds = durationSeconds
        self.bpm = bpm
        self.driveFileID = driveFileID
        self.downloadURL = downloadURL
        self.fileExtension = fileExtension
        self.sourceTag = sourceTag
    }

    enum CodingKeys: String, CodingKey {
        case id
        case title
        case artist
        case category
        case mood
        case durationSeconds
        case bpm
        case driveFileID
        case downloadURL
        case fileExtension
        case sourceTag
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        self.title = try c.decodeIfPresent(String.self, forKey: .title) ?? "Untitled Track"
        self.artist = try c.decodeIfPresent(String.self, forKey: .artist) ?? "Unknown Artist"
        self.category = try c.decodeIfPresent(String.self, forKey: .category) ?? "未分类"
        self.mood = try c.decodeIfPresent(String.self, forKey: .mood)
        self.durationSeconds = try c.decodeIfPresent(Double.self, forKey: .durationSeconds)
        self.bpm = try c.decodeIfPresent(Int.self, forKey: .bpm)
        self.driveFileID = try c.decodeIfPresent(String.self, forKey: .driveFileID)
        self.downloadURL = try c.decodeIfPresent(String.self, forKey: .downloadURL)
        self.fileExtension = (try c.decodeIfPresent(String.self, forKey: .fileExtension) ?? "mp3")
            .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
            .lowercased()
        self.sourceTag = try c.decodeIfPresent(String.self, forKey: .sourceTag)
    }

    /// Best raw URL or Drive file ID reference for downloading this track.
    public var resolvedSourceInput: String? {
        if let id = driveFileID?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty {
            return id
        }
        if let url = downloadURL?.trimmingCharacters(in: .whitespacesAndNewlines), !url.isEmpty {
            return url
        }
        return nil
    }

    public var inferredSourceKind: WorkspaceAudioSourceKind {
        if let tag = sourceTag?.lowercased(), tag.contains("flow") {
            return .flowMusic
        }
        if category.lowercased().contains("flow") {
            return .flowMusic
        }
        return .googleDrivePublic
    }
}

/// Top-level JSON document for a Google Drive / HTTPS public music catalog.
public struct WorkspaceMusicCatalogDocument: Codable, Hashable, Sendable {
    public var version: Int
    public var name: String
    public var updatedAt: String?
    public var tracks: [WorkspaceMusicCatalogEntry]

    public init(
        version: Int = 1,
        name: String = "Veyo 公共音乐库",
        updatedAt: String? = nil,
        tracks: [WorkspaceMusicCatalogEntry] = []
    ) {
        self.version = version
        self.name = name
        self.updatedAt = updatedAt
        self.tracks = tracks
    }

    enum CodingKeys: String, CodingKey {
        case version
        case name
        case updatedAt
        case tracks
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        self.name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Veyo 公共音乐库"
        self.updatedAt = try c.decodeIfPresent(String.self, forKey: .updatedAt)
        self.tracks = try c.decodeIfPresent([WorkspaceMusicCatalogEntry].self, forKey: .tracks) ?? []
    }
}

/// Resolves Google Drive share URLs, bare Drive file IDs, and direct HTTPS audio URLs.
public enum GoogleDriveURLResolver {
    /// Extracts a Google Drive file ID from a share URL or returns the input if it already looks like a bare file ID.
    public static func extractFileID(from rawInput: String) -> String? {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // 1. Bare Drive ID (alphanumeric, '-', '_', length >= 16, no slashes/spaces)
        if !trimmed.contains("/"), !trimmed.contains(":"), trimmed.count >= 16 {
            let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
            if trimmed.unicodeScalars.allSatisfy({ allowed.contains($0) }) {
                return trimmed
            }
        }

        guard let url = URL(string: trimmed) else { return nil }
        let host = (url.host ?? "").lowercased()
        guard host.contains("drive.google.com") || host.contains("drive.usercontent.google.com") || host.contains("docs.google.com") else {
            return nil
        }

        // 2. `/file/d/<ID>/...` or `/d/<ID>/...`
        let comps = url.pathComponents
        if let dIndex = comps.firstIndex(of: "d"), comps.indices.contains(dIndex + 1) {
            let candidate = comps[dIndex + 1]
            if candidate.count >= 12 {
                return candidate
            }
        }

        // 3. `?id=<ID>` query parameter
        if let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
           let idItem = components.queryItems?.first(where: { $0.name == "id" }),
           let value = idItem.value,
           value.count >= 12 {
            return value
        }

        return nil
    }

    /// Primary direct download URL (`drive.usercontent.google.com` for Drive, or passthrough HTTPS URL).
    public static func directDownloadURL(from rawInput: String) -> URL? {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if let fileID = extractFileID(from: trimmed) {
            var comps = URLComponents(string: "https://drive.usercontent.google.com/download")
            comps?.queryItems = [
                URLQueryItem(name: "id", value: fileID),
                URLQueryItem(name: "export", value: "download"),
                URLQueryItem(name: "confirm", value: "t"),
            ]
            return comps?.url
        }

        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http" else {
            return nil
        }
        return url
    }

    /// Secondary fallback URL for Google Drive (`drive.google.com/uc`).
    public static func fallbackDirectDownloadURL(from rawInput: String) -> URL? {
        guard let fileID = extractFileID(from: rawInput) else { return nil }
        var comps = URLComponents(string: "https://drive.google.com/uc")
        comps?.queryItems = [
            URLQueryItem(name: "export", value: "download"),
            URLQueryItem(name: "id", value: fileID),
            URLQueryItem(name: "confirm", value: "t"),
        ]
        return comps?.url
    }

    /// Detects whether downloaded bytes are actually an HTML login / permission / virus-scan page instead of audio/JSON.
    public static func looksLikeHTMLResponse(_ data: Data) -> Bool {
        guard !data.isEmpty else { return false }
        let prefix = data.prefix(512)
        guard let text = String(data: prefix, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else {
            return false
        }
        return text.hasPrefix("<!doctype html") || text.hasPrefix("<html") || text.contains("<html")
    }
}

/// Persistent item stored in the user's local Veyo Music Library.
public struct LocalMusicLibraryItem: Identifiable, Codable, Hashable, Sendable {
    public static let defaultCategories: [String] = [
        "Flow AI",
        "Vlog",
        "电影感",
        "旅拍",
        "人像",
        "未分类",
    ]

    public var id: UUID
    public var title: String
    public var artist: String
    public var category: String
    public var isFavorite: Bool
    public var sourceKind: WorkspaceAudioSourceKind
    /// Relative path inside `Application Support/Veyo/Music/` (e.g. `Tracks/<uuid>.m4a`).
    public var localRelativePath: String
    public var remoteCatalogID: String?
    public var sourceURLString: String?
    public var durationSeconds: Double
    public var fileSizeBytes: Int64
    public var addedAt: Date

    public init(
        id: UUID = UUID(),
        title: String,
        artist: String = "本地导入",
        category: String = "未分类",
        isFavorite: Bool = false,
        sourceKind: WorkspaceAudioSourceKind = .localFile,
        localRelativePath: String,
        remoteCatalogID: String? = nil,
        sourceURLString: String? = nil,
        durationSeconds: Double = 0,
        fileSizeBytes: Int64 = 0,
        addedAt: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.artist = artist
        self.category = category
        self.isFavorite = isFavorite
        self.sourceKind = sourceKind
        self.localRelativePath = localRelativePath
        self.remoteCatalogID = remoteCatalogID
        self.sourceURLString = sourceURLString
        self.durationSeconds = durationSeconds
        self.fileSizeBytes = fileSizeBytes
        self.addedAt = addedAt
    }

    enum CodingKeys: String, CodingKey {
        case id
        case title
        case artist
        case category
        case isFavorite
        case sourceKind
        case localRelativePath
        case remoteCatalogID
        case sourceURLString
        case durationSeconds
        case fileSizeBytes
        case addedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        self.title = try c.decodeIfPresent(String.self, forKey: .title) ?? "Untitled"
        self.artist = try c.decodeIfPresent(String.self, forKey: .artist) ?? "本地导入"
        self.category = try c.decodeIfPresent(String.self, forKey: .category) ?? "未分类"
        self.isFavorite = try c.decodeIfPresent(Bool.self, forKey: .isFavorite) ?? false
        self.sourceKind = try c.decodeIfPresent(WorkspaceAudioSourceKind.self, forKey: .sourceKind) ?? .localFile
        self.localRelativePath = try c.decode(String.self, forKey: .localRelativePath)
        self.remoteCatalogID = try c.decodeIfPresent(String.self, forKey: .remoteCatalogID)
        self.sourceURLString = try c.decodeIfPresent(String.self, forKey: .sourceURLString)
        self.durationSeconds = try c.decodeIfPresent(Double.self, forKey: .durationSeconds) ?? 0
        self.fileSizeBytes = try c.decodeIfPresent(Int64.self, forKey: .fileSizeBytes) ?? 0
        self.addedAt = try c.decodeIfPresent(Date.self, forKey: .addedAt) ?? Date()
    }
}

/// On-disk index persisted as `library.json` inside `Application Support/Veyo/Music/`.
public struct LocalMusicLibraryIndex: Codable, Hashable, Sendable {
    public var version: Int
    public var items: [LocalMusicLibraryItem]
    public var customCategories: [String]

    public init(
        version: Int = 1,
        items: [LocalMusicLibraryItem] = [],
        customCategories: [String] = []
    ) {
        self.version = version
        self.items = items
        self.customCategories = customCategories
    }
}

/// Lightweight formatting helpers shared across Music Library UI.
public enum WorkspaceMusicFormatters {
    public static func durationText(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "0:00" }
        let total = Int(seconds.rounded())
        let m = total / 60
        let s = total % 60
        return String(format: "%d:%02d", m, s)
    }

    public static func fileSizeText(_ bytes: Int64) -> String {
        guard bytes > 0 else { return "0 KB" }
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowedUnits = [.useKB, .useMB, .useGB]
        return formatter.string(fromByteCount: bytes)
    }
}

// MARK: - On-Device Beat & Climax Sync Models (Aligned with Veyo Mobile)

/// Classification of an audio rhythm marker detected on-device via Accelerate.
public enum WorkspaceBeatKind: String, Codable, Sendable, CaseIterable, Hashable {
    case beat = "beat"
    case downbeat = "downbeat"
    case peak = "peak"

    public var displayName: String {
        switch self {
        case .beat: return "普通拍"
        case .downbeat: return "重拍"
        case .peak: return "高潮点"
        }
    }
}

/// Single detected beat, downbeat, or climax/drop peak in source-audio seconds.
public struct WorkspaceBeatMarker: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    /// Timestamp in seconds from the start of the source audio file.
    public var timeSeconds: Double
    public var kind: WorkspaceBeatKind
    /// Normalized perceptual/energy strength in `[0, 1]`.
    public var strength: Float
    /// Whether this marker is active for visual guides and beat-sync cuts.
    public var isEnabled: Bool

    public init(
        id: UUID = UUID(),
        timeSeconds: Double,
        kind: WorkspaceBeatKind,
        strength: Float,
        isEnabled: Bool = true
    ) {
        self.id = id
        self.timeSeconds = timeSeconds
        self.kind = kind
        self.strength = strength
        self.isEnabled = isEnabled
    }
}

/// Recommended starting offset inside a BGM track (e.g. intro, first downbeat, or main chorus drop).
public struct WorkspaceMusicEntrySuggestion: Identifiable, Codable, Hashable, Sendable {
    public var id: String
    public var label: String
    public var timeSeconds: Double

    public init(id: String, label: String, timeSeconds: Double) {
        self.id = id
        self.label = label
        self.timeSeconds = timeSeconds
    }
}

/// Cut rhythm strategy for one-click video beat-sync.
public enum WorkspaceBeatSyncMode: String, Codable, Sendable, CaseIterable, Hashable, Identifiable {
    case beats = "beats"
    case peaks = "peaks"
    case buildUp = "build_up"
    case markersOnly = "markers_only"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .beats: return "按节拍"
        case .peaks: return "高潮点"
        case .buildUp: return "前松后紧"
        case .markersOnly: return "仅打点"
        }
    }

    public var subtitle: String {
        switch self {
        case .beats: return "每 N 拍均匀切换镜头"
        case .peaks: return "只在副歌/Drop 强点切镜"
        case .buildUp: return "前奏慢切，高潮自动加密快切"
        case .markersOnly: return "仅在音轨显示鼓点，不改动视频"
        }
    }

    public var iconName: String {
        switch self {
        case .beats: return "metronome"
        case .peaks: return "bolt.fill"
        case .buildUp: return "chart.line.uptrend.xyaxis"
        case .markersOnly: return "pin.fill"
        }
    }
}

/// User-configurable beat-sync parameters.
public struct WorkspaceBeatSyncConfig: Codable, Hashable, Sendable {
    public var mode: WorkspaceBeatSyncMode
    /// Cut every `beatStep` beats (`1`, `2`, `4`, `8`) in `.beats` mode.
    public var beatStep: Int
    /// Peak sensitivity in `[0.2, 0.95]` (higher = include more peaks).
    public var peakSensitivity: Double
    /// Cut offset in milliseconds (`-120 ... +120`), negative cuts slightly before the beat.
    public var offsetMilliseconds: Double
    /// Minimum allowed video clip duration when beat-syncing (seconds).
    public var minClipDurationSeconds: Double

    public init(
        mode: WorkspaceBeatSyncMode = .beats,
        beatStep: Int = 2,
        peakSensitivity: Double = 0.60,
        offsetMilliseconds: Double = -20,
        minClipDurationSeconds: Double = 0.40
    ) {
        self.mode = mode
        self.beatStep = beatStep
        self.peakSensitivity = peakSensitivity
        self.offsetMilliseconds = offsetMilliseconds
        self.minClipDurationSeconds = minClipDurationSeconds
    }
}

/// On-device Accelerate FFT + RMS beat & climax analysis result persisted on an `AudioClip`.
public struct WorkspaceAudioBeatAnalysis: Codable, Hashable, Sendable {
    public var bpm: Double
    public var markers: [WorkspaceBeatMarker]
    public var recommendedEntries: [WorkspaceMusicEntrySuggestion]
    public var analyzedAt: Date

    public init(
        bpm: Double,
        markers: [WorkspaceBeatMarker],
        recommendedEntries: [WorkspaceMusicEntrySuggestion],
        analyzedAt: Date = Date()
    ) {
        self.bpm = bpm
        self.markers = markers
        self.recommendedEntries = recommendedEntries
        self.analyzedAt = analyzedAt
    }

    public var enabledMarkers: [WorkspaceBeatMarker] {
        markers.filter(\.isEnabled)
    }

    public var beatCount: Int {
        markers.filter { $0.isEnabled && ($0.kind == .beat || $0.kind == .downbeat) }.count
    }

    public var peakCount: Int {
        markers.filter { $0.isEnabled && $0.kind == .peak }.count
    }
}

