import CoreGraphics
import CoreVideo
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Vision

// MARK: - Smart Photo Filter Configuration Models

/// Pre-culling scene workflow mode: Portrait-only, Landscape-only, or All (hybrid auto-routing).
public enum PhotoFilterSceneMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case portrait
    case landscape
    case all

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .portrait: "人像筛选"
        case .landscape: "风景筛选"
        case .all: "全部筛选"
        }
    }

    public var shortTitle: String {
        switch self {
        case .portrait: "人像"
        case .landscape: "风景"
        case .all: "全部"
        }
    }

    public var subtitle: String {
        switch self {
        case .portrait: "优先识别人脸与眼部合焦，支持路人忽略、闭眼检测与人物注册"
        case .landscape: "多区域锐度评估（避开天空干扰）+ 手抖模糊与曝光高光检测"
        case .all: "智能识别场景：有人像按人脸合焦判分，无主体人脸按风景锐度判分"
        }
    }

    public var iconName: String {
        switch self {
        case .portrait: "person.crop.rectangle"
        case .landscape: "mountain.2"
        case .all: "square.grid.2x2"
        }
    }
}

/// Three-tier adjustable strictness for smart photo culling.
public enum PhotoFilterIntensity: String, CaseIterable, Identifiable, Codable, Sendable {
    case high
    case medium
    case low

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .high: "高 · 严格"
        case .medium: "中 · 均衡"
        case .low: "低 · 宽松"
        }
    }

    public var shortTitle: String {
        switch self {
        case .high: "高强度"
        case .medium: "中强度"
        case .low: "低强度"
        }
    }

    public func ruleDescription(for mode: PhotoFilterSceneMode) -> String {
        switch mode {
        case .portrait:
            switch self {
            case .high: "画面中所有主体人脸都必须清晰合焦才通过"
            case .medium: "只要有任意 1 张主体人脸清晰合焦即可通过"
            case .low: "只要人物未严重跑焦或剧烈糊片即可勉强通过"
            }
        case .landscape:
            switch self {
            case .high: "风景主体多区域清晰锐利且曝光无严重过曝/死黑"
            case .medium: "主体区域清晰稳定，允许轻微大光比反差"
            case .low: "只要画面未明显手抖模糊即可通过"
            }
        case .all:
            switch self {
            case .high: "人像要求全员合焦；风景要求锐利且曝光健康"
            case .medium: "人像任一主体合焦即过；风景主体清晰即过"
            case .low: "综合宽松保底，仅淘汰明显跑焦或严重糊片"
            }
        }
    }

    public var facePassThreshold: Double {
        switch self {
        case .high: 62.0
        case .medium: 56.0
        case .low: 34.0
        }
    }

    public var landscapePassThreshold: Double {
        switch self {
        case .high: 60.0
        case .medium: 48.0
        case .low: 32.0
        }
    }
}

public struct PhotoFilterOptions: Equatable, Codable, Sendable {
    public var sceneMode: PhotoFilterSceneMode
    public var intensity: PhotoFilterIntensity
    public var ignoreBackgroundFaces: Bool
    public var checkClosedEyes: Bool

    public init(
        sceneMode: PhotoFilterSceneMode = .all,
        intensity: PhotoFilterIntensity = .high,
        ignoreBackgroundFaces: Bool = true,
        checkClosedEyes: Bool = true
    ) {
        self.sceneMode = sceneMode
        self.intensity = intensity
        self.ignoreBackgroundFaces = ignoreBackgroundFaces
        self.checkClosedEyes = checkClosedEyes
    }
}

// MARK: - Face Focus & Identity Registration Models

public struct DetectedFaceFocusResult: Identifiable, Equatable, Sendable {
    public let id: Int
    /// Vision normalized bounding box (origin bottom-left, range 0...1).
    public let normalizedBoundingBox: CGRect
    /// Combined 0...100 focus quality score.
    public let focusScore: Double
    /// Raw optical sharpness score 0...100 (eye-weighted Laplacian + Sobel).
    public let sharpnessScore: Double
    /// Optional Apple Vision capture quality 0...100.
    public let captureQualityScore: Double?
    /// True if eye landmarks indicate eyes are likely closed/blinking.
    public let isEyesClosed: Bool
    /// True if face is tiny relative to frame or primary subject (likely background passerby).
    public let isBackgroundPasserby: Bool
    /// Face bounding box area ratio relative to full image.
    public let areaRatio: Double
    /// High-resolution cropped face JPEG data for Leica-style 1:1 inspection strip.
    public let cropJPEGData: Data?
    /// Archived VNFeaturePrintObservation data for on-device same-person recognition & registration.
    public let featurePrintData: Data?

