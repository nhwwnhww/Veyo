import AppKit
import Foundation
import SwiftUI

/// Represents a single keyboard shortcut combination (key + modifiers) that can be
/// displayed as macOS keycaps, persisted to `UserDefaults`, and matched against `NSEvent`.
struct ShortcutCombo: Codable, Equatable, Hashable, Sendable {
    /// Physical keyCode for special non-printable keys (e.g. Tab=48, Space=49, Left=123, Right=124),
    /// or `nil` when matched by `charactersIgnoringModifiers`.
    var keyCode: UInt16?
    /// Canonical lowercased key identifier (e.g. `"g"`, `"tab"`, `"space"`, `"\\"`, `"["`, `"]"`).
    var key: String
    var command: Bool
    var shift: Bool
    var option: Bool
    var control: Bool

    init(
        key: String,
        keyCode: UInt16? = nil,
        command: Bool = false,
        shift: Bool = false,
        option: Bool = false,
        control: Bool = false
    ) {
        self.key = key.lowercased()
        self.keyCode = keyCode
        self.command = command
        self.shift = shift
        self.option = option
        self.control = control
    }

    var displayTokens: [String] {
        var tokens: [String] = []
        if control { tokens.append("⌃") }
        if option { tokens.append("⌥") }
        if shift { tokens.append("⇧") }
        if command { tokens.append("⌘") }
        tokens.append(Self.displayKeyLabel(key: key, keyCode: keyCode))
        return tokens
    }

    var displayString: String {
        displayTokens.joined()
    }

    func matches(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        guard flags.contains(.command) == command,
              flags.contains(.shift) == shift,
              flags.contains(.option) == option,
              flags.contains(.control) == control else {
            return false
        }
        if let expectedCode = keyCode {
            return event.keyCode == expectedCode
        }
        guard let chars = event.charactersIgnoringModifiers?.lowercased(), !chars.isEmpty else {
            return false
        }
        return chars == key
    }

    /// Captures a user keydown event for the interactive shortcut recorder.
    /// Returns `nil` for Escape (cancel) or unmappable bare control keys.
    static func from(event: NSEvent) -> ShortcutCombo? {
        // Escape cancels recording
        if event.keyCode == 53 {
            return nil
        }

        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let specialKeys: [UInt16: String] = [
            48: "tab",
            49: "space",
            36: "return",
            51: "delete",
            117: "forwarddelete",
            123: "left",
            124: "right",
            125: "down",
            126: "up",
            122: "f1", 120: "f2", 99: "f3", 118: "f4",
            96: "f5", 97: "f6", 98: "f7", 100: "f8",
            101: "f9", 109: "f10", 103: "f11", 111: "f12"
        ]

        if let specialName = specialKeys[event.keyCode] {
            return ShortcutCombo(
                key: specialName,
                keyCode: event.keyCode,
                command: flags.contains(.command),
                shift: flags.contains(.shift),
                option: flags.contains(.option),
                control: flags.contains(.control)
            )
        }

        guard let raw = event.charactersIgnoringModifiers?.lowercased(),
              raw.count == 1,
              let scalar = raw.unicodeScalars.first,
              !CharacterSet.controlCharacters.contains(scalar) else {
            return nil
        }

        return ShortcutCombo(
            key: raw,
            keyCode: nil,
            command: flags.contains(.command),
            shift: flags.contains(.shift),
            option: flags.contains(.option),
            control: flags.contains(.control)
        )
    }

    private static func displayKeyLabel(key: String, keyCode: UInt16?) -> String {
        switch key {
        case "tab": return "Tab"
        case "space": return "Space"
        case "return": return "↩"
        case "delete": return "⌫"
        case "forwarddelete": return "⌦"
        case "left": return "←"
        case "right": return "→"
        case "up": return "↑"
        case "down": return "↓"
        case "\\": return "\\"
        case "[": return "["
        case "]": return "]"
        case "=": return "="
        case "-": return "-"
        case "/": return "/"
        default:
            if key.hasPrefix("f"), Int(key.dropFirst()) != nil {
                return key.uppercased()
            }
            return key.uppercased()
        }
    }
}

