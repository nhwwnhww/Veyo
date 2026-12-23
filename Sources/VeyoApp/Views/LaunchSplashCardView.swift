import AppKit
import DevelopPanels
import EditEngine
import SwiftUI

/// Lightweight, non-blocking centered launch card for macOS Veyo.
/// Floats briefly over the live workspace while Metal/library caches warm up,
/// never steals keyboard focus, allows immediate click-through outside the card,
/// and dismisses automatically (or on click) without delaying cold start.
struct LaunchSplashCardView: View {
    let onFinished: () -> Void

    @State private var isAppeared = false
    @State private var isDismissing = false
    @State private var hasCompleted = false
    @State private var progress: CGFloat = 0.14
    @State private var statusText: String = "正在初始化 Metal 暗房引擎…"

    private static var versionBadgeText: String {
        let shortVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        let version = (shortVersion?.isEmpty == false) ? shortVersion! : "1.3"
        return "v\(version) · macOS"
    }

    private static var appIconImage: NSImage? {
        if let current = NSApplication.shared.applicationIconImage {
            return current
        }
        if let bundledURL = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
           let image = NSImage(contentsOf: bundledURL) {
            return image
        }
        return nil
    }

    var body: some View {
        ZStack {
            // Subtle non-blocking vignette so the card reads cleanly without locking the workspace.
            Color.black
                .opacity(isAppeared && !isDismissing ? 0.24 : 0.0)
                .ignoresSafeArea()
                .allowsHitTesting(false)

            cardContent
                .frame(width: 456)
                .background(cardBackground)
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(
                            LinearGradient(
                                colors: [
                                    Color.white.opacity(0.14),
                                    DevelopTheme.border.opacity(0.75),
                                    Color.white.opacity(0.04)
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 1
                        )
                )
                .shadow(color: Color.black.opacity(0.55), radius: 34, x: 0, y: 18)
                .scaleEffect(isDismissing ? 1.018 : (isAppeared ? 1.0 : 0.965))
                .opacity(isDismissing ? 0.0 : (isAppeared ? 1.0 : 0.0))
                .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .onTapGesture {
                    triggerDismiss()
                }
        }
        .task {
            await runLifecycle()
        }
    }

    private var cardBackground: some View {
        ZStack(alignment: .topLeading) {
            LinearGradient(
                colors: [
                    Color(red: 0.118, green: 0.137, blue: 0.153),
                    Color(red: 0.082, green: 0.094, blue: 0.104)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            // Ambient Tiffany Blue studio rim glow behind the brand emblem
            RadialGradient(
                colors: [
                    DevelopTheme.accent.opacity(0.18),
                    DevelopTheme.accent.opacity(0.04),
                    Color.clear
                ],
                center: UnitPoint(x: 0.16, y: 0.22),
                startRadius: 8,
                endRadius: 210
            )
        }
    }

    private var cardContent: some View {
        VStack(alignment: .leading, spacing: 18) {
            // Header: App icon + brand wordmark + version badge
            HStack(alignment: .center, spacing: 16) {
                Group {
                    if let icon = Self.appIconImage {
                        Image(nsImage: icon)
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fit)
                    } else {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(DevelopTheme.accent.opacity(0.2))
                            .overlay(
                                Image(systemName: "camera.aperture")
                                    .font(.system(size: 28, weight: .semibold))
                                    .foregroundStyle(DevelopTheme.accent)
                            )
                    }
                }
                .frame(width: 64, height: 64)
                .shadow(color: Color.black.opacity(0.38), radius: 10, x: 0, y: 5)

                VStack(alignment: .leading, spacing: 5) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(BrandIdentity.displayName.uppercased())
                            .font(.system(size: 24, weight: .bold, design: .rounded))
                            .tracking(2.6)
                            .foregroundStyle(DevelopTheme.labelPrimary)

                        Text(BrandIdentity.chineseDisplayName)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(DevelopTheme.accent)

                        Spacer(minLength: 8)

                        Text(Self.versionBadgeText)
                            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(DevelopTheme.labelSecondary.opacity(0.75))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(
                                Capsule()
                                    .fill(Color.white.opacity(0.06))
                                    .overlay(
                                        Capsule().stroke(Color.white.opacity(0.09), lineWidth: 0.8)
                                    )
                            )
                    }

                    Text("RAW 暗房 · 视频调色 · 端侧 AI 影像工作台")
                        .font(.system(size: 12, weight: .regular))
                        .foregroundStyle(DevelopTheme.labelSecondary.opacity(0.84))
                }
            }

            // Engine spec pills
            HStack(spacing: 6) {
                enginePill("Metal 16-bit P3")
                enginePill("LibRaw")
                enginePill("Vision AI")
                enginePill("LAN Sync v3")
                Spacer(minLength: 0)
            }

            // Bottom hairline progress & live warm-up status
            VStack(alignment: .leading, spacing: 8) {
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(DevelopTheme.surfaceSlate.opacity(0.9))
                        Capsule()
                            .fill(
                                LinearGradient(
                                    colors: [
                                        DevelopTheme.accent.opacity(0.85),
                                        DevelopTheme.accentSoft
                                    ],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                            )
                            .frame(width: max(18, proxy.size.width * progress))
                    }
                }
                .frame(height: 2.5)

                HStack {
                    Text(statusText)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(DevelopTheme.labelSecondary.opacity(0.72))

                    Spacer()

                    Text("点击卡片可立即隐藏")
                        .font(.system(size: 10, weight: .regular))
                        .foregroundStyle(DevelopTheme.labelMuted)
                }
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 22)
    }

    private func enginePill(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 10, weight: .medium, design: .monospaced))
            .foregroundStyle(DevelopTheme.labelSecondary.opacity(0.82))
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(DevelopTheme.panelBackground.opacity(0.9))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .stroke(DevelopTheme.border.opacity(0.85), lineWidth: 0.8)
                    )
            )
    }

    @MainActor
    private func runLifecycle() async {
        withAnimation(.easeOut(duration: 0.22)) {
            isAppeared = true
            progress = 0.58
        }

        try? await Task.sleep(for: .milliseconds(420))
        guard !hasCompleted else { return }

        withAnimation(.easeInOut(duration: 0.34)) {
            progress = 1.0
            statusText = "工作区已就绪"
        }

        try? await Task.sleep(for: .milliseconds(480))
        triggerDismiss()
    }

    @MainActor
    private func triggerDismiss() {
        guard !hasCompleted else { return }
        hasCompleted = true

        withAnimation(.easeOut(duration: 0.28)) {
            isDismissing = true
        }

        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(300))
            onFinished()
        }
    }
}
