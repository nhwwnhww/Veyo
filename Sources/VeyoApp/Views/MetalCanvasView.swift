import AppKit
import Combine
import CoreImage
import EditEngine
import Metal
import MetalKit
import SwiftUI

struct CanvasRenderSnapshot {
    var ciImage: CIImage?
    var rubylithMask: MaskLayer?
    var cropSettings: CropSettings = .none
    var maskBaseDirectory: URL?
    var showHighlightClipping: Bool = false
    var showShadowClipping: Bool = false
    var isCropToolActive: Bool = false
    var isInteractiveDrag: Bool = false
    var isViewportInteracting: Bool = false
    var contentRevision: UInt64 = 0
    var canvasPointSize: CGSize = .zero
    var backingScale: CGFloat = 2.0
    var padding: CGFloat = 20.0
    var zoomScale: CGFloat = 1.0
    var panOffset: CGSize = .zero
    var backgroundGray: Double = 0.08
}

/// On-demand, triple-buffered Metal renderer driven by `MTKView.setNeedsDisplay`.
/// Bakes post-filter graded output into `GradedCanvasCache` so pure pan/zoom viewport updates
/// composite from a `.private` `.rgba16Float` texture without re-evaluating Core Image filters.
final class MetalCanvasRenderer: NSObject, MTKViewDelegate {
    private var latestSnapshot = CanvasRenderSnapshot()
    private var drawablePixelSize: CGSize = .zero
    private var consecutiveDrawableNilCount: Int = 0
    private weak var mtkView: MTKView?

    private let frameGate = InFlightFrameGate(
        maxInFlightFrames: MetalSurfaceHost.defaultMaximumDrawableCount
    )
    private let gradedCache = GradedCanvasCache()
    private let quadBlit = CanvasQuadBlitPipeline(device: RenderContext.shared.metalDevice)
    private var cancellables: Set<AnyCancellable> = []

    func attach(to view: MTKView) {
        mtkView = view
        view.delegate = self
        drawablePixelSize = view.drawableSize
        consecutiveDrawableNilCount = 0
        requestDisplay()
    }

    func detach() {
        cancellables.removeAll()
        mtkView = nil
        gradedCache.invalidate()
        frameGate.resetPendingRedraw()
    }

    @MainActor
    func bind(frameBus: CanvasFrameBus, zoomState: ZoomController) {
        cancellables.removeAll()

        applyFrameBusState(frameBus.state)
        updateViewport(
            zoomScale: zoomState.zoomScale,
            panOffset: zoomState.panOffset,
            isInteracting: zoomState.isInteracting
        )

        frameBus.subject
            .sink { [weak self] busState in
                self?.applyFrameBusState(busState)
            }
            .store(in: &cancellables)

        zoomState.viewportSubject
            .sink { [weak self] viewport in
                self?.updateViewport(
                    zoomScale: viewport.zoomScale,
                    panOffset: viewport.panOffset,
                    isInteracting: viewport.isInteracting
                )
            }
            .store(in: &cancellables)
    }

    func applyFrameBusState(_ busState: CanvasFrameBus.State) {
        latestSnapshot.ciImage = busState.ciImage
        latestSnapshot.rubylithMask = busState.rubylithMask
        latestSnapshot.cropSettings = busState.cropSettings
        latestSnapshot.maskBaseDirectory = busState.maskBaseDirectory
        latestSnapshot.showHighlightClipping = busState.showHighlightClipping
        latestSnapshot.showShadowClipping = busState.showShadowClipping
        latestSnapshot.isCropToolActive = busState.isCropToolActive
        latestSnapshot.isInteractiveDrag = busState.isInteractiveDrag
        latestSnapshot.contentRevision = busState.contentRevision
        latestSnapshot.padding = busState.isFullscreenPreview ? 8.0 : 20.0
        latestSnapshot.backgroundGray = busState.isFullscreenPreview ? 0.0 : 0.08
        if busState.ciImage == nil {
            gradedCache.invalidate()
        }
        consecutiveDrawableNilCount = 0
        requestDisplay()
    }

