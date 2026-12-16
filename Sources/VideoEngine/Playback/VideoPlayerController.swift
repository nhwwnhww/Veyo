import AVFoundation
import Combine
import CoreMedia
import CoreVideo
import EditEngine
import Foundation

public struct CompositionSegment: Equatable, Sendable {
    public let clipID: UUID
    public let url: URL
    public let trimStartSeconds: Double
    public let trimEndSeconds: Double
    public let timelineStartSeconds: Double
    public let metadata: VideoAssetMetadata?
    public let hasAudio: Bool
    public let isAudioMuted: Bool

    public var durationSeconds: Double {
        max(TimelineClip.minimumDurationSeconds, trimEndSeconds - trimStartSeconds)
    }

    public init(
        clipID: UUID,
        url: URL,
        trimStartSeconds: Double,
        trimEndSeconds: Double,
        timelineStartSeconds: Double,
        metadata: VideoAssetMetadata?,
        hasAudio: Bool,
        isAudioMuted: Bool
    ) {
        self.clipID = clipID
        self.url = url
        self.trimStartSeconds = trimStartSeconds
        self.trimEndSeconds = trimEndSeconds
        self.timelineStartSeconds = timelineStartSeconds
        self.metadata = metadata
        self.hasAudio = hasAudio
        self.isAudioMuted = isAudioMuted
    }
}

/// `@MainActor` controller owning `AVPlayer` and `AVPlayerItemVideoOutput`.
/// Pulls decoded frames on display refresh, coalesces timeline scrubs, enforces J/K/L & I/O
/// transport state, and delivers zero-copy pixel buffers to `VideoFrameRendering`.
@MainActor
public final class VideoPlayerController: ObservableObject {
    public static let defaultFrameRate: Double = 24.0
    public static let seekAdvanceNotificationInterval: TimeInterval = 0.03
    private static let periodicObserverIntervalSeconds: Double = 1.0 / 30.0
    private static let reverseStepIntervalNanoseconds: UInt64 = 66_000_000
    private static let scrubToleranceSeconds: Double = 0.1

    @Published public private(set) var currentTimeSeconds: Double = 0
    @Published public private(set) var durationSeconds: Double = 0
    @Published public private(set) var nominalFrameRate: Double = VideoPlayerController.defaultFrameRate
    @Published public private(set) var playbackRate: Float = 0
    @Published public private(set) var clipRange: VideoClipRange = .full
    @Published public private(set) var isLoopEnabled: Bool = false
    @Published public private(set) var isMuted: Bool = false
    @Published public private(set) var volume: Float = 1.0
    @Published public private(set) var isReadyToPlay: Bool = false
    @Published public private(set) var playbackError: String?
    @Published public private(set) var capabilities: PlaybackCapabilities = .allSupported

    public var isPlaying: Bool { playbackRate != 0 }
    private var isSteppedReverseActive: Bool { playbackRate < 0 && !capabilities.canPlayReverse }

    /// Invoked whenever user marks or clears In/Out points so workspace can persist to catalog.
    public var onRangeChanged: ((VideoClipRange) -> Void)?
    /// Invoked synchronously right before submitting a pixel buffer belonging to a different composition segment.
    public var onActiveSegmentChanged: ((UUID) -> Void)?

    private let renderer: any VideoFrameRendering
    private var transport = TransportStateMachine()

    private var player: AVPlayer?
    private var playerItem: AVPlayerItem?
    private var videoOutput: AVPlayerItemVideoOutput?
    private var outputDelegateBridge: OutputPullDelegate?

    private var statusObservation: NSKeyValueObservation?
    private var timeObserverToken: Any?
    private var endOfItemObserver: NSObjectProtocol?
    private var failedToEndObserver: NSObjectProtocol?
    private var trackMetadataTask: Task<Void, Never>?
    private var reverseStepTask: Task<Void, Never>?
    private var compositionBuildTask: Task<Void, Never>?

    private var compositionSegments: [CompositionSegment] = []
    private var loadedExtraAudioTracks: [TimelineAudioTrackInput] = []
    private var segmentOrientations: [UUID: VideoDisplayOrientation] = [:]
    private var lastPresentedSegmentID: UUID?

    private var loadGeneration: UInt64 = 0
    private var seekGeneration: UInt64 = 0
    private var isSeekInFlight: Bool = false
    private var isParkedAtPlaybackEnd: Bool = false
    private var pendingSeek: (time: CMTime, exact: Bool, postRate: Float?)?

    public init(renderer: any VideoFrameRendering) {
        self.renderer = renderer
    }

    deinit {
        compositionBuildTask?.cancel()
        reverseStepTask?.cancel()
        trackMetadataTask?.cancel()
        statusObservation?.invalidate()
        if let endObserver = endOfItemObserver {
            NotificationCenter.default.removeObserver(endObserver)
        }
        if let failObserver = failedToEndObserver {
            NotificationCenter.default.removeObserver(failObserver)
        }
        if let token = timeObserverToken, let activePlayer = player {
            activePlayer.removeTimeObserver(token)
        }
        if let output = videoOutput {
            output.setDelegate(nil, queue: nil)
            playerItem?.remove(output)
        }
    }

