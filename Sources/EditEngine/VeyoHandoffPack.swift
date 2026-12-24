import CoreGraphics
import Foundation

// MARK: - Cross-Device Zero-Copy Handoff Package (.veyopack)

public struct VeyoHandoffPack: Codable, Equatable, Sendable {
    public static let currentSchemaVersion: Int = 2
    public static let fileExtension: String = "veyopack"

    public var schemaVersion: Int
    public var exportedAt: Date
    public var sourceApp: String
    public var projectID: UUID
    public var albumSyncID: UUID?
    public var projectName: String
    public var workflowMode: String
    public var items: [VeyoHandoffItem]

    public var effectiveAlbumSyncID: UUID { albumSyncID ?? projectID }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case exportedAt
        case sourceApp
        case projectID
        case albumSyncID
        case projectName
        case workflowMode
        case items
    }

    public init(
        schemaVersion: Int = VeyoHandoffPack.currentSchemaVersion,
        exportedAt: Date,
        sourceApp: String,
        projectID: UUID,
        albumSyncID: UUID? = nil,
        projectName: String,
        workflowMode: String,
        items: [VeyoHandoffItem]
    ) {
        self.schemaVersion = schemaVersion
        self.exportedAt = exportedAt
        self.sourceApp = sourceApp
        self.projectID = projectID
        self.albumSyncID = albumSyncID ?? projectID
        self.projectName = projectName
        self.workflowMode = workflowMode
        self.items = items
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = try container.decode(Int.self, forKey: .schemaVersion)
        self.exportedAt = try container.decode(Date.self, forKey: .exportedAt)
        self.sourceApp = try container.decode(String.self, forKey: .sourceApp)
        self.projectID = try container.decode(UUID.self, forKey: .projectID)
        self.albumSyncID = try container.decodeIfPresent(UUID.self, forKey: .albumSyncID) ?? self.projectID
        self.projectName = try container.decode(String.self, forKey: .projectName)
        self.workflowMode = try container.decode(String.self, forKey: .workflowMode)
        self.items = try container.decode([VeyoHandoffItem].self, forKey: .items)
    }

    public static func decode(from url: URL) throws -> VeyoHandoffPack {
        let data = try Data(contentsOf: url)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let pack = try decoder.decode(VeyoHandoffPack.self, from: data)
        guard pack.schemaVersion <= currentSchemaVersion else {
            throw VeyoHandoffError.unsupportedSchemaVersion(pack.schemaVersion)
        }
        return pack
    }
}

public enum VeyoHandoffError: LocalizedError, Sendable {
    case unsupportedSchemaVersion(Int)

    public var errorDescription: String? {
        switch self {
        case .unsupportedSchemaVersion(let version):
            return "接力包版本 (v\(version)) 高于当前桌面端支持的版本 (v\(VeyoHandoffPack.currentSchemaVersion))，请更新 Veyo 桌面端。"
        }
    }
}

public struct VeyoHandoffItem: Codable, Equatable, Sendable {
    public var assetType: String
    public var filename: String
    public var relativePath: String?
    public var fileSizeBytes: Int64?
    public var rating: Int
    public var isEdited: Bool
    public var editedAt: Date?
    public var ratingUpdatedAt: Date?
    public var gradeUpdatedAt: Date?
    public var lastModifiedByDeviceID: String?
    public var photoGrade: HandoffPhotoGrade?
    public var videoGrade: HandoffVideoGrade?

    public init(
        assetType: String,
        filename: String,
        relativePath: String?,
        fileSizeBytes: Int64?,
        rating: Int,
        isEdited: Bool,
        editedAt: Date? = nil,
        ratingUpdatedAt: Date? = nil,
        gradeUpdatedAt: Date? = nil,
        lastModifiedByDeviceID: String? = nil,
        photoGrade: HandoffPhotoGrade?,
        videoGrade: HandoffVideoGrade?
    ) {
        self.assetType = assetType
        self.filename = filename
        self.relativePath = relativePath
        self.fileSizeBytes = fileSizeBytes
        self.rating = rating
        self.isEdited = isEdited
        self.editedAt = editedAt
        self.ratingUpdatedAt = ratingUpdatedAt
        self.gradeUpdatedAt = gradeUpdatedAt
        self.lastModifiedByDeviceID = lastModifiedByDeviceID
        self.photoGrade = photoGrade
        self.videoGrade = videoGrade
    }
}

