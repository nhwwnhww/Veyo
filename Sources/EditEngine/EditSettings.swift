import CoreGraphics
import Foundation

public struct CurvePoint: Codable, Equatable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

public enum ToneCurveChannel: String, Codable, CaseIterable, Identifiable, Sendable {
    case rgb, red, green, blue

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .rgb: "RGB"
        case .red: "Red"
        case .green: "Green"
        case .blue: "Blue"
        }
    }
}

public enum ToneCurveMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case parametric, rgb, red, green, blue

    public var id: String { rawValue }

    public var pointChannel: ToneCurveChannel? {
        switch self {
        case .parametric: nil
        case .rgb: .rgb
        case .red: .red
        case .green: .green
        case .blue: .blue
        }
    }

    public var displayName: String {
        switch self {
        case .parametric: "Parametric"
        case .rgb: "RGB"
        case .red: "Red"
        case .green: "Green"
        case .blue: "Blue"
        }
    }
}

public enum PointCurvePreset: String, Codable, CaseIterable, Identifiable, Sendable {
    case linear = "Linear"
    case mediumContrast = "Medium Contrast"
    case strongContrast = "Strong Contrast"
    case custom = "Custom"

    public var id: String { rawValue }

    public static var selectablePresets: [PointCurvePreset] {
        [.linear, .mediumContrast, .strongContrast]
    }

    public var points: [CurvePoint] {
        switch self {
        case .linear, .custom:
            return ToneCurve.linearPoints
        case .mediumContrast:
            return [
                CurvePoint(x: 0.0, y: 0.0),
                CurvePoint(x: 64.0 / 255.0, y: 55.0 / 255.0),
                CurvePoint(x: 128.0 / 255.0, y: 128.0 / 255.0),
                CurvePoint(x: 192.0 / 255.0, y: 201.0 / 255.0),
                CurvePoint(x: 1.0, y: 1.0),
            ]
        case .strongContrast:
            return [
                CurvePoint(x: 0.0, y: 0.0),
                CurvePoint(x: 64.0 / 255.0, y: 42.0 / 255.0),
                CurvePoint(x: 128.0 / 255.0, y: 128.0 / 255.0),
                CurvePoint(x: 192.0 / 255.0, y: 214.0 / 255.0),
                CurvePoint(x: 1.0, y: 1.0),
            ]
        }
    }

    public static func detect(for points: [CurvePoint]) -> PointCurvePreset {
        if ToneCurve.isChannelLinear(points) {
            return .linear
        }
        let sorted = points.sorted { $0.x < $1.x }
        for preset in [PointCurvePreset.mediumContrast, PointCurvePreset.strongContrast] {
            let target = preset.points
            if sorted.count == target.count &&
                zip(sorted, target).allSatisfy({ abs($0.x - $1.x) < 1e-3 && abs($0.y - $1.y) < 1e-3 }) {
                return preset
            }
        }
        return .custom
    }
}

public struct ParametricCurveSettings: Codable, Equatable, Sendable {
    public var highlights: Double = 0.0
    public var lights: Double = 0.0
    public var darks: Double = 0.0
    public var shadows: Double = 0.0
    public var shadowSplit: Double = 0.25
    public var midtoneSplit: Double = 0.50
    public var highlightSplit: Double = 0.75

    public init(
        highlights: Double = 0.0,
        lights: Double = 0.0,
        darks: Double = 0.0,
        shadows: Double = 0.0,
        shadowSplit: Double = 0.25,
        midtoneSplit: Double = 0.50,
        highlightSplit: Double = 0.75
    ) {
        self.highlights = highlights
        self.lights = lights
        self.darks = darks
        self.shadows = shadows
        self.shadowSplit = shadowSplit
        self.midtoneSplit = midtoneSplit
        self.highlightSplit = highlightSplit
    }

    public static let `default` = ParametricCurveSettings()

    public var hasActiveAdjustment: Bool {
        abs(highlights) > 1e-6 ||
        abs(lights) > 1e-6 ||
        abs(darks) > 1e-6 ||
        abs(shadows) > 1e-6
    }

    public var isDefault: Bool {
        self == .default
    }

    /// Returns monotonically ordered split points clamped inside `[0.05, 0.95]` with a minimum `0.08` gap.
    public func clampedSplits() -> (shadow: Double, midtone: Double, highlight: Double) {
        let minGap = 0.08
        let s = min(max(shadowSplit, 0.05), 0.95 - 2.0 * minGap)
        let m = min(max(midtoneSplit, s + minGap), 0.95 - minGap)
        let h = min(max(highlightSplit, m + minGap), 0.95)
        return (s, m, h)
    }

    private enum CodingKeys: String, CodingKey {
        case highlights, lights, darks, shadows
        case shadowSplit, midtoneSplit, highlightSplit
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.highlights = try c.decodeIfPresent(Double.self, forKey: .highlights) ?? 0.0
        self.lights = try c.decodeIfPresent(Double.self, forKey: .lights) ?? 0.0
        self.darks = try c.decodeIfPresent(Double.self, forKey: .darks) ?? 0.0
        self.shadows = try c.decodeIfPresent(Double.self, forKey: .shadows) ?? 0.0
        self.shadowSplit = try c.decodeIfPresent(Double.self, forKey: .shadowSplit) ?? 0.25
        self.midtoneSplit = try c.decodeIfPresent(Double.self, forKey: .midtoneSplit) ?? 0.50
        self.highlightSplit = try c.decodeIfPresent(Double.self, forKey: .highlightSplit) ?? 0.75
    }
}

public struct ToneCurve: Codable, Equatable, Sendable {
    public static let linearPoints: [CurvePoint] = [
        CurvePoint(x: 0, y: 0),
        CurvePoint(x: 1, y: 1),
    ]

