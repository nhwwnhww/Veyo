import Foundation

public enum MaskKind: String, Codable, CaseIterable, Sendable {
    case subject
    case background
    case people
    case sky
    case brush
    case objectBox

    public var defaultName: String {
        switch self {
        case .subject: return "Subject"
        case .background: return "Background"
        case .people: return "People"
        case .sky: return "Sky"
        case .brush: return "Brush"
        case .objectBox: return "框选物体"
        }
    }

    public var systemImageName: String {
        switch self {
        case .subject: return "person.crop.rectangle"
        case .background: return "square.dashed.inset.filled"
        case .people: return "person.2"
        case .sky: return "cloud.sun"
        case .brush: return "paintbrush.pointed"
        case .objectBox: return "rectangle.dashed"
        }
    }
}

public enum MaskBrushMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case add
    case erase

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .add: "+ 添加"
        case .erase: "− 擦除"
        }
    }
}

public enum MaskBrushStyle: String, Codable, CaseIterable, Identifiable, Sendable {
    case fine
    case autoMask

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .fine: "精细画笔"
        case .autoMask: "边缘吸附"
        }
    }
}

public struct MaskBrushSettings: Equatable, Sendable {
    public var isActive: Bool
    public var mode: MaskBrushMode
    public var style: MaskBrushStyle
    /// Brush diameter as a fraction of the image's long edge (`0.01 ... 0.30`).
    public var size: Double
    /// Edge softness (`0 ... 100`).
    public var feather: Double
    /// Stroke opacity / flow per dab (`10 ... 100`).
    public var flow: Double

    public init(
        isActive: Bool = false,
        mode: MaskBrushMode = .add,
        style: MaskBrushStyle = .fine,
        size: Double = 0.08,
        feather: Double = 50.0,
        flow: Double = 80.0
    ) {
        self.isActive = isActive
        self.mode = mode
        self.style = style
        self.size = min(0.30, max(0.01, size))
        self.feather = min(100.0, max(0.0, feather))
        self.flow = min(100.0, max(10.0, flow))
    }
}

/// Independent per-mask local develop adjustments.
public struct LocalAdjustments: Codable, Equatable, Sendable {
    public var temperature: Double = 0.0   // -100 ... +100
    public var tint: Double = 0.0          // -100 ... +100
    public var exposure: Double = 0.0      // -4.0 ... +4.0 EV
    public var contrast: Double = 0.0      // -100 ... +100
    public var highlights: Double = 0.0    // -100 ... +100
    public var shadows: Double = 0.0       // -100 ... +100
    public var whites: Double = 0.0        // -100 ... +100
    public var blacks: Double = 0.0        // -100 ... +100
    public var texture: Double = 0.0       // -100 ... +100
    public var clarity: Double = 0.0       // -100 ... +100
    public var dehaze: Double = 0.0        // -100 ... +100
    public var vibrance: Double = 0.0      // -100 ... +100
    public var saturation: Double = 0.0    // -100 ... +100

    public init(
        temperature: Double = 0.0,
        tint: Double = 0.0,
        exposure: Double = 0.0,
        contrast: Double = 0.0,
        highlights: Double = 0.0,
        shadows: Double = 0.0,
        whites: Double = 0.0,
        blacks: Double = 0.0,
        texture: Double = 0.0,
        clarity: Double = 0.0,
        dehaze: Double = 0.0,
        vibrance: Double = 0.0,
        saturation: Double = 0.0
    ) {
        self.temperature = temperature
        self.tint = tint
        self.exposure = exposure
        self.contrast = contrast
        self.highlights = highlights
        self.shadows = shadows
        self.whites = whites
        self.blacks = blacks
        self.texture = texture
        self.clarity = clarity
        self.dehaze = dehaze
        self.vibrance = vibrance
        self.saturation = saturation
    }

    public static let `default` = LocalAdjustments()

    public var isDefault: Bool {
        self == Self.default
    }

    private enum CodingKeys: String, CodingKey {
        case temperature, tint, exposure, contrast, highlights, shadows, whites, blacks
        case texture, clarity, dehaze, vibrance, saturation
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.temperature = try c.decodeIfPresent(Double.self, forKey: .temperature) ?? 0.0
        self.tint = try c.decodeIfPresent(Double.self, forKey: .tint) ?? 0.0
        self.exposure = try c.decodeIfPresent(Double.self, forKey: .exposure) ?? 0.0
        self.contrast = try c.decodeIfPresent(Double.self, forKey: .contrast) ?? 0.0
        self.highlights = try c.decodeIfPresent(Double.self, forKey: .highlights) ?? 0.0
        self.shadows = try c.decodeIfPresent(Double.self, forKey: .shadows) ?? 0.0
        self.whites = try c.decodeIfPresent(Double.self, forKey: .whites) ?? 0.0
        self.blacks = try c.decodeIfPresent(Double.self, forKey: .blacks) ?? 0.0
        self.texture = try c.decodeIfPresent(Double.self, forKey: .texture) ?? 0.0
        self.clarity = try c.decodeIfPresent(Double.self, forKey: .clarity) ?? 0.0
        self.dehaze = try c.decodeIfPresent(Double.self, forKey: .dehaze) ?? 0.0
        self.vibrance = try c.decodeIfPresent(Double.self, forKey: .vibrance) ?? 0.0
        self.saturation = try c.decodeIfPresent(Double.self, forKey: .saturation) ?? 0.0
    }
}

public struct MaskLayer: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var kind: MaskKind
    public var maskCacheKey: String
    public var isEnabled: Bool
    public var isInverted: Bool
    public var feather: Double      // 0 ... 100
    public var opacity: Double      // 0 ... 100
    public var adjustments: LocalAdjustments
    /// Incremented whenever the underlying mask bitmap is painted/edited so SwiftUI/Metal re-renders cleanly.
    public var revision: Int

    public init(
        id: UUID = UUID(),
        name: String,
        kind: MaskKind,
        maskCacheKey: String,
        isEnabled: Bool = true,
        isInverted: Bool = false,
        feather: Double = 0.0,
        opacity: Double = 100.0,
        adjustments: LocalAdjustments = .default,
        revision: Int = 0
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.maskCacheKey = maskCacheKey
        self.isEnabled = isEnabled
        self.isInverted = isInverted
        self.feather = feather
        self.opacity = opacity
        self.adjustments = adjustments
        self.revision = revision
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, kind, maskCacheKey, isEnabled, isInverted, feather, opacity, adjustments, revision
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        let decodedKind = try c.decodeIfPresent(MaskKind.self, forKey: .kind) ?? .subject
        self.kind = decodedKind
        self.name = try c.decodeIfPresent(String.self, forKey: .name) ?? decodedKind.defaultName
        self.maskCacheKey = try c.decodeIfPresent(String.self, forKey: .maskCacheKey) ?? ""
        self.isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        self.isInverted = try c.decodeIfPresent(Bool.self, forKey: .isInverted) ?? (decodedKind == .background)
        self.feather = try c.decodeIfPresent(Double.self, forKey: .feather) ?? 0.0
        self.opacity = try c.decodeIfPresent(Double.self, forKey: .opacity) ?? 100.0
        self.adjustments = try c.decodeIfPresent(LocalAdjustments.self, forKey: .adjustments) ?? .default
        self.revision = try c.decodeIfPresent(Int.self, forKey: .revision) ?? 0
    }
}
