import Foundation

/// Perceived tonal key of the original clip (respecting pre-production lighting).
public enum VideoSmartKeyTone: String, Codable, Equatable, Sendable {
    case lowKey
    case midKey
    case highKey

    public var displayName: String {
        switch self {
        case .lowKey: "低调暗光"
        case .midKey: "中调平衡"
        case .highKey: "高调明亮"
        }
    }
}

/// High-level semantic scene category inferred from Vision labels + color/face statistics,
/// or manually overridden by the user.
public enum VideoSmartSceneTag: String, Codable, CaseIterable, Identifiable, Equatable, Sendable {
    case portrait
    case night
    case sunsetWarm
    case natureFoliage
    case streetUrban
    case indoorWarm
    case skyWater
    case general

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .portrait: "人像主体"
        case .night: "夜景霓虹"
        case .sunsetWarm: "日落暖光"
        case .natureFoliage: "自然植物"
        case .streetUrban: "街拍城市"
        case .indoorWarm: "室内暖调"
        case .skyWater: "海景晴空"
        case .general: "通用场景"
        }
    }

    public var shortName: String {
        switch self {
        case .portrait: "人像"
        case .night: "夜景"
        case .sunsetWarm: "日落"
        case .natureFoliage: "植物"
        case .streetUrban: "街拍"
        case .indoorWarm: "室内"
        case .skyWater: "海空"
        case .general: "通用"
        }
    }
}

/// Per-frame normalized color & semantic statistics extracted after Input CST decoding.
public struct VideoFrameColorMetrics: Codable, Equatable, Sendable {
    public var timeSeconds: Double
    public var p02Luma: Double
    public var p05Luma: Double
    public var p50Luma: Double
    public var p95Luma: Double
    public var p98Luma: Double
    public var highlightClipRatio: Double
    public var shadowCrushRatio: Double
    public var meanR: Double
    public var meanG: Double
    public var meanB: Double
    public var shadowMeanR: Double
    public var shadowMeanG: Double
    public var shadowMeanB: Double
    public var midMeanR: Double
    public var midMeanG: Double
    public var midMeanB: Double
    public var meanSaturation: Double
    public var vividGreenRatio: Double
    public var skinPixelRatio: Double
    public var hasDetectedFace: Bool
    public var visionLabels: [String]

    public init(
        timeSeconds: Double = 0,
        p02Luma: Double = 0.05,
        p05Luma: Double = 0.08,
        p50Luma: Double = 0.45,
        p95Luma: Double = 0.88,
        p98Luma: Double = 0.92,
        highlightClipRatio: Double = 0,
        shadowCrushRatio: Double = 0,
        meanR: Double = 0.45,
        meanG: Double = 0.45,
        meanB: Double = 0.45,
        shadowMeanR: Double = 0.12,
        shadowMeanG: Double = 0.12,
        shadowMeanB: Double = 0.12,
        midMeanR: Double = 0.45,
        midMeanG: Double = 0.45,
        midMeanB: Double = 0.45,
        meanSaturation: Double = 0.28,
        vividGreenRatio: Double = 0,
        skinPixelRatio: Double = 0,
        hasDetectedFace: Bool = false,
        visionLabels: [String] = []
    ) {
        self.timeSeconds = timeSeconds
        self.p02Luma = p02Luma
        self.p05Luma = p05Luma
        self.p50Luma = p50Luma
        self.p95Luma = p95Luma
        self.p98Luma = p98Luma
        self.highlightClipRatio = highlightClipRatio
        self.shadowCrushRatio = shadowCrushRatio
        self.meanR = meanR
        self.meanG = meanG
        self.meanB = meanB
        self.shadowMeanR = shadowMeanR
        self.shadowMeanG = shadowMeanG
        self.shadowMeanB = shadowMeanB
        self.midMeanR = midMeanR
        self.midMeanG = midMeanG
        self.midMeanB = midMeanB
        self.meanSaturation = meanSaturation
        self.vividGreenRatio = vividGreenRatio
        self.skinPixelRatio = skinPixelRatio
        self.hasDetectedFace = hasDetectedFace
        self.visionLabels = visionLabels
    }
}

