import Foundation

// MARK: - Non-Destructive Liquify Settings (Manual Brush + AI Auto Face/Body)

public enum PhotoLiquifyToolKind: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
    case push
    case pinch
    case bloat
    case restore

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .push: return "推拉"
        case .pinch: return "收缩"
        case .bloat: return "膨胀"
        case .restore: return "还原"
        }
    }

    public var iconName: String {
        switch self {
        case .push: return "hand.draw"
        case .pinch: return "arrow.down.right.and.arrow.up.left"
        case .bloat: return "arrow.up.left.and.arrow.down.right"
        case .restore: return "eraser"
        }
    }
}

public struct PhotoLiquifyPoint: Codable, Hashable, Sendable {
    /// Normalized `[0, 1]` X coordinate in top-left display space.
    public var x: Double
    /// Normalized `[0, 1]` Y coordinate in top-left display space.
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = min(max(x, 0.0), 1.0)
        self.y = min(max(y, 0.0), 1.0)
    }
}

public struct PhotoLiquifyStroke: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var tool: PhotoLiquifyToolKind
    public var points: [PhotoLiquifyPoint]
    /// Brush radius normalized to the shorter image dimension (`0.02...0.30`).
    public var radius: Double
    /// Brush intensity (`0.05...1.0`).
    public var strength: Double

    public init(
        id: UUID = UUID(),
        tool: PhotoLiquifyToolKind,
        points: [PhotoLiquifyPoint],
        radius: Double = 0.10,
        strength: Double = 0.55
    ) {
        self.id = id
        self.tool = tool
        self.points = points
        self.radius = min(max(radius, 0.02), 0.30)
        self.strength = min(max(strength, 0.05), 1.0)
    }
}

/// Non-destructive AI Auto Face Liquify parameters bound to Vision-detected facial landmark anchors.
/// All coordinates are normalized `[0, 1]` in top-left display space so preview and full-resolution export match 1:1.
public struct PhotoLiquifyFaceAdjustment: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    /// Normalized face bounding box (`x, y, width, height` in top-left display space) for tap selection & focus zoom.
    public var boxX: Double
    public var boxY: Double
    public var boxWidth: Double
    public var boxHeight: Double

    // Facial landmark anchors (top-left normalized `[0, 1]`)
    public var faceCenter: PhotoLiquifyPoint
    public var faceRadius: Double
    public var leftCheek: PhotoLiquifyPoint
    public var rightCheek: PhotoLiquifyPoint
    public var leftJaw: PhotoLiquifyPoint
    public var rightJaw: PhotoLiquifyPoint
    public var chin: PhotoLiquifyPoint
    public var leftEye: PhotoLiquifyPoint
    public var rightEye: PhotoLiquifyPoint
    public var eyeRadius: Double
    public var leftNose: PhotoLiquifyPoint
    public var rightNose: PhotoLiquifyPoint
    public var noseCenter: PhotoLiquifyPoint
    public var noseRadius: Double

    // User-adjustable sliders (`0...100`)
    public var slimFace: Double
    public var jawline: Double
    public var eyeEnlarge: Double
    public var slimNose: Double
    public var smallFace: Double

    public init(
        id: UUID = UUID(),
        boxX: Double,
        boxY: Double,
        boxWidth: Double,
        boxHeight: Double,
        faceCenter: PhotoLiquifyPoint,
        faceRadius: Double,
        leftCheek: PhotoLiquifyPoint,
        rightCheek: PhotoLiquifyPoint,
        leftJaw: PhotoLiquifyPoint,
        rightJaw: PhotoLiquifyPoint,
        chin: PhotoLiquifyPoint,
        leftEye: PhotoLiquifyPoint,
        rightEye: PhotoLiquifyPoint,
        eyeRadius: Double,
        leftNose: PhotoLiquifyPoint,
        rightNose: PhotoLiquifyPoint,
        noseCenter: PhotoLiquifyPoint,
        noseRadius: Double,
        slimFace: Double = 0,
        jawline: Double = 0,
        eyeEnlarge: Double = 0,
        slimNose: Double = 0,
        smallFace: Double = 0
    ) {
        self.id = id
        self.boxX = boxX
        self.boxY = boxY
        self.boxWidth = boxWidth
        self.boxHeight = boxHeight
        self.faceCenter = faceCenter
        self.faceRadius = max(0.01, faceRadius)
        self.leftCheek = leftCheek
        self.rightCheek = rightCheek
        self.leftJaw = leftJaw
        self.rightJaw = rightJaw
        self.chin = chin
        self.leftEye = leftEye
        self.rightEye = rightEye
        self.eyeRadius = max(0.005, eyeRadius)
        self.leftNose = leftNose
        self.rightNose = rightNose
        self.noseCenter = noseCenter
        self.noseRadius = max(0.005, noseRadius)
        self.slimFace = min(max(slimFace, 0), 100)
        self.jawline = min(max(jawline, 0), 100)
        self.eyeEnlarge = min(max(eyeEnlarge, 0), 100)
        self.slimNose = min(max(slimNose, 0), 100)
        self.smallFace = min(max(smallFace, 0), 100)
    }

    public var isDefault: Bool {
        slimFace <= 0.01 &&
        jawline <= 0.01 &&
        eyeEnlarge <= 0.01 &&
        slimNose <= 0.01 &&
        smallFace <= 0.01
    }

    public mutating func resetSliders() {
        slimFace = 0
        jawline = 0
        eyeEnlarge = 0
        slimNose = 0
        smallFace = 0
    }

    public mutating func applySliders(from other: PhotoLiquifyFaceAdjustment) {
        slimFace = other.slimFace
        jawline = other.jawline
        eyeEnlarge = other.eyeEnlarge
        slimNose = other.slimNose
        smallFace = other.smallFace
    }
}

