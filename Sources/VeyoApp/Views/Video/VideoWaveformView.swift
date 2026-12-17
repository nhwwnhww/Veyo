import AppKit
import DevelopPanels
import EditEngine
import MetalKit
import SwiftUI
import VideoEngine

/// GPU-driven live Scopes view (Luma Waveform / RGB Overlay / RGB Parade / Vectorscope)
/// with zero CPU readback. Supports both compact inspector mode and full-height Color Deck
/// or Floating Window (`NSPanel`) mode.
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
    var isDeckMode: Bool = false
    var isPoppedOut: Bool = false
    var onTogglePopOut: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 0) {
            if isDeckMode {
                deckHeader
            } else {
                compactHeader
            }

            if isDeckMode || workspace.isWaveformVisible {
                ZStack(alignment: .leading) {
                    WaveformMetalSurfaceView(workspace: workspace)
                        .frame(maxWidth: .infinity, maxHeight: isDeckMode ? .infinity : Layout.scopeHeight)
                        .background(DevelopTheme.wellBackground)

                    if workspace.waveformMode == .vectorscope {
                        VectorscopeGraticuleOverlay()
                            .frame(maxWidth: .infinity, maxHeight: isDeckMode ? .infinity : Layout.scopeHeight)
                            .allowsHitTesting(false)
                    } else {
                        ireScaleOverlay
                            .frame(width: Layout.ireColumnWidth)
                            .frame(maxHeight: isDeckMode ? .infinity : Layout.scopeHeight)
                            .allowsHitTesting(false)
                    }
                }
                .frame(maxWidth: .infinity)
                .frame(height: isDeckMode ? nil : Layout.scopeHeight)
                .frame(maxHeight: isDeckMode ? .infinity : nil)
            }

            if !isDeckMode {
                Rectangle()
                    .fill(DevelopTheme.divider)
                    .frame(height: 1)
            }
        }
        .background(DevelopTheme.panelBackground)
        .onAppear {
            if isDeckMode && !workspace.isWaveformVisible {
                workspace.setWaveformVisible(true)
            } else {
                workspace.renderer?.updateWaveformMode(
                    workspace.waveformMode,
                    isVisible: isDeckMode ? true : workspace.isWaveformVisible
                )
            }
        }
    }

    private var deckHeader: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text("SCOPES")
                    .font(.system(size: 10.5, weight: .bold))
                    .tracking(0.6)
                    .foregroundStyle(DevelopTheme.labelSecondary)

                Spacer()

                if let onTogglePopOut {
                    Button(action: onTogglePopOut) {
                        Image(systemName: isPoppedOut ? "arrow.down.right.and.arrow.up.left" : "macwindow.on.rectangle")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(DevelopTheme.labelSecondary)
                            .frame(width: 24, height: 20)
                            .background(DevelopTheme.wellBackground.opacity(0.75))
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                            .overlay(
                                RoundedRectangle(cornerRadius: 4)
                                    .stroke(DevelopTheme.border, lineWidth: 0.75)
                            )
                    }
                    .buttonStyle(.plain)
                    .help(isPoppedOut ? "收回示波器至工作台" : "弹出为独立悬浮示波器窗口")
                }
            }
            .padding(.horizontal, 10)
            .padding(.top, 6)
            .padding(.bottom, 4)
            .background(DevelopTheme.sectionHeaderBackground)

            HStack(spacing: 12) {
                ForEach(WaveformDisplayMode.allCases) { mode in
                    let isSelected = workspace.waveformMode == mode
                    Button {
                        workspace.setWaveformMode(mode)
                    } label: {
                        VStack(spacing: 3) {
                            Text(mode.displayName)
                                .font(.system(size: 10.5, weight: isSelected ? .semibold : .regular))
                                .foregroundStyle(isSelected ? DevelopTheme.accent : DevelopTheme.labelSecondary)
                                .lineLimit(1)
                            Rectangle()
                                .fill(isSelected ? DevelopTheme.accent : Color.clear)
                                .frame(height: 1.8)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .background(DevelopTheme.sectionHeaderBackground)

            Rectangle()
                .fill(DevelopTheme.divider)
                .frame(height: 1)
        }
    }

    private var compactHeader: some View {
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

/// Manages an independent floating macOS `NSPanel` for live GPU Scopes so users
/// can place Waveform / Parade / Vectorscope anywhere on desktop or a secondary display.
@MainActor
final class FloatingScopesWindowController: NSObject, ObservableObject, NSWindowDelegate {
    @Published private(set) var isOpen: Bool = false

    private var panel: NSPanel?

    func toggle(workspace: VideoWorkspaceState) {
        if isOpen {
            close()
        } else {
            open(workspace: workspace)
        }
    }

    func open(workspace: VideoWorkspaceState) {
        if let existing = panel {
            existing.makeKeyAndOrderFront(nil)
            isOpen = true
            return
        }

        let contentRect = NSRect(x: 0, y: 0, width: 420, height: 290)
        let floating = NSPanel(
            contentRect: contentRect,
            styleMask: [.titled, .closable, .resizable, .utilityWindow, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        floating.title = "Veyo · Live Scopes"
        floating.isFloatingPanel = true
        floating.level = .floating
        floating.hidesOnDeactivate = false
        floating.isReleasedWhenClosed = false
        floating.appearance = NSAppearance(named: .darkAqua)
        floating.backgroundColor = NSColor(red: 0.094, green: 0.106, blue: 0.114, alpha: 1.0)
        floating.minSize = NSSize(width: 280, height: 200)
        floating.delegate = self

        let rootView = VideoWaveformView(
            workspace: workspace,
            isDeckMode: true,
            isPoppedOut: true,
            onTogglePopOut: { [weak self] in
                self?.close()
            }
        )
        .preferredColorScheme(.dark)

        floating.contentView = NSHostingView(rootView: rootView)
        floating.center()
        floating.makeKeyAndOrderFront(nil)
        self.panel = floating
        self.isOpen = true
    }

    func close() {
        guard let existing = panel else {
            isOpen = false
            return
        }
        existing.delegate = nil
        existing.orderOut(nil)
        existing.contentView = nil
        panel = nil
        isOpen = false
    }

    func windowWillClose(_ notification: Notification) {
        panel?.delegate = nil
        panel?.contentView = nil
        panel = nil
        isOpen = false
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
        coordinator.renderer?.detachWaveformLayerIfCurrent(nsView.layer as? CAMetalLayer)
        coordinator.renderer = nil
    }
}