public struct HandoffCurvePoint: Codable, Equatable, Sendable {
    public var x: Double
    public var y: Double
}

public struct HandoffToneCurve: Codable, Equatable, Sendable {
    public var isEnabled: Bool
    public var refineSaturation: Double
    public var rgb: [HandoffCurvePoint]
    public var red: [HandoffCurvePoint]
    public var green: [HandoffCurvePoint]
    public var blue: [HandoffCurvePoint]
}

public struct HandoffHSLBand: Codable, Equatable, Sendable {
    public var hue: Double
    public var saturation: Double
    public var luminance: Double
}

public struct HandoffColorMixer: Codable, Equatable, Sendable {
    public var isEnabled: Bool
    public var red: HandoffHSLBand
    public var orange: HandoffHSLBand
    public var yellow: HandoffHSLBand
    public var green: HandoffHSLBand
    public var aqua: HandoffHSLBand
    public var blue: HandoffHSLBand
    public var purple: HandoffHSLBand
    public var magenta: HandoffHSLBand
}

public struct HandoffPointColorSwatch: Codable, Equatable, Sendable {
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
}

public struct HandoffPointColor: Codable, Equatable, Sendable {
    public var isEnabled: Bool
    public var swatches: [HandoffPointColorSwatch]
}

public struct HandoffPhotoGrade: Codable, Equatable, Sendable {
    public var exposure: Double
    public var contrast: Double
    public var highlights: Double
    public var shadows: Double
    public var whites: Double
    public var blacks: Double
    public var temperature: Double
    public var tint: Double
    public var texture: Double
    public var clarity: Double
    public var dehaze: Double
    public var vibrance: Double
    public var saturation: Double
    public var bloom: Double
    public var grain: Double
    public var isMonochrome: Bool
    public var cropX: Double
    public var cropY: Double
    public var cropWidth: Double
    public var cropHeight: Double
    public var cropAspect: String
    public var rotationQuarterTurns: Int
    public var toneCurve: HandoffToneCurve?
    public var colorMixer: HandoffColorMixer?
    public var pointColor: HandoffPointColor?
    public var maskCount: Int
    public var liquify: PhotoLiquifySettings? = nil
    public var aiDenoise: PhotoAIDenoiseSettings? = nil
}

public struct HandoffVideoGrade: Codable, Equatable, Sendable {
    public var inputProfile: String
    public var toneMapping: String
    public var exposure: Double
    public var contrast: Double
    public var highlights: Double
    public var shadows: Double
    public var temperature: Double
    public var tint: Double
    public var saturation: Double
    public var toneCurve: HandoffToneCurve?
    public var colorMixer: HandoffColorMixer?
    public var trimStartSeconds: Double
    public var trimEndSeconds: Double?
    public var lookPresetID: String?
    public var bloom: Double? = nil
    public var grain: Double? = nil
    public var vignette: Double? = nil
    public var denoise: VideoDenoiseSettings? = nil
}

// MARK: - Merge Policy & Matching Preview

public enum HandoffMergePolicy: String, CaseIterable, Identifiable, Sendable {
    case newestWins
    case fillUneditedOnly
    case ratingsOnly
    case overwriteAll

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .newestWins: "按最新修改智能合并（双向同步推荐）"
        case .fillUneditedOnly: "仅填充桌面端未编辑的素材"
        case .ratingsOnly: "仅同步星标评分"
        case .overwriteAll: "覆盖全部匹配素材的调色与星标"
        }
    }

    public var subtitle: String {
        switch self {
        case .newestWins: "字段级对比修改时间：星标与调色按各自时间戳独立无冲突合并，哪端更新保留哪端"
        case .fillUneditedOnly: "保留你已在 Mac 上精修过的素材，仅补全未编辑的调色与评分"
        case .ratingsOnly: "不改动任何调色参数，只把手机挑片的星标同步进来"
        case .overwriteAll: "以手机接力包为准，覆盖所有已匹配照片/视频的参数与星标（支持 ⌘Z 撤销）"
        }
    }
}

public enum HandoffMatchMethod: String, Sendable {
    case filenameAndSize
    case uniqueFilename
}

public struct HandoffCatalogCandidate: Sendable {
    public let id: UUID
    public let filename: String
    public let fileSizeBytes: Int64?
    public let isEdited: Bool
    public let editedAt: Date?