    public var isEnabled: Bool
    public var parametric: ParametricCurveSettings
    public var points: [CurvePoint]
    public var redPoints: [CurvePoint]
    public var greenPoints: [CurvePoint]
    public var bluePoints: [CurvePoint]
    public var refineSaturation: Double

    public init(
        points: [CurvePoint] = ToneCurve.linearPoints,
        redPoints: [CurvePoint] = ToneCurve.linearPoints,
        greenPoints: [CurvePoint] = ToneCurve.linearPoints,
        bluePoints: [CurvePoint] = ToneCurve.linearPoints,
        parametric: ParametricCurveSettings = .default,
        refineSaturation: Double = 100.0,
        isEnabled: Bool = true
    ) {
        self.isEnabled = isEnabled
        self.parametric = parametric
        self.points = points
        self.redPoints = redPoints
        self.greenPoints = greenPoints
        self.bluePoints = bluePoints
        self.refineSaturation = refineSaturation
    }

    public static let linear = ToneCurve()

    public subscript(channel: ToneCurveChannel) -> [CurvePoint] {
        get {
            switch channel {
            case .rgb: points
            case .red: redPoints
            case .green: greenPoints
            case .blue: bluePoints
            }
        }
        set {
            switch channel {
            case .rgb: points = newValue
            case .red: redPoints = newValue
            case .green: greenPoints = newValue
            case .blue: bluePoints = newValue
            }
        }
    }

    public static func isChannelLinear(_ pts: [CurvePoint]) -> Bool {
        if pts.count == 2,
           abs(pts[0].x) < 1e-6, abs(pts[0].y) < 1e-6,
           abs(pts[1].x - 1) < 1e-6, abs(pts[1].y - 1) < 1e-6 {
            return true
        }
        return pts.allSatisfy { abs($0.y - $0.x) < 1e-6 }
    }

    public func isChannelModified(_ channel: ToneCurveChannel) -> Bool {
        !Self.isChannelLinear(self[channel])
    }

    public func isModeModified(_ mode: ToneCurveMode) -> Bool {
        switch mode {
        case .parametric:
            return !parametric.isDefault
        case .rgb:
            return !Self.isChannelLinear(points) || abs(refineSaturation - 100.0) > 1e-4
        case .red:
            return !Self.isChannelLinear(redPoints)
        case .green:
            return !Self.isChannelLinear(greenPoints)
        case .blue:
            return !Self.isChannelLinear(bluePoints)
        }
    }

    public var hasActiveParametricEffect: Bool {
        isEnabled && parametric.hasActiveAdjustment
    }

    public var hasActiveRGBPointCurve: Bool {
        isEnabled && !Self.isChannelLinear(points)
    }

    public var hasActiveChannelPointCurves: Bool {
        isEnabled && (
            !Self.isChannelLinear(redPoints) ||
            !Self.isChannelLinear(greenPoints) ||
            !Self.isChannelLinear(bluePoints)
        )
    }

    public var isLinear: Bool {
        !parametric.hasActiveAdjustment &&
        Self.isChannelLinear(points) &&
        Self.isChannelLinear(redPoints) &&
        Self.isChannelLinear(greenPoints) &&
        Self.isChannelLinear(bluePoints)
    }

    public var hasActiveEffect: Bool {
        isEnabled && !isLinear
    }

    public var isModified: Bool {
        self != .linear
    }

    public mutating func resetMode(_ mode: ToneCurveMode) {
        switch mode {
        case .parametric:
            parametric = .default
        case .rgb:
            points = Self.linearPoints
            refineSaturation = 100.0
        case .red:
            redPoints = Self.linearPoints
        case .green:
            greenPoints = Self.linearPoints
        case .blue:
            bluePoints = Self.linearPoints
        }
    }

    private enum CodingKeys: String, CodingKey {
        case isEnabled
        case parametric
        case points
        case redPoints
        case greenPoints
        case bluePoints
        case refineSaturation
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        self.parametric = try c.decodeIfPresent(ParametricCurveSettings.self, forKey: .parametric) ?? .default
        self.points = try c.decodeIfPresent([CurvePoint].self, forKey: .points) ?? Self.linearPoints
        self.redPoints = try c.decodeIfPresent([CurvePoint].self, forKey: .redPoints) ?? Self.linearPoints
        self.greenPoints = try c.decodeIfPresent([CurvePoint].self, forKey: .greenPoints) ?? Self.linearPoints
        self.bluePoints = try c.decodeIfPresent([CurvePoint].self, forKey: .bluePoints) ?? Self.linearPoints
        let rawSat = try c.decodeIfPresent(Double.self, forKey: .refineSaturation) ?? 100.0
        self.refineSaturation = min(100.0, max(0.0, rawSat))
    }
}

public enum HSLBand: String, Codable, CaseIterable, Sendable {
    case red, orange, yellow, green, aqua, blue, purple, magenta
}

public struct HSLAdjustment: Codable, Equatable, Sendable {
    public var hue: Double
    public var saturation: Double
    public var luminance: Double

    public init(hue: Double = 0.0, saturation: Double = 0.0, luminance: Double = 0.0) {
        self.hue = hue
        self.saturation = saturation
        self.luminance = luminance
    }

    public var isZero: Bool {
        hue == 0.0 && saturation == 0.0 && luminance == 0.0
    }
}

public struct HSLAdjustments: Codable, Equatable, Sendable {
    private var bands: [String: HSLAdjustment] = [:]

    public init() {}

    public subscript(band: HSLBand) -> HSLAdjustment {
        get { bands[band.rawValue] ?? HSLAdjustment() }
        set {
            if newValue.isZero {
                bands.removeValue(forKey: band.rawValue)
            } else {
                bands[band.rawValue] = newValue
            }
        }
    }

