import CoreMedia
import CoreVideo
import EditEngine
import Foundation
import Metal
import os
import QuartzCore
import simd

/// Zero-copy, >=10-bit Metal video grading and presentation renderer.
/// Owns `CVMetalTextureCache` (strictly serialized onto `renderQueue`), `.rgba16Float` intermediate
/// grading target, 1x1/1x1x1 dummy textures, 3D LUT cache, and optional single-command-buffer GPU waveform pass.
public final class VideoMetalRenderer: VideoFrameRendering, @unchecked Sendable {
    public static let maxInFlightFrames = 3
    public static let defaultBackgroundGray: Float = 0.0
    public static let preGradedAttachmentKey: CFString = "com.veyo.video.preGradedTransitionFrame" as CFString
    private static let computeThreadgroupWidth = 16
    private static let computeThreadgroupHeight = 16

    public let device: MTLDevice
    public let commandQueue: MTLCommandQueue
    public let shaderLibrary: VideoShaderLibrary
    public let waveformEngine: VideoWaveformEngine
    public let lutCache: CubeLUTTextureCache

    private let renderQueue = DispatchQueue(
        label: "com.moving.video.metal",
        qos: .userInteractive
    )
    private let inFlightSemaphore = DispatchSemaphore(value: VideoMetalRenderer.maxInFlightFrames)
    private var textureCache: CVMetalTextureCache?

    private let dummyChromaTexture: MTLTexture
    private let dummyLUTTexture: MTLTexture
    private let dummyCurvesTexture: MTLTexture
    private let dummyPrevFrameTexture: MTLTexture
    private let cachedCurvesTexture: MTLTexture
    private let curvesCacheLock = OSAllocatedUnfairLock<VideoCurvesSettings?>(initialState: nil)

    /// Owned exclusively by `renderQueue` for live playback frames.
    private var gradedTexture: MTLTexture?
    /// Previous sequential graded frame for motion-adaptive temporal anti-flicker denoise.
    private var prevGradedTexture: MTLTexture?
    private var lastTemporalPTS: CMTime = .invalid

    private struct RenderState {
        var mainLayer: CAMetalLayer?
        var mainDrawableSize: CGSize = .zero
        var secondaryLayer: CAMetalLayer?
        var secondaryDrawableSize: CGSize = .zero
        var secondaryBackgroundGray: Float = 0.0
        var waveformLayer: CAMetalLayer?
        var waveformDrawableSize: CGSize = .zero
        var orientation: VideoDisplayOrientation = .upright
        var grade: VideoGradeSettings = .default
        var crop: VideoCropSettings = .full
        var isEditingCrop: Bool = false
        var isBypassingGrading: Bool = false
        var lutURL: URL?
        var waveformMode: WaveformDisplayMode = .luma
        var isWaveformVisible: Bool = true
        var backgroundGray: Float = VideoMetalRenderer.defaultBackgroundGray
        var lastPixelBuffer: CVPixelBuffer?
        var lastPresentationTime: CMTime = .invalid
        var diagIsPlaying: Bool = false
        var diagPlayerRate: Float = 0
        var isDirty: Bool = false
    }

    private struct RenderSnapshot {
        let mainLayer: CAMetalLayer?
        let mainDrawableSize: CGSize
        let secondaryLayer: CAMetalLayer?
        let secondaryDrawableSize: CGSize
        let secondaryBackgroundGray: Float
        let waveformLayer: CAMetalLayer?
        let waveformDrawableSize: CGSize
        let orientation: VideoDisplayOrientation
        let grade: VideoGradeSettings
        let crop: VideoCropSettings
        let isEditingCrop: Bool
        let isBypassingGrading: Bool
        let lutURL: URL?
        let waveformMode: WaveformDisplayMode
        let isWaveformVisible: Bool
        let backgroundGray: Float
        let pixelBuffer: CVPixelBuffer?
        let presentationTime: CMTime
        let diagIsPlaying: Bool
        let diagPlayerRate: Float
    }

    private struct RenderDiagSignature: Equatable {
        let isPlaying: Bool
        let playerRate: Float
        let fourCC: OSType
        let isFullRange: Bool
        let matrix: String
        let transfer: String
        let primaries: String
        let flags: UInt32
        let ycbcrParams0: SIMD4<Float>
        let ycbcrParams1: SIMD4<Float>
        let layerPixelFormat: UInt
        let layerColorSpaceName: String
        let layerIsOpaque: Bool
        let layerWantsEDR: Bool
        let hasWaveform: Bool
    }

    /// Owned exclusively by `renderQueue`.
    private var lastDiagSignature: RenderDiagSignature?
    private var lastDiagPixelBufferID: ObjectIdentifier?

    private let stateLock = OSAllocatedUnfairLock<RenderState>(initialState: RenderState())