    public init(id: UUID, filename: String, fileSizeBytes: Int64?, isEdited: Bool, editedAt: Date? = nil) {
        self.id = id
        self.filename = filename
        self.fileSizeBytes = fileSizeBytes
        self.isEdited = isEdited
        self.editedAt = editedAt
    }
}

public struct HandoffMatchedItem: Identifiable, Sendable {
    public var id: UUID { targetID }
    public let targetID: UUID
    public let filename: String
    public let matchMethod: HandoffMatchMethod
    public let isTargetEdited: Bool
    public let targetEditedAt: Date?
    public let item: VeyoHandoffItem
}

public struct HandoffPreviewReport: Sendable {
    public let projectName: String
    public let exportedAt: Date
    public let sourceApp: String
    public let totalItems: Int
    public let matchedPhotos: [HandoffMatchedItem]
    public let matchedVideos: [HandoffMatchedItem]
    public let unmatchedFilenames: [String]
    public let ambiguousFilenames: [String]
    public let photosWithMasksCount: Int
    public let videosWithLookPresetCount: Int
    public let videosWithCLog2FallbackCount: Int

    public var totalMatchedCount: Int {
        matchedPhotos.count + matchedVideos.count
    }
}

public enum VeyoHandoffMatcher {
    /// Returns true if an incoming item was last modified by the local device itself,
    /// preventing sync echo loops across always-on LAN peers.
    public static func shouldSkipEchoItem(
        lastModifiedByDeviceID: String?,
        localDeviceID: String?
    ) -> Bool {
        guard let incoming = lastModifiedByDeviceID?.trimmingCharacters(in: .whitespacesAndNewlines),
              !incoming.isEmpty,
              let local = localDeviceID?.trimmingCharacters(in: .whitespacesAndNewlines),
              !local.isEmpty else {
            return false
        }
        return incoming == local
    }

    /// Compares field-level modification timestamps for conflict-free cross-device merging.
    public static func shouldIncomingFieldWin(
        incomingHasValue: Bool,
        incomingUpdatedAt: Date?,
        localHasValue: Bool,
        localUpdatedAt: Date?
    ) -> Bool {
        if let incomingDate = incomingUpdatedAt, let localDate = localUpdatedAt {
            return incomingDate.timeIntervalSince(localDate) > 0.5
        }
        if incomingUpdatedAt != nil && localUpdatedAt == nil {
            return true
        }
        if incomingUpdatedAt == nil && localUpdatedAt != nil {
            return false
        }
        return !localHasValue && incomingHasValue
    }

    public static func preview(
        pack: VeyoHandoffPack,
        photos: [HandoffCatalogCandidate],
        videos: [HandoffCatalogCandidate]
    ) -> HandoffPreviewReport {
        let photosByName = Dictionary(grouping: photos) { $0.filename.lowercased() }
        let videosByName = Dictionary(grouping: videos) { $0.filename.lowercased() }

        var matchedPhotos: [HandoffMatchedItem] = []
        var matchedVideos: [HandoffMatchedItem] = []
        var unmatched: [String] = []
        var ambiguous: [String] = []
        var photosWithMasks = 0
        var videosWithLookPreset = 0
        var videosWithCLog2Fallback = 0

        for item in pack.items {
            let key = item.filename.lowercased()
            let isPhoto = (item.assetType == "photo")
            let candidates = isPhoto ? (photosByName[key] ?? []) : (videosByName[key] ?? [])

            guard !candidates.isEmpty else {
                unmatched.append(item.filename)
                continue
            }

            let resolved: (candidate: HandoffCatalogCandidate, method: HandoffMatchMethod)? = {
                if let size = item.fileSizeBytes, size > 0 {
                    let sizeMatches = candidates.filter { $0.fileSizeBytes == size }
                    if sizeMatches.count == 1, let only = sizeMatches.first {
                        return (only, .filenameAndSize)
                    }
                    if sizeMatches.count > 1 {
                        return nil
                    }
                }
                if candidates.count == 1, let only = candidates.first {
                    return (only, .uniqueFilename)
                }
                return nil
            }()

            guard let match = resolved else {
                ambiguous.append(item.filename)
                continue
            }

            let entry = HandoffMatchedItem(
                targetID: match.candidate.id,
                filename: match.candidate.filename,
                matchMethod: match.method,
                isTargetEdited: match.candidate.isEdited,
                targetEditedAt: match.candidate.editedAt,
                item: item
            )

            if isPhoto {
                matchedPhotos.append(entry)
                if let maskCount = item.photoGrade?.maskCount, maskCount > 0 {
                    photosWithMasks += 1
                }
            } else {
                matchedVideos.append(entry)
                if let look = item.videoGrade?.lookPresetID, !look.isEmpty {
                    videosWithLookPreset += 1
                }
                if item.videoGrade?.inputProfile == "canonLog2ToRec709" {
                    videosWithCLog2Fallback += 1
                }
            }
        }

        return HandoffPreviewReport(
            projectName: pack.projectName,
            exportedAt: pack.exportedAt,
            sourceApp: pack.sourceApp,
            totalItems: pack.items.count,
            matchedPhotos: matchedPhotos,
            matchedVideos: matchedVideos,
            unmatchedFilenames: unmatched,
            ambiguousFilenames: ambiguous,
            photosWithMasksCount: photosWithMasks,
            videosWithLookPresetCount: videosWithLookPreset,
            videosWithCLog2FallbackCount: videosWithCLog2Fallback
        )
    }
}