    public var isIdentity: Bool {
        bands.isEmpty
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode([String: HSLAdjustment].self)
        var cleaned: [String: HSLAdjustment] = [:]
        for (key, value) in raw where !value.isZero {
            if HSLBand(rawValue: key) != nil {
                cleaned[key] = value
            }
        }
        self.bands = cleaned
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(bands)
    }
}

public enum ColorMixerTab: String, Codable, CaseIterable, Identifiable, Sendable {
    case mixer = "Mixer"
    case pointColor = "Point Color"

    public var id: String { rawValue }
}

/// Four monotonic normalized knots in `[0, 1]` defining `[lowerFeather, lowerCore, upperCore, upperFeather]`.
public struct PointColorAxisRange: Codable, Equatable, Sendable {
    public var lowerFeather: Double
    public var lowerCore: Double
    public var upperCore: Double
    public var upperFeather: Double

    public init(
        lowerFeather: Double,
        lowerCore: Double,
        upperCore: Double,
        upperFeather: Double
    ) {
        let lf = min(1.0, max(0.0, lowerFeather))
        let lc = min(1.0, max(lf, lowerCore))
        let uc = min(1.0, max(lc, upperCore))
        let uf = min(1.0, max(uc, upperFeather))
        self.lowerFeather = lf
        self.lowerCore = lc
        self.upperCore = uc
        self.upperFeather = uf
    }

    public static let defaultHue = PointColorAxisRange(
        lowerFeather: 0.375,
        lowerCore: 0.44,
        upperCore: 0.56,
        upperFeather: 0.625
    )

    public static func defaultSaturation(for s0: Double) -> PointColorAxisRange {
        let s = min(1.0, max(0.0, s0))
        if s > 0.12 {
            let lc = max(0.05, s - 0.25)
            let lf = max(0.02, lc - 0.12)
            let uc = min(1.0, s + 0.35)
            let uf = min(1.0, uc + 0.15)
            return PointColorAxisRange(lowerFeather: lf, lowerCore: lc, upperCore: uc, upperFeather: uf)
        } else {
            let uc = min(1.0, s + 0.20)
            let uf = min(1.0, uc + 0.15)
            return PointColorAxisRange(lowerFeather: 0.0, lowerCore: 0.0, upperCore: uc, upperFeather: uf)
        }
    }

    public static func defaultLuminance(for l0: Double) -> PointColorAxisRange {
        let l = min(1.0, max(0.0, l0))
        let lc = max(0.0, l - 0.35)
        let lf = max(0.0, lc - 0.18)
        let uc = min(1.0, l + 0.35)
        let uf = min(1.0, uc + 0.18)
        return PointColorAxisRange(lowerFeather: lf, lowerCore: lc, upperCore: uc, upperFeather: uf)
    }

    private enum CodingKeys: String, CodingKey {
        case lowerFeather, lowerCore, upperCore, upperFeather
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let lf = try c.decodeIfPresent(Double.self, forKey: .lowerFeather) ?? 0.375
        let lc = try c.decodeIfPresent(Double.self, forKey: .lowerCore) ?? 0.44
        let uc = try c.decodeIfPresent(Double.self, forKey: .upperCore) ?? 0.56
        let uf = try c.decodeIfPresent(Double.self, forKey: .upperFeather) ?? 0.625
        self.init(lowerFeather: lf, lowerCore: lc, upperCore: uc, upperFeather: uf)
    }
}

public struct PointColorSwatch: Codable, Identifiable, Equatable, Sendable {
    public static let maxSwatches = 8

    public var id: UUID
    public var sourceR: Double
    public var sourceG: Double
    public var sourceB: Double
    public var sourceHue: Double
    public var sourceSaturation: Double
    public var sourceLuminance: Double
    public var hueShift: Double
    public var saturationShift: Double
    public var luminanceShift: Double
    public var range: Double
    public var hueRange: PointColorAxisRange
    public var saturationRange: PointColorAxisRange
    public var luminanceRange: PointColorAxisRange

    public init(
        id: UUID = UUID(),
        sourceR: Double,
        sourceG: Double,
        sourceB: Double,
        sourceHue: Double? = nil,
        sourceSaturation: Double? = nil,
        sourceLuminance: Double? = nil,
        hueShift: Double = 0.0,
        saturationShift: Double = 0.0,
        luminanceShift: Double = 0.0,
        range: Double = 50.0,
        hueRange: PointColorAxisRange? = nil,
        saturationRange: PointColorAxisRange? = nil,
        luminanceRange: PointColorAxisRange? = nil
    ) {
        let r = min(1.0, max(0.0, sourceR))
        let g = min(1.0, max(0.0, sourceG))
        let b = min(1.0, max(0.0, sourceB))
        let hsl = PointColorMath.rgbToHSL(r: r, g: g, b: b)
        let resolvedH: Double = {
            if let sourceHue, sourceHue.isFinite {
                let mod = sourceHue.truncatingRemainder(dividingBy: 360.0)
                return mod < 0 ? mod + 360.0 : mod
            }
            return hsl.h
        }()
        let resolvedS = min(1.0, max(0.0, sourceSaturation ?? hsl.s))
        let resolvedL = min(1.0, max(0.0, sourceLuminance ?? hsl.l))

        self.id = id
        self.sourceR = r
        self.sourceG = g
        self.sourceB = b
        self.sourceHue = resolvedH
        self.sourceSaturation = resolvedS
        self.sourceLuminance = resolvedL
        self.hueShift = min(100.0, max(-100.0, hueShift))
        self.saturationShift = min(100.0, max(-100.0, saturationShift))
        self.luminanceShift = min(100.0, max(-100.0, luminanceShift))
        self.range = min(100.0, max(0.0, range))
        self.hueRange = hueRange ?? .defaultHue
        self.saturationRange = saturationRange ?? PointColorAxisRange.defaultSaturation(for: resolvedS)
        self.luminanceRange = luminanceRange ?? PointColorAxisRange.defaultLuminance(for: resolvedL)
    }

