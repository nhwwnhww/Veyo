import AVFoundation
import CoreMedia
import CoreVideo
import EditEngine
import Foundation
import Metal
import os

public struct VideoTransitionClipRenderConfig: Sendable {
    public let grade: VideoGradeSettings
    public let crop: VideoCropSettings
    public let lutURL: URL?

    public init(
        grade: VideoGradeSettings = .default,
        crop: VideoCropSettings = .full,
        lutURL: URL? = nil
    ) {
        self.grade = grade
        self.crop = crop
        self.lutURL = lutURL
    }
}

/// Thread-safe live state container shared between `VideoPlayerController` / `VideoTimelineExporter`
/// and `VideoTransitionCompositor` so transition parameter edits and color grades reflect instantly
/// without rebuilding the `AVMutableComposition`.
public final class VideoTransitionRenderSession: @unchecked Sendable {
    private struct State {
        var transitionsByFromClipID: [UUID: TimelineTransition] = [:]
        var clipConfigs: [UUID: VideoTransitionClipRenderConfig] = [:]
        var isBypassingGrading: Bool = false
    }

    public let renderer: VideoMetalRenderer
    private let stateLock = OSAllocatedUnfairLock<State>(initialState: State())

    public init(renderer: VideoMetalRenderer) {
        self.renderer = renderer
    }

    public func syncAll(
        transitions: [UUID: TimelineTransition],
        clipConfigs: [UUID: VideoTransitionClipRenderConfig],
        bypassGrading: Bool
    ) {
        stateLock.withLock { state in
            state.transitionsByFromClipID = transitions
            state.clipConfigs = clipConfigs
            state.isBypassingGrading = bypassGrading
        }
    }

    public func updateTransition(_ transition: TimelineTransition?, forFromClipID clipID: UUID) {
        stateLock.withLock { state in
            if let transition {
                state.transitionsByFromClipID[clipID] = transition
            } else {
                state.transitionsByFromClipID.removeValue(forKey: clipID)
            }
        }
    }

    public func updateClipConfig(_ config: VideoTransitionClipRenderConfig, forClipID clipID: UUID) {
        stateLock.withLock { state in
            state.clipConfigs[clipID] = config
        }
    }

    public func updateBypassGrading(_ bypass: Bool) {
        stateLock.withLock { state in
            state.isBypassingGrading = bypass
        }
    }

    public func transition(forFromClipID clipID: UUID) -> TimelineTransition? {
        stateLock.withLock { $0.transitionsByFromClipID[clipID] }
    }

    public func clipConfig(forClipID clipID: UUID) -> VideoTransitionClipRenderConfig {
        stateLock.withLock { $0.clipConfigs[clipID] ?? VideoTransitionClipRenderConfig() }
    }

    public func isBypassingGrading() -> Bool {
        stateLock.withLock { $0.isBypassingGrading }
    }
}

public final class VideoTransitionCompositionInstruction: NSObject, AVVideoCompositionInstructionProtocol, @unchecked Sendable {
    public let timeRange: CMTimeRange
    public let enablePostProcessing: Bool = false
    public let containsTweening: Bool
    public let requiredSourceTrackIDs: [NSValue]?
    public let passthroughTrackID: CMPersistentTrackID = kCMPersistentTrackID_Invalid

    public let isTransition: Bool
    public let bakeSingleClipGrading: Bool
    public let fromTrackID: CMPersistentTrackID
    public let toTrackID: CMPersistentTrackID
    public let fromClipID: UUID
    public let toClipID: UUID?
    public let fromOrientation: VideoDisplayOrientation
    public let toOrientation: VideoDisplayOrientation
    public let fallbackTransition: TimelineTransition?
    public let session: VideoTransitionRenderSession

