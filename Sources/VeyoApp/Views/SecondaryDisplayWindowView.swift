import AppKit
import DevelopPanels
import EditEngine
import MetalKit
import RawCore
import SwiftUI
import VideoEngine

/// Dedicated Secondary Display (Reference Monitor) window for dual-monitor photography & video workflows.
/// - Photo Mode: Clean Feed (zero-copy 16-bit Metal), Before/After Split, or Synced Selection Grid.
/// - Video Mode: 10-bit GPU Clean Feed or Clean Feed + Live Scopes.
struct SecondaryDisplayWindowView: View {
    @ObservedObject var appState: AppState
    @ObservedObject var store: SecondaryDisplayStore = .shared
    var isFullScreenOverlay: Bool = false

    @StateObject private var secondaryZoom = ZoomController()
    @State private var hostedWindow: NSWindow?
    @State private var didPerformInitialPlacement = false
    @State private var isToolbarVisible = true
    @State private var isSettingsPopoverPresented = false
    @State private var hideToolbarTask: Task<Void, Never>?

    // Photo Before/After original ungraded image cache
    @State private var beforeCGImage: CGImage?
    @State private var beforePhotoID: UUID?
    @State private var beforeLoadTask: Task<Void, Never>?

    var body: some View {
        Group {
            if !isFullScreenOverlay && store.isBorderlessFillActive {
                store.background.swiftUIColor
                    .ignoresSafeArea()
            } else {
                monitorBody
            }
        }
        .preferredColorScheme(.dark)
    }

