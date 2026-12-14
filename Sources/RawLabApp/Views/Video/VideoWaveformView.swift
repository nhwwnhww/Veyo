import AppKit
import DevelopPanels
import EditEngine
import MetalKit
import SwiftUI
import VideoEngine

/// Top-right GPU-driven live Waveform scope (Luma / RGB Overlay / RGB Parade) with zero CPU readback.
/// Hosts a `framebufferOnly: true` `MTKView` whose `CAMetalLayer` is driven directly by
/// `VideoMetalRenderer`'s single command buffer, overlaid with crisp 0–100 IRE scale labels.
struct VideoWaveformView: View {
    private enum Layout {
        static let headerHorizontalPadding: CGFloat = 10
        static let headerVerticalPadding: CGFloat = 6
        static let modePickerWidth: CGFloat = 200
        static let scopeHeight: CGFloat = 144
        static let ireColumnWidth: CGFloat = 24
        static let ireTopBottomPadding: CGFloat = 4
        static let ireFontSize: CGFloat = 8.5
        static let chevronSize: CGFloat = 9
        static let chevronBoxSize: CGFloat = 10
        static let ireLevels: [Int] = [100, 75, 50, 25, 0]
    }

    @ObservedObject var workspace: VideoWorkspaceState

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Button {
                    workspace.setWaveformVisible(!workspace.isWaveformVisible)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "chevron.right")
                            .font(.system(size: Layout.chevronSize, weight: .bold))
                            .foregroundStyle(DevelopTheme.labelSecondary)
                            .rotationEffect(.degrees(workspace.isWaveformVisible ? 90 : 0))
                            .frame(width: Layout.chevronBoxSize, height: Layout.chevronBoxSize)
                        Text("Waveform")
                            .font(DevelopTheme.sectionHeaderFont)
                            .foregroundStyle(DevelopTheme.labelPrimary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Spacer()

                if workspace.isWaveformVisible {
                    Picker("", selection: Binding(
                        get: { workspace.waveformMode },
                        set: { workspace.setWaveformMode($0) }
                    )) {
                        ForEach(WaveformDisplayMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .controlSize(.mini)
                    .frame(width: Layout.modePickerWidth)
                }
            }
            .padding(.horizontal, Layout.headerHorizontalPadding)
            .padding(.vertical, Layout.headerVerticalPadding)
            .background(DevelopTheme.sectionHeaderBackground)

            if workspace.isWaveformVisible {
                ZStack(alignment: .leading) {
                    WaveformMetalSurfaceView(workspace: workspace)
                        .frame(height: Layout.scopeHeight)
                        .background(DevelopTheme.wellBackground)

                    if workspace.waveformMode == .vectorscope {
                        VectorscopeGraticuleOverlay()
                            .frame(height: Layout.scopeHeight)
                            .allowsHitTesting(false)
                    } else {
                        ireScaleOverlay
                            .frame(width: Layout.ireColumnWidth, height: Layout.scopeHeight)
                            .allowsHitTesting(false)
                    }
                }
                .frame(height: Layout.scopeHeight)
            }

            Rectangle()
                .fill(DevelopTheme.divider)
                .frame(height: 1)
        }
        .onAppear {
            workspace.renderer?.updateWaveformMode(
                workspace.waveformMode,
                isVisible: workspace.isWaveformVisible
            )
        }
    }

