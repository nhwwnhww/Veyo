import CryptoKit
import Foundation

// MARK: - Cloud Effects Cache, Version Manager & Starter Pack Seeder

@MainActor
public final class CloudEffectsCacheManager: ObservableObject {
    public static let currentEngineVersion = "1.2.0"

    @Published public private(set) var isAuthenticated: Bool = false
    @Published public private(set) var isBusy: Bool = false
    @Published public private(set) var catalog: CloudEffectsCatalog = CloudEffectsCatalog(items: [])
    @Published public private(set) var installed: [String: InstalledCloudEffectRecord] = [:]
    @Published public private(set) var downloadingProgress: [String: Double] = [:]
    @Published public private(set) var statusMessage: String = "尚未连接 Google Drive 云端特效库"
    @Published public private(set) var lastSyncedAt: Date?
    @Published public var maxCacheBytes: Int64 = 2 * 1024 * 1024 * 1024 // 2 GB default quota

    private let provider: any CloudAssetProvider
    private let cacheRootURL: URL
    private let catalogCacheURL: URL
    private let metaCacheURL: URL
    private let installedIndexURL: URL
    private let packsDirURL: URL

    private struct CatalogMeta: Codable {
        var checksum: String?
        var lastSyncedAt: Date?
    }
    private var catalogMeta = CatalogMeta()

    public init(
        provider: any CloudAssetProvider = GoogleDriveCloudProvider(),
        cacheRootURL: URL? = nil
    ) {
        self.provider = provider
        let fm = FileManager.default
        let root: URL
        if let custom = cacheRootURL {
            root = custom
        } else if let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            root = appSupport.appendingPathComponent("Veyo/EffectsCache", isDirectory: true)
        } else {
            root = fm.temporaryDirectory.appendingPathComponent("VeyoEffectsCache", isDirectory: true)
        }
        self.cacheRootURL = root
        self.catalogCacheURL = root.appendingPathComponent("catalog_cache.json")
        self.metaCacheURL = root.appendingPathComponent("catalog_meta.json")
        self.installedIndexURL = root.appendingPathComponent("installed_index.json")
        self.packsDirURL = root.appendingPathComponent("packs", isDirectory: true)

        try? fm.createDirectory(at: packsDirURL, withIntermediateDirectories: true)
        loadLocalState()