    private var monitorBody: some View {
        ZStack(alignment: .top) {
            store.background.swiftUIColor
                .ignoresSafeArea()

            contentBody
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            if store.showInfoBar {
                VStack {
                    Spacer(minLength: 0)
                    bottomInfoBar
                }
                .allowsHitTesting(false)
            }

            if isToolbarVisible || isSettingsPopoverPresented || !store.autoHideToolbar {
                topControlBar
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .background(
            SecondaryWindowAccessor { window in
                guard hostedWindow !== window else { return }
                hostedWindow = window
                window.appearance = NSAppearance(named: .darkAqua)
                window.backgroundColor = NSColor(store.background.swiftUIColor)
                if !isFullScreenOverlay && !didPerformInitialPlacement {
                    didPerformInitialPlacement = true
                    let mainWindowScreen = NSApp.windows
                        .first(where: { $0 !== window && $0.isVisible && $0.title == BrandIdentity.displayName })?
                        .screen
                    store.moveWindow(window, toPreferredScreenExcluding: mainWindowScreen)
                }
            }
        )
        .onContinuousHover { phase in
            switch phase {
            case .active:
                revealToolbarTemporarily()
            case .ended:
                scheduleToolbarAutoHide()
            }
        }
        .onAppear {
            store.refreshAvailableScreens()
            if appState.mediaMode == .photo && appState.activePhoto != nil && !appState.hasRenderedCanvas {
                appState.scheduleRender(immediatePreview: true)
            }
            loadBeforeImageIfNeeded()
            scheduleToolbarAutoHide()
        }
        .onDisappear {
            hideToolbarTask?.cancel()
            beforeLoadTask?.cancel()
            store.resetBorderlessStateIfNeeded(for: hostedWindow)
        }
        .onChange(of: appState.activePhotoID) { _, _ in
            loadBeforeImageIfNeeded()
        }
        .onChange(of: store.photoMode) { _, _ in
            loadBeforeImageIfNeeded()
        }
        .onChange(of: appState.mediaMode) { _, _ in
            loadBeforeImageIfNeeded()
        }
        .onChange(of: store.background) { _, newValue in
            hostedWindow?.backgroundColor = NSColor(newValue.swiftUIColor)
            appState.videoWorkspace.renderer?.updateSecondaryBackgroundGray(Float(newValue.metalGray))
        }
        .preferredColorScheme(.dark)
    }

    // MARK: - Main Content Switcher

    @ViewBuilder
    private var contentBody: some View {
        switch appState.mediaMode {
        case .photo:
            switch store.photoMode {
            case .cleanFeed:
                photoCleanFeedView
            case .beforeAfter:
                photoBeforeAfterView
            case .grid:
                photoSelectionGridView
            }
        case .video:
            switch store.videoMode {
            case .cleanFeed:
                videoCleanFeedView
            case .cleanFeedWithScopes:
                videoCleanFeedWithScopesView
            }
        }
    }

    // MARK: - Photo Modes

    private var photoCleanFeedView: some View {
        GeometryReader { geo in
            if appState.activePhoto != nil {
                MetalDevelopCanvasView(
                    frameBus: appState.canvasFrameBus,
                    zoomState: secondaryZoom,
                    canvasPointSize: geo.size,
                    isCropToolActive: false,
                    isFullscreenPreview: true,
                    backgroundGrayOverride: store.background.metalGray
                )
                .frame(width: geo.size.width, height: geo.size.height)
            } else {
                emptyMonitorPlaceholder(
                    icon: "photo.on.rectangle.angled",
                    title: "等待选择照片",
                    subtitle: "在主窗口选择或打开一张照片，副屏将实时同步 16-bit 监看画面"
                )
            }
        }
    }

    private var photoBeforeAfterView: some View {
        Group {
            if let photo = appState.activePhoto {
                HStack(spacing: 2) {
                    // Left: Before (Original ungraded)
                    ZStack(alignment: .bottomLeading) {
                        store.background.swiftUIColor
                        if let cg = beforeCGImage ?? photo.thumbnail {
                            Image(decorative: cg, scale: 1.0)
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .padding(10)
                        } else {
                            ProgressView()
                                .controlSize(.small)
                        }
                        comparisonBadge("原图 BEFORE")
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                    Rectangle()
                        .fill(DevelopTheme.border.opacity(0.65))
                        .frame(width: 1)

                    // Right: After (Live GPU Develop)
                    ZStack(alignment: .bottomLeading) {
                        GeometryReader { geo in
                            MetalDevelopCanvasView(
                                frameBus: appState.canvasFrameBus,
                                zoomState: secondaryZoom,
                                canvasPointSize: geo.size,
                                isCropToolActive: false,
                                isFullscreenPreview: true,
                                backgroundGrayOverride: store.background.metalGray
                            )
                            .frame(width: geo.size.width, height: geo.size.height)
                        }
                        comparisonBadge("修后 AFTER", accent: true)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                emptyMonitorPlaceholder(
                    icon: "rectangle.split.2x1",
                    title: "暂无可对比照片",
                    subtitle: "在主窗口打开照片后，副屏将左右实时对比修前与修后效果"
                )
            }
        }
    }

    private func comparisonBadge(_ label: String, accent: Bool = false) -> some View {
        Text(label)
            .font(.system(size: 10, weight: .semibold, design: .monospaced))
            .foregroundStyle(accent ? DevelopTheme.accent : .white.opacity(0.85))
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(.black.opacity(0.62))
            .clipShape(Capsule())
            .padding(.leading, 12)
            .padding(.bottom, store.showInfoBar ? 38 : 14)
    }

    private var photoSelectionGridView: some View {
        let items = appState.filteredPhotos
        return Group {
            if items.isEmpty {
                emptyMonitorPlaceholder(
                    icon: "square.grid.3x3",
                    title: "当前相册暂无照片",
                    subtitle: "导入照片后，可在副屏网格中快速点选并同步至主屏精修"
                )
            } else {
                ScrollView {
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 156, maximum: 220), spacing: 12)],
                        spacing: 12
                    ) {
                        ForEach(items) { item in
                            let isActive = (appState.activePhotoID == item.id)
                            let isSelected = appState.selectedPhotoIDs.contains(item.id)
                            SecondaryGridPhotoCell(
                                item: item,
                                isActive: isActive,
                                isSelected: isSelected
                            )
                            .onTapGesture {
                                appState.selectPhoto(item)
                            }
                            .onTapGesture(count: 2) {
                                appState.openInDevelop(item)
                            }
                        }
                    }
                    .padding(.horizontal, 18)
                    .padding(.top, 54)
                    .padding(.bottom, store.showInfoBar ? 42 : 18)
                }
            }
        }
    }

    // MARK: - Video Modes

    private var videoCleanFeedView: some View {
        Group {
            if appState.videoWorkspace.activeVideo != nil || !appState.videoWorkspace.timeline.v1Clips.isEmpty {
                SecondaryVideoMetalSurfaceView(
                    workspace: appState.videoWorkspace,
                    backgroundGray: Float(store.background.metalGray)
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                emptyMonitorPlaceholder(
                    icon: "film",
                    title: "等待视频画面",
                    subtitle: "在主窗口打开视频片段或时间线，副屏将零拷贝输出 10-bit 纯净监看"
                )
            }
        }
    }

    private var videoCleanFeedWithScopesView: some View {
        VStack(spacing: 0) {
            videoCleanFeedView
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            Rectangle()
                .fill(DevelopTheme.divider)
                .frame(height: 1)

            VideoWaveformView(
                workspace: appState.videoWorkspace,
                isDeckMode: true
            )
            .frame(height: 210)
        }
    }

    // MARK: - Top Control Bar & Settings Popover

    private var topControlBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 5) {
                Image(systemName: "display.2")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(DevelopTheme.accent)
                Text("第二显示屏")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.92))
            }

            Divider()
                .frame(height: 14)

            if appState.mediaMode == .photo {
                HStack(spacing: 4) {
                    ForEach(SecondaryPhotoDisplayMode.allCases) { mode in
                        modePill(
                            title: mode.title,
                            icon: mode.iconName,
                            isSelected: store.photoMode == mode
                        ) {
                            store.photoMode = mode
                        }
                    }
                }
            } else {
                HStack(spacing: 4) {
                    ForEach(SecondaryVideoDisplayMode.allCases) { mode in
                        modePill(
                            title: mode.title,
                            icon: mode.iconName,
                            isSelected: store.videoMode == mode
                        ) {
                            store.videoMode = mode
                        }
                    }
                }
            }

            Spacer(minLength: 8)

            // Toggle borderless fill on target display
            Button {
                let mainScreen = NSApp.windows
                    .first(where: { $0 !== hostedWindow && $0.isVisible && $0.title == BrandIdentity.displayName })?
                    .screen
                store.toggleBorderlessFill(for: hostedWindow, appState: appState, excluding: mainScreen)
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: store.isBorderlessFillActive ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 10.5, weight: .semibold))
                    Text(store.isBorderlessFillActive ? "退出铺满" : "铺满屏幕")
                        .font(.system(size: 10.5, weight: .medium))
                }
                .foregroundStyle(.white.opacity(0.9))
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(store.isBorderlessFillActive ? DevelopTheme.accent.opacity(0.32) : Color.white.opacity(0.10))
                .clipShape(RoundedRectangle(cornerRadius: 5))
            }
            .buttonStyle(.plain)
            .help("一键无边框铺满目标显示器（Clean Feed 全屏监看）")

            // Secondary Display Settings Popover
            Button {
                store.refreshAvailableScreens()
                isSettingsPopoverPresented.toggle()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 10.5, weight: .semibold))
                    Text("副屏设置")
                        .font(.system(size: 10.5, weight: .medium))
                }
                .foregroundStyle(.white.opacity(0.9))
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(isSettingsPopoverPresented ? DevelopTheme.accent.opacity(0.35) : Color.white.opacity(0.10))
                .clipShape(RoundedRectangle(cornerRadius: 5))
            }
            .buttonStyle(.plain)
            .popover(isPresented: $isSettingsPopoverPresented, arrowEdge: .bottom) {
                secondaryDisplaySettingsPopover
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(.ultraThinMaterial.opacity(0.92))
        .background(Color.black.opacity(0.55))
        .clipShape(RoundedRectangle(cornerRadius: 9))
        .overlay(
            RoundedRectangle(cornerRadius: 9)
                .stroke(Color.white.opacity(0.14), lineWidth: 0.75)
        )
        .padding(.horizontal, 16)
        .padding(.top, 10)
    }

    private func modePill(title: String, icon: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 10, weight: .medium))
                Text(title)
                    .font(.system(size: 10.5, weight: isSelected ? .semibold : .medium))
            }
            .foregroundStyle(isSelected ? DevelopTheme.accentForeground : .white.opacity(0.84))
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(isSelected ? DevelopTheme.accent : Color.white.opacity(0.08))
            .clipShape(RoundedRectangle(cornerRadius: 5))
        }
        .buttonStyle(.plain)
    }

    private var secondaryDisplaySettingsPopover: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("第二显示屏显示设置")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(DevelopTheme.labelPrimary)

            VStack(alignment: .leading, spacing: 6) {
                Text("照片模式默认展示")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(DevelopTheme.labelSecondary)
                Picker("", selection: $store.photoMode) {
                    ForEach(SecondaryPhotoDisplayMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                Text(store.photoMode.subtitle)
                    .font(.system(size: 10))
                    .foregroundStyle(DevelopTheme.labelMuted)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("视频模式默认展示")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(DevelopTheme.labelSecondary)
                Picker("", selection: $store.videoMode) {
                    ForEach(SecondaryVideoDisplayMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                Text(store.videoMode.subtitle)
                    .font(.system(size: 10))
                    .foregroundStyle(DevelopTheme.labelMuted)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("暗房监看底色")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(DevelopTheme.labelSecondary)
                Picker("", selection: $store.background) {
                    ForEach(SecondaryDisplayBackground.allCases) { bg in
                        Text(bg.title).tag(bg)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("目标显示器")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(DevelopTheme.labelSecondary)
                HStack(spacing: 6) {
                    Picker("", selection: $store.preferredScreenName) {
                        Text("自动优先外接屏").tag(SecondaryDisplayStore.autoExternalScreenToken)
                        ForEach(store.availableScreenNames, id: \.self) { name in
                            Text(name).tag(name)
                        }
                    }
                    .labelsHidden()

                    Button("移至此屏") {
                        if let win = hostedWindow {
                            let mainScreen = NSApp.windows
                                .first(where: { $0 !== win && $0.isVisible && $0.title == BrandIdentity.displayName })?
                                .screen
                            store.moveWindow(win, toPreferredScreenExcluding: mainScreen)
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 6) {
                Toggle("显示底部极简 EXIF / 信息条", isOn: $store.showInfoBar)
                Toggle("鼠标移开后自动隐藏顶部控制栏", isOn: $store.autoHideToolbar)
            }
            .toggleStyle(.checkbox)
            .font(.system(size: 11.5))
        }
        .padding(14)
        .frame(width: 310)
        .background(DevelopTheme.panelBackground)
        .preferredColorScheme(.dark)
    }

    // MARK: - Bottom Info Bar

    @ViewBuilder
    private var bottomInfoBar: some View {
        if appState.mediaMode == .photo, let photo = appState.activePhoto {
            let specs = Exporter.formattedEXIFSpecs(from: photo.metadata)
            let camera = photo.metadata?.displayCameraName ?? ""
            HStack(spacing: 10) {
                Text(photo.filename)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.9))
                    .lineLimit(1)

                if photo.rating > 0 {
                    Text(String(repeating: "★", count: photo.rating))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.yellow)
                }

                Spacer(minLength: 8)

                if !camera.isEmpty {
                    Text(camera)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.white.opacity(0.68))
                }
                if !specs.isEmpty {
                    Text(specs)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.8))
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .background(Color.black.opacity(0.55))
        } else if appState.mediaMode == .video, let clip = appState.videoWorkspace.activeVideo {
            HStack(spacing: 10) {
                Text(clip.filename)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.9))
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text(clip.grade.outputSpace.displayName)
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(DevelopTheme.accent)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .background(Color.black.opacity(0.55))
        }
    }

    private func emptyMonitorPlaceholder(icon: String, title: String, subtitle: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 30, weight: .light))
                .foregroundStyle(DevelopTheme.labelMuted)
            Text(title)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(DevelopTheme.labelPrimary)
            Text(subtitle)
                .font(.system(size: 11.5))
                .foregroundStyle(DevelopTheme.labelSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Helpers

    private func revealToolbarTemporarily() {
        hideToolbarTask?.cancel()
        if !isToolbarVisible {
            withAnimation(.easeOut(duration: 0.16)) {
                isToolbarVisible = true
            }
        }
        scheduleToolbarAutoHide()
    }

    private func scheduleToolbarAutoHide() {
        hideToolbarTask?.cancel()
        guard store.autoHideToolbar, !isSettingsPopoverPresented else { return }
        hideToolbarTask = Task {
            try? await Task.sleep(for: .seconds(2.2))
            guard !Task.isCancelled, store.autoHideToolbar, !isSettingsPopoverPresented else { return }
            withAnimation(.easeInOut(duration: 0.22)) {
                isToolbarVisible = false
            }
        }
    }

    private func loadBeforeImageIfNeeded() {
        guard appState.mediaMode == .photo,
              store.photoMode == .beforeAfter,
              let photo = appState.activePhoto else {
            return
        }
        if beforePhotoID == photo.id && beforeCGImage != nil {
            return
        }
        beforePhotoID = photo.id
        beforeCGImage = photo.thumbnail
        beforeLoadTask?.cancel()
        let targetID = photo.id
        beforeLoadTask = Task {
            guard let pipeline = await appState.ensureSourceLoaded(for: photo) else { return }
            let rendered: CGImage? = await Task.detached(priority: .userInitiated) {
                guard let ci = try? pipeline.renderForDisplay(
                    .default,
                    quality: .preview(maxPixelSize: 1600),
                    includeCrop: true,
                    overlays: .init(),
                    interactive: false
                ) else { return nil }
                return RenderContext.shared.makeCGImage(ci)
            }.value
            guard !Task.isCancelled, beforePhotoID == targetID, let rendered else { return }
            beforeCGImage = rendered
        }
    }
}

private struct SecondaryGridPhotoCell: View {
    @ObservedObject var item: PhotoItem
    let isActive: Bool
    let isSelected: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ZStack(alignment: .topTrailing) {
                Color(white: 0.12)
                    .aspectRatio(4.0 / 3.0, contentMode: .fit)
                    .overlay {
                        if let thumb = item.thumbnail {
                            Image(decorative: thumb, scale: 1.0)
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                        } else {
                            Image(systemName: "photo")
                                .font(.system(size: 18))
                                .foregroundStyle(DevelopTheme.labelMuted)
                        }
                    }
                    .clipped()

                if item.rating > 0 {
                    Text(String(repeating: "★", count: item.rating))
                        .font(.system(size: 9))
                        .foregroundStyle(.yellow)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(.black.opacity(0.65))
                        .clipShape(Capsule())
                        .padding(6)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 5))
            .overlay(
                RoundedRectangle(cornerRadius: 5)
                    .stroke(
                        isActive ? DevelopTheme.accent : (isSelected ? Color.white.opacity(0.45) : Color.white.opacity(0.1)),
                        lineWidth: isActive ? 2.2 : 1.0
                    )
            )

            Text(item.filename)
                .font(.system(size: 10.5, weight: isActive ? .semibold : .regular))
                .foregroundStyle(isActive ? DevelopTheme.accent : .white.opacity(0.8))
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }
}

