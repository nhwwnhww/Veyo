import CoreGraphics
import CoreImage
import CoreText
import EditEngine
import Foundation
import os

/// Stateless CoreGraphics/CoreText-to-`CIImage` renderer for `T1` text overlays.
/// Reusable by both offline export pipelines and preview compositing without touching
/// `VideoMetalRenderer` or `VideoTimelineExporter`.
public final class TextOverlayRenderer: @unchecked Sendable {
    public static let shared = TextOverlayRenderer()

    private struct CacheKey: Hashable {
        let text: String
        let secondaryText: String?
        let style: TextOverlayStyle
        let canvasWidth: Int
        let canvasHeight: Int
    }

    private struct CacheState {
        var entries: [CacheKey: CIImage] = [:]
        var order: [CacheKey] = []
    }

    private let maxCacheEntries: Int
    private let cacheLock = OSAllocatedUnfairLock(initialState: CacheState())
    private let srgbColorSpace = CGColorSpaceCreateDeviceRGB()

    public init(maxCacheEntries: Int = 64) {
        self.maxCacheEntries = max(4, maxCacheEntries)
    }

    public func clearCache() {
        cacheLock.withLock { state in
            state.entries.removeAll()
            state.order.removeAll()
        }
    }

    public func renderOverlay(
        track: TextOverlayTrackState,
        at timeSeconds: Double,
        renderSize: CGSize
    ) -> CIImage? {
        renderOverlay(
            clips: track.clips,
            at: timeSeconds,
            renderSize: renderSize,
            isTrackVisible: track.isVisible
        )
    }

