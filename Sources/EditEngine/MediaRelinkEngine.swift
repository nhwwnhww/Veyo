import Foundation

/// Lightweight snapshot of a cataloged photo or video record passed to background relink/revalidation helpers.
public struct MissingMediaDescriptor: Sendable, Equatable {
    public let id: UUID
    public let originalPath: String
    public let filename: String
    public let bookmarkData: Data?
    public let fileSizeBytes: Int64?

    public init(
        id: UUID,
        originalPath: String,
        filename: String,
        bookmarkData: Data?,
        fileSizeBytes: Int64?
    ) {
        self.id = id
        self.originalPath = originalPath
        self.filename = filename
        self.bookmarkData = bookmarkData
        self.fileSizeBytes = fileSizeBytes
    }
}

/// Outcome for a single catalog item that re-appeared online after volume mount or bookmark resolution.
public struct RecoveredMediaRecord: @unchecked Sendable {
    public let id: UUID
    public let url: URL
    public let bookmarkData: Data?
    public let securityScopedURL: URL?
    public let fileSizeBytes: Int64?
    public let bookmarkRefreshed: Bool

    public init(
        id: UUID,
        url: URL,
        bookmarkData: Data?,
        securityScopedURL: URL?,
        fileSizeBytes: Int64?,
        bookmarkRefreshed: Bool
    ) {
        self.id = id
        self.url = url
        self.bookmarkData = bookmarkData
        self.securityScopedURL = securityScopedURL
        self.fileSizeBytes = fileSizeBytes
        self.bookmarkRefreshed = bookmarkRefreshed
    }
}

/// Aggregate result returned by `MediaRelinkEngine.revalidateMissingItems`.
public struct RevalidationResult: @unchecked Sendable {
    public let recovered: [RecoveredMediaRecord]
    public let stillMissingIDs: [UUID]
    public let staleBookmarkRefreshedCount: Int

    public init(
        recovered: [RecoveredMediaRecord],
        stillMissingIDs: [UUID],
        staleBookmarkRefreshedCount: Int
    ) {
        self.recovered = recovered
        self.stillMissingIDs = stillMissingIDs
        self.staleBookmarkRefreshedCount = staleBookmarkRefreshedCount
    }

    /// Stops any acquired security-scoped resources if the caller discards the result (e.g. due to cancellation).
    public func releaseSecurityScopedResources() {
        for record in recovered {
            record.securityScopedURL?.stopAccessingSecurityScopedResource()
        }
    }
}

/// Outcome for a single missing item matched during recursive directory scanning.
public struct RelinkMatch: @unchecked Sendable {
    public let id: UUID
    public let matchedURL: URL
    public let bookmarkData: Data?
    public let securityScopedURL: URL?
    public let fileSizeBytes: Int64?
    public let disambiguationReason: String

    public init(
        id: UUID,
        matchedURL: URL,
        bookmarkData: Data?,
        securityScopedURL: URL?,
        fileSizeBytes: Int64?,
        disambiguationReason: String
    ) {
        self.id = id
        self.matchedURL = matchedURL
        self.bookmarkData = bookmarkData
        self.securityScopedURL = securityScopedURL
        self.fileSizeBytes = fileSizeBytes
        self.disambiguationReason = disambiguationReason
    }
}

/// Aggregate result returned by `MediaRelinkEngine.relinkMissingItems`.
public struct RelinkBatchResult: @unchecked Sendable {
    public let matches: [RelinkMatch]
    public let unmatchedIDs: [UUID]
    public let scannedFileCount: Int
    public let ambiguousLogEntries: [String]

    public init(
        matches: [RelinkMatch],
        unmatchedIDs: [UUID],
        scannedFileCount: Int,
        ambiguousLogEntries: [String]
    ) {
        self.matches = matches
        self.unmatchedIDs = unmatchedIDs
        self.scannedFileCount = scannedFileCount
        self.ambiguousLogEntries = ambiguousLogEntries
    }

