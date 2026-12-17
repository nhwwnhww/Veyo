import CoreGraphics
import CoreImage
import Foundation

/// High-speed 8-bit grayscale mask painting engine supporting both Fine radial brushes
/// and color/luminance edge-snapping Auto Mask refinement.
public enum MaskBrushEngine {
    public static let maxBrushCanvasLongEdge: Int = 1400

    public static func resolvedMaskDimensions(for nativeSize: CGSize) -> (width: Int, height: Int) {
        let w = max(64.0, nativeSize.width)
        let h = max(64.0, nativeSize.height)
        let longEdge = max(w, h)
        if longEdge <= Double(maxBrushCanvasLongEdge) {
            return (max(64, Int(w.rounded())), max(64, Int(h.rounded())))
        }
        let scale = Double(maxBrushCanvasLongEdge) / longEdge
        return (
            max(64, Int((w * scale).rounded())),
            max(64, Int((h * scale).rounded()))
        )
    }

    public static func createBlankMask(width: Int, height: Int) -> CGImage? {
        let bytes = [UInt8](repeating: 0, count: max(1, width * height))
        return makeCGImage(from: bytes, width: width, height: height)
    }

    public static func loadEditableMaskBytes(
        forKey key: String,
        targetWidth: Int,
        targetHeight: Int,
        baseDirectory: URL? = SidecarStore.storageDirectory
    ) -> [UInt8] {
        let count = max(1, targetWidth * targetHeight)
        var bytes = [UInt8](repeating: 0, count: count)
        guard let existingCI = MaskStore.loadMaskCIImage(forKey: key, in: baseDirectory),
              !existingCI.extent.isEmpty,
              existingCI.extent.width > 0,
              existingCI.extent.height > 0 else {
            return bytes
        }

        var normalized = existingCI
        if normalized.extent.origin != .zero {
            normalized = normalized.transformed(
                by: CGAffineTransform(translationX: -normalized.extent.origin.x, y: -normalized.extent.origin.y)
            )
        }
        let sx = CGFloat(targetWidth) / normalized.extent.width
        let sy = CGFloat(targetHeight) / normalized.extent.height
        let scaled = normalized
            .transformed(by: CGAffineTransform(scaleX: sx, y: sy))
            .cropped(to: CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight))