    public init(fromRGB r: Double, g: Double, b: Double, id: UUID = UUID()) {
        self.init(id: id, sourceR: r, sourceG: g, sourceB: b)
    }

    public var hasActiveShift: Bool {
        abs(hueShift) > 1e-4 || abs(saturationShift) > 1e-4 || abs(luminanceShift) > 1e-4
    }

    public mutating func resetShifts() {
        hueShift = 0.0
        saturationShift = 0.0
        luminanceShift = 0.0
    }

    public mutating func resetRanges() {
        range = 50.0
        hueRange = .defaultHue
        saturationRange = PointColorAxisRange.defaultSaturation(for: sourceSaturation)
        luminanceRange = PointColorAxisRange.defaultLuminance(for: sourceLuminance)
    }

    public func shiftedDisplayRGB() -> (r: Double, g: Double, b: Double) {
        let shifted = PointColorMath.applyShift(
            pixelHSL: (sourceHue, sourceSaturation, sourceLuminance),
            swatch: self,
            weight: 1.0
        )
        return PointColorMath.hslToRGB(h: shifted.h, s: shifted.s, l: shifted.l)
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case sourceR, sourceG, sourceB
        case sourceHue, sourceSaturation, sourceLuminance
        case hueShift, saturationShift, luminanceShift
        case range, hueRange, saturationRange, luminanceRange
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        let r = try c.decodeIfPresent(Double.self, forKey: .sourceR) ?? 0.5
        let g = try c.decodeIfPresent(Double.self, forKey: .sourceG) ?? 0.5
        let b = try c.decodeIfPresent(Double.self, forKey: .sourceB) ?? 0.5
        let sHue = try c.decodeIfPresent(Double.self, forKey: .sourceHue)
        let sSat = try c.decodeIfPresent(Double.self, forKey: .sourceSaturation)
        let sLum = try c.decodeIfPresent(Double.self, forKey: .sourceLuminance)
        let hShift = try c.decodeIfPresent(Double.self, forKey: .hueShift) ?? 0.0
        let sShift = try c.decodeIfPresent(Double.self, forKey: .saturationShift) ?? 0.0
        let lShift = try c.decodeIfPresent(Double.self, forKey: .luminanceShift) ?? 0.0
        let rng = try c.decodeIfPresent(Double.self, forKey: .range) ?? 50.0
        let hRange = try c.decodeIfPresent(PointColorAxisRange.self, forKey: .hueRange)
        let satRange = try c.decodeIfPresent(PointColorAxisRange.self, forKey: .saturationRange)
        let lumRange = try c.decodeIfPresent(PointColorAxisRange.self, forKey: .luminanceRange)
        self.init(
            id: id,
            sourceR: r,
            sourceG: g,
            sourceB: b,
            sourceHue: sHue,
            sourceSaturation: sSat,
            sourceLuminance: sLum,
            hueShift: hShift,
            saturationShift: sShift,
            luminanceShift: lShift,
            range: rng,
            hueRange: hRange,
            saturationRange: satRange,
            luminanceRange: lumRange
        )
    }
}

public enum AspectRatio: String, Codable, CaseIterable, Sendable {
    case original, free, square, r4x5, r3x2, r16x9
}

public struct CropSettings: Codable, Equatable, Sendable {
    public var rect: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1)
    public var angle: Double = 0
    public var quarterTurns: Int = 0
    public var flipHorizontal: Bool = false
    public var aspectRatio: AspectRatio = .original

    public init(
        rect: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1),
        angle: Double = 0,
        quarterTurns: Int = 0,
        flipHorizontal: Bool = false,
        aspectRatio: AspectRatio = .original
    ) {
        self.rect = rect
        self.angle = angle
        self.quarterTurns = quarterTurns
        self.flipHorizontal = flipHorizontal
        self.aspectRatio = aspectRatio
    }

    public static let none = CropSettings()

    public var isIdentityRect: Bool {
        abs(rect.origin.x) < 1e-6 &&
        abs(rect.origin.y) < 1e-6 &&
        abs(rect.size.width - 1) < 1e-6 &&
        abs(rect.size.height - 1) < 1e-6
    }

    public var hasTransformGeometry: Bool {
        ((quarterTurns % 4) + 4) % 4 != 0 || flipHorizontal || abs(angle) > 1e-6
    }

    public var isIdentity: Bool {
        !hasTransformGeometry && isIdentityRect
    }
}

public enum ColorGradingZone: String, Codable, CaseIterable, Identifiable, Sendable {
    case shadows, midtones, highlights, global

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .shadows: "Shadows"
        case .midtones: "Midtones"
        case .highlights: "Highlights"
        case .global: "Global"
        }
    }
}

public enum ColorGradingViewMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case threeWay, shadows, midtones, highlights, global

    public var id: String { rawValue }

    public var singleZone: ColorGradingZone? {
        switch self {
        case .threeWay: nil
        case .shadows: .shadows
        case .midtones: .midtones
        case .highlights: .highlights
        case .global: .global
        }
    }

    public var displayName: String {
        switch self {
        case .threeWay: "3-Way"
        case .shadows: "Shadows"
        case .midtones: "Midtones"
        case .highlights: "Highlights"
        case .global: "Global"
        }
    }
}

public struct ColorWheelSettings: Codable, Equatable, Sendable {
    public var hue: Double
    public var saturation: Double
    public var luminance: Double
    public var isEnabled: Bool

    public init(
        hue: Double = 0.0,
        saturation: Double = 0.0,
        luminance: Double = 0.0,
        isEnabled: Bool = true
    ) {
        let wrappedHue = hue.truncatingRemainder(dividingBy: 360.0)
        self.hue = wrappedHue < 0 ? wrappedHue + 360.0 : wrappedHue
        self.saturation = min(100.0, max(0.0, saturation))
        self.luminance = min(100.0, max(-100.0, luminance))
        self.isEnabled = isEnabled
    }

