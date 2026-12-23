import Foundation

/// Cross-project Video Color Look Preset persisted as individual JSON files under
/// `~/Library/Application Support/Veyo/VideoPresets/`.
/// By design, applying a preset preserves each clip's `Input CST` / `Output CST` / `Tone Mapping`
/// so camera color-science transforms are never overwritten unexpectedly, and optionally preserves
/// per-clip technical balance (`exposure`, `temperature`, `tint`) while blending style intensity.
public struct VideoLookPreset: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var isBuiltIn: Bool
    public var category: String?
    public var summary: String?
    public var swatchHexes: [String]?
    public var primary: PrimaryGradeSettings
    public var curves: VideoCurvesSettings
    public var hsl: VideoHSLSettings
    public var effects: VideoEffectsSettings
    public var lut: VideoLUTReference?
    public var lutIntensity: Double
    public var lutPlacement: LUTPlacement
    public var lutInterpolation: LUTInterpolation

    public init(
        id: UUID = UUID(),
        name: String,
        isBuiltIn: Bool = false,
        category: String? = nil,
        summary: String? = nil,
        swatchHexes: [String]? = nil,
        primary: PrimaryGradeSettings = .default,
        curves: VideoCurvesSettings = .identity,
        hsl: VideoHSLSettings = .default,
        effects: VideoEffectsSettings = .default,
        lut: VideoLUTReference? = nil,
        lutIntensity: Double = VideoGradeSettings.defaultLUTIntensity,
        lutPlacement: LUTPlacement = .outputLook,
        lutInterpolation: LUTInterpolation = .tetrahedral
    ) {
        self.id = id
        self.name = name
        self.isBuiltIn = isBuiltIn
        self.category = category
        self.summary = summary
        self.swatchHexes = swatchHexes
        self.primary = primary
        self.curves = curves
        self.hsl = hsl
        self.effects = effects
        self.lut = lut
        self.lutIntensity = min(max(lutIntensity.isFinite ? lutIntensity : 1.0, 0.0), 1.0)
        self.lutPlacement = lutPlacement
        self.lutInterpolation = lutInterpolation
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        self.name = try container.decode(String.self, forKey: .name)
        self.isBuiltIn = try container.decodeIfPresent(Bool.self, forKey: .isBuiltIn) ?? false
        self.category = try container.decodeIfPresent(String.self, forKey: .category)
        self.summary = try container.decodeIfPresent(String.self, forKey: .summary)
        self.swatchHexes = try container.decodeIfPresent([String].self, forKey: .swatchHexes)
        self.primary = try container.decodeIfPresent(PrimaryGradeSettings.self, forKey: .primary) ?? .default
        self.curves = try container.decodeIfPresent(VideoCurvesSettings.self, forKey: .curves) ?? .identity
        self.hsl = try container.decodeIfPresent(VideoHSLSettings.self, forKey: .hsl) ?? .default
        self.effects = try container.decodeIfPresent(VideoEffectsSettings.self, forKey: .effects) ?? .default
        self.lut = try container.decodeIfPresent(VideoLUTReference.self, forKey: .lut)
        self.lutIntensity = try container.decodeIfPresent(Double.self, forKey: .lutIntensity) ?? VideoGradeSettings.defaultLUTIntensity
        self.lutPlacement = try container.decodeIfPresent(LUTPlacement.self, forKey: .lutPlacement) ?? .outputLook
        self.lutInterpolation = try container.decodeIfPresent(LUTInterpolation.self, forKey: .lutInterpolation) ?? .tetrahedral
    }

    public static func from(grade: VideoGradeSettings, name: String) -> VideoLookPreset {
        VideoLookPreset(
            name: name,
            isBuiltIn: false,
            category: "User",
            primary: grade.primary,
            curves: grade.curves,
            hsl: grade.hsl,
            effects: grade.effects,
            lut: grade.lut,
            lutIntensity: grade.lutIntensity,
            lutPlacement: grade.lutPlacement,
            lutInterpolation: grade.lutInterpolation
        )
    }

    /// Applies look parameters onto `existing` while preserving camera `inputSpace`,
    /// delivery `outputSpace`, `toneMapping`, and `pipelineBypass`.
    /// - Parameters:
    ///   - existing: The clip's current grade settings.
    ///   - intensity: Look strength in `0.0...1.0` (0 = neutral look, 1 = full preset).
    ///   - preserveBalance: When `true`, keeps the clip's existing `exposure`, `temperature`, and `tint`.
    public func apply(
        to existing: VideoGradeSettings,
        intensity: Double = 1.0,
        preserveBalance: Bool = true
    ) -> VideoGradeSettings {
        let t = min(max(intensity.isFinite ? intensity : 1.0, 0.0), 1.0)
        var updated = existing

        updated.primary = PrimaryGradeSettings(
            exposure: preserveBalance ? existing.primary.exposure : primary.exposure * t,
            contrast: primary.contrast * t,
            highlights: primary.highlights * t,
            shadows: primary.shadows * t,
            temperature: preserveBalance ? existing.primary.temperature : primary.temperature * t,
            tint: preserveBalance ? existing.primary.tint : primary.tint * t,
            saturation: primary.saturation * t,
            lift: Self.scaleWheel(primary.lift, by: t),
            gamma: Self.scaleWheel(primary.gamma, by: t),
            gain: Self.scaleWheel(primary.gain, by: t)
        )

        updated.curves = Self.scaleCurves(curves, by: t)
        updated.hsl = Self.scaleHSL(hsl, by: t)
        updated.effects = VideoEffectsSettings(
            bloom: effects.bloom * t,
            grain: effects.grain * t,
            vignette: effects.vignette * t
        )

        if let lut {
            updated.lut = lut
            updated.lutIntensity = min(max(lutIntensity * t, 0.0), 1.0)
            updated.lutPlacement = lutPlacement
            updated.lutInterpolation = lutInterpolation
        }
        return updated
    }

    private static func scaleWheel(_ wheel: ColorWheelValue, by t: Double) -> ColorWheelValue {
        guard t > 1e-4 else { return .zero }
        return ColorWheelValue(
            red: wheel.red * t,
            green: wheel.green * t,
            blue: wheel.blue * t,
            master: wheel.master * t
        )
    }

    private static func scaleCurvePoints(_ points: [VideoCurvePoint], by t: Double) -> [VideoCurvePoint] {
        guard t > 1e-4 else { return VideoCurvesSettings.defaultPoints }
        guard t < 1.0 - 1e-4 else { return points }
        return points.map { pt in
            let blendedY = pt.x + (pt.y - pt.x) * t
            return VideoCurvePoint(x: pt.x, y: blendedY)
        }
    }

    private static func scaleCurves(_ curves: VideoCurvesSettings, by t: Double) -> VideoCurvesSettings {
        guard t > 1e-4 else { return .identity }
        guard t < 1.0 - 1e-4 else { return curves }
        return VideoCurvesSettings(
            luma: scaleCurvePoints(curves.luma, by: t),
            red: scaleCurvePoints(curves.red, by: t),
            green: scaleCurvePoints(curves.green, by: t),
            blue: scaleCurvePoints(curves.blue, by: t)
        )
    }

    private static func scaleHSLChannel(_ channel: VideoHSLChannelAdjustment, by t: Double) -> VideoHSLChannelAdjustment {
        guard t > 1e-4 else { return .zero }
        return VideoHSLChannelAdjustment(
            hue: channel.hue * t,
            saturation: channel.saturation * t,
            luminance: channel.luminance * t
        )
    }

    private static func scaleHSL(_ hsl: VideoHSLSettings, by t: Double) -> VideoHSLSettings {
        guard t > 1e-4 else { return .default }
        guard t < 1.0 - 1e-4 else { return hsl }
        return VideoHSLSettings(
            red: scaleHSLChannel(hsl.red, by: t),
            orange: scaleHSLChannel(hsl.orange, by: t),
            yellow: scaleHSLChannel(hsl.yellow, by: t),
            green: scaleHSLChannel(hsl.green, by: t),
            aqua: scaleHSLChannel(hsl.aqua, by: t),
            blue: scaleHSLChannel(hsl.blue, by: t),
            purple: scaleHSLChannel(hsl.purple, by: t),
            magenta: scaleHSLChannel(hsl.magenta, by: t)
        )
    }
}

