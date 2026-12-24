import CoreVideo
import Foundation

/// On-demand Laplacian/MAD video frame noise analyzer invoked only when the user taps
/// "AI 帧噪点评估" (never executed on the zero-copy Metal playback hot path).
public enum VideoNoiseAnalyzer {
    public static func analyze(
        pixelBuffer: CVPixelBuffer,
        isCoreMLReady: Bool = false
    ) -> VideoNoiseAnalysis? {
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        let planeCount = CVPixelBufferGetPlaneCount(pixelBuffer)
        let width = planeCount > 0 ? CVPixelBufferGetWidthOfPlane(pixelBuffer, 0) : CVPixelBufferGetWidth(pixelBuffer)
        let height = planeCount > 0 ? CVPixelBufferGetHeightOfPlane(pixelBuffer, 0) : CVPixelBufferGetHeight(pixelBuffer)
        let bytesPerRow = planeCount > 0 ? CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0) : CVPixelBufferGetBytesPerRow(pixelBuffer)
        let basePtr = planeCount > 0 ? CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0) : CVPixelBufferGetBaseAddress(pixelBuffer)
        guard width >= 16, height >= 16, let base = basePtr else { return nil }

        let format = CVPixelBufferGetPixelFormatType(pixelBuffer)
        let is16Bit = (format == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange ||
                       format == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange ||
                       format == kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange ||
                       format == kCVPixelFormatType_422YpCbCr10BiPlanarFullRange)
        let isBGRA = (planeCount == 0)

        let stepX = max(2, width / 96)
        let stepY = max(2, height / 64)
        var residuals: [Double] = []
        residuals.reserveCapacity(4096)

        func sampleLuma(_ x: Int, _ y: Int) -> Double {
            if isBGRA {
                let ptr = base.advanced(by: y * bytesPerRow + x * 4).assumingMemoryBound(to: UInt8.self)
                let b = Double(ptr[0]) / 255.0
                let g = Double(ptr[1]) / 255.0
                let r = Double(ptr[2]) / 255.0
                return 0.2126 * r + 0.7152 * g + 0.0722 * b
            } else if is16Bit {
                let ptr = base.advanced(by: y * bytesPerRow + x * 2).assumingMemoryBound(to: UInt16.self)
                return Double(ptr.pointee) / 65535.0
            } else {
                let ptr = base.advanced(by: y * bytesPerRow + x).assumingMemoryBound(to: UInt8.self)
                return Double(ptr.pointee) / 255.0
            }
        }

        var y = 2
        while y < height - 2 {
            var x = 2
            while x < width - 2 {
                let c = sampleLuma(x, y)
                let lap = abs(
                    4.0 * c
                    - sampleLuma(x - 1, y)
                    - sampleLuma(x + 1, y)
                    - sampleLuma(x, y - 1)
                    - sampleLuma(x, y + 1)
                )
                residuals.append(lap)
                x += stepX
            }
            y += stepY
        }

        guard !residuals.isEmpty else { return nil }
        residuals.sort()
        let mad = residuals[residuals.count / 2]
        let lumaScore = min(100.0, max(0.0, mad * 520.0))
        let chromaScore = min(100.0, max(0.0, lumaScore * 1.15))

        let severity: String
        if lumaScore < 18.0 {
            severity = "极低噪点"
        } else if lumaScore < 38.0 {
            severity = "轻度噪点"
        } else if lumaScore < 65.0 {
            severity = "中度噪点"
        } else {
            severity = "高感光噪点"
        }

        let recSpatial = min(85.0, max(15.0, lumaScore * 0.92))
        let recTemporal = min(80.0, max(20.0, lumaScore * 0.85 + 12.0))
        let recChroma = min(90.0, max(25.0, chromaScore * 0.95))
        let recDetail = min(85.0, max(45.0, 82.0 - lumaScore * 0.35))

        let recommended = VideoDenoiseSettings(
            isEnabled: true,
            strength: recSpatial.rounded(),
            temporalStrength: recTemporal.rounded(),
            chromaStrength: recChroma.rounded(),
            detailPreservation: recDetail.rounded(),
            engineMode: isCoreMLReady ? .coreML : .adaptiveGPU
        )
        return VideoNoiseAnalysis(
            lumaNoiseScore: lumaScore,
            chromaNoiseScore: chromaScore,
            severityLabel: severity,
            recommended: recommended
        )
    }
}
