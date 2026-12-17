import EditEngine
import Foundation
import XCTest

final class DevRestartSupportTests: XCTestCase {
    private func makeTempDirectory(name: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("VeyoDevRestartTests-\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeIsolatedDefaults() -> (defaults: UserDefaults, suiteName: String) {
        let suiteName = "com.weiweng.veyo.tests.devrestart.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        return (defaults, suiteName)
    }

    // MARK: - DevSourceRootLocator

    func testLocateUsesInfoPlistVeyoDevSourceRootWhenValid() throws {
        let root = try makeTempDirectory(name: "plist-valid")
        defer { DevRestartRelayScript.cleanupDirectory(root) }

        let scriptsDir = root.appendingPathComponent("scripts", isDirectory: true)
        try FileManager.default.createDirectory(at: scriptsDir, withIntermediateDirectories: true)
        let buildScript = scriptsDir.appendingPathComponent("build_app.sh")
        try "#!/bin/sh\n".write(to: buildScript, atomically: true, encoding: .utf8)

        let located = DevSourceRootLocator.locate(
            infoDictionary: [DevSourceRootLocator.infoPlistKey: root.path],
            environment: [:],
            sourceFilePath: "/nonexistent/Source.swift"
        )

        XCTAssertEqual(located?.rootDirectory.standardizedFileURL, root.standardizedFileURL)
        XCTAssertEqual(located?.buildScriptURL.standardizedFileURL, buildScript.standardizedFileURL)
    }

    func testLocateWalksUpFromSourceFilePathWhenNoPlistOrEnvProvided() throws {
        let root = try makeTempDirectory(name: "walkup")
        defer { DevRestartRelayScript.cleanupDirectory(root) }

        try "// swift-tools-version: 6.0\n".write(
            to: root.appendingPathComponent("Package.swift"),
            atomically: true,
            encoding: .utf8
        )
        let scriptsDir = root.appendingPathComponent("scripts", isDirectory: true)
        try FileManager.default.createDirectory(at: scriptsDir, withIntermediateDirectories: true)
        let buildScript = scriptsDir.appendingPathComponent("build_app.sh")
        try "#!/bin/sh\n".write(to: buildScript, atomically: true, encoding: .utf8)

        let nestedDir = root.appendingPathComponent("Sources/EditEngine", isDirectory: true)
        try FileManager.default.createDirectory(at: nestedDir, withIntermediateDirectories: true)
        let fakeSource = nestedDir.appendingPathComponent("DevRestartSupport.swift")

        let located = DevSourceRootLocator.locate(
            infoDictionary: [:],
            environment: [:],
            sourceFilePath: fakeSource.path
        )

        XCTAssertEqual(located?.rootDirectory.standardizedFileURL, root.standardizedFileURL)
        XCTAssertEqual(located?.buildScriptURL.standardizedFileURL, buildScript.standardizedFileURL)
    }

    func testLocateReturnsNilForReleaseStyleMissingPaths() throws {
        let emptyDir = try makeTempDirectory(name: "missing-script")
        defer { DevRestartRelayScript.cleanupDirectory(emptyDir) }
        try "// swift-tools-version: 6.0\n".write(
            to: emptyDir.appendingPathComponent("Package.swift"),
            atomically: true,
            encoding: .utf8
        )

        // Missing Info.plist path must NOT fall back to a #filePath checkout either.
        let missingPlistResult = DevSourceRootLocator.locate(
            infoDictionary: [DevSourceRootLocator.infoPlistKey: "/nonexistent/veyo/checkout"],
            environment: [:],
            sourceFilePath: #filePath
        )
        XCTAssertNil(missingPlistResult)

        // Folder without build_app.sh must return nil.
        let noScriptResult = DevSourceRootLocator.locate(
            infoDictionary: [:],
            environment: [:],
            sourceFilePath: emptyDir.appendingPathComponent("Sources/File.swift").path
        )
        XCTAssertNil(noScriptResult)
    }

    func testLocatePrefersInfoPlistOverEnvironmentAndSourceFallback() throws {
        let plistRepo = try makeTempDirectory(name: "plist-priority")
        let envRepo = try makeTempDirectory(name: "env-priority")
        defer {
            DevRestartRelayScript.cleanupDirectory(plistRepo)
            DevRestartRelayScript.cleanupDirectory(envRepo)
        }

        for dir in [plistRepo, envRepo] {
            let scripts = dir.appendingPathComponent("scripts", isDirectory: true)
            try FileManager.default.createDirectory(at: scripts, withIntermediateDirectories: true)
            try "#!/bin/sh\n".write(
                to: scripts.appendingPathComponent("build_app.sh"),
                atomically: true,
                encoding: .utf8
            )
        }

        let located = DevSourceRootLocator.locate(
            infoDictionary: [DevSourceRootLocator.infoPlistKey: plistRepo.path],
            environment: [DevSourceRootLocator.environmentKey: envRepo.path],
            sourceFilePath: #filePath
        )

        XCTAssertEqual(located?.rootDirectory.standardizedFileURL, plistRepo.standardizedFileURL)
    }

    // MARK: - DevRestartSessionStore

    func testSessionStoreRoundTripAndOneShotConsume() {
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let photoID = UUID()
        let selectedPhoto = UUID()
        let videoID = UUID()
        let expected = DevRestartSessionState(
            mediaMode: .video,
            activeModuleRawValue: "Develop",
            videoDevelopTab: .color,
            workspaceDirectoryPath: "/tmp/Veyo Data",
            activePhotoID: photoID,
            selectedPhotoIDs: [photoID, selectedPhoto],
            activeVideoID: videoID,
            selectedVideoIDs: [videoID],
            createdAt: now
        )

        DevRestartSessionStore.save(expected, to: defaults)

        let firstRead = DevRestartSessionStore.consume(from: defaults, now: now.addingTimeInterval(5))
        XCTAssertEqual(firstRead, expected)

        // Subsequent consume must return nil (one-shot).
        let secondRead = DevRestartSessionStore.consume(from: defaults, now: now.addingTimeInterval(6))
        XCTAssertNil(secondRead)
    }

    func testSessionStoreDiscardsExpiredAndCorruptedEntries() {
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let created = Date(timeIntervalSince1970: 1_700_000_000)
        let stale = DevRestartSessionState(
            mediaMode: .photo,
            activeModuleRawValue: "Develop",
            createdAt: created
        )
        DevRestartSessionStore.save(stale, to: defaults)

        let consumedStale = DevRestartSessionStore.consume(
            from: defaults,
            now: created.addingTimeInterval(DevRestartSessionStore.defaultMaxAge + 10)
        )
        XCTAssertNil(consumedStale)
        XCTAssertNil(defaults.data(forKey: DevRestartSessionStore.defaultsKey))

        // Corrupted payload should also return nil and clear key.
        defaults.set(Data("not-json".utf8), forKey: DevRestartSessionStore.defaultsKey)
        let consumedCorrupt = DevRestartSessionStore.consume(from: defaults)
        XCTAssertNil(consumedCorrupt)
        XCTAssertNil(defaults.data(forKey: DevRestartSessionStore.defaultsKey))
    }

    // MARK: - DevRestartRelayScript

    func testResolveTargetAppPathDistinguishesAppBundlesFromRawBinaries() {
        XCTAssertEqual(
            DevRestartRelayScript.resolveTargetAppPath(bundlePath: "/Applications/Veyo.app"),
            "/Applications/Veyo.app"
        )
        XCTAssertEqual(
            DevRestartRelayScript.resolveTargetAppPath(bundlePath: "/Users/dev/RawLab/dist/Veyo.app/"),
            "/Users/dev/RawLab/dist/Veyo.app"
        )
        XCTAssertNil(
            DevRestartRelayScript.resolveTargetAppPath(bundlePath: "/Users/dev/RawLab/.build/debug")
        )
    }

    func testStagingDirectoryLifecycleAndErrorExcerpt() throws {
        let staging = try DevRestartRelayScript.makeStagingDirectory()
        XCTAssertTrue(FileManager.default.fileExists(atPath: staging.path))
        DevRestartRelayScript.cleanupDirectory(staging)
        XCTAssertFalse(FileManager.default.fileExists(atPath: staging.path))

        let lines = (1...120).map { "line \($0)" }.joined(separator: "\n")
        let excerpt = DevRestartRelayScript.tailErrorExcerpt(from: lines, maxLines: 20)
        XCTAssertTrue(excerpt.contains("100 earlier lines omitted"))
        XCTAssertTrue(excerpt.contains("line 120"))
        XCTAssertFalse(excerpt.contains("line 50\n"))
    }
}
