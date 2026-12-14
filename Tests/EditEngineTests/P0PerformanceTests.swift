import CoreGraphics
import CoreImage
import ImageIO
import Metal
import RawCore
import UniformTypeIdentifiers
import XCTest
@testable import EditEngine

private final class ProbePassThroughKernel: CIImageProcessorKernel {
    private static let lock = NSLock()
    private static var countsByTag: [String: Int] = [:]

    static func reset(tag: String) {
        lock.lock()
        countsByTag[tag] = 0
        lock.unlock()
    }

    static func count(tag: String) -> Int {
        lock.lock()
        defer { lock.unlock() }
        return countsByTag[tag] ?? 0
    }

    override class var outputFormat: CIFormat { .RGBAh }
    override class func formatForInput(at input: Int32) -> CIFormat { .RGBAh }

    override class func roi(
        forInput input: Int32,
        arguments: [String: Any]?,
        outputRect: CGRect
    ) -> CGRect {
        outputRect
    }

    override class func process(
        with inputs: [CIImageProcessorInput]?,
        arguments: [String: Any]?,
        output: CIImageProcessorOutput
    ) throws {
        if let tag = arguments?["tag"] as? String {
            lock.lock()
            countsByTag[tag, default: 0] += 1
            lock.unlock()
        }
        guard let input = inputs?.first,
              let inTex = input.metalTexture,
              let outTex = output.metalTexture,
              let cmdBuf = output.metalCommandBuffer,
              let blit = cmdBuf.makeBlitCommandEncoder() else {
            return
        }
        let copyW = min(inTex.width, outTex.width)
        let copyH = min(inTex.height, outTex.height)
        blit.copy(
            from: inTex,
            sourceSlice: 0,
            sourceLevel: 0,
            sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
            sourceSize: MTLSize(width: copyW, height: copyH, depth: 1),
            to: outTex,
            destinationSlice: 0,
            destinationLevel: 0,
            destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0)
        )
        blit.endEncoding()
    }
}

