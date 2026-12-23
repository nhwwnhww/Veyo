import CoreGraphics
import CoreImage
import CoreText
import Foundation
import ImageIO
import RawCore
import UniformTypeIdentifiers

public enum ExportError: Error, LocalizedError, Sendable {
    case renderFailed
    case destinationCreationFailed(URL)
    case finalizeFailed(URL)

    public var errorDescription: String? {
        switch self {
        case .renderFailed:
            return "Failed to render image for export."
        case .destinationCreationFailed(let url):
            return "Failed to create export destination at \(url.path)."
        case .finalizeFailed(let url):
            return "Failed to write exported image to \(url.path)."
        }
    }
}

public enum ExportScenarioPreset: String, CaseIterable, Identifiable, Sendable {
    case originalHighQuality
    case xiaohongshu
    case instagram
    case socialDirect
    case quickShare
    case custom

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .originalHighQuality: "原图高画质"
        case .xiaohongshu: "小红书 3:4"
        case .instagram: "Instagram 4:5"
        case .socialDirect: "朋友圈高清"
        case .quickShare: "快速分享"
        case .custom: "自定义"
        }
    }

    public var subtitle: String {
        switch self {
        case .originalHighQuality: "原尺寸 · Display P3 · JPEG 95%"
        case .xiaohongshu: "3:4 留白 · 1920px · sRGB · JPEG 92% · 极简白边 EXIF"
        case .instagram: "4:5 留白 · 1800px · sRGB · JPEG 90% · 无定位"
        case .socialDirect: "2560px · sRGB · JPEG 88% · 无定位"
        case .quickShare: "1600px · sRGB · JPEG 78% · 轻量"
        case .custom: "按下方详细参数导出"
        }
    }

    public func apply(to options: inout ExportOptions) {
        switch self {
        case .originalHighQuality:
            options.format = .jpeg
            options.quality = 0.95
            options.colorSpace = .displayP3
            options.longEdge = nil
            options.includeMetadata = true
            options.frameStyle = .none
            options.targetAspectFit = .original
        case .xiaohongshu:
            options.format = .jpeg
            options.quality = 0.92
            options.colorSpace = .sRGB
            options.longEdge = 1920
            options.includeMetadata = false
            options.frameStyle = .minimalWhiteEXIF
            options.showEXIFInFrame = true
            options.targetAspectFit = .xiaohongshu3x4
        case .instagram:
            options.format = .jpeg
            options.quality = 0.90
            options.colorSpace = .sRGB
            options.longEdge = 1800
            options.includeMetadata = false
            options.frameStyle = .none
            options.targetAspectFit = .instagram4x5
        case .socialDirect:
            options.format = .jpeg
            options.quality = 0.88
            options.colorSpace = .sRGB
            options.longEdge = 2560
            options.includeMetadata = false
            options.frameStyle = .none
            options.targetAspectFit = .original
        case .quickShare:
            options.format = .jpeg
            options.quality = 0.78
            options.colorSpace = .sRGB
            options.longEdge = 1600
            options.includeMetadata = false
            options.frameStyle = .none
            options.targetAspectFit = .original
        case .custom:
            break
        }
    }

    public static func detect(from options: ExportOptions) -> ExportScenarioPreset {
        if options.format == .jpeg &&
            abs(options.quality - 0.95) < 0.01 &&
            options.colorSpace == .displayP3 &&
            options.longEdge == nil &&
            options.includeMetadata == true &&
            options.frameStyle == .none &&
            options.targetAspectFit == .original {
            return .originalHighQuality
        }
        if options.format == .jpeg &&
            abs(options.quality - 0.92) < 0.01 &&
            options.colorSpace == .sRGB &&
            options.longEdge == 1920 &&
            options.includeMetadata == false &&
            options.frameStyle == .minimalWhiteEXIF &&
            options.targetAspectFit == .xiaohongshu3x4 {
            return .xiaohongshu
        }
        if options.format == .jpeg &&
            abs(options.quality - 0.90) < 0.01 &&
            options.colorSpace == .sRGB &&
            options.longEdge == 1800 &&
            options.includeMetadata == false &&
            options.frameStyle == .none &&
            options.targetAspectFit == .instagram4x5 {
            return .instagram
        }
        if options.format == .jpeg &&
            abs(options.quality - 0.88) < 0.01 &&
            options.colorSpace == .sRGB &&
            options.longEdge == 2560 &&
            options.includeMetadata == false &&
            options.frameStyle == .none &&
            options.targetAspectFit == .original {
            return .socialDirect
        }
        if options.format == .jpeg &&
            abs(options.quality - 0.78) < 0.01 &&
            options.colorSpace == .sRGB &&
            options.longEdge == 1600 &&
            options.includeMetadata == false &&
            options.frameStyle == .none &&
            options.targetAspectFit == .original {
            return .quickShare
        }
        return .custom
    }
}

