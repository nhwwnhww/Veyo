import Foundation

public enum TextOverlayAlignment: String, Codable, CaseIterable, Identifiable, Sendable {
    case leading
    case center
    case trailing

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .leading: "左对齐"
        case .center: "居中"
        case .trailing: "右对齐"
        }
    }

    public var systemImage: String {
        switch self {
        case .leading: "text.alignleft"
        case .center: "text.aligncenter"
        case .trailing: "text.alignright"
        }
    }
}

public struct TextOverlayRGBA: Equatable, Hashable, Sendable {
    public var r: Double
    public var g: Double
    public var b: Double
    public var a: Double

    public init(r: Double, g: Double, b: Double, a: Double = 1.0) {
        self.r = min(max(r.isFinite ? r : 0, 0), 1)
        self.g = min(max(g.isFinite ? g : 0, 0), 1)
        self.b = min(max(b.isFinite ? b : 0, 0), 1)
        self.a = min(max(a.isFinite ? a : 1, 0), 1)
    }
}

public struct TextOverlayStyle: Codable, Equatable, Hashable, Sendable {
    public static let referenceHeight: Double = 720.0
    public static let fontSizeRatioRange: ClosedRange<Double> = 0.012...0.25
    public static let letterSpacingRange: ClosedRange<Double> = -5.0...40.0
    public static let lineSpacingRange: ClosedRange<Double> = 0.0...48.0
    public static let strokeWidthRange: ClosedRange<Double> = 0.0...20.0
    public static let shadowRadiusRange: ClosedRange<Double> = 0.0...30.0
    public static let backgroundCornerRadiusRange: ClosedRange<Double> = 0.0...40.0
    public static let backgroundPaddingRange: ClosedRange<Double> = 0.0...48.0
    public static let fadeDurationRange: ClosedRange<Double> = 0.0...5.0

    public static let `default` = TextOverlayStyle()

    public var presetID: String
    public var fontName: String
    public var fontSizeRatio: Double
    public var alignment: TextOverlayAlignment
    public var letterSpacing: Double
    public var lineSpacing: Double
    public var textColorHex: String
    public var strokeColorHex: String?
    public var strokeWidth: Double
    public var shadowEnabled: Bool
    public var shadowOpacity: Double
    public var shadowRadius: Double
    public var backgroundColorHex: String?
    public var backgroundOpacity: Double
    public var backgroundCornerRadius: Double
    public var backgroundPadding: Double
    public var fadeInSeconds: Double
    public var fadeOutSeconds: Double

