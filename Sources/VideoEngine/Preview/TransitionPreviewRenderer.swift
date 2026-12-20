import CoreGraphics
import EditEngine
import Foundation
import ImageIO
import Metal
import os

/// Thread-safe offscreen Metal renderer that previews video transitions using a unified
/// high-contrast Scene A (cool cyber night) → Scene B (warm golden sunset) texture pair.
/// Reuses `VideoShaderLibrary.shared(for:).transitionPipeline` and `VideoTransitionShaderSource`
/// so thumbnail previews match timeline rendering 1:1.
///
/// Placed under `VideoEngine/Preview` (outside `Render`/`Playback` real-time hot paths)
/// so UI thumbnail `CGImage` readback stays cleanly isolated from the 10-bit zero-copy video loop.
public final class TransitionPreviewRenderer: @unchecked Sendable {
    public static let shared = TransitionPreviewRenderer()

    public static let defaultPreviewSize = CGSize(width: 240, height: 135)
    public static let defaultPosterProgress: Float = 0.38
    public static let sampleSceneWidth = 320
    public static let sampleSceneHeight = 180
    private static let maxPosterCacheEntries = 64

    public static let supportedEffectIDs: Set<String> = [
        "cross_dissolve",
        "dip_to_black",
        "blur_left",
        "whip_pan",
        "blur_up",
        "stretch_left",
        "stretch_right",
        "zoom_out",
        "zoom_blur",
        "spin_cw",
        "rgb_glitch",
    ]

    public static func supportsEffect(_ effectID: String) -> Bool {
        supportedEffectIDs.contains(effectID)
    }

    private struct PosterCacheKey: Hashable {
        struct ParamPair: Hashable {
            let key: String
            let value: Double
        }

        let effectID: String
        let params: [ParamPair]
        let progressPermille: Int
        let width: Int
        let height: Int

        init(effectID: String, parameters: [String: Double], progress: Float, width: Int, height: Int) {
            self.effectID = effectID
            self.params = parameters
                .sorted { $0.key < $1.key }
                .map { ParamPair(key: $0.key, value: $0.value) }
            self.progressPermille = Int((progress * 1000.0).rounded())
            self.width = width
            self.height = height
        }
    }

    private struct SizeKey: Hashable {
        let width: Int
        let height: Int
    }

    private struct CacheState {
        var posters: [PosterCacheKey: CGImage] = [:]
        var posterOrder: [PosterCacheKey] = []
        var sceneACache: [SizeKey: CGImage] = [:]
    }

    // Guards GPU initialization, scratch texture reuse, command submission, and readback.
    // Uses NSLock instead of OSAllocatedUnfairLock because commandBuffer.waitUntilCompleted() blocks.
    private let renderLock = NSLock()
    private let cacheLock = OSAllocatedUnfairLock(initialState: CacheState())
    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

    private var didAttemptSetup = false
    private var device: MTLDevice?
    private var commandQueue: MTLCommandQueue?
    private var shaderLibrary: VideoShaderLibrary?
    private var textureA: MTLTexture?
    private var textureB: MTLTexture?
    private var scratchOutTexture: MTLTexture?

    private init() {}

    // MARK: - Public API

    /// Renders a single offscreen preview frame for the given transition effect and normalized progress `[0, 1]`.
    public func renderPreviewImage(
        effectID: String,
        parameters: [String: Double] = [:],
        progress: Float,
        size: CGSize = TransitionPreviewRenderer.defaultPreviewSize
    ) -> CGImage? {
        guard size.width.isFinite, size.height.isFinite,
              size.width >= 1, size.height >= 1 else {
            return nil
        }

        let width = max(1, Int(size.width.rounded()))
        let height = max(1, Int(size.height.rounded()))
        let clampedProgress = progress.isFinite ? min(max(0.0, progress), 1.0) : 0.0

        renderLock.lock()
        defer { renderLock.unlock() }

        guard prepareResourcesIfNeeded(),
              let queue = commandQueue,
              let library = shaderLibrary,
              let texA = textureA,
              let texB = textureB,
              let outTex = ensureScratchOutputTexture(width: width, height: height) else {
            return nil
        }

        let transition = TimelineTransition(
            effectID: effectID,
            name: effectID,
            parameters: parameters
        )
        var uniforms = VideoTransitionShaderSource.makeUniforms(
            for: transition,
            easedProgress: clampedProgress,
            width: width,
            height: height
        )

        guard let commandBuffer = queue.makeCommandBuffer(),
              let encoder = commandBuffer.makeComputeCommandEncoder() else {
            return nil
        }

        encoder.setComputePipelineState(library.transitionPipeline)
        encoder.setTexture(texA, index: 0)
        encoder.setTexture(texB, index: 1)
        encoder.setTexture(outTex, index: 2)
        encoder.setBytes(
            &uniforms,
            length: MemoryLayout<VideoTransitionShaderSource.TransitionUniforms>.stride,
            index: 0
        )

        let threadsPerThreadgroup = MTLSize(width: 8, height: 8, depth: 1)
        let threadsPerGrid = MTLSize(width: width, height: height, depth: 1)
        encoder.dispatchThreads(threadsPerGrid, threadsPerThreadgroup: threadsPerThreadgroup)
        encoder.endEncoding()

        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()

        guard commandBuffer.error == nil else {
            return nil
        }

        return makeCGImage(from: outTex, width: width, height: height)
    }

