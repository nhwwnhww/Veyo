import Foundation

/// Cross-project Video Color Look Preset persisted as individual JSON files under
/// `~/Library/Application Support/Moving/VideoPresets/`.
/// By design, applying a preset preserves each clip's `Input CST` / `Output CST` / `Tone Mapping`
/// so camera color-science transforms are never overwritten unexpectedly.
public struct VideoLookPreset: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var isBuiltIn: Bool
    public var primary: PrimaryGradeSettings
    public var curves: VideoCurvesSettings
    public var hsl: VideoHSLSettings
    public var lut: VideoLUTReference?
    public var lutIntensity: Double
    public var lutPlacement: LUTPlacement
    public var lutInterpolation: LUTInterpolation

    public init(
        id: UUID = UUID(),
        name: String,
        isBuiltIn: Bool = false,
        primary: PrimaryGradeSettings = .default,
        curves: VideoCurvesSettings = .identity,
        hsl: VideoHSLSettings = .default,
        lut: VideoLUTReference? = nil,
        lutIntensity: Double = VideoGradeSettings.defaultLUTIntensity,
        lutPlacement: LUTPlacement = .outputLook,
        lutInterpolation: LUTInterpolation = .tetrahedral
    ) {
        self.id = id
        self.name = name
        self.isBuiltIn = isBuiltIn
        self.primary = primary
        self.curves = curves
        self.hsl = hsl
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
        self.primary = try container.decodeIfPresent(PrimaryGradeSettings.self, forKey: .primary) ?? .default
        self.curves = try container.decodeIfPresent(VideoCurvesSettings.self, forKey: .curves) ?? .identity
        self.hsl = try container.decodeIfPresent(VideoHSLSettings.self, forKey: .hsl) ?? .default
        self.lut = try container.decodeIfPresent(VideoLUTReference.self, forKey: .lut)
        self.lutIntensity = try container.decodeIfPresent(Double.self, forKey: .lutIntensity) ?? VideoGradeSettings.defaultLUTIntensity
        self.lutPlacement = try container.decodeIfPresent(LUTPlacement.self, forKey: .lutPlacement) ?? .outputLook
        self.lutInterpolation = try container.decodeIfPresent(LUTInterpolation.self, forKey: .lutInterpolation) ?? .tetrahedral
    }

    public static func from(grade: VideoGradeSettings, name: String) -> VideoLookPreset {
        VideoLookPreset(
            name: name,
            isBuiltIn: false,
            primary: grade.primary,
            curves: grade.curves,
            hsl: grade.hsl,
            lut: grade.lut,
            lutIntensity: grade.lutIntensity,
            lutPlacement: grade.lutPlacement,
            lutInterpolation: grade.lutInterpolation
        )
    }

    /// Applies look parameters onto `existing` while preserving camera `inputSpace`,
    /// delivery `outputSpace`, `toneMapping`, and `pipelineBypass`.
    public func apply(to existing: VideoGradeSettings) -> VideoGradeSettings {
        var updated = existing
        updated.primary = primary
        updated.curves = curves
        updated.hsl = hsl
        if let lut {
            updated.lut = lut
            updated.lutIntensity = lutIntensity
            updated.lutPlacement = lutPlacement
            updated.lutInterpolation = lutInterpolation
        }
        return updated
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
        VideoLookPreset(
            id: UUID(uuidString: "A0100001-0000-4000-8000-000000000001") ?? UUID(),
            name: "Clean Film",
            isBuiltIn: true,
            primary: PrimaryGradeSettings(
                exposure: 0.1,
                contrast: 14,
                highlights: -12,
                shadows: 8,
                temperature: 4,
                tint: 0,
                saturation: 6,
                lift: ColorWheelValue(red: 0, green: 0.01, blue: 0.02, master: -0.02),
                gamma: .zero,
                gain: ColorWheelValue(red: 0.02, green: 0.01, blue: -0.02, master: 0.04)
            ),
            curves: VideoCurvesSettings(
                luma: [
                    VideoCurvePoint(x: 0, y: 0.02),
                    VideoCurvePoint(x: 0.25, y: 0.22),
                    VideoCurvePoint(x: 0.75, y: 0.79),
                    VideoCurvePoint(x: 1, y: 0.97),
                ]
            ),
            hsl: VideoHSLSettings(
                red: VideoHSLChannelAdjustment(hue: 4, saturation: -4, luminance: 2),
                green: VideoHSLChannelAdjustment(hue: 8, saturation: -14, luminance: -4)
            )
        ),
        VideoLookPreset(
            id: UUID(uuidString: "A0100001-0000-4000-8000-000000000002") ?? UUID(),
            name: "Teal & Orange",
            isBuiltIn: true,
            primary: PrimaryGradeSettings(
                contrast: 18,
                highlights: -15,
                shadows: -8,
                saturation: 12,
                lift: ColorWheelValue(red: -0.08, green: 0.02, blue: 0.08, master: -0.02),
                gamma: ColorWheelValue(red: 0.04, green: 0.0, blue: -0.04, master: 0),
                gain: ColorWheelValue(red: 0.07, green: 0.01, blue: -0.06, master: 0.03)
            ),
            curves: VideoCurvesSettings(
                luma: [
                    VideoCurvePoint(x: 0, y: 0.03),
                    VideoCurvePoint(x: 0.25, y: 0.21),
                    VideoCurvePoint(x: 0.75, y: 0.78),
                    VideoCurvePoint(x: 1, y: 0.98),
                ]
            ),
            hsl: VideoHSLSettings(
                orange: VideoHSLChannelAdjustment(hue: -4, saturation: 22, luminance: 6),
                yellow: VideoHSLChannelAdjustment(hue: -12, saturation: -20, luminance: 0),
                green: VideoHSLChannelAdjustment(hue: 22, saturation: -30, luminance: -6),
                aqua: VideoHSLChannelAdjustment(hue: 6, saturation: 24, luminance: -4),
                blue: VideoHSLChannelAdjustment(hue: -14, saturation: 14, luminance: -8)
            )
        ),
        VideoLookPreset(
            id: UUID(uuidString: "A0100001-0000-4000-8000-000000000003") ?? UUID(),
            name: "Soft Matte",
            isBuiltIn: true,
            primary: PrimaryGradeSettings(
                exposure: 0.05,
                contrast: -12,
                highlights: -24,
                shadows: 22,
                temperature: 6,
                saturation: -14,
                lift: ColorWheelValue(red: 0.02, green: 0.02, blue: 0.0, master: 0.06)
            ),
            curves: VideoCurvesSettings(
                luma: [
                    VideoCurvePoint(x: 0, y: 0.08),
                    VideoCurvePoint(x: 0.28, y: 0.28),
                    VideoCurvePoint(x: 0.78, y: 0.77),
                    VideoCurvePoint(x: 1, y: 0.92),
                ]
            )
        ),
        VideoLookPreset(
            id: UUID(uuidString: "A0100001-0000-4000-8000-000000000004") ?? UUID(),
            name: "Monochrome",
            isBuiltIn: true,
            primary: PrimaryGradeSettings(
                contrast: 24,
                highlights: -10,
                shadows: -6,
                saturation: -100
            ),
            curves: VideoCurvesSettings(
                luma: [
                    VideoCurvePoint(x: 0, y: 0.02),
                    VideoCurvePoint(x: 0.25, y: 0.20),
                    VideoCurvePoint(x: 0.75, y: 0.81),
                    VideoCurvePoint(x: 1, y: 0.99),
                ]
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
