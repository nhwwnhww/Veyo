import CoreGraphics
import EditEngine
import Foundation
import XCTest

final class MediaRelinkTests: XCTestCase {
    private func makeTempDirectory(name: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("RawLabMediaRelink-\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func writeDummyFile(at url: URL, byteCount: Int, fill: UInt8 = 0x5A) throws {
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let data = Data(repeating: fill, count: byteCount)
        try data.write(to: url)
    }

    private func makeSampleMaskImage(width: Int = 32, height: Int = 32) -> CGImage {
        let space = CGColorSpaceCreateDeviceGray()
        let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width,
            space: space,
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        )!
        ctx.setFillColor(gray: 0.85, alpha: 1.0)
        ctx.fill(CGRect(x: 4, y: 4, width: width - 8, height: height - 8))
        return ctx.makeImage()!
    }

    func testRevalidateMissingItemsAutoRecoversWhenFilesReturnAndDetectsUnmount() throws {
        let fm = FileManager.default
        let mountDir = try makeTempDirectory(name: "mounted-drive")
        defer {
            try? fm.removeItem(at: mountDir)
        }

        let photoURL = mountDir.appendingPathComponent("1J5A1001.CR3").standardizedFileURL
        let videoURL = mountDir.appendingPathComponent("MVI_0101.MP4").standardizedFileURL
        try writeDummyFile(at: photoURL, byteCount: 2048, fill: 0x11)
        try writeDummyFile(at: videoURL, byteCount: 4096, fill: 0x22)

        let photoID = UUID()
        let videoID = UUID()
        let photoBookmark = CatalogStore.createBookmark(for: photoURL)
        let videoBookmark = CatalogStore.createBookmark(for: videoURL)

        let descriptors = [
            MissingMediaDescriptor(
                id: photoID,
                originalPath: photoURL.path,
                filename: photoURL.lastPathComponent,
                bookmarkData: photoBookmark,
                fileSizeBytes: 2048
            ),
            MissingMediaDescriptor(
                id: videoID,
                originalPath: videoURL.path,
                filename: videoURL.lastPathComponent,
                bookmarkData: videoBookmark,
                fileSizeBytes: 4096
            ),
        ]

        // 1. Online check while drive is connected returns no offline items.
        XCTAssertTrue(MediaRelinkEngine.revalidateOnlineItems(descriptors).isEmpty)

        // 2. Simulate drive unmount by removing the mount-point files (invalidating original file-IDs).
        let photoPayload = try Data(contentsOf: photoURL)
        let videoPayload = try Data(contentsOf: videoURL)
        try fm.removeItem(at: photoURL)
        try fm.removeItem(at: videoURL)

        let offline = Set(MediaRelinkEngine.revalidateOnlineItems(descriptors))
        XCTAssertEqual(offline, Set([photoID, videoID]))

        let missingResult = MediaRelinkEngine.revalidateMissingItems(descriptors)
        defer { missingResult.releaseSecurityScopedResources() }
        XCTAssertTrue(missingResult.recovered.isEmpty)
        XCTAssertEqual(Set(missingResult.stillMissingIDs), Set([photoID, videoID]))

        // 3. Simulate drive re-mount: files reappear at original paths -> revalidate recovers both & refreshes bookmarks.
        try photoPayload.write(to: photoURL)
        try videoPayload.write(to: videoURL)

        let recoveredResult = MediaRelinkEngine.revalidateMissingItems(descriptors)
        defer { recoveredResult.releaseSecurityScopedResources() }

        XCTAssertEqual(recoveredResult.stillMissingIDs, [])
        XCTAssertEqual(recoveredResult.recovered.count, 2)

        let recPhoto = try XCTUnwrap(recoveredResult.recovered.first { $0.id == photoID })
        XCTAssertEqual(recPhoto.url.path, photoURL.path)
        XCTAssertEqual(recPhoto.fileSizeBytes, 2048)
        XCTAssertNotNil(recPhoto.bookmarkData)

        let recVideo = try XCTUnwrap(recoveredResult.recovered.first { $0.id == videoID })
        XCTAssertEqual(recVideo.url.path, videoURL.path)
        XCTAssertEqual(recVideo.fileSizeBytes, 4096)
        XCTAssertNotNil(recVideo.bookmarkData)
    }