/// A single actionable smart-grade proposal (`Balance + Recommended Look @ Intensity`).
public struct VideoSmartGradeProposal: Identifiable, Equatable, Sendable {
    public var id: UUID
    public var title: String
    public var subtitle: String
    public var presetID: UUID?
    public var recommendedIntensity: Double
    public var swatchHexes: [String]
    public var grade: VideoGradeSettings

    public init(
        id: UUID = UUID(),
        title: String,
        subtitle: String,
        presetID: UUID? = nil,
        recommendedIntensity: Double,
        swatchHexes: [String],
        grade: VideoGradeSettings
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.presetID = presetID
        self.recommendedIntensity = min(max(recommendedIntensity, 0.0), 1.0)
        self.swatchHexes = swatchHexes
        self.grade = grade
    }
}

/// Complete smart-grade analysis result for a single clip, including cached frame metrics
/// so manual scene overrides re-evaluate instantaneously without re-decoding video frames.
public struct VideoSmartGradeAnalysis: Equatable, Sendable {
    public var clipID: UUID
    public var sampledFrameCount: Int
    public var baseGrade: VideoGradeSettings
    public var frameMetrics: [VideoFrameColorMetrics]
    public var keyTone: VideoSmartKeyTone
    public var detectedSceneTag: VideoSmartSceneTag
    public var sceneTag: VideoSmartSceneTag
    public var diagnosisTags: [String]
    public var balanceSummaryTags: [String]
    public var lightingVarianceWarning: String?
    public var balanceGrade: VideoGradeSettings
    public var proposals: [VideoSmartGradeProposal]
    public var hasVividGreenBackground: Bool

    public init(
        clipID: UUID,
        sampledFrameCount: Int,
        baseGrade: VideoGradeSettings = .default,
        frameMetrics: [VideoFrameColorMetrics] = [],
        keyTone: VideoSmartKeyTone,
        detectedSceneTag: VideoSmartSceneTag? = nil,
        sceneTag: VideoSmartSceneTag,
        diagnosisTags: [String],
        balanceSummaryTags: [String] = [],
        lightingVarianceWarning: String?,
        balanceGrade: VideoGradeSettings,
        proposals: [VideoSmartGradeProposal],
        hasVividGreenBackground: Bool = false
    ) {
        self.clipID = clipID
        self.sampledFrameCount = sampledFrameCount
        self.baseGrade = baseGrade
        self.frameMetrics = frameMetrics
        self.keyTone = keyTone
        self.detectedSceneTag = detectedSceneTag ?? sceneTag
        self.sceneTag = sceneTag
        self.diagnosisTags = diagnosisTags
        self.balanceSummaryTags = balanceSummaryTags
        self.lightingVarianceWarning = lightingVarianceWarning
        self.balanceGrade = balanceGrade
        self.proposals = proposals
        self.hasVividGreenBackground = hasVividGreenBackground
    }
}