final class P0PerformanceTests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("P0PerfTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return dir
    }

    private func writePNG(
        to url: URL,
        width: Int,
        height: Int,
        draw: (CGContext, Int, Int) -> Void
    ) throws {
        let srgb = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let ctx = try XCTUnwrap(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: srgb,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        draw(ctx, width, height)
        let cgImage = try XCTUnwrap(ctx.makeImage())
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(
            url as CFURL,
            UTType.png.identifier as CFString,
            1,
            nil
        ))
        CGImageDestinationAddImage(dest, cgImage, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
    }

    private func makeRedTopBlueBottomCI(width: Int, height: Int) throws -> CIImage {
        let srgb = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let ctx = try XCTUnwrap(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: srgb,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        ctx.fill(CGRect(x: 0, y: height / 2, width: width, height: height - height / 2))
        ctx.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height / 2))
        return CIImage(cgImage: try XCTUnwrap(ctx.makeImage()))
    }

    private func makeQuadrantCI(width: Int, height: Int) throws -> CIImage {
        let p3 = try XCTUnwrap(CGColorSpace(name: CGColorSpace.displayP3))
        let ctx = try XCTUnwrap(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: p3,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        // CGContext bottom-left origin: top-left = RED, top-right = GREEN, bottom-left = BLUE, bottom-right = YELLOW
        let red = try XCTUnwrap(CGColor(colorSpace: p3, components: [1, 0, 0, 1]))
        let green = try XCTUnwrap(CGColor(colorSpace: p3, components: [0, 1, 0, 1]))
        let blue = try XCTUnwrap(CGColor(colorSpace: p3, components: [0, 0, 1, 1]))
        let yellow = try XCTUnwrap(CGColor(colorSpace: p3, components: [1, 1, 0, 1]))
        ctx.setFillColor(red)
        ctx.fill(CGRect(x: 0, y: height / 2, width: width / 2, height: height / 2))
        ctx.setFillColor(green)
        ctx.fill(CGRect(x: width / 2, y: height / 2, width: width / 2, height: height / 2))
        ctx.setFillColor(blue)
        ctx.fill(CGRect(x: 0, y: 0, width: width / 2, height: height / 2))
        ctx.setFillColor(yellow)
        ctx.fill(CGRect(x: width / 2, y: 0, width: width / 2, height: height / 2))
        return CIImage(cgImage: try XCTUnwrap(ctx.makeImage()))
    }

    private func makeSharedTexture(device: MTLDevice, width: Int, height: Int) throws -> MTLTexture {
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float,
            width: width,
            height: height,
            mipmapped: false
        )
        desc.usage = [.shaderRead, .shaderWrite, .renderTarget]
        desc.storageMode = .shared
        return try XCTUnwrap(device.makeTexture(descriptor: desc))
    }

    private func sampleFloat16Pixel(_ texture: MTLTexture, x: Int, y: Int) -> (r: Float, g: Float, b: Float) {
        var halfRGBA = [UInt16](repeating: 0, count: 4)
        texture.getBytes(
            &halfRGBA,
            bytesPerRow: texture.width * 8,
            from: MTLRegionMake2D(x, y, 1, 1),
            mipmapLevel: 0
        )
        return (
            Float(Float16(bitPattern: halfRGBA[0])),
            Float(Float16(bitPattern: halfRGBA[1])),
            Float(Float16(bitPattern: halfRGBA[2]))
        )
    }

    // MARK: - 1. Shared Command Queue, Split Contexts, Non-Blocking Bake Coherence

    func testSharedCommandQueueSplitContextsAndNonBlockingBakeCoherence() throws {
        let ctx = RenderContext.shared
        let device = try XCTUnwrap(ctx.metalDevice)
        let queue = try XCTUnwrap(ctx.commandQueue)
        let displayQueue = try XCTUnwrap(ctx.displayCommandQueue)

        XCTAssertTrue(queue === displayQueue, "Interactive & display paths should share a single MTLCommandQueue")
        XCTAssertTrue(ctx.ciContext === ctx.displayCIContext, "Interactive & display CIContexts should share intermediate cache")
        XCTAssertFalse(ctx.exportCIContext === ctx.ciContext, "Export CIContext must be separate from interactive CIContext")
        XCTAssertTrue(ctx.histogramCIContext === ctx.exportCIContext, "Transient contexts should share the non-caching exportCIContext")
        XCTAssertEqual(ctx.exportCIContext.workingFormat, .RGBAh)

        let inputCI = try makeRedTopBlueBottomCI(width: 80, height: 80)
        let baked = try XCTUnwrap(ctx.bakeToMTLTexture(inputCI))

        // Immediately sample via displayCIContext (CIRenderDestination) without manual CPU waitUntilCompleted
        let outTex = try makeSharedTexture(device: device, width: 80, height: 80)
        let cmdBuf = try XCTUnwrap(queue.makeCommandBuffer())
        let dest = CIRenderDestination(
            width: 80,
            height: 80,
            pixelFormat: .rgba16Float,
            commandBuffer: cmdBuf,
            mtlTextureProvider: { outTex }
        )
        dest.colorSpace = ctx.displayColorSpace
        dest.alphaMode = .premultiplied
        dest.isFlipped = true

        let task = try ctx.displayCIContext.startTask(
            toRender: baked.image,
            from: CGRect(x: 0, y: 0, width: 80, height: 80),
            to: dest,
            at: .zero
        )
        cmdBuf.commit()
        _ = try task.waitUntilCompleted()
        cmdBuf.waitUntilCompleted()
        XCTAssertEqual(cmdBuf.status, .completed)

        let topPx = sampleFloat16Pixel(outTex, x: 40, y: 15)
        let botPx = sampleFloat16Pixel(outTex, x: 40, y: 65)
        XCTAssertGreaterThan(topPx.r, topPx.b + 0.5)
        XCTAssertGreaterThan(botPx.b, botPx.r + 0.5)

        // Also read via exportCIContext immediately
        var exportPixels = [UInt8](repeating: 0, count: 80 * 80 * 4)
        let srgb = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        ctx.exportCIContext.render(
            baked.image,
            toBitmap: &exportPixels,
            rowBytes: 80 * 4,
            bounds: CGRect(x: 0, y: 0, width: 80, height: 80),
            format: .RGBA8,
            colorSpace: srgb
        )
        let topIdx = (15 * 80 + 40) * 4
        let botIdx = (65 * 80 + 40) * 4
        XCTAssertGreaterThan(exportPixels[topIdx], 200)
        XCTAssertGreaterThan(exportPixels[botIdx + 2], 200)
    }

    // MARK: - 2. Exporter Reuses Existing EditPipeline

    func testExporterReusesExistingPipelineWithoutRebaking() async throws {
        let dir = try makeTempDir()
        let srcURL = dir.appendingPathComponent("reuse.png")
        try writePNG(to: srcURL, width: 96, height: 64) { ctx, w, h in
            ctx.setFillColor(red: 0.4, green: 0.65, blue: 0.85, alpha: 1.0)
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        }

        let source = try RawImageSource(url: srcURL)
        let pipeline = EditPipeline(source: source)
        try pipeline.prewarmBaseTexture(quality: .full)
        XCTAssertEqual(pipeline.baseTextureBakeCount, 1)

        var opts = ExportOptions()
        opts.format = .png
        opts.colorSpace = .displayP3
        let outDir = dir.appendingPathComponent("out", isDirectory: true)

        let exportedURL = try await Exporter.export(
            source: source,
            pipeline: pipeline,
            settings: .default,
            options: opts,
            toFolder: outDir
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: exportedURL.path))
        XCTAssertEqual(pipeline.baseTextureBakeCount, 1, "Export should reuse already-baked full base texture")
    }

    // MARK: - 3. GradedCanvasCache Pan/Zoom Hit & Large-Image Tile Overscan

    func testGradedCanvasCacheSkipsFilterChainOnPanAndZoomAndPreservesOrientation() throws {
        let ctx = RenderContext.shared
        let device = try XCTUnwrap(ctx.metalDevice)
        let queue = try XCTUnwrap(ctx.displayCommandQueue)

        let tag = "full-bake-\(UUID().uuidString)"
        ProbePassThroughKernel.reset(tag: tag)

        let rawCI = try makeRedTopBlueBottomCI(width: 120, height: 120)
        let cache = GradedCanvasCache()
        var closureCallCount = 0

        func renderViewport(
            contentKey: UInt64,
            visibleRect: CGRect,
            allowCaching: Bool
        ) throws -> (result: GradedCanvasCache.ResolveResult, tex: MTLTexture) {
            let outW = Int(visibleRect.width)
            let outH = Int(visibleRect.height)
            let outTex = try makeSharedTexture(device: device, width: outW, height: outH)
            let cmdBuf = try XCTUnwrap(queue.makeCommandBuffer())

            let resolved = cache.resolve(
                contentKey: contentKey,
                fullSize: CGSize(width: 120, height: 120),
                visibleImageRect: visibleRect,
                allowCaching: allowCaching,
                commandBuffer: cmdBuf,
                context: ctx
            ) {
                closureCallCount += 1
                return (try? ProbePassThroughKernel.apply(
                    withExtent: rawCI.extent,
                    inputs: [rawCI],
                    arguments: ["tag": tag, "contentKey": contentKey]
                )) ?? rawCI
            }

            let dest = CIRenderDestination(
                width: outW,
                height: outH,
                pixelFormat: .rgba16Float,
                commandBuffer: cmdBuf,
                mtlTextureProvider: { outTex }
            )
            dest.colorSpace = ctx.displayColorSpace
            dest.alphaMode = .premultiplied
            dest.isFlipped = true

            let task = try ctx.displayCIContext.startTask(
                toRender: resolved.image,
                from: visibleRect,
                to: dest,
                at: .zero
            )
            cmdBuf.commit()
            _ = try task.waitUntilCompleted()
            cmdBuf.waitUntilCompleted()
            XCTAssertEqual(cmdBuf.status, .completed)
            return (resolved, outTex)
        }

        // Frame 1: cold miss -> bakes once and runs upstream probe once
        let frame1 = try renderViewport(
            contentKey: 1,
            visibleRect: CGRect(x: 0, y: 0, width: 120, height: 120),
            allowCaching: true
        )
        XCTAssertTrue(frame1.result.didBake)
        XCTAssertFalse(frame1.result.didHitCache)
        XCTAssertEqual(cache.bakeCount, 1)
        XCTAssertEqual(ProbePassThroughKernel.count(tag: tag), 1)
        let top1 = sampleFloat16Pixel(frame1.tex, x: 60, y: 20)
        let bot1 = sampleFloat16Pixel(frame1.tex, x: 60, y: 100)
        XCTAssertGreaterThan(top1.r, top1.b + 0.5)
        XCTAssertGreaterThan(bot1.b, bot1.r + 0.5)

        // Frames 2..6: pan & zoom with same contentKey -> 100% cache hit, probe count MUST stay 1
        let viewports = [
            CGRect(x: 10, y: 65, width: 50, height: 50), // top half (red)
            CGRect(x: 10, y: 5, width: 50, height: 50),  // bottom half (blue)
            CGRect(x: 30, y: 70, width: 40, height: 40),
            CGRect(x: 20, y: 10, width: 60, height: 40),
            CGRect(x: 0, y: 0, width: 120, height: 120),
        ]
        for (idx, rect) in viewports.enumerated() {
            let pass = try renderViewport(contentKey: 1, visibleRect: rect, allowCaching: true)
            XCTAssertTrue(pass.result.didHitCache, "Viewport #\(idx) should hit graded cache")
            XCTAssertFalse(pass.result.didBake)
            if idx == 0 {
                let px = sampleFloat16Pixel(pass.tex, x: 25, y: 25)
                XCTAssertGreaterThan(px.r, px.b + 0.5)
            } else if idx == 1 {
                let px = sampleFloat16Pixel(pass.tex, x: 25, y: 25)
                XCTAssertGreaterThan(px.b, px.r + 0.5)
            }
        }
        XCTAssertEqual(cache.hitCount, 5)
        XCTAssertEqual(cache.bakeCount, 1)
        XCTAssertEqual(closureCallCount, 1)
        XCTAssertEqual(ProbePassThroughKernel.count(tag: tag), 1)

        // Content change invalidates cache and re-bakes once
        let frame7 = try renderViewport(
            contentKey: 2,
            visibleRect: CGRect(x: 0, y: 0, width: 120, height: 120),
            allowCaching: true
        )
        XCTAssertTrue(frame7.result.didBake)
        XCTAssertEqual(cache.bakeCount, 2)
        XCTAssertEqual(closureCallCount, 2)
        XCTAssertEqual(ProbePassThroughKernel.count(tag: tag), 2)

        // Interactive drag bypasses caching without baking
        let dragFrame = try renderViewport(
            contentKey: 3,
            visibleRect: CGRect(x: 0, y: 0, width: 120, height: 120),
            allowCaching: false
        )
        XCTAssertFalse(dragFrame.result.didBake)
        XCTAssertFalse(dragFrame.result.didHitCache)
        XCTAssertEqual(cache.bakeCount, 2)
        XCTAssertEqual(closureCallCount, 3)
        XCTAssertEqual(ProbePassThroughKernel.count(tag: tag), 3)
    }

    func testGradedCanvasCacheOverscannedTileForLargeImages() throws {
        let ctx = RenderContext.shared
        let device = try XCTUnwrap(ctx.metalDevice)
        let queue = try XCTUnwrap(ctx.displayCommandQueue)

        let tag = "tile-overscan-\(UUID().uuidString)"
        ProbePassThroughKernel.reset(tag: tag)

        let rawCI = try makeQuadrantCI(width: 400, height: 400)
        // Budget 25,000 px << 160,000 px full image -> forces overscanned visible tile bake
        let cache = GradedCanvasCache(maxFullBakePixels: 25_000, overscanFactor: 0.5)

        func renderTile(visibleRect: CGRect) throws -> (result: GradedCanvasCache.ResolveResult, tex: MTLTexture) {
            let outW = Int(visibleRect.width)
            let outH = Int(visibleRect.height)
            let outTex = try makeSharedTexture(device: device, width: outW, height: outH)
            let cmdBuf = try XCTUnwrap(queue.makeCommandBuffer())

            let resolved = cache.resolve(
                contentKey: 10,
                fullSize: CGSize(width: 400, height: 400),
                visibleImageRect: visibleRect,
                allowCaching: true,
                commandBuffer: cmdBuf,
                context: ctx
            ) {
                (try? ProbePassThroughKernel.apply(
                    withExtent: rawCI.extent,
                    inputs: [rawCI],
                    arguments: ["tag": tag]
                )) ?? rawCI
            }

            let dest = CIRenderDestination(
                width: outW,
                height: outH,
                pixelFormat: .rgba16Float,
                commandBuffer: cmdBuf,
                mtlTextureProvider: { outTex }
            )
            dest.colorSpace = ctx.displayColorSpace
            dest.alphaMode = .premultiplied
            dest.isFlipped = true

            let task = try ctx.displayCIContext.startTask(
                toRender: resolved.image,
                from: visibleRect,
                to: dest,
                at: .zero
            )
            cmdBuf.commit()
            _ = try task.waitUntilCompleted()
            cmdBuf.waitUntilCompleted()
            return (resolved, outTex)
        }

        // Top-left quadrant in CoreImage coordinates (y in 200..<400, x in 0..<200 -> RED)
        let first = try renderTile(visibleRect: CGRect(x: 20, y: 260, width: 100, height: 100))
        XCTAssertTrue(first.result.didBake)
        let bakedRegion = try XCTUnwrap(first.result.cachedRegion)
        XCTAssertLessThan(bakedRegion.width * bakedRegion.height, 400 * 400)
        XCTAssertLessThanOrEqual(Int(bakedRegion.width * bakedRegion.height), 25_000)
        XCTAssertEqual(ProbePassThroughKernel.count(tag: tag), 1)
        let redPx = sampleFloat16Pixel(first.tex, x: 50, y: 50)
        XCTAssertGreaterThan(redPx.r, redPx.b + 0.5)

        // Small pan inside overscan -> hits tile cache without re-running probe
        let smallPan = try renderTile(visibleRect: CGRect(x: 30, y: 250, width: 100, height: 100))
        XCTAssertTrue(smallPan.result.didHitCache)
        XCTAssertEqual(cache.bakeCount, 1)
        XCTAssertEqual(ProbePassThroughKernel.count(tag: tag), 1)

        // Far pan to bottom-right quadrant (y in 0..<200, x in 200..<400 -> YELLOW) -> re-bakes new tile
        let farPan = try renderTile(visibleRect: CGRect(x: 240, y: 40, width: 100, height: 100))
        XCTAssertTrue(farPan.result.didBake)
        XCTAssertEqual(cache.bakeCount, 2)
        XCTAssertEqual(ProbePassThroughKernel.count(tag: tag), 2)
        let yellowPx = sampleFloat16Pixel(farPan.tex, x: 50, y: 50)
        XCTAssertGreaterThan(yellowPx.r, 0.7)
        XCTAssertGreaterThan(yellowPx.g, 0.7)
        XCTAssertLessThan(yellowPx.b, 0.2)
    }

    // MARK: - 4. LensCorrection Exact ROI & Prewarm

    func testLensCorrectionExactROIIsBoundedAndMatchesFullFrame() throws {
        LensCorrectionProcessor.prewarm()

        let fullExtent = CGRect(x: 0, y: 0, width: 4000, height: 3000)
        let fullArea = fullExtent.width * fullExtent.height

        let barrelParams = ResolvedLensParameters(
            focalLengthX: 0.7,
            focalLengthY: 0.7,
            imageXCenter: 0.5,
            imageYCenter: 0.5,
            k1: -0.04,
            k2: 0.01,
            k3: 0.0,
            v1: -0.3,
            v2: 0.05,
            v3: 0.0,
            caRedScale: 1.002, caRedK1: 0, caRedK2: 0,
            caBlueScale: 0.998, caBlueK1: 0, caBlueK2: 0
        )
        let pincushionParams = ResolvedLensParameters(
            focalLengthX: 0.7,
            focalLengthY: 0.7,
            imageXCenter: 0.5,
            imageYCenter: 0.5,
            k1: 0.08,
            k2: 0.0,
            k3: 0.0,
            v1: 0.0,
            v2: 0.0,
            v3: 0.0,
            caRedScale: 1.001, caRedK1: 0, caRedK2: 0,
            caBlueScale: 0.999, caBlueK1: 0, caBlueK2: 0
        )

        for params in [barrelParams, pincushionParams] {
            for tile in [
                CGRect(x: 1800, y: 1300, width: 400, height: 400),
                CGRect(x: 0, y: 0, width: 400, height: 400),
                CGRect(x: 3600, y: 2600, width: 400, height: 400),
            ] {
                let roi = LensCorrectionProcessor.computeInputROI(
                    forOutputRect: tile,
                    fullExtent: fullExtent,
                    parameters: params,
                    distortionAmount: 100.0,
                    removeChromaticAberration: true
                )
                XCTAssertFalse(roi.isEmpty)
                XCTAssertTrue(fullExtent.contains(roi))
                let areaFraction = (roi.width * roi.height) / fullArea
                XCTAssertLessThan(areaFraction, 0.15, "ROI \(roi) for tile \(tile) should be <15% of full extent")
            }
        }

        // Pixel-accuracy check: partial tile render matches cropped full-frame render
        let w = 256
        let h = 256
        let srgb = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let cgCtx = try XCTUnwrap(CGContext(
            data: nil,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: srgb,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        for row in 0..<8 {
            for col in 0..<8 {
                let r = CGFloat((row * 3 + col) % 8) / 7.0
                let g = CGFloat((row + col * 2) % 8) / 7.0
                let b = CGFloat((7 - row + col) % 8) / 7.0
                cgCtx.setFillColor(red: r, green: g, blue: b, alpha: 1.0)
                cgCtx.fill(CGRect(x: col * 32, y: row * 32, width: 32, height: 32))
            }
        }
        let inputCI = CIImage(cgImage: try XCTUnwrap(cgCtx.makeImage()))
        let corrected = LensCorrectionProcessor.apply(
            to: inputCI,
            parameters: barrelParams,
            distortionAmount: 100.0,
            vignettingAmount: 100.0,
            removeChromaticAberration: true
        )

        let fullCG = try XCTUnwrap(RenderContext.shared.makeCGImage(corrected))
        var fullPixels = [UInt8](repeating: 0, count: w * h * 4)
        let fullReadCtx = try XCTUnwrap(CGContext(
            data: &fullPixels,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: srgb,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        fullReadCtx.draw(fullCG, in: CGRect(x: 0, y: 0, width: w, height: h))

        let tiles = [
            CGRect(x: 80, y: 80, width: 96, height: 96),
            CGRect(x: 0, y: 160, width: 96, height: 96),
            CGRect(x: 160, y: 0, width: 96, height: 96),
        ]
        for tile in tiles {
            let tw = Int(tile.width)
            let th = Int(tile.height)
            let tileCG = try XCTUnwrap(RenderContext.shared.makeCGImage(corrected, from: tile))
            var tilePixels = [UInt8](repeating: 0, count: tw * th * 4)
            let tileReadCtx = try XCTUnwrap(CGContext(
                data: &tilePixels,
                width: tw,
                height: th,
                bitsPerComponent: 8,
                bytesPerRow: tw * 4,
                space: srgb,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            tileReadCtx.draw(tileCG, in: CGRect(x: 0, y: 0, width: tw, height: th))

            // In CGContext top-down memory buffer, CoreImage y maps to top-down y = h - (tile.minY + th) + ty
            let topOffset = h - Int(tile.maxY)
            let leftOffset = Int(tile.minX)
            for ty in 0..<th {
                for tx in 0..<tw {
                    let fullIdx = ((topOffset + ty) * w + (leftOffset + tx)) * 4
                    let tileIdx = (ty * tw + tx) * 4
                    for ch in 0..<3 {
                        let diff = abs(Int(fullPixels[fullIdx + ch]) - Int(tilePixels[tileIdx + ch]))
                        XCTAssertLessThanOrEqual(diff, 2, "Tile \(tile) pixel (\(tx),\(ty)) ch \(ch) diverged by \(diff)")
                    }
                }
            }
        }
    }

    // MARK: - 5. Triple-Buffering InFlightFrameGate

    func testInFlightFrameGateSupportsTripleBufferingAndCoalescedRedraw() {
        let gate = InFlightFrameGate(maxInFlightFrames: 3)
        XCTAssertTrue(gate.tryAcquire())
        XCTAssertTrue(gate.tryAcquire())
        XCTAssertTrue(gate.tryAcquire())
        // 4th and 5th requests while full are coalesced into a single pending redraw
        XCTAssertFalse(gate.tryAcquire())
        XCTAssertFalse(gate.tryAcquire())

        XCTAssertTrue(gate.release(), "First release after overflow must request coalesced redraw")
        XCTAssertFalse(gate.release(), "Subsequent releases with no new overflow must stay idle")
        XCTAssertFalse(gate.release(), "Final release must stay idle")
    }

    // MARK: - 6. EditPipeline Single-Flight & ToneCurveLUT Cache

    func testEditPipelineSingleFlightDeduplicatesConcurrentColdBakesAndCachesToneLUT() async throws {
        let dir = try makeTempDir()
        let url = dir.appendingPathComponent("concurrent_bake.png")
        try writePNG(to: url, width: 160, height: 120) { ctx, w, h in
            ctx.setFillColor(red: 0.35, green: 0.55, blue: 0.75, alpha: 1.0)
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        }

        let source = try RawImageSource(url: url)
        let pipeline = EditPipeline(source: source)

        try await withThrowingTaskGroup(of: CGSize.self) { group in
            for _ in 0..<8 {
                group.addTask {
                    let img = try pipeline.render(.default, quality: .preview(maxPixelSize: 120))
                    return img.extent.size
                }
            }
            for try await size in group {
                XCTAssertEqual(size, CGSize(width: 120, height: 90))
            }
        }
        XCTAssertEqual(pipeline.baseTextureBakeAttempts, 1, "Concurrent cold renders must coalesce into 1 bake attempt")
        XCTAssertEqual(pipeline.baseTextureBakeCount, 1)

        // ToneCurveLUT cache verification
        var settings = EditSettings.default
        settings.contrast = 20
        _ = try pipeline.render(settings, quality: .preview(maxPixelSize: 120))
        XCTAssertEqual(pipeline.toneLUTBuildCount, 1)

        settings.exposure = 0.5
        _ = try pipeline.render(settings, quality: .preview(maxPixelSize: 120))
        settings.saturation = 15
        _ = try pipeline.render(settings, quality: .preview(maxPixelSize: 120))
        settings.vibrance = 25
        _ = try pipeline.render(settings, quality: .preview(maxPixelSize: 120))
        settings.vignetteAmount = -20
        _ = try pipeline.render(settings, quality: .preview(maxPixelSize: 120))
        XCTAssertEqual(pipeline.toneLUTBuildCount, 1, "Unrelated sliders must hit cached ToneCurveLUT")

        settings.contrast = 35
        _ = try pipeline.render(settings, quality: .preview(maxPixelSize: 120))
        XCTAssertEqual(pipeline.toneLUTBuildCount, 2, "Changing contrast must rebuild ToneCurveLUT")
    }

    // MARK: - 7. Regression: Portrait Exposure + LensCorrection + GradedCanvasCache Margins Stay Pure Black

    func testPortraitExposureThroughLensAndGradedCacheHasPureBlackMarginsOnWideDrawable() throws {
        let ctx = RenderContext.shared
        let device = try XCTUnwrap(ctx.metalDevice)
        let queue = try XCTUnwrap(ctx.displayCommandQueue)

        let dir = try makeTempDir()
        let url = dir.appendingPathComponent("portrait_edge_streak.png")
        let imgW = 240
        let imgH = 400
        try writePNG(to: url, width: imgW, height: imgH) { cgCtx, w, h in
            cgCtx.setFillColor(red: 0.85, green: 0.55, blue: 0.35, alpha: 1.0)
            cgCtx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        }

        let source = try RawImageSource(url: url)
        let pipeline = EditPipeline(source: source)
        var settings = EditSettings.default
        settings.exposure = 1.5
        settings.texture = 25
        settings.clarity = -25

        let expectedExtent = CGRect(x: 0, y: 0, width: imgW, height: imgH)
        let draggedCI = try pipeline.renderForDisplay(
            settings,
            quality: .preview(maxPixelSize: 400),
            includeCrop: true,
            interactive: true
        )
        XCTAssertFalse(draggedCI.extent.isInfinite)
        XCTAssertEqual(draggedCI.extent, expectedExtent)

        let settledCI = try pipeline.renderForDisplay(
            settings,
            quality: .preview(maxPixelSize: 400),
            includeCrop: true,
            interactive: false
        )
        XCTAssertFalse(settledCI.extent.isInfinite)
        XCTAssertEqual(settledCI.extent, expectedExtent)

        let lensParams = ResolvedLensParameters(
            focalLengthX: 0.7,
            focalLengthY: 0.7,
            imageXCenter: 0.5,
            imageYCenter: 0.5,
            k1: -0.04,
            k2: 0.01,
            k3: 0.0,
            v1: -0.25,
            v2: 0.05,
            v3: 0.0,
            caRedScale: 1.002, caRedK1: 0, caRedK2: 0,
            caBlueScale: 0.998, caBlueK1: 0, caBlueK2: 0
        )
        let lensExposureCI = LensCorrectionProcessor.apply(
            to: draggedCI,
            parameters: lensParams,
            distortionAmount: 100.0,
            vignettingAmount: 100.0,
            removeChromaticAberration: true
        )
        XCTAssertEqual(lensExposureCI.extent, expectedExtent)

        // Wide landscape drawable (800x440) with 20px Fit padding -> portrait occupies x=[280,520], y=[20,420]
        let dw = 800
        let dh = 440
        let drawableBounds = CGRect(x: 0, y: 0, width: dw, height: dh)
        let scale: CGFloat = 1.0
        let tx = (CGFloat(dw) - CGFloat(imgW) * scale) * 0.5
        let ty = (CGFloat(dh) - CGFloat(imgH) * scale) * 0.5
        let fitTransform = CGAffineTransform.identity
            .translatedBy(x: tx, y: ty)
            .scaledBy(x: scale, y: scale)
        let blackBG = CIImage(
            color: CIColor(red: 0, green: 0, blue: 0, alpha: 1, colorSpace: ctx.displayColorSpace) ?? .black
        ).cropped(to: drawableBounds)
        let visibleImageRect = drawableBounds.applying(fitTransform.inverted())

        let cache = GradedCanvasCache()

        func renderAndVerify(
            label: String,
            contentKey: UInt64,
            allowCaching: Bool,
            sourceImage: CIImage,
            useCompositeHelper: Bool
        ) throws -> GradedCanvasCache.ResolveResult {
            let outTex = try makeSharedTexture(device: device, width: dw, height: dh)
            let cmdBuf = try XCTUnwrap(queue.makeCommandBuffer())

            let resolved = cache.resolve(
                contentKey: contentKey,
                fullSize: CGSize(width: imgW, height: imgH),
                visibleImageRect: visibleImageRect,
                allowCaching: allowCaching,
                commandBuffer: cmdBuf,
                context: ctx
            ) {
                sourceImage
            }

            let composed: CIImage
            if useCompositeHelper {
                composed = GradedCanvasCache.composite(
                    resolved.image,
                    photoExtent: expectedExtent,
                    transform: fitTransform,
                    over: blackBG,
                    drawableBounds: drawableBounds
                )
            } else {
                composed = resolved.image
                    .transformed(by: fitTransform)
                    .composited(over: blackBG)
                    .cropped(to: drawableBounds)
            }

            let dest = CIRenderDestination(
                width: dw,
                height: dh,
                pixelFormat: .rgba16Float,
                commandBuffer: cmdBuf,
                mtlTextureProvider: { outTex }
            )
            dest.colorSpace = ctx.displayColorSpace
            dest.alphaMode = .premultiplied
            dest.isFlipped = true

            let task = try ctx.displayCIContext.startTask(
                toRender: composed,
                from: drawableBounds,
                to: dest,
                at: .zero
            )
            cmdBuf.commit()
            _ = try task.waitUntilCompleted()
            cmdBuf.waitUntilCompleted()
            XCTAssertEqual(cmdBuf.status, .completed, "\(label) command buffer failed")

            // Left, right, top, bottom margin points plus all 4 corners (top-down MTLTexture coords)
            let marginPoints: [(Int, Int, String)] = [
                (10, 220, "left-far"),
                (275, 220, "left-near"),
                (525, 220, "right-near"),
                (790, 220, "right-far"),
                (400, 4, "top-far"),
                (400, 16, "top-near"),
                (400, 424, "bottom-near"),
                (400, 436, "bottom-far"),
                (2, 2, "corner-tl"),
                (797, 2, "corner-tr"),
                (2, 437, "corner-bl"),
                (797, 437, "corner-br"),
            ]
            for (mx, my, name) in marginPoints {
                let px = sampleFloat16Pixel(outTex, x: mx, y: my)
                XCTAssertLessThan(abs(px.r), 1e-4, "\(label) \(name) (\(mx),\(my)) R=\(px.r) leaked outside photo")
                XCTAssertLessThan(abs(px.g), 1e-4, "\(label) \(name) (\(mx),\(my)) G=\(px.g) leaked outside photo")
                XCTAssertLessThan(abs(px.b), 1e-4, "\(label) \(name) (\(mx),\(my)) B=\(px.b) leaked outside photo")
            }

            let center = sampleFloat16Pixel(outTex, x: 400, y: 220)
            XCTAssertGreaterThan(center.r, 0.5, "\(label) center photo pixel should reflect Exposure boost")
            return resolved
        }

        // Sub-case 1: Interactive drag (allowCaching: false) + LensCorrection via GradedCanvasCache.composite
        _ = try renderAndVerify(
            label: "drag-lens-composite",
            contentKey: 1,
            allowCaching: false,
            sourceImage: lensExposureCI,
            useCompositeHelper: true
        )

        // Sub-case 2: Interactive drag (allowCaching: false) + LensCorrection WITHOUT downstream positioned crop
        // (proves LensCorrectionCIKernel leaves its 1px CoreImage apron strictly transparent)
        _ = try renderAndVerify(
            label: "drag-lens-direct",
            contentKey: 2,
            allowCaching: false,
            sourceImage: lensExposureCI,
            useCompositeHelper: false
        )

        // Sub-case 3: Static cache bake + hit with LensCorrection via GradedCanvasCache
        let coldBake = try renderAndVerify(
            label: "cached-lens-cold",
            contentKey: 3,
            allowCaching: true,
            sourceImage: lensExposureCI,
            useCompositeHelper: true
        )
        XCTAssertTrue(coldBake.didBake)

        let warmHit = try renderAndVerify(
            label: "cached-lens-warm",
            contentKey: 3,
            allowCaching: true,
            sourceImage: lensExposureCI,
            useCompositeHelper: true
        )
        XCTAssertTrue(warmHit.didHitCache)

        // Sub-case 4: EditPipeline.renderForDisplay (Exposure + Texture + Clarity) through GradedCanvasCache
        _ = try renderAndVerify(
            label: "pipeline-settled-composite",
            contentKey: 4,
            allowCaching: true,
            sourceImage: settledCI,
            useCompositeHelper: true
        )
    }
}
