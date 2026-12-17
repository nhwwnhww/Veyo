import AppKit
import Combine
import EditEngine
import MetalKit
import SwiftUI
import VideoEngine

/// Zero-copy `MTKView` host attached directly to `VideoMetalRenderer` and driven by `VideoPlayerController`.
/// Binds Combine sinks directly to `playerController.$playbackRate` and `workspace.$activeOutputColorSpace`
/// so `MTKView.isPaused` updates instantaneously without SwiftUI diff lag, while locking the surface to
/// SDR linear Display P3 (`extendedLinearDisplayP3`) so GPU compositing and direct scanout stay identical.
struct VideoMetalViewportView: NSViewRepresentable {
    private enum Layout {
        static let fullscreenBackgroundGray: Float = 0.0
    }

    @ObservedObject var workspace: VideoWorkspaceState
    let isFullscreenPreview: Bool

    final class Coordinator: NSObject, MTKViewDelegate {
        weak var renderer: VideoMetalRenderer?
        weak var playerController: VideoPlayerController?
        weak var mtkView: MTKView?
        private var cancellables: Set<AnyCancellable> = []

        @MainActor
        func bind(workspace: VideoWorkspaceState, view: MTKView) {
            cancellables.removeAll()
            self.mtkView = view
            self.renderer = workspace.renderer
            self.playerController = workspace.playerController

            if let controller = workspace.playerController {
                view.isPaused = !controller.isPlaying
                controller.$playbackRate
                    .sink { [weak view] rate in
                        if Thread.isMainThread {
                            view?.isPaused = (rate == 0)
                        } else {
                            DispatchQueue.main.async { [weak view] in
                                view?.isPaused = (rate == 0)
                            }
                        }
                    }
                    .store(in: &cancellables)
            } else {
                view.isPaused = true
            }

            MetalSurfaceHost.updateColorSpace(
                view,
                colorSpace: MetalSurfaceHost.videoViewportColorSpace
            )

            // Drop the initial replay so mounting does not schedule a redundant render pass.
            workspace.$activeOutputColorSpace
                .dropFirst()
                .removeDuplicates()
                .sink { [weak self] _ in
                    if Thread.isMainThread {
                        self?.renderer?.renderCurrentFrame()
                    } else {
                        DispatchQueue.main.async { [weak self] in
                            self?.renderer?.renderCurrentFrame()
                        }
                    }
                }
                .store(in: &cancellables)
        }

        func detach(layer: CAMetalLayer?) {
            cancellables.removeAll()
            renderer?.detachMainLayerIfCurrent(layer)
            renderer = nil
            playerController = nil
            mtkView = nil
        }

        func handleDrawableSizeChange(_ size: CGSize, in view: MTKView) {
            guard size.width >= 1, size.height >= 1 else { return }
            if let metalLayer = view.layer as? CAMetalLayer, metalLayer.drawableSize != size {
                metalLayer.drawableSize = size
            }
            renderer?.updateMainDrawableSize(size)
            renderer?.renderCurrentFrame()
        }

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
            handleDrawableSizeChange(size, in: view)
        }

        func draw(in view: MTKView) {
            let now = CACurrentMediaTime()
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    playerController?.pullFrameForDisplay(hostTime: now)
                }
            } else {
                DispatchQueue.main.async { [weak playerController] in
                    MainActor.assumeIsolated {
                        playerController?.pullFrameForDisplay(hostTime: now)
                    }
                }
            }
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
            colorSpace: MetalSurfaceHost.videoViewportColorSpace,
            framebufferOnly: true,
            isPaused: true,
            autoResizeDrawable: false,
            contentsGravity: .resizeAspect,
            backgroundColor: CGColor(gray: 0, alpha: 1)
        )
        context.coordinator.bind(workspace: workspace, view: view)
        view.delegate = context.coordinator
        view.onDrawableSizeDidChange = { [weak coordinator = context.coordinator, weak view] size in
            guard let view else { return }
            coordinator?.handleDrawableSizeChange(size, in: view)
        }
        let initialSize = view.syncBackingDrawableSize()
        workspace.renderer?.attachMainLayer(
            view.layer as? CAMetalLayer,
            drawableSize: initialSize
        )
        workspace.renderer?.updateBackgroundGray(
            isFullscreenPreview ? Layout.fullscreenBackgroundGray : VideoMetalRenderer.defaultBackgroundGray
        )
        return view
    }

    func updateNSView(_ nsView: MTKView, context: Context) {
        workspace.ensureEngineInitialized()
        let syncedSize = (nsView as? NonInteractiveMTKView)?.syncBackingDrawableSize() ?? nsView.drawableSize
        if context.coordinator.renderer !== workspace.renderer ||
            context.coordinator.playerController !== workspace.playerController {
            context.coordinator.bind(workspace: workspace, view: nsView)
            workspace.renderer?.attachMainLayer(
                nsView.layer as? CAMetalLayer,
                drawableSize: syncedSize
            )
        } else if syncedSize.width >= 1, syncedSize.height >= 1 {
            workspace.renderer?.updateMainDrawableSize(syncedSize)
        }
        workspace.renderer?.updateBackgroundGray(
            isFullscreenPreview ? Layout.fullscreenBackgroundGray : VideoMetalRenderer.defaultBackgroundGray
        )
    }

    static func dismantleNSView(_ nsView: MTKView, coordinator: Coordinator) {
        nsView.isPaused = true
        nsView.delegate = nil
        (nsView as? NonInteractiveMTKView)?.onDrawableSizeDidChange = nil
        coordinator.detach(layer: nsView.layer as? CAMetalLayer)
    }
}