public enum Exporter {
    public static func formattedEXIFSpecs(from metadata: PhotoMetadata?) -> String {
        guard let metadata else { return "" }
        var parts: [String] = []
        if let focal = metadata.focalLength, focal > 0 {
            let rounded = (focal * 10).rounded() / 10
            if abs(rounded - rounded.rounded()) < 0.05 {
                parts.append("\(Int(rounded.rounded()))mm")
            } else {
                parts.append(String(format: "%.1fmm", rounded))
            }
        }
        if let f = metadata.fNumber, f > 0 {
            let formatted = abs(f - f.rounded()) < 0.05
                ? String(format: "f/%.0f", f)
                : String(format: "f/%.1f", f)
            parts.append(formatted)
        }
        if let shutter = metadata.shutterSpeedDescription {
            parts.append("\(shutter)s")
        }
        if let iso = metadata.iso, iso > 0 {
            parts.append("ISO \(iso)")
        }
        return parts.joined(separator: "  ·  ")
    }

    public static func estimatedOutputDimensions(
        nativeSize: CGSize,
        crop: CropSettings,
        longEdge: Int?,
        frameStyle: ExportFrameStyle = .none,
        targetAspectFit: ExportAspectFitPreset = .original
    ) -> CGSize {
        guard nativeSize.width > 0, nativeSize.height > 0 else {
            return CGSize(width: 4000, height: 3000)
        }
        let turns = ((crop.quarterTurns % 4) + 4) % 4
        let oriented = (turns % 2 == 1)
            ? CGSize(width: nativeSize.height, height: nativeSize.width)
            : nativeSize
        var w = max(1.0, (oriented.width * max(0.01, crop.rect.width)).rounded())
        var h = max(1.0, (oriented.height * max(0.01, crop.rect.height)).rounded())

        if let targetLong = longEdge, targetLong > 0 {
            let currentLong = max(w, h)
            if currentLong > 0 {
                let scale = CGFloat(targetLong) / currentLong
                if abs(scale - 1.0) > 1e-4 {
                    if w >= h {
                        w = CGFloat(targetLong)
                        h = max(1.0, (h * scale).rounded())
                    } else {
                        h = CGFloat(targetLong)
                        w = max(1.0, (w * scale).rounded())
                    }
                }
            }
        }

        if frameStyle != .none {
            let shortEdge = min(w, h)
            let sideMargin = (shortEdge * frameSideMarginRatio(for: frameStyle)).rounded()
            let bottomBar = (shortEdge * frameBottomBarRatio(for: frameStyle)).rounded()
            w += sideMargin * 2
            h += sideMargin + bottomBar
        }

        if let targetRatio = targetAspectFit.targetAspectRatio {
            let currentRatio = w / max(1.0, h)
            if currentRatio > targetRatio + 1e-3 {
                h = (w / targetRatio).rounded()
            } else if currentRatio < targetRatio - 1e-3 {
                w = (h * targetRatio).rounded()
            }
            if let targetLong = longEdge, targetLong > 0 {
                let finalLong = max(w, h)
                if finalLong > CGFloat(targetLong) {
                    let s = CGFloat(targetLong) / finalLong
                    w = max(1.0, (w * s).rounded())
                    h = max(1.0, (h * s).rounded())
                }
            }
        }

        return CGSize(width: w, height: h)
    }

