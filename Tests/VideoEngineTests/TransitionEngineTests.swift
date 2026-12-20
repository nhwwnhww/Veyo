import EditEngine
import Foundation
import Metal
import XCTest
@testable import VideoEngine

final class TransitionEngineTests: XCTestCase {
    func testBuiltInTransitionsRegistryCompleteAndValid() {
        let expectedIDs: Set<String> = [
            "blur_left",
            "blur_up",
            "stretch_left",
            "stretch_right",
            "zoom_out",
            "spin_cw",
            "cross_dissolve",
            "dip_to_black",
        ]
        let entries = BuiltInTransitionsLibrary.entries
        XCTAssertEqual(entries.count, 8)
        XCTAssertEqual(Set(entries.map(\.id)), expectedIDs)

        for entry in entries {
            XCTAssertEqual(entry.kind, .transition)
            XCTAssertGreaterThanOrEqual(entry.defaultDurationSec, TimelineTransition.minDurationSeconds)
            XCTAssertLessThanOrEqual(entry.defaultDurationSec, TimelineTransition.maxDurationSeconds)
            XCTAssertFalse(entry.parameters.isEmpty)
            for spec in entry.parameters {
                XCTAssertLessThanOrEqual(spec.minValue, spec.defaultValue)
                XCTAssertLessThanOrEqual(spec.defaultValue, spec.maxValue)
            }

            let made = BuiltInTransitionsLibrary.makeTransition(from: entry, source: .builtIn)
            XCTAssertEqual(made.effectID, entry.id)
            XCTAssertEqual(made.source, .builtIn)
            XCTAssertNil(made.cloudVersion)
            XCTAssertEqual(made.parameters.count, entry.parameters.count)
        }
    }

    func testEasingCurvesBoundariesAndMonotonicity() {
        for easing in TimelineTransitionEasing.allCases {
            XCTAssertEqual(easing.evaluate(0.0), 0.0, accuracy: 0.0001)
            XCTAssertEqual(easing.evaluate(1.0), 1.0, accuracy: 0.0001)
            XCTAssertEqual(easing.evaluate(-0.5), 0.0, accuracy: 0.0001)
            XCTAssertEqual(easing.evaluate(1.5), 1.0, accuracy: 0.0001)

            var prev = -0.001
            for step in 0...10 {
                let val = easing.evaluate(Double(step) / 10.0)
                XCTAssertGreaterThanOrEqual(val, prev - 0.0001)
                prev = val
            }
        }
    }

    func testMetalTransitionShaderCompilesAndExecutes() throws {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue() else {
            throw XCTSkip("No Metal device available in test environment.")
        }

        let library = try VideoShaderLibrary(device: device)
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float,
            width: 16,
            height: 16,
            mipmapped: false
        )
        desc.usage = [.shaderRead, .shaderWrite]
        desc.storageMode = .shared

        guard let texA = device.makeTexture(descriptor: desc),
              let texB = device.makeTexture(descriptor: desc),
              let outTex = device.makeTexture(descriptor: desc) else {
            XCTFail("Failed to create test .rgba16Float textures")
            return
        }

        for entry in BuiltInTransitionsLibrary.entries {
            let transition = BuiltInTransitionsLibrary.makeTransition(from: entry, source: .builtIn)
            var uniforms = VideoTransitionShaderSource.makeUniforms(
                for: transition,
                easedProgress: 0.5,
                width: 16,
                height: 16
            )
            guard let cb = queue.makeCommandBuffer(),
                  let encoder = cb.makeComputeCommandEncoder() else {
                XCTFail("Failed to allocate Metal command buffer/encoder")
                return
            }
            encoder.setComputePipelineState(library.transitionPipeline)
            encoder.setTexture(texA, index: 0)
            encoder.setTexture(texB, index: 1)
            encoder.setTexture(outTex, index: 2)
            encoder.setBytes(&uniforms, length: MemoryLayout<VideoTransitionShaderSource.TransitionUniforms>.stride, index: 0)
            encoder.dispatchThreads(
                MTLSize(width: 16, height: 16, depth: 1),
                threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1)
            )
            encoder.endEncoding()
            cb.commit()
            cb.waitUntilCompleted()
            XCTAssertNil(cb.error, "Shader failed for transition \(entry.id)")
        }
    }
}
