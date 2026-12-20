import AVFoundation
import CoreMedia
import EditEngine
import Foundation

public struct TimelineCompositionSegmentInput: Sendable {
    public let clipID: UUID
    public let url: URL
    public let trimStartSeconds: Double
    public let trimEndSeconds: Double
    public let outgoingTransition: TimelineTransition?
    public let crop: VideoCropSettings
    public let hasAudio: Bool
    public let isAudioMuted: Bool

    public init(
        clipID: UUID,
        url: URL,
        trimStartSeconds: Double,
        trimEndSeconds: Double,
        outgoingTransition: TimelineTransition? = nil,
        crop: VideoCropSettings = .full,
        hasAudio: Bool = true,
        isAudioMuted: Bool = false
    ) {
        self.clipID = clipID
        self.url = url
        self.trimStartSeconds = trimStartSeconds
        self.trimEndSeconds = trimEndSeconds
        self.outgoingTransition = outgoingTransition
        self.crop = crop
        self.hasAudio = hasAudio
        self.isAudioMuted = isAudioMuted
    }
}

public struct BuiltTimelineComposition {
    public let composition: AVMutableComposition
    public let videoTracks: [AVMutableCompositionTrack]
    public let videoComposition: AVMutableVideoComposition?
    public let audioTracks: [AVMutableCompositionTrack]
    public let audioMix: AVAudioMix?
    public let orientations: [UUID: VideoDisplayOrientation]
    public let spans: [(clipID: UUID, start: Double, end: Double)]
    public let width: Int
    public let height: Int
    public let fps: Double
    public let totalVideoDuration: Double
    public let totalDuration: Double
    public let hasTransitions: Bool
}

/// Shared A/B alternating-lane `AVMutableComposition` builder used by both `VideoPlayerController`
/// (real-time preview) and `VideoTimelineExporter` (offline hardware export) so overlap durations,
/// Metal transitions, and audio crossfades match identically.
public enum VideoTimelineCompositionBuilder {
    private static let timescale: CMTimeScale = 600
    private static let defaultFPS: Double = 24.0