/// Non-destructive AI Auto Body Liquify parameters bound to Vision-detected human body pose joints.
/// All coordinates are normalized `[0, 1]` in top-left display space so preview and full-resolution export match 1:1.
public struct PhotoLiquifyBodyAdjustment: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    /// Normalized body bounding box (`x, y, width, height` in top-left display space) for tap selection & focus zoom.
    public var boxX: Double
    public var boxY: Double
    public var boxWidth: Double
    public var boxHeight: Double

    // Body pose anchors (top-left normalized `[0, 1]`)
    public var headCenter: PhotoLiquifyPoint
    public var headRadius: Double
    public var torsoCenter: PhotoLiquifyPoint
    public var torsoWidth: Double
    public var leftWaist: PhotoLiquifyPoint
    public var rightWaist: PhotoLiquifyPoint

    public var hasLegs: Bool
    public var hipY: Double
    public var ankleY: Double
    /// Exact 2D leg bone endpoints (top-left normalized `[0, 1]`) for bone-aligned capsule slimming
    /// across standing, seated, crossed, and angled poses.
    public var leftHip: PhotoLiquifyPoint?
    public var rightHip: PhotoLiquifyPoint?
    public var leftKnee: PhotoLiquifyPoint?
    public var rightKnee: PhotoLiquifyPoint?
    public var leftAnkle: PhotoLiquifyPoint?
    public var rightAnkle: PhotoLiquifyPoint?
    public var leftThighOuter: PhotoLiquifyPoint
    public var rightThighOuter: PhotoLiquifyPoint
    public var leftThighCenter: PhotoLiquifyPoint
    public var rightThighCenter: PhotoLiquifyPoint
    public var leftCalfOuter: PhotoLiquifyPoint
    public var rightCalfOuter: PhotoLiquifyPoint
    public var leftCalfCenter: PhotoLiquifyPoint
    public var rightCalfCenter: PhotoLiquifyPoint
    public var legRadius: Double

    // User-adjustable sliders (`0...100`)
    public var slimWaist: Double
    public var slimLegs: Double
    public var elongateLegs: Double
    public var smallHead: Double

    public init(
        id: UUID = UUID(),
        boxX: Double,
        boxY: Double,
        boxWidth: Double,
        boxHeight: Double,
        headCenter: PhotoLiquifyPoint,
        headRadius: Double,
        torsoCenter: PhotoLiquifyPoint,
        torsoWidth: Double,
        leftWaist: PhotoLiquifyPoint,
        rightWaist: PhotoLiquifyPoint,
        hasLegs: Bool,
        hipY: Double,
        ankleY: Double,
        leftHip: PhotoLiquifyPoint? = nil,
        rightHip: PhotoLiquifyPoint? = nil,
        leftKnee: PhotoLiquifyPoint? = nil,
        rightKnee: PhotoLiquifyPoint? = nil,
        leftAnkle: PhotoLiquifyPoint? = nil,
        rightAnkle: PhotoLiquifyPoint? = nil,
        leftThighOuter: PhotoLiquifyPoint,
        rightThighOuter: PhotoLiquifyPoint,
        leftThighCenter: PhotoLiquifyPoint,
        rightThighCenter: PhotoLiquifyPoint,
        leftCalfOuter: PhotoLiquifyPoint,
        rightCalfOuter: PhotoLiquifyPoint,
        leftCalfCenter: PhotoLiquifyPoint,
        rightCalfCenter: PhotoLiquifyPoint,
        legRadius: Double,
        slimWaist: Double = 0,
        slimLegs: Double = 0,
        elongateLegs: Double = 0,
        smallHead: Double = 0
    ) {
        self.id = id
        self.boxX = boxX
        self.boxY = boxY
        self.boxWidth = boxWidth
        self.boxHeight = boxHeight
        self.headCenter = headCenter
        self.headRadius = max(0.015, headRadius)
        self.torsoCenter = torsoCenter
        self.torsoWidth = max(0.02, torsoWidth)
        self.leftWaist = leftWaist
        self.rightWaist = rightWaist
        self.hasLegs = hasLegs
        self.hipY = min(max(hipY, 0.0), 1.0)
        self.ankleY = min(max(ankleY, 0.0), 1.0)
        self.leftHip = leftHip
        self.rightHip = rightHip
        self.leftKnee = leftKnee
        self.rightKnee = rightKnee
        self.leftAnkle = leftAnkle
        self.rightAnkle = rightAnkle
        self.leftThighOuter = leftThighOuter
        self.rightThighOuter = rightThighOuter
        self.leftThighCenter = leftThighCenter
        self.rightThighCenter = rightThighCenter
        self.leftCalfOuter = leftCalfOuter
        self.rightCalfOuter = rightCalfOuter
        self.leftCalfCenter = leftCalfCenter
        self.rightCalfCenter = rightCalfCenter
        self.legRadius = max(0.012, legRadius)
        self.slimWaist = min(max(slimWaist, 0), 100)
        self.slimLegs = min(max(slimLegs, 0), 100)
        self.elongateLegs = min(max(elongateLegs, 0), 100)
        self.smallHead = min(max(smallHead, 0), 100)
    }

    public var isDefault: Bool {
        slimWaist <= 0.01 &&
        slimLegs <= 0.01 &&
        elongateLegs <= 0.01 &&
        smallHead <= 0.01
    }

    public mutating func resetSliders() {
        slimWaist = 0
        slimLegs = 0
        elongateLegs = 0
        smallHead = 0
    }

    public mutating func applySliders(from other: PhotoLiquifyBodyAdjustment) {
        slimWaist = other.slimWaist
        slimLegs = other.slimLegs
        elongateLegs = other.elongateLegs
        smallHead = other.smallHead
    }
}

