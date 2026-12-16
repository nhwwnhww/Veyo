import Foundation

public enum PhotoSortOption: String, Codable, CaseIterable, Identifiable, Sendable {
    case date
    case rating
    case imported

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .date: "Date"
        case .rating: "Rating"
        case .imported: "Imported"
        }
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

public struct PhotoSortKey: Sendable {
    public let id: UUID
    public let filename: String
    public let rating: Int
    public let captureDate: Date?
    public let fileTimestamp: Date?
    public let importedAt: Date?
    public let catalogIndex: Int

    public init(
        id: UUID,
        filename: String,
        rating: Int,
        captureDate: Date?,
        fileTimestamp: Date?,
        importedAt: Date?,
        catalogIndex: Int
    ) {
        self.id = id
        self.filename = filename
        self.rating = rating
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

        case .rating:
            let ratingOrder = compareInts(lhs.rating, rhs.rating)
            if ratingOrder != .orderedSame { return ratingOrder }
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