// MARK: - Safe Parameter Mappers

public enum VeyoHandoffMapper {
    public static func applyPhotoGrade(_ mobile: HandoffPhotoGrade, to existing: EditSettings) -> EditSettings {
        var result = existing

        // Basic tone & presence (identical ranges)
        result.exposure = clamp(mobile.exposure, -4.0...4.0)
        result.contrast = clamp(mobile.contrast, -100.0...100.0)
        result.highlights = clamp(mobile.highlights, -100.0...100.0)
        result.shadows = clamp(mobile.shadows, -100.0...100.0)
        result.whites = clamp(mobile.whites, -100.0...100.0)
        result.blacks = clamp(mobile.blacks, -100.0...100.0)
        result.texture = clamp(mobile.texture, -100.0...100.0)
        result.clarity = clamp(mobile.clarity, -100.0...100.0)
        result.dehaze = clamp(mobile.dehaze, -100.0...100.0)
        result.vibrance = clamp(mobile.vibrance, -100.0...100.0)
        result.saturation = mobile.isMonochrome ? -100.0 : clamp(mobile.saturation, -100.0...100.0)

        // White Balance: Mobile uses relative -100...100 offsets; Desktop uses absolute Kelvin/Tint (nil = As Shot).
        if abs(mobile.temperature) < 0.001 && abs(mobile.tint) < 0.001 {
            result.temperature = nil
            result.tint = nil
        } else {
            let mappedKelvin = clamp(5500.0 + mobile.temperature * 30.0, 2000.0...50000.0)
            let mappedTint = clamp(mobile.tint, -150.0...150.0)
            result.temperature = mappedKelvin
            result.tint = mappedTint
        }

        // Atmosphere
        result.bloomAmount = clamp(mobile.bloom, 0.0...100.0)
        result.grainAmount = clamp(mobile.grain, 0.0...100.0)

        // Crop & rotation
        let aspect: AspectRatio = switch mobile.cropAspect {
        case "original": .original
        case "ratio1x1": .square
        case "ratio4x5": .r4x5
        case "ratio3x2": .r3x2
        case "ratio16x9": .r16x9
        default: .free
        }
        let cropW = clamp(mobile.cropWidth, 0.05...1.0)
        let cropH = clamp(mobile.cropHeight, 0.05...1.0)
        let cropX = clamp(mobile.cropX, 0.0...(1.0 - cropW))
        let cropY = clamp(mobile.cropY, 0.0...(1.0 - cropH))
        result.crop = CropSettings(
            rect: CGRect(x: cropX, y: cropY, width: cropW, height: cropH),
            angle: existing.crop.angle,
            quarterTurns: ((mobile.rotationQuarterTurns % 4) + 4) % 4,
            flipHorizontal: existing.crop.flipHorizontal,
            aspectRatio: aspect
        )

        // Tone Curve
        if let curve = mobile.toneCurve {
            let mappedRGB = mapCurvePoints(curve.rgb)
            let mappedRed = mapCurvePoints(curve.red)
            let mappedGreen = mapCurvePoints(curve.green)
            let mappedBlue = mapCurvePoints(curve.blue)
            let isModified = !ToneCurve.isChannelLinear(mappedRGB)
                || !ToneCurve.isChannelLinear(mappedRed)
                || !ToneCurve.isChannelLinear(mappedGreen)
                || !ToneCurve.isChannelLinear(mappedBlue)
            result.toneCurve = ToneCurve(
                points: mappedRGB,
                redPoints: mappedRed,
                greenPoints: mappedGreen,
                bluePoints: mappedBlue,
                parametric: existing.toneCurve.parametric,
                refineSaturation: isModified ? clamp(curve.refineSaturation, 0.0...100.0) : 100.0,
                isEnabled: curve.isEnabled
            )
        } else {
            result.toneCurve = .linear
        }

        // Color Mixer (8-band HSL)
        if let mixer = mobile.colorMixer {
            var hsl = HSLAdjustments()
            hsl[.red] = mapHSL(mixer.red)
            hsl[.orange] = mapHSL(mixer.orange)
            hsl[.yellow] = mapHSL(mixer.yellow)
            hsl[.green] = mapHSL(mixer.green)
            hsl[.aqua] = mapHSL(mixer.aqua)
            hsl[.blue] = mapHSL(mixer.blue)
            hsl[.purple] = mapHSL(mixer.purple)
            hsl[.magenta] = mapHSL(mixer.magenta)
            result.hsl = hsl
            result.colorMixerEnabled = mixer.isEnabled
        } else {
            result.hsl = HSLAdjustments()
            result.colorMixerEnabled = true
        }

        // Point Color
        if let pc = mobile.pointColor, pc.isEnabled {
            result.pointColorSwatches = pc.swatches.prefix(PointColorSwatch.maxSwatches).map { s in
                PointColorSwatch(
                    sourceR: s.sourceR,
                    sourceG: s.sourceG,
                    sourceB: s.sourceB,
                    sourceHue: s.sourceHue,
                    sourceSaturation: s.sourceSaturation,
                    sourceLuminance: s.sourceLuminance,
                    hueShift: s.hueShift,
                    saturationShift: s.saturationShift,
                    luminanceShift: s.luminanceShift,
                    range: s.range
                )
            }
        } else {
            result.pointColorSwatches = []
        }

        // Non-destructive Liquify (manual strokes + AI Face/Body anchors)
        if let liquify = mobile.liquify {
            result.liquify = liquify
        } else {
            result.liquify = .default
        }

        if let aiDenoise = mobile.aiDenoise {
            result.aiDenoise = aiDenoise
        } else {
            result.aiDenoise = .default
        }

        return result
    }

