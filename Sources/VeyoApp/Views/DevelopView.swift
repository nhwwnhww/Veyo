import AppKit
import DevelopPanels
import EditEngine
import RawCore
import SwiftUI

struct DevelopView: View {
    @ObservedObject var appState: AppState

    @State private var currentCanvasSize: CGSize = .zero
    @State private var windowBackingScale: CGFloat = NSScreen.main?.backingScaleFactor ?? 2.0

    var body: some View {
        if let photo = appState.activePhoto {
            let showLeftSidebar = !appState.areSidebarsHidden && !appState.isFullscreenPreview && !appState.isDevelopLeftSidebarCollapsed
            HStack(spacing: 0) {
                if showLeftSidebar {
                    DevelopLeftSidebar(appState: appState, photo: photo)
                        .frame(width: 256)
                        .transition(.move(edge: .leading).combined(with: .opacity))

                    Divider().background(Color(white: 0.08))
                }

                developCanvas(for: photo)

                if !appState.areSidebarsHidden && !appState.isFullscreenPreview {
                    Divider().background(Color(white: 0.08))

                    DevelopPanelHost(appState: appState, photo: photo)
                        .frame(width: 312)
                }
            }
            .animation(.easeInOut(duration: 0.18), value: appState.isDevelopLeftSidebarCollapsed)
        } else {
            VStack(spacing: 12) {
                Spacer()
                Image(systemName: "photo")
                    .font(.system(size: 40))
                    .foregroundColor(Color(white: 0.4))
                Text("No Photo Selected")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundColor(Color(white: 0.75))
                Button("Back to Library (G)") {
                    appState.setModule(.library)
                }
                .buttonStyle(.bordered)
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(DevelopTheme.canvasBackground)
        }
    }

    @ViewBuilder
    private func developCanvas(for photo: PhotoItem) -> some View {
        VStack(spacing: 0) {
            ZStack {
                appState.isFullscreenPreview ? Color.black : DevelopTheme.canvasBackground

                GeometryReader { geo in
                    let scale = windowBackingScale
                    let canvasSize = geo.size

                    ZStack {
                        if photo.isMissing {
                            ZStack {
                                if let cached = photo.thumbnail {
                                    Image(decorative: cached, scale: 1.0, orientation: .up)
                                        .resizable()
                                        .scaledToFit()
                                        .padding(24)
                                        .opacity(0.32)
                                }
                                VStack(spacing: 10) {
                                    Image(systemName: "exclamationmark.triangle.fill")
                                        .font(.system(size: 30))
                                        .foregroundColor(.orange)
                                    Text("Original File Missing (Offline)")
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundColor(.white)
                                    Text(photo.url.path)
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundColor(Color(white: 0.7))
                                        .multilineTextAlignment(.center)
                                        .lineLimit(2)
                                        .padding(.horizontal, 24)
                                    Button("Relink Media…") {
                                        appState.relocateMissingPhoto(photo)
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .controlSize(.small)
                                }
                                .padding(20)
                                .background(Color.black.opacity(0.75))
                                .cornerRadius(10)
                            }
                            .frame(width: canvasSize.width, height: canvasSize.height)
                        } else if appState.hasRenderedCanvas {
                            let imgSize = appState.renderedImageSize
                            let fitted = fittedRect(
                                imageSize: imgSize,
                                in: canvasSize,
                                padding: appState.isFullscreenPreview ? 8 : 20
                            )

                            DevelopMetalCanvasContainer(
                                frameBus: appState.canvasFrameBus,
                                zoomState: appState.zoomState,
                                fitted: fitted,
                                canvasSize: canvasSize,
                                isCropToolActive: appState.isCropToolActive,
                                isLiquifyMode: appState.isLiquifyMode,
                                isFullscreenPreview: appState.isFullscreenPreview,
                                clampedPan: clampedPan,
                                onCanvasInteraction: {
                                    appState.isToneCurveEditorFocused = false
                                    appState.isPointColorEditorFocused = false
                                },
                                onToggleFitOr100: { appState.toggleFitOr100() },
                                onResetZoom: { appState.resetZoom() },
                                onPanEnded: { appState.scheduleViewportPanRefine() }
                            )

                            if appState.isWhiteBalanceEyedropperActive && !appState.isCropToolActive && !appState.showBeforeAfter {
                                WhiteBalanceEyedropperCanvasOverlay(
                                    appState: appState,
                                    canvasSize: canvasSize
                                )
                            } else if appState.isToneCurveTATActive && !appState.isCropToolActive && !appState.showBeforeAfter {
                                ToneCurveTATCanvasOverlay(
                                    appState: appState,
                                    canvasSize: canvasSize
                                )
                            } else if appState.isPointColorEyedropperActive && !appState.isCropToolActive && !appState.showBeforeAfter {
                                PointColorEyedropperCanvasOverlay(
                                    appState: appState,
                                    canvasSize: canvasSize
                                )
                            } else if appState.isDetailLoupePickerActive && !appState.isCropToolActive && !appState.showBeforeAfter {
                                DetailLoupePickerCanvasOverlay(
                                    appState: appState,
                                    canvasSize: canvasSize
                                )
                            } else if appState.isMaskingMode && appState.isMaskBoxSelectActive && !appState.isCropToolActive && !appState.showBeforeAfter {
                                MaskBoxSelectCanvasOverlay(
                                    appState: appState,
                                    canvasSize: canvasSize
                                )
                            } else if appState.isMaskingMode && appState.maskBrushSettings.isActive && !appState.isCropToolActive && !appState.showBeforeAfter {
                                MaskBrushCanvasOverlay(
                                    appState: appState,
                                    canvasSize: canvasSize
                                )
                            } else if appState.isLiquifyMode && !appState.isCropToolActive && !appState.showBeforeAfter {
                                LiquifyCanvasOverlay(
                                    appState: appState,
                                    photo: photo,
                                    zoomState: appState.zoomState,
                                    canvasSize: canvasSize
                                )
                            }

                            if appState.isCropToolActive && !appState.showBeforeAfter {
                                CropOverlayView(
                                    crop: Binding(
                                        get: { photo.settings.crop },
                                        set: { newCrop in
                                            var updated = photo.settings
                                            updated.crop = newCrop
                                            appState.updateActiveSettings(updated)
                                        }
                                    ),
                                    imagePixelSize: imgSize,
                                    displayedRect: fitted,
                                    onEditingChanged: { editing in
                                        appState.onEditingChanged(editing)
                                    }
                                )
                            }
                        } else if let error = photo.loadError {
                            VStack(spacing: 8) {
                                Image(systemName: "exclamationmark.triangle")
                                    .font(.system(size: 28))
                                    .foregroundColor(.orange)
                                Text("Could not load image")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundColor(.white)
                                Text(error)
                                    .font(.system(size: 11))
                                    .foregroundColor(Color(white: 0.6))
                            }
                            .frame(width: canvasSize.width, height: canvasSize.height)
                        } else {
                            VStack(spacing: 10) {
                                ProgressView()
                                    .controlSize(.regular)
                                Text("Rendering…")
                                    .font(.system(size: 12))
                                    .foregroundColor(Color(white: 0.6))
                            }
                            .frame(width: canvasSize.width, height: canvasSize.height)
                        }
                    }
                    .overlay(
                        CanvasTrackpadMonitor(
                            appState: appState,
                            isEnabled: !appState.isCropToolActive,
                            onMagnify: { magnification, localPt, ended in
                                handleTrackpadMagnify(
                                    magnification: magnification,
                                    at: localPt,
                                    ended: ended,
                                    canvasSize: canvasSize
                                )
                            },
                            onScroll: { delta in
                                handleTrackpadScroll(delta: delta, canvasSize: canvasSize)
                            },
                            onSmartMagnify: { localPt in
                                handleSmartMagnify(at: localPt, canvasSize: canvasSize)
                            },
                            onBackingScaleChanged: { newScale in
                                if abs(windowBackingScale - newScale) > 1e-4 {
                                    windowBackingScale = newScale
                                }
                            }
                        )
                    )
                    .onAppear {
                        currentCanvasSize = canvasSize
                        appState.backingScaleFactor = scale
                        appState.canvasPointSize = canvasSize
                        appState.canvasPixelSize = CGSize(
                            width: canvasSize.width * scale,
                            height: canvasSize.height * scale
                        )
                    }
                    .onChange(of: canvasSize) { _, newSize in
                        currentCanvasSize = newSize
                        appState.backingScaleFactor = scale
                        appState.canvasPointSize = newSize
                        appState.canvasPixelSize = CGSize(
                            width: newSize.width * scale,
                            height: newSize.height * scale
                        )
                    }
                    .onChange(of: windowBackingScale) { _, newScale in
                        appState.backingScaleFactor = newScale
                        if currentCanvasSize.width > 0 && currentCanvasSize.height > 0 {
                            appState.canvasPixelSize = CGSize(
                                width: currentCanvasSize.width * newScale,
                                height: currentCanvasSize.height * newScale
                            )
                        }
                    }
                }

                // Top overlays: Left sidebar expand button + Preview quality badge + Before/After badge
                if !appState.isFullscreenPreview {
                    VStack {
                        HStack(spacing: 8) {
                            if !appState.areSidebarsHidden && appState.isDevelopLeftSidebarCollapsed {
                                LeftSidebarExpandButton {
                                    withAnimation(.easeInOut(duration: 0.18)) {
                                        appState.isDevelopLeftSidebarCollapsed = false
                                    }
                                }
                            }

                            if let mode = photo.source?.mode, mode != .nativeRAW {
                                HStack(spacing: 6) {
                                    Image(systemName: "info.circle.fill")
                                        .foregroundColor(.orange)
                                    Text("Preview quality – camera not supported by macOS RAW engine")
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundColor(.white)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(Color.black.opacity(0.75))
                                .cornerRadius(6)
                                .help(photo.source?.nativeDecodeFailureReason ?? "Rendered from \(mode == .embeddedPreview ? "embedded preview" : "bitmap image")")
                            }

                            Spacer()

                            if appState.showBeforeAfter {
                                Text("BEFORE (Original)")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundColor(.black)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 4)
                                    .background(Color.yellow.opacity(0.9))
                                    .cornerRadius(5)
                            }

                            if appState.isWhiteBalanceEyedropperActive && !appState.isCropToolActive && !appState.showBeforeAfter {
                                HStack(spacing: 6) {
                                    Image(systemName: "eyedropper")
                                        .font(.system(size: 10.5))
                                        .foregroundColor(DevelopTheme.accent)
                                    Text("白平衡吸管 — 点击画面中的白色或中性灰区域 • Esc 退出")
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundColor(.white)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(Color.black.opacity(0.72))
                                .cornerRadius(5)
                                .allowsHitTesting(false)
                            } else if appState.isToneCurveTATActive && !appState.isCropToolActive && !appState.showBeforeAfter {
                                HStack(spacing: 6) {
                                    Circle()
                                        .fill(DevelopTheme.accent)
                                        .frame(width: 6, height: 6)
                                    Text("TAT (\(appState.activeToneCurveMode.displayName)) — Drag up/down on image • Esc to exit")
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundColor(.white)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(Color.black.opacity(0.72))
                                .cornerRadius(5)
                                .allowsHitTesting(false)
                            } else if appState.isPointColorEyedropperActive && !appState.isCropToolActive && !appState.showBeforeAfter {
                                HStack(spacing: 6) {
                                    Image(systemName: "eyedropper")
                                        .font(.system(size: 10.5))
                                        .foregroundColor(DevelopTheme.accent)
                                    Text("Point Color Eyedropper — Click on image to sample • Esc to cancel")
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundColor(.white)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(Color.black.opacity(0.72))
                                .cornerRadius(5)
                                .allowsHitTesting(false)
                            } else if appState.activePointColorVisualizationSwatch != nil && !appState.showBeforeAfter {
                                Text("POINT COLOR RANGE (Color = Selected Range, Grayscale = Unaffected)")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundColor(.white)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 4)
                                    .background(Color.black.opacity(0.78))
                                    .cornerRadius(5)
                                    .allowsHitTesting(false)
                            } else if appState.isDetailLoupePickerActive && !appState.isCropToolActive && !appState.showBeforeAfter {
                                HStack(spacing: 6) {
                                    Image(systemName: "scope")
                                        .font(.system(size: 10.5))
                                        .foregroundColor(DevelopTheme.accent)
                                    Text("1:1 Detail Loupe — Click on image to set focus • Esc to cancel")
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundColor(.white)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(Color.black.opacity(0.72))
                                .cornerRadius(5)
                                .allowsHitTesting(false)
                            } else if appState.showSharpeningMaskPreview && !appState.showBeforeAfter {
                                Text("SHARPENING EDGE MASK (White = Sharpened, Black = Protected)")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundColor(.white)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 4)
                                    .background(Color.black.opacity(0.78))
                                    .cornerRadius(5)
                                    .allowsHitTesting(false)
                            } else if appState.isMaskingMode && appState.isMaskBoxSelectActive && !appState.isCropToolActive && !appState.showBeforeAfter {
                                HStack(spacing: 8) {
                                    Image(systemName: "rectangle.dashed")
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundColor(DevelopTheme.accent)
                                    Text("智能框选 — 在画面上拖拽框住目标物体")
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundColor(.white)
                                    Button("取消") {
                                        appState.isMaskBoxSelectActive = false
                                    }
                                    .font(.system(size: 10.5, weight: .medium))
                                    .buttonStyle(.plain)
                                    .foregroundColor(.white.opacity(0.8))
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(Color.black.opacity(0.78))
                                .cornerRadius(5)
                            } else if appState.isMaskingMode && appState.maskBrushSettings.isActive && !appState.isCropToolActive && !appState.showBeforeAfter {
                                HStack(spacing: 6) {
                                    Circle()
                                        .fill(appState.maskBrushSettings.mode == .add ? DevelopTheme.accent : Color.red)
                                        .frame(width: 6, height: 6)
                                    Text("画笔蒙版（\(appState.maskBrushSettings.mode.title) · \(appState.maskBrushSettings.style.title)）— 在画面上涂抹")
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundColor(.white)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(Color.black.opacity(0.76))
                                .cornerRadius(5)
                                .allowsHitTesting(false)
                            } else if appState.isLiquifyMode && !appState.isCropToolActive && !appState.showBeforeAfter {
                                HStack(spacing: 6) {
                                    Image(systemName: "wand.and.rays")
                                        .font(.system(size: 10.5, weight: .semibold))
                                        .foregroundColor(DevelopTheme.accent)
                                    Text(liquifyHudLabel)
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundColor(.white)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(Color.black.opacity(0.76))
                                .cornerRadius(5)
                                .allowsHitTesting(false)
                            }

                            if appState.isRendering {
                                ProgressView()
                                    .controlSize(.small)
                                    .padding(6)
                                    .background(Color.black.opacity(0.6))
                                    .cornerRadius(6)
                            }
                        }
                        .padding(12)

                        Spacer()
                    }
                }

                if appState.isSmartEnhancePresented && !appState.isFullscreenPreview {
                    VStack {
                        Spacer()
                        SmartEnhanceSheetView(appState: appState)
                            .padding(.horizontal, 16)
                            .padding(.bottom, 14)
                    }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.spring(response: 0.28, dampingFraction: 0.88), value: appState.isSmartEnhancePresented)

            if !appState.isFullscreenPreview {
                DevelopCanvasToolbarView(appState: appState, photo: photo)
            }
        }
    }

    private var liquifyHudLabel: String {
        switch appState.liquifyTab {
        case .manual:
            return "液化（\(appState.liquifyActiveTool.title)）— 在画面上拖拽 • [ / ] 调大小 • Esc 退出"
        case .face:
            return "AI 美颜 — 点击画布选框切换人脸 • Esc 退出"
        case .body:
            return "AI 美体 — 点击画布选框切换人物 • Esc 退出"
        }
    }

    private func fittedRect(imageSize: CGSize, in container: CGSize, padding: CGFloat) -> CGRect {
        developFittedRect(imageSize: imageSize, in: container, padding: padding)
    }

    private func clampedPan(_ raw: CGSize, displaySize: CGSize, canvasSize: CGSize) -> CGSize {
        developClampedPan(raw, displaySize: displaySize, canvasSize: canvasSize)
    }

    private func handleTrackpadMagnify(
        magnification: CGFloat,
        at localPt: CGPoint,
        ended: Bool,
        canvasSize: CGSize
    ) {
        let imgSize = appState.renderedImageSize
        guard magnification.isFinite,
              appState.hasRenderedCanvas,
              imgSize.width > 0,
              imgSize.height > 0,
              canvasSize.width > 0,
              canvasSize.height > 0 else { return }

        let zoom = appState.zoomState
        let oldScale = max(1.0, zoom.zoomScale)
        let rawNewScale = oldScale * max(0.2, 1.0 + magnification)
        let clampedNewScale = max(1.0, min(8.0, rawNewScale))

        zoom.updateViewport { zoom in
            zoom.isInteracting = !ended
            appState.setZoomScaleFromPinch(clampedNewScale, phaseEnded: ended)

            if clampedNewScale <= 1.005 {
                zoom.panOffset = .zero
                zoom.dragStartPan = .zero
                return
            }

            let fitted = fittedRect(
                imageSize: imgSize,
                in: canvasSize,
                padding: appState.isFullscreenPreview ? 8 : 20
            )
            let ratio = clampedNewScale / oldScale
            let dX = localPt.x - canvasSize.width / 2
            let dY = localPt.y - canvasSize.height / 2
            let nextX = dX - (dX - zoom.panOffset.width) * ratio
            let nextY = dY - (dY - zoom.panOffset.height) * ratio
            let nextDispSize = CGSize(width: fitted.width * clampedNewScale, height: fitted.height * clampedNewScale)
            let clamped = clampedPan(CGSize(width: nextX, height: nextY), displaySize: nextDispSize, canvasSize: canvasSize)
            zoom.panOffset = clamped
            zoom.dragStartPan = clamped
        }
    }

    private func handleTrackpadScroll(delta: CGSize, canvasSize: CGSize) {
        let zoom = appState.zoomState
        let imgSize = appState.renderedImageSize
        guard zoom.zoomScale > 1.01,
              appState.hasRenderedCanvas,
              imgSize.width > 0,
              imgSize.height > 0,
              canvasSize.width > 0,
              canvasSize.height > 0 else { return }

        let fitted = fittedRect(
            imageSize: imgSize,
            in: canvasSize,
            padding: appState.isFullscreenPreview ? 8 : 20
        )
        let scale = max(1.0, zoom.zoomScale)
        let displaySize = CGSize(width: fitted.width * scale, height: fitted.height * scale)
        let next = CGSize(
            width: zoom.panOffset.width + delta.width,
            height: zoom.panOffset.height + delta.height
        )
        let clamped = clampedPan(next, displaySize: displaySize, canvasSize: canvasSize)
        zoom.updateViewport { z in
            z.isInteracting = true
            z.panOffset = clamped
            z.dragStartPan = clamped
        }
        zoom.markTransientScrollInteraction()
        appState.scheduleViewportPanRefine(delayMilliseconds: 120)
    }

    private func handleSmartMagnify(at localPt: CGPoint, canvasSize: CGSize) {
        guard !appState.isCropToolActive else { return }
        let zoom = appState.zoomState
        if zoom.zoomScale > 1.01 || zoom.isZoomedTo100 {
            appState.resetZoom()
            return
        }

        let targetScale = appState.computed100PercentZoomScale()
        let imgSize = appState.renderedImageSize
        zoom.updateViewport { zoom in
            if appState.hasRenderedCanvas,
               imgSize.width > 0,
               imgSize.height > 0,
               canvasSize.width > 0,
               canvasSize.height > 0 {
                let fitted = fittedRect(
                    imageSize: imgSize,
                    in: canvasSize,
                    padding: appState.isFullscreenPreview ? 8 : 20
                )
                let dX = localPt.x - canvasSize.width / 2
                let dY = localPt.y - canvasSize.height / 2
                let nextX = dX - dX * targetScale
                let nextY = dY - dY * targetScale
                let nextDispSize = CGSize(width: fitted.width * targetScale, height: fitted.height * targetScale)
                let clamped = clampedPan(CGSize(width: nextX, height: nextY), displaySize: nextDispSize, canvasSize: canvasSize)
                zoom.panOffset = clamped
                zoom.dragStartPan = clamped
            }
            zoom.zoomScale = targetScale
        }
        appState.isZoomedTo100 = true
    }
}

private struct DevelopPanelHost: View {
    @ObservedObject var appState: AppState
    @ObservedObject var photo: PhotoItem

    var body: some View {
        DevelopPanel(
            settings: Binding(
                get: { photo.settings },
                set: { appState.updateActiveSettings($0) }
            ),
            histogram: appState.histogram,
            asShotTemperature: photo.source?.asShotTemperature,
            asShotTint: photo.source?.asShotTint,
            isWhiteBalanceEyedropperActive: $appState.isWhiteBalanceEyedropperActive,
            isCropToolActive: $appState.isCropToolActive,
            showShadowClipping: $appState.showShadowClipping,
            showHighlightClipping: $appState.showHighlightClipping,
            isMaskingMode: $appState.isMaskingMode,
            selectedMaskID: $appState.selectedMaskID,
            hoveredMaskID: $appState.hoveredMaskID,
            showMaskOverlay: $appState.showMaskOverlay,
            maskBrushSettings: $appState.maskBrushSettings,
            isBoxSelectMaskActive: $appState.isMaskBoxSelectActive,
            isGeneratingMask: appState.isGeneratingMask,
            onCreateMask: { kind in
                appState.createMask(kind: kind)
            },
            onMasksMutated: { label in
                appState.commitMaskDiscreteChange(label: label)
            },
            isLiquifyMode: $appState.isLiquifyMode,
            liquifyTab: $appState.liquifyTab,
            liquifyActiveTool: $appState.liquifyActiveTool,
            liquifyBrushRadius: $appState.liquifyBrushRadius,
            liquifyBrushStrength: $appState.liquifyBrushStrength,
            selectedLiquifyFaceID: $appState.selectedLiquifyFaceID,
            selectedLiquifyBodyID: $appState.selectedLiquifyBodyID,
            liquifyDetectedFaces: appState.liquifyDetectedFaces,
            liquifyDetectedBodies: appState.liquifyDetectedBodies,
            isDetectingLiquifyAnchors: appState.isDetectingLiquifyAnchors,
            canUndoLiquifyStroke: !photo.settings.liquify.strokes.isEmpty,
            canRedoLiquifyStroke: !appState.liquifyStrokeRedoStack.isEmpty,
            onUndoLiquifyStroke: { appState.undoLiquifyStroke() },
            onRedoLiquifyStroke: { appState.redoLiquifyStroke() },
            onClearLiquifyStrokes: { appState.clearLiquifyStrokes() },
            onResetLiquifyAll: { appState.resetLiquifyAll() },
            onFocusLiquifyFace: { appState.focusZoomOnSelectedLiquifyFace() },
            onFocusLiquifyBody: { appState.focusZoomOnSelectedLiquifyBody() },
            onResetCanvasZoom: { appState.resetZoom() },
            availableLensProfiles: appState.lensProfiles,
            activeLensProfileSummary: appState.activeLensProfileSummary(for: photo),
            supportsBuiltInRAWProfile: photo.source?.usesAppleCIRAW ?? false,
            onImportLensProfile: {
                appState.importLensProfileViaPanel()
            },
            activeToneCurveMode: $appState.activeToneCurveMode,
            isToneCurveTATActive: $appState.isToneCurveTATActive,
            tatHoverLuminance: appState.tatHoverNormalizedLuminance,
            selectedToneCurvePointIndex: $appState.selectedToneCurvePointIndex,
            isToneCurveEditorFocused: $appState.isToneCurveEditorFocused,
            activeColorMixerTab: $appState.activeColorMixerTab,
            selectedPointColorSwatchID: $appState.selectedPointColorSwatchID,
            isPointColorEyedropperActive: $appState.isPointColorEyedropperActive,
            isPointColorEditorFocused: $appState.isPointColorEditorFocused,
            visualizePointColorRange: $appState.visualizePointColorRange,
            isOptionPreviewingPointColorRange: $appState.isOptionPreviewingPointColorRange,
            canSync: !appState.syncTargetPhotos.isEmpty,
            onSync: {
                appState.isSyncSheetPresented = true
            },
            isDetailExpanded: $appState.isDetailSectionExpanded,
            isDetailLoupeExpanded: $appState.isDetailLoupeExpanded,
            detailLoupeImage: appState.detailLoupeImage,
            detailLoupeBackingScale: appState.backingScaleFactor,
            isDetailLoupePickerActive: $appState.isDetailLoupePickerActive,
            showSharpeningMaskPreview: $appState.showSharpeningMaskPreview,
            photoISO: photo.metadata?.iso,
            cameraEXIF: photo.metadata.map { meta in
                DevelopCameraEXIF(
                    iso: meta.iso,
                    lensModel: meta.lensModel,
                    focalLength: meta.focalLength,
                    fNumber: meta.fNumber,
                    shutterSpeedDescription: meta.shutterSpeedDescription
                )
            },
            isNativeRAW: photo.source?.mode == .nativeRAW,
            onSmartEnhance: {
                appState.applySmartEnhance()
            },
            photoNoiseAnalysis: appState.photoNoiseAnalysis,
            isAnalyzingPhotoNoise: appState.isAnalyzingPhotoNoise,
            onAnalyzePhotoNoise: {
                appState.analyzeActivePhotoNoise()
            },
            onPanDetailLoupe: { delta in
                appState.panDetailLoupe(deltaPoints: delta)
            },
            onRecenterDetailLoupe: {
                appState.recenterDetailLoupe()
            },
            onEditingChanged: { editing in
                appState.onEditingChanged(editing)
            }
        )
    }
}

// MARK: - Canvas Toolbar & Shared Layout Math

func developFittedRect(imageSize: CGSize, in container: CGSize, padding: CGFloat) -> CGRect {
    let availW = max(1, container.width - padding * 2)
    let availH = max(1, container.height - padding * 2)
    guard imageSize.width > 0, imageSize.height > 0 else {
        return CGRect(x: padding, y: padding, width: availW, height: availH)
    }
    let scale = min(availW / imageSize.width, availH / imageSize.height)
    let w = imageSize.width * scale
    let h = imageSize.height * scale
    let x = (container.width - w) / 2
    let y = (container.height - h) / 2
    return CGRect(x: x, y: y, width: w, height: h)
}

func developClampedPan(_ raw: CGSize, displaySize: CGSize, canvasSize: CGSize) -> CGSize {
    guard raw.width.isFinite, raw.height.isFinite,
          displaySize.width.isFinite, displaySize.height.isFinite else {
        return .zero
    }
    let maxX = displaySize.width > canvasSize.width
        ? (displaySize.width - canvasSize.width) / 2 + 24
        : 0
    let maxY = displaySize.height > canvasSize.height
        ? (displaySize.height - canvasSize.height) / 2 + 24
        : 0
    return CGSize(
        width: max(-maxX, min(maxX, raw.width)),
        height: max(-maxY, min(maxY, raw.height))
    )
}

private struct DevelopCanvasToolbarView: View {
    @ObservedObject var appState: AppState
    @ObservedObject var photo: PhotoItem

    var body: some View {
        HStack(spacing: 12) {
            // Rating & Auto-Advance
            HStack(spacing: 4) {
                HStack(spacing: 2) {
                    ForEach(1...5, id: \.self) { star in
                        Button {
                            appState.setRating(photo.rating == star ? 0 : star, for: photo)
                        } label: {
                            Image(systemName: star <= photo.rating ? "star.fill" : "star")
                                .font(.system(size: 11))
                                .foregroundColor(star <= photo.rating ? .yellow : Color(white: 0.45))
                        }
                        .buttonStyle(.plain)
                    }
                }

                Button {
                    appState.toggleAutoAdvance()
                } label: {
                    Text("Auto")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(appState.autoAdvanceEnabled ? DevelopTheme.accentForeground : DevelopTheme.labelSecondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(appState.autoAdvanceEnabled ? DevelopTheme.accentSoft : DevelopTheme.surfaceSlate)
                        .cornerRadius(4)
                }
                .buttonStyle(.plain)
                .padding(.leading, 6)
                .help("Auto-Advance after rating (or hold Caps Lock)")
            }

            Spacer()

            // Zoom Fit / 100% / Pinch readout
            CanvasToolbarZoomButton(
                zoomState: appState.zoomState,
                isCropToolActive: appState.isCropToolActive,
                onToggle: { appState.toggleFitOr100() }
            )

            // Before / After
            Button {
                appState.showBeforeAfter.toggle()
            } label: {
                Label("Before/After", systemImage: "rectangle.split.2x1")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(appState.showBeforeAfter ? .black : Color(white: 0.78))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(appState.showBeforeAfter ? Color.yellow : Color(white: 0.24))
                    .cornerRadius(4)
            }
            .buttonStyle(.plain)
            .help("Hold or Press \\ for Before / After")

            // Rotate 90° CCW / CW
            Button {
                appState.rotateCounterClockwise()
            } label: {
                Image(systemName: "rotate.left")
                    .font(.system(size: 12))
                    .foregroundColor(Color(white: 0.78))
                    .padding(4)
                    .background(Color(white: 0.24))
                    .cornerRadius(4)
            }
            .buttonStyle(.plain)
            .help("Rotate Left 90° (Cmd+[)")

            Button {
                appState.rotateClockwise()
            } label: {
                Image(systemName: "rotate.right")
                    .font(.system(size: 12))
                    .foregroundColor(Color(white: 0.78))
                    .padding(4)
                    .background(Color(white: 0.24))
                    .cornerRadius(4)
            }
            .buttonStyle(.plain)
            .help("Rotate Right 90° (Cmd+])")

            // Crop tool toggle
            Button {
                appState.isCropToolActive.toggle()
            } label: {
                Label("Crop", systemImage: "crop")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(appState.isCropToolActive ? DevelopTheme.accentForeground : DevelopTheme.labelSecondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(appState.isCropToolActive ? DevelopTheme.accent : DevelopTheme.surfaceSlate)
                    .cornerRadius(4)
            }
            .buttonStyle(.plain)

            Divider()
                .frame(height: 14)
                .background(Color(white: 0.25))

            // Undo / Redo
            Button {
                appState.undo()
            } label: {
                Image(systemName: "arrow.uturn.backward")
                    .font(.system(size: 12))
                    .padding(4)
                    .background(Color(white: 0.22))
                    .cornerRadius(4)
            }
            .buttonStyle(.plain)
            .disabled(!photo.canUndo)
            .foregroundColor(photo.canUndo ? Color(white: 0.9) : Color(white: 0.35))
            .help("Undo (Cmd+Z)")

            Button {
                appState.redo()
            } label: {
                Image(systemName: "arrow.uturn.forward")
                    .font(.system(size: 12))
                    .padding(4)
                    .background(Color(white: 0.22))
                    .cornerRadius(4)
            }
            .buttonStyle(.plain)
            .disabled(!photo.canRedo)
            .foregroundColor(photo.canRedo ? Color(white: 0.9) : Color(white: 0.35))
            .help("Redo (Cmd+Shift+Z)")
        }
        .padding(.horizontal, 14)
        .frame(height: 36)
        .background(DevelopTheme.panelBackground)
        .overlay(
            Rectangle()
                .frame(height: 1)
                .foregroundColor(DevelopTheme.surfaceSlate),
            alignment: .top
        )
    }
}

// MARK: - Zero-Copy Metal GPU Zoom Canvas & Readouts

private struct DevelopMetalCanvasContainer: View {
    let frameBus: CanvasFrameBus
    let zoomState: ZoomController
    let fitted: CGRect
    let canvasSize: CGSize
    let isCropToolActive: Bool
    let isLiquifyMode: Bool
    let isFullscreenPreview: Bool
    let clampedPan: (CGSize, CGSize, CGSize) -> CGSize
    let onCanvasInteraction: () -> Void
    let onToggleFitOr100: () -> Void
    let onResetZoom: () -> Void
    let onPanEnded: () -> Void

    var body: some View {
        ZStack {
            MetalDevelopCanvasView(
                frameBus: frameBus,
                zoomState: zoomState,
                canvasPointSize: canvasSize,
                isCropToolActive: isCropToolActive,
                isFullscreenPreview: isFullscreenPreview
            )
            .frame(width: canvasSize.width, height: canvasSize.height)

            // Transparent SwiftUI hit target over NonInteractiveCanvasMTKView so DragGesture & TapGesture never fight AppKit.
            Color.clear
                .frame(width: canvasSize.width, height: canvasSize.height)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 3)
                        .onChanged { value in
                            onCanvasInteraction()
                            let effectiveScale: CGFloat = isCropToolActive ? 1.0 : max(1.0, zoomState.zoomScale)
                            guard effectiveScale > 1.01 else { return }
                            let displaySize = CGSize(
                                width: fitted.width * effectiveScale,
                                height: fitted.height * effectiveScale
                            )
                            let next = CGSize(
                                width: zoomState.dragStartPan.width + value.translation.width,
                                height: zoomState.dragStartPan.height + value.translation.height
                            )
                            zoomState.updateViewport { z in
                                z.isInteracting = true
                                z.panOffset = clampedPan(next, displaySize, canvasSize)
                            }
                        }
                        .onEnded { _ in
                            let effectiveScale: CGFloat = isCropToolActive ? 1.0 : max(1.0, zoomState.zoomScale)
                            guard effectiveScale > 1.01 else {
                                zoomState.isInteracting = false
                                return
                            }
                            zoomState.updateViewport { z in
                                z.isInteracting = false
                                z.dragStartPan = z.panOffset
                            }
                            onPanEnded()
                        }
                )
                .onTapGesture {
                    onCanvasInteraction()
                    guard !isCropToolActive, !isLiquifyMode else { return }
                    if zoomState.zoomScale > 1.01 {
                        onResetZoom()
                    } else {
                        onToggleFitOr100()
                    }
                }
        }
        .frame(width: canvasSize.width, height: canvasSize.height)
        .clipped()
    }
}

private struct ToneCurveTATCanvasOverlay: View {
    @ObservedObject var appState: AppState
    let canvasSize: CGSize

    @State private var isDraggingTAT = false
    @State private var isCrosshairPushed = false
    @State private var lastHoverSampleTime: CFAbsoluteTime = 0

    var body: some View {
        Color.clear
            .frame(width: canvasSize.width, height: canvasSize.height)
            .contentShape(Rectangle())
            .onHover { hovering in
                if hovering {
                    if !isCrosshairPushed {
                        NSCursor.crosshair.push()
                        isCrosshairPushed = true
                    }
                } else {
                    if isCrosshairPushed {
                        NSCursor.pop()
                        isCrosshairPushed = false
                    }
                    if !isDraggingTAT {
                        appState.tatHoverNormalizedLuminance = nil
                    }
                }
            }
            .onDisappear {
                if isCrosshairPushed {
                    NSCursor.pop()
                    isCrosshairPushed = false
                }
                if isDraggingTAT {
                    isDraggingTAT = false
                    appState.endToneCurveTATDrag()
                }
            }
            .onContinuousHover(coordinateSpace: .local) { phase in
                guard !isDraggingTAT else { return }
                switch phase {
                case .active(let location):
                    let now = CFAbsoluteTimeGetCurrent()
                    guard now - lastHoverSampleTime >= (1.0 / 30.0) else { return }
                    lastHoverSampleTime = now
                    appState.tatHoverNormalizedLuminance = appState.sampleCanvasToneValue(
                        atCanvasPoint: location,
                        canvasSize: canvasSize,
                        mode: appState.activeToneCurveMode
                    )
                case .ended:
                    appState.tatHoverNormalizedLuminance = nil
                }
            }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { gesture in
                        appState.isToneCurveEditorFocused = true
                        if !isDraggingTAT {
                            isDraggingTAT = appState.beginToneCurveTATDrag(
                                at: gesture.startLocation,
                                canvasSize: canvasSize
                            )
                        }
                        if isDraggingTAT {
                            let isFine = NSEvent.modifierFlags.contains(.option)
                            appState.updateToneCurveTATDrag(
                                translationY: gesture.translation.height,
                                fineMode: isFine
                            )
                        }
                    }
                    .onEnded { _ in
                        if isDraggingTAT {
                            isDraggingTAT = false
                            appState.endToneCurveTATDrag()
                        }
                    }
            )
    }
}

private struct WhiteBalanceEyedropperCanvasOverlay: View {
    @ObservedObject var appState: AppState
    let canvasSize: CGSize

    @State private var isCrosshairPushed = false
    @State private var hoverLocation: CGPoint? = nil
    @State private var lastHoverSampleTime: CFAbsoluteTime = 0

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
                .frame(width: canvasSize.width, height: canvasSize.height)
                .contentShape(Rectangle())
                .onHover { hovering in
                    if hovering {
                        if !isCrosshairPushed {
                            NSCursor.crosshair.push()
                            isCrosshairPushed = true
                        }
                    } else {
                        if isCrosshairPushed {
                            NSCursor.pop()
                            isCrosshairPushed = false
                        }
                        hoverLocation = nil
                        appState.whiteBalanceHoverSample = nil
                    }
                }
                .onDisappear {
                    if isCrosshairPushed {
                        NSCursor.pop()
                        isCrosshairPushed = false
                    }
                    hoverLocation = nil
                    appState.whiteBalanceHoverSample = nil
                }
                .onContinuousHover(coordinateSpace: .local) { phase in
                    switch phase {
                    case .active(let location):
                        hoverLocation = location
                        let now = CFAbsoluteTimeGetCurrent()
                        guard now - lastHoverSampleTime >= (1.0 / 30.0) else { return }
                        lastHoverSampleTime = now
                        appState.whiteBalanceHoverSample = appState.sampleCanvasDisplayP3RGB(
                            atCanvasPoint: location,
                            canvasSize: canvasSize,
                            patchRadius: 2
                        )
                    case .ended:
                        hoverLocation = nil
                        appState.whiteBalanceHoverSample = nil
                    }
                }
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onEnded { gesture in
                            appState.applyWhiteBalanceEyedropper(
                                atCanvasPoint: gesture.location,
                                canvasSize: canvasSize
                            )
                        }
                )

            if let loc = hoverLocation, let rgb = appState.whiteBalanceHoverSample {
                let badgeX = min(max(62, loc.x + 18), max(62, canvasSize.width - 70))
                let badgeY = min(max(24, loc.y - 24), max(24, canvasSize.height - 24))
                HStack(spacing: 6) {
                    RoundedRectangle(cornerRadius: 3)
                        .fill(Color(.displayP3, red: rgb.r, green: rgb.g, blue: rgb.b))
                        .frame(width: 16, height: 16)
                        .overlay(
                            RoundedRectangle(cornerRadius: 3)
                                .stroke(Color.white.opacity(0.85), lineWidth: 1)
                        )
                    Text(
                        String(
                            format: "R%d G%d B%d",
                            Int((rgb.r * 255.0).rounded()),
                            Int((rgb.g * 255.0).rounded()),
                            Int((rgb.b * 255.0).rounded())
                        )
                    )
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(.white)
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 4)
                .background(Color.black.opacity(0.82))
                .cornerRadius(5)
                .overlay(
                    RoundedRectangle(cornerRadius: 5)
                        .stroke(Color.white.opacity(0.18), lineWidth: 0.75)
                )
                .position(x: badgeX, y: badgeY)
                .allowsHitTesting(false)
            }
        }
        .frame(width: canvasSize.width, height: canvasSize.height)
    }
}

private struct PointColorEyedropperCanvasOverlay: View {
    @ObservedObject var appState: AppState
    let canvasSize: CGSize

    @State private var isCrosshairPushed = false
    @State private var hoverLocation: CGPoint? = nil
    @State private var lastHoverSampleTime: CFAbsoluteTime = 0

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
                .frame(width: canvasSize.width, height: canvasSize.height)
                .contentShape(Rectangle())
                .onHover { hovering in
                    if hovering {
                        if !isCrosshairPushed {
                            NSCursor.crosshair.push()
                            isCrosshairPushed = true
                        }
                    } else {
                        if isCrosshairPushed {
                            NSCursor.pop()
                            isCrosshairPushed = false
                        }
                        hoverLocation = nil
                        appState.pointColorHoverSample = nil
                    }
                }
                .onDisappear {
                    if isCrosshairPushed {
                        NSCursor.pop()
                        isCrosshairPushed = false
                    }
                    hoverLocation = nil
                    appState.pointColorHoverSample = nil
                }
                .onContinuousHover(coordinateSpace: .local) { phase in
                    switch phase {
                    case .active(let location):
                        hoverLocation = location
                        let now = CFAbsoluteTimeGetCurrent()
                        guard now - lastHoverSampleTime >= (1.0 / 30.0) else { return }
                        lastHoverSampleTime = now
                        appState.pointColorHoverSample = appState.sampleCanvasDisplayP3RGB(
                            atCanvasPoint: location,
                            canvasSize: canvasSize
                        )
                    case .ended:
                        hoverLocation = nil
                        appState.pointColorHoverSample = nil
                    }
                }
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onEnded { gesture in
                            _ = appState.addPointColorSample(
                                atCanvasPoint: gesture.location,
                                canvasSize: canvasSize
                            )
                        }
                )

            if let loc = hoverLocation, let rgb = appState.pointColorHoverSample {
                let badgeX = min(max(58, loc.x + 18), max(58, canvasSize.width - 66))
                let badgeY = min(max(24, loc.y - 24), max(24, canvasSize.height - 24))
                HStack(spacing: 6) {
                    RoundedRectangle(cornerRadius: 3)
                        .fill(Color(.displayP3, red: rgb.r, green: rgb.g, blue: rgb.b))
                        .frame(width: 16, height: 16)
                        .overlay(
                            RoundedRectangle(cornerRadius: 3)
                                .stroke(Color.white.opacity(0.85), lineWidth: 1)
                        )
                    Text(
                        String(
                            format: "%d  %d  %d",
                            Int((rgb.r * 255.0).rounded()),
                            Int((rgb.g * 255.0).rounded()),
                            Int((rgb.b * 255.0).rounded())
                        )
                    )
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(.white)
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 4)
                .background(Color.black.opacity(0.82))
                .cornerRadius(5)
                .overlay(
                    RoundedRectangle(cornerRadius: 5)
                        .stroke(Color.white.opacity(0.18), lineWidth: 0.75)
                )
                .position(x: badgeX, y: badgeY)
                .allowsHitTesting(false)
            }
        }
        .frame(width: canvasSize.width, height: canvasSize.height)
    }
}

private struct DetailLoupePickerCanvasOverlay: View {
    @ObservedObject var appState: AppState
    let canvasSize: CGSize