    public init(
        id: Int,
        normalizedBoundingBox: CGRect,
        focusScore: Double,
        sharpnessScore: Double,
        captureQualityScore: Double?,
        isEyesClosed: Bool,
        isBackgroundPasserby: Bool,
        areaRatio: Double,
        cropJPEGData: Data?,
        featurePrintData: Data? = nil
    ) {
        self.id = id
        self.normalizedBoundingBox = normalizedBoundingBox
        self.focusScore = focusScore
        self.sharpnessScore = sharpnessScore
        self.captureQualityScore = captureQualityScore
        self.isEyesClosed = isEyesClosed
        self.isBackgroundPasserby = isBackgroundPasserby
        self.areaRatio = areaRatio
        self.cropJPEGData = cropJPEGData
        self.featurePrintData = featurePrintData
    }

    /// Evaluates whether this single face passes under the active options.
    public func passes(under options: PhotoFilterOptions) -> Bool {
        if options.checkClosedEyes && isEyesClosed && options.intensity != .low {
            return false
        }
        return focusScore >= options.intensity.facePassThreshold
    }

    /// Converts Vision bottom-left normalized rect to SwiftUI top-left rect within an image display rect.
    public func displayRect(in imageRect: CGRect) -> CGRect {
        let x = imageRect.minX + normalizedBoundingBox.minX * imageRect.width
        let y = imageRect.minY + (1.0 - normalizedBoundingBox.maxY) * imageRect.height
        let w = normalizedBoundingBox.width * imageRect.width
        let h = normalizedBoundingBox.height * imageRect.height
        return CGRect(x: x, y: y, width: w, height: h)
    }
}

/// User-registered person profile for batch face recognition & filtering.
public struct RegisteredPersonProfile: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var name: String
    public var avatarJPEGData: Data
    public var featurePrints: [Data]
    public var createdAt: Date

    public init(
        id: UUID = UUID(),
        name: String,
        avatarJPEGData: Data,
        featurePrints: [Data],
        createdAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.avatarJPEGData = avatarJPEGData
        self.featurePrints = featurePrints
        self.createdAt = createdAt
    }
}

public struct FaceMatchResult: Equatable, Sendable {
    public let personID: UUID
    public let personName: String
    public let distance: Float

    public init(personID: UUID, personName: String, distance: Float) {
        self.personID = personID
        self.personName = personName
        self.distance = distance
    }
}

/// On-device face similarity matcher powered by Apple Vision VNFeaturePrintObservation.
public enum FaceIdentityMatcher {
    /// Default Euclidean feature-print distance threshold for same-person matching.
    public static let defaultMatchThreshold: Float = 0.64

    public static func computeDistance(between dataA: Data, and dataB: Data) -> Float? {
        guard let obsA = try? NSKeyedUnarchiver.unarchivedObject(ofClass: VNFeaturePrintObservation.self, from: dataA),
              let obsB = try? NSKeyedUnarchiver.unarchivedObject(ofClass: VNFeaturePrintObservation.self, from: dataB) else {
            return nil
        }
        var distance: Float = .greatestFiniteMagnitude
        do {
            try obsA.computeDistance(&distance, to: obsB)
            return distance
        } catch {
            return nil
        }
    }

    public static func bestMatch(
        for face: DetectedFaceFocusResult,
        in profiles: [RegisteredPersonProfile],
        threshold: Float = defaultMatchThreshold
    ) -> FaceMatchResult? {
        guard let targetData = face.featurePrintData, !profiles.isEmpty,
              let targetObs = try? NSKeyedUnarchiver.unarchivedObject(ofClass: VNFeaturePrintObservation.self, from: targetData) else {
            return nil
        }

        var bestProfile: RegisteredPersonProfile?
        var bestDistance: Float = threshold

        for profile in profiles {
            for sampleData in profile.featurePrints {
                guard let sampleObs = try? NSKeyedUnarchiver.unarchivedObject(ofClass: VNFeaturePrintObservation.self, from: sampleData) else {
                    continue
                }
                var dist: Float = .greatestFiniteMagnitude
                if (try? targetObs.computeDistance(&dist, to: sampleObs)) != nil, dist < bestDistance {
                    bestDistance = dist
                    bestProfile = profile
                }
            }
        }

        guard let matched = bestProfile else { return nil }
        return FaceMatchResult(personID: matched.id, personName: matched.name, distance: bestDistance)
    }