    public init(
        timeRange: CMTimeRange,
        isTransition: Bool,
        bakeSingleClipGrading: Bool,
        fromTrackID: CMPersistentTrackID,
        toTrackID: CMPersistentTrackID,
        fromClipID: UUID,
        toClipID: UUID?,
        fromOrientation: VideoDisplayOrientation,
        toOrientation: VideoDisplayOrientation,
        fallbackTransition: TimelineTransition?,
        session: VideoTransitionRenderSession
    ) {
        self.timeRange = timeRange
        self.containsTweening = isTransition
        self.isTransition = isTransition
        self.bakeSingleClipGrading = bakeSingleClipGrading
        self.fromTrackID = fromTrackID
        self.toTrackID = toTrackID
        self.fromClipID = fromClipID
        self.toClipID = toClipID
        self.fromOrientation = fromOrientation
        self.toOrientation = toOrientation
        self.fallbackTransition = fallbackTransition
        self.session = session

        if isTransition {
            self.requiredSourceTrackIDs = [
                NSNumber(value: fromTrackID),
                NSNumber(value: toTrackID),
            ]
        } else {
            self.requiredSourceTrackIDs = [NSNumber(value: fromTrackID)]
        }
        super.init()
    }
}

/// Zero-copy `AVVideoCompositing` implementation backed by `VideoMetalRenderer` and `.rgba16Float`
/// (`kCVPixelFormatType_64RGBAHalf`) render targets.
/// Live playback passes single-clip frames through untouched for maximum performance, while overlap
/// windows grade both streams and composite them via `video_transition_kernel`.
public final class VideoTransitionCompositor: NSObject, AVVideoCompositing, @unchecked Sendable {
    private static let cacheFlushIntervalFrames = 16

    public var sourcePixelBufferAttributes: [String: any Sendable]? {
        [
            kCVPixelBufferPixelFormatTypeKey as String: [
                kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange,
                kCVPixelFormatType_422YpCbCr10BiPlanarFullRange,
                kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
                kCVPixelFormatType_420YpCbCr10BiPlanarFullRange,
                kCVPixelFormatType_444YpCbCr10BiPlanarVideoRange,
                kCVPixelFormatType_444YpCbCr10BiPlanarFullRange,
                kCVPixelFormatType_422YpCbCr8BiPlanarVideoRange,
                kCVPixelFormatType_422YpCbCr8BiPlanarFullRange,
                kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
                kCVPixelFormatType_64RGBAHalf,
            ],
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ]
    }

    public var requiredPixelBufferAttributesForRenderContext: [String: any Sendable] {
        [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_64RGBAHalf,
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ]
    }

    private let renderQueue = DispatchQueue(
        label: "com.veyo.video.transitionCompositor",
        qos: .userInteractive
    )
    private let cancelledLock = OSAllocatedUnfairLock<Bool>(initialState: false)
    private var textureCache: CVMetalTextureCache?
    private var scratchTextureA: MTLTexture?
    private var scratchTextureB: MTLTexture?
    private var renderedFrameCount: Int = 0

    public override init() {
        super.init()
    }

    deinit {
        if let cache = textureCache {
            CVMetalTextureCacheFlush(cache, 0)
        }
    }

    public func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {
        renderQueue.async { [weak self] in
            guard let self else { return }
            self.scratchTextureA = nil
            self.scratchTextureB = nil
            if let cache = self.textureCache {
                CVMetalTextureCacheFlush(cache, 0)
            }
        }
    }

    public func cancelAllPendingVideoCompositionRequests() {
        cancelledLock.withLock { $0 = true }
        renderQueue.async { [weak self] in
            guard let self else { return }
            self.cancelledLock.withLock { $0 = false }
            if let cache = self.textureCache {
                CVMetalTextureCacheFlush(cache, 0)
            }
        }
    }

    public func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        guard let instruction = request.videoCompositionInstruction as? VideoTransitionCompositionInstruction else {
            request.finish(with: VideoEngineError.pipelineCreationFailed("Invalid video composition instruction."))
            return
        }

