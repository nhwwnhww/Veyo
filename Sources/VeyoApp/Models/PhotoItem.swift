import AppKit
import EditEngine
import Foundation
import RawCore

enum AppModule: String, CaseIterable, Identifiable {
    case library = "Library"
    case develop = "Develop"

    var id: String { rawValue }
}

enum FlagFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case picked = "Picked"
    case unflagged = "Unflagged"
    case rejected = "Rejected"

    var id: String { rawValue }
}

struct EditHistoryEntry: Identifiable, Equatable {
    let id = UUID()
    let label: String
    let settings: EditSettings
    let timestamp: Date
}

@MainActor
final class PhotoItem: ObservableObject, CatalogMediaItem {
    let id: UUID
    @Published var url: URL
    var bookmarkData: Data?
    var fileSizeBytes: Int64?
    let importedAt: Date?
    var fileTimestamp: Date?
    private var securityScopedURL: URL?

    var filename: String { url.lastPathComponent }

    @Published var thumbnail: CGImage?
    @Published var metadata: PhotoMetadata?
    @Published var source: RawImageSource?
    @Published var loadError: String?
    @Published var isMissing: Bool = false

    @Published var settings: EditSettings {
        didSet {
            if !suppressEditedAtTracking && oldValue != settings {
                let now = Date()
                gradeUpdatedAt = now
                editedAt = now
                lastModifiedByDeviceID = nil
            }
        }
    }
    @Published var rating: Int {
        didSet {
            if !suppressEditedAtTracking && oldValue != rating {
                let now = Date()
                ratingUpdatedAt = now
                editedAt = now
                lastModifiedByDeviceID = nil
            }
        }
    }
    @Published var flag: PickFlag
    var editedAt: Date?
    var ratingUpdatedAt: Date?
    var gradeUpdatedAt: Date?
    var lastModifiedByDeviceID: String?
    var suppressEditedAtTracking: Bool = false

    @Published var history: [EditHistoryEntry]
    @Published var historyIndex: Int

    /// Reused per-photo so EditPipeline's internal decode cache remains intact across edits.
    var pipeline: EditPipeline?

    init(
        id: UUID = UUID(),
        url: URL,
        bookmarkData: Data? = nil,
        fileSizeBytes: Int64? = nil,
        importedAt: Date? = Date(),
        fileTimestamp: Date? = nil
    ) {
        let standardized = url.standardizedFileURL
        self.id = id
        self.url = standardized
        self.bookmarkData = bookmarkData
        self.fileSizeBytes = fileSizeBytes
        self.importedAt = importedAt
        self.fileTimestamp = fileTimestamp
        self.settings = .default
        self.rating = 0
        self.flag = .none
        self.history = [
            EditHistoryEntry(label: "Import", settings: .default, timestamp: Date())
        ]
        self.historyIndex = 0
    }

    init(
        record: CatalogPhotoRecord,
        resolvedURL: URL,
        isMissing: Bool,
        securityScopedURL: URL?,
        fileTimestamp: Date? = nil
    ) {
        self.id = record.id
        self.url = resolvedURL.standardizedFileURL
        self.bookmarkData = record.bookmarkData
        self.fileSizeBytes = record.fileSizeBytes
        self.importedAt = record.importedAt
        self.fileTimestamp = fileTimestamp
        self.securityScopedURL = securityScopedURL
        self.isMissing = isMissing
        self.metadata = record.metadata?.toPhotoMetadata()
        self.settings = record.settings
        self.rating = max(0, min(5, record.rating))
        self.flag = record.flag
        self.editedAt = record.editedAt
        self.ratingUpdatedAt = record.ratingUpdatedAt
        self.gradeUpdatedAt = record.gradeUpdatedAt
        self.history = [
            EditHistoryEntry(label: "Opened", settings: record.settings, timestamp: Date())
        ]
        self.historyIndex = 0
    }

    deinit {
        securityScopedURL?.stopAccessingSecurityScopedResource()
    }