    /// Counts how many analyzed photos contain a face matching the given registered person profile.
    public static func matchingPhotoIDs(
        for profile: RegisteredPersonProfile,
        in results: [PhotoFocusAnalysisResult],
        threshold: Float = defaultMatchThreshold
    ) -> Set<UUID> {
        var matched: Set<UUID> = []
        for result in results {
            for face in result.faces {
                if let match = bestMatch(for: face, in: [profile], threshold: threshold),
                   match.personID == profile.id {
                    matched.insert(result.assetID)
                    break
                }
            }
        }
        return matched
    }

    /// Counts how many analyzed photos contain a face closely matching a given reference face.
    /// Useful for previewing how many photos will match before registering a new person profile.
    public static func countSimilarFaces(
        to referenceFace: DetectedFaceFocusResult,
        in results: [PhotoFocusAnalysisResult],
        threshold: Float = defaultMatchThreshold
    ) -> Int {
        guard let refData = referenceFace.featurePrintData,
              let refObs = try? NSKeyedUnarchiver.unarchivedObject(ofClass: VNFeaturePrintObservation.self, from: refData) else {
            return 0
        }
        var matches = 0
        for result in results {
            for face in result.faces {
                guard let candData = face.featurePrintData,
                      let candObs = try? NSKeyedUnarchiver.unarchivedObject(ofClass: VNFeaturePrintObservation.self, from: candData) else {
                    continue
                }
                var dist: Float = .greatestFiniteMagnitude
                if (try? refObs.computeDistance(&dist, to: candObs)) != nil, dist < threshold {
                    matches += 1
                    break // count at most once per photo
                }
            }
        }
        return matches
    }
}

// MARK: - Culling Decision & Photo Focus Analysis Result

public enum PhotoEvaluatedCategory: String, Equatable, Sendable {
    case portrait
    case landscape

    public var label: String {
        switch self {
        case .portrait: "人像"
        case .landscape: "风景"
        }
    }
}

public struct PhotoFilterDecision: Equatable, Sendable {
    public let passed: Bool
    public let reason: String
    public let headlineScore: Double
    public let evaluatedCategory: PhotoEvaluatedCategory
    public let sceneTag: PhotoSceneTag
    public let secondaryTags: [String]
    public let evaluatedFaceCount: Int
    public let sharpFaceCount: Int
    public let closedEyeCount: Int
    public let ignoredBackgroundCount: Int

    public init(
        passed: Bool,
        reason: String,
        headlineScore: Double,
        evaluatedCategory: PhotoEvaluatedCategory = .landscape,
        sceneTag: PhotoSceneTag = .scene,
        secondaryTags: [String] = [],
        evaluatedFaceCount: Int,
        sharpFaceCount: Int,
        closedEyeCount: Int,
        ignoredBackgroundCount: Int
    ) {
        self.passed = passed
        self.reason = reason
        self.headlineScore = headlineScore
        self.evaluatedCategory = evaluatedCategory
        self.sceneTag = sceneTag
        self.secondaryTags = secondaryTags
        self.evaluatedFaceCount = evaluatedFaceCount
        self.sharpFaceCount = sharpFaceCount
        self.closedEyeCount = closedEyeCount
        self.ignoredBackgroundCount = ignoredBackgroundCount
    }
}

public struct PhotoFocusAnalysisResult: Equatable, Sendable {
    public let assetID: UUID
    public let hasHumanSubject: Bool
    public let faces: [DetectedFaceFocusResult]
    public let globalSharpnessScore: Double
    public let landscapeMetrics: LandscapeQualityMetrics
    public let detectedSceneTag: PhotoSceneTag
    public let secondaryTags: [String]

    public init(
        assetID: UUID,
        hasHumanSubject: Bool,
        faces: [DetectedFaceFocusResult],
        globalSharpnessScore: Double,
        landscapeMetrics: LandscapeQualityMetrics? = nil,
        detectedSceneTag: PhotoSceneTag = .scene,
        secondaryTags: [String] = []
    ) {
        self.assetID = assetID
        self.hasHumanSubject = hasHumanSubject
        self.faces = faces
        self.globalSharpnessScore = globalSharpnessScore
        self.landscapeMetrics = landscapeMetrics ?? LandscapeQualityMetrics(
            scenicSharpnessScore: globalSharpnessScore,
            centerSharpnessScore: globalSharpnessScore,
            peakZoneSharpnessScore: globalSharpnessScore,
            highlightClipRatio: 0,
            shadowCrushRatio: 0,
            overallScore: globalSharpnessScore
        )
        self.detectedSceneTag = detectedSceneTag
        self.secondaryTags = secondaryTags
    }