    /// Returns a cached static poster frame (default `progress = 0.38`) so scrolling lists stay GPU-idle.
    public func posterImage(
        for effectID: String,
        parameters: [String: Double] = [:],
        progress: Float = TransitionPreviewRenderer.defaultPosterProgress,
        size: CGSize = TransitionPreviewRenderer.defaultPreviewSize
    ) -> CGImage? {
        guard size.width.isFinite, size.height.isFinite,
              size.width >= 1, size.height >= 1 else {
            return nil
        }

        let width = max(1, Int(size.width.rounded()))
        let height = max(1, Int(size.height.rounded()))
        let clampedProgress = progress.isFinite ? min(max(0.0, progress), 1.0) : 0.0
        let key = PosterCacheKey(
            effectID: effectID,
            parameters: parameters,
            progress: clampedProgress,
            width: width,
            height: height
        )

        if let cached = cacheLock.withLock({ state -> CGImage? in
            guard let img = state.posters[key] else { return nil }
            state.posterOrder.removeAll { $0 == key }
            state.posterOrder.append(key)
            return img
        }) {
            return cached
        }

        guard let rendered = renderPreviewImage(
            effectID: effectID,
            parameters: parameters,
            progress: clampedProgress,
            size: CGSize(width: width, height: height)
        ) else {
            return nil
        }

        cacheLock.withLock { state in
            if state.posters[key] != nil {
                state.posterOrder.removeAll { $0 == key }
            } else {
                while state.posters.count >= Self.maxPosterCacheEntries, let oldest = state.posterOrder.first {
                    state.posterOrder.removeFirst()
                    state.posters.removeValue(forKey: oldest)
                }
            }
            state.posters[key] = rendered
            state.posterOrder.append(key)
        }
        return rendered
    }

    /// Returns a cached Scene A base image for graceful undownloaded-cloud fallback cards.
    public func sceneAImage(size: CGSize = TransitionPreviewRenderer.defaultPreviewSize) -> CGImage? {
        guard size.width.isFinite, size.height.isFinite,
              size.width >= 1, size.height >= 1 else {
            return nil
        }

        let width = max(1, Int(size.width.rounded()))
        let height = max(1, Int(size.height.rounded()))
        let key = SizeKey(width: width, height: height)

        if let cached = cacheLock.withLock({ $0.sceneACache[key] }) {
            return cached
        }

        guard let rendered = renderPreviewImage(
            effectID: "cross_dissolve",
            parameters: [:],
            progress: 0.0,
            size: CGSize(width: width, height: height)
        ) else {
            return nil
        }

        cacheLock.withLock { state in
            state.sceneACache[key] = rendered
        }
        return rendered
    }

    /// Clears cached poster and fallback images.
    public func clearPosterCache() {
        cacheLock.withLock { state in
            state.posters.removeAll()
            state.posterOrder.removeAll()
            state.sceneACache.removeAll()
        }
    }

    // MARK: - Private Metal Setup