    @State private var isCrosshairPushed = false

    var body: some View {
        Color.clear
            .frame(width: canvasSize.width, height: canvasSize.height)
            .contentShape(Rectangle())
            .onHover { hovering in
                if hovering {
                    if !isCrosshairPushed {
                        NSCursor.crosshair.push()
                        isCrosshairPushed = true
                    }
                } else if isCrosshairPushed {
                    NSCursor.pop()
                    isCrosshairPushed = false
                }
            }
            .onDisappear {
                if isCrosshairPushed {
                    NSCursor.pop()
                    isCrosshairPushed = false
                }
            }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onEnded { gesture in
                        _ = appState.pickDetailLoupeFocus(
                            atCanvasPoint: gesture.location,
                            canvasSize: canvasSize
                        )
                    }
            )
    }
}

private struct MaskBoxSelectCanvasOverlay: View {
    @ObservedObject var appState: AppState
    let canvasSize: CGSize

    @State private var dragStart: CGPoint? = nil
    @State private var dragCurrent: CGPoint? = nil
    @State private var isHovering: Bool = false

    private var activeRect: CGRect? {
        guard let start = dragStart, let current = dragCurrent else { return nil }
        return CGRect(
            x: min(start.x, current.x),
            y: min(start.y, current.y),
            width: abs(current.x - start.x),
            height: abs(current.y - start.y)
        )
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
                .contentShape(Rectangle())

            if let rect = activeRect, rect.width > 1, rect.height > 1 {
                Rectangle()
                    .fill(DevelopTheme.accent.opacity(0.12))
                    .frame(width: rect.width, height: rect.height)
                    .overlay(
                        Rectangle()
                            .strokeBorder(
                                DevelopTheme.accent,
                                style: StrokeStyle(lineWidth: 1.5, dash: [6, 4])
                            )
                    )
                    .overlay(
                        Rectangle()
                            .stroke(Color.black.opacity(0.45), lineWidth: 0.75)
                    )
                    .offset(x: rect.minX, y: rect.minY)
                    .allowsHitTesting(false)
            }
        }
        .frame(width: canvasSize.width, height: canvasSize.height)
        .onHover { hovering in
            if hovering && !isHovering {
                NSCursor.crosshair.push()
                isHovering = true
            } else if !hovering && isHovering {
                NSCursor.pop()
                isHovering = false
            }
        }
        .onDisappear {
            if isHovering {
                NSCursor.pop()
                isHovering = false
            }
        }
        .gesture(
            DragGesture(minimumDistance: 2, coordinateSpace: .local)
                .onChanged { value in
                    if dragStart == nil {
                        dragStart = value.startLocation
                    }
                    dragCurrent = value.location
                }
                .onEnded { value in
                    let start = dragStart ?? value.startLocation
                    let end = value.location
                    dragStart = nil
                    dragCurrent = nil
                    appState.commitMaskBoxSelection(
                        startCanvasPoint: start,
                        endCanvasPoint: end,
                        canvasSize: canvasSize
                    )
                }
        )
    }
}

