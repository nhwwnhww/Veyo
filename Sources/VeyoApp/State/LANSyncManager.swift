import EditEngine
import Foundation
import ImageIO
import Network
import UniformTypeIdentifiers

struct LANSyncPeer: Identifiable, Equatable {
    let id: String
    var name: String
    var platform: LANSyncPlatform
    var endpoint: NWEndpoint
    var projects: [LANSyncProjectSummary]
    var lastSeen: Date

    static func == (lhs: LANSyncPeer, rhs: LANSyncPeer) -> Bool {
        lhs.id == rhs.id &&
        lhs.name == rhs.name &&
        lhs.platform == rhs.platform &&
        lhs.projects == rhs.projects
    }
}

@MainActor
final class LANSyncManager: ObservableObject {
    @Published var isListening: Bool = false
    @Published var discoveredPeers: [LANSyncPeer] = []
    @Published var isSyncing: Bool = false
    @Published var syncProgressText: String?
    @Published var lastStatusMessage: String?
    @Published var lastErrorMessage: String?

    let deviceID: String
    let deviceName: String

    private let networkQueue = DispatchQueue(label: "com.veyo.desktop.lansync", qos: .userInitiated)
    private var listener: NWListener?
    private var browser: NWBrowser?
    private weak var appState: AppState?
    private var autoPushTask: Task<Void, Never>?
    private var suppressAutoPushUntil: Date = .distantPast
    private var presetSyncedPeerIDs: Set<String> = []

    init() {
        let key = "com.veyo.lansync.deviceID"
        if let saved = UserDefaults.standard.string(forKey: key), !saved.isEmpty {
            self.deviceID = saved
        } else {
            let newID = UUID().uuidString
            UserDefaults.standard.set(newID, forKey: key)
            self.deviceID = newID
        }
        self.deviceName = Host.current().localizedName ?? "Veyo Mac"
    }

    func start(appState: AppState) {
        self.appState = appState
        guard listener == nil else { return }
        startListener()
        startBrowser()
    }

    func stop() {
        listener?.cancel()
        listener = nil
        browser?.cancel()
        browser = nil
        isListening = false
    }

    func refreshPeers() {
        lastErrorMessage = nil
        lastStatusMessage = nil
        browser?.cancel()
        browser = nil
        startBrowser()
        for peer in discoveredPeers {
            Task { await probePeer(endpoint: peer.endpoint, fallbackName: peer.name) }
        }
    }

    // MARK: - Bonjour Listener & Browser