    private func prepareResourcesIfNeeded() -> Bool {
        if didAttemptSetup {
            return device != nil && commandQueue != nil && shaderLibrary != nil && textureA != nil && textureB != nil
        }
        didAttemptSetup = true

        guard let mtlDevice = MTLCreateSystemDefaultDevice(),
              let queue = mtlDevice.makeCommandQueue(),
              let library = try? VideoShaderLibrary.shared(for: mtlDevice) else {
            return false
        }

        let texA = loadSceneTexture(
            resourceBaseName: "transition_preview_a",
            device: mtlDevice,
            fallbackGenerator: Self.makeProceduralSceneABytes
        )
        let texB = loadSceneTexture(
            resourceBaseName: "transition_preview_b",
            device: mtlDevice,
            fallbackGenerator: Self.makeProceduralSceneBBytes
        )

        guard let texA, let texB else {
            return false
        }

        self.device = mtlDevice
        self.commandQueue = queue
        self.shaderLibrary = library
        self.textureA = texA
        self.textureB = texB
        return true
    }

    private func ensureScratchOutputTexture(width: Int, height: Int) -> MTLTexture? {
        if let existing = scratchOutTexture,
           existing.width == width,
           existing.height == height {
            return existing
        }
        guard let device else { return nil }

        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm,
            width: width,
            height: height,
            mipmapped: false
        )
        desc.usage = [.shaderWrite, .shaderRead]
        desc.storageMode = .shared

