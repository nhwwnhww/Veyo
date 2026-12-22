import CoreGraphics
import CoreImage
import Foundation
import Vision

// MARK: - Scene Tag & Landscape Optical Metrics

/// Honest on-device photo scene classification tag (shared by Smart Enhance, Develop Metadata, and Smart Photo Filter).
public enum PhotoSceneTag: String, CaseIterable, Equatable, Hashable, Codable, Sendable {
    case portrait
    case groupPortrait
    case closeUp
    case landscape
    case architecture
    case food
    case pet
    case night
    case street
    case scene

    public var label: String {
        switch self {
        case .portrait: "人像"
        case .groupPortrait: "合影"
        case .closeUp: "特写"
        case .landscape: "风景"
        case .architecture: "建筑"
        case .food: "美食"
        case .pet: "宠物"
        case .night: "夜景"
        case .street: "街拍"
        case .scene: "场景"
        }
    }

    public var iconName: String {
        switch self {
        case .portrait: "person.fill"
        case .groupPortrait: "person.2.fill"
        case .closeUp: "camera.macro"
        case .landscape: "mountain.2.fill"
        case .architecture: "building.2.fill"
        case .food: "fork.knife"
        case .pet: "pawprint.fill"
        case .night: "moon.stars.fill"
        case .street: "road.lanes"
        case .scene: "photo.fill"
        }
    }
}

/// Multi-zone optical sharpness, radial shallow-DOF bokeh contrast, and exposure health metrics.
public struct LandscapeQualityMetrics: Equatable, Hashable, Codable, Sendable {
    /// Combined 0...100 scenic sharpness score (top-2 of 5 zones + center).
    public let scenicSharpnessScore: Double
    /// Center region sharpness 0...100.
    public let centerSharpnessScore: Double
    /// Peak sharpness among rule-of-thirds quadrants 0...100 (avoids penalizing empty sky).
    public let peakZoneSharpnessScore: Double
    /// Center-vs-outer-quadrant radial sharpness delta (high values indicate true shallow DOF / close-up bokeh).
    public let bokehContrast: Double
    /// Average grayscale luminance (0...255) for night/low-light detection.
    public let meanLuma: Double
    /// Fraction of pixels near blown-out white (0...1).
    public let highlightClipRatio: Double
    /// Fraction of pixels near crushed black (0...1).
    public let shadowCrushRatio: Double
    /// Overall quality score 0...100 combining sharpness and exposure health.
    public let overallScore: Double

    public init(
        scenicSharpnessScore: Double,
        centerSharpnessScore: Double,
        peakZoneSharpnessScore: Double,
        bokehContrast: Double = 0,
        meanLuma: Double = 128,
        highlightClipRatio: Double,
        shadowCrushRatio: Double,
        overallScore: Double
    ) {
        self.scenicSharpnessScore = scenicSharpnessScore
        self.centerSharpnessScore = centerSharpnessScore
        self.peakZoneSharpnessScore = peakZoneSharpnessScore
        self.bokehContrast = bokehContrast
        self.meanLuma = meanLuma
        self.highlightClipRatio = highlightClipRatio
        self.shadowCrushRatio = shadowCrushRatio
        self.overallScore = overallScore
    }
}

/// Complete on-device scene classification and optical cue analysis result for a single photo.
public struct PhotoSceneAnalysisResult: Equatable, Hashable, Codable, Sendable {
    public let sceneTag: PhotoSceneTag
    public let opticalCues: [String]
    public let metrics: LandscapeQualityMetrics
    public let faceCount: Int

    public init(
        sceneTag: PhotoSceneTag,
        opticalCues: [String],
        metrics: LandscapeQualityMetrics,
        faceCount: Int
    ) {
        self.sceneTag = sceneTag
        self.opticalCues = opticalCues
        self.metrics = metrics
        self.faceCount = faceCount
    }
}

