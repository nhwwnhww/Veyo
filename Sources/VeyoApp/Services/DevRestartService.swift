import AppKit
import EditEngine
import Foundation

@MainActor
final class DevRestartService: ObservableObject {
    struct BuildFailure: Equatable {
        let exitCode: Int32
        let fullLog: String
        let excerpt: String
        let timestamp: Date
    }

    enum Status: Equatable {
        case idle
        case building
        case failed(BuildFailure)
    }

    let sourceRepository: DevSourceRepository?
    @Published private(set) var status: Status = .idle

    init(sourceRepository: DevSourceRepository? = DevSourceRootLocator.locate()) {
        self.sourceRepository = sourceRepository
    }

    var isAvailable: Bool {
        sourceRepository != nil
    }

    var isBuilding: Bool {
        if case .building = status { return true }
        return false
    }

    var hasFailure: Bool {
        if case .failed = status { return true }
        return false
    }

    var lastFailure: BuildFailure? {
        if case .failed(let failure) = status { return failure }
        return nil
    }

    func triggerRebuildAndRestart(appState: AppState) {
        guard let repo = sourceRepository, !isBuilding else { return }

        status = .building
        appState.isDevRestartErrorSheetPresented = false

        let stagingRoot: URL
        do {
            stagingRoot = try DevRestartRelayScript.makeStagingDirectory()
        } catch {
            let msg = "Failed to create staging directory: \(error.localizedDescription)"
            status = .failed(BuildFailure(exitCode: -1, fullLog: msg, excerpt: msg, timestamp: Date()))
            appState.isDevRestartErrorSheetPresented = true
            return
        }

        let stagingAppURL = stagingRoot.appendingPathComponent("Veyo.app", isDirectory: true)

        Task { [weak self, weak appState] in
            let result = await Self.runQuickBuild(
                scriptURL: repo.buildScriptURL,
                repoRoot: repo.rootDirectory,
                stagingAppURL: stagingAppURL
            )

            guard let self, let appState else {
                DevRestartRelayScript.cleanupDirectory(stagingRoot)
                return
            }

            let appExists = FileManager.default.fileExists(atPath: stagingAppURL.path)
            guard result.exitCode == 0, appExists else {
                DevRestartRelayScript.cleanupDirectory(stagingRoot)
                let logText = result.output.isEmpty
                    ? "Build exited with status \(result.exitCode) and produced no output."
                    : result.output
                let excerpt = DevRestartRelayScript.tailErrorExcerpt(from: logText, maxLines: 80)
                self.status = .failed(
                    BuildFailure(
                        exitCode: result.exitCode,
                        fullLog: logText,
                        excerpt: excerpt,
                        timestamp: Date()
                    )
                )
                appState.isDevRestartErrorSheetPresented = true
                return
            }

            await appState.flushPendingPersistenceForRestart()

            let session = DevRestartSessionState(
                mediaMode: appState.mediaMode,
                activeModuleRawValue: appState.activeModule.rawValue,
                videoDevelopTab: appState.videoWorkspace.developTab,
                workspaceDirectoryPath: appState.workspaceDirectory?.standardizedFileURL.path,
                activePhotoID: appState.activePhotoID,
                selectedPhotoIDs: Array(appState.selectedPhotoIDs),
                activeVideoID: appState.videoWorkspace.activeVideoID,
                selectedVideoIDs: Array(appState.videoWorkspace.selectedVideoIDs),
                createdAt: Date()
            )
            DevRestartSessionStore.save(session)

            let targetAppPath = DevRestartRelayScript.resolveTargetAppPath(bundlePath: Bundle.main.bundlePath) ?? ""
            do {
                try Self.launchDetachedRelayScript(
                    oldPID: ProcessInfo.processInfo.processIdentifier,
                    stagingAppPath: stagingAppURL.path,
                    targetAppPath: targetAppPath,
                    stagingRootURL: stagingRoot
                )
            } catch {
                DevRestartSessionStore.clear()
                DevRestartRelayScript.cleanupDirectory(stagingRoot)
                let msg = "Build succeeded, but failed to launch restart helper: \(error.localizedDescription)"
                self.status = .failed(BuildFailure(exitCode: -1, fullLog: msg, excerpt: msg, timestamp: Date()))
                appState.isDevRestartErrorSheetPresented = true
                return
            }

            self.status = .idle
            NSApp.terminate(nil)
        }
    }

