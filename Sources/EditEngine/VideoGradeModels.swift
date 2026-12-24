import Foundation

/// Camera/source encoding of a clip (transfer function + gamut + YCbCr matrix family).
public enum VideoInputColorSpace: String, Codable, CaseIterable, Identifiable, Sendable {
    case rec709
    case rec2020
    case appleLog
    case canonLog3CinemaGamut
    case canonLog3Rec2020Gamut
    case canonLog3Rec709Gamut

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .rec709: "Rec.709"
        case .rec2020: "Rec.2020"
        case .appleLog: "Apple Log / BT.2020"
        case .canonLog3CinemaGamut: "Canon Log 3 / Cinema Gamut"
        case .canonLog3Rec2020Gamut: "Canon Log 3 / BT.2020 Gamut"
        case .canonLog3Rec709Gamut: "Canon Log 3 / BT.709 Gamut"
        }
    }

    public var isLog: Bool {
        switch self {
        case .appleLog, .canonLog3CinemaGamut, .canonLog3Rec2020Gamut, .canonLog3Rec709Gamut: true
        case .rec709, .rec2020: false
        }
    }

    public var logBadgeText: String? {
        switch self {
        case .appleLog: "Apple Log"
        case .canonLog3CinemaGamut, .canonLog3Rec2020Gamut, .canonLog3Rec709Gamut: "C-Log3"
        case .rec709, .rec2020: nil
        }
    }
}

/// Display-referred viewing/delivery space the grade is encoded into.
public enum VideoOutputColorSpace: String, Codable, CaseIterable, Identifiable, Sendable {
    case rec709
    case displayP3

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .rec709: "Rec.709"
        case .displayP3: "Display P3"
        }
    }
}

/// Where the 3D LUT is applied relative to the color space transform (CST).
public enum LUTPlacement: String, Codable, CaseIterable, Identifiable, Sendable {
    /// LUT consumes the camera-encoded signal (e.g. a C-Log3 -> Rec.709 technical LUT) and replaces the CST.
    case cameraInput
    /// LUT consumes the output-encoded signal after the CST (creative look LUT).
    case outputLook

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .cameraInput: "Camera Input (Technical)"
        case .outputLook: "Output Look (Creative)"
        }
    }
}

public enum LUTInterpolation: String, Codable, CaseIterable, Identifiable, Sendable {
    case tetrahedral
    case trilinear

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .tetrahedral: "Tetrahedral"
        case .trilinear: "Trilinear"
        }
    }
}

/// Optional highlight compression applied after linear gamut mapping when decoding scene-referred Log inputs.
public enum VideoToneMapping: String, Codable, CaseIterable, Identifiable, Sendable {
    /// Pure colorimetric CST without highlight compression.
    case none
    /// C2-continuous tanh shoulder above linear 0.75 preserving 0..0.75 (including 18% grey) identically.
    case softRollOff

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .none: "Off (Exact CST)"
        case .softRollOff: "Highlight Roll-Off"
        }
    }
}

/// Path-only reference to a `.cube` file; the LUT file itself is never copied.
public struct VideoLUTReference: Codable, Equatable, Hashable, Sendable {
    public var originalPath: String
    public var bookmarkData: Data?

    public init(originalPath: String, bookmarkData: Data? = nil) {
        self.originalPath = originalPath
        self.bookmarkData = bookmarkData
    }

    public var displayName: String {
        URL(fileURLWithPath: originalPath).deletingPathExtension().lastPathComponent
    }
}

/// RGB offset + master luminance for a single DaVinci-style Lift/Gamma/Gain wheel.
public struct ColorWheelValue: Codable, Equatable, Sendable {
    public static let valueRange: ClosedRange<Double> = -1.0...1.0
    private static let sqrt3: Double = 1.7320508075688772
    private static let sin60: Double = 0.8660254037844386

    public var red: Double
    public var green: Double
    public var blue: Double
    public var master: Double

    public static let zero = ColorWheelValue()

    public var isZero: Bool { self == .zero }

