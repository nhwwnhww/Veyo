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
    var connectionState: LANSyncPeerConnectionState = .online
    var protocolVersion: Int = VeyoLANSyncConstants.protocolVersion
    var host: String? = nil
    var port: UInt16? = nil

    static func == (lhs: LANSyncPeer, rhs: LANSyncPeer) -> Bool {
        lhs.id == rhs.id &&
        lhs.name == rhs.name &&
        lhs.platform == rhs.platform &&
        lhs.projects == rhs.projects &&
        lhs.connectionState == rhs.connectionState &&
        lhs.protocolVersion == rhs.protocolVersion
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

    private static let rememberedPeersKey = "com.veyo.lansync.rememberedPeers.v3"

    private let networkQueue = DispatchQueue(label: "com.veyo.desktop.lansync", qos: .userInitiated)
    private var listener: NWListener?
    private var browser: NWBrowser?
    private var udpBeaconService: LANSyncUDPBeaconService?
    nonisolated(unsafe) private var listeningPort: UInt16 = 0
    private let listeningPortLock = NSLock()

    private weak var appState: AppState?
    private var autoPushTask: Task<Void, Never>?
    private var presenceTask: Task<Void, Never>?
    private var suppressAutoPushUntil: Date = .distantPast
    private var presetSyncedPeerIDs: Set<String> = []

    private var activeSessions: [String: LANSyncV3Session] = [:]
    private var activeProbeKeys: Set<String> = []
    private var activeTransferCount: Int = 0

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
        startUDPBeacon()
        startPresenceMonitor()
        probeRememberedPeers()
    }

    func stop() {
        listener?.cancel()
        listener = nil
        browser?.cancel()
        browser = nil
        udpBeaconService?.stop()
        udpBeaconService = nil
        presenceTask?.cancel()
        presenceTask = nil
        setListeningPort(0)

        let sessions = activeSessions
        activeSessions.removeAll()
        for (_, session) in sessions {
            Task { await session.close() }
        }
        isListening = false
    }

    func refreshPeers() {
        lastErrorMessage = nil
        lastStatusMessage = nil
        browser?.cancel()
        browser = nil
        startBrowser()
        udpBeaconService?.broadcastNow()
        probeRememberedPeers()
        for peer in discoveredPeers {
            Task {
                await probePeer(
                    endpoint: peer.endpoint,
                    fallbackName: peer.name,
                    directHost: peer.host,
                    directPort: peer.port,
                    force: true
                )
            }
        }
    }

    // MARK: - Listening Port Thread-Safe Access

    private func setListeningPort(_ port: UInt16) {
        listeningPortLock.lock()
        listeningPort = port
        listeningPortLock.unlock()
    }

    nonisolated private func currentListeningPort() -> UInt16 {
        listeningPortLock.lock()
        defer { listeningPortLock.unlock() }
        return listeningPort
    }

    // MARK: - Bonjour Listener, Browser, UDP 53540 Beacon & Presence

    private func startListener() {
        do {
            let params = NWParameters.veyoLANSyncTCP()
            let newListener = try NWListener(using: params)
            newListener.service = NWListener.Service(
                name: deviceName,
                type: VeyoLANSyncConstants.bonjourServiceType,
                txtRecord: VeyoLANSyncConstants.makeBonjourTXTRecord()
            )
            newListener.stateUpdateHandler = { [weak self] state in
                Task { @MainActor [weak self] in
                    guard let self, self.listener === newListener else { return }
                    switch state {
                    case .ready:
                        self.isListening = true
                        self.lastErrorMessage = nil
                        if let port = newListener.port?.rawValue {
                            self.setListeningPort(port)
                            self.udpBeaconService?.broadcastNow()
                        }
                    case .waiting:
                        self.isListening = false
                    case .failed(let err):
                        self.isListening = false
                        self.setListeningPort(0)
                        self.lastErrorMessage = "局域网服务启动失败：\(err.localizedDescription)"
                        Task { @MainActor [weak self] in
                            try? await Task.sleep(for: .seconds(1.5))
                            guard let self, self.listener === newListener else { return }
                            self.listener?.cancel()
                            self.listener = nil
                            self.startListener()
                        }
                    case .cancelled:
                        self.isListening = false
                        self.setListeningPort(0)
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
        let params = NWParameters.veyoLANSyncTCP()
        let descriptor = NWBrowser.Descriptor.bonjour(
            type: VeyoLANSyncConstants.bonjourServiceType,
            domain: nil
        )
        let newBrowser = NWBrowser(for: descriptor, using: params)
        newBrowser.browseResultsChangedHandler = { [weak self] results, _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                for result in results {
                    guard case let .service(name, _, _, _) = result.endpoint else { continue }
                    if name == self.deviceName { continue }
                    if !self.discoveredPeers.contains(where: { $0.name == name && $0.connectionState == .online }) {
                        Task {
                            await self.probePeer(endpoint: result.endpoint, fallbackName: name)
                        }
                    }
                }
            }
        }
        newBrowser.start(queue: networkQueue)
        self.browser = newBrowser
    }

    private func startUDPBeacon() {
        guard udpBeaconService == nil else { return }
        let localID = deviceID
        let localName = deviceName
        let service = LANSyncUDPBeaconService(
            queue: networkQueue,
            port: VeyoLANSyncConstants.udpBeaconPort,
            localDeviceID: localID,
            beaconProvider: { [weak self] in
                guard let self else { return nil }
                let port = self.currentListeningPort()
                guard port > 0 else { return nil }
                return LANSyncUDPBeacon(
                    deviceID: localID,
                    deviceName: localName,
                    platform: .macOS,
                    port: port
                )
            },
            onBeaconReceived: { [weak self] beacon, senderIP in
                Task { @MainActor [weak self] in
                    self?.handleUDPBeacon(beacon, senderIP: senderIP)
                }
            }
        )
        service.start()
        udpBeaconService = service
    }

    private func handleUDPBeacon(_ beacon: LANSyncUDPBeacon, senderIP: String) {
        guard beacon.deviceID != deviceID,
              let nwPort = NWEndpoint.Port(rawValue: beacon.port) else {
            return
        }
        let endpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(senderIP), port: nwPort)

        if let idx = discoveredPeers.firstIndex(where: { $0.id == beacon.deviceID }) {
            discoveredPeers[idx].lastSeen = Date()
            discoveredPeers[idx].host = senderIP
            discoveredPeers[idx].port = beacon.port
            if discoveredPeers[idx].connectionState == .online && activeSessions[beacon.deviceID] != nil {
                return
            }
        }

        Task {
            await probePeer(
                endpoint: endpoint,
                fallbackName: beacon.deviceName,
                directHost: senderIP,
                directPort: beacon.port
            )
        }
    }

    private func probeRememberedPeers() {
        let remembered = LANSyncRememberedPeerStore.load(key: Self.rememberedPeersKey)
        for peer in remembered where peer.deviceID != deviceID {
            guard let nwPort = NWEndpoint.Port(rawValue: peer.port) else { continue }
            let endpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(peer.host), port: nwPort)
            Task {
                await probePeer(
                    endpoint: endpoint,
                    fallbackName: peer.deviceName,
                    directHost: peer.host,
                    directPort: peer.port
                )
            }
        }
    }

    private func startPresenceMonitor() {
        presenceTask?.cancel()
        presenceTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .seconds(5))
                } catch {
                    return
                }
                guard let self else { return }
                self.evaluatePeerPresence()
            }
        }
    }

    private func evaluatePeerPresence() {
        let now = Date()
        let transferBusy = isSyncing || activeTransferCount > 0
        var removedIDs: [String] = []

        for idx in discoveredPeers.indices {
            let elapsed = now.timeIntervalSince(discoveredPeers[idx].lastSeen)
            if transferBusy {
                // Never prune or mark offline while an active sync/transfer is running.
                continue
            }
            if elapsed >= VeyoLANSyncConstants.peerOfflineRemovalSeconds {
                removedIDs.append(discoveredPeers[idx].id)
            } else if elapsed >= VeyoLANSyncConstants.peerReconnectingThresholdSeconds {
                if discoveredPeers[idx].connectionState != .reconnecting {
                    discoveredPeers[idx].connectionState = .reconnecting
                    let peer = discoveredPeers[idx]
                    Task {
                        await self.probePeer(
                            endpoint: peer.endpoint,
                            fallbackName: peer.name,
                            directHost: peer.host,
                            directPort: peer.port,
                            force: true
                        )
                    }
                }
            }
        }

        if !removedIDs.isEmpty {
            let removedSet = Set(removedIDs)
            discoveredPeers.removeAll { removedSet.contains($0.id) }
            presetSyncedPeerIDs.subtract(removedSet)
            for id in removedIDs {
                if let session = activeSessions.removeValue(forKey: id) {
                    Task { await session.close() }
                }
            }
        }
    }

    private func touchPeerActivity(deviceID peerID: String) {
        guard !peerID.isEmpty else { return }
        if let idx = discoveredPeers.firstIndex(where: { $0.id == peerID }) {
            discoveredPeers[idx].lastSeen = Date()
            if discoveredPeers[idx].connectionState != .online {
                discoveredPeers[idx].connectionState = .online
            }
        }
    }

    // MARK: - Incoming Server Loop (VSP v3 Persistent + v2 Compatible)

    private func handleIncomingConnection(_ connection: NWConnection) {
        connection.start(queue: networkQueue)
        Task { [weak self] in
            guard let self else {
                connection.cancel()
                return
            }
            var negotiatedVersion = VeyoLANSyncConstants.protocolVersion
            var activeSessionID: String?

            do {
                try await LANSyncConnectionHelper.waitUntilReady(connection)
                while true {
                    let (header, _) = try await LANSyncFramer.receiveFrame(from: connection)
                    self.touchPeerActivity(deviceID: header.deviceID)
                    if let sid = header.sessionID {
                        activeSessionID = sid
                    }

                    switch header.kind {
                    case .hello:
                        let myProjects = self.buildLocalProjectSummaries()
                        let result = LANSyncHandshakeNegotiator.makeServerHelloReply(
                            for: header,
                            deviceID: self.deviceID,
                            deviceName: self.deviceName,
                            platform: .macOS,
                            projects: myProjects
                        )
                        negotiatedVersion = result.negotiatedVersion
                        activeSessionID = result.reply.sessionID
                        try await LANSyncFramer.send(header: result.reply, over: connection)
                        self.touchPeerActivity(deviceID: header.deviceID)

                    case .ping:
                        let pong = LANSyncFrameHeader(
                            version: negotiatedVersion,
                            kind: .pong,
                            deviceID: self.deviceID,
                            deviceName: self.deviceName,
                            platform: .macOS,
                            requestID: header.requestID,
                            sessionID: header.sessionID ?? activeSessionID
                        )
                        try await LANSyncFramer.send(header: pong, over: connection)
                        self.touchPeerActivity(deviceID: header.deviceID)

                    case .pong:
                        break

                    case .requestProjectPack:
                        guard let matched = self.resolveLocalWorkspace(
                            projectID: header.projectID,
                            albumSyncID: header.albumSyncID,
                            projectName: header.projectName
                        ) else {
                            let errReply = LANSyncFrameHeader(
                                version: negotiatedVersion,
                                kind: .error,
                                deviceID: self.deviceID,
                                deviceName: self.deviceName,
                                platform: .macOS,
                                projectID: header.projectID,
                                albumSyncID: header.albumSyncID,
                                message: self.appState?.workspaceDirectory == nil
                                    ? "Mac 当前没有打开的相册"
                                    : "Mac 当前打开的相册与请求的 projectID/albumSyncID 不匹配",
                                requestID: header.requestID,
                                sessionID: header.sessionID ?? activeSessionID,
                                errorCode: LANSyncErrorCode.albumNotFound.rawValue
                            )
                            try await LANSyncFramer.send(header: errReply, over: connection)
                            continue
                        }
                        if let pack = self.buildCurrentDesktopPack() {
                            let reply = LANSyncFrameHeader(
                                version: negotiatedVersion,
                                kind: .projectPack,
                                deviceID: self.deviceID,
                                deviceName: self.deviceName,
                                platform: .macOS,
                                projectID: pack.projectID,
                                albumSyncID: matched.effectiveAlbumSyncID,
                                projectName: pack.projectName,
                                handoffPack: pack,
                                requestID: header.requestID,
                                sessionID: header.sessionID ?? activeSessionID
                            )
                            try await LANSyncFramer.send(header: reply, over: connection)
                        } else {
                            let errReply = LANSyncFrameHeader(
                                version: negotiatedVersion,
                                kind: .error,
                                deviceID: self.deviceID,
                                deviceName: self.deviceName,
                                platform: .macOS,
                                projectID: header.projectID,
                                albumSyncID: header.albumSyncID,
                                message: "Mac 当前没有打开的相册",
                                requestID: header.requestID,
                                sessionID: header.sessionID ?? activeSessionID,
                                errorCode: LANSyncErrorCode.albumNotFound.rawValue
                            )
                            try await LANSyncFramer.send(header: errReply, over: connection)
                        }

                    case .projectPack:
                        if let pack = header.handoffPack {
                            let ack = LANSyncFrameHeader(
                                version: negotiatedVersion,
                                kind: .ack,
                                deviceID: self.deviceID,
                                deviceName: self.deviceName,
                                platform: .macOS,
                                projectID: pack.projectID,
                                albumSyncID: pack.effectiveAlbumSyncID,
                                message: "Mac 已收到相册「\(pack.projectName)」",
                                requestID: header.requestID,
                                sessionID: header.sessionID ?? activeSessionID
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
                        } else {
                            let errReply = LANSyncFrameHeader(
                                version: negotiatedVersion,
                                kind: .error,
                                deviceID: self.deviceID,
                                deviceName: self.deviceName,
                                platform: .macOS,
                                message: "缺少相册同步包内容",
                                requestID: header.requestID,
                                sessionID: header.sessionID ?? activeSessionID,
                                errorCode: LANSyncErrorCode.badPayload.rawValue
                            )
                            try await LANSyncFramer.send(header: errReply, over: connection)
                        }

                    case .requestPreviewImage:
                        let requestedName = (header.filename ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !requestedName.isEmpty else {
                            let errReply = LANSyncFrameHeader(
                                version: negotiatedVersion,
                                kind: .error,
                                deviceID: self.deviceID,
                                deviceName: self.deviceName,
                                platform: .macOS,
                                projectID: header.projectID,
                                albumSyncID: header.albumSyncID,
                                filename: header.filename,
                                message: "缺少请求的照片文件名",
                                requestID: header.requestID,
                                sessionID: header.sessionID ?? activeSessionID,
                                errorCode: LANSyncErrorCode.badFrame.rawValue
                            )
                            try await LANSyncFramer.send(header: errReply, over: connection)
                            continue
                        }

                        guard let matchedWorkspace = self.resolveLocalWorkspace(
                            projectID: header.projectID,
                            albumSyncID: header.albumSyncID,
                            projectName: header.projectName
                        ) else {
                            let errReply = LANSyncFrameHeader(
                                version: negotiatedVersion,
                                kind: .error,
                                deviceID: self.deviceID,
                                deviceName: self.deviceName,
                                platform: .macOS,
                                projectID: header.projectID,
                                albumSyncID: header.albumSyncID,
                                filename: requestedName,
                                message: "Mac 当前未打开匹配相册",
                                requestID: header.requestID,
                                sessionID: header.sessionID ?? activeSessionID,
                                errorCode: LANSyncErrorCode.albumNotFound.rawValue
                            )
                            try await LANSyncFramer.send(header: errReply, over: connection)
                            continue
                        }

                        let matchedPhoto = self.appState?.photos.first(where: { $0.filename == requestedName })
                            ?? self.appState?.photos.first(where: { $0.filename.caseInsensitiveCompare(requestedName) == .orderedSame })

                        guard let photo = matchedPhoto else {
                            let errReply = LANSyncFrameHeader(
                                version: negotiatedVersion,
                                kind: .error,
                                deviceID: self.deviceID,
                                deviceName: self.deviceName,
                                platform: .macOS,
                                projectID: header.projectID,
                                albumSyncID: matchedWorkspace.effectiveAlbumSyncID,
                                filename: requestedName,
                                message: "Mac 当前相册中未找到照片：\(requestedName)",
                                requestID: header.requestID,
                                sessionID: header.sessionID ?? activeSessionID,
                                errorCode: LANSyncErrorCode.mediaNotFound.rawValue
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
                                version: negotiatedVersion,
                                kind: .previewImageData,
                                deviceID: self.deviceID,
                                deviceName: self.deviceName,
                                platform: .macOS,
                                projectID: header.projectID,
                                albumSyncID: matchedWorkspace.effectiveAlbumSyncID,
                                projectName: header.projectName,
                                filename: photoFilename,
                                requestID: header.requestID,
                                sessionID: header.sessionID ?? activeSessionID
                            )
                            try await LANSyncFramer.send(header: reply, payload: jpegData, over: connection)
                        } else {
                            let errReply = LANSyncFrameHeader(
                                version: negotiatedVersion,
                                kind: .error,
                                deviceID: self.deviceID,
                                deviceName: self.deviceName,
                                platform: .macOS,
                                projectID: header.projectID,
                                albumSyncID: matchedWorkspace.effectiveAlbumSyncID,
                                filename: photoFilename,
                                message: "无法为「\(photoFilename)」生成 2048px 预览图",
                                requestID: header.requestID,
                                sessionID: header.sessionID ?? activeSessionID,
                                errorCode: LANSyncErrorCode.ioError.rawValue
                            )
                            try await LANSyncFramer.send(header: errReply, over: connection)
                        }

                    case .requestMediaFile:
                        let requestedName = (header.filename ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !requestedName.isEmpty else {
                            let errReply = LANSyncFrameHeader(
                                version: negotiatedVersion,
                                kind: .error,
                                deviceID: self.deviceID,
                                deviceName: self.deviceName,
                                platform: .macOS,
                                projectID: header.projectID,
                                albumSyncID: header.albumSyncID,
                                filename: header.filename,
                                message: "缺少请求的媒体文件名",
                                requestID: header.requestID,
                                sessionID: header.sessionID ?? activeSessionID,
                                errorCode: LANSyncErrorCode.badFrame.rawValue
                            )
                            try await LANSyncFramer.send(header: errReply, over: connection)
                            continue
                        }

                        guard let matchedWorkspace = self.resolveLocalWorkspace(
                            projectID: header.projectID,
                            albumSyncID: header.albumSyncID,
                            projectName: header.projectName
                        ) else {
                            let errReply = LANSyncFrameHeader(
                                version: negotiatedVersion,
                                kind: .error,
                                deviceID: self.deviceID,
                                deviceName: self.deviceName,
                                platform: .macOS,
                                projectID: header.projectID,
                                albumSyncID: header.albumSyncID,
                                filename: requestedName,
                                message: "Mac 当前未打开匹配相册",
                                requestID: header.requestID,
                                sessionID: header.sessionID ?? activeSessionID,
                                errorCode: LANSyncErrorCode.albumNotFound.rawValue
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
                                version: negotiatedVersion,
                                kind: .error,
                                deviceID: self.deviceID,
                                deviceName: self.deviceName,
                                platform: .macOS,
                                projectID: header.projectID,
                                albumSyncID: matchedWorkspace.effectiveAlbumSyncID,
                                filename: requestedName,
                                message: "Mac 当前相册中未找到原片：\(requestedName)",
                                requestID: header.requestID,
                                sessionID: header.sessionID ?? activeSessionID,
                                errorCode: LANSyncErrorCode.mediaNotFound.rawValue
                            )
                            try await LANSyncFramer.send(header: errReply, over: connection)
                            continue
                        }

                        self.activeTransferCount += 1
                        defer { self.activeTransferCount = max(0, self.activeTransferCount - 1) }

                        if negotiatedVersion >= VeyoLANSyncConstants.maxProtocolVersion {
                            let peerID = header.deviceID
                            do {
                                try await LANSyncMediaChunkStreamer.streamFile(
                                    at: fileURL,
                                    inResponseTo: header,
                                    deviceID: self.deviceID,
                                    deviceName: self.deviceName,
                                    platform: .macOS,
                                    sessionID: header.sessionID ?? activeSessionID,
                                    resolvedAlbumSyncID: matchedWorkspace.effectiveAlbumSyncID,
                                    over: connection,
                                    onActivity: { [weak self] in
                                        Task { @MainActor [weak self] in
                                            self?.touchPeerActivity(deviceID: peerID)
                                        }
                                    }
                                )
                            } catch {
                                let errReply = LANSyncFrameHeader(
                                    version: negotiatedVersion,
                                    kind: .error,
                                    deviceID: self.deviceID,
                                    deviceName: self.deviceName,
                                    platform: .macOS,
                                    projectID: header.projectID,
                                    albumSyncID: matchedWorkspace.effectiveAlbumSyncID,
                                    filename: fileURL.lastPathComponent,
                                    message: "无法读取 Mac 原片文件：\(fileURL.lastPathComponent)",
                                    requestID: header.requestID,
                                    sessionID: header.sessionID ?? activeSessionID,
                                    errorCode: LANSyncErrorCode.ioError.rawValue
                                )
                                try await LANSyncFramer.send(header: errReply, over: connection)
                            }
                        } else {
                            let mediaData = await Task.detached(priority: .userInitiated) {
                                try? Data(contentsOf: fileURL)
                            }.value

                            if let mediaData, !mediaData.isEmpty {
                                let reply = LANSyncFrameHeader(
                                    version: negotiatedVersion,
                                    kind: .mediaFileData,
                                    deviceID: self.deviceID,
                                    deviceName: self.deviceName,
                                    platform: .macOS,
                                    projectID: header.projectID,
                                    albumSyncID: matchedWorkspace.effectiveAlbumSyncID,
                                    projectName: header.projectName,
                                    filename: fileURL.lastPathComponent,
                                    requestID: header.requestID,
                                    sessionID: header.sessionID ?? activeSessionID
                                )
                                try await LANSyncFramer.send(header: reply, payload: mediaData, over: connection)
                            } else {
                                let errReply = LANSyncFrameHeader(
                                    version: negotiatedVersion,
                                    kind: .error,
                                    deviceID: self.deviceID,
                                    deviceName: self.deviceName,
                                    platform: .macOS,
                                    projectID: header.projectID,
                                    albumSyncID: matchedWorkspace.effectiveAlbumSyncID,
                                    filename: fileURL.lastPathComponent,
                                    message: "无法读取 Mac 原片文件：\(fileURL.lastPathComponent)",
                                    requestID: header.requestID,
                                    sessionID: header.sessionID ?? activeSessionID,
                                    errorCode: LANSyncErrorCode.ioError.rawValue
                                )
                                try await LANSyncFramer.send(header: errReply, over: connection)
                            }
                        }

                    case .syncPresets:
                        do {
                            let result = try UserPhotoPresetStore.mergeAndSave(remote: header.presets ?? [])
                            let reply = LANSyncFrameHeader(
                                version: negotiatedVersion,
                                kind: .syncPresets,
                                deviceID: self.deviceID,
                                deviceName: self.deviceName,
                                platform: .macOS,
                                presets: result.merged,
                                requestID: header.requestID,
                                sessionID: header.sessionID ?? activeSessionID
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
                                version: negotiatedVersion,
                                kind: .error,
                                deviceID: self.deviceID,
                                deviceName: self.deviceName,
                                platform: .macOS,
                                message: "Mac 保存自定义预设失败：\(error.localizedDescription)",
                                requestID: header.requestID,
                                sessionID: header.sessionID ?? activeSessionID,
                                errorCode: LANSyncErrorCode.ioError.rawValue
                            )
                            try await LANSyncFramer.send(header: errReply, over: connection)
                        }

                    default:
                        if negotiatedVersion < VeyoLANSyncConstants.maxProtocolVersion {
                            break
                        }
                    }

                    if negotiatedVersion < VeyoLANSyncConstants.maxProtocolVersion,
                       header.kind != .hello && header.kind != .requestProjectPack && header.kind != .projectPack && header.kind != .requestPreviewImage && header.kind != .requestMediaFile && header.kind != .syncPresets {
                        break
                    }
                }
            } catch {
                // Connection closed normally or peer disconnected
            }
            if negotiatedVersion < VeyoLANSyncConstants.maxProtocolVersion {
                try? await Task.sleep(for: .milliseconds(200))
            }
            connection.cancel()
        }
    }

    // MARK: - Outgoing Persistent VSP v3 Session Pool & Handshake

    private func probePeer(
        endpoint: NWEndpoint,
        fallbackName: String,
        directHost: String? = nil,
        directPort: UInt16? = nil,
        force: Bool = false
    ) async {
        let probeKey = directHost.map { "\($0):\(directPort ?? 0)" } ?? "\(endpoint)"
        if !force && activeProbeKeys.contains(probeKey) {
            return
        }
        activeProbeKeys.insert(probeKey)
        defer { activeProbeKeys.remove(probeKey) }

        let params = NWParameters.veyoLANSyncTCP()
        let connection = NWConnection(to: endpoint, using: params)
        connection.start(queue: networkQueue)
        var keepConnectionOpen = false
        defer {
            if !keepConnectionOpen {
                connection.cancel()
            }
        }

        do {
            try await LANSyncConnectionHelper.waitUntilReady(connection)
            let sessionID = UUID().uuidString
            let hello = LANSyncHandshakeNegotiator.makeClientHello(
                deviceID: deviceID,
                deviceName: deviceName,
                platform: .macOS,
                projects: buildLocalProjectSummaries(),
                sessionID: sessionID
            )
            try await LANSyncFramer.send(header: hello, over: connection)
            let (reply, _) = try await LANSyncFramer.receiveFrame(from: connection)
            guard reply.deviceID != deviceID else { return }

            let negotiatedVersion = (reply.kind == .helloAck || reply.version >= VeyoLANSyncConstants.maxProtocolVersion)
                ? VeyoLANSyncConstants.maxProtocolVersion
                : VeyoLANSyncConstants.protocolVersion

            let resolvedHostPort = LANSyncConnectionHelper.remoteHostAndPort(from: connection)
            let host = directHost ?? resolvedHostPort?.host
            let port = directPort ?? resolvedHostPort?.port
            let resolvedName = reply.deviceName.isEmpty ? fallbackName : reply.deviceName

            let peer = LANSyncPeer(
                id: reply.deviceID,
                name: resolvedName,
                platform: reply.platform,
                endpoint: endpoint,
                projects: reply.projects ?? [],
                lastSeen: Date(),
                connectionState: .online,
                protocolVersion: negotiatedVersion,
                host: host,
                port: port
            )
            if let idx = discoveredPeers.firstIndex(where: { $0.id == peer.id }) {
                discoveredPeers[idx] = peer
            } else {
                discoveredPeers.append(peer)
            }

            if let host, let port, port > 0 {
                LANSyncRememberedPeerStore.upsert(
                    LANSyncRememberedPeer(
                        deviceID: peer.id,
                        deviceName: peer.name,
                        platform: peer.platform,
                        host: host,
                        port: port,
                        lastSeen: Date()
                    ),
                    key: Self.rememberedPeersKey
                )
            }

            if negotiatedVersion >= VeyoLANSyncConstants.maxProtocolVersion {
                keepConnectionOpen = true
                let resolvedSessionID = reply.sessionID ?? sessionID
                let heartbeatMs = reply.heartbeatMs ?? VeyoLANSyncConstants.defaultHeartbeatMs
                await registerPersistentSession(
                    peerDeviceID: peer.id,
                    sessionID: resolvedSessionID,
                    endpoint: endpoint,
                    connection: connection,
                    negotiatedVersion: negotiatedVersion,
                    heartbeatMs: heartbeatMs
                )
            }

            if !presetSyncedPeerIDs.contains(peer.id) {
                presetSyncedPeerIDs.insert(peer.id)
                Task { await self.syncPresetsWithPeer(peer, silent: true) }
            }
        } catch {
            // Peer may not be ready yet; silently ignore probe failure
        }
    }

    private func registerPersistentSession(
        peerDeviceID: String,
        sessionID: String,
        endpoint: NWEndpoint,
        connection: NWConnection,
        negotiatedVersion: Int,
        heartbeatMs: Int
    ) async {
        if let old = activeSessions.removeValue(forKey: peerDeviceID) {
            await old.close()
        }
        let session = LANSyncV3Session(
            peerDeviceID: peerDeviceID,
            sessionID: sessionID,
            endpoint: endpoint,
            connection: connection,
            negotiatedVersion: negotiatedVersion,
            heartbeatMs: heartbeatMs,
            localDeviceID: deviceID,
            localDeviceName: deviceName,
            localPlatform: .macOS,
            onActivity: { [weak self] peerID in
                Task { @MainActor [weak self] in
                    self?.touchPeerActivity(deviceID: peerID)
                }
            },
            onDisconnect: { [weak self] peerID, sessionObjID in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if let current = self.activeSessions[peerID],
                       ObjectIdentifier(current) == sessionObjID {
                        self.activeSessions.removeValue(forKey: peerID)
                    }
                }
            }
        )
        activeSessions[peerDeviceID] = session
        await session.start()
    }

    private func getOrConnectV3Session(for peer: LANSyncPeer) async throws -> LANSyncV3Session? {
        if let existing = activeSessions[peer.id], await existing.isActive() {
            return existing
        }
        guard peer.protocolVersion >= VeyoLANSyncConstants.maxProtocolVersion else {
            return nil
        }

        let params = NWParameters.veyoLANSyncTCP()
        let connection = NWConnection(to: peer.endpoint, using: params)
        connection.start(queue: networkQueue)
        var keepOpen = false
        defer {
            if !keepOpen { connection.cancel() }
        }

        try await LANSyncConnectionHelper.waitUntilReady(connection)
        let sessionID = UUID().uuidString
        let hello = LANSyncHandshakeNegotiator.makeClientHello(
            deviceID: deviceID,
            deviceName: deviceName,
            platform: .macOS,
            projects: buildLocalProjectSummaries(),
            sessionID: sessionID
        )
        try await LANSyncFramer.send(header: hello, over: connection)
        let (reply, _) = try await LANSyncFramer.receiveFrame(from: connection)
        touchPeerActivity(deviceID: peer.id)

        if reply.kind == .helloAck || reply.version >= VeyoLANSyncConstants.maxProtocolVersion {
            keepOpen = true
            let resolvedSessionID = reply.sessionID ?? sessionID
            let heartbeatMs = reply.heartbeatMs ?? VeyoLANSyncConstants.defaultHeartbeatMs
            await registerPersistentSession(
                peerDeviceID: peer.id,
                sessionID: resolvedSessionID,
                endpoint: peer.endpoint,
                connection: connection,
                negotiatedVersion: VeyoLANSyncConstants.maxProtocolVersion,
                heartbeatMs: heartbeatMs
            )
            return activeSessions[peer.id]
        }
        return nil
    }

    private func sendFrameExpectingSingleReply(
        _ header: LANSyncFrameHeader,
        payload: Data = Data(),
        to peer: LANSyncPeer
    ) async throws -> (LANSyncFrameHeader, Data) {
        if let session = try? await getOrConnectV3Session(for: peer) {
            do {
                let result = try await session.sendRequest(header, payload: payload)
                touchPeerActivity(deviceID: peer.id)
                return result
            } catch {
                await session.close()
                activeSessions.removeValue(forKey: peer.id)
                if let reconnected = try? await getOrConnectV3Session(for: peer) {
                    let result = try await reconnected.sendRequest(header, payload: payload)
                    touchPeerActivity(deviceID: peer.id)
                    return result
                }
            }
        }

        // Legacy v2 fallback (one-shot TCP connection)
        let params = NWParameters.veyoLANSyncTCP()
        let connection = NWConnection(to: peer.endpoint, using: params)
        connection.start(queue: networkQueue)
        defer { connection.cancel() }

        try await LANSyncConnectionHelper.waitUntilReady(connection)
        try await LANSyncFramer.send(header: header, payload: payload, over: connection)
        touchPeerActivity(deviceID: peer.id)
        let reply = try await LANSyncFramer.receiveFrame(from: connection)
        touchPeerActivity(deviceID: peer.id)
        return reply
    }

    // MARK: - Outgoing Client Operations

    func pullProjectFromPeer(_ peer: LANSyncPeer, project: LANSyncProjectSummary) async {
        isSyncing = true
        lastErrorMessage = nil
        lastStatusMessage = nil
        syncProgressText = "正在从 \(peer.name) 拉取「\(project.name)」索引与编辑…"
        defer {
            isSyncing = false
            syncProgressText = nil
        }

        do {
            let pack = try await fetchProjectPack(from: peer, project: project)
            syncProgressText = "正在自动统一相册「\(pack.projectName)」并拉取缺失原片…"
            await appState?.unifyAlbumFromLAN(
                pack,
                peerName: peer.name,
                peerID: peer.id,
                peerPlatform: peer.platform,
                isExplicitPull: true
            )
            lastStatusMessage = "已一键拉取并统一「\(pack.projectName)」"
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
        let req = LANSyncFrameHeader(
            version: peer.protocolVersion,
            kind: .requestProjectPack,
            deviceID: deviceID,
            deviceName: deviceName,
            platform: .macOS,
            projectID: project.id,
            albumSyncID: project.effectiveAlbumSyncID,
            projectName: project.name,
            requestID: UUID().uuidString
        )
        let (reply, _) = try await sendFrameExpectingSingleReply(req, to: peer)
        if reply.kind == .projectPack, let pack = reply.handoffPack {
            return pack
        }
        throw LANSyncRemoteError(
            errorCode: reply.errorCode,
            message: reply.message ?? "未能从 \(peer.name) 获取相册数据"
        )
    }

    private func sendProjectPack(_ pack: VeyoHandoffPack, to peer: LANSyncPeer) async throws -> String? {
        let frame = LANSyncFrameHeader(
            version: peer.protocolVersion,
            kind: .projectPack,
            deviceID: deviceID,
            deviceName: deviceName,
            platform: .macOS,
            projectID: pack.projectID,
            albumSyncID: pack.effectiveAlbumSyncID,
            projectName: pack.projectName,
            handoffPack: pack,
            requestID: UUID().uuidString
        )
        let (reply, _) = try await sendFrameExpectingSingleReply(frame, to: peer)
        if reply.kind == .ack {
            return reply.message
        }
        throw LANSyncRemoteError(
            errorCode: reply.errorCode,
            message: reply.message ?? "推送未被 \(peer.name) 确认"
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

        do {
            let replyMsg = try await sendProjectPack(pack, to: peer)
            let msg = replyMsg ?? "已推送编辑到 \(peer.name)（\(peer.platform.displayName)）"
            lastStatusMessage = msg
            appState?.showToast(msg)
        } catch {
            lastErrorMessage = "推送失败：\(error.localizedDescription)"
        }
    }

    func pullOriginalMediaFiles(
        from peer: LANSyncPeer,
        projectID: UUID,
        albumSyncID: UUID? = nil,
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
        activeTransferCount += 1
        defer {
            activeTransferCount = max(0, activeTransferCount - 1)
            if !wasSyncing {
                isSyncing = false
                syncProgressText = nil
            }
        }

        try? FileManager.default.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)

        var savedURLs: [URL] = []
        for (index, filename) in filenames.enumerated() {
            syncProgressText = "正在从 \(peer.name) 拉取原片 \(index + 1)/\(filenames.count)：\(filename)"
            let safeName = URL(fileURLWithPath: filename).lastPathComponent
            let targetURL = destinationDirectory.appendingPathComponent(safeName.isEmpty ? "media_\(index)" : safeName)

            let downloaded = await downloadSingleMediaWithRetriesAndFallback(
                from: peer,
                projectID: projectID,
                albumSyncID: albumSyncID,
                filename: filename,
                to: targetURL
            )
            if downloaded {
                savedURLs.append(targetURL)
            }
        }
        return savedURLs
    }

    private func downloadSingleMediaWithRetriesAndFallback(
        from peer: LANSyncPeer,
        projectID: UUID,
        albumSyncID: UUID?,
        filename: String,
        to targetURL: URL
    ) async -> Bool {
        let maxAttempts = 3 // 1 initial + 2 retries

        for attempt in 1...maxAttempts {
            let resumeOffset = LANSyncChunkedDownloader.existingPartSize(for: targetURL)
            do {
                if let session = try await getOrConnectV3Session(for: peer) {
                    let req = LANSyncFrameHeader(
                        version: VeyoLANSyncConstants.maxProtocolVersion,
                        kind: .requestMediaFile,
                        deviceID: deviceID,
                        deviceName: deviceName,
                        platform: .macOS,
                        projectID: projectID,
                        albumSyncID: albumSyncID,
                        filename: filename,
                        requestID: UUID().uuidString,
                        offset: resumeOffset
                    )
                    let stream = try await session.openMediaStream(req)
                    try await LANSyncChunkedDownloader.receiveToDisk(
                        from: stream,
                        targetURL: targetURL,
                        initialOffset: resumeOffset
                    )
                    touchPeerActivity(deviceID: peer.id)
                    lastErrorMessage = nil
                    return true
                } else {
                    // Legacy v2 single-frame media download
                    let req = LANSyncFrameHeader(
                        version: VeyoLANSyncConstants.protocolVersion,
                        kind: .requestMediaFile,
                        deviceID: deviceID,
                        deviceName: deviceName,
                        platform: .macOS,
                        projectID: projectID,
                        albumSyncID: albumSyncID,
                        filename: filename,
                        requestID: UUID().uuidString
                    )
                    let (reply, payload) = try await sendFrameExpectingSingleReply(req, to: peer)
                    if reply.kind == .mediaFileData, !payload.isEmpty {
                        try payload.write(to: targetURL, options: .atomic)
                        lastErrorMessage = nil
                        return true
                    }
                    throw LANSyncRemoteError(
                        errorCode: reply.errorCode,
                        message: reply.message ?? "未能拉取原片：\(filename)"
                    )
                }
            } catch let remoteErr as LANSyncRemoteError {
                lastErrorMessage = remoteErr.localizedDescription
                if remoteErr.errorCode == LANSyncErrorCode.albumNotFound.rawValue ||
                    remoteErr.errorCode == LANSyncErrorCode.mediaNotFound.rawValue {
                    break
                }
            } catch {
                lastErrorMessage = "拉取原片重试 (\(attempt)/\(maxAttempts))：\(error.localizedDescription)"
                if let stale = activeSessions.removeValue(forKey: peer.id) {
                    await stale.close()
                }
            }

            if attempt < maxAttempts {
                try? await Task.sleep(for: .milliseconds(300 * attempt))
            }
        }

        // Automatic fallback to requestPreviewImage after 2 retries fail
        do {
            let previewReq = LANSyncFrameHeader(
                version: peer.protocolVersion,
                kind: .requestPreviewImage,
                deviceID: deviceID,
                deviceName: deviceName,
                platform: .macOS,
                projectID: projectID,
                albumSyncID: albumSyncID,
                filename: filename,
                requestID: UUID().uuidString
            )
            let (reply, payload) = try await sendFrameExpectingSingleReply(previewReq, to: peer)
            if reply.kind == .previewImageData, !payload.isEmpty {
                try payload.write(to: targetURL, options: .atomic)
                try? FileManager.default.trashItem(at: LANSyncChunkedDownloader.partFileURL(for: targetURL), resultingItemURL: nil)
                return true
            }
        } catch {
            lastErrorMessage = "原片与预览图拉取均失败（\(filename)）：\(error.localizedDescription)"
        }
        return false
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
        do {
            let req = LANSyncFrameHeader(
                version: peer.protocolVersion,
                kind: .syncPresets,
                deviceID: deviceID,
                deviceName: deviceName,
                platform: .macOS,
                presets: localPresets,
                requestID: UUID().uuidString
            )
            let (reply, _) = try await sendFrameExpectingSingleReply(req, to: peer)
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

    private func resolveLocalWorkspace(
        projectID: UUID?,
        albumSyncID: UUID?,
        projectName: String?
    ) -> LANSyncProjectSummary? {
        let summaries = buildLocalProjectSummaries()
        guard let current = summaries.first else { return nil }
        if projectID == nil && albumSyncID == nil {
            return current
        }
        return LANSyncAlbumRouter.resolve(
            in: summaries,
            projectID: projectID,
            albumSyncID: albumSyncID,
            projectName: projectName,
            idOf: \.id,
            albumSyncIDOf: \.albumSyncID,
            nameOf: \.name
        )
    }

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
}
