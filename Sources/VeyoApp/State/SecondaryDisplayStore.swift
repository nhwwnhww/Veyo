import AppKit
import Combine
import Foundation
import SwiftUI

enum SecondaryPhotoDisplayMode: String, CaseIterable, Identifiable, Codable {
    case cleanFeed
    case beforeAfter
    case grid

    var id: String { rawValue }

    var title: String {
        switch self {
        case .cleanFeed: "纯净监看"
        case .beforeAfter: "修前后对比"
        case .grid: "选片网格"
        }
    }

    var iconName: String {
        switch self {
        case .cleanFeed: "photo"
        case .beforeAfter: "rectangle.split.2x1"
        case .grid: "square.grid.3x3"
        }
    }

    var subtitle: String {
        switch self {
        case .cleanFeed: "全屏无干扰 16-bit 广色域实时监看"
        case .beforeAfter: "左侧原图 vs 右侧实时修图结果"
        case .grid: "副屏铺开相册网格，点击同步切图"
        }
    }
}

enum SecondaryVideoDisplayMode: String, CaseIterable, Identifiable, Codable {
    case cleanFeed
    case cleanFeedWithScopes

    var id: String { rawValue }

    var title: String {
        switch self {
        case .cleanFeed: "纯净监看"
        case .cleanFeedWithScopes: "监看 + 示波器"
        }
    }

    var iconName: String {
        switch self {
        case .cleanFeed: "film"
        case .cleanFeedWithScopes: "waveform.path.ecg.rectangle"
        }
    }

    var subtitle: String {
        switch self {
        case .cleanFeed: "10-bit GPU 零拷贝纯净监看输出"
        case .cleanFeedWithScopes: "上方纯净画面 + 底部实时波形/矢量示波器"
        }
    }
}

enum SecondaryDisplayBackground: String, CaseIterable, Identifiable, Codable {
    case pureBlack
    case darkroom
    case neutralGray

    var id: String { rawValue }

    var title: String {
        switch self {
        case .pureBlack: "纯黑"
        case .darkroom: "暗房深灰"
        case .neutralGray: "18% 中性灰"
        }
    }

    /// Grayscale value (`0...1`) passed to Metal canvas / video clear pass.
    var metalGray: Double {
        switch self {
        case .pureBlack: 0.0
        case .darkroom: 0.075
        case .neutralGray: 0.24
        }
    }

    var swiftUIColor: Color {
        switch self {
        case .pureBlack: .black
        case .darkroom: Color(red: 0.075, green: 0.082, blue: 0.088)
        case .neutralGray: Color(white: 0.24)
        }
    }
}

@MainActor
final class SecondaryDisplayStore: ObservableObject {
    static let shared = SecondaryDisplayStore()
    static let windowID = "secondary-display"

    private enum DefaultsKey {
        static let photoMode = "veyo.secondaryDisplay.photoMode"
        static let videoMode = "veyo.secondaryDisplay.videoMode"
        static let background = "veyo.secondaryDisplay.background"
        static let showInfoBar = "veyo.secondaryDisplay.showInfoBar"
        static let autoHideToolbar = "veyo.secondaryDisplay.autoHideToolbar"
        static let preferredScreenName = "veyo.secondaryDisplay.preferredScreenName"
    }

    static let autoExternalScreenToken = "__auto_external__"

    @Published var photoMode: SecondaryPhotoDisplayMode {
        didSet { UserDefaults.standard.set(photoMode.rawValue, forKey: DefaultsKey.photoMode) }
    }
    @Published var videoMode: SecondaryVideoDisplayMode {
        didSet { UserDefaults.standard.set(videoMode.rawValue, forKey: DefaultsKey.videoMode) }
    }
    @Published var background: SecondaryDisplayBackground {
        didSet { UserDefaults.standard.set(background.rawValue, forKey: DefaultsKey.background) }
    }
    @Published var showInfoBar: Bool {
        didSet { UserDefaults.standard.set(showInfoBar, forKey: DefaultsKey.showInfoBar) }
    }
    @Published var autoHideToolbar: Bool {
        didSet { UserDefaults.standard.set(autoHideToolbar, forKey: DefaultsKey.autoHideToolbar) }
    }
    @Published var preferredScreenName: String {
        didSet { UserDefaults.standard.set(preferredScreenName, forKey: DefaultsKey.preferredScreenName) }
    }
    @Published var isBorderlessFillActive: Bool = false
    @Published var availableScreenNames: [String] = []