        cancelledLock.withLock { $0 = false }
        renderQueue.async { [weak self] in
            guard let self else {
                request.finishCancelledRequest()
                return
            }
            if self.cancelledLock.withLock({ $0 }) {
                request.finishCancelledRequest()
                return
            }
            self.process(request: request, instruction: instruction)
        }
    }

    private func ensureTextureCache(for device: MTLDevice) throws -> CVMetalTextureCache {
        if let existing = textureCache {
            return existing
        }
        var created: CVMetalTextureCache?
        let status = CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &created)
        guard status == kCVReturnSuccess, let created else {
            throw VideoEngineError.textureCacheCreationFailed(status)
        }
        self.textureCache = created
        return created
    }

    private func process(
        request: AVAsynchronousVideoCompositionRequest,
        instruction: VideoTransitionCompositionInstruction
    ) {
        let renderer = instruction.session.renderer

        if !instruction.isTransition {
            guard let srcA = request.sourceFrame(byTrackID: instruction.fromTrackID) else {
                request.finish(with: VideoEngineError.pipelineCreationFailed("Missing source frame for video track."))
                return
            }

            if !instruction.bakeSingleClipGrading {
                request.finish(withComposedVideoFrame: srcA)
                return
            }

            guard let dstPB = request.renderContext.newPixelBuffer() else {
                request.finish(with: VideoEngineError.pipelineCreationFailed("Unable to allocate output pixel buffer."))
                return
            }

            do {
                let cache = try ensureTextureCache(for: renderer.device)
                let cfg = instruction.session.clipConfig(forClipID: instruction.fromClipID)
                try renderer.renderPixelBuffer(
                    srcA,
                    into: dstPB,
                    grade: cfg.grade,
                    crop: cfg.crop,
                    orientation: instruction.fromOrientation,
                    lutURL: cfg.lutURL,
                    textureCache: cache
                )
                flushCachePeriodically(cache)
                request.finish(withComposedVideoFrame: dstPB)
            } catch {
                request.finish(with: error)
            }
            return
        }

        // Overlap transition frame
        let rawSrcA = request.sourceFrame(byTrackID: instruction.fromTrackID)
        let rawSrcB = request.sourceFrame(byTrackID: instruction.toTrackID)
        guard let srcA = rawSrcA ?? rawSrcB,
              let srcB = rawSrcB ?? rawSrcA else {
            request.finish(with: VideoEngineError.pipelineCreationFailed("Missing source frames for transition."))
            return
        }

        guard let dstPB = request.renderContext.newPixelBuffer() else {
            request.finish(with: VideoEngineError.pipelineCreationFailed("Unable to allocate transition output buffer."))
            return
        }

        let startSec = instruction.timeRange.start.seconds
        let durSec = max(0.0001, instruction.timeRange.duration.seconds)
        let compSec = request.compositionTime.seconds
        let rawProgress = (compSec.isFinite && startSec.isFinite)
            ? min(max((compSec - startSec) / durSec, 0.0), 1.0)
            : 0.0

        let liveTransition = instruction.session.transition(forFromClipID: instruction.fromClipID)
            ?? instruction.fallbackTransition
            ?? TimelineTransition(effectID: "cross_dissolve", name: "胶片柔和叠化")
        let easedProgress = Float(liveTransition.easing.evaluate(rawProgress))

        let cfgA = instruction.session.clipConfig(forClipID: instruction.fromClipID)
        let cfgB = instruction.toClipID.map { instruction.session.clipConfig(forClipID: $0) } ?? cfgA
        let bypass = instruction.session.isBypassingGrading()

        do {
            let cache = try ensureTextureCache(for: renderer.device)
            try renderer.renderTransition(
                pixelBufferA: srcA,
                gradeA: cfgA.grade,
                cropA: cfgA.crop,
                orientationA: instruction.fromOrientation,
                lutURLA: cfgA.lutURL,
                pixelBufferB: srcB,
                gradeB: cfgB.grade,
                cropB: cfgB.crop,
                orientationB: instruction.toOrientation,
                lutURLB: cfgB.lutURL,
                transition: liveTransition,
                easedProgress: easedProgress,
                bypassGrading: bypass,
                into: dstPB,
                scratchTextureA: &scratchTextureA,
                scratchTextureB: &scratchTextureB,
                textureCache: cache
            )
            if !instruction.bakeSingleClipGrading {
                CVBufferSetAttachment(
                    dstPB,
                    VideoMetalRenderer.preGradedAttachmentKey,
                    kCFBooleanTrue,
                    .shouldPropagate
                )
            }
            flushCachePeriodically(cache)
            request.finish(withComposedVideoFrame: dstPB)
        } catch {
            request.finish(with: error)
        }
    }

    private func flushCachePeriodically(_ cache: CVMetalTextureCache) {
        renderedFrameCount += 1
        if renderedFrameCount % Self.cacheFlushIntervalFrames == 0 {
            CVMetalTextureCacheFlush(cache, 0)
        }
    }
}