    var canUndo: Bool { historyIndex > 0 }
    var canRedo: Bool { historyIndex < history.count - 1 }

    var isEdited: Bool { !settings.isDefault }

    var sidecarDocument: SidecarDocument {
        var doc = SidecarDocument()
        doc.settings = settings
        doc.rating = rating
        doc.flag = flag
        return doc
    }

    func updateOriginalLocation(
        url newURL: URL,
        bookmarkData newBookmark: Data?,
        securityScopedURL newScoped: URL?,
        fileSizeBytes newFileSizeBytes: Int64? = nil,
        fileTimestamp newFileTimestamp: Date? = nil
    ) {
        if let oldScoped = securityScopedURL, oldScoped != newScoped {
            oldScoped.stopAccessingSecurityScopedResource()
        }
        self.url = newURL.standardizedFileURL
        self.bookmarkData = newBookmark
        self.securityScopedURL = newScoped
        if let newFileSizeBytes {
            self.fileSizeBytes = newFileSizeBytes
        }
        if let newFileTimestamp {
            self.fileTimestamp = newFileTimestamp
        }
        self.isMissing = false
        self.source = nil
        self.pipeline = nil
        self.loadError = nil
    }

    func markMissing() {
        securityScopedURL?.stopAccessingSecurityScopedResource()
        securityScopedURL = nil
        self.isMissing = true
        self.source = nil
        self.pipeline = nil
        self.loadError = nil
    }

    func toCatalogRecord() -> CatalogPhotoRecord {
        CatalogPhotoRecord(
            id: id,
            originalPath: url.standardizedFileURL.path,
            bookmarkData: bookmarkData,
            filename: filename,
            importedAt: importedAt,
            fileSizeBytes: fileSizeBytes,
            metadata: metadata.map { CatalogMetadata(from: $0) },
            rating: rating,
            flag: flag,
            settings: settings,
            editedAt: editedAt,
            ratingUpdatedAt: ratingUpdatedAt,
            gradeUpdatedAt: gradeUpdatedAt
        )
    }

    func applyLoadedSidecar(_ doc: SidecarDocument) {
        self.settings = doc.settings
        self.rating = max(0, min(5, doc.rating))
        self.flag = doc.flag
        self.history = [
            EditHistoryEntry(label: "Opened", settings: doc.settings, timestamp: Date())
        ]
        self.historyIndex = 0
    }

    func recordHistory(label: String, newSettings: EditSettings) {
        if historyIndex < history.count - 1 {
            history.removeSubrange((historyIndex + 1)..<history.count)
        }
        history.append(EditHistoryEntry(label: label, settings: newSettings, timestamp: Date()))
        historyIndex = history.count - 1
    }

    func undo() -> Bool {
        guard canUndo else { return false }
        historyIndex -= 1
        settings = history[historyIndex].settings
        return true
    }

    func redo() -> Bool {
        guard canRedo else { return false }
        historyIndex += 1
        settings = history[historyIndex].settings
        return true
    }

    func jumpToHistory(index: Int) -> Bool {
        guard index >= 0 && index < history.count && index != historyIndex else { return false }
        historyIndex = index
        settings = history[index].settings
        return true
    }
}