    func updateLayout(
        canvasPointSize: CGSize,
        backingScale: CGFloat,
        isCropToolActive: Bool,
        isFullscreenPreview: Bool,
        drawableSize: CGSize,
        backgroundGrayOverride: Double? = nil
    ) {
        let clampedScale = max(1.0, backingScale)
        let padding: CGFloat = isFullscreenPreview ? 8.0 : 20.0
        let backgroundGray: Double = backgroundGrayOverride ?? (isFullscreenPreview ? 0.0 : 0.08)

        var changed = false
        if latestSnapshot.canvasPointSize != canvasPointSize {
            latestSnapshot.canvasPointSize = canvasPointSize
            changed = true
        }
        if latestSnapshot.backingScale != clampedScale {
            latestSnapshot.backingScale = clampedScale
            changed = true
        }
        if latestSnapshot.isCropToolActive != isCropToolActive {
            latestSnapshot.isCropToolActive = isCropToolActive
            changed = true
        }
        if latestSnapshot.padding != padding {
            latestSnapshot.padding = padding
            changed = true
        }
        if latestSnapshot.backgroundGray != backgroundGray {
            latestSnapshot.backgroundGray = backgroundGray
            changed = true
        }
        if drawableSize.width >= 1, drawableSize.height >= 1, drawablePixelSize != drawableSize {
            drawablePixelSize = drawableSize
            changed = true
        }
        if changed {
            consecutiveDrawableNilCount = 0
            requestDisplay()
        }
    }

    func updateDrawable(size: CGSize) {
        guard size.width >= 1, size.height >= 1 else { return }
        guard drawablePixelSize != size else { return }
        drawablePixelSize = size
        consecutiveDrawableNilCount = 0
        requestDisplay()
    }

    func updateViewport(zoomScale: CGFloat, panOffset: CGSize, isInteracting: Bool = false) {
        let changed = latestSnapshot.zoomScale != zoomScale
            || latestSnapshot.panOffset != panOffset
            || latestSnapshot.isViewportInteracting != isInteracting
        guard changed else {
            return
        }
        latestSnapshot.zoomScale = zoomScale
        latestSnapshot.panOffset = panOffset
        latestSnapshot.isViewportInteracting = isInteracting
        consecutiveDrawableNilCount = 0
        requestDisplay()
    }