enum ShortcutScope: String, Sendable {
    case global
    case photo
    case video

    func overlaps(with other: ShortcutScope) -> Bool {
        self == .global || other == .global || self == other
    }
}

enum ShortcutCategory: String, CaseIterable, Identifiable, Sendable {
    case general = "通用与导航"
    case photoLibrary = "照片库与选片"
    case photoDevelop = "照片暗房与液化"
    case videoTimeline = "视频剪辑与时间线"
    case videoColor = "视频调色与预览"
    case gestures = "触控板与交互技巧"

    var id: String { rawValue }

    var iconName: String {
        switch self {
        case .general: return "command"
        case .photoLibrary: return "photo.on.rectangle.angled"
        case .photoDevelop: return "slider.horizontal.3"
        case .videoTimeline: return "film.stack"
        case .videoColor: return "circle.lefthalf.filled"
        case .gestures: return "hand.draw"
        }
    }
}

/// All customizable runtime keyboard actions handled by `KeyboardShortcutMonitor`.
enum ShortcutActionID: String, CaseIterable, Identifiable, Codable, Sendable {
    // Global / Navigation
    case switchToLibrary
    case switchToDevelop
    case toggleSidebars
    case toggleFullscreen

    // Photo Develop & Liquify
    case photoBeforeAfter
    case photoToggleFit100
    case photoToggleClipping
    case photoWhiteBalanceEyedropper
    case photoToggleMasking
    case photoToggleMaskOverlay
    case photoLiquifyBrushSmaller
    case photoLiquifyBrushLarger

    // Video Timeline & Playback
    case videoPlayPause
    case videoShuttleReverse
    case videoShuttlePause
    case videoShuttleForward
    case videoMarkIn
    case videoMarkOut
    case videoClearInOut
    case videoSplitClip
    case videoToggleCrop
    case videoToggleMuteAudio

    // Video Color & Culling
    case videoBeforeAfter
    case videoPickFlag
    case videoRejectFlag
    case videoUnflag

    var id: String { rawValue }
}

struct ShortcutDefinition: Identifiable, Sendable {
    let id: ShortcutActionID
    let category: ShortcutCategory
    let scope: ShortcutScope
    let title: String
    let subtitle: String
    let defaultCombo: ShortcutCombo
}

struct ReferenceShortcutItem: Identifiable, Sendable {
    let id: String
    let category: ShortcutCategory
    let title: String
    let subtitle: String
    let keysDisplay: String
}

/// Centralized customizable shortcut store persisted in `UserDefaults`.
/// Consumed directly by `KeyboardShortcutMonitor` so user edits take effect immediately.
@MainActor
final class KeyboardShortcutStore: ObservableObject {
    static let shared = KeyboardShortcutStore()
    static let windowID = "keyboard-shortcuts"

    private static let defaultsKey = "Veyo.customKeyboardShortcuts.v1"

    @Published private(set) var overrides: [ShortcutActionID: ShortcutCombo] = [:]
    /// Set to `true` while the Shortcuts window is actively recording a keystroke
    /// so the main workspace monitor ignores keystrokes during recording.
    @Published var isRecordingShortcut: Bool = false

