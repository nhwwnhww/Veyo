import Foundation
import XCTest
@testable import EditEngine

final class LANSyncV3Tests: XCTestCase {
    func testVSPv3FrameRoundTripHelloAckPingPongErrorCodeAndMediaChunk() throws {
        let projectID = UUID()
        let albumSyncID = UUID()
        let reqID = UUID().uuidString
        let sessID = UUID().uuidString

        // 1. helloAck wire keys & Big-Endian length prefix
        let helloAck = LANSyncFrameHeader(
            version: 3,
            kind: .helloAck,
            deviceID: "mac-1",
            deviceName: "MacBook Pro",
            platform: .macOS,
            projects: [],
            requestID: reqID,
            sessionID: sessID,
            minVersion: 2,
            maxVersion: 3,
            heartbeatMs: 5000,
            capabilities: VeyoLANSyncConstants.v3Capabilities
        )
        let ackFrame = try LANSyncFramer.encodeFrame(header: helloAck)
        let (decodedAck, ackPayload) = try LANSyncFramer.decodeFrame(from: ackFrame)
        XCTAssertTrue(ackPayload.isEmpty)
        XCTAssertEqual(decodedAck.kind, .helloAck)
        XCTAssertEqual(decodedAck.version, 3)
        XCTAssertEqual(decodedAck.minVersion, 2)
        XCTAssertEqual(decodedAck.maxVersion, 3)
        XCTAssertEqual(decodedAck.heartbeatMs, 5000)
        XCTAssertEqual(decodedAck.requestID, reqID)
        XCTAssertEqual(decodedAck.sessionID, sessID)
        XCTAssertEqual(decodedAck.capabilities, VeyoLANSyncConstants.v3Capabilities)

        // Verify raw JSON camelCase keys for Windows byte-level parity
        let headerLen = Int(ackFrame.withUnsafeBytes { UInt32(bigEndian: $0.loadUnaligned(as: UInt32.self)) })
        let jsonString = try XCTUnwrap(String(data: ackFrame.subdata(in: 4..<(4 + headerLen)), encoding: .utf8))
        XCTAssertTrue(jsonString.contains("\"kind\":\"helloAck\""))
        XCTAssertTrue(jsonString.contains("\"requestID\""))
        XCTAssertTrue(jsonString.contains("\"sessionID\""))
        XCTAssertTrue(jsonString.contains("\"minVersion\":2"))
        XCTAssertTrue(jsonString.contains("\"maxVersion\":3"))
        XCTAssertTrue(jsonString.contains("\"heartbeatMs\":5000"))

        // 2. ping / pong
        let ping = LANSyncFrameHeader(
            version: 3,
            kind: .ping,
            deviceID: "mac-1",
            deviceName: "MacBook Pro",
            platform: .macOS,
            requestID: reqID,
            sessionID: sessID
        )
        let (decodedPing, _) = try LANSyncFramer.decodeFrame(from: try LANSyncFramer.encodeFrame(header: ping))
        XCTAssertEqual(decodedPing.kind, .ping)
        XCTAssertEqual(decodedPing.requestID, reqID)
        XCTAssertEqual(decodedPing.sessionID, sessID)

        let pong = LANSyncFrameHeader(
            version: 3,
            kind: .pong,
            deviceID: "win-1",
            deviceName: "Studio PC",
            platform: .windows,
            requestID: reqID,
            sessionID: sessID
        )
        let (decodedPong, _) = try LANSyncFramer.decodeFrame(from: try LANSyncFramer.encodeFrame(header: pong))
        XCTAssertEqual(decodedPong.kind, .pong)
        XCTAssertEqual(decodedPong.requestID, reqID)
        XCTAssertEqual(decodedPong.sessionID, sessID)

        // 3. mediaChunk with binary payload + offset / totalBytes / chunkIndex / isFinalChunk
        let chunkBytes = Data((0..<1024).map { UInt8($0 & 0xFF) })
        let chunkHeader = LANSyncFrameHeader(
            version: 3,
            kind: .mediaChunk,
            deviceID: "win-1",
            deviceName: "Studio PC",
            platform: .windows,
            projectID: projectID,
            albumSyncID: albumSyncID,
            filename: "DSC01234.ARW",
            payloadByteCount: chunkBytes.count,
            requestID: reqID,
            sessionID: sessID,
            offset: 262_144,
            totalBytes: 263_168,
            chunkIndex: 1,
            isFinalChunk: true
        )
        let (decodedChunk, decodedPayload) = try LANSyncFramer.decodeFrame(
            from: try LANSyncFramer.encodeFrame(header: chunkHeader, payload: chunkBytes)
        )
        XCTAssertEqual(decodedChunk.kind, .mediaChunk)
        XCTAssertEqual(decodedChunk.projectID, projectID)
        XCTAssertEqual(decodedChunk.albumSyncID, albumSyncID)
        XCTAssertEqual(decodedChunk.offset, 262_144)
        XCTAssertEqual(decodedChunk.totalBytes, 263_168)
        XCTAssertEqual(decodedChunk.chunkIndex, 1)
        XCTAssertEqual(decodedChunk.isFinalChunk, true)
        XCTAssertEqual(decodedPayload, chunkBytes)

        // 4. Structured errorCode
        let errHeader = LANSyncFrameHeader(
            version: 3,
            kind: .error,
            deviceID: "mac-1",
            deviceName: "MacBook Pro",
            platform: .macOS,
            message: "未找到对应相册",
            requestID: reqID,
            sessionID: sessID,
            errorCode: LANSyncErrorCode.albumNotFound.rawValue
        )
        let (decodedErr, _) = try LANSyncFramer.decodeFrame(from: try LANSyncFramer.encodeFrame(header: errHeader))
        XCTAssertEqual(decodedErr.kind, .error)
        XCTAssertEqual(decodedErr.errorCode, "ALBUM_NOT_FOUND")
        XCTAssertEqual(decodedErr.requestID, reqID)
    }

