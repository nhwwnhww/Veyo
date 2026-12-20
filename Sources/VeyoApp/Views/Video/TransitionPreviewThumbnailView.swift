import DevelopPanels
import EditEngine
import SwiftUI
import VideoEngine

/// Reusable transition preview thumbnail that renders the unified Scene A → Scene B Metal transition.
/// Idle cards show a cached static poster frame with zero timers or GPU activity.
/// Hovering enables Final Cut Pro-style horizontal scrub (`x / width`), and dwelling > 0.25s (or
/// clicking) plays a smooth 1.2s loop (`0.2s` hold A → `0.7s` easeInOut → `0.3s` hold B).
struct TransitionPreviewThumbnailView: View {
    private enum PreviewMode: Equatable {
        case idle
        case scrubbing
        case autoLooping
        case oneShotPlaying
    }

    private enum Timing {
        static let dwellDelayNanoseconds: UInt64 = 250_000_000
        static let frameIntervalNanoseconds: UInt64 = 25_000_000 // ~40 fps
        static let scrubMinIntervalSeconds: TimeInterval = 0.014
        static let scrubMoveThresholdPoints: CGFloat = 1.5
        static let cycleDuration: Double = 1.20
        static let holdADuration: Double = 0.20
        static let transitionDuration: Double = 0.70
    }

    let effectID: String
    let parameters: [String: Double]
    let symbolName: String
    var isCloudUndownloaded: Bool = false
    var cornerRadius: CGFloat = 4
    var triggerPlayToken: Int = 0

    @State private var mode: PreviewMode = .idle
    @State private var currentProgress: Float = 0
    @State private var posterImage: CGImage?
    @State private var activeImage: CGImage?
    @State private var isHovering: Bool = false
    @State private var lastMouseX: CGFloat?
    @State private var lastScrubTimestamp: TimeInterval = 0
    @State private var dwellTask: Task<Void, Never>?
    @State private var playbackTask: Task<Void, Never>?

    private var canRenderLivePreview: Bool {
        !isCloudUndownloaded || TransitionPreviewRenderer.supportsEffect(effectID)
    }