    public init(red: Double = 0, green: Double = 0, blue: Double = 0, master: Double = 0) {
        self.red = Self.clamp(red)
        self.green = Self.clamp(green)
        self.blue = Self.clamp(blue)
        self.master = Self.clamp(master)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.red = Self.clamp(try container.decodeIfPresent(Double.self, forKey: .red) ?? 0)
        self.green = Self.clamp(try container.decodeIfPresent(Double.self, forKey: .green) ?? 0)
        self.blue = Self.clamp(try container.decodeIfPresent(Double.self, forKey: .blue) ?? 0)
        self.master = Self.clamp(try container.decodeIfPresent(Double.self, forKey: .master) ?? 0)
    }

    /// Projects RGB offsets onto the SwiftUI `AngularGradient` disc (0° = 3 o'clock Red, clockwise).
    public var wheelOffset: (x: Double, y: Double) {
        let x = (2.0 * red - green - blue) / 3.0
        let y = (green - blue) / Self.sqrt3
        return (x, y)
    }

    /// Sets zero-sum RGB offsets from normalized disc coordinates clamped to the unit circle.
    public mutating func setWheelOffset(x: Double, y: Double) {
        guard x.isFinite, y.isFinite else { return }
        let radius = hypot(x, y)
        let cx = radius > 1.0 ? (x / radius) : x
        let cy = radius > 1.0 ? (y / radius) : y
        self.red = Self.clamp(cx)
        self.green = Self.clamp(-0.5 * cx + Self.sin60 * cy)
        self.blue = Self.clamp(-0.5 * cx - Self.sin60 * cy)
    }

    public mutating func resetRGB() {
        red = 0
        green = 0
        blue = 0
    }

    private static func clamp(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        return min(max(value, valueRange.lowerBound), valueRange.upperBound)
    }
}

/// Primary color grading controls (Basic sliders + 3-Way Lift/Gamma/Gain wheels) applied in linear space.
public struct PrimaryGradeSettings: Codable, Equatable, Sendable {
    public static let exposureRange: ClosedRange<Double> = -4.0...4.0
    public static let percentRange: ClosedRange<Double> = -100.0...100.0

    public var exposure: Double
    public var contrast: Double
    public var highlights: Double
    public var shadows: Double
    public var temperature: Double
    public var tint: Double
    public var saturation: Double
    public var lift: ColorWheelValue
    public var gamma: ColorWheelValue
    public var gain: ColorWheelValue

    public static let `default` = PrimaryGradeSettings()

    public var isDefault: Bool { self == .default }

    public var isBasicModified: Bool {
        exposure != 0 || contrast != 0 || highlights != 0 ||
            shadows != 0 || temperature != 0 || tint != 0 || saturation != 0
    }

    public var areWheelsModified: Bool {
        !lift.isZero || !gamma.isZero || !gain.isZero
    }

    public init(
        exposure: Double = 0,
        contrast: Double = 0,
        highlights: Double = 0,
        shadows: Double = 0,
        temperature: Double = 0,
        tint: Double = 0,
        saturation: Double = 0,
        lift: ColorWheelValue = .zero,
        gamma: ColorWheelValue = .zero,
        gain: ColorWheelValue = .zero
    ) {
        self.exposure = Self.clamp(exposure, to: Self.exposureRange)
        self.contrast = Self.clamp(contrast, to: Self.percentRange)
        self.highlights = Self.clamp(highlights, to: Self.percentRange)
        self.shadows = Self.clamp(shadows, to: Self.percentRange)
        self.temperature = Self.clamp(temperature, to: Self.percentRange)
        self.tint = Self.clamp(tint, to: Self.percentRange)
        self.saturation = Self.clamp(saturation, to: Self.percentRange)
        self.lift = lift
        self.gamma = gamma
        self.gain = gain
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.exposure = Self.clamp(try container.decodeIfPresent(Double.self, forKey: .exposure) ?? 0, to: Self.exposureRange)
        self.contrast = Self.clamp(try container.decodeIfPresent(Double.self, forKey: .contrast) ?? 0, to: Self.percentRange)
        self.highlights = Self.clamp(try container.decodeIfPresent(Double.self, forKey: .highlights) ?? 0, to: Self.percentRange)
        self.shadows = Self.clamp(try container.decodeIfPresent(Double.self, forKey: .shadows) ?? 0, to: Self.percentRange)
        self.temperature = Self.clamp(try container.decodeIfPresent(Double.self, forKey: .temperature) ?? 0, to: Self.percentRange)
        self.tint = Self.clamp(try container.decodeIfPresent(Double.self, forKey: .tint) ?? 0, to: Self.percentRange)
        self.saturation = Self.clamp(try container.decodeIfPresent(Double.self, forKey: .saturation) ?? 0, to: Self.percentRange)
        self.lift = try container.decodeIfPresent(ColorWheelValue.self, forKey: .lift) ?? .zero
        self.gamma = try container.decodeIfPresent(ColorWheelValue.self, forKey: .gamma) ?? .zero
        self.gain = try container.decodeIfPresent(ColorWheelValue.self, forKey: .gain) ?? .zero
    }