    public func renderOverlay(
        clips: [TextOverlayClip],
        at timeSeconds: Double,
        renderSize: CGSize,
        isTrackVisible: Bool = true
    ) -> CIImage? {
        guard isTrackVisible,
              timeSeconds.isFinite,
              renderSize.width >= 2,
              renderSize.height >= 2,
              renderSize.width.isFinite,
              renderSize.height.isFinite else {
            return nil
        }

        let activeClips = clips.filter { clip in
            clip.effectiveOpacity(at: timeSeconds) > 0.0001
        }
        guard !activeClips.isEmpty else { return nil }

        let canvasRect = CGRect(origin: .zero, size: renderSize)
        var accumulated: CIImage?

        for clip in activeClips {
            let opacity = clip.effectiveOpacity(at: timeSeconds)
            guard opacity > 0.0001,
                  let sprite = cachedRasterizedSprite(for: clip, renderSize: renderSize) else {
                continue
            }

            let ciCenterX = CGFloat(clip.normalizedX) * renderSize.width
            // Flip top-left SwiftUI normalizedY into bottom-left CoreImage Y coordinate.
            let ciCenterY = CGFloat(1.0 - clip.normalizedY) * renderSize.height
            let scale = CGFloat(clip.scale)
            // Negate degrees so positive rotationDegrees matches SwiftUI clockwise rotation.
            let radians = CGFloat(-clip.rotationDegrees * .pi / 180.0)

            let transform = CGAffineTransform.identity
                .scaledBy(x: scale, y: scale)
                .rotated(by: radians)
                .concatenating(CGAffineTransform(translationX: ciCenterX, y: ciCenterY))

            var transformed = sprite.transformed(by: transform)
            if opacity < 0.9999 {
                transformed = transformed.applyingFilter(
                    "CIColorMatrix",
                    parameters: [
                        "inputAVector": CIVector(x: 0, y: 0, z: 0, w: CGFloat(opacity))
                    ]
                )
            }

            let cropped = transformed.cropped(to: canvasRect)
            guard !cropped.extent.isEmpty else { continue }

            if let existing = accumulated {
                accumulated = cropped.composited(over: existing)
            } else {
                accumulated = cropped
            }
        }

        guard let accumulated else { return nil }
        let clearCanvas = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0))
            .cropped(to: canvasRect)
        return accumulated.composited(over: clearCanvas).cropped(to: canvasRect)
    }

    public func composite(
        over baseImage: CIImage,
        track: TextOverlayTrackState,
        at timeSeconds: Double,
        renderSize: CGSize? = nil
    ) -> CIImage {
        composite(
            over: baseImage,
            clips: track.clips,
            at: timeSeconds,
            renderSize: renderSize,
            isTrackVisible: track.isVisible
        )
    }

    public func composite(
        over baseImage: CIImage,
        clips: [TextOverlayClip],
        at timeSeconds: Double,
        renderSize: CGSize? = nil,
        isTrackVisible: Bool = true
    ) -> CIImage {
        let resolvedSize = renderSize ?? baseImage.extent.size
        guard let overlay = renderOverlay(
            clips: clips,
            at: timeSeconds,
            renderSize: resolvedSize,
            isTrackVisible: isTrackVisible
        ) else {
            return baseImage
        }

        let origin = baseImage.extent.origin
        let alignedOverlay: CIImage
        if origin != .zero && origin.x.isFinite && origin.y.isFinite {
            alignedOverlay = overlay.transformed(by: CGAffineTransform(translationX: origin.x, y: origin.y))
        } else {
            alignedOverlay = overlay
        }

        return alignedOverlay
            .composited(over: baseImage)
            .cropped(to: baseImage.extent)
    }

    // MARK: - Sprite Cache

    private func cachedRasterizedSprite(for clip: TextOverlayClip, renderSize: CGSize) -> CIImage? {
        let trimmedPrimary = clip.text
        let trimmedSecondary = clip.secondaryText?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedSecondary = (trimmedSecondary?.isEmpty == false) ? trimmedSecondary : nil
        if trimmedPrimary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && normalizedSecondary == nil {
            return nil
        }

        let key = CacheKey(
            text: trimmedPrimary,
            secondaryText: normalizedSecondary,
            style: clip.style,
            canvasWidth: max(1, Int(renderSize.width.rounded())),
            canvasHeight: max(1, Int(renderSize.height.rounded()))
        )

        if let hit = cacheLock.withLock({ state -> CIImage? in
            guard let image = state.entries[key] else { return nil }
            if let idx = state.order.firstIndex(of: key) {
                state.order.remove(at: idx)
                state.order.append(key)
            }
            return image
        }) {
            return hit
        }

        guard let rendered = rasterizeSprite(
            primaryText: trimmedPrimary,
            secondaryText: normalizedSecondary,
            style: clip.style,
            renderSize: renderSize
        ) else {
            return nil
        }

        cacheLock.withLock { state in
            state.entries[key] = rendered
            state.order.removeAll { $0 == key }
            state.order.append(key)
            while state.order.count > maxCacheEntries {
                let oldest = state.order.removeFirst()
                state.entries.removeValue(forKey: oldest)
            }
        }

        return rendered
    }

    // MARK: - CoreGraphics / CoreText Rasterization

    private func rasterizeSprite(
        primaryText: String,
        secondaryText: String?,
        style: TextOverlayStyle,
        renderSize: CGSize
    ) -> CIImage? {
        let canvasHeight = Double(renderSize.height)
        let scaleFactor = CGFloat(TextOverlayStyle.scaleFactor(forCanvasHeight: canvasHeight))
        let primaryFontSize = CGFloat(style.resolvedFontSize(forCanvasHeight: canvasHeight))
        let secondaryFontSize = max(8.0, primaryFontSize * 0.72)

        let letterSpacing = CGFloat(style.letterSpacing) * scaleFactor
        let lineSpacing = CGFloat(style.lineSpacing) * scaleFactor
        let strokeWidthPoints = max(0, CGFloat(style.strokeWidth) * scaleFactor)
        let shadowRadius = style.shadowEnabled ? max(0, CGFloat(style.shadowRadius) * scaleFactor) : 0
        let shadowOffsetY = style.shadowEnabled ? -2.0 * scaleFactor : 0
        let shadowOffsetX = CGFloat(0)
        let hasBackground = style.backgroundColorHex != nil && style.backgroundOpacity > 0.001
        let bgPadding = hasBackground ? max(0, CGFloat(style.backgroundPadding) * scaleFactor) : 0
        let bgPaddingX = hasBackground ? bgPadding * 1.4 : 0
        let bgPaddingY = hasBackground ? bgPadding * 0.85 : 0
        let bgCornerRadius = max(0, CGFloat(style.backgroundCornerRadius) * scaleFactor)

        let primaryColor = makeCGColor(hex: style.textColorHex, fallback: TextOverlayRGBA(r: 1, g: 1, b: 1, a: 1))
        let secondaryColor = makeCGColor(
            hex: style.textColorHex,
            fallback: TextOverlayRGBA(r: 1, g: 1, b: 1, a: 1),
            alphaMultiplier: 0.85
        )
        let hasStroke = style.strokeColorHex != nil && strokeWidthPoints > 0.01
        let strokeColor = style.strokeColorHex.map {
            makeCGColor(hex: $0, fallback: TextOverlayRGBA(r: 0, g: 0, b: 0, a: 1))
        }

        let primaryFont = makeCTFont(named: style.fontName, size: primaryFontSize)
        let secondaryFont = makeCTFont(named: style.fontName, size: secondaryFontSize)

        let fillString = makeAttributedString(
            primaryText: primaryText,
            secondaryText: secondaryText,
            primaryFont: primaryFont,
            secondaryFont: secondaryFont,
            primaryColor: primaryColor,
            secondaryColor: secondaryColor,
            alignment: style.alignment,
            letterSpacing: letterSpacing,
            lineSpacing: lineSpacing,
            strokeColor: nil,
            strokeWidthPercent: 0
        )

        let maxTextWidth = max(64.0, renderSize.width * 0.90)
        let framesetter = CTFramesetterCreateWithAttributedString(fillString)
        let constraints = CGSize(width: maxTextWidth, height: CGFloat.greatestFiniteMagnitude)
        let suggested = CTFramesetterSuggestFrameSizeWithConstraints(
            framesetter,
            CFRange(location: 0, length: fillString.length),
            nil,
            constraints,
            nil
        )

        let textWidth = max(2.0, ceil(suggested.width + 2.0))
        let textHeight = max(2.0, ceil(suggested.height + 2.0))

        let strokeMargin = hasStroke ? ceil(strokeWidthPoints * 2.2) : 0
        let shadowMargin = style.shadowEnabled ? ceil(shadowRadius * 2.2 + abs(shadowOffsetY) + 4.0) : 0
        let extraMargin = max(strokeMargin, shadowMargin) + ceil(4.0 * scaleFactor)

        let boxWidth = ceil(textWidth + bgPaddingX * 2.0)
        let boxHeight = ceil(textHeight + bgPaddingY * 2.0)
        let totalWidth = max(4, Int(ceil(boxWidth + extraMargin * 2.0)))
        let totalHeight = max(4, Int(ceil(boxHeight + extraMargin * 2.0)))

        guard let context = CGContext(
            data: nil,
            width: totalWidth,
            height: totalHeight,
            bitsPerComponent: 8,
            bytesPerRow: totalWidth * 4,
            space: srgbColorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }

        context.setAllowsAntialiasing(true)
        context.setShouldAntialias(true)
        context.setAllowsFontSmoothing(true)
        context.setShouldSmoothFonts(true)
        context.clear(CGRect(x: 0, y: 0, width: totalWidth, height: totalHeight))

        let boxRect = CGRect(
            x: (CGFloat(totalWidth) - boxWidth) * 0.5,
            y: (CGFloat(totalHeight) - boxHeight) * 0.5,
            width: boxWidth,
            height: boxHeight
        )

        if hasBackground, let bgHex = style.backgroundColorHex {
            let bgColor = makeCGColor(
                hex: bgHex,
                fallback: TextOverlayRGBA(r: 0.07, g: 0.08, b: 0.09, a: 1),
                alphaMultiplier: style.backgroundOpacity
            )
            let clampedRadius = min(bgCornerRadius, min(boxRect.width, boxRect.height) * 0.5)
            let bgPath = CGPath(
                roundedRect: boxRect,
                cornerWidth: clampedRadius,
                cornerHeight: clampedRadius,
                transform: nil
            )
            context.saveGState()
            context.setFillColor(bgColor)
            context.addPath(bgPath)
            context.fillPath()
            context.restoreGState()
        }

        let textRect = CGRect(
            x: (CGFloat(totalWidth) - textWidth) * 0.5,
            y: (CGFloat(totalHeight) - textHeight) * 0.5,
            width: textWidth,
            height: textHeight
        )
        let textPath = CGPath(rect: textRect, transform: nil)

        if hasStroke, let strokeColor {
            // CoreText stroke width is expressed as a percentage of font point size.
            let strokeWidthPercent = Double((strokeWidthPoints * 2.0 / max(1.0, primaryFontSize)) * 100.0)
            let strokeString = makeAttributedString(
                primaryText: primaryText,
                secondaryText: secondaryText,
                primaryFont: primaryFont,
                secondaryFont: secondaryFont,
                primaryColor: primaryColor,
                secondaryColor: secondaryColor,
                alignment: style.alignment,
                letterSpacing: letterSpacing,
                lineSpacing: lineSpacing,
                strokeColor: strokeColor,
                strokeWidthPercent: strokeWidthPercent
            )
            let strokeFramesetter = CTFramesetterCreateWithAttributedString(strokeString)
            let strokeFrame = CTFramesetterCreateFrame(
                strokeFramesetter,
                CFRange(location: 0, length: strokeString.length),
                textPath,
                nil
            )

            context.saveGState()
            context.setLineJoin(.round)
            context.setLineCap(.round)
            if style.shadowEnabled && style.shadowOpacity > 0.001 {
                let shadowColor = CGColor(colorSpace: srgbColorSpace, components: [0, 0, 0, CGFloat(style.shadowOpacity)])
                context.setShadow(offset: CGSize(width: shadowOffsetX, height: shadowOffsetY), blur: shadowRadius, color: shadowColor)
            }
            CTFrameDraw(strokeFrame, context)
            context.restoreGState()
        }

        let fillFrame = CTFramesetterCreateFrame(
            framesetter,
            CFRange(location: 0, length: fillString.length),
            textPath,
            nil
        )
        context.saveGState()
        if !hasStroke && style.shadowEnabled && style.shadowOpacity > 0.001 {
            let shadowColor = CGColor(colorSpace: srgbColorSpace, components: [0, 0, 0, CGFloat(style.shadowOpacity)])
            context.setShadow(offset: CGSize(width: shadowOffsetX, height: shadowOffsetY), blur: shadowRadius, color: shadowColor)
        }
        CTFrameDraw(fillFrame, context)
        context.restoreGState()

        guard let cgImage = context.makeImage() else { return nil }
        let ciImage = CIImage(cgImage: cgImage)
        // Center extent at (0, 0) so scale & rotation operate around the text center.
        return ciImage.transformed(
            by: CGAffineTransform(
                translationX: -ciImage.extent.width * 0.5,
                y: -ciImage.extent.height * 0.5
            )
        )
    }

    private func makeAttributedString(
        primaryText: String,
        secondaryText: String?,
        primaryFont: CTFont,
        secondaryFont: CTFont,
        primaryColor: CGColor,
        secondaryColor: CGColor,
        alignment: TextOverlayAlignment,
        letterSpacing: CGFloat,
        lineSpacing: CGFloat,
        strokeColor: CGColor?,
        strokeWidthPercent: Double
    ) -> NSAttributedString {
        var ctAlignment: CTTextAlignment
        switch alignment {
        case .leading: ctAlignment = .left
        case .center: ctAlignment = .center
        case .trailing: ctAlignment = .right
        }
        var spacing = lineSpacing
        let paragraphStyle: CTParagraphStyle = withUnsafeBytes(of: &ctAlignment) { alignPtr in
            withUnsafeBytes(of: &spacing) { spacingPtr in
                guard let alignBase = alignPtr.baseAddress,
                      let spacingBase = spacingPtr.baseAddress else {
                    return CTParagraphStyleCreate(nil, 0)
                }
                let paragraphSettings = [
                    CTParagraphStyleSetting(
                        spec: .alignment,
                        valueSize: MemoryLayout<CTTextAlignment>.size,
                        value: alignBase
                    ),
                    CTParagraphStyleSetting(
                        spec: .lineSpacingAdjustment,
                        valueSize: MemoryLayout<CGFloat>.size,
                        value: spacingBase
                    ),
                ]
                return CTParagraphStyleCreate(paragraphSettings, paragraphSettings.count)
            }
        }

        let combined = NSMutableAttributedString()

        if !primaryText.isEmpty {
            var attrs: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(kCTFontAttributeName as String): primaryFont,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): primaryColor,
                NSAttributedString.Key(kCTKernAttributeName as String): letterSpacing,
                NSAttributedString.Key(kCTParagraphStyleAttributeName as String): paragraphStyle,
            ]
            if let strokeColor, strokeWidthPercent > 0 {
                attrs[NSAttributedString.Key(kCTStrokeColorAttributeName as String)] = strokeColor
                attrs[NSAttributedString.Key(kCTStrokeWidthAttributeName as String)] = NSNumber(value: strokeWidthPercent)
            }
            combined.append(NSAttributedString(string: primaryText, attributes: attrs))
        }

        if let secondaryText, !secondaryText.isEmpty {
            if combined.length > 0 {
                var sepAttrs: [NSAttributedString.Key: Any] = [
                    NSAttributedString.Key(kCTFontAttributeName as String): primaryFont,
                    NSAttributedString.Key(kCTParagraphStyleAttributeName as String): paragraphStyle,
                ]
                if let strokeColor, strokeWidthPercent > 0 {
                    sepAttrs[NSAttributedString.Key(kCTStrokeColorAttributeName as String)] = strokeColor
                }
                combined.append(NSAttributedString(string: "\n", attributes: sepAttrs))
            }

            var secAttrs: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(kCTFontAttributeName as String): secondaryFont,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): secondaryColor,
                NSAttributedString.Key(kCTKernAttributeName as String): letterSpacing * 0.6,
                NSAttributedString.Key(kCTParagraphStyleAttributeName as String): paragraphStyle,
            ]
            if let strokeColor, strokeWidthPercent > 0 {
                secAttrs[NSAttributedString.Key(kCTStrokeColorAttributeName as String)] = strokeColor
                secAttrs[NSAttributedString.Key(kCTStrokeWidthAttributeName as String)] = NSNumber(value: strokeWidthPercent * 0.85)
            }
            combined.append(NSAttributedString(string: secondaryText, attributes: secAttrs))
        }

        return combined
    }

    private func makeCTFont(named fontName: String, size: CGFloat) -> CTFont {
        let primary = CTFontCreateWithName(fontName as CFString, size, nil)
        let resolvedName = CTFontCopyPostScriptName(primary) as String
        if !resolvedName.isEmpty {
            return primary
        }
        return CTFontCreateWithName("PingFangSC-Semibold" as CFString, size, nil)
    }

    private func makeCGColor(
        hex: String,
        fallback: TextOverlayRGBA,
        alphaMultiplier: Double = 1.0
    ) -> CGColor {
        let rgba = TextOverlayStyle.parseHexColor(hex) ?? fallback
        let alpha = min(max(rgba.a * alphaMultiplier, 0.0), 1.0)
        return CGColor(
            colorSpace: srgbColorSpace,
            components: [CGFloat(rgba.r), CGFloat(rgba.g), CGFloat(rgba.b), CGFloat(alpha)]
        ) ?? CGColor(gray: 1.0, alpha: CGFloat(alpha))
    }
}
