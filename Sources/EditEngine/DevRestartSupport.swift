import Foundation

/// Locates the local Veyo source checkout for developer Rebuild & Restart.
public struct DevSourceRepository: Equatable, Sendable {
    public let rootDirectory: URL
    public let buildScriptURL: URL

    public init(rootDirectory: URL, buildScriptURL: URL) {
        self.rootDirectory = rootDirectory
        self.buildScriptURL = buildScriptURL
    }
}

public enum DevSourceRootLocator {
    public static let infoPlistKey = "VeyoDevSourceRoot"
    public static let environmentKey = "VEYO_DEV_SOURCE_ROOT"

    /// Resolves the local source checkout directory if and only if it exists on disk and contains `build_app.sh`.
    /// Returns `nil` in distributed Release DMG bundles where neither `VeyoDevSourceRoot` nor a valid local repo exists.
    public static func locate(
        infoDictionary: [String: Any]? = Bundle.main.infoDictionary,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        sourceFilePath: String = #filePath,
        fileManager: FileManager = .default
    ) -> DevSourceRepository? {
        if let rawPlistRoot = infoDictionary?[infoPlistKey] as? String {
            if let repo = validatedRepository(atPath: rawPlistRoot, fileManager: fileManager) {
                return repo
            }
            // If an explicit Info.plist path was injected but is missing on disk (e.g., user ran a quick build on another machine),
            // do not silently fall back to unrelated paths unless environment overrides.
            if let envRoot = environment[environmentKey],
               let repo = validatedRepository(atPath: envRoot, fileManager: fileManager) {
                return repo
            }
            return nil
        }

        if let envRoot = environment[environmentKey],
           let repo = validatedRepository(atPath: envRoot, fileManager: fileManager) {
            return repo
        }

        // Fallback for `swift run` or Xcode local debug runs where #filePath still points into the live source checkout.
        let fileURL = URL(fileURLWithPath: sourceFilePath).standardizedFileURL
        var candidate = fileURL.deletingLastPathComponent()
        while candidate.path != "/" {
            let packageManifest = candidate.appendingPathComponent("Package.swift")
            if fileManager.fileExists(atPath: packageManifest.path),
               let repo = validatedRepository(atPath: candidate.path, fileManager: fileManager) {
                return repo
            }
            let parent = candidate.deletingLastPathComponent()
            if parent.path == candidate.path {
                break
            }
            candidate = parent
        }

        return nil
    }

    public static func validatedRepository(
        atPath rawPath: String,
        fileManager: FileManager = .default
    ) -> DevSourceRepository? {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let rootURL = URL(fileURLWithPath: trimmed).standardizedFileURL
        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: rootURL.path, isDirectory: &isDir), isDir.boolValue else {
            return nil
        }

        let candidates = [
            rootURL.appendingPathComponent("scripts/build_app.sh"),
            rootURL.appendingPathComponent("build_app.sh"),
        ]
        for scriptURL in candidates {
            var scriptIsDir: ObjCBool = false
            if fileManager.fileExists(atPath: scriptURL.path, isDirectory: &scriptIsDir), !scriptIsDir.boolValue {
                return DevSourceRepository(rootDirectory: rootURL, buildScriptURL: scriptURL.standardizedFileURL)
            }
        }
        return nil
    }
}

/// One-shot UI session context persisted immediately before quitting for a developer rebuild & restart.
public struct DevRestartSessionState: Codable, Equatable, Sendable {
    public var mediaMode: MediaMode
    public var activeModuleRawValue: String
    public var videoDevelopTab: VideoDevelopTab?
    public var workspaceDirectoryPath: String?
    public var activePhotoID: UUID?
    public var selectedPhotoIDs: [UUID]
    public var activeVideoID: UUID?
    public var selectedVideoIDs: [UUID]
    public var createdAt: Date

    public init(
        mediaMode: MediaMode,
        activeModuleRawValue: String,
        videoDevelopTab: VideoDevelopTab? = nil,
        workspaceDirectoryPath: String? = nil,
        activePhotoID: UUID? = nil,
        selectedPhotoIDs: [UUID] = [],
        activeVideoID: UUID? = nil,
        selectedVideoIDs: [UUID] = [],
        createdAt: Date = Date()
    ) {
        self.mediaMode = mediaMode
        self.activeModuleRawValue = activeModuleRawValue
        self.videoDevelopTab = videoDevelopTab
        self.workspaceDirectoryPath = workspaceDirectoryPath
        self.activePhotoID = activePhotoID
        self.selectedPhotoIDs = selectedPhotoIDs
        self.activeVideoID = activeVideoID
        self.selectedVideoIDs = selectedVideoIDs
        self.createdAt = createdAt
    }
}

public enum DevRestartSessionStore {
    public static let defaultsKey = "Veyo.devRestartPendingSession"
    public static let defaultMaxAge: TimeInterval = 300

