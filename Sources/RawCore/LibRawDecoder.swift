import Foundation
import CoreImage
import CoreGraphics
import CLibRaw
import Metal

private struct RGB16ConvertUniforms {
    var width: UInt32
    var height: UInt32
}

enum LibRawDecoder {
    private static let pipelineLock = NSLock()
    private static var pipelinesByDevice: [ObjectIdentifier: MTLComputePipelineState] = [:]

    static func prewarmMetalPipeline(device: MTLDevice? = RawMetalDeviceContext.shared.device) {
        guard let device else { return }
        _ = try? computePipeline(for: device)
    }
    struct ProbeResult: Sendable {
        let pixelWidth: Int
        let pixelHeight: Int
        let flip: Int
        let orientation: CGImagePropertyOrientation
        let cameraMake: String?
        let cameraModel: String?
        let lensModel: String?
        let iso: Int?
        let exposureTime: Double?
        let fNumber: Double?
        let focalLength: Double?
        let captureDate: Date?
        let wbHeadroomEV: Double
    }

    static func probe(url: URL) -> ProbeResult? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        guard let raw = libraw_init(0) else { return nil }
        defer { libraw_close(raw) }

        let openErr = url.path.withCString { cPath in
            libraw_open_file(raw, cPath)
        }
        guard openErr == LIBRAW_SUCCESS.rawValue else { return nil }

        let sizes = raw.pointee.sizes
        let flip = Int(sizes.flip)
        var width = Int(sizes.iwidth)
        var height = Int(sizes.iheight)
        if width <= 0 || height <= 0 {
            width = Int(sizes.width)
            height = Int(sizes.height)
        }
        guard width > 0, height > 0 else { return nil }

        let orientation = orientationFromLibRawFlip(flip)
        if flip == 5 || flip == 6 || flip == 4 || flip == 7 {
            swap(&width, &height)
        }

        let make = cString(from: raw.pointee.idata.make)
        let model = cString(from: raw.pointee.idata.model)
        let lens = cString(from: raw.pointee.lens.Lens)

        let other = raw.pointee.other
        let iso = other.iso_speed > 0 ? Int(other.iso_speed.rounded()) : nil
        let exposureTime = other.shutter > 0 ? Double(other.shutter) : nil
        let fNumber = other.aperture > 0 ? Double(other.aperture) : nil
        let focalLength = other.focal_len > 0 ? Double(other.focal_len) : nil
        let captureDate = other.timestamp > 0 ? Date(timeIntervalSince1970: TimeInterval(other.timestamp)) : nil

        let camMul = raw.pointee.color.cam_mul
        let g1 = camMul.1
        let g3 = camMul.3
        let greenMul: Float
        if g1 > 0 && g3 > 0 {
            greenMul = (g1 + g3) * 0.5
        } else {
            greenMul = max(g1, g3)
        }
        let maxMul = max(camMul.0, camMul.1, camMul.2, camMul.3)
        let wbHeadroomEV: Double
        if greenMul > 0 && maxMul > greenMul {
            wbHeadroomEV = min(2.0, max(0.0, log2(Double(maxMul / greenMul))))
        } else {
            wbHeadroomEV = 0.0
        }