    public static let `default` = ColorWheelSettings()

    public var hasAdjustment: Bool {
        abs(saturation) > 1e-4 || abs(luminance) > 1e-4
    }

    public var hasActiveEffect: Bool {
        isEnabled && hasAdjustment
    }

    public var isDefault: Bool {
        self == .default
    }

    private enum CodingKeys: String, CodingKey {
        case hue, saturation, luminance, isEnabled
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rawHue = try c.decodeIfPresent(Double.self, forKey: .hue) ?? 0.0
        let rawSat = try c.decodeIfPresent(Double.self, forKey: .saturation) ?? 0.0
        let rawLum = try c.decodeIfPresent(Double.self, forKey: .luminance) ?? 0.0
        let enabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        self.init(hue: rawHue, saturation: rawSat, luminance: rawLum, isEnabled: enabled)
    }
}

public struct ColorGradingSettings: Codable, Equatable, Sendable {
    public var isEnabled: Bool
    public var shadows: ColorWheelSettings
    public var midtones: ColorWheelSettings
    public var highlights: ColorWheelSettings
    public var global: ColorWheelSettings
    public var blending: Double
    public var balance: Double

    public init(
        isEnabled: Bool = true,
        shadows: ColorWheelSettings = .default,
        midtones: ColorWheelSettings = .default,
        highlights: ColorWheelSettings = .default,
        global: ColorWheelSettings = .default,
        blending: Double = 50.0,
        balance: Double = 0.0
    ) {
        self.isEnabled = isEnabled
        self.shadows = shadows
        self.midtones = midtones
        self.highlights = highlights
        self.global = global
        self.blending = min(100.0, max(0.0, blending))
        self.balance = min(100.0, max(-100.0, balance))
    }

    public static let `default` = ColorGradingSettings()

    public subscript(zone: ColorGradingZone) -> ColorWheelSettings {
        get {
            switch zone {
            case .shadows: shadows
            case .midtones: midtones
            case .highlights: highlights
            case .global: global
            }
        }
        set {
            switch zone {
            case .shadows: shadows = newValue
            case .midtones: midtones = newValue
            case .highlights: highlights = newValue
            case .global: global = newValue
            }
        }
    }

    public var hasActiveEffect: Bool {
        isEnabled && (
            shadows.hasActiveEffect ||
            midtones.hasActiveEffect ||
            highlights.hasActiveEffect ||
            global.hasActiveEffect
        )
    }

    public var isModified: Bool {
        self != .default
    }

    public mutating func resetZone(_ zone: ColorGradingZone) {
        self[zone] = .default
    }

    private enum CodingKeys: String, CodingKey {
        case isEnabled, shadows, midtones, highlights, global, blending, balance
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let enabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        let sh = try c.decodeIfPresent(ColorWheelSettings.self, forKey: .shadows) ?? .default
        let mid = try c.decodeIfPresent(ColorWheelSettings.self, forKey: .midtones) ?? .default
        let hi = try c.decodeIfPresent(ColorWheelSettings.self, forKey: .highlights) ?? .default
        let gl = try c.decodeIfPresent(ColorWheelSettings.self, forKey: .global) ?? .default
        let blend = try c.decodeIfPresent(Double.self, forKey: .blending) ?? 50.0
        let bal = try c.decodeIfPresent(Double.self, forKey: .balance) ?? 0.0
        self.init(
            isEnabled: enabled,
            shadows: sh,
            midtones: mid,
            highlights: hi,
            global: gl,
            blending: blend,
            balance: bal
        )
    }
}

public struct DetailSettings: Equatable, Sendable {
    public var isEnabled: Bool
    public var sharpeningAmount: Double
    public var sharpeningRadius: Double
    public var sharpeningDetail: Double
    public var sharpeningMasking: Double
    public var luminanceNoiseReduction: Double
    public var luminanceNoiseDetail: Double
    public var luminanceNoiseContrast: Double
    public var colorNoiseReduction: Double
    public var colorNoiseDetail: Double
    public var colorNoiseSmoothness: Double

    public init(
        isEnabled: Bool = true,
        sharpeningAmount: Double = 0.0,
        sharpeningRadius: Double = 1.0,
        sharpeningDetail: Double = 25.0,
        sharpeningMasking: Double = 0.0,
        luminanceNoiseReduction: Double = 0.0,
        luminanceNoiseDetail: Double = 50.0,
        luminanceNoiseContrast: Double = 0.0,
        colorNoiseReduction: Double = 0.0,
        colorNoiseDetail: Double = 50.0,
        colorNoiseSmoothness: Double = 50.0
    ) {
        self.isEnabled = isEnabled
        self.sharpeningAmount = min(150.0, max(0.0, sharpeningAmount))
        self.sharpeningRadius = min(3.0, max(0.5, sharpeningRadius))
        self.sharpeningDetail = min(100.0, max(0.0, sharpeningDetail))
        self.sharpeningMasking = min(100.0, max(0.0, sharpeningMasking))
        self.luminanceNoiseReduction = min(100.0, max(0.0, luminanceNoiseReduction))
        self.luminanceNoiseDetail = min(100.0, max(0.0, luminanceNoiseDetail))
        self.luminanceNoiseContrast = min(100.0, max(0.0, luminanceNoiseContrast))
        self.colorNoiseReduction = min(100.0, max(0.0, colorNoiseReduction))
        self.colorNoiseDetail = min(100.0, max(0.0, colorNoiseDetail))
        self.colorNoiseSmoothness = min(100.0, max(0.0, colorNoiseSmoothness))
    }

    public static let `default` = DetailSettings()

