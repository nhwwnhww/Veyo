import DevelopPanels
import EditEngine
import SwiftUI

struct SmartEnhanceSheetView: View {
    @ObservedObject var appState: AppState

    private var selectedRecommendation: SmartStyleRecommendation? {
        guard let session = appState.smartEnhanceSession,
              let selectedID = appState.smartEnhanceSelectedStyleID else {
            return nil
        }
        return session.recommendations.first(where: { $0.templateID == selectedID })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            headerBar
            diagnosisBanner
            recommendationRow
            footerBar
        }
        .padding(16)
        .frame(maxWidth: 780)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(DevelopTheme.panelBackground.opacity(0.97))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Color.white.opacity(0.14), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.58), radius: 26, x: 0, y: 12)
    }

    // MARK: - Header Bar

    private var headerBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "sparkles")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(DevelopTheme.accent)
                Text("智能风格推荐")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundColor(DevelopTheme.labelPrimary)
            }

            if !appState.isAnalyzingSmartEnhance {
                Text("1–4 快速切换 · Esc 取消 · ⏎ 应用")
                    .font(.system(size: 10.5))
                    .foregroundColor(DevelopTheme.labelSecondary.opacity(0.75))
            }

            Spacer()

            Button {
                appState.cancelSmartEnhance()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundColor(DevelopTheme.labelSecondary)
                    .frame(width: 24, height: 24)
                    .background(DevelopTheme.surfaceSlate.opacity(0.9))
                    .clipShape(Circle())
                    .overlay(
                        Circle()
                            .stroke(Color.white.opacity(0.10), lineWidth: 0.75)
                    )
            }
            .buttonStyle(.plain)
            .help("关闭并还原原图")
        }
    }

    // MARK: - Diagnosis & Scene Override Banner

    private var diagnosisBanner: some View {
        Group {
            if appState.isAnalyzingSmartEnhance {
                HStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.small)
                    Text("正在分析原片影调、高光余量与人像特征…")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(DevelopTheme.labelSecondary)
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
            } else if let analysis = appState.smartEnhanceSession?.analysis {
                HStack(alignment: .bottom, spacing: 12) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            Text(analysis.detectedKey.displayTitle)
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundColor(DevelopTheme.accentForeground)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 2.5)
                                .background(DevelopTheme.accent)
                                .clipShape(Capsule())

                            if let portraitBadge = analysis.portraitContext.displayBadge {
                                HStack(spacing: 4) {
                                    Image(systemName: analysis.portraitContext.framing == .group ? "person.2.fill" : "person.fill")
                                        .font(.system(size: 9.5, weight: .semibold))
                                    Text(portraitBadge)
                                        .font(.system(size: 10.5, weight: .semibold))
                                }
                                .foregroundColor(DevelopTheme.accent)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 2.5)
                                .background(DevelopTheme.accent.opacity(0.16))
                                .clipShape(Capsule())
                                .overlay(
                                    Capsule()
                                        .stroke(DevelopTheme.accent.opacity(0.45), lineWidth: 0.75)
                                )
                            } else {
                                HStack(spacing: 4) {
                                    Image(systemName: analysis.sceneTag.iconName)
                                        .font(.system(size: 9.5, weight: .semibold))
                                    Text(analysis.sceneTag.label)
                                        .font(.system(size: 10.5, weight: .semibold))
                                }
                                .foregroundColor(DevelopTheme.labelPrimary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 2.5)
                                .background(Color.white.opacity(0.11))
                                .clipShape(Capsule())
                                .overlay(
                                    Capsule()
                                        .stroke(Color.white.opacity(0.16), lineWidth: 0.75)
                                )
                            }

                            let visibleCues = analysis.opticalCues.filter { cue in
                                !(cue == "多人同框" && analysis.portraitContext.framing == .group)
                            }
                            ForEach(visibleCues, id: \.self) { cue in
                                Text(cue)
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundColor(DevelopTheme.labelSecondary)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(Color.white.opacity(0.07))
                                    .clipShape(Capsule())
                                    .overlay(
                                        Capsule()
                                            .stroke(Color.white.opacity(0.12), lineWidth: 0.75)
                                    )
                            }

                            if appState.smartEnhanceSceneOverride != .auto {
                                Text("已手动切换")
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundColor(DevelopTheme.labelSecondary)
                            }
                        }

                        Text(analysis.diagnosisText)
                            .font(.system(size: 11.5))
                            .foregroundColor(DevelopTheme.labelSecondary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer(minLength: 8)

                    sceneOverrideMenu
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(DevelopTheme.surfaceSlate.opacity(0.55))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .stroke(Color.white.opacity(0.08), lineWidth: 0.75)
        )
    }

    private var sceneOverrideMenu: some View {
        let isOverridden = appState.smartEnhanceSceneOverride != .auto
        return Menu {
            ForEach(AutoEnhanceSceneOverride.allCases) { mode in
                Button {
                    appState.overrideSmartEnhanceScene(mode)
                } label: {
                    if appState.smartEnhanceSceneOverride == mode {
                        Label(mode.displayTitle, systemImage: "checkmark")
                    } else {
                        Text(mode.displayTitle)
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.system(size: 10, weight: .semibold))
                Text(isOverridden ? appState.smartEnhanceSceneOverride.displayTitle : "改场景")
                    .font(.system(size: 10.5, weight: .medium))
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 8.5, weight: .semibold))
                    .opacity(0.75)
            }
            .foregroundColor(isOverridden ? DevelopTheme.accent : DevelopTheme.labelSecondary)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(
                Capsule()
                    .fill(isOverridden ? DevelopTheme.accent.opacity(0.14) : Color.white.opacity(0.06))
            )
            .overlay(
                Capsule()
                    .stroke(
                        isOverridden ? DevelopTheme.accent.opacity(0.5) : Color.white.opacity(0.12),
                        lineWidth: 0.75
                    )
            )
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("AI 识别有误？手动切换人像或通用场景重新匹配风格")
    }

    // MARK: - Recommendation Cards Row

    private var recommendationRow: some View {
        HStack(spacing: 12) {
            if appState.isAnalyzingSmartEnhance {
                ForEach(0..<4, id: \.self) { _ in
                    SmartStyleSkeletonCardView()
                }
            } else if let session = appState.smartEnhanceSession {
                ForEach(Array(session.recommendations.enumerated()), id: \.element.id) { index, rec in
                    SmartStyleCardView(
                        index: index + 1,
                        recommendation: rec,
                        thumbnail: appState.smartEnhanceThumbnails[rec.templateID],
                        isSelected: appState.smartEnhanceSelectedStyleID == rec.templateID,
                        onSelect: {
                            appState.selectSmartEnhanceStyle(rec.templateID)
                        }
                    )
                    .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: [])
                }
            }
        }
    }

    // MARK: - Footer Bar

    private var footerBar: some View {
        HStack(spacing: 14) {
            HStack(spacing: 8) {
                Text("风格强度")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(DevelopTheme.labelSecondary)

                Slider(
                    value: Binding(
                        get: { appState.smartEnhanceIntensity },
                        set: { appState.updateSmartEnhanceIntensity($0) }
                    ),
                    in: 0.0...1.0
                )
                .tint(DevelopTheme.accent)
                .frame(width: 200)
                .disabled(appState.isAnalyzingSmartEnhance || selectedRecommendation == nil)

                Button {
                    appState.updateSmartEnhanceIntensity(0.90)
                } label: {
                    Text("\(Int((appState.smartEnhanceIntensity * 100).rounded()))%")
                        .font(.system(size: 11.5, weight: .semibold))
                        .monospacedDigit()
                        .foregroundColor(DevelopTheme.labelPrimary)
                        .frame(width: 38, alignment: .trailing)
                }
                .buttonStyle(.plain)
                .help("点击恢复默认强度 90%")
                .disabled(appState.isAnalyzingSmartEnhance || selectedRecommendation == nil)
            }

            Spacer()

            Button("取消") {
                appState.cancelSmartEnhance()
            }
            .buttonStyle(.bordered)
            .controlSize(.regular)
            .keyboardShortcut(.cancelAction)

            Button {
                appState.commitSmartEnhance()
            } label: {
                Text(selectedRecommendation.map { "应用「\($0.name)」" } ?? "应用")
                    .font(.system(size: 12, weight: .semibold))
                    .padding(.horizontal, 4)
            }
            .buttonStyle(.borderedProminent)
            .tint(DevelopTheme.accent)
            .controlSize(.regular)
            .disabled(appState.isAnalyzingSmartEnhance || selectedRecommendation == nil)
            .keyboardShortcut(.defaultAction)
        }
        .padding(.top, 2)
    }
}

