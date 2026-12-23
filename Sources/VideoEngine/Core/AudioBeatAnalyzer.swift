import Accelerate
import AVFoundation
import EditEngine
import Foundation

/// Pure Apple-native offline audio analyzer (`AVAssetReader` + `Accelerate/vDSP` FFT).
/// Detects BPM, rhythmic beat grid, 4/4 downbeats, high-energy climax drops, and suggested entry points.
/// Aligned 1:1 with Veyo Mobile's `WorkspaceBeatAnalyzer`.
public enum AudioBeatAnalyzer {
    public static func analyze(url: URL) async -> WorkspaceAudioBeatAnalysis {
        await Task.detached(priority: .userInitiated) {
            let sampleRate: Double = 11025.0
            guard let samples = await readMonoFloatSamples(url: url, sampleRate: sampleRate), samples.count > 2048 else {
                return fallbackAnalysis(durationSeconds: 30)
            }

            let totalDuration = Double(samples.count) / sampleRate
            let frameSize = 512
            let hopSize = 256
            let hopSeconds = Double(hopSize) / sampleRate
            let frameCount = max(0, (samples.count - frameSize) / hopSize)
            guard frameCount > 16 else {
                return fallbackAnalysis(durationSeconds: totalDuration)
            }

            // Setup vDSP real FFT (length 512 -> log2n = 9)
            let log2n = vDSP_Length(9)
            guard let fftSetup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else {
                return fallbackAnalysis(durationSeconds: totalDuration)
            }
            defer { vDSP_destroy_fftsetup(fftSetup) }

            let halfN = frameSize / 2
            var hannWindow = [Float](repeating: 0, count: frameSize)
            vDSP_hann_window(&hannWindow, vDSP_Length(frameSize), Int32(vDSP_HANN_NORM))

            var windowed = [Float](repeating: 0, count: frameSize)
            var realPart = [Float](repeating: 0, count: halfN)
            var imagPart = [Float](repeating: 0, count: halfN)
            var magnitudes = [Float](repeating: 0, count: halfN)
            var prevMagnitudes = [Float](repeating: 0, count: halfN)

            // Low-band bin indices for kick/sub-bass (40Hz ... 185Hz at 11025Hz / 512 = 21.53 Hz/bin)
            let lowBinStart = 2
            let lowBinEnd = min(halfN - 1, 9)

            var onsetCurve = [Float](repeating: 0, count: frameCount)
            var rmsCurve = [Float](repeating: 0, count: frameCount)

            for frameIdx in 0..<frameCount {
                let offset = frameIdx * hopSize
                samples.withUnsafeBufferPointer { bufPtr in
                    guard let base = bufPtr.baseAddress else { return }
                    let framePtr = base.advanced(by: offset)
                    var rms: Float = 0
                    vDSP_rmsqv(framePtr, 1, &rms, vDSP_Length(frameSize))
                    rmsCurve[frameIdx] = rms
                    vDSP_vmul(framePtr, 1, hannWindow, 1, &windowed, 1, vDSP_Length(frameSize))
                }

                realPart.withUnsafeMutableBufferPointer { rBuf in
                    imagPart.withUnsafeMutableBufferPointer { iBuf in
                        guard let rBase = rBuf.baseAddress, let iBase = iBuf.baseAddress else { return }
                        var splitComplex = DSPSplitComplex(realp: rBase, imagp: iBase)
                        windowed.withUnsafeBytes { rawBytes in
                            let complexPtr = rawBytes.bindMemory(to: DSPComplex.self)
                            guard let cBase = complexPtr.baseAddress else { return }
                            vDSP_ctoz(cBase, 2, &splitComplex, 1, vDSP_Length(halfN))
                        }
                        vDSP_fft_zrip(fftSetup, &splitComplex, 1, log2n, FFTDirection(FFT_FORWARD))
                        vDSP_zvabs(&splitComplex, 1, &magnitudes, 1, vDSP_Length(halfN))
                    }
                }

                var lowFlux: Float = 0
                var fullFlux: Float = 0
                for bin in 1..<halfN {
                    let diff = magnitudes[bin] - prevMagnitudes[bin]
                    if diff > 0 {
                        fullFlux += diff
                        if bin >= lowBinStart && bin <= lowBinEnd {
                            lowFlux += diff
                        }
                    }
                    prevMagnitudes[bin] = magnitudes[bin]
                }
                // Weight low-frequency kick/bass transients heavier for crisp video beat-sync
                onsetCurve[frameIdx] = lowFlux * 0.65 + fullFlux * 0.35
            }

            // Subtract moving-average baseline to isolate sharp rhythmic transients
            let normOnset = adaptiveThresholdCurve(onsetCurve, windowRadius: 6)
            let estimatedBPM = estimateBPM(from: normOnset, hopSeconds: hopSeconds)
            let beatPeriodFrames = max(4.0, (60.0 / estimatedBPM) / hopSeconds)

            // Find optimal rhythmic grid phase
            let phaseSteps = max(8, Int(beatPeriodFrames.rounded()))
            var bestPhase: Double = 0
            var bestPhaseScore: Float = -1
            for step in 0..<phaseSteps {
                let candidatePhase = Double(step)
                var score: Float = 0
                var cursor = candidatePhase
                while Int(cursor) < frameCount {
                    score += normOnset[Int(cursor)]
                    cursor += beatPeriodFrames
                }
                if score > bestPhaseScore {
                    bestPhaseScore = score
                    bestPhase = candidatePhase
                }
            }

            // Build snapped beat markers
            let snapRadius = max(1, Int((0.038 / hopSeconds).rounded()))
            var rawBeats: [(time: Double, strength: Float)] = []
            var cursor = bestPhase
            while Int(cursor) < frameCount {
                let center = Int(cursor.rounded())
                let lo = max(0, center - snapRadius)
                let hi = min(frameCount - 1, center + snapRadius)
                var bestIdx = center
                var bestVal = normOnset[center]
                if lo <= hi {
                    for idx in lo...hi where normOnset[idx] > bestVal {
                        bestVal = normOnset[idx]
                        bestIdx = idx
                    }
                }
                let t = Double(bestIdx) * hopSeconds
                if t > 0.08 && t < totalDuration - 0.05 {
                    rawBeats.append((time: t, strength: bestVal))
                }
                cursor += beatPeriodFrames
            }

            let maxBeatStrength = max(0.0001, rawBeats.map(\.strength).max() ?? 1)
            // Determine strongest 4/4 downbeat alignment (0..3)
            var barScores = [Float](repeating: 0, count: 4)
            for (i, b) in rawBeats.enumerated() {
                barScores[i % 4] += b.strength
            }
            let downbeatPhase = barScores.enumerated().max(by: { $0.element < $1.element })?.offset ?? 0

            var markers: [WorkspaceBeatMarker] = []
            markers.reserveCapacity(rawBeats.count + 24)
            for (i, b) in rawBeats.enumerated() {
                let normStr = min(1.0, max(0.15, b.strength / maxBeatStrength))
                let kind: WorkspaceBeatKind = (i % 4 == downbeatPhase) ? .downbeat : .beat
                markers.append(WorkspaceBeatMarker(timeSeconds: b.time, kind: kind, strength: normStr))
            }

            // Detect macro energy climax / drop peaks using smoothed RMS + positive energy jump
            let smoothRMS = movingAverage(rmsCurve, radius: 14)
            let peakMarkers = detectClimaxPeaks(
                smoothRMS: smoothRMS,
                onsetCurve: normOnset,
                hopSeconds: hopSeconds,
                totalDuration: totalDuration
            )
            markers.append(contentsOf: peakMarkers)
            markers.sort { $0.timeSeconds < $1.timeSeconds }

            // Build smart entry suggestions (Start, First Downbeat, Main Climax Drop)
            var entries: [WorkspaceMusicEntrySuggestion] = [
                WorkspaceMusicEntrySuggestion(id: "start", label: "原曲开头", timeSeconds: 0)
            ]
            if let firstDownbeat = markers.first(where: { $0.kind == .downbeat && $0.timeSeconds >= 0.4 }) {
                entries.append(WorkspaceMusicEntrySuggestion(id: "first_downbeat", label: "第一强拍", timeSeconds: firstDownbeat.timeSeconds))
            }
            if let mainPeak = peakMarkers.max(by: { $0.strength < $1.strength }), mainPeak.timeSeconds >= 3.0 {
                let leadIn = max(0, mainPeak.timeSeconds - (60.0 / estimatedBPM))
                entries.append(WorkspaceMusicEntrySuggestion(id: "main_drop", label: "主高潮进曲", timeSeconds: leadIn))
            }

            return WorkspaceAudioBeatAnalysis(
                bpm: (estimatedBPM * 10).rounded() / 10,
                markers: markers,
                recommendedEntries: entries
            )
        }.value
    }

