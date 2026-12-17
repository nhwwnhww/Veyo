import Foundation

public enum PhotoSortOption: String, Codable, CaseIterable, Identifiable, Sendable {
    case date
    case imported

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .date: "Date"
        case .imported: "Imported"
        }
    }

    /// Migrates legacy persisted sort values (e.g. `"rating"`) smoothly back to `.date`.
    public static func decodeMigrated(rawValue: String?) -> PhotoSortOption {
        guard let rawValue else { return .date }
        switch rawValue.lowercased() {
        case Self.imported.rawValue:
            return .imported
        default:
            return .date
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try? container.decode(String.self)
        self = Self.decodeMigrated(rawValue: raw)
    }
}

public enum SortDirection: String, Codable, CaseIterable, Identifiable, Sendable {
    case ascending
    case descending

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .ascending: "Ascending"
        case .descending: "Descending"
        }
    }

    public var symbolName: String {
        switch self {
        case .ascending: "arrow.up"
        case .descending: "arrow.down"
        }
    }

    public var toggled: SortDirection {
        self == .ascending ? .descending : .ascending
    }

    public mutating func toggle() {
        self = toggled
    }
}

public enum RatingComparisonMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case atLeast
    case exact

    public var id: String { rawValue }

    public var symbol: String {
        switch self {
        case .atLeast: "≥"
        case .exact: "="
        }
    }

    public var tooltip: String {
        switch self {
        case .atLeast: "At least (click to switch to =)"
        case .exact: "Exactly (click to switch to ≥)"
        }
    }

    public var toggled: RatingComparisonMode {
        self == .atLeast ? .exact : .atLeast
    }

    public mutating func toggle() {
        self = toggled
    }

    public func matches(rating: Int, threshold: Int) -> Bool {
        guard threshold > 0 else { return true }
        switch self {
        case .atLeast:
            return rating >= threshold
        case .exact:
            return rating == threshold
        }
    }
}

public enum MediaAvailabilityFilter: String, Codable, CaseIterable, Identifiable, Sendable {
    case all
    case available
    case missing

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .all: "All"
        case .available: "Available"
        case .missing: "Missing"
        }
    }

    public var compactName: String {
        switch self {
        case .all: "All"
        case .available: "Avail"
        case .missing: "Miss"
        }
    }

    public func matches(isMissing: Bool) -> Bool {
        switch self {
        case .all:
            true
        case .available:
            !isMissing
        case .missing:
            isMissing
        }
    }

    public static func decodeMigrated(rawValue: String?) -> MediaAvailabilityFilter {
        guard let rawValue,
              let decoded = MediaAvailabilityFilter(rawValue: rawValue.lowercased()) else {
            return .all
        }
        return decoded
    }
}

public struct LibraryFilterPreferences: Equatable, Sendable {
    public var sortOption: PhotoSortOption
    public var sortDirection: SortDirection
    public var minimumRating: Int
    public var ratingComparisonMode: RatingComparisonMode
    public var availabilityFilter: MediaAvailabilityFilter

    public init(
        sortOption: PhotoSortOption = .date,
        sortDirection: SortDirection = .descending,
        minimumRating: Int = 0,
        ratingComparisonMode: RatingComparisonMode = .atLeast,
        availabilityFilter: MediaAvailabilityFilter = .all
    ) {
        self.sortOption = sortOption
        self.sortDirection = sortDirection
        self.minimumRating = max(0, min(5, minimumRating))
        self.ratingComparisonMode = ratingComparisonMode
        self.availabilityFilter = availabilityFilter
    }
}

public enum LibraryFilterPreferencesStore {
    public struct Keys: Sendable {
        public let sortOption: String
        public let sortDirection: String
        public let minimumRating: String
        public let ratingComparisonMode: String
        public let availabilityFilter: String

        public static let photo = Keys(
            sortOption: "Veyo.photoSortOption",
            sortDirection: "Veyo.photoSortDirection",
            minimumRating: "Veyo.photoRatingFilter",
            ratingComparisonMode: "Veyo.ratingComparisonMode",
            availabilityFilter: "Veyo.photoAvailabilityFilter"
        )

        public static let video = Keys(
            sortOption: "Veyo.videoSortOption",
            sortDirection: "Veyo.videoSortDirection",
            minimumRating: "Veyo.videoRatingFilter",
            ratingComparisonMode: "Veyo.videoRatingComparisonMode",
            availabilityFilter: "Veyo.videoAvailabilityFilter"
        )

        public static func keys(for mode: MediaMode) -> Keys {
            switch mode {
            case .photo: .photo
            case .video: .video
            }
        }
    }

    public static func load(
        for mode: MediaMode,
        from defaults: UserDefaults = .standard
    ) -> LibraryFilterPreferences {
        let keys = Keys.keys(for: mode)
        let sortOption = PhotoSortOption.decodeMigrated(rawValue: defaults.string(forKey: keys.sortOption))
        let sortDirection = defaults.string(forKey: keys.sortDirection)
            .flatMap(SortDirection.init(rawValue:)) ?? .descending
        let minimumRating = max(0, min(5, defaults.integer(forKey: keys.minimumRating)))
        let ratingComparisonMode = defaults.string(forKey: keys.ratingComparisonMode)
            .flatMap(RatingComparisonMode.init(rawValue:)) ?? .atLeast
        let availabilityFilter = MediaAvailabilityFilter.decodeMigrated(
            rawValue: defaults.string(forKey: keys.availabilityFilter)
        )
        return LibraryFilterPreferences(
            sortOption: sortOption,
            sortDirection: sortDirection,
            minimumRating: minimumRating,
            ratingComparisonMode: ratingComparisonMode,
            availabilityFilter: availabilityFilter
        )
    }