        let created = device.makeTexture(descriptor: desc)
        self.scratchOutTexture = created
        return created
    }

    private func makeCGImage(from texture: MTLTexture, width: Int, height: Int) -> CGImage? {
        let bytesPerRow = width * 4
        let byteCount = bytesPerRow * height
        var pixels = [UInt8](repeating: 0, count: byteCount)

        texture.getBytes(
            &pixels,
            bytesPerRow: bytesPerRow,
            from: MTLRegionMake2D(0, 0, width, height),
            mipmapLevel: 0
        )

        let data = Data(pixels)
        guard let provider = CGDataProvider(data: data as CFData) else {
            return nil
        }

        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: bitmapInfo,
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }

    // MARK: - Scene Loading & Procedural Generation

    private func loadSceneTexture(
        resourceBaseName: String,
        device: MTLDevice,
        fallbackGenerator: (Int, Int) -> [UInt8]
    ) -> MTLTexture? {
        let width = Self.sampleSceneWidth
        let height = Self.sampleSceneHeight

        let rgbaBytes: [UInt8]
        if let bundledBytes = loadBundledSceneBytes(baseName: resourceBaseName, width: width, height: height) {
            rgbaBytes = bundledBytes
        } else {
            rgbaBytes = fallbackGenerator(width, height)
        }

        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm,
            width: width,
            height: height,
            mipmapped: false
        )
        desc.usage = [.shaderRead]
        desc.storageMode = .shared

        guard let texture = device.makeTexture(descriptor: desc) else {
            return nil
        }

        rgbaBytes.withUnsafeBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else { return }
            texture.replace(
                region: MTLRegionMake2D(0, 0, width, height),
                mipmapLevel: 0,
                withBytes: baseAddress,
                bytesPerRow: width * 4
            )
        }
        return texture
    }

    private func loadBundledSceneBytes(baseName: String, width: Int, height: Int) -> [UInt8]? {
        let candidateBundles = [Bundle.main, Bundle(for: TransitionPreviewRenderer.self)]
        let candidateExtensions = ["jpg", "jpeg", "png"]

        var foundURL: URL?
        for bundle in candidateBundles {
            for ext in candidateExtensions {
                if let url = bundle.url(forResource: baseName, withExtension: ext) {
                    foundURL = url
                    break
                }
            }
            if foundURL != nil { break }
        }

        guard let url = foundURL,
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return nil
        }

        let bytesPerRow = width * 4
        var buffer = [UInt8](repeating: 0, count: bytesPerRow * height)
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)

        let drawn: Bool = buffer.withUnsafeMutableBytes { rawPtr in
            guard let base = rawPtr.baseAddress,
                  let ctx = CGContext(
                      data: base,
                      width: width,
                      height: height,
                      bitsPerComponent: 8,
                      bytesPerRow: bytesPerRow,
                      space: colorSpace,
                      bitmapInfo: bitmapInfo.rawValue
                  ) else {
                return false
            }

            // Fill canvas with aspect-fill crop so custom images of any ratio fit cleanly without black bars.
            let srcW = CGFloat(cgImage.width)
            let srcH = CGFloat(cgImage.height)
            let dstW = CGFloat(width)
            let dstH = CGFloat(height)
            let scale = max(dstW / max(srcW, 1), dstH / max(srcH, 1))
            let drawW = srcW * scale
            let drawH = srcH * scale
            let drawX = (dstW - drawW) * 0.5
            let drawY = (dstH - drawH) * 0.5

            ctx.interpolationQuality = .high
            ctx.draw(cgImage, in: CGRect(x: drawX, y: drawY, width: drawW, height: drawH))
            return true
        }

        return drawn ? buffer : nil
    }

    /// Scene A: Cool midnight blue / teal cyber skyline with crisp geometric landmark and reflections.
    private static func makeProceduralSceneABytes(width: Int, height: Int) -> [UInt8] {
        var bytes = [UInt8](repeating: 255, count: width * height * 4)

        // Normalized building skyline definition: (leftU, rightU, topV, windowPhase)
        let towers: [(Float, Float, Float, Float)] = [
            (0.00, 0.08, 0.42, 0.1),
            (0.07, 0.16, 0.28, 0.4),
            (0.15, 0.22, 0.50, 0.7),
            (0.24, 0.36, 0.22, 0.2),
            (0.35, 0.43, 0.40, 0.9),
            (0.42, 0.52, 0.18, 0.5),
            (0.51, 0.60, 0.34, 0.3),
            (0.59, 0.70, 0.26, 0.8),
            (0.69, 0.78, 0.44, 0.6),
            (0.77, 0.88, 0.24, 0.2),
            (0.87, 0.95, 0.38, 0.5),
            (0.94, 1.00, 0.48, 0.7),
        ]

        let horizonV: Float = 0.68
        let landmarkU: Float = 0.32
        let landmarkV: Float = 0.34
        let aspect = Float(width) / Float(max(1, height))

        for y in 0..<height {
            let v = (Float(y) + 0.5) / Float(height)
            let rowOffset = y * width * 4

            for x in 0..<width {
                let u = (Float(x) + 0.5) / Float(width)

                // Deep midnight blue → crisp teal horizon gradient
                let skyT = clamp01(v / horizonV)
                var r: Float = 0.03 + 0.04 * skyT
                var g: Float = 0.08 + 0.25 * pow(skyT, 1.55)
                var b: Float = 0.18 + 0.36 * pow(skyT, 1.2)

                // Subtle architectural diagonal light beams
                let beam1 = abs((u - 0.12) * 0.85 - (v - 0.02))
                let beam2 = abs((u - 0.74) * 1.10 + (v - 0.08))
                let beamGlow = max(0, 1.0 - beam1 * 18.0) * 0.16 + max(0, 1.0 - beam2 * 22.0) * 0.12
                r += beamGlow * 0.22
                g += beamGlow * 0.85
                b += beamGlow * 1.00

                // Subtle cyan grid in upper sky for crisp motion-blur & rotation legibility
                if v < horizonV {
                    let gx = abs(fract(u * 12.0) - 0.5)
                    let gy = abs(fract(v * 7.5) - 0.5)
                    if gx < 0.02 || gy < 0.025 {
                        r += 0.02
                        g += 0.07
                        b += 0.10
                    }
                }

                // Skyline towers + lit window grid
                if v < horizonV {
                    for tower in towers where u >= tower.0 && u <= tower.1 && v >= tower.2 {
                        let edgeDist = min(u - tower.0, tower.1 - u)
                        let roofDist = v - tower.2
                        r = 0.03
                        g = 0.06
                        b = 0.11

                        // Crisp neon roofline & vertical accent edge
                        if roofDist < 0.009 || edgeDist < 0.004 {
                            r += 0.05
                            g += 0.56
                            b += 0.68
                        }

                        // Window grid
                        let wx = fract((u - tower.0) * 58.0)
                        let wy = fract((v - tower.2) * 42.0)
                        if wx > 0.24 && wx < 0.76 && wy > 0.26 && wy < 0.72 {
                            let cellX = floor((u - tower.0) * 58.0)
                            let cellY = floor((v - tower.2) * 42.0)
                            let h = hash2(cellX + tower.3 * 19.0, cellY + tower.3 * 31.0)
                            if h > 0.62 {
                                let warmAccent = h > 0.90
                                r += warmAccent ? 0.48 : 0.08
                                g += warmAccent ? 0.78 : 0.72
                                b += warmAccent ? 0.94 : 0.88
                            }
                        }
                        break
                    }
                }

                // Geometric cyan diamond / reticle focal landmark off-center-left
                let dx = (u - landmarkU) * aspect
                let dy = v - landmarkV
                let manhattan = abs(dx) + abs(dy)
                let ring = abs(manhattan - 0.145)
                if ring < 0.012 {
                    let k = 1.0 - ring / 0.012
                    r += 0.12 * k
                    g += 0.95 * k
                    b += 1.00 * k
                }
                let innerRing = abs(sqrt(dx * dx + dy * dy) - 0.055)
                if innerRing < 0.009 {
                    let k = 1.0 - innerRing / 0.009
                    r += 0.55 * k
                    g += 0.96 * k
                    b += 1.00 * k
                }

                // Wet-street / water horizon reflection bands
                if v >= horizonV {
                    let waterT = clamp01((v - horizonV) / (1.0 - horizonV))
                    r = 0.02 + 0.03 * (1.0 - waterT)
                    g = 0.10 + 0.20 * (1.0 - waterT)
                    b = 0.18 + 0.28 * (1.0 - waterT)

                    let horizonLine = max(0, 1.0 - (v - horizonV) * 90.0)
                    r += horizonLine * 0.18
                    g += horizonLine * 0.88
                    b += horizonLine * 0.96

                    let ripple = 0.5 + 0.5 * sin(v * 230.0 + sin(u * 26.0) * 1.4)
                    let landmarkReflect = max(0, 1.0 - abs(u - landmarkU) * 7.5)
                    let streak = max(0, 1.0 - abs(fract(u * 9.0 + 0.12) - 0.5) * 8.0) * (1.0 - waterT * 0.65)
                    let reflectAmt = ripple * (0.28 * landmarkReflect + 0.18 * streak)
                    r += reflectAmt * 0.10
                    g += reflectAmt * 0.82
                    b += reflectAmt * 0.96
                }

                // Subtle radial vignette
                let vx = (u - 0.5) * 1.8
                let vy = (v - 0.5) * 1.8
                let vignette = clamp01(1.0 - 0.26 * (vx * vx + vy * vy))
                let idx = rowOffset + x * 4
                bytes[idx] = toByte(r * vignette)
                bytes[idx + 1] = toByte(g * vignette)
                bytes[idx + 2] = toByte(b * vignette)
                bytes[idx + 3] = 255
            }
        }
        return bytes
    }

    /// Scene B: Warm golden amber coastal horizon sunset with glowing sun disc, headland, and pier geometry.
    private static func makeProceduralSceneBBytes(width: Int, height: Int) -> [UInt8] {
        var bytes = [UInt8](repeating: 255, count: width * height * 4)

        let horizonV: Float = 0.60
        let sunU: Float = 0.66
        let sunV: Float = 0.38
        let aspect = Float(width) / Float(max(1, height))

        for y in 0..<height {
            let v = (Float(y) + 0.5) / Float(height)
            let rowOffset = y * width * 4

            for x in 0..<width {
                let u = (Float(x) + 0.5) / Float(width)

                // Deep plum → coral → golden amber sky gradient
                let skyT = clamp01(v / horizonV)
                var r: Float = 0.24 + 0.72 * pow(skyT, 0.95)
                var g: Float = 0.10 + 0.54 * pow(skyT, 1.35)
                var b: Float = 0.22 + 0.08 * sin(skyT * 3.14159265)

                // Soft atmospheric warm cloud streaks
                if v < horizonV {
                    let cloud = 0.5 + 0.5 * sin(u * 14.0 + v * 10.0) * cos(u * 7.0 - v * 18.0)
                    let band = exp(-pow((v - 0.27) / 0.11, 2.0)) * 0.22 * cloud
                    r += band * 0.65
                    g += band * 0.32
                    b += band * 0.12
                }

                // Glowing golden sun disc + soft radial halo
                let dx = (u - sunU) * aspect
                let dy = v - sunV
                let dist = sqrt(dx * dx + dy * dy)
                let halo = exp(-dist * 4.4) * 0.58
                r += halo * 1.00
                g += halo * 0.68
                b += halo * 0.20

                if v < horizonV && dist < 0.145 {
                    let core = smoothstep(0.145, 0.120, dist)
                    r = mix(r, 1.00, core)
                    g = mix(g, 0.93, core)
                    b = mix(b, 0.66, core)
                }

                // Layered dark coastal headlands / mountain silhouettes
                let ridgeFar = horizonV - 0.075
                    - 0.045 * sin(u * 6.4 + 0.5)
                    - 0.025 * cos(u * 13.0)
                let ridgeNear = horizonV - 0.015
                    - 0.055 * exp(-pow((u - 0.16) / 0.20, 2.0))
                    - 0.032 * exp(-pow((u - 0.90) / 0.14, 2.0))

                if v < horizonV && v >= ridgeFar {
                    r = 0.32
                    g = 0.13
                    b = 0.14
                }
                if v < horizonV && v >= ridgeNear {
                    r = 0.12
                    g = 0.05
                    b = 0.07
                }

                // Shimmering warm sea below horizon
                if v >= horizonV {
                    let seaT = clamp01((v - horizonV) / (1.0 - horizonV))
                    r = mix(0.68, 0.14, pow(seaT, 0.72))
                    g = mix(0.32, 0.06, pow(seaT, 0.80))
                    b = mix(0.14, 0.08, pow(seaT, 0.90))

                    let horizonGlow = max(0, 1.0 - (v - horizonV) * 65.0)
                    r += horizonGlow * 0.35
                    g += horizonGlow * 0.25
                    b += horizonGlow * 0.06

                    // Golden sun-path shimmer across ripples
                    let spread = 0.035 + seaT * 0.22
                    let path = exp(-pow((u - sunU) / spread, 2.0))
                    let ripple = 0.5 + 0.5 * sin(v * 200.0 + sin(u * 30.0) * 1.2)
                    let glitter = path * (0.35 + 0.65 * pow(ripple, 2.0))
                    r += glitter * 0.85
                    g += glitter * 0.62
                    b += glitter * 0.22

                    // Crisp diagonal pier / geometric perspective reference lines on left
                    let pierTop = 0.70 + (u - 0.0) * 0.52
                    let pierBot = 0.76 + (u - 0.0) * 0.68
                    if u < 0.44 && v >= pierTop && v <= pierBot {
                        r = 0.10
                        g = 0.05
                        b = 0.06
                        // Vertical pier pilings
                        if fract(u * 20.0) < 0.14 {
                            r = 0.07
                            g = 0.03
                            b = 0.04
                        }
                    }
                    // Pier guardrail highlight
                    if u < 0.44 && abs(v - (pierTop - 0.008)) < 0.006 {
                        r += 0.42
                        g += 0.24
                        b += 0.08
                    }
                }

                // Subtle warm vignette
                let vx = (u - 0.5) * 1.8
                let vy = (v - 0.5) * 1.8
                let vignette = clamp01(1.0 - 0.22 * (vx * vx + vy * vy))
                let idx = rowOffset + x * 4
                bytes[idx] = toByte(r * vignette)
                bytes[idx + 1] = toByte(g * vignette)
                bytes[idx + 2] = toByte(b * vignette)
                bytes[idx + 3] = 255
            }
        }
        return bytes
    }

    @inline(__always)
    private static func clamp01(_ value: Float) -> Float {
        min(max(value, 0.0), 1.0)
    }

    @inline(__always)
    private static func mix(_ a: Float, _ b: Float, _ t: Float) -> Float {
        a + (b - a) * clamp01(t)
    }

    @inline(__always)
    private static func smoothstep(_ edge0: Float, _ edge1: Float, _ x: Float) -> Float {
        let denom = edge1 - edge0
        guard abs(denom) > 1e-6 else { return x >= edge1 ? 1.0 : 0.0 }
        let t = clamp01((x - edge0) / denom)
        return t * t * (3.0 - 2.0 * t)
    }

    @inline(__always)
    private static func fract(_ x: Float) -> Float {
        x - floor(x)
    }

    @inline(__always)
    private static func hash2(_ x: Float, _ y: Float) -> Float {
        fract(sin(x * 127.1 + y * 311.7) * 43758.5453)
    }

    @inline(__always)
    private static func toByte(_ value: Float) -> UInt8 {
        UInt8(min(max(value, 0.0), 1.0) * 255.0)
    }
}