    public static func save(_ state: DevRestartSessionState, to defaults: UserDefaults = .standard) {
        let encoder = JSONEncoder()
        guard let data = try? encoder.encode(state) else { return }
        defaults.set(data, forKey: defaultsKey)
        defaults.synchronize()
    }

    /// Reads and immediately clears the one-shot restart session state.
    public static func consume(
        from defaults: UserDefaults = .standard,
        now: Date = Date(),
        maxAge: TimeInterval = defaultMaxAge
    ) -> DevRestartSessionState? {
        guard let data = defaults.data(forKey: defaultsKey) else {
            return nil
        }
        defaults.removeObject(forKey: defaultsKey)
        defaults.synchronize()

        let decoder = JSONDecoder()
        guard let state = try? decoder.decode(DevRestartSessionState.self, from: data) else {
            return nil
        }
        let age = now.timeIntervalSince(state.createdAt)
        guard age <= maxAge, age >= -60 else {
            return nil
        }
        return state
    }

    public static func clear(from defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: defaultsKey)
        defaults.synchronize()
    }
}

/// Helpers and POSIX `/bin/sh` relay script for safely replacing the running `.app` bundle after exit.
public enum DevRestartRelayScript {
    public static func makeStagingDirectory(fileManager: FileManager = .default) throws -> URL {
        let dir = fileManager.temporaryDirectory
            .appendingPathComponent("veyo-dev-restart-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    public static func cleanupDirectory(_ url: URL, fileManager: FileManager = .default) {
        try? fileManager.removeItem(at: url)
    }

    public static func resolveTargetAppPath(bundlePath: String) -> String? {
        let trimmed = bundlePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let standardized = URL(fileURLWithPath: trimmed).standardizedFileURL.path
        guard standardized.hasSuffix(".app") else { return nil }
        return standardized
    }

    public static func tailErrorExcerpt(from fullLog: String, maxLines: Int = 80) -> String {
        let normalized = fullLog.replacingOccurrences(of: "\r\n", with: "\n")
        let lines = normalized.split(separator: "\n", omittingEmptySubsequences: false)
        guard lines.count > maxLines else {
            return normalized.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let tail = lines.suffix(maxLines).joined(separator: "\n")
        return "... (\(lines.count - maxLines) earlier lines omitted)\n" + tail.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Generates the detached `/bin/sh` script receiving:
    /// `$1` = OLD_PID, `$2` = STAGING_APP, `$3` = TARGET_APP (empty if non-.app launch), `$4` = STAGING_ROOT.
    public static func scriptBody() -> String {
        """
        #!/bin/sh
        OLD_PID="$1"
        STAGING_APP="$2"
        TARGET_APP="$3"
        STAGING_ROOT="$4"

        # Wait up to 5 seconds (50 * 0.1s) for old process to terminate cleanly.
        ATTEMPTS=0
        while kill -0 "$OLD_PID" 2>/dev/null; do
            ATTEMPTS=$((ATTEMPTS + 1))
            if [ "$ATTEMPTS" -ge 50 ]; then
                break
            fi
            sleep 0.1
        done

        sleep 0.2

        LAUNCH_APP="$STAGING_APP"
        REPLACED_TARGET=0

        if [ -n "$TARGET_APP" ] && [ "$STAGING_APP" != "$TARGET_APP" ]; then
            case "$TARGET_APP" in
                *.app)
                    TARGET_PARENT=$(dirname "$TARGET_APP")
                    if [ -w "$TARGET_PARENT" ]; then
                        BACKUP_APP="${TARGET_PARENT}/.veyo-restart-backup-$$.app"
                        HAD_EXISTING=0
                        if [ -e "$TARGET_APP" ]; then
                            HAD_EXISTING=1
                            if ! mv "$TARGET_APP" "$BACKUP_APP" 2>/dev/null; then
                                BACKUP_APP=""
                            fi
                        fi

                        if [ "$HAD_EXISTING" -eq 0 ] || [ -n "$BACKUP_APP" ]; then
                            if mv "$STAGING_APP" "$TARGET_APP" 2>/dev/null; then
                                LAUNCH_APP="$TARGET_APP"
                                REPLACED_TARGET=1
                                if [ -n "$BACKUP_APP" ] && [ -e "$BACKUP_APP" ]; then
                                    rm -rf "$BACKUP_APP" 2>/dev/null || true
                                fi
                            else
                                if [ "$HAD_EXISTING" -eq 1 ] && [ -n "$BACKUP_APP" ] && [ -e "$BACKUP_APP" ]; then
                                    mv "$BACKUP_APP" "$TARGET_APP" 2>/dev/null || true
                                fi
                            fi
                        fi
                    fi
                    ;;
            esac
        fi

        /usr/bin/open "$LAUNCH_APP" >/dev/null 2>&1 || true

        if [ "$REPLACED_TARGET" -eq 1 ] && [ -n "$STAGING_ROOT" ] && [ -d "$STAGING_ROOT" ]; then
            rm -rf "$STAGING_ROOT" 2>/dev/null || true
        fi
        """
    }
}
