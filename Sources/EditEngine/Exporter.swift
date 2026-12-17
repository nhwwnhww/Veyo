import CoreGraphics
import CoreImage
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
    case socialDirect
    case quickShare
    case custom

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .originalHighQuality: "原图高画质"
        case .socialDirect: "社交直出"
        case .quickShare: "快速分享"
        case .custom: "自定义"
        }
    }

    public var subtitle: String {
        switch self {
        case .originalHighQuality: "原尺寸 · Display P3 · JPEG 95%"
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
        case .socialDirect:
            options.format = .jpeg
            options.quality = 0.88
            options.colorSpace = .sRGB
            options.longEdge = 2560
            options.includeMetadata = false
        case .quickShare:
            options.format = .jpeg
            options.quality = 0.78
            options.colorSpace = .sRGB
            options.longEdge = 1600
            options.includeMetadata = false
        case .custom:
            break
        }
    }

    public static func detect(from options: ExportOptions) -> ExportScenarioPreset {
        if options.format == .jpeg &&
            abs(options.quality - 0.95) < 0.01 &&
            options.colorSpace == .displayP3 &&
            options.longEdge == nil &&
            options.includeMetadata == true {
            return .originalHighQuality
        }
        if options.format == .jpeg &&
            abs(options.quality - 0.88) < 0.01 &&
            options.colorSpace == .sRGB &&
            options.longEdge == 2560 &&
            options.includeMetadata == false {
            return .socialDirect
        }
        if options.format == .jpeg &&
            abs(options.quality - 0.78) < 0.01 &&
            options.colorSpace == .sRGB &&
            options.longEdge == 1600 &&
            options.includeMetadata == false {
            return .quickShare
        }
        return .custom
    }
}

public enum Exporter {
    public static func estimatedOutputDimensions(
        nativeSize: CGSize,
        crop: CropSettings,
        longEdge: Int?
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
                  let cgImage = RenderContext.shared.exportCIContext.createCGImage(
                    image,
                    from: extent,
                    format: format,
                    colorSpace: cgColorSpace
                  ) else {
                throw ExportError.renderFailed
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