    public init(
        presetID: String = "minimal_white",
        fontName: String = "PingFangSC-Semibold",
        fontSizeRatio: Double = 0.045,
        alignment: TextOverlayAlignment = .center,
        letterSpacing: Double = 0,
        lineSpacing: Double = 4,
        textColorHex: String = "#FFFFFF",
        strokeColorHex: String? = nil,
        strokeWidth: Double = 0,
        shadowEnabled: Bool = true,
        shadowOpacity: Double = 0.6,
        shadowRadius: Double = 6,
        backgroundColorHex: String? = nil,
        backgroundOpacity: Double = 0.0,
        backgroundCornerRadius: Double = 8,
        backgroundPadding: Double = 10,
        fadeInSeconds: Double = 0.15,
        fadeOutSeconds: Double = 0.15
    ) {
        self.presetID = presetID
        self.fontName = fontName
        self.fontSizeRatio = Self.clamp(fontSizeRatio, to: Self.fontSizeRatioRange, fallback: 0.045)
        self.alignment = alignment
        self.letterSpacing = Self.clamp(letterSpacing, to: Self.letterSpacingRange, fallback: 0)
        self.lineSpacing = Self.clamp(lineSpacing, to: Self.lineSpacingRange, fallback: 4)
        self.textColorHex = textColorHex
        self.strokeColorHex = strokeColorHex
        self.strokeWidth = Self.clamp(strokeWidth, to: Self.strokeWidthRange, fallback: 0)
        self.shadowEnabled = shadowEnabled
        self.shadowOpacity = Self.clamp(shadowOpacity, to: 0.0...1.0, fallback: 0.6)
        self.shadowRadius = Self.clamp(shadowRadius, to: Self.shadowRadiusRange, fallback: 6)
        self.backgroundColorHex = backgroundColorHex
        self.backgroundOpacity = Self.clamp(backgroundOpacity, to: 0.0...1.0, fallback: 0.0)
        self.backgroundCornerRadius = Self.clamp(backgroundCornerRadius, to: Self.backgroundCornerRadiusRange, fallback: 8)
        self.backgroundPadding = Self.clamp(backgroundPadding, to: Self.backgroundPaddingRange, fallback: 10)
        self.fadeInSeconds = Self.clamp(fadeInSeconds, to: Self.fadeDurationRange, fallback: 0.15)
        self.fadeOutSeconds = Self.clamp(fadeOutSeconds, to: Self.fadeDurationRange, fallback: 0.15)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let d = Self.default
        self.init(
            presetID: try container.decodeIfPresent(String.self, forKey: .presetID) ?? d.presetID,
            fontName: try container.decodeIfPresent(String.self, forKey: .fontName) ?? d.fontName,
            fontSizeRatio: try container.decodeIfPresent(Double.self, forKey: .fontSizeRatio) ?? d.fontSizeRatio,
            alignment: try container.decodeIfPresent(TextOverlayAlignment.self, forKey: .alignment) ?? d.alignment,
            letterSpacing: try container.decodeIfPresent(Double.self, forKey: .letterSpacing) ?? d.letterSpacing,
            lineSpacing: try container.decodeIfPresent(Double.self, forKey: .lineSpacing) ?? d.lineSpacing,
            textColorHex: try container.decodeIfPresent(String.self, forKey: .textColorHex) ?? d.textColorHex,
            strokeColorHex: try container.decodeIfPresent(String.self, forKey: .strokeColorHex),
            strokeWidth: try container.decodeIfPresent(Double.self, forKey: .strokeWidth) ?? d.strokeWidth,
            shadowEnabled: try container.decodeIfPresent(Bool.self, forKey: .shadowEnabled) ?? d.shadowEnabled,
            shadowOpacity: try container.decodeIfPresent(Double.self, forKey: .shadowOpacity) ?? d.shadowOpacity,
            shadowRadius: try container.decodeIfPresent(Double.self, forKey: .shadowRadius) ?? d.shadowRadius,
            backgroundColorHex: try container.decodeIfPresent(String.self, forKey: .backgroundColorHex),
            backgroundOpacity: try container.decodeIfPresent(Double.self, forKey: .backgroundOpacity) ?? d.backgroundOpacity,
            backgroundCornerRadius: try container.decodeIfPresent(Double.self, forKey: .backgroundCornerRadius) ?? d.backgroundCornerRadius,
            backgroundPadding: try container.decodeIfPresent(Double.self, forKey: .backgroundPadding) ?? d.backgroundPadding,
            fadeInSeconds: try container.decodeIfPresent(Double.self, forKey: .fadeInSeconds) ?? d.fadeInSeconds,
            fadeOutSeconds: try container.decodeIfPresent(Double.self, forKey: .fadeOutSeconds) ?? d.fadeOutSeconds
        )
    }

    public func resolvedFontSize(forCanvasHeight height: Double) -> Double {
        let safeHeight = height.isFinite ? max(1.0, height) : Self.referenceHeight
        return max(8.0, safeHeight * fontSizeRatio)
    }

    public static func scaleFactor(forCanvasHeight height: Double) -> Double {
        let safeHeight = height.isFinite ? max(1.0, height) : referenceHeight
        return max(0.1, safeHeight / referenceHeight)
    }

    public static func parseHexColor(_ hex: String) -> TextOverlayRGBA? {
        var cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("#") {
            cleaned.removeFirst()
        }
        guard !cleaned.isEmpty else { return nil }

        let expanded: String
        switch cleaned.count {
        case 3:
            expanded = cleaned.map { "\($0)\($0)" }.joined() + "FF"
        case 6:
            expanded = cleaned + "FF"
        case 8:
            expanded = cleaned
        default:
            return nil
        }

        guard let value = UInt64(expanded, radix: 16) else {
            return nil
        }

        let r = Double((value >> 24) & 0xFF) / 255.0
        let g = Double((value >> 16) & 0xFF) / 255.0
        let b = Double((value >> 8) & 0xFF) / 255.0
        let a = Double(value & 0xFF) / 255.0
        return TextOverlayRGBA(r: r, g: g, b: b, a: a)
    }

