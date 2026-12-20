import CoreGraphics
import EditEngine
import Foundation

/// `@MainActor` observable model representing a cataloged video clip.
/// Mirrors `PhotoItem`'s path-only reference & security-scoped bookmark lifecycle without copying media.
/// Full catalog wiring owned by `hydrogen-3` in Stage 3.
@MainActor
final class VideoItem: ObservableObject, CatalogMediaItem {
    let id: UUID
    @Published var url: URL
    var bookmarkData: Data?
    var fileSizeBytes: Int64?
    var fileTimestamp: Date?
    let importedAt: Date
    private var securityScopedURL: URL?
    private var lutSecurityScopedURL: URL?
    private var cachedLUTRef: VideoLUTReference?
    private var cachedLUTURL: URL?

    var filename: String { url.lastPathComponent }

    @Published var thumbnail: CGImage?
    @Published var metadata: VideoAssetMetadata?
    @Published var loadError: String?
    @Published var isMissing: Bool = false

    @Published var grade: VideoGradeSettings {
        didSet {
            if !suppressEditedAtTracking && oldValue != grade {
                let now = Date()
                gradeUpdatedAt = now
                editedAt = now
                lastModifiedByDeviceID = nil
            }
        }
    }
    @Published var range: VideoClipRange {
        didSet {
            if !suppressEditedAtTracking && oldValue != range {
                let now = Date()
                gradeUpdatedAt = now
                editedAt = now
                lastModifiedByDeviceID = nil
            }
        }
    }
    @Published var rating: Int {
        didSet {
            if !suppressEditedAtTracking && oldValue != rating {
                let now = Date()
                ratingUpdatedAt = now
                editedAt = now
                lastModifiedByDeviceID = nil
            }
        }
    }
    @Published var flag: PickFlag
    var editedAt: Date?
    var ratingUpdatedAt: Date?
    var gradeUpdatedAt: Date?
    var lastModifiedByDeviceID: String?
    var suppressEditedAtTracking: Bool = false

    init(
        id: UUID = UUID(),
        url: URL,
        bookmarkData: Data? = nil,
        fileSizeBytes: Int64? = nil,
        importedAt: Date = Date(),
        fileTimestamp: Date? = nil
    ) {
        self.id = id
        self.url = url.standardizedFileURL
        self.bookmarkData = bookmarkData
        self.fileSizeBytes = fileSizeBytes
        self.fileTimestamp = fileTimestamp
        self.importedAt = importedAt
        self.grade = .default
        self.range = .full
        self.rating = 0
        self.flag = .none
    }

    init(
        record: CatalogVideoRecord,
        resolvedURL: URL,
        isMissing: Bool,
        securityScopedURL: URL?,
        fileTimestamp: Date? = nil
    ) {
        self.id = record.id
        self.url = resolvedURL.standardizedFileURL
        self.bookmarkData = record.bookmarkData
        self.fileSizeBytes = record.metadata?.fileSizeBytes
        self.fileTimestamp = fileTimestamp
        self.importedAt = record.importedAt
        self.securityScopedURL = securityScopedURL
        self.isMissing = isMissing
        self.metadata = record.metadata
        self.grade = record.grade
        self.range = record.range
        self.rating = max(0, min(5, record.rating))
        self.flag = record.flag
        self.editedAt = record.editedAt
        self.ratingUpdatedAt = record.ratingUpdatedAt
        self.gradeUpdatedAt = record.gradeUpdatedAt
    }

    deinit {
        securityScopedURL?.stopAccessingSecurityScopedResource()
        lutSecurityScopedURL?.stopAccessingSecurityScopedResource()
    }

    var isEdited: Bool {
        !grade.isDefault || range != .full
    }

    /// Resolves and caches the clip's attached `.cube` LUT file URL.
    /// Re-resolves security-scoped bookmark ONLY when `grade.lut` changes (avoiding 60–120Hz IPC on LUT intensity drag).
    func resolveLUTURL() -> URL? {
        guard let ref = grade.lut else {
            if cachedLUTRef != nil {
                lutSecurityScopedURL?.stopAccessingSecurityScopedResource()
                lutSecurityScopedURL = nil
                cachedLUTRef = nil
                cachedLUTURL = nil
            }
            return nil
        }
        if ref == cachedLUTRef, let cachedLUTURL {
            return cachedLUTURL
        }
        let resolvedURL: URL
        if let bookmark = ref.bookmarkData,
           let resolved = CatalogStore.resolveBookmark(bookmark) {
            if resolved.isSecurityScoped {
                if lutSecurityScopedURL != resolved.url {
                    lutSecurityScopedURL?.stopAccessingSecurityScopedResource()
                    lutSecurityScopedURL = resolved.url.startAccessingSecurityScopedResource() ? resolved.url : nil
                }
            } else if let oldScoped = lutSecurityScopedURL {
                oldScoped.stopAccessingSecurityScopedResource()
                lutSecurityScopedURL = nil
            }
            resolvedURL = resolved.url.standardizedFileURL
        } else {
            if let oldScoped = lutSecurityScopedURL {
                oldScoped.stopAccessingSecurityScopedResource()
                lutSecurityScopedURL = nil
            }
            resolvedURL = URL(fileURLWithPath: ref.originalPath).standardizedFileURL
        }
        cachedLUTRef = ref
        cachedLUTURL = resolvedURL
        return resolvedURL
    }

    func updateOriginalLocation(
        url newURL: URL,
        bookmarkData newBookmark: Data?,
        securityScopedURL newScoped: URL?,
        fileSizeBytes newFileSizeBytes: Int64? = nil
    ) {
        if let oldScoped = securityScopedURL, oldScoped != newScoped {
            oldScoped.stopAccessingSecurityScopedResource()
        }
        self.url = newURL.standardizedFileURL
        self.bookmarkData = newBookmark
        self.securityScopedURL = newScoped
        if let newFileSizeBytes {
            self.fileSizeBytes = newFileSizeBytes
            if self.metadata != nil && self.metadata?.fileSizeBytes == nil {
                self.metadata?.fileSizeBytes = newFileSizeBytes
            }
        }
        self.isMissing = false
        self.loadError = nil
    }

    func markMissing() {
        securityScopedURL?.stopAccessingSecurityScopedResource()
        securityScopedURL = nil
        self.isMissing = true
        self.loadError = nil
    }

    func toCatalogRecord() -> CatalogVideoRecord {
        CatalogVideoRecord(
            id: id,
            originalPath: url.standardizedFileURL.path,
            bookmarkData: bookmarkData,
            filename: filename,
            importedAt: importedAt,
            metadata: metadata,
            rating: rating,
            flag: flag,
            grade: grade,
            range: range,
            editedAt: editedAt,
            ratingUpdatedAt: ratingUpdatedAt,
            gradeUpdatedAt: gradeUpdatedAt
        )
    }
}