        return ProbeResult(
            pixelWidth: width,
            pixelHeight: height,
            flip: flip,
            orientation: orientation,
            cameraMake: make,
            cameraModel: model,
            lensModel: lens,
            iso: iso,
            exposureTime: exposureTime,
            fNumber: fNumber,
            focalLength: focalLength,
            captureDate: captureDate,
            wbHeadroomEV: wbHeadroomEV
        )
    }

    static func decodeLinear16Bit(url: URL, halfSize: Bool) throws -> CIImage {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw RawDecodeError.fileNotFound
        }
        guard let raw = libraw_init(0) else {
            throw RawDecodeError.decodeFailed("libraw_init returned nil")
        }
        defer { libraw_close(raw) }

        let openErr = url.path.withCString { cPath in
            libraw_open_file(raw, cPath)
        }
        guard openErr == LIBRAW_SUCCESS.rawValue else {
            throw RawDecodeError.decodeFailed("libraw_open_file failed with code \(openErr)")
        }

        let unpackErr = libraw_unpack(raw)
        guard unpackErr == LIBRAW_SUCCESS.rawValue else {
            throw RawDecodeError.decodeFailed("libraw_unpack failed with code \(unpackErr)")
        }

        applyOpticalBlackCorrectionIfNeeded(raw)

        raw.pointee.params.output_bps = 16
        raw.pointee.params.gamm.0 = 1.0
        raw.pointee.params.gamm.1 = 1.0
        raw.pointee.params.no_auto_bright = 1
        raw.pointee.params.use_camera_wb = 1
        raw.pointee.params.use_auto_wb = 0
        raw.pointee.params.output_color = 4 // ProPhoto (ROMM RGB) primaries, linear with gamm=(1,1)
        raw.pointee.params.highlight = 2    // blend highlight recovery without magenta clipping
        raw.pointee.params.half_size = halfSize ? 1 : 0
        raw.pointee.params.user_flip = -1

        let processErr = libraw_dcraw_process(raw)
        guard processErr == LIBRAW_SUCCESS.rawValue else {
            throw RawDecodeError.decodeFailed("libraw_dcraw_process failed with code \(processErr)")
        }

        var memErr: Int32 = 0
        guard let memImage = libraw_dcraw_make_mem_image(raw, &memErr) else {
            throw RawDecodeError.decodeFailed("libraw_dcraw_make_mem_image failed with code \(memErr)")
        }
        defer { libraw_dcraw_clear_mem(memImage) }

        guard memImage.pointee.type == LIBRAW_IMAGE_BITMAP,
              memImage.pointee.colors == 3,
              memImage.pointee.bits == 16 else {
            throw RawDecodeError.decodeFailed(
                "Unexpected LibRaw image format: type=\(memImage.pointee.type.rawValue) colors=\(memImage.pointee.colors) bits=\(memImage.pointee.bits)"
            )
        }

        let width = Int(memImage.pointee.width)
        let height = Int(memImage.pointee.height)
        let pixelCount = width * height
        guard width > 0, height > 0, Int(memImage.pointee.data_size) >= pixelCount * 6 else {
            throw RawDecodeError.decodeFailed("Invalid LibRaw bitmap dimensions \(width)x\(height)")
        }

        guard let dataOffset = MemoryLayout<libraw_processed_image_t>.offset(of: \libraw_processed_image_t.data) else {
            throw RawDecodeError.decodeFailed("Missing data offset in libraw_processed_image_t")
        }

        let srcBase = UnsafeRawPointer(memImage).advanced(by: dataOffset)
        return try convertRGB16ToCIImage(
            rgb16Pointer: srcBase,
            width: width,
            height: height,
            useMetal: true
        ).image
    }

    internal static func convertRGB16ToCIImage(
        rgb16Pointer: UnsafeRawPointer,
        width: Int,
        height: Int,
        useMetal: Bool = true
    ) throws -> (image: CIImage, usedMetal: Bool, texture: MTLTexture?) {
        guard width > 0, height > 0 else {
            throw RawDecodeError.decodeFailed("Invalid LibRaw bitmap dimensions \(width)x\(height)")
        }

        let colorSpace = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)
            ?? CGColorSpace(name: CGColorSpace.extendedLinearSRGB)
            ?? CGColorSpaceCreateDeviceRGB()

        if useMetal,
           let device = RawMetalDeviceContext.shared.device,
           let queue = RawMetalDeviceContext.shared.commandQueue,
           let pipeline = try? computePipeline(for: device),
           let result = convertRGB16WithMetal(
               rgb16Pointer: rgb16Pointer,
               width: width,
               height: height,
               colorSpace: colorSpace,
               device: device,
               queue: queue,
               pipeline: pipeline
           ) {
            return (result.image, true, result.texture)
        }

        // CPU fallback matches the exact Bradford ProPhoto (D50) -> extendedLinearDisplayP3 (D65)
        // 3x3 linear matrix and stores unclamped Float16 RGBAh without sRGB [0, 1] clipping.
        let pixelCount = width * height
        var rgbaData = Data(count: pixelCount * 8)
        let inv65535: Float = 1.0 / 65535.0
        let oneF16 = Float16(1.0).bitPattern
        rgbaData.withUnsafeMutableBytes { dstRaw in
            guard let dstBase = dstRaw.baseAddress?.assumingMemoryBound(to: UInt16.self) else { return }
            let src = rgb16Pointer.bindMemory(to: UInt16.self, capacity: pixelCount * 3)
            var s = 0
            var d = 0
            for _ in 0..<pixelCount {
                let pr = Float(src[s]) * inv65535
                let pg = Float(src[s + 1]) * inv65535
                let pb = Float(src[s + 2]) * inv65535
                let r =  1.6323223 * pr - 0.3795972 * pg - 0.2527251 * pb
                let g = -0.1536825 * pr + 1.1666918 * pg - 0.0130093 * pb
                let b =  0.0103944 * pr - 0.0628262 * pg + 1.0524318 * pb
                dstBase[d] = Float16(r).bitPattern
                dstBase[d + 1] = Float16(g).bitPattern
                dstBase[d + 2] = Float16(b).bitPattern
                dstBase[d + 3] = oneF16
                s += 3
                d += 4
            }
        }

        var image = CIImage(
            bitmapData: rgbaData,
            bytesPerRow: width * 8,
            size: CGSize(width: width, height: height),
            format: .RGBAh,
            colorSpace: colorSpace
        )
        if image.extent.origin != .zero {
            image = image.transformed(
                by: CGAffineTransform(translationX: -image.extent.origin.x, y: -image.extent.origin.y)
            )
        }
        return (image, false, nil)
    }

    private static func convertRGB16WithMetal(
        rgb16Pointer: UnsafeRawPointer,
        width: Int,
        height: Int,
        colorSpace: CGColorSpace,
        device: MTLDevice,
        queue: MTLCommandQueue,
        pipeline: MTLComputePipelineState
    ) -> (image: CIImage, texture: MTLTexture)? {
        let byteCount = width * height * 3 * MemoryLayout<UInt16>.size
        guard let sharedBuffer = device.makeBuffer(
            bytes: rgb16Pointer,
            length: byteCount,
            options: .storageModeShared
        ) else {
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
              let commandBuffer = queue.makeCommandBuffer(),
              let encoder = commandBuffer.makeComputeCommandEncoder() else {
            return nil
        }

        var uniforms = RGB16ConvertUniforms(width: UInt32(width), height: UInt32(height))
        encoder.setComputePipelineState(pipeline)
        encoder.setBuffer(sharedBuffer, offset: 0, index: 0)
        encoder.setTexture(texture, index: 0)
        encoder.setBytes(&uniforms, length: MemoryLayout<RGB16ConvertUniforms>.stride, index: 1)

        let w = pipeline.threadExecutionWidth
        let h = max(1, pipeline.maxTotalThreadsPerThreadgroup / w)
        encoder.dispatchThreads(
            MTLSize(width: width, height: height, depth: 1),
            threadsPerThreadgroup: MTLSize(width: w, height: h, depth: 1)
        )
        encoder.endEncoding()

        commandBuffer.addCompletedHandler { [sharedBuffer] cb in
            _ = sharedBuffer
            if cb.status == .error, let err = cb.error {
                NSLog("RawLab: rgb16ToRGBA16Float command buffer error: %@", err.localizedDescription)
            }
        }
        commandBuffer.commit()

        guard commandBuffer.status != .error,
              var image = CIImage(mtlTexture: texture, options: [.colorSpace: colorSpace]) else {
            return nil
        }
        if image.extent.origin != .zero {
            image = image.transformed(
                by: CGAffineTransform(translationX: -image.extent.origin.x, y: -image.extent.origin.y)
            )
        }
        return (image, texture)
    }

    private static func computePipeline(for device: MTLDevice) throws -> MTLComputePipelineState {
        let key = ObjectIdentifier(device)
        pipelineLock.lock()
        if let cached = pipelinesByDevice[key] {
            pipelineLock.unlock()
            return cached
        }
        pipelineLock.unlock()

        let library = try device.makeLibrary(source: metalShaderSource, options: nil)
        guard let fn = library.makeFunction(name: "rgb16ToRGBA16Float") else {
            throw RawDecodeError.decodeFailed("Missing Metal function rgb16ToRGBA16Float")
        }
        let state = try device.makeComputePipelineState(function: fn)

        pipelineLock.lock()
        pipelinesByDevice[key] = state
        pipelineLock.unlock()
        return state
    }

    private static let metalShaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct RGB16ConvertUniforms {
        uint width;
        uint height;
    };

    kernel void rgb16ToRGBA16Float(
        device const ushort *src [[buffer(0)]],
        texture2d<half, access::write> dst [[texture(0)]],
        constant RGB16ConvertUniforms &u [[buffer(1)]],
        uint2 gid [[thread_position_in_grid]]
    ) {
        if (gid.x >= u.width || gid.y >= u.height) {
            return;
        }
        uint srcIdx = (gid.y * u.width + gid.x) * 3u;
        constexpr float inv65535 = 1.0f / 65535.0f;
        float3 pp = float3(
            float(src[srcIdx]) * inv65535,
            float(src[srcIdx + 1u]) * inv65535,
            float(src[srcIdx + 2u]) * inv65535
        );
        // Bradford-adapted linear ProPhoto RGB (D50) -> extendedLinearDisplayP3 (D65)
        // Row sums equal 1.0 so neutral grays remain invariant without color cast, and
        // negative / > 1.0 wide-gamut & highlight headroom values stay unclipped.
        float3 p3 = float3(
             1.6323223f * pp.r - 0.3795972f * pp.g - 0.2527251f * pp.b,
            -0.1536825f * pp.r + 1.1666918f * pp.g - 0.0130093f * pp.b,
             0.0103944f * pp.r - 0.0628262f * pp.g + 1.0524318f * pp.b
        );
        // LibRaw bitmap is top-down (row 0 = visual top); CIImage(mtlTexture:)
        // reads row 0 as Core Image y = 0 (visual bottom), so flip Y on write.
        dst.write(half4(half(p3.r), half(p3.g), half(p3.b), half(1.0h)), uint2(gid.x, u.height - 1u - gid.y));
    }
    """

    @discardableResult
    private static func applyOpticalBlackCorrectionIfNeeded(_ raw: UnsafeMutablePointer<libraw_data_t>) -> Double? {
        guard raw.pointee.color.black == 0,
              let rawImage = raw.pointee.rawdata.raw_image else {
            return nil
        }

        let rawW = Int(raw.pointee.sizes.raw_width)
        let rawH = Int(raw.pointee.sizes.raw_height)
        let leftMargin = Int(raw.pointee.sizes.left_margin)
        let topMargin = Int(raw.pointee.sizes.top_margin)
        guard let measuredBlack = measureOpticalBlack(
            rawImage: rawImage,
            rawWidth: rawW,
            rawHeight: rawH,
            leftMargin: leftMargin,
            topMargin: topMargin
        ),
        measuredBlack >= 64,
        measuredBlack < Double(raw.pointee.color.maximum) / 4.0 else {
            return nil
        }

        raw.pointee.params.user_black = Int32(measuredBlack.rounded())
        raw.pointee.params.user_cblack.0 = 0
        raw.pointee.params.user_cblack.1 = 0
        raw.pointee.params.user_cblack.2 = 0
        raw.pointee.params.user_cblack.3 = 0
        zeroColorCBlack(in: raw)
        return measuredBlack
    }

    private static func cblackPointer(in raw: UnsafeMutablePointer<libraw_data_t>) -> UnsafeMutablePointer<UInt32>? {
        guard let blackOffset = MemoryLayout<libraw_colordata_t>.offset(of: \libraw_colordata_t.black) else {
            return nil
        }
        let cblackBytes = Int(LIBRAW_CBLACK_SIZE) * MemoryLayout<UInt32>.size
        let cblackOffset = blackOffset - cblackBytes
        guard cblackOffset >= 0 else { return nil }
        return withUnsafeMutablePointer(to: &raw.pointee.color) { colorPtr in
            UnsafeMutableRawPointer(colorPtr)
                .advanced(by: cblackOffset)
                .assumingMemoryBound(to: UInt32.self)
        }
    }

    private static func zeroColorCBlack(in raw: UnsafeMutablePointer<libraw_data_t>) {
        guard let ptr = cblackPointer(in: raw) else { return }
        for i in 0..<4 {
            ptr[i] = 0
        }
    }

    static func inspectBlackLevelsAfterProcess(url: URL) -> (
        initialBlack: UInt32,
        initialCBlack: [UInt32],
        measuredBlack: Double?,
        userBlack: Int32,
        finalBlack: UInt32,
        finalCBlack: [UInt32]
    )? {
        guard FileManager.default.fileExists(atPath: url.path),
              let raw = libraw_init(0) else { return nil }
        defer { libraw_close(raw) }

        guard url.path.withCString({ libraw_open_file(raw, $0) }) == LIBRAW_SUCCESS.rawValue,
              libraw_unpack(raw) == LIBRAW_SUCCESS.rawValue else {
            return nil
        }

        let initialBlack = raw.pointee.color.black
        let initialCBlack: [UInt32] = cblackPointer(in: raw).map { ptr in (0..<4).map { ptr[$0] } } ?? []
        let measured = applyOpticalBlackCorrectionIfNeeded(raw)
        let userBlack = raw.pointee.params.user_black

        raw.pointee.params.output_bps = 16
        raw.pointee.params.gamm.0 = 1.0
        raw.pointee.params.gamm.1 = 1.0
        raw.pointee.params.no_auto_bright = 1
        raw.pointee.params.use_camera_wb = 1
        raw.pointee.params.use_auto_wb = 0
        raw.pointee.params.output_color = 4
        raw.pointee.params.highlight = 2
        raw.pointee.params.half_size = 1
        raw.pointee.params.user_flip = -1

        guard libraw_dcraw_process(raw) == LIBRAW_SUCCESS.rawValue else { return nil }
        let finalBlack = raw.pointee.color.black
        let finalCBlack: [UInt32] = cblackPointer(in: raw).map { ptr in (0..<4).map { ptr[$0] } } ?? []
        return (initialBlack, initialCBlack, measured, userBlack, finalBlack, finalCBlack)
    }

    private static func measureOpticalBlack(
        rawImage: UnsafePointer<UInt16>,
        rawWidth: Int,
        rawHeight: Int,
        leftMargin: Int,
        topMargin: Int
    ) -> Double? {
        guard rawWidth > 0, rawHeight > 0 else { return nil }

        let xRange: Range<Int>
        let yRange: Range<Int>
        if leftMargin > 32 {
            let xStart = 16
            let xEnd = min(rawWidth, leftMargin - 16)
            let yStart = max(0, topMargin)
            let yEnd = min(rawHeight, rawHeight - 16)
            guard xStart < xEnd, yStart < yEnd else { return nil }
            xRange = xStart..<xEnd
            yRange = yStart..<yEnd
        } else if topMargin > 16 {
            let yStart = 8
            let yEnd = min(rawHeight, topMargin - 8)
            let xStart = max(0, leftMargin)
            let xEnd = min(rawWidth, rawWidth - 16)
            guard xStart < xEnd, yStart < yEnd else { return nil }
            xRange = xStart..<xEnd
            yRange = yStart..<yEnd
        } else {
            return nil
        }

        var sum: UInt64 = 0
        var count: UInt64 = 0
        for y in yRange {
            let rowBase = y * rawWidth
            for x in xRange {
                sum += UInt64(rawImage[rowBase + x])
                count += 1
            }
        }
        guard count > 0 else { return nil }
        return Double(sum) / Double(count)
    }

    private static func orientationFromLibRawFlip(_ flip: Int) -> CGImagePropertyOrientation {
        switch flip {
        case 3: return .down
        case 5: return .left
        case 6: return .right
        case 4: return .leftMirrored
        case 7: return .rightMirrored
        default: return .up
        }
    }

    private static func cString<T>(from tuple: T) -> String? {
        withUnsafeBytes(of: tuple) { rawBuffer in
            let bytes = rawBuffer.prefix { $0 != 0 }
            guard !bytes.isEmpty else { return nil }
            let str = String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            return str.isEmpty ? nil : str
        }
    }
}
