import CoreGraphics
import CoreImage
import ImageIO
import Metal
import RawCore
import UniformTypeIdentifiers
import XCTest
@testable import EditEngine

final class P1PerformanceTests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("P1PerfTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return dir
    }

    private func writeRedTopBlueBottomPNG(to url: URL, width: Int, height: Int) throws {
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
        // CGContext bottom-left origin: top half = RED, bottom half = BLUE
        ctx.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        ctx.fill(CGRect(x: 0, y: height / 2, width: width, height: height - height / 2))
        ctx.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height / 2))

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

    private func readSRGBPixel(_ image: CIImage, x: Int, yFromTop: Int) throws -> (r: UInt8, g: UInt8, b: UInt8) {
        let extent = image.extent.integral
        let w = Int(extent.width)
        let h = Int(extent.height)
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        let srgb = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        RenderContext.shared.ciContext.render(
            image,
            toBitmap: &pixels,
            rowBytes: w * 4,
            bounds: extent,
            format: .RGBA8,
            colorSpace: srgb
        )
        let idx = (yFromTop * w + x) * 4
        return (pixels[idx], pixels[idx + 1], pixels[idx + 2])
    }

    func testRenderContextSharesRawMetalDeviceAndCommandQueue() throws {
        let rawCtx = RawMetalDeviceContext.shared
        let renderCtx = RenderContext.shared
        let rawDevice = try XCTUnwrap(rawCtx.device)
        let rawQueue = try XCTUnwrap(rawCtx.commandQueue)

        XCTAssertTrue(renderCtx.metalDevice === rawDevice)
        XCTAssertTrue(renderCtx.commandQueue === rawQueue)
        XCTAssertTrue(renderCtx.displayCommandQueue === rawQueue)
    }

    func testEditPipelineEvictsSourceCacheAfterBakeAndSafelyRebuildsAfterEviction() throws {
        let dir = try makeTempDir()
        let url = dir.appendingPathComponent("evict_rebuild.png")
        try writeRedTopBlueBottomPNG(to: url, width: 200, height: 120)

        let source = try RawImageSource(url: url)
        let pipeline = EditPipeline(source: source)

        // 1. Preview bake populates GPU cache and evicts source-side decoded cache
        let preview1 = try pipeline.render(.default, quality: .preview(maxPixelSize: 100))
        XCTAssertEqual(preview1.extent.size, CGSize(width: 100, height: 60))
        XCTAssertTrue(pipeline.hasCachedPreviewBase)
        XCTAssertFalse(pipeline.hasCachedFullBase)
        XCTAssertEqual(pipeline.baseTextureBakeCount, 1)
        XCTAssertGreaterThanOrEqual(source.decodedCacheEvictionCount, 1)

        let p1Top = try readSRGBPixel(preview1, x: 50, yFromTop: 10)
        let p1Bot = try readSRGBPixel(preview1, x: 50, yFromTop: 50)
        XCTAssertGreaterThan(p1Top.r, 230)
        XCTAssertGreaterThan(p1Bot.b, 230)

        // 2. Full bake populates full GPU cache and triggers source full cache eviction
        let full1 = try pipeline.render(.default, quality: .full)
        XCTAssertEqual(full1.extent.size, CGSize(width: 200, height: 120))
        XCTAssertTrue(pipeline.hasCachedFullBase)
        XCTAssertEqual(pipeline.baseTextureBakeCount, 2)
        XCTAssertGreaterThanOrEqual(source.decodedCacheEvictionCount, 2)

        // 3. Evict full cache, keep preview intact, then safely rebuild full on re-access
        pipeline.evictFullResolutionCache()
        XCTAssertFalse(pipeline.hasCachedFullBase)
        XCTAssertTrue(pipeline.hasCachedPreviewBase)

        let full2 = try pipeline.render(.default, quality: .full)
        XCTAssertTrue(pipeline.hasCachedFullBase)
        XCTAssertEqual(pipeline.baseTextureBakeCount, 3)
        let f2Top = try readSRGBPixel(full2, x: 100, yFromTop: 20)
        let f2Bot = try readSRGBPixel(full2, x: 100, yFromTop: 100)
        XCTAssertGreaterThan(f2Top.r, 230)
        XCTAssertGreaterThan(f2Bot.b, 230)

        // 4. Evict all caches, then safely rebuild preview on re-access
        pipeline.evictAllDecodedCaches()
        XCTAssertFalse(pipeline.hasCachedPreviewBase)
        XCTAssertFalse(pipeline.hasCachedFullBase)

        let preview2 = try pipeline.render(.default, quality: .preview(maxPixelSize: 100))
        XCTAssertTrue(pipeline.hasCachedPreviewBase)
        XCTAssertEqual(pipeline.baseTextureBakeCount, 4)
        let p2Top = try readSRGBPixel(preview2, x: 50, yFromTop: 10)
        let p2Bot = try readSRGBPixel(preview2, x: 50, yFromTop: 50)
        XCTAssertGreaterThan(p2Top.r, 230)
        XCTAssertGreaterThan(p2Bot.b, 230)
    }

    func testCatalogStoreLoadThumbnailCachesImmediately() async throws {
        let dir = try makeTempDir()
        let srcURL = dir.appendingPathComponent("thumb_src.png")
        try writeRedTopBlueBottomPNG(to: srcURL, width: 120, height: 80)

        let srgb = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let ctx = try XCTUnwrap(CGContext(
            data: nil,
            width: 120,
            height: 80,
            bitsPerComponent: 8,
            bytesPerRow: 120 * 4,
            space: srgb,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.setFillColor(red: 0.2, green: 0.8, blue: 0.3, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: 120, height: 80))
        let cg = try XCTUnwrap(ctx.makeImage())

        let photoID = UUID()
        try CatalogStore.saveThumbnail(cg, for: photoID, in: dir)

        let loaded = await Task.detached(priority: .userInitiated) {
            CatalogStore.loadThumbnail(for: photoID, in: dir)
        }.value
        let loadedThumb = try XCTUnwrap(loaded)
        XCTAssertEqual(loadedThumb.width, 120)
        XCTAssertEqual(loadedThumb.height, 80)
    }
}