    public static func hexString(r: Double, g: Double, b: Double) -> String {
        let ri = Int((min(max(r.isFinite ? r : 0, 0), 1) * 255.0).rounded())
        let gi = Int((min(max(g.isFinite ? g : 0, 0), 1) * 255.0).rounded())
        let bi = Int((min(max(b.isFinite ? b : 0, 0), 1) * 255.0).rounded())
        return String(format: "#%02X%02X%02X", ri, gi, bi)
    }

    fileprivate static func clamp(_ value: Double, to range: ClosedRange<Double>, fallback: Double) -> Double {
        guard value.isFinite else { return fallback }
        return min(max(value, range.lowerBound), range.upperBound)
    }
}

public struct TextOverlayClip: Identifiable, Codable, Equatable, Hashable, Sendable {
    public static let defaultDurationSeconds: Double = 3.0
    public static let minimumDurationSeconds: Double = 0.2
    public static let scaleRange: ClosedRange<Double> = 0.2...5.0
    public static let rotationRange: ClosedRange<Double> = -180.0...180.0

    public var id: UUID
    public var text: String
    /// Reserved for future ASR subtitles + bilingual translation written directly onto T1.
    public var secondaryText: String?
    public var timelineStartSeconds: Double
    public var durationSeconds: Double
    public var normalizedX: Double
    public var normalizedY: Double
    public var scale: Double
    public var rotationDegrees: Double
    public var opacity: Double
    public var style: TextOverlayStyle

    public var timelineEndSeconds: Double {
        timelineStartSeconds + durationSeconds
    }

    public var summaryText: String {
        let singleLine = text
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return singleLine.isEmpty ? "空文字" : singleLine
    }

    public init(
        id: UUID = UUID(),
        text: String,
        secondaryText: String? = nil,
        timelineStartSeconds: Double = 0,
        durationSeconds: Double = TextOverlayClip.defaultDurationSeconds,
        normalizedX: Double = 0.5,
        normalizedY: Double = 0.82,
        scale: Double = 1.0,
        rotationDegrees: Double = 0.0,
        opacity: Double = 1.0,
        style: TextOverlayStyle = .default
    ) {
        self.id = id
        self.text = text
        self.secondaryText = secondaryText
        self.timelineStartSeconds = (timelineStartSeconds.isFinite && timelineStartSeconds >= 0) ? timelineStartSeconds : 0
        self.durationSeconds = durationSeconds.isFinite
            ? max(Self.minimumDurationSeconds, durationSeconds)
            : Self.defaultDurationSeconds
        self.normalizedX = TextOverlayStyle.clamp(normalizedX, to: 0.0...1.0, fallback: 0.5)
        self.normalizedY = TextOverlayStyle.clamp(normalizedY, to: 0.0...1.0, fallback: 0.82)
        self.scale = TextOverlayStyle.clamp(scale, to: Self.scaleRange, fallback: 1.0)
        self.rotationDegrees = TextOverlayStyle.clamp(rotationDegrees, to: Self.rotationRange, fallback: 0.0)
        self.opacity = TextOverlayStyle.clamp(opacity, to: 0.0...1.0, fallback: 1.0)
        self.style = style
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID(),
            text: try container.decodeIfPresent(String.self, forKey: .text) ?? "",
            secondaryText: try container.decodeIfPresent(String.self, forKey: .secondaryText),
            timelineStartSeconds: try container.decodeIfPresent(Double.self, forKey: .timelineStartSeconds) ?? 0,
            durationSeconds: try container.decodeIfPresent(Double.self, forKey: .durationSeconds) ?? Self.defaultDurationSeconds,
            normalizedX: try container.decodeIfPresent(Double.self, forKey: .normalizedX) ?? 0.5,
            normalizedY: try container.decodeIfPresent(Double.self, forKey: .normalizedY) ?? 0.82,
            scale: try container.decodeIfPresent(Double.self, forKey: .scale) ?? 1.0,
            rotationDegrees: try container.decodeIfPresent(Double.self, forKey: .rotationDegrees) ?? 0.0,
            opacity: try container.decodeIfPresent(Double.self, forKey: .opacity) ?? 1.0,
            style: try container.decodeIfPresent(TextOverlayStyle.self, forKey: .style) ?? .default
        )
    }

    public func isActive(at time: Double) -> Bool {
        guard time.isFinite else { return false }
        return time >= timelineStartSeconds && time < timelineEndSeconds
    }

    public func effectiveOpacity(at time: Double) -> Double {
        guard isActive(at: time) else { return 0.0 }
        let baseOpacity = min(max(opacity.isFinite ? opacity : 1.0, 0.0), 1.0)
        guard baseOpacity > 0 else { return 0.0 }

        let localTime = time - timelineStartSeconds
        let duration = max(Self.minimumDurationSeconds, durationSeconds)

        var fadeIn = max(0.0, style.fadeInSeconds)
        var fadeOut = max(0.0, style.fadeOutSeconds)
        let fadeTotal = fadeIn + fadeOut
        if fadeTotal > duration, fadeTotal > 0 {
            let ratio = duration / fadeTotal
            fadeIn *= ratio
            fadeOut *= ratio
        }

        let inFactor: Double
        if fadeIn <= 0 {
            inFactor = 1.0
        } else if localTime < fadeIn {
            inFactor = min(max(localTime / fadeIn, 0.0), 1.0)
        } else {
            inFactor = 1.0
        }

        let outFactor: Double
        let remaining = duration - localTime
        if fadeOut <= 0 {
            outFactor = 1.0
        } else if remaining < fadeOut {
            outFactor = min(max(remaining / fadeOut, 0.0), 1.0)
        } else {
            outFactor = 1.0
        }

        return baseOpacity * min(inFactor, outFactor)
    }
}