    public var hasActiveColorNR: Bool {
        isEnabled && colorNoiseReduction > 0.05
    }

    public var hasActiveLuminanceNR: Bool {
        isEnabled && luminanceNoiseReduction > 0.05
    }

    public var hasActiveSharpening: Bool {
        isEnabled && sharpeningAmount > 0.05
    }

    public var hasActiveEffect: Bool {
        hasActiveColorNR || hasActiveLuminanceNR || hasActiveSharpening
    }

    public var isModified: Bool {
        self != .default
    }

    public static func recommendedDenoise(
        forISO iso: Int?,
        isNativeRAW: Bool
    ) -> (
        luminance: Double,
        lumDetail: Double,
        lumContrast: Double,
        color: Double,
        colorDetail: Double,
        colorSmoothness: Double
    ) {
        let baseColor = isNativeRAW ? 25.0 : 12.0
        guard let iso else {
            return (
                luminance: isNativeRAW ? 15.0 : 10.0,
                lumDetail: 50.0,
                lumContrast: 0.0,
                color: baseColor,
                colorDetail: 50.0,
                colorSmoothness: 50.0
            )
        }
        switch iso {
        case ...200:
            return (isNativeRAW ? 8.0 : 4.0, 55.0, 0.0, isNativeRAW ? 20.0 : 10.0, 50.0, 50.0)
        case 201...400:
            return (14.0, 50.0, 0.0, 25.0, 50.0, 50.0)
        case 401...800:
            return (22.0, 50.0, 4.0, 28.0, 50.0, 52.0)
        case 801...1600:
            return (34.0, 48.0, 8.0, 32.0, 50.0, 55.0)
        case 1601...3200:
            return (48.0, 45.0, 12.0, 38.0, 50.0, 58.0)
        case 3201...6400:
            return (62.0, 42.0, 16.0, 45.0, 48.0, 62.0)
        case 6401...12800:
            return (76.0, 38.0, 20.0, 54.0, 45.0, 66.0)
        default:
            return (88.0, 35.0, 24.0, 65.0, 42.0, 72.0)
        }
    }
}

public struct EditSettings: Codable, Equatable, Sendable {
    public var version: Int = 1
    public var temperature: Double? = nil
    public var tint: Double? = nil
    public var exposure: Double = 0.0
    public var contrast: Double = 0.0
    public var highlights: Double = 0.0
    public var shadows: Double = 0.0
    public var whites: Double = 0.0
    public var blacks: Double = 0.0
    public var texture: Double = 0.0
    public var clarity: Double = 0.0
    public var dehaze: Double = 0.0
    public var vibrance: Double = 0.0
    public var saturation: Double = 0.0
    public var toneCurve: ToneCurve = .linear
    public var colorMixerEnabled: Bool = true
    public var hsl: HSLAdjustments = HSLAdjustments()
    public var pointColorSwatches: [PointColorSwatch] = []
    public var colorGrading: ColorGradingSettings = .default
    public var detailEnabled: Bool = true
    public var sharpening: Double = 0.0
    public var sharpeningRadius: Double = 1.0
    public var sharpeningDetail: Double = 25.0
    public var sharpeningMasking: Double = 0.0
    public var luminanceNoiseReduction: Double = 0.0
    public var luminanceNoiseDetail: Double = 50.0
    public var luminanceNoiseContrast: Double = 0.0
    public var colorNoiseReduction: Double = 0.0
    public var colorNoiseDetail: Double = 50.0
    public var colorNoiseSmoothness: Double = 50.0
    public var lensCorrection: Bool = true
    public var lensProfileID: String? = nil
    public var removeChromaticAberration: Bool = true
    public var lensDistortionAmount: Double = 100.0
    public var lensVignettingAmount: Double = 100.0
    public var vignetteAmount: Double = 0.0
    public var grainAmount: Double = 0.0
    public var bloomAmount: Double = 0.0
    public var crop: CropSettings = .none
    public var masks: [MaskLayer] = []
    public var liquify: PhotoLiquifySettings = .default
    public var aiDenoise: PhotoAIDenoiseSettings = .default

    public init() {}

    public static let `default` = EditSettings()

    public var isDefault: Bool {
        self == Self.default
    }

    public var hasActiveColorMixerAdjustment: Bool {
        colorMixerEnabled && (!hsl.isIdentity || pointColorSwatches.contains(where: \.hasActiveShift))
    }

    public var isColorMixerModified: Bool {
        !colorMixerEnabled || !hsl.isIdentity || !pointColorSwatches.isEmpty
    }

    public var detail: DetailSettings {
        get {
            DetailSettings(
                isEnabled: detailEnabled,
                sharpeningAmount: sharpening,
                sharpeningRadius: sharpeningRadius,
                sharpeningDetail: sharpeningDetail,
                sharpeningMasking: sharpeningMasking,
                luminanceNoiseReduction: luminanceNoiseReduction,
                luminanceNoiseDetail: luminanceNoiseDetail,
                luminanceNoiseContrast: luminanceNoiseContrast,
                colorNoiseReduction: colorNoiseReduction,
                colorNoiseDetail: colorNoiseDetail,
                colorNoiseSmoothness: colorNoiseSmoothness
            )
        }
        set {
            detailEnabled = newValue.isEnabled
            sharpening = newValue.sharpeningAmount
            sharpeningRadius = newValue.sharpeningRadius
            sharpeningDetail = newValue.sharpeningDetail
            sharpeningMasking = newValue.sharpeningMasking
            luminanceNoiseReduction = newValue.luminanceNoiseReduction
            luminanceNoiseDetail = newValue.luminanceNoiseDetail
            luminanceNoiseContrast = newValue.luminanceNoiseContrast
            colorNoiseReduction = newValue.colorNoiseReduction
            colorNoiseDetail = newValue.colorNoiseDetail
            colorNoiseSmoothness = newValue.colorNoiseSmoothness
        }
    }