public enum VideoLookPresetStore {
    public static func defaultDirectoryURL() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport
            .appendingPathComponent(BrandIdentity.presetStorageFolderName, isDirectory: true)
            .appendingPathComponent("VideoPresets", isDirectory: true)
    }

    public static let builtInPresets: [VideoLookPreset] = [
        // 1. Kodak 2383 Print — modern cinema print film emulation with subtractive color density,
        // clean black anchor, smooth highlight shoulder, and protected natural skin tones.
        VideoLookPreset(
            id: UUID(uuidString: "A0100001-0000-4000-8000-000000000101") ?? UUID(),
            name: "Kodak 2383 Print",
            isBuiltIn: true,
            category: "Film",
            summary: "经典电影印片风格：干净暗部、奶油高光滚降、自然暖肤色与高密度青蓝",
            swatchHexes: ["#14262E", "#C89568", "#F2E2C4"],
            primary: PrimaryGradeSettings(
                contrast: 16,
                highlights: -14,
                shadows: -4,
                saturation: 4,
                lift: ColorWheelValue(red: -0.018, green: 0.004, blue: 0.016, master: -0.015),
                gamma: ColorWheelValue(red: 0.012, green: 0.003, blue: -0.012, master: 0),
                gain: ColorWheelValue(red: 0.022, green: 0.010, blue: -0.024, master: 0.015)
            ),
            curves: VideoCurvesSettings(
                luma: [
                    VideoCurvePoint(x: 0.0, y: 0.012),
                    VideoCurvePoint(x: 0.18, y: 0.155),
                    VideoCurvePoint(x: 0.50, y: 0.505),
                    VideoCurvePoint(x: 0.82, y: 0.845),
                    VideoCurvePoint(x: 1.0, y: 0.965),
                ],
                red: [
                    VideoCurvePoint(x: 0.0, y: 0.0),
                    VideoCurvePoint(x: 0.25, y: 0.242),
                    VideoCurvePoint(x: 0.72, y: 0.735),
                    VideoCurvePoint(x: 1.0, y: 1.0),
                ],
                blue: [
                    VideoCurvePoint(x: 0.0, y: 0.012),
                    VideoCurvePoint(x: 0.25, y: 0.255),
                    VideoCurvePoint(x: 0.75, y: 0.735),
                    VideoCurvePoint(x: 1.0, y: 0.975),
                ]
            ),
            hsl: VideoHSLSettings(
                red: VideoHSLChannelAdjustment(hue: 4, saturation: 8, luminance: -10),
                orange: VideoHSLChannelAdjustment(hue: -2, saturation: 4, luminance: 4),
                yellow: VideoHSLChannelAdjustment(hue: -10, saturation: -14, luminance: -4),
                green: VideoHSLChannelAdjustment(hue: 16, saturation: -24, luminance: -14),
                aqua: VideoHSLChannelAdjustment(hue: -6, saturation: 10, luminance: -12),
                blue: VideoHSLChannelAdjustment(hue: -10, saturation: 8, luminance: -16)
            )
        ),

        // 2. Fuji Eterna — low-contrast cinema negative with luminous skin, emerald-teal greens,
        // and airy highlight roll-off.
        VideoLookPreset(
            id: UUID(uuidString: "A0100001-0000-4000-8000-000000000102") ?? UUID(),
            name: "Fuji Eterna",
            isBuiltIn: true,
            category: "Film",
            summary: "富士电影负片质感：低反差柔和高光、通透青绿植物与清冷空气感",
            swatchHexes: ["#1E2B2A", "#8FA89B", "#EAE6DC"],
            primary: PrimaryGradeSettings(
                contrast: -6,
                highlights: -18,
                shadows: 14,
                saturation: -8,
                lift: ColorWheelValue(red: -0.012, green: 0.012, blue: 0.010, master: 0.012),
                gamma: ColorWheelValue(red: -0.006, green: 0.006, blue: 0.004, master: 0.008),
                gain: ColorWheelValue(red: 0.008, green: 0.006, blue: -0.008, master: -0.010)
            ),
            curves: VideoCurvesSettings(
                luma: [
                    VideoCurvePoint(x: 0.0, y: 0.025),
                    VideoCurvePoint(x: 0.25, y: 0.258),
                    VideoCurvePoint(x: 0.75, y: 0.748),
                    VideoCurvePoint(x: 1.0, y: 0.955),
                ],
                green: [
                    VideoCurvePoint(x: 0.0, y: 0.010),
                    VideoCurvePoint(x: 0.30, y: 0.308),
                    VideoCurvePoint(x: 0.75, y: 0.750),
                    VideoCurvePoint(x: 1.0, y: 0.992),
                ],
                blue: [
                    VideoCurvePoint(x: 0.0, y: 0.012),
                    VideoCurvePoint(x: 0.25, y: 0.256),
                    VideoCurvePoint(x: 0.80, y: 0.790),
                    VideoCurvePoint(x: 1.0, y: 0.985),
                ]
            ),
            hsl: VideoHSLSettings(
                red: VideoHSLChannelAdjustment(hue: -4, saturation: -8, luminance: -4),
                orange: VideoHSLChannelAdjustment(hue: 2, saturation: -6, luminance: 5),
                yellow: VideoHSLChannelAdjustment(hue: -6, saturation: -18, luminance: 2),
                green: VideoHSLChannelAdjustment(hue: 18, saturation: -12, luminance: -10),
                aqua: VideoHSLChannelAdjustment(hue: 4, saturation: -6, luminance: -6),
                blue: VideoHSLChannelAdjustment(hue: -8, saturation: -10, luminance: -8)
            )
        ),

        // 3. Classic Street — Classic Neg-inspired documentary look with punchy contrast,
        // brick-rust reds, muted street foliage, and cool slate shadows.
        VideoLookPreset(
            id: UUID(uuidString: "A0100001-0000-4000-8000-000000000103") ?? UUID(),
            name: "Classic Street",
            isBuiltIn: true,
            category: "Film",
            summary: "复古街拍负片风格：立体明暗反差、铁锈红暖调与深沉青灰暗部",
            swatchHexes: ["#1F2D30", "#B86B4B", "#E8DFD1"],
            primary: PrimaryGradeSettings(
                contrast: 18,
                highlights: -10,
                shadows: -8,
                saturation: -6,
                lift: ColorWheelValue(red: -0.016, green: 0.008, blue: 0.014, master: -0.018),
                gamma: ColorWheelValue(red: 0.006, green: 0.0, blue: -0.006, master: -0.005),
                gain: ColorWheelValue(red: 0.018, green: 0.008, blue: -0.018, master: 0.010)
            ),
            curves: VideoCurvesSettings(
                luma: [
                    VideoCurvePoint(x: 0.0, y: 0.015),
                    VideoCurvePoint(x: 0.22, y: 0.190),
                    VideoCurvePoint(x: 0.52, y: 0.520),
                    VideoCurvePoint(x: 0.78, y: 0.810),
                    VideoCurvePoint(x: 1.0, y: 0.960),
                ],
                red: [
                    VideoCurvePoint(x: 0.0, y: 0.0),
                    VideoCurvePoint(x: 0.22, y: 0.210),
                    VideoCurvePoint(x: 0.68, y: 0.695),
                    VideoCurvePoint(x: 1.0, y: 0.990),
                ],
                green: [
                    VideoCurvePoint(x: 0.0, y: 0.008),
                    VideoCurvePoint(x: 0.25, y: 0.255),
                    VideoCurvePoint(x: 0.75, y: 0.745),
                    VideoCurvePoint(x: 1.0, y: 0.988),
                ],
                blue: [
                    VideoCurvePoint(x: 0.0, y: 0.014),
                    VideoCurvePoint(x: 0.28, y: 0.284),
                    VideoCurvePoint(x: 0.75, y: 0.730),
                    VideoCurvePoint(x: 1.0, y: 0.972),
                ]
            ),
            hsl: VideoHSLSettings(
                red: VideoHSLChannelAdjustment(hue: 10, saturation: 12, luminance: -14),
                orange: VideoHSLChannelAdjustment(hue: -4, saturation: -6, luminance: 2),
                yellow: VideoHSLChannelAdjustment(hue: -14, saturation: -24, luminance: -6),
                green: VideoHSLChannelAdjustment(hue: 22, saturation: -34, luminance: -18),
                aqua: VideoHSLChannelAdjustment(hue: -8, saturation: -10, luminance: -10),
                blue: VideoHSLChannelAdjustment(hue: -12, saturation: -14, luminance: -18)
            )
        ),

        // 4. Night 800T — tungsten cinema stock inspired by 800T with crisp cyan-blue night shadows,
        // warm practicals/neon highlights, and controlled fluorescent greens.
        VideoLookPreset(
            id: UUID(uuidString: "A0100001-0000-4000-8000-000000000104") ?? UUID(),
            name: "Night 800T",
            isBuiltIn: true,
            category: "Cinema",
            summary: "钨丝灯夜景胶片风格：清冽青蓝夜空暗部、暖橙霓虹高光与荧光绿校正",
            swatchHexes: ["#0E2233", "#2D8A9E", "#E68A5C"],
            primary: PrimaryGradeSettings(
                contrast: 12,
                highlights: -16,
                shadows: 6,
                saturation: 6,
                lift: ColorWheelValue(red: -0.022, green: 0.006, blue: 0.026, master: -0.010),
                gamma: ColorWheelValue(red: -0.008, green: 0.004, blue: 0.012, master: 0.005),
                gain: ColorWheelValue(red: 0.026, green: 0.006, blue: -0.016, master: 0.015)
            ),
            curves: VideoCurvesSettings(
                luma: [
                    VideoCurvePoint(x: 0.0, y: 0.008),
                    VideoCurvePoint(x: 0.20, y: 0.195),
                    VideoCurvePoint(x: 0.50, y: 0.510),
                    VideoCurvePoint(x: 0.82, y: 0.840),
                    VideoCurvePoint(x: 1.0, y: 0.955),
                ],
                red: [
                    VideoCurvePoint(x: 0.0, y: 0.0),
                    VideoCurvePoint(x: 0.35, y: 0.340),
                    VideoCurvePoint(x: 0.78, y: 0.805),
                    VideoCurvePoint(x: 1.0, y: 1.0),
                ],
                blue: [
                    VideoCurvePoint(x: 0.0, y: 0.020),
                    VideoCurvePoint(x: 0.28, y: 0.295),
                    VideoCurvePoint(x: 0.78, y: 0.770),
                    VideoCurvePoint(x: 1.0, y: 0.980),
                ]
            ),
            hsl: VideoHSLSettings(
                red: VideoHSLChannelAdjustment(hue: -6, saturation: 14, luminance: -6),
                orange: VideoHSLChannelAdjustment(hue: -4, saturation: 10, luminance: 4),
                yellow: VideoHSLChannelAdjustment(hue: -16, saturation: -12, luminance: 2),
                green: VideoHSLChannelAdjustment(hue: 26, saturation: -18, luminance: -10),
                aqua: VideoHSLChannelAdjustment(hue: 4, saturation: 18, luminance: -8),
                blue: VideoHSLChannelAdjustment(hue: -8, saturation: 12, luminance: -14),
                purple: VideoHSLChannelAdjustment(hue: -8, saturation: -10, luminance: -6),
                magenta: VideoHSLChannelAdjustment(hue: -6, saturation: 6, luminance: -6)
            )
        ),

        // 5. Natural Editorial — clean modern commercial & documentary grade with neutral balance,
        // subtle micro-contrast, luminous skin, and restrained environment colors.
        VideoLookPreset(
            id: UUID(uuidString: "A0100001-0000-4000-8000-000000000105") ?? UUID(),
            name: "Natural Editorial",
            isBuiltIn: true,
            category: "Editorial",
            summary: "现代商业与纪实风：中性真实白平衡、精致微对比、通透肤色与克制环境色",
            swatchHexes: ["#22252A", "#D4B196", "#F7F4EF"],
            primary: PrimaryGradeSettings(
                contrast: 8,
                highlights: -10,
                shadows: 6,
                saturation: -4,
                lift: ColorWheelValue(red: 0, green: 0, blue: 0.004, master: -0.006),
                gamma: .zero,
                gain: ColorWheelValue(red: 0.006, green: 0.004, blue: -0.004, master: 0.008)
            ),
            curves: VideoCurvesSettings(
                luma: [
                    VideoCurvePoint(x: 0.0, y: 0.006),
                    VideoCurvePoint(x: 0.24, y: 0.228),
                    VideoCurvePoint(x: 0.76, y: 0.776),
                    VideoCurvePoint(x: 1.0, y: 0.985),
                ]
            ),
            hsl: VideoHSLSettings(
                red: VideoHSLChannelAdjustment(hue: 2, saturation: -4, luminance: -4),
                orange: VideoHSLChannelAdjustment(hue: 0, saturation: -2, luminance: 5),
                yellow: VideoHSLChannelAdjustment(hue: -8, saturation: -14, luminance: 0),
                green: VideoHSLChannelAdjustment(hue: 10, saturation: -18, luminance: -8),
                blue: VideoHSLChannelAdjustment(hue: -4, saturation: -6, luminance: -8)
            )
        ),

        // 6. Silver Mono — silver-halide B&W film curve with deep black anchor, rich midtone
        // separation, and smooth highlight roll-off.
        VideoLookPreset(
            id: UUID(uuidString: "A0100001-0000-4000-8000-000000000106") ?? UUID(),
            name: "Silver Mono",
            isBuiltIn: true,
            category: "Mono",
            summary: "银盐黑白胶片风格：深邃黑位、丰富中间调层次与柔和银盐高光过渡",
            swatchHexes: ["#141416", "#7A7D82", "#ECEAE4"],
            primary: PrimaryGradeSettings(
                contrast: 22,
                highlights: -8,
                shadows: -4,
                saturation: -100,
                lift: ColorWheelValue(red: 0, green: 0, blue: 0, master: -0.015),
                gamma: ColorWheelValue(red: 0, green: 0, blue: 0, master: 0.010),
                gain: ColorWheelValue(red: 0.006, green: 0.004, blue: -0.004, master: 0.020)
            ),
            curves: VideoCurvesSettings(
                luma: [
                    VideoCurvePoint(x: 0.0, y: 0.010),
                    VideoCurvePoint(x: 0.22, y: 0.175),
                    VideoCurvePoint(x: 0.52, y: 0.525),
                    VideoCurvePoint(x: 0.78, y: 0.825),
                    VideoCurvePoint(x: 1.0, y: 0.985),
                ]
            )
        ),

        // 7. 日系空气 Pro 400H — airy Japanese portrait look with lifted blue-pastel shadows
        VideoLookPreset(
            id: UUID(uuidString: "A0100001-0000-4000-8000-000000000107") ?? UUID(),
            name: "日系空气 Pro 400H",
            isBuiltIn: true,
            category: "Portrait",
            summary: "轻盈通透的日系空气感，柔亮肤色与淡淡青蓝阴影",
            swatchHexes: ["#2B3A42", "#A8C7BE", "#F6F2EA"],
            primary: PrimaryGradeSettings(
                contrast: 4,
                highlights: -18,
                shadows: 8,
                temperature: -3,
                saturation: -4
            ),
            curves: VideoCurvesSettings(
                luma: [
                    VideoCurvePoint(x: 0.0, y: 0.03),
                    VideoCurvePoint(x: 0.25, y: 0.26),
                    VideoCurvePoint(x: 0.50, y: 0.53),
                    VideoCurvePoint(x: 0.78, y: 0.80),
                    VideoCurvePoint(x: 1.0, y: 0.96),
                ],
                blue: [
                    VideoCurvePoint(x: 0.0, y: 0.035),
                    VideoCurvePoint(x: 0.30, y: 0.32),
                    VideoCurvePoint(x: 0.78, y: 0.77),
                    VideoCurvePoint(x: 1.0, y: 0.97),
                ]
            ),
            hsl: VideoHSLSettings(
                orange: VideoHSLChannelAdjustment(hue: 0, saturation: -6, luminance: 6),
                green: VideoHSLChannelAdjustment(hue: 8, saturation: -8, luminance: 0),
                blue: VideoHSLChannelAdjustment(hue: -6, saturation: 6, luminance: 0)
            )
        ),

        // 8. 富士经典 NC — Fuji Classic Negative punchy contrast & muted greens with film grain
        VideoLookPreset(
            id: UUID(uuidString: "A0100001-0000-4000-8000-000000000108") ?? UUID(),
            name: "富士经典 NC",
            isBuiltIn: true,
            category: "Film",
            summary: "经典负片高反差与克制低饱和，微青暗部配细腻颗粒",
            swatchHexes: ["#1A2829", "#B57359", "#E9DFCE"],
            primary: PrimaryGradeSettings(
                contrast: 22,
                highlights: -18,
                shadows: -8,
                temperature: 6,
                saturation: -20
            ),
            curves: VideoCurvesSettings(
                luma: [
                    VideoCurvePoint(x: 0.0, y: 0.025),
                    VideoCurvePoint(x: 0.25, y: 0.21),
                    VideoCurvePoint(x: 0.50, y: 0.50),
                    VideoCurvePoint(x: 0.75, y: 0.79),
                    VideoCurvePoint(x: 1.0, y: 0.955),
                ],
                red: [
                    VideoCurvePoint(x: 0.0, y: 0.0),
                    VideoCurvePoint(x: 0.25, y: 0.23),
                    VideoCurvePoint(x: 0.75, y: 0.775),
                    VideoCurvePoint(x: 1.0, y: 1.0),
                ],
                green: [
                    VideoCurvePoint(x: 0.0, y: 0.015),
                    VideoCurvePoint(x: 0.28, y: 0.285),
                    VideoCurvePoint(x: 0.76, y: 0.745),
                    VideoCurvePoint(x: 1.0, y: 0.985),
                ],
                blue: [
                    VideoCurvePoint(x: 0.0, y: 0.02),
                    VideoCurvePoint(x: 0.26, y: 0.275),
                    VideoCurvePoint(x: 0.76, y: 0.725),
                    VideoCurvePoint(x: 1.0, y: 0.96),
                ]
            ),
            hsl: VideoHSLSettings(
                red: VideoHSLChannelAdjustment(hue: 8, saturation: -4, luminance: -8),
                orange: VideoHSLChannelAdjustment(hue: -4, saturation: -8, luminance: 4),
                yellow: VideoHSLChannelAdjustment(hue: -14, saturation: -20, luminance: -2),
                green: VideoHSLChannelAdjustment(hue: 18, saturation: -30, luminance: -12),
                aqua: VideoHSLChannelAdjustment(hue: -8, saturation: -12, luminance: -6),
                blue: VideoHSLChannelAdjustment(hue: -10, saturation: -14, luminance: -8)
            ),
            effects: VideoEffectsSettings(grain: 14)
        ),

        // 9. 柯达人像 Portra — warm golden skin tones & gentle highlight roll-off
        VideoLookPreset(
            id: UUID(uuidString: "A0100001-0000-4000-8000-000000000109") ?? UUID(),
            name: "柯达人像 Portra",
            isBuiltIn: true,
            category: "Portrait",
            summary: "温润奶油肤色与自然柔光过渡，人像视频常驻首选",
            swatchHexes: ["#2B2420", "#D9A782", "#F8EFE2"],
            primary: PrimaryGradeSettings(
                contrast: 6,
                highlights: -20,
                shadows: 6,
                temperature: 5,
                saturation: 2
            ),
            curves: VideoCurvesSettings(
                luma: [
                    VideoCurvePoint(x: 0.0, y: 0.02),
                    VideoCurvePoint(x: 0.26, y: 0.255),
                    VideoCurvePoint(x: 0.52, y: 0.53),
                    VideoCurvePoint(x: 0.80, y: 0.81),
                    VideoCurvePoint(x: 1.0, y: 0.965),
                ],
                red: [
                    VideoCurvePoint(x: 0.0, y: 0.0),
                    VideoCurvePoint(x: 0.50, y: 0.515),
                    VideoCurvePoint(x: 0.80, y: 0.815),
                    VideoCurvePoint(x: 1.0, y: 1.0),
                ],
                blue: [
                    VideoCurvePoint(x: 0.0, y: 0.015),
                    VideoCurvePoint(x: 0.50, y: 0.49),
                    VideoCurvePoint(x: 0.82, y: 0.79),
                    VideoCurvePoint(x: 1.0, y: 0.965),
                ]
            ),
            hsl: VideoHSLSettings(
                orange: VideoHSLChannelAdjustment(hue: 0, saturation: -4, luminance: 8),
                yellow: VideoHSLChannelAdjustment(hue: -6, saturation: -8, luminance: 2),
                green: VideoHSLChannelAdjustment(hue: -12, saturation: -15, luminance: -4)
            ),
            effects: VideoEffectsSettings(grain: 5)
        ),

        // 10. 怀旧琥珀 NN — Nostalgic Negative warm amber highlights & soft shadow depth
        VideoLookPreset(
            id: UUID(uuidString: "A0100001-0000-4000-8000-000000000110") ?? UUID(),
            name: "怀旧琥珀 NN",
            isBuiltIn: true,
            category: "Film",
            summary: "暖琥珀夕阳光泽与复古柔和暗部，适合旅拍与人文故事",
            swatchHexes: ["#291F18", "#C98752", "#F5DEC0"],
            primary: PrimaryGradeSettings(
                contrast: 10,
                highlights: -25,
                shadows: 4,
                temperature: 8,
                saturation: -2
            ),
            curves: VideoCurvesSettings(
                luma: [
                    VideoCurvePoint(x: 0.0, y: 0.02),
                    VideoCurvePoint(x: 0.25, y: 0.24),
                    VideoCurvePoint(x: 0.50, y: 0.51),
                    VideoCurvePoint(x: 0.78, y: 0.79),
                    VideoCurvePoint(x: 1.0, y: 0.955),
                ],
                red: [
                    VideoCurvePoint(x: 0.0, y: 0.0),
                    VideoCurvePoint(x: 0.35, y: 0.365),
                    VideoCurvePoint(x: 0.75, y: 0.785),
                    VideoCurvePoint(x: 1.0, y: 1.0),
                ],
                blue: [
                    VideoCurvePoint(x: 0.0, y: 0.015),
                    VideoCurvePoint(x: 0.35, y: 0.34),
                    VideoCurvePoint(x: 0.78, y: 0.735),
                    VideoCurvePoint(x: 1.0, y: 0.94),
                ]
            ),
            hsl: VideoHSLSettings(
                red: VideoHSLChannelAdjustment(hue: 6, saturation: 4, luminance: -4),
                orange: VideoHSLChannelAdjustment(hue: -4, saturation: 4, luminance: 4),
                green: VideoHSLChannelAdjustment(hue: -10, saturation: -20, luminance: -6),
                blue: VideoHSLChannelAdjustment(hue: -8, saturation: -14, luminance: -6)
            ),
            effects: VideoEffectsSettings(grain: 8)
        ),

        // 11. 黑柔朦胧 Mist — dreamy Black Mist highlight halation + fine grain
        VideoLookPreset(
            id: UUID(uuidString: "A0100001-0000-4000-8000-000000000111") ?? UUID(),
            name: "黑柔朦胧 Mist",
            isBuiltIn: true,
            category: "Portrait",
            summary: "自带黑柔滤镜高光晕染与细腻胶片颗粒，营造柔美电影氛围",
            swatchHexes: ["#26242C", "#C5B3BA", "#FAF2EA"],
            primary: PrimaryGradeSettings(
                contrast: 6,
                highlights: -12,
                shadows: 5,
                temperature: 2,
                saturation: -4
            ),
            curves: VideoCurvesSettings(
                luma: [
                    VideoCurvePoint(x: 0.0, y: 0.025),
                    VideoCurvePoint(x: 0.26, y: 0.265),
                    VideoCurvePoint(x: 0.52, y: 0.53),
                    VideoCurvePoint(x: 0.80, y: 0.805),
                    VideoCurvePoint(x: 1.0, y: 0.96),
                ]
            ),
            hsl: VideoHSLSettings(
                orange: VideoHSLChannelAdjustment(hue: 0, saturation: -4, luminance: 6),
                green: VideoHSLChannelAdjustment(hue: 8, saturation: -12, luminance: -2)
            ),
            effects: VideoEffectsSettings(bloom: 38, grain: 12)
        ),

        // 12. 电影青橙 T&O — modern theatrical teal & orange color separation
        VideoLookPreset(
            id: UUID(uuidString: "A0100001-0000-4000-8000-000000000112") ?? UUID(),
            name: "电影青橙 T&O",
            isBuiltIn: true,
            category: "Cinema",
            summary: "院线级青橙冷暖分离，暗部冷青深邃、肤色与灯光温暖立体",
            swatchHexes: ["#0F2B36", "#2A8E9E", "#E89456"],
            primary: PrimaryGradeSettings(
                contrast: 14,
                highlights: -12,
                shadows: -4,
                saturation: 8
            ),
            curves: VideoCurvesSettings(
                luma: [
                    VideoCurvePoint(x: 0.0, y: 0.01),
                    VideoCurvePoint(x: 0.24, y: 0.215),
                    VideoCurvePoint(x: 0.50, y: 0.505),
                    VideoCurvePoint(x: 0.78, y: 0.805),
                    VideoCurvePoint(x: 1.0, y: 0.97),
                ],
                red: [
                    VideoCurvePoint(x: 0.0, y: 0.0),
                    VideoCurvePoint(x: 0.24, y: 0.21),
                    VideoCurvePoint(x: 0.74, y: 0.775),
                    VideoCurvePoint(x: 1.0, y: 1.0),
                ],
                blue: [
                    VideoCurvePoint(x: 0.0, y: 0.03),
                    VideoCurvePoint(x: 0.26, y: 0.295),
                    VideoCurvePoint(x: 0.76, y: 0.715),
                    VideoCurvePoint(x: 1.0, y: 0.955),
                ]
            ),
            hsl: VideoHSLSettings(
                red: VideoHSLChannelAdjustment(hue: 6, saturation: 8, luminance: -4),
                orange: VideoHSLChannelAdjustment(hue: -4, saturation: 10, luminance: 4),
                yellow: VideoHSLChannelAdjustment(hue: -18, saturation: -14, luminance: 0),
                green: VideoHSLChannelAdjustment(hue: 28, saturation: -20, luminance: -8),
                aqua: VideoHSLChannelAdjustment(hue: -6, saturation: 16, luminance: -4),
                blue: VideoHSLChannelAdjustment(hue: -16, saturation: 14, luminance: -8)
            )
        ),
    ]

    public static func loadAllPresets(in directory: URL = defaultDirectoryURL()) -> [VideoLookPreset] {
        let userPresets = loadUserPresets(in: directory)
        return builtInPresets + userPresets
    }

    public static func loadUserPresets(in directory: URL = defaultDirectoryURL()) -> [VideoLookPreset] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: directory.path),
              let files = try? fm.contentsOfDirectory(
                  at: directory,
                  includingPropertiesForKeys: nil,
                  options: [.skipsHiddenFiles]
              ) else {
            return []
        }

        let decoder = JSONDecoder()
        var loaded: [VideoLookPreset] = []
        for file in files where file.pathExtension.lowercased() == "json" {
            guard let data = try? Data(contentsOf: file),
                  var preset = try? decoder.decode(VideoLookPreset.self, from: data) else {
                continue
            }
            preset.isBuiltIn = false
            loaded.append(preset)
        }
        return loaded.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    public static func saveUserPreset(_ preset: VideoLookPreset, in directory: URL = defaultDirectoryURL()) throws {
        var sanitized = preset
        sanitized.isBuiltIn = false
        let trimmed = sanitized.name.trimmingCharacters(in: .whitespacesAndNewlines)
        sanitized.name = trimmed.isEmpty ? "Untitled Look" : trimmed

        let fm = FileManager.default
        if !fm.fileExists(atPath: directory.path) {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        }

        let fileURL = directory.appendingPathComponent("\(sanitized.id.uuidString).json")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(sanitized)
        try data.write(to: fileURL, options: [.atomic])
    }

    public static func renameUserPreset(
        id: UUID,
        newName: String,
        in directory: URL = defaultDirectoryURL()
    ) throws {
        let fileURL = directory.appendingPathComponent("\(id.uuidString).json")
        let data = try Data(contentsOf: fileURL)
        var preset = try JSONDecoder().decode(VideoLookPreset.self, from: data)
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        preset.name = trimmed
        preset.isBuiltIn = false
        try saveUserPreset(preset, in: directory)
    }

    public static func deleteUserPreset(id: UUID, in directory: URL = defaultDirectoryURL()) throws {
        let fileURL = directory.appendingPathComponent("\(id.uuidString).json")
        if FileManager.default.fileExists(atPath: fileURL.path) {
            try FileManager.default.removeItem(at: fileURL)
        }
    }
}