private struct MaskBrushCanvasOverlay: View {
    @ObservedObject var appState: AppState
    let canvasSize: CGSize

    @State private var hoverLocation: CGPoint? = nil
    @State private var isPainting: Bool = false

    var body: some View {
        let diameter = appState.maskBrushDiameterInCanvasPoints(canvasSize: canvasSize)
        let featherFrac = CGFloat(min(1.0, max(0.0, appState.maskBrushSettings.feather / 100.0)))
        let innerDiameter = max(4.0, diameter * (1.0 - featherFrac * 0.92))
        let ringColor: Color = appState.maskBrushSettings.mode == .add ? DevelopTheme.accent : Color.red
        let isAutoMask = appState.maskBrushSettings.style == .autoMask

        ZStack(alignment: .topLeading) {
            Color.clear
                .frame(width: canvasSize.width, height: canvasSize.height)
                .contentShape(Rectangle())
                .onContinuousHover(coordinateSpace: .local) { phase in
                    switch phase {
                    case .active(let location):
                        hoverLocation = location
                    case .ended:
                        if !isPainting {
                            hoverLocation = nil
                        }
                    }
                }
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { gesture in
                            hoverLocation = gesture.location
                            if !isPainting {
                                isPainting = appState.beginMaskBrushStroke(
                                    atCanvasPoint: gesture.startLocation,
                                    canvasSize: canvasSize
                                )
                            }
                            if isPainting {
                                appState.continueMaskBrushStroke(
                                    toCanvasPoint: gesture.location,
                                    canvasSize: canvasSize
                                )
                            }
                        }
                        .onEnded { _ in
                            if isPainting {
                                isPainting = false
                                appState.endMaskBrushStroke()
                            }
                        }
                )
                .onDisappear {
                    if isPainting {
                        isPainting = false
                        appState.endMaskBrushStroke()
                    }
                    hoverLocation = nil
                }

            if let loc = hoverLocation {
                ZStack {
                    Circle()
                        .stroke(
                            Color.white.opacity(0.82),
                            style: StrokeStyle(
                                lineWidth: 1.1,
                                dash: isAutoMask ? [4, 3] : []
                            )
                        )
                        .frame(width: diameter, height: diameter)

                    Circle()
                        .stroke(ringColor.opacity(0.95), lineWidth: 1.2)
                        .frame(width: innerDiameter, height: innerDiameter)

                    Image(systemName: appState.maskBrushSettings.mode == .add ? "plus" : "minus")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundColor(.white)
                        .shadow(color: .black.opacity(0.8), radius: 1)
                }
                .position(loc)
                .allowsHitTesting(false)
            }
        }
        .frame(width: canvasSize.width, height: canvasSize.height)
    }
}

