import Foundation

/// Lightweight JSON persistence for user-created photo presets synced with Veyo Mobile.
/// Stores entries under `Application Support/<BrandIdentity.presetStorageFolderName>/PhotoPresets/user_photo_presets.json`.
public enum UserPhotoPresetStore {
    public struct MergeResult: Equatable, Sendable {
        public let merged: [LANSyncPhotoPreset]
        public let addedCount: Int
        public let updatedCount: Int

        public init(merged: [LANSyncPhotoPreset], addedCount: Int, updatedCount: Int) {
            self.merged = merged
            self.addedCount = addedCount
            self.updatedCount = updatedCount
        }
    }

    public static func defaultFileURL() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport
            .appendingPathComponent(BrandIdentity.presetStorageFolderName, isDirectory: true)
            .appendingPathComponent("PhotoPresets", isDirectory: true)
            .appendingPathComponent("user_photo_presets.json", isDirectory: false)
    }

    public static func load(from fileURL: URL = defaultFileURL()) -> [LANSyncPhotoPreset] {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? LANSyncFramer.makeDecoder().decode([LANSyncPhotoPreset].self, from: data) else {
            return []
        }
        return sortDeterministically(decoded)
    }

    public static func save(_ presets: [LANSyncPhotoPreset], to fileURL: URL = defaultFileURL()) throws {
        let directory = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = LANSyncFramer.makeEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(sortDeterministically(presets))
        try data.write(to: fileURL, options: .atomic)
    }

    /// Merges remote presets into local presets using `id` + newer `updatedAt` wins.
    public static func merge(local: [LANSyncPhotoPreset], remote: [LANSyncPhotoPreset]) -> MergeResult {
        var byID: [String: LANSyncPhotoPreset] = [:]
        byID.reserveCapacity(local.count + remote.count)

        for preset in local {
            if let existing = byID[preset.id] {
                if preset.updatedAt > existing.updatedAt {
                    byID[preset.id] = preset
                }
            } else {
                byID[preset.id] = preset
            }
        }

        var addedCount = 0
        var updatedCount = 0

        for incoming in remote {
            if let existing = byID[incoming.id] {
                if incoming.updatedAt > existing.updatedAt {
                    byID[incoming.id] = incoming
                    updatedCount += 1
                }
            } else {
                byID[incoming.id] = incoming
                addedCount += 1
            }
        }

        return MergeResult(
            merged: sortDeterministically(Array(byID.values)),
            addedCount: addedCount,
            updatedCount: updatedCount
        )
    }

    public static func mergeAndSave(
        remote: [LANSyncPhotoPreset],
        at fileURL: URL = defaultFileURL()
    ) throws -> MergeResult {
        let local = load(from: fileURL)
        let result = merge(local: local, remote: remote)
        let shouldWrite = result.addedCount > 0
            || result.updatedCount > 0
            || (!result.merged.isEmpty && !FileManager.default.fileExists(atPath: fileURL.path))
        if shouldWrite {
            try save(result.merged, to: fileURL)
        }
        return result
    }

    // MARK: - Conversions with HandoffPhotoGrade / Preset / EditSettings

    public static func toEditSettings(_ grade: HandoffPhotoGrade, base: EditSettings = .default) -> EditSettings {
        VeyoHandoffMapper.applyPhotoGrade(grade, to: base)
    }

    public static func toHandoffPhotoGrade(_ settings: EditSettings) -> HandoffPhotoGrade {
        VeyoHandoffMapper.makePhotoGrade(from: settings)
    }

    public static func toPreset(_ syncPreset: LANSyncPhotoPreset) -> Preset {
        Preset(
            id: syncPreset.id,
            name: syncPreset.name,
            category: syncPreset.category,
            settings: toEditSettings(syncPreset.grade)
        )
    }

    public static func fromPreset(_ preset: Preset, updatedAt: Date = Date()) -> LANSyncPhotoPreset {
        LANSyncPhotoPreset(
            id: preset.id,
            name: preset.name,
            category: preset.category,
            updatedAt: updatedAt,
            grade: toHandoffPhotoGrade(preset.settings)
        )
    }

    private static func sortDeterministically(_ presets: [LANSyncPhotoPreset]) -> [LANSyncPhotoPreset] {
        presets.sorted { lhs, rhs in
            if lhs.updatedAt != rhs.updatedAt {
                return lhs.updatedAt > rhs.updatedAt
            }
            let nameOrder = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
            if nameOrder != .orderedSame {
                return nameOrder == .orderedAscending
            }
            return lhs.id < rhs.id
        }
    }
}