// MARK: - On-Device Scene & Optical Cue Analyzer

/// On-device photo scene & optical cue analyzer powered by Apple Vision
/// (`VNGenerateForegroundInstanceMaskRequest`, `VNGenerateObjectnessBasedSaliencyImageRequest`,
/// `VNClassifyImageRequest`) and radial multi-zone Laplacian/Sobel sharpness analysis.
public struct PhotoSceneAnalyzer: Sendable {
    public init() {}

    /// Analyzes a `CIImage` by rendering a downsampled preview (`maxSide <= 512`) and running Vision + optical analysis.
    /// Pass `faceCount` if faces were already detected to avoid running an extra face detection request.
    /// Set `includeForegroundMask = false` for a fast preliminary pass (skips neural foreground segmentation).
    public func analyze(
        ciImage: CIImage,
        ciContext: CIContext = RenderContext.shared.histogramCIContext,
        faceCount: Int? = nil,
        includeForegroundMask: Bool = true
    ) -> PhotoSceneAnalysisResult? {
        let extent = ciImage.extent
        guard extent.width >= 16, extent.height >= 16 else { return nil }

        let maxSide: CGFloat = 512
        let scale = min(1.0, maxSide / max(extent.width, extent.height))
        let workingImage: CIImage
        if scale < 0.999 {
            workingImage = ciImage.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        } else {
            workingImage = ciImage
        }
        guard let cgImage = ciContext.createCGImage(workingImage, from: workingImage.extent) else {
            return nil
        }
        return analyze(
            cgImage: cgImage,
            faceCount: faceCount,
            includeForegroundMask: includeForegroundMask
        )
    }