    /// Converts this full culling analysis into a `PhotoSceneAnalysisResult` for the shared Develop/Library cache.
    public var sceneAnalysisResult: PhotoSceneAnalysisResult {
        PhotoSceneAnalysisResult(
            sceneTag: detectedSceneTag,
            opticalCues: secondaryTags,
            metrics: landscapeMetrics,
            faceCount: faces.filter { !$0.isBackgroundPasserby }.count
        )
    }

    public func isPortraitPhoto(ignoreBackgroundFaces: Bool) -> Bool {
        if !activeFaces(ignoreBackgroundFaces: ignoreBackgroundFaces).isEmpty {
            return true
        }
        return hasHumanSubject
    }

    public func activeFaces(ignoreBackgroundFaces: Bool) -> [DetectedFaceFocusResult] {
        if ignoreBackgroundFaces {
            let primary = faces.filter { !$0.isBackgroundPasserby }
            if primary.isEmpty && !faces.isEmpty {
                return [faces[0]]
            }
            return primary
        }
        return faces
    }

    public func evaluate(with options: PhotoFilterOptions) -> PhotoFilterDecision {
        switch options.sceneMode {
        case .portrait:
            return evaluatePortrait(with: options)
        case .landscape:
            return evaluateLandscape(with: options)
        case .all:
            let subjectFaces = activeFaces(ignoreBackgroundFaces: options.ignoreBackgroundFaces)
            if !subjectFaces.isEmpty {
                return evaluatePortrait(with: options)
            } else {
                return evaluateLandscape(with: options)
            }
        }
    }

    private func evaluatePortrait(with options: PhotoFilterOptions) -> PhotoFilterDecision {
        let active = activeFaces(ignoreBackgroundFaces: options.ignoreBackgroundFaces)
        let ignoredCount = max(0, faces.count - active.count)

        if !active.isEmpty {
            let passingFaces = active.filter { $0.passes(under: options) }
            let closedCount = active.filter(\.isEyesClosed).count
            let minScore = active.map(\.focusScore).min() ?? 0
            let maxScore = active.map(\.focusScore).max() ?? 0
            let avgScore = active.map(\.focusScore).reduce(0, +) / Double(active.count)
            let portraitTag: PhotoSceneTag = active.count >= 2 ? .groupPortrait : .portrait

            switch options.intensity {
            case .high:
                let allPassed = passingFaces.count == active.count
                let reason: String
                if allPassed {
                    reason = "全员合焦 (\(passingFaces.count)/\(active.count) 张人脸清晰)"
                } else if options.checkClosedEyes && closedCount > 0 {
                    reason = "检测到 \(closedCount) 人闭眼，未通过高强度筛选"
                } else {
                    reason = "仅 \(passingFaces.count)/\(active.count) 张人脸合焦（跑焦未过）"
                }
                return PhotoFilterDecision(
                    passed: allPassed,
                    reason: reason,
                    headlineScore: minScore,
                    evaluatedCategory: .portrait,
                    sceneTag: portraitTag,
                    secondaryTags: secondaryTags,
                    evaluatedFaceCount: active.count,
                    sharpFaceCount: passingFaces.count,
                    closedEyeCount: closedCount,
                    ignoredBackgroundCount: ignoredCount
                )

            case .medium:
                let anyPassed = !passingFaces.isEmpty
                let reason: String
                if anyPassed {
                    reason = "主脸合焦 (\(passingFaces.count)/\(active.count) 张人脸清晰)"
                } else if options.checkClosedEyes && closedCount == active.count {
                    reason = "检测到人物闭眼，建议复核"
                } else {
                    reason = "人脸跑焦 · 最高清晰度 \(Int(maxScore.rounded())) 分"
                }
                return PhotoFilterDecision(
                    passed: anyPassed,
                    reason: reason,
                    headlineScore: maxScore,
                    evaluatedCategory: .portrait,
                    sceneTag: portraitTag,
                    secondaryTags: secondaryTags,
                    evaluatedFaceCount: active.count,
                    sharpFaceCount: passingFaces.count,
                    closedEyeCount: closedCount,
                    ignoredBackgroundCount: ignoredCount
                )

            case .low:
                let bestSignal = max(maxScore, globalSharpnessScore)
                let passed = bestSignal >= options.intensity.facePassThreshold
                let reason = passed
                    ? "人像清晰度可用 (\(Int(bestSignal.rounded())) 分)"
                    : "严重跑焦或手抖模糊 (\(Int(bestSignal.rounded())) 分)"
                return PhotoFilterDecision(
                    passed: passed,
                    reason: reason,
                    headlineScore: avgScore > 0 ? max(avgScore, bestSignal) : bestSignal,
                    evaluatedCategory: .portrait,
                    sceneTag: portraitTag,
                    secondaryTags: secondaryTags,
                    evaluatedFaceCount: active.count,
                    sharpFaceCount: passingFaces.count,
                    closedEyeCount: closedCount,
                    ignoredBackgroundCount: ignoredCount
                )
            }
        }

        // No face detected -> use real detected scene tag
        let fallbackTag: PhotoSceneTag = (detectedSceneTag == .portrait || detectedSceneTag == .groupPortrait) ? .scene : detectedSceneTag
        let passed = globalSharpnessScore >= options.intensity.landscapePassThreshold
        let subjectPrefix = hasHumanSubject ? "背影/远景" : fallbackTag.label
        let reason = passed
            ? "\(subjectPrefix) · 主体合焦 (\(Int(globalSharpnessScore.rounded())) 分)"
            : "\(subjectPrefix) · 画面跑焦偏糊 (\(Int(globalSharpnessScore.rounded())) 分)"
        return PhotoFilterDecision(
            passed: passed,
            reason: reason,
            headlineScore: globalSharpnessScore,
            evaluatedCategory: .landscape,
            sceneTag: fallbackTag,
            secondaryTags: secondaryTags,
            evaluatedFaceCount: 0,
            sharpFaceCount: 0,
            closedEyeCount: 0,
            ignoredBackgroundCount: 0
        )
    }

