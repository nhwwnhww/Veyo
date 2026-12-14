import Foundation

/// User-visible brand strings and data-folder naming rules.
///
/// Internal package/target/executable names, bundle identifier, `.rawlab.json` sidecar suffix,
/// and `~/Library/Application Support/Moving/VideoPresets/` intentionally keep legacy spellings
/// so existing installs, presets, and catalogs stay 100% compatible.
/// Workspace UserDefaults read `"Moving.*"` keys first and fall back seamlessly to `"RawLab.*"` keys.
public enum BrandIdentity {
    public static let displayName = "Veyo"
    public static let chineseDisplayName = "微影"
    public static let legacyDisplayName = "RawLab"
    public static let defaultDataFolderName = "Veyo Data"
    public static let legacyDataFolderNames: [String] = ["Moving Data", "RawLab Data"]
    public static let presetStorageFolderName = "Moving"
    public static let workspacePathDefaultsKey = "Moving.workspaceDirectoryPath"
    public static let workspaceBookmarkDefaultsKey = "Moving.workspaceDirectoryBookmark"
    public static let legacyWorkspacePathDefaultsKey = "RawLab.workspaceDirectoryPath"
    public static let legacyWorkspaceBookmarkDefaultsKey = "RawLab.workspaceDirectoryBookmark"

    /// Data folder a "create new workspace" flow should target inside `parent`.
    ///
    /// Prefers an existing `Veyo Data` catalog, then existing legacy `Moving Data` / `RawLab Data`
    /// catalogs (so upgrading users reopen their library seamlessly), and otherwise `Veyo Data`.
    public static func preferredDataFolder(in parent: URL, fileManager: FileManager = .default) -> URL {
        let current = parent.appendingPathComponent(defaultDataFolderName, isDirectory: true)
        if isRecognizedDataFolder(current, fileManager: fileManager) {
            return current
        }
        for legacyName in legacyDataFolderNames {
            let legacy = parent.appendingPathComponent(legacyName, isDirectory: true)
            if isRecognizedDataFolder(legacy, fileManager: fileManager) {
                return legacy
            }
        }
        return current
    }

    /// A data folder is recognized when it already contains a catalog index.
    public static func isRecognizedDataFolder(_ url: URL, fileManager: FileManager = .default) -> Bool {
        fileManager.fileExists(atPath: CatalogStore.catalogURL(in: url).path)
    }
}