    // MARK: - MTKViewDelegate

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        guard size.width >= 1, size.height >= 1 else { return }
        drawablePixelSize = size
        consecutiveDrawableNilCount = 0
        requestDisplay()
    }

    func draw(in view: MTKView) {
        let size = view.drawableSize
        guard size.width >= 1,
              size.height >= 1,
              let commandQueue = RenderContext.shared.displayCommandQueue else {
            return
        }

        guard frameGate.tryAcquire() else {
            return
        }

        autoreleasepool {
            guard let drawable = view.currentDrawable else {
                let shouldRedraw = frameGate.release()
                consecutiveDrawableNilCount += 1
                if shouldRedraw || consecutiveDrawableNilCount <= 2 {
                    DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(16)) { [weak self] in
                        self?.requestDisplay()
                    }
                }
                return
            }

            consecutiveDrawableNilCount = 0

            let dw = drawable.texture.width
            let dh = drawable.texture.height
            guard dw >= 1, dh >= 1,
                  let commandBuffer = commandQueue.makeCommandBuffer() else {
                if frameGate.release() {
                    DispatchQueue.main.async { [weak self] in
                        self?.requestDisplay()
                    }
                }
                return
            }

            // Fast Path: Direct Metal Textured-Quad Blit (< 0.3ms on M2 GPU) bypassing CoreImage/Lanczos on pan & zoom.
            let didDirectBlit = renderDirectMetalQuadIfPossible(
                snapshot: latestSnapshot,
                drawableWidth: dw,
                drawableHeight: dh,
                drawableTexture: drawable.texture,
                commandBuffer: commandBuffer
            )

            if !didDirectBlit {
                let drawableBounds = CGRect(x: 0, y: 0, width: dw, height: dh)
                let composed = composeImage(
                    snapshot: latestSnapshot,
                    drawableWidth: dw,
                    drawableHeight: dh,
                    commandBuffer: commandBuffer
                )

                let destination = CIRenderDestination(
                    width: dw,
                    height: dh,
                    pixelFormat: .rgba16Float,
                    commandBuffer: commandBuffer,
                    mtlTextureProvider: { drawable.texture }
                )
                destination.colorSpace = RenderContext.shared.displayColorSpace
                destination.alphaMode = .premultiplied
                destination.isFlipped = true

                let ciCtx = latestSnapshot.isInteractiveDrag
                    ? RenderContext.shared.interactiveDisplayCIContext
                    : RenderContext.shared.displayCIContext

                do {
                    _ = try ciCtx.startTask(
                        toRender: composed,
                        from: drawableBounds,
                        to: destination,
                        at: .zero
                    )
                } catch {
                    NSLog("Veyo: MetalCanvasRenderer startTask failed: %@", error.localizedDescription)
                    if frameGate.release() {
                        DispatchQueue.main.async { [weak self] in
                            self?.requestDisplay()
                        }
                    }
                    return
                }
            }

            let gate = frameGate
            commandBuffer.present(drawable)
            commandBuffer.addCompletedHandler { [weak self] _ in
                if gate.release() {
                    DispatchQueue.main.async { [weak self] in
                        self?.requestDisplay()
                    }
                }
            }
            commandBuffer.commit()
        }
    }

    // MARK: - On-Demand Display Trigger

    private func requestDisplay() {
        let schedule: () -> Void = { [weak self] in
            guard let view = self?.mtkView,
                  view.bounds.width >= 1,
                  view.bounds.height >= 1 else {
                return
            }
            view.setNeedsDisplay(view.bounds)
        }
        if Thread.isMainThread {
            schedule()
        } else {
            DispatchQueue.main.async(execute: schedule)
        }
    }

    private func renderDirectMetalQuadIfPossible(
        snapshot: CanvasRenderSnapshot,
        drawableWidth: Int,
        drawableHeight: Int,
        drawableTexture: MTLTexture,
        commandBuffer: MTLCommandBuffer
    ) -> Bool {
        guard !snapshot.isInteractiveDrag,
              quadBlit.isReady,
              var img = snapshot.ciImage,
              !img.extent.isEmpty,
              !img.extent.isInfinite else {
            return false
        }

        if img.extent.origin != .zero {
            img = img.transformed(
                by: CGAffineTransform(
                    translationX: -img.extent.origin.x,
                    y: -img.extent.origin.y
                )
            )
        }
        let imgSize = img.extent.size
        guard imgSize.width > 0, imgSize.height > 0 else { return false }

        let dw = CGFloat(drawableWidth)
        let dh = CGFloat(drawableHeight)
        let drawableBounds = CGRect(x: 0, y: 0, width: dw, height: dh)

        let canvasPts: CGSize = (snapshot.canvasPointSize.width > 1 && snapshot.canvasPointSize.height > 1)
            ? snapshot.canvasPointSize
            : CGSize(
                width: dw / max(1.0, snapshot.backingScale),
                height: dh / max(1.0, snapshot.backingScale)
            )
        let scaleX = dw / max(1.0, canvasPts.width)
        let scaleY = dh / max(1.0, canvasPts.height)
        let fitted = developFittedRect(imageSize: imgSize, in: canvasPts, padding: snapshot.padding)
        let effectiveScale: CGFloat = snapshot.isCropToolActive ? 1.0 : max(1.0, snapshot.zoomScale)
        let displayPts = CGSize(width: fitted.width * effectiveScale, height: fitted.height * effectiveScale)
        let activePan: CGSize = effectiveScale > 1.005
            ? developClampedPan(snapshot.panOffset, displaySize: displayPts, canvasSize: canvasPts)
            : .zero

        let displayW = displayPts.width * scaleX
        let displayH = displayPts.height * scaleY
        let sx = displayW / imgSize.width
        let sy = displayH / imgSize.height
        let cx = dw * 0.5 + activePan.width * scaleX
        let cy = dh * 0.5 - activePan.height * scaleY
        let tx = cx - displayW * 0.5
        let ty = cy - displayH * 0.5

        let transform = CGAffineTransform.identity
            .translatedBy(x: tx, y: ty)
            .scaledBy(x: sx, y: sy)

        let visibleImageRect: CGRect = (sx > 1e-6 && sy > 1e-6)
            ? drawableBounds.applying(transform.inverted())
            : img.extent

        let resolved = gradedCache.resolveDisplayTexture(
            contentKey: snapshot.contentRevision,
            fullSize: imgSize,
            visibleImageRect: visibleImageRect,
            allowCaching: true,
            isViewportInteracting: snapshot.isViewportInteracting,
            commandBuffer: commandBuffer
        ) {
            var graded = img
            if let rubylith = snapshot.rubylithMask {
                graded = MaskOverlayRenderer.applyRubylith(
                    to: graded,
                    mask: rubylith,
                    crop: snapshot.cropSettings,
                    baseDirectory: snapshot.maskBaseDirectory
                )
            }
            if snapshot.showHighlightClipping || snapshot.showShadowClipping {
                graded = ClippingOverlayRenderer.apply(
                    to: graded,
                    showHighlights: snapshot.showHighlightClipping,
                    showShadows: snapshot.showShadowClipping
                )
            }
            if graded.extent.origin != .zero {
                graded = graded.transformed(
                    by: CGAffineTransform(
                        translationX: -graded.extent.origin.x,
                        y: -graded.extent.origin.y
                    )
                )
            }
            return graded.cropped(to: CGRect(origin: .zero, size: imgSize))
        }
        guard let resolved else {
            return false
        }

        return quadBlit.encodeBlit(
            texture: resolved.texture,
            contentRectInPhoto: resolved.contentRectInPhoto,
            uvRect: resolved.uvRect,
            transform: transform,
            drawableWidth: drawableWidth,
            drawableHeight: drawableHeight,
            backgroundGray: snapshot.backgroundGray,
            drawableTexture: drawableTexture,
            commandBuffer: commandBuffer
        )
    }

    private func composeImage(
        snapshot: CanvasRenderSnapshot,
        drawableWidth: Int,
        drawableHeight: Int,
        commandBuffer: MTLCommandBuffer
    ) -> CIImage {
        let dw = CGFloat(drawableWidth)
        let dh = CGFloat(drawableHeight)
        let drawableBounds = CGRect(x: 0, y: 0, width: dw, height: dh)

        let bgColor = CIColor(
            red: snapshot.backgroundGray,
            green: snapshot.backgroundGray,
            blue: snapshot.backgroundGray,
            alpha: 1.0,
            colorSpace: RenderContext.shared.displayColorSpace
        ) ?? CIColor(
            red: snapshot.backgroundGray,
            green: snapshot.backgroundGray,
            blue: snapshot.backgroundGray,
            alpha: 1.0
        )
        let background = CIImage(color: bgColor).cropped(to: drawableBounds)

        guard var img = snapshot.ciImage,
              !img.extent.isEmpty,
              !img.extent.isInfinite else {
            return background
        }

        if img.extent.origin != .zero {
            img = img.transformed(
                by: CGAffineTransform(
                    translationX: -img.extent.origin.x,
                    y: -img.extent.origin.y
                )
            )
        }

        let imgSize = img.extent.size
        guard imgSize.width > 0, imgSize.height > 0 else {
            return background
        }

        let canvasPts: CGSize = (snapshot.canvasPointSize.width > 1 && snapshot.canvasPointSize.height > 1)
            ? snapshot.canvasPointSize
            : CGSize(
                width: dw / max(1.0, snapshot.backingScale),
                height: dh / max(1.0, snapshot.backingScale)
            )

        let scaleX = dw / max(1.0, canvasPts.width)
        let scaleY = dh / max(1.0, canvasPts.height)

        let fitted = developFittedRect(
            imageSize: imgSize,
            in: canvasPts,
            padding: snapshot.padding
        )
        let effectiveScale: CGFloat = snapshot.isCropToolActive
            ? 1.0
            : max(1.0, snapshot.zoomScale)
        let displayPts = CGSize(
            width: fitted.width * effectiveScale,
            height: fitted.height * effectiveScale
        )
        let activePan: CGSize = effectiveScale > 1.005
            ? developClampedPan(snapshot.panOffset, displaySize: displayPts, canvasSize: canvasPts)
            : .zero

        let displayW = displayPts.width * scaleX
        let displayH = displayPts.height * scaleY
        let sx = displayW / imgSize.width
        let sy = displayH / imgSize.height

        // CoreImage coordinate system is bottom-up (+Y up), whereas SwiftUI panOffset is top-down (+Y down).
        let cx = dw * 0.5 + activePan.width * scaleX
        let cy = dh * 0.5 - activePan.height * scaleY
        let tx = cx - displayW * 0.5
        let ty = cy - displayH * 0.5

        let transform = CGAffineTransform.identity
            .translatedBy(x: tx, y: ty)
            .scaledBy(x: sx, y: sy)

        let visibleImageRect: CGRect
        if sx > 1e-6, sy > 1e-6 {
            visibleImageRect = drawableBounds.applying(transform.inverted())
        } else {
            visibleImageRect = img.extent
        }

        let resolved = gradedCache.resolve(
            contentKey: snapshot.contentRevision,
            fullSize: imgSize,
            visibleImageRect: visibleImageRect,
            allowCaching: !snapshot.isInteractiveDrag,
            commandBuffer: commandBuffer
        ) {
            var graded = img
            if let rubylith = snapshot.rubylithMask {
                graded = MaskOverlayRenderer.applyRubylith(
                    to: graded,
                    mask: rubylith,
                    crop: snapshot.cropSettings,
                    baseDirectory: snapshot.maskBaseDirectory
                )
            }

            if snapshot.showHighlightClipping || snapshot.showShadowClipping {
                graded = ClippingOverlayRenderer.apply(
                    to: graded,
                    showHighlights: snapshot.showHighlightClipping,
                    showShadows: snapshot.showShadowClipping
                )
            }

            if graded.extent.origin != .zero {
                graded = graded.transformed(
                    by: CGAffineTransform(
                        translationX: -graded.extent.origin.x,
                        y: -graded.extent.origin.y
                    )
                )
            }
            return graded.cropped(to: CGRect(origin: .zero, size: imgSize))
        }

        return GradedCanvasCache.composite(
            resolved.image,
            photoExtent: CGRect(origin: .zero, size: imgSize),
            transform: transform,
            over: background,
            drawableBounds: drawableBounds
        )
    }
}