    private func evaluateLandscape(with options: PhotoFilterOptions) -> PhotoFilterDecision {
        let m = landscapeMetrics
        let threshold = options.intensity.landscapePassThreshold
        let nonPortraitTag: PhotoSceneTag = (detectedSceneTag == .portrait || detectedSceneTag == .groupPortrait) ? .scene : detectedSceneTag
        let tagLabel = nonPortraitTag.label
        let effectiveSharpness = nonPortraitTag == .closeUp
            ? max(m.scenicSharpnessScore, m.centerSharpnessScore * 0.72 + m.peakZoneSharpnessScore * 0.28)
            : m.scenicSharpnessScore

        switch options.intensity {
        case .high:
            let severelyBlown = m.highlightClipRatio > 0.22
            let severelyCrushed = nonPortraitTag == .night ? (m.shadowCrushRatio > 0.55) : (m.shadowCrushRatio > 0.30)
            let sharpEnough = effectiveSharpness >= threshold && m.overallScore >= (threshold - 4.0)
            let passed = sharpEnough && !severelyBlown && !severelyCrushed
            let reason: String
            if passed {
                reason = "\(tagLabel)主体锐利清晰 · \(Int(effectiveSharpness.rounded())) 分"
            } else if !sharpEnough {
                reason = "\(tagLabel)主体偏糊/跑焦 (\(Int(effectiveSharpness.rounded())) 分)"
            } else if severelyBlown {
                reason = "高光大面积过曝 (\(Int((m.highlightClipRatio * 100).rounded()))%)"
            } else {
                reason = "暗部大面积欠曝死黑 (\(Int((m.shadowCrushRatio * 100).rounded()))%)"
            }
            return PhotoFilterDecision(
                passed: passed,
                reason: reason,
                headlineScore: nonPortraitTag == .closeUp ? max(m.overallScore, effectiveSharpness) : m.overallScore,
                evaluatedCategory: .landscape,
                sceneTag: nonPortraitTag,
                secondaryTags: secondaryTags,
                evaluatedFaceCount: 0,
                sharpFaceCount: 0,
                closedEyeCount: 0,
                ignoredBackgroundCount: 0
            )

        case .medium:
            let passed = effectiveSharpness >= threshold
            let reason = passed
                ? "\(tagLabel)合焦清晰 · 锐度 \(Int(effectiveSharpness.rounded())) 分"
                : "\(tagLabel)画面跑焦偏软 (\(Int(effectiveSharpness.rounded())) 分)"
            return PhotoFilterDecision(
                passed: passed,
                reason: reason,
                headlineScore: effectiveSharpness,
                evaluatedCategory: .landscape,
                sceneTag: nonPortraitTag,
                secondaryTags: secondaryTags,
                evaluatedFaceCount: 0,
                sharpFaceCount: 0,
                closedEyeCount: 0,
                ignoredBackgroundCount: 0
            )

        case .low:
            let bestScore = max(effectiveSharpness, m.peakZoneSharpnessScore)
            let passed = bestScore >= threshold
            let reason = passed
                ? "\(tagLabel)清晰度可用 (\(Int(bestScore.rounded())) 分)"
                : "严重手抖或明显失焦 (\(Int(bestScore.rounded())) 分)"
            return PhotoFilterDecision(
                passed: passed,
                reason: reason,
                headlineScore: bestScore,
                evaluatedCategory: .landscape,
                sceneTag: nonPortraitTag,
                secondaryTags: secondaryTags,
                evaluatedFaceCount: 0,
                sharpFaceCount: 0,
                closedEyeCount: 0,
                ignoredBackgroundCount: 0
            )
        }
    }
}

