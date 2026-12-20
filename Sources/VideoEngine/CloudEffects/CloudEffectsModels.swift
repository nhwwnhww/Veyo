import Foundation

// MARK: - Cloud Effects & Presets Models (.veyofx + catalog.json)

public enum CloudEffectKind: String, Codable, CaseIterable, Sendable {
    case transition
    case lut
    case overlay
    case preset

    public var displayNameZh: String {
        switch self {
        case .transition: return "转场"
        case .lut: return "LUT"
        case .overlay: return "叠加素材"
        case .preset: return "预设"
        }
    }
}

public struct CloudEffectParameterSpec: Codable, Equatable, Sendable, Identifiable {
    public var id: String { key }
    public let key: String
    public let label: String
    public let defaultValue: Double
    public let minValue: Double
    public let maxValue: Double

    public init(
        key: String,
        label: String,
        defaultValue: Double,
        minValue: Double,
        maxValue: Double
    ) {
        self.key = key
        self.label = label
        self.defaultValue = defaultValue
        self.minValue = minValue
        self.maxValue = maxValue
    }
}

public struct CloudEffectCatalogEntry: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let name: String
    public let category: String
    public let kind: CloudEffectKind
    public let version: String
    public let minEngineVersion: String
    public let sizeBytes: Int64
    public let md5Checksum: String?
    public let driveFileId: String?
    public let downloadURL: String?
    public let previewFileId: String?
    public var previewFileName: String? = nil
    public let summary: String
    public let defaultDurationSec: Double
    public let parameters: [CloudEffectParameterSpec]

    public init(
        id: String,
        name: String,
        category: String,
        kind: CloudEffectKind,
        version: String,
        minEngineVersion: String = "1.0.0",
        sizeBytes: Int64 = 0,
        md5Checksum: String? = nil,
        driveFileId: String? = nil,
        downloadURL: String? = nil,
        previewFileId: String? = nil,
        previewFileName: String? = nil,
        summary: String = "",
        defaultDurationSec: Double = 0.5,
        parameters: [CloudEffectParameterSpec] = []
    ) {
        self.id = id
        self.name = name
        self.category = category
        self.kind = kind
        self.version = version
        self.minEngineVersion = minEngineVersion
        self.sizeBytes = sizeBytes
        self.md5Checksum = md5Checksum
        self.driveFileId = driveFileId
        self.downloadURL = downloadURL
        self.previewFileId = previewFileId
        self.previewFileName = previewFileName
        self.summary = summary
        self.defaultDurationSec = defaultDurationSec
        self.parameters = parameters
    }
}

public struct CloudEffectsCatalog: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let catalogVersion: Int
    public let updatedAt: String
    public let items: [CloudEffectCatalogEntry]

    public init(
        schemaVersion: Int = 1,
        catalogVersion: Int = 1,
        updatedAt: String = ISO8601DateFormatter().string(from: Date()),
        items: [CloudEffectCatalogEntry]
    ) {
        self.schemaVersion = schemaVersion
        self.catalogVersion = catalogVersion
        self.updatedAt = updatedAt
        self.items = items
    }
}

public struct InstalledCloudEffectRecord: Codable, Equatable, Sendable {
    public let id: String
    public let version: String
    public let localPath: String
    public let sizeBytes: Int64
    public let md5Checksum: String?
    public var lastUsedAt: Date

    public init(
        id: String,
        version: String,
        localPath: String,
        sizeBytes: Int64,
        md5Checksum: String? = nil,
        lastUsedAt: Date = Date()
    ) {
        self.id = id
        self.version = version
        self.localPath = localPath
        self.sizeBytes = sizeBytes
        self.md5Checksum = md5Checksum
        self.lastUsedAt = lastUsedAt
    }
}

public enum CloudEffectInstallState: Equatable, Sendable {
    case notDownloaded
    case downloading(progress: Double)
    case installed(version: String)
    case updateAvailable(installedVersion: String, latestVersion: String)
    case incompatibleEngine(requiredVersion: String)
}

// MARK: - Local Secrets Loader (Never Committed to Git)

public struct GoogleDriveSecretsConfig: Codable, Sendable {
    public let desktopClientId: String
    public let desktopClientSecret: String
    public let iosClientId: String?
    public let vaultFolderId: String
    public let authEndpoint: String?
    public let tokenEndpoint: String?
    public let driveApiBase: String?
    public let driveUploadBase: String?
    public let oauthScope: String?

    public var isConfigured: Bool {
        !desktopClientId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !desktopClientSecret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !vaultFolderId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public var hasEndpointsConfigured: Bool {
        let fields = [authEndpoint, tokenEndpoint, driveApiBase, driveUploadBase, oauthScope]
        return fields.allSatisfy { value in
            guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) else { return false }
            return !trimmed.isEmpty && !trimmed.hasPrefix("YOUR_")
        }
    }
}