/// Deterministic, scene-aware grading predictor implementing the 3-stage color workflow:
/// 1. Primary Normalization (dynamic range, shadow black-floor de-cast, atmosphere-preserving WB)
/// 2. On-demand Secondary HSL correction (vivid foliage tame, skin protection)
/// 3. Scene-matched Creative Look recommendations with adaptive intensity and decoupled layering.
public enum VideoSmartGradePredictor {
    public static func predict(
        clipID: UUID,
        baseGrade: VideoGradeSettings,
        frameMetrics: [VideoFrameColorMetrics],
        availablePresets: [VideoLookPreset] = VideoLookPresetStore.builtInPresets,
        sceneOverride: VideoSmartSceneTag? = nil
    ) -> VideoSmartGradeAnalysis {
        guard !frameMetrics.isEmpty else {
            return VideoSmartGradeAnalysis(
                clipID: clipID,
                sampledFrameCount: 0,
                baseGrade: baseGrade,
                frameMetrics: [],
                keyTone: .midKey,
                detectedSceneTag: .general,
                sceneTag: sceneOverride ?? .general,
                diagnosisTags: ["无可用采样帧"],
                balanceSummaryTags: ["未检测到可校正项"],
                lightingVarianceWarning: nil,
                balanceGrade: baseGrade,
                proposals: [],
                hasVividGreenBackground: false
            )
        }

        // 1. Lighting consistency check across sampled keyframes
        let lumaValues = frameMetrics.map(\.p50Luma)
        let warmthValues = frameMetrics.map { $0.midMeanR - $0.midMeanB }
        let lumaSpread = (lumaValues.max() ?? 0) - (lumaValues.min() ?? 0)
        let warmthSpread = (warmthValues.max() ?? 0) - (warmthValues.min() ?? 0)
        let lightingWarning: String? = (lumaSpread > 0.22 || warmthSpread > 0.14)
            ? "片段内光线变化较大，建议先用 ⌘B 切分后再分别预测"
            : nil

        // 2. Robust aggregate across frames
        let agg = aggregate(frameMetrics)

        // 3. Respect original tonal key (高调 / 中调 / 低调)
        let keyTone: VideoSmartKeyTone
        if agg.p50Luma < 0.28 {
            keyTone = .lowKey
        } else if agg.p50Luma > 0.62 {
            keyTone = .highKey
        } else {
            keyTone = .midKey
        }

        // 4. Infer scene category (and honor manual user override if supplied)
        let detectedSceneTag = classifyScene(agg: agg, keyTone: keyTone)
        let sceneTag = sceneOverride ?? detectedSceneTag

        // 5. Layer 1: Primary Technical Normalization (preserving Input/Output CST & Tone Mapping)
        var diagnosis: [String] = [keyTone.displayName]
        var balanceSummary: [String] = []

        var exposure: Double = 0
        var contrast: Double = 0
        var highlights: Double = 0
        var shadows: Double = 0
        var temperature: Double = 0
        var tint: Double = 0
        var saturation: Double = 0
        var lift = ColorWheelValue.zero

        // 5a. Exposure & tonal key protection
        switch keyTone {
        case .lowKey:
            if agg.p50Luma < 0.17 {
                exposure = clamp((0.22 - agg.p50Luma) * 3.0, -0.35, 0.55)
                diagnosis.append("暗部偏暗")
            }
        case .midKey:
            let delta = 0.47 - agg.p50Luma
            if abs(delta) > 0.045 {
                exposure = clamp(delta * 2.4, -0.60, 0.70)
                diagnosis.append(delta > 0 ? "略欠曝" : "略过曝")
            }
        case .highKey:
            if agg.p50Luma > 0.75 {
                exposure = clamp((0.68 - agg.p50Luma) * 2.6, -0.65, 0.25)
                diagnosis.append("高调偏亮")
            }
        }
        if abs(exposure) >= 0.05 {
            balanceSummary.append(String(format: "曝光 %+.1f", round1(exposure)))
        }

        // 5b. Highlight recovery & black-floor anchor (waveform expansion)
        if agg.highlightClipRatio > 0.025 || agg.p95Luma > 0.90 {
            let excess = max(agg.highlightClipRatio * 140.0, (agg.p95Luma - 0.86) * 200.0)
            highlights = -clamp(excess, 8.0, 30.0)
            diagnosis.append("高光微压")
            balanceSummary.append("高光 \(Int(highlights.rounded()))")
        } else if agg.p95Luma < 0.68 && keyTone != .lowKey {
            highlights = clamp((0.74 - agg.p95Luma) * 75.0, 4.0, 14.0)
            balanceSummary.append("高光 +\(Int(highlights.rounded()))")
        }

        let dynamicSpan = agg.p95Luma - agg.p05Luma
        if agg.p05Luma > 0.11 {
            let greyLift = agg.p05Luma - 0.07
            shadows = -clamp(greyLift * 95.0, 5.0, 16.0)
            lift.master = -clamp(greyLift * 0.20, 0.008, 0.030)
            if dynamicSpan < 0.72 {
                contrast = clamp((0.76 - dynamicSpan) * 42.0, 6.0, 14.0)
            }
            diagnosis.append("暗部偏灰")
            balanceSummary.append("黑位压实")
        } else if agg.shadowCrushRatio > 0.16 && keyTone != .lowKey {
            shadows = clamp((agg.shadowCrushRatio - 0.10) * 75.0, 6.0, 18.0)
            balanceSummary.append("阴影 +\(Int(shadows.rounded()))")
        }

        // 5c. Atmosphere-preserving White Balance (do NOT kill sunset / warm lamp / night mood)
        let midWarmDelta = agg.midMeanR - agg.midMeanB
        let midGreenDelta = agg.midMeanG - 0.5 * (agg.midMeanR + agg.midMeanB)
        let isIntentionalMoodLighting = (sceneTag == .sunsetWarm || sceneTag == .indoorWarm || sceneTag == .night)
        let wbDamping = isIntentionalMoodLighting ? 0.22 : 0.52

        if abs(midWarmDelta) > 0.032 {
            temperature = clamp(-midWarmDelta * 130.0 * wbDamping, -16.0, 16.0)
            if !isIntentionalMoodLighting {
                diagnosis.append(midWarmDelta > 0 ? "整体微暖" : "整体偏冷")
            }
            if abs(temperature) >= 2.0 {
                balanceSummary.append(String(format: "色温 %+.0f", temperature.rounded()))
            }
        }
        if abs(midGreenDelta) > 0.018 {
            tint = clamp(midGreenDelta * 180.0 * 0.65, -12.0, 14.0)
            if midGreenDelta > 0.024 {
                diagnosis.append("轻微偏绿")
                balanceSummary.append("去绿偏")
            }
        }

        // 5d. Shadow Black-Floor De-Cast (暗部归纯黑)
        let shadowWarmDelta = agg.shadowMeanR - agg.shadowMeanB
        let shadowGreenDelta = agg.shadowMeanG - 0.5 * (agg.shadowMeanR + agg.shadowMeanB)
        if abs(shadowWarmDelta) > 0.018 {
            let corr = clamp(-shadowWarmDelta * 0.55, -0.024, 0.024)
            lift.red = corr
            lift.blue = -corr
            if shadowWarmDelta < -0.022 {
                diagnosis.append("暗部微青")
                balanceSummary.append("暗部去青")
            } else if shadowWarmDelta > 0.024 {
                balanceSummary.append("暗部去暖")
            }
        }
        if abs(shadowGreenDelta) > 0.016 {
            lift.green = clamp(-shadowGreenDelta * 0.45, -0.018, 0.018)
        }

        // 5e. Natural saturation normalization
        if agg.meanSaturation < 0.18 {
            saturation = clamp((0.24 - agg.meanSaturation) * 90.0, 4.0, 12.0)
            balanceSummary.append("饱和 +\(Int(saturation.rounded()))")
        } else if agg.meanSaturation > 0.52 {
            saturation = -clamp((agg.meanSaturation - 0.48) * 60.0, 4.0, 12.0)
            balanceSummary.append("饱和 \(Int(saturation.rounded()))")
        }

        // 5f. On-demand Secondary HSL (tame distracting neon green foliage when prominent)
        var balanceHSL = VideoHSLSettings.default
        let hasVividGreen = agg.vividGreenRatio > 0.16
        if hasVividGreen {
            balanceHSL.green = VideoHSLChannelAdjustment(hue: 8, saturation: -14, luminance: -6)
            diagnosis.append("背景绿偏艳")
            balanceSummary.append("压制刺眼绿")
        }

        if balanceSummary.isEmpty {
            balanceSummary.append("原片光影较均衡")
        }

        var balanceGrade = baseGrade
        balanceGrade.primary = PrimaryGradeSettings(
            exposure: round1(exposure),
            contrast: round1(contrast),
            highlights: round1(highlights),
            shadows: round1(shadows),
            temperature: round1(temperature),
            tint: round1(tint),
            saturation: round1(saturation),
            lift: lift,
            gamma: .zero,
            gain: .zero
        )
        balanceGrade.curves = .identity
        balanceGrade.hsl = balanceHSL

        // 6. Layer 2: Scene-matched Creative Look Proposals (Balance + Look @ adaptive intensity)
        let proposals = buildProposals(
            sceneTag: sceneTag,
            keyTone: keyTone,
            hasVividGreen: hasVividGreen,
            balanceGrade: balanceGrade,
            availablePresets: availablePresets
        )

        return VideoSmartGradeAnalysis(
            clipID: clipID,
            sampledFrameCount: frameMetrics.count,
            baseGrade: baseGrade,
            frameMetrics: frameMetrics,
            keyTone: keyTone,
            detectedSceneTag: detectedSceneTag,
            sceneTag: sceneTag,
            diagnosisTags: Array(diagnosis.prefix(4)),
            balanceSummaryTags: Array(balanceSummary.prefix(4)),
            lightingVarianceWarning: lightingWarning,
            balanceGrade: balanceGrade,
            proposals: proposals,
            hasVividGreenBackground: hasVividGreen
        )
    }