extension EditSettings {
    static func describeChange(from old: EditSettings, to new: EditSettings) -> String {
        if new.isDefault && !old.isDefault {
            return "Reset All"
        }
        var changes: [String] = []
        if old.temperature != new.temperature || old.tint != new.tint {
            changes.append("White Balance")
        }
        if old.exposure != new.exposure {
            changes.append(String(format: "Exposure %+.2f", new.exposure))
        }
        if old.contrast != new.contrast {
            changes.append(String(format: "Contrast %+.0f", new.contrast))
        }
        if old.highlights != new.highlights {
            changes.append(String(format: "Highlights %+.0f", new.highlights))
        }
        if old.shadows != new.shadows {
            changes.append(String(format: "Shadows %+.0f", new.shadows))
        }
        if old.whites != new.whites {
            changes.append(String(format: "Whites %+.0f", new.whites))
        }
        if old.blacks != new.blacks {
            changes.append(String(format: "Blacks %+.0f", new.blacks))
        }
        if old.texture != new.texture {
            changes.append(String(format: "Texture %+.0f", new.texture))
        }
        if old.clarity != new.clarity {
            changes.append(String(format: "Clarity %+.0f", new.clarity))
        }
        if old.dehaze != new.dehaze {
            changes.append(String(format: "Dehaze %+.0f", new.dehaze))
        }
        if old.vibrance != new.vibrance {
            changes.append(String(format: "Vibrance %+.0f", new.vibrance))
        }
        if old.saturation != new.saturation {
            changes.append(String(format: "Saturation %+.0f", new.saturation))
        }
        if old.toneCurve != new.toneCurve {
            changes.append(describeToneCurveDelta(from: old.toneCurve, to: new.toneCurve))
        }
        if old.colorMixerEnabled != new.colorMixerEnabled ||
            old.hsl != new.hsl ||
            old.pointColorSwatches != new.pointColorSwatches {
            changes.append(describeColorMixerDelta(from: old, to: new))
        }
        if old.colorGrading != new.colorGrading {
            changes.append(describeColorGradingDelta(from: old.colorGrading, to: new.colorGrading))
        }
        if old.detail != new.detail {
            changes.append(describeDetailDelta(from: old.detail, to: new.detail))
        }
        if old.lensCorrection != new.lensCorrection {
            changes.append("Lens Correction")
        }
        if old.lensProfileID != new.lensProfileID {
            changes.append("Lens Profile")
        }
        if old.removeChromaticAberration != new.removeChromaticAberration {
            changes.append("Chromatic Aberration")
        }
        if old.lensDistortionAmount != new.lensDistortionAmount {
            changes.append(String(format: "Lens Distortion %.0f%%", new.lensDistortionAmount))
        }
        if old.lensVignettingAmount != new.lensVignettingAmount {
            changes.append(String(format: "Lens Vignetting %.0f%%", new.lensVignettingAmount))
        }
        if old.vignetteAmount != new.vignetteAmount {
            changes.append(String(format: "Vignette %+.0f", new.vignetteAmount))
        }
        if old.grainAmount != new.grainAmount {
            changes.append(String(format: "Grain %.0f", new.grainAmount))
        }
        if old.crop != new.crop {
            changes.append("Crop & Rotate")
        }
        if old.masks != new.masks {
            changes.append(describeMaskDelta(from: old.masks, to: new.masks))
        }

        if changes.isEmpty {
            return "Edit Settings"
        } else if changes.count == 1 {
            return changes[0]
        } else if changes.count == 2 {
            return changes.joined(separator: ", ")
        } else {
            return "\(changes[0]) +\(changes.count - 1)"
        }
    }

    private static func describeMaskDelta(from old: [MaskLayer], to new: [MaskLayer]) -> String {
        if new.count > old.count, let added = new.last {
            return "Add Mask: \(added.name)"
        }
        if new.count < old.count {
            return "Delete Mask"
        }
        for (o, n) in zip(old, new) where o != n {
            if o.isInverted != n.isInverted { return "Invert Mask: \(n.name)" }
            if o.isEnabled != n.isEnabled { return n.isEnabled ? "Show Mask: \(n.name)" : "Hide Mask: \(n.name)" }
            if o.name != n.name { return "Rename Mask: \(n.name)" }
            if abs(o.feather - n.feather) > 1e-4 { return String(format: "Mask Feather %.0f", n.feather) }
            if abs(o.opacity - n.opacity) > 1e-4 { return String(format: "Mask Opacity %.0f%%", n.opacity) }
            if n.adjustments.isDefault && !o.adjustments.isDefault { return "Reset Mask: \(n.name)" }
            if o.adjustments.exposure != n.adjustments.exposure {
                return String(format: "Mask %@ (Exposure %+.2f)", n.name, n.adjustments.exposure)
            }
            return "Edit Mask: \(n.name)"
        }
        return "Edit Masks"
    }