// MARK: - Loading Skeleton Card

private struct SmartStyleSkeletonCardView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.black.opacity(0.35))
                .frame(height: 102)
                .overlay {
                    ProgressView()
                        .controlSize(.small)
                }

            VStack(alignment: .leading, spacing: 5) {
                RoundedRectangle(cornerRadius: 3)
                    .fill(Color.white.opacity(0.10))
                    .frame(width: 72, height: 11)
                RoundedRectangle(cornerRadius: 3)
                    .fill(Color.white.opacity(0.06))
                    .frame(width: 52, height: 9)
            }
            .padding(.horizontal, 2)
        }
        .padding(7)
        .frame(maxWidth: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(DevelopTheme.surfaceSlate.opacity(0.45))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .stroke(Color.white.opacity(0.07), lineWidth: 0.75)
        )
    }
}

// MARK: - Style Recommendation Card

private struct SmartStyleCardView: View {
    let index: Int
    let recommendation: SmartStyleRecommendation
    let thumbnail: CGImage?
    let isSelected: Bool
    let onSelect: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 7) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.black.opacity(0.45))

                    if let thumbnail {
                        Image(decorative: thumbnail, scale: 1.0, orientation: .up)
                            .resizable()
                            .scaledToFill()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .clipped()
                    } else {
                        ProgressView()
                            .controlSize(.small)
                    }

                    LinearGradient(
                        colors: [Color.black.opacity(0.30), Color.clear, Color.black.opacity(0.25)],
                        startPoint: .top,
                        endPoint: .bottom
                    )

                    VStack {
                        HStack {
                            Text("\(index)")
                                .font(.system(size: 9.5, weight: .bold))
                                .monospacedDigit()
                                .foregroundColor(.white.opacity(0.88))
                                .frame(width: 17, height: 17)
                                .background(Color.black.opacity(0.55))
                                .clipShape(Circle())

                            Spacer()

                            Text("\(recommendation.matchScore)%")
                                .font(.system(size: 9.5, weight: .bold))
                                .monospacedDigit()
                                .foregroundColor(isSelected ? DevelopTheme.accentForeground : .white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(isSelected ? DevelopTheme.accent : Color.black.opacity(0.65))
                                .clipShape(Capsule())
                        }
                        Spacer()
                    }
                    .padding(6)
                }
                .frame(height: 102)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(recommendation.name)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(isSelected ? DevelopTheme.accent : DevelopTheme.labelPrimary)
                            .lineLimit(1)

                        Spacer(minLength: 2)

                        Text(recommendation.subtitle)
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundColor(DevelopTheme.labelSecondary.opacity(0.70))
                            .lineLimit(1)
                    }

                    Text(recommendation.reasonBadge)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundColor(isSelected ? DevelopTheme.accent : DevelopTheme.labelSecondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(
                            Capsule()
                                .fill(isSelected ? DevelopTheme.accent.opacity(0.14) : Color.white.opacity(0.06))
                        )
                        .lineLimit(1)
                }
                .padding(.horizontal, 2)
            }
            .padding(7)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(
                        isSelected
                            ? DevelopTheme.accent.opacity(0.15)
                            : (isHovered ? DevelopTheme.surfaceSlate.opacity(0.88) : DevelopTheme.surfaceSlate.opacity(0.48))
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .stroke(
                        isSelected ? DevelopTheme.accent : Color.white.opacity(isHovered ? 0.24 : 0.08),
                        lineWidth: isSelected ? 1.5 : 0.75
                    )
            )
            .shadow(
                color: isSelected ? DevelopTheme.accent.opacity(0.22) : Color.clear,
                radius: 8,
                x: 0,
                y: 2
            )
            .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
            .animation(.easeOut(duration: 0.14), value: isSelected)
            .animation(.easeOut(duration: 0.12), value: isHovered)
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovered = hovering
        }
    }
}
