import CoreGraphics
import Foundation
import Metal
import XCTest
@testable import VideoEngine

final class TransitionPreviewRendererTests: XCTestCase {
    func testAllBuiltInTransitionsRenderPreviewImagesAtKeyProgresses() throws {
        guard MTLCreateSystemDefaultDevice() != nil else {
            throw XCTSkip("No Metal device available in test environment.")
        }

        let renderer = TransitionPreviewRenderer.shared
        renderer.clearPosterCache()
        let size = CGSize(width: 240, height: 135)
        let progresses: [Float] = [0.0, 0.5, 1.0]

        for entry in BuiltInTransitionsLibrary.entries {
            let params = BuiltInTransitionsLibrary.defaultParameters(for: entry)
            for progress in progresses {
                let image = renderer.renderPreviewImage(
                    effectID: entry.id,
                    parameters: params,
                    progress: progress,
                    size: size
                )
                XCTAssertNotNil(image, "Expected preview image for \(entry.id) at progress \(progress)")
                XCTAssertEqual(image?.width, 240)
                XCTAssertEqual(image?.height, 135)
            }

            let poster = renderer.posterImage(for: entry.id, parameters: params, size: size)
            XCTAssertNotNil(poster, "Expected cached poster image for \(entry.id)")
            XCTAssertEqual(poster?.width, 240)
            XCTAssertEqual(poster?.height, 135)
        }

        let sceneA = renderer.sceneAImage(size: size)
        XCTAssertNotNil(sceneA)
        XCTAssertEqual(sceneA?.width, 240)
        XCTAssertEqual(sceneA?.height, 135)

        // Confirm Scene A (cool night) and Scene B (warm sunset) are visually distinct.
        let frameA = try XCTUnwrap(renderer.renderPreviewImage(effectID: "cross_dissolve", progress: 0.0, size: size))
        let frameB = try XCTUnwrap(renderer.renderPreviewImage(effectID: "cross_dissolve", progress: 1.0, size: size))
        let dataA = try XCTUnwrap(frameA.dataProvider?.data as Data?)
        let dataB = try XCTUnwrap(frameB.dataProvider?.data as Data?)
        XCTAssertNotEqual(dataA, dataB, "Scene A and Scene B preview frames should differ")
    }

    func testCloudEffectCatalogEntryBackwardCompatibleDecodingWithoutPreviewFileName() throws {
        let legacyJSON = """
        {
            "id": "legacy_dissolve",
            "name": "旧版叠化",
            "category": "基础叠化",
            "kind": "transition",
            "version": "1.0.0",
            "minEngineVersion": "1.0.0",
            "sizeBytes": 1024,
            "summary": "Legacy catalog entry without previewFileName",
            "defaultDurationSec": 0.5,
            "parameters": []
        }
        """
        let legacyEntry = try JSONDecoder().decode(
            CloudEffectCatalogEntry.self,
            from: Data(legacyJSON.utf8)
        )
        XCTAssertEqual(legacyEntry.id, "legacy_dissolve")
        XCTAssertNil(legacyEntry.previewFileName)

        let modernJSON = """
        {
            "id": "whip_pan",
            "name": "高速甩镜",
            "category": "运镜动感",
            "kind": "transition",
            "version": "1.1.0",
            "minEngineVersion": "1.0.0",
            "sizeBytes": 2048,
            "previewFileName": "whip_pan_preview.mp4",
            "summary": "Entry with preview clip file name",
            "defaultDurationSec": 0.4,
            "parameters": []
        }
        """
        let modernEntry = try JSONDecoder().decode(
            CloudEffectCatalogEntry.self,
            from: Data(modernJSON.utf8)
        )
        XCTAssertEqual(modernEntry.previewFileName, "whip_pan_preview.mp4")
    }
}
