import CryptoKit
import Foundation
import Network
import Security

// MARK: - Google Drive OAuth 2.0 (PKCE Loopback) + Drive API v3 Provider

public actor GoogleDriveCloudProvider: CloudAssetProvider {
    public nonisolated let providerName: String = "Google Drive"

    private struct StoredToken: Codable {
        var accessToken: String
        var refreshToken: String?
        var expiresAt: Date
    }

    private struct ResolvedEndpoints {
        let authEndpoint: String
        let tokenEndpoint: String
        let driveApiBase: String
        let driveUploadBase: String
        let oauthScope: String
    }

    private struct DriveFileMetadata: Decodable {
        let id: String
        let name: String?
        let md5Checksum: String?
        let size: String?
    }

    private struct DriveFileListResponse: Decodable {
        let files: [DriveFileMetadata]
    }

    private struct TokenResponse: Decodable {
        let access_token: String
        let expires_in: Int
        let refresh_token: String?
    }

    private let legacyKeychainService = "com.weiweng.veyo.cloud-effects.gdrive"
    private let legacyKeychainAccount = "oauth_token_v1"
    private var cachedToken: StoredToken?

    public init() {}

    public func isAuthenticated() async -> Bool {
        if let token = loadToken() {
            return token.refreshToken != nil || token.expiresAt > Date().addingTimeInterval(30)
        }
        return false
    }

    public func signOut() async {
        cachedToken = nil
        deleteStoredToken()
    }

    public func signIn() async throws {
        let config = try requireConfiguredSecrets()
        let endpoints = try requireEndpoints(from: config)

        let codeVerifier = Self.generateCodeVerifier()
        let codeChallenge = Self.codeChallenge(for: codeVerifier)
        let state = UUID().uuidString

        let callbackServer = try LoopbackOAuthServer()
        defer { callbackServer.stop() }
        let port = try await callbackServer.startAndWaitForPort()

        var redirectComponents = URLComponents()
        redirectComponents.scheme = "http"
        redirectComponents.host = "127.0.0.1"
        redirectComponents.port = Int(port)
        redirectComponents.path = "/oauth2callback"
        guard let redirectURI = redirectComponents.string else {
            throw CloudAssetProviderError.oauthCancelledOrFailed("无法构建本地回调地址")
        }

        guard var components = URLComponents(string: endpoints.authEndpoint) else {
            throw CloudAssetProviderError.missingEndpointConfig
        }
        components.queryItems = [
            URLQueryItem(name: "client_id", value: config.desktopClientId),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: endpoints.oauthScope),
            URLQueryItem(name: "access_type", value: "offline"),
            URLQueryItem(name: "prompt", value: "consent"),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "code_challenge", value: codeChallenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
        ]
        guard let authURL = components.url else {
            throw CloudAssetProviderError.oauthCancelledOrFailed("无法构建授权链接")
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = [authURL.absoluteString]
        try? process.run()

        let callback = try await callbackServer.waitForCallback(timeoutSeconds: 180)
        if let err = callback.error {
            throw CloudAssetProviderError.oauthCancelledOrFailed(err)
        }
        guard callback.state == state, let code = callback.code, !code.isEmpty else {
            throw CloudAssetProviderError.oauthCancelledOrFailed("回调校验失败或缺少授权码")
        }

        let token = try await exchangeAuthCode(
            code: code,
            codeVerifier: codeVerifier,
            redirectURI: redirectURI,
            config: config,
            endpoints: endpoints
        )
        saveToken(token)
    }

    public func fetchCatalogIfChanged(knownChecksum: String?) async throws -> (catalog: CloudEffectsCatalog, checksum: String)? {
        let config = try requireConfiguredSecrets()
        let endpoints = try requireEndpoints(from: config)
        let accessToken = try await validAccessToken(config: config, endpoints: endpoints)

        guard let catalogMeta = try await findFile(
            named: "catalog.json",
            inFolderId: config.vaultFolderId,
            accessToken: accessToken,
            endpoints: endpoints
        ) else {
            throw CloudAssetProviderError.catalogNotFound
        }

        let remoteChecksum = catalogMeta.md5Checksum ?? catalogMeta.id
        if let known = knownChecksum, !known.isEmpty, known == remoteChecksum {
            return nil
        }

        let data = try await downloadFileData(
            fileId: catalogMeta.id,
            accessToken: accessToken,
            endpoints: endpoints
        )
        let catalog = try JSONDecoder().decode(CloudEffectsCatalog.self, from: data)
        return (catalog, remoteChecksum)
    }

    public func downloadAsset(
        entry: CloudEffectCatalogEntry,
        to destinationURL: URL,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws {
        let config = try requireConfiguredSecrets()
        let endpoints = try requireEndpoints(from: config)
        let accessToken = try await validAccessToken(config: config, endpoints: endpoints)

        guard let fileId = entry.driveFileId, !fileId.isEmpty else {
            throw CloudAssetProviderError.invalidResponse("条目「\(entry.name)」缺少 driveFileId")
        }

        progress(0.1)
        let data = try await downloadFileData(
            fileId: fileId,
            accessToken: accessToken,
            endpoints: endpoints
        )
        progress(0.85)

        if let expectedMD5 = entry.md5Checksum, !expectedMD5.isEmpty {
            let actualMD5 = Self.md5Hex(of: data)
            if actualMD5.lowercased() != expectedMD5.lowercased() {
                throw CloudAssetProviderError.checksumMismatch(expected: expectedMD5, actual: actualMD5)
            }
        }

        let parent = destinationURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        try data.write(to: destinationURL, options: .atomic)
        progress(1.0)
    }

    public func uploadFile(
        data: Data,
        fileName: String,
        mimeType: String,
        subfolderName: String?
    ) async throws -> (fileId: String, md5Checksum: String?) {
        let config = try requireConfiguredSecrets()
        let endpoints = try requireEndpoints(from: config)
        let accessToken = try await validAccessToken(config: config, endpoints: endpoints)

        let targetFolderId: String
        if let subfolderName, !subfolderName.isEmpty {
            targetFolderId = try await ensureSubfolder(
                named: subfolderName,
                inFolderId: config.vaultFolderId,
                accessToken: accessToken,
                endpoints: endpoints
            )
        } else {
            targetFolderId = config.vaultFolderId
        }

        let existing = try await findFile(
            named: fileName,
            inFolderId: targetFolderId,
            accessToken: accessToken,
            endpoints: endpoints
        )

        let boundary = "VeyoBoundary-\(UUID().uuidString)"
        let metadataObj: [String: Any]
        let method: String
        let uploadURLString: String

        if let existing {
            metadataObj = ["name": fileName]
            method = "PATCH"
            uploadURLString = "\(endpoints.driveUploadBase)/files/\(existing.id)?uploadType=multipart&fields=id,name,md5Checksum,size"
        } else {
            metadataObj = ["name": fileName, "parents": [targetFolderId]]
            method = "POST"
            uploadURLString = "\(endpoints.driveUploadBase)/files?uploadType=multipart&fields=id,name,md5Checksum,size"
        }

        guard let url = URL(string: uploadURLString) else {
            throw CloudAssetProviderError.missingEndpointConfig
        }

        let metaData = try JSONSerialization.data(withJSONObject: metadataObj)
        var body = Data()
        body.append(Data("--\(boundary)\r\n".utf8))
        body.append(Data("Content-Type: application/json; charset=UTF-8\r\n\r\n".utf8))
        body.append(metaData)
        body.append(Data("\r\n--\(boundary)\r\n".utf8))
        body.append(Data("Content-Type: \(mimeType)\r\n\r\n".utf8))
        body.append(data)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))

        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        req.setValue("multipart/related; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        req.httpBody = body

        let (respData, response) = try await URLSession.shared.data(for: req)
        try Self.validateHTTPResponse(response, data: respData)
        let uploaded = try JSONDecoder().decode(DriveFileMetadata.self, from: respData)
        return (uploaded.id, uploaded.md5Checksum ?? Self.md5Hex(of: data))
    }

    // MARK: - Drive REST Helpers

    private func ensureSubfolder(
        named name: String,
        inFolderId parentId: String,
        accessToken: String,
        endpoints: ResolvedEndpoints
    ) async throws -> String {
        if let existing = try await findFile(
            named: name,
            inFolderId: parentId,
            mimeTypeFilter: "application/vnd.google-apps.folder",
            accessToken: accessToken,
            endpoints: endpoints
        ) {
            return existing.id
        }

        guard let url = URL(string: "\(endpoints.driveApiBase)/files?fields=id,name") else {
            throw CloudAssetProviderError.missingEndpointConfig
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        let payload: [String: Any] = [
            "name": name,
            "mimeType": "application/vnd.google-apps.folder",
            "parents": [parentId],
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, response) = try await URLSession.shared.data(for: req)
        try Self.validateHTTPResponse(response, data: data)
        let created = try JSONDecoder().decode(DriveFileMetadata.self, from: data)
        return created.id
    }

    private func findFile(
        named name: String,
        inFolderId folderId: String,
        mimeTypeFilter: String? = nil,
        accessToken: String,
        endpoints: ResolvedEndpoints
    ) async throws -> DriveFileMetadata? {
        let escapedName = name.replacingOccurrences(of: "'", with: "\\'")
        var q = "name = '\(escapedName)' and '\(folderId)' in parents and trashed = false"
        if let mimeTypeFilter {
            q += " and mimeType = '\(mimeTypeFilter)'"
        }
        guard var components = URLComponents(string: "\(endpoints.driveApiBase)/files") else {
            throw CloudAssetProviderError.missingEndpointConfig
        }
        components.queryItems = [
            URLQueryItem(name: "q", value: q),
            URLQueryItem(name: "fields", value: "files(id,name,md5Checksum,size)"),
            URLQueryItem(name: "pageSize", value: "5"),
        ]
        guard let url = components.url else {
            throw CloudAssetProviderError.missingEndpointConfig
        }

        var req = URLRequest(url: url)
        req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: req)
        try Self.validateHTTPResponse(response, data: data)
        let list = try JSONDecoder().decode(DriveFileListResponse.self, from: data)
        return list.files.first
    }

    private func downloadFileData(
        fileId: String,
        accessToken: String,
        endpoints: ResolvedEndpoints
    ) async throws -> Data {
        guard let url = URL(string: "\(endpoints.driveApiBase)/files/\(fileId)?alt=media") else {
            throw CloudAssetProviderError.missingEndpointConfig
        }
        var req = URLRequest(url: url)
        req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: req)
        try Self.validateHTTPResponse(response, data: data)
        return data
    }

    // MARK: - OAuth Token Exchange & Refresh

    private func validAccessToken(
        config: GoogleDriveSecretsConfig,
        endpoints: ResolvedEndpoints
    ) async throws -> String {
        guard let token = loadToken() else {
            throw CloudAssetProviderError.notAuthenticated
        }
        if token.expiresAt > Date().addingTimeInterval(60) {
            return token.accessToken
        }
        guard let refreshToken = token.refreshToken, !refreshToken.isEmpty else {
            throw CloudAssetProviderError.notAuthenticated
        }
        let refreshed = try await refreshAccessToken(
            refreshToken: refreshToken,
            config: config,
            endpoints: endpoints
        )
        saveToken(refreshed)
        return refreshed.accessToken
    }

    private func exchangeAuthCode(
        code: String,
        codeVerifier: String,
        redirectURI: String,
        config: GoogleDriveSecretsConfig,
        endpoints: ResolvedEndpoints
    ) async throws -> StoredToken {
        let params: [(String, String)] = [
            ("client_id", config.desktopClientId),
            ("client_secret", config.desktopClientSecret),
            ("code", code),
            ("code_verifier", codeVerifier),
            ("grant_type", "authorization_code"),
            ("redirect_uri", redirectURI),
        ]
        return try await postTokenRequest(params: params, existingRefreshToken: nil, endpoints: endpoints)
    }

    private func refreshAccessToken(
        refreshToken: String,
        config: GoogleDriveSecretsConfig,
        endpoints: ResolvedEndpoints
    ) async throws -> StoredToken {
        let params: [(String, String)] = [
            ("client_id", config.desktopClientId),
            ("client_secret", config.desktopClientSecret),
            ("refresh_token", refreshToken),
            ("grant_type", "refresh_token"),
        ]
        return try await postTokenRequest(params: params, existingRefreshToken: refreshToken, endpoints: endpoints)
    }

    private func postTokenRequest(
        params: [(String, String)],
        existingRefreshToken: String?,
        endpoints: ResolvedEndpoints
    ) async throws -> StoredToken {
        guard let url = URL(string: endpoints.tokenEndpoint) else {
            throw CloudAssetProviderError.missingEndpointConfig
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = Self.formURLEncodedBody(params)

        let (data, response) = try await URLSession.shared.data(for: req)
        try Self.validateHTTPResponse(response, data: data)
        let parsed = try JSONDecoder().decode(TokenResponse.self, from: data)
        return StoredToken(
            accessToken: parsed.access_token,
            refreshToken: parsed.refresh_token ?? existingRefreshToken,
            expiresAt: Date().addingTimeInterval(TimeInterval(parsed.expires_in))
        )
    }

    // MARK: - Config Validation

    private func requireConfiguredSecrets() throws -> GoogleDriveSecretsConfig {
        guard let loaded = LocalSecretsLoader.loadGoogleDriveConfig(),
              loaded.config.isConfigured else {
            throw CloudAssetProviderError.missingLocalSecrets
        }
        return loaded.config
    }

    private func requireEndpoints(from config: GoogleDriveSecretsConfig) throws -> ResolvedEndpoints {
        guard config.hasEndpointsConfigured,
              let auth = config.authEndpoint?.trimmingCharacters(in: .whitespacesAndNewlines),
              let token = config.tokenEndpoint?.trimmingCharacters(in: .whitespacesAndNewlines),
              let api = config.driveApiBase?.trimmingCharacters(in: .whitespacesAndNewlines),
              let upload = config.driveUploadBase?.trimmingCharacters(in: .whitespacesAndNewlines),
              let scope = config.oauthScope?.trimmingCharacters(in: .whitespacesAndNewlines) else {
            throw CloudAssetProviderError.missingEndpointConfig
        }
        return ResolvedEndpoints(
            authEndpoint: auth,
            tokenEndpoint: token,
            driveApiBase: api.hasSuffix("/") ? String(api.dropLast()) : api,
            driveUploadBase: upload.hasSuffix("/") ? String(upload.dropLast()) : upload,
            oauthScope: scope
        )
    }

    // MARK: - Local Private Token Storage (App Support, 0600, Outside Git Repo)

    private static func tokenFileURL() -> URL? {
        let fm = FileManager.default
        guard let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        return appSupport
            .appendingPathComponent("Veyo", isDirectory: true)
            .appendingPathComponent("CloudEffects", isDirectory: true)
            .appendingPathComponent("gdrive_oauth_token.json")
    }

    private func loadToken() -> StoredToken? {
        if let cachedToken { return cachedToken }
        guard let url = Self.tokenFileURL(),
              let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(StoredToken.self, from: data) else {
            return nil
        }
        cachedToken = decoded
        return decoded
    }

    private func saveToken(_ token: StoredToken) {
        cachedToken = token
        guard let url = Self.tokenFileURL(),
              let data = try? JSONEncoder().encode(token) else {
            return
        }
        let fm = FileManager.default
        let dir = url.deletingLastPathComponent()
        try? fm.createDirectory(
            at: dir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try? data.write(to: url, options: .atomic)
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    private func deleteStoredToken() {
        if let url = Self.tokenFileURL() {
            try? FileManager.default.removeItem(at: url)
        }
        // Clean up any legacy login Keychain item without prompting.
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: legacyKeychainService,
            kSecAttrAccount as String: legacyKeychainAccount,
        ]
        SecItemDelete(query as CFDictionary)
    }

    // MARK: - Crypto & HTTP Utilities

    private static func validateHTTPResponse(_ response: URLResponse, data: Data) throws {
        guard let http = response as? HTTPURLResponse else {
            throw CloudAssetProviderError.networkFailure("无效的 HTTP 响应")
        }
        guard (200..<300).contains(http.statusCode) else {
            let body = String(data: data.prefix(300), encoding: .utf8) ?? ""
            throw CloudAssetProviderError.invalidResponse("HTTP \(http.statusCode): \(body)")
        }
    }

    private static func formURLEncodedBody(_ items: [(String, String)]) -> Data {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&+=?")
        let encoded = items.map { key, value -> String in
            let k = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
            let v = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
            return "\(k)=\(v)"
        }.joined(separator: "&")
        return Data(encoded.utf8)
    }

    private static func generateCodeVerifier() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return base64URL(Data(bytes))
    }

    private static func codeChallenge(for verifier: String) -> String {
        let digest = SHA256.hash(data: Data(verifier.utf8))
        return base64URL(Data(digest))
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    public nonisolated static func md5Hex(of data: Data) -> String {
        let digest = Insecure.MD5.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - Localhost Loopback OAuth Callback Server

private final class LoopbackOAuthServer: @unchecked Sendable {
    struct CallbackResult: Sendable {
        let code: String?
        let state: String?
        let error: String?
    }

    private let queue = DispatchQueue(label: "com.weiweng.veyo.oauth.loopback")
    private let listener: NWListener
    private var portContinuation: CheckedContinuation<UInt16, Error>?
    private var callbackContinuation: CheckedContinuation<CallbackResult, Error>?
    private var didFinishCallback = false

    init() throws {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: .any)
        self.listener = try NWListener(using: params)
    }

    func startAndWaitForPort() async throws -> UInt16 {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [weak self] in
                guard let self else {
                    continuation.resume(throwing: CloudAssetProviderError.oauthCancelledOrFailed("授权服务已释放"))
                    return
                }
                self.portContinuation = continuation
                self.listener.stateUpdateHandler = { [weak self] state in
                    guard let self else { return }
                    switch state {
                    case .ready:
                        if let port = self.listener.port?.rawValue, let cont = self.portContinuation {
                            self.portContinuation = nil
                            cont.resume(returning: port)
                        }
                    case .failed(let err):
                        if let cont = self.portContinuation {
                            self.portContinuation = nil
                            cont.resume(throwing: CloudAssetProviderError.oauthCancelledOrFailed(err.localizedDescription))
                        }
                    default:
                        break
                    }
                }
                self.listener.newConnectionHandler = { [weak self] connection in
                    self?.handleConnection(connection)
                }
                self.listener.start(queue: self.queue)
            }
        }
    }

    func waitForCallback(timeoutSeconds: UInt64) async throws -> CallbackResult {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [weak self] in
                guard let self else {
                    continuation.resume(throwing: CloudAssetProviderError.oauthCancelledOrFailed("授权服务已释放"))
                    return
                }
                self.callbackContinuation = continuation
                self.queue.asyncAfter(deadline: .now() + .seconds(Int(timeoutSeconds))) { [weak self] in
                    guard let self, !self.didFinishCallback, let cont = self.callbackContinuation else { return }
                    self.didFinishCallback = true
                    self.callbackContinuation = nil
                    cont.resume(throwing: CloudAssetProviderError.oauthCancelledOrFailed("等待浏览器授权超时"))
                }
            }
        }
    }

    func stop() {
        queue.async {
            self.listener.cancel()
        }
    }

    private func handleConnection(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, _, _ in
            guard let self else { return }
            let requestLine = data
                .flatMap { String(data: $0, encoding: .utf8) }?
                .components(separatedBy: "\r\n")
                .first ?? ""
            let parts = requestLine.split(separator: " ")
            let pathAndQuery = parts.count >= 2 ? String(parts[1]) : "/"
            var parsed = URLComponents()
            parsed.scheme = "http"
            parsed.host = "127.0.0.1"
            if let qIdx = pathAndQuery.firstIndex(of: "?") {
                parsed.path = String(pathAndQuery[..<qIdx])
                parsed.percentEncodedQuery = String(pathAndQuery[pathAndQuery.index(after: qIdx)...])
            } else {
                parsed.path = pathAndQuery
            }
            let items = parsed.queryItems ?? []
            let code = items.first(where: { $0.name == "code" })?.value
            let state = items.first(where: { $0.name == "state" })?.value
            let error = items.first(where: { $0.name == "error" })?.value

            let html = """
            <!doctype html><html><meta charset="utf-8"><body style="font-family:-apple-system,sans-serif;background:#161618;color:#eee;display:flex;align-items:center;justify-content:center;height:100vh;margin:0">
            <div style="text-align:center"><h2>Veyo 已收到授权回调</h2><p style="color:#aaa">你可以关闭此标签页并返回 Veyo。</p></div>
            </body></html>
            """
            let httpResp = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(html.utf8.count)\r\nConnection: close\r\n\r\n\(html)"
            connection.send(content: Data(httpResp.utf8), completion: .contentProcessed { _ in
                connection.cancel()
            })

            if !self.didFinishCallback, let cont = self.callbackContinuation {
                self.didFinishCallback = true
                self.callbackContinuation = nil
                cont.resume(returning: CallbackResult(code: code, state: state, error: error))
            }
        }
    }
}