public struct TextStylePreset: Identifiable, Codable, Equatable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var subtitle: String
    public var sampleText: String
    public var sampleSecondaryText: String?
    public var defaultNormalizedY: Double
    public var style: TextOverlayStyle

    public init(
        id: String,
        name: String,
        subtitle: String,
        sampleText: String,
        sampleSecondaryText: String? = nil,
        defaultNormalizedY: Double = 0.82,
        style: TextOverlayStyle
    ) {
        self.id = id
        self.name = name
        self.subtitle = subtitle
        self.sampleText = sampleText
        self.sampleSecondaryText = sampleSecondaryText
        self.defaultNormalizedY = TextOverlayStyle.clamp(defaultNormalizedY, to: 0.0...1.0, fallback: 0.82)
        self.style = style
    }

    public func makeClip(
        at timelineStartSeconds: Double,
        durationSeconds: Double = TextOverlayClip.defaultDurationSeconds,
        text: String? = nil,
        secondaryText: String? = nil
    ) -> TextOverlayClip {
        TextOverlayClip(
            text: text ?? sampleText,
            secondaryText: secondaryText ?? sampleSecondaryText,
            timelineStartSeconds: timelineStartSeconds,
            durationSeconds: durationSeconds,
            normalizedX: 0.5,
            normalizedY: defaultNormalizedY,
            scale: 1.0,
            rotationDegrees: 0.0,
            opacity: 1.0,
            style: style
        )
    }

    public static let builtInPresets: [TextStylePreset] = [
        TextStylePreset(
            id: "minimal_white",
            name: "极简白字",
            subtitle: "柔和投影 · 通用叠加",
            sampleText: "记录这一刻",
            defaultNormalizedY: 0.82,
            style: TextOverlayStyle(
                presetID: "minimal_white",
                fontName: "PingFangSC-Semibold",
                fontSizeRatio: 0.045,
                alignment: .center,
                letterSpacing: 0.5,
                lineSpacing: 4,
                textColorHex: "#FFFFFF",
                strokeColorHex: nil,
                strokeWidth: 0,
                shadowEnabled: true,
                shadowOpacity: 0.62,
                shadowRadius: 6,
                backgroundColorHex: nil,
                backgroundOpacity: 0.0,
                backgroundCornerRadius: 8,
                backgroundPadding: 10,
                fadeInSeconds: 0.15,
                fadeOutSeconds: 0.15
            )
        ),
        TextStylePreset(
            id: "cinema_subtitle",
            name: "电影字幕",
            subtitle: "宋体宽字距 · 底部居中",
            sampleText: "风吹过山谷的傍晚",
            defaultNormalizedY: 0.86,
            style: TextOverlayStyle(
                presetID: "cinema_subtitle",
                fontName: "SongtiSC-Bold",
                fontSizeRatio: 0.042,
                alignment: .center,
                letterSpacing: 3.0,
                lineSpacing: 5,
                textColorHex: "#F4F1EA",
                strokeColorHex: nil,
                strokeWidth: 0,
                shadowEnabled: true,
                shadowOpacity: 0.78,
                shadowRadius: 8,
                backgroundColorHex: nil,
                backgroundOpacity: 0.0,
                backgroundCornerRadius: 6,
                backgroundPadding: 8,
                fadeInSeconds: 0.25,
                fadeOutSeconds: 0.25
            )
        ),
        TextStylePreset(
            id: "dark_caption_bar",
            name: "黑底标题条",
            subtitle: "圆角底框 · 清晰易读",
            sampleText: "Chapter 01 · 出发",
            defaultNormalizedY: 0.82,
            style: TextOverlayStyle(
                presetID: "dark_caption_bar",
                fontName: "PingFangSC-Semibold",
                fontSizeRatio: 0.044,
                alignment: .center,
                letterSpacing: 0.8,
                lineSpacing: 4,
                textColorHex: "#FFFFFF",
                strokeColorHex: nil,
                strokeWidth: 0,
                shadowEnabled: false,
                shadowOpacity: 0.0,
                shadowRadius: 0,
                backgroundColorHex: "#121518",
                backgroundOpacity: 0.78,
                backgroundCornerRadius: 10,
                backgroundPadding: 14,
                fadeInSeconds: 0.18,
                fadeOutSeconds: 0.18
            )
        ),
        TextStylePreset(
            id: "bold_stroke",
            name: "醒目描边",
            subtitle: "粗黑描边 · 高反差亮黄",
            sampleText: "HIGHLIGHT!",
            defaultNormalizedY: 0.80,
            style: TextOverlayStyle(
                presetID: "bold_stroke",
                fontName: "SFProDisplay-Bold",
                fontSizeRatio: 0.056,
                alignment: .center,
                letterSpacing: 1.0,
                lineSpacing: 4,
                textColorHex: "#FFE066",
                strokeColorHex: "#000000",
                strokeWidth: 4.5,
                shadowEnabled: true,
                shadowOpacity: 0.55,
                shadowRadius: 6,
                backgroundColorHex: nil,
                backgroundOpacity: 0.0,
                backgroundCornerRadius: 8,
                backgroundPadding: 10,
                fadeInSeconds: 0.12,
                fadeOutSeconds: 0.12
            )
        ),
        TextStylePreset(
            id: "center_title",
            name: "大标题居中",
            subtitle: "片头章节 · 居中留白",
            sampleText: "山海之间",
            defaultNormalizedY: 0.50,
            style: TextOverlayStyle(
                presetID: "center_title",
                fontName: "PingFangSC-Semibold",
                fontSizeRatio: 0.088,
                alignment: .center,
                letterSpacing: 4.0,
                lineSpacing: 8,
                textColorHex: "#FFFFFF",
                strokeColorHex: nil,
                strokeWidth: 0,
                shadowEnabled: true,
                shadowOpacity: 0.65,
                shadowRadius: 10,
                backgroundColorHex: nil,
                backgroundOpacity: 0.0,
                backgroundCornerRadius: 8,
                backgroundPadding: 12,
                fadeInSeconds: 0.30,
                fadeOutSeconds: 0.30
            )
        ),
        TextStylePreset(
            id: "bilingual_subtitle",
            name: "双语字幕模板",
            subtitle: "主副双行 · 预留翻译轨",
            sampleText: "光影流动的瞬间",
            sampleSecondaryText: "A fleeting moment of light and shadow",
            defaultNormalizedY: 0.84,
            style: TextOverlayStyle(
                presetID: "bilingual_subtitle",
                fontName: "PingFangSC-Semibold",
                fontSizeRatio: 0.040,
                alignment: .center,
                letterSpacing: 0.6,
                lineSpacing: 4,
                textColorHex: "#FFFFFF",
                strokeColorHex: "#000000",
                strokeWidth: 1.5,
                shadowEnabled: true,
                shadowOpacity: 0.65,
                shadowRadius: 5,
                backgroundColorHex: "#0E1114",
                backgroundOpacity: 0.45,
                backgroundCornerRadius: 8,
                backgroundPadding: 10,
                fadeInSeconds: 0.15,
                fadeOutSeconds: 0.15
            )
        ),
    ]

    public static func preset(id: String) -> TextStylePreset? {
        builtInPresets.first(where: { $0.id == id })
    }

    public static let availableFontChoices: [(fontName: String, displayName: String)] = [
        ("PingFangSC-Semibold", "苹方 · 半粗"),
        ("PingFangSC-Medium", "苹方 · 中等"),
        ("PingFangSC-Regular", "苹方 · 常规"),
        ("SongtiSC-Bold", "宋体 · 粗体"),
        ("SongtiSC-Regular", "宋体 · 常规"),
        ("KaitiSC-Bold", "楷体 · 粗体"),
        ("SFProDisplay-Bold", "SF Pro · Bold"),
        ("SFProDisplay-Semibold", "SF Pro · Semibold"),
        ("HelveticaNeue-Bold", "Helvetica Neue · Bold"),
        ("Georgia-Bold", "Georgia · Bold"),
    ]
}