        bytes.withUnsafeMutableBytes { rawPtr in
            guard let basePtr = rawPtr.baseAddress else { return }
            RenderContext.shared.ciContext.render(
                scaled,
                toBitmap: basePtr,
                rowBytes: targetWidth,
                bounds: CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight),
                format: .R8,
                colorSpace: nil
            )
        }
        return bytes
    }

    /// Renders a lightweight Display P3 RGBA8 guide buffer aligned with the mask bitmap
    /// so Auto Mask edge-snapping runs purely on CPU in microseconds per dab.
    public static func extractGuideRGBABytes(
        from guideImage: CIImage,
        width: Int,
        height: Int
    ) -> [UInt8]? {
        let extent = guideImage.extent
        guard !extent.isEmpty, !extent.isInfinite, width > 0, height > 0 else { return nil }

        var normalized = guideImage
        if extent.origin != .zero {
            normalized = normalized.transformed(
                by: CGAffineTransform(translationX: -extent.origin.x, y: -extent.origin.y)
            )
        }
        let sx = CGFloat(width) / max(1.0, normalized.extent.width)
        let sy = CGFloat(height) / max(1.0, normalized.extent.height)
        let scaled = normalized
            .transformed(by: CGAffineTransform(scaleX: sx, y: sy))
            .cropped(to: CGRect(x: 0, y: 0, width: width, height: height))

        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        RenderContext.shared.histogramCIContext.render(
            scaled,
            toBitmap: &rgba,
            rowBytes: width * 4,
            bounds: CGRect(x: 0, y: 0, width: width, height: height),
            format: .RGBA8,
            colorSpace: RenderContext.shared.displayColorSpace
        )
        return rgba
    }

    /// Paints a continuous stroke segment from `fromNorm` to `toNorm` (top-down `0...1` coordinates).
    public static func paintSegment(
        maskBytes: inout [UInt8],
        width: Int,
        height: Int,
        from fromNorm: CGPoint,
        to toNorm: CGPoint,
        settings: MaskBrushSettings,
        guideRGBA: [UInt8]?
    ) {
        let radiusPx = max(2.0, settings.size * Double(max(width, height)) * 0.5)
        let x0 = Double(fromNorm.x) * Double(width)
        let y0 = Double(fromNorm.y) * Double(height)
        let x1 = Double(toNorm.x) * Double(width)
        let y1 = Double(toNorm.y) * Double(height)

        let dist = hypot(x1 - x0, y1 - y0)
        let spacing = max(1.5, radiusPx * 0.25)
        let steps = max(1, Int(ceil(dist / spacing)))

        for step in 0...steps {
            let t = steps == 0 ? 1.0 : Double(step) / Double(steps)
            let cx = x0 + (x1 - x0) * t
            let cy = y0 + (y1 - y0) * t
            stampDabPixels(
                maskBytes: &maskBytes,
                width: width,
                height: height,
                centerX: cx,
                centerY: cy,
                radiusPx: radiusPx,
                settings: settings,
                guideRGBA: guideRGBA
            )
        }
    }

    /// Paints a single circular dab centered at `(centerX, centerY)` in top-down pixel coordinates.
    private static func stampDabPixels(
        maskBytes: inout [UInt8],
        width: Int,
        height: Int,
        centerX: Double,
        centerY: Double,
        radiusPx: Double,
        settings: MaskBrushSettings,
        guideRGBA: [UInt8]?
    ) {
        let minX = max(0, Int(floor(centerX - radiusPx)))
        let maxX = min(width - 1, Int(ceil(centerX + radiusPx)))
        let minY = max(0, Int(floor(centerY - radiusPx)))
        let maxY = min(height - 1, Int(ceil(centerY + radiusPx)))
        guard minX <= maxX, minY <= maxY else { return }

        let featherFrac = min(1.0, max(0.0, settings.feather / 100.0))
        let innerRadius = radiusPx * (1.0 - featherFrac * 0.92)
        let falloffSpan = max(1e-4, radiusPx - innerRadius)
        let flowAlpha = min(1.0, max(0.05, (settings.flow / 100.0) * 0.55))
        let isAdd = (settings.mode == .add)

        // Optional Auto Mask reference color at brush dab center
        var useAutoMask = false
        var refR = 0.0
        var refG = 0.0
        var refB = 0.0
        var refL = 0.0
        if settings.style == .autoMask, let guideRGBA, guideRGBA.count >= width * height * 4 {
            let sampleX = min(width - 1, max(0, Int(centerX.rounded())))
            let sampleY = min(height - 1, max(0, Int(centerY.rounded())))
            let refOffset = (sampleY * width + sampleX) * 4
            refR = Double(guideRGBA[refOffset]) / 255.0
            refG = Double(guideRGBA[refOffset + 1]) / 255.0
            refB = Double(guideRGBA[refOffset + 2]) / 255.0
            refL = 0.2290 * refR + 0.6917 * refG + 0.0793 * refB
            useAutoMask = true
        }

        let invRadiusSq = 1.0 / max(1.0, radiusPx * radiusPx)
        let colorTolerance = 0.14
        let lumaTolerance = 0.12

        for y in minY...maxY {
            let dy = Double(y) + 0.5 - centerY
            let dySq = dy * dy
            let rowOffset = y * width

            for x in minX...maxX {
                let dx = Double(x) + 0.5 - centerX
                let distSq = dx * dx + dySq
                if distSq * invRadiusSq > 1.0 { continue }

                let dist = sqrt(distSq)
                let radialWeight: Double
                if dist <= innerRadius {
                    radialWeight = 1.0
                } else {
                    let u = min(1.0, max(0.0, (dist - innerRadius) / falloffSpan))
                    // Smoothstep falloff
                    radialWeight = 1.0 - (u * u * (3.0 - 2.0 * u))
                }

                var weight = radialWeight * flowAlpha
                if weight <= 1e-4 { continue }

                if useAutoMask, let guideRGBA {
                    let gOff = (rowOffset + x) * 4
                    let pr = Double(guideRGBA[gOff]) / 255.0
                    let pg = Double(guideRGBA[gOff + 1]) / 255.0
                    let pb = Double(guideRGBA[gOff + 2]) / 255.0
                    let pl = 0.2290 * pr + 0.6917 * pg + 0.0793 * pb

                    let dr = pr - refR
                    let dg = pg - refG
                    let db = pb - refB
                    let colorDist = sqrt(dr * dr + dg * dg + db * db) / 1.7320508
                    let lumaDist = abs(pl - refL)

                    let colorSimilarity = exp(-pow(colorDist / colorTolerance, 2.2))
                    let lumaSimilarity = exp(-pow(lumaDist / lumaTolerance, 2.2))
                    let edgeGate = min(colorSimilarity, lumaSimilarity)
                    if edgeGate < 0.04 { continue }
                    weight *= edgeGate
                }

                let idx = rowOffset + x
                let current = Double(maskBytes[idx])
                let updated: Double
                if isAdd {
                    updated = current + (255.0 - current) * weight
                } else {
                    updated = current * (1.0 - weight)
                }
                maskBytes[idx] = UInt8(min(255.0, max(0.0, updated.rounded())))
            }
        }
    }

    public static func makeCGImage(from bytes: [UInt8], width: Int, height: Int) -> CGImage? {
        guard width > 0, height > 0, bytes.count >= width * height else { return nil }
        let data = Data(bytes)
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 8,
            bytesPerRow: width,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }
}