    func testBatchRelinkToNewSubdirectoryPreservesEditsMasksAndSidecars() throws {
        let fm = FileManager.default
        let workspaceDir = try makeTempDirectory(name: "workspace")
        let oldDriveDir = try makeTempDirectory(name: "old-drive")
        let newDriveDir = try makeTempDirectory(name: "new-drive")
        let previousSidecarDir = SidecarStore.storageDirectory
        SidecarStore.storageDirectory = workspaceDir

        defer {
            SidecarStore.storageDirectory = previousSidecarDir
            try? fm.removeItem(at: workspaceDir)
            try? fm.removeItem(at: oldDriveDir)
            try? fm.removeItem(at: newDriveDir)
        }

        let oldShootDir = oldDriveDir.appendingPathComponent("ShootA", isDirectory: true)
        let oldPhoto1 = oldShootDir.appendingPathComponent("IMG_0001.CR3").standardizedFileURL
        let oldPhoto2 = oldShootDir.appendingPathComponent("IMG_0002.CR3").standardizedFileURL
        let oldPhoto3 = oldShootDir.appendingPathComponent("IMG_0003.DNG").standardizedFileURL
        let oldVideo1 = oldShootDir.appendingPathComponent("CLIP_0001.MP4").standardizedFileURL

        try writeDummyFile(at: oldPhoto1, byteCount: 1024, fill: 0x31)
        try writeDummyFile(at: oldPhoto2, byteCount: 1536, fill: 0x32)
        try writeDummyFile(at: oldPhoto3, byteCount: 2048, fill: 0x33)
        try writeDummyFile(at: oldVideo1, byteCount: 8192, fill: 0x34)

        let photo1ID = UUID()
        let photo2ID = UUID()
        let photo3ID = UUID()
        let video1ID = UUID()

        // Persist AI mask keyed by photo1ID.
        let maskKey = MaskStore.cacheKey(photoID: photo1ID, kind: .subject)
        try MaskStore.saveMask(makeSampleMaskImage(), forKey: maskKey, in: workspaceDir)
        XCTAssertTrue(MaskStore.maskExists(forKey: maskKey, in: workspaceDir))

        // Construct non-default EditSettings with exposure, contrast, HSL, crop, and AI mask.
        var editedSettings = EditSettings.default
        editedSettings.exposure = 1.35
        editedSettings.contrast = 24
        editedSettings.hsl[.red] = HSLAdjustment(hue: -12, saturation: 25, luminance: 10)
        editedSettings.crop.rect = CGRect(x: 0.05, y: 0.05, width: 0.9, height: 0.85)
        editedSettings.masks = [
            MaskLayer(
                name: "Subject",
                kind: .subject,
                maskCacheKey: maskKey,
                feather: 15,
                opacity: 90,
                adjustments: LocalAdjustments(exposure: 0.65, clarity: 18)
            )
        ]

        var editedVideoGrade = VideoGradeSettings.default
        editedVideoGrade.primary.exposure = -0.45
        editedVideoGrade.primary.contrast = 15
        let editedRange = VideoClipRange(
            inPoint: VideoTimecode(value: 1, timescale: 1),
            outPoint: VideoTimecode(value: 8, timescale: 1)
        )

        var catalog = CatalogDocument(
            version: 1,
            updatedAt: Date(),
            filterState: CatalogFilterState(),
            activePhotoID: photo1ID,
            photos: [
                CatalogPhotoRecord(
                    id: photo1ID,
                    originalPath: oldPhoto1.path,
                    bookmarkData: CatalogStore.createBookmark(for: oldPhoto1),
                    filename: oldPhoto1.lastPathComponent,
                    fileSizeBytes: 1024,
                    rating: 5,
                    flag: .pick,
                    settings: editedSettings
                ),
                CatalogPhotoRecord(
                    id: photo2ID,
                    originalPath: oldPhoto2.path,
                    bookmarkData: CatalogStore.createBookmark(for: oldPhoto2),
                    filename: oldPhoto2.lastPathComponent,
                    fileSizeBytes: 1536,
                    rating: 3,
                    flag: .none,
                    settings: .default
                ),
                CatalogPhotoRecord(
                    id: photo3ID,
                    originalPath: oldPhoto3.path,
                    bookmarkData: CatalogStore.createBookmark(for: oldPhoto3),
                    filename: oldPhoto3.lastPathComponent,
                    fileSizeBytes: 2048,
                    rating: 4,
                    flag: .reject,
                    settings: .default
                ),
            ],
            videos: [
                CatalogVideoRecord(
                    id: video1ID,
                    originalPath: oldVideo1.path,
                    bookmarkData: CatalogStore.createBookmark(for: oldVideo1),
                    filename: oldVideo1.lastPathComponent,
                    metadata: VideoAssetMetadata(
                        durationSeconds: 12.0,
                        nominalFrameRate: 24.0,
                        pixelWidth: 3840,
                        pixelHeight: 2160,
                        codecFourCC: "hvc1",
                        codecDisplayName: "HEVC",
                        fileSizeBytes: 8192
                    ),
                    rating: 5,
                    flag: .pick,
                    grade: editedVideoGrade,
                    range: editedRange
                ),
            ],
            activeVideoID: video1ID,
            mediaMode: .photo
        )

        try CatalogStore.save(catalog, to: workspaceDir)
        let originalSidecar = SidecarDocument(settings: editedSettings, rating: 5, flag: .pick)
        try SidecarStore.save(originalSidecar, for: oldPhoto1)

        // Move the entire folder to a nested new location.
        let nestedDestDir = newDriveDir.appendingPathComponent("2026-Trip/Day1/ShootA", isDirectory: true)
        try fm.createDirectory(at: nestedDestDir.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.moveItem(at: oldShootDir, to: nestedDestDir)

        let photoDescriptors = catalog.photos.map {
            MissingMediaDescriptor(
                id: $0.id,
                originalPath: $0.originalPath,
                filename: $0.filename,
                bookmarkData: $0.bookmarkData,
                fileSizeBytes: $0.fileSizeBytes
            )
        }
        let videoDescriptors = catalog.videos.map {
            MissingMediaDescriptor(
                id: $0.id,
                originalPath: $0.originalPath,
                filename: $0.filename,
                bookmarkData: $0.bookmarkData,
                fileSizeBytes: $0.metadata?.fileSizeBytes
            )
        }

        let photoRelink = MediaRelinkEngine.relinkMissingItems(photoDescriptors, in: newDriveDir)
        let videoRelink = MediaRelinkEngine.relinkMissingItems(videoDescriptors, in: newDriveDir)
        defer {
            photoRelink.releaseSecurityScopedResources()
            videoRelink.releaseSecurityScopedResources()
        }

        XCTAssertEqual(photoRelink.matches.count, 3)
        XCTAssertTrue(photoRelink.unmatchedIDs.isEmpty)
        XCTAssertEqual(videoRelink.matches.count, 1)
        XCTAssertTrue(videoRelink.unmatchedIDs.isEmpty)

        let updatedCount = MediaRelinkEngine.applyRelinkMatches(
            photoRelink.matches + videoRelink.matches,
            to: &catalog
        )
        XCTAssertEqual(updatedCount, 4)

        try CatalogStore.save(catalog, to: workspaceDir)

        let newPhoto1URL = nestedDestDir.appendingPathComponent("IMG_0001.CR3").standardizedFileURL
        let syncedSidecar = SidecarDocument(
            settings: catalog.photos[0].settings,
            rating: catalog.photos[0].rating,
            flag: catalog.photos[0].flag
        )
        try SidecarStore.save(syncedSidecar, for: newPhoto1URL)

        let reloaded = try XCTUnwrap(try CatalogStore.load(from: workspaceDir))
        let reloadedPhoto1 = try XCTUnwrap(reloaded.photos.first { $0.id == photo1ID })
        XCTAssertEqual(reloadedPhoto1.originalPath, newPhoto1URL.path)
        XCTAssertEqual(reloadedPhoto1.rating, 5)
        XCTAssertEqual(reloadedPhoto1.flag, .pick)
        XCTAssertEqual(reloadedPhoto1.settings, editedSettings)

        // MaskStore remains keyed by photoID UUID, unaffected by path move.
        XCTAssertTrue(MaskStore.maskExists(forKey: maskKey, in: workspaceDir))
        XCTAssertNotNil(MaskStore.loadMaskCIImage(forKey: maskKey, in: workspaceDir))

        // SidecarStore synced to new URL contains identical preserved settings/rating/flag.
        let loadedSidecar = try XCTUnwrap(SidecarStore.load(for: newPhoto1URL))
        XCTAssertEqual(loadedSidecar.settings, editedSettings)
        XCTAssertEqual(loadedSidecar.rating, 5)
        XCTAssertEqual(loadedSidecar.flag, .pick)

        // Video catalog record path updated while grade & clip trim range remained intact.
        let newVideo1URL = nestedDestDir.appendingPathComponent("CLIP_0001.MP4").standardizedFileURL
        let reloadedVideo1 = try XCTUnwrap(reloaded.videos.first { $0.id == video1ID })
        XCTAssertEqual(reloadedVideo1.originalPath, newVideo1URL.path)
        XCTAssertEqual(reloadedVideo1.grade, editedVideoGrade)
        XCTAssertEqual(reloadedVideo1.range, editedRange)
        XCTAssertEqual(reloadedVideo1.rating, 5)
        XCTAssertEqual(reloadedVideo1.flag, .pick)
    }

    func testRelinkDisambiguatesDuplicateFilenamesByParentSuffixAndFileSizeAndSkipsHiddenDirs() throws {
        let fm = FileManager.default
        let searchRoot = try makeTempDirectory(name: "disambiguation-root")
        defer { try? fm.removeItem(at: searchRoot) }

        // 1. Same filename + same byte size -> disambiguate via parent directory suffix ("12-11-rawlab").
        let wrongParentCopy = searchRoot
            .appendingPathComponent("other-shoot/1J5A3570.CR3")
            .standardizedFileURL
        let expectedParentCopy = searchRoot
            .appendingPathComponent("SSD-Root/12-11-rawlab/1J5A3570.CR3")
            .standardizedFileURL
        try writeDummyFile(at: wrongParentCopy, byteCount: 3000, fill: 0x41)
        try writeDummyFile(at: expectedParentCopy, byteCount: 3000, fill: 0x42)

        // 2. Same filename + different byte sizes -> disambiguate via exact fileSizeBytes.
        let smallSizeCopy = searchRoot
            .appendingPathComponent("BatchA/DUP_SIZE.CR3")
            .standardizedFileURL
        let targetSizeCopy = searchRoot
            .appendingPathComponent("BatchB/DUP_SIZE.CR3")
            .standardizedFileURL
        try writeDummyFile(at: smallSizeCopy, byteCount: 128, fill: 0x51)
        try writeDummyFile(at: targetSizeCopy, byteCount: 2048, fill: 0x52)

        // 3. Matching filenames inside skipped directories must be ignored completely.
        try writeDummyFile(
            at: searchRoot.appendingPathComponent(".Trash/TRASHED.CR3"),
            byteCount: 512
        )
        try writeDummyFile(
            at: searchRoot.appendingPathComponent("node_modules/IGNORED.CR3"),
            byteCount: 512
        )
        try writeDummyFile(
            at: searchRoot.appendingPathComponent(".hidden_cache/SECRET.CR3"),
            byteCount: 512
        )

        let idParent = UUID()
        let idSize = UUID()
        let idTrashed = UUID()
        let idNodeModules = UUID()
        let idHidden = UUID()

        let descriptors = [
            MissingMediaDescriptor(
                id: idParent,
                originalPath: "/Volumes/ExternalSSD/Trips/12-11-rawlab/1J5A3570.CR3",
                filename: "1J5A3570.CR3",
                bookmarkData: nil,
                fileSizeBytes: 3000
            ),
            MissingMediaDescriptor(
                id: idSize,
                originalPath: "/Volumes/OtherDrive/Unrelated/DUP_SIZE.CR3",
                filename: "DUP_SIZE.CR3",
                bookmarkData: nil,
                fileSizeBytes: 2048
            ),
            MissingMediaDescriptor(
                id: idTrashed,
                originalPath: "/Volumes/Old/TRASHED.CR3",
                filename: "TRASHED.CR3",
                bookmarkData: nil,
                fileSizeBytes: 512
            ),
            MissingMediaDescriptor(
                id: idNodeModules,
                originalPath: "/Volumes/Old/IGNORED.CR3",
                filename: "IGNORED.CR3",
                bookmarkData: nil,
                fileSizeBytes: 512
            ),
            MissingMediaDescriptor(
                id: idHidden,
                originalPath: "/Volumes/Old/SECRET.CR3",
                filename: "SECRET.CR3",
                bookmarkData: nil,
                fileSizeBytes: 512
            ),
        ]

        let result = MediaRelinkEngine.relinkMissingItems(descriptors, in: searchRoot)
        defer { result.releaseSecurityScopedResources() }

        XCTAssertEqual(result.matches.count, 2)
        XCTAssertEqual(Set(result.unmatchedIDs), Set([idTrashed, idNodeModules, idHidden]))

        let matchedParent = try XCTUnwrap(result.matches.first { $0.id == idParent })
        XCTAssertEqual(matchedParent.matchedURL.path, expectedParentCopy.path)
        XCTAssertEqual(matchedParent.disambiguationReason, "fileSizeAndParentSuffix")

        let matchedSize = try XCTUnwrap(result.matches.first { $0.id == idSize })
        XCTAssertEqual(matchedSize.matchedURL.path, targetSizeCopy.path)
        XCTAssertEqual(matchedSize.disambiguationReason, "fileSize")
    }
}