    private enum CodingKeys: String, CodingKey {
        case version
        case temperature, tint, exposure, contrast
        case highlights, shadows, whites, blacks
        case texture, clarity, dehaze, vibrance, saturation
        case toneCurve, colorMixerEnabled, hsl, pointColorSwatches, colorGrading
        case detailEnabled
        case sharpening, sharpeningRadius, sharpeningDetail, sharpeningMasking
        case luminanceNoiseReduction, luminanceNoiseDetail, luminanceNoiseContrast
        case colorNoiseReduction, colorNoiseDetail, colorNoiseSmoothness
        case lensCorrection
        case lensProfileID, removeChromaticAberration, lensDistortionAmount, lensVignettingAmount
        case vignetteAmount, grainAmount, bloomAmount
        case crop
        case masks
        case liquify
        case aiDenoise
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        self.temperature = try c.decodeIfPresent(Double.self, forKey: .temperature)
        self.tint = try c.decodeIfPresent(Double.self, forKey: .tint)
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
        self.toneCurve = try c.decodeIfPresent(ToneCurve.self, forKey: .toneCurve) ?? .linear
        self.colorMixerEnabled = try c.decodeIfPresent(Bool.self, forKey: .colorMixerEnabled) ?? true
        self.hsl = try c.decodeIfPresent(HSLAdjustments.self, forKey: .hsl) ?? HSLAdjustments()
        let decodedSwatches = try c.decodeIfPresent([PointColorSwatch].self, forKey: .pointColorSwatches) ?? []
        self.pointColorSwatches = Array(decodedSwatches.prefix(PointColorSwatch.maxSwatches))
        self.colorGrading = try c.decodeIfPresent(ColorGradingSettings.self, forKey: .colorGrading) ?? .default
        self.detailEnabled = try c.decodeIfPresent(Bool.self, forKey: .detailEnabled) ?? true
        self.sharpening = min(150.0, max(0.0, try c.decodeIfPresent(Double.self, forKey: .sharpening) ?? 0.0))
        self.sharpeningRadius = min(3.0, max(0.5, try c.decodeIfPresent(Double.self, forKey: .sharpeningRadius) ?? 1.0))
        self.sharpeningDetail = min(100.0, max(0.0, try c.decodeIfPresent(Double.self, forKey: .sharpeningDetail) ?? 25.0))
        self.sharpeningMasking = min(100.0, max(0.0, try c.decodeIfPresent(Double.self, forKey: .sharpeningMasking) ?? 0.0))
        self.luminanceNoiseReduction = min(100.0, max(0.0, try c.decodeIfPresent(Double.self, forKey: .luminanceNoiseReduction) ?? 0.0))
        self.luminanceNoiseDetail = min(100.0, max(0.0, try c.decodeIfPresent(Double.self, forKey: .luminanceNoiseDetail) ?? 50.0))
        self.luminanceNoiseContrast = min(100.0, max(0.0, try c.decodeIfPresent(Double.self, forKey: .luminanceNoiseContrast) ?? 0.0))
        self.colorNoiseReduction = min(100.0, max(0.0, try c.decodeIfPresent(Double.self, forKey: .colorNoiseReduction) ?? 0.0))
        self.colorNoiseDetail = min(100.0, max(0.0, try c.decodeIfPresent(Double.self, forKey: .colorNoiseDetail) ?? 50.0))
        self.colorNoiseSmoothness = min(100.0, max(0.0, try c.decodeIfPresent(Double.self, forKey: .colorNoiseSmoothness) ?? 50.0))
        self.lensCorrection = try c.decodeIfPresent(Bool.self, forKey: .lensCorrection) ?? true
        self.lensProfileID = try c.decodeIfPresent(String.self, forKey: .lensProfileID)
        self.removeChromaticAberration = try c.decodeIfPresent(Bool.self, forKey: .removeChromaticAberration) ?? true
        self.lensDistortionAmount = try c.decodeIfPresent(Double.self, forKey: .lensDistortionAmount) ?? 100.0
        self.lensVignettingAmount = try c.decodeIfPresent(Double.self, forKey: .lensVignettingAmount) ?? 100.0
        self.vignetteAmount = try c.decodeIfPresent(Double.self, forKey: .vignetteAmount) ?? 0.0
        self.grainAmount = try c.decodeIfPresent(Double.self, forKey: .grainAmount) ?? 0.0
        self.bloomAmount = min(100.0, max(0.0, try c.decodeIfPresent(Double.self, forKey: .bloomAmount) ?? 0.0))
        self.crop = try c.decodeIfPresent(CropSettings.self, forKey: .crop) ?? .none
        self.masks = try c.decodeIfPresent([MaskLayer].self, forKey: .masks) ?? []
        self.liquify = try c.decodeIfPresent(PhotoLiquifySettings.self, forKey: .liquify) ?? .default
        self.aiDenoise = try c.decodeIfPresent(PhotoAIDenoiseSettings.self, forKey: .aiDenoise) ?? .default
    }
}

public enum PickFlag: String, Codable, Sendable {
    case none, pick, reject
}

public struct SidecarDocument: Codable, Equatable, Sendable {
    public var settings: EditSettings
    public var rating: Int
    public var flag: PickFlag

    public init(settings: EditSettings = EditSettings(), rating: Int = 0, flag: PickFlag = .none) {
        self.settings = settings
        self.rating = rating
        self.flag = flag
    }
}

public enum RenderQuality: Sendable, Equatable {
    case preview(maxPixelSize: Int)
    case full
}

public enum ExportFormat: String, Codable, CaseIterable, Sendable {
    case jpeg, heic, tiff16, png
}

public enum ExportColorSpace: String, Codable, CaseIterable, Sendable {
    case sRGB, displayP3, adobeRGB
}