        Task { [weak self] in
            guard let self else { return }
            self.isAuthenticated = await self.provider.isAuthenticated()
            if self.isAuthenticated {
                self.statusMessage = "已连接 \(self.provider.providerName)，点击「刷新云端目录」检查更新"
            }
        }
    }

    public var hasLocalSecretsConfigured: Bool {
        LocalSecretsLoader.loadGoogleDriveConfig()?.config.isConfigured ?? false
    }

    public var totalCacheSizeBytes: Int64 {
        installed.values.reduce(0) { $0 + $1.sizeBytes }
    }

    public func installState(for entry: CloudEffectCatalogEntry) -> CloudEffectInstallState {
        if CloudEffectSemver.compare(entry.minEngineVersion, Self.currentEngineVersion) > 0 {
            return .incompatibleEngine(requiredVersion: entry.minEngineVersion)
        }
        if let progress = downloadingProgress[entry.id] {
            return .downloading(progress: progress)
        }
        if let rec = installed[entry.id] {
            if CloudEffectSemver.compare(entry.version, rec.version) > 0 {
                return .updateAvailable(installedVersion: rec.version, latestVersion: entry.version)
            }
            if let remoteMd5 = entry.md5Checksum, let localMd5 = rec.md5Checksum,
               !remoteMd5.isEmpty, !localMd5.isEmpty, remoteMd5 != localMd5 {
                return .updateAvailable(installedVersion: rec.version, latestVersion: entry.version)
            }
            return .installed(version: rec.version)
        }
        return .notDownloaded
    }

    // MARK: - Auth & Catalog Sync

    public func signInAndRefresh() async {
        isBusy = true
        statusMessage = "正在打开浏览器进行 Google Drive 授权…"
        defer { isBusy = false }
        do {
            try await provider.signIn()
            isAuthenticated = true
            statusMessage = "Google Drive 授权成功，正在拉取云端目录…"
            await refreshCatalog(force: false)
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    public func signOut() async {
        await provider.signOut()
        isAuthenticated = false
        statusMessage = "已断开 Google Drive 授权"
    }

    public func refreshCatalog(force: Bool = false) async {
        isBusy = true
        defer { isBusy = false }
        do {
            let known = force ? nil : catalogMeta.checksum
            if let updated = try await provider.fetchCatalogIfChanged(knownChecksum: known) {
                catalog = updated.catalog
                catalogMeta.checksum = updated.checksum
                catalogMeta.lastSyncedAt = Date()
                lastSyncedAt = catalogMeta.lastSyncedAt
                saveLocalState()
                statusMessage = "云端目录已更新（共 \(catalog.items.count) 项 · 目录版本 v\(catalog.catalogVersion)）"
            } else {
                catalogMeta.lastSyncedAt = Date()
                lastSyncedAt = catalogMeta.lastSyncedAt
                saveLocalState()
                statusMessage = "云端目录已是最新（零流量校验通过，共 \(catalog.items.count) 项）"
            }
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    // MARK: - On-Demand Download & Version Upgrade

    public func downloadOrUpdate(_ entry: CloudEffectCatalogEntry) async {
        if downloadingProgress[entry.id] != nil { return }
        downloadingProgress[entry.id] = 0.02
        statusMessage = "正在下载「\(entry.name)」(v\(entry.version))…"

        let destURL = packsDirURL
            .appendingPathComponent(entry.id, isDirectory: true)
            .appendingPathComponent("\(entry.id)_v\(entry.version).veyofx")

        do {
            try await provider.downloadAsset(entry: entry, to: destURL) { [weak self] p in
                Task { @MainActor in
                    self?.downloadingProgress[entry.id] = p
                }
            }
            let attrs = try? FileManager.default.attributesOfItem(atPath: destURL.path)
            let actualSize = (attrs?[.size] as? Int64) ?? entry.sizeBytes

            // Remove old version file if upgrading
            if let old = installed[entry.id], old.localPath != destURL.path {
                try? FileManager.default.removeItem(atPath: old.localPath)
            }

            installed[entry.id] = InstalledCloudEffectRecord(
                id: entry.id,
                version: entry.version,
                localPath: destURL.path,
                sizeBytes: actualSize,
                md5Checksum: entry.md5Checksum,
                lastUsedAt: Date()
            )
            downloadingProgress.removeValue(forKey: entry.id)
            enforceLRUCacheQuota(protecting: [entry.id])
            saveLocalState()
            statusMessage = "已下载并缓存「\(entry.name)」(v\(entry.version))"
        } catch {
            downloadingProgress.removeValue(forKey: entry.id)
            statusMessage = "下载「\(entry.name)」失败：\(error.localizedDescription)"
        }
    }

    public func markEffectUsed(id: String) {
        guard var rec = installed[id] else { return }
        rec.lastUsedAt = Date()
        installed[id] = rec
        saveLocalState()
    }

    public func removeCachedEffect(id: String) {
        if let rec = installed.removeValue(forKey: id) {
            try? FileManager.default.removeItem(atPath: rec.localPath)
            saveLocalState()
            statusMessage = "已清理特效缓存：\(id)"
        }
    }

    public func clearAllCache(protecting activeIds: Set<String> = []) {
        var removedCount = 0
        for (id, rec) in installed where !activeIds.contains(id) {
            try? FileManager.default.removeItem(atPath: rec.localPath)
            installed.removeValue(forKey: id)
            removedCount += 1
        }
        saveLocalState()
        statusMessage = "已清理 \(removedCount) 个未使用的特效缓存"
    }

    public func enforceLRUCacheQuota(protecting activeIds: Set<String> = []) {
        var total = totalCacheSizeBytes
        guard total > maxCacheBytes else { return }

        let sorted = installed.values
            .filter { !activeIds.contains($0.id) }
            .sorted { $0.lastUsedAt < $1.lastUsedAt }

        for rec in sorted {
            guard total > maxCacheBytes else { break }
            try? FileManager.default.removeItem(atPath: rec.localPath)
            installed.removeValue(forKey: rec.id)
            total -= rec.sizeBytes
        }
    }

    // MARK: - Seed Starter Transition Pack to Google Drive Vault (1-Click Setup)

    public func seedStarterTransitionsToCloud() async {
        isBusy = true
        statusMessage = "正在生成并上传 5 套跨端转场示例包到 VeyoCloudVault…"
        defer { isBusy = false }

        do {
            let specs: [(id: String, name: String, category: String, summary: String, duration: Double)] = [
                ("cross_dissolve", "胶片柔和叠化", "基础叠化", "10-bit 线性光影柔和过渡，适合人像与风景慢切", 0.5),
                ("dip_to_black", "电影黑场过渡", "基础叠化", "平滑沉入纯黑再淡出，适合章节切换", 0.6),
                ("zoom_blur", "动感缩放模糊", "运镜动感", "径向镜头推进与动态模糊，适合 Vlog 节奏卡点", 0.4),
                ("whip_pan", "高速甩镜推拉", "运镜动感", "水平方向运动模糊甩镜，衔接动感镜头", 0.35),
                ("rgb_glitch", "赛博色散故障", "故障科技", "RGB 通道分离与扫描线抖动转场", 0.4),
            ]

            var entries: [CloudEffectCatalogEntry] = []
            for spec in specs {
                let packJSON: [String: Any] = [
                    "schemaVersion": 1,
                    "id": spec.id,
                    "name": spec.name,
                    "version": "1.0.0",
                    "minEngineVersion": "1.0.0",
                    "defaultDurationSec": spec.duration,
                    "metalEntry": "transition_\(spec.id)",
                    "openglEntry": "transition_\(spec.id)",
                ]
                let packData = try JSONSerialization.data(withJSONObject: packJSON, options: [.prettyPrinted, .sortedKeys])
                let fileName = "\(spec.id)_v1.0.0.veyofx"
                let uploaded = try await provider.uploadFile(
                    data: packData,
                    fileName: fileName,
                    mimeType: "application/octet-stream",
                    subfolderName: "transitions"
                )
                entries.append(
                    CloudEffectCatalogEntry(
                        id: spec.id,
                        name: spec.name,
                        category: spec.category,
                        kind: .transition,
                        version: "1.0.0",
                        minEngineVersion: "1.0.0",
                        sizeBytes: Int64(packData.count),
                        md5Checksum: uploaded.md5Checksum,
                        driveFileId: uploaded.fileId,
                        summary: spec.summary,
                        defaultDurationSec: spec.duration,
                        parameters: [
                            CloudEffectParameterSpec(key: "intensity", label: "强度", defaultValue: 0.75, minValue: 0.0, maxValue: 1.0),
                        ]
                    )
                )
            }

            let newCatalog = CloudEffectsCatalog(
                schemaVersion: 1,
                catalogVersion: max(1, catalog.catalogVersion),
                updatedAt: ISO8601DateFormatter().string(from: Date()),
                items: entries
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let catalogData = try encoder.encode(newCatalog)
            _ = try await provider.uploadFile(
                data: catalogData,
                fileName: "catalog.json",
                mimeType: "application/json",
                subfolderName: nil
            )
            await refreshCatalog(force: true)
            statusMessage = "已成功初始化 5 套转场与 catalog.json 到你的 Google Drive！"
        } catch {
            statusMessage = "初始化云端库失败：\(error.localizedDescription)"
        }
    }

    // MARK: - Local Persistence

    private func loadLocalState() {
        let decoder = JSONDecoder()
        if let data = try? Data(contentsOf: catalogCacheURL),
           let parsed = try? decoder.decode(CloudEffectsCatalog.self, from: data) {
            catalog = parsed
        }
        if let data = try? Data(contentsOf: metaCacheURL),
           let parsed = try? decoder.decode(CatalogMeta.self, from: data) {
            catalogMeta = parsed
            lastSyncedAt = parsed.lastSyncedAt
        }
        if let data = try? Data(contentsOf: installedIndexURL),
           let parsed = try? decoder.decode([String: InstalledCloudEffectRecord].self, from: data) {
            // Keep only entries whose cached files still exist on disk
            installed = parsed.filter { FileManager.default.fileExists(atPath: $0.value.localPath) }
        }
    }

    private func saveLocalState() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(catalog) {
            try? data.write(to: catalogCacheURL, options: .atomic)
        }
        if let data = try? encoder.encode(catalogMeta) {
            try? data.write(to: metaCacheURL, options: .atomic)
        }
        if let data = try? encoder.encode(installed) {
            try? data.write(to: installedIndexURL, options: .atomic)
        }
    }
}