    static let definitions: [ShortcutDefinition] = [
        // General & Navigation
        ShortcutDefinition(
            id: .switchToLibrary,
            category: .general,
            scope: .global,
            title: "切换到图库视图",
            subtitle: "在照片或视频模式下快速切回网格图库（Library）",
            defaultCombo: ShortcutCombo(key: "g")
        ),
        ShortcutDefinition(
            id: .switchToDevelop,
            category: .general,
            scope: .global,
            title: "切换到暗房 / 工作台",
            subtitle: "进入照片暗房（Develop）或视频剪辑调色工作台",
            defaultCombo: ShortcutCombo(key: "d")
        ),
        ShortcutDefinition(
            id: .toggleSidebars,
            category: .general,
            scope: .global,
            title: "隐藏 / 显示左右侧栏",
            subtitle: "暗房或视频工作台下收起工具面板，专注检视大画布",
            defaultCombo: ShortcutCombo(key: "tab", keyCode: 48)
        ),
        ShortcutDefinition(
            id: .toggleFullscreen,
            category: .general,
            scope: .global,
            title: "全屏纯净预览",
            subtitle: "隐藏顶栏、胶片带与所有面板，全屏沉浸预览成片（按 Esc 退出）",
            defaultCombo: ShortcutCombo(key: "f")
        ),

        // Photo Develop & Liquify
        ShortcutDefinition(
            id: .photoBeforeAfter,
            category: .photoDevelop,
            scope: .photo,
            title: "按住对比原图",
            subtitle: "在照片暗房中按住即时查看未调色原图，松开自动恢复",
            defaultCombo: ShortcutCombo(key: "\\")
        ),
        ShortcutDefinition(
            id: .photoToggleFit100,
            category: .photoDevelop,
            scope: .photo,
            title: "适应画布 / 100% 缩放",
            subtitle: "一键在整图适应视图与 1:1 像素细节放大之间切换",
            defaultCombo: ShortcutCombo(key: "z")
        ),
        ShortcutDefinition(
            id: .photoToggleClipping,
            category: .photoDevelop,
            scope: .photo,
            title: "开关溢出警告（高光/阴影）",
            subtitle: "红色标记过曝高光、蓝色标记死黑阴影，辅助曝光判断",
            defaultCombo: ShortcutCombo(key: "j")
        ),
        ShortcutDefinition(
            id: .photoWhiteBalanceEyedropper,
            category: .photoDevelop,
            scope: .photo,
            title: "白平衡吸管",
            subtitle: "激活白平衡取样器，点击画面中性灰区域一键校准色温色调",
            defaultCombo: ShortcutCombo(key: "w")
        ),
        ShortcutDefinition(
            id: .photoToggleMasking,
            category: .photoDevelop,
            scope: .photo,
            title: "打开 / 关闭蒙版面板",
            subtitle: "进入 AI 主体/天空/背景选区与局部画笔蒙版工具",
            defaultCombo: ShortcutCombo(key: "w", shift: true)
        ),
        ShortcutDefinition(
            id: .photoToggleMaskOverlay,
            category: .photoDevelop,
            scope: .photo,
            title: "显示 / 隐藏蒙版叠加层",
            subtitle: "切换局部蒙版红色遮罩的可视化显示",
            defaultCombo: ShortcutCombo(key: "o")
        ),
        ShortcutDefinition(
            id: .photoLiquifyBrushSmaller,
            category: .photoDevelop,
            scope: .photo,
            title: "液化画笔缩小",
            subtitle: "在手动 GPU 液化模式下快速减小画笔半径",
            defaultCombo: ShortcutCombo(key: "[")
        ),
        ShortcutDefinition(
            id: .photoLiquifyBrushLarger,
            category: .photoDevelop,
            scope: .photo,
            title: "液化画笔放大",
            subtitle: "在手动 GPU 液化模式下快速增大画笔半径",
            defaultCombo: ShortcutCombo(key: "]")
        ),

        // Video Timeline & Playback
        ShortcutDefinition(
            id: .videoPlayPause,
            category: .videoTimeline,
            scope: .video,
            title: "播放 / 暂停（库中打开工作台）",
            subtitle: "时间线中切换播放与暂停；在视频库中按此键直接进入工作台",
            defaultCombo: ShortcutCombo(key: "space", keyCode: 49)
        ),
        ShortcutDefinition(
            id: .videoShuttleReverse,
            category: .videoTimeline,
            scope: .video,
            title: "倒放加速（JKL 穿梭）",
            subtitle: "连续按下可倍速倒放审片",
            defaultCombo: ShortcutCombo(key: "j")
        ),
        ShortcutDefinition(
            id: .videoShuttlePause,
            category: .videoTimeline,
            scope: .video,
            title: "暂停穿梭（JKL 穿梭）",
            subtitle: "立即停止当前快进或倒放",
            defaultCombo: ShortcutCombo(key: "k")
        ),
        ShortcutDefinition(
            id: .videoShuttleForward,
            category: .videoTimeline,
            scope: .video,
            title: "快进加速（JKL 穿梭）",
            subtitle: "连续按下可倍速快进浏览素材",
            defaultCombo: ShortcutCombo(key: "l")
        ),
        ShortcutDefinition(
            id: .videoMarkIn,
            category: .videoTimeline,
            scope: .video,
            title: "标记入点（Mark In）",
            subtitle: "在当前播放头位置设置片段入点",
            defaultCombo: ShortcutCombo(key: "i")
        ),
        ShortcutDefinition(
            id: .videoMarkOut,
            category: .videoTimeline,
            scope: .video,
            title: "标记出点（Mark Out）",
            subtitle: "在当前播放头位置设置片段出点",
            defaultCombo: ShortcutCombo(key: "o")
        ),
        ShortcutDefinition(
            id: .videoClearInOut,
            category: .videoTimeline,
            scope: .video,
            title: "清除出入点",
            subtitle: "重置当前片段的 In / Out 区间标记",
            defaultCombo: ShortcutCombo(key: "x", option: true)
        ),
        ShortcutDefinition(
            id: .videoSplitClip,
            category: .videoTimeline,
            scope: .video,
            title: "在播放头切分片段",
            subtitle: "将时间线上播放头所在位置的主视频片段一分为二",
            defaultCombo: ShortcutCombo(key: "b", command: true)
        ),
        ShortcutDefinition(
            id: .videoToggleCrop,
            category: .videoTimeline,
            scope: .video,
            title: "开启 / 退出视频裁剪",
            subtitle: "在 Edit 模式下激活画布自由裁剪框（回车确认）",
            defaultCombo: ShortcutCombo(key: "c")
        ),
        ShortcutDefinition(
            id: .videoToggleMuteAudio,
            category: .videoTimeline,
            scope: .video,
            title: "静音 / 取消静音选中音轨",
            subtitle: "一键切换时间线上选中音频或视频原声的静音状态",
            defaultCombo: ShortcutCombo(key: "m", command: true)
        ),

        // Video Color & Culling
        ShortcutDefinition(
            id: .videoBeforeAfter,
            category: .videoColor,
            scope: .video,
            title: "切换原片 / 调色对比",
            subtitle: "在视频 Edit / Color 模式下快速开关 Before/After 调色旁通",
            defaultCombo: ShortcutCombo(key: "\\")
        ),
        ShortcutDefinition(
            id: .videoPickFlag,
            category: .videoColor,
            scope: .video,
            title: "标记为选用（Pick）",
            subtitle: "为当前视频片段打上选用旗标，便于快速挑片",
            defaultCombo: ShortcutCombo(key: "p")
        ),
        ShortcutDefinition(
            id: .videoRejectFlag,
            category: .videoColor,
            scope: .video,
            title: "标记为剔除（Reject）",
            subtitle: "为废片打上剔除旗标，之后可一键批量清理",
            defaultCombo: ShortcutCombo(key: "x")
        ),
        ShortcutDefinition(
            id: .videoUnflag,
            category: .videoColor,
            scope: .video,
            title: "清除旗标（Unflag）",
            subtitle: "移除当前视频片段的选用或剔除旗标",
            defaultCombo: ShortcutCombo(key: "u")
        ),
    ]

