import Foundation
import Metal

/// Shared Metal device and command queue singleton used by both `RawCore` (LibRaw UMA decode)
/// and `EditEngine` (`RenderContext`) so GPU textures share the same queue for automatic hazard tracking.
public final class RawMetalDeviceContext: @unchecked Sendable {
    public static let shared = RawMetalDeviceContext()

    public let device: MTLDevice?
    public let commandQueue: MTLCommandQueue?

    private init() {
        if let device = MTLCreateSystemDefaultDevice(),
           let queue = device.makeCommandQueue() {
            self.device = device
            self.commandQueue = queue
        } else {
            self.device = nil
            self.commandQueue = nil
        }
    }
}