public enum ExportFrameStyle: String, Codable, CaseIterable, Identifiable, Sendable {
    case none
    case minimalWhiteEXIF
    case darkBarEXIF
    case polaroidWhite

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .none: "无相框"
        case .minimalWhiteEXIF: "极简白边 EXIF"
        case .darkBarEXIF: "暗色底栏 EXIF"
        case .polaroidWhite: "纯白画框"
        }
    }

    public var supportsEXIFText: Bool {
        self == .minimalWhiteEXIF || self == .darkBarEXIF
    }
}

public enum ExportAspectFitPreset: String, Codable, CaseIterable, Identifiable, Sendable {
    case original
    case xiaohongshu3x4
    case instagram4x5

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .original: "原图比例"
        case .xiaohongshu3x4: "小红书 3:4 留白"
        case .instagram4x5: "Instagram 4:5 留白"
        }
    }

    public var targetAspectRatio: CGFloat? {
        switch self {
        case .original: nil
        case .xiaohongshu3x4: 3.0 / 4.0
        case .instagram4x5: 4.0 / 5.0
        }
    }
}

public struct ExportOptions: Codable, Equatable, Sendable {
    public var format: ExportFormat = .jpeg
    public var quality: Double = 0.9
    public var colorSpace: ExportColorSpace = .sRGB
    public var longEdge: Int? = nil
    public var includeMetadata: Bool = true
    public var filenameSuffix: String = ""
    public var frameStyle: ExportFrameStyle = .none
    public var showEXIFInFrame: Bool = true
    public var watermarkText: String = ""
    public var targetAspectFit: ExportAspectFitPreset = .original

    public init() {}
}

public struct EditSettingsSyncOptions: Equatable, Sendable {
    public var whiteBalance: Bool = true
    public var basicTone: Bool = true
    public var toneCurve: Bool = true
    public var hsl: Bool = true
    public var colorGrading: Bool = true
    public var detail: Bool = true
    public var opticsAndEffects: Bool = true
    public var crop: Bool = false
    public var masks: Bool = false
    public var liquifyAI: Bool = false

    public init(
        whiteBalance: Bool = true,
        basicTone: Bool = true,
        toneCurve: Bool = true,
        hsl: Bool = true,
        colorGrading: Bool = true,
        detail: Bool = true,
        opticsAndEffects: Bool = true,
        crop: Bool = false,
        masks: Bool = false,
        liquifyAI: Bool = false
    ) {
        self.whiteBalance = whiteBalance
        self.basicTone = basicTone
        self.toneCurve = toneCurve
        self.hsl = hsl
        self.colorGrading = colorGrading
        self.detail = detail
        self.opticsAndEffects = opticsAndEffects
        self.crop = crop
        self.masks = masks
        self.liquifyAI = liquifyAI
    }

    public var hasAnySelected: Bool {
        whiteBalance || basicTone || toneCurve || hsl || colorGrading || detail || opticsAndEffects || crop || masks || liquifyAI
    }

    public func applying(from source: EditSettings, to target: EditSettings) -> EditSettings {
        var result = target
        if whiteBalance {
            result.temperature = source.temperature
            result.tint = source.tint
        }
        if basicTone {
            result.exposure = source.exposure
            result.contrast = source.contrast
            result.highlights = source.highlights
            result.shadows = source.shadows
            result.whites = source.whites
            result.blacks = source.blacks
            result.texture = source.texture
            result.clarity = source.clarity
            result.dehaze = source.dehaze
            result.vibrance = source.vibrance
            result.saturation = source.saturation
        }
        if toneCurve {
            result.toneCurve = source.toneCurve
        }
        if hsl {
            result.colorMixerEnabled = source.colorMixerEnabled
            result.hsl = source.hsl
            result.pointColorSwatches = Array(source.pointColorSwatches.prefix(PointColorSwatch.maxSwatches))
        }
        if colorGrading {
            result.colorGrading = source.colorGrading
        }
        if detail {
            result.detail = source.detail
            result.aiDenoise = source.aiDenoise
        }
        if opticsAndEffects {
            result.lensCorrection = source.lensCorrection
            result.lensProfileID = source.lensProfileID
            result.removeChromaticAberration = source.removeChromaticAberration
            result.lensDistortionAmount = source.lensDistortionAmount
            result.lensVignettingAmount = source.lensVignettingAmount
            result.vignetteAmount = source.vignetteAmount
            result.grainAmount = source.grainAmount
            result.bloomAmount = source.bloomAmount
        }
        if crop {
            result.crop = source.crop
        }
        if masks {
            result.masks = source.masks
        }
        if liquifyAI {
            result.liquify.isEnabled = source.liquify.isEnabled
            result.liquify.protectBackground = source.liquify.protectBackground
            if let faceTemplate = source.liquify.primaryFaceSliderTemplate {
                for idx in result.liquify.faceAdjustments.indices {
                    result.liquify.faceAdjustments[idx].applySliders(from: faceTemplate)
                }
            }
            if let bodyTemplate = source.liquify.primaryBodySliderTemplate {
                for idx in result.liquify.bodyAdjustments.indices {
                    result.liquify.bodyAdjustments[idx].applySliders(from: bodyTemplate)
                }
            }
        }
        return result
    }
}

public struct Preset: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var category: String
    public var settings: EditSettings

    public init(id: String, name: String, category: String = "Classic", settings: EditSettings) {
        self.id = id
        self.name = name
        self.category = category
        self.settings = settings
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, category, settings
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(String.self, forKey: .id)
        self.name = try c.decode(String.self, forKey: .name)
        self.category = try c.decodeIfPresent(String.self, forKey: .category) ?? "Classic"
        self.settings = try c.decode(EditSettings.self, forKey: .settings)
    }
}