public struct TextOverlayTrackState: Codable, Equatable, Hashable, Sendable {
    public var isVisible: Bool
    public var isLocked: Bool
    public var clips: [TextOverlayClip]

    public var isEmpty: Bool { clips.isEmpty }

    public var totalDurationSeconds: Double {
        clips.map(\.timelineEndSeconds).max() ?? 0.0
    }

    public init(
        isVisible: Bool = true,
        isLocked: Bool = false,
        clips: [TextOverlayClip] = []
    ) {
        self.isVisible = isVisible
        self.isLocked = isLocked
        self.clips = clips
        sortClips()
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            isVisible: try container.decodeIfPresent(Bool.self, forKey: .isVisible) ?? true,
            isLocked: try container.decodeIfPresent(Bool.self, forKey: .isLocked) ?? false,
            clips: try container.decodeIfPresent([TextOverlayClip].self, forKey: .clips) ?? []
        )
    }

    public func activeClips(at time: Double) -> [TextOverlayClip] {
        guard isVisible, time.isFinite else { return [] }
        return clips.filter { $0.isActive(at: time) }
    }

    public func topActiveClip(at time: Double) -> TextOverlayClip? {
        activeClips(at: time).last
    }

    public func clip(id: UUID) -> TextOverlayClip? {
        clips.first(where: { $0.id == id })
    }

    @discardableResult
    public mutating func addClip(_ clip: TextOverlayClip) -> Bool {
        guard !isLocked else { return false }
        clips.append(clip)
        sortClips()
        return true
    }

    @discardableResult
    public mutating func addPreset(
        _ preset: TextStylePreset,
        at timelineStartSeconds: Double,
        durationSeconds: Double = TextOverlayClip.defaultDurationSeconds
    ) -> TextOverlayClip? {
        guard !isLocked else { return nil }
        let clip = preset.makeClip(at: timelineStartSeconds, durationSeconds: durationSeconds)
        clips.append(clip)
        sortClips()
        return clip
    }

    @discardableResult
    public mutating func updateClip(_ clip: TextOverlayClip) -> Bool {
        guard !isLocked, let index = clips.firstIndex(where: { $0.id == clip.id }) else {
            return false
        }
        clips[index] = clip
        sortClips()
        return true
    }

    @discardableResult
    public mutating func mutateClip(id: UUID, _ transform: (inout TextOverlayClip) -> Void) -> Bool {
        guard !isLocked, let index = clips.firstIndex(where: { $0.id == id }) else {
            return false
        }
        transform(&clips[index])
        sortClips()
        return true
    }

    @discardableResult
    public mutating func removeClip(id: UUID) -> Bool {
        guard !isLocked else { return false }
        let originalCount = clips.count
        clips.removeAll { $0.id == id }
        return clips.count != originalCount
    }

    public mutating func sortClips() {
        clips.sort { lhs, rhs in
            if lhs.timelineStartSeconds != rhs.timelineStartSeconds {
                return lhs.timelineStartSeconds < rhs.timelineStartSeconds
            }
            if lhs.durationSeconds != rhs.durationSeconds {
                return lhs.durationSeconds < rhs.durationSeconds
            }
            return lhs.id.uuidString < rhs.id.uuidString
        }
    }

    public mutating func toggleVisibility() {
        isVisible.toggle()
    }

    public mutating func toggleLock() {
        isLocked.toggle()
    }
}