    public mutating func resetBasic() {
        exposure = 0
        contrast = 0
        highlights = 0
        shadows = 0
        temperature = 0
        tint = 0
        saturation = 0
    }

    public mutating func resetWheels() {
        lift = .zero
        gamma = .zero
        gain = .zero
    }

    private static func clamp(_ value: Double, to range: ClosedRange<Double>) -> Double {
        guard value.isFinite else { return 0 }
        return min(max(value, range.lowerBound), range.upperBound)
    }
}

/// Aspect ratio presets for non-destructive Video `TimelineClip` crop.
public enum VideoCropAspectRatio: String, Codable, CaseIterable, Identifiable, Sendable {
    case original
    case ratio16x9
    case ratio9x16
    case ratio4x3
    case ratio1x1
    case ratio235x1
    case free

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .original: "Original"
        case .ratio16x9: "16:9"
        case .ratio9x16: "9:16"
        case .ratio4x3: "4:3"
        case .ratio1x1: "1:1"
        case .ratio235x1: "2.35:1"
        case .free: "Free"
        }
    }

    public func targetRatio(sourceAspect: Double) -> Double? {
        let safeSource = (sourceAspect.isFinite && sourceAspect > 0.01) ? sourceAspect : (16.0 / 9.0)
        switch self {
        case .original: return safeSource
        case .ratio16x9: return 16.0 / 9.0
        case .ratio9x16: return 9.0 / 16.0
        case .ratio4x3: return 4.0 / 3.0
        case .ratio1x1: return 1.0
        case .ratio235x1: return 2.35
        case .free: return nil
        }
    }
}

/// Normalized `[0, 1]` upright display-space crop rectangle persisted per `TimelineClip`.
public struct VideoCropSettings: Codable, Equatable, Sendable {
    public static let minimumExtent: Double = 0.05
    public static let full = VideoCropSettings()

    public var minX: Double
    public var minY: Double
    public var width: Double
    public var height: Double
    public var aspectPreset: VideoCropAspectRatio

    public var isDefault: Bool {
        !isCropped && aspectPreset == .original
    }

    public var isCropped: Bool {
        minX > 1e-4 || minY > 1e-4 || width < (1.0 - 1e-4) || height < (1.0 - 1e-4)
    }

    public var leftInset: Double { minX }
    public var rightInset: Double { max(0, 1.0 - minX - width) }
    public var topInset: Double { minY }
    public var bottomInset: Double { max(0, 1.0 - minY - height) }

    public init(
        minX: Double = 0,
        minY: Double = 0,
        width: Double = 1,
        height: Double = 1,
        aspectPreset: VideoCropAspectRatio = .original
    ) {
        let clampedX = Self.clamp01(minX, fallback: 0)
        let clampedY = Self.clamp01(minY, fallback: 0)
        let maxW = max(Self.minimumExtent, 1.0 - clampedX)
        let maxH = max(Self.minimumExtent, 1.0 - clampedY)
        let safeX = min(clampedX, 1.0 - Self.minimumExtent)
        let safeY = min(clampedY, 1.0 - Self.minimumExtent)
        let clampedW = min(max(Self.clamp01(width, fallback: 1), Self.minimumExtent), min(1.0 - safeX, maxW))
        let clampedH = min(max(Self.clamp01(height, fallback: 1), Self.minimumExtent), min(1.0 - safeY, maxH))
        self.minX = safeX
        self.minY = safeY
        self.width = clampedW
        self.height = clampedH
        self.aspectPreset = aspectPreset
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let x = try container.decodeIfPresent(Double.self, forKey: .minX) ?? 0
        let y = try container.decodeIfPresent(Double.self, forKey: .minY) ?? 0
        let w = try container.decodeIfPresent(Double.self, forKey: .width) ?? 1
        let h = try container.decodeIfPresent(Double.self, forKey: .height) ?? 1
        let preset = try container.decodeIfPresent(VideoCropAspectRatio.self, forKey: .aspectPreset) ?? .original
        self.init(minX: x, minY: y, width: w, height: h, aspectPreset: preset)
    }