    /// System/menu-bound shortcuts and touch/mouse workflow tips shown for completeness.
    static let referenceItems: [ReferenceShortcutItem] = [
        // General
        ReferenceShortcutItem(id: "ref.albums", category: .general, title: "返回相册主页", subtitle: "随时切换项目相册或创建新相册", keysDisplay: "⇧⌘P"),
        ReferenceShortcutItem(id: "ref.import", category: .general, title: "导入素材或文件夹", subtitle: "零拷贝索引本地 RAW 照片或 10-bit 视频", keysDisplay: "⌘O"),
        ReferenceShortcutItem(id: "ref.handoff", category: .general, title: "导入手机接力包 (.veyopack)", subtitle: "把 iOS 端的挑片、调色与液化参数一键合并进 Mac", keysDisplay: "⇧⌘I"),
        ReferenceShortcutItem(id: "ref.export", category: .general, title: "导出成片", subtitle: "照片导出全分辨率成品；视频切至硬件导出页", keysDisplay: "⇧⌘E"),
        ReferenceShortcutItem(id: "ref.undo", category: .general, title: "撤销 / 重做", subtitle: "支持照片参数历史栈与视频时间线/调色完整撤销", keysDisplay: "⌘Z / ⇧⌘Z"),
        ReferenceShortcutItem(id: "ref.selectAll", category: .general, title: "全选当前列表", subtitle: "快速选中图库中全部照片或视频素材", keysDisplay: "⌘A"),
        ReferenceShortcutItem(id: "ref.delete", category: .general, title: "删除选中项 / 移除时间线片段", subtitle: "图库中弹出移出索引或移到废纸篓；时间线中直接移除片段", keysDisplay: "⌫ / ⌘⌫"),
        ReferenceShortcutItem(id: "ref.esc", category: .general, title: "退出当前工具或全屏", subtitle: "一键退出液化、白平衡吸管、曲线点选、裁剪框或全屏预览", keysDisplay: "Esc"),
        ReferenceShortcutItem(id: "ref.shortcuts", category: .general, title: "打开快捷键指南与自定义窗口", subtitle: "随时呼出本独立窗口查阅说明或修改按键", keysDisplay: "⌘/"),

        // Photo Library
        ReferenceShortcutItem(id: "ref.photo.rating", category: .photoLibrary, title: "快捷评星（0–5 星）", subtitle: "按数字键 1–5 评星，0 清除星级；开启 Auto-Advance 或按住 Caps Lock 自动跳下一张", keysDisplay: "0–5"),
        ReferenceShortcutItem(id: "ref.photo.nav", category: .photoLibrary, title: "上一张 / 下一张照片", subtitle: "在图库和暗房中快速切换照片；聚焦曲线控制点时可微调点位（加 ⇧ 步进 ×5）", keysDisplay: "← / →"),
        ReferenceShortcutItem(id: "ref.photo.copypaste", category: .photoLibrary, title: "复制 / 批量粘贴照片调色", subtitle: "复制当前照片的调色参数并一键应用到多选照片", keysDisplay: "⇧⌘C / ⇧⌘V"),
        ReferenceShortcutItem(id: "ref.photo.rotate", category: .photoLibrary, title: "顺时针 / 逆时针旋转 90°", subtitle: "无损旋转选中照片方向", keysDisplay: "⌘] / ⌘["),

        // Photo Develop
        ReferenceShortcutItem(id: "ref.photo.zoom", category: .photoDevelop, title: "画布放大 / 缩小 / 适应窗口", subtitle: "精细检视锐度、人像液化与局部蒙版细节", keysDisplay: "⌘= / ⌘- / ⌘0"),
        ReferenceShortcutItem(id: "ref.photo.resetAll", category: .photoDevelop, title: "重置全部调色参数", subtitle: "将选中照片恢复到原始未调色状态（支持 ⌘Z 撤销）", keysDisplay: "⇧⌘R"),

        // Video Timeline
        ReferenceShortcutItem(id: "ref.video.step", category: .videoTimeline, title: "逐帧前进 / 后退", subtitle: "时间线中按左右方向键单帧微调播放头位置（支持长按连发）", keysDisplay: "← / →"),
        ReferenceShortcutItem(id: "ref.video.clipNav", category: .videoTimeline, title: "切换上一条 / 下一条视频素材", subtitle: "在视频工作台下无需切回库即可快速切换源视频", keysDisplay: "⌘← / ⌘→"),

        // Video Color
        ReferenceShortcutItem(id: "ref.video.copypaste", category: .videoColor, title: "复制 / 批量粘贴视频调色", subtitle: "支持视频库多选素材右键或快捷键批量粘贴（含 CST、LUT、曲线、HSL 及黑柔/颗粒/暗角）", keysDisplay: "⇧⌘C / ⇧⌘V"),
        ReferenceShortcutItem(id: "ref.video.timelineCopy", category: .videoColor, title: "时间线快捷复制 / 粘贴调色", subtitle: "在时间线选中片段直接复制并应用到其他多选片段", keysDisplay: "⌘C / ⌥⌘V"),
        ReferenceShortcutItem(id: "ref.video.resetAll", category: .videoColor, title: "重置当前视频调色", subtitle: "将当前片段或视频恢复到默认中性调色", keysDisplay: "⇧⌘R"),

        // Gestures & Tips
        ReferenceShortcutItem(id: "ref.gesture.pinch", category: .gestures, title: "双指捏合缩放画布 / 图库缩略图", subtitle: "在暗房画布与液化模式下双指捏合自由缩放；在图库中捏合实时调整缩略图大小", keysDisplay: "双指捏合"),
        ReferenceShortcutItem(id: "ref.gesture.pan", category: .gestures, title: "双指滑动平移放大画布", subtitle: "放大检视或液化聚焦状态下，直接用触控板双指自由移动画布位置", keysDisplay: "双指滑动"),
        ReferenceShortcutItem(id: "ref.gesture.multiselect", category: .gestures, title: "多选批量操作", subtitle: "按住 ⌘ 点选多个不连续素材，或按住 ⇧ 连续范围多选，适合批量评星、粘贴调色与入轨", keysDisplay: "⌘ / ⇧ + 单击"),
        ReferenceShortcutItem(id: "ref.gesture.liquifyFocus", category: .gestures, title: "液化人物聚焦与美颜/美体联动", subtitle: "点击「聚焦到画布微调」后，切换人脸/人物或切换 AI 美颜 ↔ AI 美体会自动锁定同一个人并跟随聚焦", keysDisplay: "点击人物框 / 头像"),
        ReferenceShortcutItem(id: "ref.gesture.hoverScrub", category: .gestures, title: "视频悬停擦洗预览", subtitle: "在视频库缩略图或胶片预设卡片上移动鼠标即可无点击实时预览动态画面与风格效果", keysDisplay: "鼠标悬停滑动"),
    ]