    public static func applyVideoGrade(_ mobile: HandoffVideoGrade, to existing: VideoGradeSettings) -> VideoGradeSettings {
        var result = existing

        switch mobile.inputProfile {
        case "canonLog3ToRec709":
            result.inputSpace = .canonLog3CinemaGamut
        case "canonLog2ToRec709":
            // Desktop does not have a dedicated C-Log2 CST yet; map cleanly to C-Log3 Cinema Gamut and notify user.
            result.inputSpace = .canonLog3CinemaGamut
        case "appleLogToRec709":
            result.inputSpace = .appleLog
        default:
            result.inputSpace = .rec709
        }

        result.toneMapping = (mobile.toneMapping == "none") ? .none : .softRollOff

        result.primary = PrimaryGradeSettings(
            exposure: mobile.exposure,
            contrast: mobile.contrast,
            highlights: mobile.highlights,
            shadows: mobile.shadows,
            temperature: mobile.temperature,
            tint: mobile.tint,
            saturation: mobile.saturation,
            lift: existing.primary.lift,
            gamma: existing.primary.gamma,
            gain: existing.primary.gain
        )

        if let curve = mobile.toneCurve, curve.isEnabled {
            result.curves = VideoCurvesSettings(
                luma: mapVideoCurvePoints(curve.rgb),
                red: mapVideoCurvePoints(curve.red),
                green: mapVideoCurvePoints(curve.green),
                blue: mapVideoCurvePoints(curve.blue)
            )
        } else {
            result.curves = .identity
        }

        if let mixer = mobile.colorMixer, mixer.isEnabled {
            result.hsl = VideoHSLSettings(
                red: mapVideoHSL(mixer.red),
                orange: mapVideoHSL(mixer.orange),
                yellow: mapVideoHSL(mixer.yellow),
                green: mapVideoHSL(mixer.green),
                aqua: mapVideoHSL(mixer.aqua),
                blue: mapVideoHSL(mixer.blue),
                purple: mapVideoHSL(mixer.purple),
                magenta: mapVideoHSL(mixer.magenta)
            )
        } else {
            result.hsl = .default
        }

        result.effects = VideoEffectsSettings(
            bloom: mobile.bloom ?? 0,
            grain: mobile.grain ?? 0,
            vignette: mobile.vignette ?? 0
        )
        result.denoise = mobile.denoise ?? .default

        return result
    }