    public static func centered(for preset: VideoCropAspectRatio, sourceAspect: Double) -> VideoCropSettings {
        guard preset != .original else { return .full }
        let safeSource = (sourceAspect.isFinite && sourceAspect > 0.01) ? sourceAspect : (16.0 / 9.0)
        guard let desiredAspect = preset.targetRatio(sourceAspect: safeSource) else {
            return VideoCropSettings(minX: 0, minY: 0, width: 1, height: 1, aspectPreset: .free)
        }
        let normW: Double
        let normH: Double
        if desiredAspect >= safeSource {
            normW = 1.0
            normH = min(1.0, max(minimumExtent, safeSource / desiredAspect))
        } else {
            normH = 1.0
            normW = min(1.0, max(minimumExtent, desiredAspect / safeSource))
        }
        return VideoCropSettings(
            minX: (1.0 - normW) * 0.5,
            minY: (1.0 - normH) * 0.5,
            width: normW,
            height: normH,
            aspectPreset: preset
        )
    }

    public func croppedDimensions(sourceWidth: Int, sourceHeight: Int) -> (width: Int, height: Int) {
        let rawW = max(2, Int((Double(max(2, sourceWidth)) * width).rounded()))
        let rawH = max(2, Int((Double(max(2, sourceHeight)) * height).rounded()))
        return (max(2, rawW - (rawW % 2)), max(2, rawH - (rawH % 2)))
    }

    private static func clamp01(_ value: Double, fallback: Double) -> Double {
        guard value.isFinite else { return fallback }
        return min(max(value, 0), 1)
    }
}

/// Per-stage bypass bitmask for the linear Color pipeline (`Primary -> Curves -> HSL -> Mask -> LUT`).
public struct VideoPipelineBypassFlags: OptionSet, Codable, Equatable, Hashable, Sendable {
    public let rawValue: UInt32

    public init(rawValue: UInt32) {
        self.rawValue = rawValue
    }

    public static let primary = VideoPipelineBypassFlags(rawValue: 1 << 0)
    public static let curves  = VideoPipelineBypassFlags(rawValue: 1 << 1)
    public static let hsl     = VideoPipelineBypassFlags(rawValue: 1 << 2)
    public static let mask    = VideoPipelineBypassFlags(rawValue: 1 << 3)
    public static let lut     = VideoPipelineBypassFlags(rawValue: 1 << 4)
}

/// Control point in `[0, 1]` perceptual grading space for `VideoCurvesSettings`.
public struct VideoCurvePoint: Codable, Equatable, Hashable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = Self.clamp01(x)
        self.y = Self.clamp01(y)
    }

    private static func clamp01(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        return min(max(value, 0), 1)
    }
}

public enum VideoCurveChannel: String, Codable, CaseIterable, Identifiable, Sendable {
    case luma
    case red
    case green
    case blue

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .luma: "Luma"
        case .red: "R"
        case .green: "G"
        case .blue: "B"
        }
    }
}

/// 4-channel (Master Luma, Red, Green, Blue) Monotone Cubic Spline curves baked to a 256×1 1D LUT.
public struct VideoCurvesSettings: Codable, Equatable, Hashable, Sendable {
    public static let lutSampleCount: Int = 256
    public static let defaultPoints: [VideoCurvePoint] = [
        VideoCurvePoint(x: 0, y: 0),
        VideoCurvePoint(x: 1, y: 1),
    ]

    public var luma: [VideoCurvePoint]
    public var red: [VideoCurvePoint]
    public var green: [VideoCurvePoint]
    public var blue: [VideoCurvePoint]

    public static let identity = VideoCurvesSettings()

    public var isIdentity: Bool {
        Self.isLinearPoints(luma) &&
            Self.isLinearPoints(red) &&
            Self.isLinearPoints(green) &&
            Self.isLinearPoints(blue)
    }