    private var savedWindowedFrame: NSRect?
    private var savedStyleMask: NSWindow.StyleMask?
    private var screenObserver: NSObjectProtocol?

    private init() {
        let d = UserDefaults.standard
        self.photoMode = SecondaryPhotoDisplayMode(rawValue: d.string(forKey: DefaultsKey.photoMode) ?? "") ?? .cleanFeed
        self.videoMode = SecondaryVideoDisplayMode(rawValue: d.string(forKey: DefaultsKey.videoMode) ?? "") ?? .cleanFeed
        self.background = SecondaryDisplayBackground(rawValue: d.string(forKey: DefaultsKey.background) ?? "") ?? .pureBlack
        self.showInfoBar = d.object(forKey: DefaultsKey.showInfoBar) as? Bool ?? true
        self.autoHideToolbar = d.object(forKey: DefaultsKey.autoHideToolbar) as? Bool ?? true
        self.preferredScreenName = d.string(forKey: DefaultsKey.preferredScreenName) ?? Self.autoExternalScreenToken
        refreshAvailableScreens()

        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshAvailableScreens()
            }
        }
    }

    func refreshAvailableScreens() {
        availableScreenNames = NSScreen.screens.map(\.localizedName)
    }

    var hasExternalDisplay: Bool {
        NSScreen.screens.count > 1
    }

    func resolveTargetScreen(excluding mainWindowScreen: NSScreen?) -> NSScreen? {
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return nil }

        if preferredScreenName != Self.autoExternalScreenToken,
           let matched = screens.first(where: { $0.localizedName == preferredScreenName }) {
            return matched
        }

        if let mainScreen = mainWindowScreen ?? NSScreen.main,
           let external = screens.first(where: { $0 != mainScreen }) {
            return external
        }
        return screens.count > 1 ? screens[1] : screens.first
    }

    func moveWindow(_ window: NSWindow, toPreferredScreenExcluding mainScreen: NSScreen?) {
        guard let target = resolveTargetScreen(excluding: mainScreen) else { return }
        if isBorderlessFillActive {
            applyBorderlessFill(true, to: window, on: target)
        } else {
            let visible = target.visibleFrame
            let targetW = min(max(960, visible.width * 0.84), visible.width)
            let targetH = min(max(620, visible.height * 0.84), visible.height)
            let origin = CGPoint(
                x: visible.midX - targetW * 0.5,
                y: visible.midY - targetH * 0.5
            )
            window.setFrame(NSRect(origin: origin, size: CGSize(width: targetW, height: targetH)), display: true, animate: true)
        }
    }

    func toggleBorderlessFill(for window: NSWindow?, excluding mainScreen: NSScreen?) {
        guard let window else { return }
        let target = resolveTargetScreen(excluding: mainScreen) ?? window.screen ?? NSScreen.main
        applyBorderlessFill(!isBorderlessFillActive, to: window, on: target)
    }

    func applyBorderlessFill(_ enable: Bool, to window: NSWindow, on screen: NSScreen?) {
        if enable {
            if !isBorderlessFillActive {
                savedWindowedFrame = window.frame
                savedStyleMask = window.styleMask
            }
            let targetScreen = screen ?? window.screen ?? NSScreen.main
            guard let frame = targetScreen?.frame else { return }
            window.styleMask = [.borderless]
            window.level = .floating
            window.isOpaque = true
            window.hasShadow = false
            window.setFrame(frame, display: true, animate: false)
            window.makeKeyAndOrderFront(nil)
            isBorderlessFillActive = true
        } else {
            window.level = .normal
            window.hasShadow = true
            window.styleMask = savedStyleMask ?? [.titled, .closable, .miniaturizable, .resizable]
            if let saved = savedWindowedFrame {
                window.setFrame(saved, display: true, animate: true)
            }
            isBorderlessFillActive = false
        }
    }

    func resetBorderlessStateIfNeeded(for window: NSWindow?) {
        if isBorderlessFillActive, let window {
            applyBorderlessFill(false, to: window, on: window.screen)
        } else {
            isBorderlessFillActive = false
        }
    }
}