    public static func makeVideoClipRange(trimStartSeconds: Double, trimEndSeconds: Double?) -> VideoClipRange {
        let timescale: Int32 = 600
        let inPoint: VideoTimecode? = (trimStartSeconds.isFinite && trimStartSeconds > 0.001)
            ? VideoTimecode(value: Int64((trimStartSeconds * Double(timescale)).rounded()), timescale: timescale)
            : nil
        let outPoint: VideoTimecode? = trimEndSeconds.flatMap { end in
            guard end.isFinite, end > trimStartSeconds else { return nil }
            return VideoTimecode(value: Int64((end * Double(timescale)).rounded()), timescale: timescale)
        }
        return VideoClipRange(inPoint: inPoint, outPoint: outPoint)
    }

    private static func mapCurvePoints(_ pts: [HandoffCurvePoint]) -> [CurvePoint] {
        guard pts.count >= 2 else { return ToneCurve.linearPoints }
        return pts.map { CurvePoint(x: clamp($0.x, 0.0...1.0), y: clamp($0.y, 0.0...1.0)) }
    }

    private static func mapVideoCurvePoints(_ pts: [HandoffCurvePoint]) -> [VideoCurvePoint] {
        guard pts.count >= 2 else { return VideoCurvesSettings.defaultPoints }
        return pts.map { VideoCurvePoint(x: $0.x, y: $0.y) }
    }

    private static func mapHSL(_ band: HandoffHSLBand) -> HSLAdjustment {
        HSLAdjustment(
            hue: clamp(band.hue, -100.0...100.0),
            saturation: clamp(band.saturation, -100.0...100.0),
            luminance: clamp(band.luminance, -100.0...100.0)
        )
    }

    private static func mapVideoHSL(_ band: HandoffHSLBand) -> VideoHSLChannelAdjustment {
        VideoHSLChannelAdjustment(hue: band.hue, saturation: band.saturation, luminance: band.luminance)
    }

    public static func makePhotoGrade(from settings: EditSettings) -> HandoffPhotoGrade {
        let s = settings
        let relTemp: Double = s.temperature.map { min(max(($0 - 5500.0) / 30.0, -100.0), 100.0) } ?? 0.0
        let relTint: Double = s.tint.map { min(max($0, -100.0), 100.0) } ?? 0.0
        let aspectStr: String = switch s.crop.aspectRatio {
        case .original: "original"
        case .square: "ratio1x1"
        case .r4x5: "ratio4x5"
        case .r3x2: "ratio3x2"
        case .r16x9: "ratio16x9"
        default: "free"
        }

        let curve = HandoffToneCurve(
            isEnabled: s.toneCurve.isEnabled,
            refineSaturation: s.toneCurve.refineSaturation,
            rgb: s.toneCurve.points.map { HandoffCurvePoint(x: $0.x, y: $0.y) },
            red: s.toneCurve.redPoints.map { HandoffCurvePoint(x: $0.x, y: $0.y) },
            green: s.toneCurve.greenPoints.map { HandoffCurvePoint(x: $0.x, y: $0.y) },
            blue: s.toneCurve.bluePoints.map { HandoffCurvePoint(x: $0.x, y: $0.y) }
        )

        func hslBand(_ adj: HSLAdjustment) -> HandoffHSLBand {
            HandoffHSLBand(hue: adj.hue, saturation: adj.saturation, luminance: adj.luminance)
        }
        let mixer = HandoffColorMixer(
            isEnabled: s.colorMixerEnabled,
            red: hslBand(s.hsl[.red]),
            orange: hslBand(s.hsl[.orange]),
            yellow: hslBand(s.hsl[.yellow]),
            green: hslBand(s.hsl[.green]),
            aqua: hslBand(s.hsl[.aqua]),
            blue: hslBand(s.hsl[.blue]),
            purple: hslBand(s.hsl[.purple]),
            magenta: hslBand(s.hsl[.magenta])
        )

        let pointColor: HandoffPointColor? = s.pointColorSwatches.isEmpty
            ? nil
            : HandoffPointColor(
                isEnabled: true,
                swatches: s.pointColorSwatches.map { swatch in
                    HandoffPointColorSwatch(
                        sourceR: swatch.sourceR,
                        sourceG: swatch.sourceG,
                        sourceB: swatch.sourceB,
                        sourceHue: swatch.sourceHue,
                        sourceSaturation: swatch.sourceSaturation,
                        sourceLuminance: swatch.sourceLuminance,
                        hueShift: swatch.hueShift,
                        saturationShift: swatch.saturationShift,
                        luminanceShift: swatch.luminanceShift,
                        range: swatch.range
                    )
                }
            )

        return HandoffPhotoGrade(
            exposure: s.exposure,
            contrast: s.contrast,
            highlights: s.highlights,
            shadows: s.shadows,
            whites: s.whites,
            blacks: s.blacks,
            temperature: relTemp,
            tint: relTint,
            texture: s.texture,
            clarity: s.clarity,
            dehaze: s.dehaze,
            vibrance: s.vibrance,
            saturation: s.saturation,
            bloom: s.bloomAmount,
            grain: s.grainAmount,
            isMonochrome: s.saturation <= -99.5,
            cropX: s.crop.rect.origin.x,
            cropY: s.crop.rect.origin.y,
            cropWidth: s.crop.rect.size.width,
            cropHeight: s.crop.rect.size.height,
            cropAspect: aspectStr,
            rotationQuarterTurns: s.crop.quarterTurns,
            toneCurve: curve,
            colorMixer: mixer,
            pointColor: pointColor,
            maskCount: 0,
            liquify: s.liquify.isDefault ? nil : s.liquify,
            aiDenoise: s.aiDenoise.isDefault ? nil : s.aiDenoise
        )
    }