private struct LiquifyCanvasOverlay: View {
    @ObservedObject var appState: AppState
    @ObservedObject var photo: PhotoItem
    @ObservedObject var zoomState: ZoomController
    let canvasSize: CGSize

    @State private var hoverLocation: CGPoint? = nil
    @State private var isPainting: Bool = false

    var body: some View {
        let displayRect = appState.liquifyDisplayRect(in: canvasSize) ?? .zero
        let diameter = appState.liquifyBrushDiameterInCanvasPoints(canvasSize: canvasSize)

        ZStack(alignment: .topLeading) {
            // Manual brush painting layer (active only on manual tab)
            if appState.liquifyTab == .manual {
                Color.clear
                    .frame(width: canvasSize.width, height: canvasSize.height)
                    .contentShape(Rectangle())
                    .onContinuousHover(coordinateSpace: .local) { phase in
                        switch phase {
                        case .active(let location):
                            hoverLocation = location
                        case .ended:
                            if !isPainting {
                                hoverLocation = nil
                            }
                        }
                    }
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { gesture in
                                hoverLocation = gesture.location
                                if !isPainting {
                                    isPainting = appState.beginLiquifyStroke(
                                        atCanvasPoint: gesture.startLocation,
                                        canvasSize: canvasSize
                                    )
                                }
                                if isPainting {
                                    appState.continueLiquifyStroke(
                                        toCanvasPoint: gesture.location,
                                        canvasSize: canvasSize
                                    )
                                }
                            }
                            .onEnded { _ in
                                if isPainting {
                                    isPainting = false
                                    appState.endLiquifyStroke()
                                }
                            }
                    )
                    .onDisappear {
                        if isPainting {
                            isPainting = false
                            appState.endLiquifyStroke()
                        }
                        hoverLocation = nil
                    }

                if let loc = hoverLocation {
                    ZStack {
                        Circle()
                            .stroke(Color.white.opacity(0.88), lineWidth: 1.3)
                            .frame(width: diameter, height: diameter)
                            .shadow(color: .black.opacity(0.75), radius: 1.5)
                        Circle()
                            .stroke(DevelopTheme.accent.opacity(0.92), style: StrokeStyle(lineWidth: 1.0, dash: [4, 3]))
                            .frame(width: max(8, diameter - 4), height: max(8, diameter - 4))
                        Circle()
                            .fill(DevelopTheme.accent)
                            .frame(width: 4, height: 4)
                    }
                    .position(loc)
                    .allowsHitTesting(false)
                }
            }

            // Clickable Face Bounding Boxes (AI Face tab)
            // Selected box lets drag-pan pass straight through to the canvas underneath; unselected boxes stay clickable.
            if appState.liquifyTab == .face, displayRect.width > 1, displayRect.height > 1 {
                ForEach(Array(photo.settings.liquify.faceAdjustments.enumerated()), id: \.element.id) { idx, face in
                    let isSelected = (appState.selectedLiquifyFaceID ?? photo.settings.liquify.faceAdjustments.first?.id) == face.id
                    let boxW = CGFloat(face.boxWidth) * displayRect.width
                    let boxH = CGFloat(face.boxHeight) * displayRect.height
                    let boxX = displayRect.minX + CGFloat(face.boxX) * displayRect.width
                    let boxY = displayRect.minY + CGFloat(face.boxY) * displayRect.height

                    ZStack(alignment: .topLeading) {
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(isSelected ? DevelopTheme.accent : Color.white.opacity(0.65), lineWidth: isSelected ? 2.0 : 1.1)
                            .background(RoundedRectangle(cornerRadius: 6).fill(isSelected ? DevelopTheme.accent.opacity(0.06) : Color.clear))
                            .allowsHitTesting(false)
                        Text("人脸 \(idx + 1)")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(isSelected ? DevelopTheme.accentForeground : .white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(isSelected ? DevelopTheme.accent : Color.black.opacity(0.65))
                            .clipShape(Capsule())
                            .offset(x: 4, y: -16)
                    }
                    .frame(width: max(18, boxW), height: max(18, boxH))
                    .contentShape(Rectangle())
                    .allowsHitTesting(!isSelected)
                    .onTapGesture {
                        appState.selectedLiquifyFaceID = face.id
                    }
                    .position(x: boxX + boxW * 0.5, y: boxY + boxH * 0.5)
                }
            }

            // Clickable Body Bounding Boxes (AI Body tab)
            if appState.liquifyTab == .body, displayRect.width > 1, displayRect.height > 1 {
                ForEach(Array(photo.settings.liquify.bodyAdjustments.enumerated()), id: \.element.id) { idx, bodyAdj in
                    let isSelected = (appState.selectedLiquifyBodyID ?? photo.settings.liquify.bodyAdjustments.first?.id) == bodyAdj.id
                    let boxW = CGFloat(bodyAdj.boxWidth) * displayRect.width
                    let boxH = CGFloat(bodyAdj.boxHeight) * displayRect.height
                    let boxX = displayRect.minX + CGFloat(bodyAdj.boxX) * displayRect.width
                    let boxY = displayRect.minY + CGFloat(bodyAdj.boxY) * displayRect.height

                    ZStack(alignment: .topLeading) {
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(isSelected ? Color.cyan : Color.white.opacity(0.5), style: StrokeStyle(lineWidth: isSelected ? 2.0 : 1.1, dash: [6, 4]))
                            .background(RoundedRectangle(cornerRadius: 8).fill(isSelected ? Color.cyan.opacity(0.05) : Color.clear))
                            .allowsHitTesting(false)
                        Text("人物 \(idx + 1)")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(isSelected ? DevelopTheme.accentForeground : .white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(isSelected ? Color.cyan : Color.black.opacity(0.65))
                            .clipShape(Capsule())
                            .offset(x: 4, y: -16)
                    }
                    .frame(width: max(24, boxW), height: max(24, boxH))
                    .contentShape(Rectangle())
                    .allowsHitTesting(!isSelected)
                    .onTapGesture {
                        appState.selectedLiquifyBodyID = bodyAdj.id
                    }
                    .position(x: boxX + boxW * 0.5, y: boxY + boxH * 0.5)
                }
            }
        }
        .frame(width: canvasSize.width, height: canvasSize.height)
        .clipped()
    }
}

private struct CanvasToolbarZoomButton: View {
    @ObservedObject var zoomState: ZoomController
    let isCropToolActive: Bool
    let onToggle: () -> Void