    /// Ordered priority list of Metal-compatible uncompressed CoreVideo pixel formats passed to
    /// `AVPlayerItemVideoOutput`. Prioritizes native 10/16-bit bi-planar formats (never truncating
    /// 10-bit 4:2:2/4:2:0 streams) while still allowing VideoToolbox to negotiate native formats
    /// seamlessly when `metadata == nil` or for 8-bit / ProRes streams.
    public nonisolated static func preferredPixelFormats(for metadata: VideoAssetMetadata?) -> [OSType] {
        let bitDepth = metadata?.bitDepth
        let subsampling = metadata?.chromaSubsampling
        let fullRange = metadata?.isFullRange ?? false

        let formats10Bit: [OSType] = [
            kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange,
            kCVPixelFormatType_422YpCbCr10BiPlanarFullRange,
            kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
            kCVPixelFormatType_420YpCbCr10BiPlanarFullRange,
            kCVPixelFormatType_444YpCbCr10BiPlanarVideoRange,
            kCVPixelFormatType_444YpCbCr10BiPlanarFullRange,
            kCVPixelFormatType_422YpCbCr16BiPlanarVideoRange,
            kCVPixelFormatType_444YpCbCr16BiPlanarVideoRange,
        ]
        let formats8Bit: [OSType] = [
            kCVPixelFormatType_422YpCbCr8BiPlanarVideoRange,
            kCVPixelFormatType_422YpCbCr8BiPlanarFullRange,
            kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
            kCVPixelFormatType_444YpCbCr8BiPlanarVideoRange,
            kCVPixelFormatType_444YpCbCr8BiPlanarFullRange,
        ]
        // Keep 64RGBAHalf after all native Bi-Planar YCbCr formats so VideoToolbox never
        // implicitly converts YCbCr clips into RGBA unless no planar format is supported.
        let fallbackRGBA: [OSType] = [
            kCVPixelFormatType_64RGBAHalf,
        ]

        let primary: OSType
        if let bitDepth, bitDepth <= 8 {
            switch subsampling ?? .yuv420 {
            case .yuv422:
                primary = fullRange
                    ? kCVPixelFormatType_422YpCbCr8BiPlanarFullRange
                    : kCVPixelFormatType_422YpCbCr8BiPlanarVideoRange
            case .yuv444:
                primary = fullRange
                    ? kCVPixelFormatType_444YpCbCr8BiPlanarFullRange
                    : kCVPixelFormatType_444YpCbCr8BiPlanarVideoRange
            case .yuv420:
                primary = fullRange
                    ? kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
                    : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            }
            return [primary] + (formats8Bit + formats10Bit + fallbackRGBA).filter { $0 != primary }
        }

        switch subsampling ?? .yuv422 {
        case .yuv422:
            primary = fullRange
                ? kCVPixelFormatType_422YpCbCr10BiPlanarFullRange
                : kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange
        case .yuv444:
            primary = fullRange
                ? kCVPixelFormatType_444YpCbCr10BiPlanarFullRange
                : kCVPixelFormatType_444YpCbCr10BiPlanarVideoRange
        case .yuv420:
            primary = fullRange
                ? kCVPixelFormatType_420YpCbCr10BiPlanarFullRange
                : kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
        }
        return [primary] + (formats10Bit + formats8Bit + fallbackRGBA).filter { $0 != primary }
    }

    /// Top-priority Metal-compatible CoreVideo pixel format matching the clip's probed format.
    public nonisolated static func preferredPixelFormat(for metadata: VideoAssetMetadata?) -> OSType {
        preferredPixelFormats(for: metadata).first ?? kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange
    }

