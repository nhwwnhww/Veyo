import Foundation

public struct CatalogQuickSummary: Equatable, Sendable {
    public var photoCount: Int
    public var videoCount: Int
    public var ratedCount: Int
    public var editedCount: Int
    public var coverPhotoID: UUID?
    public var lastMobileHandoff: MobileHandoffRecord?
    public var isMissingDirectory: Bool

    public init(
        photoCount: Int = 0,
        videoCount: Int = 0,
        ratedCount: Int = 0,
        editedCount: Int = 0,
        coverPhotoID: UUID? = nil,
        lastMobileHandoff: MobileHandoffRecord? = nil,
        isMissingDirectory: Bool = false
    ) {
        self.photoCount = photoCount
        self.videoCount = videoCount
        self.ratedCount = ratedCount
        self.editedCount = editedCount
        self.coverPhotoID = coverPhotoID
        self.lastMobileHandoff = lastMobileHandoff
        self.isMissingDirectory = isMissingDirectory
    }
}

public struct RecentProjectRecord: Codable, Identifiable, Equatable, Sendable {
    public var id: String { path }
    public var name: String
    public var path: String
    public var bookmarkData: Data?
    public var lastOpenedAt: Date
    public var photoCount: Int
    public var videoCount: Int
    public var ratedCount: Int
    public var editedCount: Int
    public var coverPhotoID: UUID?
    public var lastMobileHandoff: MobileHandoffRecord?
    public var isMissingDirectory: Bool

    public init(
        name: String,
        path: String,
        bookmarkData: Data? = nil,
        lastOpenedAt: Date = Date(),
        photoCount: Int = 0,
        videoCount: Int = 0,
        ratedCount: Int = 0,
        editedCount: Int = 0,
        coverPhotoID: UUID? = nil,
        lastMobileHandoff: MobileHandoffRecord? = nil,
        isMissingDirectory: Bool = false
    ) {
        self.name = name
        self.path = path
        self.bookmarkData = bookmarkData
        self.lastOpenedAt = lastOpenedAt
        self.photoCount = photoCount
        self.videoCount = videoCount
        self.ratedCount = ratedCount
        self.editedCount = editedCount
        self.coverPhotoID = coverPhotoID
        self.lastMobileHandoff = lastMobileHandoff
        self.isMissingDirectory = isMissingDirectory
    }

    public var url: URL {
        URL(fileURLWithPath: path, isDirectory: true)
    }

    public var totalMediaCount: Int {
        photoCount + videoCount
    }
}

public enum RecentProjectsStore {
    public static let defaultsKey = "com.veyo.recentProjects.v1"
    private static let maxStoredProjects = 30

    public static func load(from defaults: UserDefaults = .standard) -> [RecentProjectRecord] {
        guard let data = defaults.data(forKey: defaultsKey) else {
            return []
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let decoded = try? decoder.decode([RecentProjectRecord].self, from: data) else {
            return []
        }
        return decoded.sorted { $0.lastOpenedAt > $1.lastOpenedAt }
    }

    public static func save(_ projects: [RecentProjectRecord], to defaults: UserDefaults = .standard) {
        let sorted = projects
            .sorted { $0.lastOpenedAt > $1.lastOpenedAt }
            .prefix(maxStoredProjects)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(Array(sorted)) {
            defaults.set(data, forKey: defaultsKey)
        }
    }

    public static func inspect(directory: URL) -> CatalogQuickSummary {
        let standardized = directory.standardizedFileURL
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: standardized.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            return CatalogQuickSummary(isMissingDirectory: true)
        }

        guard let doc = try? CatalogStore.load(from: standardized) else {
            return CatalogQuickSummary(isMissingDirectory: false)
        }

        let ratedCount = doc.photos.filter { $0.rating > 0 }.count
            + doc.videos.filter { $0.rating > 0 }.count
        let editedCount = doc.photos.filter { !$0.settings.isDefault }.count
            + doc.videos.filter { !$0.grade.isDefault }.count
        let coverPhotoID = doc.activePhotoID ?? doc.photos.first?.id

        return CatalogQuickSummary(
            photoCount: doc.photos.count,
            videoCount: doc.videos.count,
            ratedCount: ratedCount,
            editedCount: editedCount,
            coverPhotoID: coverPhotoID,
            lastMobileHandoff: doc.lastMobileHandoff,
            isMissingDirectory: false
        )
    }

    @discardableResult
    public static func upsert(
        directory: URL,
        bookmarkData: Data? = nil,
        summary: CatalogQuickSummary? = nil,
        lastOpenedAt: Date? = Date(),
        in defaults: UserDefaults = .standard
    ) -> [RecentProjectRecord] {
        let standardized = directory.standardizedFileURL
        let path = standardized.path
        var projects = load(from: defaults)
        let existingIndex = projects.firstIndex { $0.path == path }
        let existing = existingIndex.map { projects[$0] }

        let resolvedSummary = summary ?? inspect(directory: standardized)
        let resolvedBookmark = bookmarkData ?? existing?.bookmarkData ?? CatalogStore.createBookmark(for: standardized)
        let resolvedDate = lastOpenedAt ?? existing?.lastOpenedAt ?? Date()
        let folderName = standardized.lastPathComponent.isEmpty ? path : standardized.lastPathComponent

        let record = RecentProjectRecord(
            name: folderName,
            path: path,
            bookmarkData: resolvedBookmark,
            lastOpenedAt: resolvedDate,
            photoCount: resolvedSummary.photoCount,
            videoCount: resolvedSummary.videoCount,
            ratedCount: resolvedSummary.ratedCount,
            editedCount: resolvedSummary.editedCount,
            coverPhotoID: resolvedSummary.coverPhotoID,
            lastMobileHandoff: resolvedSummary.lastMobileHandoff,
            isMissingDirectory: resolvedSummary.isMissingDirectory
        )

        if let index = existingIndex {
            projects[index] = record
        } else {
            projects.insert(record, at: 0)
        }

        projects.sort { $0.lastOpenedAt > $1.lastOpenedAt }
        if projects.count > maxStoredProjects {
            projects = Array(projects.prefix(maxStoredProjects))
        }
        save(projects, to: defaults)
        return projects
    }

    @discardableResult
    public static func remove(path: String, in defaults: UserDefaults = .standard) -> [RecentProjectRecord] {
        var projects = load(from: defaults)
        projects.removeAll { $0.path == path }
        save(projects, to: defaults)
        return projects
    }
}
