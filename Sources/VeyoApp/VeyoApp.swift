import AppKit
import EditEngine
import SwiftUI

@MainActor
final class VeyoAppDelegate: NSObject, NSApplicationDelegate {
    var onOpenURLs: (([URL]) -> Void)? {
        didSet {
            guard let handler = onOpenURLs, !pendingURLs.isEmpty else { return }
            let queued = pendingURLs
            pendingURLs = []
            handler(queued)
        }
    }
    private var pendingURLs: [URL] = []

    func application(_ application: NSApplication, open urls: [URL]) {
        guard !urls.isEmpty else { return }
        if let handler = onOpenURLs {
            handler(urls)
        } else {
            pendingURLs.append(contentsOf: urls)
        }
    }
}

@main
struct VeyoApp: App {
    @NSApplicationDelegateAdaptor(VeyoAppDelegate.self) private var appDelegate
    @StateObject private var appState = AppState()
    @Environment(\.openWindow) private var openWindow

    init() {
        NSApplication.shared.setActivationPolicy(.regular)
        Self.configureApplicationIcon()
        NSApplication.shared.activate(ignoringOtherApps: true)
    }

    private static func configureApplicationIcon() {
        if let bundledURL = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
           let image = NSImage(contentsOf: bundledURL) {
            NSApplication.shared.applicationIconImage = image
            return
        }

        // Fallback for unbundled `swift run` launches
        let repoIconURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Resources/AppIcon.icns")
        if FileManager.default.fileExists(atPath: repoIconURL.path),
           let image = NSImage(contentsOf: repoIconURL) {
            NSApplication.shared.applicationIconImage = image
        }
    }

    private var isVideoMode: Bool {
        appState.mediaMode == .video
    }

    private var shouldIgnoreKeyShortcut: Bool {
        NSApp.currentEvent?.type == .keyDown &&
            (NSApp.keyWindow?.firstResponder is NSText ||
             appState.isExportSheetPresented ||
             appState.isDeleteConfirmationPresented ||
             appState.isWorkspaceSetupPresented ||
             appState.isSyncSheetPresented ||
             appState.isDevRestartErrorSheetPresented ||
             appState.isHandoffImportSheetPresented ||
             appState.isLANSyncSheetPresented ||
             appState.isCloudEffectsSheetPresented ||
             appState.isShowingProjectsHome)
    }