    /// Stops any acquired security-scoped resources if the caller discards the result (e.g. due to cancellation).
    public func releaseSecurityScopedResources() {
        for match in matches {
            match.securityScopedURL?.stopAccessingSecurityScopedResource()
        }
    }
}

/// Pure Foundation engine for background volume revalidation and batch folder/drive media relinking.
public enum MediaRelinkEngine {
    public static let skippedDirectoryNames: Set<String> = [
        ".trash",
        ".trashes",
        ".spotlight-v100",
        ".fseventsd",
        ".temporaryitems",
        ".git",
        "node_modules",
        "__pycache__",
        "deriveddata",
        ".build",
        "cache",
        "sidecars"
    ]

    private struct CandidateFile {
        let url: URL
        let fileSizeBytes: Int64?
        let reversedParentComponentsLower: [String]
    }

    private struct IndexedCatalogScan {
        let candidatesByLowerName: [String: [CandidateFile]]
        let scannedFileCount: Int
    }

    public static func fileSize(at url: URL) -> Int64? {
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey]),
              let size = values.fileSize else {
            return nil
        }
        return Int64(size)
    }

    /// Checks missing descriptors against saved bookmarks (refreshing stale bookmarks) and original paths.
    public static func revalidateMissingItems(
        _ descriptors: [MissingMediaDescriptor],
        fileManager: FileManager = .default
    ) -> RevalidationResult {
        var recovered: [RecoveredMediaRecord] = []
        var stillMissingIDs: [UUID] = []
        var staleRefreshed = 0

        for descriptor in descriptors {
            var matched = false

            if let bookmark = descriptor.bookmarkData,
               let resolved = CatalogStore.resolveBookmark(bookmark) {
                var scopedURL: URL?
                if resolved.isSecurityScoped && resolved.url.startAccessingSecurityScopedResource() {
                    scopedURL = resolved.url
                }
                let resolvedStd = resolved.url.standardizedFileURL
                if fileManager.fileExists(atPath: resolvedStd.path) {
                    var nextBookmark = bookmark
                    var didRefresh = false
                    if resolved.isStale, let refreshed = CatalogStore.createBookmark(for: resolvedStd) {
                        nextBookmark = refreshed
                        didRefresh = true
                        staleRefreshed += 1
                    }
                    let size = fileSize(at: resolvedStd) ?? descriptor.fileSizeBytes
                    recovered.append(
                        RecoveredMediaRecord(
                            id: descriptor.id,
                            url: resolvedStd,
                            bookmarkData: nextBookmark,
                            securityScopedURL: scopedURL,
                            fileSizeBytes: size,
                            bookmarkRefreshed: didRefresh
                        )
                    )
                    matched = true
                } else {
                    scopedURL?.stopAccessingSecurityScopedResource()
                }
            }

            if matched {
                continue
            }

            let fallbackURL = URL(fileURLWithPath: descriptor.originalPath).standardizedFileURL
            if fileManager.fileExists(atPath: fallbackURL.path) {
                let newBookmark = CatalogStore.createBookmark(for: fallbackURL)
                var scopedURL: URL?
                if let newBookmark,
                   let resolvedNew = CatalogStore.resolveBookmark(newBookmark),
                   resolvedNew.isSecurityScoped,
                   resolvedNew.url.startAccessingSecurityScopedResource() {
                    scopedURL = resolvedNew.url
                }
                let size = fileSize(at: fallbackURL) ?? descriptor.fileSizeBytes
                recovered.append(
                    RecoveredMediaRecord(
                        id: descriptor.id,
                        url: fallbackURL,
                        bookmarkData: newBookmark ?? descriptor.bookmarkData,
                        securityScopedURL: scopedURL,
                        fileSizeBytes: size,
                        bookmarkRefreshed: (newBookmark != nil)
                    )
                )
            } else {
                stillMissingIDs.append(descriptor.id)
            }
        }

        return RevalidationResult(
            recovered: recovered,
            stillMissingIDs: stillMissingIDs,
            staleBookmarkRefreshedCount: staleRefreshed
        )
    }

    /// Returns IDs of currently online items whose files no longer exist on disk (e.g. after unmount).
    public static func revalidateOnlineItems(
        _ descriptors: [MissingMediaDescriptor],
        fileManager: FileManager = .default
    ) -> [UUID] {
        var offlineIDs: [UUID] = []
        for descriptor in descriptors {
            let stdPath = URL(fileURLWithPath: descriptor.originalPath).standardizedFileURL.path
            if !fileManager.fileExists(atPath: stdPath) {
                offlineIDs.append(descriptor.id)
            }
        }
        return offlineIDs
    }

    /// Recursively scans `searchRootURL` to batch-match missing media descriptors using filename,
    /// byte size, and parent-directory suffix disambiguation.
    public static func relinkMissingItems(
        _ descriptors: [MissingMediaDescriptor],
        in searchRootURL: URL,
        allowedExtensions: Set<String>? = nil,
        excludedExistingPaths: Set<String> = [],
        fileManager: FileManager = .default
    ) -> RelinkBatchResult {
        guard !descriptors.isEmpty else {
            return RelinkBatchResult(matches: [], unmatchedIDs: [], scannedFileCount: 0, ambiguousLogEntries: [])
        }

        let rootScoped = searchRootURL.startAccessingSecurityScopedResource()
        defer {
            if rootScoped {
                searchRootURL.stopAccessingSecurityScopedResource()
            }
        }

        let targetNames = Set(descriptors.map { $0.filename.lowercased() })
        let normalizedExtensions = allowedExtensions.map { Set($0.map { $0.lowercased() }) }
        let scan = indexDirectory(
            searchRootURL,
            targetNames: targetNames,
            allowedExtensions: normalizedExtensions,
            excludedExistingPaths: excludedExistingPaths,
            fileManager: fileManager
        )

        // Process descriptors with known size first so size-exact claims take precedence on shared filenames.
        let orderedIndices = descriptors.indices.sorted { lhs, rhs in
            let leftHasSize = descriptors[lhs].fileSizeBytes != nil
            let rightHasSize = descriptors[rhs].fileSizeBytes != nil
            if leftHasSize != rightHasSize {
                return leftHasSize
            }
            return lhs < rhs
        }

        var matchByIndex: [Int: RelinkMatch] = [:]
        var unmatchedByIndex: [Int: UUID] = [:]
        var claimedPaths = Set<String>()
        var ambiguousLogs: [String] = []

        for idx in orderedIndices {
            let descriptor = descriptors[idx]
            let key = descriptor.filename.lowercased()
            let allCandidates = scan.candidatesByLowerName[key] ?? []
            let unclaimedCandidates = allCandidates.filter { !claimedPaths.contains($0.url.path) }
            let pool = unclaimedCandidates.isEmpty ? allCandidates : unclaimedCandidates

            guard !pool.isEmpty else {
                unmatchedByIndex[idx] = descriptor.id
                continue
            }

            let selection = selectBestCandidate(
                for: descriptor,
                from: pool,
                ambiguousLogs: &ambiguousLogs
            )

            let chosenURL = selection.candidate.url
            claimedPaths.insert(chosenURL.path)

            let newBookmark = CatalogStore.createBookmark(for: chosenURL)
            var scopedURL: URL?
            if let newBookmark,
               let resolvedNew = CatalogStore.resolveBookmark(newBookmark),
               resolvedNew.isSecurityScoped,
               resolvedNew.url.startAccessingSecurityScopedResource() {
                scopedURL = resolvedNew.url
            }

            matchByIndex[idx] = RelinkMatch(
                id: descriptor.id,
                matchedURL: chosenURL,
                bookmarkData: newBookmark ?? descriptor.bookmarkData,
                securityScopedURL: scopedURL,
                fileSizeBytes: selection.candidate.fileSizeBytes ?? descriptor.fileSizeBytes,
                disambiguationReason: selection.reason
            )
        }

        var orderedMatches: [RelinkMatch] = []
        var orderedUnmatched: [UUID] = []
        for idx in descriptors.indices {
            if let match = matchByIndex[idx] {
                orderedMatches.append(match)
            } else if let missingID = unmatchedByIndex[idx] {
                orderedUnmatched.append(missingID)
            }
        }

        return RelinkBatchResult(
            matches: orderedMatches,
            unmatchedIDs: orderedUnmatched,
            scannedFileCount: scan.scannedFileCount,
            ambiguousLogEntries: ambiguousLogs
        )
    }

    /// Applies matched paths and refreshed bookmarks directly to a `CatalogDocument` while preserving
    /// all edits, AI mask metadata, ratings, flags, video grades, and trim ranges.
    @discardableResult
    public static func applyRelinkMatches(_ matches: [RelinkMatch], to catalog: inout CatalogDocument) -> Int {
        guard !matches.isEmpty else { return 0 }
        let matchByID = Dictionary(uniqueKeysWithValues: matches.map { ($0.id, $0) })
        var updatedCount = 0

        for idx in catalog.photos.indices {
            let photoID = catalog.photos[idx].id
            guard let match = matchByID[photoID] else { continue }
            catalog.photos[idx].originalPath = match.matchedURL.standardizedFileURL.path
            catalog.photos[idx].filename = match.matchedURL.lastPathComponent
            if let bookmark = match.bookmarkData {
                catalog.photos[idx].bookmarkData = bookmark
            }
            if let size = match.fileSizeBytes {
                catalog.photos[idx].fileSizeBytes = size
            }
            updatedCount += 1
        }

        for idx in catalog.videos.indices {
            let videoID = catalog.videos[idx].id
            guard let match = matchByID[videoID] else { continue }
            catalog.videos[idx].originalPath = match.matchedURL.standardizedFileURL.path
            catalog.videos[idx].filename = match.matchedURL.lastPathComponent
            if let bookmark = match.bookmarkData {
                catalog.videos[idx].bookmarkData = bookmark
            }
            if let size = match.fileSizeBytes, catalog.videos[idx].metadata != nil {
                catalog.videos[idx].metadata?.fileSizeBytes = size
            }
            updatedCount += 1
        }

        return updatedCount
    }

    // MARK: - Private Directory Indexing & Disambiguation

    private static func indexDirectory(
        _ rootURL: URL,
        targetNames: Set<String>,
        allowedExtensions: Set<String>?,
        excludedExistingPaths: Set<String>,
        fileManager: FileManager
    ) -> IndexedCatalogScan {
        var candidatesByName: [String: [CandidateFile]] = [:]
        var scannedCount = 0

        let resourceKeys: [URLResourceKey] = [
            .isRegularFileKey,
            .isDirectoryKey,
            .isHiddenKey,
            .fileSizeKey
        ]

        guard let enumerator = fileManager.enumerator(
            at: rootURL,
            includingPropertiesForKeys: resourceKeys,
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else {
            return IndexedCatalogScan(candidatesByLowerName: [:], scannedFileCount: 0)
        }

        for case let fileURL as URL in enumerator {
            let name = fileURL.lastPathComponent
            let nameLower = name.lowercased()
            let values = try? fileURL.resourceValues(forKeys: Set(resourceKeys))

            if values?.isDirectory == true {
                if nameLower.hasPrefix(".")
                    || values?.isHidden == true
                    || skippedDirectoryNames.contains(nameLower) {
                    enumerator.skipDescendants()
                }
                continue
            }

            if nameLower.hasPrefix(".") || values?.isHidden == true {
                continue
            }

            guard values?.isRegularFile != false else { continue }
            scannedCount += 1

            guard targetNames.contains(nameLower) else { continue }
            if let allowedExtensions,
               !allowedExtensions.contains(fileURL.pathExtension.lowercased()) {
                continue
            }

            let standardized = fileURL.standardizedFileURL
            if excludedExistingPaths.contains(standardized.path) {
                continue
            }

            let size = values?.fileSize.map(Int64.init)
            let parentReversed = reversedParentComponentsLower(for: standardized)
            let candidate = CandidateFile(
                url: standardized,
                fileSizeBytes: size,
                reversedParentComponentsLower: parentReversed
            )
            candidatesByName[nameLower, default: []].append(candidate)
        }

        return IndexedCatalogScan(
            candidatesByLowerName: candidatesByName,
            scannedFileCount: scannedCount
        )
    }

    private static func selectBestCandidate(
        for descriptor: MissingMediaDescriptor,
        from pool: [CandidateFile],
        ambiguousLogs: inout [String]
    ) -> (candidate: CandidateFile, reason: String) {
        if pool.count == 1 {
            return (pool[0], "uniqueFilename")
        }

        let expectedParents = reversedParentComponentsLower(
            for: URL(fileURLWithPath: descriptor.originalPath).standardizedFileURL
        )

        struct ScoredCandidate {
            let candidate: CandidateFile
            let sizeMatches: Bool
            let suffixDepth: Int
        }

        let scored = pool.map { candidate in
            let sizeMatches: Bool = if let expectedSize = descriptor.fileSizeBytes,
                                       let actualSize = candidate.fileSizeBytes {
                expectedSize == actualSize
            } else {
                false
            }
            let depth = commonPrefixCount(expectedParents, candidate.reversedParentComponentsLower)
            return ScoredCandidate(
                candidate: candidate,
                sizeMatches: sizeMatches,
                suffixDepth: depth
            )
        }

        let sizeMatched = scored.filter(\.sizeMatches)
        if sizeMatched.count == 1 {
            return (sizeMatched[0].candidate, "fileSize")
        }

        if sizeMatched.count > 1 {
            let maxDepth = sizeMatched.map(\.suffixDepth).max() ?? 0
            let best = sizeMatched.filter { $0.suffixDepth == maxDepth }
            if best.count == 1 && maxDepth > 0 {
                return (best[0].candidate, "fileSizeAndParentSuffix")
            }
            let sorted = best.sorted { $0.candidate.url.path < $1.candidate.url.path }
            let chosen = sorted[0].candidate
            let note = "Ambiguous fileSize relink for \(descriptor.filename): chose \(chosen.url.path) among \(best.count) matching candidates"
            NSLog("%@", note)
            ambiguousLogs.append(note)
            return (chosen, "fileSizeAmbiguousFallback")
        }

        let maxDepth = scored.map(\.suffixDepth).max() ?? 0
        let deepestMatches = scored.filter { $0.suffixDepth == maxDepth }
        if deepestMatches.count == 1 && maxDepth > 0 {
            return (deepestMatches[0].candidate, "parentSuffix")
        }

        // Fall back deterministically to deepest path (component count desc, then path lexical asc).
        let sorted = deepestMatches.sorted { lhs, rhs in
            let leftDepth = lhs.candidate.url.pathComponents.count
            let rightDepth = rhs.candidate.url.pathComponents.count
            if leftDepth != rightDepth {
                return leftDepth > rightDepth
            }
            return lhs.candidate.url.path < rhs.candidate.url.path
        }
        let chosen = sorted[0].candidate
        let note = "Ambiguous filename relink for \(descriptor.filename): chose \(chosen.url.path) among \(pool.count) candidates"
        NSLog("%@", note)
        ambiguousLogs.append(note)
        return (chosen, "deepestPathFallback")
    }

    private static func reversedParentComponentsLower(for fileURL: URL) -> [String] {
        let components = fileURL.deletingLastPathComponent().pathComponents
        return components.reversed().compactMap { component in
            guard component != "/" else { return nil }
            return component.lowercased()
        }
    }

    private static func commonPrefixCount(_ lhs: [String], _ rhs: [String]) -> Int {
        var count = 0
        for (a, b) in zip(lhs, rhs) {
            if a == b {
                count += 1
            } else {
                break
            }
        }
        return count
    }
}