    /// Composes a decoupled `Step 1 (Primary Balance @ balanceIntensity)` + `Step 2 (Film Look @ lookIntensity)`
    /// grade in real time without either layer overwriting the other.
    public static func composeGrade(
        analysis: VideoSmartGradeAnalysis,
        enableBalance: Bool,
        balanceIntensity: Double,
        selectedPreset: VideoLookPreset?,
        lookIntensity: Double
    ) -> VideoGradeSettings {
        let bT = enableBalance ? clamp(balanceIntensity, 0.0, 1.0) : 0.0
        let lT = (selectedPreset != nil) ? clamp(lookIntensity, 0.0, 1.0) : 0.0

        // Step 1: Neutral base -> balanceGrade scaled by bT
        var stage1 = analysis.baseGrade
        let bp = analysis.balanceGrade.primary
        stage1.primary = PrimaryGradeSettings(
            exposure: round1(bp.exposure * bT),
            contrast: round1(bp.contrast * bT),
            highlights: round1(bp.highlights * bT),
            shadows: round1(bp.shadows * bT),
            temperature: round1(bp.temperature * bT),
            tint: round1(bp.tint * bT),
            saturation: round1(bp.saturation * bT),
            lift: ColorWheelValue(
                red: bp.lift.red * bT,
                green: bp.lift.green * bT,
                blue: bp.lift.blue * bT,
                master: bp.lift.master * bT
            ),
            gamma: .zero,
            gain: .zero
        )
        stage1.curves = .identity
        stage1.hsl = VideoHSLSettings(
            green: VideoHSLChannelAdjustment(
                hue: analysis.balanceGrade.hsl.green.hue * bT,
                saturation: analysis.balanceGrade.hsl.green.saturation * bT,
                luminance: analysis.balanceGrade.hsl.green.luminance * bT
            )
        )

        guard let preset = selectedPreset, lT > 1e-4 else {
            return stage1
        }

        // Step 2: Stack Film Look on top of Step 1 without overwriting Step 1's exposure/WB/recovery
        var combined = preset.apply(to: stage1, intensity: lT, preserveBalance: true)
        if bT > 1e-4 {
            combined.primary.highlights = clamp(combined.primary.highlights + stage1.primary.highlights * 0.55, -100, 100)
            combined.primary.shadows = clamp(combined.primary.shadows + stage1.primary.shadows * 0.55, -100, 100)
            combined.primary.contrast = clamp(combined.primary.contrast + stage1.primary.contrast * 0.45, -100, 100)
            combined.primary.lift = ColorWheelValue(
                red: combined.primary.lift.red + stage1.primary.lift.red * 0.65,
                green: combined.primary.lift.green + stage1.primary.lift.green * 0.65,
                blue: combined.primary.lift.blue + stage1.primary.lift.blue * 0.65,
                master: combined.primary.lift.master + stage1.primary.lift.master * 0.55
            )
            if analysis.hasVividGreenBackground && combined.hsl.green.saturation > stage1.hsl.green.saturation {
                combined.hsl.green.saturation = stage1.hsl.green.saturation
                combined.hsl.green.luminance = min(combined.hsl.green.luminance, stage1.hsl.green.luminance)
            }
        }
        return combined
    }