    private var label: String {
        if isCropToolActive || zoomState.zoomScale <= 1.005 {
            return "Fit"
        }
        if zoomState.isZoomedTo100 {
            return "100%"
        }
        return "\(Int((zoomState.zoomScale * 100).rounded()))%"
    }

    var body: some View {
        Button(action: onToggle) {
            let zoomed = zoomState.zoomScale > 1.005 && !isCropToolActive
            Text(label)
                .font(.system(size: 11, weight: .semibold))
                .monospacedDigit()
                .foregroundColor(zoomed ? DevelopTheme.accentForeground : DevelopTheme.labelSecondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(zoomed ? DevelopTheme.accentSoft : DevelopTheme.surfaceSlate)
                .cornerRadius(4)
        }
        .buttonStyle(.plain)
        .help("Toggle Fit / 100% (Z), Pinch to Zoom, Cmd+= / Cmd- / Cmd+0")
    }
}

private struct NavigatorZoomControls: View {
    @ObservedObject var zoomState: ZoomController
    let isCropToolActive: Bool
    let onResetFit: () -> Void
    let onSelect100: () -> Void

    var body: some View {
        HStack {
            let isFit = zoomState.zoomScale <= 1.005 && !zoomState.isZoomedTo100
            Button("Fit", action: onResetFit)
                .font(.system(size: 10, weight: isFit ? .bold : .regular))
                .foregroundColor(isFit ? .white : Color(white: 0.65))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(isFit ? Color(white: 0.3) : Color.clear)
                .cornerRadius(4)
                .buttonStyle(.plain)

            Button("100%", action: onSelect100)
                .disabled(isCropToolActive)
                .font(.system(size: 10, weight: zoomState.isZoomedTo100 ? .bold : .regular))
                .foregroundColor(zoomState.isZoomedTo100 ? .white : Color(white: 0.65))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(zoomState.isZoomedTo100 ? Color(white: 0.3) : Color.clear)
                .cornerRadius(4)
                .buttonStyle(.plain)

            Spacer()

            if zoomState.zoomScale > 1.005 && !zoomState.isZoomedTo100 {
                Text("\(Int((zoomState.zoomScale * 100).rounded()))%")
                    .font(.system(size: 10, weight: .medium))
                    .monospacedDigit()
                    .foregroundColor(Color(white: 0.7))
            }
        }
    }
}

// MARK: - Trackpad Pinch / Scroll / Smart-Magnify Monitor

private final class FlippedCanvasOverlayNSView: NSView {
    var onBackingScaleChanged: ((CGFloat) -> Void)?
    private var lastReportedScale: CGFloat = 0

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        reportBackingScaleIfNeeded()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        reportBackingScaleIfNeeded()
    }