struct MetalDevelopCanvasView: NSViewRepresentable {
    let frameBus: CanvasFrameBus
    let zoomState: ZoomController
    let canvasPointSize: CGSize
    let isCropToolActive: Bool
    let isFullscreenPreview: Bool
    var backgroundGrayOverride: Double? = nil

    func makeCoordinator() -> MetalCanvasRenderer {
        MetalCanvasRenderer()
    }

    func makeNSView(context: Context) -> MTKView {
        let view = NonInteractiveMTKView(
            frame: CGRect(origin: .zero, size: canvasPointSize),
            device: RenderContext.shared.metalDevice
        )
        // Photo Mode renders CoreImage graphs via CIRenderDestination, requiring framebufferOnly: false.
        MetalSurfaceHost.configureHighPrecisionSurface(
            view,
            colorSpace: RenderContext.shared.displayColorSpace,
            pixelFormat: .rgba16Float,
            framebufferOnly: false,
            isPaused: true,
            enableSetNeedsDisplay: true
        )
        view.syncsLayerDrawableSizeImmediately = true
        let coordinator = context.coordinator
        view.onDrawableSizeDidChange = { [weak coordinator] size in
            coordinator?.updateDrawable(size: size)
        }
        view.syncBackingDrawableSize()

        coordinator.bind(frameBus: frameBus, zoomState: zoomState)
        coordinator.attach(to: view)
        let backingScale = view.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        coordinator.updateLayout(
            canvasPointSize: canvasPointSize,
            backingScale: backingScale,
            isCropToolActive: isCropToolActive,
            isFullscreenPreview: isFullscreenPreview,
            drawableSize: view.drawableSize,
            backgroundGrayOverride: backgroundGrayOverride
        )
        return view
    }