    // MARK: - Helpers

    private static func aggregate(_ frames: [VideoFrameColorMetrics]) -> VideoFrameColorMetrics {
        let count = Double(frames.count)
        func median(_ values: [Double]) -> Double {
            let sorted = values.sorted()
            guard !sorted.isEmpty else { return 0 }
            let mid = sorted.count / 2
            if sorted.count % 2 == 0 {
                return 0.5 * (sorted[mid - 1] + sorted[mid])
            }
            return sorted[mid]
        }
        func mean(_ values: [Double]) -> Double {
            values.reduce(0, +) / max(1.0, count)
        }

        var labelCounts: [String: Int] = [:]
        for frame in frames {
            for label in frame.visionLabels {
                labelCounts[label, default: 0] += 1
            }
        }
        let mergedLabels = labelCounts
            .sorted { lhs, rhs in
                if lhs.value != rhs.value { return lhs.value > rhs.value }
                return lhs.key < rhs.key
            }
            .prefix(12)
            .map(\.key)

        return VideoFrameColorMetrics(
            timeSeconds: median(frames.map(\.timeSeconds)),
            p02Luma: median(frames.map(\.p02Luma)),
            p05Luma: median(frames.map(\.p05Luma)),
            p50Luma: median(frames.map(\.p50Luma)),
            p95Luma: median(frames.map(\.p95Luma)),
            p98Luma: median(frames.map(\.p98Luma)),
            highlightClipRatio: mean(frames.map(\.highlightClipRatio)),
            shadowCrushRatio: mean(frames.map(\.shadowCrushRatio)),
            meanR: mean(frames.map(\.meanR)),
            meanG: mean(frames.map(\.meanG)),
            meanB: mean(frames.map(\.meanB)),
            shadowMeanR: mean(frames.map(\.shadowMeanR)),
            shadowMeanG: mean(frames.map(\.shadowMeanG)),
            shadowMeanB: mean(frames.map(\.shadowMeanB)),
            midMeanR: mean(frames.map(\.midMeanR)),
            midMeanG: mean(frames.map(\.midMeanG)),
            midMeanB: mean(frames.map(\.midMeanB)),
            meanSaturation: mean(frames.map(\.meanSaturation)),
            vividGreenRatio: mean(frames.map(\.vividGreenRatio)),
            skinPixelRatio: mean(frames.map(\.skinPixelRatio)),
            hasDetectedFace: frames.contains(where: \.hasDetectedFace),
            visionLabels: mergedLabels
        )
    }

