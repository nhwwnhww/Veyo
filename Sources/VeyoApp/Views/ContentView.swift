import DevelopPanels
import EditEngine
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @ObservedObject var appState: AppState
    @State private var isDropTargeted = false
    @State private var showLaunchSplash = true

    var body: some View {
        ZStack {
            if appState.isShowingProjectsHome {
                ProjectsHomeView(appState: appState)
            } else {
                VStack(spacing: 0) {
                    if !appState.isFullscreenPreview {
                        TopBarView(appState: appState)
                    }

                    Group {
                        switch appState.mediaMode {
                        case .photo:
                            switch appState.activeModule {
                            case .library:
                                LibraryView(appState: appState)
                            case .develop:
                                DevelopView(appState: appState)
                            }
                        case .video:
                            switch appState.activeModule {
                            case .library:
                                VideoLibraryView(workspace: appState.videoWorkspace)
                            case .develop:
                                VideoDevelopView(
                                    workspace: appState.videoWorkspace,
                                    cloudEffects: appState.cloudEffects,
                                    areSidebarsHidden: appState.areSidebarsHidden,
                                    isFullscreenPreview: appState.isFullscreenPreview,
                                    onOpenCloudEffectsVault: {
                                        appState.isCloudEffectsSheetPresented = true
                                    },
                                    onOpenMusicLibrary: {
                                        appState.openMusicLibrarySheet()
                                    }
                                )
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                    if !appState.isFullscreenPreview {
                        switch appState.mediaMode {
                        case .photo:
                            if !appState.photos.isEmpty {
                                FilmstripView(appState: appState)
                            }
                        case .video:
                            if appState.activeModule == .library && !appState.videoWorkspace.videos.isEmpty {
                                VideoClipsStripView(workspace: appState.videoWorkspace)
                            }
                        }
                    }
                }
                .background(appState.isFullscreenPreview ? Color.black : DevelopTheme.canvasBackground)
            }

            if isDropTargeted {
                RoundedRectangle(cornerRadius: 8)
                    .stroke(DevelopTheme.accent, lineWidth: 3)
                    .background(DevelopTheme.accent.opacity(0.10))
                    .padding(6)
                    .allowsHitTesting(false)
            }

            if showLaunchSplash {
                LaunchSplashCardView {
                    showLaunchSplash = false
                }
                .zIndex(999)
            }

            KeyboardShortcutMonitor(appState: appState)
                .frame(width: 0, height: 0)
        }
        .tint(DevelopTheme.accent)
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDrop(providers: providers)
        }
        .sheet(isPresented: $appState.isExportSheetPresented) {
            ExportSheetView(appState: appState)
        }
        .sheet(isPresented: $appState.isWorkspaceSetupPresented) {
            WorkspaceSetupSheet(appState: appState)
        }
        .sheet(isPresented: $appState.isSyncSheetPresented) {
            SyncSettingsSheet(appState: appState)
        }
        .sheet(isPresented: $appState.isDevRestartErrorSheetPresented) {
            DevBuildErrorSheet(appState: appState)
        }
        .sheet(isPresented: $appState.isHandoffImportSheetPresented) {
            HandoffImportSheet(appState: appState)
        }
        .sheet(isPresented: $appState.isLANSyncSheetPresented) {
            LANSyncSheet(appState: appState, lanSync: appState.lanSync)
        }
        .sheet(isPresented: $appState.isCloudEffectsSheetPresented) {
            CloudEffectsVaultSheet(manager: appState.cloudEffects)
        }
        .sheet(isPresented: $appState.isAssetHubSheetPresented) {
            AssetHubSheetView(appState: appState, initialTab: appState.assetHubInitialTab)
        }
        .sheet(isPresented: $appState.isSmartFilterSheetPresented) {
            SmartPhotoFilterSheet(appState: appState)
        }
        .sheet(isPresented: $appState.isMusicLibrarySheetPresented) {
            MusicLibrarySheetView(appState: appState, musicLibrary: appState.musicLibrary)
        }
        .onOpenURL { url in
            appState.handleOpenedURLs([url])
        }
        .alert(
            appState.pendingDeleteTitle,
            isPresented: $appState.isDeleteConfirmationPresented
        ) {
            Button("Move to Trash", role: .destructive) {
                appState.confirmMovePendingToTrash()
            }
            Button("Remove from Library") {
                appState.confirmRemovePendingFromLibrary()
            }
            Button("Cancel", role: .cancel) {
                appState.cancelPendingDelete()
            }
        } message: {
            Text(deleteConfirmationMessage)
        }
    }

    private var deleteConfirmationMessage: String {
        if !appState.pendingDeleteVideos.isEmpty {
            let count = appState.pendingDeleteVideos.count
            let target = count == 1 ? "this clip" : "these \(count) clips"
            let files = count == 1 ? "file" : "files"
            return "Remove \(target) from the \(BrandIdentity.displayName) library only, or move the original \(files) on disk to the Trash?"
        }
        let count = appState.pendingDeletePhotos.count
        let target = count == 1 ? "this photo" : "these \(count) photos"
        let files = count == 1 ? "file" : "files"
        return "Remove \(target) from the \(BrandIdentity.displayName) library only, or move the original \(files) on disk to the Trash?"
    }

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        let fileProviders = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !fileProviders.isEmpty else { return false }

        Task {
            var urls: [URL] = []
            for provider in fileProviders {
                if let url = await loadFileURL(from: provider) {
                    urls.append(url)
                }
            }
            if !urls.isEmpty {
                appState.importURLs(urls)
            }
        }
        return true
    }

    private func loadFileURL(from provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                if let data = item as? Data,
                   let str = String(data: data, encoding: .utf8),
                   let url = URL(string: str) {
                    continuation.resume(returning: url)
                } else if let str = item as? String,
                          let url = URL(string: str) {
                    continuation.resume(returning: url)
                } else if let url = item as? URL {
                    continuation.resume(returning: url)
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }
}