    public init(
        luma: [VideoCurvePoint] = VideoCurvesSettings.defaultPoints,
        red: [VideoCurvePoint] = VideoCurvesSettings.defaultPoints,
        green: [VideoCurvePoint] = VideoCurvesSettings.defaultPoints,
        blue: [VideoCurvePoint] = VideoCurvesSettings.defaultPoints
    ) {
        self.luma = Self.normalizedPoints(luma)
        self.red = Self.normalizedPoints(red)
        self.green = Self.normalizedPoints(green)
        self.blue = Self.normalizedPoints(blue)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.luma = Self.normalizedPoints(try container.decodeIfPresent([VideoCurvePoint].self, forKey: .luma) ?? Self.defaultPoints)
        self.red = Self.normalizedPoints(try container.decodeIfPresent([VideoCurvePoint].self, forKey: .red) ?? Self.defaultPoints)
        self.green = Self.normalizedPoints(try container.decodeIfPresent([VideoCurvePoint].self, forKey: .green) ?? Self.defaultPoints)
        self.blue = Self.normalizedPoints(try container.decodeIfPresent([VideoCurvePoint].self, forKey: .blue) ?? Self.defaultPoints)
    }

    public subscript(channel: VideoCurveChannel) -> [VideoCurvePoint] {
        get {
            switch channel {
            case .luma: luma
            case .red: red
            case .green: green
            case .blue: blue
            }
        }
        set {
            let normalized = Self.normalizedPoints(newValue)
            switch channel {
            case .luma: luma = normalized
            case .red: red = normalized
            case .green: green = normalized
            case .blue: blue = normalized
            }
        }
    }

    public mutating func reset(channel: VideoCurveChannel? = nil) {
        if let channel {
            self[channel] = Self.defaultPoints
        } else {
            self = .identity
        }
    }

    public func isChannelModified(_ channel: VideoCurveChannel) -> Bool {
        !Self.isLinearPoints(self[channel])
    }

    public static func isLinearPoints(_ points: [VideoCurvePoint]) -> Bool {
        let normalized = normalizedPoints(points)
        guard normalized.count == 2 else { return false }
        return abs(normalized[0].x) < 1e-4 &&
            abs(normalized[0].y) < 1e-4 &&
            abs(normalized[1].x - 1.0) < 1e-4 &&
            abs(normalized[1].y - 1.0) < 1e-4
    }

    public static func normalizedPoints(_ points: [VideoCurvePoint]) -> [VideoCurvePoint] {
        guard !points.isEmpty else { return defaultPoints }
        let sorted = points.sorted { lhs, rhs in
            if lhs.x != rhs.x { return lhs.x < rhs.x }
            return lhs.y < rhs.y
        }
        var deduped: [VideoCurvePoint] = []
        deduped.reserveCapacity(sorted.count + 2)
        for pt in sorted {
            if let last = deduped.last, abs(pt.x - last.x) < 0.004 {
                deduped[deduped.count - 1] = VideoCurvePoint(x: last.x, y: pt.y)
            } else {
                deduped.append(pt)
            }
        }
        if deduped.isEmpty {
            return defaultPoints
        }
        if let first = deduped.first, first.x > 0.001 {
            deduped.insert(VideoCurvePoint(x: 0, y: first.y), at: 0)
        } else if !deduped.isEmpty {
            deduped[0].x = 0
        }
        if let last = deduped.last, last.x < 0.999 {
            deduped.append(VideoCurvePoint(x: 1, y: last.y))
        } else if !deduped.isEmpty {
            deduped[deduped.count - 1].x = 1
        }
        return deduped
    }