    private static func classifyScene(agg: VideoFrameColorMetrics, keyTone: VideoSmartKeyTone) -> VideoSmartSceneTag {
        let joined = agg.visionLabels.joined(separator: " ").lowercased()
        func matches(_ keywords: [String]) -> Bool {
            keywords.contains { joined.contains($0) }
        }

        if keyTone == .lowKey && (matches(["night", "neon", "city_lights", "fireworks", "dark", "street_light", "stage"]) || (agg.p50Luma < 0.24 && agg.p95Luma > 0.70)) {
            return .night
        }
        if matches(["sunset", "sunrise", "dusk", "dawn", "golden", "candle", "fire"]) ||
            ((agg.midMeanR - agg.midMeanB) > 0.12 && agg.p50Luma >= 0.24 && agg.p50Luma <= 0.68 && !agg.hasDetectedFace) {
            return .sunsetWarm
        }
        if agg.hasDetectedFace || agg.skinPixelRatio > 0.12 || matches(["portrait", "person", "people", "face", "selfie", "human", "crowd"]) {
            return .portrait
        }
        if agg.vividGreenRatio > 0.15 || matches(["forest", "tree", "foliage", "plant", "park", "mountain", "garden", "grass", "woodland", "leaf"]) {
            return .natureFoliage
        }
        if matches(["street", "city", "urban", "building", "architecture", "road", "car", "bridge", "downtown", "alley"]) {
            return .streetUrban
        }
        if matches(["indoor", "room", "cafe", "restaurant", "kitchen", "interior", "home", "coffee", "lamp"]) &&
            (agg.midMeanR - agg.midMeanB) > 0.04 {
            return .indoorWarm
        }
        if matches(["ocean", "sea", "beach", "sky", "lake", "water", "snow", "cloud", "coast"]) {
            return .skyWater
        }
        return .general
    }