    var body: some Scene {
        WindowGroup(BrandIdentity.displayName) {
            ContentView(appState: appState)
                .frame(minWidth: 1080, minHeight: 700)
                .preferredColorScheme(.dark)
                .onAppear {
                    appDelegate.onOpenURLs = { urls in
                        appState.handleOpenedURLs(urls)
                    }
                }
        }
        .defaultSize(width: 1440, height: 900)
        .commands {
            if appState.devRestartService.isAvailable {
                CommandGroup(after: .appInfo) {
                    Divider()
                    Button("Rebuild & Restart") {
                        appState.triggerDevRebuildAndRestart()
                    }
                    .keyboardShortcut("r", modifiers: [.control, .option, .command])
                    .disabled(appState.devRestartService.isBuilding)
                }
            }

            CommandGroup(replacing: .newItem) {
                Button("Albums Home…") {
                    appState.openProjectsHome()
                }
                .keyboardShortcut("p", modifiers: [.command, .shift])

                Divider()

                Button("Import Media or Folder…") {
                    appState.importViaPanel()
                }
                .keyboardShortcut("o", modifiers: [.command])

                Button("Import Mobile Handoff Pack…") {
                    appState.importHandoffPackViaPanel()
                }
                .keyboardShortcut("i", modifiers: [.command, .shift])

                Button("Export…") {
                    guard !shouldIgnoreKeyShortcut else { return }
                    if isVideoMode {
                        appState.setModule(.develop)
                        appState.videoWorkspace.developTab = .export
                    } else {
                        appState.isExportSheetPresented = true
                    }
                }
                .keyboardShortcut("e", modifiers: [.command, .shift])
                .disabled(
                    isVideoMode
                        ? !appState.videoWorkspace.canExportTimeline
                        : appState.exportTargets.isEmpty
                )

                Divider()

                Button("Change Data Folder…") {
                    appState.chooseWorkspaceDirectoryViaPanel()
                }

                Button("Reveal Data Folder in Finder") {
                    appState.revealWorkspaceDirectoryInFinder()
                }
                .disabled(appState.workspaceDirectory == nil)
            }

            CommandGroup(replacing: .undoRedo) {
                Button("Undo") {
                    if isVideoMode {
                        appState.videoWorkspace.undoTimeline()
                    } else {
                        appState.undo()
                    }
                }
                .keyboardShortcut("z", modifiers: [.command])
                .disabled(
                    isVideoMode
                        ? (appState.activeModule != .develop || !appState.videoWorkspace.canUndoTimeline)
                        : !(appState.activePhoto?.canUndo ?? false)
                )

                Button("Redo") {
                    if isVideoMode {
                        appState.videoWorkspace.redoTimeline()
                    } else {
                        appState.redo()
                    }
                }
                .keyboardShortcut("z", modifiers: [.command, .shift])
                .disabled(
                    isVideoMode
                        ? (appState.activeModule != .develop || !appState.videoWorkspace.canRedoTimeline)
                        : !(appState.activePhoto?.canRedo ?? false)
                )

                Divider()

                Button("Copy Edit Settings") {
                    if isVideoMode {
                        appState.videoWorkspace.copyGradeForCurrentContext(inDevelop: appState.activeModule == .develop)
                    } else {
                        appState.copySettings()
                    }
                }
                .keyboardShortcut("c", modifiers: [.command, .shift])
                .disabled(
                    isVideoMode
                        ? !appState.videoWorkspace.canCopyGradeForCurrentContext(inDevelop: appState.activeModule == .develop)
                        : appState.activePhoto == nil
                )

                Button("Paste Edit Settings") {
                    if isVideoMode {
                        appState.videoWorkspace.pasteGradeForCurrentContext(inDevelop: appState.activeModule == .develop)
                    } else {
                        appState.pasteSettings()
                    }
                }
                .keyboardShortcut("v", modifiers: [.command, .shift])
                .disabled(
                    isVideoMode
                        ? !appState.videoWorkspace.canPasteGradeForCurrentContext(inDevelop: appState.activeModule == .develop)
                        : (appState.copiedSettings == nil || appState.targetPhotosForBatchAction.isEmpty)
                )

                Button("Reset All Settings") {
                    if isVideoMode {
                        appState.videoWorkspace.resetActiveGrade()
                    } else {
                        appState.resetAllSettings()
                    }
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(isVideoMode ? appState.videoWorkspace.activeVideo == nil : appState.targetPhotosForBatchAction.isEmpty)
            }

            CommandMenu("View") {
                Button("Library") {
                    appState.setModule(.library)
                }
                Button("Develop") {
                    appState.setModule(.develop)
                }
                Divider()
                Button("Toggle Fit / 100% Zoom") {
                    guard !isVideoMode else { return }
                    appState.toggleFitOr100()
                }
                .disabled(isVideoMode || appState.activeModule != .develop || appState.isCropToolActive)

                Button("Zoom In") {
                    guard !isVideoMode, !shouldIgnoreKeyShortcut else { return }
                    appState.zoomIn()
                }
                .keyboardShortcut("=", modifiers: [.command])
                .disabled(isVideoMode || appState.activeModule != .develop || appState.isCropToolActive)

                Button("Zoom Out") {
                    guard !isVideoMode, !shouldIgnoreKeyShortcut else { return }
                    appState.zoomOut()
                }
                .keyboardShortcut("-", modifiers: [.command])
                .disabled(isVideoMode || appState.activeModule != .develop || appState.isCropToolActive)

                Button("Zoom to Fit") {
                    guard !isVideoMode, !shouldIgnoreKeyShortcut else { return }
                    appState.resetZoom()
                }
                .keyboardShortcut("0", modifiers: [.command])
                .disabled(isVideoMode || appState.activeModule != .develop || appState.isCropToolActive)

                Button("Toggle Before / After") {
                    if isVideoMode {
                        appState.videoWorkspace.toggleBeforeAfter()
                    } else {
                        appState.showBeforeAfter.toggle()
                    }
                }
                .disabled(
                    appState.activeModule != .develop ||
                    (isVideoMode && appState.videoWorkspace.developTab == .export)
                )

                Button("Toggle Clipping Warnings (J)") {
                    guard !isVideoMode else { return }
                    appState.toggleClippingOverlay()
                }
                .disabled(isVideoMode || appState.activeModule != .develop)

                Button("Toggle Sidebars (Tab)") {
                    appState.areSidebarsHidden.toggle()
                }
                .disabled(appState.activeModule != .develop)

                Button("Toggle Fullscreen Preview (F)") {
                    appState.isFullscreenPreview.toggle()
                }
                .disabled(appState.activeModule != .develop)

                Button("Toggle Masking Panel (Shift+W)") {
                    guard !isVideoMode else { return }
                    appState.toggleMaskingMode()
                }
                .disabled(isVideoMode || appState.activeModule != .develop)

                Button("Toggle Mask Overlay (O)") {
                    guard !isVideoMode else { return }
                    appState.toggleMaskOverlay()
                }
                .disabled(isVideoMode || appState.activeModule != .develop)

                Button("Toggle Crop Tool") {
                    guard !isVideoMode else { return }
                    appState.isCropToolActive.toggle()
                }
                .disabled(isVideoMode || appState.activeModule != .develop)
                Divider()
                Button("第二显示屏（监看副屏）") {
                    openWindow(id: SecondaryDisplayStore.windowID)
                }
                .keyboardShortcut("2", modifiers: [.option, .command])
            }

            CommandMenu("Media") {
                Button(isVideoMode ? "Previous Clip" : "Previous Photo") {
                    if isVideoMode {
                        appState.videoWorkspace.selectPreviousVideo()
                    } else {
                        appState.selectPreviousPhoto()
                    }
                }
                Button(isVideoMode ? "Next Clip" : "Next Photo") {
                    if isVideoMode {
                        appState.videoWorkspace.selectNextVideo()
                    } else {
                        appState.selectNextPhoto()
                    }
                }
                Button(isVideoMode ? "Select All Clips" : "Select All Photos") {
                    appState.selectAllMedia()
                }
                .disabled(!appState.canSelectAllMedia)
                if isVideoMode && appState.activeModule == .develop {
                    Button("Mute / Unmute Audio Clip") {
                        guard !shouldIgnoreKeyShortcut else { return }
                        appState.videoWorkspace.toggleMuteSelectedAudioClips()
                    }
                    .keyboardShortcut("m", modifiers: [.command])
                    .disabled(!appState.videoWorkspace.canMuteSelectedAudio)
                }
                Divider()
                Button("Rotate Right (90° CW)") {
                    guard !isVideoMode else { return }
                    guard !(NSApp.currentEvent?.type == .keyDown &&
                            (NSApp.keyWindow?.firstResponder is NSText ||
                             appState.isExportSheetPresented ||
                             appState.isWorkspaceSetupPresented)) else { return }
                    appState.rotateClockwise()
                }
                .keyboardShortcut("]", modifiers: [.command])
                .disabled(isVideoMode || appState.targetPhotosForBatchAction.isEmpty)

                Button("Rotate Left (90° CCW)") {
                    guard !isVideoMode else { return }
                    guard !(NSApp.currentEvent?.type == .keyDown &&
                            (NSApp.keyWindow?.firstResponder is NSText ||
                             appState.isExportSheetPresented ||
                             appState.isWorkspaceSetupPresented)) else { return }
                    appState.rotateCounterClockwise()
                }
                .keyboardShortcut("[", modifiers: [.command])
                .disabled(isVideoMode || appState.targetPhotosForBatchAction.isEmpty)

                if isVideoMode {
                    Divider()
                    Button("Pick (Flag)") {
                        appState.videoWorkspace.setFlag(.pick)
                    }
                    Button("Reject") {
                        appState.videoWorkspace.setFlag(.reject)
                    }
                    Button("Unflag") {
                        appState.videoWorkspace.setFlag(.none)
                    }
                }
                Divider()
                ForEach(0...5, id: \.self) { stars in
                    Button("Set Rating \(stars)") {
                        if isVideoMode {
                            appState.videoWorkspace.setRating(stars)
                        } else {
                            appState.setRating(stars)
                        }
                    }
                }
                Divider()
                Toggle("Auto-Advance (or Hold Caps Lock)", isOn: $appState.autoAdvanceEnabled)
                    .disabled(isVideoMode)
                Divider()
                Button(
                    (isVideoMode && appState.activeModule == .develop)
                        ? "Remove Selected from Timeline"
                        : "Delete Selected…"
                ) {
                    guard !shouldIgnoreKeyShortcut else { return }
                    if isVideoMode {
                        if appState.activeModule == .develop {
                            appState.videoWorkspace.removeSelectedTimelineClips()
                        } else {
                            appState.videoWorkspace.requestDeleteSelectedVideos()
                        }
                    } else {
                        appState.requestDeleteSelectedPhotos()
                    }
                }
                .keyboardShortcut(.delete, modifiers: [.command])
                .disabled(
                    isVideoMode
                        ? (appState.activeModule == .develop
                            ? (appState.videoWorkspace.selectedTimelineClipIDs.isEmpty && appState.videoWorkspace.activeTimelineClipID == nil)
                            : appState.videoWorkspace.targetVideosForBatchAction.isEmpty)
                        : appState.targetPhotosForBatchAction.isEmpty
                )

                if isVideoMode {
                    Button("Delete Rejected Clips…") {
                        appState.videoWorkspace.requestDeleteRejectedVideos()
                    }
                    .disabled(!appState.videoWorkspace.hasRejectedVideos)
                }
            }

            CommandGroup(replacing: .help) {
                Button("操作指南与快捷键自定义…") {
                    openWindow(id: KeyboardShortcutStore.windowID)
                }
                .keyboardShortcut("/", modifiers: [.command])
            }
        }

        Window("操作指南与快捷键自定义", id: KeyboardShortcutStore.windowID) {
            ShortcutsGuideWindowView()
        }
        .defaultSize(width: 860, height: 640)

        Window("Veyo · 第二显示屏", id: SecondaryDisplayStore.windowID) {
            SecondaryDisplayWindowView(appState: appState)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1120, height: 720)
    }
}