    /// Evaluates a Fritsch-Carlson Monotone Cubic Hermite Spline through `points` at `x` in `[0, 1]`.
    public static func evaluateMonotoneSpline(points rawPoints: [VideoCurvePoint], at x: Double) -> Double {
        let pts = normalizedPoints(rawPoints)
        let n = pts.count
        guard n >= 2 else { return min(max(x, 0), 1) }
        if x <= pts[0].x { return pts[0].y }
        if x >= pts[n - 1].x { return pts[n - 1].y }

        var deltas = [Double](repeating: 0, count: n - 1)
        for i in 0..<(n - 1) {
            let dx = max(1e-6, pts[i + 1].x - pts[i].x)
            deltas[i] = (pts[i + 1].y - pts[i].y) / dx
        }

        var tangents = [Double](repeating: 0, count: n)
        tangents[0] = deltas[0]
        tangents[n - 1] = deltas[n - 2]
        if n > 2 {
            for i in 1..<(n - 1) {
                if deltas[i - 1] * deltas[i] <= 0 {
                    tangents[i] = 0
                } else {
                    tangents[i] = 0.5 * (deltas[i - 1] + deltas[i])
                }
            }
        }

        for i in 0..<(n - 1) {
            let d = deltas[i]
            if abs(d) < 1e-8 {
                tangents[i] = 0
                tangents[i + 1] = 0
            } else {
                let alpha = tangents[i] / d
                let beta = tangents[i + 1] / d
                let sq = alpha * alpha + beta * beta
                if sq > 9.0 {
                    let tau = 3.0 / sqrt(sq)
                    tangents[i] = tau * alpha * d
                    tangents[i + 1] = tau * beta * d
                }
            }
        }

        var seg = 0
        for i in 0..<(n - 1) where x >= pts[i].x && x <= pts[i + 1].x {
            seg = i
            break
        }

        let h = max(1e-6, pts[seg + 1].x - pts[seg].x)
        let t = min(max((x - pts[seg].x) / h, 0), 1)
        let t2 = t * t
        let t3 = t2 * t
        let h00 = 2 * t3 - 3 * t2 + 1
        let h10 = t3 - 2 * t2 + t
        let h01 = -2 * t3 + 3 * t2
        let h11 = t3 - t2

        let y = h00 * pts[seg].y + h10 * h * tangents[seg] + h01 * pts[seg + 1].y + h11 * h * tangents[seg + 1]
        return y.isFinite ? min(max(y, 0), 1) : min(max(x, 0), 1)
    }

    /// Bakes 256 RGBA float texels (`256 * 4` floats): `.r/.g/.b` hold per-channel curves, `.a` holds Master Luma.
    public func bake256LUT() -> [Float] {
        var lut = [Float](repeating: 0, count: Self.lutSampleCount * 4)
        let denom = Double(Self.lutSampleCount - 1)
        for i in 0..<Self.lutSampleCount {
            let x = Double(i) / denom
            let r = Float(Self.evaluateMonotoneSpline(points: red, at: x))
            let g = Float(Self.evaluateMonotoneSpline(points: green, at: x))
            let b = Float(Self.evaluateMonotoneSpline(points: blue, at: x))
            let l = Float(Self.evaluateMonotoneSpline(points: luma, at: x))
            let base = i * 4
            lut[base] = r
            lut[base + 1] = g
            lut[base + 2] = b
            lut[base + 3] = l
        }
        return lut
    }
}

public enum VideoHSLColorBand: String, Codable, CaseIterable, Identifiable, Sendable {
    case red
    case orange
    case yellow
    case green
    case aqua
    case blue
    case purple
    case magenta

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .red: "Red"
        case .orange: "Orange"
        case .yellow: "Yellow"
        case .green: "Green"
        case .aqua: "Aqua"
        case .blue: "Blue"
        case .purple: "Purple"
        case .magenta: "Magenta"
        }
    }

    public var hueCenterDegrees: Double {
        switch self {
        case .red: 0
        case .orange: 30
        case .yellow: 60
        case .green: 120
        case .aqua: 180
        case .blue: 240
        case .purple: 275
        case .magenta: 315
        }
    }
}

public struct VideoHSLChannelAdjustment: Codable, Equatable, Hashable, Sendable {
    public static let range: ClosedRange<Double> = -100.0...100.0
    public static let zero = VideoHSLChannelAdjustment()

    public var hue: Double
    public var saturation: Double
    public var luminance: Double

    public var isZero: Bool { self == .zero }

    public init(hue: Double = 0, saturation: Double = 0, luminance: Double = 0) {
        self.hue = Self.clamp(hue)
        self.saturation = Self.clamp(saturation)
        self.luminance = Self.clamp(luminance)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.hue = Self.clamp(try container.decodeIfPresent(Double.self, forKey: .hue) ?? 0)
        self.saturation = Self.clamp(try container.decodeIfPresent(Double.self, forKey: .saturation) ?? 0)
        self.luminance = Self.clamp(try container.decodeIfPresent(Double.self, forKey: .luminance) ?? 0)
    }

    private static func clamp(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        return min(max(value, range.lowerBound), range.upperBound)
    }
}

