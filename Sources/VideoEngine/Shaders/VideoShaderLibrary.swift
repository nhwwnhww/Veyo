import Foundation
import Metal
import os

/// Thread-safe runtime compiler and pipeline state cache for `VideoEngine` Metal shaders.
/// Avoids relying on Xcode `.metallib` build phases so `swift build` and `swift test` work identically.
public final class VideoShaderLibrary: @unchecked Sendable {
    public let device: MTLDevice
    public let gradingPipeline: MTLComputePipelineState
    public let displayPipeline: MTLRenderPipelineState
    public let waveformAccumulatePipeline: MTLComputePipelineState
    public let waveformAccumulateFallbackPipeline: MTLComputePipelineState
    public let waveformDisplayPipeline: MTLRenderPipelineState
    public let vectorscopeAccumulatePipeline: MTLComputePipelineState
    public let vectorscopeDisplayPipeline: MTLRenderPipelineState
    public let transitionPipeline: MTLComputePipelineState

    private static let cacheLock = OSAllocatedUnfairLock<[UInt64: VideoShaderLibrary]>(initialState: [:])

    public static func shared(for device: MTLDevice) throws -> VideoShaderLibrary {
        let registryID = device.registryID
        if let cached = cacheLock.withLock({ $0[registryID] }) {
            return cached
        }
        let created = try VideoShaderLibrary(device: device)
        return cacheLock.withLock { cache in
            if let existing = cache[registryID] {
                return existing
            }
            cache[registryID] = created
            return created
        }
    }

    public init(device: MTLDevice, displayPixelFormat: MTLPixelFormat = .rgba16Float) throws {
        self.device = device
        let options = MTLCompileOptions()
        if #available(macOS 15.0, *) {
            options.mathMode = .safe
            options.mathFloatingPointFunctions = .precise
        }

        let gradingLib: MTLLibrary
        do {
            gradingLib = try device.makeLibrary(source: VideoGradingShaderSource.source, options: options)
        } catch {
            throw VideoEngineError.shaderCompilationFailed(error.localizedDescription)
        }

        let waveformLib: MTLLibrary
        do {
            waveformLib = try device.makeLibrary(source: VideoWaveformShaderSource.source, options: options)
        } catch {
            throw VideoEngineError.shaderCompilationFailed(error.localizedDescription)
        }

        let transitionLib: MTLLibrary
        do {
            transitionLib = try device.makeLibrary(source: VideoTransitionShaderSource.source, options: options)
        } catch {
            throw VideoEngineError.shaderCompilationFailed(error.localizedDescription)
        }

        guard let gradeFn = gradingLib.makeFunction(name: VideoGradingShaderSource.gradeKernelName),
              let displayVert = gradingLib.makeFunction(name: VideoGradingShaderSource.displayVertexName),
              let displayFrag = gradingLib.makeFunction(name: VideoGradingShaderSource.displayFragmentName),
              let waveAccumFn = waveformLib.makeFunction(name: VideoWaveformShaderSource.accumulateKernelName),
              let waveFallbackFn = waveformLib.makeFunction(name: VideoWaveformShaderSource.accumulateFallbackKernelName),
              let vectorAccumFn = waveformLib.makeFunction(name: VideoWaveformShaderSource.vectorscopeAccumulateKernelName),
              let waveVert = waveformLib.makeFunction(name: VideoWaveformShaderSource.displayVertexName),
              let waveFrag = waveformLib.makeFunction(name: VideoWaveformShaderSource.displayFragmentName),
              let vectorFrag = waveformLib.makeFunction(name: VideoWaveformShaderSource.vectorscopeDisplayFragmentName),
              let transitionFn = transitionLib.makeFunction(name: VideoTransitionShaderSource.kernelName) else {
            throw VideoEngineError.pipelineCreationFailed("Missing shader entry point function.")
        }

        do {
            self.gradingPipeline = try device.makeComputePipelineState(function: gradeFn)
            self.waveformAccumulatePipeline = try device.makeComputePipelineState(function: waveAccumFn)
            self.waveformAccumulateFallbackPipeline = try device.makeComputePipelineState(function: waveFallbackFn)
            self.vectorscopeAccumulatePipeline = try device.makeComputePipelineState(function: vectorAccumFn)
            self.transitionPipeline = try device.makeComputePipelineState(function: transitionFn)

            let displayDesc = MTLRenderPipelineDescriptor()
            displayDesc.vertexFunction = displayVert
            displayDesc.fragmentFunction = displayFrag
            displayDesc.colorAttachments[0].pixelFormat = displayPixelFormat
            self.displayPipeline = try device.makeRenderPipelineState(descriptor: displayDesc)

            let waveDesc = MTLRenderPipelineDescriptor()
            waveDesc.vertexFunction = waveVert
            waveDesc.fragmentFunction = waveFrag
            waveDesc.colorAttachments[0].pixelFormat = displayPixelFormat
            self.waveformDisplayPipeline = try device.makeRenderPipelineState(descriptor: waveDesc)

            let vectorDesc = MTLRenderPipelineDescriptor()
            vectorDesc.vertexFunction = waveVert
            vectorDesc.fragmentFunction = vectorFrag
            vectorDesc.colorAttachments[0].pixelFormat = displayPixelFormat
            self.vectorscopeDisplayPipeline = try device.makeRenderPipelineState(descriptor: vectorDesc)
        } catch {
            throw VideoEngineError.pipelineCreationFailed(error.localizedDescription)
        }
    }
}