    func reportBackingScaleIfNeeded() {
        guard let scale = window?.backingScaleFactor, scale > 0 else { return }
        if abs(scale - lastReportedScale) > 1e-4 {
            lastReportedScale = scale
            DispatchQueue.main.async { [weak self] in
                self?.onBackingScaleChanged?(scale)
            }
        }
    }
}

private struct CanvasTrackpadMonitor: NSViewRepresentable {
    @ObservedObject var appState: AppState
    let isEnabled: Bool
    let onMagnify: (CGFloat, CGPoint, Bool) -> Void
    let onScroll: (CGSize) -> Void
    let onSmartMagnify: (CGPoint) -> Void
    let onBackingScaleChanged: (CGFloat) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(
            appState: appState,
            isEnabled: isEnabled,
            onMagnify: onMagnify,
            onScroll: onScroll,
            onSmartMagnify: onSmartMagnify
        )
    }

    func makeNSView(context: Context) -> NSView {
        let view = FlippedCanvasOverlayNSView(frame: .zero)
        view.onBackingScaleChanged = onBackingScaleChanged
        context.coordinator.hostView = view
        context.coordinator.install()
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        if let overlayView = nsView as? FlippedCanvasOverlayNSView {
            overlayView.onBackingScaleChanged = onBackingScaleChanged
            overlayView.reportBackingScaleIfNeeded()
        }
        context.coordinator.hostView = nsView
        context.coordinator.appState = appState
        context.coordinator.isEnabled = isEnabled
        context.coordinator.onMagnify = onMagnify
        context.coordinator.onScroll = onScroll
        context.coordinator.onSmartMagnify = onSmartMagnify
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.uninstall()
    }