    private final class LogCaptureBuffer: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()
        private let maxBytes = 256 * 1024

        func append(_ chunk: Data) {
            guard !chunk.isEmpty else { return }
            lock.lock()
            data.append(chunk)
            if data.count > maxBytes {
                data.removeFirst(data.count - maxBytes)
            }
            lock.unlock()
        }

        func snapshotString() -> String {
            lock.lock()
            let snapshot = data
            lock.unlock()
            return String(data: snapshot, encoding: .utf8)
                ?? String(decoding: snapshot, as: UTF8.self)
        }
    }

    private nonisolated static func runQuickBuild(
        scriptURL: URL,
        repoRoot: URL,
        stagingAppURL: URL
    ) async -> (exitCode: Int32, output: String) {
        await Task.detached(priority: .userInitiated) {
            executeQuickBuildSync(
                scriptURL: scriptURL,
                repoRoot: repoRoot,
                stagingAppURL: stagingAppURL
            )
        }.value
    }

    private nonisolated static func executeQuickBuildSync(
        scriptURL: URL,
        repoRoot: URL,
        stagingAppURL: URL
    ) -> (exitCode: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [scriptURL.path, "--quick", "--output", stagingAppURL.path]
        process.currentDirectoryURL = repoRoot

        var env = ProcessInfo.processInfo.environment
        let requiredPathPrefix = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        if let existingPath = env["PATH"], !existingPath.isEmpty {
            env["PATH"] = "\(requiredPathPrefix):\(existingPath)"
        } else {
            env["PATH"] = requiredPathPrefix
        }
        process.environment = env
        process.standardInput = FileHandle.nullDevice

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe

        let buffer = LogCaptureBuffer()
        let readHandle = pipe.fileHandleForReading
        readHandle.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
            } else {
                buffer.append(chunk)
            }
        }

        do {
            try process.run()
            process.waitUntilExit()
            readHandle.readabilityHandler = nil
            let remaining = readHandle.readDataToEndOfFile()
            buffer.append(remaining)
            try? readHandle.close()
        } catch {
            readHandle.readabilityHandler = nil
            try? readHandle.close()
            return (-1, "Failed to start build_app.sh: \(error.localizedDescription)")
        }

        return (process.terminationStatus, buffer.snapshotString())
    }

    private static func launchDetachedRelayScript(
        oldPID: Int32,
        stagingAppPath: String,
        targetAppPath: String,
        stagingRootURL: URL
    ) throws {
        let relayScriptURL = stagingRootURL.appendingPathComponent("relay.sh")
        try DevRestartRelayScript.scriptBody().write(to: relayScriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: relayScriptURL.path)

        let launcher = Process()
        launcher.executableURL = URL(fileURLWithPath: "/bin/sh")
        launcher.arguments = [
            "-c",
            "nohup /bin/sh \"$1\" \"$2\" \"$3\" \"$4\" \"$5\" </dev/null >/dev/null 2>&1 &",
            "_",
            relayScriptURL.path,
            String(oldPID),
            stagingAppPath,
            targetAppPath,
            stagingRootURL.path,
        ]
        launcher.standardInput = FileHandle.nullDevice
        launcher.standardOutput = FileHandle.nullDevice
        launcher.standardError = FileHandle.nullDevice
        try launcher.run()
        launcher.waitUntilExit()
        if launcher.terminationStatus != 0 {
            throw NSError(
                domain: "DevRestartService",
                code: Int(launcher.terminationStatus),
                userInfo: [NSLocalizedDescriptionKey: "Detached helper exited with status \(launcher.terminationStatus)."]
            )
        }
    }
}