    private init() {
        load()
    }

    var customizedCount: Int {
        overrides.count
    }

    func definition(for id: ShortcutActionID) -> ShortcutDefinition {
        Self.definitions.first(where: { $0.id == id })!
    }

    func combo(for id: ShortcutActionID) -> ShortcutCombo {
        overrides[id] ?? definition(for: id).defaultCombo
    }

    func isCustomized(_ id: ShortcutActionID) -> Bool {
        overrides[id] != nil
    }

    func matches(_ event: NSEvent, action id: ShortcutActionID) -> Bool {
        combo(for: id).matches(event)
    }

    func conflictingAction(for combo: ShortcutCombo, excluding id: ShortcutActionID) -> ShortcutDefinition? {
        let targetScope = definition(for: id).scope
        for def in Self.definitions where def.id != id {
            guard def.scope.overlaps(with: targetScope) else { continue }
            if self.combo(for: def.id) == combo {
                return def
            }
        }
        return nil
    }

    func setCombo(_ newCombo: ShortcutCombo, for id: ShortcutActionID) {
        let defaultCombo = definition(for: id).defaultCombo
        if newCombo == defaultCombo {
            overrides.removeValue(forKey: id)
        } else {
            overrides[id] = newCombo
        }
        persist()
    }

    func reset(_ id: ShortcutActionID) {
        overrides.removeValue(forKey: id)
        persist()
    }

    func resetAll() {
        overrides.removeAll()
        persist()
    }

    private func load() {
        guard let data = UserDefaults.standard.data(forKey: Self.defaultsKey),
              let raw = try? JSONDecoder().decode([String: ShortcutCombo].self, from: data) else {
            return
        }
        var parsed: [ShortcutActionID: ShortcutCombo] = [:]
        for (key, value) in raw {
            if let actionID = ShortcutActionID(rawValue: key) {
                if definition(for: actionID).defaultCombo != value {
                    parsed[actionID] = value
                }
            }
        }
        overrides = parsed
    }

    private func persist() {
        let raw = Dictionary(uniqueKeysWithValues: overrides.map { ($0.key.rawValue, $0.value) })
        if let data = try? JSONEncoder().encode(raw) {
            UserDefaults.standard.set(data, forKey: Self.defaultsKey)
        }
    }
}