public struct PhotoLiquifySettings: Codable, Hashable, Sendable {
    public var isEnabled: Bool
    public var strokes: [PhotoLiquifyStroke]
    public var faceAdjustments: [PhotoLiquifyFaceAdjustment]
    public var bodyAdjustments: [PhotoLiquifyBodyAdjustment]
    /// When true, dampens warp displacements outside a soft person segmentation mask to keep background straight lines intact.
    public var protectBackground: Bool

    public static let `default` = PhotoLiquifySettings()

    public init(
        isEnabled: Bool = true,
        strokes: [PhotoLiquifyStroke] = [],
        faceAdjustments: [PhotoLiquifyFaceAdjustment] = [],
        bodyAdjustments: [PhotoLiquifyBodyAdjustment] = [],
        protectBackground: Bool = false
    ) {
        self.isEnabled = isEnabled
        self.strokes = strokes
        self.faceAdjustments = faceAdjustments
        self.bodyAdjustments = bodyAdjustments
        self.protectBackground = protectBackground
    }

    private enum CodingKeys: String, CodingKey {
        case isEnabled
        case strokes
        case faceAdjustments
        case bodyAdjustments
        case protectBackground
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        self.strokes = try container.decodeIfPresent([PhotoLiquifyStroke].self, forKey: .strokes) ?? []
        self.faceAdjustments = try container.decodeIfPresent([PhotoLiquifyFaceAdjustment].self, forKey: .faceAdjustments) ?? []
        self.bodyAdjustments = try container.decodeIfPresent([PhotoLiquifyBodyAdjustment].self, forKey: .bodyAdjustments) ?? []
        self.protectBackground = try container.decodeIfPresent(Bool.self, forKey: .protectBackground) ?? false
    }

    public var hasActiveFaceAdjustments: Bool {
        faceAdjustments.contains { !$0.isDefault }
    }

    public var hasActiveBodyAdjustments: Bool {
        bodyAdjustments.contains { !$0.isDefault }
    }

    /// Primary face adjustment used as slider template when batch-syncing AI beauty across photos.
    public var primaryFaceSliderTemplate: PhotoLiquifyFaceAdjustment? {
        faceAdjustments.first(where: { !$0.isDefault }) ?? faceAdjustments.first
    }

    /// Primary body adjustment used as slider template when batch-syncing AI body shaping across photos.
    public var primaryBodySliderTemplate: PhotoLiquifyBodyAdjustment? {
        bodyAdjustments.first(where: { !$0.isDefault }) ?? bodyAdjustments.first
    }

    public var isDefault: Bool {
        !isEnabled || (strokes.isEmpty && !hasActiveFaceAdjustments && !hasActiveBodyAdjustments)
    }

    public mutating func reset() {
        strokes.removeAll()
        for idx in faceAdjustments.indices {
            faceAdjustments[idx].resetSliders()
        }
        for idx in bodyAdjustments.indices {
            bodyAdjustments[idx].resetSliders()
        }
        isEnabled = true
    }
}

public enum LiquifyPanelTab: String, CaseIterable, Identifiable, Sendable {
    case manual = "手动液化"
    case face = "AI 美颜"
    case body = "AI 美体"

    public var id: String { rawValue }
}