    public static func estimatedFileSizeBytes(
        outputDimensions: CGSize,
        options: ExportOptions
    ) -> Int64 {
        let pixels = max(1.0, Double(outputDimensions.width * outputDimensions.height))
        let q = min(1.0, max(0.1, options.quality))
        let bytesPerPixel: Double
        switch options.format {
        case .jpeg:
            bytesPerPixel = 0.07 + 0.56 * pow(q, 2.35)
        case .heic:
            bytesPerPixel = 0.045 + 0.30 * pow(q, 2.2)
        case .png:
            bytesPerPixel = 3.2
        case .tiff16:
            bytesPerPixel = 4.6
        }
        let metadataOverhead: Double = options.includeMetadata ? 32_000.0 : 4_000.0
        return Int64((pixels * bytesPerPixel + metadataOverhead).rounded())
    }

    public static func formattedByteCount(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useKB, .useMB, .useGB]
        formatter.countStyle = .file
        formatter.includesUnit = true
        formatter.isAdaptive = true
        return formatter.string(fromByteCount: max(0, bytes))
    }

    public static func export(
        source: RawImageSource,
        settings: EditSettings,
        options: ExportOptions,
        toFolder folder: URL
    ) async throws -> URL {
        try await export(
            source: source,
            pipeline: nil,
            settings: settings,
            options: options,
            toFolder: folder
        )
    }

    public static func export(
        source: RawImageSource,
        pipeline existingPipeline: EditPipeline?,
        settings: EditSettings,
        options: ExportOptions,
        toFolder folder: URL
    ) async throws -> URL {
        try await Task.detached(priority: .userInitiated) {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

            let pipeline = existingPipeline ?? EditPipeline(source: source)
            var image = try pipeline.render(settings, quality: .full)

            if let targetLongEdge = options.longEdge, targetLongEdge > 0 {
                image = resize(image, longEdge: targetLongEdge)
            }

            // Ensure opaque alpha = 1 for clean output across JPEG/HEIC/TIFF/PNG
            image = image.settingAlphaOne(in: image.extent)

            let cgColorSpace = makeCGColorSpace(options.colorSpace)
            let format: CIFormat = switch options.format {
            case .tiff16, .png, .heic: .RGBA16
            case .jpeg: .RGBA8
            }
            let extent = image.extent
            guard !extent.isEmpty,
                  !extent.isInfinite,
                  var cgImage = RenderContext.shared.exportCIContext.createCGImage(
                    image,
                    from: extent,
                    format: format,
                    colorSpace: cgColorSpace
                  ) else {
                throw ExportError.renderFailed
            }

            let trimmedWatermark = options.watermarkText.trimmingCharacters(in: .whitespacesAndNewlines)
            if options.frameStyle != .none || !trimmedWatermark.isEmpty || options.targetAspectFit != .original {
                if let composed = applyFrameWatermarkAndAspectFit(
                    to: cgImage,
                    metadata: source.metadata,
                    options: options,
                    watermarkText: trimmedWatermark,
                    colorSpace: cgColorSpace
                ) {
                    cgImage = composed
                }
            }

            let destinationURL = uniqueDestinationURL(
                sourceURL: source.url,
                options: options,
                folder: folder
            )

            let utType = utTypeIdentifier(for: options.format)
            guard let destination = CGImageDestinationCreateWithURL(
                destinationURL as CFURL,
                utType as CFString,
                1,
                nil
            ) else {
                throw ExportError.destinationCreationFailed(destinationURL)
            }

            var properties: [CFString: Any] = [:]
            if options.includeMetadata {
                properties.merge(readMetadata(from: source.url, width: cgImage.width, height: cgImage.height)) { _, new in new }
            }

            switch options.format {
            case .jpeg, .heic:
                properties[kCGImageDestinationLossyCompressionQuality] = min(1.0, max(0.0, options.quality))
            case .tiff16:
                properties[kCGImagePropertyTIFFDictionary] = {
                    var tiff = (properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any]) ?? [:]
                    tiff[kCGImagePropertyTIFFOrientation] = 1
                    tiff[kCGImagePropertyTIFFCompression] = 5 // LZW lossless
                    return tiff
                }()
            case .png:
                break
            }

            CGImageDestinationAddImage(destination, cgImage, properties as CFDictionary)
            guard CGImageDestinationFinalize(destination) else {
                throw ExportError.finalizeFailed(destinationURL)
            }

            return destinationURL
        }.value
    }

    // MARK: - EXIF Frame, Watermark & Aspect-Fit Compositor (CoreGraphics + CoreText)

    private static func frameSideMarginRatio(for style: ExportFrameStyle) -> CGFloat {
        switch style {
        case .none: return 0.0
        case .minimalWhiteEXIF: return 0.032
        case .darkBarEXIF: return 0.018
        case .polaroidWhite: return 0.042
        }
    }

    private static func frameBottomBarRatio(for style: ExportFrameStyle) -> CGFloat {
        switch style {
        case .none: return 0.0
        case .minimalWhiteEXIF: return 0.115
        case .darkBarEXIF: return 0.105
        case .polaroidWhite: return 0.125
        }
    }

    private static func applyFrameWatermarkAndAspectFit(
        to baseImage: CGImage,
        metadata: PhotoMetadata,
        options: ExportOptions,
        watermarkText: String,
        colorSpace: CGColorSpace
    ) -> CGImage? {
        var working = baseImage
        let isDarkTheme = (options.frameStyle == .darkBarEXIF)

        if options.frameStyle != .none {
            if let framed = renderFrame(
                around: working,
                style: options.frameStyle,
                metadata: metadata,
                showEXIF: options.showEXIFInFrame,
                watermarkText: watermarkText,
                colorSpace: colorSpace
            ) {
                working = framed
            }
        } else if !watermarkText.isEmpty {
            if let watermarked = renderCornerWatermark(
                onto: working,
                text: watermarkText,
                colorSpace: colorSpace
            ) {
                working = watermarked
            }
        }

        if let targetRatio = options.targetAspectFit.targetAspectRatio {
            if let fitted = renderAspectFitCanvas(
                for: working,
                targetAspectRatio: targetRatio,
                isDarkMatte: isDarkTheme,
                maxLongEdge: options.longEdge,
                colorSpace: colorSpace
            ) {
                working = fitted
            }
        }

        return working
    }

    private static func makeBitmapContext(
        width: Int,
        height: Int,
        colorSpace: CGColorSpace
    ) -> CGContext? {
        let safeW = max(1, width)
        let safeH = max(1, height)
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        return CGContext(
            data: nil,
            width: safeW,
            height: safeH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        )
    }

    private static func renderFrame(
        around image: CGImage,
        style: ExportFrameStyle,
        metadata: PhotoMetadata,
        showEXIF: Bool,
        watermarkText: String,
        colorSpace: CGColorSpace
    ) -> CGImage? {
        let imgW = CGFloat(image.width)
        let imgH = CGFloat(image.height)
        let shortEdge = min(imgW, imgH)

        let sideMargin = max(8.0, (shortEdge * frameSideMarginRatio(for: style)).rounded())
        let topMargin = sideMargin
        let bottomBar = max(44.0, (shortEdge * frameBottomBarRatio(for: style)).rounded())

        let canvasW = Int((imgW + sideMargin * 2.0).rounded())
        let canvasH = Int((imgH + topMargin + bottomBar).rounded())

        guard let ctx = makeBitmapContext(width: canvasW, height: canvasH, colorSpace: colorSpace) else {
            return nil
        }

        let isDark = (style == .darkBarEXIF)
        let bgColor: CGColor = isDark
            ? CGColor(colorSpace: colorSpace, components: [0.067, 0.071, 0.078, 1.0]) ?? CGColor(gray: 0.07, alpha: 1.0)
            : CGColor(colorSpace: colorSpace, components: [0.985, 0.985, 0.982, 1.0]) ?? CGColor(gray: 0.985, alpha: 1.0)

        ctx.setFillColor(bgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: canvasW, height: canvasH))

        // CoreGraphics origin is bottom-left, so photo sits above bottomBar
        let photoRect = CGRect(x: sideMargin, y: bottomBar, width: imgW, height: imgH)
        ctx.interpolationQuality = .high
        ctx.draw(image, in: photoRect)

        // Subtle inner hairline around photo
        let hairlineColor = isDark
            ? CGColor(gray: 1.0, alpha: 0.08)
            : CGColor(gray: 0.0, alpha: 0.06)
        ctx.setStrokeColor(hairlineColor)
        ctx.setLineWidth(max(1.0, shortEdge * 0.0008))
        ctx.stroke(photoRect)

        let primaryTextColor: CGColor = isDark
            ? CGColor(gray: 0.95, alpha: 1.0)
            : CGColor(gray: 0.11, alpha: 1.0)
        let secondaryTextColor: CGColor = isDark
            ? CGColor(gray: 0.62, alpha: 1.0)
            : CGColor(gray: 0.44, alpha: 1.0)

        let titleFontSize = max(12.0, min(bottomBar * 0.25, imgW * 0.024))
        let subFontSize = max(10.0, titleFontSize * 0.72)

        if style == .polaroidWhite {
            if !watermarkText.isEmpty {
                let font = CTFontCreateWithName("HelveticaNeue-Medium" as CFString, titleFontSize * 0.92, nil)
                let line = makeCTLine(watermarkText, font: font, color: secondaryTextColor)
                let bounds = CTLineGetBoundsWithOptions(line, [])
                let tx = (CGFloat(canvasW) - bounds.width) * 0.5
                let ty = (bottomBar - bounds.height) * 0.5 - bounds.origin.y
                ctx.textPosition = CGPoint(x: tx, y: ty)
                CTLineDraw(line, ctx)
            }
            return ctx.makeImage()
        }

        // EXIF bar layout (minimalWhiteEXIF / darkBarEXIF)
        let horizontalInset = sideMargin + max(6.0, shortEdge * 0.01)
        let cameraTitle: String = {
            if showEXIF, let cam = metadata.displayCameraName, !cam.isEmpty {
                return cam
            }
            return watermarkText.isEmpty ? "Veyo Photography" : watermarkText
        }()
        let lensSubtitle: String = {
            if showEXIF, let lens = metadata.lensModel?.trimmingCharacters(in: .whitespacesAndNewlines), !lens.isEmpty {
                return lens
            }
            return ""
        }()
        let specsText = showEXIF ? formattedEXIFSpecs(from: metadata) : ""
        let rightSubtitle: String = {
            if !watermarkText.isEmpty && watermarkText != cameraTitle {
                return watermarkText
            }
            return ""
        }()

        let boldFont = CTFontCreateWithName("HelveticaNeue-Bold" as CFString, titleFontSize, nil)
        let regularFont = CTFontCreateWithName("HelveticaNeue" as CFString, subFontSize, nil)
        let specsFont = CTFontCreateWithName("Menlo-Regular" as CFString, titleFontSize * 0.84, nil)

        // Left block: Camera model + optional lens model
        let leftTopLine = makeCTLine(cameraTitle, font: boldFont, color: primaryTextColor)
        let leftTopBounds = CTLineGetBoundsWithOptions(leftTopLine, [])
        if !lensSubtitle.isEmpty {
            let leftSubLine = makeCTLine(lensSubtitle, font: regularFont, color: secondaryTextColor)
            let leftSubBounds = CTLineGetBoundsWithOptions(leftSubLine, [])
            let gap = subFontSize * 0.45
            let totalH = leftTopBounds.height + gap + leftSubBounds.height
            let baseY = (bottomBar - totalH) * 0.5
            ctx.textPosition = CGPoint(x: horizontalInset, y: baseY - leftSubBounds.origin.y)
            CTLineDraw(leftSubLine, ctx)
            ctx.textPosition = CGPoint(x: horizontalInset, y: baseY + leftSubBounds.height + gap - leftTopBounds.origin.y)
            CTLineDraw(leftTopLine, ctx)
        } else {
            let ty = (bottomBar - leftTopBounds.height) * 0.5 - leftTopBounds.origin.y
            ctx.textPosition = CGPoint(x: horizontalInset, y: ty)
            CTLineDraw(leftTopLine, ctx)
        }

        // Right block: EXIF specs + optional custom watermark signature
        let rightEdge = CGFloat(canvasW) - horizontalInset
        if !specsText.isEmpty && !rightSubtitle.isEmpty {
            let rightTopLine = makeCTLine(specsText, font: specsFont, color: primaryTextColor)
            let rightSubLine = makeCTLine(rightSubtitle, font: regularFont, color: secondaryTextColor)
            let topBounds = CTLineGetBoundsWithOptions(rightTopLine, [])
            let subBounds = CTLineGetBoundsWithOptions(rightSubLine, [])
            let gap = subFontSize * 0.45
            let totalH = topBounds.height + gap + subBounds.height
            let baseY = (bottomBar - totalH) * 0.5
            ctx.textPosition = CGPoint(x: max(horizontalInset, rightEdge - subBounds.width), y: baseY - subBounds.origin.y)
            CTLineDraw(rightSubLine, ctx)
            ctx.textPosition = CGPoint(x: max(horizontalInset, rightEdge - topBounds.width), y: baseY + subBounds.height + gap - topBounds.origin.y)
            CTLineDraw(rightTopLine, ctx)
        } else if !specsText.isEmpty {
            let rightLine = makeCTLine(specsText, font: specsFont, color: primaryTextColor)
            let bounds = CTLineGetBoundsWithOptions(rightLine, [])
            let ty = (bottomBar - bounds.height) * 0.5 - bounds.origin.y
            ctx.textPosition = CGPoint(x: max(horizontalInset, rightEdge - bounds.width), y: ty)
            CTLineDraw(rightLine, ctx)
        } else if !rightSubtitle.isEmpty {
            let rightLine = makeCTLine(rightSubtitle, font: regularFont, color: secondaryTextColor)
            let bounds = CTLineGetBoundsWithOptions(rightLine, [])
            let ty = (bottomBar - bounds.height) * 0.5 - bounds.origin.y
            ctx.textPosition = CGPoint(x: max(horizontalInset, rightEdge - bounds.width), y: ty)
            CTLineDraw(rightLine, ctx)
        }

        return ctx.makeImage()
    }

    private static func renderCornerWatermark(
        onto image: CGImage,
        text: String,
        colorSpace: CGColorSpace
    ) -> CGImage? {
        let w = image.width
        let h = image.height
        guard let ctx = makeBitmapContext(width: w, height: h, colorSpace: colorSpace) else {
            return nil
        }

        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))

        let shortEdge = CGFloat(min(w, h))
        let fontSize = max(14.0, min(shortEdge * 0.026, 64.0))
        let font = CTFontCreateWithName("HelveticaNeue-Medium" as CFString, fontSize, nil)
        let textColor = CGColor(gray: 1.0, alpha: 0.78)
        let line = makeCTLine(text, font: font, color: textColor)
        let bounds = CTLineGetBoundsWithOptions(line, [])

        let margin = max(16.0, shortEdge * 0.028)
        let tx = max(margin, CGFloat(w) - margin - bounds.width)
        let ty = margin - bounds.origin.y

        ctx.saveGState()
        ctx.setShadow(
            offset: CGSize(width: 0, height: -max(1.0, fontSize * 0.06)),
            blur: max(3.0, fontSize * 0.18),
            color: CGColor(gray: 0.0, alpha: 0.65)
        )
        ctx.textPosition = CGPoint(x: tx, y: ty)
        CTLineDraw(line, ctx)
        ctx.restoreGState()

        return ctx.makeImage()
    }

    private static func renderAspectFitCanvas(
        for image: CGImage,
        targetAspectRatio: CGFloat,
        isDarkMatte: Bool,
        maxLongEdge: Int?,
        colorSpace: CGColorSpace
    ) -> CGImage? {
        let srcW = CGFloat(image.width)
        let srcH = CGFloat(image.height)
        guard srcW > 0, srcH > 0, targetAspectRatio > 0 else { return image }

        let currentRatio = srcW / srcH
        var canvasW = srcW
        var canvasH = srcH
        if currentRatio > targetAspectRatio + 1e-3 {
            canvasH = (srcW / targetAspectRatio).rounded()
        } else if currentRatio < targetAspectRatio - 1e-3 {
            canvasW = (srcH * targetAspectRatio).rounded()
        } else {
            return image
        }

        var drawW = srcW
        var drawH = srcH
        if let limit = maxLongEdge, limit > 0 {
            let currentLong = max(canvasW, canvasH)
            if currentLong > CGFloat(limit) {
                let s = CGFloat(limit) / currentLong
                canvasW = max(1.0, (canvasW * s).rounded())
                canvasH = max(1.0, (canvasH * s).rounded())
                drawW = max(1.0, (drawW * s).rounded())
                drawH = max(1.0, (drawH * s).rounded())
            }
        }

        guard let ctx = makeBitmapContext(width: Int(canvasW), height: Int(canvasH), colorSpace: colorSpace) else {
            return nil
        }

        let matteColor: CGColor = isDarkMatte
            ? CGColor(colorSpace: colorSpace, components: [0.067, 0.071, 0.078, 1.0]) ?? CGColor(gray: 0.07, alpha: 1.0)
            : CGColor(colorSpace: colorSpace, components: [0.985, 0.985, 0.982, 1.0]) ?? CGColor(gray: 0.985, alpha: 1.0)
        ctx.setFillColor(matteColor)
        ctx.fill(CGRect(x: 0, y: 0, width: canvasW, height: canvasH))

        let drawRect = CGRect(
            x: ((canvasW - drawW) * 0.5).rounded(),
            y: ((canvasH - drawH) * 0.5).rounded(),
            width: drawW,
            height: drawH
        )
        ctx.interpolationQuality = .high
        ctx.draw(image, in: drawRect)
        return ctx.makeImage()
    }

    private static func makeCTLine(_ text: String, font: CTFont, color: CGColor) -> CTLine {
        let attributes: [CFString: Any] = [
            kCTFontAttributeName: font,
            kCTForegroundColorAttributeName: color
        ]
        if let attrString = CFAttributedStringCreate(kCFAllocatorDefault, text as CFString, attributes as CFDictionary) {
            return CTLineCreateWithAttributedString(attrString)
        }
        return CTLineCreateWithAttributedString(NSAttributedString(string: text))
    }

    private static func resize(_ image: CIImage, longEdge: Int) -> CIImage {
        let extent = image.extent
        let currentLong = max(extent.width, extent.height)
        guard currentLong > 0 else { return image }

        let targetLong = CGFloat(longEdge)
        let scale = targetLong / currentLong
        guard abs(scale - 1.0) > 1e-4 else { return image }

        let targetW = extent.width >= extent.height ? targetLong : max(1.0, (extent.width * scale).rounded())
        let targetH = extent.height > extent.width ? targetLong : max(1.0, (extent.height * scale).rounded())
        let sx = targetW / extent.width
        let sy = targetH / extent.height

        let normalized = extent.origin == .zero
            ? image
            : image.transformed(by: CGAffineTransform(translationX: -extent.origin.x, y: -extent.origin.y))

        let scaled: CIImage
        if scale < 1.0, abs(sx - sy) < 1e-3, let lanczos = CIFilter(name: "CILanczosScaleTransform") {
            lanczos.setValue(normalized, forKey: kCIInputImageKey)
            lanczos.setValue(sx, forKey: kCIInputScaleKey)
            lanczos.setValue(1.0, forKey: kCIInputAspectRatioKey)
            scaled = lanczos.outputImage ?? normalized.transformed(by: CGAffineTransform(scaleX: sx, y: sy))
        } else {
            scaled = normalized.transformed(by: CGAffineTransform(scaleX: sx, y: sy))
        }

        return scaled.cropped(to: CGRect(x: 0, y: 0, width: targetW, height: targetH))
    }

    private static func makeCGColorSpace(_ cs: ExportColorSpace) -> CGColorSpace {
        switch cs {
        case .sRGB:
            return CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        case .displayP3:
            return CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
        case .adobeRGB:
            return CGColorSpace(name: CGColorSpace.adobeRGB1998) ?? CGColorSpaceCreateDeviceRGB()
        }
    }

    private static func utTypeIdentifier(for format: ExportFormat) -> String {
        switch format {
        case .jpeg: return UTType.jpeg.identifier
        case .heic: return UTType.heic.identifier
        case .tiff16: return UTType.tiff.identifier
        case .png: return UTType.png.identifier
        }
    }

    private static func fileExtension(for format: ExportFormat) -> String {
        switch format {
        case .jpeg: return "jpg"
        case .heic: return "heic"
        case .tiff16: return "tiff"
        case .png: return "png"
        }
    }

    private static func uniqueDestinationURL(sourceURL: URL, options: ExportOptions, folder: URL) -> URL {
        let stem = sourceURL.deletingPathExtension().lastPathComponent + options.filenameSuffix
        let ext = fileExtension(for: options.format)
        let candidate = folder.appendingPathComponent(stem).appendingPathExtension(ext)
        if !FileManager.default.fileExists(atPath: candidate.path) {
            return candidate
        }
        var index = 1
        while true {
            let numbered = folder.appendingPathComponent("\(stem)-\(index)").appendingPathExtension(ext)
            if !FileManager.default.fileExists(atPath: numbered.path) {
                return numbered
            }
            index += 1
        }
    }

    private static func readMetadata(from url: URL, width: Int, height: Int) -> [CFString: Any] {
        guard let imgSource = CGImageSourceCreateWithURL(url as CFURL, nil),
              let rawProps = CGImageSourceCopyPropertiesAtIndex(imgSource, 0, nil) as? [CFString: Any] else {
            return [:]
        }

        var result: [CFString: Any] = [:]
        for key in [kCGImagePropertyExifDictionary, kCGImagePropertyExifAuxDictionary, kCGImagePropertyGPSDictionary, kCGImagePropertyIPTCDictionary] {
            if let dict = rawProps[key] {
                result[key] = dict
            }
        }
        if var tiff = rawProps[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            tiff[kCGImagePropertyTIFFOrientation] = 1
            result[kCGImagePropertyTIFFDictionary] = tiff
        }
        result[kCGImagePropertyOrientation] = 1
        result[kCGImagePropertyPixelWidth] = width
        result[kCGImagePropertyPixelHeight] = height
        return result
    }
}