    private static func describeToneCurveDelta(from old: ToneCurve, to new: ToneCurve) -> String {
        if old.isEnabled != new.isEnabled &&
            old.parametric == new.parametric &&
            old.points == new.points &&
            old.redPoints == new.redPoints &&
            old.greenPoints == new.greenPoints &&
            old.bluePoints == new.bluePoints &&
            old.refineSaturation == new.refineSaturation {
            return new.isEnabled ? "Enable Tone Curve" : "Disable Tone Curve"
        }
        if new == .linear && old != .linear {
            return "Reset Tone Curve"
        }
        let paramChanged = old.parametric != new.parametric
        let rgbChanged = old.points != new.points
        let satChanged = abs(old.refineSaturation - new.refineSaturation) > 1e-4
        let rChanged = old.redPoints != new.redPoints
        let gChanged = old.greenPoints != new.greenPoints
        let bChanged = old.bluePoints != new.bluePoints

        if satChanged && !paramChanged && !rgbChanged && !rChanged && !gChanged && !bChanged {
            return String(format: "Refine Saturation %.0f", new.refineSaturation)
        }
        if paramChanged && !rgbChanged && !satChanged && !rChanged && !gChanged && !bChanged {
            return "Parametric Curve"
        }
        if rChanged && !paramChanged && !rgbChanged && !satChanged && !gChanged && !bChanged {
            return "Tone Curve (Red)"
        }
        if gChanged && !paramChanged && !rgbChanged && !satChanged && !rChanged && !bChanged {
            return "Tone Curve (Green)"
        }
        if bChanged && !paramChanged && !rgbChanged && !satChanged && !rChanged && !gChanged {
            return "Tone Curve (Blue)"
        }
        return "Tone Curve"
    }

    private static func describeColorMixerDelta(from old: EditSettings, to new: EditSettings) -> String {
        let enabledChanged = old.colorMixerEnabled != new.colorMixerEnabled
        let hslChanged = old.hsl != new.hsl
        let pcChanged = old.pointColorSwatches != new.pointColorSwatches

        if enabledChanged && !hslChanged && !pcChanged {
            return new.colorMixerEnabled ? "Enable Color Mixer" : "Disable Color Mixer"
        }
        if new.colorMixerEnabled && new.hsl == HSLAdjustments() && new.pointColorSwatches.isEmpty &&
            (!old.colorMixerEnabled || old.hsl != HSLAdjustments() || !old.pointColorSwatches.isEmpty) {
            return "Reset Color Mixer"
        }
        if pcChanged && !hslChanged {
            if new.pointColorSwatches.count > old.pointColorSwatches.count {
                return "Add Point Color Sample"
            }
            if new.pointColorSwatches.count < old.pointColorSwatches.count {
                return "Delete Point Color Sample"
            }
            return "Point Color"
        }
        if hslChanged && !pcChanged {
            return "Color Mixer (HSL)"
        }
        return "Color Mixer"
    }

