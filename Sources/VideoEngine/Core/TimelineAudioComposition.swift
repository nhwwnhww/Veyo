import AVFoundation
import CoreMedia
import EditEngine
import Foundation

public struct TimelineAudioClipInput: Equatable, Sendable {
    public let clipID: UUID
    public let url: URL
    public let startTimeSeconds: Double
    public let trimStartSeconds: Double
    public let trimEndSeconds: Double
    public let volume: Float
    public let isMuted: Bool

    public var durationSeconds: Double {
        max(AudioClip.minimumDurationSeconds, trimEndSeconds - trimStartSeconds)
    }

    public init(
        clipID: UUID,
        url: URL,
        startTimeSeconds: Double,
        trimStartSeconds: Double,
        trimEndSeconds: Double,
        volume: Float = 1.0,
        isMuted: Bool = false
    ) {
        self.clipID = clipID
        self.url = url
        self.startTimeSeconds = startTimeSeconds
        self.trimStartSeconds = trimStartSeconds
        self.trimEndSeconds = trimEndSeconds
        self.volume = volume
        self.isMuted = isMuted
    }
}

public struct TimelineAudioTrackInput: Equatable, Sendable {
    public let trackID: UUID
    public let name: String
    public let isMuted: Bool
    public let clips: [TimelineAudioClipInput]

    public init(
        trackID: UUID,
        name: String,
        isMuted: Bool,
        clips: [TimelineAudioClipInput]
    ) {
        self.trackID = trackID
        self.name = name
        self.isMuted = isMuted
        self.clips = clips
    }
}

public struct BuiltMultiTrackAudio {
    public let tracks: [AVMutableCompositionTrack]
    public let audioMix: AVMutableAudioMix?
    public let maxAudioEndSeconds: Double

    public init(
        tracks: [AVMutableCompositionTrack],
        audioMix: AVMutableAudioMix?,
        maxAudioEndSeconds: Double
    ) {
        self.tracks = tracks
        self.audioMix = audioMix
        self.maxAudioEndSeconds = maxAudioEndSeconds
    }
}

/// Shared multi-track audio composition builder & PCM waveform extractor used identically
/// by `VideoPlayerController` (live preview) and `VideoTimelineExporter` (offline export).
public enum TimelineAudioCompositionBuilder {
    private static let timescale: CMTimeScale = 600
    private static let waveformSampleRate: Double = 8_000

    public static func appendExtraAudioTracks(
        a1Track: AVMutableCompositionTrack?,
        extraTracks: [TimelineAudioTrackInput],
        into composition: AVMutableComposition,
        maxDurationSeconds: Double? = nil,
        additionalA1Tracks: [AVMutableCompositionTrack] = [],
        initialMixParameters: [AVMutableAudioMixInputParameters] = []
    ) async -> BuiltMultiTrackAudio {
        var activeTracks: [AVMutableCompositionTrack] = []
        var mixParameters: [AVMutableAudioMixInputParameters] = initialMixParameters
        var maxAudioEnd: Double = 0

        for candidate in ([a1Track].compactMap { $0 } + additionalA1Tracks) {
            if !candidate.segments.isEmpty {
                activeTracks.append(candidate)
                let endSec = candidate.timeRange.end.seconds
                if endSec.isFinite {
                    maxAudioEnd = max(maxAudioEnd, endSec)
                }
            } else {
                composition.removeTrack(candidate)
            }
        }

        for trackInput in extraTracks where !trackInput.isMuted {
            let sortedClips = trackInput.clips
                .filter { !$0.isMuted }
                .sorted { lhs, rhs in
                    if lhs.startTimeSeconds != rhs.startTimeSeconds {
                        return lhs.startTimeSeconds < rhs.startTimeSeconds
                    }
                    return lhs.clipID.uuidString < rhs.clipID.uuidString
                }

            var lanes: [(track: AVMutableCompositionTrack, occupiedEnd: CMTime, params: AVMutableAudioMixInputParameters)] = []

            for clip in sortedClips {
                if Task.isCancelled { break }
                if let cap = maxDurationSeconds, clip.startTimeSeconds >= cap {
                    continue
                }

                let asset = AVURLAsset(url: clip.url)
                guard let audioTracks = try? await asset.loadTracks(withMediaType: .audio),
                      let srcAudio = audioTracks.first else {
                    continue
                }

                let rawDuration = (try? await asset.load(.duration)) ?? .zero
                let assetSeconds = (rawDuration.isValid && !rawDuration.isIndefinite && rawDuration.seconds.isFinite)
                    ? max(0, rawDuration.seconds)
                    : clip.trimEndSeconds
                guard assetSeconds >= AudioClip.minimumDurationSeconds else { continue }

                let clampedStart = min(
                    max(0, clip.trimStartSeconds),
                    max(0, assetSeconds - AudioClip.minimumDurationSeconds)
                )
                var clampedEnd = min(
                    max(clampedStart + AudioClip.minimumDurationSeconds, clip.trimEndSeconds),
                    assetSeconds
                )
                if let cap = maxDurationSeconds {
                    let available = cap - max(0, clip.startTimeSeconds)
                    if available < AudioClip.minimumDurationSeconds {
                        continue
                    }
                    clampedEnd = min(clampedEnd, clampedStart + available)
                }

                let clipDurationSec = clampedEnd - clampedStart
                guard clipDurationSec >= AudioClip.minimumDurationSeconds else { continue }

                let insertAt = CMTime(seconds: max(0, clip.startTimeSeconds), preferredTimescale: timescale)
                let sourceRange = CMTimeRange(
                    start: CMTime(seconds: clampedStart, preferredTimescale: timescale),
                    duration: CMTime(seconds: clipDurationSec, preferredTimescale: timescale)
                )
                let insertEnd = CMTimeAdd(insertAt, sourceRange.duration)

                // Allocate a non-overlapping lane if another clip on the same track ends after `insertAt`.
                let laneIndex: Int?
                if let existingIdx = lanes.firstIndex(where: { $0.occupiedEnd <= insertAt }) {
                    laneIndex = existingIdx
                } else if let compTrack = composition.addMutableTrack(
                    withMediaType: .audio,
                    preferredTrackID: kCMPersistentTrackID_Invalid
                ) {
                    let params = AVMutableAudioMixInputParameters(track: compTrack)
                    lanes.append((track: compTrack, occupiedEnd: .zero, params: params))
                    laneIndex = lanes.count - 1
                } else {
                    laneIndex = nil
                }

                guard let idx = laneIndex else { continue }
                do {
                    try lanes[idx].track.insertTimeRange(sourceRange, of: srcAudio, at: insertAt)
                    lanes[idx].params.setVolume(max(0, min(clip.volume, 2.0)), at: insertAt)
                    lanes[idx].occupiedEnd = max(lanes[idx].occupiedEnd, insertEnd)
                    if insertEnd.seconds.isFinite {
                        maxAudioEnd = max(maxAudioEnd, insertEnd.seconds)
                    }
                } catch {
                    continue
                }
            }

            for lane in lanes where !lane.track.segments.isEmpty {
                activeTracks.append(lane.track)
                mixParameters.append(lane.params)
            }
        }

        let audioMix: AVMutableAudioMix?
        if mixParameters.isEmpty {
            audioMix = nil
        } else {
            let mix = AVMutableAudioMix()
            mix.inputParameters = mixParameters
            audioMix = mix
        }

        return BuiltMultiTrackAudio(
            tracks: activeTracks,
            audioMix: audioMix,
            maxAudioEndSeconds: maxAudioEnd
        )
    }