private struct SecondaryVideoMetalSurfaceView: NSViewRepresentable {
    @ObservedObject var workspace: VideoWorkspaceState
    let backgroundGray: Float

    final class Coordinator: NSObject, MTKViewDelegate {
        weak var renderer: VideoMetalRenderer?

        func handleDrawableSizeChange(_ size: CGSize, in view: MTKView) {
            guard size.width >= 1, size.height >= 1 else { return }
            if let metalLayer = view.layer as? CAMetalLayer, metalLayer.drawableSize != size {
                metalLayer.drawableSize = size
            }
            renderer?.updateSecondaryDrawableSize(size)
            renderer?.renderCurrentFrame()
        }

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
            handleDrawableSizeChange(size, in: view)
        }

        func draw(in view: MTKView) {
            renderer?.renderCurrentFrame()
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> MTKView {
        workspace.ensureEngineInitialized()
        let view = NonInteractiveMTKView(
            frame: .zero,
            device: workspace.renderer?.device ?? RenderContext.shared.metalDevice
        )
        view.syncsLayerDrawableSizeImmediately = true
        MetalSurfaceHost.configureHighPrecisionSurface(
            view,
            colorSpace: RenderContext.shared.displayColorSpace,
            framebufferOnly: true,
            isPaused: true,
            autoResizeDrawable: false
        )
        context.coordinator.renderer = workspace.renderer
        view.delegate = context.coordinator
        view.onDrawableSizeDidChange = { [weak coordinator = context.coordinator, weak view] size in
            guard let view else { return }
            coordinator?.handleDrawableSizeChange(size, in: view)
        }
        let initialSize = view.syncBackingDrawableSize()
        workspace.renderer?.attachSecondaryLayer(
            view.layer as? CAMetalLayer,
            drawableSize: initialSize,
            backgroundGray: backgroundGray
        )
        return view
    }

    func updateNSView(_ nsView: MTKView, context: Context) {
        let syncedSize = (nsView as? NonInteractiveMTKView)?.syncBackingDrawableSize() ?? nsView.drawableSize
        if context.coordinator.renderer !== workspace.renderer {
            context.coordinator.renderer = workspace.renderer
            workspace.renderer?.attachSecondaryLayer(
                nsView.layer as? CAMetalLayer,
                drawableSize: syncedSize,
                backgroundGray: backgroundGray
            )
        } else {
            if syncedSize.width >= 1, syncedSize.height >= 1 {
                workspace.renderer?.updateSecondaryDrawableSize(syncedSize)
            }
            workspace.renderer?.updateSecondaryBackgroundGray(backgroundGray)
        }
    }

    static func dismantleNSView(_ nsView: MTKView, coordinator: Coordinator) {
        nsView.isPaused = true
        nsView.delegate = nil
        (nsView as? NonInteractiveMTKView)?.onDrawableSizeDidChange = nil
        coordinator.renderer?.detachSecondaryLayerIfCurrent(nsView.layer as? CAMetalLayer)
        coordinator.renderer = nil
    }
}

private struct SecondaryWindowAccessor: NSViewRepresentable {
    let onResolve: (NSWindow) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { [weak view] in
            if let window = view?.window {
                onResolve(window)
            }
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async { [weak nsView] in
            if let window = nsView?.window {
                onResolve(window)
            }
        }
    }
}