// MARK: - On-Device Focus & Culling Engine

/// High-precision on-device Vision + Optical Sharpness photo culling engine.
/// Reuses `PhotoSceneAnalyzer` for multi-zone sharpness, radial bokeh, and honest scene tags.
public struct PhotoFocusCullingEngine: Sendable {
    private let sceneAnalyzer = PhotoSceneAnalyzer()

    public init() {}

    public func analyze(cgImage: CGImage, assetID: UUID) -> PhotoFocusAnalysisResult {
        autoreleasepool {
            let width = cgImage.width
            let height = cgImage.height
            guard width >= 16, height >= 16 else {
                return PhotoFocusAnalysisResult(
                    assetID: assetID,
                    hasHumanSubject: false,
                    faces: [],
                    globalSharpnessScore: 0
                )
            }

            let handler = VNImageRequestHandler(cgImage: cgImage, orientation: .up, options: [:])
            let landmarksReq = VNDetectFaceLandmarksRequest()
            let qualityReq = VNDetectFaceCaptureQualityRequest()
            let classifyReq = VNClassifyImageRequest()

            do {
                try handler.perform([landmarksReq, qualityReq, classifyReq])
            } catch {
                let rectReq = VNDetectFaceRectanglesRequest()
                try? handler.perform([rectReq, classifyReq])
            }

            let landmarkFaces = (landmarksReq.results ?? [])
                .filter { $0.boundingBox.width > 0.002 && $0.boundingBox.height > 0.002 }
                .sorted { ($0.boundingBox.width * $0.boundingBox.height) > ($1.boundingBox.width * $1.boundingBox.height) }

            let qualityFaces = qualityReq.results ?? []
            let classifications = (classifyReq.results ?? []).filter { $0.confidence >= 0.20 }

            let landscapeMetrics = sceneAnalyzer.computeLandscapeMetrics(in: cgImage)
            let globalSharpness = landscapeMetrics.scenicSharpnessScore

            if landmarkFaces.isEmpty {
                let humanReq = VNDetectHumanRectanglesRequest()
                humanReq.upperBodyOnly = false
                try? handler.perform([humanReq])
                let hasHuman = (humanReq.results ?? []).contains { $0.confidence >= 0.55 }
                let sceneClassification = sceneAnalyzer.classifySceneTag(
                    observations: classifications,
                    metrics: landscapeMetrics,
                    faceCount: 0,
                    handler: handler,
                    includeForegroundMask: true
                )
                return PhotoFocusAnalysisResult(
                    assetID: assetID,
                    hasHumanSubject: hasHuman,
                    faces: [],
                    globalSharpnessScore: globalSharpness,
                    landscapeMetrics: landscapeMetrics,
                    detectedSceneTag: sceneClassification.tag,
                    secondaryTags: sceneClassification.cues
                )
            }

            let topFaces = Array(landmarkFaces.prefix(10))
            let largestArea = Double(topFaces[0].boundingBox.width * topFaces[0].boundingBox.height)
            var faceResults: [DetectedFaceFocusResult] = []
            faceResults.reserveCapacity(topFaces.count)

            for (index, face) in topFaces.enumerated() {
                let box = face.boundingBox
                let areaRatio = Double(box.width * box.height)
                let isPasserby = (areaRatio < 0.0045) || (topFaces.count > 1 && areaRatio < largestArea * 0.20)

                let matchedQuality: Double? = bestMatchingQuality(for: box, in: qualityFaces).map { Double($0) * 100.0 }
                let faceSharpness = computeFaceSharpness(in: cgImage, face: face)
                let eyesClosed = detectClosedEyes(face: face)

                let combinedScore: Double
                if let q = matchedQuality {
                    combinedScore = min(100.0, max(0.0, faceSharpness * 0.78 + q * 0.22))
                } else {
                    combinedScore = faceSharpness
                }

                let cropResult = makeFaceCropAndFeaturePrint(from: cgImage, normalizedBox: box, maxSide: 260)

                faceResults.append(DetectedFaceFocusResult(
                    id: index + 1,
                    normalizedBoundingBox: box,
                    focusScore: combinedScore,
                    sharpnessScore: faceSharpness,
                    captureQualityScore: matchedQuality,
                    isEyesClosed: eyesClosed,
                    isBackgroundPasserby: isPasserby,
                    areaRatio: areaRatio,
                    cropJPEGData: cropResult.jpegData,
                    featurePrintData: cropResult.featurePrintData
                ))
            }

            let nonPasserbyCount = faceResults.filter { !$0.isBackgroundPasserby }.count
            let sceneClassification = sceneAnalyzer.classifySceneTag(
                observations: classifications,
                metrics: landscapeMetrics,
                faceCount: max(1, nonPasserbyCount),
                handler: nil,
                includeForegroundMask: false
            )

            return PhotoFocusAnalysisResult(
                assetID: assetID,
                hasHumanSubject: true,
                faces: faceResults,
                globalSharpnessScore: globalSharpness,
                landscapeMetrics: landscapeMetrics,
                detectedSceneTag: sceneClassification.tag,
                secondaryTags: sceneClassification.cues
            )
        }
    }

