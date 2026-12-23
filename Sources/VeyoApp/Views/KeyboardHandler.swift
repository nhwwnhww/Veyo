import AppKit
import EditEngine
import SwiftUI
import VideoEngine

struct KeyboardShortcutMonitor: NSViewRepresentable {
    @ObservedObject var appState: AppState

    func makeCoordinator() -> Coordinator {
        Coordinator(appState: appState)
    }

    func makeNSView(context: Context) -> NSView {
        context.coordinator.install()
        return NSView(frame: .zero)
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.appState = appState
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.uninstall()
    }

    @MainActor
    final class Coordinator {
        var appState: AppState
        private var monitor: Any?
        private var resignObserver: NSObjectProtocol?
        private var isHoldingBeforeAfter: Bool = false
        private var priorBeforeAfterState: Bool = false

        init(appState: AppState) {
            self.appState = appState
        }

        func install() {
            if monitor == nil {
                monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
                    guard let self else { return event }
                    switch event.type {
                    case .keyDown:
                        return self.handleKeyDown(event) ? nil : event
                    case .keyUp:
                        return self.handleKeyUp(event) ? nil : event
                    default:
                        return event
                    }
                }
            }
            if resignObserver == nil {
                resignObserver = NotificationCenter.default.addObserver(
                    forName: NSWindow.didResignKeyNotification,
                    object: nil,
                    queue: .main
                ) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        self?.releaseHeldBeforeAfterIfNeeded()
                    }
                }
            }
        }

        func uninstall() {
            releaseHeldBeforeAfterIfNeeded()
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
            if let resignObserver {
                NotificationCenter.default.removeObserver(resignObserver)
                self.resignObserver = nil
            }
        }

        private func releaseHeldBeforeAfterIfNeeded() {
            if isHoldingBeforeAfter {
                isHoldingBeforeAfter = false
                if appState.showBeforeAfter != priorBeforeAfterState {
                    appState.showBeforeAfter = priorBeforeAfterState
                }
            }
        }

        private func handleKeyUp(_ event: NSEvent) -> Bool {
            guard appState.mediaMode == .photo, isHoldingBeforeAfter else {
                return false
            }
            let combo = KeyboardShortcutStore.shared.combo(for: .photoBeforeAfter)
            let keyMatches: Bool
            if let expectedCode = combo.keyCode {
                keyMatches = event.keyCode == expectedCode
            } else {
                keyMatches = event.charactersIgnoringModifiers?.lowercased() == combo.key
            }
            guard keyMatches else { return false }
            releaseHeldBeforeAfterIfNeeded()
            return true
        }

        private func handleKeyDown(_ event: NSEvent) -> Bool {
            // Ignore keystrokes while recording a custom shortcut or interacting with the Shortcuts window.
            if KeyboardShortcutStore.shared.isRecordingShortcut ||
                NSApp.keyWindow?.title == "操作指南与快捷键自定义" {
                return false
            }
            // Do not intercept while a modal sheet/dialog is open or while typing in any text field.
            if appState.isExportSheetPresented ||
                appState.isDeleteConfirmationPresented ||
                appState.isWorkspaceSetupPresented ||
                appState.isSyncSheetPresented ||
                appState.isDevRestartErrorSheetPresented ||
                appState.isHandoffImportSheetPresented ||
                appState.isLANSyncSheetPresented ||
                appState.isCloudEffectsSheetPresented ||
                appState.isSmartEnhancePresented ||
                appState.isSmartFilterSheetPresented ||
                appState.isMusicLibrarySheetPresented ||
                appState.isAssetHubSheetPresented ||
                appState.isShowingProjectsHome {
                return false
            }
            if let responder = NSApp.keyWindow?.firstResponder, responder is NSText {
                return false
            }

            let mods = event.modifierFlags.intersection([.command, .control, .option])
            let hasShift = event.modifierFlags.contains(.shift)

            if (event.keyCode == 51 || event.keyCode == 117),
               (mods.isEmpty || mods == [.command]) {
                if appState.mediaMode == .photo,
                   appState.activeModule == .develop,
                   appState.isToneCurveEditorFocused,
                   appState.selectedToneCurvePointIndex != nil,
                   mods.isEmpty {
                    if appState.deleteSelectedToneCurvePoint() {
                        return true
                    }
                }
                if appState.mediaMode == .photo,
                   appState.activeModule == .develop,
                   appState.isPointColorEditorFocused,
                   appState.selectedPointColorSwatchID != nil,
                   mods.isEmpty {
                    if appState.deleteSelectedPointColorSwatch() {
                        return true
                    }
                }
                switch appState.mediaMode {
                case .photo:
                    appState.requestDeleteSelectedPhotos()
                case .video:
                    if appState.activeModule == .develop {
                        if !event.isARepeat {
                            appState.videoWorkspace.removeSelectedTimelineClips()
                        }
                    } else {
                        appState.videoWorkspace.requestDeleteSelectedVideos()
                    }
                }
                return true
            }

            if mods == [.command],
               !hasShift,
               event.charactersIgnoringModifiers?.lowercased() == "a" {
                if !event.isARepeat {
                    appState.selectAllMedia()
                }
                return true
            }

            switch appState.mediaMode {
            case .photo:
                return handlePhotoKeyDown(event, mods: mods, hasShift: hasShift)
            case .video:
                return handleVideoKeyDown(event, mods: mods, hasShift: hasShift)
            }
        }

        private func handleVideoKeyDown(_ event: NSEvent, mods: NSEvent.ModifierFlags, hasShift: Bool) -> Bool {
            let workspace = appState.videoWorkspace
            let shortcuts = KeyboardShortcutStore.shared

            // 1. Customizable global & video shortcuts (checked first so custom modifier combos work)
            if shortcuts.matches(event, action: .switchToLibrary) {
                appState.setModule(.library)
                return true
            }
            if shortcuts.matches(event, action: .switchToDevelop) {
                appState.setModule(.develop)
                return true
            }
            if shortcuts.matches(event, action: .toggleSidebars) {
                if appState.activeModule == .develop {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        appState.areSidebarsHidden.toggle()
                    }
                    return true
                }
                return false
            }
            if shortcuts.matches(event, action: .toggleFullscreen) {
                if appState.activeModule == .develop {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        appState.isFullscreenPreview.toggle()
                    }
                    return true
                }
                return false
            }
            if shortcuts.matches(event, action: .videoSplitClip) {
                if appState.activeModule == .develop {
                    if !event.isARepeat {
                        workspace.splitTimelineClipAtPlayhead()
                    }
                    return true
                }
                return false
            }
            if shortcuts.matches(event, action: .videoToggleMuteAudio) {
                if appState.activeModule == .develop {
                    if !event.isARepeat {
                        workspace.toggleMuteSelectedAudioClips()
                    }
                    return true
                }
                return false
            }
            if shortcuts.matches(event, action: .videoClearInOut) {
                if appState.activeModule == .develop {
                    if !event.isARepeat {
                        workspace.handleTransport(.clearInOut)
                    }
                    return true
                }
                return false
            }
            if shortcuts.matches(event, action: .videoBeforeAfter) {
                if appState.activeModule == .develop && workspace.developTab != .export {
                    if !event.isARepeat {
                        workspace.toggleBeforeAfter()
                    }
                    return true
                }
                return false
            }
            if shortcuts.matches(event, action: .videoPlayPause) {
                if !event.isARepeat {
                    switch appState.activeModule {
                    case .library:
                        if let active = workspace.activeVideo {
                            workspace.openInDevelop(active)
                        }
                    case .develop:
                        workspace.handleTransport(.togglePlayPause)
                    }
                }
                return true
            }
            if shortcuts.matches(event, action: .videoToggleCrop) {
                if appState.activeModule == .develop && workspace.developTab == .edit {
                    if !event.isARepeat {
                        workspace.toggleCropEditing()
                    }
                    return true
                }
                return false
            }
            if shortcuts.matches(event, action: .videoShuttleReverse) {
                guard appState.activeModule == .develop else { return false }
                if !event.isARepeat {
                    workspace.handleTransport(.shuttleReverse)
                }
                return true
            }
            if shortcuts.matches(event, action: .videoShuttlePause) {
                guard appState.activeModule == .develop else { return false }
                if !event.isARepeat {
                    workspace.handleTransport(.pause)
                }
                return true
            }
            if shortcuts.matches(event, action: .videoShuttleForward) {
                guard appState.activeModule == .develop else { return false }
                if !event.isARepeat {
                    workspace.handleTransport(.shuttleForward)
                }
                return true
            }
            if shortcuts.matches(event, action: .videoMarkIn) {
                guard appState.activeModule == .develop else { return false }
                if !event.isARepeat {
                    workspace.handleTransport(.markIn)
                }
                return true
            }
            if shortcuts.matches(event, action: .videoMarkOut) {
                guard appState.activeModule == .develop else { return false }
                if !event.isARepeat {
                    workspace.handleTransport(.markOut)
                }
                return true
            }
            if shortcuts.matches(event, action: .videoPickFlag) {
                workspace.setFlag(.pick)
                return true
            }
            if shortcuts.matches(event, action: .videoRejectFlag) {
                workspace.setFlag(.reject)
                return true
            }
            if shortcuts.matches(event, action: .videoUnflag) {
                workspace.setFlag(.none)
                return true
            }

            // 2. Fixed system / timeline shortcuts
            if (mods == [.command] || mods == [.control]),
               let chars = event.charactersIgnoringModifiers?.lowercased(),
               chars == "z",
               appState.activeModule == .develop {
                if !event.isARepeat {
                    if hasShift {
                        workspace.redoTimeline()
                    } else {
                        workspace.undoTimeline()
                    }
                }
                return true
            }

            if mods == [.command] && !hasShift,
               let chars = event.charactersIgnoringModifiers?.lowercased(),
               chars == "c",
               appState.activeModule == .develop {
                if !event.isARepeat {
                    workspace.copySelectedClipGrade()
                }
                return true
            }

            if mods == [.command, .option] && !hasShift,
               let chars = event.charactersIgnoringModifiers?.lowercased(),
               chars == "v",
               appState.activeModule == .develop {
                if !event.isARepeat {
                    workspace.pasteGradeToSelectedClips()
                }
                return true
            }

            if mods == [.command] {
                switch event.keyCode {
                case 123: // Cmd+Left: previous clip
                    workspace.selectPreviousVideo()
                    return true
                case 124: // Cmd+Right: next clip
                    workspace.selectNextVideo()
                    return true
                default:
                    return false
                }
            }

            guard mods.isEmpty else { return false }

            switch event.keyCode {
            case 36, 76: // Return / Enter: confirm Crop editing when active
                if appState.activeModule == .develop && workspace.isEditingCrop {
                    if !event.isARepeat {
                        workspace.setCropEditing(false)
                    }
                    return true
                }
                return false
            case 53: // Escape: exit Crop editing, fullscreen preview, or Media Bin multi-selection
                if appState.activeModule == .develop && workspace.isEditingCrop {
                    workspace.setCropEditing(false)
                    return true
                }
                if appState.isFullscreenPreview {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        appState.isFullscreenPreview = false
                    }
                    return true
                }
                if appState.activeModule == .develop
                    && workspace.developTab == .edit
                    && workspace.editBinTab == .media
                    && workspace.mediaBinSelectedVideoIDs.count > 1 {
                    workspace.clearMediaBinMultiSelection()
                    return true
                }
                return false
            case 123: // Left arrow (key repeat allowed for frame-step)
                switch appState.activeModule {
                case .library:
                    workspace.selectPreviousVideo()
                case .develop:
                    workspace.handleTransport(.stepFrame(-1))
                }
                return true
            case 124: // Right arrow (key repeat allowed for frame-step)
                switch appState.activeModule {
                case .library:
                    workspace.selectNextVideo()
                case .develop:
                    workspace.handleTransport(.stepFrame(1))
                }
                return true
            default:
                break
            }

            guard let chars = event.charactersIgnoringModifiers?.lowercased(), !chars.isEmpty else {
                return false
            }

            switch chars {
            case "0", "1", "2", "3", "4", "5":
                if let rating = Int(chars) {
                    workspace.setRating(rating)
                }
                return true
            default:
                return false
            }
        }

        private func handlePhotoKeyDown(_ event: NSEvent, mods: NSEvent.ModifierFlags, hasShift: Bool) -> Bool {
            let shortcuts = KeyboardShortcutStore.shared

            // 1. Customizable global & photo shortcuts
            if shortcuts.matches(event, action: .switchToLibrary) {
                appState.setModule(.library)
                return true
            }
            if shortcuts.matches(event, action: .switchToDevelop) {
                appState.setModule(.develop)
                return true
            }
            if shortcuts.matches(event, action: .toggleSidebars) {
                if appState.activeModule == .develop {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        appState.areSidebarsHidden.toggle()
                    }
                    return true
                }
                return false
            }
            if shortcuts.matches(event, action: .toggleFullscreen) {
                if appState.activeModule == .develop {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        appState.isFullscreenPreview.toggle()
                    }
                    return true
                }
                return false
            }
            if shortcuts.matches(event, action: .photoBeforeAfter) {
                if appState.activeModule == .develop {
                    if !event.isARepeat && !isHoldingBeforeAfter {
                        priorBeforeAfterState = appState.showBeforeAfter
                        isHoldingBeforeAfter = true
                        appState.showBeforeAfter = true
                    }
                    return true
                }
                return false
            }
            if shortcuts.matches(event, action: .photoToggleFit100) {
                if appState.activeModule == .develop && !appState.isCropToolActive {
                    appState.toggleFitOr100()
                    return true
                }
                return false
            }
            if shortcuts.matches(event, action: .photoToggleClipping) {
                if appState.activeModule == .develop {
                    appState.toggleClippingOverlay()
                    return true
                }
                return false
            }
            if shortcuts.matches(event, action: .photoToggleMasking) {
                if appState.activeModule == .develop {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        appState.toggleMaskingMode()
                    }
                    return true
                }
                return false
            }
            if shortcuts.matches(event, action: .photoWhiteBalanceEyedropper) {
                if appState.activeModule == .develop {
                    if !event.isARepeat {
                        appState.isWhiteBalanceEyedropperActive.toggle()
                    }
                    return true
                }
                return false
            }
            if shortcuts.matches(event, action: .photoToggleMaskOverlay) {
                if appState.activeModule == .develop {
                    appState.toggleMaskOverlay()
                    return true
                }
                return false
            }
            if shortcuts.matches(event, action: .photoLiquifyBrushSmaller) {
                if appState.activeModule == .develop && appState.isLiquifyMode {
                    appState.liquifyBrushRadius = max(0.02, appState.liquifyBrushRadius - 0.015)
                    return true
                }
                return false
            }
            if shortcuts.matches(event, action: .photoLiquifyBrushLarger) {
                if appState.activeModule == .develop && appState.isLiquifyMode {
                    appState.liquifyBrushRadius = min(0.30, appState.liquifyBrushRadius + 0.015)
                    return true
                }
                return false
            }

            // 2. Fixed system / navigation shortcuts
            // Cmd/Ctrl + Z (Undo) and Cmd/Ctrl + Shift + Z (Redo)
            if (mods == [.command] || mods == [.control]),
               let chars = event.charactersIgnoringModifiers?.lowercased(),
               chars == "z" {
                if hasShift {
                    appState.redo()
                } else {
                    appState.undo()
                }
                return true
            }

            if mods == [.command],
               let chars = event.charactersIgnoringModifiers {
                if chars == "]" && !hasShift {
                    appState.rotateClockwise()
                    return true
                } else if chars == "[" && !hasShift {
                    appState.rotateCounterClockwise()
                    return true
                } else if appState.activeModule == .develop && !appState.isCropToolActive {
                    if chars == "=" || chars == "+" {
                        appState.zoomIn()
                        return true
                    } else if chars == "-" && !hasShift {
                        appState.zoomOut()
                        return true
                    } else if chars == "0" && !hasShift {
                        appState.resetZoom()
                        return true
                    }
                }
            }

            guard mods.isEmpty else { return false }

            // Non-character navigation & escape keys
            switch event.keyCode {
            case 53: // Escape: exit White Balance Eyedropper, Tone Curve TAT, Point Color Eyedropper, Detail Loupe picker, editor focus, or fullscreen preview
                if appState.isWhiteBalanceEyedropperActive {
                    appState.isWhiteBalanceEyedropperActive = false
                    appState.whiteBalanceHoverSample = nil
                    return true
                }
                if appState.isToneCurveTATActive {
                    appState.isToneCurveTATActive = false
                    appState.tatHoverNormalizedLuminance = nil
                    return true
                }
                if appState.isPointColorEyedropperActive {
                    appState.isPointColorEyedropperActive = false
                    appState.pointColorHoverSample = nil
                    return true
                }
                if appState.isDetailLoupePickerActive {
                    appState.isDetailLoupePickerActive = false
                    return true
                }
                if appState.isLiquifyMode {
                    appState.isLiquifyMode = false
                    return true
                }
                if appState.isToneCurveEditorFocused {
                    appState.isToneCurveEditorFocused = false
                    return true
                }
                if appState.isPointColorEditorFocused {
                    appState.isPointColorEditorFocused = false
                    return true
                }
                if appState.isFullscreenPreview {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        appState.isFullscreenPreview = false
                    }
                    return true
                }
                return false
            case 123: // Left arrow
                if appState.activeModule == .develop,
                   appState.isToneCurveEditorFocused,
                   appState.selectedToneCurvePointIndex != nil {
                    let step = hasShift ? 5 : 1
                    if appState.nudgeSelectedToneCurvePoint(dx255: -step, dy255: 0) {
                        return true
                    }
                }
                appState.selectPreviousPhoto()
                return true
            case 124: // Right arrow
                if appState.activeModule == .develop,
                   appState.isToneCurveEditorFocused,
                   appState.selectedToneCurvePointIndex != nil {
                    let step = hasShift ? 5 : 1
                    if appState.nudgeSelectedToneCurvePoint(dx255: step, dy255: 0) {
                        return true
                    }
                }
                appState.selectNextPhoto()
                return true
            case 125: // Down arrow
                if appState.activeModule == .develop,
                   appState.selectedToneCurvePointIndex != nil {
                    let step = hasShift ? 5 : 1
                    if appState.nudgeSelectedToneCurvePoint(dx255: 0, dy255: -step) {
                        return true
                    }
                }
                return false
            case 126: // Up arrow
                if appState.activeModule == .develop,
                   appState.selectedToneCurvePointIndex != nil {
                    let step = hasShift ? 5 : 1
                    if appState.nudgeSelectedToneCurvePoint(dx255: 0, dy255: step) {
                        return true
                    }
                }
                return false
            default:
                break
            }

            guard let chars = event.charactersIgnoringModifiers?.lowercased(), !chars.isEmpty else {
                return false
            }

            switch chars {
            case "0", "1", "2", "3", "4", "5":
                if let rating = Int(chars) {
                    appState.setRating(rating, allowAutoAdvance: true)
                }
                return true
            default:
                return false
            }
        }
    }
}