public struct LocalSecretsFile: Codable, Sendable {
    public let googleDrive: GoogleDriveSecretsConfig
}

public enum LocalSecretsLoader {
    public static func candidateURLs() -> [URL] {
        var urls: [URL] = []
        let fm = FileManager.default

        if let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            urls.append(appSupport.appendingPathComponent("Veyo/LocalSecrets.json"))
        }

        // Walk up from current directory (covers `swift test` and CLI runs)
        var cwd = URL(fileURLWithPath: fm.currentDirectoryPath, isDirectory: true)
        for _ in 0..<5 {
            urls.append(cwd.appendingPathComponent("Config/LocalSecrets.json"))
            cwd.deleteLastPathComponent()
        }

        // Walk up from Bundle.main (covers Xcode DerivedData / .app builds)
        var bundleDir = Bundle.main.bundleURL
        for _ in 0..<6 {
            urls.append(bundleDir.appendingPathComponent("Config/LocalSecrets.json"))
            bundleDir.deleteLastPathComponent()
        }

        // Common developer repo path on macOS
        let home = fm.homeDirectoryForCurrentUser
        urls.append(home.appendingPathComponent("Desktop/veyo/Config/LocalSecrets.json"))

        var deduped: [URL] = []
        var seen = Set<String>()
        for url in urls {
            let path = url.standardizedFileURL.path
            if seen.insert(path).inserted {
                deduped.append(url)
            }
        }
        return deduped
    }

    public static func loadGoogleDriveConfig() -> (config: GoogleDriveSecretsConfig, sourceURL: URL)? {
        let fm = FileManager.default
        let decoder = JSONDecoder()
        for url in candidateURLs() {
            guard fm.fileExists(atPath: url.path),
                  let data = try? Data(contentsOf: url),
                  let parsed = try? decoder.decode(LocalSecretsFile.self, from: data)
            else { continue }
            return (parsed.googleDrive, url)
        }
        return nil
    }
}

// MARK: - Semver Comparison Helper

public enum CloudEffectSemver {
    public static func compare(_ lhs: String, _ rhs: String) -> Int {
        let a = lhs.split(separator: ".").map { Int($0) ?? 0 }
        let b = rhs.split(separator: ".").map { Int($0) ?? 0 }
        let count = max(a.count, b.count)
        for i in 0..<count {
            let av = i < a.count ? a[i] : 0
            let bv = i < b.count ? b[i] : 0
            if av != bv { return av < bv ? -1 : 1 }
        }
        return 0
    }
}

// MARK: - Storage-Agnostic Cloud Asset Provider Protocol

public enum CloudAssetProviderError: LocalizedError, Sendable {
    case missingLocalSecrets
    case missingEndpointConfig
    case notAuthenticated
    case oauthCancelledOrFailed(String)
    case catalogNotFound
    case invalidResponse(String)
    case checksumMismatch(expected: String, actual: String)
    case networkFailure(String)

    public var errorDescription: String? {
        switch self {
        case .missingLocalSecrets:
            return "未检测到有效的 Config/LocalSecrets.json（请先填入 Client ID、Client Secret 和 Folder ID）"
        case .missingEndpointConfig:
            return "请在 Config/LocalSecrets.json 中补全 Google OAuth 与 Drive API 端点配置字段"
        case .notAuthenticated:
            return "尚未登录 Google Drive，请先点击「连接 Google Drive 授权」"
        case .oauthCancelledOrFailed(let msg):
            return "Google 授权未完成：\(msg)"
        case .catalogNotFound:
            return "VeyoCloudVault 目录中尚未找到 catalog.json（可点击「初始化示例转场库」一键创建）"
        case .invalidResponse(let msg):
            return "云端接口返回异常：\(msg)"
        case .checksumMismatch(let expected, let actual):
            return "文件 MD5 校验失败（期望 \(expected.prefix(8))，实际 \(actual.prefix(8))）"
        case .networkFailure(let msg):
            return "网络请求失败：\(msg)"
        }
    }
}

public protocol CloudAssetProvider: Sendable {
    var providerName: String { get }
    func isAuthenticated() async -> Bool
    func signIn() async throws
    func signOut() async
    func fetchCatalogIfChanged(knownChecksum: String?) async throws -> (catalog: CloudEffectsCatalog, checksum: String)?
    func downloadAsset(
        entry: CloudEffectCatalogEntry,
        to destinationURL: URL,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws
    func uploadFile(
        data: Data,
        fileName: String,
        mimeType: String,
        subfolderName: String?
    ) async throws -> (fileId: String, md5Checksum: String?)
}