    /// Reads 16-bit mono PCM samples off-thread and summarizes them into normalized `[0...1]` peak bars.
    public static func extractWaveformPeaks(from url: URL, binCount: Int = 64) async -> [Float] {
        let count = max(8, min(256, binCount))
        let asset = AVURLAsset(url: url)
        guard let audioTracks = try? await asset.loadTracks(withMediaType: .audio),
              let audioTrack = audioTracks.first,
              let reader = try? AVAssetReader(asset: asset) else {
            return []
        }

        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: waveformSampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        let output = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: settings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { return [] }
        reader.add(output)
        guard reader.startReading() else { return [] }

        var rawSamples: [Float] = []
        rawSamples.reserveCapacity(4096)
        let downsampleStep = 32
        var sampleCounter = 0

        while reader.status == .reading {
            if Task.isCancelled {
                reader.cancelReading()
                return []
            }
            guard let sampleBuffer = output.copyNextSampleBuffer() else { break }
            guard let blockBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { continue }
            var totalLength = 0
            var dataPointer: UnsafeMutablePointer<Int8>?
            let status = CMBlockBufferGetDataPointer(
                blockBuffer,
                atOffset: 0,
                lengthAtOffsetOut: nil,
                totalLengthOut: &totalLength,
                dataPointerOut: &dataPointer
            )
            guard status == kCMBlockBufferNoErr, let ptr = dataPointer, totalLength >= 2 else {
                continue
            }
            let sampleCount = totalLength / MemoryLayout<Int16>.stride
            ptr.withMemoryRebound(to: Int16.self, capacity: sampleCount) { int16Ptr in
                var windowPeak: Float = 0
                for idx in 0..<sampleCount {
                    let norm = abs(Float(Int16(littleEndian: int16Ptr[idx]))) / Float(Int16.max)
                    if norm > windowPeak {
                        windowPeak = norm
                    }
                    sampleCounter += 1
                    if sampleCounter >= downsampleStep {
                        rawSamples.append(windowPeak)
                        windowPeak = 0
                        sampleCounter = 0
                    }
                }
                if sampleCounter > 0 {
                    rawSamples.append(windowPeak)
                }
            }
        }

        guard !rawSamples.isEmpty else { return [] }
        var bins = [Float](repeating: 0, count: count)
        let bucketSize = max(1, rawSamples.count / count)
        var maxPeak: Float = 0.001

        for b in 0..<count {
            let start = b * rawSamples.count / count
            let end = min(rawSamples.count, max(start + bucketSize, (b + 1) * rawSamples.count / count))
            var peak: Float = 0
            if start < end {
                for i in start..<end where rawSamples[i] > peak {
                    peak = rawSamples[i]
                }
            }
            bins[b] = peak
            if peak > maxPeak {
                maxPeak = peak
            }
        }

        for b in 0..<count {
            bins[b] = min(1.0, max(0.08, bins[b] / maxPeak))
        }
        return bins
    }
}