    func updateNSView(_ nsView: MTKView, context: Context) {
        let backingScale = nsView.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        context.coordinator.updateLayout(
            canvasPointSize: canvasPointSize,
            backingScale: backingScale,
            isCropToolActive: isCropToolActive,
            isFullscreenPreview: isFullscreenPreview,
            drawableSize: nsView.drawableSize,
            backgroundGrayOverride: backgroundGrayOverride
        )
    }

    static func dismantleNSView(_ nsView: MTKView, coordinator: MetalCanvasRenderer) {
        nsView.delegate = nil
        (nsView as? NonInteractiveMTKView)?.onDrawableSizeDidChange = nil
        coordinator.detach()
    }
}

/// Minimal hardware-bilinear Metal textured quad pipeline for zero-stutter pan/zoom presentation
/// of pre-baked `.rgba16Float` Display P3 canvas textures with zero Core Image overhead.
private final class CanvasQuadBlitPipeline {
    private struct QuadVertex {
        var position: SIMD2<Float>
        var texCoord: SIMD2<Float>
    }

    private let pipelineState: MTLRenderPipelineState?
    private let samplerState: MTLSamplerState?

    var isReady: Bool {
        pipelineState != nil && samplerState != nil
    }

    init(device: MTLDevice?) {
        guard let device else {
            self.pipelineState = nil
            self.samplerState = nil
            return
        }

        let source = """
        #include <metal_stdlib>
        using namespace metal;

        struct QuadVertex {
            float2 position;
            float2 texCoord;
        };

        struct VSOut {
            float4 position [[position]];
            float2 uv;
        };

        vertex VSOut canvasQuadVertex(
            const device QuadVertex* verts [[buffer(0)]],
            uint vid [[vertex_id]]
        ) {
            VSOut out;
            out.position = float4(verts[vid].position, 0.0, 1.0);
            out.uv = verts[vid].texCoord;
            return out;
        }

        fragment half4 canvasQuadFragment(
            VSOut in [[stage_in]],
            texture2d<half> tex [[texture(0)]],
            sampler s [[sampler(0)]]
        ) {
            return tex.sample(s, in.uv);
        }
        """

        do {
            let library = try device.makeLibrary(source: source, options: nil)
            let desc = MTLRenderPipelineDescriptor()
            desc.vertexFunction = library.makeFunction(name: "canvasQuadVertex")
            desc.fragmentFunction = library.makeFunction(name: "canvasQuadFragment")
            desc.colorAttachments[0].pixelFormat = .rgba16Float
            self.pipelineState = try device.makeRenderPipelineState(descriptor: desc)

            let samplerDesc = MTLSamplerDescriptor()
            samplerDesc.minFilter = .linear
            samplerDesc.magFilter = .linear
            samplerDesc.mipFilter = .notMipmapped
            samplerDesc.sAddressMode = .clampToEdge
            samplerDesc.tAddressMode = .clampToEdge
            self.samplerState = device.makeSamplerState(descriptor: samplerDesc)
        } catch {
            NSLog("Veyo: CanvasQuadBlitPipeline compile failed: %@", error.localizedDescription)
            self.pipelineState = nil
            self.samplerState = nil
        }
    }