/// 8-band HSL secondary grading settings applied in Metal between Curves and Output CST.
public struct VideoHSLSettings: Codable, Equatable, Hashable, Sendable {
    public var red: VideoHSLChannelAdjustment
    public var orange: VideoHSLChannelAdjustment
    public var yellow: VideoHSLChannelAdjustment
    public var green: VideoHSLChannelAdjustment
    public var aqua: VideoHSLChannelAdjustment
    public var blue: VideoHSLChannelAdjustment
    public var purple: VideoHSLChannelAdjustment
    public var magenta: VideoHSLChannelAdjustment

    public static let `default` = VideoHSLSettings()

    public var isDefault: Bool { self == .default }

    public init(
        red: VideoHSLChannelAdjustment = .zero,
        orange: VideoHSLChannelAdjustment = .zero,
        yellow: VideoHSLChannelAdjustment = .zero,
        green: VideoHSLChannelAdjustment = .zero,
        aqua: VideoHSLChannelAdjustment = .zero,
        blue: VideoHSLChannelAdjustment = .zero,
        purple: VideoHSLChannelAdjustment = .zero,
        magenta: VideoHSLChannelAdjustment = .zero
    ) {
        self.red = red
        self.orange = orange
        self.yellow = yellow
        self.green = green
        self.aqua = aqua
        self.blue = blue
        self.purple = purple
        self.magenta = magenta
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.red = try container.decodeIfPresent(VideoHSLChannelAdjustment.self, forKey: .red) ?? .zero
        self.orange = try container.decodeIfPresent(VideoHSLChannelAdjustment.self, forKey: .orange) ?? .zero
        self.yellow = try container.decodeIfPresent(VideoHSLChannelAdjustment.self, forKey: .yellow) ?? .zero
        self.green = try container.decodeIfPresent(VideoHSLChannelAdjustment.self, forKey: .green) ?? .zero
        self.aqua = try container.decodeIfPresent(VideoHSLChannelAdjustment.self, forKey: .aqua) ?? .zero
        self.blue = try container.decodeIfPresent(VideoHSLChannelAdjustment.self, forKey: .blue) ?? .zero
        self.purple = try container.decodeIfPresent(VideoHSLChannelAdjustment.self, forKey: .purple) ?? .zero
        self.magenta = try container.decodeIfPresent(VideoHSLChannelAdjustment.self, forKey: .magenta) ?? .zero
    }

    public subscript(band: VideoHSLColorBand) -> VideoHSLChannelAdjustment {
        get {
            switch band {
            case .red: red
            case .orange: orange
            case .yellow: yellow
            case .green: green
            case .aqua: aqua
            case .blue: blue
            case .purple: purple
            case .magenta: magenta
            }
        }
        set {
            switch band {
            case .red: red = newValue
            case .orange: orange = newValue
            case .yellow: yellow = newValue
            case .green: green = newValue
            case .aqua: aqua = newValue
            case .blue: blue = newValue
            case .purple: purple = newValue
            case .magenta: magenta = newValue
            }
        }
    }

    public mutating func reset(band: VideoHSLColorBand? = nil) {
        if let band {
            self[band] = .zero
        } else {
            self = .default
        }
    }
}

/// GPU-accelerated atmospheric video effects (Black Mist Bloom, Organic Film Grain, Bidirectional Vignette).
public struct VideoEffectsSettings: Codable, Equatable, Hashable, Sendable {
    /// Black Mist highlight bloom intensity (0...100).
    public var bloom: Double
    /// Organic temporal film grain intensity (0...100).
    public var grain: Double
    /// Bidirectional vignette (-100...100): negative darkens edges, positive lifts edges (de-vignette).
    public var vignette: Double

    public static let `default` = VideoEffectsSettings()

    public init(
        bloom: Double = 0,
        grain: Double = 0,
        vignette: Double = 0
    ) {
        self.bloom = min(max(bloom.isFinite ? bloom : 0, 0), 100)
        self.grain = min(max(grain.isFinite ? grain : 0, 0), 100)
        self.vignette = min(max(vignette.isFinite ? vignette : 0, -100), 100)
    }

    public var isDefault: Bool {
        abs(bloom) < 1e-4 && abs(grain) < 1e-4 && abs(vignette) < 1e-4
    }

    public mutating func reset() {
        self = .default
    }
}