    func testVSPv3HandshakeNegotiationAndV2BackwardsCompatibility() {
        let clientHello = LANSyncHandshakeNegotiator.makeClientHello(
            deviceID: "mac-1",
            deviceName: "MacBook Pro",
            platform: .macOS,
            projects: [],
            requestID: "req-1",
            sessionID: "sess-1"
        )
        // Iron rule: client hello always keeps version = 2 while advertising maxVersion = 3
        XCTAssertEqual(clientHello.version, 2)
        XCTAssertEqual(clientHello.minVersion, 2)
        XCTAssertEqual(clientHello.maxVersion, 3)
        XCTAssertEqual(clientHello.kind, .hello)

        let v3Outcome = LANSyncHandshakeNegotiator.makeServerHelloReply(
            for: clientHello,
            deviceID: "win-1",
            deviceName: "Studio PC",
            platform: .windows,
            projects: []
        )
        XCTAssertEqual(v3Outcome.negotiatedVersion, 3)
        XCTAssertEqual(v3Outcome.reply.kind, .helloAck)
        XCTAssertEqual(v3Outcome.reply.version, 3)
        XCTAssertEqual(v3Outcome.reply.requestID, "req-1")
        XCTAssertEqual(v3Outcome.reply.sessionID, "sess-1")
        XCTAssertEqual(v3Outcome.reply.heartbeatMs, 5000)

        let legacyV2Hello = LANSyncFrameHeader(
            version: 2,
            kind: .hello,
            deviceID: "old-ios",
            deviceName: "iPhone",
            platform: .iOS,
            projects: []
        )
        let v2Outcome = LANSyncHandshakeNegotiator.makeServerHelloReply(
            for: legacyV2Hello,
            deviceID: "mac-1",
            deviceName: "MacBook Pro",
            platform: .macOS,
            projects: []
        )
        XCTAssertEqual(v2Outcome.negotiatedVersion, 2)
        XCTAssertEqual(v2Outcome.reply.kind, .hello)
        XCTAssertEqual(v2Outcome.reply.version, 2)
    }

    func testVSPv3AlbumSyncIDDualKeyRouting() {
        struct MockAlbum: Equatable {
            let id: UUID
            let albumSyncID: UUID
            let name: String
        }

        let localProjectID = UUID()
        let remoteProjectID = UUID()
        let sharedSyncID = UUID()
        let otherAlbum = MockAlbum(id: UUID(), albumSyncID: UUID(), name: "Other")
        let targetAlbum = MockAlbum(id: localProjectID, albumSyncID: sharedSyncID, name: "Tasmania")
        let albums = [otherAlbum, targetAlbum]

        // 1. Direct projectID hit
        let byProjectID = LANSyncAlbumRouter.resolve(
            in: albums,
            projectID: localProjectID,
            albumSyncID: nil,
            idOf: { $0.id },
            albumSyncIDOf: { $0.albumSyncID },
            nameOf: { $0.name }
        )
        XCTAssertEqual(byProjectID, targetAlbum)

        // 2. Cross-platform different projectID, same albumSyncID -> MUST resolve
        let byAlbumSyncID = LANSyncAlbumRouter.resolve(
            in: albums,
            projectID: remoteProjectID,
            albumSyncID: sharedSyncID,
            idOf: { $0.id },
            albumSyncIDOf: { $0.albumSyncID },
            nameOf: { $0.name }
        )
        XCTAssertEqual(byAlbumSyncID, targetAlbum)

        // 3. Unknown IDs -> MUST return nil (no accidental name collision)
        let missing = LANSyncAlbumRouter.resolve(
            in: albums,
            projectID: UUID(),
            albumSyncID: UUID(),
            projectName: "Tasmania",
            idOf: { $0.id },
            albumSyncIDOf: { $0.albumSyncID },
            nameOf: { $0.name }
        )
        XCTAssertNil(missing)
    }