    private static func readMonoFloatSamples(url: URL, sampleRate: Double) async -> [Float]? {
        let asset = AVURLAsset(url: url)
        guard let track = try? await asset.loadTracks(withMediaType: .audio).first,
              let reader = try? AVAssetReader(asset: asset) else {
            return nil
        }
        let outputSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1
        ]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: outputSettings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { return nil }
        reader.add(output)
        guard reader.startReading() else { return nil }

        var samples: [Float] = []
        samples.reserveCapacity(Int(sampleRate * 60))
        // Cap analysis window at 6 minutes to keep memory & latency tight on long tracks
        let maxSamples = Int(sampleRate * 360)

        while samples.count < maxSamples, let sampleBuffer = output.copyNextSampleBuffer() {
            guard let blockBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { continue }
            var length = 0
            var dataPointer: UnsafeMutablePointer<Int8>?
            let status = CMBlockBufferGetDataPointer(
                blockBuffer,
                atOffset: 0,
                lengthAtOffsetOut: nil,
                totalLengthOut: &length,
                dataPointerOut: &dataPointer
            )
            guard status == kCMBlockBufferNoErr, let ptr = dataPointer, length >= 4 else { continue }
            let count = min(length / MemoryLayout<Float>.size, maxSamples - samples.count)
            ptr.withMemoryRebound(to: Float.self, capacity: count) { floatPtr in
                samples.append(contentsOf: UnsafeBufferPointer(start: floatPtr, count: count))
            }
        }
        return samples.isEmpty ? nil : samples
    }

    private static func adaptiveThresholdCurve(_ input: [Float], windowRadius: Int) -> [Float] {
        let n = input.count
        guard n > 0 else { return [] }
        let baseline = movingAverage(input, radius: windowRadius)
        var out = [Float](repeating: 0, count: n)
        var maxVal: Float = 0.0001
        for i in 0..<n {
            let v = max(0, input[i] - baseline[i] * 1.15)
            out[i] = v
            if v > maxVal { maxVal = v }
        }
        var invMax = 1.0 / maxVal
        vDSP_vsmul(out, 1, &invMax, &out, 1, vDSP_Length(n))
        return out
    }

    private static func movingAverage(_ input: [Float], radius: Int) -> [Float] {
        let n = input.count
        guard n > 0 else { return [] }
        var prefix = [Float](repeating: 0, count: n + 1)
        for i in 0..<n {
            prefix[i + 1] = prefix[i] + input[i]
        }
        var out = [Float](repeating: 0, count: n)
        for i in 0..<n {
            let lo = max(0, i - radius)
            let hi = min(n - 1, i + radius)
            out[i] = (prefix[hi + 1] - prefix[lo]) / Float(hi - lo + 1)
        }
        return out
    }

    private static func estimateBPM(from onset: [Float], hopSeconds: Double) -> Double {
        let n = onset.count
        let minLag = max(4, Int((60.0 / 176.0) / hopSeconds))
        let maxLag = min(n / 2, Int((60.0 / 68.0) / hopSeconds))
        guard minLag < maxLag else { return 120.0 }

        var bestLag = minLag
        var bestScore: Double = -1
        for lag in minLag...maxLag {
            let overlap = n - lag
            guard overlap > 16 else { continue }
            var dot: Float = 0
            onset.withUnsafeBufferPointer { ptr in
                guard let base = ptr.baseAddress else { return }
                vDSP_dotpr(base, 1, base.advanced(by: lag), 1, &dot, vDSP_Length(overlap))
            }
            let bpm = 60.0 / (Double(lag) * hopSeconds)
            // Gentle Gaussian prior favoring 96–138 BPM to avoid half/double-tempo ambiguity
            let prior = exp(-pow((bpm - 118.0) / 42.0, 2.0) * 0.5)
            let score = (Double(dot) / Double(overlap)) * (0.75 + 0.25 * prior)
            if score > bestScore {
                bestScore = score
                bestLag = lag
            }
        }
        return min(max(68.0, 60.0 / (Double(bestLag) * hopSeconds)), 176.0)
    }

    private static func detectClimaxPeaks(
        smoothRMS: [Float],
        onsetCurve: [Float],
        hopSeconds: Double,
        totalDuration: Double
    ) -> [WorkspaceBeatMarker] {
        let n = smoothRMS.count
        guard n > 24 else { return [] }
        let jumpHorizon = max(4, Int((0.35 / hopSeconds).rounded()))
        var energyScore = [Float](repeating: 0, count: n)
        var maxScore: Float = 0.0001

        for i in jumpHorizon..<n {
            let rise = max(0, smoothRMS[i] - smoothRMS[i - jumpHorizon])
            let score = smoothRMS[i] * 0.55 + rise * 1.45 + onsetCurve[i] * 0.35
            energyScore[i] = score
            if score > maxScore { maxScore = score }
        }

        let minGapFrames = max(12, Int((2.0 / hopSeconds).rounded()))
        let localRadius = max(6, Int((0.45 / hopSeconds).rounded()))
        var candidates: [(idx: Int, score: Float)] = []

        for i in localRadius..<(n - localRadius) {
            let val = energyScore[i] / maxScore
            guard val >= 0.32 else { continue }
            var isLocalMax = true
            for j in (i - localRadius)...(i + localRadius) where j != i {
                if energyScore[j] > energyScore[i] {
                    isLocalMax = false
                    break
                }
            }
            if isLocalMax {
                candidates.append((idx: i, score: val))
            }
        }

        // Greedy non-maximum suppression so peaks are spaced meaningfully apart
        candidates.sort { $0.score > $1.score }
        var chosen: [(idx: Int, score: Float)] = []
        for cand in candidates {
            if chosen.allSatisfy({ abs($0.idx - cand.idx) >= minGapFrames }) {
                chosen.append(cand)
            }
        }
        chosen.sort { $0.idx < $1.idx }

        return chosen.compactMap { item in
            let t = Double(item.idx) * hopSeconds
            guard t > 0.3 && t < totalDuration - 0.15 else { return nil }
            return WorkspaceBeatMarker(timeSeconds: t, kind: .peak, strength: min(1.0, max(0.3, item.score)))
        }
    }

    private static func fallbackAnalysis(durationSeconds: Double) -> WorkspaceAudioBeatAnalysis {
        let bpm = 120.0
        let step = 0.5
        var markers: [WorkspaceBeatMarker] = []
        var t = 0.5
        var idx = 0
        while t < durationSeconds - 0.2 {
            markers.append(WorkspaceBeatMarker(
                timeSeconds: t,
                kind: (idx % 4 == 0) ? .downbeat : .beat,
                strength: (idx % 4 == 0) ? 0.85 : 0.5
            ))
            t += step
            idx += 1
        }
        return WorkspaceAudioBeatAnalysis(
            bpm: bpm,
            markers: markers,
            recommendedEntries: [WorkspaceMusicEntrySuggestion(id: "start", label: "原曲开头", timeSeconds: 0)]
        )
    }
}