    public static func build(
        segments: [TimelineCompositionSegmentInput],
        extraAudioTracks: [TimelineAudioTrackInput],
        fallbackFPS: Double = 24.0,
        transitionSession: VideoTransitionRenderSession? = nil,
        bakeSingleClipGrading: Bool = false,
        maxAudioDurationSeconds: Double? = nil
    ) async throws -> BuiltTimelineComposition? {
        guard !segments.isEmpty else { return nil }

        let composition = AVMutableComposition()
        guard let v1TrackA = composition.addMutableTrack(
            withMediaType: .video,
            preferredTrackID: kCMPersistentTrackID_Invalid
        ) else {
            return nil
        }

        let v1TrackB: AVMutableCompositionTrack? = segments.count > 1
            ? composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
            : nil

        let needsAudio = segments.contains { $0.hasAudio && !$0.isAudioMuted }
        let a1TrackA: AVMutableCompositionTrack? = needsAudio
            ? composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
            : nil
        let a1TrackB: AVMutableCompositionTrack? = (needsAudio && segments.count > 1)
            ? composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
            : nil

        struct PlacedSegment {
            let input: TimelineCompositionSegmentInput
            let videoTrackID: CMPersistentTrackID
            let audioLaneIndex: Int
            let orientation: VideoDisplayOrientation
            let startCM: CMTime
            let durationCM: CMTime
            let endCM: CMTime
            let hasAudioInserted: Bool
            var incomingOverlapCM: CMTime = .zero
            var outgoingOverlapCM: CMTime = .zero
        }

        var placed: [PlacedSegment] = []
        var orientations: [UUID: VideoDisplayOrientation] = [:]
        var resolvedWidth = 1920
        var resolvedHeight = 1080
        var resolvedFPS = (fallbackFPS.isFinite && fallbackFPS > 0) ? fallbackFPS : defaultFPS
        var resolvedDims = false
        var hasTransitions = false

        for (index, segment) in segments.enumerated() {
            if Task.isCancelled { return nil }
            let asset = AVURLAsset(url: segment.url)
            guard let videoTracks = try? await asset.loadTracks(withMediaType: .video),
                  let srcVideo = videoTracks.first else {
                continue
            }

            let assetDuration = (try? await asset.load(.duration)) ?? .zero
            let assetSeconds = (assetDuration.isValid && !assetDuration.isIndefinite && assetDuration.seconds.isFinite)
                ? max(0, assetDuration.seconds)
                : segment.trimEndSeconds
            let naturalSize = (try? await srcVideo.load(.naturalSize)) ?? CGSize(width: 1920, height: 1080)
            let preferredTransform = (try? await srcVideo.load(.preferredTransform)) ?? .identity
            let nominalFPS = (try? await srcVideo.load(.nominalFrameRate)) ?? 0

            let orient = VideoDisplayOrientation(preferredTransform: preferredTransform)
            orientations[segment.clipID] = orient

            if !resolvedDims {
                let baseDims = orient.displayDimensions(
                    forWidth: max(2, Int(abs(naturalSize.width).rounded())),
                    height: max(2, Int(abs(naturalSize.height).rounded()))
                )
                let croppedDims = segment.crop.croppedDimensions(
                    sourceWidth: baseDims.width,
                    sourceHeight: baseDims.height
                )
                resolvedWidth = croppedDims.width
                resolvedHeight = croppedDims.height
                if nominalFPS > 0 && nominalFPS.isFinite {
                    resolvedFPS = Double(nominalFPS)
                }
                resolvedDims = true
            }

            let clampedStart = min(max(0, segment.trimStartSeconds), max(0, assetSeconds - TimelineClip.minimumDurationSeconds))
            let clampedEnd = min(
                max(clampedStart + TimelineClip.minimumDurationSeconds, segment.trimEndSeconds),
                max(clampedStart + TimelineClip.minimumDurationSeconds, assetSeconds)
            )
            let startTime = CMTime(seconds: clampedStart, preferredTimescale: timescale)
            let rangeDuration = CMTime(seconds: clampedEnd - clampedStart, preferredTimescale: timescale)
            let timeRange = CMTimeRange(start: startTime, duration: rangeDuration)

            let laneIndex = placed.count % 2
            let targetVideoTrack = (laneIndex == 0) ? v1TrackA : (v1TrackB ?? v1TrackA)
            let targetAudioTrack = (laneIndex == 0) ? a1TrackA : (a1TrackB ?? a1TrackA)

            var insertAt: CMTime = .zero
            var overlapCM: CMTime = .zero
            if !placed.isEmpty {
                let prevIndex = placed.count - 1
                let prevEndCM = placed[prevIndex].endCM
                if let transition = placed[prevIndex].input.outgoingTransition {
                    let prevDurSec = placed[prevIndex].durationCM.seconds
                    let currDurSec = rangeDuration.seconds
                    let maxOverlap = min(prevDurSec, currDurSec) * 0.45
                    let effDur = max(0, min(max(TimelineTransition.minDurationSeconds, transition.durationSeconds), maxOverlap))
                    if effDur >= TimelineTransition.minDurationSeconds * 0.5 {
                        overlapCM = CMTime(seconds: effDur, preferredTimescale: timescale)
                        insertAt = CMTimeSubtract(prevEndCM, overlapCM)
                        if insertAt < .zero {
                            insertAt = .zero
                            overlapCM = .zero
                        } else {
                            placed[prevIndex].outgoingOverlapCM = overlapCM
                            hasTransitions = true
                        }
                    } else {
                        insertAt = prevEndCM
                    }
                } else {
                    insertAt = prevEndCM
                }
            }

            do {
                try targetVideoTrack.insertTimeRange(timeRange, of: srcVideo, at: insertAt)
            } catch {
                if !placed.isEmpty && overlapCM > .zero {
                    placed[placed.count - 1].outgoingOverlapCM = .zero
                }
                continue
            }

            var audioInserted = false
            if let targetAudioTrack, segment.hasAudio && !segment.isAudioMuted,
               let audioTracks = try? await asset.loadTracks(withMediaType: .audio),
               let srcAudio = audioTracks.first {
                do {
                    try targetAudioTrack.insertTimeRange(timeRange, of: srcAudio, at: insertAt)
                    audioInserted = true
                } catch {
                    audioInserted = false
                }
            }

            // Use index in case last clip had outgoing transition in input
            _ = index

            var item = PlacedSegment(
                input: segment,
                videoTrackID: targetVideoTrack.trackID,
                audioLaneIndex: laneIndex,
                orientation: orient,
                startCM: insertAt,
                durationCM: rangeDuration,
                endCM: CMTimeAdd(insertAt, rangeDuration),
                hasAudioInserted: audioInserted
            )
            item.incomingOverlapCM = overlapCM
            placed.append(item)
        }

        guard !placed.isEmpty else { return nil }

        // Clean up unused B video track
        var activeVideoTracks: [AVMutableCompositionTrack] = [v1TrackA]
        if let v1TrackB {
            if !v1TrackB.segments.isEmpty {
                activeVideoTracks.append(v1TrackB)
            } else {
                composition.removeTrack(v1TrackB)
            }
        }

        // Build smooth A1 audio crossfade mix parameters on A/B lanes
        var initialMixParams: [AVMutableAudioMixInputParameters] = []
        let a1Lanes: [(lane: Int, track: AVMutableCompositionTrack)] = [
            (0, a1TrackA),
            (1, a1TrackB),
        ].compactMap { lane, track in
            guard let track, !track.segments.isEmpty else { return nil }
            return (lane, track)
        }

        if hasTransitions && !a1Lanes.isEmpty {
            for (lane, track) in a1Lanes {
                let params = AVMutableAudioMixInputParameters(track: track)
                for p in placed where p.audioLaneIndex == lane && p.hasAudioInserted {
                    if p.incomingOverlapCM > .zero {
                        let inRange = CMTimeRange(start: p.startCM, duration: p.incomingOverlapCM)
                        params.setVolumeRamp(fromStartVolume: 0.0, toEndVolume: 1.0, timeRange: inRange)
                    } else {
                        params.setVolume(1.0, at: p.startCM)
                    }
                    if p.outgoingOverlapCM > .zero {
                        let outStart = CMTimeSubtract(p.endCM, p.outgoingOverlapCM)
                        let outRange = CMTimeRange(start: outStart, duration: p.outgoingOverlapCM)
                        params.setVolumeRamp(fromStartVolume: 1.0, toEndVolume: 0.0, timeRange: outRange)
                    }
                }
                initialMixParams.append(params)
            }
        }

        let totalVideoCM = placed.map(\.endCM).max() ?? .zero
        let totalVideoSeconds = totalVideoCM.seconds.isFinite ? max(0, totalVideoCM.seconds) : 0

        let builtAudio = await TimelineAudioCompositionBuilder.appendExtraAudioTracks(
            a1Track: a1TrackA,
            extraTracks: extraAudioTracks,
            into: composition,
            maxDurationSeconds: maxAudioDurationSeconds,
            additionalA1Tracks: a1TrackB.map { [$0] } ?? [],
            initialMixParameters: initialMixParams
        )

        var videoComposition: AVMutableVideoComposition?
        if (hasTransitions || bakeSingleClipGrading), let session = transitionSession {
            var instructions: [AVVideoCompositionInstructionProtocol] = []

            for i in placed.indices {
                let current = placed[i]
                let bodyStart = CMTimeAdd(current.startCM, current.incomingOverlapCM)
                let bodyEnd = CMTimeSubtract(current.endCM, current.outgoingOverlapCM)
                if bodyEnd > bodyStart {
                    let bodyRange = CMTimeRange(start: bodyStart, duration: CMTimeSubtract(bodyEnd, bodyStart))
                    instructions.append(
                        VideoTransitionCompositionInstruction(
                            timeRange: bodyRange,
                            isTransition: false,
                            bakeSingleClipGrading: bakeSingleClipGrading,
                            fromTrackID: current.videoTrackID,
                            toTrackID: kCMPersistentTrackID_Invalid,
                            fromClipID: current.input.clipID,
                            toClipID: nil,
                            fromOrientation: current.orientation,
                            toOrientation: .upright,
                            fallbackTransition: nil,
                            session: session
                        )
                    )
                }

                if current.outgoingOverlapCM > .zero && i + 1 < placed.count {
                    let next = placed[i + 1]
                    let transStart = CMTimeSubtract(current.endCM, current.outgoingOverlapCM)
                    let transRange = CMTimeRange(start: transStart, duration: current.outgoingOverlapCM)
                    instructions.append(
                        VideoTransitionCompositionInstruction(
                            timeRange: transRange,
                            isTransition: true,
                            bakeSingleClipGrading: bakeSingleClipGrading,
                            fromTrackID: current.videoTrackID,
                            toTrackID: next.videoTrackID,
                            fromClipID: current.input.clipID,
                            toClipID: next.input.clipID,
                            fromOrientation: current.orientation,
                            toOrientation: next.orientation,
                            fallbackTransition: current.input.outgoingTransition,
                            session: session
                        )
                    )
                }
            }

            if !instructions.isEmpty {
                let vc = AVMutableVideoComposition()
                vc.customVideoCompositorClass = VideoTransitionCompositor.self
                vc.renderSize = CGSize(width: max(2, resolvedWidth), height: max(2, resolvedHeight))
                let frameDur = CMTime(seconds: 1.0 / max(1.0, resolvedFPS), preferredTimescale: timescale)
                vc.frameDuration = frameDur
                vc.instructions = instructions
                videoComposition = vc
            }
        }

        let spans = placed.map { p in
            (
                clipID: p.input.clipID,
                start: p.startCM.seconds.isFinite ? max(0, p.startCM.seconds) : 0,
                end: p.endCM.seconds.isFinite ? max(0, p.endCM.seconds) : 0
            )
        }
        let totalSeconds = max(totalVideoSeconds, builtAudio.maxAudioEndSeconds)

        return BuiltTimelineComposition(
            composition: composition,
            videoTracks: activeVideoTracks,
            videoComposition: videoComposition,
            audioTracks: builtAudio.tracks,
            audioMix: builtAudio.audioMix,
            orientations: orientations,
            spans: spans,
            width: resolvedWidth,
            height: resolvedHeight,
            fps: resolvedFPS,
            totalVideoDuration: totalVideoSeconds,
            totalDuration: totalSeconds,
            hasTransitions: hasTransitions
        )
    }
}