    func testVSPv3UDPBeaconWireFormat() throws {
        let beacon = LANSyncUDPBeacon(
            deviceID: "mac-studio",
            deviceName: "Mac Studio",
            platform: .macOS,
            port: 54321
        )
        XCTAssertTrue(beacon.isValid)
        let data = try LANSyncFramer.makeEncoder().encode(beacon)
        let json = try XCTUnwrap(String(data: data, encoding: .utf8))
        XCTAssertTrue(json.contains("\"magic\":\"veyo-beacon-v3\""))
        XCTAssertTrue(json.contains("\"platform\":\"macOS\""))
        XCTAssertTrue(json.contains("\"port\":54321"))
        XCTAssertTrue(json.contains("\"minVersion\":2"))
        XCTAssertTrue(json.contains("\"maxVersion\":3"))

        let decoded = try LANSyncFramer.makeDecoder().decode(LANSyncUDPBeacon.self, from: data)
        XCTAssertEqual(decoded, beacon)

        var invalidBeacon = beacon
        invalidBeacon.magic = "wrong"
        XCTAssertFalse(invalidBeacon.isValid)
    }

    func testVSPv3ChunkedDownloaderResumeAndZeroByteFile() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("vsp3-chunk-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // 1. Resume from existing .part file
        let targetURL = tempDir.appendingPathComponent("IMG_9999.DNG")
        let partURL = LANSyncChunkedDownloader.partFileURL(for: targetURL)
        let firstHalf = Data(repeating: 0xAA, count: 4096)
        let secondHalf = Data(repeating: 0x55, count: 2048)
        try firstHalf.write(to: partURL)

        let existingOffset = LANSyncChunkedDownloader.existingPartSize(for: targetURL)
        XCTAssertEqual(existingOffset, 4096)

        let resumeStream = AsyncThrowingStream<(LANSyncFrameHeader, Data), Error> { continuation in
            let header = LANSyncFrameHeader(
                version: 3,
                kind: .mediaChunk,
                deviceID: "win-1",
                deviceName: "Studio PC",
                platform: .windows,
                filename: "IMG_9999.DNG",
                payloadByteCount: secondHalf.count,
                requestID: "req-resume",
                offset: existingOffset,
                totalBytes: UInt64(firstHalf.count + secondHalf.count),
                chunkIndex: 0,
                isFinalChunk: true
            )
            continuation.yield((header, secondHalf))
            continuation.finish()
        }

        try await LANSyncChunkedDownloader.receiveToDisk(
            from: resumeStream,
            targetURL: targetURL,
            initialOffset: existingOffset
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: partURL.path))
        let assembled = try Data(contentsOf: targetURL)
        XCTAssertEqual(assembled, firstHalf + secondHalf)

        // 2. Zero-byte file still completes cleanly on single final chunk
        let emptyURL = tempDir.appendingPathComponent("EMPTY.TXT")
        let emptyStream = AsyncThrowingStream<(LANSyncFrameHeader, Data), Error> { continuation in
            let header = LANSyncFrameHeader(
                version: 3,
                kind: .mediaChunk,
                deviceID: "win-1",
                deviceName: "Studio PC",
                platform: .windows,
                filename: "EMPTY.TXT",
                payloadByteCount: 0,
                requestID: "req-empty",
                offset: 0,
                totalBytes: 0,
                chunkIndex: 0,
                isFinalChunk: true
            )
            continuation.yield((header, Data()))
            continuation.finish()
        }
        try await LANSyncChunkedDownloader.receiveToDisk(
            from: emptyStream,
            targetURL: emptyURL,
            initialOffset: 0
        )
        let emptyData = try Data(contentsOf: emptyURL)
        XCTAssertTrue(emptyData.isEmpty)
    }
}