    private func startListener() {
        do {
            let params = NWParameters.tcp
            params.includePeerToPeer = true
            let newListener = try NWListener(using: params)
            newListener.service = NWListener.Service(
                name: deviceName,
                type: VeyoLANSyncConstants.bonjourServiceType
            )
            newListener.stateUpdateHandler = { [weak self] state in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    switch state {
                    case .ready:
                        self.isListening = true
                    case .failed(let err):
                        self.isListening = false
                        self.lastErrorMessage = "局域网服务启动失败：\(err.localizedDescription)"
                    case .cancelled:
                        self.isListening = false
                    default:
                        break
                    }
                }
            }
            newListener.newConnectionHandler = { [weak self] connection in
                Task { @MainActor [weak self] in
                    self?.handleIncomingConnection(connection)
                }
            }
            newListener.start(queue: networkQueue)
            self.listener = newListener
        } catch {
            lastErrorMessage = "无法启动局域网监听：\(error.localizedDescription)"
        }
    }

    private func startBrowser() {
        let params = NWParameters.tcp
        params.includePeerToPeer = true
        let descriptor = NWBrowser.Descriptor.bonjour(
            type: VeyoLANSyncConstants.bonjourServiceType,
            domain: nil
        )
        let newBrowser = NWBrowser(for: descriptor, using: params)
        newBrowser.browseResultsChangedHandler = { [weak self] results, _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                var activeEndpoints: Set<String> = []
                for result in results {
                    guard case let .service(name, _, _, _) = result.endpoint else { continue }
                    if name == self.deviceName { continue }
                    let key = name
                    activeEndpoints.insert(key)
                    if !self.discoveredPeers.contains(where: { $0.name == name }) {
                        Task { await self.probePeer(endpoint: result.endpoint, fallbackName: name) }
                    }
                }
                let removedIDs = Set(self.discoveredPeers.filter { !activeEndpoints.contains($0.name) }.map(\.id))
                self.discoveredPeers.removeAll { !activeEndpoints.contains($0.name) }
                self.presetSyncedPeerIDs.subtract(removedIDs)
            }
        }
        newBrowser.start(queue: networkQueue)
        self.browser = newBrowser
    }

    // MARK: - Incoming Server Loop

    private func handleIncomingConnection(_ connection: NWConnection) {
        connection.start(queue: networkQueue)
        Task { [weak self] in
            guard let self else {
                connection.cancel()
                return
            }
            do {
                try await Self.waitUntilReady(connection)
                while true {
                    let (header, _) = try await LANSyncFramer.receiveFrame(from: connection)
                    switch header.kind {
                    case .hello:
                        let myProjects = self.buildLocalProjectSummaries()
                        let reply = LANSyncFrameHeader(
                            kind: .hello,
                            deviceID: self.deviceID,
                            deviceName: self.deviceName,
                            platform: .macOS,
                            projects: myProjects
                        )
                        try await LANSyncFramer.send(header: reply, over: connection)

                    case .requestProjectPack:
                        if let pack = self.buildCurrentDesktopPack() {
                            let reply = LANSyncFrameHeader(
                                kind: .projectPack,
                                deviceID: self.deviceID,
                                deviceName: self.deviceName,
                                platform: .macOS,
                                projectID: pack.projectID,
                                projectName: pack.projectName,
                                handoffPack: pack
                            )
                            try await LANSyncFramer.send(header: reply, over: connection)
                        } else {
                            let errReply = LANSyncFrameHeader(
                                kind: .error,
                                deviceID: self.deviceID,
                                deviceName: self.deviceName,
                                platform: .macOS,
                                message: "Mac 当前没有打开的相册"
                            )
                            try await LANSyncFramer.send(header: errReply, over: connection)
                        }

                    case .projectPack:
                        if let pack = header.handoffPack {
                            let ack = LANSyncFrameHeader(
                                kind: .ack,
                                deviceID: self.deviceID,
                                deviceName: self.deviceName,
                                platform: .macOS,
                                message: "Mac 已收到相册「\(pack.projectName)」"
                            )
                            try await LANSyncFramer.send(header: ack, over: connection)
                            await MainActor.run {
                                self.appState?.receiveHandoffPackFromLAN(
                                    pack,
                                    peerName: header.deviceName,
                                    peerID: header.deviceID,
                                    peerPlatform: header.platform
                                )
                            }
                        }

                    case .requestPreviewImage:
                        let requestedName = (header.filename ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !requestedName.isEmpty else {
                            let errReply = LANSyncFrameHeader(
                                kind: .error,
                                deviceID: self.deviceID,
                                deviceName: self.deviceName,
                                platform: .macOS,
                                projectID: header.projectID,
                                filename: header.filename,
                                message: "缺少请求的照片文件名"
                            )
                            try await LANSyncFramer.send(header: errReply, over: connection)
                            continue
                        }

                        let matchedPhoto = self.appState?.photos.first(where: { $0.filename == requestedName })
                            ?? self.appState?.photos.first(where: { $0.filename.caseInsensitiveCompare(requestedName) == .orderedSame })

                        guard let photo = matchedPhoto else {
                            let errReply = LANSyncFrameHeader(
                                kind: .error,
                                deviceID: self.deviceID,
                                deviceName: self.deviceName,
                                platform: .macOS,
                                projectID: header.projectID,
                                filename: requestedName,
                                message: "Mac 当前相册中未找到照片：\(requestedName)"
                            )
                            try await LANSyncFramer.send(header: errReply, over: connection)
                            continue
                        }

                        let photoID = photo.id
                        let photoURL = photo.url
                        let photoFilename = photo.filename
                        let photoSettings = photo.settings
                        let workspaceDir = self.appState?.workspaceDirectory

                        let jpegData = await Task.detached(priority: .userInitiated) {
                            Self.loadOrGeneratePreviewJPEG(
                                photoID: photoID,
                                photoURL: photoURL,
                                settings: photoSettings,
                                workspaceDir: workspaceDir
                            )
                        }.value

                        if let jpegData, !jpegData.isEmpty {
                            let reply = LANSyncFrameHeader(
                                kind: .previewImageData,
                                deviceID: self.deviceID,
                                deviceName: self.deviceName,
                                platform: .macOS,
                                projectID: header.projectID,
                                projectName: header.projectName,
                                filename: photoFilename
                            )
                            try await LANSyncFramer.send(header: reply, payload: jpegData, over: connection)
                        } else {
                            let errReply = LANSyncFrameHeader(
                                kind: .error,
                                deviceID: self.deviceID,
                                deviceName: self.deviceName,
                                platform: .macOS,
                                projectID: header.projectID,
                                filename: photoFilename,
                                message: "无法为「\(photoFilename)」生成 2048px 预览图"
                            )
                            try await LANSyncFramer.send(header: errReply, over: connection)
                        }

                    case .requestMediaFile:
                        let requestedName = (header.filename ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !requestedName.isEmpty else {
                            let errReply = LANSyncFrameHeader(
                                kind: .error,
                                deviceID: self.deviceID,
                                deviceName: self.deviceName,
                                platform: .macOS,
                                projectID: header.projectID,
                                filename: header.filename,
                                message: "缺少请求的媒体文件名"
                            )
                            try await LANSyncFramer.send(header: errReply, over: connection)
                            continue
                        }

                        let matchedPhotoURL = self.appState?.photos.first(where: { $0.filename == requestedName })?.url
                            ?? self.appState?.photos.first(where: { $0.filename.caseInsensitiveCompare(requestedName) == .orderedSame })?.url
                        let matchedVideoURL = self.appState?.videoWorkspace.videos.first(where: { $0.filename == requestedName })?.url
                            ?? self.appState?.videoWorkspace.videos.first(where: { $0.filename.caseInsensitiveCompare(requestedName) == .orderedSame })?.url

                        guard let fileURL = matchedPhotoURL ?? matchedVideoURL else {
                            let errReply = LANSyncFrameHeader(
                                kind: .error,
                                deviceID: self.deviceID,
                                deviceName: self.deviceName,
                                platform: .macOS,
                                projectID: header.projectID,
                                filename: requestedName,
                                message: "Mac 当前相册中未找到原片：\(requestedName)"
                            )
                            try await LANSyncFramer.send(header: errReply, over: connection)
                            continue
                        }

                        let mediaData = await Task.detached(priority: .userInitiated) {
                            try? Data(contentsOf: fileURL)
                        }.value

                        if let mediaData, !mediaData.isEmpty {
                            let reply = LANSyncFrameHeader(
                                kind: .mediaFileData,
                                deviceID: self.deviceID,
                                deviceName: self.deviceName,
                                platform: .macOS,
                                projectID: header.projectID,
                                projectName: header.projectName,
                                filename: fileURL.lastPathComponent
                            )
                            try await LANSyncFramer.send(header: reply, payload: mediaData, over: connection)
                        } else {
                            let errReply = LANSyncFrameHeader(
                                kind: .error,
                                deviceID: self.deviceID,
                                deviceName: self.deviceName,
                                platform: .macOS,
                                projectID: header.projectID,
                                filename: fileURL.lastPathComponent,
                                message: "无法读取 Mac 原片文件：\(fileURL.lastPathComponent)"
                            )
                            try await LANSyncFramer.send(header: errReply, over: connection)
                        }

                    case .syncPresets:
                        do {
                            let result = try UserPhotoPresetStore.mergeAndSave(remote: header.presets ?? [])
                            let reply = LANSyncFrameHeader(
                                kind: .syncPresets,
                                deviceID: self.deviceID,
                                deviceName: self.deviceName,
                                platform: .macOS,
                                presets: result.merged
                            )
                            try await LANSyncFramer.send(header: reply, over: connection)
                            if result.addedCount > 0 || result.updatedCount > 0 || result.deletedCount > 0 {
                                var parts: [String] = []
                                if result.addedCount > 0 { parts.append("新增 \(result.addedCount) 个") }
                                if result.updatedCount > 0 { parts.append("更新 \(result.updatedCount) 个") }
                                if result.deletedCount > 0 { parts.append("移除 \(result.deletedCount) 个") }
                                let msg = "已同步预设：\(parts.joined(separator: "，"))（当前可用 \(result.activeMerged.count) 个）"
                                self.lastStatusMessage = msg
                                self.appState?.showToast(msg)
                            }
                        } catch {
                            let errReply = LANSyncFrameHeader(
                                kind: .error,
                                deviceID: self.deviceID,
                                deviceName: self.deviceName,
                                platform: .macOS,
                                message: "Mac 保存自定义预设失败：\(error.localizedDescription)"
                            )
                            try await LANSyncFramer.send(header: errReply, over: connection)
                        }

                    default:
                        break
                    }
                    if header.kind != .hello && header.kind != .requestProjectPack && header.kind != .projectPack && header.kind != .requestPreviewImage && header.kind != .requestMediaFile && header.kind != .syncPresets {
                        break
                    }
                }
            } catch {
                // Connection closed normally after request/response exchange
            }
            // Delay closing connection by 200ms after contentProcessed so Windows/Qt sockets finish draining response frames.
            try? await Task.sleep(for: .milliseconds(200))
            connection.cancel()
        }
    }

    // MARK: - Outgoing Client Operations

    private func probePeer(endpoint: NWEndpoint, fallbackName: String) async {
        let params = NWParameters.tcp
        params.includePeerToPeer = true
        let connection = NWConnection(to: endpoint, using: params)
        connection.start(queue: networkQueue)
        defer { connection.cancel() }

        do {
            try await Self.waitUntilReady(connection)
            let hello = LANSyncFrameHeader(
                kind: .hello,
                deviceID: deviceID,
                deviceName: deviceName,
                platform: .macOS,
                projects: buildLocalProjectSummaries()
            )
            try await LANSyncFramer.send(header: hello, over: connection)
            let (reply, _) = try await LANSyncFramer.receiveFrame(from: connection)
            guard reply.deviceID != deviceID else { return }

            let peer = LANSyncPeer(
                id: reply.deviceID,
                name: reply.deviceName.isEmpty ? fallbackName : reply.deviceName,
                platform: reply.platform,
                endpoint: endpoint,
                projects: reply.projects ?? [],
                lastSeen: Date()
            )
            if let idx = discoveredPeers.firstIndex(where: { $0.id == peer.id }) {
                discoveredPeers[idx] = peer
            } else {
                discoveredPeers.append(peer)
            }
            if !presetSyncedPeerIDs.contains(peer.id) {
                presetSyncedPeerIDs.insert(peer.id)
                Task { await self.syncPresetsWithPeer(peer, silent: true) }
            }
        } catch {
            // Peer may not be ready yet; silently ignore probe failure
        }
    }

    func pullProjectFromPeer(_ peer: LANSyncPeer, project: LANSyncProjectSummary) async {
        isSyncing = true
        lastErrorMessage = nil
        lastStatusMessage = nil
        syncProgressText = "正在从 \(peer.name) 拉取「\(project.name)」索引与编辑…"
        defer {
            isSyncing = false
            syncProgressText = nil
        }

        let params = NWParameters.tcp
        params.includePeerToPeer = true
        let connection = NWConnection(to: peer.endpoint, using: params)
        connection.start(queue: networkQueue)
        defer { connection.cancel() }

        do {
            try await Self.waitUntilReady(connection)
            let req = LANSyncFrameHeader(
                kind: .requestProjectPack,
                deviceID: deviceID,
                deviceName: deviceName,
                platform: .macOS,
                projectID: project.id,
                projectName: project.name
            )
            try await LANSyncFramer.send(header: req, over: connection)
            let (reply, _) = try await LANSyncFramer.receiveFrame(from: connection)
            if reply.kind == .projectPack, let pack = reply.handoffPack {
                syncProgressText = "正在自动统一相册「\(pack.projectName)」并拉取缺失原片…"
                await appState?.unifyAlbumFromLAN(
                    pack,
                    peerName: peer.name,
                    peerID: peer.id,
                    peerPlatform: peer.platform,
                    isExplicitPull: true
                )
                lastStatusMessage = "已一键拉取并统一「\(pack.projectName)」"
            } else {
                lastErrorMessage = reply.message ?? "未能从 \(peer.name) 获取相册数据"
            }
        } catch {
            lastErrorMessage = "拉取失败：\(error.localizedDescription)"
        }
    }

    func bidirectionalSyncWithPeer(_ peer: LANSyncPeer, project: LANSyncProjectSummary) async {
        guard let appState, appState.hasValidWorkspaceDirectory else {
            lastErrorMessage = "请先在 Mac 打开要同步的相册"
            return
        }
        isSyncing = true
        lastErrorMessage = nil
        lastStatusMessage = nil
        syncProgressText = "1/3 正在从 \(peer.name) 拉取「\(project.name)」最新改动…"
        defer {
            isSyncing = false
            syncProgressText = nil
        }

        do {
            let remotePack = try await fetchProjectPack(from: peer, project: project)
            syncProgressText = "2/3 正在按字段级时间戳合并到 Mac（并自动扫描 U 盘新原片）…"
            let mergeResult = await appState.applyBidirectionalMergeFromMobilePack(
                remotePack,
                sourceDeviceName: peer.name,
                sourcePlatform: peer.platform,
                sourcePeerID: peer.id,
                pullMissingOriginalsFromLAN: true
            )

            guard let desktopPack = buildCurrentDesktopPack(
                overrideProjectID: project.id,
                overrideAlbumSyncID: remotePack.effectiveAlbumSyncID
            ) else {
                lastErrorMessage = "无法构建 Mac 相册同步包"
                return
            }

            syncProgressText = "3/3 正在将最新合并结果回推到 \(peer.name)…"
            let remoteReplyMsg = try await sendProjectPack(desktopPack, to: peer)

            let macUpdated = mergeResult.updatedPhotos + mergeResult.updatedVideos
            var parts: [String] = []
            if mergeResult.linkedFromUSB > 0 {
                parts.append("U 盘自动直连 \(mergeResult.linkedFromUSB) 个新原片")
            }
            if macUpdated > 0 {
                parts.append("Mac 更新 \(macUpdated) 项")
            }
            if let remoteReplyMsg, !remoteReplyMsg.isEmpty {
                parts.append(remoteReplyMsg)
            }
            let peerLabel = "\(peer.name)（\(peer.platform.displayName)）"
            let summary = parts.isEmpty
                ? "与 \(peerLabel) 双向同步完成：两端已是最新一致"
                : "与 \(peerLabel) 双向同步完成：\(parts.joined(separator: "；"))"
            lastStatusMessage = summary
            appState.showToast(summary)
        } catch {
            lastErrorMessage = "双向同步失败：\(error.localizedDescription)"
        }
    }

    func suppressAutoPush(for seconds: TimeInterval) {
        let target = Date().addingTimeInterval(seconds)
        if target > suppressAutoPushUntil {
            suppressAutoPushUntil = target
        }
    }

    /// Silently broadcasts local edits (ratings/grades) to ALL online LAN peers (Windows/iOS/Mac)
    /// after an 800ms debounce so every online device stays continuously unified.
    func scheduleSilentAutoPushIfOnline() {
        guard Date() >= suppressAutoPushUntil, !isSyncing else { return }
        guard let appState, appState.hasValidWorkspaceDirectory, appState.workspaceDirectory != nil else { return }
        guard !discoveredPeers.isEmpty else { return }

        autoPushTask?.cancel()
        autoPushTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(800))
            } catch {
                return
            }
            guard let self, !Task.isCancelled, !self.isSyncing, Date() >= self.suppressAutoPushUntil else { return }
            guard let appState = self.appState, let dir = appState.workspaceDirectory else { return }
            let dirName = dir.lastPathComponent
            let linkedID = appState.linkedMobileProjectID
            let syncID = appState.ensureAlbumSyncID()
            let peers = self.discoveredPeers

            for peer in peers {
                guard !Task.isCancelled, !self.isSyncing, Date() >= self.suppressAutoPushUntil else { return }
                let matchedSummary = peer.projects.first(where: { $0.effectiveAlbumSyncID == syncID })
                    ?? linkedID.flatMap { lid in peer.projects.first(where: { $0.id == lid || $0.albumSyncID == lid }) }
                    ?? peer.projects.first(where: { $0.name.caseInsensitiveCompare(dirName) == .orderedSame })
                let targetProjectID = matchedSummary?.id ?? appState.linkedMobileProjectID ?? syncID
                let targetAlbumSyncID = matchedSummary?.effectiveAlbumSyncID ?? syncID
                guard let pack = self.buildCurrentDesktopPack(
                    overrideProjectID: targetProjectID,
                    overrideAlbumSyncID: targetAlbumSyncID
                ) else { continue }
                _ = try? await self.sendProjectPack(pack, to: peer)
            }
        }
    }

    private func fetchProjectPack(from peer: LANSyncPeer, project: LANSyncProjectSummary) async throws -> VeyoHandoffPack {
        let params = NWParameters.tcp
        params.includePeerToPeer = true
        let connection = NWConnection(to: peer.endpoint, using: params)
        connection.start(queue: networkQueue)
        defer { connection.cancel() }

        try await Self.waitUntilReady(connection)
        let req = LANSyncFrameHeader(
            kind: .requestProjectPack,
            deviceID: deviceID,
            deviceName: deviceName,
            platform: .macOS,
            projectID: project.id,
            projectName: project.name
        )
        try await LANSyncFramer.send(header: req, over: connection)
        let (reply, _) = try await LANSyncFramer.receiveFrame(from: connection)
        if reply.kind == .projectPack, let pack = reply.handoffPack {
            return pack
        }
        throw NSError(
            domain: "VeyoLANSync",
            code: -10,
            userInfo: [NSLocalizedDescriptionKey: reply.message ?? "未能从 \(peer.name) 获取相册数据"]
        )
    }

    private func sendProjectPack(_ pack: VeyoHandoffPack, to peer: LANSyncPeer) async throws -> String? {
        let params = NWParameters.tcp
        params.includePeerToPeer = true
        let connection = NWConnection(to: peer.endpoint, using: params)
        connection.start(queue: networkQueue)
        defer { connection.cancel() }

        try await Self.waitUntilReady(connection)
        let frame = LANSyncFrameHeader(
            kind: .projectPack,
            deviceID: deviceID,
            deviceName: deviceName,
            platform: .macOS,
            projectID: pack.projectID,
            projectName: pack.projectName,
            handoffPack: pack
        )
        try await LANSyncFramer.send(header: frame, over: connection)
        let (reply, _) = try await LANSyncFramer.receiveFrame(from: connection)
        if reply.kind == .ack {
            return reply.message
        }
        throw NSError(
            domain: "VeyoLANSync",
            code: -11,
            userInfo: [NSLocalizedDescriptionKey: reply.message ?? "推送未被 \(peer.name) 确认"]
        )
    }

    func pushCurrentProjectToPeer(_ peer: LANSyncPeer) async {
        guard let pack = buildCurrentDesktopPack() else {
            lastErrorMessage = "请先在 Mac 打开一个相册再推送到 \(peer.name)"
            return
        }
        isSyncing = true
        lastErrorMessage = nil
        lastStatusMessage = nil
        syncProgressText = "正在推送「\(pack.projectName)」编辑到 \(peer.name)…"
        defer {
            isSyncing = false
            syncProgressText = nil
        }

        let params = NWParameters.tcp
        params.includePeerToPeer = true
        let connection = NWConnection(to: peer.endpoint, using: params)
        connection.start(queue: networkQueue)
        defer { connection.cancel() }

        do {
            try await Self.waitUntilReady(connection)
            let frame = LANSyncFrameHeader(
                kind: .projectPack,
                deviceID: deviceID,
                deviceName: deviceName,
                platform: .macOS,
                projectID: pack.projectID,
                projectName: pack.projectName,
                handoffPack: pack
            )
            try await LANSyncFramer.send(header: frame, over: connection)
            let (reply, _) = try await LANSyncFramer.receiveFrame(from: connection)
            if reply.kind == .ack {
                let msg = reply.message ?? "已推送编辑到 \(peer.name)（\(peer.platform.displayName)）"
                lastStatusMessage = msg
                appState?.showToast(msg)
            } else {
                lastErrorMessage = reply.message ?? "推送未被 \(peer.name) 确认"
            }
        } catch {
            lastErrorMessage = "推送失败：\(error.localizedDescription)"
        }
    }

    func pullOriginalMediaFiles(
        from peer: LANSyncPeer,
        projectID: UUID,
        filenames: [String],
        into destinationDirectory: URL
    ) async -> [URL] {
        guard !filenames.isEmpty else { return [] }
        let wasSyncing = isSyncing
        if !wasSyncing {
            isSyncing = true
            lastErrorMessage = nil
            lastStatusMessage = nil
        }
        defer {
            if !wasSyncing {
                isSyncing = false
                syncProgressText = nil
            }
        }

        try? FileManager.default.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)

        let params = NWParameters.tcp
        params.includePeerToPeer = true
        let connection = NWConnection(to: peer.endpoint, using: params)
        connection.start(queue: networkQueue)
        defer { connection.cancel() }

        var savedURLs: [URL] = []
        do {
            try await Self.waitUntilReady(connection)
            for (index, filename) in filenames.enumerated() {
                syncProgressText = "正在从 \(peer.name) 拉取原片 \(index + 1)/\(filenames.count)：\(filename)"
                let req = LANSyncFrameHeader(
                    kind: .requestMediaFile,
                    deviceID: deviceID,
                    deviceName: deviceName,
                    platform: .macOS,
                    projectID: projectID,
                    filename: filename
                )
                try await LANSyncFramer.send(header: req, over: connection)
                let (reply, payload) = try await LANSyncFramer.receiveFrame(from: connection)
                if reply.kind == .mediaFileData, !payload.isEmpty {
                    let safeName = URL(fileURLWithPath: reply.filename ?? filename).lastPathComponent
                    let targetURL = destinationDirectory.appendingPathComponent(safeName)
                    try payload.write(to: targetURL, options: .atomic)
                    savedURLs.append(targetURL)
                }
            }
        } catch {
            lastErrorMessage = "拉取原片中断：\(error.localizedDescription)"
        }
        return savedURLs
    }

    func syncPresetsWithPeer(_ peer: LANSyncPeer, silent: Bool = false) async {
        if !silent {
            isSyncing = true
            lastErrorMessage = nil
            lastStatusMessage = nil
            syncProgressText = "正在与 \(peer.name) 同步自定义预设…"
        }
        defer {
            if !silent {
                isSyncing = false
                syncProgressText = nil
            }
        }

        let localPresets = UserPhotoPresetStore.load()
        let params = NWParameters.tcp
        params.includePeerToPeer = true
        let connection = NWConnection(to: peer.endpoint, using: params)
        connection.start(queue: networkQueue)
        defer { connection.cancel() }

        do {
            try await Self.waitUntilReady(connection)
            let req = LANSyncFrameHeader(
                kind: .syncPresets,
                deviceID: deviceID,
                deviceName: deviceName,
                platform: .macOS,
                presets: localPresets
            )
            try await LANSyncFramer.send(header: req, over: connection)
            let (reply, _) = try await LANSyncFramer.receiveFrame(from: connection)
            if reply.kind == .syncPresets {
                let result = try UserPhotoPresetStore.mergeAndSave(remote: reply.presets ?? [])
                let activeCount = result.activeMerged.count
                let hasChanges = result.addedCount > 0 || result.updatedCount > 0 || result.deletedCount > 0
                if hasChanges || !silent {
                    let summary: String
                    if !hasChanges {
                        summary = "预设已是最新（共 \(activeCount) 个）"
                    } else {
                        var parts: [String] = []
                        if result.addedCount > 0 { parts.append("新增 \(result.addedCount) 个") }
                        if result.updatedCount > 0 { parts.append("更新 \(result.updatedCount) 个") }
                        if result.deletedCount > 0 { parts.append("移除 \(result.deletedCount) 个") }
                        summary = "预设同步完成：\(parts.joined(separator: "，"))（共 \(activeCount) 个）"
                    }
                    lastStatusMessage = summary
                    appState?.showToast(summary)
                }
            } else if !silent {
                lastErrorMessage = reply.message ?? "预设同步未收到对端有效响应"
            }
        } catch {
            if !silent {
                lastErrorMessage = "同步预设失败：\(error.localizedDescription)"
            }
        }
    }

    // MARK: - Helpers

    nonisolated private static func loadOrGeneratePreviewJPEG(
        photoID: UUID,
        photoURL: URL,
        settings: EditSettings,
        workspaceDir: URL?
    ) -> Data? {
        if let dir = workspaceDir {
            let fingerprint = PreviewPyramidStore.settingsFingerprint(settings, showBeforeAfter: false)
            let cachedURL = PreviewPyramidStore.previewURL(
                for: photoID,
                level: .standard,
                fingerprint: fingerprint,
                in: dir
            )
            if FileManager.default.fileExists(atPath: cachedURL.path),
               let cachedData = try? Data(contentsOf: cachedURL),
               !cachedData.isEmpty {
                return cachedData
            }
        }

        guard FileManager.default.fileExists(atPath: photoURL.path),
              let source = CGImageSourceCreateWithURL(photoURL as CFURL, nil) else {
            return nil
        }

        let alwaysOptions: [CFString: Any] = [
            kCGImageSourceThumbnailMaxPixelSize: 2048,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true
        ]
        let fallbackOptions: [CFString: Any] = [
            kCGImageSourceThumbnailMaxPixelSize: 2048,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
            kCGImageSourceShouldCacheImmediately: true
        ]

        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, alwaysOptions as CFDictionary)
            ?? CGImageSourceCreateThumbnailAtIndex(source, 0, fallbackOptions as CFDictionary) else {
            return nil
        }

        let mutableData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            mutableData,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        let props: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: 0.85
        ]
        CGImageDestinationAddImage(dest, cgImage, props as CFDictionary)
        guard CGImageDestinationFinalize(dest), mutableData.length > 0 else {
            return nil
        }
        return mutableData as Data
    }

    private func buildLocalProjectSummaries() -> [LANSyncProjectSummary] {
        guard let appState else { return [] }
        var result: [LANSyncProjectSummary] = []
        if let dir = appState.workspaceDirectory {
            let syncID = appState.ensureAlbumSyncID()
            let rated = appState.photos.filter { $0.rating > 0 }.count
                + appState.videoWorkspace.videos.filter { $0.rating > 0 }.count
            let edited = appState.photos.filter { !$0.settings.isDefault }.count
                + appState.videoWorkspace.videos.filter { !$0.grade.isDefault }.count
            result.append(LANSyncProjectSummary(
                id: appState.linkedMobileProjectID ?? syncID,
                albumSyncID: syncID,
                name: dir.lastPathComponent,
                photoCount: appState.photos.count,
                videoCount: appState.videoWorkspace.videos.count,
                ratedCount: rated,
                editedCount: edited,
                updatedAt: Date()
            ))
        }
        return result
    }

    private func buildCurrentDesktopPack(
        overrideProjectID: UUID? = nil,
        overrideAlbumSyncID: UUID? = nil
    ) -> VeyoHandoffPack? {
        guard let appState, let dir = appState.workspaceDirectory else { return nil }
        let syncID = overrideAlbumSyncID ?? appState.ensureAlbumSyncID()
        let photoInputs = appState.photos.map { photo in
            DesktopHandoffPhotoInput(
                filename: photo.filename,
                fileSizeBytes: photo.fileSizeBytes,
                rating: photo.rating,
                settings: photo.settings,
                editedAt: photo.editedAt,
                ratingUpdatedAt: photo.ratingUpdatedAt,
                gradeUpdatedAt: photo.gradeUpdatedAt,
                lastModifiedByDeviceID: photo.lastModifiedByDeviceID
            )
        }
        let videoInputs = appState.videoWorkspace.videos.map { video in
            DesktopHandoffVideoInput(
                filename: video.filename,
                fileSizeBytes: video.fileSizeBytes ?? video.metadata?.fileSizeBytes,
                rating: video.rating,
                grade: video.grade,
                editedAt: video.editedAt,
                ratingUpdatedAt: video.ratingUpdatedAt,
                gradeUpdatedAt: video.gradeUpdatedAt,
                lastModifiedByDeviceID: video.lastModifiedByDeviceID
            )
        }
        return VeyoHandoffPack.buildFromDesktop(
            projectID: overrideProjectID ?? appState.linkedMobileProjectID ?? syncID,
            albumSyncID: syncID,
            deviceID: deviceID,
            projectName: dir.lastPathComponent,
            photos: photoInputs,
            videos: videoInputs
        )
    }

    private final class ResumeGate: @unchecked Sendable {
        private let lock = NSLock()
        private var resumed = false

        func tryClaim() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard !resumed else { return false }
            resumed = true
            return true
        }
    }

    nonisolated private static func waitUntilReady(_ connection: NWConnection) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let gate = ResumeGate()
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if gate.tryClaim() { continuation.resume(returning: ()) }
                case .failed(let error):
                    if gate.tryClaim() { continuation.resume(throwing: error) }
                case .cancelled:
                    if gate.tryClaim() { continuation.resume(throwing: LANSyncFramingError.connectionClosed) }
                default:
                    break
                }
            }
        }
    }
}