/// Per-clip color management + primary + secondary (Curves/HSL) + LUT + Effects settings. Persisted inside `catalog.json`.
public struct VideoGradeSettings: Codable, Equatable, Sendable {
    public static let lutIntensityRange: ClosedRange<Double> = 0.0...1.0
    public static let defaultLUTIntensity: Double = 1.0

    public var inputSpace: VideoInputColorSpace
    public var outputSpace: VideoOutputColorSpace
    public var toneMapping: VideoToneMapping
    public var primary: PrimaryGradeSettings
    public var curves: VideoCurvesSettings
    public var hsl: VideoHSLSettings
    public var effects: VideoEffectsSettings
    public var denoise: VideoDenoiseSettings
    public var pipelineBypass: VideoPipelineBypassFlags
    public var lut: VideoLUTReference?
    public var lutIntensity: Double
    public var lutPlacement: LUTPlacement
    public var lutInterpolation: LUTInterpolation

    public static let `default` = VideoGradeSettings()

    public init(
        inputSpace: VideoInputColorSpace = .rec709,
        outputSpace: VideoOutputColorSpace = .rec709,
        toneMapping: VideoToneMapping = .softRollOff,
        primary: PrimaryGradeSettings = .default,
        curves: VideoCurvesSettings = .identity,
        hsl: VideoHSLSettings = .default,
        effects: VideoEffectsSettings = .default,
        denoise: VideoDenoiseSettings = .default,
        pipelineBypass: VideoPipelineBypassFlags = [],
        lut: VideoLUTReference? = nil,
        lutIntensity: Double = VideoGradeSettings.defaultLUTIntensity,
        lutPlacement: LUTPlacement = .outputLook,
        lutInterpolation: LUTInterpolation = .tetrahedral
    ) {
        self.inputSpace = inputSpace
        self.outputSpace = outputSpace
        self.toneMapping = toneMapping
        self.primary = primary
        self.curves = curves
        self.hsl = hsl
        self.effects = effects
        self.denoise = denoise
        self.pipelineBypass = pipelineBypass
        self.lut = lut
        self.lutIntensity = Self.clampedIntensity(lutIntensity)
        self.lutPlacement = lutPlacement
        self.lutInterpolation = lutInterpolation
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let fallback = VideoGradeSettings.default
        self.inputSpace = try container.decodeIfPresent(VideoInputColorSpace.self, forKey: .inputSpace) ?? fallback.inputSpace
        self.outputSpace = try container.decodeIfPresent(VideoOutputColorSpace.self, forKey: .outputSpace) ?? fallback.outputSpace
        self.toneMapping = try container.decodeIfPresent(VideoToneMapping.self, forKey: .toneMapping) ?? fallback.toneMapping
        self.primary = try container.decodeIfPresent(PrimaryGradeSettings.self, forKey: .primary) ?? fallback.primary
        self.curves = try container.decodeIfPresent(VideoCurvesSettings.self, forKey: .curves) ?? fallback.curves
        self.hsl = try container.decodeIfPresent(VideoHSLSettings.self, forKey: .hsl) ?? fallback.hsl
        self.effects = try container.decodeIfPresent(VideoEffectsSettings.self, forKey: .effects) ?? .default
        self.denoise = try container.decodeIfPresent(VideoDenoiseSettings.self, forKey: .denoise) ?? .default
        self.pipelineBypass = try container.decodeIfPresent(VideoPipelineBypassFlags.self, forKey: .pipelineBypass) ?? []
        self.lut = try container.decodeIfPresent(VideoLUTReference.self, forKey: .lut)
        let intensity = try container.decodeIfPresent(Double.self, forKey: .lutIntensity) ?? fallback.lutIntensity
        self.lutIntensity = Self.clampedIntensity(intensity)
        self.lutPlacement = try container.decodeIfPresent(LUTPlacement.self, forKey: .lutPlacement) ?? fallback.lutPlacement
        self.lutInterpolation = try container.decodeIfPresent(LUTInterpolation.self, forKey: .lutInterpolation) ?? fallback.lutInterpolation
    }

    public var isDefault: Bool { self == .default }

    private static func clampedIntensity(_ value: Double) -> Double {
        guard value.isFinite else { return defaultLUTIntensity }
        return min(max(value, lutIntensityRange.lowerBound), lutIntensityRange.upperBound)
    }
}