    private static func describeColorGradingDelta(from old: ColorGradingSettings, to new: ColorGradingSettings) -> String {
        if old.isEnabled != new.isEnabled &&
            old.shadows == new.shadows &&
            old.midtones == new.midtones &&
            old.highlights == new.highlights &&
            old.global == new.global &&
            old.blending == new.blending &&
            old.balance == new.balance {
            return new.isEnabled ? "Enable Color Grading" : "Disable Color Grading"
        }
        if new == .default && old != .default {
            return "Reset Color Grading"
        }
        let sChanged = old.shadows != new.shadows
        let mChanged = old.midtones != new.midtones
        let hChanged = old.highlights != new.highlights
        let gChanged = old.global != new.global
        let blendChanged = abs(old.blending - new.blending) > 1e-4
        let balChanged = abs(old.balance - new.balance) > 1e-4

        if sChanged && !mChanged && !hChanged && !gChanged && !blendChanged && !balChanged {
            return "Color Grading (Shadows)"
        }
        if mChanged && !sChanged && !hChanged && !gChanged && !blendChanged && !balChanged {
            return "Color Grading (Midtones)"
        }
        if hChanged && !sChanged && !mChanged && !gChanged && !blendChanged && !balChanged {
            return "Color Grading (Highlights)"
        }
        if gChanged && !sChanged && !mChanged && !hChanged && !blendChanged && !balChanged {
            return "Color Grading (Global)"
        }
        if blendChanged && !sChanged && !mChanged && !hChanged && !gChanged && !balChanged {
            return String(format: "Color Grading Blending %.0f", new.blending)
        }
        if balChanged && !sChanged && !mChanged && !hChanged && !gChanged && !blendChanged {
            return String(format: "Color Grading Balance %+.0f", new.balance)
        }
        return "Color Grading"
    }

    private static func describeDetailDelta(from old: DetailSettings, to new: DetailSettings) -> String {
        if old.isEnabled != new.isEnabled &&
            old.sharpeningAmount == new.sharpeningAmount &&
            old.sharpeningRadius == new.sharpeningRadius &&
            old.sharpeningDetail == new.sharpeningDetail &&
            old.sharpeningMasking == new.sharpeningMasking &&
            old.luminanceNoiseReduction == new.luminanceNoiseReduction &&
            old.luminanceNoiseDetail == new.luminanceNoiseDetail &&
            old.luminanceNoiseContrast == new.luminanceNoiseContrast &&
            old.colorNoiseReduction == new.colorNoiseReduction &&
            old.colorNoiseDetail == new.colorNoiseDetail &&
            old.colorNoiseSmoothness == new.colorNoiseSmoothness {
            return new.isEnabled ? "Enable Detail" : "Disable Detail"
        }
        if new == .default && old != .default {
            return "Reset Detail"
        }

        let sharpChanged = old.sharpeningAmount != new.sharpeningAmount ||
            old.sharpeningRadius != new.sharpeningRadius ||
            old.sharpeningDetail != new.sharpeningDetail ||
            old.sharpeningMasking != new.sharpeningMasking
        let lumNRChanged = old.luminanceNoiseReduction != new.luminanceNoiseReduction ||
            old.luminanceNoiseDetail != new.luminanceNoiseDetail ||
            old.luminanceNoiseContrast != new.luminanceNoiseContrast
        let colorNRChanged = old.colorNoiseReduction != new.colorNoiseReduction ||
            old.colorNoiseDetail != new.colorNoiseDetail ||
            old.colorNoiseSmoothness != new.colorNoiseSmoothness

        if sharpChanged && !lumNRChanged && !colorNRChanged {
            if old.sharpeningAmount != new.sharpeningAmount {
                return String(format: "Sharpening %.0f", new.sharpeningAmount)
            }
            if old.sharpeningRadius != new.sharpeningRadius {
                return String(format: "Sharpening Radius %.1f", new.sharpeningRadius)
            }
            if old.sharpeningDetail != new.sharpeningDetail {
                return String(format: "Sharpening Detail %.0f", new.sharpeningDetail)
            }
            return String(format: "Sharpening Masking %.0f", new.sharpeningMasking)
        }
        if lumNRChanged && !sharpChanged && !colorNRChanged {
            return String(format: "Luminance NR %.0f", new.luminanceNoiseReduction)
        }
        if colorNRChanged && !sharpChanged && !lumNRChanged {
            return String(format: "Color NR %.0f", new.colorNoiseReduction)
        }
        if (lumNRChanged || colorNRChanged) && !sharpChanged {
            return "Noise Reduction"
        }
        return "Detail"
    }
}