    private static func clamp(_ value: Double, _ range: ClosedRange<Double>) -> Double {
        guard value.isFinite else { return 0 }
        return min(max(value, range.lowerBound), range.upperBound)
    }
}

// MARK: - Bidirectional Export (Desktop -> Mobile)

public struct DesktopHandoffPhotoInput: Sendable {
    public let filename: String
    public let fileSizeBytes: Int64?
    public let rating: Int
    public let settings: EditSettings
    public let editedAt: Date?
    public let ratingUpdatedAt: Date?
    public let gradeUpdatedAt: Date?
    public let lastModifiedByDeviceID: String?

    public init(
        filename: String,
        fileSizeBytes: Int64?,
        rating: Int,
        settings: EditSettings,
        editedAt: Date? = nil,
        ratingUpdatedAt: Date? = nil,
        gradeUpdatedAt: Date? = nil,
        lastModifiedByDeviceID: String? = nil
    ) {
        self.filename = filename
        self.fileSizeBytes = fileSizeBytes
        self.rating = rating
        self.settings = settings
        self.editedAt = editedAt
        self.ratingUpdatedAt = ratingUpdatedAt
        self.gradeUpdatedAt = gradeUpdatedAt
        self.lastModifiedByDeviceID = lastModifiedByDeviceID
    }
}

public struct DesktopHandoffVideoInput: Sendable {
    public let filename: String
    public let fileSizeBytes: Int64?
    public let rating: Int
    public let grade: VideoGradeSettings
    public let editedAt: Date?
    public let ratingUpdatedAt: Date?
    public let gradeUpdatedAt: Date?
    public let lastModifiedByDeviceID: String?

    public init(
        filename: String,
        fileSizeBytes: Int64?,
        rating: Int,
        grade: VideoGradeSettings,
        editedAt: Date? = nil,
        ratingUpdatedAt: Date? = nil,
        gradeUpdatedAt: Date? = nil,
        lastModifiedByDeviceID: String? = nil
    ) {
        self.filename = filename
        self.fileSizeBytes = fileSizeBytes
        self.rating = rating
        self.grade = grade
        self.editedAt = editedAt
        self.ratingUpdatedAt = ratingUpdatedAt
        self.gradeUpdatedAt = gradeUpdatedAt
        self.lastModifiedByDeviceID = lastModifiedByDeviceID
    }
}

extension VeyoHandoffPack {
    public static func decode(from data: Data) throws -> VeyoHandoffPack {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let pack = try decoder.decode(VeyoHandoffPack.self, from: data)
        guard pack.schemaVersion <= currentSchemaVersion else {
            throw VeyoHandoffError.unsupportedSchemaVersion(pack.schemaVersion)
        }
        return pack
    }