    public func loadClip(url: URL, metadata: VideoAssetMetadata?, range: VideoClipRange) {
        loadGeneration &+= 1
        let gen = loadGeneration

        // Tear down old observers, timers, and video output BEFORE replacing player item.
        tearDownCurrentItem(replaceWithNil: false)
        compositionSegments = []
        segmentOrientations = [:]
        lastPresentedSegmentID = nil

        let initialDuration: Double
        if let metaDuration = metadata?.durationSeconds, metaDuration.isFinite, metaDuration > 0 {
            initialDuration = metaDuration
        } else {
            initialDuration = 0
        }

        let initialFPS: Double
        if let metaFPS = metadata?.nominalFrameRate, metaFPS.isFinite, metaFPS > 0 {
            initialFPS = metaFPS
        } else {
            initialFPS = Self.defaultFrameRate
        }

        self.clipRange = range
        self.currentTimeSeconds = 0
        self.durationSeconds = initialDuration
        self.nominalFrameRate = initialFPS
        self.playbackRate = 0
        syncRendererPlaybackDiagnostics()
        self.isReadyToPlay = false
        self.playbackError = nil
        self.capabilities = .allSupported
        self.transport.reset(
            durationSeconds: initialDuration,
            range: range,
            capabilities: .allSupported
        )
        self.renderer.updateVideoOrientation(.upright)

        let asset = AVURLAsset(url: url)
        let item = AVPlayerItem(asset: asset)

        let pixelFormats = Self.preferredPixelFormats(for: metadata)
        let outputAttributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: pixelFormats,
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ]
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: outputAttributes)
        output.suppressesPlayerRendering = true

        let bridge = OutputPullDelegate { [weak self] in
            Self.runOnMainActorSync { [weak self] in
                guard let self,
                      self.loadGeneration == gen,
                      !self.isParkedAtPlaybackEnd else {
                    return
                }
                if !self.isPlaying || self.isSteppedReverseActive {
                    self.pullPausedFrameAtCurrentTime()
                }
            }
        }
        output.setDelegate(bridge, queue: .main)
        item.add(output)

        self.playerItem = item
        self.videoOutput = output
        self.outputDelegateBridge = bridge

        let activePlayer: AVPlayer
        if let existing = self.player {
            existing.replaceCurrentItem(with: item)
            activePlayer = existing
        } else {
            let created = AVPlayer(playerItem: item)
            self.player = created
            activePlayer = created
        }
        activePlayer.actionAtItemEnd = .pause
        activePlayer.isMuted = isMuted
        activePlayer.volume = volume

        installObservers(for: item, player: activePlayer, generation: gen)
        loadTrackOrientationAndRate(from: asset, generation: gen)
    }

    /// Builds a zero-copy `AVMutableComposition` spanning multiple trimmed timeline segments (`V1` + `A1` + `A2+`)
    /// and routes decoded 10-bit `CVPixelBuffer`s directly through `AVPlayerItemVideoOutput` -> `VideoMetalRenderer`.
    public func loadComposition(
        segments: [CompositionSegment],
        extraAudioTracks: [TimelineAudioTrackInput] = [],
        preserveTimeSeconds: Double? = nil
    ) {
        guard !segments.isEmpty else {
            unload()
            return
        }

        loadGeneration &+= 1
        let gen = loadGeneration
        tearDownCurrentItem(replaceWithNil: false)

        compositionSegments = segments
        loadedExtraAudioTracks = extraAudioTracks
        segmentOrientations = [:]
        lastPresentedSegmentID = nil

        let totalVideoDuration = segments.reduce(0.0) { $0 + $1.durationSeconds }
        let maxExtraAudioEnd = extraAudioTracks
            .filter { !$0.isMuted }
            .flatMap { $0.clips }
            .filter { !$0.isMuted }
            .map { $0.startTimeSeconds + $0.durationSeconds }
            .max() ?? 0
        let totalDuration = max(totalVideoDuration, maxExtraAudioEnd)
        let initialFPS = segments.first?.metadata?.nominalFrameRate ?? Self.defaultFrameRate
        let safeFPS = (initialFPS.isFinite && initialFPS > 0) ? initialFPS : Self.defaultFrameRate
        let clampedPreserve = preserveTimeSeconds.map { min(max(0, $0), max(0, totalDuration)) } ?? 0

        self.clipRange = .full
        self.currentTimeSeconds = clampedPreserve
        self.durationSeconds = totalDuration
        self.nominalFrameRate = safeFPS
        self.playbackRate = 0
        syncRendererPlaybackDiagnostics()
        self.isReadyToPlay = false
        self.playbackError = nil
        self.capabilities = .allSupported
        self.transport.reset(durationSeconds: totalDuration, range: .full, capabilities: .allSupported)

        let preferredFormats = Self.preferredPixelFormats(for: segments.first?.metadata)

        compositionBuildTask = Task { [weak self] in
            let buildResult: (
                composition: AVMutableComposition,
                audioMix: AVAudioMix?,
                orientations: [UUID: VideoDisplayOrientation],
                fps: Double,
                actualDuration: Double
            )? = await Self.buildComposition(
                from: segments,
                extraAudioTracks: extraAudioTracks,
                fallbackFPS: safeFPS
            )

            guard !Task.isCancelled, let buildResult else { return }

            await MainActor.run { [weak self] in
                guard let self, self.loadGeneration == gen else { return }

                self.segmentOrientations = buildResult.orientations
                self.durationSeconds = buildResult.actualDuration
                self.nominalFrameRate = buildResult.fps
                self.transport.updateDuration(buildResult.actualDuration)

                let item = AVPlayerItem(asset: buildResult.composition)
                item.audioMix = buildResult.audioMix
                let outputAttributes: [String: Any] = [
                    kCVPixelBufferPixelFormatTypeKey as String: preferredFormats,
                    kCVPixelBufferMetalCompatibilityKey as String: true,
                ]
                let output = AVPlayerItemVideoOutput(pixelBufferAttributes: outputAttributes)
                output.suppressesPlayerRendering = true

                let bridge = OutputPullDelegate { [weak self] in
                    Self.runOnMainActorSync { [weak self] in
                        guard let self,
                              self.loadGeneration == gen,
                              !self.isParkedAtPlaybackEnd else {
                            return
                        }
                        if !self.isPlaying || self.isSteppedReverseActive {
                            self.pullPausedFrameAtCurrentTime()
                        }
                    }
                }
                output.setDelegate(bridge, queue: .main)
                item.add(output)

                self.playerItem = item
                self.videoOutput = output
                self.outputDelegateBridge = bridge

                let activePlayer: AVPlayer
                if let existing = self.player {
                    existing.replaceCurrentItem(with: item)
                    activePlayer = existing
                } else {
                    let created = AVPlayer(playerItem: item)
                    self.player = created
                    activePlayer = created
                }
                activePlayer.actionAtItemEnd = .pause
                activePlayer.isMuted = self.isMuted
                activePlayer.volume = self.volume

                self.installObservers(for: item, player: activePlayer, generation: gen)

                let seekSec = min(max(0, clampedPreserve), max(0, buildResult.actualDuration))
                self.syncSegmentForTime(seekSec)
                if seekSec > 0.001 {
                    let target = CMTime(seconds: seekSec, preferredTimescale: TransportStateMachine.defaultTimescale)
                    self.enqueueSeek(to: target, exact: true, postRate: nil)
                }
            }
        }
    }

    private nonisolated static func buildComposition(
        from segments: [CompositionSegment],
        extraAudioTracks: [TimelineAudioTrackInput],
        fallbackFPS: Double
    ) async -> (
        composition: AVMutableComposition,
        audioMix: AVAudioMix?,
        orientations: [UUID: VideoDisplayOrientation],
        fps: Double,
        actualDuration: Double
    )? {
        let composition = AVMutableComposition()
        guard let v1Track = composition.addMutableTrack(
            withMediaType: .video,
            preferredTrackID: kCMPersistentTrackID_Invalid
        ) else {
            return nil
        }

        let needsA1 = segments.contains { $0.hasAudio && !$0.isAudioMuted }
        let a1Track = needsA1
            ? composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
            : nil

        var orientations: [UUID: VideoDisplayOrientation] = [:]
        var cursor = CMTime.zero
        var firstFPS = fallbackFPS

        for (index, segment) in segments.enumerated() {
            if Task.isCancelled { return nil }
            let asset = AVURLAsset(url: segment.url)
            guard let videoTracks = try? await asset.loadTracks(withMediaType: .video),
                  let srcVideo = videoTracks.first else {
                continue
            }

            let assetDuration = (try? await asset.load(.duration)) ?? .zero
            let assetSeconds = (assetDuration.isValid && !assetDuration.isIndefinite && assetDuration.seconds.isFinite)
                ? max(0, assetDuration.seconds)
                : segment.trimEndSeconds
            let preferredTransform = (try? await srcVideo.load(.preferredTransform)) ?? .identity
            let nominalFPS = (try? await srcVideo.load(.nominalFrameRate)) ?? 0
            if index == 0 && nominalFPS > 0 && nominalFPS.isFinite {
                firstFPS = Double(nominalFPS)
            }

            orientations[segment.clipID] = VideoDisplayOrientation(preferredTransform: preferredTransform)

            let clampedStart = min(max(0, segment.trimStartSeconds), max(0, assetSeconds - TimelineClip.minimumDurationSeconds))
            let clampedEnd = min(max(clampedStart + TimelineClip.minimumDurationSeconds, segment.trimEndSeconds), max(clampedStart + TimelineClip.minimumDurationSeconds, assetSeconds))
            let timescale: CMTimeScale = 600
            let startTime = CMTime(seconds: clampedStart, preferredTimescale: timescale)
            let rangeDuration = CMTime(seconds: clampedEnd - clampedStart, preferredTimescale: timescale)
            let timeRange = CMTimeRange(start: startTime, duration: rangeDuration)

            do {
                try v1Track.insertTimeRange(timeRange, of: srcVideo, at: cursor)
            } catch {
                continue
            }

            if let a1Track, segment.hasAudio && !segment.isAudioMuted,
               let audioTracks = try? await asset.loadTracks(withMediaType: .audio),
               let srcAudio = audioTracks.first {
                let audioRange = CMTimeRange(start: startTime, duration: rangeDuration)
                try? a1Track.insertTimeRange(audioRange, of: srcAudio, at: cursor)
            }

            cursor = CMTimeAdd(cursor, rangeDuration)
        }

        let builtAudio = await TimelineAudioCompositionBuilder.appendExtraAudioTracks(
            a1Track: a1Track,
            extraTracks: extraAudioTracks,
            into: composition
        )
        let videoSeconds = cursor.seconds.isFinite ? max(0, cursor.seconds) : 0
        let totalSeconds = max(videoSeconds, builtAudio.maxAudioEndSeconds)
        return (composition, builtAudio.audioMix, orientations, firstFPS, totalSeconds)
    }

    private func syncSegmentForTime(_ seconds: Double) {
        guard !compositionSegments.isEmpty else { return }
        let safeSeconds = (seconds.isFinite && seconds >= 0) ? seconds : 0
        let matched = compositionSegments.first(where: {
            safeSeconds >= $0.timelineStartSeconds && safeSeconds < ($0.timelineStartSeconds + $0.durationSeconds)
        }) ?? compositionSegments.last

        guard let matched else { return }
        if matched.clipID != lastPresentedSegmentID {
            lastPresentedSegmentID = matched.clipID
            renderer.updateVideoOrientation(segmentOrientations[matched.clipID] ?? .upright)
            onActiveSegmentChanged?(matched.clipID)
        }
    }

    public func unload() {
        loadGeneration &+= 1
        tearDownCurrentItem(replaceWithNil: true)
        compositionSegments = []
        loadedExtraAudioTracks = []
        segmentOrientations = [:]
        lastPresentedSegmentID = nil

        playbackRate = 0
        syncRendererPlaybackDiagnostics()
        currentTimeSeconds = 0
        durationSeconds = 0
        nominalFrameRate = Self.defaultFrameRate
        clipRange = .full
        isReadyToPlay = false
        playbackError = nil
        capabilities = .allSupported
        transport.reset(durationSeconds: 0, range: .full, capabilities: .allSupported)
        renderer.updateVideoOrientation(.upright)
        renderer.clearFrameAndFlushCache()
    }

    public func handle(_ command: TransportCommand) {
        let action = transport.handle(command, currentSeconds: currentTimeSeconds)
        applyTransportAction(action)
    }

    public func pause() {
        handle(.pause)
    }

    public func seek(toSeconds seconds: Double, exact: Bool = false) {
        let safeSeconds = seconds.isFinite ? max(0, seconds) : 0
        let clamped = durationSeconds > 0 ? min(safeSeconds, durationSeconds) : safeSeconds
        stopReverseStepLoop()
        isParkedAtPlaybackEnd = false
        if playbackRate < 0 && !capabilities.canPlayReverse {
            playbackRate = 0
            transport.setExternalRate(0)
            syncRendererPlaybackDiagnostics()
        }
        currentTimeSeconds = clamped
        let targetTime = CMTime(
            seconds: clamped,
            preferredTimescale: TransportStateMachine.defaultTimescale
        )
        enqueueSeek(to: targetTime, exact: exact, postRate: nil)
    }

    public func setInPoint(seconds: Double?) {
        let action = transport.setInPoint(seconds: seconds)
        applyTransportAction(action)
    }

    public func setOutPoint(seconds: Double?) {
        let action = transport.setOutPoint(seconds: seconds)
        applyTransportAction(action)
    }

    public func toggleMute() {
        isMuted.toggle()
        player?.isMuted = isMuted
    }

    public func setVolume(_ newVolume: Float) {
        let clamped = newVolume.isFinite ? min(max(newVolume, 0.0), 1.0) : 1.0
        volume = clamped
        player?.volume = clamped
    }

    /// Called synchronously on `@MainActor` from `VideoMetalViewportView`'s `MTKViewDelegate`.
    /// Must NO-OP while playing if `hasNewPixelBuffer(forItemTime:)` is false (avoiding ProMotion overdraw).
    public func pullFrameForDisplay(hostTime: CFTimeInterval) {
        guard let videoOutput, let player else { return }

        if isPlaying && !isSteppedReverseActive {
            guard !isParkedAtPlaybackEnd, player.rate != 0 else { return }
            let itemTime = videoOutput.itemTime(forHostTime: hostTime)
            guard itemTime.isValid, !itemTime.isIndefinite else { return }
            guard videoOutput.hasNewPixelBuffer(forItemTime: itemTime) else { return }

            var displayTime = CMTime.invalid
            guard let pixelBuffer = videoOutput.copyPixelBuffer(
                forItemTime: itemTime,
                itemTimeForDisplay: &displayTime
            ) else {
                return
            }
            let effectiveTime = displayTime.isValid ? displayTime : itemTime
            let rawSeconds = effectiveTime.seconds
            if rawSeconds.isFinite {
                let clamped = clampedPlaybackSeconds(rawSeconds)
                syncSegmentForTime(clamped)
                syncRendererPlaybackDiagnostics()
                renderer.submitPixelBuffer(pixelBuffer, presentationTime: effectiveTime)
                currentTimeSeconds = clamped
                let boundaryAction = transport.checkBoundary(currentSeconds: clamped)
                if boundaryAction == .setRate(0),
                   clamped >= transport.effectiveOutSeconds - TransportStateMachine.boundaryEpsilonSeconds {
                    stopAtPlaybackEnd(endSeconds: transport.effectiveOutSeconds)
                } else {
                    applyTransportAction(boundaryAction)
                }
            } else {
                syncRendererPlaybackDiagnostics()
                renderer.submitPixelBuffer(pixelBuffer, presentationTime: effectiveTime)
            }
            return
        }

        // Paused display callback: never query itemTime(forHostTime:) while the timebase is stopped.
        guard !isParkedAtPlaybackEnd, !isSeekInFlight else { return }
        let candidateTime = player.currentTime()
        guard candidateTime.isValid, !candidateTime.isIndefinite,
              videoOutput.hasNewPixelBuffer(forItemTime: candidateTime) else {
            return
        }
        var displayTime = CMTime.invalid
        if let pixelBuffer = videoOutput.copyPixelBuffer(
            forItemTime: candidateTime,
            itemTimeForDisplay: &displayTime
        ) {
            if displayTime.isValid,
               abs(displayTime.seconds - candidateTime.seconds) > 0.5 {
                return
            }
            let effectiveTime = displayTime.isValid ? displayTime : candidateTime
            let rawSeconds = effectiveTime.seconds
            if rawSeconds.isFinite {
                let clamped = clampedPlaybackSeconds(rawSeconds)
                syncSegmentForTime(clamped)
                syncRendererPlaybackDiagnostics()
                renderer.submitPixelBuffer(pixelBuffer, presentationTime: effectiveTime)
                currentTimeSeconds = clamped
            } else {
                syncRendererPlaybackDiagnostics()
                renderer.submitPixelBuffer(pixelBuffer, presentationTime: effectiveTime)
            }
        }
    }

    // MARK: - Private Setup & Teardown

    private func syncRendererPlaybackDiagnostics() {
        renderer.updatePlaybackDiagnostics(isPlaying: isPlaying, playerRate: player?.rate ?? 0)
    }

    private nonisolated static func runOnMainActorSync(_ body: @MainActor @Sendable @escaping () -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated(body)
        } else {
            DispatchQueue.main.async {
                MainActor.assumeIsolated(body)
            }
        }
    }

    private func clampedPlaybackSeconds(_ seconds: Double) -> Double {
        let safe = seconds.isFinite ? max(0, seconds) : 0
        return durationSeconds > 0 ? min(safe, durationSeconds) : safe
    }

    private func tearDownCurrentItem(replaceWithNil: Bool) {
        compositionBuildTask?.cancel()
        compositionBuildTask = nil
        stopReverseStepLoop()
        trackMetadataTask?.cancel()
        trackMetadataTask = nil

        seekGeneration &+= 1
        isSeekInFlight = false
        isParkedAtPlaybackEnd = false
        pendingSeek = nil

        player?.pause()
        player?.rate = 0

        statusObservation?.invalidate()
        statusObservation = nil

        if let endObserver = endOfItemObserver {
            NotificationCenter.default.removeObserver(endObserver)
            endOfItemObserver = nil
        }
        if let failObserver = failedToEndObserver {
            NotificationCenter.default.removeObserver(failObserver)
            failedToEndObserver = nil
        }

        if let token = timeObserverToken, let activePlayer = player {
            activePlayer.removeTimeObserver(token)
            timeObserverToken = nil
        }

        playerItem?.cancelPendingSeeks()
        if let output = videoOutput {
            output.setDelegate(nil, queue: nil)
            playerItem?.remove(output)
            videoOutput = nil
        }
        outputDelegateBridge = nil
        playerItem = nil

        if replaceWithNil {
            player?.replaceCurrentItem(with: nil)
        }
    }

    private func installObservers(for item: AVPlayerItem, player: AVPlayer, generation: UInt64) {
        statusObservation = item.observe(\.status, options: [.initial, .new]) { [weak self] observedItem, _ in
            Self.runOnMainActorSync { [weak self] in
                guard let self, self.loadGeneration == generation else { return }
                self.handleItemStatusChange(observedItem)
            }
        }

        let interval = CMTime(
            seconds: Self.periodicObserverIntervalSeconds,
            preferredTimescale: TransportStateMachine.defaultTimescale
        )
        timeObserverToken = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self, weak player] time in
            Self.runOnMainActorSync { [weak self, weak player] in
                guard let self, self.loadGeneration == generation else { return }
                let seconds = time.seconds
                guard seconds.isFinite else { return }
                guard self.isPlaying,
                      !self.isSeekInFlight,
                      !self.isSteppedReverseActive,
                      !self.isParkedAtPlaybackEnd,
                      (player?.rate ?? 0) != 0 else {
                    return
                }
                let clamped = self.clampedPlaybackSeconds(seconds)
                self.currentTimeSeconds = clamped
                let action = self.transport.checkBoundary(currentSeconds: clamped)
                if action == .setRate(0),
                   clamped >= self.transport.effectiveOutSeconds - TransportStateMachine.boundaryEpsilonSeconds {
                    self.stopAtPlaybackEnd(endSeconds: self.transport.effectiveOutSeconds)
                } else {
                    self.applyTransportAction(action)
                }
            }
        }

        endOfItemObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Self.runOnMainActorSync { [weak self] in
                guard let self, self.loadGeneration == generation else { return }
                let endTime = self.durationSeconds > 0
                    ? self.transport.effectiveOutSeconds
                    : self.currentTimeSeconds
                let action = self.transport.checkBoundary(currentSeconds: endTime)
                if case .seekAndSetRate = action {
                    self.applyTransportAction(action)
                } else {
                    self.stopAtPlaybackEnd(endSeconds: endTime)
                }
            }
        }

        failedToEndObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] notification in
            let errorMessage = (notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error)?.localizedDescription
            Self.runOnMainActorSync { [weak self] in
                guard let self, self.loadGeneration == generation else { return }
                self.playbackError = errorMessage ?? "Playback failed before reaching end of clip."
                self.transport.setExternalRate(0)
                self.playbackRate = 0
                self.player?.rate = 0
                self.syncRendererPlaybackDiagnostics()
            }
        }
    }

    private func handleItemStatusChange(_ item: AVPlayerItem) {
        switch item.status {
        case .readyToPlay:
            let itemDuration = item.duration.seconds
            if itemDuration.isFinite && itemDuration > 0 {
                durationSeconds = itemDuration
                transport.updateDuration(itemDuration)
            }
            let itemCapabilities = PlaybackCapabilities(
                canPlayFastForward: item.canPlayFastForward,
                canPlayReverse: item.canPlayReverse,
                canPlayFastReverse: item.canPlayFastReverse,
                canPlaySlowReverse: item.canPlaySlowReverse
            )
            capabilities = itemCapabilities
            transport.capabilities = itemCapabilities
            isReadyToPlay = true
            playbackError = nil

            videoOutput?.requestNotificationOfMediaDataChange(
                withAdvanceInterval: Self.seekAdvanceNotificationInterval
            )
            if (!isPlaying || isSteppedReverseActive), !isParkedAtPlaybackEnd {
                pullPausedFrameAtCurrentTime()
            }

        case .failed:
            isReadyToPlay = false
            playbackError = item.error?.localizedDescription ?? "Unable to decode video item."
            stopReverseStepLoop()
            transport.setExternalRate(0)
            playbackRate = 0
            syncRendererPlaybackDiagnostics()

        case .unknown:
            break

        @unknown default:
            break
        }
    }

    private func loadTrackOrientationAndRate(from asset: AVURLAsset, generation: UInt64) {
        trackMetadataTask = Task { [weak self] in
            guard let tracks = try? await asset.loadTracks(withMediaType: .video),
                  let track = tracks.first,
                  !Task.isCancelled else {
                return
            }
            let preferredTransform = (try? await track.load(.preferredTransform)) ?? .identity
            let nominalFPS = (try? await track.load(.nominalFrameRate)) ?? 0
            guard !Task.isCancelled else { return }

            await MainActor.run { [weak self] in
                guard let self, self.loadGeneration == generation else { return }
                let orientation = VideoDisplayOrientation(preferredTransform: preferredTransform)
                self.renderer.updateVideoOrientation(orientation)
                if nominalFPS > 0 && nominalFPS.isFinite {
                    self.nominalFrameRate = Double(nominalFPS)
                }
            }
        }
    }

    // MARK: - Transport & Seek Execution

    private func stopAtPlaybackEnd(endSeconds: Double) {
        stopReverseStepLoop()
        pendingSeek = nil
        isSeekInFlight = false
        seekGeneration &+= 1
        playerItem?.cancelPendingSeeks()
        isParkedAtPlaybackEnd = true
        transport.setExternalRate(0)
        playbackRate = 0
        player?.rate = 0
        syncRendererPlaybackDiagnostics()
        let clampedEnd = clampedPlaybackSeconds(endSeconds)
        syncSegmentForTime(clampedEnd)
        currentTimeSeconds = clampedEnd
    }

    private func applyTransportAction(_ action: TransportAction) {
        switch action {
        case .none:
            break

        case .setRate(let newRate):
            stopReverseStepLoop()
            if newRate != 0 {
                isParkedAtPlaybackEnd = false
                pendingSeek = nil
                isSeekInFlight = false
                seekGeneration &+= 1
                playerItem?.cancelPendingSeeks()
                playbackRate = newRate
                player?.rate = newRate
                syncRendererPlaybackDiagnostics()
            } else {
                playbackRate = 0
                player?.rate = 0
                syncRendererPlaybackDiagnostics()
                if !isSeekInFlight && !isParkedAtPlaybackEnd {
                    pullPausedFrameAtCurrentTime(requireNewBuffer: true, allowTimeOverwrite: false)
                }
            }

        case .seekAndSetRate(let seconds, let newRate):
            stopReverseStepLoop()
            isParkedAtPlaybackEnd = false
            playbackRate = newRate
            let targetTime = CMTime(
                seconds: seconds,
                preferredTimescale: TransportStateMachine.defaultTimescale
            )
            if newRate < 0 && !capabilities.canPlayReverse {
                player?.rate = 0
                syncRendererPlaybackDiagnostics()
                currentTimeSeconds = clampedPlaybackSeconds(seconds)
                enqueueSeek(to: targetTime, exact: true, postRate: nil)
                startReverseStepLoop(speed: newRate)
            } else {
                player?.rate = 0
                syncRendererPlaybackDiagnostics()
                enqueueSeek(to: targetTime, exact: true, postRate: newRate)
            }

        case .steppedReverse(let speed):
            isParkedAtPlaybackEnd = false
            playbackRate = speed
            player?.rate = 0
            syncRendererPlaybackDiagnostics()
            startReverseStepLoop(speed: speed)

        case .stepFrames(let count):
            stopReverseStepLoop()
            isParkedAtPlaybackEnd = false
            playbackRate = 0
            player?.rate = 0
            syncRendererPlaybackDiagnostics()
            videoOutput?.requestNotificationOfMediaDataChange(
                withAdvanceInterval: Self.seekAdvanceNotificationInterval
            )
            playerItem?.step(byCount: count)
            if let time = player?.currentTime(), time.seconds.isFinite {
                currentTimeSeconds = clampedPlaybackSeconds(time.seconds)
            }
            pullPausedFrameAtCurrentTime()

        case .updateRange(let newRange):
            if clipRange != newRange {
                clipRange = newRange
                onRangeChanged?(newRange)
            }

        case .setLoopEnabled(let enabled):
            isLoopEnabled = enabled
        }
    }

    private func pullPausedFrameAtCurrentTime(
        requireNewBuffer: Bool = false,
        allowTimeOverwrite: Bool = true
    ) {
        guard !isParkedAtPlaybackEnd, let videoOutput, let player else { return }
        let targetTime = player.currentTime()
        guard targetTime.isValid, !targetTime.isIndefinite else { return }
        if requireNewBuffer && !videoOutput.hasNewPixelBuffer(forItemTime: targetTime) {
            return
        }

        var displayTime = CMTime.invalid
        guard let pixelBuffer = videoOutput.copyPixelBuffer(
            forItemTime: targetTime,
            itemTimeForDisplay: &displayTime
        ) else {
            return
        }
        let isStaleDisplayTime = displayTime.isValid && abs(displayTime.seconds - targetTime.seconds) > 0.5
        if isStaleDisplayTime && requireNewBuffer {
            return
        }

        let effectiveTime = (displayTime.isValid && !isStaleDisplayTime) ? displayTime : targetTime
        let rawSeconds = effectiveTime.seconds
        if rawSeconds.isFinite {
            let clamped = clampedPlaybackSeconds(rawSeconds)
            syncSegmentForTime(clamped)
            syncRendererPlaybackDiagnostics()
            renderer.submitPixelBuffer(pixelBuffer, presentationTime: effectiveTime)
            if allowTimeOverwrite && !isSeekInFlight && !isStaleDisplayTime {
                currentTimeSeconds = clamped
            }
        } else {
            syncRendererPlaybackDiagnostics()
            renderer.submitPixelBuffer(pixelBuffer, presentationTime: effectiveTime)
        }
    }

    private func enqueueSeek(to time: CMTime, exact: Bool, postRate: Float?) {
        guard let player else { return }
        if isSeekInFlight {
            pendingSeek = (time, exact, postRate)
            return
        }
        executeSeek(on: player, time: time, exact: exact, postRate: postRate)
    }

    private func executeSeek(
        on player: AVPlayer,
        time: CMTime,
        exact: Bool,
        postRate: Float?
    ) {
        isSeekInFlight = true
        seekGeneration &+= 1
        let gen = loadGeneration
        let seekGen = seekGeneration
        let tolerance: CMTime = exact
            ? .zero
            : CMTime(
                seconds: Self.scrubToleranceSeconds,
                preferredTimescale: TransportStateMachine.defaultTimescale
            )

        videoOutput?.requestNotificationOfMediaDataChange(
            withAdvanceInterval: Self.seekAdvanceNotificationInterval
        )

        player.seek(to: time, toleranceBefore: tolerance, toleranceAfter: tolerance) { [weak self] finished in
            Self.runOnMainActorSync { [weak self] in
                guard let self,
                      self.loadGeneration == gen,
                      self.seekGeneration == seekGen else {
                    return
                }
                self.isSeekInFlight = false

                if let next = self.pendingSeek {
                    self.pendingSeek = nil
                    if let currentPlayer = self.player {
                        self.executeSeek(
                            on: currentPlayer,
                            time: next.time,
                            exact: next.exact,
                            postRate: next.postRate
                        )
                        return
                    }
                }

                if finished {
                    let actualSeconds = player.currentTime().seconds
                    if actualSeconds.isFinite {
                        self.currentTimeSeconds = self.clampedPlaybackSeconds(actualSeconds)
                    }
                    if let postRate, self.transport.rate == postRate {
                        self.playbackRate = postRate
                        player.rate = postRate
                        self.syncRendererPlaybackDiagnostics()
                        if postRate == 0 {
                            self.pullPausedFrameAtCurrentTime()
                        }
                    } else if !self.isPlaying || self.isSteppedReverseActive {
                        self.pullPausedFrameAtCurrentTime()
                    }
                }
            }
        }
    }

    private func startReverseStepLoop(speed: Float) {
        stopReverseStepLoop()
        let gen = loadGeneration
        let initialSpeed = abs(Double(speed))
        guard initialSpeed > 0 else { return }

        reverseStepTask = Task { @MainActor [weak self] in
            var lastTick = ContinuousClock.now
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: Self.reverseStepIntervalNanoseconds)
                guard !Task.isCancelled,
                      let self,
                      self.loadGeneration == gen,
                      self.transport.rate < 0,
                      !self.capabilities.canPlayReverse else {
                    break
                }
                if self.isSeekInFlight {
                    continue
                }

                let now = ContinuousClock.now
                let elapsed = lastTick.duration(to: now)
                lastTick = now
                let rawDt = Double(elapsed.components.seconds) +
                    Double(elapsed.components.attoseconds) * 1e-18
                let dt = min(max(0.01, rawDt), 0.5)
                let stepSeconds = dt * abs(Double(self.transport.rate))
                let nextSeconds = max(0, self.currentTimeSeconds - stepSeconds)

                let boundaryAction = self.transport.checkBoundary(currentSeconds: nextSeconds)
                if boundaryAction != .none {
                    self.applyTransportAction(boundaryAction)
                    if self.transport.rate == 0 {
                        break
                    }
                    continue
                }

                self.currentTimeSeconds = nextSeconds
                let targetTime = CMTime(
                    seconds: nextSeconds,
                    preferredTimescale: TransportStateMachine.defaultTimescale
                )
                self.enqueueSeek(to: targetTime, exact: true, postRate: nil)
            }
        }
    }

    private func stopReverseStepLoop() {
        reverseStepTask?.cancel()
        reverseStepTask = nil
    }

    func overrideCapabilitiesForTesting(_ newCapabilities: PlaybackCapabilities) {
        capabilities = newCapabilities
        transport.capabilities = newCapabilities
    }
}

private final class OutputPullDelegate: NSObject, AVPlayerItemOutputPullDelegate, @unchecked Sendable {
    private let onMediaDataAvailable: @Sendable () -> Void

    init(onMediaDataAvailable: @escaping @Sendable () -> Void) {
        self.onMediaDataAvailable = onMediaDataAvailable
    }

    func outputMediaDataWillChange(_ sender: AVPlayerItemOutput) {
        onMediaDataAvailable()
    }
}
