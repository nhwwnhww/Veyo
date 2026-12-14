import CoreGraphics
import CoreImage
import Foundation
import Metal

/// Non-blocking triple-buffering gate for `MTKView` frame submission.
/// Tracks up to `maxInFlightFrames` concurrent GPU frames and coalesces excess requests
/// into a single follow-up redraw when the next GPU slot completes.
public final class InFlightFrameGate: @unchecked Sendable {
    public let maxInFlightFrames: Int
    private let semaphore: DispatchSemaphore
    private let lock = NSLock()
    private var needsRedrawWhenSlotFrees: Bool = false

    public init(maxInFlightFrames: Int = 3) {
        let count = max(1, maxInFlightFrames)
        self.maxInFlightFrames = count
        self.semaphore = DispatchSemaphore(value: count)
    }

    public func tryAcquire() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if semaphore.wait(timeout: .now()) == .success {
            return true
        }
        needsRedrawWhenSlotFrees = true
        return false
    }

    /// Releases one in-flight frame slot and returns `true` if another draw was requested while full.
    @discardableResult
    public func release() -> Bool {
        lock.lock()
        let shouldRedraw = needsRedrawWhenSlotFrees
        needsRedrawWhenSlotFrees = false
        semaphore.signal()
        lock.unlock()
        return shouldRedraw
    }

    public func resetPendingRedraw() {
        lock.lock()
        needsRedrawWhenSlotFrees = false
        lock.unlock()
    }
}

/// Caches the post-filter graded `CIImage` into a `.private` `.rgba16Float` `MTLTexture`
/// (full image when within pixel budget, or an overscanned visible tile for large images)
/// so pure pan/zoom viewport passes bypass the Core Image grading graph completely.
public final class GradedCanvasCache: @unchecked Sendable {
    public static let defaultMaxFullBakePixels = 8_500_000
    public static let defaultOverscanFactor: CGFloat = 0.5

    public struct ResolveResult {
        public let image: CIImage
        public let didHitCache: Bool
        public let didBake: Bool
        public let cachedRegion: CGRect?
    }

    public let maxFullBakePixels: Int
    public let overscanFactor: CGFloat

    private let lock = NSLock()
    private var cachedContentKey: UInt64?
    private var cachedFullSize: CGSize = .zero
    private var cachedRegion: CGRect = .zero
    private var cachedTexture: MTLTexture?
    private var cachedImage: CIImage?
    private var _hitCount: Int = 0
    private var _bakeCount: Int = 0