    private static func buildProposals(
        sceneTag: VideoSmartSceneTag,
        keyTone: VideoSmartKeyTone,
        hasVividGreen: Bool,
        balanceGrade: VideoGradeSettings,
        availablePresets: [VideoLookPreset]
    ) -> [VideoSmartGradeProposal] {
        func findPreset(_ name: String) -> VideoLookPreset? {
            availablePresets.first(where: { $0.name == name })
                ?? VideoLookPresetStore.builtInPresets.first(where: { $0.name == name })
        }

        let specs: [(name: String, intensity: Double, reason: String)]
        switch sceneTag {
        case .night:
            specs = [
                ("Night 800T", 0.75, "清冽青蓝夜空 · 暖橙霓虹高光"),
                ("Classic Street", 0.65, "深沉街拍暗部 · 强化明暗张力"),
                ("Kodak 2383 Print", 0.60, "经典印片黑位 · 柔和灯光滚降"),
            ]
        case .portrait:
            if keyTone == .highKey {
                specs = [
                    ("Natural Editorial", 0.70, "通透商业肤色 · 保留高调空气感"),
                    ("Fuji Eterna", 0.65, "柔和高光过渡 · 清新自然影调"),
                    ("Kodak 2383 Print", 0.55, "胶片暖肤质感 · 克制立体反差"),
                ]
            } else {
                specs = [
                    ("Kodak 2383 Print", 0.70, "自然暖肤保护 · 干净电影黑位"),
                    ("Natural Editorial", 0.70, "中性真实白平衡 · 细腻皮肤层次"),
                    ("Fuji Eterna", 0.65, "低反差电影负片 · 柔和面部光影"),
                ]
            }
        case .natureFoliage:
            specs = [
                ("Fuji Eterna", 0.75, "通透青绿植物 · 空气感柔和高光"),
                ("Kodak 2383 Print", 0.70, "压实树叶密度 · 饱满胶片色彩"),
                ("Natural Editorial", 0.60, "克制环境杂色 · 真实自然风光"),
            ]
        case .sunsetWarm, .indoorWarm:
            specs = [
                ("Kodak 2383 Print", 0.70, "保留暖光氛围 · 奶油高光滚降"),
                ("Classic Street", 0.60, "复古铁锈暖调 · 深沉阴影层次"),
                ("Fuji Eterna", 0.60, "柔和暗部细节 · 细腻怀旧质感"),
            ]
        case .streetUrban:
            specs = [
                ("Classic Street", 0.75, "立体街拍反差 · 复古青灰暗部"),
                ("Kodak 2383 Print", 0.65, "经典电影色彩 · 干净建筑高光"),
                ("Silver Mono", 0.85, "银盐黑白光影 · 突出线条质感"),
            ]
        case .skyWater:
            specs = [
                ("Fuji Eterna", 0.70, "清冷空气感 · 柔滑天空高光"),
                ("Kodak 2383 Print", 0.65, "高密度深邃青蓝 · 胶片层次"),
                ("Natural Editorial", 0.65, "通透干净白平衡 · 还原实景"),
            ]
        case .general:
            specs = [
                ("Natural Editorial", 0.70, "现代纪实通透感 · 稳妥万金油"),
                ("Kodak 2383 Print", 0.65, "经典胶片印片 · 立体光影质感"),
                ("Fuji Eterna", 0.65, "柔和低反差负片 · 舒适空气感"),
            ]
        }

        return specs.compactMap { spec in
            guard let preset = findPreset(spec.name) else { return nil }
            var combined = preset.apply(
                to: balanceGrade,
                intensity: spec.intensity,
                preserveBalance: true
            )
            combined.primary.highlights = clamp(combined.primary.highlights + balanceGrade.primary.highlights * 0.55, -100, 100)
            combined.primary.shadows = clamp(combined.primary.shadows + balanceGrade.primary.shadows * 0.55, -100, 100)
            combined.primary.contrast = clamp(combined.primary.contrast + balanceGrade.primary.contrast * 0.45, -100, 100)
            combined.primary.lift = ColorWheelValue(
                red: combined.primary.lift.red + balanceGrade.primary.lift.red * 0.65,
                green: combined.primary.lift.green + balanceGrade.primary.lift.green * 0.65,
                blue: combined.primary.lift.blue + balanceGrade.primary.lift.blue * 0.65,
                master: combined.primary.lift.master + balanceGrade.primary.lift.master * 0.55
            )
            if hasVividGreen && combined.hsl.green.saturation > -10 {
                combined.hsl.green.saturation = -14
                combined.hsl.green.luminance = min(combined.hsl.green.luminance, -6)
            }

            return VideoSmartGradeProposal(
                title: preset.name,
                subtitle: spec.reason,
                presetID: preset.id,
                recommendedIntensity: spec.intensity,
                swatchHexes: preset.swatchHexes ?? ["#2A2D32", "#888C94", "#E6E4DF"],
                grade: combined
            )
        }
    }

    private static func clamp(_ v: Double, _ lo: Double, _ hi: Double) -> Double {
        guard v.isFinite else { return 0 }
        return min(max(v, lo), hi)
    }

    private static func round1(_ v: Double) -> Double {
        (v * 10.0).rounded() / 10.0
    }
}