    private var ireScaleOverlay: some View {
        VStack(alignment: .trailing, spacing: 0) {
            ForEach(Array(Layout.ireLevels.enumerated()), id: \.offset) { index, level in
                Text("\(level)")
                    .font(.system(size: Layout.ireFontSize, weight: .medium, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(DevelopTheme.labelMuted)
                if index < Layout.ireLevels.count - 1 {
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(.vertical, Layout.ireTopBottomPadding)
        .padding(.horizontal, 4)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
    }
}

/// Standard Rec.709 75% R/Y/G/C/B/M color target boxes and Skin Tone I-Line overlay
/// geometry-matched to `vectorscope_display_fragment` (`radius = min(W, H) * 0.44`).
private struct VectorscopeGraticuleOverlay: View {
    private static let targets: [(label: String, pb: Double, pr: Double, color: Color)] = [
        ("R", -0.0859, 0.3750, Color(red: 1.0, green: 0.35, blue: 0.35)),
        ("Y", -0.3750, 0.0473, Color(red: 0.98, green: 0.92, blue: 0.35)),
        ("G", -0.2891, -0.3277, Color(red: 0.35, green: 0.95, blue: 0.45)),
        ("C", 0.0859, -0.3750, Color(red: 0.35, green: 0.92, blue: 0.98)),
        ("B", 0.3750, -0.0473, Color(red: 0.42, green: 0.62, blue: 1.0)),
        ("M", 0.2891, 0.3277, Color(red: 0.98, green: 0.40, blue: 0.95)),
    ]

    var body: some View {
        Canvas { context, size in
            let radius = min(size.width, size.height) * 0.44
            let center = CGPoint(x: size.width * 0.5, y: size.height * 0.5)

            // Skin Tone I-Line at 123 deg (Pb = -0.5446, Pr = +0.8387)
            let iAngleRad = 123.0 * .pi / 180.0
            let iEnd = CGPoint(
                x: center.x + CGFloat(cos(iAngleRad)) * radius,
                y: center.y - CGFloat(sin(iAngleRad)) * radius
            )
            var iLinePath = Path()
            iLinePath.move(to: center)
            iLinePath.addLine(to: iEnd)
            context.stroke(
                iLinePath,
                with: .color(Color.orange.opacity(0.65)),
                style: StrokeStyle(lineWidth: 1.0, dash: [3, 2])
            )

            // Rec.709 75% R/Y/G/C/B/M target boxes
            let boxSize: CGFloat = 7
            for item in Self.targets {
                let pt = CGPoint(
                    x: center.x + CGFloat(item.pb * 2.0) * radius,
                    y: center.y - CGFloat(item.pr * 2.0) * radius
                )
                let boxRect = CGRect(
                    x: pt.x - boxSize * 0.5,
                    y: pt.y - boxSize * 0.5,
                    width: boxSize,
                    height: boxSize
                )
                context.stroke(Path(boxRect), with: .color(item.color.opacity(0.75)), lineWidth: 1.0)
                let text = Text(item.label)
                    .font(.system(size: 7.5, weight: .bold, design: .monospaced))
                    .foregroundColor(item.color.opacity(0.85))
                context.draw(text, at: CGPoint(x: pt.x + (item.pb >= 0 ? 9 : -9), y: pt.y))
            }
        }
    }
}

private struct WaveformMetalSurfaceView: NSViewRepresentable {
    @ObservedObject var workspace: VideoWorkspaceState

    final class Coordinator: NSObject, MTKViewDelegate {
        weak var renderer: VideoMetalRenderer?

        func handleDrawableSizeChange(_ size: CGSize, in view: MTKView) {
            guard size.width >= 1, size.height >= 1 else { return }
            if let metalLayer = view.layer as? CAMetalLayer, metalLayer.drawableSize != size {
                metalLayer.drawableSize = size
            }
            renderer?.updateWaveformDrawableSize(size)
            renderer?.renderCurrentFrame()
        }

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
            handleDrawableSizeChange(size, in: view)
        }

        func draw(in view: MTKView) {
            // Live waveform frames are pushed directly inside VideoMetalRenderer's grading pass;
            // `draw(in:)` only satisfies MTKViewDelegate when an explicit redraw is needed.
            renderer?.renderCurrentFrame()
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> MTKView {
        workspace.ensureEngineInitialized()
        let view = NonInteractiveMTKView(
            frame: .zero,
            device: workspace.renderer?.device ?? RenderContext.shared.metalDevice
        )
        view.syncsLayerDrawableSizeImmediately = true
        MetalSurfaceHost.configureHighPrecisionSurface(
            view,
            colorSpace: RenderContext.shared.displayColorSpace,
            framebufferOnly: true,
            isPaused: true,
            autoResizeDrawable: false
        )
        context.coordinator.renderer = workspace.renderer
        view.delegate = context.coordinator
        view.onDrawableSizeDidChange = { [weak coordinator = context.coordinator, weak view] size in
            guard let view else { return }
            coordinator?.handleDrawableSizeChange(size, in: view)
        }
        let initialSize = view.syncBackingDrawableSize()
        workspace.renderer?.attachWaveformLayer(
            view.layer as? CAMetalLayer,
            drawableSize: initialSize
        )
        workspace.renderer?.updateWaveformMode(
            workspace.waveformMode,
            isVisible: workspace.isWaveformVisible
        )
        return view
    }

    func updateNSView(_ nsView: MTKView, context: Context) {
        let syncedSize = (nsView as? NonInteractiveMTKView)?.syncBackingDrawableSize() ?? nsView.drawableSize
        if context.coordinator.renderer !== workspace.renderer {
            context.coordinator.renderer = workspace.renderer
            workspace.renderer?.attachWaveformLayer(
                nsView.layer as? CAMetalLayer,
                drawableSize: syncedSize
            )
            workspace.renderer?.updateWaveformMode(
                workspace.waveformMode,
                isVisible: workspace.isWaveformVisible
            )
        } else if syncedSize.width >= 1, syncedSize.height >= 1 {
            workspace.renderer?.updateWaveformDrawableSize(syncedSize)
        }
    }

    static func dismantleNSView(_ nsView: MTKView, coordinator: Coordinator) {
        nsView.isPaused = true
        nsView.delegate = nil
        (nsView as? NonInteractiveMTKView)?.onDrawableSizeDidChange = nil
        coordinator.renderer?.attachWaveformLayer(nil, drawableSize: .zero)
        coordinator.renderer = nil
    }
}