    public var hitCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return _hitCount
    }

    public var bakeCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return _bakeCount
    }

    public init(
        maxFullBakePixels: Int = GradedCanvasCache.defaultMaxFullBakePixels,
        overscanFactor: CGFloat = GradedCanvasCache.defaultOverscanFactor
    ) {
        self.maxFullBakePixels = max(1, maxFullBakePixels)
        self.overscanFactor = max(0, overscanFactor)
    }

    public func invalidate() {
        lock.lock()
        cachedContentKey = nil
        cachedFullSize = .zero
        cachedRegion = .zero
        cachedTexture = nil
        cachedImage = nil
        lock.unlock()
    }

    public func resolve(
        contentKey: UInt64,
        fullSize: CGSize,
        visibleImageRect: CGRect,
        allowCaching: Bool,
        commandBuffer: MTLCommandBuffer,
        context: RenderContext = .shared,
        buildGradedImage: () -> CIImage
    ) -> ResolveResult {
        let fullExtent = CGRect(
            x: 0,
            y: 0,
            width: max(1.0, fullSize.width),
            height: max(1.0, fullSize.height)
        )
        let normWidth = max(1.0, ceil(fullExtent.width))
        let normHeight = max(1.0, ceil(fullExtent.height))
        let normExtent = CGRect(x: 0, y: 0, width: normWidth, height: normHeight)

        guard allowCaching else {
            invalidate()
            return ResolveResult(
                image: Self.normalizeAndCrop(buildGradedImage(), to: fullExtent),
                didHitCache: false,
                didBake: false,
                cachedRegion: nil
            )
        }

        let clampedVisible = Self.clampedVisibleRect(visibleImageRect, within: normExtent)
        let paddedVisible = Self.integerExpandedRect(clampedVisible, pad: 2.0, within: normExtent)

        lock.lock()
        if cachedContentKey == contentKey,
           cachedFullSize == normExtent.size,
           cachedTexture != nil,
           let existingImage = cachedImage,
           cachedRegion.contains(paddedVisible) {
            _hitCount += 1
            let region = cachedRegion
            lock.unlock()
            return ResolveResult(
                image: existingImage,
                didHitCache: true,
                didBake: false,
                cachedRegion: region
            )
        }
        lock.unlock()

        let normalized = Self.normalizeAndCrop(buildGradedImage(), to: fullExtent)

        let visiblePixels = Int(paddedVisible.width.rounded()) * Int(paddedVisible.height.rounded())
        guard visiblePixels <= maxFullBakePixels,
              let device = context.metalDevice else {
            return ResolveResult(
                image: normalized,
                didHitCache: false,
                didBake: false,
                cachedRegion: nil
            )
        }

        let bakeRect = Self.computeBakeRect(
            fullExtent: normExtent,
            visibleRect: paddedVisible,
            maxFullBakePixels: maxFullBakePixels,
            overscanFactor: overscanFactor
        )

        let texW = Int(bakeRect.width.rounded())
        let texH = Int(bakeRect.height.rounded())
        guard texW >= 1, texH >= 1 else {
            return ResolveResult(
                image: normalized,
                didHitCache: false,
                didBake: false,
                cachedRegion: nil
            )
        }

        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float,
            width: texW,
            height: texH,
            mipmapped: false
        )
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .private

        guard let texture = device.makeTexture(descriptor: descriptor) else {
            return ResolveResult(
                image: normalized,
                didHitCache: false,
                didBake: false,
                cachedRegion: nil
            )
        }

        let validContentRect = bakeRect.intersection(fullExtent)
        let validLocalRect = CGRect(
            x: max(0.0, validContentRect.minX - bakeRect.minX),
            y: max(0.0, validContentRect.minY - bakeRect.minY),
            width: validContentRect.isNull ? 0.0 : validContentRect.width,
            height: validContentRect.isNull ? 0.0 : validContentRect.height
        )
        guard !validContentRect.isNull, !validLocalRect.isEmpty else {
            return ResolveResult(
                image: normalized,
                didHitCache: false,
                didBake: false,
                cachedRegion: nil
            )
        }

        let shiftedInput: CIImage
        if bakeRect.origin != .zero {
            shiftedInput = normalized.transformed(
                by: CGAffineTransform(translationX: -bakeRect.origin.x, y: -bakeRect.origin.y)
            ).cropped(to: validLocalRect)
        } else {
            shiftedInput = normalized.cropped(to: validLocalRect)
        }

        let renderBounds = CGRect(x: 0, y: 0, width: texW, height: texH)
        context.ciContext.render(
            shiftedInput,
            to: texture,
            commandBuffer: commandBuffer,
            bounds: renderBounds,
            colorSpace: context.workingColorSpace
        )

        guard let rawWrapped = CIImage(mtlTexture: texture, options: [.colorSpace: context.workingColorSpace]) else {
            return ResolveResult(
                image: normalized,
                didHitCache: false,
                didBake: false,
                cachedRegion: nil
            )
        }

        let croppedRawWrapped = rawWrapped.cropped(to: validLocalRect)
        let wrapped: CIImage
        if bakeRect.origin != .zero {
            wrapped = croppedRawWrapped.transformed(
                by: CGAffineTransform(translationX: bakeRect.origin.x, y: bakeRect.origin.y)
            ).cropped(to: validContentRect)
        } else {
            wrapped = croppedRawWrapped.cropped(to: validContentRect)
        }

        lock.lock()
        cachedContentKey = contentKey
        cachedFullSize = normExtent.size
        cachedRegion = bakeRect
        cachedTexture = texture
        cachedImage = wrapped
        _bakeCount += 1
        lock.unlock()

        return ResolveResult(
            image: wrapped,
            didHitCache: false,
            didBake: true,
            cachedRegion: bakeRect
        )
    }

    /// Transforms a photo `CIImage` into drawable pixel space, strictly crops it to the transformed
    /// photo bounds before compositing over `background`, and clips the final result to `drawableBounds`.
    public static func composite(
        _ image: CIImage,
        photoExtent: CGRect,
        transform: CGAffineTransform,
        over background: CIImage,
        drawableBounds: CGRect
    ) -> CIImage {
        let clampedBackground = background.cropped(to: drawableBounds)
        guard !image.extent.isEmpty,
              !image.extent.isInfinite,
              !photoExtent.isEmpty,
              !photoExtent.isInfinite else {
            return clampedBackground
        }
        let transformedPhotoRect = photoExtent.applying(transform)
        let positioned = image
            .cropped(to: photoExtent)
            .transformed(by: transform)
            .cropped(to: transformedPhotoRect)
        return positioned
            .composited(over: clampedBackground)
            .cropped(to: drawableBounds)
    }

    // MARK: - Geometry Helpers

    private static func normalizeAndCrop(_ image: CIImage, to targetExtent: CGRect) -> CIImage {
        let extent = image.extent
        if !extent.isInfinite, !extent.isNull, !extent.isEmpty, extent.origin != .zero {
            return image
                .transformed(by: CGAffineTransform(translationX: -extent.origin.x, y: -extent.origin.y))
                .cropped(to: targetExtent)
        }
        return image.cropped(to: targetExtent)
    }

    private static func clampedVisibleRect(_ rect: CGRect, within fullExtent: CGRect) -> CGRect {
        guard !rect.isNull, !rect.isEmpty, !rect.isInfinite else {
            return fullExtent
        }
        let intersection = rect.intersection(fullExtent)
        if intersection.isNull || intersection.isEmpty {
            return fullExtent
        }
        return intersection
    }

    private static func integerExpandedRect(_ rect: CGRect, pad: CGFloat, within fullExtent: CGRect) -> CGRect {
        let x0 = max(fullExtent.minX, floor(rect.minX - pad))
        let y0 = max(fullExtent.minY, floor(rect.minY - pad))
        let x1 = min(fullExtent.maxX, ceil(rect.maxX + pad))
        let y1 = min(fullExtent.maxY, ceil(rect.maxY + pad))
        return CGRect(
            x: x0,
            y: y0,
            width: max(1.0, x1 - x0),
            height: max(1.0, y1 - y0)
        )
    }

    private static func computeBakeRect(
        fullExtent: CGRect,
        visibleRect: CGRect,
        maxFullBakePixels: Int,
        overscanFactor: CGFloat
    ) -> CGRect {
        let fullPixels = Int(fullExtent.width.rounded()) * Int(fullExtent.height.rounded())
        if fullPixels <= maxFullBakePixels {
            return fullExtent
        }

        let basePadW = visibleRect.width * overscanFactor
        let basePadH = visibleRect.height * overscanFactor
        let budget = Double(maxFullBakePixels)

        func candidateRect(alpha: CGFloat) -> CGRect {
            let pw = basePadW * alpha
            let ph = basePadH * alpha
            let x0 = max(fullExtent.minX, floor(visibleRect.minX - pw))
            let y0 = max(fullExtent.minY, floor(visibleRect.minY - ph))
            let x1 = min(fullExtent.maxX, ceil(visibleRect.maxX + pw))
            let y1 = min(fullExtent.maxY, ceil(visibleRect.maxY + ph))
            return CGRect(
                x: x0,
                y: y0,
                width: max(1.0, x1 - x0),
                height: max(1.0, y1 - y0)
            )
        }

        let fullOverscan = candidateRect(alpha: 1.0)
        if Double(fullOverscan.width * fullOverscan.height) <= budget {
            return fullOverscan
        }

        var lo: CGFloat = 0.0
        var hi: CGFloat = 1.0
        for _ in 0..<16 {
            let mid = 0.5 * (lo + hi)
            let rect = candidateRect(alpha: mid)
            if Double(rect.width * rect.height) <= budget {
                lo = mid
            } else {
                hi = mid
            }
        }
        let best = candidateRect(alpha: lo)
        if Double(best.width * best.height) <= budget {
            return best
        }
        return visibleRect
    }
}