    public init(
        device: MTLDevice? = RenderContext.shared.metalDevice,
        commandQueue: MTLCommandQueue? = RenderContext.shared.commandQueue
    ) throws {
        guard let device = device ?? MTLCreateSystemDefaultDevice(),
              let queue = commandQueue ?? device.makeCommandQueue() else {
            throw VideoEngineError.metalUnavailable
        }
        self.device = device
        self.commandQueue = queue
        self.shaderLibrary = try VideoShaderLibrary.shared(for: device)
        self.waveformEngine = try VideoWaveformEngine(device: device, shaderLibrary: shaderLibrary)
        self.lutCache = CubeLUTTextureCache(device: device)

        self.dummyChromaTexture = try Self.makeDummyChromaTexture(device: device)
        self.dummyLUTTexture = try Self.makeDummyLUTTexture(device: device)
        self.dummyCurvesTexture = try Self.makeCurvesLUTTexture(device: device, lutData: VideoCurvesSettings.identity.bake256LUT())
        self.dummyPrevFrameTexture = try Self.makeDummyPrevFrameTexture(device: device)
        self.cachedCurvesTexture = try Self.makeCurvesLUTTexture(device: device, lutData: VideoCurvesSettings.identity.bake256LUT())

        var cache: CVMetalTextureCache?
        let status = CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &cache)
        guard status == kCVReturnSuccess, let cache else {
            throw VideoEngineError.textureCacheCreationFailed(status)
        }
        self.textureCache = cache
    }

    deinit {
        if let cache = textureCache {
            renderQueue.async {
                CVMetalTextureCacheFlush(cache, 0)
            }
        }
    }

    // MARK: - VideoFrameRendering

    public func attachMainLayer(_ layer: CAMetalLayer?, drawableSize: CGSize) {
        let changed = stateLock.withLockUnchecked { state -> Bool in
            guard state.mainLayer !== layer || state.mainDrawableSize != drawableSize else {
                return false
            }
            state.mainLayer = layer
            state.mainDrawableSize = drawableSize
            state.isDirty = true
            return true
        }
        if changed {
            triggerRenderIfAvailable()
        }
    }

    /// Detaches `mainLayer` only if `layer` is still the currently attached layer.
    /// Prevents SwiftUI branch swaps (`makeNSView` of new view running before `dismantleNSView`
    /// of old view) from wiping out the newly attached `CAMetalLayer`.
    public func detachMainLayerIfCurrent(_ layer: CAMetalLayer?) {
        guard let layer else { return }
        let changed = stateLock.withLockUnchecked { state -> Bool in
            guard state.mainLayer === layer else { return false }
            state.mainLayer = nil
            state.mainDrawableSize = .zero
            state.isDirty = true
            return true
        }
        if changed {
            triggerRenderIfAvailable()
        }
    }

    public func attachSecondaryLayer(_ layer: CAMetalLayer?, drawableSize: CGSize, backgroundGray: Float = 0.0) {
        let clampedBg = min(max(backgroundGray, 0.0), 1.0)
        let changed = stateLock.withLockUnchecked { state -> Bool in
            guard state.secondaryLayer !== layer ||
                  state.secondaryDrawableSize != drawableSize ||
                  abs(state.secondaryBackgroundGray - clampedBg) > 1e-4 else {
                return false
            }
            state.secondaryLayer = layer
            state.secondaryDrawableSize = drawableSize
            state.secondaryBackgroundGray = clampedBg
            state.isDirty = true
            return true
        }
        if changed {
            triggerRenderIfAvailable()
        }
    }

    public func detachSecondaryLayerIfCurrent(_ layer: CAMetalLayer?) {
        guard let layer else { return }
        let changed = stateLock.withLockUnchecked { state -> Bool in
            guard state.secondaryLayer === layer else { return false }
            state.secondaryLayer = nil
            state.secondaryDrawableSize = .zero
            state.isDirty = true
            return true
        }
        if changed {
            triggerRenderIfAvailable()
        }
    }

    public func updateSecondaryDrawableSize(_ size: CGSize) {
        let changed = stateLock.withLockUnchecked { state -> Bool in
            guard state.secondaryDrawableSize != size else { return false }
            state.secondaryDrawableSize = size
            state.isDirty = true
            return true
        }
        if changed {
            triggerRenderIfAvailable()
        }
    }

    public func updateSecondaryBackgroundGray(_ gray: Float) {
        let clamped = min(max(gray, 0.0), 1.0)
        let changed = stateLock.withLockUnchecked { state -> Bool in
            guard abs(state.secondaryBackgroundGray - clamped) > 1e-4 else { return false }
            state.secondaryBackgroundGray = clamped
            state.isDirty = true
            return true
        }
        if changed {
            triggerRenderIfAvailable()
        }
    }

    public func attachWaveformLayer(_ layer: CAMetalLayer?, drawableSize: CGSize) {
        let changed = stateLock.withLockUnchecked { state -> Bool in
            guard state.waveformLayer !== layer || state.waveformDrawableSize != drawableSize else {
                return false
            }
            state.waveformLayer = layer
            state.waveformDrawableSize = drawableSize
            state.isDirty = true
            return true
        }
        if changed {
            triggerRenderIfAvailable()
        }
    }

    /// Detaches `waveformLayer` only if `layer` is still the currently attached layer.
    public func detachWaveformLayerIfCurrent(_ layer: CAMetalLayer?) {
        guard let layer else { return }
        let changed = stateLock.withLockUnchecked { state -> Bool in
            guard state.waveformLayer === layer else { return false }
            state.waveformLayer = nil
            state.waveformDrawableSize = .zero
            state.isDirty = true
            return true
        }
        if changed {
            triggerRenderIfAvailable()
        }
    }

    public func updateMainDrawableSize(_ size: CGSize) {
        let changed = stateLock.withLockUnchecked { state -> Bool in
            guard state.mainDrawableSize != size else { return false }
            state.mainDrawableSize = size
            state.isDirty = true
            return true
        }
        if changed {
            triggerRenderIfAvailable()
        }
    }

    public func updateWaveformDrawableSize(_ size: CGSize) {
        let changed = stateLock.withLockUnchecked { state -> Bool in
            guard state.waveformDrawableSize != size else { return false }
            state.waveformDrawableSize = size
            state.isDirty = true
            return true
        }
        if changed {
            triggerRenderIfAvailable()
        }
    }

    public func updateVideoOrientation(_ orientation: VideoDisplayOrientation) {
        let changed = stateLock.withLockUnchecked { state -> Bool in
            guard state.orientation != orientation else { return false }
            state.orientation = orientation
            state.isDirty = true
            return true
        }
        if changed {
            triggerRenderIfAvailable()
        }
    }

    public func updateGrade(_ grade: VideoGradeSettings, lutURL: URL?) {
        stateLock.withLockUnchecked { state in
            state.grade = grade
            state.lutURL = lutURL
            state.isDirty = true
        }
        triggerRenderIfAvailable()
    }

    public func updateBypassGrading(_ bypass: Bool) {
        let changed = stateLock.withLockUnchecked { state -> Bool in
            guard state.isBypassingGrading != bypass else { return false }
            state.isBypassingGrading = bypass
            state.isDirty = true
            return true
        }
        if changed {
            triggerRenderIfAvailable()
        }
    }

    public func updateCrop(_ crop: VideoCropSettings, isEditingCrop: Bool) {
        let changed = stateLock.withLockUnchecked { state -> Bool in
            guard state.crop != crop || state.isEditingCrop != isEditingCrop else {
                return false
            }
            state.crop = crop
            state.isEditingCrop = isEditingCrop
            state.isDirty = true
            return true
        }
        if changed {
            triggerRenderIfAvailable()
        }
    }

    public func updateWaveformMode(_ mode: WaveformDisplayMode, isVisible: Bool) {
        let changed = stateLock.withLockUnchecked { state -> Bool in
            guard state.waveformMode != mode || state.isWaveformVisible != isVisible else {
                return false
            }
            state.waveformMode = mode
            state.isWaveformVisible = isVisible
            state.isDirty = true
            return true
        }
        if changed {
            triggerRenderIfAvailable()
        }
    }

    public func updateBackgroundGray(_ gray: Float) {
        let changed = stateLock.withLockUnchecked { state -> Bool in
            guard state.backgroundGray != gray else { return false }
            state.backgroundGray = gray
            state.isDirty = true
            return true
        }
        if changed {
            triggerRenderIfAvailable()
        }
    }

    public func submitPixelBuffer(_ pixelBuffer: CVPixelBuffer, presentationTime: CMTime) {
        stateLock.withLockUnchecked { state in
            state.lastPixelBuffer = pixelBuffer
            state.lastPresentationTime = presentationTime
            state.isDirty = true
        }
        triggerRenderIfAvailable()
    }

    public func renderCurrentFrame() {
        stateLock.withLockUnchecked { state in
            state.isDirty = true
        }
        triggerRenderIfAvailable()
    }

    public func clearFrameAndFlushCache() {
        stateLock.withLockUnchecked { state in
            state.lastPixelBuffer = nil
            state.lastPresentationTime = .invalid
            state.isDirty = true
        }
        let cache = textureCache
        renderQueue.async { [weak self] in
            self?.lastDiagSignature = nil
            self?.lastDiagPixelBufferID = nil
            self?.prevGradedTexture = nil
            self?.lastTemporalPTS = .invalid
            if let cache {
                CVMetalTextureCacheFlush(cache, 0)
            }
            self?.triggerRenderIfAvailable()
        }
    }

    /// Estimates luma and chroma noise variance from the currently submitted video frame.
    public func analyzeCurrentFrameNoise() -> VideoNoiseAnalysis? {
        let pixelBuffer: CVPixelBuffer? = stateLock.withLockUnchecked { $0.lastPixelBuffer }
        guard let pixelBuffer else { return nil }
        return VideoNoiseAnalyzer.analyze(
            pixelBuffer: pixelBuffer,
            isCoreMLReady: VideoAIDenoiseModelRegistry.shared.slotStatus.isReady
        )
    }

    public func updatePlaybackDiagnostics(isPlaying: Bool, playerRate: Float) {
        let shouldTriggerPausedDiag = stateLock.withLockUnchecked { state -> Bool in
            let wasPlaying = state.diagIsPlaying
            let changed = (wasPlaying != isPlaying) || (state.diagPlayerRate != playerRate)
            guard changed else { return false }
            state.diagIsPlaying = isPlaying
            state.diagPlayerRate = playerRate
            // On Play -> Pause, AVPlayerItemVideoOutput often has no new pixel buffer,
            // so force one re-render to emit the paused [VeyoRenderDiag] sample.
            // On Pause -> Play, wait for the first live playback frame from pullFrameForDisplay.
            if wasPlaying && !isPlaying && state.lastPixelBuffer != nil {
                state.isDirty = true
                return true
            }
            return false
        }
        if shouldTriggerPausedDiag {
            triggerRenderIfAvailable()
        }
    }

    // MARK: - Headless Offscreen Grading (Testing / Verification)

    /// Headless GPU grading entry point for unit & verification tests (zero-copy `CVPixelBuffer` -> `.rgba16Float` `MTLTexture`).
    public func gradePixelBufferOffscreen(
        _ pixelBuffer: CVPixelBuffer,
        grade: VideoGradeSettings,
        crop: VideoCropSettings = .full,
        orientation: VideoDisplayOrientation = .upright,
        lutURL: URL? = nil
    ) throws -> MTLTexture {
        let cachedLUT: CubeLUTTextureCache.CachedLUT?
        if let lutURL {
            cachedLUT = try lutCache.texture(for: lutURL)
        } else {
            cachedLUT = nil
        }

        return try renderQueue.sync {
            guard let cache = textureCache else {
                throw VideoEngineError.pipelineCreationFailed("CVMetalTextureCache unavailable.")
            }
            let pixelFormat = CVPixelBufferGetPixelFormatType(pixelBuffer)
            guard let descriptor = VideoPixelFormatDescriptor.descriptor(for: pixelFormat) else {
                throw VideoEngineError.unsupportedPixelFormat(pixelFormat)
            }

            let bound = try bindInputTextures(
                pixelBuffer: pixelBuffer,
                descriptor: descriptor,
                cache: cache
            )
            let baseDims = orientation.displayDimensions(forWidth: bound.srcWidth, height: bound.srcHeight)
            let outDims = crop.croppedDimensions(sourceWidth: baseDims.width, sourceHeight: baseDims.height)
            let outDesc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .rgba16Float,
                width: max(1, outDims.width),
                height: max(1, outDims.height),
                mipmapped: false
            )
            outDesc.usage = [.shaderRead, .shaderWrite]
            outDesc.storageMode = .shared
            guard let outTexture = device.makeTexture(descriptor: outDesc) else {
                throw VideoEngineError.pipelineCreationFailed("Failed to allocate offscreen .rgba16Float texture.")
            }
            outTexture.label = "Moving.OffscreenGradedFrame"

            guard let commandBuffer = commandQueue.makeCommandBuffer() else {
                throw VideoEngineError.metalUnavailable
            }
            commandBuffer.label = "Moving.OffscreenGrade"

            var uniforms = makeGradingUniforms(
                pixelBuffer: pixelBuffer,
                descriptor: descriptor,
                grade: grade,
                crop: crop,
                orientation: orientation,
                cachedLUT: cachedLUT
            )

            let curvesTex = ensureCurvesTexture(for: grade.curves)
            encodeGradingPass(
                commandBuffer: commandBuffer,
                lumaTexture: bound.lumaTexture,
                chromaTexture: bound.chromaTexture,
                outputTexture: outTexture,
                lutTexture: cachedLUT?.texture ?? dummyLUTTexture,
                curvesTexture: curvesTex,
                uniforms: &uniforms
            )

            commandBuffer.commit()
            commandBuffer.waitUntilCompleted()

            if let error = commandBuffer.error {
                throw error
            }
            _ = bound.retained
            return outTexture
        }
    }

    /// Headless GPU viewport display pass for testing `video_display_fragment` linear Display P3 conversion.
    public func renderDisplayPassOffscreen(
        gradedTexture: MTLTexture,
        outputColorSpace: VideoOutputColorSpace,
        targetWidth: Int,
        targetHeight: Int,
        effectiveAspect: CGFloat? = nil,
        backgroundGray: Float = VideoMetalRenderer.defaultBackgroundGray
    ) throws -> MTLTexture {
        let safeW = max(1, targetWidth)
        let safeH = max(1, targetHeight)
        let aspect = effectiveAspect ?? (CGFloat(max(1, gradedTexture.width)) / CGFloat(max(1, gradedTexture.height)))

        return try renderQueue.sync {
            let desc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .rgba16Float,
                width: safeW,
                height: safeH,
                mipmapped: false
            )
            desc.usage = [.renderTarget, .shaderRead]
            desc.storageMode = .shared
            guard let targetTexture = device.makeTexture(descriptor: desc) else {
                throw VideoEngineError.pipelineCreationFailed("Failed to allocate offscreen display .rgba16Float texture.")
            }
            targetTexture.label = "Moving.OffscreenDisplayFrame"

            guard let commandBuffer = commandQueue.makeCommandBuffer() else {
                throw VideoEngineError.metalUnavailable
            }
            commandBuffer.label = "Moving.OffscreenDisplay"

            encodeDisplayPass(
                commandBuffer: commandBuffer,
                gradedTexture: gradedTexture,
                targetTexture: targetTexture,
                outputColorSpace: outputColorSpace,
                effectiveAspect: aspect,
                backgroundGray: backgroundGray
            )

            commandBuffer.commit()
            commandBuffer.waitUntilCompleted()

            if let error = commandBuffer.error {
                throw error
            }
            return targetTexture
        }
    }

    /// Zero-copy GPU grading directly from an input `CVPixelBuffer` (10-bit YCbCr/RGBA) into a
    /// Metal-compatible `.rgba16Float` output `CVPixelBuffer` for hardware VideoToolbox export.
    public func renderPixelBuffer(
        _ inputPixelBuffer: CVPixelBuffer,
        into outputPixelBuffer: CVPixelBuffer,
        grade: VideoGradeSettings,
        crop: VideoCropSettings = .full,
        orientation: VideoDisplayOrientation = .upright,
        lutURL: URL? = nil,
        textureCache overrideCache: CVMetalTextureCache? = nil
    ) throws {
        let cachedLUT: CubeLUTTextureCache.CachedLUT?
        if let lutURL {
            cachedLUT = try lutCache.texture(for: lutURL)
        } else {
            cachedLUT = nil
        }

        let executeRender: (CVMetalTextureCache) throws -> Void = { cache in
            let pixelFormat = CVPixelBufferGetPixelFormatType(inputPixelBuffer)
            guard let descriptor = VideoPixelFormatDescriptor.descriptor(for: pixelFormat) else {
                throw VideoEngineError.unsupportedPixelFormat(pixelFormat)
            }

            let bound = try self.bindInputTextures(
                pixelBuffer: inputPixelBuffer,
                descriptor: descriptor,
                cache: cache
            )

            let outWidth = CVPixelBufferGetWidth(outputPixelBuffer)
            let outHeight = CVPixelBufferGetHeight(outputPixelBuffer)
            var outCVTex: CVMetalTexture?
            let outStatus = CVMetalTextureCacheCreateTextureFromImage(
                kCFAllocatorDefault,
                cache,
                outputPixelBuffer,
                nil,
                .rgba16Float,
                max(1, outWidth),
                max(1, outHeight),
                0,
                &outCVTex
            )
            guard outStatus == kCVReturnSuccess,
                  let outCVTex,
                  let outMTL = CVMetalTextureGetTexture(outCVTex) else {
                throw VideoEngineError.textureCacheCreationFailed(outStatus)
            }

            guard let commandBuffer = self.commandQueue.makeCommandBuffer() else {
                throw VideoEngineError.metalUnavailable
            }
            commandBuffer.label = "Moving.ExportGrade"

            var uniforms = self.makeGradingUniforms(
                pixelBuffer: inputPixelBuffer,
                descriptor: descriptor,
                grade: grade,
                crop: crop,
                orientation: orientation,
                cachedLUT: cachedLUT
            )

            let curvesTex = self.ensureCurvesTexture(for: grade.curves)
            self.encodeGradingPass(
                commandBuffer: commandBuffer,
                lumaTexture: bound.lumaTexture,
                chromaTexture: bound.chromaTexture,
                outputTexture: outMTL,
                lutTexture: cachedLUT?.texture ?? self.dummyLUTTexture,
                curvesTexture: curvesTex,
                uniforms: &uniforms
            )

            commandBuffer.commit()
            commandBuffer.waitUntilCompleted()

            if let error = commandBuffer.error {
                throw error
            }
            _ = bound.retained
            _ = outCVTex
        }

        if let overrideCache {
            try executeRender(overrideCache)
        } else {
            try renderQueue.sync {
                guard let cache = textureCache else {
                    throw VideoEngineError.pipelineCreationFailed("CVMetalTextureCache unavailable.")
                }
                try executeRender(cache)
            }
        }
    }

    /// Thread-safe zero-copy dual-input GPU transition pass for `VideoTransitionCompositor`.
    /// Runs strictly on the caller's `CVMetalTextureCache` and scratch textures so live viewport
    /// rendering on `renderQueue` never contends with compositor requests.
    public func renderTransition(
        pixelBufferA: CVPixelBuffer,
        gradeA: VideoGradeSettings,
        cropA: VideoCropSettings,
        orientationA: VideoDisplayOrientation,
        lutURLA: URL?,
        pixelBufferB: CVPixelBuffer,
        gradeB: VideoGradeSettings,
        cropB: VideoCropSettings,
        orientationB: VideoDisplayOrientation,
        lutURLB: URL?,
        transition: TimelineTransition,
        easedProgress: Float,
        bypassGrading: Bool,
        into outputPixelBuffer: CVPixelBuffer,
        scratchTextureA: inout MTLTexture?,
        scratchTextureB: inout MTLTexture?,
        textureCache cache: CVMetalTextureCache
    ) throws {
        let formatA = CVPixelBufferGetPixelFormatType(pixelBufferA)
        let formatB = CVPixelBufferGetPixelFormatType(pixelBufferB)
        guard let descriptorA = VideoPixelFormatDescriptor.descriptor(for: formatA) else {
            throw VideoEngineError.unsupportedPixelFormat(formatA)
        }
        guard let descriptorB = VideoPixelFormatDescriptor.descriptor(for: formatB) else {
            throw VideoEngineError.unsupportedPixelFormat(formatB)
        }

        let boundA = try bindInputTextures(pixelBuffer: pixelBufferA, descriptor: descriptorA, cache: cache)
        let boundB = try bindInputTextures(pixelBuffer: pixelBufferB, descriptor: descriptorB, cache: cache)

        let outWidth = max(1, CVPixelBufferGetWidth(outputPixelBuffer))
        let outHeight = max(1, CVPixelBufferGetHeight(outputPixelBuffer))

        var outCVTex: CVMetalTexture?
        let outStatus = CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault,
            cache,
            outputPixelBuffer,
            nil,
            .rgba16Float,
            outWidth,
            outHeight,
            0,
            &outCVTex
        )
        guard outStatus == kCVReturnSuccess,
              let outCVTex,
              let outMTL = CVMetalTextureGetTexture(outCVTex) else {
            throw VideoEngineError.textureCacheCreationFailed(outStatus)
        }

        let texA = try ensureScratchTexture(&scratchTextureA, width: outWidth, height: outHeight, label: "Veyo.TransitionScratchA")
        let texB = try ensureScratchTexture(&scratchTextureB, width: outWidth, height: outHeight, label: "Veyo.TransitionScratchB")

        let cachedLUTA = lutURLA.flatMap { try? lutCache.texture(for: $0) }
        let cachedLUTB = lutURLB.flatMap { try? lutCache.texture(for: $0) }

        let curvesTexA = makeTransientCurvesTexture(for: gradeA.curves)
        let curvesTexB = makeTransientCurvesTexture(for: gradeB.curves)

        var uniformsA = makeGradingUniforms(
            pixelBuffer: pixelBufferA,
            descriptor: descriptorA,
            grade: gradeA,
            crop: cropA,
            orientation: orientationA,
            cachedLUT: cachedLUTA,
            bypassGrading: bypassGrading
        )
        var uniformsB = makeGradingUniforms(
            pixelBuffer: pixelBufferB,
            descriptor: descriptorB,
            grade: gradeB,
            crop: cropB,
            orientation: orientationB,
            cachedLUT: cachedLUTB,
            bypassGrading: bypassGrading
        )
        var transitionUniforms = VideoTransitionShaderSource.makeUniforms(
            for: transition,
            easedProgress: easedProgress,
            width: outWidth,
            height: outHeight
        )

        guard let commandBuffer = commandQueue.makeCommandBuffer() else {
            throw VideoEngineError.metalUnavailable
        }
        commandBuffer.label = "Veyo.TransitionCompose"

        encodeGradingPass(
            commandBuffer: commandBuffer,
            lumaTexture: boundA.lumaTexture,
            chromaTexture: boundA.chromaTexture,
            outputTexture: texA,
            lutTexture: cachedLUTA?.texture ?? dummyLUTTexture,
            curvesTexture: curvesTexA,
            uniforms: &uniformsA
        )
        encodeGradingPass(
            commandBuffer: commandBuffer,
            lumaTexture: boundB.lumaTexture,
            chromaTexture: boundB.chromaTexture,
            outputTexture: texB,
            lutTexture: cachedLUTB?.texture ?? dummyLUTTexture,
            curvesTexture: curvesTexB,
            uniforms: &uniformsB
        )
        encodeTransitionPass(
            commandBuffer: commandBuffer,
            textureA: texA,
            textureB: texB,
            outputTexture: outMTL,
            uniforms: &transitionUniforms
        )

        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()

        if let error = commandBuffer.error {
            throw error
        }
        _ = boundA.retained
        _ = boundB.retained
        _ = outCVTex
    }

    // MARK: - Live Render Execution

    private func triggerRenderIfAvailable() {
        guard inFlightSemaphore.wait(timeout: .now()) == .success else {
            return
        }
        let semaphore = inFlightSemaphore
        renderQueue.async { [weak self, semaphore] in
            guard let self else {
                semaphore.signal()
                return
            }
            self.executeRenderOnQueue(semaphore: semaphore)
        }
    }

    private func retriggerIfDirty() {
        let dirty = stateLock.withLockUnchecked { $0.isDirty }
        if dirty {
            triggerRenderIfAvailable()
        }
    }

    private func executeRenderOnQueue(semaphore: DispatchSemaphore) {
        let snapshot: RenderSnapshot? = stateLock.withLockUnchecked { state in
            guard state.isDirty else { return nil }
            state.isDirty = false
            return RenderSnapshot(
                mainLayer: state.mainLayer,
                mainDrawableSize: state.mainDrawableSize,
                secondaryLayer: state.secondaryLayer,
                secondaryDrawableSize: state.secondaryDrawableSize,
                secondaryBackgroundGray: state.secondaryBackgroundGray,
                waveformLayer: state.waveformLayer,
                waveformDrawableSize: state.waveformDrawableSize,
                orientation: state.orientation,
                grade: state.grade,
                crop: state.crop,
                isEditingCrop: state.isEditingCrop,
                isBypassingGrading: state.isBypassingGrading,
                lutURL: state.lutURL,
                waveformMode: state.waveformMode,
                isWaveformVisible: state.isWaveformVisible,
                backgroundGray: state.backgroundGray,
                pixelBuffer: state.lastPixelBuffer,
                presentationTime: state.lastPresentationTime,
                diagIsPlaying: state.diagIsPlaying,
                diagPlayerRate: state.diagPlayerRate
            )
        }

        guard let snapshot else {
            semaphore.signal()
            return
        }

        let needsMain = snapshot.mainLayer != nil &&
            snapshot.mainDrawableSize.width >= 1 &&
            snapshot.mainDrawableSize.height >= 1
        let needsSecondary = snapshot.secondaryLayer != nil &&
            snapshot.secondaryDrawableSize.width >= 1 &&
            snapshot.secondaryDrawableSize.height >= 1
        let needsWaveform = snapshot.isWaveformVisible &&
            snapshot.waveformLayer != nil &&
            snapshot.waveformDrawableSize.width >= 1 &&
            snapshot.waveformDrawableSize.height >= 1

        guard needsMain || needsSecondary || needsWaveform else {
            semaphore.signal()
            return
        }

        let mainDrawable = needsMain ? snapshot.mainLayer?.nextDrawable() : nil
        let secondaryDrawable = needsSecondary ? snapshot.secondaryLayer?.nextDrawable() : nil
        let waveformDrawable = needsWaveform ? snapshot.waveformLayer?.nextDrawable() : nil

        guard mainDrawable != nil || secondaryDrawable != nil || waveformDrawable != nil else {
            semaphore.signal()
            return
        }

        guard let commandBuffer = commandQueue.makeCommandBuffer() else {
            semaphore.signal()
            return
        }
        commandBuffer.label = "Moving.VideoFrame"

        var retainedObjects: [AnyObject] = []
        var diagReadback: (buffer: MTLBuffer, width: Int, height: Int, bytesPerRow: Int, prefix: String)?

        if let pixelBuffer = snapshot.pixelBuffer,
           let cache = textureCache,
           let descriptor = VideoPixelFormatDescriptor.descriptor(
               for: CVPixelBufferGetPixelFormatType(pixelBuffer)
           ),
           let bound = try? bindInputTextures(
               pixelBuffer: pixelBuffer,
               descriptor: descriptor,
               cache: cache
           ) {
            retainedObjects = bound.retained
            let isPreGraded = CVBufferCopyAttachment(pixelBuffer, Self.preGradedAttachmentKey, nil) != nil
            if isPreGraded && descriptor.isRGBA {
                let preGradedTexture = bound.lumaTexture
                let effectiveAspect = CGFloat(max(1, bound.srcWidth)) / CGFloat(max(1, bound.srcHeight))

                if let waveformDrawable {
                    let samplesPerColumn = waveformEngine.encodeAccumulate(
                        commandBuffer: commandBuffer,
                        gradedTexture: preGradedTexture,
                        outputColorSpace: snapshot.grade.outputSpace,
                        mode: snapshot.waveformMode
                    )
                    waveformEngine.encodeDisplay(
                        commandBuffer: commandBuffer,
                        drawable: waveformDrawable,
                        mode: snapshot.waveformMode,
                        samplesPerColumn: samplesPerColumn
                    )
                }

                if let mainDrawable {
                    if let layerSize = snapshot.mainLayer?.drawableSize,
                       layerSize.width >= 1,
                       layerSize.height >= 1 {
                        let expectedW = Int(layerSize.width.rounded())
                        let expectedH = Int(layerSize.height.rounded())
                        if expectedW != mainDrawable.texture.width || expectedH != mainDrawable.texture.height {
                            stateLock.withLockUnchecked { state in
                                state.isDirty = true
                            }
                        }
                    }
                    encodeDisplayPass(
                        commandBuffer: commandBuffer,
                        gradedTexture: preGradedTexture,
                        targetTexture: mainDrawable.texture,
                        outputColorSpace: snapshot.grade.outputSpace,
                        effectiveAspect: effectiveAspect,
                        backgroundGray: snapshot.backgroundGray
                    )
                }
                if let secondaryDrawable {
                    encodeDisplayPass(
                        commandBuffer: commandBuffer,
                        gradedTexture: preGradedTexture,
                        targetTexture: secondaryDrawable.texture,
                        outputColorSpace: snapshot.grade.outputSpace,
                        effectiveAspect: effectiveAspect,
                        backgroundGray: snapshot.secondaryBackgroundGray
                    )
                }
            } else {
                let baseDims = snapshot.orientation.displayDimensions(
                    forWidth: bound.srcWidth,
                    height: bound.srcHeight
                )
                let effectiveCrop = snapshot.isEditingCrop ? .full : snapshot.crop
                let outDims = effectiveCrop.croppedDimensions(
                    sourceWidth: baseDims.width,
                    sourceHeight: baseDims.height
                )
                let effectiveAspect = VideoViewportGeometry.effectiveAspectRatio(
                    sourceWidth: baseDims.width,
                    sourceHeight: baseDims.height,
                    crop: snapshot.crop,
                    isEditingCrop: snapshot.isEditingCrop
                )
                if let graded = ensureGradedTexture(width: outDims.width, height: outDims.height) {
                    let cachedLUT = snapshot.lutURL.flatMap { lutCache.cachedTexture(for: $0) }
                    let pts = snapshot.presentationTime
                    let isSequentialFrame: Bool = {
                        guard pts.isValid, lastTemporalPTS.isValid else { return false }
                        let delta = abs(CMTimeGetSeconds(pts) - CMTimeGetSeconds(lastTemporalPTS))
                        return delta > 0.001 && delta < 0.25
                    }()
                    let canUsePrevFrame = snapshot.grade.denoise.hasActiveEffect
                        && snapshot.grade.denoise.temporalStrength > 0.5
                        && !snapshot.isBypassingGrading
                        && isSequentialFrame
                        && prevGradedTexture?.width == outDims.width
                        && prevGradedTexture?.height == outDims.height
                    var uniforms = makeGradingUniforms(
                        pixelBuffer: pixelBuffer,
                        descriptor: descriptor,
                        grade: snapshot.grade,
                        crop: effectiveCrop,
                        orientation: snapshot.orientation,
                        cachedLUT: cachedLUT,
                        bypassGrading: snapshot.isBypassingGrading,
                        hasPrevFrame: canUsePrevFrame
                    )

                    let curvesTex = ensureCurvesTexture(for: snapshot.grade.curves)
                    encodeGradingPass(
                        commandBuffer: commandBuffer,
                        lumaTexture: bound.lumaTexture,
                        chromaTexture: bound.chromaTexture,
                        outputTexture: graded,
                        lutTexture: cachedLUT?.texture ?? dummyLUTTexture,
                        curvesTexture: curvesTex,
                        prevFrameTexture: canUsePrevFrame ? prevGradedTexture : nil,
                        uniforms: &uniforms
                    )
                    if snapshot.grade.denoise.hasActiveEffect && !snapshot.isBypassingGrading {
                        if let prevSlot = ensurePrevGradedTexture(width: outDims.width, height: outDims.height),
                           let blit = commandBuffer.makeBlitCommandEncoder() {
                            blit.label = "Moving.TemporalDenoiseHistory"
                            blit.copy(
                                from: graded,
                                sourceSlice: 0,
                                sourceLevel: 0,
                                sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                                sourceSize: MTLSize(width: outDims.width, height: outDims.height, depth: 1),
                                to: prevSlot,
                                destinationSlice: 0,
                                destinationLevel: 0,
                                destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0)
                            )
                            blit.endEncoding()
                        }
                        lastTemporalPTS = pts
                    } else {
                        lastTemporalPTS = .invalid
                    }

                    diagReadback = prepareDiagReadbackIfChanged(
                        commandBuffer: commandBuffer,
                        snapshot: snapshot,
                        pixelBuffer: pixelBuffer,
                        descriptor: descriptor,
                        uniforms: uniforms,
                        gradedTexture: graded,
                        hasWaveform: waveformDrawable != nil
                    )

                    if let waveformDrawable {
                        let samplesPerColumn = waveformEngine.encodeAccumulate(
                            commandBuffer: commandBuffer,
                            gradedTexture: graded,
                            outputColorSpace: snapshot.grade.outputSpace,
                            mode: snapshot.waveformMode
                        )
                        waveformEngine.encodeDisplay(
                            commandBuffer: commandBuffer,
                            drawable: waveformDrawable,
                            mode: snapshot.waveformMode,
                            samplesPerColumn: samplesPerColumn
                        )
                    }

                    if let mainDrawable {
                        if let layerSize = snapshot.mainLayer?.drawableSize,
                           layerSize.width >= 1,
                           layerSize.height >= 1 {
                            let expectedW = Int(layerSize.width.rounded())
                            let expectedH = Int(layerSize.height.rounded())
                            if expectedW != mainDrawable.texture.width || expectedH != mainDrawable.texture.height {
                                stateLock.withLockUnchecked { state in
                                    state.isDirty = true
                                }
                            }
                        }
                        encodeDisplayPass(
                            commandBuffer: commandBuffer,
                            gradedTexture: graded,
                            targetTexture: mainDrawable.texture,
                            outputColorSpace: snapshot.grade.outputSpace,
                            effectiveAspect: effectiveAspect,
                            backgroundGray: snapshot.backgroundGray
                        )
                    }
                    if let secondaryDrawable {
                        encodeDisplayPass(
                            commandBuffer: commandBuffer,
                            gradedTexture: graded,
                            targetTexture: secondaryDrawable.texture,
                            outputColorSpace: snapshot.grade.outputSpace,
                            effectiveAspect: effectiveAspect,
                            backgroundGray: snapshot.secondaryBackgroundGray
                        )
                    }
                } else {
                    encodeClearPasses(
                        commandBuffer: commandBuffer,
                        mainDrawable: mainDrawable,
                        secondaryDrawable: secondaryDrawable,
                        waveformDrawable: waveformDrawable,
                        waveformMode: snapshot.waveformMode,
                        backgroundGray: snapshot.backgroundGray,
                        secondaryBackgroundGray: snapshot.secondaryBackgroundGray
                    )
                }
            }
        } else {
            encodeClearPasses(
                commandBuffer: commandBuffer,
                mainDrawable: mainDrawable,
                secondaryDrawable: secondaryDrawable,
                waveformDrawable: waveformDrawable,
                waveformMode: snapshot.waveformMode,
                backgroundGray: snapshot.backgroundGray,
                secondaryBackgroundGray: snapshot.secondaryBackgroundGray
            )
        }

        if let mainDrawable {
            commandBuffer.present(mainDrawable)
        }
        if let secondaryDrawable {
            commandBuffer.present(secondaryDrawable)
        }
        if let waveformDrawable {
            commandBuffer.present(waveformDrawable)
        }

        commandBuffer.addCompletedHandler { [weak self] _ in
            _ = retainedObjects
            if let diag = diagReadback {
                let rgb = Self.computeCenterRGBMean(
                    buffer: diag.buffer,
                    width: diag.width,
                    height: diag.height,
                    bytesPerRow: diag.bytesPerRow
                )
                let rStr = String(format: "%.5f", rgb.r)
                let gStr = String(format: "%.5f", rgb.g)
                let bStr = String(format: "%.5f", rgb.b)
                print("[VeyoRenderDiag] \(diag.prefix) gradedCenterRGB=(\(rStr), \(gStr), \(bStr))")
                fflush(stdout)
            }
            semaphore.signal()
            self?.retriggerIfDirty()
        }
        commandBuffer.commit()
    }

    // MARK: - Runtime Diagnostics

    private func prepareDiagReadbackIfChanged(
        commandBuffer: MTLCommandBuffer,
        snapshot: RenderSnapshot,
        pixelBuffer: CVPixelBuffer,
        descriptor: VideoPixelFormatDescriptor,
        uniforms: GradingUniforms,
        gradedTexture: MTLTexture,
        hasWaveform: Bool
    ) -> (buffer: MTLBuffer, width: Int, height: Int, bytesPerRow: Int, prefix: String)? {
        let fourCC = CVPixelBufferGetPixelFormatType(pixelBuffer)
        let attachments = CVBufferCopyAttachments(pixelBuffer, .shouldPropagate) as? [CFString: Any]
        let matrixStr = attachments?[kCVImageBufferYCbCrMatrixKey].map { String(describing: $0) } ?? "nil"
        let transferStr = attachments?[kCVImageBufferTransferFunctionKey].map { String(describing: $0) } ?? "nil"
        let primariesStr = attachments?[kCVImageBufferColorPrimariesKey].map { String(describing: $0) } ?? "nil"

        let layerFmt = snapshot.mainLayer?.pixelFormat ?? .invalid
        let layerCSName = (snapshot.mainLayer?.colorspace?.name as String?) ?? "nil"
        let layerOpaque = snapshot.mainLayer?.isOpaque ?? false
        let layerEDR = snapshot.mainLayer?.wantsExtendedDynamicRangeContent ?? false

        let signature = RenderDiagSignature(
            isPlaying: snapshot.diagIsPlaying,
            playerRate: snapshot.diagPlayerRate,
            fourCC: fourCC,
            isFullRange: descriptor.isFullRange,
            matrix: matrixStr,
            transfer: transferStr,
            primaries: primariesStr,
            flags: uniforms.flags,
            ycbcrParams0: uniforms.ycbcrParams0,
            ycbcrParams1: uniforms.ycbcrParams1,
            layerPixelFormat: layerFmt.rawValue,
            layerColorSpaceName: layerCSName,
            layerIsOpaque: layerOpaque,
            layerWantsEDR: layerEDR,
            hasWaveform: hasWaveform
        )
        guard signature != lastDiagSignature else {
            return nil
        }
        lastDiagSignature = signature

        let pbID = ObjectIdentifier(pixelBuffer)
        let pbSource = (pbID == lastDiagPixelBufferID) ? "cachedPB" : "newPB"
        lastDiagPixelBufferID = pbID

        let sampleW = min(8, gradedTexture.width)
        let sampleH = min(8, gradedTexture.height)
        guard sampleW > 0, sampleH > 0 else { return nil }
        let originX = max(0, (gradedTexture.width - sampleW) / 2)
        let originY = max(0, (gradedTexture.height - sampleH) / 2)
        let bytesPerRow = 256
        let bufferLength = bytesPerRow * sampleH

        guard let readbackBuffer = device.makeBuffer(length: bufferLength, options: .storageModeShared),
              let blit = commandBuffer.makeBlitCommandEncoder() else {
            return nil
        }
        readbackBuffer.label = "Moving.DiagReadback"
        blit.label = "Moving.DiagBlit"
        blit.copy(
            from: gradedTexture,
            sourceSlice: 0,
            sourceLevel: 0,
            sourceOrigin: MTLOrigin(x: originX, y: originY, z: 0),
            sourceSize: MTLSize(width: sampleW, height: sampleH, depth: 1),
            to: readbackBuffer,
            destinationOffset: 0,
            destinationBytesPerRow: bytesPerRow,
            destinationBytesPerImage: bufferLength
        )
        blit.endEncoding()

        let timeSeconds = snapshot.presentationTime.seconds
        let timeStr = (snapshot.presentationTime.isValid && timeSeconds.isFinite)
            ? String(format: "%.3f", timeSeconds)
            : "invalid"
        let fourCCStr = Self.fourCCString(fourCC)
        let flagsHex = String(format: "0x%04X", uniforms.flags)
        let p0 = uniforms.ycbcrParams0
        let p1 = uniforms.ycbcrParams1
        let y0Str = String(format: "(%.1f,%.1f,%.1f,%.1f)", p0.x, p0.y, p0.z, p0.w)
        let y1Str = String(format: "(%.1f,%.5f,%.5f,%.2f)", p1.x, p1.y, p1.z, p1.w)
        let fmtStr = Self.metalPixelFormatName(layerFmt)

        let prefix = "isPlaying=\(snapshot.diagIsPlaying) rate=\(snapshot.diagPlayerRate) t=\(timeStr) src=\(pbSource) " +
            "fourCC=\(fourCCStr) fullRange=\(descriptor.isFullRange) " +
            "att(M=\(matrixStr),T=\(transferStr),P=\(primariesStr)) " +
            "flags=\(flagsHex) ycbcr0=\(y0Str) ycbcr1=\(y1Str) " +
            "layer(fmt=\(fmtStr),cs=\(layerCSName),opaque=\(layerOpaque),edr=\(layerEDR),wave=\(hasWaveform))"

        return (readbackBuffer, sampleW, sampleH, bytesPerRow, prefix)
    }

    private static func computeCenterRGBMean(
        buffer: MTLBuffer,
        width: Int,
        height: Int,
        bytesPerRow: Int
    ) -> (r: Double, g: Double, b: Double) {
        let count = width * height
        guard count > 0 else { return (0, 0, 0) }
        let basePtr = buffer.contents()
        var sumR = 0.0
        var sumG = 0.0
        var sumB = 0.0
        for y in 0..<height {
            let rowPtr = basePtr.advanced(by: y * bytesPerRow).assumingMemoryBound(to: UInt16.self)
            for x in 0..<width {
                let offset = x * 4
                sumR += Double(halfToFloat(rowPtr[offset]))
                sumG += Double(halfToFloat(rowPtr[offset + 1]))
                sumB += Double(halfToFloat(rowPtr[offset + 2]))
            }
        }
        let inv = 1.0 / Double(count)
        return (sumR * inv, sumG * inv, sumB * inv)
    }

    private static func halfToFloat(_ bits: UInt16) -> Float {
        let sign = UInt32(bits & 0x8000) << 16
        let exp = UInt32((bits >> 10) & 0x1F)
        let mant = UInt32(bits & 0x03FF)
        let fBits: UInt32
        if exp == 0 {
            if mant == 0 {
                fBits = sign
            } else {
                var m = mant
                var e: Int32 = 127 - 14
                while (m & 0x0400) == 0 {
                    m <<= 1
                    e -= 1
                }
                m &= 0x03FF
                fBits = sign | (UInt32(e) << 23) | (m << 13)
            }
        } else if exp == 31 {
            fBits = sign | 0x7F80_0000 | (mant << 13)
        } else {
            fBits = sign | ((exp + 112) << 23) | (mant << 13)
        }
        return Float(bitPattern: fBits)
    }

    private static func fourCCString(_ code: OSType) -> String {
        let bytes: [UInt8] = [
            UInt8((code >> 24) & 0xFF),
            UInt8((code >> 16) & 0xFF),
            UInt8((code >> 8) & 0xFF),
            UInt8(code & 0xFF),
        ]
        let chars = bytes.map { ($0 >= 0x20 && $0 <= 0x7E) ? String(UnicodeScalar($0)) : "?" }.joined()
        return String(format: "'%@'(0x%08X)", chars, code)
    }

    private static func metalPixelFormatName(_ fmt: MTLPixelFormat) -> String {
        switch fmt {
        case .rgba16Float: return "rgba16Float"
        case .bgr10a2Unorm: return "bgr10a2Unorm"
        case .bgra10_xr: return "bgra10_xr"
        case .bgra10_xr_srgb: return "bgra10_xr_srgb"
        case .rgba16Unorm: return "rgba16Unorm"
        case .invalid: return "invalid"
        default: return "raw(\(fmt.rawValue))"
        }
    }

    // MARK: - Private Metal Helpers

    private struct BoundInputTextures {
        let lumaTexture: MTLTexture
        let chromaTexture: MTLTexture
        let srcWidth: Int
        let srcHeight: Int
        let retained: [AnyObject]
    }

    private func bindInputTextures(
        pixelBuffer: CVPixelBuffer,
        descriptor: VideoPixelFormatDescriptor,
        cache: CVMetalTextureCache
    ) throws -> BoundInputTextures {
        let lumaDims = VideoPixelFormatDescriptor.planeDimensions(of: pixelBuffer, plane: 0)
        guard lumaDims.width > 0, lumaDims.height > 0 else {
            throw VideoEngineError.unsupportedPixelFormat(descriptor.osType)
        }

        var lumaCVTex: CVMetalTexture?
        let lumaStatus = CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault,
            cache,
            pixelBuffer,
            nil,
            descriptor.lumaPixelFormat,
            lumaDims.width,
            lumaDims.height,
            0,
            &lumaCVTex
        )
        guard lumaStatus == kCVReturnSuccess,
              let lumaCVTex,
              let lumaMTL = CVMetalTextureGetTexture(lumaCVTex) else {
            throw VideoEngineError.textureCacheCreationFailed(lumaStatus)
        }

        var retained: [AnyObject] = [pixelBuffer, lumaCVTex]
        let chromaMTL: MTLTexture

        if !descriptor.isRGBA, let chromaFormat = descriptor.chromaPixelFormat {
            let chromaDims = VideoPixelFormatDescriptor.planeDimensions(of: pixelBuffer, plane: 1)
            var chromaCVTex: CVMetalTexture?
            let chromaStatus = CVMetalTextureCacheCreateTextureFromImage(
                kCFAllocatorDefault,
                cache,
                pixelBuffer,
                nil,
                chromaFormat,
                chromaDims.width,
                chromaDims.height,
                1,
                &chromaCVTex
            )
            guard chromaStatus == kCVReturnSuccess,
                  let chromaCVTex,
                  let resolvedChroma = CVMetalTextureGetTexture(chromaCVTex) else {
                throw VideoEngineError.textureCacheCreationFailed(chromaStatus)
            }
            retained.append(chromaCVTex)
            chromaMTL = resolvedChroma
        } else {
            chromaMTL = dummyChromaTexture
        }

        return BoundInputTextures(
            lumaTexture: lumaMTL,
            chromaTexture: chromaMTL,
            srcWidth: lumaDims.width,
            srcHeight: lumaDims.height,
            retained: retained
        )
    }

    private func ensureGradedTexture(width: Int, height: Int) -> MTLTexture? {
        let safeW = max(1, width)
        let safeH = max(1, height)
        if let existing = gradedTexture, existing.width == safeW, existing.height == safeH {
            return existing
        }
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float,
            width: safeW,
            height: safeH,
            mipmapped: false
        )
        desc.usage = [.shaderRead, .shaderWrite]
        desc.storageMode = .private
        let created = device.makeTexture(descriptor: desc)
        created?.label = "Moving.GradedFrame"
        gradedTexture = created
        return created
    }

    private func ensurePrevGradedTexture(width: Int, height: Int) -> MTLTexture? {
        let safeW = max(1, width)
        let safeH = max(1, height)
        if let existing = prevGradedTexture, existing.width == safeW, existing.height == safeH {
            return existing
        }
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float,
            width: safeW,
            height: safeH,
            mipmapped: false
        )
        desc.usage = [.shaderRead, .shaderWrite]
        desc.storageMode = .private
        let created = device.makeTexture(descriptor: desc)
        created?.label = "Moving.PrevGradedFrame"
        prevGradedTexture = created
        return created
    }

    private static func makeDummyPrevFrameTexture(device: MTLDevice) throws -> MTLTexture {
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float,
            width: 1,
            height: 1,
            mipmapped: false
        )
        desc.usage = .shaderRead
        desc.storageMode = .private
        guard let tex = device.makeTexture(descriptor: desc) else {
            throw VideoEngineError.metalUnavailable
        }
        tex.label = "Moving.DummyPrevFrame"
        return tex
    }

    private func makeGradingUniforms(
        pixelBuffer: CVPixelBuffer,
        descriptor: VideoPixelFormatDescriptor,
        grade: VideoGradeSettings,
        crop: VideoCropSettings = .full,
        orientation: VideoDisplayOrientation,
        cachedLUT: CubeLUTTextureCache.CachedLUT?,
        bypassGrading: Bool = false,
        hasPrevFrame: Bool = false
    ) -> GradingUniforms {
        let hasPrimary = !grade.primary.isDefault
        let hasCurves = !grade.curves.isIdentity
        let hasHSL = !grade.hsl.isDefault
        let hasEffects = !grade.effects.isDefault
        let hasDenoise = grade.denoise.hasActiveEffect
        let hasAnyInlineGrade =
            (hasPrimary && !grade.pipelineBypass.contains(.primary)) ||
            (hasCurves && !grade.pipelineBypass.contains(.curves)) ||
            (hasHSL && !grade.pipelineBypass.contains(.hsl)) ||
            hasEffects ||
            hasDenoise
        var flags: GradingFlags = []
        if descriptor.isRGBA {
            flags.insert(.inputIsRGBA)
        }
        if ColorScience.isIdentityCST(input: grade.inputSpace, output: grade.outputSpace) && (!hasAnyInlineGrade || bypassGrading) {
            flags.insert(.bypassCST)
        }
        if hasPrimary {
            flags.insert(.hasPrimaryGrade)
        }
        if hasCurves {
            flags.insert(.hasCurves)
        }
        if hasHSL {
            flags.insert(.hasHSL)
        }
        if hasEffects {
            flags.insert(.hasEffects)
        }
        if hasDenoise {
            flags.insert(.hasDenoise)
            if hasPrevFrame {
                flags.insert(.hasPrevFrame)
            }
        }
        if grade.inputSpace.isLog {
            if grade.inputSpace == .appleLog {
                flags.insert(.inputIsAppleLog)
            } else {
                flags.insert(.inputIsCanonLog3)
            }
            if grade.toneMapping == .softRollOff {
                flags.insert(.applySoftRollOff)
            }
        }
        if grade.outputSpace == .displayP3 {
            flags.insert(.outputIsDisplayP3)
        }
        if cachedLUT != nil {
            flags.insert(.hasLUT)
            if grade.lutPlacement == .cameraInput {
                flags.insert(.lutAtCameraInput)
            }
            if grade.lutInterpolation == .tetrahedral {
                flags.insert(.lutTetrahedral)
            }
        }

        let ycbcrToRGB: simd_float3x3
        let ycbcrParams0: SIMD4<Float>
        let ycbcrParams1: SIMD4<Float>
        let intensity = Float(grade.lutIntensity)

        if descriptor.isRGBA {
            ycbcrToRGB = matrix_identity_float3x3
            ycbcrParams0 = .zero
            ycbcrParams1 = SIMD4<Float>(1, 1, 0, intensity)
        } else {
            let luma = VideoPixelFormatDescriptor.lumaCoefficients(
                for: pixelBuffer,
                inputColorSpace: grade.inputSpace
            )
            ycbcrToRGB = ColorScience.toFloat3x3(ColorScience.ycbcrToRGBMatrix(luma))
            let q = descriptor.quantization
            ycbcrParams0 = SIMD4<Float>(
                Float(q.codeScale),
                Float(q.lumaOffset),
                Float(q.lumaRange),
                Float(q.chromaOffset)
            )
            ycbcrParams1 = SIMD4<Float>(
                Float(q.chromaRange),
                Float(q.legalToCodeScale),
                Float(q.legalToCodeOffset),
                intensity
            )
        }

        let gamutMatrix = ColorScience.toFloat3x3(
            ColorScience.gamutMatrix(
                from: ColorScience.primaries(for: grade.inputSpace),
                to: ColorScience.primaries(for: grade.outputSpace)
            )
        )

        let lutDomainMinAndSize: SIMD4<Float>
        let lutDomainMax: SIMD4<Float>
        if let cachedLUT {
            lutDomainMinAndSize = SIMD4<Float>(
                cachedLUT.domainMin.x,
                cachedLUT.domainMin.y,
                cachedLUT.domainMin.z,
                Float(cachedLUT.dimension)
            )
            lutDomainMax = SIMD4<Float>(
                cachedLUT.domainMax.x,
                cachedLUT.domainMax.y,
                cachedLUT.domainMax.z,
                Float(grade.effects.grain / 100.0)
            )
        } else {
            lutDomainMinAndSize = SIMD4<Float>(0, 0, 0, 2)
            lutDomainMax = SIMD4<Float>(1, 1, 1, Float(grade.effects.grain / 100.0))
        }

        let p = grade.primary
        let primaryBasic0 = SIMD4<Float>(
            Float(p.exposure),
            Float(p.contrast / 100.0),
            Float(p.highlights / 100.0),
            Float(p.shadows / 100.0)
        )
        let primaryBasic1 = SIMD4<Float>(
            Float(p.temperature / 100.0),
            Float(p.tint / 100.0),
            Float(1.0 + p.saturation / 100.0),
            Float(grade.effects.bloom / 100.0)
        )
        let primaryLift = SIMD4<Float>(Float(p.lift.red), Float(p.lift.green), Float(p.lift.blue), Float(p.lift.master))
        let primaryGamma = SIMD4<Float>(Float(p.gamma.red), Float(p.gamma.green), Float(p.gamma.blue), Float(p.gamma.master))
        let primaryGain = SIMD4<Float>(Float(p.gain.red), Float(p.gain.green), Float(p.gain.blue), Float(p.gain.master))
        var hslRedVec = Self.hslVector(grade.hsl.red)
        hslRedVec.w = Float(grade.effects.vignette / 100.0)

        return GradingUniforms(
            ycbcrToRGB: ycbcrToRGB,
            gamutMatrix: gamutMatrix,
            ycbcrParams0: ycbcrParams0,
            ycbcrParams1: ycbcrParams1,
            lutDomainMinAndSize: lutDomainMinAndSize,
            lutDomainMax: lutDomainMax,
            flags: flags.rawValue,
            rotationQuarterTurns: UInt32(orientation.quarterTurns),
            isMirrored: orientation.isMirrored ? 1 : 0,
            bypassGrading: bypassGrading ? 1 : 0,
            pipelineBypassFlags: grade.pipelineBypass.rawValue,
            primaryBasic0: primaryBasic0,
            primaryBasic1: primaryBasic1,
            primaryLift: primaryLift,
            primaryGamma: primaryGamma,
            primaryGain: primaryGain,
            cropRect: SIMD4<Float>(
                Float(crop.minX),
                Float(crop.minY),
                Float(crop.width),
                Float(crop.height)
            ),
            hslRed: hslRedVec,
            hslOrange: Self.hslVector(grade.hsl.orange),
            hslYellow: Self.hslVector(grade.hsl.yellow),
            hslGreen: Self.hslVector(grade.hsl.green),
            hslAqua: Self.hslVector(grade.hsl.aqua),
            hslBlue: Self.hslVector(grade.hsl.blue),
            hslPurple: Self.hslVector(grade.hsl.purple),
            hslMagenta: Self.hslVector(grade.hsl.magenta),
            denoiseParams: SIMD4<Float>(
                Float(grade.denoise.strength / 100.0),
                Float(grade.denoise.temporalStrength / 100.0),
                Float(grade.denoise.chromaStrength / 100.0),
                Float(grade.denoise.detailPreservation / 100.0)
            )
        )
    }

    private static func hslVector(_ adj: VideoHSLChannelAdjustment) -> SIMD4<Float> {
        SIMD4<Float>(
            Float(adj.hue / 100.0),
            Float(adj.saturation / 100.0),
            Float(adj.luminance / 100.0),
            0
        )
    }

    private func ensureCurvesTexture(for curves: VideoCurvesSettings) -> MTLTexture {
        guard !curves.isIdentity else {
            return dummyCurvesTexture
        }
        let needsUpload = curvesCacheLock.withLock { cached in
            if cached == curves {
                return false
            }
            cached = curves
            return true
        }
        if needsUpload {
            Self.uploadCurvesLUT(curves.bake256LUT(), into: cachedCurvesTexture)
        }
        return cachedCurvesTexture
    }

    private func encodeGradingPass(
        commandBuffer: MTLCommandBuffer,
        lumaTexture: MTLTexture,
        chromaTexture: MTLTexture,
        outputTexture: MTLTexture,
        lutTexture: MTLTexture,
        curvesTexture: MTLTexture,
        prevFrameTexture: MTLTexture? = nil,
        uniforms: inout GradingUniforms
    ) {
        guard let encoder = commandBuffer.makeComputeCommandEncoder() else { return }
        encoder.label = "Moving.VideoGrade"
        encoder.setComputePipelineState(shaderLibrary.gradingPipeline)
        encoder.setTexture(lumaTexture, index: 0)
        encoder.setTexture(chromaTexture, index: 1)
        encoder.setTexture(outputTexture, index: 2)
        encoder.setTexture(lutTexture, index: 3)
        encoder.setTexture(curvesTexture, index: 4)
        encoder.setTexture(prevFrameTexture ?? dummyPrevFrameTexture, index: 5)
        encoder.setBytes(&uniforms, length: MemoryLayout<GradingUniforms>.stride, index: 0)

        let threadsPerGroup = MTLSize(
            width: Self.computeThreadgroupWidth,
            height: Self.computeThreadgroupHeight,
            depth: 1
        )
        let threadsPerGrid = MTLSize(
            width: outputTexture.width,
            height: outputTexture.height,
            depth: 1
        )
        encoder.dispatchThreads(threadsPerGrid, threadsPerThreadgroup: threadsPerGroup)
        encoder.endEncoding()
    }

    private func ensureScratchTexture(
        _ slot: inout MTLTexture?,
        width: Int,
        height: Int,
        label: String
    ) throws -> MTLTexture {
        let safeW = max(1, width)
        let safeH = max(1, height)
        if let existing = slot, existing.width == safeW, existing.height == safeH {
            return existing
        }
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float,
            width: safeW,
            height: safeH,
            mipmapped: false
        )
        desc.usage = [.shaderRead, .shaderWrite]
        desc.storageMode = .private
        guard let created = device.makeTexture(descriptor: desc) else {
            throw VideoEngineError.pipelineCreationFailed("Failed to allocate \(label) .rgba16Float texture.")
        }
        created.label = label
        slot = created
        return created
    }

    private func makeTransientCurvesTexture(for curves: VideoCurvesSettings) -> MTLTexture {
        guard !curves.isIdentity else {
            return dummyCurvesTexture
        }
        return (try? Self.makeCurvesLUTTexture(device: device, lutData: curves.bake256LUT())) ?? dummyCurvesTexture
    }

    private func encodeTransitionPass(
        commandBuffer: MTLCommandBuffer,
        textureA: MTLTexture,
        textureB: MTLTexture,
        outputTexture: MTLTexture,
        uniforms: inout VideoTransitionShaderSource.TransitionUniforms
    ) {
        guard let encoder = commandBuffer.makeComputeCommandEncoder() else { return }
        encoder.label = "Veyo.VideoTransition"
        encoder.setComputePipelineState(shaderLibrary.transitionPipeline)
        encoder.setTexture(textureA, index: 0)
        encoder.setTexture(textureB, index: 1)
        encoder.setTexture(outputTexture, index: 2)
        encoder.setBytes(&uniforms, length: MemoryLayout<VideoTransitionShaderSource.TransitionUniforms>.stride, index: 0)

        let threadsPerGroup = MTLSize(
            width: Self.computeThreadgroupWidth,
            height: Self.computeThreadgroupHeight,
            depth: 1
        )
        let threadsPerGrid = MTLSize(
            width: outputTexture.width,
            height: outputTexture.height,
            depth: 1
        )
        encoder.dispatchThreads(threadsPerGrid, threadsPerThreadgroup: threadsPerGroup)
        encoder.endEncoding()
    }

    private func makeViewportDisplayUniforms(
        outputColorSpace: VideoOutputColorSpace,
        effectiveAspect: CGFloat,
        containerSize: CGSize,
        backgroundGray: Float
    ) -> (uniforms: ViewportDisplayUniforms, linearBackground: Double) {
        let fittedRect = VideoViewportGeometry.aspectFitRect(
            in: containerSize,
            aspectRatio: effectiveAspect
        )
        let ndc = VideoViewportGeometry.ndcTransform(
            for: fittedRect,
            in: containerSize
        )

        let linearBgDouble = ColorScience.SRGBTransfer.decode(Double(max(0, backgroundGray)))
        let linearBg = Float(linearBgDouble)

        let displayMatrix: simd_float3x3
        let transferMode: Float
        switch outputColorSpace {
        case .rec709:
            displayMatrix = ColorScience.toFloat3x3(
                ColorScience.gamutMatrix(
                    from: ColorScience.rec709Primaries,
                    to: ColorScience.displayP3Primaries
                )
            )
            transferMode = 0.0
        case .displayP3:
            displayMatrix = matrix_identity_float3x3
            transferMode = 1.0
        }

        let uniforms = ViewportDisplayUniforms(
            displayMatrix: displayMatrix,
            rectTransform: SIMD4<Float>(ndc.scaleX, ndc.scaleY, ndc.offsetX, ndc.offsetY),
            backgroundColor: SIMD4<Float>(linearBg, linearBg, linearBg, 1.0),
            displayParams: SIMD4<Float>(transferMode, 0, 0, 0)
        )
        return (uniforms, linearBgDouble)
    }

    private func encodeDisplayPass(
        commandBuffer: MTLCommandBuffer,
        gradedTexture: MTLTexture,
        targetTexture: MTLTexture,
        outputColorSpace: VideoOutputColorSpace,
        effectiveAspect: CGFloat,
        backgroundGray: Float
    ) {
        let drawableWidth = max(1, targetTexture.width)
        let drawableHeight = max(1, targetTexture.height)
        let containerSize = CGSize(width: drawableWidth, height: drawableHeight)
        var (uniforms, linearBg) = makeViewportDisplayUniforms(
            outputColorSpace: outputColorSpace,
            effectiveAspect: effectiveAspect,
            containerSize: containerSize,
            backgroundGray: backgroundGray
        )

        let renderPass = MTLRenderPassDescriptor()
        renderPass.colorAttachments[0].texture = targetTexture
        renderPass.colorAttachments[0].loadAction = .clear
        renderPass.colorAttachments[0].clearColor = MTLClearColor(
            red: linearBg,
            green: linearBg,
            blue: linearBg,
            alpha: 1.0
        )
        renderPass.colorAttachments[0].storeAction = .store

        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: renderPass) else {
            return
        }
        encoder.label = "Moving.VideoDisplay"
        encoder.setRenderPipelineState(shaderLibrary.displayPipeline)

        encoder.setViewport(
            MTLViewport(
                originX: 0,
                originY: 0,
                width: Double(drawableWidth),
                height: Double(drawableHeight),
                znear: 0.0,
                zfar: 1.0
            )
        )

        encoder.setVertexBytes(&uniforms, length: MemoryLayout<ViewportDisplayUniforms>.stride, index: 0)
        encoder.setFragmentTexture(gradedTexture, index: 0)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<ViewportDisplayUniforms>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
    }

    private func encodeClearPasses(
        commandBuffer: MTLCommandBuffer,
        mainDrawable: CAMetalDrawable?,
        secondaryDrawable: CAMetalDrawable?,
        waveformDrawable: CAMetalDrawable?,
        waveformMode: WaveformDisplayMode,
        backgroundGray: Float,
        secondaryBackgroundGray: Float
    ) {
        if let mainDrawable {
            let linearBg = ColorScience.SRGBTransfer.decode(Double(max(0, backgroundGray)))
            let clearPass = MTLRenderPassDescriptor()
            clearPass.colorAttachments[0].texture = mainDrawable.texture
            clearPass.colorAttachments[0].loadAction = .clear
            clearPass.colorAttachments[0].clearColor = MTLClearColor(
                red: linearBg,
                green: linearBg,
                blue: linearBg,
                alpha: 1.0
            )
            clearPass.colorAttachments[0].storeAction = .store
            if let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: clearPass) {
                encoder.label = "Moving.MainClear"
                encoder.endEncoding()
            }
        }
        if let secondaryDrawable {
            let linearBg = ColorScience.SRGBTransfer.decode(Double(max(0, secondaryBackgroundGray)))
            let clearPass = MTLRenderPassDescriptor()
            clearPass.colorAttachments[0].texture = secondaryDrawable.texture
            clearPass.colorAttachments[0].loadAction = .clear
            clearPass.colorAttachments[0].clearColor = MTLClearColor(
                red: linearBg,
                green: linearBg,
                blue: linearBg,
                alpha: 1.0
            )
            clearPass.colorAttachments[0].storeAction = .store
            if let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: clearPass) {
                encoder.label = "Moving.SecondaryClear"
                encoder.endEncoding()
            }
        }
        if let waveformDrawable {
            waveformEngine.encodeClearBins(commandBuffer: commandBuffer)
            waveformEngine.encodeDisplay(
                commandBuffer: commandBuffer,
                drawable: waveformDrawable,
                mode: waveformMode,
                samplesPerColumn: 1.0
            )
        }
    }

    private static func makeDummyChromaTexture(device: MTLDevice) throws -> MTLTexture {
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rg16Unorm,
            width: 1,
            height: 1,
            mipmapped: false
        )
        desc.usage = [.shaderRead]
        desc.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: desc) else {
            throw VideoEngineError.pipelineCreationFailed("Unable to allocate dummy chroma texture.")
        }
        texture.label = "Moving.DummyChroma"
        var neutral: [UInt16] = [32768, 32768]
        texture.replace(
            region: MTLRegionMake2D(0, 0, 1, 1),
            mipmapLevel: 0,
            withBytes: &neutral,
            bytesPerRow: MemoryLayout<UInt16>.stride * 2
        )
        return texture
    }

    private static func makeDummyLUTTexture(device: MTLDevice) throws -> MTLTexture {
        let desc = MTLTextureDescriptor()
        desc.textureType = .type3D
        desc.pixelFormat = .rgba16Float
        desc.width = 1
        desc.height = 1
        desc.depth = 1
        desc.mipmapLevelCount = 1
        desc.usage = [.shaderRead]
        desc.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: desc) else {
            throw VideoEngineError.pipelineCreationFailed("Unable to allocate dummy 3D LUT texture.")
        }
        texture.label = "Moving.DummyLUT"
        var zeroAndAlpha: [UInt16] = [0, 0, 0, CubeLUTParser.floatToHalf(1.0)]
        texture.replace(
            region: MTLRegionMake3D(0, 0, 0, 1, 1, 1),
            mipmapLevel: 0,
            slice: 0,
            withBytes: &zeroAndAlpha,
            bytesPerRow: MemoryLayout<UInt16>.stride * 4,
            bytesPerImage: MemoryLayout<UInt16>.stride * 4
        )
        return texture
    }

    private static func makeCurvesLUTTexture(device: MTLDevice, lutData: [Float]) throws -> MTLTexture {
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float,
            width: VideoCurvesSettings.lutSampleCount,
            height: 1,
            mipmapped: false
        )
        desc.usage = [.shaderRead]
        desc.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: desc) else {
            throw VideoEngineError.pipelineCreationFailed("Unable to allocate 1D curves LUT texture.")
        }
        texture.label = "Moving.Curves1DLUT"
        uploadCurvesLUT(lutData, into: texture)
        return texture
    }

    private static func uploadCurvesLUT(_ lutData: [Float], into texture: MTLTexture) {
        var halfData = [UInt16](repeating: 0, count: VideoCurvesSettings.lutSampleCount * 4)
        let count = min(halfData.count, lutData.count)
        for i in 0..<count {
            halfData[i] = CubeLUTParser.floatToHalf(lutData[i])
        }
        texture.replace(
            region: MTLRegionMake2D(0, 0, VideoCurvesSettings.lutSampleCount, 1),
            mipmapLevel: 0,
            withBytes: &halfData,
            bytesPerRow: VideoCurvesSettings.lutSampleCount * 4 * MemoryLayout<UInt16>.stride
        )
    }
}
