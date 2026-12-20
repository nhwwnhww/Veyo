import Foundation
import XCTest
@testable import VideoEngine

private actor MockCloudAssetProvider: CloudAssetProvider {
    nonisolated let providerName: String = "MockVault"
    var authenticated: Bool = true
    var currentCatalog: CloudEffectsCatalog
    var currentChecksum: String
    var payloads: [String: Data] = [:]
    var fetchCount: Int = 0
    var uploadCount: Int = 0

    init(catalog: CloudEffectsCatalog, checksum: String) {
        self.currentCatalog = catalog
        self.currentChecksum = checksum
    }

    func setCatalog(_ catalog: CloudEffectsCatalog, checksum: String) {
        self.currentCatalog = catalog
        self.currentChecksum = checksum
    }

    func setPayload(_ data: Data, forFileId fileId: String) {
        self.payloads[fileId] = data
    }

    func isAuthenticated() async -> Bool { authenticated }
    func signIn() async throws { authenticated = true }
    func signOut() async { authenticated = false }

    func fetchCatalogIfChanged(knownChecksum: String?) async throws -> (catalog: CloudEffectsCatalog, checksum: String)? {
        fetchCount += 1
        if let knownChecksum, knownChecksum == currentChecksum {
            return nil
        }
        return (currentCatalog, currentChecksum)
    }

    func downloadAsset(
        entry: CloudEffectCatalogEntry,
        to destinationURL: URL,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws {
        progress(0.5)
        let data = payloads[entry.driveFileId ?? entry.id] ?? Data("veyofx-\(entry.id)-\(entry.version)".utf8)
        if let expected = entry.md5Checksum, !expected.isEmpty {
            let actual = GoogleDriveCloudProvider.md5Hex(of: data)
            if actual != expected {
                throw CloudAssetProviderError.checksumMismatch(expected: expected, actual: actual)
            }
        }
        try FileManager.default.createDirectory(
            at: destinationURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: destinationURL, options: .atomic)
        progress(1.0)
    }

    func uploadFile(
        data: Data,
        fileName: String,
        mimeType: String,
        subfolderName: String?
    ) async throws -> (fileId: String, md5Checksum: String?) {
        uploadCount += 1
        let id = "mock_\(uploadCount)_\(fileName)"
        payloads[id] = data
        return (id, GoogleDriveCloudProvider.md5Hex(of: data))
    }
}

final class CloudEffectsTests: XCTestCase {
    func testSemverComparison() {
        XCTAssertEqual(CloudEffectSemver.compare("1.0.0", "1.0.0"), 0)
        XCTAssertEqual(CloudEffectSemver.compare("1.0.1", "1.0.0"), 1)
        XCTAssertEqual(CloudEffectSemver.compare("1.2.0", "1.10.0"), -1)
        XCTAssertEqual(CloudEffectSemver.compare("2.0", "1.9.9"), 1)
    }

    @MainActor
    func testCatalogZeroBandwidthDiffAndVersionUpgrade() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("VeyoCloudEffectsTest-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let v1Data = Data("cross-dissolve-v1".utf8)
        let v1Md5 = GoogleDriveCloudProvider.md5Hex(of: v1Data)
        let v1Entry = CloudEffectCatalogEntry(
            id: "cross_dissolve",
            name: "胶片柔和叠化",
            category: "基础叠化",
            kind: .transition,
            version: "1.0.0",
            minEngineVersion: "1.0.0",
            sizeBytes: Int64(v1Data.count),
            md5Checksum: v1Md5,
            driveFileId: "file_v1"
        )
        let futureEntry = CloudEffectCatalogEntry(
            id: "future_fx",
            name: "未来引擎特效",
            category: "实验",
            kind: .transition,
            version: "1.0.0",
            minEngineVersion: "9.9.0",
            sizeBytes: 128,
            driveFileId: "file_future"
        )

        let mock = MockCloudAssetProvider(
            catalog: CloudEffectsCatalog(catalogVersion: 1, items: [v1Entry, futureEntry]),
            checksum: "md5_catalog_v1"
        )
        await mock.setPayload(v1Data, forFileId: "file_v1")

        let manager = CloudEffectsCacheManager(provider: mock, cacheRootURL: tempRoot)
        await manager.refreshCatalog(force: false)
        XCTAssertEqual(manager.catalog.items.count, 2)
        XCTAssertEqual(manager.installState(for: v1Entry), .notDownloaded)
        XCTAssertEqual(manager.installState(for: futureEntry), .incompatibleEngine(requiredVersion: "9.9.0"))

        // Second refresh with same checksum should be zero-bandwidth hit
        await manager.refreshCatalog(force: false)
        XCTAssertTrue(manager.statusMessage.contains("零流量校验通过"))

        // Download v1
        await manager.downloadOrUpdate(v1Entry)
        XCTAssertEqual(manager.installState(for: v1Entry), .installed(version: "1.0.0"))
        XCTAssertNotNil(manager.installed["cross_dissolve"])

        // Publish v1.1.0 to cloud catalog and verify upgrade detection
        let v2Data = Data("cross-dissolve-v1.1-upgraded".utf8)
        let v2Md5 = GoogleDriveCloudProvider.md5Hex(of: v2Data)
        let v2Entry = CloudEffectCatalogEntry(
            id: "cross_dissolve",
            name: "胶片柔和叠化",
            category: "基础叠化",
            kind: .transition,
            version: "1.1.0",
            minEngineVersion: "1.0.0",
            sizeBytes: Int64(v2Data.count),
            md5Checksum: v2Md5,
            driveFileId: "file_v2"
        )
        await mock.setPayload(v2Data, forFileId: "file_v2")
        await mock.setCatalog(CloudEffectsCatalog(catalogVersion: 2, items: [v2Entry]), checksum: "md5_catalog_v2")

        await manager.refreshCatalog(force: false)
        XCTAssertEqual(
            manager.installState(for: v2Entry),
            .updateAvailable(installedVersion: "1.0.0", latestVersion: "1.1.0")
        )

        // Upgrade to v1.1.0
        await manager.downloadOrUpdate(v2Entry)
        XCTAssertEqual(manager.installState(for: v2Entry), .installed(version: "1.1.0"))
    }

    @MainActor
    func testLRUCacheQuotaEviction() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("VeyoCloudEffectsLRU-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let payloadA = Data(repeating: 0x41, count: 600)
        let payloadB = Data(repeating: 0x42, count: 600)
        let entryA = CloudEffectCatalogEntry(
            id: "fx_a",
            name: "A",
            category: "测试",
            kind: .transition,
            version: "1.0.0",
            sizeBytes: 600,
            md5Checksum: GoogleDriveCloudProvider.md5Hex(of: payloadA),
            driveFileId: "id_a"
        )
        let entryB = CloudEffectCatalogEntry(
            id: "fx_b",
            name: "B",
            category: "测试",
            kind: .transition,
            version: "1.0.0",
            sizeBytes: 600,
            md5Checksum: GoogleDriveCloudProvider.md5Hex(of: payloadB),
            driveFileId: "id_b"
        )

        let mock = MockCloudAssetProvider(
            catalog: CloudEffectsCatalog(catalogVersion: 1, items: [entryA, entryB]),
            checksum: "lru_cat"
        )
        await mock.setPayload(payloadA, forFileId: "id_a")
        await mock.setPayload(payloadB, forFileId: "id_b")

        let manager = CloudEffectsCacheManager(provider: mock, cacheRootURL: tempRoot)
        manager.maxCacheBytes = 800 // Fits 1 item (600B), cannot fit 2 items (1200B)

        await manager.downloadOrUpdate(entryA)
        XCTAssertNotNil(manager.installed["fx_a"])

        // Downloading B should evict older A while protecting newly downloaded B
        await manager.downloadOrUpdate(entryB)
        XCTAssertNil(manager.installed["fx_a"])
        XCTAssertNotNil(manager.installed["fx_b"])
        XCTAssertLessThanOrEqual(manager.totalCacheSizeBytes, 800)
    }
}