    public func encodeJSON() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(self)
    }

    public static func buildFromDesktop(
        projectID: UUID = UUID(),
        albumSyncID: UUID? = nil,
        deviceID: String? = nil,
        projectName: String,
        photos: [DesktopHandoffPhotoInput],
        videos: [DesktopHandoffVideoInput]
    ) -> VeyoHandoffPack {
        var items: [VeyoHandoffItem] = []
        items.reserveCapacity(photos.count + videos.count)

        for photo in photos {
            let s = photo.settings
            let photoGrade = VeyoHandoffMapper.makePhotoGrade(from: s)
            let effectiveRatingAt = photo.ratingUpdatedAt ?? (photo.rating > 0 ? photo.editedAt : nil)
            let effectiveGradeAt = photo.gradeUpdatedAt ?? (!s.isDefault ? photo.editedAt : nil)
            let effectiveEditedAt = [photo.editedAt, effectiveRatingAt, effectiveGradeAt].compactMap { $0 }.max()
            let modifierDeviceID = photo.lastModifiedByDeviceID ?? (effectiveEditedAt != nil ? deviceID : nil)

            items.append(VeyoHandoffItem(
                assetType: "photo",
                filename: photo.filename,
                relativePath: nil,
                fileSizeBytes: photo.fileSizeBytes,
                rating: photo.rating,
                isEdited: !s.isDefault || photo.rating > 0,
                editedAt: effectiveEditedAt,
                ratingUpdatedAt: effectiveRatingAt,
                gradeUpdatedAt: effectiveGradeAt,
                lastModifiedByDeviceID: modifierDeviceID,
                photoGrade: photoGrade,
                videoGrade: nil
            ))
        }

        for video in videos {
            let g = video.grade
            let profileStr: String = switch g.inputSpace {
            case .canonLog3CinemaGamut: "canonLog3ToRec709"
            case .appleLog: "appleLogToRec709"
            default: "rec709Direct"
            }
            let videoGrade = HandoffVideoGrade(
                inputProfile: profileStr,
                toneMapping: g.toneMapping == .none ? "none" : "softRollOff",
                exposure: g.primary.exposure,
                contrast: g.primary.contrast,
                highlights: g.primary.highlights,
                shadows: g.primary.shadows,
                temperature: g.primary.temperature,
                tint: g.primary.tint,
                saturation: g.primary.saturation,
                toneCurve: nil,
                colorMixer: nil,
                trimStartSeconds: 0,
                trimEndSeconds: nil,
                lookPresetID: nil,
                bloom: g.effects.bloom > 0 ? g.effects.bloom : nil,
                grain: g.effects.grain > 0 ? g.effects.grain : nil,
                vignette: abs(g.effects.vignette) > 1e-4 ? g.effects.vignette : nil,
                denoise: g.denoise.isDefault ? nil : g.denoise
            )
            let effectiveRatingAt = video.ratingUpdatedAt ?? (video.rating > 0 ? video.editedAt : nil)
            let effectiveGradeAt = video.gradeUpdatedAt ?? (!g.isDefault ? video.editedAt : nil)
            let effectiveEditedAt = [video.editedAt, effectiveRatingAt, effectiveGradeAt].compactMap { $0 }.max()
            let modifierDeviceID = video.lastModifiedByDeviceID ?? (effectiveEditedAt != nil ? deviceID : nil)

            items.append(VeyoHandoffItem(
                assetType: "video",
                filename: video.filename,
                relativePath: nil,
                fileSizeBytes: video.fileSizeBytes,
                rating: video.rating,
                isEdited: !g.isDefault || video.rating > 0,
                editedAt: effectiveEditedAt,
                ratingUpdatedAt: effectiveRatingAt,
                gradeUpdatedAt: effectiveGradeAt,
                lastModifiedByDeviceID: modifierDeviceID,
                photoGrade: nil,
                videoGrade: videoGrade
            ))
        }

        return VeyoHandoffPack(
            schemaVersion: VeyoHandoffPack.currentSchemaVersion,
            exportedAt: Date(),
            sourceApp: "VeyoDesktop",
            projectID: projectID,
            albumSyncID: albumSyncID ?? projectID,
            projectName: projectName,
            workflowMode: videos.isEmpty ? "photo" : "video",
            items: items
        )
    }
}

