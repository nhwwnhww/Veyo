import EditEngine
import Foundation

/// Registry of the 8 built-in Veyo transitions described via `CloudEffectCatalogEntry`
/// so built-in and Google Drive cloud transitions share the same UI, parameter specs, and renderer.
public enum BuiltInTransitionsLibrary {
    public static let filterCategories: [String] = [
        "全部",
        "方向模糊",
        "运镜拉伸",
        "旋转动感",
        "基础叠化",
        "云端",
    ]

    public static let entries: [CloudEffectCatalogEntry] = [
        CloudEffectCatalogEntry(
            id: "blur_left",
            name: "向左模糊",
            category: "方向模糊",
            kind: .transition,
            version: "1.0.0",
            summary: "向左方向运动模糊与轻微位移衔接，适合快节奏横向切镜",
            defaultDurationSec: 0.50,
            parameters: [
                CloudEffectParameterSpec(key: "intensity", label: "模糊强度", defaultValue: 0.70, minValue: 0.0, maxValue: 1.0),
                CloudEffectParameterSpec(key: "angle", label: "微调角度 (°)", defaultValue: 0.0, minValue: -30.0, maxValue: 30.0),
            ]
        ),
        CloudEffectCatalogEntry(
            id: "blur_up",
            name: "向上模糊",
            category: "方向模糊",
            kind: .transition,
            version: "1.0.0",
            summary: "向上方向运动模糊与垂直滑切衔接，适合航拍或俯仰转场",
            defaultDurationSec: 0.50,
            parameters: [
                CloudEffectParameterSpec(key: "intensity", label: "模糊强度", defaultValue: 0.70, minValue: 0.0, maxValue: 1.0),
                CloudEffectParameterSpec(key: "angle", label: "微调角度 (°)", defaultValue: 0.0, minValue: -30.0, maxValue: 30.0),
            ]
        ),
        CloudEffectCatalogEntry(
            id: "stretch_left",
            name: "向左拉伸",
            category: "运镜拉伸",
            kind: .transition,
            version: "1.0.0",
            summary: "沿水平方向向左非线性甩镜拉伸并叠加动感模糊",
            defaultDurationSec: 0.50,
            parameters: [
                CloudEffectParameterSpec(key: "stretch", label: "拉伸强度", defaultValue: 1.00, minValue: 0.2, maxValue: 2.0),
                CloudEffectParameterSpec(key: "motionBlur", label: "动感模糊", defaultValue: 0.65, minValue: 0.0, maxValue: 1.0),
            ]
        ),
        CloudEffectCatalogEntry(
            id: "stretch_right",
            name: "向右拉伸",
            category: "运镜拉伸",
            kind: .transition,
            version: "1.0.0",
            summary: "沿水平方向向右非线性甩镜拉伸并叠加动感模糊",
            defaultDurationSec: 0.50,
            parameters: [
                CloudEffectParameterSpec(key: "stretch", label: "拉伸强度", defaultValue: 1.00, minValue: 0.2, maxValue: 2.0),
                CloudEffectParameterSpec(key: "motionBlur", label: "动感模糊", defaultValue: 0.65, minValue: 0.0, maxValue: 1.0),
            ]
        ),
        CloudEffectCatalogEntry(
            id: "zoom_out",
            name: "推远",
            category: "运镜拉伸",
            kind: .transition,
            version: "1.0.0",
            summary: "前画面向外推远并叠加径向模糊，后画面从外围自然推入归位",
            defaultDurationSec: 0.50,
            parameters: [
                CloudEffectParameterSpec(key: "scale", label: "缩放倍率", defaultValue: 1.65, minValue: 1.1, maxValue: 2.5),
                CloudEffectParameterSpec(key: "radialBlur", label: "径向模糊", defaultValue: 0.55, minValue: 0.0, maxValue: 1.0),
            ]
        ),
        CloudEffectCatalogEntry(
            id: "spin_cw",
            name: "顺时针旋转",
            category: "旋转动感",
            kind: .transition,
            version: "1.0.0",
            summary: "围绕画面中心顺时针旋转并自动缩放补偿防黑边",
            defaultDurationSec: 0.50,
            parameters: [
                CloudEffectParameterSpec(key: "rotationDegrees", label: "旋转角度 (°)", defaultValue: 90.0, minValue: 45.0, maxValue: 360.0),
                CloudEffectParameterSpec(key: "zoomFill", label: "防黑边缩放", defaultValue: 1.25, minValue: 1.0, maxValue: 1.6),
            ]
        ),
        CloudEffectCatalogEntry(
            id: "cross_dissolve",
            name: "胶片柔和叠化",
            category: "基础叠化",
            kind: .transition,
            version: "1.0.0",
            summary: "10-bit 线性光影柔和叠化，适合人像与风景慢切",
            defaultDurationSec: 0.50,
            parameters: [
                CloudEffectParameterSpec(key: "intensity", label: "柔化曲线", defaultValue: 0.50, minValue: 0.0, maxValue: 1.0),
            ]
        ),
        CloudEffectCatalogEntry(
            id: "dip_to_black",
            name: "电影黑场过渡",
            category: "基础叠化",
            kind: .transition,
            version: "1.0.0",
            summary: "平滑沉入纯黑并可选短暂黑场停留，适合章节切换",
            defaultDurationSec: 0.60,
            parameters: [
                CloudEffectParameterSpec(key: "holdBlack", label: "黑场停留", defaultValue: 0.15, minValue: 0.0, maxValue: 0.4),
            ]
        ),
    ]

    public static func entry(for effectID: String) -> CloudEffectCatalogEntry? {
        entries.first { $0.id == effectID }
    }

    public static func isBuiltIn(_ effectID: String) -> Bool {
        entries.contains { $0.id == effectID }
    }

    public static func defaultParameters(for entry: CloudEffectCatalogEntry) -> [String: Double] {
        var params: [String: Double] = [:]
        for spec in entry.parameters {
            params[spec.key] = spec.defaultValue
        }
        return params
    }

    public static func makeTransition(
        from entry: CloudEffectCatalogEntry,
        source: TimelineTransitionSource
    ) -> TimelineTransition {
        TimelineTransition(
            effectID: entry.id,
            name: entry.name,
            durationSeconds: entry.defaultDurationSec,
            easing: .easeInOut,
            parameters: defaultParameters(for: entry),
            source: source,
            cloudVersion: source == .cloud ? entry.version : nil
        )
    }

    public static func symbolName(for effectID: String) -> String {
        switch effectID {
        case "blur_left": "arrow.left.to.line.compact"
        case "blur_up": "arrow.up.to.line.compact"
        case "stretch_left": "chevron.left.2"
        case "stretch_right": "chevron.right.2"
        case "zoom_out": "arrow.down.right.and.arrow.up.left"
        case "zoom_blur": "plus.magnifyingglass"
        case "spin_cw": "arrow.clockwise.circle"
        case "cross_dissolve": "circle.lefthalf.filled"
        case "dip_to_black": "moon.fill"
        case "whip_pan": "arrow.left.and.right"
        case "rgb_glitch": "waveform.path.ecg"
        default: "wand.and.stars"
        }
    }
}