    @MainActor
    final class Coordinator {
        weak var hostView: NSView?
        var appState: AppState
        var isEnabled: Bool
        var onMagnify: (CGFloat, CGPoint, Bool) -> Void
        var onScroll: (CGSize) -> Void
        var onSmartMagnify: (CGPoint) -> Void
        nonisolated(unsafe) private var monitor: Any?

        init(
            appState: AppState,
            isEnabled: Bool,
            onMagnify: @escaping (CGFloat, CGPoint, Bool) -> Void,
            onScroll: @escaping (CGSize) -> Void,
            onSmartMagnify: @escaping (CGPoint) -> Void
        ) {
            self.appState = appState
            self.isEnabled = isEnabled
            self.onMagnify = onMagnify
            self.onScroll = onScroll
            self.onSmartMagnify = onSmartMagnify
        }

        deinit {
            if let monitor {
                NSEvent.removeMonitor(monitor)
            }
        }

        func install() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(
                matching: [.magnify, .smartMagnify, .scrollWheel]
            ) { [weak self] event in
                guard let self else { return event }
                return self.handle(event) ? nil : event
            }
        }

        func uninstall() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
        }

        private func handle(_ event: NSEvent) -> Bool {
            guard let view = hostView,
                  let window = view.window,
                  event.window === window else {
                return false
            }
            guard isEnabled,
                  appState.activeModule == .develop,
                  !appState.isCropToolActive,
                  !appState.isExportSheetPresented,
                  !appState.isDeleteConfirmationPresented,
                  !appState.isWorkspaceSetupPresented,
                  !appState.isSyncSheetPresented else {
                return false
            }
            if let responder = NSApp.keyWindow?.firstResponder, responder is NSText {
                return false
            }

            let localPt = view.convert(event.locationInWindow, from: nil)
            guard view.bounds.contains(localPt) else {
                return false
            }

            switch event.type {
            case .magnify:
                let ended = (event.phase == .ended || event.phase == .cancelled)
                onMagnify(event.magnification, localPt, ended)
                return true
            case .smartMagnify:
                onSmartMagnify(localPt)
                return true
            case .scrollWheel:
                guard appState.zoomScale > 1.01 || appState.isZoomedTo100 else {
                    return false
                }
                let factor: CGFloat = event.hasPreciseScrollingDeltas ? 1.0 : 10.0
                let dx = event.scrollingDeltaX * factor
                let dy = event.scrollingDeltaY * factor
                if dx.isFinite && dy.isFinite {
                    onScroll(CGSize(width: dx, height: dy))
                }
                return true
            default:
                return false
            }
        }
    }
}

// MARK: - Left Sidebar (Navigator, Presets, History, Metadata)

private struct LeftSidebarExpandButton: View {
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "sidebar.left")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundColor(.white.opacity(isHovered ? 0.96 : 0.78))
                .frame(width: 28, height: 26)
                .background(Color.black.opacity(isHovered ? 0.72 : 0.48))
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(Color.white.opacity(isHovered ? 0.24 : 0.12), lineWidth: 0.75)
                )
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovered = hovering
        }
        .help("展开左侧栏")
    }
}

private struct DevelopLeftSidebar: View {
    @ObservedObject var appState: AppState
    @ObservedObject var photo: PhotoItem

    @State private var navigatorExpanded = true
    @State private var presetsExpanded = true
    @State private var historyExpanded = true
    @State private var metadataExpanded = true
    @State private var isCollapseButtonHovered = false