    var body: some View {
        GeometryReader { geo in
            let width = max(geo.size.width, 1)
            let height = max(geo.size.height, 1)
            let displayedImage = (mode == .idle ? posterImage : (activeImage ?? posterImage))

            ZStack {
                Color(white: 0.12)

                if let cgImage = displayedImage {
                    Image(decorative: cgImage, scale: 1.0, orientation: .up)
                        .resizable()
                        .scaledToFill()
                        .frame(width: width, height: height)
                        .clipped()
                        .opacity(canRenderLivePreview ? 1.0 : 0.72)
                }

                if !canRenderLivePreview {
                    Color.black.opacity(0.28)
                        .allowsHitTesting(false)
                    Image(systemName: "icloud.and.arrow.down")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.85))
                        .padding(6)
                        .background(Color.black.opacity(0.45))
                        .clipShape(Circle())
                        .allowsHitTesting(false)
                } else if mode == .idle {
                    VStack {
                        Spacer()
                        HStack {
                            Image(systemName: symbolName)
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(DevelopTheme.accent.opacity(0.92))
                                .padding(.horizontal, 4)
                                .padding(.vertical, 3)
                                .background(Color.black.opacity(0.48))
                                .cornerRadius(3)
                                .padding(4)
                            Spacer()
                        }
                    }
                    .allowsHitTesting(false)
                }

                if canRenderLivePreview && mode != .idle {
                    VStack {
                        Spacer()
                        ZStack(alignment: .leading) {
                            Rectangle()
                                .fill(Color.black.opacity(0.45))
                                .frame(height: 2)
                            Rectangle()
                                .fill(DevelopTheme.accent)
                                .frame(width: width * CGFloat(min(max(currentProgress, 0), 1)), height: 2)
                        }
                    }
                    .allowsHitTesting(false)
                }
            }
            .frame(width: width, height: height)
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
            .contentShape(Rectangle())
            .onContinuousHover(coordinateSpace: .local) { phase in
                switch phase {
                case .active(let location):
                    handleHoverActive(at: location.x, width: width)
                case .ended:
                    stopAllPreview()
                }
            }
        }
        .onAppear {
            loadPosterImage()
        }
        .onChange(of: effectID) { _, _ in
            stopAllPreview()
            loadPosterImage()
        }
        .onChange(of: isCloudUndownloaded) { _, _ in
            stopAllPreview()
            loadPosterImage()
        }
        .onChange(of: triggerPlayToken) { _, newValue in
            guard canRenderLivePreview, newValue > 0 else { return }
            dwellTask?.cancel()
            dwellTask = nil
            startPlayback(oneShot: !isHovering)
        }
        .onDisappear {
            stopAllPreview()
        }
    }

    private func loadPosterImage() {
        if canRenderLivePreview {
            posterImage = TransitionPreviewRenderer.shared.posterImage(
                for: effectID,
                parameters: parameters
            )
        } else {
            posterImage = TransitionPreviewRenderer.shared.sceneAImage()
        }
    }

    private func handleHoverActive(at x: CGFloat, width: CGFloat) {
        guard canRenderLivePreview else { return }
        let normalizedX = min(max(Float(x / max(width, 1)), 0.0), 1.0)

        if !isHovering {
            isHovering = true
            lastMouseX = x
            mode = .scrubbing
            renderScrubFrame(progress: normalizedX, force: true)
            scheduleDwellPlayback()
            return
        }

        let previousX = lastMouseX ?? x
        guard abs(x - previousX) >= Timing.scrubMoveThresholdPoints else {
            return
        }

        lastMouseX = x
        playbackTask?.cancel()
        playbackTask = nil
        mode = .scrubbing
        renderScrubFrame(progress: normalizedX, force: false)
        scheduleDwellPlayback()
    }

    private func renderScrubFrame(progress: Float, force: Bool) {
        let now = ProcessInfo.processInfo.systemUptime
        let elapsed = now - lastScrubTimestamp
        if !force && elapsed < Timing.scrubMinIntervalSeconds && abs(progress - currentProgress) < 0.04 {
            return
        }

        lastScrubTimestamp = now
        currentProgress = progress
        if let frame = TransitionPreviewRenderer.shared.renderPreviewImage(
            effectID: effectID,
            parameters: parameters,
            progress: progress
        ) {
            activeImage = frame
        }
    }

    private func scheduleDwellPlayback() {
        dwellTask?.cancel()
        dwellTask = Task { @MainActor in
            do {
                try await Task.sleep(nanoseconds: Timing.dwellDelayNanoseconds)
            } catch {
                return
            }
            guard !Task.isCancelled, isHovering, canRenderLivePreview else { return }
            startPlayback(oneShot: false)
        }
    }

    private func startPlayback(oneShot: Bool) {
        playbackTask?.cancel()
        mode = oneShot ? .oneShotPlaying : .autoLooping

        let capturedEffectID = effectID
        let capturedParameters = parameters
        let startTime = ProcessInfo.processInfo.systemUptime

        playbackTask = Task { @MainActor in
            var lastRenderedProgress: Float = -1.0

            while !Task.isCancelled {
                let elapsed = ProcessInfo.processInfo.systemUptime - startTime
                if oneShot && elapsed >= Timing.cycleDuration {
                    mode = .idle
                    activeImage = nil
                    currentProgress = 0
                    playbackTask = nil
                    return
                }

                let cycleTime = elapsed.truncatingRemainder(dividingBy: Timing.cycleDuration)
                let progress: Float
                if cycleTime < Timing.holdADuration {
                    progress = 0.0
                } else if cycleTime < Timing.holdADuration + Timing.transitionDuration {
                    let t = (cycleTime - Timing.holdADuration) / Timing.transitionDuration
                    progress = Float(TimelineTransitionEasing.easeInOut.evaluate(t))
                } else {
                    progress = 1.0
                }

                currentProgress = progress
                if abs(progress - lastRenderedProgress) >= 0.002 {
                    lastRenderedProgress = progress
                    if let frame = TransitionPreviewRenderer.shared.renderPreviewImage(
                        effectID: capturedEffectID,
                        parameters: capturedParameters,
                        progress: progress
                    ) {
                        activeImage = frame
                    }
                }

                do {
                    try await Task.sleep(nanoseconds: Timing.frameIntervalNanoseconds)
                } catch {
                    return
                }
            }
        }
    }

    private func stopAllPreview() {
        dwellTask?.cancel()
        dwellTask = nil
        playbackTask?.cancel()
        playbackTask = nil
        isHovering = false
        lastMouseX = nil
        mode = .idle
        activeImage = nil
        currentProgress = 0
    }
}