    func encodeBlit(
        texture: MTLTexture,
        contentRectInPhoto: CGRect,
        uvRect: CGRect,
        transform: CGAffineTransform,
        drawableWidth: Int,
        drawableHeight: Int,
        backgroundGray: Double,
        drawableTexture: MTLTexture,
        commandBuffer: MTLCommandBuffer
    ) -> Bool {
        guard let pipelineState, let samplerState, drawableWidth > 0, drawableHeight > 0 else {
            return false
        }

        let screenRect = contentRectInPhoto.applying(transform)
        let dw = CGFloat(drawableWidth)
        let dh = CGFloat(drawableHeight)

        let ndcX0 = Float((screenRect.minX / dw) * 2.0 - 1.0)
        let ndcX1 = Float((screenRect.maxX / dw) * 2.0 - 1.0)
        let ndcY0 = Float((screenRect.minY / dh) * 2.0 - 1.0)
        let ndcY1 = Float((screenRect.maxY / dh) * 2.0 - 1.0)

        let u0 = Float(uvRect.minX)
        let u1 = Float(uvRect.maxX)
        let v0 = Float(uvRect.minY)
        let v1 = Float(uvRect.maxY)

        var vertices: [QuadVertex] = [
            QuadVertex(position: SIMD2<Float>(ndcX0, ndcY0), texCoord: SIMD2<Float>(u0, v0)),
            QuadVertex(position: SIMD2<Float>(ndcX1, ndcY0), texCoord: SIMD2<Float>(u1, v0)),
            QuadVertex(position: SIMD2<Float>(ndcX0, ndcY1), texCoord: SIMD2<Float>(u0, v1)),
            QuadVertex(position: SIMD2<Float>(ndcX1, ndcY1), texCoord: SIMD2<Float>(u1, v1)),
        ]

        let rpd = MTLRenderPassDescriptor()
        rpd.colorAttachments[0].texture = drawableTexture
        rpd.colorAttachments[0].loadAction = .clear
        rpd.colorAttachments[0].storeAction = .store
        rpd.colorAttachments[0].clearColor = MTLClearColor(
            red: backgroundGray,
            green: backgroundGray,
            blue: backgroundGray,
            alpha: 1.0
        )

        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: rpd) else {
            return false
        }
        encoder.setViewport(MTLViewport(
            originX: 0,
            originY: 0,
            width: Double(drawableWidth),
            height: Double(drawableHeight),
            znear: 0,
            zfar: 1
        ))
        encoder.setRenderPipelineState(pipelineState)
        encoder.setVertexBytes(&vertices, length: MemoryLayout<QuadVertex>.stride * vertices.count, index: 0)
        encoder.setFragmentTexture(texture, index: 0)
        encoder.setFragmentSamplerState(samplerState, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        encoder.endEncoding()
        return true
    }
}