    var body: some View {
        ScrollView {
            VStack(spacing: 1) {
                sidebarSection(
                    "Navigator",
                    isExpanded: $navigatorExpanded,
                    headerTrailing: {
                        Button {
                            withAnimation(.easeInOut(duration: 0.18)) {
                                appState.isDevelopLeftSidebarCollapsed = true
                            }
                        } label: {
                            Image(systemName: "sidebar.left")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundColor(isCollapseButtonHovered ? DevelopTheme.labelPrimary : DevelopTheme.labelSecondary)
                                .frame(width: 24, height: 20)
                                .background(isCollapseButtonHovered ? DevelopTheme.surfaceSlate : Color.clear)
                                .clipShape(RoundedRectangle(cornerRadius: 4))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .onHover { hovering in
                            isCollapseButtonHovered = hovering
                        }
                        .help("收起左侧栏")
                    }
                ) {
                    navigatorContent
                }

                sidebarSection("Presets", isExpanded: $presetsExpanded) {
                    PresetsListView(
                        activePresetID: appState.activePresetID,
                        presetIntensity: Binding(
                            get: { appState.presetIntensity },
                            set: { appState.updateActivePresetIntensity($0) }
                        ),
                        onIntensityEditingChanged: { editing in
                            appState.onPresetIntensityEditingChanged(editing)
                        },
                        onSmartEnhance: {
                            appState.applySmartEnhance()
                        },
                        onApply: { preset in
                            appState.applyPreset(preset)
                        }
                    )
                }

                sidebarSection("History", isExpanded: $historyExpanded) {
                    historyContent
                }

                sidebarSection("Metadata", isExpanded: $metadataExpanded) {
                    metadataContent
                }
            }
        }
        .background(DevelopTheme.panelBackground)
    }

    private func sidebarSection<Content: View>(
        _ title: String,
        isExpanded: Binding<Bool>,
        @ViewBuilder content: () -> Content
    ) -> some View {
        sidebarSection(title, isExpanded: isExpanded, headerTrailing: { EmptyView() }, content: content)
    }

    private func sidebarSection<Trailing: View, Content: View>(
        _ title: String,
        isExpanded: Binding<Bool>,
        @ViewBuilder headerTrailing: () -> Trailing,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        isExpanded.wrappedValue.toggle()
                    }
                } label: {
                    HStack {
                        Image(systemName: isExpanded.wrappedValue ? "chevron.down" : "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundColor(DevelopTheme.labelSecondary)
                            .frame(width: 12)
                        Text(title)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(DevelopTheme.labelPrimary)
                        Spacer()
                    }
                    .padding(.vertical, 8)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                headerTrailing()
            }
            .padding(.horizontal, 10)
            .background(DevelopTheme.sectionHeaderBackground)

            if isExpanded.wrappedValue {
                content()
                    .padding(10)
                    .background(DevelopTheme.panelBackground)
            }

            Divider().background(DevelopTheme.divider)
        }
    }

    private var navigatorContent: some View {
        VStack(spacing: 8) {
            NavigatorPreviewBox(
                appState: appState,
                photo: photo,
                zoomState: appState.zoomState
            )

            NavigatorZoomControls(
                zoomState: appState.zoomState,
                isCropToolActive: appState.isCropToolActive,
                onResetFit: { appState.resetZoom() },
                onSelect100: {
                    if !appState.isZoomedTo100 && !appState.isCropToolActive {
                        appState.zoomScale = appState.computed100PercentZoomScale()
                        appState.isZoomedTo100 = true
                    }
                }
            )
        }
    }

    private var historyContent: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(photo.history.enumerated().reversed()), id: \.element.id) { index, entry in
                let isCurrent = index == photo.historyIndex
                let isFuture = index > photo.historyIndex
                Button {
                    appState.jumpToHistory(index: index)
                } label: {
                    HStack {
                        Circle()
                            .fill(isCurrent ? DevelopTheme.accent : Color.clear)
                            .frame(width: 6, height: 6)
                        Text(entry.label)
                            .font(.system(size: 11, weight: isCurrent ? .semibold : .regular))
                            .foregroundColor(isFuture ? DevelopTheme.labelMuted : (isCurrent ? DevelopTheme.labelPrimary : DevelopTheme.labelSecondary))
                            .lineLimit(1)
                        Spacer()
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
                    .background(isCurrent ? DevelopTheme.surfaceSlate : Color.clear)
                    .cornerRadius(4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    @ViewBuilder
    private var metadataContent: some View {
        VStack(alignment: .leading, spacing: 5) {
            if let sceneInfo = appState.sceneAnalysisCache[photo.id] {
                HStack(alignment: .center, spacing: 5) {
                    Text("Scene")
                        .font(.system(size: 10))
                        .foregroundColor(Color(white: 0.55))
                        .frame(width: 72, alignment: .leading)
                    HStack(spacing: 4) {
                        HStack(spacing: 3) {
                            Image(systemName: sceneInfo.sceneTag.iconName)
                                .font(.system(size: 9, weight: .semibold))
                            Text(sceneInfo.sceneTag.label)
                                .font(.system(size: 9.5, weight: .semibold))
                        }
                        .foregroundColor(Color(white: 0.92))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.white.opacity(0.11))
                        .clipShape(Capsule())

                        ForEach(sceneInfo.opticalCues, id: \.self) { cue in
                            Text(cue)
                                .font(.system(size: 9, weight: .medium))
                                .foregroundColor(Color(white: 0.72))
                                .padding(.horizontal, 5.5)
                                .padding(.vertical, 2)
                                .background(Color.white.opacity(0.06))
                                .clipShape(Capsule())
                        }
                    }
                }
                .padding(.bottom, 2)
            }
            metadataRow("File", photo.filename)
            if let meta = photo.metadata {
                if let camera = meta.displayCameraName {
                    metadataRow("Camera", camera)
                }
                if let lens = meta.lensModel {
                    metadataRow("Lens", lens)
                }
                metadataRow("Dimensions", "\(meta.pixelWidth) × \(meta.pixelHeight)")
                if let iso = meta.iso {
                    metadataRow("ISO", "\(iso)")
                }
                if let fl = meta.focalLength {
                    metadataRow("Focal Length", String(format: "%.0f mm", fl))
                }
                if let f = meta.fNumber {
                    metadataRow("Aperture", String(format: "f/%.1f", f))
                }
                if let shutter = meta.shutterSpeedDescription {
                    metadataRow("Shutter", "\(shutter) s")
                }
                if let date = meta.captureDate {
                    metadataRow("Captured", date.formatted(date: .abbreviated, time: .shortened))
                }
            }
            if let mode = photo.source?.mode {
                let label = switch mode {
                case .nativeRAW: "Native RAW"
                case .embeddedPreview: "Embedded Preview"
                case .bitmap: "Bitmap"
                }
                metadataRow("Decode", label)
            }
        }
    }

    private func metadataRow(_ label: String, _ value: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Text(label)
                .font(.system(size: 10))
                .foregroundColor(Color(white: 0.55))
                .frame(width: 72, alignment: .leading)
            Text(value)
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(Color(white: 0.85))
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct NavigatorPreviewBox: View {
    @ObservedObject var appState: AppState
    @ObservedObject var photo: PhotoItem
    @ObservedObject var zoomState: ZoomController

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color(white: 0.1)

                if let preview = appState.navigatorPreviewImage ?? photo.thumbnail {
                    let previewSize = CGSize(width: CGFloat(preview.width), height: CGFloat(preview.height))
                    let canvasImgSize = (appState.renderedImageSize.width > 0 && appState.renderedImageSize.height > 0)
                        ? appState.renderedImageSize
                        : previewSize
                    let thumbRect = developFittedRect(imageSize: previewSize, in: geo.size, padding: 2)

                    Image(decorative: preview, scale: 1.0, orientation: .up)
                        .resizable()
                        .frame(width: thumbRect.width, height: thumbRect.height)
                        .position(x: thumbRect.midX, y: thumbRect.midY)

                    let canvasSize = appState.canvasPointSize
                    let canvasFitted = developFittedRect(
                        imageSize: canvasImgSize,
                        in: canvasSize,
                        padding: appState.isFullscreenPreview ? 8 : 20
                    ).size

                    if !appState.isCropToolActive,
                       let vr = ViewportCropMath.visibleNormalizedRect(
                           fittedSize: canvasFitted,
                           canvasSize: canvasSize,
                           zoomScale: zoomState.zoomScale,
                           panOffset: zoomState.panOffset
                       ) {
                        let boxW = max(8, vr.width * thumbRect.width)
                        let boxH = max(8, vr.height * thumbRect.height)
                        let boxCenterX = thumbRect.minX + vr.midX * thumbRect.width
                        let boxCenterY = thumbRect.minY + vr.midY * thumbRect.height

                        Rectangle()
                            .fill(Color.white.opacity(0.18))
                            .overlay(
                                Rectangle()
                                    .stroke(Color.white.opacity(0.92), lineWidth: 1.5)
                            )
                            .frame(width: boxW, height: boxH)
                            .position(x: boxCenterX, y: boxCenterY)
                            .allowsHitTesting(false)
                    }
                } else {
                    Image(systemName: "photo")
                        .foregroundColor(Color(white: 0.4))
                }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard !appState.isCropToolActive,
                              zoomState.zoomScale > 1.01,
                              let preview = appState.navigatorPreviewImage ?? photo.thumbnail else { return }

                        let previewSize = CGSize(width: CGFloat(preview.width), height: CGFloat(preview.height))
                        let canvasImgSize = (appState.renderedImageSize.width > 0 && appState.renderedImageSize.height > 0)
                            ? appState.renderedImageSize
                            : previewSize
                        let thumbRect = developFittedRect(imageSize: previewSize, in: geo.size, padding: 2)
                        guard thumbRect.width > 1, thumbRect.height > 1 else { return }

                        let u = (value.location.x - thumbRect.minX) / thumbRect.width
                        let v = (value.location.y - thumbRect.minY) / thumbRect.height

                        let canvasSize = appState.canvasPointSize
                        let canvasFitted = developFittedRect(
                            imageSize: canvasImgSize,
                            in: canvasSize,
                            padding: appState.isFullscreenPreview ? 8 : 20
                        ).size
                        let rawPan = ViewportCropMath.panOffset(
                            forNormalizedCenter: CGPoint(x: u, y: v),
                            fittedSize: canvasFitted,
                            zoomScale: zoomState.zoomScale
                        )
                        let displaySize = CGSize(
                            width: canvasFitted.width * zoomState.zoomScale,
                            height: canvasFitted.height * zoomState.zoomScale
                        )
                        let clamped = developClampedPan(rawPan, displaySize: displaySize, canvasSize: canvasSize)
                        zoomState.panOffset = clamped
                        zoomState.dragStartPan = clamped
                    }
                    .onEnded { _ in
                        guard !appState.isCropToolActive, zoomState.zoomScale > 1.01 else { return }
                        appState.scheduleViewportPanRefine(delayMilliseconds: 60)
                    }
            )
        }
        .frame(height: 130)
        .cornerRadius(4)
    }
}