    /// Analyzes a `CGImage` directly for honest scene tags, optical cue badges, and multi-zone sharpness metrics.
    /// If `faceCount` is `nil`, performs a lightweight `VNDetectFaceRectanglesRequest` on the same Vision handler.
    /// Set `includeForegroundMask = false` for a fast preliminary pass (ideal for background import pre-tagging).
    public func analyze(
        cgImage: CGImage,
        faceCount: Int? = nil,
        includeForegroundMask: Bool = true
    ) -> PhotoSceneAnalysisResult {
        let metrics = computeLandscapeMetrics(in: cgImage)
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])

        let resolvedFaceCount: Int
        if let faceCount {
            resolvedFaceCount = max(0, faceCount)
        } else {
            let faceReq = VNDetectFaceRectanglesRequest()
            if (try? handler.perform([faceReq])) != nil,
               let faces = faceReq.results {
                resolvedFaceCount = faces.filter { obs in
                    let box = obs.boundingBox
                    return box.width * box.height >= 0.0025
                }.count
            } else {
                resolvedFaceCount = 0
            }
        }

        // Skip heavy scene classification & foreground mask when faces already determine portrait/groupPortrait.
        if resolvedFaceCount >= 1 {
            let (tag, cues) = classifySceneTag(
                observations: [],
                metrics: metrics,
                faceCount: resolvedFaceCount,
                handler: nil
            )
            return PhotoSceneAnalysisResult(
                sceneTag: tag,
                opticalCues: cues,
                metrics: metrics,
                faceCount: resolvedFaceCount
            )
        }

        let classifyReq = VNClassifyImageRequest()
        let observations: [VNClassificationObservation]
        if (try? handler.perform([classifyReq])) != nil {
            observations = classifyReq.results ?? []
        } else {
            observations = []
        }

        let (tag, cues) = classifySceneTag(
            observations: observations,
            metrics: metrics,
            faceCount: 0,
            handler: handler,
            includeForegroundMask: includeForegroundMask
        )
        return PhotoSceneAnalysisResult(
            sceneTag: tag,
            opticalCues: cues,
            metrics: metrics,
            faceCount: 0
        )
    }

    // MARK: - Foreground Subject & Saliency Detection

    private struct ForegroundSubjectSummary: Sendable {
        let instanceCount: Int
        let foregroundCoverage: Double
        let foregroundSpanW: Double
        let foregroundSpanH: Double
        let primarySalientArea: Double
        let primarySalientConfidence: Float

        /// True when Vision's neural foreground mask isolates 1-4 distinct object(s) occupying a clear subject footprint
        /// rather than an empty wide vista or an edge-to-edge wall/scene.
        var isIsolatedForegroundObject: Bool {
            guard instanceCount >= 1 && instanceCount <= 4 else { return false }
            let spansEntireFrame = foregroundSpanW > 0.94 && foregroundSpanH > 0.94 && foregroundCoverage > 0.68
            return foregroundCoverage >= 0.05 && foregroundCoverage <= 0.76 && !spansEntireFrame
        }

        /// True when objectness saliency finds a prominent single focal object.
        var hasProminentSalientObject: Bool {
            primarySalientConfidence >= 0.45 && primarySalientArea >= 0.06 && primarySalientArea <= 0.74
        }
    }

    private func detectForegroundSubject(
        using handler: VNImageRequestHandler,
        includeForegroundMask: Bool = true
    ) -> ForegroundSubjectSummary {
        var instanceCount = 0
        var coverage = 0.0
        var spanW = 0.0
        var spanH = 0.0

        if includeForegroundMask {
            let fgReq = VNGenerateForegroundInstanceMaskRequest()
            if (try? handler.perform([fgReq])) != nil,
               let obs = fgReq.results?.first {
            instanceCount = obs.allInstances.count
            if instanceCount > 0 {
                let maskBuffer = obs.instanceMask
                CVPixelBufferLockBaseAddress(maskBuffer, .readOnly)
                defer { CVPixelBufferUnlockBaseAddress(maskBuffer, .readOnly) }

                let maskW = CVPixelBufferGetWidth(maskBuffer)
                let maskH = CVPixelBufferGetHeight(maskBuffer)
                let bytesPerRow = CVPixelBufferGetBytesPerRow(maskBuffer)
                if maskW > 0, maskH > 0, let base = CVPixelBufferGetBaseAddress(maskBuffer) {
                    let ptr = base.assumingMemoryBound(to: UInt8.self)
                    let stepX = max(1, maskW / 48)
                    let stepY = max(1, maskH / 48)
                    var totalSamples = 0
                    var fgSamples = 0
                    var minX = maskW
                    var maxX = 0
                    var minY = maskH
                    var maxY = 0
                    var y = 0
                    while y < maskH {
                        let rowOffset = y * bytesPerRow
                        var x = 0
                        while x < maskW {
                            totalSamples += 1
                            if ptr[rowOffset + x] != 0 {
                                fgSamples += 1
                                if x < minX { minX = x }
                                if x > maxX { maxX = x }
                                if y < minY { minY = y }
                                if y > maxY { maxY = y }
                            }
                            x += stepX
                        }
                        y += stepY
                    }
                    if totalSamples > 0, fgSamples > 0 {
                        coverage = Double(fgSamples) / Double(totalSamples)
                        spanW = Double(maxX - minX) / Double(maskW)
                        spanH = Double(maxY - minY) / Double(maskH)
                    }
                }
            }
            }
        }

        var maxArea = 0.0
        var bestConf: Float = 0
        let objReq = VNGenerateObjectnessBasedSaliencyImageRequest()
        if (try? handler.perform([objReq])) != nil,
           let objects = objReq.results?.first?.salientObjects {
            for obj in objects {
                let area = Double(obj.boundingBox.width * obj.boundingBox.height)
                if area > maxArea {
                    maxArea = area
                    bestConf = obj.confidence
                }
            }
        }

        return ForegroundSubjectSummary(
            instanceCount: instanceCount,
            foregroundCoverage: coverage,
            foregroundSpanW: spanW,
            foregroundSpanH: spanH,
            primarySalientArea: maxArea,
            primarySalientConfidence: bestConf
        )
    }

    // MARK: - Scene Tag & Optical Cue Classification

    public func classifySceneTag(
        observations: [VNClassificationObservation],
        metrics: LandscapeQualityMetrics,
        faceCount: Int,
        handler: VNImageRequestHandler?,
        includeForegroundMask: Bool = true
    ) -> (tag: PhotoSceneTag, cues: [String]) {
        var cues: [String] = []
        if metrics.bokehContrast >= 20 && metrics.centerSharpnessScore >= 52 {
            cues.append("浅景深")
        }
        if metrics.meanLuma < 56 {
            cues.append("暗光")
        }
        if metrics.highlightClipRatio > 0.14 {
            cues.append("大光比")
        }

        if faceCount >= 2 {
            return (.groupPortrait, Array((["多人同框"] + cues).prefix(2)))
        } else if faceCount == 1 {
            return (.portrait, Array(cues.prefix(2)))
        }

        let foreground = handler.map {
            detectForegroundSubject(using: $0, includeForegroundMask: includeForegroundMask)
        }

        func maxScore(matching keywords: [String]) -> Float {
            var best: Float = 0
            for obs in observations {
                let id = obs.identifier.lowercased()
                if keywords.contains(where: { id.contains($0) }) {
                    if obs.confidence > best { best = obs.confidence }
                }
            }
            return best
        }

        // 1. High-specificity standalone subjects (Pets & Food)
        let petScore = maxScore(matching: [
            "cat", "dog", "puppy", "kitten", "pet", "animal", "bird",
            "horse", "wildlife", "mammal", "fox", "deer", "rabbit"
        ])
        if petScore >= 0.34 {
            return (.pet, Array(cues.prefix(2)))
        }

        let foodScore = maxScore(matching: [
            "food", "dish", "meal", "dessert", "cake", "pastry", "coffee",
            "drink", "beverage", "tea", "wine", "cocktail", "fruit", "salad",
            "sushi", "noodle", "ramen", "pizza", "burger", "bread"
        ])
        if foodScore >= 0.34 {
            return (.food, Array(cues.prefix(2)))
        }

        // 2. Compete Wide-Scene Evidence vs Object/Close-Up Evidence
        let landscapeScore = maxScore(matching: [
            "landscape", "mountain", "hill", "peak", "sky", "cloud", "ocean", "sea",
            "beach", "coast", "lake", "river", "waterfall", "forest", "woodland",
            "meadow", "valley", "desert", "snow", "glacier", "sunset", "sunrise",
            "horizon", "scenery", "vista", "panoramic", "aerial", "nature"
        ])
        let archScore = maxScore(matching: [
            "architecture", "building", "skyscraper", "tower", "bridge", "cathedral",
            "church", "temple", "palace", "castle", "monument", "cityscape", "skyline",
            "urban", "interior", "hall", "museum", "staircase", "room", "plaza", "stadium"
        ])
        let streetScore = maxScore(matching: [
            "street", "road", "crosswalk", "traffic", "alley", "sidewalk", "storefront",
            "highway", "avenue", "downtown", "subway", "station"
        ])
        let nightScore = maxScore(matching: [
            "night", "fireworks", "neon", "star", "moon", "aurora", "milky_way", "nightscape"
        ])
        let wideSceneScore = max(landscapeScore, max(archScore, streetScore))

        // Broad physical-object / close-up labels (intentionally excluding outdoor trees/forest/park/plant)
        let objectLabelScore = maxScore(matching: [
            "macro", "still_life", "close_up", "product", "gadget", "device", "electronics",
            "camera", "lens", "watch", "clock", "jewelry", "ring", "necklace", "bracelet",
            "glasses", "sunglasses", "eyewear", "cup", "mug", "teacup", "bottle", "glass", "vase",
            "ceramic", "pottery", "bowl", "plate", "tableware", "cutlery", "book", "notebook", "pen",
            "toy", "figurine", "doll", "plush", "shoe", "sneaker", "boot", "bag", "handbag", "backpack",
            "wallet", "hat", "cap", "perfume", "cosmetics", "lipstick", "headphone", "earphone",
            "speaker", "microphone", "keyboard", "mouse", "laptop", "phone", "smartphone", "tablet",
            "controller", "guitar", "instrument", "flower", "blossom", "petal", "bouquet", "succulent",
            "cactus", "potted_plant", "insect", "butterfly", "shell", "coin", "key", "tool",
            "lamp", "candle", "sculpture", "statue", "ornament", "craft", "steering_wheel", "wheel"
        ])

        let hasIsolatedFG = foreground?.isIsolatedForegroundObject ?? false
        let fgCoverage = foreground?.foregroundCoverage ?? 0
        let hasSalientObj = foreground?.hasProminentSalientObject ?? false
        let hasTrueRadialBokeh = metrics.centerSharpnessScore >= 56 && metrics.bokehContrast >= 20

        func resolveWideSceneTag() -> PhotoSceneTag {
            if nightScore >= 0.24 || (metrics.meanLuma < 48 && metrics.highlightClipRatio > 0.005) {
                return .night
            }
            let best = max(landscapeScore, max(archScore, streetScore))
            if best < 0.22 {
                return .scene
            }
            if archScore >= landscapeScore && archScore >= streetScore {
                return .architecture
            }
            if streetScore >= landscapeScore && streetScore >= archScore {
                return .street
            }
            return .landscape
        }

        // 3. Strong Wide-Scene Guard: if the frame clearly depicts a wide vista/sky/architecture/street,
        // ONLY allow Close-Up when there is an unmistakable hero foreground object + object label or true radial bokeh.
        if wideSceneScore >= 0.42 {
            let unmistakableForegroundHero = hasIsolatedFG && fgCoverage >= 0.16 && (objectLabelScore >= 0.28 || hasTrueRadialBokeh)
            if !unmistakableForegroundHero {
                return (resolveWideSceneTag(), Array(cues.prefix(2)))
            }
        }

        // 4. Object Close-Up Detection (covers arbitrary physical items via Neural Foreground Mask + Objectness Saliency)
        let isNeuralObjectCloseUp = hasIsolatedFG && wideSceneScore < 0.50 && (
            objectLabelScore >= 0.18 ||
            hasSalientObj ||
            hasTrueRadialBokeh ||
            (fgCoverage >= 0.12 && fgCoverage <= 0.68 && wideSceneScore < 0.34)
        )
        let isExplicitObjectLabel = objectLabelScore >= 0.30 && objectLabelScore >= wideSceneScore
        let isSalientObjectCloseUp = hasSalientObj && wideSceneScore < 0.34 && (foreground?.primarySalientArea ?? 0) >= 0.10
        let isStrongOpticalCloseUp = hasTrueRadialBokeh && metrics.bokehContrast >= 24 && wideSceneScore < 0.36

        if isNeuralObjectCloseUp || isExplicitObjectLabel || isSalientObjectCloseUp || isStrongOpticalCloseUp {
            if hasTrueRadialBokeh && !cues.contains("浅景深") {
                cues.insert("浅景深", at: 0)
            }
            return (.closeUp, Array(cues.prefix(2)))
        }

        // 5. Fallback to Wide Scene / Specific Scene Tag
        return (resolveWideSceneTag(), Array(cues.prefix(2)))
    }

    // MARK: - Landscape Multi-Zone Sharpness & Exposure Health

    public func computeLandscapeMetrics(in cgImage: CGImage) -> LandscapeQualityMetrics {
        let w = Double(cgImage.width)
        let h = Double(cgImage.height)

        // 5 evaluation zones: center + 4 rule-of-thirds quadrants (avoids empty sky dragging down score)
        let centerRect = CGRect(x: w * 0.25, y: h * 0.25, width: w * 0.50, height: h * 0.50)
        let topLeft = CGRect(x: w * 0.08, y: h * 0.10, width: w * 0.38, height: h * 0.36)
        let topRight = CGRect(x: w * 0.54, y: h * 0.10, width: w * 0.38, height: h * 0.36)
        let bottomLeft = CGRect(x: w * 0.08, y: h * 0.52, width: w * 0.38, height: h * 0.38)
        let bottomRight = CGRect(x: w * 0.54, y: h * 0.52, width: w * 0.38, height: h * 0.38)

        let centerScore = computeRegionSharpness(in: cgImage, pixelRect: centerRect)
        let tlScore = computeRegionSharpness(in: cgImage, pixelRect: topLeft)
        let trScore = computeRegionSharpness(in: cgImage, pixelRect: topRight)
        let blScore = computeRegionSharpness(in: cgImage, pixelRect: bottomLeft)
        let brScore = computeRegionSharpness(in: cgImage, pixelRect: bottomRight)
        let quadScores = [tlScore, trScore, blScore, brScore].sorted(by: >)

        let peakQuad = quadScores.first ?? centerScore
        // True radial shallow-DOF bokeh: compare center against the 2nd-sharpest outer corner (not the softest corner),
        // so empty blue sky in the top quadrants never fakes shallow-DOF bokeh on wide landscapes.
        let secondSharpestQuad = quadScores.count >= 2 ? quadScores[1] : centerScore
        let radialBokeh = max(0.0, centerScore - secondSharpestQuad)
        let bottomSoftness = max(0.0, centerScore - max(blScore, brScore))
        let bokehContrast = min(radialBokeh, max(bottomSoftness + 6.0, radialBokeh * 0.75))

        let topTwoAvg = quadScores.count >= 2 ? (quadScores[0] + quadScores[1]) * 0.5 : peakQuad
        let scenicSharpness = min(100.0, max(0.0, centerScore * 0.45 + topTwoAvg * 0.55))

        // Quick downsampled luma histogram for highlight clipping, shadow crushing & mean luma
        let exposure = computeExposureClipRatios(in: cgImage)
        var exposurePenalty = 0.0
        if exposure.highlightClipRatio > 0.12 {
            exposurePenalty += min(22.0, (exposure.highlightClipRatio - 0.12) * 90.0)
        }
        if exposure.shadowCrushRatio > 0.20 {
            exposurePenalty += min(18.0, (exposure.shadowCrushRatio - 0.20) * 65.0)
        }

        let overall = min(100.0, max(0.0, scenicSharpness - exposurePenalty))
        return LandscapeQualityMetrics(
            scenicSharpnessScore: scenicSharpness,
            centerSharpnessScore: centerScore,
            peakZoneSharpnessScore: peakQuad,
            bokehContrast: bokehContrast,
            meanLuma: exposure.meanLuma,
            highlightClipRatio: exposure.highlightClipRatio,
            shadowCrushRatio: exposure.shadowCrushRatio,
            overallScore: overall
        )
    }

    private func computeExposureClipRatios(in cgImage: CGImage) -> (highlightClipRatio: Double, shadowCrushRatio: Double, meanLuma: Double) {
        let evalW = 96
        let evalH = 96
        var gray = [UInt8](repeating: 0, count: evalW * evalH)
        let colorSpace = CGColorSpaceCreateDeviceGray()
        let ok: Bool = gray.withUnsafeMutableBytes { buf in
            guard let base = buf.baseAddress,
                  let ctx = CGContext(
                      data: base,
                      width: evalW,
                      height: evalH,
                      bitsPerComponent: 8,
                      bytesPerRow: evalW,
                      space: colorSpace,
                      bitmapInfo: CGImageAlphaInfo.none.rawValue
                  ) else {
                return false
            }
            ctx.interpolationQuality = .low
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: evalW, height: evalH))
            return true
        }
        guard ok else { return (0, 0, 128) }
        var highCount = 0
        var lowCount = 0
        var sum = 0
        for v in gray {
            sum += Int(v)
            if v >= 250 { highCount += 1 }
            if v <= 6 { lowCount += 1 }
        }
        let total = Double(gray.count)
        return (Double(highCount) / total, Double(lowCount) / total, Double(sum) / total)
    }

    // MARK: - Optical Sharpness (Laplacian Variance + Sobel Gradient)

    public func computeRegionSharpness(in cgImage: CGImage, pixelRect: CGRect) -> Double {
        let clamped = pixelRect.intersection(CGRect(x: 0, y: 0, width: cgImage.width, height: cgImage.height)).integral
        guard clamped.width >= 10, clamped.height >= 10,
              let cropped = cgImage.cropping(to: clamped) else {
            return 0
        }

        let srcW = cropped.width
        let srcH = cropped.height
        let maxEvalSide = 192
        let evalW: Int
        let evalH: Int
        if max(srcW, srcH) > maxEvalSide {
            let scale = Double(maxEvalSide) / Double(max(srcW, srcH))
            evalW = max(12, Int((Double(srcW) * scale).rounded()))
            evalH = max(12, Int((Double(srcH) * scale).rounded()))
        } else {
            evalW = srcW
            evalH = srcH
        }

        var gray = [UInt8](repeating: 0, count: evalW * evalH)
        let colorSpace = CGColorSpaceCreateDeviceGray()
        let rendered: Bool = gray.withUnsafeMutableBytes { buf in
            guard let base = buf.baseAddress,
                  let ctx = CGContext(
                      data: base,
                      width: evalW,
                      height: evalH,
                      bitsPerComponent: 8,
                      bytesPerRow: evalW,
                      space: colorSpace,
                      bitmapInfo: CGImageAlphaInfo.none.rawValue
                  ) else {
                return false
            }
            ctx.interpolationQuality = .high
            ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: evalW, height: evalH))
            return true
        }
        guard rendered else { return 0 }

        var lapSum = 0.0
        var lapSqSum = 0.0
        var gradSum = 0.0
        var lumaSum = 0.0
        var lumaSqSum = 0.0
        var count = 0

        for y in 1..<(evalH - 1) {
            let rowPrev = (y - 1) * evalW
            let rowCurr = y * evalW
            let rowNext = (y + 1) * evalW
            for x in 1..<(evalW - 1) {
                let c = Double(gray[rowCurr + x])
                let u = Double(gray[rowPrev + x])
                let d = Double(gray[rowNext + x])
                let l = Double(gray[rowCurr + x - 1])
                let r = Double(gray[rowCurr + x + 1])

                let lap = (u + d + l + r) - 4.0 * c
                lapSum += lap
                lapSqSum += lap * lap

                let gx = r - l
                let gy = d - u
                gradSum += sqrt(gx * gx + gy * gy)

                lumaSum += c
                lumaSqSum += c * c
                count += 1
            }
        }

        guard count > 0 else { return 0 }
        let n = Double(count)
        let lapMean = lapSum / n
        let lapVariance = max(0.0, lapSqSum / n - lapMean * lapMean)
        let meanGrad = gradSum / n
        let lumaMean = lumaSum / n
        let lumaStd = max(8.0, sqrt(max(0.0, lumaSqSum / n - lumaMean * lumaMean)))

        let normalizedLap = sqrt(lapVariance) / (lumaStd * 0.45 + 6.0)
        let normalizedGrad = meanGrad / (lumaStd * 0.70 + 8.0)

        let combinedMetric = normalizedLap * 0.62 + normalizedGrad * 0.38
        let score = 100.0 * (1.0 - exp(-2.15 * max(0.0, combinedMetric - 0.06)))
        return min(100.0, max(0.0, score))
    }
}
