import EditEngine
import Foundation
import XCTest

final class LANSyncV2Tests: XCTestCase {
    private func makeTempDirectory(name: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("VeyoLANSyncV2Tests-\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func testPlatformWindowsRoundTripAndMetadata() throws {
        XCTAssertEqual(VeyoLANSyncConstants.protocolVersion, 2)
        XCTAssertEqual(LANSyncPlatform.windows.rawValue, "windows")
        XCTAssertEqual(LANSyncPlatform.windows.displayName, "Windows")
        XCTAssertEqual(LANSyncPlatform.windows.symbolName, "desktopcomputer")
        XCTAssertEqual(LANSyncPlatform.iOS.symbolName, "iphone")
        XCTAssertEqual(LANSyncPlatform.macOS.symbolName, "laptopcomputer")

        let header = LANSyncFrameHeader(
            kind: .hello,
            deviceID: "win-desktop-01",
            deviceName: "Workstation-Win11",
            platform: .windows,
            projects: [
                LANSyncProjectSummary(
                    id: UUID(),
                    albumSyncID: UUID(),
                    name: "Kyoto Trip",
                    photoCount: 120,
                    videoCount: 8,
                    ratedCount: 30,
                    editedCount: 12,
                    updatedAt: Date(timeIntervalSince1970: 1_795_000_000)
                )
            ]
        )

        let data = try LANSyncFramer.makeEncoder().encode(header)
        let decoded = try LANSyncFramer.makeDecoder().decode(LANSyncFrameHeader.self, from: data)
        XCTAssertEqual(decoded.version, 2)
        XCTAssertEqual(decoded.platform, .windows)
        XCTAssertEqual(decoded.deviceName, "Workstation-Win11")
        XCTAssertEqual(decoded.projects?.first?.effectiveAlbumSyncID, header.projects?.first?.albumSyncID)
    }

    func testHandoffPackV1BackwardCompatibilityAndV2Defaults() throws {
        let projectID = UUID()
        let v1JSON = """
        {
          "schemaVersion": 1,
          "exportedAt": "2026-12-01T10:00:00Z",
          "sourceApp": "VeyoMobile",
          "projectID": "\(projectID.uuidString)",
          "projectName": "Tokyo Night",
          "workflowMode": "photo",
          "items": [
            {
              "assetType": "photo",
              "filename": "IMG_0001.CR3",
              "rating": 4,
              "isEdited": true,
              "editedAt": "2026-12-01T09:50:00Z"
            }
          ]
        }
        """

        let decodedV1 = try VeyoHandoffPack.decode(from: Data(v1JSON.utf8))
        XCTAssertEqual(decodedV1.schemaVersion, 1)
        XCTAssertEqual(decodedV1.albumSyncID, projectID)
        XCTAssertEqual(decodedV1.effectiveAlbumSyncID, projectID)
        XCTAssertNil(decodedV1.items[0].ratingUpdatedAt)
        XCTAssertNil(decodedV1.items[0].gradeUpdatedAt)
        XCTAssertNil(decodedV1.items[0].lastModifiedByDeviceID)

        let v2Pack = VeyoHandoffPack(
            exportedAt: Date(timeIntervalSince1970: 1_795_000_000),
            sourceApp: "VeyoWindows",
            projectID: projectID,
            projectName: "Tokyo Night",
            workflowMode: "photo",
            items: []
        )
        XCTAssertEqual(v2Pack.schemaVersion, 2)
        XCTAssertEqual(v2Pack.albumSyncID, projectID)
    }

    func testBuildFromDesktopWritesAlbumSyncIDAndFieldTimestamps() throws {
        let projectID = UUID()
        let albumSyncID = UUID()
        let ratingTime = Date(timeIntervalSince1970: 1_795_000_100)
        let gradeTime = Date(timeIntervalSince1970: 1_795_000_200)

        var settings = EditSettings.default
        settings.exposure = 0.75

        var videoGrade = VideoGradeSettings.default
        videoGrade.primary.contrast = 12

        let pack = VeyoHandoffPack.buildFromDesktop(
            projectID: projectID,
            albumSyncID: albumSyncID,
            deviceID: "mac-studio-01",
            projectName: "Autumn Alps",
            photos: [
                DesktopHandoffPhotoInput(
                    filename: "ALP_01.CR3",
                    fileSizeBytes: 32_000_000,
                    rating: 5,
                    settings: settings,
                    editedAt: ratingTime,
                    ratingUpdatedAt: ratingTime,
                    gradeUpdatedAt: gradeTime
                )
            ],
            videos: [
                DesktopHandoffVideoInput(
                    filename: "ALP_02.MP4",
                    fileSizeBytes: 120_000_000,
                    rating: 3,
                    grade: videoGrade,
                    editedAt: gradeTime
                )
            ]
        )

        XCTAssertEqual(pack.schemaVersion, 2)
        XCTAssertEqual(pack.albumSyncID, albumSyncID)
        XCTAssertEqual(pack.effectiveAlbumSyncID, albumSyncID)

        let photoItem = try XCTUnwrap(pack.items.first { $0.assetType == "photo" })
        XCTAssertEqual(photoItem.ratingUpdatedAt, ratingTime)
        XCTAssertEqual(photoItem.gradeUpdatedAt, gradeTime)
        XCTAssertEqual(photoItem.editedAt, gradeTime)
        XCTAssertEqual(photoItem.lastModifiedByDeviceID, "mac-studio-01")

        let videoItem = try XCTUnwrap(pack.items.first { $0.assetType == "video" })
        XCTAssertEqual(videoItem.ratingUpdatedAt, gradeTime)
        XCTAssertEqual(videoItem.gradeUpdatedAt, gradeTime)
        XCTAssertEqual(videoItem.lastModifiedByDeviceID, "mac-studio-01")

        let encoded = try pack.encodeJSON()
        let decoded = try VeyoHandoffPack.decode(from: encoded)
        XCTAssertEqual(decoded.albumSyncID, albumSyncID)
        XCTAssertEqual(decoded.items.count, 2)
    }

    func testCatalogStoreGeneratesAlbumSyncIDAndPersistsV2Fields() throws {
        let workspace = try makeTempDirectory(name: "catalog-v2")
        defer { try? FileManager.default.removeItem(at: workspace) }

        let ratingTime = Date(timeIntervalSince1970: 1_795_001_000)
        let gradeTime = Date(timeIntervalSince1970: 1_795_002_000)

        let photo = CatalogPhotoRecord(
            originalPath: "/tmp/P1.CR3",
            filename: "P1.CR3",
            rating: 4,
            ratingUpdatedAt: ratingTime,
            gradeUpdatedAt: gradeTime
        )
        let video = CatalogVideoRecord(
            originalPath: "/tmp/V1.MP4",
            filename: "V1.MP4",
            rating: 5,
            ratingUpdatedAt: ratingTime,
            gradeUpdatedAt: gradeTime
        )
        let handoff = MobileHandoffRecord(
            projectName: "Hokkaido",
            importedAt: gradeTime,
            matchedPhotoCount: 1,
            matchedVideoCount: 1,
            updatedPhotoCount: 1,
            updatedVideoCount: 1,
            unmatchedCount: 0,
            policyRawValue: HandoffMergePolicy.newestWins.rawValue,
            sourceDeviceName: "Win-Desktop",
            sourcePlatform: .windows
        )

        let doc = CatalogDocument(
            photos: [photo],
            videos: [video],
            lastMobileHandoff: handoff,
            albumSyncID: nil
        )

        try CatalogStore.save(doc, to: workspace)
        let loaded = try XCTUnwrap(try CatalogStore.load(from: workspace))
        let generatedSyncID = try XCTUnwrap(loaded.albumSyncID)

        // Saving again must preserve the persisted albumSyncID
        try CatalogStore.save(loaded, to: workspace)
        let reloaded = try XCTUnwrap(try CatalogStore.load(from: workspace))
        XCTAssertEqual(reloaded.albumSyncID, generatedSyncID)
        XCTAssertEqual(reloaded.photos[0].ratingUpdatedAt, ratingTime)
        XCTAssertEqual(reloaded.photos[0].gradeUpdatedAt, gradeTime)
        XCTAssertEqual(reloaded.videos[0].ratingUpdatedAt, ratingTime)
        XCTAssertEqual(reloaded.videos[0].gradeUpdatedAt, gradeTime)
        XCTAssertEqual(reloaded.lastMobileHandoff?.sourceDeviceName, "Win-Desktop")
        XCTAssertEqual(reloaded.lastMobileHandoff?.sourcePlatform, .windows)
    }

    func testFieldLevelTimestampComparison() {
        let t1 = Date(timeIntervalSince1970: 1_795_010_000)
        let t2 = Date(timeIntervalSince1970: 1_795_010_100)

        // iPhone rated at t2, Windows graded at t1; Mac has rating at t1 and grade at t2:
        // Rating should accept incoming (t2 > t1), Grade should keep local (t1 < t2).
        XCTAssertTrue(
            VeyoHandoffMatcher.shouldIncomingFieldWin(
                incomingHasValue: true,
                incomingUpdatedAt: t2,
                localHasValue: true,
                localUpdatedAt: t1
            )
        )
        XCTAssertFalse(
            VeyoHandoffMatcher.shouldIncomingFieldWin(
                incomingHasValue: true,
                incomingUpdatedAt: t1,
                localHasValue: true,
                localUpdatedAt: t2
            )
        )

        // Within 0.5s tolerance, keep local to avoid jitter churn.
        XCTAssertFalse(
            VeyoHandoffMatcher.shouldIncomingFieldWin(
                incomingHasValue: true,
                incomingUpdatedAt: t1.addingTimeInterval(0.2),
                localHasValue: true,
                localUpdatedAt: t1
            )
        )

        // Explicit timestamp wins over nil timestamp; nil loses to explicit.
        XCTAssertTrue(
            VeyoHandoffMatcher.shouldIncomingFieldWin(
                incomingHasValue: true,
                incomingUpdatedAt: t1,
                localHasValue: true,
                localUpdatedAt: nil
            )
        )
        XCTAssertFalse(
            VeyoHandoffMatcher.shouldIncomingFieldWin(
                incomingHasValue: true,
                incomingUpdatedAt: nil,
                localHasValue: true,
                localUpdatedAt: t1
            )
        )

        // Both nil: fill unedited local field only.
        XCTAssertTrue(
            VeyoHandoffMatcher.shouldIncomingFieldWin(
                incomingHasValue: true,
                incomingUpdatedAt: nil,
                localHasValue: false,
                localUpdatedAt: nil
            )
        )
        XCTAssertFalse(
            VeyoHandoffMatcher.shouldIncomingFieldWin(
                incomingHasValue: true,
                incomingUpdatedAt: nil,
                localHasValue: true,
                localUpdatedAt: nil
            )
        )
    }

    func testUserPhotoPresetStoreSoftDeleteTombstoneMergeAndFilter() throws {
        let dir = try makeTempDirectory(name: "presets-v2")
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileURL = dir.appendingPathComponent("user_photo_presets.json")

        let t1 = Date(timeIntervalSince1970: 1_795_020_000)
        let t2 = Date(timeIntervalSince1970: 1_795_020_100)
        let t3 = Date(timeIntervalSince1970: 1_795_020_200)

        let grade = UserPhotoPresetStore.toHandoffPhotoGrade(.default)
        let presetA = LANSyncPhotoPreset(id: "preset-a", name: "Warm Film", category: "User", updatedAt: t1, grade: grade)
        let presetB = LANSyncPhotoPreset(id: "preset-b", name: "Cool Street", category: "User", updatedAt: t2, grade: grade)
        try UserPhotoPresetStore.save([presetA, presetB], to: fileURL)

        // Older tombstone for preset-b must NOT overwrite newer active preset-b
        let staleTombstoneB = LANSyncPhotoPreset(id: "preset-b", name: "Cool Street", category: "User", updatedAt: t1, grade: grade, isDeleted: true)
        // Newer tombstone for preset-a MUST mark preset-a deleted and hide it from visible list
        let newerTombstoneA = LANSyncPhotoPreset(id: "preset-a", name: "Warm Film", category: "User", updatedAt: t2, grade: grade, isDeleted: true)
        // Brand-new remote tombstone should be persisted for propagation without inflating addedCount
        let remoteTombstoneC = LANSyncPhotoPreset(id: "preset-c", name: "Old Look", category: "User", updatedAt: t2, grade: grade, isDeleted: true)

        let mergeResult = try UserPhotoPresetStore.mergeAndSave(
            remote: [staleTombstoneB, newerTombstoneA, remoteTombstoneC],
            at: fileURL
        )
        XCTAssertEqual(mergeResult.addedCount, 0)
        XCTAssertEqual(mergeResult.deletedCount, 2)
        XCTAssertEqual(mergeResult.merged.count, 3)
        XCTAssertEqual(mergeResult.activeMerged.map(\.id), ["preset-b"])
        XCTAssertEqual(UserPhotoPresetStore.loadVisible(from: fileURL).map(\.id), ["preset-b"])
        XCTAssertEqual(UserPhotoPresetStore.loadActivePresets(from: fileURL).map(\.id), ["preset-b"])

        // Local softDelete persists tombstone and removes from visible presets
        let afterDelete = try UserPhotoPresetStore.softDelete(id: "preset-b", deletedAt: t3, at: fileURL)
        XCTAssertEqual(afterDelete.count, 3)
        XCTAssertTrue(UserPhotoPresetStore.loadVisible(from: fileURL).isEmpty)
        XCTAssertTrue(afterDelete.allSatisfy { $0.isTombstone })
    }

    func testEchoLoopDetectionByLastModifiedByDeviceID() {
        XCTAssertTrue(
            VeyoHandoffMatcher.shouldSkipEchoItem(
                lastModifiedByDeviceID: "mac-studio-01",
                localDeviceID: "mac-studio-01"
            )
        )
        XCTAssertFalse(
            VeyoHandoffMatcher.shouldSkipEchoItem(
                lastModifiedByDeviceID: "win-desktop-02",
                localDeviceID: "mac-studio-01"
            )
        )
        XCTAssertFalse(
            VeyoHandoffMatcher.shouldSkipEchoItem(
                lastModifiedByDeviceID: nil,
                localDeviceID: "mac-studio-01"
            )
        )
        XCTAssertFalse(
            VeyoHandoffMatcher.shouldSkipEchoItem(
                lastModifiedByDeviceID: "   ",
                localDeviceID: "mac-studio-01"
            )
        )
    }
}