    public static func save(
        _ preferences: LibraryFilterPreferences,
        for mode: MediaMode,
        to defaults: UserDefaults = .standard
    ) {
        let keys = Keys.keys(for: mode)
        defaults.set(preferences.sortOption.rawValue, forKey: keys.sortOption)
        defaults.set(preferences.sortDirection.rawValue, forKey: keys.sortDirection)
        defaults.set(max(0, min(5, preferences.minimumRating)), forKey: keys.minimumRating)
        defaults.set(preferences.ratingComparisonMode.rawValue, forKey: keys.ratingComparisonMode)
        defaults.set(preferences.availabilityFilter.rawValue, forKey: keys.availabilityFilter)
    }
}

public struct PhotoSortKey: Sendable {
    public let id: UUID
    public let filename: String
    public let rating: Int
    public let isMissing: Bool
    public let captureDate: Date?
    public let fileTimestamp: Date?
    public let importedAt: Date?
    public let catalogIndex: Int

    public init(
        id: UUID,
        filename: String,
        rating: Int,
        isMissing: Bool = false,
        captureDate: Date?,
        fileTimestamp: Date?,
        importedAt: Date?,
        catalogIndex: Int
    ) {
        self.id = id
        self.filename = filename
        self.rating = rating
        self.isMissing = isMissing
        self.captureDate = captureDate
        self.fileTimestamp = fileTimestamp
        self.importedAt = importedAt
        self.catalogIndex = catalogIndex
    }

    public var effectiveCaptureDate: Date {
        captureDate ?? fileTimestamp ?? .distantPast
    }
}

public enum PhotoSortEngine {
    public static func sort<Item>(
        _ items: [Item],
        option: PhotoSortOption,
        direction: SortDirection,
        key: (Item, Int) -> PhotoSortKey
    ) -> [Item] {
        guard items.count > 1 else { return items }
        let keyed = items.enumerated().map { index, item in
            (item: item, key: key(item, index))
        }
        let sorted = keyed.sorted { lhs, rhs in
            let order = compareAscending(lhs.key, rhs.key, option: option)
            switch direction {
            case .ascending:
                return order == .orderedAscending
            case .descending:
                return order == .orderedDescending
            }
        }
        return sorted.map(\.item)
    }

    /// Unified filter & sort pipeline:
    /// 1) Availability (`All` / `Available` / `Missing`)
    /// 2) Rating (`>=` / `=` when `minimumRating > 0`)
    /// 3) Sort (`Date` / `Imported` with `ascending` / `descending`)
    public static func filterAndSort<Item>(
        _ items: [Item],
        availability: MediaAvailabilityFilter,
        minimumRating: Int,
        ratingComparison: RatingComparisonMode,
        sortOption: PhotoSortOption,
        sortDirection: SortDirection,
        key: (Item, Int) -> PhotoSortKey
    ) -> [Item] {
        let filteredWithKeys = items.enumerated().compactMap { index, item -> (item: Item, key: PhotoSortKey)? in
            let itemKey = key(item, index)
            guard availability.matches(isMissing: itemKey.isMissing) else { return nil }
            guard ratingComparison.matches(rating: itemKey.rating, threshold: minimumRating) else { return nil }
            return (item, itemKey)
        }
        guard filteredWithKeys.count > 1 else {
            return filteredWithKeys.map(\.item)
        }
        let sorted = filteredWithKeys.sorted { lhs, rhs in
            let order = compareAscending(lhs.key, rhs.key, option: sortOption)
            switch sortDirection {
            case .ascending:
                return order == .orderedAscending
            case .descending:
                return order == .orderedDescending
            }
        }
        return sorted.map(\.item)
    }

    private static func compareAscending(
        _ lhs: PhotoSortKey,
        _ rhs: PhotoSortKey,
        option: PhotoSortOption
    ) -> ComparisonResult {
        switch option {
        case .date:
            let dateOrder = compareDates(lhs.effectiveCaptureDate, rhs.effectiveCaptureDate)
            if dateOrder != .orderedSame { return dateOrder }
            let nameOrder = lhs.filename.localizedStandardCompare(rhs.filename)
            if nameOrder != .orderedSame { return nameOrder }
            let indexOrder = compareInts(lhs.catalogIndex, rhs.catalogIndex)
            if indexOrder != .orderedSame { return indexOrder }
            return lhs.id.uuidString.compare(rhs.id.uuidString)

        case .imported:
            let lhsImported = lhs.importedAt ?? .distantPast
            let rhsImported = rhs.importedAt ?? .distantPast
            let importOrder = compareDates(lhsImported, rhsImported)
            if importOrder != .orderedSame { return importOrder }
            let indexOrder = compareInts(lhs.catalogIndex, rhs.catalogIndex)
            if indexOrder != .orderedSame { return indexOrder }
            let nameOrder = lhs.filename.localizedStandardCompare(rhs.filename)
            if nameOrder != .orderedSame { return nameOrder }
            return lhs.id.uuidString.compare(rhs.id.uuidString)
        }
    }

    private static func compareDates(_ lhs: Date, _ rhs: Date) -> ComparisonResult {
        if lhs < rhs { return .orderedAscending }
        if lhs > rhs { return .orderedDescending }
        return .orderedSame
    }

    private static func compareInts(_ lhs: Int, _ rhs: Int) -> ComparisonResult {
        if lhs < rhs { return .orderedAscending }
        if lhs > rhs { return .orderedDescending }
        return .orderedSame
    }

    /// Reads file creation/modification timestamp for Date sorting fallback.
    /// Call off `@MainActor` to keep UI responsive.
    public static func probeFileTimestamp(at url: URL) -> Date? {
        let values = try? url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
        return values?.creationDate ?? values?.contentModificationDate
    }
}
