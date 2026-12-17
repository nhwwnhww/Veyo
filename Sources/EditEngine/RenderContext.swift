import CoreGraphics
import CoreImage
import Foundation
import Metal
import RawCore

public final class RenderContext: @unchecked Sendable {
    public static let shared = RenderContext()

    public let metalDevice: MTLDevice?
    public let commandQueue: MTLCommandQueue?
    public let displayCommandQueue: MTLCommandQueue?
    public let workingColorSpace: CGColorSpace
    public let displayColorSpace: CGColorSpace
    public let ciContext: CIContext
    public let displayCIContext: CIContext
    public let interactiveDisplayCIContext: CIContext
    public let exportCIContext: CIContext
    public let histogramCIContext: CIContext

    private init() {
        let workingCS = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)
            ?? CGColorSpace(name: CGColorSpace.extendedLinearSRGB)
            ?? CGColorSpaceCreateDeviceRGB()
        let displayCS = CGColorSpace(name: CGColorSpace.displayP3)
            ?? CGColorSpaceCreateDeviceRGB()
        self.workingColorSpace = workingCS
        self.displayColorSpace = displayCS

        let interactiveOptions: [CIContextOption: Any] = [
            .workingColorSpace: workingCS,
            .workingFormat: CIFormat.RGBAh,
            .useSoftwareRenderer: false,
            .allowLowPower: false,
            .cacheIntermediates: true,
            .highQualityDownsample: true,
        ]
        let fastDisplayOptions: [CIContextOption: Any] = [
            .workingColorSpace: workingCS,
            .workingFormat: CIFormat.RGBAh,
            .useSoftwareRenderer: false,
            .allowLowPower: false,
            .cacheIntermediates: true,
            .highQualityDownsample: false,
        ]
        let transientOptions: [CIContextOption: Any] = [
            .workingColorSpace: workingCS,
            .workingFormat: CIFormat.RGBAh,
            .useSoftwareRenderer: false,
            .allowLowPower: false,
            .cacheIntermediates: false,
            .highQualityDownsample: true,
        ]

        if let device = RawMetalDeviceContext.shared.device,
           let queue = RawMetalDeviceContext.shared.commandQueue {
            // Share the single Metal command queue so EditPipeline's GPU RAW base textures
            // are strictly serialized before GradedCanvasCache / display blit reads them.
            let interactiveCtx = CIContext(mtlCommandQueue: queue, options: interactiveOptions)
            let fastDisplayCtx = CIContext(mtlCommandQueue: queue, options: fastDisplayOptions)
            let transientCtx = CIContext(mtlCommandQueue: queue, options: transientOptions)
            self.metalDevice = device
            self.commandQueue = queue
            self.displayCommandQueue = queue
            self.ciContext = interactiveCtx
            self.displayCIContext = interactiveCtx
            self.interactiveDisplayCIContext = fastDisplayCtx
            self.exportCIContext = transientCtx
            self.histogramCIContext = transientCtx

            DispatchQueue.global(qos: .utility).async {
                LensCorrectionProcessor.prewarm(device: device)
                RawImageSource.prewarmMetalPipelines(device: device)
                WideGamutToneProcessor.prewarm(device: device)
                AnalyticHSLProcessor.prewarm(device: device)
                PointColorProcessor.prewarm(device: device)
                ColorGradingProcessor.prewarm(device: device)
                DetailProcessor.prewarm(device: device)
            }
        } else {
            let interactiveCtx = CIContext(options: interactiveOptions)
            let fastDisplayCtx = CIContext(options: fastDisplayOptions)
            let transientCtx = CIContext(options: transientOptions)
            self.metalDevice = nil
            self.commandQueue = nil
            self.displayCommandQueue = nil
            self.ciContext = interactiveCtx
            self.displayCIContext = interactiveCtx
            self.interactiveDisplayCIContext = fastDisplayCtx
            self.exportCIContext = transientCtx
            self.histogramCIContext = transientCtx
        }
    }

    /// Bakes a `CIImage` once on GPU into a persistent `.rgba16Float` private `MTLTexture`
    /// and wraps it back into a zero-copy `CIImage` backed directly by that texture.
    public func bakeToMTLTexture(
        _ image: CIImage,
        colorSpace: CGColorSpace? = nil
    ) -> (texture: MTLTexture, image: CIImage)? {
        guard let device = metalDevice, let queue = commandQueue else {
            return nil
        }

        let rawExtent = image.extent
        guard !rawExtent.isEmpty, !rawExtent.isInfinite else {
            return nil
        }

        let normalized: CIImage
        if rawExtent.origin != .zero {
            normalized = image.transformed(
                by: CGAffineTransform(translationX: -rawExtent.origin.x, y: -rawExtent.origin.y)
            )
        } else {
            normalized = image
        }

        let width = Int(normalized.extent.width.rounded())
        let height = Int(normalized.extent.height.rounded())
        guard width > 0, height > 0 else {
            return nil
        }

        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float,
            width: width,
            height: height,
            mipmapped: false
        )
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .private

        guard let texture = device.makeTexture(descriptor: descriptor),
              let commandBuffer = queue.makeCommandBuffer() else {
            return nil
        }

        let cs = colorSpace ?? workingColorSpace
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        ciContext.render(
            normalized,
            to: texture,
            commandBuffer: commandBuffer,
            bounds: bounds,
            colorSpace: cs
        )
        commandBuffer.addCompletedHandler { cb in
            if cb.status == .error, let err = cb.error {
                NSLog("RawLab: bakeToMTLTexture command buffer error: %@", err.localizedDescription)
            }
        }
        commandBuffer.commit()

        guard commandBuffer.status != .error,
              let wrapped = CIImage(mtlTexture: texture, options: [.colorSpace: cs]) else {
            return nil
        }
        return (texture, wrapped)
    }

    public func makeCGImage(
        _ image: CIImage,
        colorSpace: CGColorSpace = CGColorSpace(name: CGColorSpace.displayP3)!
    ) -> CGImage? {
        let extent = image.extent
        guard !extent.isEmpty, !extent.isInfinite else {
            return nil
        }
        return makeCGImage(image, from: extent, colorSpace: colorSpace)
    }

    public func makeCGImage(
        _ image: CIImage,
        from rect: CGRect,
        colorSpace: CGColorSpace = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
    ) -> CGImage? {
        let target = rect.intersection(image.extent)
        guard !target.isNull, !target.isEmpty, !target.isInfinite else {
            return nil
        }
        return ciContext.createCGImage(
            image,
            from: target,
            format: .RGBA16,
            colorSpace: colorSpace
        )
    }
}