    // MARK: - Eye-Weighted Face Sharpness

    private func computeFaceSharpness(in cgImage: CGImage, face: VNFaceObservation) -> Double {
        let box = face.boundingBox
        let faceRect = pixelRect(forNormalizedVisionRect: box, imageWidth: cgImage.width, imageHeight: cgImage.height)
        let wholeFaceScore = sceneAnalyzer.computeRegionSharpness(in: cgImage, pixelRect: faceRect)

        var eyeScores: [Double] = []
        if let leftEye = face.landmarks?.leftEye,
           let rect = landmarkPixelRect(leftEye, inFaceBox: box, imageWidth: cgImage.width, imageHeight: cgImage.height) {
            eyeScores.append(sceneAnalyzer.computeRegionSharpness(in: cgImage, pixelRect: rect))
        }
        if let rightEye = face.landmarks?.rightEye,
           let rect = landmarkPixelRect(rightEye, inFaceBox: box, imageWidth: cgImage.width, imageHeight: cgImage.height) {
            eyeScores.append(sceneAnalyzer.computeRegionSharpness(in: cgImage, pixelRect: rect))
        }

        if !eyeScores.isEmpty {
            let bestEye = eyeScores.max() ?? wholeFaceScore
            let avgEye = eyeScores.reduce(0, +) / Double(eyeScores.count)
            let eyeComponent = bestEye * 0.65 + avgEye * 0.35
            return min(100.0, max(0.0, eyeComponent * 0.60 + wholeFaceScore * 0.40))
        }
        return wholeFaceScore
    }

    // MARK: - Closed-Eye Detection (Eye Aspect Ratio)

    private func detectClosedEyes(face: VNFaceObservation) -> Bool {
        guard let landmarks = face.landmarks else { return false }
        let leftEAR = eyeAspectRatio(for: landmarks.leftEye)
        let rightEAR = eyeAspectRatio(for: landmarks.rightEye)

        switch (leftEAR, rightEAR) {
        case let (l?, r?):
            return (l < 0.16 && r < 0.16) || ((l + r) * 0.5 < 0.145)
        case let (l?, nil):
            return l < 0.14
        case let (nil, r?):
            return r < 0.14
        case (nil, nil):
            return false
        }
    }

    private func eyeAspectRatio(for region: VNFaceLandmarkRegion2D?) -> Double? {
        guard let region, region.pointCount >= 4 else { return nil }
        let pts = region.normalizedPoints
        var minX = CGFloat.greatestFiniteMagnitude
        var maxX = -CGFloat.greatestFiniteMagnitude
        var minY = CGFloat.greatestFiniteMagnitude
        var maxY = -CGFloat.greatestFiniteMagnitude
        for p in pts {
            if p.x < minX { minX = p.x }
            if p.x > maxX { maxX = p.x }
            if p.y < minY { minY = p.y }
            if p.y > maxY { maxY = p.y }
        }
        let width = Double(maxX - minX)
        let height = Double(maxY - minY)
        guard width > 0.01 else { return nil }
        return height / width
    }

    // MARK: - Leica-Style 1:1 Face Crop + Vision FeaturePrint Embedding

    private func makeFaceCropAndFeaturePrint(
        from cgImage: CGImage,
        normalizedBox: CGRect,
        maxSide: Int
    ) -> (jpegData: Data?, featurePrintData: Data?) {
        let imgW = CGFloat(cgImage.width)
        let imgH = CGFloat(cgImage.height)
        let rawRect = pixelRect(forNormalizedVisionRect: normalizedBox, imageWidth: cgImage.width, imageHeight: cgImage.height)

        // 1. Tighter face crop for Vision FeaturePrint so background clothing doesn't dilute identity matching
        let tightSide = max(rawRect.width, rawRect.height) * 1.15
        let tightSquare = CGRect(
            x: rawRect.midX - tightSide * 0.5,
            y: rawRect.midY - tightSide * 0.5,
            width: tightSide,
            height: tightSide
        )
        .intersection(CGRect(x: 0, y: 0, width: imgW, height: imgH))
        .integral

        var featureData: Data?
        if tightSquare.width >= 16, tightSquare.height >= 16,
           let tightCrop = cgImage.cropping(to: tightSquare) {
            let fpReq = VNGenerateImageFeaturePrintRequest()
            let fpHandler = VNImageRequestHandler(cgImage: tightCrop, orientation: .up, options: [:])
            if (try? fpHandler.perform([fpReq])) != nil,
               let obs = fpReq.results?.first {
                featureData = try? NSKeyedArchiver.archivedData(withRootObject: obs, requiringSecureCoding: true)
            }
        }

        // 2. Generous square crop with breathing room for Leica-style 1:1 display
        let side = max(rawRect.width, rawRect.height) * 1.56
        let square = CGRect(
            x: rawRect.midX - side * 0.5,
            y: rawRect.midY - side * 0.5,
            width: side,
            height: side
        )
        .intersection(CGRect(x: 0, y: 0, width: imgW, height: imgH))
        .integral

        guard square.width >= 12, square.height >= 12,
              let cropped = cgImage.cropping(to: square) else {
            return (nil, featureData)
        }

        let targetSide = min(maxSide, max(cropped.width, cropped.height))
        let scale = CGFloat(targetSide) / CGFloat(max(cropped.width, cropped.height))
        let outW = max(16, Int((CGFloat(cropped.width) * scale).rounded()))
        let outH = max(16, Int((CGFloat(cropped.height) * scale).rounded()))

        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: outW,
            height: outH,
            bitsPerComponent: 8,
            bytesPerRow: outW * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ) else {
            return (nil, featureData)
        }
        ctx.interpolationQuality = .high
        ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: outW, height: outH))
        guard let resized = ctx.makeImage() else { return (nil, featureData) }

        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
            return (nil, featureData)
        }
        CGImageDestinationAddImage(dest, resized, [kCGImageDestinationLossyCompressionQuality: 0.82] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return (nil, featureData) }
        return (data as Data, featureData)
    }

    // MARK: - Geometry Helpers

    private func pixelRect(forNormalizedVisionRect rect: CGRect, imageWidth: Int, imageHeight: Int) -> CGRect {
        let w = CGFloat(imageWidth)
        let h = CGFloat(imageHeight)
        let x = rect.minX * w
        let y = (1.0 - rect.maxY) * h
        return CGRect(x: x, y: y, width: rect.width * w, height: rect.height * h)
    }

    private func landmarkPixelRect(
        _ region: VNFaceLandmarkRegion2D,
        inFaceBox faceBox: CGRect,
        imageWidth: Int,
        imageHeight: Int
    ) -> CGRect? {
        guard region.pointCount >= 2 else { return nil }
        var minX = CGFloat.greatestFiniteMagnitude
        var maxX = -CGFloat.greatestFiniteMagnitude
        var minY = CGFloat.greatestFiniteMagnitude
        var maxY = -CGFloat.greatestFiniteMagnitude
        for p in region.normalizedPoints {
            let nx = faceBox.minX + p.x * faceBox.width
            let ny = faceBox.minY + p.y * faceBox.height
            if nx < minX { minX = nx }
            if nx > maxX { maxX = nx }
            if ny < minY { minY = ny }
            if ny > maxY { maxY = ny }
        }
        let raw = CGRect(x: minX, y: minY, width: max(0.001, maxX - minX), height: max(0.001, maxY - minY))
        let padded = raw.insetBy(dx: -raw.width * 0.45, dy: -raw.height * 0.85)
        return pixelRect(forNormalizedVisionRect: padded, imageWidth: imageWidth, imageHeight: imageHeight)
    }

    private func bestMatchingQuality(for box: CGRect, in observations: [VNFaceObservation]) -> Float? {
        var bestIoU: CGFloat = 0.25
        var bestQuality: Float?
        for obs in observations {
            let inter = box.intersection(obs.boundingBox)
            guard !inter.isNull else { continue }
            let interArea = inter.width * inter.height
            let unionArea = box.width * box.height + obs.boundingBox.width * obs.boundingBox.height - interArea
            guard unionArea > 0 else { continue }
            let iou = interArea / unionArea
            if iou > bestIoU, let q = obs.faceCaptureQuality {
                bestIoU = iou
                bestQuality = q
            }
        }
        return bestQuality
    }
}
